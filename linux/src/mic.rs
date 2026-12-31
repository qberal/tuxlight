//! The Mac's microphone, as a microphone of the PC. It exists while the Mac offers it and is then the default one;
//! the Mac only listens while a program of the PC records. Without the Mac, the PC's own microphone is back.

use crate::{capture::{bytes, id, prop}, log, opus, proto::send};
use pipewire as pw;
use pw::{
    properties::properties,
    spa::{param::ParamType, pod::{Object, Pod, Value, ValueArray}, sys::*, utils::{Direction, Id, SpaTypes}},
    stream::{StreamFlags, StreamListener, StreamRc, StreamState},
};
use std::{cell::RefCell, collections::VecDeque, rc::Rc};

const RATE: f64 = 48000.;

/// Packets come through Wi-Fi in bursts, and the two sound cards never run at exactly the same speed: same reserve as in Sound.swift.
struct Reserve { wanted: bool, samples: VecDeque<i16>, part: f64, level: f64, want: f64, playing: bool }
impl Default for Reserve { fn default() -> Self { Reserve { wanted: false, samples: VecDeque::new(), part: 0., level: 0., want: 0.09 * RATE, playing: false } } }

impl Reserve {
    fn push(&mut self, pcm: &[u8]) {
        if !self.wanted { return; }
        self.samples.extend(pcm.chunks_exact(2).map(|b| i16::from_le_bytes([b[0], b[1]])));
        if self.samples.len() as f64 > self.want + 0.3 * RATE { self.shorten(); } // the network held everything back: do not stay late
    }
    fn shorten(&mut self) {
        let extra = self.samples.len().saturating_sub(self.want as usize);
        self.samples.drain(..extra);
        self.level = self.want;
    }
    fn fill(&mut self, out: &mut [u8]) {
        let mut out = out.chunks_exact_mut(2);
        if !self.playing && self.samples.len() as f64 >= self.want { self.playing = true; self.shorten(); }
        if self.playing {
            self.level += (self.samples.len() as f64 - self.level) * 0.02;
            let step = 1. + ((self.level - self.want) / self.want * 0.01).clamp(-0.004, 0.004);
            loop {
                if self.samples.len() < 2 { self.playing = false; self.want = (self.want * 1.4).min(0.25 * RATE); log!("microphone: late, reserve {} ms", (self.want / RATE * 1000.) as u32); break; }
                let Some(o) = out.next() else { break };
                let (a, b) = (self.samples[0] as f64, self.samples[1] as f64);
                o.copy_from_slice(&((a + (b - a) * self.part) as i16).to_le_bytes());
                self.part += step;
                while self.part >= 1. { self.part -= 1.; self.samples.pop_front(); }
            }
        }
        out.for_each(|o| o.fill(0));
    }
}

pub struct Mic { core: pw::core::CoreRc, stream: RefCell<Option<(StreamRc, StreamListener<()>)>>, reserve: Rc<RefCell<Reserve>>, opus: RefCell<Option<(opus::Decoder, u32)>> }

impl Mic {
    pub fn new(core: pw::core::CoreRc) -> Mic { Mic { core, stream: Default::default(), reserve: Default::default(), opus: Default::default() } }

    pub fn offer(&self, on: bool) {
        let old = self.stream.borrow_mut().take();
        if on {
            let s = old.map(Ok).unwrap_or_else(|| self.source());
            *self.stream.borrow_mut() = s.map_err(|e| log!("microphone: {e}")).ok();
        }
    }
    pub fn heard(&self, pcm: &[u8]) { if self.stream.borrow().is_some() { self.reserve.borrow_mut().push(pcm); } }
    /// u32 number, Opus.
    pub fn heard_opus(&self, d: &[u8]) {
        let Some((n, p)) = d.split_first_chunk().filter(|_| self.stream.borrow().is_some()) else { return };
        let (n, mut o) = (u32::from_le_bytes(*n), self.opus.borrow_mut());
        if o.is_none() { *o = opus::Decoder::mono().map(|d| (d, n.wrapping_sub(1))); }
        let Some((dec, last)) = o.as_mut() else { return };
        let mut out = vec![];
        let gone = n.wrapping_sub(*last).wrapping_sub(1);
        if gone <= 10 { for _ in 0..gone { out.extend(dec.decode(None)); } }
        out.extend(dec.decode(Some(p)));
        *last = n;
        let bytes: Vec<u8> = out.iter().flat_map(|v| v.to_le_bytes()).collect();
        self.reserve.borrow_mut().push(&bytes);
    }

    fn source(&self) -> Result<(StreamRc, StreamListener<()>), pw::Error> {
        // Above every sound card, so that programs set to "default" take it. TL_MIC_LAST: tests, below all of them.
        let priority = if std::env::var_os("TL_MIC_LAST").is_some() { "1" } else { "3000" };
        let s = StreamRc::new(self.core.clone(), "Micro du Mac", properties! {
            *pw::keys::MEDIA_CLASS => "Audio/Source", *pw::keys::NODE_NAME => format!("tuxlight-mic-{}", std::process::id()), *pw::keys::NODE_DESCRIPTION => "Micro du Mac",
            *pw::keys::NODE_LATENCY => "480/48000", *pw::keys::NODE_VIRTUAL => "true", "audio.position" => "[ MONO ]", "priority.session" => priority, "node.pause-on-idle" => "true",
        })?;
        let reserve = self.reserve.clone();
        let l = s.add_local_listener::<()>().state_changed(move |s, _, _, new| {
            let on = new == StreamState::Streaming;
            if reserve.borrow().wanted != on {
                *reserve.borrow_mut() = Reserve { wanted: on, ..Default::default() }; // nothing left of the last time
                if !on { let _ = s.flush(false); }
                log!("microphone: {}", if on { "a program records" } else { "nobody records" });
                send(b'U', 0, &[&[on as u8]]);
            }
        }).process({ let reserve = self.reserve.clone(); move |s, _| unsafe {
            let b = s.dequeue_raw_buffer();
            if b.is_null() { return; }
            let d = &mut *(*(*b).buffer).datas;
            if !d.data.is_null() && !d.chunk.is_null() {
                let most = d.maxsize as usize / 2;
                let n = match (*b).requested as usize { 0 => most, r => r.min(most) };
                reserve.borrow_mut().fill(std::slice::from_raw_parts_mut(d.data.cast::<u8>(), n * 2));
                (*d.chunk).offset = 0; (*d.chunk).stride = 2; (*d.chunk).size = n as u32 * 2;
            }
            s.queue_raw_buffer(b);
        }}).register()?;
        let format = bytes(Object { type_: SpaTypes::ObjectParamFormat.as_raw(), id: ParamType::EnumFormat.as_raw(), properties: vec![
            prop(SPA_FORMAT_mediaType, id(SPA_MEDIA_TYPE_audio)), prop(SPA_FORMAT_mediaSubtype, id(SPA_MEDIA_SUBTYPE_raw)), prop(SPA_FORMAT_AUDIO_format, id(SPA_AUDIO_FORMAT_S16_LE)),
            prop(SPA_FORMAT_AUDIO_rate, Value::Int(RATE as i32)), prop(SPA_FORMAT_AUDIO_channels, Value::Int(1)),
            prop(SPA_FORMAT_AUDIO_position, Value::ValueArray(ValueArray::Id(vec![Id(SPA_AUDIO_CHANNEL_MONO)]))),
        ] });
        s.connect(Direction::Output, None, StreamFlags::MAP_BUFFERS, &mut [Pod::from_bytes(&format).unwrap()])?;
        Ok((s, l))
    }
}
