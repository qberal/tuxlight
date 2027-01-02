//! What a GNOME program can do, for the menu bar of the Mac: the menu behind its "burger" button, its view menus, its window of shortcuts.
//! GTK keeps them as XML in the resources of the program: nothing is opened or clicked. What they do is asked on the session bus
//! (org.gtk.Actions) or, for the actions of its widgets, which nobody else can reach, by pressing their shortcut. hig.rs knows what goes where.

use crate::hig::{self, Menu};
use serde_json::{Value as Json, json};
use std::{collections::{BTreeMap, HashMap, HashSet}, fs, path::{Path, PathBuf}, process::{Command, Stdio}};
use zbus::zvariant::{OwnedValue, Signature, Value};

/// What GNOME knows of a GTK window: its name on the session bus, the paths of its program and of itself.
pub type Gtk = [String; 3];
/// Name of an action -> can it be used, what it takes, its state.
pub type Actions = HashMap<String, (bool, Signature, Vec<OwnedValue>)>;

/// One line as the program wrote it, in the language it is shown in.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Line { text: String, english: String, action: String, target: Option<String>, hides: bool, kids: Option<Vec<Line>>, kind: Kind }
#[derive(Debug, Clone, Copy, Default, PartialEq)]
enum Kind { #[default] Item, Head, Separator }
/// A group of the window of shortcuts.
#[derive(Debug, Clone, Default, PartialEq)]
struct Group { text: String, english: String, keys: Vec<Key> }
#[derive(Debug, Clone, Default, PartialEq)]
struct Key { text: String, english: String, action: String, target: Option<String>, press: Option<String> }

/// The main menu, then the others of the same window (how to show things, mostly), then the shortcuts.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Menus { main: Vec<Line>, more: Vec<Line>, keys: Vec<Group> }

// ---------------------------------------------------------------- in the program

/// Slow, once for a program: everything is read from its files.
pub fn find(pid: i32) -> Option<Menus> {
    let words = Words::of(pid);
    for file in files(pid) {
        let mut all: Vec<String> = gresource(&["list", file.to_str()?])?.lines().filter(|l| l.ends_with(".ui")).map(str::to_string).collect();
        // The window first: most programs have dozens of these.
        all.sort_by_key(|l| { let n = l.rsplit('/').next().unwrap_or(""); !["window", "menu", "header", "toolbar", "shell"].iter().any(|w| n.contains(w)) });
        let mut best: Option<(u32, Menus)> = None;
        for path in all.iter().take(200) {
            let Some((sure, menus)) = gresource(&["extract", file.to_str()?, path]).and_then(|x| read(&x, &words)) else { continue };
            if best.as_ref().is_none_or(|b| sure > b.0) { best = Some((sure, menus)); }
            if sure >= 3 { break; }
        }
        // Of old, and since GNOME 49: help-overlay.ui, shortcuts-dialog.ui
        let keys = all.iter().filter(|l| ["help-overlay", "shortcut"].iter().any(|w| l.contains(w))).find_map(|l| gresource(&["extract", file.to_str()?, l]).map(|x| shortcuts(&x, &words)).filter(|k| !k.is_empty()));
        if best.is_some() || keys.is_some() { return Some(Menus { keys: keys.unwrap_or_default(), ..best.map(|b| b.1).unwrap_or_default() }); }
    }
    None
}

/// The program itself, and the resources it has open: those of a script are in a file next to it. Seen from inside its sandbox, if it has one.
fn files(pid: i32) -> Vec<PathBuf> {
    let root = PathBuf::from(format!("/proc/{pid}/root"));
    let inside = |p: &Path| p.strip_prefix("/").map(|p| root.join(p)).ok().filter(|p| p.exists());
    let mut out: Vec<PathBuf> = fs::read_link(format!("/proc/{pid}/exe")).ok().and_then(|p| inside(&p)).into_iter().collect();
    for l in fs::read_to_string(format!("/proc/{pid}/maps")).unwrap_or_default().lines() {
        let Some(p) = l.find('/').map(|i| &l[i..]).filter(|p| p.ends_with(".gresource") && !p.contains("/themes/")) else { continue };
        if let Some(p) = inside(Path::new(p)) && !out.contains(&p) { out.push(p); }
    }
    out
}
fn gresource(args: &[&str]) -> Option<String> {
    let o = Command::new("gresource").args(args).stdin(Stdio::null()).stderr(Stdio::null()).output().ok()?;
    Some(String::from_utf8_lossy(&o.stdout).into_owned())
}

/// The main menu of this description of a window, and how sure it is to be one.
fn read(xml: &str, words: &Words) -> Option<(u32, Menus)> {
    if !xml.contains("<menu") { return None; }
    let doc = roxmltree::Document::parse_with_options(xml, roxmltree::ParsingOptions { allow_dtd: true, ..Default::default() }).ok()?;
    let property = |o: roxmltree::Node, name: &str| o.children().find(|p| p.has_tag_name("property") && p.attribute("name").is_some_and(|n| n.replace('_', "-") == name)).and_then(|p| p.text().map(|t| t.trim().to_string()));
    let menus: Vec<_> = doc.root_element().children().filter(|n| n.has_tag_name("menu")).filter_map(|n| Some((n.attribute("id")?, n))).collect();
    let named = regex_lite::Regex::new(r"(?i)^(primary|main|app|application|burger|hamburger|action|gear)[-_]?menu([-_]?model)?$").unwrap();
    // The button that opens each: it holds the name of the menu, or something that does.
    let button = |id: &str| doc.descendants().find(|p| p.has_tag_name("property") && p.attribute("name").is_some_and(|n| n.replace('_', "-") == "menu-model") && p.text().map(str::trim) == Some(id));
    let sure = |id: &str| {
        let on = button(id).is_some_and(|b| b.ancestors().filter(|o| o.has_tag_name("object")).take(3).any(|o|
            property(o, "icon-name").is_some_and(|i| i.starts_with("open-menu")) || property(o, "primary").is_some_and(|p| ["true", "yes", "1"].contains(&p.to_lowercase().as_str()))));
        if on { 3 } else if named.is_match(id) { 1 } else { 0 }
    };
    let (best, main) = menus.iter().map(|(id, n)| (sure(id), n)).max_by_key(|m| m.0).filter(|m| m.0 > 0)?;
    let domain = doc.root_element().attribute("domain");
    let mut out = Menus { main: lines(*main, words, domain), ..Default::default() };
    // Not those of a right click: they are about what was under the pointer.
    let opened = |id: &str| button(id).is_some_and(|b| b.ancestors().filter(|o| o.has_tag_name("object")).take(3).any(|o| o.attribute("class").is_some_and(|c| c.ends_with("MenuButton"))));
    for (id, n) in menus.iter().filter(|m| m.1 != *main) {
        if opened(id) { join(&mut out.more, lines(*n, words, domain)); }
    }
    Some((best, out))
}

/// The window of shortcuts: groups of titles, each with its keys or the name of what it does.
fn shortcuts(xml: &str, words: &Words) -> Vec<Group> {
    let Ok(doc) = roxmltree::Document::parse_with_options(xml, roxmltree::ParsingOptions { allow_dtd: true, ..Default::default() }) else { return vec![] };
    let domain = doc.root_element().attribute("domain");
    let class = |n: &roxmltree::Node, all: [&str; 2]| n.attribute("class").is_some_and(|c| all.contains(&c));
    let read = |o: roxmltree::Node, name: &str| {
        let p = o.children().find(|p| p.has_tag_name("property") && p.attribute("name").is_some_and(|n| n.replace('_', "-") == name))?;
        let t = p.text()?.trim().to_string();
        Some((if p.attribute("translatable").is_some() { words.say(domain, p.attribute("context"), &t) } else { t.clone() }, t))
    };
    doc.descendants().filter(|n| class(n, ["GtkShortcutsGroup", "AdwShortcutsSection"])).map(|g| {
        let (text, english) = read(g, "title").unwrap_or_default();
        let keys = g.descendants().filter(|n| class(n, ["GtkShortcutsShortcut", "AdwShortcutsItem"])).filter_map(|k| {
            let (text, english) = read(k, "title")?;
            // Gestures, what is for languages written from the right, second shortcuts of the same thing.
            if read(k, "shortcut-type").is_some_and(|t| t.1 != "accelerator") || read(k, "direction").is_some_and(|d| d.1 == "rtl") || english.contains("(alt") { return None; }
            let action = read(k, "action-name").unwrap_or_default().1;
            let (action, target) = match action.split_once("::") { Some((a, t)) => (a.to_string(), Some(t.to_string())), None => (action, None) };
            let press = hig::press(&read(k, "accelerator").unwrap_or_default().1, &action);
            Some(Key { text, english, action, target, press })
        }).collect();
        Group { text, english, keys }
    }).collect()
}

fn join(to: &mut Vec<Line>, more: Vec<Line>) {
    if !to.is_empty() && !more.is_empty() { to.push(Line { kind: Kind::Separator, ..Default::default() }); }
    to.extend(more);
}

fn lines(menu: roxmltree::Node, words: &Words, domain: Option<&str>) -> Vec<Line> {
    let attribute = |n: roxmltree::Node, name: &str| n.children().find(|a| a.has_tag_name("attribute") && a.attribute("name") == Some(name)).map(|a| {
        let t = a.text().unwrap_or("").trim();
        if a.attribute("translatable").is_some_and(|t| ["yes", "true", "1"].contains(&t)) { words.say(domain, a.attribute("context"), t) } else { t.to_string() }
    });
    // "_File": the letter for Alt, unknown on a Mac.
    let plain = |t: String| t.replace("__", "\0").replace('_', "").replace('\0', "_");
    let english = |n: roxmltree::Node| n.children().find(|a| a.has_tag_name("attribute") && a.attribute("name") == Some("label")).and_then(|a| a.text()).map(|t| plain(t.trim().to_string())).unwrap_or_default();
    let mut out: Vec<Line> = vec![];
    for n in menu.children().filter(|n| n.is_element()) {
        let (text, english) = (attribute(n, "label").map(plain).unwrap_or_default(), english(n));
        match n.tag_name().name() {
            "section" => {
                let mut all = lines(n, words, domain);
                if !text.is_empty() && !all.is_empty() { all.insert(0, Line { text, english, kind: Kind::Head, ..Default::default() }); }
                join(&mut out, all);
            }
            "submenu" => out.push(Line { text, english, kids: Some(lines(n, words, domain)), ..Default::default() }),
            "item" => {
                let link = n.children().find(|l| l.has_tag_name("link") && l.attribute("name") == Some("submenu"));
                let action = attribute(n, "action").unwrap_or_default();
                // A title, written as an entry that does nothing.
                let kind = if link.is_none() && !action.contains('.') { Kind::Head } else { Kind::Item };
                // "automatic", or in the writing of GLib: 'automatic'
                let target = attribute(n, "target").map(|t| t.strip_prefix('\'').and_then(|t| t.strip_suffix('\'')).map(str::to_string).unwrap_or(t));
                if text.is_empty() { continue; }   // a place for a widget: zoom, colours
                out.push(Line { text, english, action, target, hides: attribute(n, "hidden-when").is_some_and(|h| h != "macos-menubar"), kids: link.map(|l| lines(l, words, domain)), kind });
            }
            _ => {}
        }
    }
    out
}

// ---------------------------------------------------------------- now

/// A command and where it goes. `group`: a line between two of them that differ.
struct Entry { menu: Menu, group: usize, title: (String, String), json: Json }

/// For the Mac: its menus with what the program offers at this moment, and its state.
pub fn tell(m: &Menus, app: &Actions, window: &Actions) -> Json {
    // Only the window of shortcuts says the keys; what the menus have is the same, by one of its names.
    let keys = m.keys.iter().flat_map(|g| &g.keys).filter_map(|k| Some((k, k.press.clone()?)));
    let keys = keys.flat_map(|(k, p)| names(hig::standard(&k.english, &k.action).map(|s| s.name), &k.english, &k.action, &k.target).into_iter().map(move |n| (n, p.clone()))).collect();
    let mut bar = Bar { app, window, keys, seen: HashSet::new(), all: vec![], group: 0 };
    for (lines, view) in [(&m.main, false), (&m.more, true)] { bar.lines(lines, view); }
    // Their groups are for reading, and often of one line: below what the menus have, without more lines between them.
    bar.group += 1;
    for g in &m.keys { bar.keys(g); }
    bar.done(!m.keys.is_empty())
}
/// How to know a command again.
fn names(standard: Option<&str>, english: &str, action: &str, target: &Option<String>) -> Vec<String> {
    let mut names = vec![standard.map_or_else(|| format!("says {}", hig::plain(english)), |s| format!("is {s}"))];
    if !action.is_empty() { names.push(format!("does {action} {}", target.as_deref().unwrap_or(""))); }
    names
}
struct Bar<'a> { app: &'a Actions, window: &'a Actions, keys: HashMap<String, String>, seen: HashSet<String>, all: Vec<Entry>, group: usize }
impl Bar<'_> {
    /// What the Mac needs to do it, and whether it ticks something. None: there is no way, or it was there already.
    fn entry(&mut self, text: &str, english: &str, action: &str, target: &Option<String>, hides: bool) -> Option<(Json, Option<&'static hig::Standard>, bool)> {
        let standard = hig::standard(english, action);
        let mut names = names(standard.map(|s| s.name), english, action, target);
        let press = names.iter().find_map(|n| self.keys.get(n).cloned()).or_else(|| hig::press("", action));
        let mut o = json!({"text": text});
        if let Some(s) = standard { o["std"] = json!(s.name); }
        if let Some(p) = &press { o["press"] = json!(p); names.push(format!("press {p}")); }
        let mut check = false;
        if let Some((on, _, state)) = known(action, self.app, self.window) {
            if hides && !on { return None; }
            let state = state.first().map(|v| &**v);
            let checked = match (state, target) { (Some(s), Some(t)) => { check = true; written(s) == *t } (Some(Value::Bool(b)), None) => { check = true; *b } _ => false };
            for (k, v) in [("action", json!(action)), ("target", json!(target)), ("on", json!(on)), ("check", json!(check)), ("checked", json!(checked))] { o[k] = v; }
        } else if press.is_none() { o["press"] = json!(standard.map(|s| s.press).filter(|p| !p.is_empty())?); }
        if names.iter().any(|n| self.seen.contains(n)) { return None; }
        self.seen.extend(names);
        Some((o, standard, check))
    }
    fn lines(&mut self, all: &[Line], view: bool) {
        self.group += 1;
        let mut i = 0;
        while i < all.len() {
            let l = &all[i];
            i += 1;
            // A title and what is below it: a submenu.
            let kids = match (&l.kind, &l.kids) {
                (Kind::Separator, _) => { self.group += 1; continue; }
                (Kind::Head, _) => { let n = all[i..].iter().take_while(|l| l.kind == Kind::Item).count(); i += n; &all[i - n..i] }
                (_, Some(k)) => &k[..],
                _ => {
                    let Some((o, standard, check)) = self.entry(&l.text, &l.english, &l.action, &l.target, l.hides) else { continue };
                    let menu = standard.map_or_else(|| match hig::place(&l.english, "", check || view) { Menu::Own if view => Menu::View, m => m }, |s| s.menu);
                    self.all.push(Entry { menu, group: self.group, title: Default::default(), json: o });
                    continue;
                }
            };
            let (mut inside, mut checks) = (vec![], false);
            for k in kids {
                if let Some((o, _, check)) = self.entry(&k.text, &k.english, &k.action, &k.target, k.hides) { checks |= check; inside.push(o); }
            }
            if inside.is_empty() { continue; }
            let menu = hig::place(&l.english, "", checks || view);
            self.all.push(Entry { menu, group: self.group, title: Default::default(), json: json!({"text": l.text, "items": inside}) });
        }
    }
    fn keys(&mut self, g: &Group) {
        for k in &g.keys {
            let Some((o, standard, check)) = self.entry(&k.text, &k.english, &k.action, &k.target, false) else { continue };
            let menu = standard.map_or_else(|| hig::place(&k.english, &g.english, check), |s| s.menu);
            self.all.push(Entry { menu, group: self.group, title: (g.text.clone(), g.english.to_lowercase()), json: o });
        }
    }
    fn done(mut self, whole: bool) -> Json {
        // A menu of its own has the name of its group; what is alone or in a group that says nothing goes in one without a name.
        let sizes = self.all.iter().filter(|e| e.menu == Menu::Own).fold(HashMap::<String, usize>::new(), |mut n, e| { *n.entry(e.title.1.clone()).or_default() += 1; n });
        for e in self.all.iter_mut().filter(|e| e.menu == Menu::Own) {
            if sizes[&e.title.1] < 2 || ["", "general", "other", "others", "application", "window", "windows"].contains(&e.title.1.as_str()) { e.title = Default::default(); }
        }
        let mut own: Vec<(String, Vec<Json>)> = vec![];
        let (mut menus, mut last) = (BTreeMap::<&str, Vec<Json>>::new(), HashMap::<String, usize>::new());
        for e in self.all {
            let name = match e.menu { Menu::App => "app", Menu::File => "file", Menu::Edit => "edit", Menu::View => "view", Menu::Go => "go", Menu::Window => "window", Menu::Help => "help", Menu::Own => "", Menu::Nowhere => continue };
            let to = if name.is_empty() {
                let i = own.iter().position(|o| o.0 == e.title.0).unwrap_or_else(|| { own.push((e.title.0.clone(), vec![])); own.len() - 1 });
                &mut own[i].1
            } else { menus.entry(name).or_default() };
            if last.insert(format!("{name}/{}", if name.is_empty() { &e.title.0 } else { "" }), e.group).is_some_and(|g| g != e.group) && !to.is_empty() { to.push(json!({"sep": true})); }
            to.push(e.json);
        }
        let mut o = json!({"whole": whole, "own": own.into_iter().map(|(text, items)| json!({"text": text, "items": items})).collect::<Vec<_>>()});
        for (k, v) in menus { o[k] = json!(v); }
        o
    }
}
fn known<'a>(action: &str, app: &'a Actions, window: &'a Actions) -> Option<&'a (bool, Signature, Vec<OwnedValue>)> {
    match action.split_once('.')? { ("app", a) => app.get(a), ("win", a) => window.get(a), _ => None }
}
fn written(v: &Value) -> String { if let Value::Str(s) = v { s.to_string() } else { v.to_string().rsplit(' ').next().unwrap_or("").to_string() } }

/// The name to use for an action the Mac asks for, and what goes with it. None: no longer there.
pub fn choice(action: &str, target: Option<&str>, app: &Actions, window: &Actions) -> Option<(String, Vec<Value<'static>>)> {
    let (on, takes, _) = known(action, app, window)?;
    let with = match (takes.to_string().as_str(), target) {
        ("", _) => vec![],
        ("s", Some(t)) => vec![Value::from(t.to_string())],
        ("b", Some(t)) => vec![Value::from(t == "true")],
        ("i", Some(t)) => vec![Value::from(t.parse::<i32>().ok()?)],
        ("u", Some(t)) => vec![Value::from(t.parse::<u32>().ok()?)],
        ("d", Some(t)) => vec![Value::from(t.parse::<f64>().ok()?)],
        _ => return None,
    };
    on.then(|| (action.split_once('.').unwrap().1.to_string(), with))
}

// ---------------------------------------------------------------- its language

/// The translations of a program, as gettext keeps them (.mo). Not through the C library: its language is that of a whole process.
struct Words { all: Vec<(String, Vec<u8>)> }
impl Words {
    fn of(pid: i32) -> Words {
        let around = fs::read(format!("/proc/{pid}/environ")).unwrap_or_default();
        let set = |k: &str| around.split(|b| *b == 0).filter_map(|l| std::str::from_utf8(l).ok()?.strip_prefix(k)?.strip_prefix('=')).find(|v| !v.is_empty()).map(|v| v.split(['.', '@', ':']).next().unwrap_or("").to_string());
        let lang = ["LANGUAGE", "LC_ALL", "LC_MESSAGES", "LANG"].iter().find_map(|k| set(k)).unwrap_or_else(|| crate::apps::language().to_string());
        let exe = fs::read_link(format!("/proc/{pid}/exe")).ok().and_then(|p| Some(p.file_name()?.to_string_lossy().into_owned())).unwrap_or_default();
        // Of a script, the name of its resources: org.gnome.Characters.data.gresource
        let mut names = vec![exe];
        names.extend(files(pid).iter().skip(1).filter_map(|p| Some(p.file_name()?.to_string_lossy().split(".data").next()?.trim_end_matches(".gresource").to_string())));
        Words { all: Words::files(pid, &lang).into_iter().filter(|(d, _)| names.iter().any(|n| !n.is_empty() && d.starts_with(n.as_str()))).filter_map(|(d, p)| Some((d, fs::read(p).ok()?))).collect() }
    }
    fn files(pid: i32, lang: &str) -> Vec<(String, PathBuf)> {
        let mut out = vec![];
        if lang.is_empty() || lang == "C" || lang.contains('/') { return out; }
        for l in [lang, lang.split('_').next().unwrap_or("")] {
            for base in ["usr/share/locale-langpack", "usr/share/locale", "app/share/locale", "usr/local/share/locale"] {
                let Ok(d) = fs::read_dir(format!("/proc/{pid}/root/{base}/{l}/LC_MESSAGES")) else { continue };
                out.extend(d.flatten().filter_map(|f| Some((f.file_name().to_string_lossy().strip_suffix(".mo")?.to_string(), f.path()))));
            }
        }
        out
    }
    fn say(&self, domain: Option<&str>, context: Option<&str>, text: &str) -> String {
        let key = context.map_or(text.to_string(), |c| format!("{c}\u{4}{text}"));
        let first = self.all.iter().filter(|a| Some(a.0.as_str()) == domain);
        first.chain(self.all.iter()).find_map(|(_, mo)| translation(mo, &key)).unwrap_or_else(|| text.to_string())
    }
}
fn translation(mo: &[u8], key: &str) -> Option<String> {
    let big = mo.get(..4)? == [0x95, 0x04, 0x12, 0xde];
    let n = |at: usize| mo.get(at..at + 4).map(|b| { let b = b.try_into().unwrap(); (if big { u32::from_be_bytes(b) } else { u32::from_le_bytes(b) }) as usize });
    let text = |at: usize| mo.get(n(at + 4)?..n(at + 4)?.checked_add(n(at)?)?);
    let (count, from, to) = (n(8)?, n(12)?, n(16)?);
    (0..count).find(|i| text(from + i * 8) == Some(key.as_bytes())).and_then(|i| text(to + i * 8)).filter(|t| !t.is_empty()).map(|t| String::from_utf8_lossy(t).into_owned())
}

#[cfg(test)]
mod tests {
    use super::*;
    const UI: &str = r#"<?xml version="1.0"?><interface domain="calc"><menu id="modes"><section><item><attribute name="label" translatable="yes">_Basic</attribute><attribute name="action">win.mode</attribute><attribute name="target">basic</attribute></item></section></menu>
      <menu id="primary_menu"><section><item><attribute name="label">Format</attribute><attribute name="action">false</attribute></item><item><attribute name="label">_Fixed</attribute><attribute name="action">win.format</attribute><attribute name="target" type="s">'fixed'</attribute></item></section>
      <section><attribute name="label">Gone</attribute><item><attribute name="label">Mine</attribute><attribute name="action">page.mine</attribute></item></section><section><item><attribute name="label">_Print</attribute><attribute name="action">page.print</attribute></item></section>
      <section><item><attribute name="label">_Save__As</attribute><attribute name="action">app.save</attribute></item><item><attribute name="custom">zoom</attribute></item><submenu><attribute name="label">More</attribute><item><attribute name="label">Grid</attribute><attribute name="action">win.grid</attribute></item></submenu></section></menu>
      <object class="GtkMenuButton"><property name="icon_name">open-menu-symbolic</property><property name="popover"><object class="GtkPopoverMenu"><property name="menu-model">primary_menu</property></object></property></object>
      <object class="GtkMenuButton"><property name="menu-model">modes</property></object>
      <menu id="tab"><item><attribute name="label">Close Tab</attribute><attribute name="action">win.grid</attribute></item></menu><object class="AdwTabView"><property name="menu-model">tab</property></object></interface>"#;
    const KEYS: &str = r#"<interface><object class="GtkShortcutsWindow"><child><object class="GtkShortcutsGroup"><property name="title">Bases</property>
      <child><object class="GtkShortcutsShortcut"><property name="title">Switch to octal</property><property name="accelerator">&lt;ctrl&gt;O</property></object></child>
      <child><object class="GtkShortcutsShortcut"><property name="title">Switch to binary</property><property name="accelerator">&lt;ctrl&gt;B</property></object></child>
      <child><object class="GtkShortcutsShortcut"><property name="title">Divide</property><property name="accelerator">slash</property></object></child>
      <child><object class="GtkShortcutsShortcut"><property name="title">Switch to Basic mode</property><property name="action-name">win.mode::basic</property></object></child>
      <child><object class="GtkShortcutsShortcut"><property name="title">Zoom in</property><property name="shortcut-type">gesture-stretch</property></object></child></object></child></object></interface>"#;
    fn actions(all: &[(&str, bool, &str, Option<Value<'static>>)]) -> Actions {
        all.iter().map(|(n, on, sig, s)| (n.to_string(), (*on, if sig.is_empty() { Signature::Unit } else { Signature::try_from(*sig).unwrap() }, s.iter().map(|v| v.try_to_owned().unwrap()).collect()))).collect()
    }
    fn mo(all: &[(&str, &str)]) -> Vec<u8> {
        let (mut head, mut ends, n) = (vec![0x950412deu32, 0, all.len() as u32, 28, 28 + 8 * all.len() as u32, 0, 0], vec![], all.len() as u32);
        for side in [0, 1] { for a in all { let t = if side == 0 { a.0 } else { a.1 }; head.extend([t.len() as u32, 28 + 16 * n + ends.len() as u32]); ends.extend(t.bytes().chain([0])); } }
        head.iter().flat_map(|w| w.to_le_bytes()).chain(ends).collect()
    }

    #[test]
    fn main_menu() {
        let words = Words { all: vec![("calc".into(), mo(&[("_Basic", "_Basique"), ("x", "y")]))] };
        let (sure, m) = read(UI, &words).unwrap();
        assert_eq!(sure, 3);
        let app = actions(&[("save", false, "", None)]);
        let win = actions(&[("mode", true, "s", Some(Value::from("basic"))), ("format", true, "s", Some(Value::from("auto"))), ("grid", true, "", Some(Value::from(true)))]);
        let t = tell(&Menus { keys: shortcuts(KEYS, &words), ..m }, &app, &win);
        let names = |m: &Json| m.as_array().into_iter().flatten().map(|i| i["text"].as_str().unwrap_or("-").to_string()).collect::<Vec<_>>();
        // A title becomes a submenu; what cannot be reached has gone, its title too.
        assert_eq!(names(&t["view"]), ["Format", "-", "More", "-", "Basique"]);
        assert_eq!(t["view"][0]["items"][0], json!({"text": "Fixed", "action": "win.format", "target": "fixed", "on": true, "check": true, "checked": false}));
        assert_eq!(t["view"][4]["checked"], json!(true));
        // Offered nowhere, but it has the shortcut all programs have; "Save As" is grey, "Basic" said already, one is only a gesture.
        assert_eq!((names(&t["file"]), &t["file"][0]["press"], &t["file"][2]["on"]), (vec!["Print".to_string(), "-".into(), "Save_As".into()], &json!("ctrl+p"), &json!(false)));
        assert_eq!((t["own"].as_array().unwrap().len(), &t["own"][0]["text"], names(&t["own"][0]["items"])), (1, &json!("Bases"), vec!["Switch to octal".to_string(), "Switch to binary".into()]));
        assert_eq!(t["own"][0]["items"][0]["press"], json!("ctrl+o"));
        assert_eq!((&t["whole"], &t["edit"]), (&json!(true), &Json::Null));
        assert_eq!(choice("win.format", Some("fixed"), &app, &win), Some(("format".into(), vec![Value::from("fixed")])));
        assert_eq!(choice("win.grid", None, &app, &win), Some(("grid".into(), vec![])));
        assert!(choice("app.save", None, &app, &win).is_none() && choice("app.gone", None, &app, &win).is_none());
    }
    #[test]
    fn no_main_menu() {
        let none = Words { all: vec![] };
        assert!(read("<interface><menu id=\"row_menu\"><item><attribute name=\"label\">Up</attribute></item></menu></interface>", &none).is_none());
        assert!(read("<interface><menu", &none).is_none());
        assert_eq!(translation(&[1, 2, 3], "x"), None);
        assert_eq!(translation(&mo(&[("a", "b")])[..40], "a"), None);
    }
}
