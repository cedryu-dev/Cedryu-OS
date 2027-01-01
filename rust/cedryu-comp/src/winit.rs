use std::time::Duration;

use smithay::{
    backend::{
        renderer::{
            damage::OutputDamageTracker, gles::GlesRenderer,
        },
        winit::{self, WinitEvent},
    },
    output::{Mode, Output, PhysicalProperties, Subpixel},
    reexports::calloop::EventLoop,
    utils::{Rectangle, Transform},
};

use crate::Smallvil;

pub fn init_winit(
    event_loop: &mut EventLoop<Smallvil>,
    state: &mut Smallvil,
) -> Result<(), Box<dyn std::error::Error>> {
    let (mut backend, winit) = winit::init::<GlesRenderer>()?;
    let mut blur = crate::blur::KawaseBlur::new_from_env();

    let mode = Mode {
        size: backend.window_size(),
        refresh: 60_000,
    };

    let output = Output::new(
        "winit".to_string(),
        PhysicalProperties {
            size: (0, 0).into(),
            subpixel: Subpixel::Unknown,
            make: "Smithay".into(),
            model: "Winit".into(),
            serial_number: "Unknown".into(),
        },
    );
    let _global = output.create_global::<Smallvil>(&state.display_handle);
    output.change_current_state(Some(mode), Some(Transform::Flipped180), None, Some((0, 0).into()));
    output.set_preferred(mode);

    state.space.map_output(&output, (0, 0));

    let mut damage_tracker = OutputDamageTracker::from_output(&output);

    event_loop.handle().insert_source(winit, move |event, _, state| {
        match event {
            WinitEvent::Resized { size, .. } => {
                output.change_current_state(
                    Some(Mode {
                        size,
                        refresh: 60_000,
                    }),
                    None,
                    None,
                    None,
                );
            }
            WinitEvent::Input(event) => state.process_input_event(event),
            WinitEvent::Redraw => {
                let size = backend.window_size();
                let damage = Rectangle::from_size(size);

                {
                    let blur_tex = if state.blur_enabled && blur.is_active() {
                        blur.render_scene(state, backend.renderer(), &output, smithay::utils::Scale::from(1.0), size).ok()
                    } else {
                        None
                    };
                    let (renderer, mut framebuffer) = backend.bind().unwrap();
                    if let Some(tex) = blur_tex {
                        let buf = smithay::backend::renderer::element::texture::TextureBuffer::from_texture(renderer, tex, 1, smithay::utils::Transform::Normal, None);
                        let tex_elem = smithay::backend::renderer::element::texture::TextureRenderElement::from_texture_buffer(
                            smithay::utils::Point::from((0.0, 0.0)),
                            &buf,
                            None,
                            None,
                            None,
                            smithay::backend::renderer::element::Kind::Unspecified,
                        );
                        damage_tracker
                            .render_output(renderer, &mut framebuffer, 0, &[tex_elem], [0.043, 0.063, 0.125, 1.0])
                            .unwrap();
                    } else {
                        let elements = crate::render::collect_render_elements(
                            state,
                            renderer,
                            &output,
                            smithay::utils::Scale::from(1.0),
                            false,
                        );
                        damage_tracker
                            .render_output(renderer, &mut framebuffer, 0, &elements, [0.043, 0.063, 0.125, 1.0])
                            .unwrap();
                    }
                }
                backend.submit(Some(&[damage])).unwrap();

                state.space.elements().for_each(|window| {
                    window.send_frame(
                        &output,
                        state.start_time.elapsed(),
                        Some(Duration::ZERO),
                        |_, _| Some(output.clone()),
                    )
                });

                state.space.refresh();
                state.popups.cleanup();
                let _ = state.display_handle.flush_clients();

                // Ask for redraw to schedule new frame.
                backend.window().request_redraw();
            }
            WinitEvent::CloseRequested => {
                state.loop_signal.stop();
            }
            _ => (),
        };
    })?;

    Ok(())
}
