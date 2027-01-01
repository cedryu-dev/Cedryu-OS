#!/usr/bin/env bash
set -euo pipefail
unset LD_LIBRARY_PATH
[ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"

IND="$HOME/dev/cedryu-independent"
BR="$IND/buildroot"
EXT="$IND/br2-external"
OVL="$IND/overlay"
COMP_DIR="$IND/rust/cedryu-comp"
REL="$IND/releases/v0.4.1-cedryu-comp-input-blur"
SYSROOT="$BR/output/host/x86_64-buildroot-linux-gnu/sysroot"
CC_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc"
AR_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc-ar"
STRIP_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-strip"
PKGCONF="$BR/output/host/bin/pkgconf"

SMITHAY_REV="$(python3 - "$COMP_DIR/Cargo.toml" "$COMP_DIR/Cargo.lock" <<'PYEOF'
import sys, re, os
for p in sys.argv[1:]:
    if not os.path.exists(p):
        continue
    txt = open(p, encoding="utf-8", errors="ignore").read()
    if p.endswith("Cargo.toml"):
        m = re.search(r'\[dependencies\.smithay\][^\[]*?rev\s*=\s*"([0-9a-f]+)"', txt, re.S)
        if m:
            print(m.group(1)[:7])
            break
    else:
        m = re.search(r'name\s*=\s*"smithay".*?source\s*=\s*"git\+[^"#]+#([0-9a-f]+)"', txt, re.S)
        if m:
            print(m.group(1)[:7])
            break
PYEOF
)"
SMITHAY_CHECKOUT="$(find "$HOME/.cargo/git/checkouts" -maxdepth 3 -type d -name "${SMITHAY_REV:-0bb29c0}*" 2>/dev/null | head -n1 || true)"
if [ -z "${SMITHAY_CHECKOUT:-}" ] || [ ! -d "${SMITHAY_CHECKOUT}/src" ]; then
  SMITHAY_CHECKOUT="$(find "$HOME/.cargo/git/checkouts" -maxdepth 4 -type d -name smallvil -exec dirname {} \; | sort | tail -n1)"
fi
echo "Using Smithay checkout: $SMITHAY_CHECKOUT"

python3 - "$SMITHAY_CHECKOUT" "$COMP_DIR" <<'PYEOF'
import sys, os, re

checkout, comp_dir = sys.argv[1], sys.argv[2]

# 0. 偵測 0bb29c0 的 modified_sym() 回傳型別 (Keysym.raw() vs u32)
kbd_mod_p = os.path.join(checkout, "src/input/keyboard/mod.rs")
kbd_txt = open(kbd_mod_p, encoding="utf-8", errors="ignore").read() if os.path.exists(kbd_mod_p) else ""
m_sym = re.search(r"pub fn modified_sym\([^)]*\)\s*->\s*([A-Za-z0-9_:]+)", kbd_txt)
sym_ret = m_sym.group(1) if m_sym else "Keysym"
sym_expr = "keysym.modified_sym()" if sym_ret == "u32" else "keysym.modified_sym().raw()"
print(f"Detected modified_sym() -> {sym_ret}, using: {sym_expr}")

# 1. 修補 src/state.rs：加入 blur_enabled（支援 Alt+B 即時開關毛玻璃）與 layer_surface_under()
state_p = os.path.join(comp_dir, "src/state.rs")
st = open(state_p, encoding="utf-8").read()

if "pub blur_enabled: bool," not in st:
    st = st.replace(
        "pub minimized_windows: Vec<crate::ssd::MinimizedEntry>,",
        "pub minimized_windows: Vec<crate::ssd::MinimizedEntry>,\n    pub blur_enabled: bool,",
        1,
    )
    st = st.replace(
        "minimized_windows: Vec::new(),",
        "minimized_windows: Vec::new(),\n            blur_enabled: std::env::var(\"CEDRYU_BLUR\").map(|v| v != \"0\").unwrap_or(true),",
        1,
    )
    print("FIXED src/state.rs (added blur_enabled)")
else:
    print("SKIP  src/state.rs (blur_enabled already present)")

if "pub fn layer_surface_under(" not in st:
    anchor = "pub fn surface_under(&self, pos: Point<f64, Logical>) -> Option<(WlSurface, Point<f64, Logical>)> {"
    if anchor in st:
        helper = (
            "pub fn layer_surface_under(&self, pos: Point<f64, Logical>) -> Option<(WlSurface, Point<f64, Logical>)> {\n"
            "        if let Some(output) = self.space.outputs().next() {\n"
            "            let map = smithay::desktop::layer_map_for_output(output);\n"
            "            for target in [\n"
            "                smithay::wayland::shell::wlr_layer::Layer::Overlay,\n"
            "                smithay::wayland::shell::wlr_layer::Layer::Top,\n"
            "            ] {\n"
            "                if let Some(layer) = map.layer_under(target, pos) {\n"
            "                    if let Some(geo) = map.layer_geometry(layer) {\n"
            "                        if let Some((surf, loc)) = layer.surface_under(\n"
            "                            pos - geo.loc.to_f64(),\n"
            "                            smithay::desktop::WindowSurfaceType::ALL,\n"
            "                        ) {\n"
            "                            return Some((surf, (loc + geo.loc).to_f64()));\n"
            "                        }\n"
            "                    }\n"
            "                }\n"
            "            }\n"
            "        }\n"
            "        None\n"
            "    }\n\n    "
        )
        st = st.replace(anchor, helper + anchor, 1)
        print("FIXED src/state.rs (added layer_surface_under)")
open(state_p, "w", encoding="utf-8").write(st)

# 2. 修補 src/input.rs：補上快捷鍵、相對滑鼠移動 PointerMotion、與頂列/Dock/Spotlight 優先點擊轉送
inp_p = os.path.join(comp_dir, "src/input.rs")
it = open(inp_p, encoding="utf-8").read()

if "KeyState" not in it:
    it = it.replace("KeyboardKeyEvent,", "KeyState, KeyboardKeyEvent,", 1)
if "PointerMotionEvent" not in it:
    it = it.replace("PointerButtonEvent,", "PointerButtonEvent, PointerMotionEvent,", 1)

if "CEDRYU_KEYBINDS" not in it:
    kbd_pat = re.compile(
        r"self\.seat\.get_keyboard\(\)\.unwrap\(\)\.input::<[^;]+FilterResult::Forward,?\s*\);",
        re.S,
    )
    kbd_repl = f"""// CEDRYU_KEYBINDS
                let key_state = event.state();
                let action: Option<&'static str> = self.seat.get_keyboard().unwrap().input(
                    self,
                    event.key_code(),
                    key_state,
                    serial,
                    time,
                    |_, modifiers, keysym| {{
                        if key_state == KeyState::Pressed {{
                            let raw: u32 = {sym_expr};
                            let mod_main = modifiers.alt || modifiers.logo;
                            match raw {{
                                0x0020 if mod_main => return FilterResult::Intercept("launcher"),
                                0xff0d if mod_main => return FilterResult::Intercept("term"),
                                0x0063 | 0x0043 if modifiers.alt => return FilterResult::Intercept("panel"),
                                0x0071 | 0x0051 | 0xffc1 if modifiers.alt => return FilterResult::Intercept("close"),
                                0x006d | 0x004d if modifiers.alt && !modifiers.shift => return FilterResult::Intercept("min"),
                                0x006d | 0x004d if modifiers.alt && modifiers.shift => return FilterResult::Intercept("restore"),
                                0xff09 if modifiers.alt => return FilterResult::Intercept("cycle"),
                                0x0062 | 0x0042 if modifiers.alt => return FilterResult::Intercept("toggle_blur"),
                                0x0065 | 0x0045 if mod_main && modifiers.shift => return FilterResult::Intercept("quit"),
                                _ => {{}}
                            }}
                        }}
                        FilterResult::Forward
                    }},
                );
                if let Some(act) = action {{
                    match act {{
                        "launcher" => {{
                            let _ = std::process::Command::new("/usr/bin/cedryu-launcher").spawn();
                        }}
                        "term" => {{
                            let _ = std::process::Command::new("foot").spawn();
                        }}
                        "panel" => {{
                            let _ = std::process::Command::new("foot")
                                .args(["--app-id=cedryu-panel", "-T", "Cedryu Control Center", "/usr/bin/cedryu-panel"])
                                .spawn();
                        }}
                        "close" => {{
                            if let Some(win) = self.space.elements().next_back().cloned() {{
                                if let Some(t) = win.toplevel() {{
                                    t.send_close();
                                }}
                            }}
                        }}
                        "min" => {{
                            if let Some(win) = self.space.elements().next_back().cloned() {{
                                self.minimize_window(win);
                            }}
                        }}
                        "restore" => self.restore_last_minimized(),
                        "cycle" => {{
                            if !self.minimized_windows.is_empty() {{
                                self.restore_last_minimized();
                            }} else if let Some(win) = self.space.elements().next().cloned() {{
                                self.space.raise_element(&win, true);
                                if let Some(surf) = win.toplevel().map(|t| t.wl_surface().clone()) {{
                                    if let Some(kbd) = self.seat.get_keyboard() {{
                                        kbd.set_focus(self, Some(surf), SERIAL_COUNTER.next_serial());
                                    }}
                                }}
                            }}
                        }}
                        "toggle_blur" => {{
                            self.blur_enabled = !self.blur_enabled;
                            tracing::info!("Cedryu live toggle blur_enabled={{}}", self.blur_enabled);
                        }}
                        "quit" => self.loop_signal.stop(),
                        _ => {{}}
                    }}
                }}"""
    it_new, cnt = kbd_pat.subn(kbd_repl, it, count=1)
    if cnt != 1:
        print("ERROR: src/input.rs Keyboard pattern not matched!")
        sys.exit(1)
    it = it_new
    print("FIXED src/input.rs (added CEDRYU_KEYBINDS)")
else:
    print("SKIP  src/input.rs (CEDRYU_KEYBINDS already present)")

old_rel = "InputEvent::PointerMotion { .. } => {}"
new_rel = """InputEvent::PointerMotion { event, .. } => {
                let output = self.space.outputs().next().cloned();
                let pointer = self.seat.get_pointer().unwrap();
                let delta: smithay::utils::Point<f64, smithay::utils::Logical> =
                    (event.delta_x(), event.delta_y()).into();
                let mut pos = pointer.current_location() + delta;
                if let Some(out) = output {
                    if let Some(geo) = self.space.output_geometry(&out) {
                        pos.x = pos.x.clamp(0.0, (geo.size.w - 1).max(1) as f64);
                        pos.y = pos.y.clamp(0.0, (geo.size.h - 1).max(1) as f64);
                    }
                }
                let serial = SERIAL_COUNTER.next_serial();
                let under = self.surface_under(pos);
                pointer.motion(
                    self,
                    under,
                    &MotionEvent {
                        location: pos,
                        serial,
                        time: Event::time(&event),
                    },
                );
                pointer.frame(self);
            }"""
if old_rel in it:
    it = it.replace(old_rel, new_rel, 1)
    print("FIXED src/input.rs (implemented relative PointerMotion)")
else:
    print("SKIP  src/input.rs (PointerMotion already implemented)")

if "CEDRYU_LAYER_CLICK" not in it:
    pb_anchor = "let pointer_location = pointer.current_location();"
    if pb_anchor in it:
        layer_click = """let pointer_location = pointer.current_location();
                // CEDRYU_LAYER_CLICK: 優先將點擊送給 Overlay (Spotlight) 或 Top (頂列/懸浮 Dock)
                if let Some((surf, loc)) = self.layer_surface_under(pointer_location) {
                    pointer.motion(
                        self,
                        Some((surf, loc)),
                        &MotionEvent {
                            location: pointer_location,
                            serial,
                            time: Event::time(&event),
                        },
                    );
                    pointer.button(
                        self,
                        &ButtonEvent {
                            button,
                            state: button_state,
                            serial,
                            time: Event::time(&event),
                        },
                    );
                    pointer.frame(self);
                    return;
                }"""
        it = it.replace(pb_anchor, layer_click, 1)
        print("FIXED src/input.rs (added CEDRYU_LAYER_CLICK for Dock/Topbar/Spotlight)")
else:
    print("SKIP  src/input.rs (CEDRYU_LAYER_CLICK already present)")

open(inp_p, "w", encoding="utf-8").write(it)

# 3. 修補 src/blur.rs：完整 GL 狀態保護 + Flush + FBO/GL 錯誤日誌
blur_p = os.path.join(comp_dir, "src/blur.rs")
bt = open(blur_p, encoding="utf-8").read()
if "cedryu_blur_diag_logged" not in bt:
    old_guard = """struct GlStateGuard {
    fbo: ffi::types::GLint,
    viewport: [ffi::types::GLint; 4],
    program: ffi::types::GLint,
    array_buf: ffi::types::GLint,
    active_tex: ffi::types::GLint,
    tex_2d: ffi::types::GLint,
    blend_on: bool,
    scissor_on: bool,
    depth_on: bool,
    cull_on: bool,
}"""
    new_guard = """struct GlStateGuard {
    fbo: ffi::types::GLint,
    viewport: [ffi::types::GLint; 4],
    program: ffi::types::GLint,
    array_buf: ffi::types::GLint,
    active_tex: ffi::types::GLint,
    tex_2d: ffi::types::GLint,
    blend_src_rgb: ffi::types::GLint,
    blend_dst_rgb: ffi::types::GLint,
    blend_src_a: ffi::types::GLint,
    blend_dst_a: ffi::types::GLint,
    color_mask: [ffi::types::GLboolean; 4],
    blend_on: bool,
    scissor_on: bool,
    depth_on: bool,
    cull_on: bool,
    stencil_on: bool,
}"""
    if old_guard in bt:
        bt = bt.replace(old_guard, new_guard, 1)
        bt = bt.replace(
            """        gl.GetIntegerv(ffi::TEXTURE_BINDING_2D, &mut tex_2d);
        Self {
            fbo,
            viewport,
            program,
            array_buf,
            active_tex,
            tex_2d,
            blend_on: gl.IsEnabled(ffi::BLEND) != 0,
            scissor_on: gl.IsEnabled(ffi::SCISSOR_TEST) != 0,
            depth_on: gl.IsEnabled(ffi::DEPTH_TEST) != 0,
            cull_on: gl.IsEnabled(ffi::CULL_FACE) != 0,
        }""",
            """        gl.GetIntegerv(ffi::TEXTURE_BINDING_2D, &mut tex_2d);
        let mut blend_src_rgb = 0;
        let mut blend_dst_rgb = 0;
        let mut blend_src_a = 0;
        let mut blend_dst_a = 0;
        let mut color_mask = [ffi::TRUE; 4];
        gl.GetIntegerv(ffi::BLEND_SRC_RGB, &mut blend_src_rgb);
        gl.GetIntegerv(ffi::BLEND_DST_RGB, &mut blend_dst_rgb);
        gl.GetIntegerv(ffi::BLEND_SRC_ALPHA, &mut blend_src_a);
        gl.GetIntegerv(ffi::BLEND_DST_ALPHA, &mut blend_dst_a);
        gl.GetBooleanv(ffi::COLOR_WRITEMASK, color_mask.as_mut_ptr());
        let state = Self {
            fbo,
            viewport,
            program,
            array_buf,
            active_tex,
            tex_2d,
            blend_src_rgb,
            blend_dst_rgb,
            blend_src_a,
            blend_dst_a,
            color_mask,
            blend_on: gl.IsEnabled(ffi::BLEND) != 0,
            scissor_on: gl.IsEnabled(ffi::SCISSOR_TEST) != 0,
            depth_on: gl.IsEnabled(ffi::DEPTH_TEST) != 0,
            cull_on: gl.IsEnabled(ffi::CULL_FACE) != 0,
            stencil_on: gl.IsEnabled(ffi::STENCIL_TEST) != 0,
        };
        gl.ColorMask(ffi::TRUE, ffi::TRUE, ffi::TRUE, ffi::TRUE);
        gl.Disable(ffi::STENCIL_TEST);
        gl.Disable(ffi::SCISSOR_TEST);
        gl.Disable(ffi::DEPTH_TEST);
        gl.Disable(ffi::CULL_FACE);
        state""",
            1,
        )
        bt = bt.replace(
            """        if self.cull_on { gl.Enable(ffi::CULL_FACE); } else { gl.Disable(ffi::CULL_FACE); }
    }""",
            """        gl.BlendFuncSeparate(
            self.blend_src_rgb as ffi::types::GLenum,
            self.blend_dst_rgb as ffi::types::GLenum,
            self.blend_src_a as ffi::types::GLenum,
            self.blend_dst_a as ffi::types::GLenum,
        );
        gl.ColorMask(self.color_mask[0], self.color_mask[1], self.color_mask[2], self.color_mask[3]);
        if self.cull_on { gl.Enable(ffi::CULL_FACE); } else { gl.Disable(ffi::CULL_FACE); }
        if self.stencil_on { gl.Enable(ffi::STENCIL_TEST); } else { gl.Disable(ffi::STENCIL_TEST); }
    }""",
            1,
        )
        bt = bt.replace(
            "        let _ = frame.finish();\n        Ok(())",
            "        let _ = frame.finish().map_err(|e| format!(\"finish offscreen failed: {e:?}\"))?;\n        let _ = renderer.with_context(|gl| unsafe { gl.Flush(); });\n        Ok(())",
            1,
        )
        bt = bt.replace(
            """        renderer
            .with_context(|gl| unsafe {
                let guard = GlStateGuard::save(gl);
                Self::run_kawase(gl, p, &self.mip_tex, &self.mip_sizes, bg_id, self.blur_bg_tex, offset);""",
            """        let _fbo_st_res = renderer
            .with_context(|gl| unsafe {
                let guard = GlStateGuard::save(gl);
                Self::run_kawase(gl, p, &self.mip_tex, &self.mip_sizes, bg_id, self.blur_bg_tex, offset);""",
            1,
        )
        bt = bt.replace(
            """                gl.DrawArrays(ffi::TRIANGLES, 0, 6);
                guard.restore(gl);
            })
            .map_err(|e| format!("bg blur pass failed: {e:?}"))?;""",
            """                let fbo_st = gl.CheckFramebufferStatus(ffi::FRAMEBUFFER);
                gl.DrawArrays(ffi::TRIANGLES, 0, 6);
                let gl_err = gl.GetError();
                gl.Flush();
                guard.restore(gl);
                (fbo_st, gl_err)
            })
            .map_err(|e| format!("bg blur pass failed: {e:?}"))?;
        let _cedryu_blur_diag_logged = ();
        static DIAG_COUNT: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
        let dc = DIAG_COUNT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        if dc < 3 || dc % 120 == 0 {
            tracing::info!(
                "blur diag frame={dc}: size={}x{} bg_id={bg_id} final_id={final_id} layer_id={layer_id} fbo_status=0x{:x} gl_err=0x{:x} bg_elems={}",
                w, h, _fbo_st_res.0, _fbo_st_res.1, bg_elems.len()
            );
        }
        if _fbo_st_res.0 != ffi::FRAMEBUFFER_COMPLETE {
            return Err(format!("final_tex FBO incomplete: 0x{:x}", _fbo_st_res.0));
        }""",
            1,
        )
        open(blur_p, "w", encoding="utf-8").write(bt)
        print("FIXED src/blur.rs (full GlStateGuard + Flush + FBO/GL error diagnostics)")
else:
    print("SKIP  src/blur.rs (diagnostics already present)")

# 4. 修補 src/udev.rs 與 src/winit.rs：接入 state.blur_enabled（Alt+B 即時切換）並印出錯誤
udev_p = os.path.join(comp_dir, "src/udev.rs")
ut = open(udev_p, encoding="utf-8").read()
if "state.blur_enabled && blur.is_active()" not in ut:
    ut = ut.replace("if blur.is_active() {", "if state.blur_enabled && blur.is_active() {", 1)
if "blur.render_scene failed, falling back" not in ut:
    ut = ut.replace(
        "blur.render_scene(state, &mut renderer, &out_for_timer, Scale::from(1.0), out_sz).ok()",
        """match blur.render_scene(state, &mut renderer, &out_for_timer, Scale::from(1.0), out_sz) {
                    Ok(t) => Some(t),
                    Err(e) => {
                        tracing::warn!("blur.render_scene failed, falling back: {e}");
                        None
                    }
                }""",
        1,
    )
    ut = ut.replace(
        "                    &buf,\n                    None,\n                    None,\n                    None,\n                    Kind::Unspecified,",
        "                    &buf,\n                    Some(1.0),\n                    None,\n                    None,\n                    Kind::Unspecified,",
        1,
    )
open(udev_p, "w", encoding="utf-8").write(ut)
print("FIXED src/udev.rs (wired state.blur_enabled + error logging)")

winit_p = os.path.join(comp_dir, "src/winit.rs")
wt = open(winit_p, encoding="utf-8").read()
if "state.blur_enabled && blur.is_active()" not in wt and "if blur.is_active() {" in wt:
    wt = wt.replace("if blur.is_active() {", "if state.blur_enabled && blur.is_active() {", 1)
    open(winit_p, "w", encoding="utf-8").write(wt)
    print("FIXED src/winit.rs (wired state.blur_enabled)")
PYEOF

# 5. 交叉編譯並打包進 rootfs.erofs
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

cd "$BR"
make BR2_EXTERNAL="$EXT"
IMG="$BR/output/images/rootfs.erofs"
FSCK_EROFS="$(command -v fsck.erofs || find "$BR/output/host" -maxdepth 2 -name fsck.erofs -type f 2>/dev/null | head -n1 || true)"
if [ -n "$FSCK_EROFS" ]; then
  "$FSCK_EROFS" "$IMG" && echo "EROFS CHECK OK"
fi
mkdir -p "$REL"
cp -f "$IMG" "$REL/"
tar --exclude='target' -czf "$REL/cedryu-comp-src.tar.gz" -C "$IND/rust" cedryu-comp
ls -lh --time-style=full-iso "$OVL/usr/bin/cedryu-comp" "$IMG" "$REL/rootfs.erofs"
echo "CEDRYU-COMP INPUT + LAYER CLICK + LIVE BLUR TOGGLE BUILT OK"
