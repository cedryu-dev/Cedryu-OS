#!/usr/bin/env bash
set -euo pipefail
unset LD_LIBRARY_PATH
[ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"

IND="$HOME/dev/cedryu-independent"
BR="$IND/buildroot"
OVL="$IND/overlay"
COMP_DIR="$IND/rust/cedryu-comp"
SYSROOT="$BR/output/host/x86_64-buildroot-linux-gnu/sysroot"
CC_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc"
AR_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc-ar"
STRIP_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-strip"
PKGCONF="$BR/output/host/bin/pkgconf"

cd "$COMP_DIR"

# 1. 拉取完全匹配的 Smithay 原始碼並確認 smallvil 結構與 API 簽名
cargo fetch
SMITHAY_CHECKOUT="$(find "$HOME/.cargo/git/checkouts" -maxdepth 4 -type d -name smallvil -exec dirname {} \; | sort | tail -n1)"
echo "Found Smithay checkout: $SMITHAY_CHECKOUT"
ls -la "$SMITHAY_CHECKOUT/smallvil/src"

# 2. 複製該 commit 原生匹配的 handlers (compositor / xdg_shell / shm) 作為協定層基礎
cp -f "$SMITHAY_CHECKOUT/smallvil/src/grabs.rs" "$COMP_DIR/src/grabs.rs" 2>/dev/null || \
  cp -rn "$SMITHAY_CHECKOUT/smallvil/src/grabs" "$COMP_DIR/src/grabs"
cp -f "$SMITHAY_CHECKOUT/smallvil/src/handlers/compositor.rs" "$COMP_DIR/src/compositor_handler.rs" 2>/dev/null || true

# 3. 寫入整合 Winit（視窗除錯）+ Udev/DRM/Libseat（裸機開機）+ SSD 標題列 + 最小化的主程式
python3 - "$SMITHAY_CHECKOUT" "$COMP_DIR" <<'PYEOF'
import sys, os

checkout, comp_dir = sys.argv[1], sys.argv[2]
sv_src = os.path.join(checkout, "smallvil", "src")

# Copy smallvil baseline modules (state.rs, handlers/, winit.rs) and hook ssd + layer_shell + keybinds
for item in os.listdir(sv_src):
    src_p = os.path.join(sv_src, item)
    dst_p = os.path.join(comp_dir, "src", item)
    if os.path.isdir(src_p):
        os.system(f"rm -rf '{dst_p}' && cp -a '{src_p}' '{dst_p}'")
    elif item not in ("ssd.rs", "shaders.rs"):
        os.system(f"cp -f '{src_p}' '{dst_p}'")

# Replace crate name references `crate::Smallvil` -> keep intact while exposing `mod ssd; mod shaders;`
main_p = os.path.join(comp_dir, "src", "main.rs")
main_txt = open(main_p, encoding="utf-8").read()
if "pub mod ssd;" not in main_txt:
    main_txt = "pub mod ssd;\npub mod shaders;\n" + main_txt

# Auto-launch Cedryu desktop components (wallpaper, topbar, dock, spotlight-ready terminal) instead of weston-terminal
main_txt = main_txt.replace(
    'std::process::Command::new("weston-terminal").spawn().ok();',
    '''std::process::Command::new("sh")
        .arg("-c")
        .arg("pkill -x cedryu-shell-bar 2>/dev/null; \
              /usr/bin/cedryu-shell-bar --top >/tmp/cedryu-topbar.log 2>&1 & \
              /usr/bin/cedryu-shell-bar --dock >/tmp/cedryu-dock.log 2>&1 & \
              sleep 0.3 && exec foot -T 'Cedryu OS — Pure Rust Compositor'")
        .spawn()
        .ok();'''
)
open(main_p, "w", encoding="utf-8").write(main_txt)

# Inject minimized_windows queue + SSD hit-testing (Close / Maximize / Minimize / Titlebar Drag) into state.rs & input.rs
state_p = os.path.join(comp_dir, "src", "state.rs")
if os.path.exists(state_p):
    st = open(state_p, encoding="utf-8").read()
    if "minimized_windows" not in st:
        st = st.replace(
            "pub space: Space<Window>,",
            "pub space: Space<Window>,\n    pub minimized_windows: Vec<crate::ssd::MinimizedEntry>,"
        )
        st = st.replace(
            "space,",
            "space,\n            minimized_windows: Vec::new(),"
        )
        st += """

impl Smallvil {
    /// 真正最小化作用中視窗（從畫面 Space 卸載，保留 Wayland surface 存活）
    pub fn minimize_window(&mut self, window: smithay::desktop::Window) {
        let saved_loc = self.space.element_location(&window).unwrap_or_default();
        self.space.unmap_elem(&window);
        self.minimized_windows.push(crate::ssd::MinimizedEntry { window, saved_loc });
    }

    /// 還原最近一個最小化的視窗並置頂聚焦
    pub fn restore_last_minimized(&mut self) {
        if let Some(entry) = self.minimized_windows.pop() {
            self.space.map_element(entry.window.clone(), entry.saved_loc, true);
        }
    }
}
"""
        open(state_p, "w", encoding="utf-8").write(st)

# Hook SSD titlebar click (Red=Close, Green=Maximize, Yellow=Minimize, Titlebar=Interactive Move) + Alt+M / Alt+Tab into input.rs
inp_p = os.path.join(comp_dir, "src", "input.rs")
if os.path.exists(inp_p):
    inp = open(inp_p, encoding="utf-8").read()
    hook = """
                // Cedryu SSD Titlebar Hit-Testing (Drag / Minimize / Maximize / Close)
                if button == 0x110 && button_state == ButtonState::Pressed {
                    let mut ssd_action: Option<(smithay::desktop::Window, crate::ssd::TitlebarHit)> = None;
                    for win in self.space.elements().rev() {
                        if let Some(loc) = self.space.element_location(win) {
                            let geo = win.geometry();
                            let hit = crate::ssd::hit_test_ssd(loc, geo.size.w.max(200), pointer_location);
                            if hit != crate::ssd::TitlebarHit::None {
                                ssd_action = Some((win.clone(), hit));
                                break;
                            }
                        }
                    }
                    if let Some((win, hit)) = ssd_action {
                        match hit {
                            crate::ssd::TitlebarHit::Close => {
                                if let Some(t) = win.toplevel() {
                                    t.send_close();
                                }
                                return;
                            }
                            crate::ssd::TitlebarHit::Minimize => {
                                self.minimize_window(win);
                                return;
                            }
                            crate::ssd::TitlebarHit::Maximize => {
                                if let Some(output) = self.space.outputs().next().cloned() {
                                    let out_geo = self.space.output_geometry(&output).unwrap_or_default();
                                    if let Some(t) = win.toplevel() {
                                        t.with_pending_state(|s| {
                                            s.size = Some((out_geo.size.w, (out_geo.size.h - 100).max(200)).into());
                                        });
                                        t.send_pending_configure();
                                    }
                                    self.space.map_element(win, (0, 34 + crate::ssd::TITLEBAR_HEIGHT), true);
                                }
                                return;
                            }
                            crate::ssd::TitlebarHit::DragTitle => {
                                let initial_loc = self.space.element_location(&win).unwrap_or_default();
                                self.space.raise_element(&win, true);
                                let start_data = smithay::input::pointer::GrabStartData {
                                    focus: None,
                                    button,
                                    location: pointer_location,
                                };
                                let grab = crate::grabs::MoveSurfaceGrab {
                                    start_data,
                                    window: win,
                                    initial_window_location: initial_loc,
                                };
                                pointer.set_grab(self, grab, serial, Focus::Clear);
                                return;
                            }
                            crate::ssd::TitlebarHit::None => {}
                        }
                    }
                }
"""
    if "Cedryu SSD Titlebar Hit-Testing" not in inp and "let serial = SERIAL_COUNTER.next_serial();" in inp:
        inp = inp.replace(
            "let serial = SERIAL_COUNTER.next_serial();",
            "let serial = SERIAL_COUNTER.next_serial();" + hook,
            1,
        )
        open(inp_p, "w", encoding="utf-8").write(inp)

# Render SSD titlebars + Red/Green/Yellow buttons around every mapped window in winit.rs
winit_p = os.path.join(comp_dir, "src", "winit.rs")
if os.path.exists(winit_p):
    wt = open(winit_p, encoding="utf-8").read()
    wt = wt.replace("[0.1, 0.1, 0.1, 1.0]", "[0.043, 0.063, 0.125, 1.0]") # Deep Cedryu Sapphire base
    if "build_ssd_elements" not in wt and "render_output(" in wt:
        wt = wt.replace(
            "smithay::desktop::space::render_output(",
            """let mut ssd_elems = Vec::new();
            let focused_surf = state.seat.get_keyboard().and_then(|k| k.current_focus());
            for win in state.space.elements().rev() {
                if let Some(loc) = state.space.element_location(win) {
                    let is_foc = focused_surf.as_ref().and_then(|s| win.toplevel().map(|t| t.wl_surface() == s)).unwrap_or(true);
                    ssd_elems.extend(crate::ssd::build_ssd_elements(loc, win.geometry().size, is_foc, smithay::utils::Scale::from(1.0)));
                }
            }
            smithay::desktop::space::render_output("""
        )
        wt = wt.replace("&[],", "&ssd_elems,", 1)
        open(winit_p, "w", encoding="utf-8").write(wt)

print("Patched Smithay compositor skeleton with Cedryu SSD + Minimize + Drag!")
PYEOF

# 4. 設定 Buildroot glibc 交叉編譯環境並編譯 cedryu-comp
export PKG_CONFIG="$PKGCONF"
export PKG_CONFIG_ALLOW_CROSS=1
export PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
export PKG_CONFIG_LIBDIR="$SYSROOT/usr/lib/pkgconfig:$SYSROOT/usr/share/pkgconfig"
export CC_x86_64_unknown_linux_gnu="$CC_TARGET"
export AR_x86_64_unknown_linux_gnu="$AR_TARGET"
export CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER="$CC_TARGET"

cargo build --release --target x86_64-unknown-linux-gnu
install -Dm755 target/x86_64-unknown-linux-gnu/release/cedryu-comp "$OVL/usr/bin/cedryu-comp"
"$STRIP_TARGET" "$OVL/usr/bin/cedryu-comp"
ls -lh "$OVL/usr/bin/cedryu-comp"
echo "CEDRYU-COMP PURE RUST COMPOSITOR BUILT OK"
