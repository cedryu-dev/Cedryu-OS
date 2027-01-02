use std::{ffi::OsString, sync::Arc};

use smithay::{
    desktop::{PopupManager, Space, Window, WindowSurfaceType},
    input::{Seat, SeatState},
    reexports::{
        calloop::{EventLoop, Interest, LoopSignal, Mode, PostAction, generic::Generic},
        wayland_server::{
            Display, DisplayHandle,
            backend::{ClientData, ClientId, DisconnectReason},
            protocol::wl_surface::WlSurface,
        },
    },
    utils::{Logical, Point},
    wayland::{
        compositor::{CompositorClientState, CompositorState},
        output::OutputManagerState,
        selection::data_device::DataDeviceState,
        shell::xdg::XdgShellState,
        shm::ShmState,
        socket::ListeningSocketSource,
    },
};

pub struct Smallvil {
    pub start_time: std::time::Instant,
    pub socket_name: OsString,
    pub display_handle: DisplayHandle,

    pub space: Space<Window>,
    pub minimized_windows: Vec<crate::ssd::MinimizedEntry>,
    pub next_min_id: u64,
    pub blur_enabled: bool,
    pub loop_signal: LoopSignal,

    // Smithay State
    pub compositor_state: CompositorState,
    pub xdg_shell_state: XdgShellState,
    pub layer_shell_state: smithay::wayland::shell::wlr_layer::WlrLayerShellState,
    pub xdg_decoration_state: smithay::wayland::shell::xdg::decoration::XdgDecorationState,
    pub shm_state: ShmState,
    pub output_manager_state: OutputManagerState,
    pub seat_state: SeatState<Smallvil>,
    pub data_device_state: DataDeviceState,
    pub popups: PopupManager,

    pub seat: Seat<Self>,
}

impl Smallvil {
    pub fn new(event_loop: &mut EventLoop<Self>, display: Display<Self>) -> Self {
        let start_time = std::time::Instant::now();

        let dh = display.handle();

        // Here we initialize implementations of some wayland protocols
        // Some of them require us to implement traits on the Smallvil state,
        // you can find those implementations in the `crate::handlers` module

        // Initialize protocols needed for displaying windows
        let compositor_state = CompositorState::new::<Self>(&dh);
        let xdg_shell_state = XdgShellState::new::<Self>(&dh);
        let layer_shell_state = smithay::wayland::shell::wlr_layer::WlrLayerShellState::new::<Self>(&dh);
        let xdg_decoration_state = smithay::wayland::shell::xdg::decoration::XdgDecorationState::new::<Self>(&dh);
        let shm_state = ShmState::new::<Self>(&dh, vec![]);
        let popups = PopupManager::default();

        let output_manager_state = OutputManagerState::new_with_xdg_output::<Self>(&dh);

        // Data device is responsible for clipboard and drag-and-drop
        let data_device_state = DataDeviceState::new::<Self>(&dh);

        // A seat is a group of keyboards, pointer and touch devices.
        // A seat typically has a pointer and maintains a keyboard focus and a pointer focus.
        let mut seat_state = SeatState::new();
        let mut seat: Seat<Self> = seat_state.new_wl_seat(&dh, "winit");

        // Notify clients that we have a keyboard, for the sake of the example we assume that keyboard is always present.
        // You may want to track keyboard hot-plug in real compositor.
        seat.add_keyboard(Default::default(), 200, 25).unwrap();

        // Notify clients that we have a pointer (mouse)
        // Here we assume that there is always pointer plugged in
        seat.add_pointer();

        // A space represents a two-dimensional plane. Windows and Outputs can be mapped onto it.
        //
        // Windows get a position and stacking order through mapping.
        // Outputs become views of a part of the Space and can be rendered via Space::render_output.
        let space = Space::default();

        // Setup a wayland socket that will be used to accept clients
        let socket_name = Self::init_wayland_listener(display, event_loop);
        Self::init_dock_ipc(event_loop);
        Self::write_minimized_tsv_slice(&[]);

        // Get the loop signal, used to stop the event loop
        let loop_signal = event_loop.get_signal();

        Self {
            start_time,
            display_handle: dh,

            space,
            minimized_windows: Vec::new(),
            next_min_id: 1,
            blur_enabled: std::env::var("CEDRYU_BLUR").map(|v| v != "0").unwrap_or(true),
            loop_signal,
            socket_name,

            compositor_state,
            xdg_shell_state,
            layer_shell_state,
            xdg_decoration_state,
            shm_state,
            output_manager_state,
            seat_state,
            data_device_state,
            popups,
            seat,
        }
    }

    fn init_wayland_listener(display: Display<Smallvil>, event_loop: &mut EventLoop<Self>) -> OsString {
        // Creates a new listening socket, automatically choosing the next available `wayland` socket name.
        let listening_socket = ListeningSocketSource::new_auto().unwrap();

        // Get the name of the listening socket.
        // Clients will connect to this socket.
        let socket_name = listening_socket.socket_name().to_os_string();

        let loop_handle = event_loop.handle();

        loop_handle
            .insert_source(listening_socket, move |client_stream, _, state| {
                // Inside the callback, you should insert the client into the display.
                //
                // You may also associate some data with the client when inserting the client.
                state
                    .display_handle
                    .insert_client(client_stream, Arc::new(ClientState::default()))
                    .unwrap();
            })
            .expect("Failed to init the wayland event source.");

        // You also need to add the display itself to the event loop, so that client events will be processed by wayland-server.
        loop_handle
            .insert_source(
                Generic::new(display, Interest::READ, Mode::Level),
                |_, display, state| {
                    // Safety: we don't drop the display
                    unsafe {
                        display.get_mut().dispatch_clients(state).unwrap();
                    }
                    Ok(PostAction::Continue)
                },
            )
            .unwrap();

        socket_name
    }

    pub fn layer_surface_under(&self, pos: Point<f64, Logical>) -> Option<(WlSurface, Point<f64, Logical>)> {
        if let Some(output) = self.space.outputs().next() {
            let map = smithay::desktop::layer_map_for_output(output);
            for target in [
                smithay::wayland::shell::wlr_layer::Layer::Overlay,
                smithay::wayland::shell::wlr_layer::Layer::Top,
            ] {
                if let Some(layer) = map.layer_under(target, pos) {
                    if let Some(geo) = map.layer_geometry(layer) {
                        if let Some((surf, loc)) = layer.surface_under(
                            pos - geo.loc.to_f64(),
                            smithay::desktop::WindowSurfaceType::ALL,
                        ) {
                            return Some((surf, (loc + geo.loc).to_f64()));
                        }
                    }
                }
            }
        }
        None
    }

    pub fn surface_under(&self, pos: Point<f64, Logical>) -> Option<(WlSurface, Point<f64, Logical>)> {
        if let Some(output) = self.space.outputs().next() {
            let map = smithay::desktop::layer_map_for_output(output);
            for target in [
                smithay::wayland::shell::wlr_layer::Layer::Overlay,
                smithay::wayland::shell::wlr_layer::Layer::Top,
            ] {
                if let Some(layer) = map.layer_under(target, pos) {
                    if let Some(geo) = map.layer_geometry(layer) {
                        if let Some((surf, loc)) = layer.surface_under(
                            pos - geo.loc.to_f64(),
                            smithay::desktop::WindowSurfaceType::ALL,
                        ) {
                            return Some((surf, (loc + geo.loc).to_f64()));
                        }
                    }
                }
            }
        }

        self.space.element_under(pos).and_then(|(window, location)| {
            window
                .surface_under(pos - location.to_f64(), WindowSurfaceType::ALL)
                .map(|(s, p)| (s, (p + location).to_f64()))
        })
    }
}

/// Data associated with a wayland client that connects to Smallvil.
/// One instance of this type per client.
#[derive(Default)]
pub struct ClientState {
    pub compositor_state: CompositorClientState,
}

impl ClientData for ClientState {
    fn initialized(&self, _client_id: ClientId) {}
    fn disconnected(&self, _client_id: ClientId, _reason: DisconnectReason) {}
}


impl Smallvil {
    fn runtime_file_path(leaf: &str) -> std::path::PathBuf {
        if let Some(dir) = std::env::var_os("XDG_RUNTIME_DIR").filter(|v| !v.is_empty()) {
            std::path::PathBuf::from(dir).join(leaf)
        } else {
            let uid = unsafe { libc::geteuid() };
            std::path::PathBuf::from(format!("/run/user/{uid}/{leaf}"))
        }
    }

    fn sanitize_tsv_field(s: &str, fallback: &str) -> String {
        let cleaned: String = s
            .chars()
            .map(|c| if matches!(c, '\t' | '\n' | '\r') { ' ' } else { c })
            .collect();
        let trimmed = cleaned.trim();
        if trimmed.is_empty() {
            fallback.to_string()
        } else {
            trimmed.chars().take(80).collect()
        }
    }

    fn extract_window_meta(window: &smithay::desktop::Window) -> (String, String) {
        if let Some(top) = window.toplevel() {
            let (app_id, title) = smithay::wayland::compositor::with_states(top.wl_surface(), |states| {
                if let Some(data) = states
                    .data_map
                    .get::<smithay::wayland::shell::xdg::XdgToplevelSurfaceData>()
                {
                    if let Ok(guard) = data.lock() {
                        let a = guard.app_id.clone().unwrap_or_default();
                        let t = guard.title.clone().unwrap_or_default();
                        return (a, t);
                    }
                }
                (String::new(), String::new())
            });
            let clean_app = Self::sanitize_tsv_field(&app_id, "window");
            let clean_title = Self::sanitize_tsv_field(&title, &clean_app);
            (clean_app, clean_title)
        } else {
            ("window".to_string(), "Window".to_string())
        }
    }

    pub fn write_minimized_tsv_slice(entries: &[crate::ssd::MinimizedEntry]) {
        let final_path = Self::runtime_file_path("cedryu-minimized.tsv");
        let tmp_path = Self::runtime_file_path("cedryu-minimized.tsv.tmp");
        let mut out = String::new();
        for e in entries {
            out.push_str(&format!("{}\t{}\t{}\n", e.id, e.app_id, e.title));
        }
        if std::fs::write(&tmp_path, out.as_bytes()).is_ok() {
            let _ = std::fs::rename(&tmp_path, &final_path);
        }
    }

    pub fn sync_minimized_ipc(&mut self) {
        use smithay::reexports::wayland_server::Resource;
        let before = self.minimized_windows.len();
        self.minimized_windows.retain(|e| {
            e.window
                .toplevel()
                .map(|t| t.wl_surface().is_alive())
                .unwrap_or(false)
        });
        if self.minimized_windows.len() != before {
            tracing::info!(
                "Pruned closed minimized windows: {} -> {}",
                before,
                self.minimized_windows.len()
            );
        }
        Self::write_minimized_tsv_slice(&self.minimized_windows);
    }

    pub fn prune_dead_minimized(&mut self) {
        use smithay::reexports::wayland_server::Resource;
        let has_dead = self.minimized_windows.iter().any(|e| {
            !e.window
                .toplevel()
                .map(|t| t.wl_surface().is_alive())
                .unwrap_or(false)
        });
        if has_dead {
            self.sync_minimized_ipc();
        }
    }

    fn activate_restored_window(&mut self, entry: crate::ssd::MinimizedEntry) {
        use smithay::utils::SERIAL_COUNTER;
        self.space.map_element(entry.window.clone(), entry.saved_loc, true);
        self.space.raise_element(&entry.window, true);
        if let Some(surf) = entry.window.toplevel().map(|t| t.wl_surface().clone()) {
            if let Some(kbd) = self.seat.get_keyboard() {
                kbd.set_focus(self, Some(surf), SERIAL_COUNTER.next_serial());
            }
        }
    }

    /// 真正最小化作用中視窗（從畫面 Space 卸載，寫入 TSV 供底部 Dock 即時顯示）
    pub fn minimize_window(&mut self, window: smithay::desktop::Window) {
        use smithay::utils::SERIAL_COUNTER;
        let saved_loc = self.space.element_location(&window).unwrap_or_default();
        let (app_id, title) = Self::extract_window_meta(&window);
        let id = self.next_min_id;
        self.next_min_id = self.next_min_id.wrapping_add(1).max(1);

        self.space.unmap_elem(&window);
        self.minimized_windows.push(crate::ssd::MinimizedEntry {
            id,
            app_id,
            title: title.clone(),
            window,
            saved_loc,
        });

        let next_focus = self
            .space
            .elements()
            .next_back()
            .and_then(|w| w.toplevel().map(|t| t.wl_surface().clone()));
        if let Some(kbd) = self.seat.get_keyboard() {
            kbd.set_focus(self, next_focus, SERIAL_COUNTER.next_serial());
        }

        tracing::info!("Minimized window id={id} title={title:?}");
        self.sync_minimized_ipc();
    }

    /// 依指定 ID 精準還原最小化視窗（供底部 Dock 點擊個別圖示呼叫）
    pub fn restore_minimized_by_id(&mut self, target_id: u64) {
        self.prune_dead_minimized();
        if let Some(pos) = self.minimized_windows.iter().position(|e| e.id == target_id) {
            let entry = self.minimized_windows.remove(pos);
            tracing::info!("Restoring minimized window id={} title={:?}", entry.id, entry.title);
            self.activate_restored_window(entry);
            self.sync_minimized_ipc();
        }
    }

    /// 還原最近一個最小化的視窗並置頂聚焦
    pub fn restore_last_minimized(&mut self) {
        self.prune_dead_minimized();
        if let Some(entry) = self.minimized_windows.pop() {
            tracing::info!("Restoring last minimized window id={} title={:?}", entry.id, entry.title);
            self.activate_restored_window(entry);
            self.sync_minimized_ipc();
        }
    }

    fn init_dock_ipc(event_loop: &mut smithay::reexports::calloop::EventLoop<Self>) {
        use std::os::unix::net::UnixDatagram;
        use smithay::reexports::calloop::{generic::Generic, Interest, Mode, PostAction};

        let sock_path = Self::runtime_file_path("cedryu-ipc.sock");
        let _ = std::fs::remove_file(&sock_path);
        let sock = match UnixDatagram::bind(&sock_path) {
            Ok(s) => s,
            Err(e) => {
                tracing::warn!("Failed to bind Dock IPC socket {:?}: {e}", sock_path);
                return;
            }
        };
        let _ = sock.set_nonblocking(true);

        let _ = event_loop
            .handle()
            .insert_source(Generic::new(sock, Interest::READ, Mode::Level), |_, sock, state| {
                let mut buf = [0u8; 256];
                while let Ok(n) = sock.recv(&mut buf) {
                    let msg = String::from_utf8_lossy(&buf[..n]);
                    for line in msg.lines() {
                        let cmd = line.trim();
                        if cmd == "restore:last" {
                            state.restore_last_minimized();
                        } else if let Some(rest) = cmd.strip_prefix("restore:") {
                            if let Ok(id) = rest.trim().parse::<u64>() {
                                state.restore_minimized_by_id(id);
                            }
                        }
                    }
                }
                Ok(PostAction::Continue)
            });
    }
}
