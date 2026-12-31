// A window whose title says how far it is scrolled. usage: gjs scroll.js 3|4
imports.gi.versions.Gtk = ARGV[0] + '.0';
const {Gtk, GLib} = imports.gi, four = ARGV[0] === '4', loop = new GLib.MainLoop(null, false);
if (four) Gtk.init(); else Gtk.init(null);
const w = new Gtk.Window({title: `gtk${ARGV[0]} defile 0`, default_width: 700, default_height: 600});
const s = new Gtk.ScrolledWindow(), l = new Gtk.Label({label: [...Array(2000).keys()].map(i => 'Ligne ' + i).join('\n')});
if (four) { s.set_child(l); w.set_child(s); w.present(); } else { s.add(l); w.add(s); w.show_all(); }
s.vadjustment.connect('value-changed', a => { w.title = `gtk${ARGV[0]} defile ${Math.round(a.value)}`; });
loop.run();
