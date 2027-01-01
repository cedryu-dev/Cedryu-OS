use smithay::{
    backend::input::{
        AbsolutePositionEvent, Axis, AxisSource, ButtonState, Event, InputBackend, InputEvent,
        KeyState, KeyboardKeyEvent, PointerAxisEvent, PointerButtonEvent, PointerMotionEvent,
    },
    input::{
        keyboard::FilterResult,
        pointer::{AxisFrame, ButtonEvent, MotionEvent},
    },
    reexports::wayland_server::protocol::wl_surface::WlSurface,
    utils::SERIAL_COUNTER,
};

use crate::state::Smallvil;

impl Smallvil {
    pub fn process_input_event<I: InputBackend>(&mut self, event: InputEvent<I>) {
        match event {
            InputEvent::Keyboard { event, .. } => {
                let serial = SERIAL_COUNTER.next_serial();
                let time = Event::time(&event);

                // CEDRYU_KEYBINDS
                let key_state = event.state();
                let action: Option<&'static str> = self.seat.get_keyboard().unwrap().input(
                    self,
                    event.key_code(),
                    key_state,
                    serial,
                    time,
                    |_, modifiers, keysym| {
                        if key_state == KeyState::Pressed {
                            let raw: u32 = keysym.modified_sym().raw();
                            let mod_main = modifiers.alt || modifiers.logo;
                            match raw {
                                0x0020 if mod_main => return FilterResult::Intercept("launcher"),
                                0xff0d if mod_main => return FilterResult::Intercept("term"),
                                0x0063 | 0x0043 if modifiers.alt => return FilterResult::Intercept("panel"),
                                0x0071 | 0x0051 | 0xffc1 if modifiers.alt => return FilterResult::Intercept("close"),
                                0x006d | 0x004d if modifiers.alt && !modifiers.shift => return FilterResult::Intercept("min"),
                                0x006d | 0x004d if modifiers.alt && modifiers.shift => return FilterResult::Intercept("restore"),
                                0xff09 if modifiers.alt => return FilterResult::Intercept("cycle"),
                                0x0062 | 0x0042 if modifiers.alt => return FilterResult::Intercept("toggle_blur"),
                                0x0065 | 0x0045 if mod_main && modifiers.shift => return FilterResult::Intercept("quit"),
                                _ => {}
                            }
                        }
                        FilterResult::Forward
                    },
                );
                if let Some(act) = action {
                    match act {
                        "launcher" => {
                            let _ = std::process::Command::new("/usr/bin/cedryu-launcher").spawn();
                        }
                        "term" => {
                            let _ = std::process::Command::new("foot").spawn();
                        }
                        "panel" => {
                            let _ = std::process::Command::new("foot")
                                .args(["--app-id=cedryu-panel", "-T", "Cedryu Control Center", "/usr/bin/cedryu-panel"])
                                .spawn();
                        }
                        "close" => {
                            if let Some(win) = self.space.elements().next_back().cloned() {
                                if let Some(t) = win.toplevel() {
                                    t.send_close();
                                }
                            }
                        }
                        "min" => {
                            let win = self.space.elements().next_back().cloned();
                            if let Some(win) = win {
                                self.minimize_window(win);
                            }
                        }
                        "restore" => self.restore_last_minimized(),
                        "cycle" => {
                            if !self.minimized_windows.is_empty() {
                                self.restore_last_minimized();
                            } else {
                                let win = self.space.elements().next().cloned();
                                if let Some(win) = win {
                                    self.space.raise_element(&win, true);
                                    if let Some(surf) = win.toplevel().map(|t| t.wl_surface().clone()) {
                                        if let Some(kbd) = self.seat.get_keyboard() {
                                            kbd.set_focus(self, Some(surf), SERIAL_COUNTER.next_serial());
                                        }
                                    }
                                }
                            }
                        }
                        "toggle_blur" => {
                            self.blur_enabled = !self.blur_enabled;
                            tracing::info!("Cedryu live toggle blur_enabled={}", self.blur_enabled);
                        }
                        "quit" => self.loop_signal.stop(),
                        _ => {}
                    }
                }
            }
            InputEvent::PointerMotion { event, .. } => {
                let output = self.space.outputs().next().cloned();
                let pointer = self.seat.get_pointer().unwrap();
                let delta: smithay::utils::Point<f64, smithay::utils::Logical> =
                    (event.delta_x(), event.delta_y()).into();
                let mut pos = pointer.current_location() + delta;
                if let Some(out) = output {
                    if let Some(geo) = self.space.output_geometry(&out) {
                        pos.x = pos.x.clamp(0.0, (geo.size.w - 1).max(1) as f64);
                        pos.y = pos.y.clamp(0.0, (geo.size.h - 1).max(1) as f64);
                    }
                }
                let serial = SERIAL_COUNTER.next_serial();
                let under = self.surface_under(pos);
                pointer.motion(
                    self,
                    under,
                    &MotionEvent {
                        location: pos,
                        serial,
                        time: Event::time(&event),
                    },
                );
                pointer.frame(self);
            }
            InputEvent::PointerMotionAbsolute { event, .. } => {
                let output = self.space.outputs().next().unwrap();

                let output_geo = self.space.output_geometry(output).unwrap();

                let pos = event.position_transformed(output_geo.size) + output_geo.loc.to_f64();

                let serial = SERIAL_COUNTER.next_serial();

                let pointer = self.seat.get_pointer().unwrap();

                let under = self.surface_under(pos);

                pointer.motion(
                    self,
                    under,
                    &MotionEvent {
                        location: pos,
                        serial,
                        time: event.time(),
                    },
                );
                pointer.frame(self);
            }
            InputEvent::PointerButton { event, .. } => {
                let pointer = self.seat.get_pointer().unwrap();
                let keyboard = self.seat.get_keyboard().unwrap();

                let serial = SERIAL_COUNTER.next_serial();

                let button = event.button_code();

                let button_state = event.state();
                let pointer_location = pointer.current_location();
                // CEDRYU_LAYER_CLICK: 優先將點擊送給 Overlay (Spotlight) 或 Top (頂列/懸浮 Dock)
                if let Some((surf, loc)) = self.layer_surface_under(pointer_location) {
                    pointer.motion(
                        self,
                        Some((surf, loc)),
                        &MotionEvent {
                            location: pointer_location,
                            serial,
                            time: Event::time(&event),
                        },
                    );
                    pointer.button(
                        self,
                        &ButtonEvent {
                            button,
                            state: button_state,
                            serial,
                            time: Event::time(&event),
                        },
                    );
                    pointer.frame(self);
                    return;
                }
                // BTN_RIGHT_RESTORE: 在桌面空白處按右鍵還原最近最小化的視窗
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
                if button == 0x110 && button_state == ButtonState::Pressed {
                    let mut ssd_action: Option<(smithay::desktop::Window, crate::ssd::TitlebarHit)> = None;
                    for win in self.space.elements().rev() {
                        if let Some(loc) = self.space.element_location(win) {
                            let geo = win.geometry();
                            let hit = crate::ssd::hit_test_ssd(loc, geo.size.w.max(120), pointer_location);
                            if hit != crate::ssd::TitlebarHit::None {
                                ssd_action = Some((win.clone(), hit));
                                break;
                            }
                        }
                    }
                    if let Some((win, hit)) = ssd_action {
                        match hit {
                            crate::ssd::TitlebarHit::Close => {
                                if let Some(t) = win.toplevel() {
                                    t.send_close();
                                }
                                return;
                            }
                            crate::ssd::TitlebarHit::Minimize => {
                                self.minimize_window(win);
                                return;
                            }
                            crate::ssd::TitlebarHit::Maximize => {
                                let output = self.space.outputs().next().cloned();
                                if let Some(output) = output {
                                    let out_geo = self.space.output_geometry(&output).unwrap_or_default();
                                    if let Some(t) = win.toplevel() {
                                        t.with_pending_state(|s| {
                                            s.size = Some((out_geo.size.w, (out_geo.size.h - 100).max(200)).into());
                                        });
                                        t.send_pending_configure();
                                    }
                                    self.space.map_element(win, (0, 34 + crate::ssd::TITLEBAR_HEIGHT), true);
                                }
                                return;
                            }
                            crate::ssd::TitlebarHit::DragTitle => {
                                let initial_loc = self.space.element_location(&win).unwrap_or_default();
                                self.space.raise_element(&win, true);
                                let start_data = smithay::input::pointer::GrabStartData {
                                    focus: None,
                                    button,
                                    location: pointer_location,
                                };
                                let grab = crate::grabs::MoveSurfaceGrab {
                                    start_data,
                                    window: win,
                                    initial_window_location: initial_loc,
                                };
                                pointer.set_grab(self, grab, serial, smithay::input::pointer::Focus::Clear);
                                return;
                            }
                            crate::ssd::TitlebarHit::None => {}
                        }
                    }
                }


                if ButtonState::Pressed == button_state && !pointer.is_grabbed() {
                    if let Some((window, _loc)) = self
                        .space
                        .element_under(pointer.current_location())
                        .map(|(w, l)| (w.clone(), l))
                    {
                        self.space.raise_element(&window, true);
                        keyboard.set_focus(
                            self,
                            Some(window.toplevel().unwrap().wl_surface().clone()),
                            serial,
                        );
                        self.space.elements().for_each(|window| {
                            window.toplevel().unwrap().send_pending_configure();
                        });
                    } else {
                        self.space.elements().for_each(|window| {
                            window.set_activated(false);
                            window.toplevel().unwrap().send_pending_configure();
                        });
                        keyboard.set_focus(self, Option::<WlSurface>::None, serial);
                    }
                };

                pointer.button(
                    self,
                    &ButtonEvent {
                        button,
                        state: button_state,
                        serial,
                        time: event.time(),
                    },
                );
                pointer.frame(self);
            }
            InputEvent::PointerAxis { event, .. } => {
                let source = event.source();

                let horizontal_amount = event
                    .amount(Axis::Horizontal)
                    .unwrap_or_else(|| event.amount_v120(Axis::Horizontal).unwrap_or(0.0) * 15.0 / 120.);
                let vertical_amount = event
                    .amount(Axis::Vertical)
                    .unwrap_or_else(|| event.amount_v120(Axis::Vertical).unwrap_or(0.0) * 15.0 / 120.);
                let horizontal_amount_discrete = event.amount_v120(Axis::Horizontal);
                let vertical_amount_discrete = event.amount_v120(Axis::Vertical);

                let mut frame = AxisFrame::new(event.time()).source(source);
                if horizontal_amount != 0.0 {
                    frame = frame.value(Axis::Horizontal, horizontal_amount);
                    if let Some(discrete) = horizontal_amount_discrete {
                        frame = frame.v120(Axis::Horizontal, discrete as i32);
                    }
                }
                if vertical_amount != 0.0 {
                    frame = frame.value(Axis::Vertical, vertical_amount);
                    if let Some(discrete) = vertical_amount_discrete {
                        frame = frame.v120(Axis::Vertical, discrete as i32);
                    }
                }

                if source == AxisSource::Finger {
                    if event.amount(Axis::Horizontal) == Some(0.0) {
                        frame = frame.stop(Axis::Horizontal);
                    }
                    if event.amount(Axis::Vertical) == Some(0.0) {
                        frame = frame.stop(Axis::Vertical);
                    }
                }

                let pointer = self.seat.get_pointer().unwrap();
                pointer.axis(self, frame);
                pointer.frame(self);
            }
            _ => {}
        }
    }
}
