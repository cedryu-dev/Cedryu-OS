#!/usr/bin/env bash
set -euo pipefail
unset LD_LIBRARY_PATH
[ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"

IND="$HOME/dev/cedryu-independent"
BR="$IND/buildroot"
EXT="$IND/br2-external"
OVL="$IND/overlay"
COMP_DIR="$IND/rust/cedryu-comp"
REL="$IND/releases/v0.4.0-cedryu-comp-blur"
SYSROOT="$BR/output/host/x86_64-buildroot-linux-gnu/sysroot"
CC_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc"
AR_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc-ar"
STRIP_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-strip"
PKGCONF="$BR/output/host/bin/pkgconf"

# 1. 鎖定 Cargo.toml / Cargo.lock 實際使用的 Smithay checkout (0bb29c0)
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

# 2. 寫入完整 GLSL ES 2.0/3.0 着色器模組 src/shaders.rs
cat > "$COMP_DIR/src/shaders.rs" <<'EOF'
//! Cedryu-Aura GLSL ES 2.0/3.0 Shaders
//! - Dual-Kawase 5-tap Downsample / 8-tap Tent Upsample Blur
//! - Anti-aliased SDF Rounded Glass Backdrop + Titlebar + Circular Traffic-Light Buttons
//! - Rounded Window Surface Composite
//! - Alpha-Masked Layer Blur (preserves sharp transparent margins around Dock pill / Spotlight card)

pub const QUAD_VERT: &str = r#"
attribute vec2 a_pos;
attribute vec2 a_uv;
varying vec2 v_coords;

void main() {
    v_coords = a_uv;
    gl_Position = vec4(a_pos, 0.0, 1.0);
}
"#;

pub const KAWASE_DOWNSAMPLE_FRAG: &str = r#"
#ifdef GL_ES
precision mediump float;
#endif
uniform sampler2D u_tex;
uniform vec2 u_halfpixel;
uniform float u_offset;
varying vec2 v_coords;

void main() {
    vec4 sum = texture2D(u_tex, v_coords) * 4.0;
    sum += texture2D(u_tex, v_coords - u_halfpixel * u_offset);
    sum += texture2D(u_tex, v_coords + u_halfpixel * u_offset);
    sum += texture2D(u_tex, v_coords + vec2(u_halfpixel.x, -u_halfpixel.y) * u_offset);
    sum += texture2D(u_tex, v_coords - vec2(u_halfpixel.x, -u_halfpixel.y) * u_offset);
    gl_FragColor = vec4((sum / 8.0).rgb, 1.0);
}
"#;

pub const KAWASE_UPSAMPLE_FRAG: &str = r#"
#ifdef GL_ES
precision mediump float;
#endif
uniform sampler2D u_tex;
uniform vec2 u_halfpixel;
uniform float u_offset;
varying vec2 v_coords;

void main() {
    vec4 sum = texture2D(u_tex, v_coords + vec2(-u_halfpixel.x * 2.0, 0.0) * u_offset);
    sum += texture2D(u_tex, v_coords + vec2(-u_halfpixel.x, u_halfpixel.y) * u_offset) * 2.0;
    sum += texture2D(u_tex, v_coords + vec2(0.0, u_halfpixel.y * 2.0) * u_offset);
    sum += texture2D(u_tex, v_coords + vec2(u_halfpixel.x, u_halfpixel.y) * u_offset) * 2.0;
    sum += texture2D(u_tex, v_coords + vec2(u_halfpixel.x * 2.0, 0.0) * u_offset);
    sum += texture2D(u_tex, v_coords + vec2(u_halfpixel.x, -u_halfpixel.y) * u_offset) * 2.0;
    sum += texture2D(u_tex, v_coords + vec2(0.0, -u_halfpixel.y * 2.0) * u_offset);
    sum += texture2D(u_tex, v_coords + vec2(-u_halfpixel.x, -u_halfpixel.y) * u_offset) * 2.0;
    gl_FragColor = vec4((sum / 12.0).rgb, 1.0);
}
"#;

pub const COPY_FRAG: &str = r#"
#ifdef GL_ES
precision mediump float;
#endif
uniform sampler2D u_tex;
varying vec2 v_coords;

void main() {
    gl_FragColor = texture2D(u_tex, v_coords);
}
"#;

pub const ROUNDED_GLASS_FRAG: &str = r#"
#ifdef GL_ES
precision mediump float;
#endif
uniform sampler2D u_blur_tex;
uniform vec2 u_res;
uniform vec4 u_rect;        // x, y, w, h (top-left origin, physical px)
uniform float u_title_h;
uniform float u_radius;
uniform float u_scale;
uniform float u_focused;    // 1.0 focused, 0.0 unfocused
uniform float u_flip_y;     // 0.0 if gl_FragCoord.y=0 is top, 1.0 if bottom
uniform vec4 u_glass_tint;  // premultiplied rgb + tint alpha for window body
uniform vec4 u_bar_tint;    // titlebar frosted tint (premultiplied)
uniform vec4 u_border_col;
varying vec2 v_coords;

float sd_round_rect(vec2 p, vec4 rect, float r) {
    vec2 half_sz = rect.zw * 0.5;
    vec2 center = rect.xy + half_sz;
    vec2 q = abs(p - center) - (half_sz - vec2(r));
    return length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - r;
}

vec4 blend_over(vec4 dst, vec4 src) {
    return src + dst * (1.0 - src.a);
}

void main() {
    vec2 p = vec2(gl_FragCoord.x, mix(gl_FragCoord.y, u_res.y - gl_FragCoord.y, u_flip_y));
    vec2 blur_uv = clamp(gl_FragCoord.xy / u_res, vec2(0.0), vec2(1.0));

    // 柔和外陰影
    vec4 shadow_rect = vec4(u_rect.x, u_rect.y + 8.0 * u_scale, u_rect.z, u_rect.w);
    float sd_shadow = sd_round_rect(p, shadow_rect, u_radius + 2.0 * u_scale);
    float shadow_a = (1.0 - smoothstep(-2.0, 18.0 * u_scale, sd_shadow)) * mix(0.24, 0.38, u_focused);
    vec4 out_col = vec4(0.0, 0.0, 0.0, shadow_a);

    // 圓角毛玻璃主體
    float d = sd_round_rect(p, u_rect, u_radius);
    float mask = 1.0 - smoothstep(-0.75, 0.75, d);

    if (mask > 0.001) {
        vec3 bg = texture2D(u_blur_tex, blur_uv).rgb;
        float luma = dot(bg, vec3(0.299, 0.587, 0.114));
        bg = clamp(mix(vec3(luma), bg, 1.10), 0.0, 1.0);
        vec4 body = vec4(bg * (1.0 - u_glass_tint.a) + u_glass_tint.rgb, 1.0);

        // 標題列磨砂疊層 + 紅/綠/黃抗鋸齒圓形按鈕（與 ssd.rs hit_test_ssd 對齊）
        if (p.y < u_rect.y + u_title_h) {
            body = blend_over(body, u_bar_tint);
            if (p.y >= u_rect.y + u_title_h - max(1.0, u_scale)) {
                body = blend_over(body, vec4(1.0, 1.0, 1.0, 0.08));
            }
            float btn_size = 13.0 * u_scale;
            float btn_r = btn_size * 0.5;
            float btn_gap = 8.0 * u_scale;
            float cy = u_rect.y + (u_title_h - btn_size) * 0.5 + btn_r;
            float close_cx = u_rect.x + u_rect.z - 14.0 * u_scale - btn_r;
            float max_cx = close_cx - btn_gap - btn_size;
            float min_cx = max_cx - btn_gap - btn_size;

            vec3 dim_c = vec3(0.26, 0.31, 0.41);
            vec3 c_close = mix(dim_c, vec3(1.000, 0.373, 0.341), u_focused);
            vec3 c_max   = mix(dim_c, vec3(0.157, 0.784, 0.251), u_focused);
            vec3 c_min   = mix(dim_c, vec3(0.996, 0.737, 0.180), u_focused);

            float mc = 1.0 - smoothstep(-0.6, 0.6, length(p - vec2(close_cx, cy)) - btn_r);
            float mm = 1.0 - smoothstep(-0.6, 0.6, length(p - vec2(max_cx, cy)) - btn_r);
            float mn = 1.0 - smoothstep(-0.6, 0.6, length(p - vec2(min_cx, cy)) - btn_r);

            if (mc > 0.0) body = blend_over(body, vec4(c_close * mc, mc));
            if (mm > 0.0) body = blend_over(body, vec4(c_max * mm, mm));
            if (mn > 0.0) body = blend_over(body, vec4(c_min * mn, mn));
        }

        // 1px 微光玻璃倒角邊框
        float border_band = smoothstep(-1.75, -0.75, d) * (1.0 - smoothstep(-0.5, 0.5, d));
        float top_sheen = mix(1.0, 1.45, clamp(1.0 - (p.y - u_rect.y) / (48.0 * u_scale), 0.0, 1.0));
        float brd_a = clamp(u_border_col.a * border_band, 0.0, 1.0);
        vec3 brd_rgb = clamp(u_border_col.rgb * top_sheen, 0.0, 1.0);
        body = blend_over(body, vec4(brd_rgb * brd_a, brd_a));

        vec4 masked = vec4(body.rgb * mask, mask);
        out_col = blend_over(out_col, masked);
    }

    gl_FragColor = out_col;
}
"#;

pub const WINDOW_CLIP_FRAG: &str = r#"
#ifdef GL_ES
precision mediump float;
#endif
uniform sampler2D u_tex;
uniform vec2 u_res;
uniform vec4 u_rect;
uniform float u_radius;
uniform float u_flip_y;
varying vec2 v_coords;

float sd_round_rect(vec2 p, vec4 rect, float r) {
    vec2 half_sz = rect.zw * 0.5;
    vec2 center = rect.xy + half_sz;
    vec2 q = abs(p - center) - (half_sz - vec2(r));
    return length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - r;
}

void main() {
    vec4 fg = texture2D(u_tex, v_coords);
    if (fg.a < 0.002) {
        discard;
    }
    vec2 p = vec2(gl_FragCoord.x, mix(gl_FragCoord.y, u_res.y - gl_FragCoord.y, u_flip_y));
    float d = sd_round_rect(p, u_rect, u_radius);
    float mask = 1.0 - smoothstep(-0.75, 0.75, d);
    gl_FragColor = fg * mask;
}
"#;

pub const MASKED_GLASS_FRAG: &str = r#"
#ifdef GL_ES
precision mediump float;
#endif
uniform sampler2D u_fg_tex;
uniform sampler2D u_blur_tex;
varying vec2 v_coords;

void main() {
    vec4 fg = texture2D(u_fg_tex, v_coords);
    if (fg.a < 0.002) {
        discard;
    }
    vec3 bg = texture2D(u_blur_tex, v_coords).rgb;
    float m = smoothstep(0.08, 0.25, fg.a);
    float out_a = fg.a + (1.0 - fg.a) * m;
    vec3 out_rgb = fg.rgb + bg * (1.0 - fg.a) * m;
    gl_FragColor = vec4(out_rgb, clamp(out_a, 0.0, 1.0));
}
"#;
EOF
echo "Wrote src/shaders.rs"

# 3. 偵測 Smithay 0bb29c0 GLES API 並生成 src/blur.rs 與整合補丁
python3 - "$SMITHAY_CHECKOUT" "$COMP_DIR" <<'PYEOF'
import sys, os, re

checkout, comp_dir = sys.argv[1], sys.argv[2]

def read_rel(rel):
    fp = os.path.join(checkout, rel)
    return open(fp, encoding="utf-8", errors="ignore").read() if os.path.exists(fp) else ""

gles_mod = read_rel("src/backend/renderer/gles/mod.rs")
gles_tex = read_rel("src/backend/renderer/gles/texture.rs")
elem_tex = read_rel("src/backend/renderer/element/texture.rs")
utils_mod = read_rel("src/backend/renderer/utils/mod.rs")

wc_m = re.search(r"pub fn with_context[^{]+", gles_mod, re.S)
has_tex_id = bool(re.search(r"pub fn tex_id\b", gles_tex))
tb_m = re.search(r"pub fn from_texture\([^)]+\)", elem_tex, re.S)
tre_m = re.search(r"pub fn from_texture_buffer\([^)]+\)", elem_tex, re.S)
draw_m = re.search(r"pub fn draw_render_elements[^{]+", utils_mod, re.S)
off_m = re.search(r"impl Offscreen<GlesTexture> for GlesRenderer\s*\{[^}]*fn create_buffer\([^)]+\)", gles_mod, re.S)

wc_sig = " ".join(wc_m.group(0).split()) if wc_m else "MISSING"
tb_sig = " ".join(tb_m.group(0).split()) if tb_m else "MISSING"
tre_sig = " ".join(tre_m.group(0).split()) if tre_m else "MISSING"
draw_sig = " ".join(draw_m.group(0).split()) if draw_m else "MISSING"
off_sig = " ".join(off_m.group(0).split()) if off_m else "MISSING"

print("=== Detected Smithay 0bb29c0 GLES API ===")
print(f"  with_context: {wc_sig[:180]}")
print(f"  GlesTexture::tex_id: {has_tex_id}")
print(f"  Offscreen::create_buffer: {off_sig[:180]}")
print(f"  draw_render_elements: {draw_sig[:180]}")
print(f"  TextureBuffer::from_texture: {tb_sig[:220]}")
print(f"  TextureRenderElement::from_texture_buffer: {tre_sig[:240]}")

if not wc_m or not has_tex_id:
    print("ERROR: with_context 或 tex_id 簽名與預期不同，停止寫入並保留 Phase 2 映像。")
    sys.exit(2)

tb_has_damage = ("opaque_regions" in tb_sig) or ("damage" in tb_sig)
tb_scale_lit = "1.0" if ("f64" in tb_sig or "Scale" in tb_sig) else "1"
tb_call = (
    f"TextureBuffer::from_texture(renderer, tex, {tb_scale_lit}, smithay::utils::Transform::Normal, None)"
    if tb_has_damage
    else f"TextureBuffer::from_texture(renderer, tex, {tb_scale_lit}, smithay::utils::Transform::Normal)"
)

blur_rs = """use std::ffi::CString;

use smithay::{
    backend::{
        allocator::Fourcc,
        renderer::{
            element::{
                surface::WaylandSurfaceRenderElement,
                AsRenderElements,
            },
            gles::{ffi, GlesRenderer, GlesTexture},
            utils::draw_render_elements,
            Bind, Frame, Offscreen, Renderer,
        },
    },
    desktop::{layer_map_for_output, Window},
    output::Output,
    utils::{Buffer, Logical, Physical, Point, Rectangle, Scale, Size, Transform},
    wayland::shell::wlr_layer::Layer,
};

use crate::{shaders, ssd::TITLEBAR_HEIGHT, Smallvil};

const MAX_MIPS: usize = 5;

struct GlPrograms {
    downsample: ffi::types::GLuint,
    upsample: ffi::types::GLuint,
    copy: ffi::types::GLuint,
    rounded_glass: ffi::types::GLuint,
    window_clip: ffi::types::GLuint,
    masked_glass: ffi::types::GLuint,
    quad_vbo: ffi::types::GLuint,
    fbo: ffi::types::GLuint,
    ds_tex: ffi::types::GLint,
    ds_halfpixel: ffi::types::GLint,
    ds_offset: ffi::types::GLint,
    us_tex: ffi::types::GLint,
    us_halfpixel: ffi::types::GLint,
    us_offset: ffi::types::GLint,
    cp_tex: ffi::types::GLint,
    rg_blur_tex: ffi::types::GLint,
    rg_res: ffi::types::GLint,
    rg_rect: ffi::types::GLint,
    rg_title_h: ffi::types::GLint,
    rg_radius: ffi::types::GLint,
    rg_scale: ffi::types::GLint,
    rg_focused: ffi::types::GLint,
    rg_flip_y: ffi::types::GLint,
    rg_glass_tint: ffi::types::GLint,
    rg_bar_tint: ffi::types::GLint,
    rg_border_col: ffi::types::GLint,
    wc_tex: ffi::types::GLint,
    wc_res: ffi::types::GLint,
    wc_rect: ffi::types::GLint,
    wc_radius: ffi::types::GLint,
    wc_flip_y: ffi::types::GLint,
    mg_fg_tex: ffi::types::GLint,
    mg_blur_tex: ffi::types::GLint,
}

unsafe fn compile_shader(
    gl: &ffi::Gles2,
    ty: ffi::types::GLenum,
    src: &str,
) -> Result<ffi::types::GLuint, String> {
    let sh = gl.CreateShader(ty);
    let cstr = CString::new(src).map_err(|e| e.to_string())?;
    let ptr = cstr.as_ptr();
    gl.ShaderSource(sh, 1, &ptr, std::ptr::null());
    gl.CompileShader(sh);

    let mut status = 0;
    gl.GetShaderiv(sh, ffi::COMPILE_STATUS, &mut status);
    if status == 0 {
        let mut len = 0;
        gl.GetShaderiv(sh, ffi::INFO_LOG_LENGTH, &mut len);
        let mut buf = vec![0u8; len.max(1) as usize];
        gl.GetShaderInfoLog(sh, len, std::ptr::null_mut(), buf.as_mut_ptr() as *mut _);
        gl.DeleteShader(sh);
        return Err(String::from_utf8_lossy(&buf).into_owned());
    }
    Ok(sh)
}

unsafe fn link_program(
    gl: &ffi::Gles2,
    vert_src: &str,
    frag_src: &str,
) -> Result<ffi::types::GLuint, String> {
    let vs = compile_shader(gl, ffi::VERTEX_SHADER, vert_src)?;
    let fs = match compile_shader(gl, ffi::FRAGMENT_SHADER, frag_src) {
        Ok(s) => s,
        Err(e) => {
            gl.DeleteShader(vs);
            return Err(e);
        }
    };
    let prog = gl.CreateProgram();
    gl.AttachShader(prog, vs);
    gl.AttachShader(prog, fs);

    let a_pos = CString::new("a_pos").unwrap();
    let a_uv = CString::new("a_uv").unwrap();
    gl.BindAttribLocation(prog, 0, a_pos.as_ptr());
    gl.BindAttribLocation(prog, 1, a_uv.as_ptr());

    gl.LinkProgram(prog);
    gl.DeleteShader(vs);
    gl.DeleteShader(fs);

    let mut status = 0;
    gl.GetProgramiv(prog, ffi::LINK_STATUS, &mut status);
    if status == 0 {
        let mut len = 0;
        gl.GetProgramiv(prog, ffi::INFO_LOG_LENGTH, &mut len);
        let mut buf = vec![0u8; len.max(1) as usize];
        gl.GetProgramInfoLog(prog, len, std::ptr::null_mut(), buf.as_mut_ptr() as *mut _);
        gl.DeleteProgram(prog);
        return Err(String::from_utf8_lossy(&buf).into_owned());
    }
    Ok(prog)
}

unsafe fn uloc(gl: &ffi::Gles2, prog: ffi::types::GLuint, name: &str) -> ffi::types::GLint {
    let c = CString::new(name).unwrap();
    gl.GetUniformLocation(prog, c.as_ptr())
}

unsafe fn bind_linear_2d(gl: &ffi::Gles2, unit: ffi::types::GLenum, tex: ffi::types::GLuint) {
    gl.ActiveTexture(unit);
    gl.BindTexture(ffi::TEXTURE_2D, tex);
    gl.TexParameteri(ffi::TEXTURE_2D, ffi::TEXTURE_MIN_FILTER, ffi::LINEAR as i32);
    gl.TexParameteri(ffi::TEXTURE_2D, ffi::TEXTURE_MAG_FILTER, ffi::LINEAR as i32);
    gl.TexParameteri(ffi::TEXTURE_2D, ffi::TEXTURE_WRAP_S, ffi::CLAMP_TO_EDGE as i32);
    gl.TexParameteri(ffi::TEXTURE_2D, ffi::TEXTURE_WRAP_T, ffi::CLAMP_TO_EDGE as i32);
}

unsafe fn alloc_tex(gl: &ffi::Gles2, w: i32, h: i32) -> ffi::types::GLuint {
    let mut id = 0;
    gl.GenTextures(1, &mut id);
    bind_linear_2d(gl, ffi::TEXTURE0, id);
    gl.TexImage2D(
        ffi::TEXTURE_2D,
        0,
        ffi::RGBA as i32,
        w.max(1),
        h.max(1),
        0,
        ffi::RGBA,
        ffi::UNSIGNED_BYTE,
        std::ptr::null(),
    );
    id
}

struct GlStateGuard {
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
}

impl GlStateGuard {
    unsafe fn save(gl: &ffi::Gles2) -> Self {
        let mut fbo = 0;
        let mut viewport = [0; 4];
        let mut program = 0;
        let mut array_buf = 0;
        let mut active_tex = 0;
        let mut tex_2d = 0;
        gl.GetIntegerv(ffi::FRAMEBUFFER_BINDING, &mut fbo);
        gl.GetIntegerv(ffi::VIEWPORT, viewport.as_mut_ptr());
        gl.GetIntegerv(ffi::CURRENT_PROGRAM, &mut program);
        gl.GetIntegerv(ffi::ARRAY_BUFFER_BINDING, &mut array_buf);
        gl.GetIntegerv(ffi::ACTIVE_TEXTURE, &mut active_tex);
        gl.GetIntegerv(ffi::TEXTURE_BINDING_2D, &mut tex_2d);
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
        }
    }

    unsafe fn restore(self, gl: &ffi::Gles2) {
        gl.DisableVertexAttribArray(0);
        gl.DisableVertexAttribArray(1);
        gl.BindFramebuffer(ffi::FRAMEBUFFER, self.fbo as ffi::types::GLuint);
        gl.Viewport(self.viewport[0], self.viewport[1], self.viewport[2], self.viewport[3]);
        gl.UseProgram(self.program as ffi::types::GLuint);
        gl.BindBuffer(ffi::ARRAY_BUFFER, self.array_buf as ffi::types::GLuint);
        gl.ActiveTexture(self.active_tex as ffi::types::GLenum);
        gl.BindTexture(ffi::TEXTURE_2D, self.tex_2d as ffi::types::GLuint);
        if self.blend_on { gl.Enable(ffi::BLEND); } else { gl.Disable(ffi::BLEND); }
        if self.scissor_on { gl.Enable(ffi::SCISSOR_TEST); } else { gl.Disable(ffi::SCISSOR_TEST); }
        if self.depth_on { gl.Enable(ffi::DEPTH_TEST); } else { gl.Disable(ffi::DEPTH_TEST); }
        if self.cull_on { gl.Enable(ffi::CULL_FACE); } else { gl.Disable(ffi::CULL_FACE); }
    }
}

pub struct KawaseBlur {
    enabled: bool,
    passes: usize,
    offset: f32,
    flip_y: bool,
    init_failed: bool,
    progs: Option<GlPrograms>,
    size: Size<i32, Physical>,
    bg_tex: Option<GlesTexture>,
    layer_tex: Option<GlesTexture>,
    final_tex: Option<GlesTexture>,
    mip_tex: Vec<ffi::types::GLuint>,
    mip_sizes: Vec<(i32, i32)>,
    blur_bg_tex: ffi::types::GLuint,
    blur_mid_tex: ffi::types::GLuint,
}

impl Default for KawaseBlur {
    fn default() -> Self {
        Self::new_from_env()
    }
}

impl KawaseBlur {
    pub fn new_from_env() -> Self {
        let enabled = std::env::var("CEDRYU_BLUR").map(|v| v != "0").unwrap_or(true);
        let passes = std::env::var("CEDRYU_BLUR_PASSES")
            .ok()
            .and_then(|v| v.parse::<usize>().ok())
            .unwrap_or(3)
            .clamp(1, MAX_MIPS);
        let offset = std::env::var("CEDRYU_BLUR_OFFSET")
            .ok()
            .and_then(|v| v.parse::<f32>().ok())
            .unwrap_or(2.0)
            .clamp(0.5, 6.0);
        let flip_y = std::env::var("CEDRYU_BLUR_FLIP_Y").map(|v| v == "1").unwrap_or(false);
        tracing::info!(
            "Cedryu Dual-Kawase blur config: enabled={enabled}, passes={passes}, offset={offset}, flip_y={flip_y}"
        );
        Self {
            enabled,
            passes,
            offset,
            flip_y,
            init_failed: false,
            progs: None,
            size: Size::from((0, 0)),
            bg_tex: None,
            layer_tex: None,
            final_tex: None,
            mip_tex: Vec::new(),
            mip_sizes: Vec::new(),
            blur_bg_tex: 0,
            blur_mid_tex: 0,
        }
    }

    pub fn is_active(&self) -> bool {
        self.enabled && !self.init_failed
    }

    fn ensure_resources(
        &mut self,
        renderer: &mut GlesRenderer,
        size: Size<i32, Physical>,
    ) -> Result<(), String> {
        if self.progs.is_none() {
            let init_res = renderer
                .with_context(|gl| unsafe {
                    let guard = GlStateGuard::save(gl);
                    let res = (|| -> Result<GlPrograms, String> {
                        let downsample = link_program(gl, shaders::QUAD_VERT, shaders::KAWASE_DOWNSAMPLE_FRAG)?;
                        let upsample = link_program(gl, shaders::QUAD_VERT, shaders::KAWASE_UPSAMPLE_FRAG)?;
                        let copy = link_program(gl, shaders::QUAD_VERT, shaders::COPY_FRAG)?;
                        let rounded_glass = link_program(gl, shaders::QUAD_VERT, shaders::ROUNDED_GLASS_FRAG)?;
                        let window_clip = link_program(gl, shaders::QUAD_VERT, shaders::WINDOW_CLIP_FRAG)?;
                        let masked_glass = link_program(gl, shaders::QUAD_VERT, shaders::MASKED_GLASS_FRAG)?;

                        let mut quad_vbo = 0;
                        gl.GenBuffers(1, &mut quad_vbo);
                        gl.BindBuffer(ffi::ARRAY_BUFFER, quad_vbo);
                        let verts: [f32; 24] = [
                            -1.0, -1.0, 0.0, 0.0,
                             1.0, -1.0, 1.0, 0.0,
                             1.0,  1.0, 1.0, 1.0,
                            -1.0, -1.0, 0.0, 0.0,
                             1.0,  1.0, 1.0, 1.0,
                            -1.0,  1.0, 0.0, 1.0,
                        ];
                        gl.BufferData(
                            ffi::ARRAY_BUFFER,
                            (verts.len() * std::mem::size_of::<f32>()) as isize,
                            verts.as_ptr() as *const _,
                            ffi::STATIC_DRAW,
                        );

                        let mut fbo = 0;
                        gl.GenFramebuffers(1, &mut fbo);

                        Ok(GlPrograms {
                            ds_tex: uloc(gl, downsample, "u_tex"),
                            ds_halfpixel: uloc(gl, downsample, "u_halfpixel"),
                            ds_offset: uloc(gl, downsample, "u_offset"),
                            us_tex: uloc(gl, upsample, "u_tex"),
                            us_halfpixel: uloc(gl, upsample, "u_halfpixel"),
                            us_offset: uloc(gl, upsample, "u_offset"),
                            cp_tex: uloc(gl, copy, "u_tex"),
                            rg_blur_tex: uloc(gl, rounded_glass, "u_blur_tex"),
                            rg_res: uloc(gl, rounded_glass, "u_res"),
                            rg_rect: uloc(gl, rounded_glass, "u_rect"),
                            rg_title_h: uloc(gl, rounded_glass, "u_title_h"),
                            rg_radius: uloc(gl, rounded_glass, "u_radius"),
                            rg_scale: uloc(gl, rounded_glass, "u_scale"),
                            rg_focused: uloc(gl, rounded_glass, "u_focused"),
                            rg_flip_y: uloc(gl, rounded_glass, "u_flip_y"),
                            rg_glass_tint: uloc(gl, rounded_glass, "u_glass_tint"),
                            rg_bar_tint: uloc(gl, rounded_glass, "u_bar_tint"),
                            rg_border_col: uloc(gl, rounded_glass, "u_border_col"),
                            wc_tex: uloc(gl, window_clip, "u_tex"),
                            wc_res: uloc(gl, window_clip, "u_res"),
                            wc_rect: uloc(gl, window_clip, "u_rect"),
                            wc_radius: uloc(gl, window_clip, "u_radius"),
                            wc_flip_y: uloc(gl, window_clip, "u_flip_y"),
                            mg_fg_tex: uloc(gl, masked_glass, "u_fg_tex"),
                            mg_blur_tex: uloc(gl, masked_glass, "u_blur_tex"),
                            downsample,
                            upsample,
                            copy,
                            rounded_glass,
                            window_clip,
                            masked_glass,
                            quad_vbo,
                            fbo,
                        })
                    })();
                    guard.restore(gl);
                    res
                })
                .map_err(|e| format!("GL context error: {e:?}"))?;
            self.progs = Some(init_res?);
            tracing::info!("Cedryu Dual-Kawase GLSL shaders compiled & linked OK");
        }

        if self.size != size || self.final_tex.is_none() {
            let buf_sz: Size<i32, Buffer> = Size::from((size.w.max(1), size.h.max(1)));
            self.bg_tex = Some(
                Offscreen::<GlesTexture>::create_buffer(renderer, Fourcc::Abgr8888, buf_sz)
                    .map_err(|e| format!("create bg_tex failed: {e:?}"))?,
            );
            self.layer_tex = Some(
                Offscreen::<GlesTexture>::create_buffer(renderer, Fourcc::Abgr8888, buf_sz)
                    .map_err(|e| format!("create layer_tex failed: {e:?}"))?,
            );
            self.final_tex = Some(
                Offscreen::<GlesTexture>::create_buffer(renderer, Fourcc::Abgr8888, buf_sz)
                    .map_err(|e| format!("create final_tex failed: {e:?}"))?,
            );

            let passes = self.passes;
            let old_mips = std::mem::take(&mut self.mip_tex);
            let old_bg = self.blur_bg_tex;
            let old_mid = self.blur_mid_tex;
            let (new_mips, new_sizes, new_blur_bg, new_blur_mid) = renderer
                .with_context(|gl| unsafe {
                    let guard = GlStateGuard::save(gl);
                    for t in old_mips {
                        gl.DeleteTextures(1, &t);
                    }
                    if old_bg != 0 { gl.DeleteTextures(1, &old_bg); }
                    if old_mid != 0 { gl.DeleteTextures(1, &old_mid); }

                    let mut mips = Vec::with_capacity(passes);
                    let mut sizes = Vec::with_capacity(passes);
                    let mut mw = size.w.max(2);
                    let mut mh = size.h.max(2);
                    for _ in 0..passes {
                        mw = (mw / 2).max(1);
                        mh = (mh / 2).max(1);
                        mips.push(alloc_tex(gl, mw, mh));
                        sizes.push((mw, mh));
                    }
                    let (bw, bh) = sizes[0];
                    let b_bg = alloc_tex(gl, bw, bh);
                    let b_mid = alloc_tex(gl, bw, bh);
                    guard.restore(gl);
                    (mips, sizes, b_bg, b_mid)
                })
                .map_err(|e| format!("alloc mip error: {e:?}"))?;

            self.mip_tex = new_mips;
            self.mip_sizes = new_sizes;
            self.blur_bg_tex = new_blur_bg;
            self.blur_mid_tex = new_blur_mid;
            self.size = size;
        }
        Ok(())
    }

    unsafe fn bind_quad(gl: &ffi::Gles2, vbo: ffi::types::GLuint) {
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
    }

    unsafe fn run_kawase(
        gl: &ffi::Gles2,
        p: &GlPrograms,
        mip_tex: &[ffi::types::GLuint],
        mip_sizes: &[(i32, i32)],
        src_tex: ffi::types::GLuint,
        out_tex: ffi::types::GLuint,
        offset: f32,
    ) {
        gl.Disable(ffi::BLEND);
        gl.Disable(ffi::SCISSOR_TEST);
        gl.Disable(ffi::DEPTH_TEST);
        gl.Disable(ffi::CULL_FACE);
        gl.BindFramebuffer(ffi::FRAMEBUFFER, p.fbo);
        Self::bind_quad(gl, p.quad_vbo);

        gl.UseProgram(p.downsample);
        gl.Uniform1i(p.ds_tex, 0);
        gl.Uniform1f(p.ds_offset, offset);

        let mut cur_tex = src_tex;
        for (&dst_tex, &(dw, dh)) in mip_tex.iter().zip(mip_sizes.iter()) {
            gl.FramebufferTexture2D(ffi::FRAMEBUFFER, ffi::COLOR_ATTACHMENT0, ffi::TEXTURE_2D, dst_tex, 0);
            gl.Viewport(0, 0, dw, dh);
            gl.Uniform2f(p.ds_halfpixel, 0.5 / dw as f32, 0.5 / dh as f32);
            bind_linear_2d(gl, ffi::TEXTURE0, cur_tex);
            gl.DrawArrays(ffi::TRIANGLES, 0, 6);
            cur_tex = dst_tex;
        }

        gl.UseProgram(p.upsample);
        gl.Uniform1i(p.us_tex, 0);
        gl.Uniform1f(p.us_offset, offset);
        for idx in (0..mip_tex.len()).rev() {
            let (dst_tex, (dw, dh)) = if idx == 0 {
                (out_tex, mip_sizes[0])
            } else {
                (mip_tex[idx - 1], mip_sizes[idx - 1])
            };
            gl.FramebufferTexture2D(ffi::FRAMEBUFFER, ffi::COLOR_ATTACHMENT0, ffi::TEXTURE_2D, dst_tex, 0);
            gl.Viewport(0, 0, dw, dh);
            gl.Uniform2f(p.us_halfpixel, 0.5 / dw as f32, 0.5 / dh as f32);
            bind_linear_2d(gl, ffi::TEXTURE0, mip_tex[idx]);
            gl.DrawArrays(ffi::TRIANGLES, 0, 6);
        }
    }

    fn render_elements_to_tex(
        renderer: &mut GlesRenderer,
        target_tex: &mut GlesTexture,
        size: Size<i32, Physical>,
        scale: Scale<f64>,
        clear_color: [f32; 4],
        elems: &[WaylandSurfaceRenderElement<GlesRenderer>],
    ) -> Result<(), String> {
        let mut fb = renderer
            .bind(target_tex)
            .map_err(|e| format!("bind offscreen failed: {e:?}"))?;
        let mut frame = renderer
            .render(&mut fb, size, Transform::Normal)
            .map_err(|e| format!("begin offscreen frame failed: {e:?}"))?;
        let dmg = [Rectangle::from_size(size)];
        frame
            .clear(clear_color.into(), &dmg)
            .map_err(|e| format!("clear offscreen failed: {e:?}"))?;
        if !elems.is_empty() {
            draw_render_elements(&mut frame, scale, elems, &dmg)
                .map_err(|e| format!("draw offscreen failed: {e:?}"))?;
        }
        let _ = frame.finish();
        Ok(())
    }

    fn collect_layer_elems(
        renderer: &mut GlesRenderer,
        output: &Output,
        target_layer: Layer,
        scale: Scale<f64>,
    ) -> Vec<WaylandSurfaceRenderElement<GlesRenderer>> {
        let mut out = Vec::new();
        let map = layer_map_for_output(output);
        for layer in map.layers_on(target_layer) {
            if let Some(geo) = map.layer_geometry(layer) {
                let loc = geo.loc.to_physical_precise_round(scale);
                let elems: Vec<WaylandSurfaceRenderElement<GlesRenderer>> =
                    AsRenderElements::<GlesRenderer>::render_elements(layer, renderer, loc, scale, 1.0);
                out.extend(elems);
            }
        }
        out
    }

    pub fn render_scene(
        &mut self,
        state: &Smallvil,
        renderer: &mut GlesRenderer,
        output: &Output,
        scale: Scale<f64>,
        size: Size<i32, Physical>,
    ) -> Result<GlesTexture, String> {
        if !self.is_active() {
            return Err("blur disabled".into());
        }
        if let Err(e) = self.ensure_resources(renderer, size) {
            tracing::warn!("Cedryu Dual-Kawase disabled due to init error: {e}");
            self.init_failed = true;
            return Err(e);
        }

        let w = size.w.max(1);
        let h = size.h.max(1);
        let s_f = scale.x as f32;
        let offset = self.offset;
        let flip_y = if self.flip_y { 1.0f32 } else { 0.0f32 };

        let mut bg_elems = Self::collect_layer_elems(renderer, output, Layer::Background, scale);
        bg_elems.extend(Self::collect_layer_elems(renderer, output, Layer::Bottom, scale));
        let bg_tex = self.bg_tex.as_mut().unwrap();
        Self::render_elements_to_tex(renderer, bg_tex, size, scale, [0.043, 0.063, 0.125, 1.0], &bg_elems)?;
        let bg_id = bg_tex.tex_id();
        let final_id = self.final_tex.as_ref().unwrap().tex_id();
        let layer_id = self.layer_tex.as_ref().unwrap().tex_id();
        let p = self.progs.as_ref().unwrap();

        renderer
            .with_context(|gl| unsafe {
                let guard = GlStateGuard::save(gl);
                Self::run_kawase(gl, p, &self.mip_tex, &self.mip_sizes, bg_id, self.blur_bg_tex, offset);
                gl.BindFramebuffer(ffi::FRAMEBUFFER, p.fbo);
                gl.FramebufferTexture2D(ffi::FRAMEBUFFER, ffi::COLOR_ATTACHMENT0, ffi::TEXTURE_2D, final_id, 0);
                gl.Viewport(0, 0, w, h);
                gl.Disable(ffi::BLEND);
                gl.UseProgram(p.copy);
                gl.Uniform1i(p.cp_tex, 0);
                bind_linear_2d(gl, ffi::TEXTURE0, bg_id);
                Self::bind_quad(gl, p.quad_vbo);
                gl.DrawArrays(ffi::TRIANGLES, 0, 6);
                guard.restore(gl);
            })
            .map_err(|e| format!("bg blur pass failed: {e:?}"))?;

        let focused_surf = state.seat.get_keyboard().and_then(|k| k.current_focus());
        let wins: Vec<(Window, Point<i32, Logical>, bool)> = {
            let total = state.space.elements().count();
            state
                .space
                .elements()
                .enumerate()
                .filter_map(|(i, win)| {
                    let loc = state.space.element_location(win)?;
                    let is_foc = focused_surf
                        .as_ref()
                        .and_then(|s| win.toplevel().map(|t| t.wl_surface() == s))
                        .unwrap_or(i + 1 == total);
                    Some((win.clone(), loc, is_foc))
                })
                .collect()
        };

        for (win, loc, is_foc) in wins {
            let geo = win.geometry();
            let win_w = geo.size.w.max(120) as f32 * s_f;
            let win_h = geo.size.h.max(60) as f32 * s_f;
            let title_h = TITLEBAR_HEIGHT as f32 * s_f;
            let rx = loc.x as f32 * s_f;
            let ry = (loc.y - TITLEBAR_HEIGHT) as f32 * s_f;
            let rw = win_w;
            let rh = win_h + title_h;
            let radius = 12.0 * s_f;
            let foc_f = if is_foc { 1.0f32 } else { 0.0f32 };

            let p = self.progs.as_ref().unwrap();
            let blur_bg_id = self.blur_bg_tex;
            renderer
                .with_context(|gl| unsafe {
                    let guard = GlStateGuard::save(gl);
                    gl.BindFramebuffer(ffi::FRAMEBUFFER, p.fbo);
                    gl.FramebufferTexture2D(ffi::FRAMEBUFFER, ffi::COLOR_ATTACHMENT0, ffi::TEXTURE_2D, final_id, 0);
                    gl.Viewport(0, 0, w, h);
                    gl.Disable(ffi::SCISSOR_TEST);
                    gl.Enable(ffi::BLEND);
                    gl.BlendFunc(ffi::ONE, ffi::ONE_MINUS_SRC_ALPHA);
                    gl.UseProgram(p.rounded_glass);
                    gl.Uniform1i(p.rg_blur_tex, 0);
                    gl.Uniform2f(p.rg_res, w as f32, h as f32);
                    gl.Uniform4f(p.rg_rect, rx, ry, rw, rh);
                    gl.Uniform1f(p.rg_title_h, title_h);
                    gl.Uniform1f(p.rg_radius, radius);
                    gl.Uniform1f(p.rg_scale, s_f);
                    gl.Uniform1f(p.rg_focused, foc_f);
                    gl.Uniform1f(p.rg_flip_y, flip_y);
                    gl.Uniform4f(p.rg_glass_tint, 0.058 * 0.28, 0.090 * 0.28, 0.164 * 0.28, 0.28);
                    if is_foc {
                        gl.Uniform4f(p.rg_bar_tint, 0.078 * 0.68, 0.106 * 0.68, 0.161 * 0.68, 0.68);
                        gl.Uniform4f(p.rg_border_col, 0.36, 0.46, 0.64, 0.72);
                    } else {
                        gl.Uniform4f(p.rg_bar_tint, 0.063 * 0.56, 0.086 * 0.56, 0.133 * 0.56, 0.56);
                        gl.Uniform4f(p.rg_border_col, 0.22, 0.28, 0.38, 0.48);
                    }
                    bind_linear_2d(gl, ffi::TEXTURE0, blur_bg_id);
                    Self::bind_quad(gl, p.quad_vbo);
                    gl.DrawArrays(ffi::TRIANGLES, 0, 6);
                    guard.restore(gl);
                })
                .map_err(|e| format!("rounded glass draw failed: {e:?}"))?;

            let render_loc = (loc - geo.loc).to_physical_precise_round(scale);
            let win_elems: Vec<WaylandSurfaceRenderElement<GlesRenderer>> =
                AsRenderElements::<GlesRenderer>::render_elements(&win, renderer, render_loc, scale, 1.0);
            let layer_tex = self.layer_tex.as_mut().unwrap();
            Self::render_elements_to_tex(renderer, layer_tex, size, scale, [0.0, 0.0, 0.0, 0.0], &win_elems)?;

            let p = self.progs.as_ref().unwrap();
            renderer
                .with_context(|gl| unsafe {
                    let guard = GlStateGuard::save(gl);
                    gl.BindFramebuffer(ffi::FRAMEBUFFER, p.fbo);
                    gl.FramebufferTexture2D(ffi::FRAMEBUFFER, ffi::COLOR_ATTACHMENT0, ffi::TEXTURE_2D, final_id, 0);
                    gl.Viewport(0, 0, w, h);
                    gl.Disable(ffi::SCISSOR_TEST);
                    gl.Enable(ffi::BLEND);
                    gl.BlendFunc(ffi::ONE, ffi::ONE_MINUS_SRC_ALPHA);
                    gl.UseProgram(p.window_clip);
                    gl.Uniform1i(p.wc_tex, 0);
                    gl.Uniform2f(p.wc_res, w as f32, h as f32);
                    gl.Uniform4f(p.wc_rect, rx, ry, rw, rh);
                    gl.Uniform1f(p.wc_radius, radius);
                    gl.Uniform1f(p.wc_flip_y, flip_y);
                    bind_linear_2d(gl, ffi::TEXTURE0, layer_id);
                    Self::bind_quad(gl, p.quad_vbo);
                    gl.DrawArrays(ffi::TRIANGLES, 0, 6);
                    guard.restore(gl);
                })
                .map_err(|e| format!("window clip draw failed: {e:?}"))?;
        }

        let top_elems = Self::collect_layer_elems(renderer, output, Layer::Top, scale);
        let ovl_elems = Self::collect_layer_elems(renderer, output, Layer::Overlay, scale);

        if !top_elems.is_empty() || !ovl_elems.is_empty() {
            let p = self.progs.as_ref().unwrap();
            let blur_mid_id = self.blur_mid_tex;
            renderer
                .with_context(|gl| unsafe {
                    let guard = GlStateGuard::save(gl);
                    Self::run_kawase(gl, p, &self.mip_tex, &self.mip_sizes, final_id, blur_mid_id, offset);
                    guard.restore(gl);
                })
                .map_err(|e| format!("mid blur pass failed: {e:?}"))?;

            for elems in [top_elems, ovl_elems] {
                if elems.is_empty() {
                    continue;
                }
                let layer_tex = self.layer_tex.as_mut().unwrap();
                Self::render_elements_to_tex(renderer, layer_tex, size, scale, [0.0, 0.0, 0.0, 0.0], &elems)?;
                let p = self.progs.as_ref().unwrap();
                renderer
                    .with_context(|gl| unsafe {
                        let guard = GlStateGuard::save(gl);
                        gl.BindFramebuffer(ffi::FRAMEBUFFER, p.fbo);
                        gl.FramebufferTexture2D(ffi::FRAMEBUFFER, ffi::COLOR_ATTACHMENT0, ffi::TEXTURE_2D, final_id, 0);
                        gl.Viewport(0, 0, w, h);
                        gl.Disable(ffi::SCISSOR_TEST);
                        gl.Enable(ffi::BLEND);
                        gl.BlendFunc(ffi::ONE, ffi::ONE_MINUS_SRC_ALPHA);
                        gl.UseProgram(p.masked_glass);
                        gl.Uniform1i(p.mg_fg_tex, 0);
                        gl.Uniform1i(p.mg_blur_tex, 1);
                        bind_linear_2d(gl, ffi::TEXTURE0, layer_id);
                        bind_linear_2d(gl, ffi::TEXTURE1, blur_mid_id);
                        Self::bind_quad(gl, p.quad_vbo);
                        gl.DrawArrays(ffi::TRIANGLES, 0, 6);
                        gl.ActiveTexture(ffi::TEXTURE0);
                        guard.restore(gl);
                    })
                    .map_err(|e| format!("masked glass composite failed: {e:?}"))?;
            }
        }

        Ok(self.final_tex.as_ref().unwrap().clone())
    }
}
"""
open(os.path.join(comp_dir, "src/blur.rs"), "w", encoding="utf-8").write(blur_rs)
print("Generated src/blur.rs")

# 4. src/main.rs: 註冊 pub mod blur;
main_p = os.path.join(comp_dir, "src/main.rs")
mt = open(main_p, encoding="utf-8").read()
if "pub mod blur;" not in mt:
    mt = mt.replace("pub mod render;\n", "pub mod render;\npub mod blur;\n", 1)
    open(main_p, "w", encoding="utf-8").write(mt)
    print("FIXED src/main.rs (pub mod blur;)")

# 5. src/render.rs: 公開 build_cursor_elements 供 DRM 銳利軟體游標疊加
render_p = os.path.join(comp_dir, "src/render.rs")
rt = open(render_p, encoding="utf-8").read()
if "fn build_cursor_elements(" in rt and "pub fn build_cursor_elements(" not in rt:
    rt = rt.replace("fn build_cursor_elements(", "pub fn build_cursor_elements(", 1)
    open(render_p, "w", encoding="utf-8").write(rt)
    print("FIXED src/render.rs (pub fn build_cursor_elements)")

# 6. src/udev.rs: 以單一正則原子替換整個 if vb_timer.get() 區塊
udev_p = os.path.join(comp_dir, "src/udev.rs")
ut = open(udev_p, encoding="utf-8").read()
if "KawaseBlur" not in ut:
    ut = ut.replace(
        "use crate::{render::collect_render_elements, Smallvil};",
        "use smithay::backend::renderer::element::{\n"
        "    render_elements,\n"
        "    solid::SolidColorRenderElement,\n"
        "    texture::{TextureBuffer, TextureRenderElement},\n"
        "    Kind,\n"
        "};\n"
        "use smithay::backend::renderer::gles::GlesTexture;\n"
        "use crate::{blur::KawaseBlur, render::{build_cursor_elements, collect_render_elements}, Smallvil};\n\n"
        "render_elements! {\n"
        "    pub BlurFrameElement;\n"
        "    Tex = TextureRenderElement<GlesTexture>,\n"
        "    Cursor = SolidColorRenderElement,\n"
        "}",
        1,
    )
    ut = ut.replace(
        "    let out_for_timer = output.clone();",
        "    let mut blur = KawaseBlur::new_from_env();\n    let out_for_timer = output.clone();",
        1,
    )
    vb_pat = re.compile(
        r"if vb_timer\.get\(\) \{\s*"
        r"let elements = collect_render_elements\(.*?\);\s*"
        r"let clear_color = \[0\.043f32, 0\.063, 0\.125, 1\.0\];\s*"
        r"let mut comp = comp_timer\.borrow_mut\(\);\s*"
        r"if let Ok\(res\) = comp\.render_frame\(&mut renderer, &elements, clear_color(, FrameFlags::empty\(\))?\)\s*\{\s*"
        r"if !res\.is_empty\s*\{\s*"
        r"if comp\.queue_frame\(\(\)\)\.is_ok\(\)\s*\{\s*"
        r"vb_timer\.set\(false\);\s*"
        r"\}\s*\}\s*\}\s*\}",
        re.S,
    )
    m = vb_pat.search(ut)
    if not m:
        print("ERROR: udev.rs vb_timer block pattern not matched; stopping safely.")
        sys.exit(1)
    flag_arg = m.group(1) or ""
    tb_udev = tb_call.replace("renderer", "&mut renderer")
    vb_repl = (
        "if vb_timer.get() {\n"
        "            let out_sz = Size::<i32, smithay::utils::Physical>::from((mode.size().0 as i32, mode.size().1 as i32));\n"
        "            let clear_color = [0.043f32, 0.063, 0.125, 1.0];\n"
        "            let blur_tex = if blur.is_active() {\n"
        "                blur.render_scene(state, &mut renderer, &out_for_timer, Scale::from(1.0), out_sz).ok()\n"
        "            } else {\n"
        "                None\n"
        "            };\n"
        "            if let Some(tex) = blur_tex {\n"
        f"                let buf = {tb_udev};\n"
        "                let tex_elem = TextureRenderElement::from_texture_buffer(\n"
        "                    smithay::utils::Point::from((0.0, 0.0)),\n"
        "                    &buf,\n"
        "                    None,\n"
        "                    None,\n"
        "                    None,\n"
        "                    Kind::Unspecified,\n"
        "                );\n"
        "                let mut frame_elems = Vec::with_capacity(8);\n"
        "                if let Some(ptr) = state.seat.get_pointer() {\n"
        "                    for c in build_cursor_elements(ptr.current_location(), Scale::from(1.0)) {\n"
        "                        frame_elems.push(BlurFrameElement::Cursor(c));\n"
        "                    }\n"
        "                }\n"
        "                frame_elems.push(BlurFrameElement::Tex(tex_elem));\n"
        "                let mut comp = comp_timer.borrow_mut();\n"
        f"                if let Ok(res) = comp.render_frame(&mut renderer, &frame_elems, clear_color{flag_arg}) {{\n"
        "                    if !res.is_empty && comp.queue_frame(()).is_ok() {\n"
        "                        vb_timer.set(false);\n"
        "                    }\n"
        "                }\n"
        "            } else {\n"
        "                let elements = collect_render_elements(\n"
        "                    state,\n"
        "                    &mut renderer,\n"
        "                    &out_for_timer,\n"
        "                    Scale::from(1.0),\n"
        "                    true,\n"
        "                );\n"
        "                let mut comp = comp_timer.borrow_mut();\n"
        f"                if let Ok(res) = comp.render_frame(&mut renderer, &elements, clear_color{flag_arg}) {{\n"
        "                    if !res.is_empty && comp.queue_frame(()).is_ok() {\n"
        "                        vb_timer.set(false);\n"
        "                    }\n"
        "                }\n"
        "            }\n"
        "        }"
    )
    ut = ut[:m.start()] + vb_repl + ut[m.end():]
    open(udev_p, "w", encoding="utf-8").write(ut)
    print("FIXED src/udev.rs (atomic vb_timer Dual-Kawase blur + fallback)")
else:
    print("SKIP  src/udev.rs (already patched)")

# 7. src/winit.rs: 同步支援 Dual-Kawase blur（巢狀除錯一致）
winit_p = os.path.join(comp_dir, "src/winit.rs")
wt = open(winit_p, encoding="utf-8").read()
if "KawaseBlur" not in wt and "let elements = crate::render::collect_render_elements(" in wt:
    wt = wt.replace(
        "let (mut backend, winit) = winit::init::<GlesRenderer>()?;",
        "let (mut backend, winit) = winit::init::<GlesRenderer>()?;\n    let mut blur = crate::blur::KawaseBlur::new_from_env();",
        1,
    )
    w_pat = re.compile(
        r"let \(renderer, mut framebuffer\) = backend\.bind\(\)\.unwrap\(\);\s*"
        r"let elements = crate::render::collect_render_elements\(.*?\);\s*"
        r"damage_tracker\s*\.render_output\(.*?\)\s*\.unwrap\(\);",
        re.S,
    )
    mw = w_pat.search(wt)
    if mw:
        w_repl = (
            "let blur_tex = if blur.is_active() {\n"
            "                        blur.render_scene(state, backend.renderer(), &output, smithay::utils::Scale::from(1.0), size).ok()\n"
            "                    } else {\n"
            "                        None\n"
            "                    };\n"
            "                    let (renderer, mut framebuffer) = backend.bind().unwrap();\n"
            "                    if let Some(tex) = blur_tex {\n"
            f"                        let buf = smithay::backend::renderer::element::texture::{tb_call};\n"
            "                        let tex_elem = smithay::backend::renderer::element::texture::TextureRenderElement::from_texture_buffer(\n"
            "                            smithay::utils::Point::from((0.0, 0.0)),\n"
            "                            &buf,\n"
            "                            None,\n"
            "                            None,\n"
            "                            None,\n"
            "                            smithay::backend::renderer::element::Kind::Unspecified,\n"
            "                        );\n"
            "                        damage_tracker\n"
            "                            .render_output(renderer, &mut framebuffer, 0, &[tex_elem], [0.043, 0.063, 0.125, 1.0])\n"
            "                            .unwrap();\n"
            "                    } else {\n"
            "                        let elements = crate::render::collect_render_elements(\n"
            "                            state,\n"
            "                            renderer,\n"
            "                            &output,\n"
            "                            smithay::utils::Scale::from(1.0),\n"
            "                            false,\n"
            "                        );\n"
            "                        damage_tracker\n"
            "                            .render_output(renderer, &mut framebuffer, 0, &elements, [0.043, 0.063, 0.125, 1.0])\n"
            "                            .unwrap();\n"
            "                    }"
        )
        wt = wt[:mw.start()] + w_repl + wt[mw.end():]
        open(winit_p, "w", encoding="utf-8").write(wt)
        print("FIXED src/winit.rs (Dual-Kawase blur + fallback)")
    else:
        print("WARN: winit.rs block pattern not matched; leaving winit.rs untouched")
PYEOF

# 4. 將 foot.ini alpha 調整為 0.78，清楚透出即時 GPU Dual-Kawase 毛玻璃
FOOT_CFG="$OVL/etc/xdg/foot/foot.ini"
if [ -f "$FOOT_CFG" ]; then
  sed -i -E 's|^alpha=0\.[0-9]+|alpha=0.78|' "$FOOT_CFG"
  sed -i 's|^preferred=client|preferred=server|' "$FOOT_CFG"
  grep -nE '^(alpha|preferred)=' "$FOOT_CFG" || true
fi

# 5. 交叉編譯 Phase 3 cedryu-comp 並安裝至 overlay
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

# 6. 重新打包 rootfs.erofs 並建立 v0.4.0-cedryu-comp-blur 快照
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
echo "PHASE 3 DUAL-KAWASE GPU BLUR BUILT OK"
