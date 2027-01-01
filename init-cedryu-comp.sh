#!/usr/bin/env bash
set -euo pipefail
unset LD_LIBRARY_PATH
[ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"

IND="$HOME/dev/cedryu-independent"
BR="$IND/buildroot"
OVL="$IND/overlay"
COMP_DIR="$IND/rust/cedryu-comp"
NIRI_CARGO="$IND/rust/niri-src/Cargo.toml"

mkdir -p "$COMP_DIR/src"

# 1. 自動擷取與 niri 相同版本的 smithay git commit（若無 niri-src 則拉取上游最新 rev）
SMITHAY_REV=""
if [ -f "$NIRI_CARGO" ]; then
  SMITHAY_REV="$(python3 - "$NIRI_CARGO" <<'PYEOF'
import sys, re
txt = open(sys.argv[1], encoding="utf-8").read()
m = re.search(r'smithay\s*=\s*\{[^}]*rev\s*=\s*"([0-9a-f]+)"', txt)
print(m.group(1) if m else "")
PYEOF
)"
fi

if [ -z "$SMITHAY_REV" ]; then
  SMITHAY_REV="$(git ls-remote https://github.com/Smithay/smithay.git HEAD | awk '{print $1}')"
fi
echo "Using Smithay rev: $SMITHAY_REV"

# 2. 建立 Cargo.toml（純零 systemd 配置：backend_session_libseat + udev + drm + gbm + gles + winit 除錯後端）
cat > "$COMP_DIR/Cargo.toml" <<EOF
[package]
name = "cedryu-comp"
version = "0.1.0"
edition = "2021"

[dependencies]
anyhow = "1"
bitflags = "2"
tracing = "0.1"
tracing-subscriber = { version = "0.3", features = ["env-filter"] }
libc = "0.2"

[dependencies.smithay]
git = "https://github.com/Smithay/smithay.git"
rev = "${SMITHAY_REV}"
default-features = false
features = [
    "desktop",
    "wayland_frontend",
    "backend_winit",
    "backend_udev",
    "backend_drm",
    "backend_gbm",
    "backend_egl",
    "backend_libinput",
    "backend_session",
    "backend_session_libseat",
    "renderer_gl",
    "renderer_multi",
]
EOF

# 3. 建立 GLSL 即時圓角與玻璃著色器模組 src/shaders.rs（預留 Kawase Blur Dual-Pass 著色器）
cat > "$COMP_DIR/src/shaders.rs" <<'EOF'
//! Cedryu-Aura GLES2/3 Fragment Shaders (Kawase Dual-Pass Blur & Rounded Glass)

pub const KAWASE_DOWNSAMPLE_FRAG: &str = r#"
precision mediump float;
uniform sampler2D tex;
uniform vec2 halfpixel;
uniform float offset;
varying vec2 v_coords;

void main() {
    vec4 sum = texture2D(tex, v_coords) * 4.0;
    sum += texture2D(tex, v_coords - halfpixel.xy * offset);
    sum += texture2D(tex, v_coords + halfpixel.xy * offset);
    sum += texture2D(tex, v_coords + vec2(halfpixel.x, -halfpixel.y) * offset);
    sum += texture2D(tex, v_coords - vec2(halfpixel.x, -halfpixel.y) * offset);
    gl_FragColor = sum / 8.0;
}
"#;

pub const KAWASE_UPSAMPLE_FRAG: &str = r#"
precision mediump float;
uniform sampler2D tex;
uniform vec2 halfpixel;
uniform float offset;
varying vec2 v_coords;

void main() {
    vec4 sum = texture2D(tex, v_coords + vec2(-halfpixel.x * 2.0, 0.0) * offset);
    sum += texture2D(tex, v_coords + vec2(-halfpixel.x, halfpixel.y) * offset) * 2.0;
    sum += texture2D(tex, v_coords + vec2(0.0, halfpixel.y * 2.0) * offset);
    sum += texture2D(tex, v_coords + vec2(halfpixel.x, halfpixel.y) * offset) * 2.0;
    sum += texture2D(tex, v_coords + vec2(halfpixel.x * 2.0, 0.0) * offset);
    sum += texture2D(tex, v_coords + vec2(halfpixel.x, -halfpixel.y) * offset) * 2.0;
    sum += texture2D(tex, v_coords + vec2(0.0, -halfpixel.y * 2.0) * offset);
    sum += texture2D(tex, v_coords + vec2(-halfpixel.x, -halfpixel.y) * offset) * 2.0;
    gl_FragColor = sum / 12.0;
}
"#;
EOF

# 4. 建立 SSD 標題列、紅黃綠按鈕碰撞偵測與真正最小化佇列模組 src/ssd.rs
cat > "$COMP_DIR/src/ssd.rs" <<'EOF'
use smithay::{
    backend::renderer::element::solid::SolidColorRenderElement,
    desktop::Window,
    utils::{Logical, Physical, Point, Rectangle, Scale, Size},
};

pub const TITLEBAR_HEIGHT: i32 = 32;
pub const BORDER_WIDTH: i32 = 1;
pub const BTN_SIZE: i32 = 13;
pub const BTN_GAP: i32 = 8;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TitlebarHit {
    Close,
    Maximize,
    Minimize,
    DragTitle,
    None,
}

#[derive(Debug, Clone)]
pub struct MinimizedEntry {
    pub window: Window,
    pub saved_loc: Point<i32, Logical>,
}

/// 計算標題列與右側紅（關閉）、綠（最大化）、黃（最小化）按鈕碰撞區域
pub fn hit_test_ssd(win_loc: Point<i32, Logical>, win_w: i32, pointer: Point<f64, Logical>) -> TitlebarHit {
    let px = pointer.x as i32;
    let py = pointer.y as i32;
    let bar_top = win_loc.y - TITLEBAR_HEIGHT;
    let bar_rect: Rectangle<i32, Logical> =
        Rectangle::new(Point::from((win_loc.x, bar_top)), Size::from((win_w, TITLEBAR_HEIGHT)));

    if !bar_rect.contains(Point::from((px, py))) {
        return TitlebarHit::None;
    }

    let cy = bar_top + (TITLEBAR_HEIGHT - BTN_SIZE) / 2;
    let close_x = win_loc.x + win_w - 14 - BTN_SIZE;
    let max_x   = close_x - BTN_GAP - BTN_SIZE;
    let min_x   = max_x - BTN_GAP - BTN_SIZE;

    let close_r = Rectangle::new(Point::from((close_x - 3, cy - 3)), Size::from((BTN_SIZE + 6, BTN_SIZE + 6)));
    let max_r   = Rectangle::new(Point::from((max_x - 3, cy - 3)),   Size::from((BTN_SIZE + 6, BTN_SIZE + 6)));
    let min_r   = Rectangle::new(Point::from((min_x - 3, cy - 3)),   Size::from((BTN_SIZE + 6, BTN_SIZE + 6)));

    if close_r.contains(Point::from((px, py))) {
        TitlebarHit::Close
    } else if max_r.contains(Point::from((px, py))) {
        TitlebarHit::Maximize
    } else if min_r.contains(Point::from((px, py))) {
        TitlebarHit::Minimize
    } else {
        TitlebarHit::DragTitle
    }
}

/// 產生 Cedryu-Aura 玻璃標題列、微光邊框與紅／綠／黃按鈕渲染元素
pub fn build_ssd_elements(
    win_loc: Point<i32, Logical>,
    win_size: Size<i32, Logical>,
    focused: bool,
    scale: Scale<f64>,
) -> Vec<SolidColorRenderElement> {
    let mut elems = Vec::with_capacity(6);
    let w = win_size.w.max(120);
    let h = win_size.h.max(60);
    let bar_top = win_loc.y - TITLEBAR_HEIGHT;

    let to_phys = |x: i32, y: i32, rw: i32, rh: i32| -> Rectangle<i32, Physical> {
        Rectangle::<i32, Logical>::new(Point::from((x, y)), Size::from((rw, rh)))
            .to_f64()
            .to_physical(scale)
            .to_i32_round()
    };

    let cy = bar_top + (TITLEBAR_HEIGHT - BTN_SIZE) / 2;
    let close_x = win_loc.x + w - 14 - BTN_SIZE;
    let max_x   = close_x - BTN_GAP - BTN_SIZE;
    let min_x   = max_x - BTN_GAP - BTN_SIZE;

    // 注意：Smithay 渲染元素順序為「由前到後（Front-to-Back）」，按鈕必須排在標題列底色前面
    let (c_close, c_max, c_min) = if focused {
        (
            [1.000f32, 0.373, 0.341, 0.98], // 紅 #FF5F57 (Close)
            [0.157f32, 0.784, 0.251, 0.98], // 綠 #28C840 (Maximize)
            [0.996f32, 0.737, 0.180, 0.98], // 黃 #FEBC2E (Minimize)
        )
    } else {
        let dim = [0.26f32, 0.31, 0.41, 0.85];
        (dim, dim, dim)
    };

    elems.push(SolidColorRenderElement::new(
        smithay::backend::renderer::element::Id::new(),
        to_phys(close_x, cy, BTN_SIZE, BTN_SIZE),
        0,
        c_close,
        smithay::backend::renderer::element::Kind::Unspecified,
    ));
    elems.push(SolidColorRenderElement::new(
        smithay::backend::renderer::element::Id::new(),
        to_phys(max_x, cy, BTN_SIZE, BTN_SIZE),
        0,
        c_max,
        smithay::backend::renderer::element::Kind::Unspecified,
    ));
    elems.push(SolidColorRenderElement::new(
        smithay::backend::renderer::element::Id::new(),
        to_phys(min_x, cy, BTN_SIZE, BTN_SIZE),
        0,
        c_min,
        smithay::backend::renderer::element::Kind::Unspecified,
    ));

    // 標題列深靛玻璃底色 (#141B29)
    let bar_bg = if focused {
        [0.078f32, 0.106, 0.161, 0.94]
    } else {
        [0.063f32, 0.086, 0.133, 0.88]
    };
    elems.push(SolidColorRenderElement::new(
        smithay::backend::renderer::element::Id::new(),
        to_phys(win_loc.x, bar_top, w, TITLEBAR_HEIGHT),
        0,
        bar_bg,
        smithay::backend::renderer::element::Kind::Unspecified,
    ));

    // 外圍 1px 微光玻璃框線 (#3B4E6E) 與底部柔和陰影墊層
    let border_col = if focused {
        [0.231f32, 0.306, 0.431, 0.85]
    } else {
        [0.118f32, 0.157, 0.231, 0.70]
    };
    elems.push(SolidColorRenderElement::new(
        smithay::backend::renderer::element::Id::new(),
        to_phys(
            win_loc.x - BORDER_WIDTH,
            bar_top - BORDER_WIDTH,
            w + BORDER_WIDTH * 2,
            h + TITLEBAR_HEIGHT + BORDER_WIDTH * 2,
        ),
        0,
        border_col,
        smithay::backend::renderer::element::Kind::Unspecified,
    ));
    elems.push(SolidColorRenderElement::new(
        smithay::backend::renderer::element::Id::new(),
        to_phys(win_loc.x + 6, bar_top + 8, w + 4, h + TITLEBAR_HEIGHT + 4),
        0,
        [0.0, 0.0, 0.0, 0.34],
        smithay::backend::renderer::element::Kind::Unspecified,
    ));

    elems
}
EOF

echo "Initialized cedryu-comp workspace at $COMP_DIR"
