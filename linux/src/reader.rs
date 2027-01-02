//! Tells the Mac what menus, dialogs and windows contain, so it can show its own. JSON objects both ways (kind J).
//! Everything goes through the accessibility bus (AT-SPI), many calls at once: a menu is read in a few round trips
//! instead of hundreds. Apps that say nothing simply keep their mirrored picture.

use crate::{SHELL, apps, burger, log, proto::send};
use base64::{Engine, prelude::BASE64_STANDARD};
use futures_util::{StreamExt, future::join_all};
use serde::{Deserialize, de::DeserializeOwned};
use serde_json::{Value as Json, json};
use std::{
    cell::RefCell,
    collections::{HashMap, HashSet, VecDeque},
    rc::Rc,
    sync::OnceLock,
    time::Duration,
};
use tokio::{sync::{Notify, mpsc}, task::spawn_local, time::{Instant, sleep, sleep_until, timeout, timeout_at}};
use zbus::{Connection, MessageStream, zvariant::{DynamicType, OwnedObjectPath, OwnedValue, Type, Value}};

pub enum Order { Mac(String), Windows(String) }
pub type Orders = mpsc::UnboundedSender<Order>;

/// Something accessible: its owner on the bus, its path.
type Ref = (String, OwnedObjectPath);

const ACC: &str = "org.a11y.atspi.Accessible";
const ACTION: &str = "org.a11y.atspi.Action";
const REGISTRY: &str = "org.a11y.atspi.Registry";
const ROOT: &str = "/org/a11y/atspi/accessible/root";
const NULL: &str = "/org/a11y/atspi/null";

/// AT-SPI numbers (atspi-constants.h).
mod role {
    pub const ALERT: u32 = 2; pub const CHECK_BOX: u32 = 7; pub const CHECK_MENU_ITEM: u32 = 8; pub const COMBO: u32 = 11; pub const DIALOG: u32 = 16; pub const FRAME: u32 = 23;
    pub const LABEL: u32 = 29; pub const MENU: u32 = 33; pub const MENU_BAR: u32 = 34; pub const MENU_ITEM: u32 = 35; pub const PASSWORD: u32 = 40; pub const POPUP_MENU: u32 = 41;
    pub const PUSH: u32 = 43; pub const RADIO: u32 = 44; pub const RADIO_MENU_ITEM: u32 = 45; pub const SEPARATOR: u32 = 50; pub const TEXT: u32 = 61; pub const TOGGLE: u32 = 62;
    pub const TOOLTIP: u32 = 64; pub const WINDOW: u32 = 69; pub const APPLICATION: u32 = 75; pub const ENTRY: u32 = 79; pub const HEADING: u32 = 83; pub const STATIC: u32 = 116; pub const PUSH_MENU: u32 = 129;
    pub const ITEMS: [u32; 4] = [MENU_ITEM, CHECK_MENU_ITEM, RADIO_MENU_ITEM, MENU];
    pub const BUTTONS: [u32; 3] = [PUSH, TOGGLE, PUSH_MENU];
    /// Lists, tables, web pages...: more than a simple question.
    pub const CONTENT: [u32; 10] = [COMBO, MENU_BAR, 31, 32, 55, 65, 66, 98, 95, 86];
    pub const DETAILED: [u32; 13] = [ALERT, DIALOG, CHECK_BOX, RADIO, LABEL, STATIC, HEADING, PASSWORD, TEXT, ENTRY, TOOLTIP, MENU_BAR, COMBO];
}
#[derive(Clone, Copy)]
enum Is { Checked = 4, Enabled = 8, Expandable = 9, Sensitive = 24, Showing = 25, Visible = 30, Default = 39, Checkable = 41, HasPopup = 42 }

struct Node { at: Ref, role: u32, state: u64, kids: Vec<usize>, name: String, rect: Option<(i32, i32, i32, i32)>, keys: Option<String>, parent: Option<usize> }
impl Node {
    fn new(at: Ref, parent: Option<usize>) -> Node { Node { at, role: 0, state: 0, kids: vec![], name: String::new(), rect: None, keys: None, parent } }
    fn has(&self, i: Is) -> bool { self.state >> i as u32 & 1 == 1 }
}
/// Every node of a tree; the first one is its root.
struct Tree(Vec<Node>);
impl Tree {
    fn order(&self) -> Vec<usize> {
        let (mut out, mut todo) = (vec![], vec![0]);
        while let Some(n) = todo.pop() { out.push(n); todo.extend(self.0[n].kids.iter().rev()); }
        out
    }
}

#[derive(Deserialize, Clone)]
struct Window { id: u64, #[serde(rename = "appId")] app: String, #[serde(default)] title: String, #[serde(default)] pid: i32, #[serde(default)] popup: bool, #[serde(default)] parent: u64, #[serde(default)] kind: String, #[serde(default)] gtk: Option<burger::Gtk> }

#[derive(Default)]
struct State {
    handles: HashMap<u64, Ref>, // key sent to the Mac -> accessible
    serial: u64,
    recent: VecDeque<(Instant, Ref)>, // latest accessibility events
    pids: HashMap<String, i32>,       // bus name -> process
    seen_popups: HashSet<u64>,
    seen_dialogs: HashSet<u64>,
    owner: HashMap<u64, Ref>, // popup window -> its menu
    expanding: Option<(u64, Instant)>, // the item whose submenu the Mac is waiting for
    alerts: HashMap<Ref, u64>, // questions inside a window that the Mac is showing -> key
    fresh: Vec<Ref>, // children just added in GTK 4 windows
    unheard: HashSet<(i32, String)>, // dialogs (process, title) that never came on the accessibility bus
    only: Option<String>, // the one program this Mac app shows
    gtk: HashMap<u64, (i32, burger::Gtk)>, // windows of GTK programs -> process, where they offer their actions
    burgers: HashMap<i32, Option<Rc<burger::Menus>>>, // process -> its main menu
    wanted: VecDeque<u64>, // windows whose preview is still to be made; the first one is being made
}

struct Reader { a11y: Option<Connection>, session: Connection, st: RefCell<State>, heard: Notify, accel: regex_lite::Regex, secret: regex_lite::Regex, theme: String }
type Me = Rc<Reader>;

/// The one program this Mac app shows, once it has said so: for `Host::known`.
pub static ONLY: OnceLock<String> = OnceLock::new();

fn say(o: Json) { send(b'J', 0, &[o.to_string().as_bytes()]); }
/// Pictures: what the user does goes first.
fn say_later(o: Json) { crate::proto::send_later(b'J', 0, &[o.to_string().as_bytes()]); }

pub fn start() -> Orders {
    let (tx, rx) = mpsc::unbounded_channel();
    let spawned = std::thread::Builder::new().name("reader".into()).spawn(move || {
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
        if let Err(e) = tokio::task::LocalSet::new().block_on(&rt, main(rx)) { log!("menus and dialogs: {e}"); }
    });
    if let Err(e) = spawned { log!("menus and dialogs: {e}"); }
    tx
}

async fn main(mut rx: mpsc::UnboundedReceiver<Order>) -> zbus::Result<()> {
    let session = Connection::session().await?;
    let connect = async {
        let addr: String = session.call_method(Some("org.a11y.Bus"), "/org/a11y/bus", Some("org.a11y.Bus"), "GetAddress", &()).await?.body().deserialize()?;
        zbus::connection::Builder::address(addr.as_str())?.build().await
    };
    let a11y = connect.await.map_err(|e| log!("no accessibility bus: {e}")).ok();
    let theme = tokio::task::spawn_blocking(|| apps::setting("org.gnome.desktop.interface", "icon-theme").unwrap_or_default()).await.unwrap_or_default();
    let me: Me = Rc::new(Reader {
        a11y, session, st: Default::default(), heard: Notify::new(), theme,
        accel: regex_lite::Regex::new(r"[\s\u{a0}]+((?:(?:Ctrl|Control|Maj|Shift|Alt|Super|Meta|Strg|Umschalt)\+)+\S[^+]*|F\d{1,2}|Suppr|Delete|Échap|Esc)$").unwrap(),
        secret: regex_lite::Regex::new(r"(?i)mot de passe|password|passphrase|phrase secr").unwrap(),
    });
    let mut events = match &me.a11y { Some(c) => Some(me.listen(c).await?), None => None };
    say(json!({"ready": true, "a11y": me.a11y.is_some()}));
    loop {
        let event = async { match &mut events { Some(e) => e.next().await, None => std::future::pending().await } };
        tokio::select! {
            o = rx.recv() => match o {
                Some(Order::Windows(text)) => me.windows(&text),
                Some(Order::Mac(text)) => match serde_json::from_str(&text) { Ok(o) => me.command(o), Err(e) => log!("order from the Mac: {e}") },
                None => return Ok(()),
            },
            m = event => match m { Some(Ok(m)) => me.event(&m), Some(Err(_)) => {}, None => events = None },
        }
    }
}

impl Reader {
    async fn listen(&self, c: &Connection) -> zbus::Result<MessageStream> {
        let events = MessageStream::from(c);
        let dbus = zbus::fdo::DBusProxy::new(c).await?;
        for (member, what) in [("StateChanged", "showing"), ("StateChanged", "focused"), ("ChildrenChanged", "add"), ("ChildrenChanged", "remove")] {
            dbus.add_match_rule(zbus::MatchRule::try_from(format!("type='signal',interface='org.a11y.atspi.Event.Object',member='{member}',arg0='{what}'").as_str())?).await?;
        }
        for what in ["showing", "focused"] {
            let r = c.call_method(Some(REGISTRY), "/org/a11y/atspi/registry", Some(REGISTRY), "RegisterEvent", &(format!("object:state-changed:{what}"), Vec::<String>::new(), "")).await;
            if let Err(e) = r { log!("RegisterEvent: {e}"); }
        }
        Ok(events)
    }

    // ------------------------------------------------------------ asking

    async fn ask_for<T: DeserializeOwned + Type>(&self, ms: u64, r: &Ref, iface: &str, method: &str, body: &(impl serde::Serialize + DynamicType)) -> Option<T> {
        let c = self.a11y.as_ref()?;
        let m = timeout(Duration::from_millis(ms), c.call_method(Some(r.0.as_str()), &r.1, Some(iface), method, body)).await.ok()?.ok()?;
        m.body().deserialize().ok()
    }
    async fn ask<T: DeserializeOwned + Type>(&self, r: &Ref, iface: &str, method: &str) -> Option<T> { self.ask_for(700, r, iface, method, &()).await }
    async fn prop(&self, r: &Ref, iface: &str, name: &str) -> Option<OwnedValue> { self.ask_for(700, r, "org.freedesktop.DBus.Properties", "Get", &(iface, name)).await }
    async fn name(&self, r: &Ref) -> String { self.prop(r, ACC, "Name").await.and_then(|v| String::try_from(v).ok()).unwrap_or_default().trim().to_string() }
    async fn role(&self, r: &Ref) -> u32 { self.ask(r, ACC, "GetRole").await.unwrap_or(0) }
    async fn parent(&self, r: &Ref) -> Option<Ref> { reference(&self.prop(r, ACC, "Parent").await?) }

    /// The text of what this object says it is labelled by.
    async fn label(&self, r: &Ref) -> Option<String> {
        const LABELLED_BY: u32 = 2;
        let by = self.ask::<Vec<(u32, Vec<Ref>)>>(r, ACC, "GetRelationSet").await?.into_iter().find(|r| r.0 == LABELLED_BY)?.1.into_iter().next()?;
        Some(self.ask_for::<String>(700, &by, "org.a11y.atspi.Text", "GetText", &(0i32, -1i32)).await?.trim().to_string())
    }

    async fn pid(&self, name: &str) -> i32 {
        if let Some(p) = self.st.borrow().pids.get(name) { return *p; }
        let bus = ("org.freedesktop.DBus".to_string(), OwnedObjectPath::try_from("/org/freedesktop/DBus").unwrap());
        let p = self.ask_for::<u32>(1000, &bus, "org.freedesktop.DBus", "GetConnectionUnixProcessID", &(name,)).await.unwrap_or(0) as i32;
        self.st.borrow_mut().pids.insert(name.to_string(), p);
        p
    }

    fn handle(&self, r: &Ref) -> u64 {
        let mut s = self.st.borrow_mut();
        s.serial += 1;
        let k = s.serial;
        s.handles.insert(k, r.clone());
        if k > 4000 { s.handles.remove(&(k - 4000)); }
        k
    }

    /// The tree below something, level by level, only what is showing; then names, places and keys of what matters.
    async fn read(&self, at: &Ref, depth: usize, limit: usize) -> Tree {
        let mut t = vec![Node::new(at.clone(), None)];
        let mut level = vec![0];
        for _ in 0..=depth {
            let told = join_all(level.iter().map(|n| { let r = &t[*n].at; async move { tokio::join!(self.role(r), self.ask::<Vec<u32>>(r, ACC, "GetState"), self.ask::<Vec<Ref>>(r, ACC, "GetChildren")) } })).await;
            let mut next = vec![];
            for (n, (role, state, kids)) in level.into_iter().zip(told) {
                t[n].role = role;
                t[n].state = state.filter(|s| s.len() > 1).map_or(0, |s| s[0] as u64 | (s[1] as u64) << 32);
                if n != 0 && !t[n].has(Is::Showing) && !t[n].has(Is::Visible) { continue; }
                for k in kids.unwrap_or_default().into_iter().filter(|k| k.1.as_str() != NULL) {
                    t.push(Node::new(k, Some(n)));
                    let i = t.len() - 1;
                    t[n].kids.push(i);
                    next.push(i);
                }
            }
            level = next;
            if level.is_empty() || t.len() >= limit { break; }
        }
        let keep: Vec<usize> = (0..t.len()).filter(|n| { let r = t[*n].role; role::ITEMS.contains(&r) || role::BUTTONS.contains(&r) || role::DETAILED.contains(&r) }).collect();
        // Never "GetActions": Firefox quits on it. It keeps its answers in one place, and that question makes it give three at a time.
        let told = join_all(keep.iter().map(|n| { let r = &t[*n].at; async move { tokio::join!(self.name(r), self.ask_for::<((i32, i32, i32, i32),)>(700, r, "org.a11y.atspi.Component", "GetExtents", &(1u32,)), self.ask_for::<String>(700, r, ACTION, "GetKeyBinding", &(0i32,))) } })).await;
        for (n, (name, rect, keys)) in keep.into_iter().zip(told) { (t[n].name, t[n].rect, t[n].keys) = (name, rect.map(|r| r.0), keys); }
        // GTK 4 leaves the name of a menu entry empty: another object, out of the tree, holds its text.
        let mute: Vec<usize> = (1..t.len()).filter(|n| { let n = &t[*n]; role::ITEMS.contains(&n.role) && n.name.is_empty() && n.at.1.contains("/a11y/") && !n.at.1.starts_with("/org/a11y/") }).collect();
        let told = join_all(mute.iter().map(|n| self.label(&t[*n].at))).await;
        for (n, text) in mute.into_iter().zip(told) { t[n].name = text.unwrap_or_default(); }
        Tree(t)
    }

    // ------------------------------------------------------------ menus

    /// Flat list of items in reading order. text null: the app does not say it, the Mac shows the picture of the menu.
    fn describe(&self, t: &Tree) -> Vec<Json> {
        let mut out: Vec<Json> = vec![];
        let mut todo = vec![0];
        while let Some(i) = todo.pop() {
            let n = &t.0[i];
            let nameless = n.role == role::MENU && n.name.is_empty() && !n.kids.is_empty() && n.keys.is_none();
            if i != 0 && role::ITEMS.contains(&n.role) && !nameless {
                if !(n.has(Is::Visible) && (n.has(Is::Showing) || n.rect.is_none_or(|r| r.2 > 0))) { continue; }
                let (mut text, mut accel) = (n.name.clone(), String::new());
                if let Some(m) = self.accel.captures(&n.name) { accel = m[1].to_string(); text = n.name[..m.get(0).unwrap().start()].trim().to_string(); }
                // GTK: "mnemonic;;accelerator"
                if accel.is_empty() && let Some(k) = n.keys.as_ref().filter(|k| k.matches(';').count() >= 2) { accel = k.rsplit(';').next().unwrap_or("").to_string(); }
                let said = Some(text).filter(|t| !t.is_empty());
                out.push(json!({"key": self.handle(&n.at), "text": said, "accel": accel,
                    "on": n.has(Is::Sensitive) || n.has(Is::Enabled) && n.role != role::MENU_ITEM, "sub": n.has(Is::HasPopup) || n.has(Is::Expandable) || n.role == role::MENU,
                    "check": n.has(Is::Checkable) || [role::CHECK_MENU_ITEM, role::RADIO_MENU_ITEM].contains(&n.role), "checked": n.has(Is::Checked), "rect": n.rect}));
            } else if n.role == role::SEPARATOR {
                if out.last().is_some_and(|l| l.get("sep").is_none()) { out.push(json!({"sep": true})); }
            } else if i != 0 && !n.name.is_empty() && n.has(Is::Showing) && (role::BUTTONS.contains(&n.role) || [role::CHECK_BOX, role::RADIO].contains(&n.role)) { // zoom buttons, theme choice...
                out.push(json!({"key": self.handle(&n.at), "text": n.name, "accel": "", "on": n.has(Is::Sensitive), "sub": false,
                    "check": (n.role != role::PUSH && n.role != role::PUSH_MENU), "checked": n.has(Is::Checked), "rect": n.rect, "extra": true}));
            } else {
                todo.extend(n.kids.iter().rev());
            }
        }
        if out.last().is_some_and(|l| l.get("sep").is_some()) { out.pop(); }
        out
    }

    async fn shows(&self, r: &Ref) -> bool { self.ask::<Vec<u32>>(r, ACC, "GetState").await.is_some_and(|s| s.first().is_some_and(|s| s >> Is::Showing as u32 & 1 == 1)) }
    async fn first(&self, r: &Ref) -> Option<Ref> { self.ask::<Vec<Ref>>(r, ACC, "GetChildren").await?.into_iter().next() }

    /// The menu this object belongs to, or that this window is made of.
    async fn climb(&self, from: Ref) -> Option<Ref> {
        if !self.shows(&from).await { return None; }   // its menu has closed meanwhile: GTK 3 keeps those, and they can still be chosen from
        let mut at = from;
        for up in 0..25 {
            if at.1.as_str() == NULL { return None; }
            let (role, parent) = tokio::join!(self.role(&at), self.parent(&at));
            if [role::MENU, role::POPUP_MENU].contains(&role) {
                // An entry with a submenu is called a menu too. When it has only appeared with the menu it is in, its own is still closed.
                if up == 0 && let Some(p) = &parent && self.role(p).await == role::MENU {
                    let open = match self.first(&at).await { Some(k) => self.shows(&k).await, None => false };
                    if !open { return parent; }
                }
                return Some(at);
            }
            if [role::FRAME, role::APPLICATION].contains(&role) { return None; }
            if role == role::WINDOW && let Some(k) = self.first(&at).await && role::MENU == self.role(&k).await { return Some(k); }
            at = parent?;
        }
        None
    }

    /// A menu window just appeared: find its content, or say there is none.
    async fn popup(self: Me, w: Window) {
        let (t0, mut tried) = (Instant::now(), HashSet::new());
        let end = t0 + Duration::from_millis(450);
        loop {
            let news = self.heard.notified();
            let next = { let s = self.st.borrow(); s.recent.iter().rev().find(|(t, r)| *t + Duration::from_millis(600) > t0 && !tried.contains(r) && s.pids.get(&r.0) == Some(&w.pid) && !s.owner.values().any(|o| o == r)).map(|(_, r)| r.clone()) };
            let Some(r) = next else {
                tokio::select! { _ = news => continue, _ = sleep_until(end) => break }
            };
            tried.insert(r.clone());
            let Ok(found) = timeout_at(end, self.climb(r)).await else { break };
            let Some(menu) = found.filter(|m| !self.st.borrow().owner.iter().any(|(p, o)| *p != w.id && o == m)) else { continue };
            let sub = { let mut s = self.st.borrow_mut(); s.owner.insert(w.id, menu.clone()); s.expanding.take().filter(|e| t0 < e.1 + Duration::from_millis(1500)).map(|e| e.0) };
            return self.read_menu(w.id, &menu, t0, true, sub).await;
        }
        say(json!({"menu": w.id, "items": []}));
    }

    async fn read_menu(&self, popup: u64, menu: &Ref, t0: Instant, mut again: bool, sub: Option<u64>) {
        loop {
            let t = self.read(menu, 22, 900).await;
            let items = self.describe(&t);
            if !items.iter().any(|i| i.get("key").is_some()) && std::mem::take(&mut again) { sleep(Duration::from_millis(40)).await; continue; }
            return say(json!({"menu": popup, "sub": sub, "items": items, "root": t.0[0].rect, "ms": t0.elapsed().as_millis() as u64}));
        }
    }

    // ------------------------------------------------------------ events

    fn event(self: &Me, m: &zbus::Message) {
        let h = m.header();
        let (Some(member), Some(path), Some(sender)) = (h.member(), h.path(), h.sender()) else { return };
        if h.interface().map(|i| i.as_str()) != Some("org.a11y.atspi.Event.Object") { return; }
        let at: Ref = (sender.to_string(), path.to_owned().into());
        match member.as_str() {
            "StateChanged" => {
                // The end differs from one toolkit to the other; only the start matters.
                let Ok((what, on)) = m.body().deserialize_unchecked::<(String, i32)>() else { return };
                if on != 1 {
                    if what == "showing" && let Some(k) = self.st.borrow_mut().alerts.remove(&at) { say(json!({"gone": k})); }
                    return;
                }
                self.heard_of(at, what == "showing");
            }
            // GTK 4 announces added widgets without being asked (GTK 3 only its windows, other toolkits nothing: we never registered for this).
            "ChildrenChanged" => {
                let Ok((what, _, _, child)) = m.body().deserialize_unchecked::<(String, i32, i32, OwnedValue)>() else { return };
                let Some(child) = reference(&child) else { return };
                // A new window of its program is all GTK 3 says of a menu made on the spot: that of any text field.
                if what == "add" && at.1.as_str() == ROOT { self.heard_of(child.clone(), false); }
                let mut s = self.st.borrow_mut();
                if what != "add" {
                    if let Some(k) = s.alerts.remove(&child) { say(json!({"gone": k})); }
                    return;
                }
                if s.fresh.is_empty() { let me = self.clone(); spawn_local(async move { sleep(Duration::from_millis(30)).await; me.look_fresh().await }); }
                if s.fresh.len() >= 60 { s.fresh.remove(0); }
                s.fresh.push(child);
            }
            _ => {}
        }
    }
    /// Something a popup about to be listed may belong to.
    fn heard_of(self: &Me, at: Ref, shows: bool) {
        { let mut s = self.st.borrow_mut(); s.recent.push_back((Instant::now(), at.clone())); if s.recent.len() > 60 { s.recent.pop_front(); } }
        let me = self.clone();
        spawn_local(async move {
            me.pid(&at.0).await;
            me.heard.notify_waiters();
            if shows { me.inner_question(at).await; }
        });
    }
    async fn look_fresh(self: Me) {
        let new = std::mem::take(&mut self.st.borrow_mut().fresh);
        let roles = join_all(new.iter().map(|r| self.role(r))).await;
        for (r, role) in new.into_iter().zip(roles) {
            if [role::ALERT, role::DIALOG].contains(&role) { let me = self.clone(); spawn_local(async move { me.pid(&r.0).await; me.inner_question(r).await }); }
        }
    }

    // ------------------------------------------------------------ dialogs

    /// Texts, fields, buttons, in order. Err: no simple question, and whether there is too much in there for it to become one.
    fn form(&self, t: &Tree) -> Result<Vec<Json>, bool> {
        let order = t.order();
        let pushes: Vec<usize> = order.iter().copied().filter(|n| { let n = &t.0[*n]; n.role == role::PUSH && n.has(Is::Showing) && !n.name.is_empty() }).collect();
        // The close button of the title bar: alone in its corner while other buttons exist.
        let frame = |i: usize| pushes.len() > 1 && ["Fermer", "Close"].contains(&t.0[i].name.as_str()) && !pushes.iter().any(|p| *p != i && t.0[*p].parent == t.0[i].parent);
        let (mut out, mut texts, mut nameless): (Vec<(&str, Json)>, Vec<&str>, bool) = (vec![], vec![], false);
        for i in order {
            let n = &t.0[i];
            if i == 0 || !n.has(Is::Showing) || (n.role == role::PUSH && frame(i)) { continue; }
            let mut above = n.parent;
            while let Some(p) = above {
                if role::BUTTONS.contains(&t.0[p].role) || [role::CHECK_BOX, role::RADIO, role::ENTRY, role::PASSWORD, role::COMBO].contains(&t.0[p].role) { break; }
                above = t.0[p].parent;
            }
            if above.is_some() { continue; }
            match n.role {
                role::LABEL | role::STATIC | role::HEADING => if !n.name.is_empty() && !texts.contains(&n.name.as_str()) { texts.push(&n.name); out.push(("text", json!({"kind": "text", "text": n.name}))); },
                r if role::BUTTONS.contains(&r) => {
                    if n.name.is_empty() { nameless = true; }
                    out.push(("button", json!({"kind": "button", "key": self.handle(&n.at), "text": n.name, "enabled": n.has(Is::Sensitive), "main": n.has(Is::Default)})));
                }
                role::CHECK_BOX | role::RADIO => out.push(("check", json!({"kind": "check", "key": self.handle(&n.at), "text": n.name, "checked": n.has(Is::Checked)}))),
                role::PASSWORD | role::ENTRY | role::TEXT if n.has(Is::Sensitive) => out.push(("entry", json!({"kind": "entry", "key": self.handle(&n.at), "text": n.name, "secret": n.role == role::PASSWORD, "value": ""}))),
                r if role::CONTENT[..9].contains(&r) => return Err(true),
                _ => {}
            }
        }
        // GTK 4 does not say that a field hides its text; the words around it do.
        let hidden = out.iter().any(|(k, e)| *k == "entry" && e["secret"] == true);
        if !hidden && out.iter().any(|(_, e)| e["text"].as_str().is_some_and(|t| self.secret.is_match(t))) && let Some((_, e)) = out.iter_mut().rfind(|(k, _)| *k == "entry") { e["secret"] = true.into(); }
        let count = |w: &str| out.iter().filter(|(k, _)| *k == w).count();
        if count("button") > 4 || out.len() > 14 { return Err(true); }
        if !nameless && count("button") > 0 && count("text") > 0 { Ok(out.into_iter().map(|(_, e)| e).collect()) } else { Err(false) }
    }

    /// GTK 4 shows its questions inside the window: no new window, only this event.
    async fn inner_question(self: Me, at: Ref) {
        if self.st.borrow().alerts.contains_key(&at) { return; }
        let root = (at.0.clone(), OwnedObjectPath::try_from(ROOT).unwrap());
        let (role, kit, parent) = tokio::join!(self.role(&at), self.prop(&root, "org.a11y.atspi.Application", "ToolkitName"), self.parent(&at));
        if ![role::ALERT, role::DIALOG].contains(&role) || kit.and_then(|v| String::try_from(v).ok()).as_deref() != Some("GTK") { return; }
        let Some(parent) = parent.filter(|p| p.1.as_str() != NULL) else { return };
        if [0, role::APPLICATION].contains(&self.role(&parent).await) { return; } // a window of its own, see question()
        sleep(Duration::from_millis(60)).await;
        let t = self.read(&at, 16, 120).await;
        let Some(form) = self.form(&t).ok().filter(|_| t.0[0].has(Is::Showing)) else { return };
        if self.st.borrow().alerts.contains_key(&at) { return; }
        let key = self.handle(&at);
        let pid = self.pid(&at.0).await;
        self.st.borrow_mut().alerts.insert(at, key);
        say(json!({"alert": key, "pid": pid, "title": t.0[0].name, "form": form}));
    }

    /// The accessible windows of a process.
    async fn windows_of(&self, pid: i32) -> Vec<Ref> {
        let root = (REGISTRY.to_string(), OwnedObjectPath::try_from(ROOT).unwrap());
        let all = self.ask::<Vec<Ref>>(&root, ACC, "GetChildren").await.unwrap_or_default();
        let pids = join_all(all.iter().map(|a| self.pid(&a.0))).await;
        join_all(all.iter().zip(pids).filter(|(_, p)| *p == pid).map(|(a, _)| self.ask::<Vec<Ref>>(a, ACC, "GetChildren"))).await.into_iter().flatten().flatten().collect()
    }

    /// A dialog window appeared: a simple question becomes a Mac one. The Mac shows nothing until it knows, so what is certain is
    /// said at once: more than a question does not become one, and what never came on the bus is not waited for a second time.
    async fn question(self: Me, w: Window, alone: bool) {
        let (it, mut said) = ((w.pid, w.title.clone()), false);
        for left in (0..6).rev() {
            let all = self.windows_of(w.pid).await;
            let me = &self;
            let told = join_all(all.iter().map(|r| async move { tokio::join!(me.role(r), me.name(r)) })).await;
            let pick = all.iter().zip(&told).rfind(|(_, (r, _))| [role::ALERT, role::DIALOG].contains(r)).or_else(|| all.iter().zip(&told).rfind(|(_, (_, n))| !w.title.is_empty() && *n == w.title));
            if let Some((r, (_, name))) = pick {
                if left < 5 { self.st.borrow_mut().unheard.remove(&it); }   // it only takes its time
                if said { return; }
                let t = self.read(r, 18, 160).await;
                let form = self.form(&t);
                // Another window may have been read, while ours is still to come.
                let ours = alone && name.trim() == w.title.trim();
                if form.is_ok() || form == Err(true) && ours || left == 0 { return say(json!({"dialog": w.id, "form": form.ok(), "title": t.0[0].name})); }
            } else if !said && self.st.borrow().unheard.contains(&it) {
                said = true;
                say(json!({"dialog": w.id, "form": null}));
            }
            sleep(Duration::from_millis(60)).await;
        }
        self.st.borrow_mut().unheard.insert(it);
        if !said { say(json!({"dialog": w.id, "form": null})); }
    }

    // ------------------------------------------------------------ windows of the extension

    fn windows(self: &Me, text: &str) {
        let Ok(all) = serde_json::from_str::<Vec<Window>>(text) else { return };
        let by: HashMap<u64, &Window> = all.iter().map(|w| (w.id, w)).collect();
        let mut s = self.st.borrow_mut();
        let mut ids = HashSet::new();
        s.gtk = all.iter().filter_map(|w| Some((w.id, (w.pid, w.gtk.clone().filter(|_| w.pid > 0)?)))).collect();
        // Numbers of processes are used again.
        let State { gtk, burgers, .. } = &mut *s;
        burgers.retain(|p, _| gtk.values().any(|g| g.0 == *p));
        for w in &all {
            let mut top = w;
            for _ in 0..20 { match by.get(&top.parent) { Some(p) => top = p, None => break } }
            if s.only.as_ref().is_some_and(|o| *o != top.app) { continue; }
            ids.insert(w.id);
            let me = self.clone();
            if w.popup && s.seen_popups.insert(w.id) && w.kind != "tooltip" && self.a11y.is_some() { spawn_local(me.popup(w.clone())); }
            else if ["modal", "dialog"].contains(&w.kind.as_str()) && self.a11y.is_some() && s.seen_dialogs.insert(w.id) {
                let alone = !all.iter().any(|o| o.id != w.id && o.pid == w.pid && o.title.trim() == w.title.trim());
                spawn_local(me.question(w.clone(), alone));
            }
        }
        s.seen_dialogs.retain(|i| ids.contains(i));
        s.seen_popups.retain(|i| ids.contains(i));
        s.owner.retain(|i, _| ids.contains(i));
    }

    // ------------------------------------------------------------ orders from the Mac

    async fn shell<T: DeserializeOwned + Type>(&self, method: &str, body: &(impl serde::Serialize + DynamicType)) -> Option<T> {
        let r = self.session.call_method(Some(SHELL.0), SHELL.1, Some(SHELL.2), method, body).await;
        r.map_err(|e| log!("{method}: {e}")).ok()?.body().deserialize().ok()
    }
    /// Opens or closes GNOME's overview.
    async fn overview(&self) -> zbus::Result<()> {
        const PROPS: &str = "org.freedesktop.DBus.Properties";
        let (name, path) = ("org.gnome.Shell", "/org/gnome/Shell");
        let on: OwnedValue = self.session.call_method(Some(name), path, Some(PROPS), "Get", &(name, "OverviewActive")).await?.body().deserialize()?;
        self.session.call_method(Some(name), path, Some(PROPS), "Set", &(name, "OverviewActive", Value::from(!bool::try_from(on)?))).await.map(drop)
    }
    async fn act(&self, key: u64) -> bool {
        let Some(r) = self.st.borrow().handles.get(&key).cloned() else { return false };
        self.ask_for::<bool>(3000, &r, ACTION, "DoAction", &(0i32,)).await.unwrap_or(false)
    }

    // ------------------------------------------------------------ main menus

    /// The main menu of the program of this window as it is now; before that, what was chosen in it.
    async fn burger(&self, id: u64, chosen: Option<(&str, Option<&str>)>) {
        // GNOME may learn where a new window offers its actions a little after showing it.
        let mut at = None;
        for _ in 0..if chosen.is_some() { 1 } else { 40 } {
            at = self.st.borrow().gtk.get(&id).cloned();
            if at.is_some() { break; }
            sleep(Duration::from_millis(100)).await;
        }
        let Some((pid, gtk)) = at else { return };
        let old = self.st.borrow().burgers.get(&pid).cloned();
        let menus = match old {
            Some(m) => m,
            None => {
                let m = tokio::task::spawn_blocking(move || burger::find(pid)).await.ok().flatten().map(Rc::new);
                self.st.borrow_mut().burgers.insert(pid, m.clone());
                m
            }
        };
        let Some(menus) = menus else { return };
        // A program that starts on a busy PC takes its time. No answer at all: the Mac keeps what it has.
        let mut offered = None;
        for _ in 0..if chosen.is_some() { 1 } else { 8 } {
            if let (Some(a), Some(w)) = tokio::join!(self.offers(&gtk[0], &gtk[1]), self.offers(&gtk[0], &gtk[2])) { offered = Some((a, w)); break; }
            if !self.st.borrow().gtk.contains_key(&id) { break; }
            sleep(Duration::from_millis(300)).await;
        }
        let Some((app, window)) = offered else { return if chosen.is_some() { say(json!({"failed": 0})) } };
        let Some((action, target)) = chosen else { return say(json!({"burger": id, "bar": burger::tell(&menus, &app, &window)})) };
        let Some((name, with)) = burger::choice(action, target, &app, &window) else { return say(json!({"failed": 0})) };
        let path = &gtk[if action.starts_with("app.") { 1 } else { 2 }];
        let body = (name, with, HashMap::<String, Value>::new());
        let call = self.session.call_method(Some(gtk[0].as_str()), path.as_str(), Some("org.gtk.Actions"), "Activate", &body);
        // A program may answer only once the dialog it opens is closed: no answer is no failure.
        if let Ok(Err(e)) = timeout(Duration::from_secs(3), call).await { log!("{action}: {e}"); say(json!({"failed": 0})); }
    }
    async fn offers(&self, bus: &str, path: &str) -> Option<burger::Actions> {
        if path.is_empty() { return Some(Default::default()); }
        let m = timeout(Duration::from_secs(3), self.session.call_method(Some(bus), path, Some("org.gtk.Actions"), "DescribeAll", &())).await;
        m.ok()?.ok()?.body().deserialize().ok()
    }

    fn command(self: &Me, o: Json) {
        let me = self.clone();
        if let Some(a) = o["only"].as_str() { let _ = ONLY.set(a.into()); me.st.borrow_mut().only = Some(a.into()); return; }
        spawn_local(async move { me.run(o).await });
    }
    async fn run(self: Me, o: Json) {
        let (text, number, yes) = (|k: &str| o[k].as_str().unwrap_or("").to_string(), |k: &str| o[k].as_u64().unwrap_or(0), |k: &str| o[k].as_bool().unwrap_or(false));
        let list = |k: &str| o[k].as_array().cloned().unwrap_or_default();
        let has = |k: &str| o.get(k).is_some();
        if has("choose") {
            let k = number("choose");
            if !self.act(k).await { say(json!({"failed": k})); }
        } else if has("expand") {
            let (k, menu) = (number("expand"), number("menu"));
            self.st.borrow_mut().expanding = Some((k, Instant::now()));
            self.act(k).await;
            sleep(Duration::from_millis(260)).await; // GTK 4 slides its submenus into the same window
            // An entry that is a menu itself (GTK 3, Firefox) opens a window of its own, in Firefox often later than this: popup() answers then.
            let entry = self.st.borrow().handles.get(&k).cloned();
            if let Some(r) = entry && self.role(&r).await == role::MENU { return; }
            let same = { let mut s = self.st.borrow_mut(); let m = s.owner.get(&menu).cloned().filter(|_| s.expanding.is_some_and(|e| e.0 == k)); if m.is_some() { s.expanding = None; } m };
            if let Some(m) = same { self.read_menu(menu, &m, Instant::now(), false, Some(k)).await; }
        } else if has("burger") {
            self.burger(number("burger"), o["do"].as_str().map(|a| (a, o["target"].as_str()))).await;
        } else if has("answer") {
            for v in list("values") {
                let r = v[0].as_u64().and_then(|k| self.st.borrow().handles.get(&k).cloned());
                if let Some(r) = r { let _ = self.ask_for::<bool>(700, &r, "org.a11y.atspi.EditableText", "SetTextContents", &(v[1].as_str().unwrap_or(""),)).await; }
            }
            for k in list("toggle").iter().filter_map(Json::as_u64) { self.act(k).await; }
            sleep(Duration::from_millis(30)).await;
            self.act(number("answer")).await;
        } else if has("icon") {
            let (app, theme) = (text("icon"), self.theme.clone());
            std::thread::spawn(move || { let (name, png) = apps::icon(&app, 512, &theme); say_later(json!({"icon": app, "name": name, "png": png.map(|p| BASE64_STANDARD.encode(p))})); });
        } else if has("icons") { // small ones, for the launcher
            let (all, theme) = (list("icons"), self.theme.clone());
            std::thread::spawn(move || for a in all.iter().filter_map(Json::as_str) { if let (_, Some(png)) = apps::icon(a, 128, &theme) { say_later(json!({"small": a, "png": BASE64_STANDARD.encode(png)})); } });
        } else if has("preview") {
            let width = o["width"].as_u64().unwrap_or(480) as u32;
            // One round at a time, however slow GNOME is: what is asked meanwhile waits its turn, once.
            let busy = { let w = &mut self.st.borrow_mut().wanted; let n = w.len(); for id in list("preview").iter().filter_map(Json::as_u64) { if !w.contains(&id) { w.push_back(id); } } n > 0 };
            if busy { return; }
            loop {
                let Some(id) = self.st.borrow().wanted.front().copied() else { break };
                let png = timeout(Duration::from_secs(20), self.shell::<Vec<u8>>("Preview", &(id,))).await;
                self.st.borrow_mut().wanted.pop_front();
                let Ok(Some(png)) = png else { continue };
                std::thread::spawn(move || if let Some(png) = apps::smaller(&png, width) { say_later(json!({"preview": id, "png": BASE64_STANDARD.encode(png)})) });
            }
        } else if has("apps") {
            if let Some(a) = self.shell::<String>("Apps", &()).await.and_then(|a| serde_json::from_str::<Vec<Json>>(&a).ok()) { say(json!({"apps": a})); }
        } else if has("launch") { self.shell::<()>("Launch", &(text("launch"),)).await;
        } else if has("shell") {
            let values: Vec<String> = list("values").iter().map(|v| v.as_str().unwrap_or("").to_string()).collect();
            self.shell::<()>("Answer", &(number("shell"), values, o["button"].as_i64().unwrap_or(0) as i32)).await;
        } else if has("notifications") { crate::notify::start();
        } else if has("overview") { self.overview().await.map_err(|e| log!("overview: {e}")).ok();
        } else if let Some(paths) = o["files"].as_array() {
            let at: Vec<_> = paths.iter().filter_map(|p| p.as_str()).map(crate::files::real).collect();
            self.shell::<()>("SetClipboard", &("text/uri-list", crate::files::list(at.iter().map(|p| p.as_path())))).await;
        } else if has("openers") {
            let (asked, on): (Vec<String>, bool) = (list("openers").iter().filter_map(|v| v.as_str().map(str::to_string)).collect(), yes("offers"));
            std::thread::spawn(move || crate::open::offer(&asked, on));
        } else if has("opened") { crate::open::answer(number("opened"), o);
        } else if has("openThere") {
            let paths: Vec<String> = list("openThere").iter().filter_map(|v| v.as_str().map(str::to_string)).collect();
            std::thread::spawn(move || crate::open::there(&paths));
        } else if has("find") {
            let (t, k) = (text("find"), number("key"));
            std::thread::spawn(move || say_later(json!({"found": k, "files": crate::find::find(&t)})));
        } else if has("clipboard") { self.shell::<()>("SetClipboard", &(text("mime"), text("clipboard"))).await;
        } else if has("type") {
            crate::clipboard::typing_starts();
            if self.shell::<String>("Type", &(text("type"), yes("paste"))).await.is_some_and(|h| h.is_empty()) { say(json!({"failed": 0})); }
        } else if has("minimize") { self.shell::<()>("Minimize", &(number("minimize"), yes("on"))).await;
        } else if has("maximize") { self.shell::<()>("Maximize", &(number("maximize"), yes("on"))).await;
        }
    }
}

/// "(so)" inside a variant.
fn reference(v: &OwnedValue) -> Option<Ref> {
    let Value::Structure(s) = &**v else { return None };
    match s.fields() {
        [Value::Str(name), Value::ObjectPath(path)] => Some((name.to_string(), path.to_owned().into())),
        _ => None,
    }
}
