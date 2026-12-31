// "Feuilles": a window whose dialog is more than a question, so that the Mac shows it as it is.
imports.gi.versions.Gtk = '4.0';
const {Gtk} = imports.gi, app = new Gtk.Application({application_id: 'io.github.qberal.Feuilles'});
app.connect('activate', () => {
    const w = new Gtk.ApplicationWindow({application: app, title: 'Feuilles', default_width: 700, default_height: 500}), b = new Gtk.Button({label: 'ouvrir', halign: 3, valign: 3});
    b.connect('clicked', () => {
        const l = new Gtk.ListBox(); for (let i = 0; i < 6; i++) l.append(new Gtk.Label({label: `Ligne ${i}`, margin_top: 8, margin_bottom: 8}));
        const d = new Gtk.Window({title: 'Une feuille', transient_for: w, modal: true, default_width: 400, default_height: 300, child: l, titlebar: new Gtk.HeaderBar()});
        d.connect('close-request', () => { w.title = 'Feuilles fermee'; return false; }); d.present();
    });
    w.child = b; w.present();
});
app.run([]);
