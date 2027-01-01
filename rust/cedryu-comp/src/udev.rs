use std::{
    cell::{Cell, RefCell},
    rc::Rc,
    time::Duration,
};

use smithay::{
    backend::{
        allocator::{
            gbm::{GbmAllocator, GbmBufferFlags, GbmDevice},
            Fourcc,
        },
        drm::{
            compositor::{DrmCompositor, FrameFlags},
            exporter::gbm::{GbmFramebufferExporter, NodeFilter},
            DrmDevice, DrmDeviceFd, DrmEvent,
        },
        egl::{EGLContext, EGLDisplay},
        libinput::{LibinputInputBackend, LibinputSessionInterface},
        renderer::{gles::GlesRenderer, ImportDma},
        session::{libseat::LibSeatSession, Event as SessionEvent, Session},
        udev::UdevBackend,
    },
    desktop::layer_map_for_output,
    output::{Mode as OutputMode, Output, PhysicalProperties, Subpixel},
    reexports::{
        calloop::{
            timer::{TimeoutAction, Timer},
            EventLoop,
        },
        drm::control::{connector, crtc, Device as ControlDevice, ModeTypeFlags},
        input::Libinput,
        rustix::fs::OFlags,
    },
    utils::{DeviceFd, Scale, Size, Transform},
};

use smithay::backend::renderer::element::{
    render_elements,
    solid::SolidColorRenderElement,
    texture::{TextureBuffer, TextureRenderElement},
    Kind,
};
use smithay::backend::renderer::gles::GlesTexture;
use crate::{blur::KawaseBlur, render::{build_cursor_elements, collect_render_elements}, Smallvil};

render_elements! {
    pub BlurFrameElement<=GlesRenderer>;
    Tex = TextureRenderElement<GlesTexture>,
    Cursor = SolidColorRenderElement,
}

type CedryuDrmCompositor = DrmCompositor<
    GbmAllocator<DrmDeviceFd>,
    GbmFramebufferExporter<DrmDeviceFd>,
    (),
    DrmDeviceFd,
>;

pub fn init_udev(
    event_loop: &mut EventLoop<Smallvil>,
    state: &mut Smallvil,
) -> Result<(), Box<dyn std::error::Error>> {
    let (mut session, notifier) = LibSeatSession::new()?;
    let seat_name = session.seat();
    tracing::info!("Cedryu DRM: opened libseat session on seat {seat_name}");

    let udev = UdevBackend::new(&seat_name)?;
    let primary_path = udev
        .device_list()
        .next()
        .map(|(_, path)| path.to_path_buf())
        .ok_or("No DRM GPU device found via udev")?;
    tracing::info!("Cedryu DRM: using GPU {}", primary_path.display());

    let raw_fd = session.open(
        &primary_path,
        OFlags::RDWR | OFlags::CLOEXEC | OFlags::NOCTTY | OFlags::NONBLOCK,
    )?;
    let drm_fd = DrmDeviceFd::new(DeviceFd::from(raw_fd));

    let (mut drm, drm_notifier) = DrmDevice::new(drm_fd.clone(), true)?;
    let gbm = GbmDevice::new(drm_fd)?;
    let egl_display = unsafe { EGLDisplay::new(gbm.clone())? };
    let egl_context = EGLContext::new(&egl_display)?;
    let mut renderer = unsafe { GlesRenderer::new(egl_context)? };

    let res = drm.resource_handles()?;
    let mut chosen_conn = None;
    for &conn_h in res.connectors() {
        let info = drm.get_connector(conn_h, true)?;
        if info.state() == connector::State::Connected && !info.modes().is_empty() {
            chosen_conn = Some(info);
            break;
        }
    }
    let conn = chosen_conn.ok_or("No connected DRM display connector found")?;
    let mode = conn
        .modes()
        .iter()
        .find(|m| m.mode_type().contains(ModeTypeFlags::PREFERRED))
        .copied()
        .unwrap_or(conn.modes()[0]);

    let crtc_handle: crtc::Handle = conn
        .current_encoder()
        .and_then(|e| drm.get_encoder(e).ok())
        .and_then(|e| e.crtc())
        .or_else(|| {
            conn.encoders().iter().find_map(|&enc_h| {
                let enc = drm.get_encoder(enc_h).ok()?;
                res.filter_crtcs(enc.possible_crtcs()).into_iter().next()
            })
        })
        .ok_or("No usable CRTC found for connected display")?;

    let drm_surface = drm.create_surface(crtc_handle, mode, &[conn.handle()])?;
    let allocator = GbmAllocator::new(
        gbm.clone(),
        GbmBufferFlags::RENDERING | GbmBufferFlags::SCANOUT,
    );
    let exporter = GbmFramebufferExporter::new(gbm.clone(), NodeFilter::None);

    let output_name = format!("{:?}-{}", conn.interface(), conn.interface_id());
    let out_mode = OutputMode {
        size: (mode.size().0 as i32, mode.size().1 as i32).into(),
        refresh: (mode.vrefresh() * 1000) as i32,
    };
    let output = Output::new(
        output_name.clone(),
        PhysicalProperties {
            size: (0, 0).into(),
            subpixel: Subpixel::Unknown,
            make: "Cedryu".into(),
            model: output_name,
            serial_number: "0".into(),
        },
    );
    let _global = output.create_global::<Smallvil>(&state.display_handle);
    output.change_current_state(
        Some(out_mode),
        Some(Transform::Normal),
        None,
        Some((0, 0).into()),
    );
    output.set_preferred(out_mode);
    state.space.map_output(&output, (0, 0));

    let renderer_formats = renderer.dmabuf_formats();
    let color_formats = [Fourcc::Argb8888, Fourcc::Xrgb8888];
    let drm_comp: Rc<RefCell<CedryuDrmCompositor>> = Rc::new(RefCell::new(DrmCompositor::new(
        &output,
        drm_surface,
        None,
        allocator,
        exporter,
        color_formats,
        renderer_formats,
        Size::<u32, smithay::utils::Buffer>::from((64, 64)),
        Some(gbm),
    )?));

    let handle = event_loop.handle();

    let mut libinput_ctx = Libinput::new_with_udev::<LibinputSessionInterface<LibSeatSession>>(
        session.clone().into(),
    );
    libinput_ctx
        .udev_assign_seat(&seat_name)
        .map_err(|_| "Failed to assign seat to libinput")?;
    let mut libinput_for_session = libinput_ctx.clone();
    let libinput_backend = LibinputInputBackend::new(libinput_ctx);
    handle.insert_source(libinput_backend, |event, _, state| {
        state.process_input_event(event);
    })?;

    handle.insert_source(notifier, move |event, _, _state| {
        let _keep_alive = &session;
        match event {
            SessionEvent::PauseSession => libinput_for_session.suspend(),
            SessionEvent::ActivateSession => {
                let _ = libinput_for_session.resume();
            }
        }
    })?;

    let vblank_ready = Rc::new(Cell::new(true));
    let vb_flag = vblank_ready.clone();
    let comp_vb = drm_comp.clone();
    handle.insert_source(drm_notifier, move |event, _, _state| {
        if matches!(event, DrmEvent::VBlank(_)) {
            let _ = comp_vb.borrow_mut().frame_submitted();
            vb_flag.set(true);
        }
    })?;

    let mut blur = KawaseBlur::new_from_env();
    let out_for_timer = output.clone();
    let vb_timer = vblank_ready.clone();
    let comp_timer = drm_comp.clone();
    handle.insert_source(Timer::immediate(), move |_, _, state| {
        let _keep_drm = &drm;
        let _keep_udev = &udev;
        if vb_timer.get() {
            let out_sz = Size::<i32, smithay::utils::Physical>::from((mode.size().0 as i32, mode.size().1 as i32));
            let clear_color = [0.043f32, 0.063, 0.125, 1.0];
            let blur_tex = if state.blur_enabled && blur.is_active() {
                match blur.render_scene(state, &mut renderer, &out_for_timer, Scale::from(1.0), out_sz) {
                    Ok(t) => Some(t),
                    Err(e) => {
                        tracing::warn!("blur.render_scene failed, falling back: {e}");
                        None
                    }
                }
            } else {
                None
            };
            if let Some(tex) = blur_tex {
                let buf = TextureBuffer::from_texture(&mut renderer, tex, 1, smithay::utils::Transform::Normal, None);
                let tex_elem = TextureRenderElement::from_texture_buffer(
                    smithay::utils::Point::from((0.0, 0.0)),
                    &buf,
                    Some(1.0),
                    None,
                    None,
                    Kind::Unspecified,
                );
                let mut frame_elems = Vec::with_capacity(8);
                if let Some(ptr) = state.seat.get_pointer() {
                    for c in build_cursor_elements(ptr.current_location(), Scale::from(1.0)) {
                        frame_elems.push(BlurFrameElement::Cursor(c));
                    }
                }
                frame_elems.push(BlurFrameElement::Tex(tex_elem));
                let mut comp = comp_timer.borrow_mut();
                if let Ok(res) = comp.render_frame(&mut renderer, &frame_elems, clear_color, FrameFlags::empty()) {
                    if !res.is_empty && comp.queue_frame(()).is_ok() {
                        vb_timer.set(false);
                    }
                }
            } else {
                let elements = collect_render_elements(
                    state,
                    &mut renderer,
                    &out_for_timer,
                    Scale::from(1.0),
                    true,
                );
                let mut comp = comp_timer.borrow_mut();
                if let Ok(res) = comp.render_frame(&mut renderer, &elements, clear_color, FrameFlags::empty()) {
                    if !res.is_empty && comp.queue_frame(()).is_ok() {
                        vb_timer.set(false);
                    }
                }
            }
        }

        let elapsed = state.start_time.elapsed();
        state.space.elements().for_each(|window| {
            window.send_frame(&out_for_timer, elapsed, Some(Duration::ZERO), |_, _| {
                Some(out_for_timer.clone())
            });
        });
        {
            let map = layer_map_for_output(&out_for_timer);
            for layer in map.layers() {
                layer.send_frame(&out_for_timer, elapsed, Some(Duration::ZERO), |_, _| {
                    Some(out_for_timer.clone())
                });
            }
        }
        state.space.refresh();
        state.popups.cleanup();
        let _ = state.display_handle.flush_clients();

        TimeoutAction::ToDuration(Duration::from_millis(16))
    })?;

    let _: Option<Size<u32, smithay::utils::Physical>> = None;
    Ok(())
}
