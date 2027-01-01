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

SMITHAY_CHECKOUT="$(find "$HOME/.cargo/git/checkouts" -maxdepth 4 -type d -name smallvil -exec dirname {} \; | sort | tail -n1)"

# 1. 還原乾淨的 main.rs 與 input.rs，避免殘留先前誤插的程式碼
cp -f "$SMITHAY_CHECKOUT/smallvil/src/main.rs" "$COMP_DIR/src/main.rs"
cp -f "$SMITHAY_CHECKOUT/smallvil/src/input.rs" "$COMP_DIR/src/input.rs"

# 2. 精準修補 main.rs、ssd.rs、input.rs 與 Cargo.toml
python3 - "$COMP_DIR" <<'PYEOF'
import sys, os

comp_dir = sys.argv[1]

# (A) main.rs：把 pub mod ssd/shaders 插在所有 #![...] 內部屬性之後
main_p = os.path.join(comp_dir, "src/main.rs")
lines = open(main_p, encoding="utf-8").readlines()
insert_at = 0
for i, ln in enumerate(lines):
    s = ln.strip()
    if s.startswith("#![") or s == "" or s.startswith("//"):
        insert_at = i + 1
    else:
        break
lines.insert(insert_at, "pub mod ssd;\npub mod shaders;\n")
main_txt = "".join(lines).replace(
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

# (B) ssd.rs：補上 Rectangle<i32, Logical> 型別標註
ssd_p = os.path.join(comp_dir, "src/ssd.rs")
ssd_txt = open(ssd_p, encoding="utf-8").read()
for var in ("close_r", "max_r", "min_r"):
    ssd_txt = ssd_txt.replace(
        f"let {var} = Rectangle::new(",
        f"let {var}: Rectangle<i32, Logical> = Rectangle::new("
    )
open(ssd_p, "w", encoding="utf-8").write(ssd_txt)

# (C) input.rs：精準插在 PointerButton 的 `let button_state = event.state();` 之後
inp_p = os.path.join(comp_dir, "src/input.rs")
inp_txt = open(inp_p, encoding="utf-8").read()
anchor = "let button_state = event.state();"
if anchor not in inp_txt:
    print("ERROR: 找不到 anchor `let button_state = event.state();`，請貼出 input.rs 內容")
    sys.exit(1)

hook = """
                let pointer_location = pointer.current_location();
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
                                pointer.set_grab(self, grab, serial, smithay::input::pointer::Focus::Clear);
                                return;
                            }
                            crate::ssd::TitlebarHit::None => {}
                        }
                    }
                }
"""
inp_txt = inp_txt.replace(anchor, anchor + hook, 1)
open(inp_p, "w", encoding="utf-8").write(inp_txt)

# (D) 順手移除 Cargo.toml 未使用的 anyhow 警告
cargo_p = os.path.join(comp_dir, "Cargo.toml")
cargo_txt = open(cargo_p, encoding="utf-8").read().replace('anyhow = "1"\n', '')
open(cargo_p, "w", encoding="utf-8").write(cargo_txt)
print("Patched main.rs, ssd.rs, input.rs, Cargo.toml OK")
PYEOF

# 3. 交叉編譯並安裝到 overlay
cd "$COMP_DIR"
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
