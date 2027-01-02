//! From the guidelines of GNOME to those of Apple: where a command of a GNOME program goes in the menu bar of a Mac.
//! GNOME has no menu bar: a "burger" menu, view menus, and a window with all the shortcuts, each with its title.
//! Apple wants, in this order: the app, File, Edit, View, menus of its own, Window, Help, and standard commands at their usual place.
//! https://developer.gnome.org/hig/reference/keyboard.html
//! https://developer.apple.com/design/human-interface-guidelines/the-menu-bar

use regex_lite::Regex;
use std::sync::LazyLock;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Menu { App, File, Edit, View, Go, Own, Window, Help, Nowhere }

/// A command both sides have: the Mac gives it its own title, place and shortcut.
pub struct Standard { pub name: &'static str, pub menu: Menu, /// The shortcut all GNOME programs have for it, if they have it.
    pub press: &'static str, actions: &'static [&'static str], says: &'static str }

const fn is(name: &'static str, menu: Menu, press: &'static str, actions: &'static [&'static str], says: &'static str) -> Standard { Standard { name, menu, press, actions, says } }
/// The first that fits. By the name of the action, or by the title in English, which is how programs are written.
static STANDARD: &[Standard] = &[
    is("about", Menu::App, "", &["about", "show-about", "about-dialog"], r"^about\b"),
    is("settings", Menu::App, "ctrl+comma", &["preferences", "show-preferences", "settings"], r"^(show |open )?(the )?(preferences|settings)$"),
    is("new-window", Menu::File, "", &["new-window", "clone-window"], r"^(open )?(a )?new window$"),
    is("new-tab", Menu::File, "ctrl+t", &["new-tab"], r"^(open )?(a )?new tab$"),
    is("new", Menu::File, "ctrl+n", &["new"], r"^(create )?(a )?new( document| file)?$"),
    is("open", Menu::File, "ctrl+o", &["open", "open-file"], r"^(browse to )?open( a)?( document| file)?$"),
    is("close", Menu::File, "ctrl+w", &["close", "close-window", "close-tab", "close-current-view", "close-current-page"], r"^close( a| the)?( current)?( document| file| tab)?( or)?( window| tab)?( or tab)?$"),
    is("save", Menu::File, "ctrl+s", &["save"], r"^save$"),
    is("save-as", Menu::File, "ctrl+shift+s", &["save-as"], r"^save (as|a copy\b.*)$"),
    is("rename", Menu::File, "F2", &["rename"], r"^rename$"),
    is("properties", Menu::File, "alt+Return", &["properties", "show-properties"], r"^(show )?(item |document )?properties$"),
    is("trash", Menu::File, "Delete", &[], r"^move to (the )?trash$"),
    is("print", Menu::File, "ctrl+p", &["print"], r"^print( the current document)?$"),
    is("undo", Menu::Edit, "ctrl+z", &["undo"], r"^undo( previous command)?$"),
    is("redo", Menu::Edit, "ctrl+shift+z", &["redo"], r"^redo( previous command)?$"),
    is("cut", Menu::Edit, "ctrl+x", &["cut"], r"^cut( selected text to clipboard)?$"),
    is("copy", Menu::Edit, "ctrl+c", &["copy"], r"^copy( selected text to clipboard| highlighted text)?$"),
    is("paste", Menu::Edit, "ctrl+v", &["paste", "paste_accel"], r"^paste( text from clipboard)?$"),
    is("select-all", Menu::Edit, "ctrl+a", &["select-all"], r"^select all\b"),
    is("find-next", Menu::Edit, "ctrl+g", &["find-next"], r"\bnext search result$"),
    is("find-previous", Menu::Edit, "ctrl+shift+g", &["find-previous", "find-prev"], r"\bprevious search result$"),
    is("replace", Menu::Edit, "ctrl+h", &[], r"^(search|find) and replace\b"),
    is("find", Menu::Edit, "ctrl+f", &["find", "search", "begin-search"], r"^(find|search|find/replace|search (within )?(the )?(document|current folder)|show the search bar)$"),
    is("zoom-in", Menu::View, "ctrl+plus", &["zoom-in"], r"^zoom in$"),
    is("zoom-out", Menu::View, "ctrl+minus", &["zoom-out"], r"^zoom out$"),
    is("zoom-reset", Menu::View, "ctrl+0", &["zoom-one", "zoom-reset", "reset-zoom"], r"^(reset zoom|zoom 1.1|(normal|original) size)$"),
    is("sidebar", Menu::View, "F9", &["toggle-sidebar", "show-sidebar", "show-side-pane"], r"\bside ?(bar|pane)$"),
    is("reload", Menu::View, "ctrl+r", &["reload", "refresh"], r"^(reload|refresh)\b"),
    is("back", Menu::Go, "alt+Left", &["back", "go-back"], r"^(go )?back$"),
    is("forward", Menu::Go, "alt+Right", &["forward"], r"^(go )?forward$"),
    is("up", Menu::Go, "alt+Up", &["up"], r"^go up$"),
    is("home", Menu::Go, "alt+Home", &[], r"^go to (the )?home folder$"),
    is("previous-tab", Menu::Window, "ctrl+Page_Up", &["previous-tab"], r"^((go|move) to )?(the )?previous tab$"),
    is("next-tab", Menu::Window, "ctrl+Page_Down", &["next-tab"], r"^((go|move) to )?(the )?next tab$"),
    is("help", Menu::Help, "F1", &["help", "show-help"], r"^(show )?help$"),
    is("shortcuts", Menu::Help, "", &["show-help-overlay", "help-overlay", "alternate-help-overlay", "shortcuts", "keyboard-shortcuts"], r"^(show )?(keyboard )?shortcuts$"),
    // The Mac does these itself; the button of the menu stays in the window.
    is("quit", Menu::Nowhere, "", &["quit"], r"^quit\b"),
    is("full-screen", Menu::Nowhere, "", &["fullscreen", "toggle-fullscreen"], r"\bfull ?screen$"),
    is("menu", Menu::Nowhere, "", &["show-primary-menu", "toggle-menu", "current-location-menu"], r"\b(primary|main|action) menu$|^open (the )?menu$"),
];
static SAYS: LazyLock<Vec<Regex>> = LazyLock::new(|| STANDARD.iter().map(|s| Regex::new(s.says).unwrap()).collect());

/// "win.show-about": "show-about"
fn name(action: &str) -> &str { action.split_once('.').map_or(action, |a| a.1) }
/// For comparing titles: "Switch to _Basic mode…" is "basic".
pub fn plain(english: &str) -> String {
    let t = english.trim().trim_end_matches(['…', '.']).to_lowercase();
    let t = ["switch to ", "toggle ", "show/hide ", "show / hide ", "show "].iter().find_map(|p| t.strip_prefix(p)).unwrap_or(&t);
    t.strip_suffix(" mode").unwrap_or(t).to_string()
}
pub fn standard(english: &str, action: &str) -> Option<&'static Standard> {
    let (t, n) = (english.trim().trim_end_matches(['…', '.']).to_lowercase(), name(action));
    // What it says goes first: the "new" of one program is a window, that of another an alarm.
    SAYS.iter().position(|r| r.is_match(&t)).or_else(|| STANDARD.iter().position(|s| s.actions.contains(&n))).map(|i| &STANDARD[i])
}

/// Where a command of its own goes: by what it says, then by the group it is in. `choice`: it ticks something.
pub fn place(english: &str, group: &str, choice: bool) -> Menu {
    static RULES: LazyLock<Vec<(Menu, Regex)>> = LazyLock::new(|| [
        (Menu::Window, r"\btabs?\b"),
        (Menu::View, r"side ?(bar|pane)|zoom|\bfit\b|presentation|slideshow|\b(list|grid|icon) view\b|hidden files|visible columns|rotate|\bnight\b|dual page|continuous|odd pages"),
        (Menu::Go, r"^(go|jump|navigate)\b|^(previous|next)\b|\b(previous|next) page\b|^enter location|^move to (the )?(beginning|end|start)"),
        (Menu::Edit, r"^(copy|cut|paste|select|unselect|invert|insert|clear|highlight|increment|decrement|find|search|replace)\b|\bselection\b"),
        (Menu::File, r"^(new|create|add|open|save|export|import|print|send|share|scan|rescan|discard|restore|bookmark|move to new window)\b|\bbookmark$"),
    ].map(|(m, r)| (m, Regex::new(r).unwrap())).into());
    static GROUPS: LazyLock<Vec<(Menu, Regex)>> = LazyLock::new(|| [
        (Menu::Edit, r"edit|select|cop(y|ying)|undo|delet|finding"), (Menu::View, r"\b(view|zoom\w*|display|appearance)\b"), (Menu::Go, r"navigat|mov(e|ing)|\bgo\b"),
        (Menu::Window, r"^(windows?|tabs?)\b"), (Menu::File, r"\b(files?|documents?|opening|saving|printing)\b"),
    ].map(|(m, r)| (m, Regex::new(r).unwrap())).into());
    let find = |all: &[(Menu, Regex)], t: &str| all.iter().find(|r| r.1.is_match(&t.to_lowercase())).map(|r| r.0);
    find(&RULES, english).or_else(|| choice.then_some(Menu::View)).or_else(|| find(&GROUPS, group)).unwrap_or(Menu::Own)
}

/// Shortcuts of Files that it does not write down: its window of shortcuts only names the actions, and they cannot be reached from outside.
const UNSAID: &[(&str, &str)] = &[("view.new-folder", "ctrl+shift+n"), ("view.show-hidden-files", "ctrl+h"), ("view.select-pattern", "ctrl+s"), ("slot.search-global", "ctrl+shift+f")];

/// The keys to press for a command: "<Primary><Shift>n" is "ctrl+shift+n". Of several, one with a modifier; none for what only moves or
/// deletes in a text, or for a plain letter: those are for the keyboard, not for a menu.
pub fn press(accelerators: &str, action: &str) -> Option<String> {
    let one = |a: &str| {
        let (mut mods, mut rest) = ([false; 3], a);
        while let Some((m, r)) = rest.strip_prefix('<').and_then(|r| r.split_once('>')) {
            match m.to_lowercase().as_str() { "primary" | "control" | "ctrl" => mods[0] = true, "alt" | "mod1" => mods[1] = true, "shift" => mods[2] = true, _ => return None }
            rest = r;
        }
        let key = if rest.chars().count() == 1 { rest.to_lowercase() } else { rest.to_string() };
        let plain = key.chars().all(|c| c.is_ascii_alphanumeric() || c == '_') && !key.is_empty();
        const MOVES: &[&str] = &["Left", "Right", "Up", "Down", "Home", "End", "Page_Up", "Page_Down", "Return", "BackSpace", "Delete", "Insert", "Tab", "Escape", "space"];
        let function = key.len() > 1 && key[1..].parse::<u8>().is_ok() && key.starts_with('F');
        if !plain || MOVES.contains(&key.as_str()) || !(mods[0] || mods[1] || function) { return None; }
        Some(["ctrl+", "alt+", "shift+"].iter().zip(mods).filter(|m| m.1).map(|m| *m.0).collect::<String>() + &key).filter(|p| syms(p).is_some())
    };
    accelerators.split_whitespace().find_map(one).or_else(|| UNSAID.iter().find(|u| u.0 == action).map(|u| u.1.to_string()))
}

/// The keys of "ctrl+shift+n" for GNOME, which finds them on the keyboard of the PC, whatever its layout: the modifiers first.
pub fn syms(press: &str) -> Option<Vec<u32>> {
    press.split('+').map(|k| Some(match k {
        "ctrl" => 0xffe3, "shift" => 0xffe1, "alt" => 0xffe9,
        "Home" => 0xff50, "Left" => 0xff51, "Up" => 0xff52, "Right" => 0xff53, "Down" => 0xff54, "Page_Up" => 0xff55, "Page_Down" => 0xff56, "End" => 0xff57, "Return" => 0xff0d, "Delete" => 0xffff,
        _ if k.len() == 1 => k.bytes().next()? as u32,
        _ if k.starts_with('F') && k[1..].parse::<u32>().is_ok_and(|n| (1..=12).contains(&n)) => 0xffbd + k[1..].parse::<u32>().ok()?,
        _ => SIGNS.iter().find(|s| s.0 == k)?.1 as u32,
    })).collect()
}
const SIGNS: &[(&str, char)] = &[("plus", '+'), ("minus", '-'), ("equal", '='), ("comma", ','), ("period", '.'), ("question", '?'), ("slash", '/'), ("backslash", '\\'), ("colon", ':'), ("semicolon", ';'), ("apostrophe", '\''),
    ("bracketleft", '['), ("bracketright", ']'), ("asterisk", '*'), ("numbersign", '#'), ("percent", '%'), ("exclam", '!'), ("grave", '`'), ("underscore", '_'), ("parenleft", '('), ("parenright", ')')];

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn standards() {
        let n = |t: &str, a: &str| standard(t, a).map(|s| s.name);
        for (t, a, want) in [("About Calculator", "app.about", "about"), ("P_references".replace('_', "").as_str(), "win.show-preferences", "settings"), ("New Window", "win.new", "new-window"), ("Add an Alarm", "win.new", "new"),
            ("Open a document", "win.open", "open"), ("Browse to open document", "", "open"), ("Close Window or Tab", "win.close-current-view", "close"), ("Close the current document window", "win.close", "close"), ("Close document", "", "close"),
            ("Save As…", "page.save-as", "save-as"), ("Save a copy of the current document", "win.save-as", "save-as"), ("Find/Replace…", "page.begin-search", "find"), ("Search Current Folder", "", "find"), ("Zoom 1∶1", "", "zoom-reset"),
            ("Show/Hide Sidebar", "win.toggle-sidebar", "sidebar"), ("Go to Previous Tab", "", "previous-tab"), ("Move to next tab", "", "next-tab"), ("Paste", "view.paste_accel", "paste"), ("Reload the document", "win.reload", "reload"),
            ("Shortcuts", "win.show-help-overlay", "shortcuts"), ("Toggle fullscreen", "win.fullscreen", "full-screen"), ("Open menu", "", "menu"), ("Go to the next search result", "win.find-next", "find-next")] {
            assert_eq!(n(t, a), Some(want), "{t}");
        }
        for (t, a) in [("Switch to octal", ""), ("Pi (π)", ""), ("Open a Copy", "win.open-copy"), ("Open in New Tab", ""), ("Go to next page", "win.go-next-page"), ("Invert Selection", ""), ("Close Other Tabs", "win.close-other-tabs")] { assert_eq!(n(t, a), None, "{t}"); }
    }
    #[test]
    fn places() {
        for (t, g, c, want) in [("Create Folder", "Editing", false, Menu::File), ("Go to next page", "Moving around the document", false, Menu::Go), ("Toggle night mode", "Document view and handling", true, Menu::View), ("Invert Selection", "Editing", false, Menu::Edit),
            ("Move Tab Left", "Tabs", false, Menu::Window), ("Number format", "", true, Menu::View), ("Switch to octal", "Programming mode", false, Menu::Own), ("List View", "View", false, Menu::View), ("Add bookmark", "Document view and handling", false, Menu::File),
            ("Previous result", "Others", false, Menu::Go), ("Send To", "", false, Menu::File), ("Clear history", "General", false, Menu::Edit)] { assert_eq!(place(t, g, c), want, "{t}"); }
    }
    #[test]
    fn keys() {
        for (a, want) in [("<Primary><Shift>N", Some("ctrl+shift+n")), ("Return <Primary>O", Some("ctrl+o")), ("F5 <Primary>R", Some("F5")), ("<control><alt>k", Some("ctrl+alt+k")), ("<ctrl>comma", Some("ctrl+comma")), ("<alt>1", Some("alt+1")),
            ("slash", None), ("<alt>0...8", None), ("<alt>Left", None), ("Delete", None), ("w", None), ("", None), ("<super>a", None), ("<shift>a", None)] { assert_eq!(press(a, "").as_deref(), want, "{a}"); }
        assert_eq!(press("", "view.new-folder").as_deref(), Some("ctrl+shift+n"));
        assert_eq!((syms("ctrl+shift+n"), syms("F9"), syms("ctrl+comma"), syms("ctrl+Nothing")), (Some(vec![0xffe3, 0xffe1, 0x6e]), Some(vec![0xffc6]), Some(vec![0xffe3, 0x2c]), None));
        // Everything of the table can be pressed.
        assert!(STANDARD.iter().all(|s| s.press.is_empty() || syms(s.press).is_some()) && UNSAID.iter().all(|u| syms(u.1).is_some()));
        assert_eq!((plain("Switch to Keyboard mode"), plain("_Dual…")), ("keyboard".into(), "_dual".into()));
    }
}
