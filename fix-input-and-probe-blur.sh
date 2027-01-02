#!/usr/bin/env bash
set -euo pipefail
unset LD_LIBRARY_PATH
[ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"

IND="$HOME/dev/Cedryu-OS"
[ -d "$IND" ] || IND="$HOME/dev/cedryu-independent"
if [ -d "$IND/buildroot-2026.11/output/host" ]; then
  BR="$IND/buildroot-2026.11"
else
  BR="$IND/buildroot"
fi
EXT="$IND/br2-external"
OVL="$IND/overlay"
COMP_DIR="$IND/rust/cedryu-comp"
REL="$IND/releases/v0.4.2-cedryu-comp-input-probe"
SYSROOT="$BR/output/host/x86_64-buildroot-linux-gnu/sysroot"
CC_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc"
AR_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc-ar"
STRIP_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-strip"
PKGCONF="$BR/output/host/bin/pkgconf"

echo "IND=$IND"
echo "BR=$BR"
test -x "$CC_TARGET" || { echo "ERROR: 找不到交叉編譯器 $CC_TARGET"; exit 1; }

python3 - "$COMP_DIR" <<'PYEOF'
import sys, os

comp_dir = sys.argv[1]

# 1. 修補 src/input.rs 的 3 個 E0502 借用衝突（"min" 與 "cycle" 分支）
inp_p = os.path.join(comp_dir, "src/input.rs")
it = open(inp_p, encoding="utf-8").read()

old_min = """                        "min" => {
                            if let Some(win) = self.space.elements().next_back().cloned() {
                                self.minimize_window(win);
                            }
                        }"""
new_min = """                        "min" => {
                            let win = self.space.elements().next_back().cloned();
                            if let Some(win) = win {
                                self.minimize_window(win);
                            }
                        }"""

old_cycle = """                        "cycle" => {
                            if !self.minimized_windows.is_empty() {
                                self.restore_last_minimized();
                            } else if let Some(win) = self.space.elements().next().cloned() {
                                self.space.raise_element(&win, true);
                                if let Some(surf) = win.toplevel().map(|t| t.wl_surface().clone()) {
                                    if let Some(kbd) = self.seat.get_keyboard() {
                                        kbd.set_focus(self, Some(surf), SERIAL_COUNTER.next_serial());
                                    }
                                }
                            }
                        }"""
new_cycle = """                        "cycle" => {
                            if !self.minimized_windows.is_empty() {
                                self.restore_last_minimized();
                            } else {
                                let win = self.space.elements().next().cloned();
                                if let Some(win) = win {
                                    self.space.raise_element(&win, true);
                                    if let Some(surf) = win.toplevel().map(|t| t.wl_surface().clone()) {
                                        if let Some(kbd) = self.seat.get_keyboard() {
                                            kbd.set_focus(self, Some(surf), SERIAL_COUNTER.next_serial());
                                        }
                                    }
                                }
                            }
                        }"""

changed_inp = False
if old_min in it:
    it = it.replace(old_min, new_min, 1)
    changed_inp = True
    print("FIXED src/input.rs (min E0502)")
elif new_min in it:
    print("SKIP  src/input.rs (min already fixed)")
else:
    print("WARN  src/input.rs: min block not matched (check CEDRYU_KEYBINDS)")

if old_cycle in it:
    it = it.replace(old_cycle, new_cycle, 1)
    changed_inp = True
    print("FIXED src/input.rs (cycle E0502)")
elif new_cycle in it:
    print("SKIP  src/input.rs (cycle already fixed)")
else:
    print("WARN  src/input.rs: cycle block not matched (check CEDRYU_KEYBINDS)")

if changed_inp:
    open(inp_p, "w", encoding="utf-8").write(it)

# 2. src/blur.rs: 加入 glReadPixels RGBA 採樣與 CEDRYU_BLUR_RAW_BG=1 旁路測試
blur_p = os.path.join(comp_dir, "src/blur.rs")
bt = open(blur_p, encoding="utf-8").read()

if "cedryu_pixel_probe_v1" not in bt:
    helper = """
unsafe fn read_probe_px(
    gl: &ffi::Gles2,
    fbo: ffi::types::GLuint,
    tex: ffi::types::GLuint,
    w: i32,
    h: i32,
) -> (ffi::types::GLenum, [u8; 4], [u8; 4]) {
    gl.BindFramebuffer(ffi::FRAMEBUFFER, fbo);
    gl.FramebufferTexture2D(ffi::FRAMEBUFFER, ffi::COLOR_ATTACHMENT0, ffi::TEXTURE_2D, tex, 0);
    let st = gl.CheckFramebufferStatus(ffi::FRAMEBUFFER);
    let mut px_c = [0u8; 4];
    let mut px_tl = [0u8; 4];
    if st == ffi::FRAMEBUFFER_COMPLETE {
        gl.ReadPixels((w / 2).max(0), (h / 2).max(0), 1, 1, ffi::RGBA, ffi::UNSIGNED_BYTE, px_c.as_mut_ptr() as *mut _);
        gl.ReadPixels(2.min(w - 1).max(0), 2.min(h - 1).max(0), 1, 1, ffi::RGBA, ffi::UNSIGNED_BYTE, px_tl.as_mut_ptr() as *mut _);
    }
    (st, px_c, px_tl)
}
"""
    anchor = "unsafe fn alloc_tex("
    assert anchor in bt, "alloc_tex anchor not found in src/blur.rs"
    bt = bt.replace(anchor, helper + "\n" + anchor, 1)

    old_diag = """        if dc < 3 || dc % 120 == 0 {
            tracing::info!(
                "blur diag frame={dc}: size={}x{} bg_id={bg_id} final_id={final_id} layer_id={layer_id} fbo_status=0x{:x} gl_err=0x{:x} bg_elems={}",
                w, h, _fbo_st_res.0, _fbo_st_res.1, bg_elems.len()
            );
        }"""
    new_diag = """        let _cedryu_pixel_probe_v1 = ();
        if dc < 3 || dc % 300 == 0 {
            let (bw, bh) = self.mip_sizes[0];
            let blur_bg_id = self.blur_bg_tex;
            let probe = renderer.with_context(|gl| unsafe {
                let guard = GlStateGuard::save(gl);
                let p_bg = read_probe_px(gl, p.fbo, bg_id, w, h);
                let p_blur = read_probe_px(gl, p.fbo, blur_bg_id, bw, bh);
                let p_fin1 = read_probe_px(gl, p.fbo, final_id, w, h);
                let err_p = gl.GetError();
                guard.restore(gl);
                (p_bg, p_blur, p_fin1, err_p)
            });
            tracing::info!(
                "blur diag frame={dc}: size={}x{} bg_id={bg_id} final_id={final_id} layer_id={layer_id} fbo_status=0x{:x} gl_err=0x{:x} bg_elems={} probe={:?}",
                w, h, _fbo_st_res.0, _fbo_st_res.1, bg_elems.len(), probe
            );
        }
        if std::env::var("CEDRYU_BLUR_RAW_BG").map(|v| v == "1").unwrap_or(false) {
            return Ok(self.bg_tex.as_ref().unwrap().clone());
        }"""
    assert old_diag in bt, "old_diag anchor not found in src/blur.rs"
    bt = bt.replace(old_diag, new_diag, 1)

    old_ret = "        Ok(self.final_tex.as_ref().unwrap().clone())"
    new_ret = """        if dc < 3 || dc % 300 == 0 {
            let fbo_id = self.progs.as_ref().unwrap().fbo;
            let p_end = renderer.with_context(|gl| unsafe {
                let guard = GlStateGuard::save(gl);
                let r = read_probe_px(gl, fbo_id, final_id, w, h);
                guard.restore(gl);
                r
            });
            tracing::info!("blur diag END frame={dc}: final_px={:?}", p_end);
        }
        Ok(self.final_tex.as_ref().unwrap().clone())"""
    assert old_ret in bt, "old_ret anchor not found in src/blur.rs"
    bt = bt.replace(old_ret, new_ret, 1)

    open(blur_p, "w", encoding="utf-8").write(bt)
    print("FIXED src/blur.rs (added RGBA probe + CEDRYU_BLUR_RAW_BG=1 bypass)")
else:
    print("SKIP  src/blur.rs (pixel probe already present)")

# 3. src/udev.rs: 記錄 comp.render_frame / queue_frame 回傳狀態
udev_p = os.path.join(comp_dir, "src/udev.rs")
ut = open(udev_p, encoding="utf-8").read()
if "cedryu_drm_probe_v1" not in ut:
    old_rf = """                if let Ok(res) = comp.render_frame(&mut renderer, &frame_elems, clear_color, FrameFlags::empty()) {
                    if !res.is_empty && comp.queue_frame(()).is_ok() {
                        vb_timer.set(false);
                    }
                }"""
    new_rf = """                let _cedryu_drm_probe_v1 = ();
                static DRM_DC: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
                let ddc = DRM_DC.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                match comp.render_frame(&mut renderer, &frame_elems, clear_color, FrameFlags::empty()) {
                    Ok(res) => {
                        if ddc < 3 || ddc % 300 == 0 {
                            tracing::info!("drm blur render_frame[{ddc}]: is_empty={} elems={}", res.is_empty, frame_elems.len());
                        }
                        if !res.is_empty {
                            match comp.queue_frame(()) {
                                Ok(_) => vb_timer.set(false),
                                Err(e) => if ddc < 5 || ddc % 300 == 0 { tracing::warn!("drm queue_frame err: {e:?}"); },
                            }
                        }
                    }
                    Err(e) => if ddc < 5 || ddc % 300 == 0 { tracing::warn!("drm render_frame err: {e:?}"); },
                }"""
    if old_rf in ut:
        ut = ut.replace(old_rf, new_rf, 1)
        open(udev_p, "w", encoding="utf-8").write(ut)
        print("FIXED src/udev.rs (added drm render_frame / queue_frame logging)")
    else:
        print("WARN  src/udev.rs: render_frame block differed, skipping udev probe")
else:
    print("SKIP  src/udev.rs (drm probe already present)")
PYEOF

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
mkdir -p "$REL"
cp -f "$IMG" "$REL/"
tar --exclude='target' -czf "$REL/cedryu-comp-src.tar.gz" -C "$IND/rust" cedryu-comp
ls -lh --time-style=full-iso "$OVL/usr/bin/cedryu-comp" "$IMG"
echo "INPUT FIX + BLUR PIXEL PROBE BUILD OK"
