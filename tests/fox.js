// "Faux renard": its menu speaks for itself on the accessibility bus, as Firefox's does: it quits when it is asked for an action's name, description and keys at once,
// and its submenu opens late, inside its entry. The window's title says what was chosen.
imports.gi.GLib.setenv('NO_AT_BRIDGE', '1', true); imports.gi.versions.Gtk = '3.0';
const {Gio, GLib, Gtk} = imports.gi, A = 'org.a11y.atspi.', P = '/org/a11y/atspi/accessible/'; Gtk.init(null);
const to = Gio.bus_get_sync(Gio.BusType.SESSION, null).call_sync('org.a11y.Bus', '/org/a11y/bus', 'org.a11y.Bus', 'GetAddress', null, null, 0, -1, null).deepUnpack()[0];
const bus = Gio.DBusConnection.new_for_address_sync(to, Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION, null, null), me = bus.get_unique_name();
const w = new Gtk.Window({title: 'Faux renard', default_width: 500, default_height: 400}), box = new Gtk.EventBox(), menu = new Gtk.Menu(), sub = new Gtk.Menu();
const METHODS = {Accessible: [['GetRole', '', 'u'], ['GetState', '', 'au'], ['GetChildren', '', 'a(so)']], Component: [['GetExtents', 'u', '(iiii)']], Action: [['GetKeyBinding', 'i', 's'], ['DoAction', 'i', 'b'], ['GetActions', '', 'a(sss)']]};
const tell = (path, kind, it) => Gio.DBusExportedObject.wrapJSObject(`<node><interface name="${A}${kind}">${METHODS[kind].map(([n, i, o]) => `<method name="${n}">${i && `<arg direction="in" type="${i}"/>`}<arg direction="out" type="${o}"/></method>`).join('')}${kind === 'Accessible' ? '<property name="Name" type="s" access="read"/><property name="Parent" type="(so)" access="read"/>' : ''}</interface></node>`, it).export(bus, P + path);
const SHOWN = [1 << 8 | 1 << 24 | 1 << 25 | 1 << 30, 0], at = path => new GLib.Variant('(so)', [me, path === 'null' ? '/org/a11y/atspi/null' : P + path]);
const shows = path => bus.emit_signal(null, P + path, `${A}Event.Object`, 'StateChanged', new GLib.Variant('(siiva{sv})', ['showing', 1, 0, new GLib.Variant('i', 0), {}]));
function entry(into, up, path, i, name, keys, kids) {
    const m = new Gtk.MenuItem({label: name}); into.append(m); if (kids) m.set_submenu(sub);
    tell(path, 'Accessible', {Name: name, Parent: at(up), GetRole: () => kids ? 33 : 35, GetState: () => SHOWN, GetChildren: () => kids && sub.get_mapped() ? kids.map(k => [me, P + k]) : []});
    tell(path, 'Component', {GetExtents: () => [0, 30 * i, 200, 30]});
    const act = () => { w.title = `Faux renard ${name}`; menu.popdown(); GLib.timeout_add(0, 800, () => Gtk.main_quit()); };
    tell(path, 'Action', {GetKeyBinding: () => keys, DoAction: () => { if (kids) GLib.timeout_add(0, 450, () => { menu.select_item(m); return false; }); else act(); return true; }, GetActions: () => imports.system.exit(11)});
}
tell('menu', 'Accessible', {Name: '', Parent: at('null'), GetRole: () => 33, GetState: () => SHOWN, GetChildren: () => ['new', 'last', 'quit'].map(k => [me, P + k])});
entry(menu, 'menu', 'new', 0, 'Nouvel onglet', 'T;<Alt>F:T;<Control>t'); entry(menu, 'menu', 'last', 1, 'Récents', 'R;<Alt>F:R;', ['one', 'two']); entry(menu, 'menu', 'quit', 2, 'Quitter', 'Q;<Alt>F:Q;<Control>q');
entry(sub, 'last', 'one', 0, 'hier', 'H;<Alt>F:R:H;'); entry(sub, 'last', 'two', 1, 'avant-hier', 'A;<Alt>F:R:A;');
menu.show_all(); sub.show_all(); menu.connect('map', () => shows('menu')); sub.connect('map', () => shows('last'));
box.connect('button-press-event', (_b, e) => { menu.popup_at_pointer(e); return true; }); w.add(box); w.connect('destroy', () => Gtk.main_quit()); w.show_all(); Gtk.main();
