#![allow(irrefutable_let_patterns)]

pub mod ssd;
pub mod shaders;
pub mod render;
pub mod blur;
pub mod udev;
mod handlers;

mod grabs;
mod input;
mod state;
mod winit;

use smithay::reexports::{calloop::EventLoop, wayland_server::Display};
pub use state::Smallvil;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    cedryu_ensure_runtime_dir();

    init_logging();

    let mut event_loop: EventLoop<Smallvil> = EventLoop::try_new()?;

    let display: Display<Smallvil> = Display::new()?;

    let mut state = Smallvil::new(&mut event_loop, display);

    // Open a Wayland/X11 window for our nested compositor
    if std::env::var_os("WAYLAND_DISPLAY").is_none() || std::env::args().any(|a| a == "--udev") {
        crate::udev::init_udev(&mut event_loop, &mut state)?;
    } else {
        crate::winit::init_winit(&mut event_loop, &mut state)?;
    }

    // Set WAYLAND_DISPLAY to our socket name, so child processes connect to Smallvil rather
    // than the host compositor
    unsafe { std::env::set_var("WAYLAND_DISPLAY", &state.socket_name) };

    // Spawn a test client, that will run under Smallvil
    spawn_client();

    event_loop.run(None, &mut state, move |st| {
        st.prune_dead_minimized();
    })?;

    Ok(())
}

fn init_logging() {
    if let Ok(env_filter) = tracing_subscriber::EnvFilter::try_from_default_env() {
        tracing_subscriber::fmt().with_env_filter(env_filter).init();
    } else {
        tracing_subscriber::fmt().init();
    }
}

fn spawn_client() {
    let mut args = std::env::args().skip(1);
    let flag = args.next();
    let arg = args.next();

    match (flag.as_deref(), arg) {
        (Some("-c") | Some("--command"), Some(command)) => {
            std::process::Command::new(command).spawn().ok();
        }
        _ => {
            if std::env::var_os("WAYLAND_DISPLAY").is_none() || std::env::args().any(|a| a == "--udev") {
        std::process::Command::new("sh")
            .arg("-c")
            .arg("if [ -f /usr/share/backgrounds/cedryu-bloom.png ]; then swaybg -i /usr/share/backgrounds/cedryu-bloom.png -m fill >/dev/null 2>&1 & else swaybg -c '#0B1020' >/dev/null 2>&1 & fi; /usr/bin/cedryu-shell-bar --top >/tmp/cedryu-topbar.log 2>&1 & /usr/bin/cedryu-shell-bar --dock >/tmp/cedryu-dock.log 2>&1 & sleep 0.45 && exec foot -T 'Cedryu OS — Pure Rust Compositor' /usr/bin/cedryu-welcome")
            .spawn()
            .ok();
    } else {
        std::process::Command::new("sh")
            .arg("-c")
            .arg("sleep 0.25 && exec foot -T 'Cedryu Comp — Nested'")
            .spawn()
            .ok();
    }
        }
    }
}


fn cedryu_ensure_runtime_dir() {
    use std::os::unix::fs::PermissionsExt;
    if matches!(std::env::var_os("XDG_RUNTIME_DIR"), Some(v) if !v.is_empty()) {
        return;
    }
    let uid = unsafe { libc::geteuid() };
    let dir = std::path::PathBuf::from(format!("/run/user/{uid}"));
    if std::fs::create_dir_all(&dir).is_ok() {
        let _ = std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o700));
        std::env::set_var("XDG_RUNTIME_DIR", &dir);
    }
}
