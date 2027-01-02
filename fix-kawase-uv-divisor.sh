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
REL="$IND/releases/v0.4.3-cedryu-comp-blur-fixed"
SYSROOT="$BR/output/host/x86_64-buildroot-linux-gnu/sysroot"
CC_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc"
AR_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc-ar"
STRIP_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-strip"
PKGCONF="$BR/output/host/bin/pkgconf"

echo "IND=$IND"
echo "BR=$BR"
test -x "$CC_TARGET" || { echo "ERROR: 找不到交叉編譯器 $CC_TARGET"; exit 1; }

python3 - "$COMP_DIR" <<'PYEOF'
import sys, os, glob, re

comp_dir = sys.argv[1]

# 0. 檢查 Smithay 原始碼的 VertexAttribDivisor 呼叫，並檢查 gl_bindings.rs 是否匯出相關符號
gles_files = glob.glob(os.path.expanduser("~/.cargo/git/checkouts/smithay-*/0bb29c0/src/backend/renderer/gles/mod.rs"))
if not gles_files:
    gles_files = glob.glob(os.path.expanduser("~/.cargo/git/checkouts/smithay-*/*/src/backend/renderer/gles/mod.rs"))
if gles_files:
    gt = open(gles_files[0], encoding="utf-8", errors="ignore").read()
    hits = [ln.strip() for ln in gt.splitlines() if "VertexAttribDivisor" in ln][:8]
    print(f"Smithay VertexAttribDivisor refs ({len(hits)}):")
    for h in hits:
        print("  ", h)

bindings = glob.glob(os.path.join(comp_dir, "target/x86_64-unknown-linux-gnu/release/build/smithay-*/out/gl_bindings.rs"))
has_div_all = False
if bindings:
    bt_bind = open(bindings[0], encoding="utf-8", errors="ignore").read()
    has_div_fn = bool(re.search(r"pub fn VertexAttribDivisor\b", bt_bind))
    has_div_const = bool(re.search(r"pub const VERTEX_ATTRIB_ARRAY_DIVISOR\b", bt_bind))
    has_get_va = bool(re.search(r"pub fn GetVertexAttribiv\b", bt_bind))
    has_div_all = has_div_fn and has_div_const and has_get_va
    print(f"ffi::Gles2 symbols: VertexAttribDivisor={has_div_fn}, DIVISOR_CONST={has_div_const}, GetVertexAttribiv={has_get_va}")
else:
    print("gl_bindings.rs not found; skipping optional divisor guard")

# 1. 修補 src/shaders.rs：移除 QUAD_VERT 的 a_uv (attr 1)，直接由 a_pos 算出 v_coords
shaders_p = os.path.join(comp_dir, "src/shaders.rs")
st = open(shaders_p, encoding="utf-8").read()
old_qv = """pub const QUAD_VERT: &str = r#"
attribute vec2 a_pos;
attribute vec2 a_uv;
varying vec2 v_coords;

void main() {
    v_coords = a_uv;
    gl_Position = vec4(a_pos, 0.0, 1.0);
}
"#;"""
new_qv = """pub const QUAD_VERT: &str = r#"
attribute vec2 a_pos;
varying vec2 v_coords;

void main() {
    v_coords = a_pos * 0.5 + 0.5;
    gl_Position = vec4(a_pos, 0.0, 1.0);
}
"#;"""
if old_qv in st:
    st = st.replace(old_qv, new_qv, 1)
    open(shaders_p, "w", encoding="utf-8").write(st)
    print("FIXED src/shaders.rs (QUAD_VERT: v_coords = a_pos * 0.5 + 0.5)")
elif "v_coords = a_pos * 0.5 + 0.5;" in st:
    print("SKIP  src/shaders.rs (QUAD_VERT already fixed)")
else:
    print("ERROR: 找不到 src/shaders.rs 中的 QUAD_VERT")
    sys.exit(1)

# 2. 修補 src/blur.rs：只綁定 a_pos (location 0)，停用 attr 1，並視符號可用性保存/重設 divisor
blur_p = os.path.join(comp_dir, "src/blur.rs")
bt = open(blur_p, encoding="utf-8").read()

old_link = """    let a_pos = CString::new("a_pos").unwrap();
    let a_uv = CString::new("a_uv").unwrap();
    gl.BindAttribLocation(prog, 0, a_pos.as_ptr());
    gl.BindAttribLocation(prog, 1, a_uv.as_ptr());"""
new_link = """    let a_pos = CString::new("a_pos").unwrap();
    gl.BindAttribLocation(prog, 0, a_pos.as_ptr());"""
if old_link in bt:
    bt = bt.replace(old_link, new_link, 1)
    print("FIXED src/blur.rs (link_program binds only a_pos at loc 0)")
elif new_link in bt:
    print("SKIP  src/blur.rs (link_program already updated)")
else:
    print("WARN  src/blur.rs: link_program block differed")

old_bq = """    unsafe fn bind_quad(gl: &ffi::Gles2, vbo: ffi::types::GLuint) {
        gl.BindBuffer(ffi::ARRAY_BUFFER, vbo);
        let stride = (4 * std::mem::size_of::<f32>()) as i32;
        gl.EnableVertexAttribArray(0);
        gl.VertexAttribPointer(0, 2, ffi::FLOAT, ffi::FALSE, stride, std::ptr::null());
        gl.EnableVertexAttribArray(1);
        gl.VertexAttribPointer(
            1,
            2,
            ffi::FLOAT,
            ffi::FALSE,
            stride,
            (2 * std::mem::size_of::<f32>()) as *const _,
        );
    }"""
div_line = "        gl.VertexAttribDivisor(0, 0);\n        gl.VertexAttribDivisor(1, 0);\n" if has_div_all else ""
new_bq = (
    "    unsafe fn bind_quad(gl: &ffi::Gles2, vbo: ffi::types::GLuint) {\n"
    "        gl.BindBuffer(ffi::ARRAY_BUFFER, vbo);\n"
    "        let stride = (4 * std::mem::size_of::<f32>()) as i32;\n"
    "        gl.EnableVertexAttribArray(0);\n"
    "        gl.DisableVertexAttribArray(1);\n"
    + div_line
    + "        gl.VertexAttribPointer(0, 2, ffi::FLOAT, ffi::FALSE, stride, std::ptr::null());\n"
    "    }"
)
if old_bq in bt:
    bt = bt.replace(old_bq, new_bq, 1)
    print(f"FIXED src/blur.rs (bind_quad uses only a_pos loc 0, divisor_guard={has_div_all})")
elif "gl.DisableVertexAttribArray(1);" in bt and "gl.VertexAttribPointer(0, 2, ffi::FLOAT, ffi::FALSE, stride, std::ptr::null());" in bt:
    print("SKIP  src/blur.rs (bind_quad already updated)")
else:
    print("ERROR: 找不到 src/blur.rs 中的 bind_quad")
    sys.exit(1)

if has_div_all and "attr0_div:" not in bt:
    old_g_end = "    stencil_on: bool,\n}"
    new_g_end = "    attr0_div: ffi::types::GLint,\n    attr1_div: ffi::types::GLint,\n    stencil_on: bool,\n}"
    old_s_end = "        let mut color_mask = [ffi::TRUE; 4];"
    new_s_end = (
        "        let mut color_mask = [ffi::TRUE; 4];\n"
        "        let mut attr0_div = 0;\n"
        "        let mut attr1_div = 0;\n"
        "        gl.GetVertexAttribiv(0, ffi::VERTEX_ATTRIB_ARRAY_DIVISOR, &mut attr0_div);\n"
        "        gl.GetVertexAttribiv(1, ffi::VERTEX_ATTRIB_ARRAY_DIVISOR, &mut attr1_div);"
    )
    old_sf = "            color_mask,"
    new_sf = "            color_mask,\n            attr0_div,\n            attr1_div,"
    old_r = "        gl.DisableVertexAttribArray(0);\n        gl.DisableVertexAttribArray(1);"
    new_r = (
        "        gl.DisableVertexAttribArray(0);\n"
        "        gl.DisableVertexAttribArray(1);\n"
        "        gl.VertexAttribDivisor(0, self.attr0_div as ffi::types::GLuint);\n"
        "        gl.VertexAttribDivisor(1, self.attr1_div as ffi::types::GLuint);"
    )
    if all(x in bt for x in (old_g_end, old_s_end, old_sf, old_r)):
        bt = bt.replace(old_g_end, new_g_end, 1)
        bt = bt.replace(old_s_end, new_s_end, 1)
        bt = bt.replace(old_sf, new_sf, 1)
        bt = bt.replace(old_r, new_r, 1)
        print("FIXED src/blur.rs (GlStateGuard saves/restores attr0/attr1 divisor)")

if has_div_all and "cedryu_div_logged" not in bt and "attr0_div:" in bt:
    old_log = "                let err_p = gl.GetError();"
    new_log = (
        "                let err_p = gl.GetError();\n"
        "                let _cedryu_div_logged = (guard.attr0_div, guard.attr1_div);"
    )
    if old_log in bt and "                (p_bg, p_blur, p_fin1, err_p)" in bt:
        bt = bt.replace(old_log, new_log, 1)
        bt = bt.replace(
            "                (p_bg, p_blur, p_fin1, err_p)",
            "                (p_bg, p_blur, p_fin1, _cedryu_div_logged, err_p)",
            1,
        )
        print("FIXED src/blur.rs (probe log includes saved attr0/attr1 divisor)")

open(blur_p, "w", encoding="utf-8").write(bt)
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
echo "DUAL-KAWASE UV DIVISOR FIX BUILT OK"
