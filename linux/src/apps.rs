//! Programs installed on the PC: names, icons, launchers.

use std::{collections::BTreeSet, fs, path::{Path, PathBuf}, process::Command};

pub fn home() -> PathBuf { std::env::var_os("HOME").map(PathBuf::from).unwrap_or_default() }

/// The language of the session, as launchers write it: "fr_FR"; empty when nobody says. SSH may bring that of the Mac, so the session goes first.
pub fn language() -> &'static str {
    static L: std::sync::LazyLock<String> = std::sync::LazyLock::new(|| {
        let session = Command::new("systemctl").args(["--user", "show-environment"]).stdin(std::process::Stdio::null()).output().map(|o| String::from_utf8_lossy(&o.stdout).into_owned()).unwrap_or_default();
        let names = ["LC_ALL", "LC_MESSAGES", "LANG"];
        let there = names.iter().find_map(|n| session.lines().find_map(|l| l.strip_prefix(n)?.strip_prefix('=').map(str::to_string)).filter(|v| !v.is_empty()));
        there.or_else(|| names.iter().find_map(|n| std::env::var(n).ok().filter(|v| !v.is_empty()))).unwrap_or_default().split(['.', '@']).next().unwrap_or_default().to_string()
    });
    &L
}
/// What people read on the PC, in the two languages of Tuxlight.
pub fn say(english: &'static str, french: &'static str) -> &'static str { if language().starts_with("fr") { french } else { english } }

/// A GNOME setting, without its quotes.
pub fn setting(schema: &str, key: &str) -> Option<String> {
    let o = Command::new("gsettings").args(["get", schema, key]).output().ok().filter(|o| o.status.success())?;
    Some(String::from_utf8_lossy(&o.stdout).trim().trim_matches('\'').to_string())
}

pub fn parent_of(pid: i32) -> i32 {
    // pid (name, which may hold spaces and brackets) state parent...
    let s = fs::read_to_string(format!("/proc/{pid}/stat")).unwrap_or_default();
    s.rsplit_once(") ").and_then(|(_, r)| r.split(' ').nth(1)).and_then(|p| p.parse().ok()).unwrap_or(0)
}

fn data_dirs() -> Vec<PathBuf> {
    let mine = std::env::var_os("XDG_DATA_HOME").map(PathBuf::from).unwrap_or_else(|| home().join(".local/share"));
    let all = std::env::var("XDG_DATA_DIRS").ok().filter(|d| !d.is_empty()).unwrap_or_else(|| "/usr/local/share:/usr/share".into());
    // An SSH session does not know these two.
    let more = ["/var/lib/snapd/desktop".into(), "/var/lib/flatpak/exports/share".into(), home().join(".local/share"), home().join(".local/share/flatpak/exports/share"), "/usr/share".into()];
    let mut out: Vec<PathBuf> = vec![];
    for d in [mine].into_iter().chain(all.split(':').map(PathBuf::from)).chain(more) {
        if !out.contains(&d) { out.push(d); }
    }
    out
}

pub fn launcher(app: &str) -> Option<PathBuf> {
    if app.contains('/') { return None; }
    data_dirs().iter().map(|d| d.join("applications").join(app)).find(|p| p.exists())
}

/// What a launcher such as "org.gnome.Nautilus.desktop" says: key -> value.
fn entry(app: &str) -> Option<impl Fn(&str) -> Option<String>> {
    let text = fs::read_to_string(launcher(app)?).ok()?;
    let main: Vec<String> = text.lines().skip_while(|l| l.trim() != "[Desktop Entry]").skip(1).take_while(|l| !l.starts_with('[')).map(Into::into).collect();
    Some(move |k: &str| main.iter().find_map(|l| l.strip_prefix(k).and_then(|r| r.trim_start().strip_prefix('='))).map(|v| v.trim().to_string()))
}

fn icon_file(name: &str, theme: &str) -> Option<PathBuf> {
    if name.is_empty() { return None; }
    if name.starts_with('/') { return Some(name.into()).filter(|p: &PathBuf| p.exists()); }
    let name = name.trim_end_matches(".png").trim_end_matches(".svg");
    let dirs = data_dirs();
    for t in [theme, "Yaru", "hicolor", "Adwaita"] {
        for d in &dirs {
            for s in ["scalable", "512x512", "256x256@2x", "256x256", "128x128@2x", "128x128", "96x96", "64x64", "48x48@2x", "48x48"] {
                for e in ["svg", "png"] {
                    let p = d.join(format!("icons/{t}/{s}/apps/{name}.{e}"));
                    if p.exists() { return Some(p); }
                }
            }
        }
    }
    dirs.iter().flat_map(|d| ["svg", "png"].map(|e| d.join(format!("pixmaps/{name}.{e}")))).find(|p| p.exists())
}

/// Name and picture (PNG) of a program.
pub fn icon(app: &str, size: u32, theme: &str) -> (Option<String>, Option<Vec<u8>>) {
    let Some(get) = entry(app) else { return (None, None) };
    let png = icon_file(&get("Icon").unwrap_or_default(), theme).and_then(|p| draw(&p, size));
    let l = language();
    (get(&format!("Name[{l}]")).or_else(|| get(&format!("Name[{}]", l.split('_').next()?))).or_else(|| get("Name")), png)
}

fn draw(path: &Path, size: u32) -> Option<Vec<u8>> {
    use resvg::{tiny_skia::{FilterQuality, Pixmap, PixmapPaint, Transform}, usvg};
    let data = fs::read(path).ok()?;
    let mut to = Pixmap::new(size, size)?;
    let fit = |w: f32, h: f32| { let k = size as f32 / w.max(h); Transform::from_row(k, 0., 0., k, (size as f32 - w * k) / 2., (size as f32 - h * k) / 2.) };
    if data.starts_with(b"\x89PNG") {
        let p = Pixmap::decode_png(&data).ok()?;
        to.draw_pixmap(0, 0, p.as_ref(), &PixmapPaint { quality: FilterQuality::Bicubic, ..Default::default() }, fit(p.width() as f32, p.height() as f32), None);
    } else {
        let t = usvg::Tree::from_data(&data, &usvg::Options { resources_dir: path.parent().map(Path::to_path_buf), ..Default::default() }).ok()?;
        resvg::render(&t, fit(t.size().width(), t.size().height()), &mut to.as_mut());
    }
    to.encode_png().ok()
}

/// A window's picture, no wider than asked: every new pixel is the average of the ones it covers, so text stays recognizable.
/// None when it is all transparent: GNOME forgets the picture of some windows while they are minimized.
pub fn smaller(png: &[u8], width: u32) -> Option<Vec<u8>> {
    use resvg::tiny_skia::Pixmap;
    let from = Pixmap::decode_png(png).ok()?;
    let (w, h) = (from.width() as usize, from.height() as usize);
    let tw = (width as usize).min(w);
    let th = (h * tw / w).max(1);
    let mut to = Pixmap::new(tw as u32, th as u32)?;
    let px = from.data();
    for (i, out) in to.data_mut().chunks_exact_mut(4).enumerate() {
        let (x, y) = (i % tw, i / tw);
        let (x0, x1, y0, y1) = (x * w / tw, ((x + 1) * w).div_ceil(tw), y * h / th, ((y + 1) * h).div_ceil(th));
        let mut sum = [0u32; 4];
        for r in y0..y1 { for p in px[(r * w + x0) * 4..(r * w + x1) * 4].chunks_exact(4) { for c in 0..4 { sum[c] += p[c] as u32; } } }
        let n = ((x1 - x0) * (y1 - y0)) as u32;
        for c in 0..4 { out[c] = ((sum[c] + n / 2) / n) as u8; }
    }
    if to.data().iter().skip(3).step_by(4).map(|a| *a as usize).sum::<usize>() < tw * th * 25 { return None; }
    to.encode_png().ok()
}

// ---------------------------------------------------------------- launchers

const FLAG: &str = "--force-renderer-accessibility=basic";
const MARK: &str = "X-Tuxlight=copy\n";

/// Chromium browsers and Electron apps only describe their menus and dialogs when started with a flag. Launchers of the user get it;
/// system ones get a copy in ~/.local/share/applications. remove undoes exactly that.
pub fn launchers(add: bool) -> std::io::Result<()> {
    let program = regex_lite::Regex::new(r#"(?m)^(Exec=.*?(?:/microsoft-edge(?:-stable)?|/google-chrome(?:-stable)?|/chromium(?:-browser)?|/brave-browser(?:-stable)?|/teams-for-linux|/T3-Code\.AppImage)"?)(\s|$)"#).unwrap();
    let (mine, system) = (home().join(".local/share/applications"), Path::new("/usr/share/applications"));
    fs::create_dir_all(&mine)?;
    let list = |d: &Path| fs::read_dir(d).into_iter().flatten().flatten().filter_map(|e| e.file_name().into_string().ok()).filter(|n| n.ends_with(".desktop")).collect::<BTreeSet<_>>();
    let names = if add { &list(&mine) | &list(system) } else { list(&mine) };
    for n in names {
        let own = mine.join(&n);
        if own.is_symlink() { continue; }
        let from = if own.exists() { own.clone() } else { system.join(&n) };
        let Ok(text) = fs::read_to_string(&from) else { continue };
        if add {
            if text.contains(FLAG) || !program.is_match(&text) { continue; }
            let mut new = program.replace_all(&text, format!("${{1}} {FLAG}${{2}}")).into_owned();
            if from != own { new = new.replacen("[Desktop Entry]\n", &format!("[Desktop Entry]\n{MARK}"), 1); }
            fs::write(&own, new)?;
            println!("launcher {n}");
        } else if text.contains(MARK) {
            fs::remove_file(&own)?;
            println!("launcher {n} removed");
        } else if text.contains(FLAG) {
            fs::write(&own, text.replace(&format!(" {FLAG}"), ""))?;
            println!("launcher {n} restored");
        }
    }
    Ok(())
}
