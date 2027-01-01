use std::ffi::CString;

use smithay::{
    backend::{
        allocator::Fourcc,
        renderer::{
            element::{
                surface::WaylandSurfaceRenderElement,
                AsRenderElements,
            },
            gles::{ffi, GlesRenderer, GlesTexture},
            utils::draw_render_elements,
            Bind, Frame, Offscreen, Renderer,
        },
    },
    desktop::{layer_map_for_output, Window},
    output::Output,
    utils::{Buffer, Logical, Physical, Point, Rectangle, Scale, Size, Transform},
    wayland::shell::wlr_layer::Layer,
};

use crate::{shaders, ssd::TITLEBAR_HEIGHT, Smallvil};

const MAX_MIPS: usize = 5;

struct GlPrograms {
    downsample: ffi::types::GLuint,
    upsample: ffi::types::GLuint,
    copy: ffi::types::GLuint,
    rounded_glass: ffi::types::GLuint,
    window_clip: ffi::types::GLuint,
    masked_glass: ffi::types::GLuint,
    quad_vbo: ffi::types::GLuint,
    fbo: ffi::types::GLuint,
    ds_tex: ffi::types::GLint,
    ds_halfpixel: ffi::types::GLint,
    ds_offset: ffi::types::GLint,
    us_tex: ffi::types::GLint,
    us_halfpixel: ffi::types::GLint,
    us_offset: ffi::types::GLint,
    cp_tex: ffi::types::GLint,
    rg_blur_tex: ffi::types::GLint,
    rg_res: ffi::types::GLint,
    rg_rect: ffi::types::GLint,
    rg_title_h: ffi::types::GLint,
    rg_radius: ffi::types::GLint,
    rg_scale: ffi::types::GLint,
    rg_focused: ffi::types::GLint,
    rg_flip_y: ffi::types::GLint,
    rg_glass_tint: ffi::types::GLint,
    rg_bar_tint: ffi::types::GLint,
    rg_border_col: ffi::types::GLint,
    wc_tex: ffi::types::GLint,
    wc_res: ffi::types::GLint,
    wc_rect: ffi::types::GLint,
    wc_radius: ffi::types::GLint,
    wc_flip_y: ffi::types::GLint,
    mg_fg_tex: ffi::types::GLint,
    mg_blur_tex: ffi::types::GLint,
}

unsafe fn compile_shader(
    gl: &ffi::Gles2,
    ty: ffi::types::GLenum,
    src: &str,
) -> Result<ffi::types::GLuint, String> {
    let sh = gl.CreateShader(ty);
    let cstr = CString::new(src).map_err(|e| e.to_string())?;
    let ptr = cstr.as_ptr();
    gl.ShaderSource(sh, 1, &ptr, std::ptr::null());
    gl.CompileShader(sh);

    let mut status = 0;
    gl.GetShaderiv(sh, ffi::COMPILE_STATUS, &mut status);
    if status == 0 {
        let mut len = 0;
        gl.GetShaderiv(sh, ffi::INFO_LOG_LENGTH, &mut len);
        let mut buf = vec![0u8; len.max(1) as usize];
        gl.GetShaderInfoLog(sh, len, std::ptr::null_mut(), buf.as_mut_ptr() as *mut _);
        gl.DeleteShader(sh);
        return Err(String::from_utf8_lossy(&buf).into_owned());
    }
    Ok(sh)
}

unsafe fn link_program(
    gl: &ffi::Gles2,
    vert_src: &str,
    frag_src: &str,
) -> Result<ffi::types::GLuint, String> {
    let vs = compile_shader(gl, ffi::VERTEX_SHADER, vert_src)?;
    let fs = match compile_shader(gl, ffi::FRAGMENT_SHADER, frag_src) {
        Ok(s) => s,
        Err(e) => {
            gl.DeleteShader(vs);
            return Err(e);
        }
    };
    let prog = gl.CreateProgram();
    gl.AttachShader(prog, vs);
    gl.AttachShader(prog, fs);

    let a_pos = CString::new("a_pos").unwrap();
    let a_uv = CString::new("a_uv").unwrap();
    gl.BindAttribLocation(prog, 0, a_pos.as_ptr());
    gl.BindAttribLocation(prog, 1, a_uv.as_ptr());

    gl.LinkProgram(prog);
    gl.DeleteShader(vs);
    gl.DeleteShader(fs);

    let mut status = 0;
    gl.GetProgramiv(prog, ffi::LINK_STATUS, &mut status);
    if status == 0 {
        let mut len = 0;
        gl.GetProgramiv(prog, ffi::INFO_LOG_LENGTH, &mut len);
        let mut buf = vec![0u8; len.max(1) as usize];
        gl.GetProgramInfoLog(prog, len, std::ptr::null_mut(), buf.as_mut_ptr() as *mut _);
        gl.DeleteProgram(prog);
        return Err(String::from_utf8_lossy(&buf).into_owned());
    }
    Ok(prog)
}

unsafe fn uloc(gl: &ffi::Gles2, prog: ffi::types::GLuint, name: &str) -> ffi::types::GLint {
    let c = CString::new(name).unwrap();
    gl.GetUniformLocation(prog, c.as_ptr())
}

unsafe fn bind_linear_2d(gl: &ffi::Gles2, unit: ffi::types::GLenum, tex: ffi::types::GLuint) {
    gl.ActiveTexture(unit);
    gl.BindTexture(ffi::TEXTURE_2D, tex);
    gl.TexParameteri(ffi::TEXTURE_2D, ffi::TEXTURE_MIN_FILTER, ffi::LINEAR as i32);
    gl.TexParameteri(ffi::TEXTURE_2D, ffi::TEXTURE_MAG_FILTER, ffi::LINEAR as i32);
    gl.TexParameteri(ffi::TEXTURE_2D, ffi::TEXTURE_WRAP_S, ffi::CLAMP_TO_EDGE as i32);
    gl.TexParameteri(ffi::TEXTURE_2D, ffi::TEXTURE_WRAP_T, ffi::CLAMP_TO_EDGE as i32);
}

unsafe fn alloc_tex(gl: &ffi::Gles2, w: i32, h: i32) -> ffi::types::GLuint {
    let mut id = 0;
    gl.GenTextures(1, &mut id);
    bind_linear_2d(gl, ffi::TEXTURE0, id);
    gl.TexImage2D(
        ffi::TEXTURE_2D,
        0,
        ffi::RGBA as i32,
        w.max(1),
        h.max(1),
        0,
        ffi::RGBA,
        ffi::UNSIGNED_BYTE,
        std::ptr::null(),
    );
    id
}

struct GlStateGuard {
    fbo: ffi::types::GLint,
    viewport: [ffi::types::GLint; 4],
    program: ffi::types::GLint,
    array_buf: ffi::types::GLint,
    active_tex: ffi::types::GLint,
    tex_2d: ffi::types::GLint,
    blend_src_rgb: ffi::types::GLint,
    blend_dst_rgb: ffi::types::GLint,
    blend_src_a: ffi::types::GLint,
    blend_dst_a: ffi::types::GLint,
    color_mask: [ffi::types::GLboolean; 4],
    blend_on: bool,
    scissor_on: bool,
    depth_on: bool,
    cull_on: bool,
    stencil_on: bool,
}

impl GlStateGuard {
    unsafe fn save(gl: &ffi::Gles2) -> Self {
        let mut fbo = 0;
        let mut viewport = [0; 4];
        let mut program = 0;
        let mut array_buf = 0;
        let mut active_tex = 0;
        let mut tex_2d = 0;
        gl.GetIntegerv(ffi::FRAMEBUFFER_BINDING, &mut fbo);
        gl.GetIntegerv(ffi::VIEWPORT, viewport.as_mut_ptr());
        gl.GetIntegerv(ffi::CURRENT_PROGRAM, &mut program);
        gl.GetIntegerv(ffi::ARRAY_BUFFER_BINDING, &mut array_buf);
        gl.GetIntegerv(ffi::ACTIVE_TEXTURE, &mut active_tex);
        gl.GetIntegerv(ffi::TEXTURE_BINDING_2D, &mut tex_2d);
        let mut blend_src_rgb = 0;
        let mut blend_dst_rgb = 0;
        let mut blend_src_a = 0;
        let mut blend_dst_a = 0;
        let mut color_mask = [ffi::TRUE; 4];
        gl.GetIntegerv(ffi::BLEND_SRC_RGB, &mut blend_src_rgb);
        gl.GetIntegerv(ffi::BLEND_DST_RGB, &mut blend_dst_rgb);
        gl.GetIntegerv(ffi::BLEND_SRC_ALPHA, &mut blend_src_a);
        gl.GetIntegerv(ffi::BLEND_DST_ALPHA, &mut blend_dst_a);
        gl.GetBooleanv(ffi::COLOR_WRITEMASK, color_mask.as_mut_ptr());
        let state = Self {
            fbo,
            viewport,
            program,
            array_buf,
            active_tex,
            tex_2d,
            blend_src_rgb,
            blend_dst_rgb,
            blend_src_a,
            blend_dst_a,
            color_mask,
            blend_on: gl.IsEnabled(ffi::BLEND) != 0,
            scissor_on: gl.IsEnabled(ffi::SCISSOR_TEST) != 0,
            depth_on: gl.IsEnabled(ffi::DEPTH_TEST) != 0,
            cull_on: gl.IsEnabled(ffi::CULL_FACE) != 0,
            stencil_on: gl.IsEnabled(ffi::STENCIL_TEST) != 0,
        };
        gl.ColorMask(ffi::TRUE, ffi::TRUE, ffi::TRUE, ffi::TRUE);
        gl.Disable(ffi::STENCIL_TEST);
        gl.Disable(ffi::SCISSOR_TEST);
        gl.Disable(ffi::DEPTH_TEST);
        gl.Disable(ffi::CULL_FACE);
        state
    }

    unsafe fn restore(self, gl: &ffi::Gles2) {
        gl.DisableVertexAttribArray(0);
        gl.DisableVertexAttribArray(1);
        gl.BindFramebuffer(ffi::FRAMEBUFFER, self.fbo as ffi::types::GLuint);
        gl.Viewport(self.viewport[0], self.viewport[1], self.viewport[2], self.viewport[3]);
        gl.UseProgram(self.program as ffi::types::GLuint);
        gl.BindBuffer(ffi::ARRAY_BUFFER, self.array_buf as ffi::types::GLuint);
        gl.ActiveTexture(self.active_tex as ffi::types::GLenum);
        gl.BindTexture(ffi::TEXTURE_2D, self.tex_2d as ffi::types::GLuint);
        if self.blend_on { gl.Enable(ffi::BLEND); } else { gl.Disable(ffi::BLEND); }
        if self.scissor_on { gl.Enable(ffi::SCISSOR_TEST); } else { gl.Disable(ffi::SCISSOR_TEST); }
        if self.depth_on { gl.Enable(ffi::DEPTH_TEST); } else { gl.Disable(ffi::DEPTH_TEST); }
        gl.BlendFuncSeparate(
            self.blend_src_rgb as ffi::types::GLenum,
            self.blend_dst_rgb as ffi::types::GLenum,
            self.blend_src_a as ffi::types::GLenum,
            self.blend_dst_a as ffi::types::GLenum,
        );
        gl.ColorMask(self.color_mask[0], self.color_mask[1], self.color_mask[2], self.color_mask[3]);
        if self.cull_on { gl.Enable(ffi::CULL_FACE); } else { gl.Disable(ffi::CULL_FACE); }
        if self.stencil_on { gl.Enable(ffi::STENCIL_TEST); } else { gl.Disable(ffi::STENCIL_TEST); }
    }
}

pub struct KawaseBlur {
    enabled: bool,
    passes: usize,
    offset: f32,
    flip_y: bool,
    init_failed: bool,
    progs: Option<GlPrograms>,
    size: Size<i32, Physical>,
    bg_tex: Option<GlesTexture>,
    layer_tex: Option<GlesTexture>,
    final_tex: Option<GlesTexture>,
    mip_tex: Vec<ffi::types::GLuint>,
    mip_sizes: Vec<(i32, i32)>,
    blur_bg_tex: ffi::types::GLuint,
    blur_mid_tex: ffi::types::GLuint,
}

impl Default for KawaseBlur {
    fn default() -> Self {
        Self::new_from_env()
    }
}

impl KawaseBlur {
    pub fn new_from_env() -> Self {
        let enabled = std::env::var("CEDRYU_BLUR").map(|v| v != "0").unwrap_or(true);
        let passes = std::env::var("CEDRYU_BLUR_PASSES")
            .ok()
            .and_then(|v| v.parse::<usize>().ok())
            .unwrap_or(3)
            .clamp(1, MAX_MIPS);
        let offset = std::env::var("CEDRYU_BLUR_OFFSET")
            .ok()
            .and_then(|v| v.parse::<f32>().ok())
            .unwrap_or(2.0)
            .clamp(0.5, 6.0);
        let flip_y = std::env::var("CEDRYU_BLUR_FLIP_Y").map(|v| v == "1").unwrap_or(false);
        tracing::info!(
            "Cedryu Dual-Kawase blur config: enabled={enabled}, passes={passes}, offset={offset}, flip_y={flip_y}"
        );
        Self {
            enabled,
            passes,
            offset,
            flip_y,
            init_failed: false,
            progs: None,
            size: Size::from((0, 0)),
            bg_tex: None,
            layer_tex: None,
            final_tex: None,
            mip_tex: Vec::new(),
            mip_sizes: Vec::new(),
            blur_bg_tex: 0,
            blur_mid_tex: 0,
        }
    }

    pub fn is_active(&self) -> bool {
        self.enabled && !self.init_failed
    }

    fn ensure_resources(
        &mut self,
        renderer: &mut GlesRenderer,
        size: Size<i32, Physical>,
    ) -> Result<(), String> {
        if self.progs.is_none() {
            let init_res = renderer
                .with_context(|gl| unsafe {
                    let guard = GlStateGuard::save(gl);
                    let res = (|| -> Result<GlPrograms, String> {
                        let downsample = link_program(gl, shaders::QUAD_VERT, shaders::KAWASE_DOWNSAMPLE_FRAG)?;
                        let upsample = link_program(gl, shaders::QUAD_VERT, shaders::KAWASE_UPSAMPLE_FRAG)?;
                        let copy = link_program(gl, shaders::QUAD_VERT, shaders::COPY_FRAG)?;
                        let rounded_glass = link_program(gl, shaders::QUAD_VERT, shaders::ROUNDED_GLASS_FRAG)?;
                        let window_clip = link_program(gl, shaders::QUAD_VERT, shaders::WINDOW_CLIP_FRAG)?;
                        let masked_glass = link_program(gl, shaders::QUAD_VERT, shaders::MASKED_GLASS_FRAG)?;

                        let mut quad_vbo = 0;
                        gl.GenBuffers(1, &mut quad_vbo);
                        gl.BindBuffer(ffi::ARRAY_BUFFER, quad_vbo);
                        let verts: [f32; 24] = [
                            -1.0, -1.0, 0.0, 0.0,
                             1.0, -1.0, 1.0, 0.0,
                             1.0,  1.0, 1.0, 1.0,
                            -1.0, -1.0, 0.0, 0.0,
                             1.0,  1.0, 1.0, 1.0,
                            -1.0,  1.0, 0.0, 1.0,
                        ];
                        gl.BufferData(
                            ffi::ARRAY_BUFFER,
                            (verts.len() * std::mem::size_of::<f32>()) as isize,
                            verts.as_ptr() as *const _,
                            ffi::STATIC_DRAW,
                        );

                        let mut fbo = 0;
                        gl.GenFramebuffers(1, &mut fbo);

                        Ok(GlPrograms {
                            ds_tex: uloc(gl, downsample, "u_tex"),
                            ds_halfpixel: uloc(gl, downsample, "u_halfpixel"),
                            ds_offset: uloc(gl, downsample, "u_offset"),
                            us_tex: uloc(gl, upsample, "u_tex"),
                            us_halfpixel: uloc(gl, upsample, "u_halfpixel"),
                            us_offset: uloc(gl, upsample, "u_offset"),
                            cp_tex: uloc(gl, copy, "u_tex"),
                            rg_blur_tex: uloc(gl, rounded_glass, "u_blur_tex"),
                            rg_res: uloc(gl, rounded_glass, "u_res"),
                            rg_rect: uloc(gl, rounded_glass, "u_rect"),
                            rg_title_h: uloc(gl, rounded_glass, "u_title_h"),
                            rg_radius: uloc(gl, rounded_glass, "u_radius"),
                            rg_scale: uloc(gl, rounded_glass, "u_scale"),
                            rg_focused: uloc(gl, rounded_glass, "u_focused"),
                            rg_flip_y: uloc(gl, rounded_glass, "u_flip_y"),
                            rg_glass_tint: uloc(gl, rounded_glass, "u_glass_tint"),
                            rg_bar_tint: uloc(gl, rounded_glass, "u_bar_tint"),
                            rg_border_col: uloc(gl, rounded_glass, "u_border_col"),
                            wc_tex: uloc(gl, window_clip, "u_tex"),
                            wc_res: uloc(gl, window_clip, "u_res"),
                            wc_rect: uloc(gl, window_clip, "u_rect"),
                            wc_radius: uloc(gl, window_clip, "u_radius"),
                            wc_flip_y: uloc(gl, window_clip, "u_flip_y"),
                            mg_fg_tex: uloc(gl, masked_glass, "u_fg_tex"),
                            mg_blur_tex: uloc(gl, masked_glass, "u_blur_tex"),
                            downsample,
                            upsample,
                            copy,
                            rounded_glass,
                            window_clip,
                            masked_glass,
                            quad_vbo,
                            fbo,
                        })
                    })();
                    guard.restore(gl);
                    res
                })
                .map_err(|e| format!("GL context error: {e:?}"))?;
            self.progs = Some(init_res?);
            tracing::info!("Cedryu Dual-Kawase GLSL shaders compiled & linked OK");
        }

        if self.size != size || self.final_tex.is_none() {
            let buf_sz: Size<i32, Buffer> = Size::from((size.w.max(1), size.h.max(1)));
            self.bg_tex = Some(
                Offscreen::<GlesTexture>::create_buffer(renderer, Fourcc::Abgr8888, buf_sz)
                    .map_err(|e| format!("create bg_tex failed: {e:?}"))?,
            );
            self.layer_tex = Some(
                Offscreen::<GlesTexture>::create_buffer(renderer, Fourcc::Abgr8888, buf_sz)
                    .map_err(|e| format!("create layer_tex failed: {e:?}"))?,
            );
            self.final_tex = Some(
                Offscreen::<GlesTexture>::create_buffer(renderer, Fourcc::Abgr8888, buf_sz)
                    .map_err(|e| format!("create final_tex failed: {e:?}"))?,
            );

            let passes = self.passes;
            let old_mips = std::mem::take(&mut self.mip_tex);
            let old_bg = self.blur_bg_tex;
            let old_mid = self.blur_mid_tex;
            let (new_mips, new_sizes, new_blur_bg, new_blur_mid) = renderer
                .with_context(|gl| unsafe {
                    let guard = GlStateGuard::save(gl);
                    for t in old_mips {
                        gl.DeleteTextures(1, &t);
                    }
                    if old_bg != 0 { gl.DeleteTextures(1, &old_bg); }
                    if old_mid != 0 { gl.DeleteTextures(1, &old_mid); }

                    let mut mips = Vec::with_capacity(passes);
                    let mut sizes = Vec::with_capacity(passes);
                    let mut mw = size.w.max(2);
                    let mut mh = size.h.max(2);
                    for _ in 0..passes {
                        mw = (mw / 2).max(1);
                        mh = (mh / 2).max(1);
                        mips.push(alloc_tex(gl, mw, mh));
                        sizes.push((mw, mh));
                    }
                    let (bw, bh) = sizes[0];
                    let b_bg = alloc_tex(gl, bw, bh);
                    let b_mid = alloc_tex(gl, bw, bh);
                    guard.restore(gl);
                    (mips, sizes, b_bg, b_mid)
                })
                .map_err(|e| format!("alloc mip error: {e:?}"))?;

            self.mip_tex = new_mips;
            self.mip_sizes = new_sizes;
            self.blur_bg_tex = new_blur_bg;
            self.blur_mid_tex = new_blur_mid;
            self.size = size;
        }
        Ok(())
    }

    unsafe fn bind_quad(gl: &ffi::Gles2, vbo: ffi::types::GLuint) {
        gl.BindBuffer(ffi::ARRAY_BUFFER, vbo);
        let stride = (4 * std::mem::size_of::<f32>()) as i32;
        gl.EnableVertexAttribArray(0);
        gl.VertexAttribPointer(0, 2, ffi::FLOAT, ffi::FALSE, stride, std::ptr::null());
        gl.EnableVertexAttribArray(1);
        gl.VertexAttribPointer(
            1,
            2,
            ffi::FLOAT,
            ffi::FALSE,
            stride,
            (2 * std::mem::size_of::<f32>()) as *const _,
        );
    }

    unsafe fn run_kawase(
        gl: &ffi::Gles2,
        p: &GlPrograms,
        mip_tex: &[ffi::types::GLuint],
        mip_sizes: &[(i32, i32)],
        src_tex: ffi::types::GLuint,
        out_tex: ffi::types::GLuint,
        offset: f32,
    ) {
        gl.Disable(ffi::BLEND);
        gl.Disable(ffi::SCISSOR_TEST);
        gl.Disable(ffi::DEPTH_TEST);
        gl.Disable(ffi::CULL_FACE);
        gl.BindFramebuffer(ffi::FRAMEBUFFER, p.fbo);
        Self::bind_quad(gl, p.quad_vbo);

        gl.UseProgram(p.downsample);
        gl.Uniform1i(p.ds_tex, 0);
        gl.Uniform1f(p.ds_offset, offset);

        let mut cur_tex = src_tex;
        for (&dst_tex, &(dw, dh)) in mip_tex.iter().zip(mip_sizes.iter()) {
            gl.FramebufferTexture2D(ffi::FRAMEBUFFER, ffi::COLOR_ATTACHMENT0, ffi::TEXTURE_2D, dst_tex, 0);
            gl.Viewport(0, 0, dw, dh);
            gl.Uniform2f(p.ds_halfpixel, 0.5 / dw as f32, 0.5 / dh as f32);
            bind_linear_2d(gl, ffi::TEXTURE0, cur_tex);
            gl.DrawArrays(ffi::TRIANGLES, 0, 6);
            cur_tex = dst_tex;
        }

        gl.UseProgram(p.upsample);
        gl.Uniform1i(p.us_tex, 0);
        gl.Uniform1f(p.us_offset, offset);
        for idx in (0..mip_tex.len()).rev() {
            let (dst_tex, (dw, dh)) = if idx == 0 {
                (out_tex, mip_sizes[0])
            } else {
                (mip_tex[idx - 1], mip_sizes[idx - 1])
            };
            gl.FramebufferTexture2D(ffi::FRAMEBUFFER, ffi::COLOR_ATTACHMENT0, ffi::TEXTURE_2D, dst_tex, 0);
            gl.Viewport(0, 0, dw, dh);
            gl.Uniform2f(p.us_halfpixel, 0.5 / dw as f32, 0.5 / dh as f32);
            bind_linear_2d(gl, ffi::TEXTURE0, mip_tex[idx]);
            gl.DrawArrays(ffi::TRIANGLES, 0, 6);
        }
    }

    fn render_elements_to_tex(
        renderer: &mut GlesRenderer,
        target_tex: &mut GlesTexture,
        size: Size<i32, Physical>,
        scale: Scale<f64>,
        clear_color: [f32; 4],
        elems: &[WaylandSurfaceRenderElement<GlesRenderer>],
    ) -> Result<(), String> {
        let mut fb = renderer
            .bind(target_tex)
            .map_err(|e| format!("bind offscreen failed: {e:?}"))?;
        let mut frame = renderer
            .render(&mut fb, size, Transform::Normal)
            .map_err(|e| format!("begin offscreen frame failed: {e:?}"))?;
        let dmg = [Rectangle::from_size(size)];
        frame
            .clear(clear_color.into(), &dmg)
            .map_err(|e| format!("clear offscreen failed: {e:?}"))?;
        if !elems.is_empty() {
            draw_render_elements(&mut frame, scale, elems, &dmg)
                .map_err(|e| format!("draw offscreen failed: {e:?}"))?;
        }
        let _ = frame.finish().map_err(|e| format!("finish offscreen failed: {e:?}"))?;
        let _ = renderer.with_context(|gl| unsafe { gl.Flush(); });
        Ok(())
    }

    fn collect_layer_elems(
        renderer: &mut GlesRenderer,
        output: &Output,
        target_layer: Layer,
        scale: Scale<f64>,
    ) -> Vec<WaylandSurfaceRenderElement<GlesRenderer>> {
        let mut out = Vec::new();
        let map = layer_map_for_output(output);
        for layer in map.layers_on(target_layer) {
            if let Some(geo) = map.layer_geometry(layer) {
                let loc = geo.loc.to_physical_precise_round(scale);
                let elems: Vec<WaylandSurfaceRenderElement<GlesRenderer>> =
                    AsRenderElements::<GlesRenderer>::render_elements(layer, renderer, loc, scale, 1.0);
                out.extend(elems);
            }
        }
        out
    }

    pub fn render_scene(
        &mut self,
        state: &Smallvil,
        renderer: &mut GlesRenderer,
        output: &Output,
        scale: Scale<f64>,
        size: Size<i32, Physical>,
    ) -> Result<GlesTexture, String> {
        if !self.is_active() {
            return Err("blur disabled".into());
        }
        if let Err(e) = self.ensure_resources(renderer, size) {
            tracing::warn!("Cedryu Dual-Kawase disabled due to init error: {e}");
            self.init_failed = true;
            return Err(e);
        }

        let w = size.w.max(1);
        let h = size.h.max(1);
        let s_f = scale.x as f32;
        let offset = self.offset;
        let flip_y = if self.flip_y { 1.0f32 } else { 0.0f32 };

        let mut bg_elems = Self::collect_layer_elems(renderer, output, Layer::Background, scale);
        bg_elems.extend(Self::collect_layer_elems(renderer, output, Layer::Bottom, scale));
        let bg_tex = self.bg_tex.as_mut().unwrap();
        Self::render_elements_to_tex(renderer, bg_tex, size, scale, [0.043, 0.063, 0.125, 1.0], &bg_elems)?;
        let bg_id = bg_tex.tex_id();
        let final_id = self.final_tex.as_ref().unwrap().tex_id();
        let layer_id = self.layer_tex.as_ref().unwrap().tex_id();
        let p = self.progs.as_ref().unwrap();

        let _fbo_st_res = renderer
            .with_context(|gl| unsafe {
                let guard = GlStateGuard::save(gl);
                Self::run_kawase(gl, p, &self.mip_tex, &self.mip_sizes, bg_id, self.blur_bg_tex, offset);
                gl.BindFramebuffer(ffi::FRAMEBUFFER, p.fbo);
                gl.FramebufferTexture2D(ffi::FRAMEBUFFER, ffi::COLOR_ATTACHMENT0, ffi::TEXTURE_2D, final_id, 0);
                gl.Viewport(0, 0, w, h);
                gl.Disable(ffi::BLEND);
                gl.UseProgram(p.copy);
                gl.Uniform1i(p.cp_tex, 0);
                bind_linear_2d(gl, ffi::TEXTURE0, bg_id);
                Self::bind_quad(gl, p.quad_vbo);
                let fbo_st = gl.CheckFramebufferStatus(ffi::FRAMEBUFFER);
                gl.DrawArrays(ffi::TRIANGLES, 0, 6);
                let gl_err = gl.GetError();
                gl.Flush();
                guard.restore(gl);
                (fbo_st, gl_err)
            })
            .map_err(|e| format!("bg blur pass failed: {e:?}"))?;
        let _cedryu_blur_diag_logged = ();
        static DIAG_COUNT: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
        let dc = DIAG_COUNT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        if dc < 3 || dc % 120 == 0 {
            tracing::info!(
                "blur diag frame={dc}: size={}x{} bg_id={bg_id} final_id={final_id} layer_id={layer_id} fbo_status=0x{:x} gl_err=0x{:x} bg_elems={}",
                w, h, _fbo_st_res.0, _fbo_st_res.1, bg_elems.len()
            );
        }
        if _fbo_st_res.0 != ffi::FRAMEBUFFER_COMPLETE {
            return Err(format!("final_tex FBO incomplete: 0x{:x}", _fbo_st_res.0));
        }

        let focused_surf = state.seat.get_keyboard().and_then(|k| k.current_focus());
        let wins: Vec<(Window, Point<i32, Logical>, bool)> = {
            let total = state.space.elements().count();
            state
                .space
                .elements()
                .enumerate()
                .filter_map(|(i, win)| {
                    let loc = state.space.element_location(win)?;
                    let is_foc = focused_surf
                        .as_ref()
                        .and_then(|s| win.toplevel().map(|t| t.wl_surface() == s))
                        .unwrap_or(i + 1 == total);
                    Some((win.clone(), loc, is_foc))
                })
                .collect()
        };

        for (win, loc, is_foc) in wins {
            let geo = win.geometry();
            let win_w = geo.size.w.max(120) as f32 * s_f;
            let win_h = geo.size.h.max(60) as f32 * s_f;
            let title_h = TITLEBAR_HEIGHT as f32 * s_f;
            let rx = loc.x as f32 * s_f;
            let ry = (loc.y - TITLEBAR_HEIGHT) as f32 * s_f;
            let rw = win_w;
            let rh = win_h + title_h;
            let radius = 12.0 * s_f;
            let foc_f = if is_foc { 1.0f32 } else { 0.0f32 };

            let p = self.progs.as_ref().unwrap();
            let blur_bg_id = self.blur_bg_tex;
            renderer
                .with_context(|gl| unsafe {
                    let guard = GlStateGuard::save(gl);
                    gl.BindFramebuffer(ffi::FRAMEBUFFER, p.fbo);
                    gl.FramebufferTexture2D(ffi::FRAMEBUFFER, ffi::COLOR_ATTACHMENT0, ffi::TEXTURE_2D, final_id, 0);
                    gl.Viewport(0, 0, w, h);
                    gl.Disable(ffi::SCISSOR_TEST);
                    gl.Enable(ffi::BLEND);
                    gl.BlendFunc(ffi::ONE, ffi::ONE_MINUS_SRC_ALPHA);
                    gl.UseProgram(p.rounded_glass);
                    gl.Uniform1i(p.rg_blur_tex, 0);
                    gl.Uniform2f(p.rg_res, w as f32, h as f32);
                    gl.Uniform4f(p.rg_rect, rx, ry, rw, rh);
                    gl.Uniform1f(p.rg_title_h, title_h);
                    gl.Uniform1f(p.rg_radius, radius);
                    gl.Uniform1f(p.rg_scale, s_f);
                    gl.Uniform1f(p.rg_focused, foc_f);
                    gl.Uniform1f(p.rg_flip_y, flip_y);
                    gl.Uniform4f(p.rg_glass_tint, 0.058 * 0.28, 0.090 * 0.28, 0.164 * 0.28, 0.28);
                    if is_foc {
                        gl.Uniform4f(p.rg_bar_tint, 0.078 * 0.68, 0.106 * 0.68, 0.161 * 0.68, 0.68);
                        gl.Uniform4f(p.rg_border_col, 0.36, 0.46, 0.64, 0.72);
                    } else {
                        gl.Uniform4f(p.rg_bar_tint, 0.063 * 0.56, 0.086 * 0.56, 0.133 * 0.56, 0.56);
                        gl.Uniform4f(p.rg_border_col, 0.22, 0.28, 0.38, 0.48);
                    }
                    bind_linear_2d(gl, ffi::TEXTURE0, blur_bg_id);
                    Self::bind_quad(gl, p.quad_vbo);
                    gl.DrawArrays(ffi::TRIANGLES, 0, 6);
                    guard.restore(gl);
                })
                .map_err(|e| format!("rounded glass draw failed: {e:?}"))?;

            let render_loc = (loc - geo.loc).to_physical_precise_round(scale);
            let win_elems: Vec<WaylandSurfaceRenderElement<GlesRenderer>> =
                AsRenderElements::<GlesRenderer>::render_elements(&win, renderer, render_loc, scale, 1.0);
            let layer_tex = self.layer_tex.as_mut().unwrap();
            Self::render_elements_to_tex(renderer, layer_tex, size, scale, [0.0, 0.0, 0.0, 0.0], &win_elems)?;

            let p = self.progs.as_ref().unwrap();
            renderer
                .with_context(|gl| unsafe {
                    let guard = GlStateGuard::save(gl);
                    gl.BindFramebuffer(ffi::FRAMEBUFFER, p.fbo);
                    gl.FramebufferTexture2D(ffi::FRAMEBUFFER, ffi::COLOR_ATTACHMENT0, ffi::TEXTURE_2D, final_id, 0);
                    gl.Viewport(0, 0, w, h);
                    gl.Disable(ffi::SCISSOR_TEST);
                    gl.Enable(ffi::BLEND);
                    gl.BlendFunc(ffi::ONE, ffi::ONE_MINUS_SRC_ALPHA);
                    gl.UseProgram(p.window_clip);
                    gl.Uniform1i(p.wc_tex, 0);
                    gl.Uniform2f(p.wc_res, w as f32, h as f32);
                    gl.Uniform4f(p.wc_rect, rx, ry, rw, rh);
                    gl.Uniform1f(p.wc_radius, radius);
                    gl.Uniform1f(p.wc_flip_y, flip_y);
                    bind_linear_2d(gl, ffi::TEXTURE0, layer_id);
                    Self::bind_quad(gl, p.quad_vbo);
                    gl.DrawArrays(ffi::TRIANGLES, 0, 6);
                    guard.restore(gl);
                })
                .map_err(|e| format!("window clip draw failed: {e:?}"))?;
        }

        let top_elems = Self::collect_layer_elems(renderer, output, Layer::Top, scale);
        let ovl_elems = Self::collect_layer_elems(renderer, output, Layer::Overlay, scale);

        if !top_elems.is_empty() || !ovl_elems.is_empty() {
            let p = self.progs.as_ref().unwrap();
            let blur_mid_id = self.blur_mid_tex;
            renderer
                .with_context(|gl| unsafe {
                    let guard = GlStateGuard::save(gl);
                    Self::run_kawase(gl, p, &self.mip_tex, &self.mip_sizes, final_id, blur_mid_id, offset);
                    guard.restore(gl);
                })
                .map_err(|e| format!("mid blur pass failed: {e:?}"))?;

            for elems in [top_elems, ovl_elems] {
                if elems.is_empty() {
                    continue;
                }
                let layer_tex = self.layer_tex.as_mut().unwrap();
                Self::render_elements_to_tex(renderer, layer_tex, size, scale, [0.0, 0.0, 0.0, 0.0], &elems)?;
                let p = self.progs.as_ref().unwrap();
                renderer
                    .with_context(|gl| unsafe {
                        let guard = GlStateGuard::save(gl);
                        gl.BindFramebuffer(ffi::FRAMEBUFFER, p.fbo);
                        gl.FramebufferTexture2D(ffi::FRAMEBUFFER, ffi::COLOR_ATTACHMENT0, ffi::TEXTURE_2D, final_id, 0);
                        gl.Viewport(0, 0, w, h);
                        gl.Disable(ffi::SCISSOR_TEST);
                        gl.Enable(ffi::BLEND);
                        gl.BlendFunc(ffi::ONE, ffi::ONE_MINUS_SRC_ALPHA);
                        gl.UseProgram(p.masked_glass);
                        gl.Uniform1i(p.mg_fg_tex, 0);
                        gl.Uniform1i(p.mg_blur_tex, 1);
                        bind_linear_2d(gl, ffi::TEXTURE0, layer_id);
                        bind_linear_2d(gl, ffi::TEXTURE1, blur_mid_id);
                        Self::bind_quad(gl, p.quad_vbo);
                        gl.DrawArrays(ffi::TRIANGLES, 0, 6);
                        gl.ActiveTexture(ffi::TEXTURE0);
                        guard.restore(gl);
                    })
                    .map_err(|e| format!("masked glass composite failed: {e:?}"))?;
            }
        }

        Ok(self.final_tex.as_ref().unwrap().clone())
    }
}
