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
