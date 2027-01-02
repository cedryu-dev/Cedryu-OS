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
REL="$IND/releases/v0.4.4-cedryu-comp-blur-clean"
SYSROOT="$BR/output/host/x86_64-buildroot-linux-gnu/sysroot"
CC_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc"
AR_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc-ar"
STRIP_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-strip"
PKGCONF="$BR/output/host/bin/pkgconf"

echo "IND=$IND"
echo "BR=$BR"
test -x "$CC_TARGET" || { echo "ERROR: 找不到交叉編譯器 $CC_TARGET"; exit 1; }

# 0. 備份目前確認正常顯示毛玻璃的原始碼
BAK="$IND/releases/v0.4.3-working-src-bak"
mkdir -p "$BAK"
cp -a "$COMP_DIR/src" "$BAK/" 2>/dev/null || true

# 1. 移除 src/blur.rs 與 src/udev.rs 的臨時診斷 probe
python3 - "$COMP_DIR" <<'PYEOF'
import sys, os, re

comp_dir = sys.argv[1]

# --- A. 清理 src/blur.rs ---
blur_p = os.path.join(comp_dir, "src/blur.rs")
bt = open(blur_p, encoding="utf-8").read()
orig_bt = bt

bt, n_fn = re.subn(
    r"\n*unsafe fn read_probe_px\(.*?\n\}\n*",
    "\n\n",
    bt,
    count=1,
    flags=re.S,
)
if n_fn:
    print("REMOVED src/blur.rs: read_probe_px()")

old_copy_tail = """                let fbo_st = gl.CheckFramebufferStatus(ffi::FRAMEBUFFER);
                gl.DrawArrays(ffi::TRIANGLES, 0, 6);
                let gl_err = gl.GetError();
                gl.Flush();
                guard.restore(gl);
                (fbo_st, gl_err)"""
new_copy_tail = """                let fbo_st = gl.CheckFramebufferStatus(ffi::FRAMEBUFFER);
                gl.DrawArrays(ffi::TRIANGLES, 0, 6);
                gl.Flush();
                guard.restore(gl);
                fbo_st"""
if old_copy_tail in bt:
    bt = bt.replace(old_copy_tail, new_copy_tail, 1)
    bt = bt.replace("let _fbo_st_res = renderer", "let fbo_st = renderer", 1)
    bt = bt.replace(
        """        if _fbo_st_res.0 != ffi::FRAMEBUFFER_COMPLETE {
            return Err(format!("final_tex FBO incomplete: 0x{:x}", _fbo_st_res.0));
        }""",
        """        if fbo_st != ffi::FRAMEBUFFER_COMPLETE {
            return Err(format!("final_tex FBO incomplete: 0x{fbo_st:x}"));
        }""",
        1,
    )
    print("CLEANED src/blur.rs: removed gl.GetError(), kept CheckFramebufferStatus + Flush")

bt, n_diag = re.subn(
    r"[ \t]*let _cedryu_blur_diag_logged = \(\);\n"
    r"[ \t]*static DIAG_COUNT:.*?\n"
    r"[ \t]*let dc = DIAG_COUNT\.fetch_add\(.*?\n"
    r"(?:[ \t]*let _cedryu_pixel_probe_v1 = \(\);\n)?"
    r"[ \t]*if dc < 3 \|\| dc % (?:120|300) == 0 \{.*?\n[ \t]*\}\n",
    "",
    bt,
    count=1,
    flags=re.S,
)
if n_diag:
    print("REMOVED src/blur.rs: DIAG_COUNT + glReadPixels probe block")

bt, n_raw = re.subn(
    r'[ \t]*if std::env::var\("CEDRYU_BLUR_RAW_BG"\).*?\n[ \t]*return Ok\(self\.bg_tex\.as_ref\(\)\.unwrap\(\)\.clone\(\)\);\n[ \t]*\}\n',
    "",
    bt,
    count=1,
    flags=re.S,
)
if n_raw:
    print("REMOVED src/blur.rs: CEDRYU_BLUR_RAW_BG bypass")

bt, n_end = re.subn(
    r"[ \t]*if dc < 3 \|\| dc % (?:120|300) == 0 \{\n"
    r"(?:[ \t]*let fbo_id = .*?\n)?"
    r"(?:[ \t]*let p_end = .*?\n.*?\n[ \t]*\}\);\n)?"
    r"[ \t]*tracing::info!\(\"blur diag END.*?\n"
    r"[ \t]*\}\n",
    "",
    bt,
    count=1,
    flags=re.S,
)
if n_end:
    print("REMOVED src/blur.rs: blur diag END probe block")

for bad in ("read_probe_px", "DIAG_COUNT", "CEDRYU_BLUR_RAW_BG", "_cedryu_pixel_probe_v1", "_cedryu_div_logged", "blur diag"):
    assert bad not in bt, f"ERROR: src/blur.rs 仍殘留 {bad}"
assert bt.count("{") == bt.count("}"), "ERROR: src/blur.rs 大括號不平衡"

if bt != orig_bt:
    open(blur_p, "w", encoding="utf-8").write(bt)
else:
    print("SKIP  src/blur.rs (already clean)")

# --- B. 清理 src/udev.rs ---
udev_p = os.path.join(comp_dir, "src/udev.rs")
ut = open(udev_p, encoding="utf-8").read()
orig_ut = ut

ut, n_udev = re.subn(
    r"[ \t]*let _cedryu_drm_probe_v1 = \(\);\n"
    r"[ \t]*static DRM_DC:.*?\n"
    r"[ \t]*let ddc = DRM_DC\.fetch_add\(.*?\n"
    r"[ \t]*match comp\.render_frame\(&mut renderer, &frame_elems, clear_color, FrameFlags::empty\(\)\) \{.*?\n"
    r"[ \t]*Err\(e\) => if ddc < 5 \|\| ddc % 300 == 0 \{ tracing::warn!\(\"drm render_frame err: \{e:\?\}\"\); \},\n"
    r"[ \t]*\}",
    """                if let Ok(res) = comp.render_frame(&mut renderer, &frame_elems, clear_color, FrameFlags::empty()) {
                    if !res.is_empty && comp.queue_frame(()).is_ok() {
                        vb_timer.set(false);
                    }
                }""",
    ut,
    count=1,
    flags=re.S,
)
if n_udev:
    print("REMOVED src/udev.rs: DRM_DC + drm blur render_frame probe")

for bad in ("_cedryu_drm_probe_v1", "DRM_DC", "drm blur render_frame"):
    assert bad not in ut, f"ERROR: src/udev.rs 仍殘留 {bad}"
assert ut.count("{") == ut.count("}"), "ERROR: src/udev.rs 大括號不平衡"

if ut != orig_ut:
    open(udev_p, "w", encoding="utf-8").write(ut)
else:
    print("SKIP  src/udev.rs (already clean)")

# 確認關鍵修復仍完整保留
st_txt = open(os.path.join(comp_dir, "src/shaders.rs"), encoding="utf-8").read()
assert "v_coords = a_pos * 0.5 + 0.5;" in st_txt, "ERROR: QUAD_VERT fix missing!"
assert "gl.DisableVertexAttribArray(1);" in bt, "ERROR: bind_quad fix missing!"
print("VERIFIED: Dual-Kawase UV fix + GlStateGuard + FBO check all intact")
PYEOF

# 2. 交叉編譯並重打包 rootfs.erofs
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
echo "CLEAN BLUR BUILD OK (v0.4.4)"
