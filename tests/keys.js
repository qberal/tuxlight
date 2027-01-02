// A window whose title is the last keys it received.
imports.gi.versions.Gtk = '4.0';
const {Gtk, Gdk} = imports.gi, app = new Gtk.Application({application_id: 'test.Keys'});
app.connect('activate', () => {
    const w = new Gtk.ApplicationWindow({application: app, title: 'Touches', default_width: 300, default_height: 200}), c = new Gtk.EventControllerKey();
    c.connect('key-pressed', (_, key, code, mods) => {
        const held = [['CONTROL_MASK', 'Control'], ['ALT_MASK', 'Alt'], ['SHIFT_MASK', 'Shift']].filter(m => mods & Gdk.ModifierType[m[0]]).map(m => m[1]);
        const name = Gdk.keyval_name(key);
        if (!/^(Control|Shift|Alt|ISO)_/.test(name)) w.title = `Touches ${[...held, name].join(' ')}`;
        return true;
    });
    w.add_controller(c); w.present();
});
app.run([]);
