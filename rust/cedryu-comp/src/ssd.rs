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
    pub id: u64,
    pub app_id: String,
    pub title: String,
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
