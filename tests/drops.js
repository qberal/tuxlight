// "Depots": a window that takes files on its right half only, and says in its title what came and where; its left half gives a file and a text.
imports.gi.versions.Gtk = '4.0';
const {Gtk, Gdk, Gio, GLib, GObject} = imports.gi;
const app = new Gtk.Application({application_id: 'io.github.qberal.Depots'});
app.connect('activate', () => {
    const w = new Gtk.ApplicationWindow({application: app, title: 'Depots', default_width: 700, default_height: 450}), row = new Gtk.Box({homogeneous: true});
    const left = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL, homogeneous: true}), right = new Gtk.Label({label: 'déposer ici'});
    const give = (label, make) => { const l = new Gtk.Label({label}), s = new Gtk.DragSource({actions: Gdk.DragAction.COPY}); s.connect('prepare', make); s.connect('drag-cancel', (_s, _d, why) => { w.title = `Depots annule ${why}`; return false; }); s.connect('drag-end', (_s, _d, del) => { w.title += ' fin'; }); l.add_controller(s); left.append(l); };
    give('un fichier', () => Gdk.ContentProvider.new_for_bytes('text/uri-list', new GLib.Bytes((GLib.getenv('TL_GIVE') ?? '/etc/hostname').split('|').map(f => GLib.filename_to_uri(f, null) + '\r\n').join(''))));
    give('un texte', () => { const v = new GObject.Value(); v.init(GObject.TYPE_STRING); v.set_string('bonjour du PC'); return Gdk.ContentProvider.new_for_value(v); });
    const t = Gtk.DropTarget.new(Gdk.FileList.$gtype, Gdk.DragAction.COPY | Gdk.DragAction.MOVE);
    let may = 0; // what the other side allows
    t.connect('enter', () => { may = t.get_current_drop().get_actions(); w.title = 'Depots survol'; return Gdk.DragAction.COPY; });
    t.connect('leave', () => { w.title = 'Depots parti'; });
    t.connect('drop', (_t, v, x, y) => { w.title = `Depots recu ${v.get_files().map(f => `${f.get_path()}:${f.query_exists(null) ? f.load_contents(null)[1].length : 'absent'}`).join(' ')} en ${Math.round(x)},${Math.round(y)}${may & Gdk.DragAction.MOVE ? ' deplacable' : ''}`; return true; });
    right.add_controller(t); row.append(left); row.append(right); w.set_child(row); w.present();
});
app.run([]);
