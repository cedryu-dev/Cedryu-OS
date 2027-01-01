use smithay::{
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
impl XdgDecorationHandler for Smallvil {
    fn decoration_destroyed(&mut self, _toplevel: ToplevelSurface) {}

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
