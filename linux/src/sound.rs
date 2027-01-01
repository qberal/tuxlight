//! The sound of one program, played by the Mac instead of the PC.
//! A virtual loudspeaker lives as long as the Mac listens; the program's streams are pointed at it.
//! When it goes away, for whatever reason, the PC's sound service sends them back to the real one.

use crate::{apps, capture::{id, prop}, log, opus, proto::{direct, now_us, send}};
use pipewire as pw;
use pw::{
    metadata::Metadata,
    node::{Node, NodeListener},
    properties::properties,
    registry::{GlobalObject, Listener, RegistryRc},
    spa::{param::ParamType, pod::{Object, Pod, Value, ValueArray}, sys::*, utils::{Direction, Id, SpaTypes, dict::DictRef}},
    stream::{StreamFlags, StreamListener, StreamRc},
    types::ObjectType,
};
use std::{cell::RefCell, collections::{HashMap, HashSet}, rc::Rc};

const RATE: u32 = 48000;
const NAME: &str = "tuxlight";
/// Bytes per microsecond to choose the quality by where nobody measures them: 160 kbit/s. As it is, sound was 1.5 Mbit/s, and keys and pictures waited behind it.
const THROUGH_SSH: f64 = 2.;

#[derive(Default)]
struct Inner {
    on: bool,
    pids: HashSet<i32>,
    sink: Option<(StreamRc, StreamListener<Quiet>)>,
    registry: Option<(RegistryRc, Listener)>,
    metadata: Option<Metadata>,
    /// what is known of the programs playing something: node id -> (its proxy, process id)
    players: HashMap<u32, (Node, NodeListener, Rc<RefCell<i32>>)>,
    clients: HashMap<u32, i32>, // connection -> process, for players that do not say it themselves
    serials: HashMap<u32, String>,
    moved: HashSet<u32>,
}
#[derive(Clone)]
pub struct Sound { core: pw::core::CoreRc, inner: Rc<RefCell<Inner>> }

/// Since when nothing but silence was played; what is left over from the last whole packet.
#[derive(Default)]
struct Quiet { since: u64, rest: Vec<i16>, opus: Option<opus::Encoder>, number: u32 }

impl Sound {
    pub fn new(core: pw::core::CoreRc) -> Sound { Sound { core, inner: Default::default() } }

    pub fn set(&self, on: bool, pids: HashSet<i32>) {
        let changed = { let mut i = self.inner.borrow_mut(); let c = i.on != on; (i.on, i.pids) = (on, pids); c };
        if changed && on {
            match self.sink() { Ok(s) => self.inner.borrow_mut().sink = Some(s), Err(e) => return log!("sound: {e}") }
            if self.inner.borrow().registry.is_none() && let Err(e) = self.watch() { log!("sound: {e}"); }
        } else if changed {
            let mut i = self.inner.borrow_mut();
            if let Some(m) = &i.metadata { i.moved.iter().for_each(|n| m.set_property(*n, "target.object", None, None)); }
            i.moved.clear();
            i.sink = None;
        }
        self.route();
    }

    /// Points the program's streams at the Mac; new ones too, as they appear.
    fn route(&self) {
        let mut i = self.inner.borrow_mut();
        let Some(serial) = i.sink.as_ref().and_then(|(s, _)| i.serials.get(&s.node_id()).cloned()) else { return };
        let new: Vec<u32> = i.players.iter().filter(|(n, (.., pid))| !i.moved.contains(*n) && belongs(*pid.borrow(), &i.pids)).map(|(n, _)| *n).collect();
        let Some(m) = &i.metadata else { return };
        for n in &new { m.set_property(*n, "target.object", Some("Spa:Id"), Some(&serial)); log!("sound: stream {n} goes to the Mac"); }
        i.moved.extend(new);
    }

    fn watch(&self) -> Result<(), pw::Error> {
        let r = self.core.get_registry_rc()?;
        let (me, reg) = (self.clone(), r.clone());
        let gone = self.clone();
        let l = r.add_listener_local().global(move |g| me.appeared(&reg, g)).global_remove(move |n| {
            let out = { let mut i = gone.inner.borrow_mut(); i.moved.remove(&n); i.serials.remove(&n); i.clients.remove(&n); i.players.remove(&n) };
            drop(out);
        }).register();
        self.inner.borrow_mut().registry = Some((r, l));
        Ok(())
    }

    fn appeared(&self, r: &RegistryRc, g: &GlobalObject<&DictRef>) {
        let get = |k: &str| g.props.and_then(|p| p.get(k));
        match g.type_ {
            ObjectType::Metadata if get("metadata.name") == Some("default") => { self.inner.borrow_mut().metadata = r.bind(g).ok(); self.route(); }
            ObjectType::Client => if let Some(p) = get("pipewire.sec.pid").and_then(|p| p.parse().ok()) { self.inner.borrow_mut().clients.insert(g.id, p); },
            ObjectType::Node if get("media.class") == Some("Stream/Output/Audio") => {
                let Ok(node) = r.bind::<Node, _>(g) else { return };
                let pid = Rc::new(RefCell::new(0));
                let (me, p) = (self.clone(), pid.clone());
                let l = node.add_listener_local().info(move |i| {
                    let of = |k: &str| i.props().and_then(|d| d.get(k)).and_then(|v| v.parse::<i32>().ok());
                    let found = of("application.process.id").or_else(|| me.inner.borrow().clients.get(&(of("client.id")? as u32)).copied()).unwrap_or(0);
                    if found != 0 && p.replace(found) != found { me.route(); }
                }).register();
                self.inner.borrow_mut().players.insert(g.id, (node, l, pid));
            }
            ObjectType::Node if get("media.class") == Some("Audio/Sink") => {
                if let Some(s) = get("object.serial") { self.inner.borrow_mut().serials.insert(g.id, s.to_string()); }
                self.route();
            }
            _ => {}
        }
    }

    /// The virtual loudspeaker: samples sent as they come.
    fn sink(&self) -> Result<(StreamRc, StreamListener<Quiet>), pw::Error> {
        let s = StreamRc::new(self.core.clone(), "Mac", properties! {
            *pw::keys::MEDIA_CLASS => "Audio/Sink", *pw::keys::NODE_NAME => format!("{NAME}-{}", std::process::id()), *pw::keys::NODE_DESCRIPTION => "Mac (Tuxlight)",
            *pw::keys::NODE_LATENCY => "480/48000", *pw::keys::NODE_VIRTUAL => "true", "audio.position" => "[ FL FR ]", "priority.session" => "1", "node.pause-on-idle" => "true",
        })?;
        let l = s.add_local_listener::<Quiet>().process(|s, quiet| {
            while let Some(mut b) = s.dequeue_buffer() {
                let Some(d) = b.datas_mut().first_mut() else { continue };
                let (at, n) = (d.chunk().offset() as usize, d.chunk().size() as usize);
                let Some(pcm) = d.data().and_then(|d| d.get(at..at + n)) else { continue };
                let now = now_us();
                if pcm.iter().any(|b| *b != 0) { quiet.since = 0; } else if quiet.since == 0 { quiet.since = now; }
                if n > 0 && (quiet.since == 0 || now - quiet.since < 500_000) { quiet.send(pcm) }
            }
        }).register()?;
        let format = crate::capture::bytes(Object { type_: SpaTypes::ObjectParamFormat.as_raw(), id: ParamType::EnumFormat.as_raw(), properties: vec![
            prop(SPA_FORMAT_mediaType, id(SPA_MEDIA_TYPE_audio)), prop(SPA_FORMAT_mediaSubtype, id(SPA_MEDIA_SUBTYPE_raw)), prop(SPA_FORMAT_AUDIO_format, id(SPA_AUDIO_FORMAT_S16_LE)),
            prop(SPA_FORMAT_AUDIO_rate, Value::Int(RATE as i32)), prop(SPA_FORMAT_AUDIO_channels, Value::Int(2)),
            prop(SPA_FORMAT_AUDIO_position, Value::ValueArray(ValueArray::Id(vec![Id(SPA_AUDIO_CHANNEL_FL), Id(SPA_AUDIO_CHANNEL_FR)]))),
        ] });
        s.connect(Direction::Input, None, StreamFlags::MAP_BUFFERS, &mut [Pod::from_bytes(&format).unwrap()])?;
        Ok((s, l))
    }
}

impl Quiet {
    fn send(&mut self, pcm: &[u8]) {
        let room = direct().unwrap_or(THROUGH_SSH);
        self.rest.extend(pcm.chunks_exact(2).map(|b| i16::from_le_bytes([b[0], b[1]])));
        let whole = 2 * opus::FRAMES;
        while self.rest.len() >= whole {
            if self.opus.is_none() { self.opus = opus::Encoder::stereo(); }
            let Some(p) = self.opus.as_mut().and_then(|e| e.encode(&self.rest[..whole], room)) else { self.rest.clear(); return };
            self.rest.drain(..whole);
            self.number += 1;
            send(b's', 0, &[&self.number.to_le_bytes(), &p]);
        }
    }
}

/// The process or one of its ancestors: browsers play their sound from a child process.
fn belongs(pid: i32, pids: &HashSet<i32>) -> bool {
    if pids.contains(&0) { return true; } // all of them
    let mut p = pid;
    for _ in 0..12 {
        if p <= 1 { return false; }
        if pids.contains(&p) { return true; }
        p = apps::parent_of(p);
    }
    false
}
