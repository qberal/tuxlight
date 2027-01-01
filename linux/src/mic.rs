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
struct Reserve { wanted: bool, samples: VecDeque<i16>, part: f64, level: f64, want: f64, playing: bool, least: usize, time: usize, calm: usize, before: f64 }
impl Default for Reserve { fn default() -> Self { Reserve { wanted: false, samples: VecDeque::new(), part: 0., level: 0., want: 0.09 * RATE, playing: false, least: usize::MAX, time: 0, calm: 120 * RATE as usize, before: 0. } } }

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
    /// What nothing has touched for two minutes goes: trouble at the beginning of a call does not make the voice late until its end. Nobody hears it go,
    /// at 0.4 %. If that was too much: all of it is back after one gap, and it takes four times as long until the next try.
    fn shrink(&mut self, n: usize) {
        (self.least, self.time) = (self.least.min(self.samples.len().saturating_sub(n)), self.time + n);
        if self.time >= self.calm {
            let less = (self.want - (self.least as f64 - 0.03 * RATE)).max(0.09 * RATE);
            if less < self.want - 0.02 * RATE { (self.before, self.want) = (self.before.max(self.want), less); }
        } else if self.level < self.want * 1.1 { return; } // else it is still on its way down
        (self.least, self.time) = (usize::MAX, 0);
    }
    fn late(&mut self) {
        if self.before > 0. { self.calm *= 4; }
        self.want = (self.want * 1.4).min(0.25 * RATE).max(self.before);
        (self.playing, self.before, self.least, self.time) = (false, 0., usize::MAX, 0);
        log!("microphone: late, reserve {} ms", (self.want / RATE * 1000.) as u32);
    }
    fn fill(&mut self, out: &mut [u8]) {
        let mut out = out.chunks_exact_mut(2);
        if !self.playing && self.samples.len() as f64 >= self.want { self.playing = true; self.shorten(); }
        if self.playing {
            self.level += (self.samples.len() as f64 - self.level) * 0.02;
            self.shrink(out.len());
            let step = 1. + ((self.level - self.want) / self.want * 0.01).clamp(-0.004, 0.004);
            loop {
                if self.samples.len() < 2 { self.late(); break; }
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
        let s = StreamRc::new(self.core.clone(), crate::apps::say("Mac Microphone", "Micro du Mac"), properties! {
            *pw::keys::MEDIA_CLASS => "Audio/Source", *pw::keys::NODE_NAME => format!("tuxlight-mic-{}", std::process::id()), *pw::keys::NODE_DESCRIPTION => crate::apps::say("Mac Microphone", "Micro du Mac"),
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

#[cfg(test)]
mod tests {
    use super::*;

    /// How late (ms) the voice is, every 5 ms of a call; None in a hole. 10 ms come in at a time, and nothing from `held.0` to `held.1` seconds: then it is all there at once.
    /// The samples are numbers that go up, so each one says when it was spoken.
    fn call(secs: usize, held: &[(f64, f64)]) -> Vec<Option<f64>> {
        let (mut r, mut said, mut late) = (Reserve { wanted: true, ..Default::default() }, 0, vec![]);
        for now in (240..=secs * 48000).step_by(240) {
            let t = now as f64 / RATE;
            while said + 480 <= now && !held.iter().any(|h| h.0 <= t && t < h.1) {
                r.push(&(said..said + 480).flat_map(|n| (1 + (n % 30000) as i16).to_le_bytes()).collect::<Vec<_>>());
                said += 480;
            }
            let mut out = [0; 480];
            r.fill(&mut out);
            let v = |i: usize| i16::from_le_bytes([out[i * 2], out[i * 2 + 1]]) as i64;
            if (0..240).any(|i| v(i) == 0) { late.push(None); }
            else if (0..=2).contains(&(v(239) - v(238))) { late.push(Some((now as i64 - v(239)).rem_euclid(30000) as f64 / 48.)); }
            else { late.push(*late.last().unwrap()); } // between the last number and the first: says nothing
        }
        late
    }

    #[test]
    fn trouble_at_the_beginning_is_forgotten() {
        let late = call(900, &[(5., 5.15), (20., 20.25), (40., 40.35), (300., 300.15)]);
        let at = |s: usize| late[s * 200].unwrap();
        assert!(at(4) < 110. && at(100) > 240., "{} {}", at(4), at(100));
        assert!(at(290) < 110., "still {} ms late", at(290));
        assert!(at(310) > 240. && at(700) > 240., "one hole and all of it is back, for longer: {} {}", at(310), at(700));
        assert!(at(890) < 110., "still {} ms late", at(890));
        // Only what was held back makes a hole, and nowhere a sample is left out or said twice: 0.4 % faster is all.
        assert_eq!(late[200..].windows(2).filter(|w| w[0].is_some() && w[1].is_none()).count(), 4);
        for w in late.windows(2) { if let [Some(a), Some(b)] = w { assert!((a - b).abs() < 0.1, "{a} -> {b}"); } }
    }
}
