//! The graphics side: captured buffers become HEVC in the GPU's memory, without a copy through the CPU.

use crate::{ffi::*, log, proto::now_us};
use std::{
    ffi::{CStr, c_void},
    ptr::{null, null_mut},
    sync::{
        Mutex, OnceLock,
        atomic::{AtomicBool, Ordering::Relaxed},
    },
};

pub const DRM_XRGB8888: u32 = u32::from_le_bytes(*b"XR24");
const DRM_ARGB8888: u32 = u32::from_le_bytes(*b"AR24");
/// Intel's tiled layouts (4, Y, X), then plain lines.
pub const MODIFIERS: [i64; 4] = [1 << 56 | 9, 1 << 56 | 2, 1 << 56 | 1, 0];
pub const RENDER: &CStr = c"/dev/dri/renderD128";

struct Device {
    hw: *mut AVBufferRef,
    va: VADisplay,
}
unsafe impl Send for Device {}
unsafe impl Sync for Device {}
static DEVICE: OnceLock<Device> = OnceLock::new();
pub static USE_444: AtomicBool = AtomicBool::new(true);
/// Above this many pixels full colour takes too long (8.6 ms for 2400x1600, 4.7 ms without). Windows that large are on a Retina
/// screen, where a colour shared by 2x2 pixels is still one per point.
const FULL_COLOUR: i32 = 2_200_000;
/// How fine a picture is when there is room: 22 cannot be told from the original. Higher is coarser, 7 more is half the bytes.
pub static QP: OnceLock<i32> = OnceLock::new();
pub fn best() -> i32 { *QP.get_or_init(|| 22) }

fn va() -> VADisplay { DEVICE.get().unwrap().va }
fn av_text(e: i32) -> String {
    let mut b = [0i8; 128];
    unsafe { av_strerror(e, b.as_mut_ptr().cast(), b.len()) };
    unsafe { CStr::from_ptr(b.as_ptr().cast()) }.to_string_lossy().into_owned()
}
fn va_text(e: VAStatus) -> String { unsafe { CStr::from_ptr(vaErrorStr(e)) }.to_string_lossy().into_owned() }

pub fn init() -> Result<(), String> {
    unsafe {
        av_log_set_level(AV_LOG_ERROR as i32);
        let mut hw = null_mut();
        let e = av_hwdevice_ctx_create(&mut hw, AVHWDeviceType_AV_HWDEVICE_TYPE_VAAPI, RENDER.as_ptr(), null_mut(), 0);
        if e < 0 {
            return Err(av_text(e));
        }
        let va = (*(*(*hw).data.cast::<AVHWDeviceContext>()).hwctx.cast::<AVVAAPIDeviceContext>()).display;
        let _ = DEVICE.set(Device { hw, va });
    }
    Ok(())
}

#[derive(Clone, Copy, Default, PartialEq, Debug)]
pub struct Rect { pub x: i32, pub y: i32, pub w: i32, pub h: i32 }

/// One captured picture, wherever it lives.
#[derive(Clone, Copy)]
pub struct Picture<'a> {
    pub w: u32,
    pub h: u32,
    pub modifier: u64,
    /// (offset, stride) of each plane
    pub planes: &'a [(u32, u32)],
    pub data: Data<'a>,
}
#[derive(Clone, Copy)]
pub enum Data<'a> { DmaBuf(i32), Memory(&'a [u8]) }

pub fn free(surface: VASurfaceID) {
    let mut s = surface;
    unsafe { vaDestroySurfaces(va(), &mut s, 1) };
}

/// The captured buffer as a surface of the video engine. The same buffer comes back again and again: do this once.
pub fn import(p: &Picture) -> Option<VASurfaceID> {
    unsafe {
        let mut surface = VA_INVALID_ID;
        let status = match p.data {
            Data::DmaBuf(fd) => {
                let mut d = VADRMPRIMESurfaceDescriptor { fourcc: VA_FOURCC_BGRX, width: p.w, height: p.h, num_objects: 1, num_layers: 1, ..Default::default() };
                d.objects[0].fd = fd;
                d.objects[0].size = libc::lseek(fd, 0, libc::SEEK_END) as u32;
                d.objects[0].drm_format_modifier = p.modifier;
                d.layers[0].drm_format = DRM_XRGB8888;
                d.layers[0].num_planes = p.planes.len() as u32;
                for (i, (offset, stride)) in p.planes.iter().enumerate().take(4) {
                    d.layers[0].offset[i] = *offset;
                    d.layers[0].pitch[i] = *stride;
                }
                let mut a = [attribute(VASurfaceAttribType_VASurfaceAttribMemoryType), attribute(VASurfaceAttribType_VASurfaceAttribExternalBufferDescriptor)];
                a[0].value.value.i = VA_SURFACE_ATTRIB_MEM_TYPE_DRM_PRIME_2 as i32;
                a[1].value.type_ = VAGenericValueType_VAGenericValueTypePointer;
                a[1].value.value.p = (&raw mut d).cast();
                vaCreateSurfaces(va(), VA_RT_FORMAT_RGB32, p.w, p.h, &mut surface, 1, a.as_mut_ptr(), 2)
            }
            Data::Memory(_) => {
                let mut a = attribute(VASurfaceAttribType_VASurfaceAttribPixelFormat);
                a.value.value.i = VA_FOURCC_BGRX as i32;
                vaCreateSurfaces(va(), VA_RT_FORMAT_RGB32, p.w, p.h, &mut surface, 1, &mut a, 1)
            }
        };
        if status != 0 {
            log!("import: {}", va_text(status));
            return None;
        }
        Some(surface)
    }
}
fn attribute(kind: VASurfaceAttribType) -> VASurfaceAttrib {
    let mut a = VASurfaceAttrib { type_: kind, flags: VA_SURFACE_ATTRIB_SETTABLE, ..Default::default() };
    a.value.type_ = VAGenericValueType_VAGenericValueTypeInteger;
    a
}

/// Copies a picture that came through ordinary memory.
fn upload(p: &Picture, surface: VASurfaceID) -> bool {
    let Data::Memory(bytes) = p.data else { return true };
    unsafe {
        let (mut im, mut to) = (VAImage::default(), null_mut::<c_void>());
        if vaDeriveImage(va(), surface, &mut im) != 0 {
            return false;
        }
        let ok = vaMapBuffer(va(), im.buf, &mut to) == 0;
        if ok {
            let (offset, stride, row) = (p.planes[0].0 as usize, p.planes[0].1 as usize, p.w as usize * 4);
            for y in 0..p.h as usize {
                let Some(line) = bytes.get(offset + y * stride..offset + y * stride + row) else { break };
                std::ptr::copy_nonoverlapping(line.as_ptr(), to.cast::<u8>().add(im.offsets[0] as usize + y * im.pitches[0] as usize), row);
            }
            vaUnmapBuffer(va(), im.buf);
        }
        vaDestroyImage(va(), im.image_id);
        ok
    }
}

/// One HEVC stream. Its size is a little larger than the window's.
pub struct Encoder {
    codec: *mut AVCodecContext,
    qp: Option<*mut [i32; 3]>,
    frames: *mut AVBufferRef,
    vpp: VAContextID,
    config: VAConfigID,
    pub w: i32,
    pub h: i32,
    /// It has not encoded anything yet.
    pub fresh: bool,
}

/// Made by one thread, used by another.
unsafe impl Send for Encoder {}

impl Drop for Encoder {
    fn drop(&mut self) {
        unsafe {
            if self.vpp != VA_INVALID_ID { vaDestroyContext(va(), self.vpp); }
            if self.config != VA_INVALID_ID { vaDestroyConfig(va(), self.config); }
            avcodec_free_context(&mut self.codec);
            av_buffer_unref(&mut self.frames);
        }
    }
}

/// Where FFmpeg keeps the quality of key frames, of the others, and of those that look ahead (`fixed_qp_idr`, `_p`, `_b` in vaapi_encode_h265.c).
/// It writes them in the head of every picture but offers no way to change them, short of a new encoder, 40 to 140 ms and a key frame.
/// (A region of interest that covers all looks like one: in this mode the picture then does not say its own quality, and arrives garbled.)
unsafe fn quality(c: &AVCodecContext) -> Option<*mut [i32; 3]> {
    let (p, q) = (c.priv_data.cast::<i32>(), best());
    let n = unsafe { libc::malloc_usable_size(c.priv_data) } / 4;
    let mut at = (0..n.saturating_sub(2)).map(|i| unsafe { p.add(i) }.cast::<[i32; 3]>()).filter(|a| unsafe { a.read() } == [q, q, (q + 25).min(51)]);
    let one = at.next().filter(|_| at.next().is_none());
    if one.is_none() { static TOLD: AtomicBool = AtomicBool::new(false); if !TOLD.swap(true, Relaxed) { log!("this FFmpeg hides its quality: pictures stay as fine on a slow network"); } }
    one
}

impl Encoder {
    /// Can `encode` make a picture coarser?
    pub fn flexible(&self) -> bool { self.qp.is_some() }
    pub fn open(sid: u32, w: i32, h: i32) -> Option<Encoder> {
        for full in [true, false] {
            if full && (!USE_444.load(Relaxed) || w * h > FULL_COLOUR) {
                continue;
            }
            let t = now_us();
            let name = if full { "4:4:4" } else { "4:2:0" };
            match Self::try_open(w, h, full) {
                Ok(e) => {
                    log!("stream {sid}: encoder {w}x{h} {name} in {} ms", (now_us() - t) / 1000);
                    return Some(e);
                }
                Err(e) => log!("encoder {name} refused: {e}"),
            }
            if full {
                USE_444.store(false, Relaxed);
            }
        }
        None
    }

    fn try_open(w: i32, h: i32, full: bool) -> Result<Encoder, String> {
        unsafe {
            let mut e = Encoder { codec: null_mut(), frames: av_hwframe_ctx_alloc(DEVICE.get().unwrap().hw), vpp: VA_INVALID_ID, config: VA_INVALID_ID, w, h, fresh: true, qp: None };
            let f = &mut *(*e.frames).data.cast::<AVHWFramesContext>();
            f.format = AVPixelFormat_AV_PIX_FMT_VAAPI;
            f.sw_format = if full { AVPixelFormat_AV_PIX_FMT_VUYX } else { AVPixelFormat_AV_PIX_FMT_NV12 };
            (f.width, f.height, f.initial_pool_size) = (w, h, 0);   // made when needed: six cleared surfaces take longer than all the rest
            check(av_hwframe_ctx_init(e.frames))?;
            let codec = avcodec_find_encoder_by_name(c"hevc_vaapi".as_ptr());
            e.codec = avcodec_alloc_context3(codec);
            let c = &mut *e.codec;
            (c.width, c.height) = (w, h);
            c.time_base = AVRational { num: 1, den: 1_000_000 };
            c.framerate = AVRational { num: 60, den: 1 };
            c.pix_fmt = AVPixelFormat_AV_PIX_FMT_VAAPI;
            c.hw_frames_ctx = av_buffer_ref(e.frames);
            (c.gop_size, c.max_b_frames, c.global_quality) = (1 << 20, 0, best());
            // Three numbers that are nowhere else, see `quality`.
            (c.i_quant_factor, c.i_quant_offset, c.b_quant_factor, c.b_quant_offset) = (1., 0., 1., 25.);
            c.colorspace = AVColorSpace_AVCOL_SPC_BT709;
            c.color_primaries = AVColorPrimaries_AVCOL_PRI_BT709;
            c.color_trc = AVColorTransferCharacteristic_AVCOL_TRC_BT709;
            c.color_range = AVColorRange_AVCOL_RANGE_MPEG;
            let mut o = null_mut();
            for (k, v) in [(c"rc_mode", c"CQP"), (c"async_depth", c"1"), (c"forced_idr", c"1"), (c"low_power", c"0")] {
                av_dict_set(&mut o, k.as_ptr(), v.as_ptr(), 0);
            }
            let r = avcodec_open2(e.codec, codec, &mut o);
            av_dict_free(&mut o);
            check(r)?;
            e.qp = quality(c);
            if vaCreateConfig(va(), VAProfile_VAProfileNone, VAEntrypoint_VAEntrypointVideoProc, null_mut(), 0, &mut e.config) != 0
                || vaCreateContext(va(), e.config, w, h, VA_PROGRESSIVE as i32, null_mut(), 0, &mut e.vpp) != 0
            {
                return Err("video processing unavailable".into());
            }
            Ok(e)
        }
    }

    /// Encodes the part of a captured picture, `size` once encoded; each packet goes to `out` with "this is a key frame".
    /// `coarser`: than the best.
    pub fn encode(&mut self, p: &Picture, surface: VASurfaceID, part: Rect, size: (i32, i32), key: bool, coarser: i32, mut out: impl FnMut(bool, &[u8])) {
        if !upload(p, surface) {
            return;
        }
        unsafe {
            let (mut f, mut pkt) = (av_frame_alloc(), av_packet_alloc());
            if av_hwframe_get_buffer(self.frames, f, 0) >= 0 {
                let r = self.convert(surface, part, size, (*f).data[3] as usize as VASurfaceID);
                if r != 0 {
                    log!("convert: {}", va_text(r));
                }
                (*f).pts = now_us() as i64;
                (*f).color_range = AVColorRange_AVCOL_RANGE_MPEG;
                (*f).colorspace = AVColorSpace_AVCOL_SPC_BT709;
                if let Some(q) = self.qp { let v = (best() + coarser).clamp(1, 51); q.write([v, v, v]); }
                if key {
                    (*f).pict_type = AVPictureType_AV_PICTURE_TYPE_I;
                }
                if let Err(e) = check(avcodec_send_frame(self.codec, f)) {
                    log!("send_frame: {e}");
                }
                while avcodec_receive_packet(self.codec, pkt) >= 0 {
                    out((*pkt).flags & AV_PKT_FLAG_KEY as i32 != 0, std::slice::from_raw_parts((*pkt).data, (*pkt).size as usize));
                    av_packet_unref(pkt);
                }
            }
            av_packet_free(&mut pkt);
            av_frame_free(&mut f);
        }
    }

    /// Cuts the window out of the capture and turns it into the encoder's colours.
    unsafe fn convert(&self, from: VASurfaceID, part: Rect, size: (i32, i32), to: VASurfaceID) -> VAStatus {
        let r = VARectangle { x: part.x as i16, y: part.y as i16, width: part.w as u16, height: part.h as u16 };
        let o = VARectangle { x: 0, y: 0, width: size.0 as u16, height: size.1 as u16 };
        let mut pp = VAProcPipelineParameterBuffer {
            surface: from, surface_region: &r, output_region: &o, output_background_color: 0xff000000,
            surface_color_standard: _VAProcColorStandardType_VAProcColorStandardBT709,
            output_color_standard: _VAProcColorStandardType_VAProcColorStandardBT709, ..Default::default()
        };
        pp.input_color_properties.color_range = VA_SOURCE_RANGE_FULL as u8;
        pp.output_color_properties.color_range = VA_SOURCE_RANGE_REDUCED as u8;
        unsafe {
            let mut b = VA_INVALID_ID;
            let mut v = vaCreateBuffer(va(), self.vpp, VABufferType_VAProcPipelineParameterBufferType, size_of_val(&pp) as u32, 1, (&raw mut pp).cast(), &mut b);
            if v != 0 {
                return v;
            }
            v = vaBeginPicture(va(), self.vpp, to);
            if v == 0 {
                v = vaRenderPicture(va(), self.vpp, &mut b, 1);
                let e = vaEndPicture(va(), self.vpp);
                if v == 0 { v = e }
            }
            vaDestroyBuffer(va(), b);
            v
        }
    }
}
fn check(r: i32) -> Result<(), String> { if r < 0 { Err(av_text(r)) } else { Ok(()) } }

// ---------------------------------------------------------------- reading pixels back

struct Gl {
    display: EGLDisplay,
    context: EGLContext,
    create: unsafe extern "C" fn(EGLDisplay, EGLContext, EGLenum, EGLClientBuffer, *const EGLint) -> EGLImageKHR,
    destroy: unsafe extern "C" fn(EGLDisplay, EGLImageKHR) -> EGLBoolean,
    target: unsafe extern "C" fn(GLenum, GLeglImageOES),
}
unsafe impl Send for Gl {}

impl Gl {
    fn new() -> Option<Gl> {
        unsafe {
            let g = gbm_create_device(libc::open(RENDER.as_ptr(), libc::O_RDWR | libc::O_CLOEXEC));
            if g.is_null() {
                return None;
            }
            let display = eglGetPlatformDisplay(EGL_PLATFORM_GBM_KHR, g.cast(), null());
            if display.is_null() || eglInitialize(display, null_mut(), null_mut()) == 0 || eglBindAPI(EGL_OPENGL_ES_API) == 0 {
                return None;
            }
            let context = eglCreateContext(display, null_mut(), null_mut(), [EGL_CONTEXT_MAJOR_VERSION as i32, 3, EGL_NONE as i32].as_ptr());
            if context.is_null() {
                return None;
            }
            Some(Gl {
                display, context,
                create: std::mem::transmute::<_, Option<_>>(eglGetProcAddress(c"eglCreateImageKHR".as_ptr()))?,
                destroy: std::mem::transmute::<_, Option<_>>(eglGetProcAddress(c"eglDestroyImageKHR".as_ptr()))?,
                target: std::mem::transmute::<_, Option<_>>(eglGetProcAddress(c"glEGLImageTargetTexture2DOES".as_ptr()))?,
            })
        }
    }

    unsafe fn read(&self, fd: i32, p: &Picture, r: Rect, px: &mut [u8]) -> bool {
        unsafe {
            if eglBindAPI(EGL_OPENGL_ES_API) == 0 || eglMakeCurrent(self.display, null_mut(), null_mut(), self.context) == 0 {
                return false;
            }
            let a: Vec<EGLint> = [
                (EGL_WIDTH, p.w), (EGL_HEIGHT, p.h), (EGL_LINUX_DRM_FOURCC_EXT, DRM_ARGB8888), (EGL_DMA_BUF_PLANE0_FD_EXT, fd as u32),
                (EGL_DMA_BUF_PLANE0_OFFSET_EXT, p.planes[0].0), (EGL_DMA_BUF_PLANE0_PITCH_EXT, p.planes[0].1),
                (EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT, p.modifier as u32), (EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT, (p.modifier >> 32) as u32),
            ].iter().flat_map(|(k, v)| [*k as EGLint, *v as EGLint]).chain([EGL_NONE as EGLint]).collect();
            let image = (self.create)(self.display, null_mut(), EGL_LINUX_DMA_BUF_EXT, null_mut(), a.as_ptr());
            let mut ok = false;
            if !image.is_null() {
                let (mut t, mut fb) = (0, 0);
                glGenTextures(1, &mut t);
                glBindTexture(GL_TEXTURE_2D, t);
                (self.target)(GL_TEXTURE_2D, image);
                glGenFramebuffers(1, &mut fb);
                glBindFramebuffer(GL_FRAMEBUFFER, fb);
                glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, t, 0);
                if glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE {
                    glPixelStorei(GL_PACK_ALIGNMENT, 4);
                    glReadPixels(r.x, r.y, r.w, r.h, GL_RGBA, GL_UNSIGNED_BYTE, px.as_mut_ptr().cast());
                    ok = glGetError() == GL_NO_ERROR;
                }
                glDeleteFramebuffers(1, &fb);
                glDeleteTextures(1, &t);
                (self.destroy)(self.display, image);
            }
            eglMakeCurrent(self.display, null_mut(), null_mut(), null_mut());
            ok
        }
    }
}

/// Pixels of a part of a capture, 4 bytes each, transparency last.
/// (vaGetImage would do in theory, but on Intel's driver it ignores its rectangle and corrupts memory with imported surfaces.)
pub fn read_pixels(p: &Picture, r: Rect) -> Option<Vec<u8>> {
    static GL: Mutex<Option<Option<Gl>>> = Mutex::new(None);
    let row = r.w as usize * 4;
    let mut px = vec![0; row * r.h as usize];
    match p.data {
        Data::Memory(b) => {
            for (j, line) in px.chunks_exact_mut(row).enumerate() {
                let at = p.planes[0].0 as usize + (r.y as usize + j) * p.planes[0].1 as usize + r.x as usize * 4;
                line.copy_from_slice(b.get(at..at + row)?);
            }
            Some(px)
        }
        Data::DmaBuf(fd) => {
            let mut gl = GL.lock().unwrap_or_else(|e| e.into_inner());
            let gl = gl.get_or_insert_with(|| {
                let g = Gl::new();
                if g.is_none() { log!("OpenGL unavailable: menus will have square corners"); }
                g
            });
            unsafe { gl.as_ref()?.read(fd, p, r, &mut px) }.then_some(px)
        }
    }
}
