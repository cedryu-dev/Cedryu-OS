#!/usr/bin/env bash
set -euo pipefail
unset LD_LIBRARY_PATH
[ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"

IND="$HOME/dev/cedryu-independent"
BR="$IND/buildroot"
EXT="$IND/br2-external"
OVL="$IND/overlay"
COMP_DIR="$IND/rust/cedryu-comp"
REL="$IND/releases/v0.2.0-cedryu-comp"
SYSROOT="$BR/output/host/x86_64-buildroot-linux-gnu/sysroot"
CC_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc"
AR_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc-ar"
STRIP_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-strip"
PKGCONF="$BR/output/host/bin/pkgconf"

# 1. 寫入不遮擋視窗內容的 src/ssd.rs（紅/綠/黃按鈕 + 標題列 + 4 條 1px 細框）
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

pub fn hit_test_ssd(win_loc: Point<i32, Logical>, win_w: i32, pointer: Point<f64, Logical>) -> TitlebarHit {
    let w = win_w.max(120);
    let px = pointer.x as i32;
    let py = pointer.y as i32;
    let bar_top = win_loc.y - TITLEBAR_HEIGHT;
    let bar_rect: Rectangle<i32, Logical> =
        Rectangle::new(Point::from((win_loc.x, bar_top)), Size::from((w, TITLEBAR_HEIGHT)));

    if !bar_rect.contains(Point::from((px, py))) {
        return TitlebarHit::None;
    }

    let cy = bar_top + (TITLEBAR_HEIGHT - BTN_SIZE) / 2;
    let close_x = win_loc.x + w - 14 - BTN_SIZE;
    let max_x   = close_x - BTN_GAP - BTN_SIZE;
    let min_x   = max_x - BTN_GAP - BTN_SIZE;

    let close_r: Rectangle<i32, Logical> = Rectangle::new(Point::from((close_x - 3, cy - 3)), Size::from((BTN_SIZE + 6, BTN_SIZE + 6)));
    let max_r: Rectangle<i32, Logical>   = Rectangle::new(Point::from((max_x - 3, cy - 3)),   Size::from((BTN_SIZE + 6, BTN_SIZE + 6)));
    let min_r: Rectangle<i32, Logical>   = Rectangle::new(Point::from((min_x - 3, cy - 3)),   Size::from((BTN_SIZE + 6, BTN_SIZE + 6)));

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

pub fn build_ssd_elements(
    win_loc: Point<i32, Logical>,
    win_size: Size<i32, Logical>,
    focused: bool,
    scale: Scale<f64>,
) -> Vec<SolidColorRenderElement> {
    let mut elems = Vec::with_capacity(8);
    let w = win_size.w.max(120);
    let h = win_size.h.max(60);
    let bar_top = win_loc.y - TITLEBAR_HEIGHT;

    let to_phys = |x: i32, y: i32, rw: i32, rh: i32| -> Rectangle<i32, Physical> {
        Rectangle::<i32, Logical>::new(Point::from((x, y)), Size::from((rw, rh)))
            .to_f64()
            .to_physical(scale)
            .to_i32_round()
    };

    let make_rect = |x: i32, y: i32, rw: i32, rh: i32, color: [f32; 4]| {
        SolidColorRenderElement::new(
            smithay::backend::renderer::element::Id::new(),
            to_phys(x, y, rw, rh),
            0,
            color,
            smithay::backend::renderer::element::Kind::Unspecified,
        )
    };

    let cy = bar_top + (TITLEBAR_HEIGHT - BTN_SIZE) / 2;
    let close_x = win_loc.x + w - 14 - BTN_SIZE;
    let max_x   = close_x - BTN_GAP - BTN_SIZE;
    let min_x   = max_x - BTN_GAP - BTN_SIZE;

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

    elems.push(make_rect(close_x, cy, BTN_SIZE, BTN_SIZE, c_close));
    elems.push(make_rect(max_x, cy, BTN_SIZE, BTN_SIZE, c_max));
    elems.push(make_rect(min_x, cy, BTN_SIZE, BTN_SIZE, c_min));

    let border_col = if focused {
        [0.231f32, 0.306, 0.431, 0.90]
    } else {
        [0.118f32, 0.157, 0.231, 0.75]
    };
    let full_h = h + TITLEBAR_HEIGHT;
    elems.push(make_rect(win_loc.x - BORDER_WIDTH, bar_top - BORDER_WIDTH, w + BORDER_WIDTH * 2, BORDER_WIDTH, border_col));
    elems.push(make_rect(win_loc.x - BORDER_WIDTH, win_loc.y + h, w + BORDER_WIDTH * 2, BORDER_WIDTH, border_col));
    elems.push(make_rect(win_loc.x - BORDER_WIDTH, bar_top, BORDER_WIDTH, full_h, border_col));
    elems.push(make_rect(win_loc.x + w, bar_top, BORDER_WIDTH, full_h, border_col));

    let bar_bg = if focused {
        [0.078f32, 0.106, 0.161, 0.94]
    } else {
        [0.063f32, 0.086, 0.133, 0.88]
    };
    elems.push(make_rect(win_loc.x, bar_top, w, TITLEBAR_HEIGHT, bar_bg));

    elems
}
EOF

# 2. 精準修補 winit.rs、handlers/xdg_shell.rs、input.rs 與 main.rs
python3 - "$COMP_DIR" <<'PYEOF'
import sys, os, re

comp_dir = sys.argv[1]

# (A) winit.rs: 接上 build_ssd_elements 並更新 render_output 泛型與底色
winit_p = os.path.join(comp_dir, "src/winit.rs")
wt = open(winit_p, encoding="utf-8").read()
wt = wt.replace("[0.1, 0.1, 0.1, 1.0]", "[0.043, 0.063, 0.125, 1.0]")

if "build_ssd_elements" not in wt:
    if "smithay::desktop::space::render_output::<" not in wt:
        print("ERROR: winit.rs 找不到 render_output::<")
        sys.exit(1)

    ssd_prep = """                    let mut ssd_elems = Vec::new();
                    for (idx, win) in state.space.elements().rev().enumerate() {
                        if let Some(loc) = state.space.element_location(win) {
                            ssd_elems.extend(crate::ssd::build_ssd_elements(
                                loc,
                                win.geometry().size,
                                idx == 0,
                                smithay::utils::Scale::from(1.0),
                            ));
                        }
                    }
                    smithay::desktop::space::render_output::<"""

    wt = wt.replace("smithay::desktop::space::render_output::<", ssd_prep, 1)
    wt, n_type = re.subn(
        r"WaylandSurfaceRenderElement<[^>]+>",
        "smithay::backend::renderer::element::solid::SolidColorRenderElement",
        wt,
        count=1,
    )
    if n_type == 0:
        print("WARN: turbofish 中未出現 WaylandSurfaceRenderElement<...>，保留原泛型寫法")
    if "&[]," in wt:
        wt = wt.replace("&[],", "&ssd_elems,", 1)
    else:
        print("ERROR: winit.rs 找不到 &[],")
        sys.exit(1)

    open(winit_p, "w", encoding="utf-8").write(wt)
    print("FIXED src/winit.rs (wired SSD rendering)")
else:
    print("SKIP  src/winit.rs (already wired)")

# (B) handlers/xdg_shell.rs: 避免 (0, 0) 把 32px 標題列切出畫面上緣
xdg_p = os.path.join(comp_dir, "src/handlers/xdg_shell.rs")
xt = open(xdg_p, encoding="utf-8").read()
old_map = "self.space.map_element(window, (0, 0), false);"
new_map = (
    "let count = self.space.elements().count() as i32;\n"
    "        let pos = (80 + (count % 6) * 36, 64 + (count % 6) * 36);\n"
    "        self.space.map_element(window, pos, true);"
)
if old_map in xt:
    xt = xt.replace(old_map, new_map, 1)
    open(xdg_p, "w", encoding="utf-8").write(xt)
    print("FIXED src/handlers/xdg_shell.rs (initial pos (80, 64) + cascade)")
else:
    print("SKIP  src/handlers/xdg_shell.rs (already updated)")

# (C) input.rs: 對齊按鈕寬度下限 + 在空白桌面按右鍵還原最近最小化的視窗
inp_p = os.path.join(comp_dir, "src/input.rs")
it = open(inp_p, encoding="utf-8").read()
it = it.replace("geo.size.w.max(200)", "geo.size.w.max(120)")

if "BTN_RIGHT_RESTORE" not in it:
    anchor = "if button == 0x110 && button_state == ButtonState::Pressed {"
    if anchor in it:
        right_hook = """// BTN_RIGHT_RESTORE: 在桌面空白處按右鍵還原最近最小化的視窗
                if button == 0x111 && button_state == ButtonState::Pressed {
                    let on_any_win = self.space.elements().any(|win| {
                        if let Some(loc) = self.space.element_location(win) {
                            let geo = win.geometry();
                            let w = geo.size.w.max(120);
                            let h = geo.size.h.max(60);
                            let px = pointer_location.x as i32;
                            let py = pointer_location.y as i32;
                            px >= loc.x && px <= loc.x + w && py >= loc.y - crate::ssd::TITLEBAR_HEIGHT && py <= loc.y + h
                        } else {
                            false
                        }
                    });
                    if !on_any_win && !self.minimized_windows.is_empty() {
                        self.restore_last_minimized();
                        return;
                    }
                }
                """
        it = it.replace(anchor, right_hook + anchor, 1)
        print("FIXED src/input.rs (aligned hitbox + right-click desktop restore)")
    else:
        print("SKIP  src/input.rs (anchor not found)")
else:
    print("SKIP  src/input.rs (already has right-click restore)")
open(inp_p, "w", encoding="utf-8").write(it)

# (D) main.rs: 巢狀模式不再 pkill 外層狀態列，直接開啟乾淨的 foot 終端視窗
main_p = os.path.join(comp_dir, "src/main.rs")
mt = open(main_p, encoding="utf-8").read()
if "pkill -x cedryu-shell-bar" in mt:
    mt = re.sub(
        r'"pkill -x cedryu-shell-bar[^"]*"',
        '"sleep 0.25 && exec foot -T \'Cedryu Comp — Pure Rust\'"',
        mt,
        count=1,
    )
    open(main_p, "w", encoding="utf-8").write(mt)
    print("FIXED src/main.rs (removed outer bar pkill)")
else:
    print("SKIP  src/main.rs (already clean)")
PYEOF

# 3. 交叉編譯 cedryu-comp 並更新 overlay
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

# 4. 重新打包 rootfs.erofs 並更新快照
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
ls -lh "$OVL/usr/bin/cedryu-comp" "$REL/rootfs.erofs"
echo "CEDRYU-COMP SSD + MINIMIZE + RESTORE BUILT OK"
