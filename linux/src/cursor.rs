//! The Mac shows its own cursors: recognise which one of the theme an app is asking for.

use crate::{apps, log};
use std::collections::HashMap;

const NAMES: [&str; 43] = [
    "default", "text", "pointer", "grab", "grabbing", "all-scroll", "move", "crosshair", "col-resize", "row-resize", "ew-resize", "ns-resize", "nesw-resize", "nwse-resize",
    "n-resize", "s-resize", "e-resize", "w-resize", "ne-resize", "nw-resize", "se-resize", "sw-resize", "not-allowed", "no-drop", "copy", "alias", "context-menu", "help", "progress", "wait",
    "zoom-in", "zoom-out", "vertical-text", "cell", "dnd-move", "dnd-copy", "dnd-link", "dnd-none", "left_ptr", "xterm", "hand2", "hand1", "fleur",
];

/// The transparency, cropped to what is visible, so sizes and padding do not matter. None: nothing to see.
pub fn key(px: &[u8], w: usize, h: usize) -> Option<u32> {
    let a = |x: usize, y: usize| px[(y * w + x) * 4 + 3];
    let seen = |p: &[u8]| p[3] > 8;
    let (mut x0, mut y0, mut x1, mut y1) = (w, h, 0, 0);
    for (y, row) in px.chunks_exact(4 * w.max(1)).enumerate() {
        let Some(l) = row.chunks_exact(4).position(seen) else { continue };
        let r = row.chunks_exact(4).rposition(seen).unwrap_or(l);
        (x0, x1, y0, y1) = (x0.min(l), x1.max(r), y0.min(y), y);
    }
    if x0 == w {
        return None;
    }
    let mut k = 5381u32.wrapping_add(((x1 - x0) * 977 + (y1 - y0)) as u32);
    for y in y0..=y1 {
        for x in x0..=x1 {
            k = k.wrapping_mul(33).wrapping_add((a(x, y) >> 3) as u32);
        }
    }
    Some(k)
}

const GRID: usize = 12;
const FAR: u32 = 16 * 2 * GRID as u32; // 16 of 255 in each cell
/// The same picture on a coarse grid, placed by its centre and its spread: on a screen of another density GNOME
/// stretches the picture of the theme, so it is never the same one bit for bit. Transparency, then green
/// (at the same place in the files, BGRA, and in what GNOME gives, RGBA): "wait" and "not-allowed" are the same disc.
struct Shape { ratio: f32, grid: [u8; 2 * GRID * GRID], name: &'static str }

fn shape(px: &[u8], w: usize, h: usize, name: &'static str) -> Option<Shape> {
    let a = |x: usize, y: usize| px[(y * w + x) * 4 + 3] as f32;
    let (mut n, mut mx, mut my, mut xx, mut yy) = (0., 0., 0., 0., 0.);
    for y in 0..h {
        for x in 0..w {
            let (p, fx, fy) = (a(x, y), x as f32 + 0.5, y as f32 + 0.5);
            (n, mx, my, xx, yy) = (n + p, mx + p * fx, my + p * fy, xx + p * fx * fx, yy + p * fy * fy);
        }
    }
    if n < 255. { return None; }
    let (cx, cy) = (mx / n, my / n);
    let (rx, ry) = ((xx / n - cx * cx).max(0.1).sqrt() * 2.2, (yy / n - cy * cy).max(0.1).sqrt() * 2.2);
    let (sx, sy) = (2. * rx / GRID as f32, 2. * ry / GRID as f32);
    let mut grid = [0; 2 * GRID * GRID];
    for i in 0..GRID * GRID {
        let (l, t) = (cx - rx + (i % GRID) as f32 * sx, cy - ry + (i / GRID) as f32 * sy);
        let (r, b) = (l + sx, t + sy);
        let mut sum = [0.; 2];
        for y in t.max(0.) as usize..(b.ceil().max(0.) as usize).min(h) {
            for x in l.max(0.) as usize..(r.ceil().max(0.) as usize).min(w) {
                let part = (r.min(x as f32 + 1.) - l.max(x as f32)).max(0.) * (b.min(y as f32 + 1.) - t.max(y as f32)).max(0.);
                sum[0] += a(x, y) * part;
                sum[1] += px[(y * w + x) * 4 + 1] as f32 * part;
            }
        }
        for c in 0..2 { grid[c * GRID * GRID + i] = (sum[c] / (sx * sy)) as u8; }
    }
    Some(Shape { ratio: rx / ry, grid, name })
}

#[derive(Default)]
pub struct Known { exact: HashMap<u32, &'static str>, shapes: Vec<Shape> }

impl Known {
    /// None: not one of the theme, the Mac has to be sent the picture.
    pub fn name(&self, px: &[u8], w: usize, h: usize) -> Option<&'static str> {
        let Some(k) = key(px, w, h) else { return Some("none") };
        self.exact.get(&k).copied().or_else(|| self.nearest(px, w, h))
    }

    fn nearest(&self, px: &[u8], w: usize, h: usize) -> Option<&'static str> {
        let s = shape(px, w, h, "")?;
        let far = |o: &Shape| s.grid.iter().zip(&o.grid).map(|(a, b)| a.abs_diff(*b) as u32).sum::<u32>() / GRID as u32;
        self.shapes.iter().filter(|o| (o.ratio / s.ratio).ln().abs() < 0.25).map(|o| (far(o), o.name)).min_by_key(|(d, _)| *d).filter(|(d, _)| *d <= FAR).map(|(_, n)| n)
    }
}

/// Every picture of the cursor themes of this PC.
pub fn known() -> Known {
    let theme = apps::setting("org.gnome.desktop.interface", "cursor-theme").unwrap_or_default();
    let home = std::env::var("HOME").unwrap_or_default();
    let mut out = Known::default();
    let themes = [theme.as_str(), "Yaru", "Adwaita", "DMZ-White"];
    for (i, t) in themes.iter().enumerate() {
        if themes[..i].contains(t) { continue; }
        for name in NAMES {
            let Some(d) = ["/usr/share/icons", &format!("{home}/.icons")].iter().find_map(|r| std::fs::read(format!("{r}/{t}/cursors/{name}")).ok()) else { continue };
            for (px, w, h) in pictures(&d) {
                let Some(k) = key(px, w, h) else { continue };
                if out.exact.contains_key(&k) { continue; }
                out.exact.insert(k, name);
                out.shapes.extend(shape(px, w, h, name));
            }
        }
    }
    log!("{} cursor pictures known ({theme})", out.exact.len());
    out
}

/// Xcursor files: "Xcur", header, version, count, then (type, size, offset) triples.
fn pictures(d: &[u8]) -> Vec<(&[u8], usize, usize)> {
    let u = |at: usize| d.get(at..at + 4).map_or(0, |b| u32::from_le_bytes(b.try_into().unwrap()) as usize);
    if !d.starts_with(b"Xcur") {
        return vec![];
    }
    (0..u(12)).filter_map(|i| {
        let toc = 16 + 12 * i;
        let at = u(toc + 8);
        let (w, h) = (u(at + 16), u(at + 20));
        (u(toc) == 0xfffd0002 && w <= 256 && h <= 256).then(|| d.get(at + 36..at + 36 + w * h * 4).map(|px| (px, w, h))).flatten()
    }).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// `px` at `k` times its size, smoothly, the way GNOME does it for a screen of another density.
    fn stretched(px: &[u8], w: usize, h: usize, k: f32) -> (Vec<u8>, usize, usize) {
        let (nw, nh) = ((w as f32 * k).ceil() as usize, (h as f32 * k).ceil() as usize);
        let mut out = vec![0; nw * nh * 4];
        for y in 0..nh {
            for x in 0..nw {
                let (fx, fy) = (((x as f32 + 0.5) / k - 0.5).clamp(0., (w - 1) as f32), ((y as f32 + 0.5) / k - 0.5).clamp(0., (h - 1) as f32));
                let (ix, iy) = (fx as usize, fy as usize);
                let at = |x: usize, y: usize, c: usize| px[(y.min(h - 1) * w + x.min(w - 1)) * 4 + c] as f32;
                let (dx, dy) = (fx - ix as f32, fy - iy as f32);
                for c in 0..4 {
                    let top = at(ix, iy, c) * (1. - dx) + at(ix + 1, iy, c) * dx;
                    let low = at(ix, iy + 1, c) * (1. - dx) + at(ix + 1, iy + 1, c) * dx;
                    out[(y * nw + x) * 4 + c] = (top * (1. - dy) + low * dy) as u8;
                }
            }
        }
        (out, nw, nh)
    }

    #[test]
    fn a_stretched_cursor_keeps_its_name() {
        let k = known();
        let (mut seen, mut wrong) = (0, vec![]);
        for name in NAMES {
            let Ok(d) = std::fs::read(format!("/usr/share/icons/Yaru/cursors/{name}")) else { continue };
            for (px, w, h) in pictures(&d).into_iter().filter(|p| p.1 <= 48) {
                let Some(real) = k.name(px, w, h) else { panic!("{name} {w}: not known") };
                for by in [0.5, 1.5, 2.] {
                    if w as f32 * by < 24. { continue; }
                    let (p, nw, nh) = stretched(px, w, h, by);
                    seen += 1;
                    let got = k.name(&p, nw, nh);
                    if got != Some(real) { wrong.push(format!("{name} {w} x{by}: {got:?} for {real}")); }
                }
            }
        }
        wrong.dedup();
        println!("{seen} seen, wrong: {wrong:#?}");
        assert!(wrong.len() * 50 <= seen, "{wrong:#?}");
    }
}
