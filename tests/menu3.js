// "Menu trois" (GTK 3): a right click makes a menu on the spot, as every text field does. The window's title says what was chosen.
// Below, a list that opens in a window of its own which says nothing of itself.
imports.gi.versions.Gtk = '3.0';
const {Gtk} = imports.gi; Gtk.init(null);
const w = new Gtk.Window({title: 'Menu trois', default_width: 500, default_height: 400}), box = new Gtk.EventBox();
const item = (name, sub) => { const i = new Gtk.MenuItem({label: name}); if (sub) i.set_submenu(sub); else i.connect('activate', () => { w.title = `Menu trois ${name}`; }); return i; };
const menu = names => { const m = new Gtk.Menu(); names.forEach(n => m.append(typeof n === 'string' ? item(n) : n)); m.show_all(); return m; };
box.connect('button-press-event', (_b, e) => { if (e.get_button()[1] === 3) menu(['couper', 'copier', 'coller', item('autres', menu(['dedans', 'dehors']))]).popup_at_pointer(e); return true; });
const list = new Gtk.ComboBoxText(), css = new Gtk.CssProvider(), all = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL}); ['un', 'deux'].forEach(n => list.append_text(n));
css.load_from_data('combobox { -GtkComboBox-appears-as-list: 1; }'); list.get_style_context().add_provider(css, 900); all.pack_start(box, true, true, 0); all.pack_start(list, false, false, 0);
w.add(all); w.connect('destroy', () => Gtk.main_quit()); w.show_all(); Gtk.main();
