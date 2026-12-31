//! Sound in small packets, 10 ms each: over UDP only (through SSH it stays raw). At 256 kbit/s nobody hears it, and a lost one is made up.

use crate::{ffi::*, log};

pub const FRAMES: usize = 480;

pub struct Encoder { e: *mut OpusEncoder, rate: i32 }
unsafe impl Send for Encoder {}
impl Encoder {
    pub fn stereo() -> Option<Encoder> {
        let mut err = 0;
        let e = unsafe { opus_encoder_create(48000, 2, OPUS_APPLICATION_RESTRICTED_LOWDELAY as i32, &mut err) };
        if e.is_null() { log!("opus: {err}"); return None; }
        Some(Encoder { e, rate: 0 })
    }
    /// `room`: bytes per microsecond of the network.
    pub fn encode(&mut self, pcm: &[i16], room: f64) -> Option<Vec<u8>> {
        assert_eq!(pcm.len(), 2 * FRAMES);
        let rate = if room > 3. { 256_000 } else if room > 1. { 160_000 } else { 80_000 };
        if rate != self.rate { self.rate = rate; unsafe { opus_encoder_ctl(self.e, OPUS_SET_BITRATE_REQUEST as i32, rate); } }
        let mut out = vec![0u8; 520];
        let n = unsafe { opus_encode(self.e, pcm.as_ptr(), FRAMES as i32, out.as_mut_ptr(), out.len() as i32) };
        if n < 1 { return None; }
        out.truncate(n as usize);
        Some(out)
    }
}
impl Drop for Encoder { fn drop(&mut self) { unsafe { opus_encoder_destroy(self.e) } } }

pub struct Decoder(*mut OpusDecoder);
unsafe impl Send for Decoder {}
impl Decoder {
    pub fn mono() -> Option<Decoder> { let mut err = 0; let d = unsafe { opus_decoder_create(48000, 1, &mut err) }; (!d.is_null()).then_some(Decoder(d)) }
    /// None: it was lost.
    pub fn decode(&mut self, p: Option<&[u8]>) -> Vec<i16> {
        let mut out = vec![0i16; if p.is_some() { 5760 } else { FRAMES }];
        let n = unsafe { opus_decode(self.0, p.map_or(std::ptr::null(), |p| p.as_ptr()), p.map_or(0, |p| p.len() as i32), out.as_mut_ptr(), out.len() as i32, 0) };
        out.truncate(n.max(0) as usize);
        out
    }
}
impl Drop for Decoder { fn drop(&mut self) { unsafe { opus_decoder_destroy(self.0) } } }

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn a_note() {
        let (mut e, mut n) = (Encoder::stereo().unwrap(), 0);
        for i in 0..100 {
            let pcm: Vec<i16> = (0..FRAMES).flat_map(|k| { let v = (((i * FRAMES + k) as f64 * 440. * std::f64::consts::TAU / 48000.).sin() * 8000.) as i16; [v, v] }).collect();
            n = e.encode(&pcm, 100.).unwrap().len();
        }
        assert!((200..=400).contains(&n), "{n}");
    }
}
