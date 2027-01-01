// A window that puts several types on the clipboard at once, when a key is pressed (Wayland wants one). usage: gjs copy.js 'type::text' ...
imports.gi.versions.Gtk = '4.0';
const {Gtk, Gdk, GLib} = imports.gi;
Gtk.init();
const w = new Gtk.Window({title: 'Copieur', default_width: 300, default_height: 200}), loop = GLib.MainLoop.new(null, false);
const all = ARGV.map(a => { const [type, text] = a.split('::'); return Gdk.ContentProvider.new_for_bytes(type, new GLib.Bytes(new TextEncoder().encode(text))); });
const k = new Gtk.EventControllerKey();
k.connect('key-pressed', () => { if (all.length) w.get_clipboard().set_content(Gdk.ContentProvider.new_union(all)); return true; });
w.add_controller(k);
w.present();
GLib.timeout_add(0, 2500, () => loop.quit());
loop.run();
