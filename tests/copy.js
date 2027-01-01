// A window that puts several types on the clipboard at once, when a key is pressed (Wayland wants one). usage: gjs copy.js [--close=ms] 'type::text' ...
// --close: the window goes that long after the copy, instead of 2.5 s after it opened.
imports.gi.versions.Gtk = '4.0';
const {Gtk, Gdk, GLib} = imports.gi;
Gtk.init();
const w = new Gtk.Window({title: 'Copieur', default_width: 300, default_height: 200}), loop = GLib.MainLoop.new(null, false);
const close = ARGV.find(a => a.startsWith('--close='))?.split('=')[1];
const all = ARGV.filter(a => !a.startsWith('--')).map(a => { const [type, text] = a.split('::'); return Gdk.ContentProvider.new_for_bytes(type, new GLib.Bytes(new TextEncoder().encode(text))); });
const k = new Gtk.EventControllerKey();
const copied = () => {
    w.get_clipboard().set_content(Gdk.ContentProvider.new_union(all));
    if (close !== undefined)
        GLib.timeout_add(0, Number(close), () => loop.quit());
};
let done = !all.length;   // once: a text typed by pasting is a key too
k.connect('key-pressed', () => { if (!done) copied(); done = true; return true; });
w.add_controller(k);
w.present();
GLib.timeout_add(0, close === undefined ? 2500 : 8000, () => loop.quit());
loop.run();
