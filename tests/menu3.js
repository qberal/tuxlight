// "Menu trois" (GTK 3): a right click makes a menu on the spot, as every text field does; they are numbered. The window's title says what was chosen.
// Above, a menu bar; below, a list that opens in a window of its own which says nothing of itself.
imports.gi.versions.Gtk = '3.0';
const {Gtk} = imports.gi; Gtk.init(null); let n = 0;
const w = new Gtk.Window({title: 'Menu trois', default_width: 500, default_height: 400}), box = new Gtk.EventBox(), bar = new Gtk.MenuBar();
const item = (name, sub) => { const i = new Gtk.MenuItem({label: name}); if (sub) i.set_submenu(sub); else i.connect('activate', () => { w.title = `Menu trois ${name}`; }); return i; };
const menu = names => { const m = new Gtk.Menu(); names.forEach(n => m.append(typeof n === 'string' ? item(n) : n)); m.show_all(); return m; };
box.connect('button-press-event', (_b, e) => { if (e.get_button()[1] === 3) { n++; menu([`couper ${n}`, `copier ${n}`, `coller ${n}`, item(`autres ${n}`, menu([`dedans ${n}`, `dehors ${n}`]))]).popup_at_pointer(e); } return true; });
bar.append(item('Fichier', menu(['ouvrir', 'fermer', item('récents', menu(['hier', 'avant-hier']))])));
const list = new Gtk.ComboBoxText(), css = new Gtk.CssProvider(), all = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL}); ['un', 'deux'].forEach(n => list.append_text(n));
css.load_from_data('combobox { -GtkComboBox-appears-as-list: 1; }'); list.get_style_context().add_provider(css, 900); all.pack_start(bar, false, false, 0); all.pack_start(box, true, true, 0); all.pack_start(list, false, false, 0);
w.add(all); w.connect('destroy', () => Gtk.main_quit()); w.show_all(); Gtk.main();
