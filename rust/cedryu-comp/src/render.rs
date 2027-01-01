use smithay::{
    backend::renderer::{
        element::{
            render_elements,
            solid::SolidColorRenderElement,
            surface::WaylandSurfaceRenderElement,
            AsRenderElements, Id, Kind,
        },
        ImportAll, ImportMem, Renderer,
    },
    desktop::layer_map_for_output,
    output::Output,
    utils::{Logical, Physical, Point, Rectangle, Scale, Size},
    wayland::shell::wlr_layer::Layer,
};

use crate::Smallvil;

render_elements! {
    pub CedryuElement<R> where R: ImportAll + ImportMem;
    Wayland = WaylandSurfaceRenderElement<R>,
    Solid = SolidColorRenderElement,
}

pub fn build_cursor_elements(pos: Point<f64, Logical>, scale: Scale<f64>) -> Vec<SolidColorRenderElement> {
    let x = pos.x.round() as i32;
    let y = pos.y.round() as i32;
    let make = |dx: i32, dy: i32, w: i32, h: i32, col: [f32; 4]| {
        let rect: Rectangle<i32, Physical> =
            Rectangle::<i32, Logical>::new(Point::from((x + dx, y + dy)), Size::from((w, h)))
                .to_f64()
                .to_physical(scale)
                .to_i32_round();
        SolidColorRenderElement::new(Id::new(), rect, 0, col, Kind::Cursor)
    };
    let white = [0.97f32, 0.99, 1.0, 0.98];
    let cyan  = [0.22f32, 0.74, 0.97, 0.98];
    let dark  = [0.05f32, 0.08, 0.14, 0.92];
    vec![
        make(1, 1, 2, 14, white),
        make(3, 3, 2, 10, white),
        make(5, 5, 2, 7,  white),
        make(7, 7, 2, 4,  white),
        make(3, 5, 3, 5,  cyan),
        make(0, 0, 11, 16, dark),
    ]
}

fn push_layer_elements<R>(
    out: &mut Vec<CedryuElement<R>>,
    renderer: &mut R,
    output: &Output,
    target_layer: Layer,
    scale: Scale<f64>,
) where
    R: Renderer + ImportAll + ImportMem,
    R::TextureId: Clone + 'static,
{
    let map = layer_map_for_output(output);
    for layer in map.layers_on(target_layer) {
        if let Some(geo) = map.layer_geometry(layer) {
            let loc = geo.loc.to_physical_precise_round(scale);
            let elems: Vec<WaylandSurfaceRenderElement<R>> =
                AsRenderElements::<R>::render_elements(layer, renderer, loc, scale, 1.0);
            out.extend(elems.into_iter().map(CedryuElement::Wayland));
        }
    }
}

pub fn collect_render_elements<R>(
    state: &Smallvil,
    renderer: &mut R,
    output: &Output,
    scale: Scale<f64>,
    draw_cursor: bool,
) -> Vec<CedryuElement<R>>
where
    R: Renderer + ImportAll + ImportMem,
    R::TextureId: Clone + 'static,
{
    let mut elements = Vec::new();

    if draw_cursor {
        if let Some(ptr) = state.seat.get_pointer() {
            for c in build_cursor_elements(ptr.current_location(), scale) {
                elements.push(CedryuElement::Solid(c));
            }
        }
    }

    push_layer_elements(&mut elements, renderer, output, Layer::Overlay, scale);
    push_layer_elements(&mut elements, renderer, output, Layer::Top, scale);

    let focused_surf = state.seat.get_keyboard().and_then(|k| k.current_focus());
    for (idx, win) in state.space.elements().rev().enumerate() {
        if let Some(loc) = state.space.element_location(win) {
            let is_focused = focused_surf
                .as_ref()
                .and_then(|s| win.toplevel().map(|t| t.wl_surface() == s))
                .unwrap_or(idx == 0);
            let render_loc = (loc - win.geometry().loc).to_physical_precise_round(scale);
            let win_elems: Vec<WaylandSurfaceRenderElement<R>> =
                AsRenderElements::<R>::render_elements(win, renderer, render_loc, scale, 1.0);
            elements.extend(win_elems.into_iter().map(CedryuElement::Wayland));

            let ssd_elems = crate::ssd::build_ssd_elements(loc, win.geometry().size, is_focused, scale);
            elements.extend(ssd_elems.into_iter().map(CedryuElement::Solid));
        }
    }

    push_layer_elements(&mut elements, renderer, output, Layer::Bottom, scale);
    push_layer_elements(&mut elements, renderer, output, Layer::Background, scale);

    elements
}
