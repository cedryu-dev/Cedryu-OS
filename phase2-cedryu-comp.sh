#!/usr/bin/env bash
set -euo pipefail
unset LD_LIBRARY_PATH
[ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"

IND="$HOME/dev/cedryu-independent"
BR="$IND/buildroot"
EXT="$IND/br2-external"
OVL="$IND/overlay"
COMP_DIR="$IND/rust/cedryu-comp"
REL="$IND/releases/v0.3.0-cedryu-comp-baremetal"
SYSROOT="$BR/output/host/x86_64-buildroot-linux-gnu/sysroot"
CC_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc"
AR_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc-ar"
STRIP_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-strip"
PKGCONF="$BR/output/host/bin/pkgconf"

SMITHAY_CHECKOUT="$(find "$HOME/.cargo/git/checkouts" -maxdepth 4 -type d -name smallvil -exec dirname {} \; | sort | tail -n1)"
echo "Smithay checkout: $SMITHAY_CHECKOUT"

# 1. 寫入統一渲染模組 src/render.rs（游標 -> Overlay -> Top -> 視窗+SSD標題列 -> Bottom -> Background）
cat > "$COMP_DIR/src/render.rs" <<'EOF'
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

fn build_cursor_elements(pos: Point<f64, Logical>, scale: Scale<f64>) -> Vec<SolidColorRenderElement> {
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
EOF

# 2. 寫入 wlr-layer-shell 與 xdg-decoration (ServerSide) 處理器 src/handlers/layer_shell.rs
cat > "$COMP_DIR/src/handlers/layer_shell.rs" <<'EOF'
use smithay::{
    delegate_layer_shell, delegate_xdg_decoration,
    desktop::{layer_map_for_output, LayerSurface as DesktopLayerSurface, WindowSurfaceType},
    output::Output,
    reexports::{
        wayland_protocols::xdg::decoration::zv1::server::zxdg_toplevel_decoration_v1::Mode,
        wayland_server::protocol::{wl_output::WlOutput, wl_surface::WlSurface},
    },
    utils::SERIAL_COUNTER,
    wayland::{
        compositor::{get_parent, with_states},
        shell::{
            wlr_layer::{
                Layer, LayerSurface, LayerSurfaceData, WlrLayerShellHandler, WlrLayerShellState,
            },
            xdg::{
                decoration::XdgDecorationHandler,
                ToplevelSurface,
            },
        },
    },
};

use crate::Smallvil;

impl WlrLayerShellHandler for Smallvil {
    fn shell_state(&mut self) -> &mut WlrLayerShellState {
        &mut self.layer_shell_state
    }

    fn new_layer_surface(
        &mut self,
        surface: LayerSurface,
        wl_output: Option<WlOutput>,
        _layer: Layer,
        namespace: String,
    ) {
        let output = wl_output
            .as_ref()
            .and_then(Output::from_resource)
            .or_else(|| self.space.outputs().next().cloned());
        if let Some(output) = output {
            let mut map = layer_map_for_output(&output);
            let _ = map.map_layer(&DesktopLayerSurface::new(surface, namespace));
        }
    }

    fn layer_destroyed(&mut self, surface: LayerSurface) {
        if let Some((mut map, layer)) = self.space.outputs().find_map(|o| {
            let map = layer_map_for_output(o);
            let found = map
                .layers()
                .find(|&layer| layer.layer_surface() == &surface)
                .cloned();
            found.map(|l| (map, l))
        }) {
            map.unmap_layer(&layer);
            map.arrange();
        }

        let top_surf = self
            .space
            .elements()
            .next_back()
            .and_then(|w| w.toplevel().map(|t| t.wl_surface().clone()));
        if let Some(kbd) = self.seat.get_keyboard() {
            let serial = SERIAL_COUNTER.next_serial();
            kbd.set_focus(self, top_surf, serial);
        }
    }
}

delegate_layer_shell!(Smallvil);

impl XdgDecorationHandler for Smallvil {
    fn new_decoration(&mut self, toplevel: ToplevelSurface) {
        toplevel.with_pending_state(|state| {
            state.decoration_mode = Some(Mode::ServerSide);
        });
        toplevel.send_configure();
    }

    fn request_mode(&mut self, toplevel: ToplevelSurface, _mode: Mode) {
        toplevel.with_pending_state(|state| {
            state.decoration_mode = Some(Mode::ServerSide);
        });
        toplevel.send_configure();
    }

    fn unset_mode(&mut self, toplevel: ToplevelSurface) {
        toplevel.with_pending_state(|state| {
            state.decoration_mode = Some(Mode::ServerSide);
        });
        toplevel.send_configure();
    }
}

delegate_xdg_decoration!(Smallvil);

pub fn handle_layer_commit(state: &mut Smallvil, surface: &WlSurface) {
    let mut root = surface.clone();
    while let Some(parent) = get_parent(&root) {
        root = parent;
    }

    let mut grant_focus = false;
    let outputs: Vec<Output> = state.space.outputs().cloned().collect();
    for output in outputs {
        let mut map = layer_map_for_output(&output);
        if let Some(layer) = map
            .layer_for_surface(&root, WindowSurfaceType::TOPLEVEL)
            .cloned()
        {
            let initial_sent = with_states(&root, |states| {
                states
                    .data_map
                    .get::<LayerSurfaceData>()
                    .map(|d| d.lock().unwrap().initial_configure_sent)
                    .unwrap_or(true)
            });
            map.arrange();
            if !initial_sent {
                layer.layer_surface().send_configure();
            }
            if layer.layer() == Layer::Overlay && layer.can_receive_keyboard_focus() {
                grant_focus = true;
            }
        }
    }

    if grant_focus {
        if let Some(kbd) = state.seat.get_keyboard() {
            let serial = SERIAL_COUNTER.next_serial();
            kbd.set_focus(state, Some(root), serial);
        }
    }
}
EOF

# 3. 偵測本地 Smithay DRM API 簽名，產生 src/udev.rs 並修補現有模組
python3 - "$SMITHAY_CHECKOUT" "$COMP_DIR" <<'PYEOF'
import sys, os, re

checkout, comp_dir = sys.argv[1], sys.argv[2]

exp_gbm_p = os.path.join(checkout, "src/backend/drm/exporter/gbm.rs")
exp_txt = open(exp_gbm_p, encoding="utf-8").read() if os.path.exists(exp_gbm_p) else ""
uses_node_filter = "NodeFilter" in exp_txt

drm_comp_p = os.path.join(checkout, "src/backend/drm/compositor/mod.rs")
drm_comp_txt = open(drm_comp_p, encoding="utf-8").read() if os.path.exists(drm_comp_p) else ""
m_rf = re.search(r"pub fn render_frame\b[^{]+", drm_comp_txt)
rf_sig = m_rf.group(0) if m_rf else ""
uses_frame_flags = "FrameFlags" in rf_sig

m_new = re.search(r"pub fn new\b[^{]+", drm_comp_txt)
new_sig = m_new.group(0) if m_new else ""
has_fb_size_arg = "framebuffer_size" in new_sig

print("Detected Smithay DRM API:", {
    "NodeFilter": uses_node_filter,
    "FrameFlags": uses_frame_flags,
    "fb_size_arg": has_fb_size_arg,
})
if new_sig:
    print("DrmCompositor::new sig:", " ".join(new_sig.split())[:220])

exporter_import = (
    "exporter::gbm::{GbmFramebufferExporter, NodeFilter},"
    if uses_node_filter
    else "exporter::gbm::GbmFramebufferExporter,"
)
exporter_ctor = (
    "GbmFramebufferExporter::new(gbm.clone(), NodeFilter::None)"
    if uses_node_filter
    else "GbmFramebufferExporter::new(gbm.clone(), None)"
)
frame_flags_import = (
    "compositor::{DrmCompositor, FrameFlags},"
    if uses_frame_flags
    else "compositor::DrmCompositor,"
)
render_frame_call = (
    "comp.render_frame(&mut renderer, &elements, clear_color, FrameFlags::empty())"
    if uses_frame_flags
    else "comp.render_frame(&mut renderer, &elements, clear_color)"
)
fb_size_line = (
    "        Size::from((mode.size().0 as u32, mode.size().1 as u32)),\n"
    if has_fb_size_arg
    else ""
)

udev_rs = (
    "use std::{\n"
    "    cell::{Cell, RefCell},\n"
    "    rc::Rc,\n"
    "    time::Duration,\n"
    "};\n\n"
    "use smithay::{\n"
    "    backend::{\n"
    "        allocator::{\n"
    "            gbm::{GbmAllocator, GbmBufferFlags, GbmDevice},\n"
    "            Fourcc,\n"
    "        },\n"
    "        drm::{\n"
    f"            {frame_flags_import}\n"
    f"            {exporter_import}\n"
    "            DrmDevice, DrmDeviceFd, DrmEvent,\n"
    "        },\n"
    "        egl::{EGLContext, EGLDisplay},\n"
    "        libinput::{LibinputInputBackend, LibinputSessionInterface},\n"
    "        renderer::{gles::GlesRenderer, ImportDma},\n"
    "        session::{libseat::LibSeatSession, Event as SessionEvent, Session},\n"
    "        udev::UdevBackend,\n"
    "    },\n"
    "    desktop::layer_map_for_output,\n"
    "    output::{Mode as OutputMode, Output, PhysicalProperties, Subpixel},\n"
    "    reexports::{\n"
    "        calloop::{\n"
    "            timer::{TimeoutAction, Timer},\n"
    "            EventLoop,\n"
    "        },\n"
    "        drm::control::{connector, crtc, Device as ControlDevice, ModeTypeFlags},\n"
    "        input::Libinput,\n"
    "        rustix::fs::OFlags,\n"
    "    },\n"
    "    utils::{DeviceFd, Scale, Size, Transform},\n"
    "};\n\n"
    "use crate::{render::collect_render_elements, Smallvil};\n\n"
    "type CedryuDrmCompositor = DrmCompositor<\n"
    "    GbmAllocator<DrmDeviceFd>,\n"
    "    GbmFramebufferExporter<DrmDeviceFd>,\n"
    "    (),\n"
    "    DrmDeviceFd,\n"
    ">;\n\n"
    "pub fn init_udev(\n"
    "    event_loop: &mut EventLoop<Smallvil>,\n"
    "    state: &mut Smallvil,\n"
    ") -> Result<(), Box<dyn std::error::Error>> {\n"
    "    let (mut session, notifier) = LibSeatSession::new()?;\n"
    "    let seat_name = session.seat();\n"
    "    tracing::info!(\"Cedryu DRM: opened libseat session on seat {seat_name}\");\n\n"
    "    let udev = UdevBackend::new(&seat_name)?;\n"
    "    let primary_path = udev\n"
    "        .device_list()\n"
    "        .next()\n"
    "        .map(|(_, path)| path.to_path_buf())\n"
    "        .ok_or(\"No DRM GPU device found via udev\")?;\n"
    "    tracing::info!(\"Cedryu DRM: using GPU {}\", primary_path.display());\n\n"
    "    let raw_fd = session.open(\n"
    "        &primary_path,\n"
    "        OFlags::RDWR | OFlags::CLOEXEC | OFlags::NOCTTY | OFlags::NONBLOCK,\n"
    "    )?;\n"
    "    let drm_fd = DrmDeviceFd::new(DeviceFd::from(raw_fd));\n\n"
    "    let (drm, drm_notifier) = DrmDevice::new(drm_fd.clone(), true)?;\n"
    "    let gbm = GbmDevice::new(drm_fd)?;\n"
    "    let egl_display = unsafe { EGLDisplay::new(gbm.clone())? };\n"
    "    let egl_context = EGLContext::new(&egl_display)?;\n"
    "    let mut renderer = unsafe { GlesRenderer::new(egl_context)? };\n\n"
    "    let res = drm.resource_handles()?;\n"
    "    let mut chosen_conn = None;\n"
    "    for &conn_h in res.connectors() {\n"
    "        let info = drm.get_connector(conn_h, true)?;\n"
    "        if info.state() == connector::State::Connected && !info.modes().is_empty() {\n"
    "            chosen_conn = Some(info);\n"
    "            break;\n"
    "        }\n"
    "    }\n"
    "    let conn = chosen_conn.ok_or(\"No connected DRM display connector found\")?;\n"
    "    let mode = conn\n"
    "        .modes()\n"
    "        .iter()\n"
    "        .find(|m| m.mode_type().contains(ModeTypeFlags::PREFERRED))\n"
    "        .copied()\n"
    "        .unwrap_or(conn.modes()[0]);\n\n"
    "    let crtc_handle: crtc::Handle = conn\n"
    "        .current_encoder()\n"
    "        .and_then(|e| drm.get_encoder(e).ok())\n"
    "        .and_then(|e| e.crtc())\n"
    "        .or_else(|| {\n"
    "            conn.encoders().iter().find_map(|&enc_h| {\n"
    "                let enc = drm.get_encoder(enc_h).ok()?;\n"
    "                res.filter_crtcs(enc.possible_crtcs()).into_iter().next()\n"
    "            })\n"
    "        })\n"
    "        .ok_or(\"No usable CRTC found for connected display\")?;\n\n"
    "    let drm_surface = drm.create_surface(crtc_handle, mode, &[conn.handle()])?;\n"
    "    let allocator = GbmAllocator::new(\n"
    "        gbm.clone(),\n"
    "        GbmBufferFlags::RENDERING | GbmBufferFlags::SCANOUT,\n"
    "    );\n"
    f"    let exporter = {exporter_ctor};\n\n"
    "    let output_name = format!(\"{:?}-{}\", conn.interface(), conn.interface_id());\n"
    "    let out_mode = OutputMode {\n"
    "        size: (mode.size().0 as i32, mode.size().1 as i32).into(),\n"
    "        refresh: (mode.vrefresh() * 1000) as i32,\n"
    "    };\n"
    "    let output = Output::new(\n"
    "        output_name.clone(),\n"
    "        PhysicalProperties {\n"
    "            size: (0, 0).into(),\n"
    "            subpixel: Subpixel::Unknown,\n"
    "            make: \"Cedryu\".into(),\n"
    "            model: output_name,\n"
    "        },\n"
    "    );\n"
    "    let _global = output.create_global::<Smallvil>(&state.display_handle);\n"
    "    output.change_current_state(\n"
    "        Some(out_mode),\n"
    "        Some(Transform::Normal),\n"
    "        None,\n"
    "        Some((0, 0).into()),\n"
    "    );\n"
    "    output.set_preferred(out_mode);\n"
    "    state.space.map_output(&output, (0, 0));\n\n"
    "    let renderer_formats = renderer.dmabuf_formats();\n"
    "    let color_formats = [Fourcc::Argb8888, Fourcc::Xrgb8888];\n"
    "    let drm_comp: Rc<RefCell<CedryuDrmCompositor>> = Rc::new(RefCell::new(DrmCompositor::new(\n"
    "        &output,\n"
    "        drm_surface,\n"
    "        None,\n"
    "        allocator,\n"
    "        exporter,\n"
    "        color_formats,\n"
    "        renderer_formats,\n"
    f"{fb_size_line}"
    "        Some(gbm),\n"
    "    )?));\n\n"
    "    let handle = event_loop.handle();\n\n"
    "    let mut libinput_ctx = Libinput::new_with_udev::<LibinputSessionInterface<LibSeatSession>>(\n"
    "        session.clone().into(),\n"
    "    );\n"
    "    libinput_ctx\n"
    "        .udev_assign_seat(&seat_name)\n"
    "        .map_err(|_| \"Failed to assign seat to libinput\")?;\n"
    "    let mut libinput_for_session = libinput_ctx.clone();\n"
    "    let libinput_backend = LibinputInputBackend::new(libinput_ctx);\n"
    "    handle.insert_source(libinput_backend, |event, _, state| {\n"
    "        state.process_input_event(event);\n"
    "    })?;\n\n"
    "    handle.insert_source(notifier, move |event, _, _state| {\n"
    "        let _keep_alive = &session;\n"
    "        match event {\n"
    "            SessionEvent::PauseSession => libinput_for_session.suspend(),\n"
    "            SessionEvent::ActivateSession => {\n"
    "                let _ = libinput_for_session.resume();\n"
    "            }\n"
    "        }\n"
    "    })?;\n\n"
    "    let vblank_ready = Rc::new(Cell::new(true));\n"
    "    let vb_flag = vblank_ready.clone();\n"
    "    let comp_vb = drm_comp.clone();\n"
    "    handle.insert_source(drm_notifier, move |event, _, _state| {\n"
    "        if matches!(event, DrmEvent::VBlank(_)) {\n"
    "            let _ = comp_vb.borrow_mut().frame_submitted();\n"
    "            vb_flag.set(true);\n"
    "        }\n"
    "    })?;\n\n"
    "    let out_for_timer = output.clone();\n"
    "    let vb_timer = vblank_ready.clone();\n"
    "    let comp_timer = drm_comp.clone();\n"
    "    handle.insert_source(Timer::immediate(), move |_, _, state| {\n"
    "        let _keep_drm = &drm;\n"
    "        let _keep_udev = &udev;\n"
    "        if vb_timer.get() {\n"
    "            let elements = collect_render_elements(\n"
    "                state,\n"
    "                &mut renderer,\n"
    "                &out_for_timer,\n"
    "                Scale::from(1.0),\n"
    "                true,\n"
    "            );\n"
    "            let clear_color = [0.043f32, 0.063, 0.125, 1.0];\n"
    "            let mut comp = comp_timer.borrow_mut();\n"
    f"            if let Ok(res) = {render_frame_call} {{\n"
    "                if !res.is_empty {\n"
    "                    if comp.queue_frame(()).is_ok() {\n"
    "                        vb_timer.set(false);\n"
    "                    }\n"
    "                }\n"
    "            }\n"
    "        }\n\n"
    "        let elapsed = state.start_time.elapsed();\n"
    "        state.space.elements().for_each(|window| {\n"
    "            window.send_frame(&out_for_timer, elapsed, Some(Duration::ZERO), |_, _| {\n"
    "                Some(out_for_timer.clone())\n"
    "            });\n"
    "        });\n"
    "        {\n"
    "            let map = layer_map_for_output(&out_for_timer);\n"
    "            for layer in map.layers() {\n"
    "                layer.send_frame(&out_for_timer, elapsed, Some(Duration::ZERO), |_, _| {\n"
    "                    Some(out_for_timer.clone())\n"
    "                });\n"
    "            }\n"
    "        }\n"
    "        state.space.refresh();\n"
    "        state.popups.cleanup();\n"
    "        let _ = state.display_handle.flush_clients();\n\n"
    "        TimeoutAction::ToDuration(Duration::from_millis(16))\n"
    "    })?;\n\n"
    "    let _: Option<Size<u32, smithay::utils::Physical>> = None;\n"
    "    Ok(())\n"
    "}\n"
)
open(os.path.join(comp_dir, "src/udev.rs"), "w", encoding="utf-8").write(udev_rs)
print("Generated src/udev.rs")

# 4. src/handlers/mod.rs & compositor.rs
hmod_p = os.path.join(comp_dir, "src/handlers/mod.rs")
hmod = open(hmod_p, encoding="utf-8").read()
if "pub mod layer_shell;" not in hmod:
    hmod += "\npub mod layer_shell;\n"
    open(hmod_p, "w", encoding="utf-8").write(hmod)
    print("FIXED src/handlers/mod.rs")

hcomp_p = os.path.join(comp_dir, "src/handlers/compositor.rs")
hcomp = open(hcomp_p, encoding="utf-8").read()
if "handle_layer_commit" not in hcomp:
    anchor = "xdg_shell::handle_commit(&mut self.popups, &self.space, surface);"
    if anchor in hcomp:
        hcomp = hcomp.replace(
            anchor,
            anchor + "\n        crate::handlers::layer_shell::handle_layer_commit(self, surface);",
            1,
        )
        open(hcomp_p, "w", encoding="utf-8").write(hcomp)
        print("FIXED src/handlers/compositor.rs")

# 5. src/state.rs
state_p = os.path.join(comp_dir, "src/state.rs")
st = open(state_p, encoding="utf-8").read()
if "layer_shell_state" not in st:
    st = st.replace(
        "pub xdg_shell_state: XdgShellState,",
        "pub xdg_shell_state: XdgShellState,\n"
        "    pub layer_shell_state: smithay::wayland::shell::wlr_layer::WlrLayerShellState,\n"
        "    pub xdg_decoration_state: smithay::wayland::shell::xdg::decoration::XdgDecorationState,",
        1,
    )
    st = st.replace(
        "let xdg_shell_state = XdgShellState::new::<Self>(&dh);",
        "let xdg_shell_state = XdgShellState::new::<Self>(&dh);\n"
        "        let layer_shell_state = smithay::wayland::shell::wlr_layer::WlrLayerShellState::new::<Self>(&dh);\n"
        "        let xdg_decoration_state = smithay::wayland::shell::xdg::decoration::XdgDecorationState::new::<Self>(&dh);",
        1,
    )
    st = st.replace(
        "xdg_shell_state,",
        "xdg_shell_state,\n            layer_shell_state,\n            xdg_decoration_state,",
        1,
    )
    su_m = re.search(r"pub fn surface_under\([^)]*\)\s*->([^{]+)\{", st)
    if su_m:
        ret_sig = su_m.group(1)
        pos_expr = "(loc + geo.loc).to_f64()" if "f64" in ret_sig else "(loc + geo.loc)"
        layer_hit = (
            "\n        if let Some(output) = self.space.outputs().next() {\n"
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
            f"                            return Some((surf, {pos_expr}));\n"
            "                        }\n"
            "                    }\n"
            "                }\n"
            "            }\n"
            "        }\n"
        )
        st = st[:su_m.end()] + layer_hit + st[su_m.end():]
    open(state_p, "w", encoding="utf-8").write(st)
    print("FIXED src/state.rs")

# 6. src/winit.rs
winit_p = os.path.join(comp_dir, "src/winit.rs")
wt = open(winit_p, encoding="utf-8").read()
if "collect_render_elements" not in wt:
    pattern = re.compile(r"let mut ssd_elems = Vec::new\(\);.*?\.unwrap\(\);", re.DOTALL)
    replacement = (
        "let elements = crate::render::collect_render_elements(\n"
        "                        state,\n"
        "                        renderer,\n"
        "                        &output,\n"
        "                        smithay::utils::Scale::from(1.0),\n"
        "                        false,\n"
        "                    );\n"
        "                    damage_tracker\n"
        "                        .render_output(\n"
        "                            renderer,\n"
        "                            &mut framebuffer,\n"
        "                            0,\n"
        "                            &elements,\n"
        "                            [0.043, 0.063, 0.125, 1.0],\n"
        "                        )\n"
        "                        .unwrap();"
    )
    wt_new, cnt = pattern.subn(replacement, wt, count=1)
    if cnt == 1:
        open(winit_p, "w", encoding="utf-8").write(wt_new)
        print("FIXED src/winit.rs (unified collect_render_elements)")

# 7. src/input.rs: 借用安全的系統快捷鍵 + 相對滑鼠移動
inp_p = os.path.join(comp_dir, "src/input.rs")
it = open(inp_p, encoding="utf-8").read()

if "CEDRYU_KEYBINDS" not in it:
    kbd_pat = re.compile(
        r"let\s+handle\s*=\s*self\.seat\.get_keyboard\(\)\.unwrap\(\);\s*"
        r"handle\.input::<[^;]+FilterResult::Forward\s*\}\s*\);",
        re.DOTALL,
    )
    kbd_repl = (
        "// CEDRYU_KEYBINDS\n"
        "                let handle = self.seat.get_keyboard().unwrap();\n"
        "                let action: Option<&'static str> = handle.input(\n"
        "                    self,\n"
        "                    event.key_code(),\n"
        "                    event.state(),\n"
        "                    serial,\n"
        "                    time,\n"
        "                    |_, modifiers, keysym| {\n"
        "                        if event.state() == KeyState::Pressed {\n"
        "                            use smithay::input::keyboard::Keysym;\n"
        "                            let sym = keysym.modified_sym();\n"
        "                            if modifiers.alt && sym == Keysym::space {\n"
        "                                return FilterResult::Intercept(\"launcher\");\n"
        "                            }\n"
        "                            if modifiers.alt && sym == Keysym::Return {\n"
        "                                return FilterResult::Intercept(\"term\");\n"
        "                            }\n"
        "                            if modifiers.alt && (sym == Keysym::q || sym == Keysym::F4) {\n"
        "                                return FilterResult::Intercept(\"close\");\n"
        "                            }\n"
        "                            if modifiers.alt && !modifiers.shift && (sym == Keysym::m || sym == Keysym::M) {\n"
        "                                return FilterResult::Intercept(\"min\");\n"
        "                            }\n"
        "                            if modifiers.alt && modifiers.shift && (sym == Keysym::m || sym == Keysym::M) {\n"
        "                                return FilterResult::Intercept(\"restore\");\n"
        "                            }\n"
        "                            if modifiers.alt && sym == Keysym::Tab {\n"
        "                                return FilterResult::Intercept(\"cycle\");\n"
        "                            }\n"
        "                            if (modifiers.logo || modifiers.alt) && modifiers.shift && (sym == Keysym::e || sym == Keysym::E) {\n"
        "                                return FilterResult::Intercept(\"quit\");\n"
        "                            }\n"
        "                        }\n"
        "                        FilterResult::Forward\n"
        "                    },\n"
        "                );\n"
        "                if let Some(act) = action {\n"
        "                    match act {\n"
        "                        \"launcher\" => { let _ = std::process::Command::new(\"/usr/bin/cedryu-launcher\").spawn(); }\n"
        "                        \"term\" => { let _ = std::process::Command::new(\"foot\").spawn(); }\n"
        "                        \"close\" => {\n"
        "                            if let Some(win) = self.space.elements().next_back().cloned() {\n"
        "                                if let Some(t) = win.toplevel() { t.send_close(); }\n"
        "                            }\n"
        "                        }\n"
        "                        \"min\" => {\n"
        "                            if let Some(win) = self.space.elements().next_back().cloned() {\n"
        "                                self.minimize_window(win);\n"
        "                            }\n"
        "                        }\n"
        "                        \"restore\" => self.restore_last_minimized(),\n"
        "                        \"cycle\" => {\n"
        "                            if !self.minimized_windows.is_empty() {\n"
        "                                self.restore_last_minimized();\n"
        "                            } else if let Some(win) = self.space.elements().next().cloned() {\n"
        "                                self.space.raise_element(&win, true);\n"
        "                                if let Some(surf) = win.toplevel().map(|t| t.wl_surface().clone()) {\n"
        "                                    if let Some(kbd) = self.seat.get_keyboard() {\n"
        "                                        kbd.set_focus(self, Some(surf), SERIAL_COUNTER.next_serial());\n"
        "                                    }\n"
        "                                }\n"
        "                            }\n"
        "                        }\n"
        "                        \"quit\" => self.loop_signal.stop(),\n"
        "                        _ => {}\n"
        "                    }\n"
        "                }"
    )
    it_new, cnt = kbd_pat.subn(kbd_repl, it, count=1)
    if cnt == 1:
        it = it_new
        print("FIXED src/input.rs (shortcuts)")

if "InputEvent::PointerMotion {" not in it and "InputEvent::PointerMotionAbsolute" in it:
    rel_hook = (
        "InputEvent::PointerMotion { event } => {\n"
        "                use smithay::backend::input::PointerMotionEvent;\n"
        "                let output = self.space.outputs().next().cloned();\n"
        "                let mut loc = self.seat.get_pointer().unwrap().current_location() + event.delta();\n"
        "                if let Some(out) = output {\n"
        "                    if let Some(geo) = self.space.output_geometry(&out) {\n"
        "                        loc.x = loc.x.clamp(0.0, (geo.size.w - 1).max(1) as f64);\n"
        "                        loc.y = loc.y.clamp(0.0, (geo.size.h - 1).max(1) as f64);\n"
        "                    }\n"
        "                }\n"
        "                let serial = SERIAL_COUNTER.next_serial();\n"
        "                let pointer = self.seat.get_pointer().unwrap();\n"
        "                let under = self.surface_under(loc);\n"
        "                pointer.motion(\n"
        "                    self,\n"
        "                    under,\n"
        "                    &MotionEvent {\n"
        "                        location: loc,\n"
        "                        serial,\n"
        "                        time: event.time_msec(),\n"
        "                    },\n"
        "                );\n"
        "                pointer.frame(self);\n"
        "            }\n"
        "            InputEvent::PointerMotionAbsolute"
    )
    it = it.replace("InputEvent::PointerMotionAbsolute", rel_hook, 1)
    print("FIXED src/input.rs (relative PointerMotion)")

open(inp_p, "w", encoding="utf-8").write(it)

# 8. src/main.rs: 雙後端自動切換（無 WAYLAND_DISPLAY -> 裸機 DRM/libseat，有 -> winit 巢狀）
main_p = os.path.join(comp_dir, "src/main.rs")
mt = open(main_p, encoding="utf-8").read()
if "pub mod render;" not in mt:
    mt = mt.replace("pub mod shaders;\n", "pub mod shaders;\npub mod render;\npub mod udev;\n", 1)

if "crate::udev::init_udev" not in mt:
    mt = mt.replace(
        "crate::winit::init_winit(&mut event_loop, &mut state)?;",
        "let bare_metal = std::env::var_os(\"WAYLAND_DISPLAY\").is_none()\n"
        "        || std::env::args().any(|a| a == \"--udev\");\n"
        "    if bare_metal {\n"
        "        crate::udev::init_udev(&mut event_loop, &mut state)?;\n"
        "    } else {\n"
        "        crate::winit::init_winit(&mut event_loop, &mut state)?;\n"
        "    }",
        1,
    )
    mt = re.sub(
        r'std::process::Command::new\("sh"\)\s*\.arg\("-c"\)\s*\.arg\([^\)]+\)\s*\.spawn\(\)\s*\.ok\(\);',
        'if bare_metal {\n'
        '        std::process::Command::new("sh")\n'
        '            .arg("-c")\n'
        '            .arg("if [ -f /usr/share/backgrounds/cedryu-bloom.png ]; then swaybg -i /usr/share/backgrounds/cedryu-bloom.png -m fill >/dev/null 2>&1 & else swaybg -c \'#0B1020\' >/dev/null 2>&1 & fi; /usr/bin/cedryu-shell-bar --top >/tmp/cedryu-topbar.log 2>&1 & /usr/bin/cedryu-shell-bar --dock >/tmp/cedryu-dock.log 2>&1 & sleep 0.45 && exec foot -T \'Cedryu OS — Pure Rust Compositor\' /usr/bin/cedryu-welcome")\n'
        '            .spawn()\n'
        '            .ok();\n'
        '    } else {\n'
        '        std::process::Command::new("sh")\n'
        '            .arg("-c")\n'
        '            .arg("sleep 0.25 && exec foot -T \'Cedryu Comp — Nested\'")\n'
        '            .spawn()\n'
        '            .ok();\n'
        '    }',
        mt,
        count=1,
    )
    open(main_p, "w", encoding="utf-8").write(mt)
    print("FIXED src/main.rs (auto bare-metal DRM/udev + nested winit)")
PYEOF

# 4. 交叉編譯 Phase 2 cedryu-comp 並安裝到 overlay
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
ls -lh "$OVL/usr/bin/cedryu-comp"

# 5. 更新 cedryu-session：有 3D 加速時預設直開 cedryu-comp（保留 niri/labwc 切換與無 3D 自動降級）
cat > "$OVL/usr/bin/cedryu-session" <<'EOF'
#!/bin/sh
UID_NUM="$(id -u)"
export XDG_RUNTIME_DIR="/run/user/${UID_NUM}"
mkdir -p "$XDG_RUNTIME_DIR"
chmod 0700 "$XDG_RUNTIME_DIR"

export XDG_SESSION_TYPE=wayland
[ -S /run/seatd.sock ] && export SEATD_SOCK=/run/seatd.sock

mkdir -p "$HOME/.config/niri" "$HOME/.config/labwc"
if [ ! -f "$HOME/.config/niri/.custom" ] && [ -f /etc/xdg/niri/config.kdl ]; then
  cp -f /etc/xdg/niri/config.kdl "$HOME/.config/niri/config.kdl"
fi
if [ ! -f "$HOME/.config/labwc/.custom" ]; then
  for f in rc.xml menu.xml environment autostart; do
    [ -f "/etc/xdg/labwc/$f" ] && cp -f "/etc/xdg/labwc/$f" "$HOME/.config/labwc/$f"
  done
  chmod 0755 "$HOME/.config/labwc/autostart" 2>/dev/null || true
fi

HAS_3D=1
if [ -f /sys/class/drm/card0/device/vendor ]; then
  VENDOR="$(cat /sys/class/drm/card0/device/vendor 2>/dev/null)"
  if [ "$VENDOR" = "0x1af4" ] || [ "$VENDOR" = "0x1234" ]; then
    if ! dmesg 2>/dev/null | grep -qiE 'virgl|\+virgl'; then
      HAS_3D=0
    fi
    export WLR_NO_HARDWARE_CURSORS=1
  fi
else
  HAS_3D=0
fi

WANT_WM="${CEDRYU_WM:-cedryu-comp}"
if [ "$WANT_WM" = "cedryu-comp" ] && [ -x /usr/bin/cedryu-comp ] && [ "$HAS_3D" = "1" ]; then
  export XDG_CURRENT_DESKTOP=cedryu-comp
  export RUST_LOG="${RUST_LOG:-info}"
  if command -v dbus-run-session >/dev/null 2>&1; then
    exec dbus-run-session -- /usr/bin/cedryu-comp --udev >/tmp/cedryu-comp.log 2>&1
  else
    exec /usr/bin/cedryu-comp --udev >/tmp/cedryu-comp.log 2>&1
  fi
elif [ "$WANT_WM" = "niri" ] && [ -x /usr/bin/niri ] && [ "$HAS_3D" = "1" ]; then
  export XDG_CURRENT_DESKTOP=niri
  if command -v dbus-run-session >/dev/null 2>&1; then
    exec dbus-run-session -- niri --session >/tmp/niri.log 2>&1
  else
    exec niri --session >/tmp/niri.log 2>&1
  fi
else
  [ "$HAS_3D" = "0" ] && export WLR_RENDERER=pixman
  export WLR_NO_HARDWARE_CURSORS=1
  export XDG_CURRENT_DESKTOP=labwc:wlroots
  echo "NOTE: fallback to labwc (WANT_WM=$WANT_WM, HAS_3D=$HAS_3D)" >/tmp/cedryu-comp.log
  if command -v dbus-run-session >/dev/null 2>&1; then
    exec dbus-run-session -- labwc >/tmp/labwc.log 2>&1
  else
    exec labwc >/tmp/labwc.log 2>&1
  fi
fi
EOF
chmod 0755 "$OVL/usr/bin/cedryu-session"

if [ -f "$OVL/etc/xdg/foot/foot.ini" ]; then
  sed -i 's|^preferred=client|preferred=server|' "$OVL/etc/xdg/foot/foot.ini"
fi

# 6. 重新打包 rootfs.erofs 並更新 v0.3.0 快照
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
ls -lh "$REL/"
echo "PHASE 2 CEDRYU-COMP BAREMETAL + LAYER-SHELL BUILT OK"
