//! Notifications of the PC's programs, for the Mac to show. Read on the bus as they go to GNOME, which still gets them;
//! "do not disturb" on the PC only silences its own screen, but a program silenced in GNOME's settings stays silent here.

use crate::{log, proto::send};
use base64::{Engine, prelude::BASE64_STANDARD};
use serde_json::{Value as Json, json};
use std::{collections::HashMap, process::Command, sync::Once, thread};
use zbus::{blocking::{Connection, MessageIterator}, zvariant::{OwnedValue, Value}};

type Hints = HashMap<String, OwnedValue>;

pub fn start() {
    static ONCE: Once = Once::new();
    ONCE.call_once(|| { let _ = thread::Builder::new().name("notifications".into()).spawn(|| if let Err(e) = watch() { log!("notifications: {e}") }); });
}

fn watch() -> zbus::Result<()> {
    let bus = Connection::session()?;
    let messages = MessageIterator::from(&bus);
    // With the destination: GNOME passes them on to itself, they would come twice.
    let rules = ["type='method_call',destination='org.freedesktop.Notifications',interface='org.freedesktop.Notifications',member='Notify'",
                 "type='method_call',destination='org.gtk.Notifications',interface='org.gtk.Notifications',member='AddNotification'"];
    let dbus = "org.freedesktop.DBus";
    bus.call_method(Some(dbus), "/org/freedesktop/DBus", Some("org.freedesktop.DBus.Monitoring"), "BecomeMonitor", &(rules.as_slice(), 0u32))?;
    for m in messages {
        let m = m?;
        let member = m.header().member().map(|n| n.to_string()).unwrap_or_default();
        let note = match member.as_str() { "Notify" => freedesktop(&m), "AddNotification" => gtk(&m), _ => None };
        if let Some(n) = note && allowed(n["app"].as_str().unwrap_or("")) { send(b'J', 0, &[json!({"note": n}).to_string().as_bytes()]); }
    }
    Ok(())
}

fn string(h: &Hints, k: &str) -> Option<String> { h.get(k).and_then(|v| <&str>::try_from(&**v).ok()).map(str::to_string) }

fn freedesktop(m: &zbus::Message) -> Option<Json> {
    let (name, _, _, title, body, _, hints, _): (String, u32, String, String, String, Vec<String>, Hints, i32) = m.body().deserialize().ok()?;
    // A level or a progress bar, not news.
    if hints.contains_key("value") || hints.contains_key("x-canonical-private-synchronous") { return None; }
    let urgency = hints.get("urgency").and_then(|v| u8::try_from(&**v).ok()).unwrap_or(1);
    let app = string(&hints, "desktop-entry").map(|d| d.trim_end_matches(".desktop").to_string()).unwrap_or_default();
    let (site, text) = plain(&body);
    let picture = ["image-data", "image_data", "icon_data"].iter().find_map(|k| hints.get(*k)).and_then(|v| picture(v));
    Some(json!({"app": app, "name": name, "title": plain(&title).1, "body": text, "site": site, "urgency": urgency, "png": picture.map(|p| BASE64_STANDARD.encode(p))}))
}

fn gtk(m: &zbus::Message) -> Option<Json> {
    let (app, _, n): (String, String, Hints) = m.body().deserialize().ok()?;
    let urgency = match string(&n, "priority").as_deref() { Some("low") => 0, Some("urgent") => 2, _ => 1 };
    Some(json!({"app": app, "name": "", "title": string(&n, "title")?, "body": string(&n, "body").unwrap_or_default(), "site": "", "urgency": urgency}))
}

/// The text without its markup, and the site it comes from: browsers put it on a first line of its own.
fn plain(s: &str) -> (String, String) {
    let tag = regex_lite::Regex::new(r"</?[a-zA-Z][^>]*>").unwrap();
    let text = [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&#39;", "'"), ("&amp;", "&")].iter().fold(tag.replace_all(s, "").into_owned(), |t, (a, b)| t.replace(a, b));
    match text.split_once("\n\n") {
        Some((site, rest)) if site.contains('.') && !site.contains(char::is_whitespace) => (site.to_string(), rest.trim().to_string()),
        _ => (String::new(), text.trim().to_string()),
    }
}

/// Raw pixels (width, height, row, alpha, bits, channels, data) as a PNG: most often the face of who writes.
fn picture(v: &Value) -> Option<Vec<u8>> {
    use resvg::tiny_skia::{Pixmap, PremultipliedColorU8};
    let Value::Structure(s) = v else { return None };
    let [Value::I32(w), Value::I32(h), Value::I32(row), _, Value::I32(8), Value::I32(channels @ 3..=4), Value::Array(data)] = s.fields() else { return None };
    let (w, h, row, c) = (*w as usize, *h as usize, *row as usize, *channels as usize);
    let data: Vec<u8> = data.try_clone().ok()?.try_into().ok()?;
    if w == 0 || h == 0 || w > 1024 || h > 1024 || data.len() < row * (h - 1) + w * c { return None; }
    let mut to = Pixmap::new(w as u32, h as u32)?;
    for (i, p) in to.pixels_mut().iter_mut().enumerate() {
        let d = &data[i / w * row + i % w * c..][..c];
        let a = if c == 4 { d[3] } else { 255 };
        let by = |v: u8| (v as u16 * a as u16 / 255) as u8;
        *p = PremultipliedColorU8::from_rgba(by(d[0]), by(d[1]), by(d[2]), a)?;
    }
    to.encode_png().ok()
}

/// Settings > Notifications of the PC, program by program.
fn allowed(app: &str) -> bool {
    let id: String = app.chars().map(|c| if c.is_ascii_alphanumeric() { c.to_ascii_lowercase() } else { '-' }).collect();
    if id.is_empty() { return true; }
    let o = Command::new("gsettings").args(["get", &format!("org.gnome.desktop.notifications.application:/org/gnome/desktop/notifications/application/{id}/"), "enable"]).output();
    !o.is_ok_and(|o| o.stdout.starts_with(b"false"))
}

#[cfg(test)]
mod tests {
    #[test]
    fn plain() {
        assert_eq!(super::plain("<a href=\"https://teams.microsoft.com/\">teams.microsoft.com</a>\n\nOn mange &amp; on y va ? 3 < 4"), ("teams.microsoft.com".into(), "On mange & on y va ? 3 < 4".into()));
        assert_eq!(super::plain("Bonjour\n\n<b>gras</b>"), ("".into(), "Bonjour\n\ngras".into()));
    }
}
