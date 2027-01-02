// Tuxlight: what an outside program cannot know or do on GNOME Wayland, over D-Bus.
//   bus name org.gnome.Shell, path /io/github/qberal/Tuxlight, interface io.github.qberal.Tuxlight
// Window ids are Mutter's (the ones ScreenCast.RecordWindow takes).
// Margins are the invisible shadow around a window: left, top, right, bottom; then the process id.

import Clutter from 'gi://Clutter';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import GObject from 'gi://GObject';
import Meta from 'gi://Meta';
import Shell from 'gi://Shell';
import St from 'gi://St';

import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import {Extension, InjectionManager} from 'resource:///org/gnome/shell/extensions/extension.js';

// What this GNOME has in memory, which after an update is not what is on the disk: see `tuxlight load`.
const SOURCE = GLib.compute_checksum_for_data(GLib.ChecksumType.SHA256, GLib.file_get_contents(GLib.filename_from_uri(import.meta.url)[0])[1]);

const IFACE_XML = `
<node>
  <interface name="io.github.qberal.Tuxlight">
    <property name="Source" type="s" access="read"/>
    <property name="Display" type="s" access="read"/>
    <method name="List"><arg type="s" name="json" direction="out"/><arg type="a(tiiiii)" name="margins" direction="out"/></method>
    <method name="Activate"><arg type="t" name="id" direction="in"/></method>
    <method name="Close"><arg type="t" name="id" direction="in"/></method>
    <method name="Resize"><arg type="t" name="id" direction="in"/><arg type="i" name="w" direction="in"/><arg type="i" name="h" direction="in"/></method>
    <method name="Fullscreen"><arg type="t" name="id" direction="in"/><arg type="b" name="on" direction="in"/></method>
    <method name="Redraw"><arg type="t" name="id" direction="in"/></method>
    <method name="Leave"/>
    <method name="Raise"><arg type="t" name="id" direction="in"/></method>
    <method name="Answer"><arg type="t" name="id" direction="in"/><arg type="as" name="values" direction="in"/><arg type="i" name="button" direction="in"/></method>
    <method name="Minimize"><arg type="t" name="id" direction="in"/><arg type="b" name="on" direction="in"/></method>
    <method name="Maximize"><arg type="t" name="id" direction="in"/><arg type="b" name="on" direction="in"/></method>
    <method name="Type"><arg type="s" name="text" direction="in"/><arg type="b" name="paste" direction="in"/><arg type="s" name="how" direction="out"/></method>
    <method name="Launch"><arg type="s" name="app" direction="in"/></method>
    <method name="Open"><arg type="s" name="app" direction="in"/><arg type="as" name="uris" direction="in"/><arg type="b" name="done" direction="out"/></method>
    <method name="Apps"><arg type="s" name="json" direction="out"/></method>
    <method name="Preview"><arg type="t" name="id" direction="in"/><arg type="ay" name="png" direction="out"/></method>
    <method name="SetClipboard"><arg type="s" name="mime" direction="in"/><arg type="s" name="data" direction="in"/></method>
    <method name="Client"><arg type="b" name="macButtons" direction="in"/></method>
    <signal name="Changed"><arg type="s" name="json"/><arg type="a(tiiiii)" name="margins"/></signal>
    <signal name="Resized"><arg type="t" name="id"/></signal>
    <signal name="Dragged"><arg type="s" name="json"/></signal>
    <signal name="Grab"><arg type="t" name="id"/><arg type="b" name="moving"/></signal>
  </interface>
</node>`;

Gio._promisify(Shell.Screenshot, 'composite_to_stream');

const T = Meta.WindowType;
const POPUPS = [T.MENU, T.DROPDOWN_MENU, T.POPUP_MENU, T.TOOLTIP, T.COMBO];
const TOPLEVELS = [T.NORMAL, T.DIALOG, T.MODAL_DIALOG, T.UTILITY];

const KINDS = {[T.DIALOG]: 'dialog', [T.MODAL_DIALOG]: 'modal', [T.UTILITY]: 'utility', [T.TOOLTIP]: 'tooltip'};
const LAYOUT = 'close,minimize,maximize:';
const DRAG = 'io.github.qberal.Tuxlight.Drag';  // the window our drags start from (drag.rs)
const AREA_ID = 2 ** 40;  // window ids are far below

// What a system dialog is made of, so the Mac can draw its own: texts, fields, check boxes and buttons, in order.
function formOf(actor, out = []) {
    if (!actor.visible || actor.opacity === 0)
        return out;
    if (actor instanceof St.Entry) {
        out.push({kind: 'entry', actor, text: actor.hint_text ?? '', secret: actor instanceof St.PasswordEntry});
        return out;
    }
    if (actor instanceof St.Button) {
        const text = actor.label || firstText(actor) || actor.accessible_name || '';
        if (actor.toggle_mode)
            out.push({kind: 'check', actor, text, checked: actor.checked});
        else if (text)
            out.push({kind: 'button', actor, text, enabled: actor.reactive, main: actor.has_style_pseudo_class('default') || actor.has_style_class_name('default')});
        return out;
    }
    if (actor instanceof St.Label) {
        if (actor.text)
            out.push({kind: 'text', actor, text: actor.text});
        return out;
    }
    for (const c of actor.get_children())
        formOf(c, out);
    return out;
}

function firstText(actor) {
    if (!actor.visible)
        return null;
    if (actor instanceof St.Label && actor.text)
        return actor.text;
    for (const c of actor.get_children()) {
        const t = firstText(c);
        if (t)
            return t;
    }
    return null;
}

// An app that hides in the tray may come back without saying how large its window is (Teams does): GNOME then gives it
// a frame of nothing, in the middle of the screen, although it is there.
function frameOf(w) {
    const f = w.get_frame_rect();
    return f.width > 0 && f.height > 0 ? f : w.get_buffer_rect();
}

// What a picture of a window depends on besides its content, and 'damaged' does not tell: sizes, a subsurface that moves
// or goes, an effect or an animation of GNOME.
function shapeOf(actor) {
    const r = actor.get_transformed_extents();
    return [r.get_x(), r.get_y(), r.get_width(), r.get_height(), actor.visible, actor.opacity, actor.get_resource_scale(),
        actor.get_effects().map(e => e.enabled && e.brightness?.to_string()), actor.get_children().map(shapeOf)];
}

export default class TuxlightExtension extends Extension {
    get Source() {
        return SOURCE;
    }

    // The socket of this GNOME for its programs: an SSH login does not know it.
    get Display() {
        return GLib.getenv('WAYLAND_DISPLAY') ?? 'wayland-0';
    }

    enable() {
        this._windows = new Map();
        this._healed = new WeakSet();
        this._looks = new Map();
        this._askers = new Map();
        this._idle = 0;
        this._late = null;
        this._titled = 0;
        this._last = '';
        this._dbus = Gio.DBusExportedObject.wrapJSObject(IFACE_XML, this);
        this._dbus.export(Gio.DBus.session, '/io/github/qberal/Tuxlight');
        this._clients = new Map();
        this._wm = new Gio.Settings({schema_id: 'org.gnome.desktop.wm.preferences'});
        this._saved = GLib.build_filenamev([GLib.get_user_state_dir(), 'tuxlight-button-layout']);
        this._applyButtons();  // puts the setting back if the shell died in the middle

        const d = global.display;
        this._displayIds = [
            d.connect('window-created', (_d, w) => { this._track(w); this._changed(); this._carrier(w); }),
            d.connect('notify::focus-window', () => this._changed()),
            d.connect('grab-op-begin', (_d, w, op) => {
                if (w && this._windows.has(w))
                    this._emit('Grab', new GLib.Variant('(tb)', [w.get_id(), (op & ~1024) === Meta.GrabOp.MOVING]));
            }),
        ];
        this._selection = d.get_selection();
        this._selectionId = this._selection.connect('owner-changed', (_s, type, source) => {
            if (type === Meta.SelectionType.SELECTION_DND)
                this._dragging(source);
        });
        for (const actor of global.get_window_actors())
            this._track(actor.meta_window);
        this._poll = 0;

        // System dialogs (passwords, permissions) are drawn by the shell, they are not windows.
        // They take all input while open, so the Mac has to show them too: as an area of the screen.
        this._areas = new Map();
        this._nextArea = this._nextArea ?? AREA_ID;
        Main.layoutManager.modalDialogGroup.connectObject('child-added', (_g, d) => this._trackDialog(d), this);
        Main.layoutManager.modalDialogGroup.get_children().forEach(d => this._trackDialog(d));

        // GNOME's window animations would be filmed, and the last picture could be one of the middle.
        this._inject = new InjectionManager();
        const clients = this._clients;
        this._inject.overrideMethod(Object.getPrototypeOf(Main.wm), '_shouldAnimateActor', original => function (...args) {
            return clients.size === 0 && original.apply(this, args);
        });

        // Windows as large as the screen, see Resize.
        this._big = new Set();
        this._shadows = new Map();
        this._gap = [0, 0];
        this._films = new Map();
        this._struts = [0, 1].map(() => {
            const s = new St.Widget({reactive: false, width: 0, height: 0});
            Main.layoutManager.addChrome(s, {affectsStruts: true, affectsInputRegion: false});
            return s;
        });
        this._changed();
    }

    _trackDialog(d) {
        if (!GObject.signal_lookup('opened', d.constructor.$gtype))
            return;
        d.connectObject('opened', () => {
            d.dialogLayout._dialog.connectObject('notify::allocation', () => this._changed(), this);
            this._changed();
        }, 'notify::state', () => this._changed(), 'destroy', () => {
            this._areas.delete(d);
            this._changed();
        }, this);
    }

    _dialogs() {
        const list = [], open = new Set();
        for (const d of Main.layoutManager.modalDialogGroup.get_children()) {
            if (d.state !== 0 || !d.visible || !d.dialogLayout?._dialog)
                continue;
            const box = d.dialogLayout._dialog, r = box.get_transformed_extents();
            const x = Math.floor(r.get_x()), y = Math.floor(r.get_y());
            const w = Math.ceil(r.get_width()), h = Math.ceil(r.get_height());
            if (w < 16 || h < 16)
                continue;
            open.add(d);
            // A recorded area cannot move or grow: a new place is a new id.
            const key = [x, y, w, h].join();
            if (this._areas.get(d)?.key !== key)
                this._areas.set(d, {key, id: this._nextArea++});
            const form = formOf(box).map(({actor, ...e}) => e);
            list.push({form, id: this._areas.get(d).id, title: firstText(box) ?? 'GNOME', x, y, w, h,
                radius: box.get_theme_node().get_border_radius(St.Corner.TOPLEFT)});
        }
        [...this._areas.keys()].filter(d => !open.has(d)).forEach(d => this._areas.delete(d));
        return list;
    }

    disable() {
        if (this._idle)
            GLib.source_remove(this._idle);
        this._idle = 0;
        clearTimeout(this._late);
        this._late = null;
        this._displayIds.forEach(id => global.display.disconnect(id));
        this._selection.disconnect(this._selectionId);
        this._selection = null;
        for (const [w, ids] of this._windows)
            ids.forEach(id => w.disconnect(id));
        this._windows.clear();
        this._looks.forEach(l => l.over());
        this._askers.clear();
        const group = Main.layoutManager.modalDialogGroup;
        group.disconnectObject(this);
        for (const d of group.get_children()) {
            d.disconnectObject(this);
            d.dialogLayout?._dialog?.disconnectObject(this);
        }
        if (this._poll)
            GLib.source_remove(this._poll);
        this._poll = 0;
        [...this._clients.keys()].forEach(who => this._leave(who));
        this._films.forEach(t => clearTimeout(t));
        this._films.clear();
        this._seat = null;
        this._pointer = null;
        this._inject.clear();
        this._inject = null;
        this._struts.forEach(s => s.destroy());
        this._struts = [];
        this._big.clear();
        this._shadows.clear();
        this._wm = null;
        this._areas.clear();
        this._last = '';
        this._dbus.unexport();
        this._dbus = null;
    }

    _track(w) {
        if (this._windows.has(w) || ![...POPUPS, ...TOPLEVELS].includes(w.get_window_type()))
            return;
        const changed = () => this._changed();
        this._windows.set(w, [
            w.connect('size-changed', () => {
                changed();
                this._refilm(w);
            }),
            w.connect('position-changed', changed),
            w.connect('notify::title', () => this._retitled()),
            w.connect('notify::minimized', changed),
            w.connect('notify::fullscreen', changed),
            w.connect('shown', changed),
            w.connect('unmanaging', () => {
                this._windows.get(w)?.forEach(id => w.disconnect(id));
                this._windows.delete(w);
                this._shadows.delete(w);
                this._looks.get(w)?.over();
                this._setBig(w, false);
                this._changed();
            }),
        ]);
    }

    // The window a drop of the Mac starts from: under the pointer, above everything, and the keyboard stays where it was.
    _carrier(w) {
        const before = global.display.focus_window;
        const ids = ['shown', 'notify::wm-class'].map(name => w.connect(name, () => {
            if (w.get_wm_class() !== DRAG || w.get_frame_rect().width <= 0)
                return;
            ids.splice(0).forEach(id => w.disconnect(id));
            const [x, y] = global.get_pointer(), f = w.get_frame_rect();
            w.move_frame(false, x - Math.floor(f.width / 2), y - Math.floor(f.height / 2));
            w.make_above();
            before?.focus(global.get_current_time());
        }));
        w.connect('unmanaging', () => ids.splice(0).forEach(id => w.disconnect(id)));
    }

    // Something is dragged from a window of the PC: the Mac takes over when the mouse leaves that window.
    _dragging(source) {
        if (!source) {
            this._emit('Dragged', new GLib.Variant('(s)', ['']));
            return;
        }
        const type = Meta.SelectionType.SELECTION_DND, mimes = this._selection.get_mimetypes(type), out = {mimes};
        const wanted = ['text/uri-list', 'text/x-moz-url', 'text/plain;charset=utf-8', 'text/plain'].filter(m => mimes.includes(m));
        // A picture of a web page comes with its content.
        const picture = mimes.find(m => m.startsWith('application/octet-stream;name='));
        if (picture)
            wanted.push(picture);
        const next = () => {
            const mime = wanted.shift();
            if (!mime) {
                this._emit('Dragged', new GLib.Variant('(s)', [JSON.stringify(out)]));
                return;
            }
            const stream = Gio.MemoryOutputStream.new_resizable();
            this._selection?.transfer_async(type, mime, mime === picture ? 64 << 20 : 1 << 20, stream, null, (sel, res) => {
                try {
                    sel.transfer_finish(res);
                    stream.close(null);
                    if (mime === picture) {
                        const name = decodeURIComponent(mime.split('name=')[1].replace(/^"|"$/g, '')).replaceAll('/', '-') || 'image';
                        const dir = GLib.build_filenamev([GLib.get_user_cache_dir(), 'tuxlight', 'vers-le-mac', GLib.uuid_string_random()]);
                        GLib.mkdir_with_parents(dir, 0o700);
                        out.file = GLib.build_filenamev([dir, name]);
                        GLib.file_set_contents(out.file, stream.steal_as_bytes().toArray());
                    } else {
                        const b = stream.steal_as_bytes().toArray();
                        out[mime] = new TextDecoder(b[1] === 0 ? 'utf-16' : 'utf-8').decode(b);   // Firefox writes addresses in UTF-16
                    }
                } catch (e) {
                    console.debug(`Tuxlight: dragged ${mime}: ${e}`);
                }
                next();
            });
        };
        next();
    }

    // Told its size, the app says it again itself. Once per window: one that does not listen would be asked forever.
    _heal(w, width, height) {
        if (this._healed.has(w))
            return;
        this._healed.add(w);
        GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, () => {
            if (this._windows?.has(w))
                this.Resize(w.get_id(), width, height);
            return GLib.SOURCE_REMOVE;
        });
    }

    // GNOME may film a window just before its new content is in place, and not again until something moves in it.
    _refilm(w) {
        if (!this._clients.size)
            return;
        clearTimeout(this._films.get(w));
        const again = delay => this._films.set(w, setTimeout(() => {
            this._films.delete(w);
            if (this._windows.has(w))
                w.get_compositor_private()?.emit('damaged');
            if (delay < 100)
                again(200);
        }, delay));
        again(50);
    }

    _emit(name, variant) {
        this._dbus?.emit_signal(name, variant);
    }

    // Coalesce bursts (a resize fires several signals) without waiting for a frame.
    _changed() {
        if (this._idle)
            return;
        this._idle = GLib.idle_add(GLib.PRIORITY_HIGH, () => {
            this._idle = 0;
            const [json, margins] = this._snapshot();
            // Texts of a system dialog change without any signal (wrong password...): look again while one is open.
            if (this._areas.size && !this._poll) {
                this._poll = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 300, () => {
                    this._changed();
                    if (this._areas.size)
                        return GLib.SOURCE_CONTINUE;
                    this._poll = 0;
                    return GLib.SOURCE_REMOVE;
                });
            }
            const key = json + JSON.stringify(margins);
            if (key !== this._last) {
                this._last = key;
                this._emit('Changed', new GLib.Variant('(sa(tiiiii))', [json, margins]));
            }
            return GLib.SOURCE_REMOVE;
        });
    }

    // Some titles never stop changing (a spinner, a counter, the time of a player), and each list goes whole to every Mac app:
    // four a second at most, after two that leave at once (a page that loads). Anything else that changes takes the titles along.
    _retitled() {
        if (this._late)
            return;
        const now = GLib.get_monotonic_time() / 1000, wait = Math.ceil(this._titled + 250 - now);
        if (wait <= 0) {
            this._titled = Math.max(this._titled + 250, now - 250);
            this._changed();
        } else {
            this._late = setTimeout(() => {
                this._late = null;
                this._retitled();
            }, wait);
        }
    }

    _snapshot() {
        const tracker = Shell.WindowTracker.get_default();
        const list = [], margins = [];
        for (const w of this._windows.keys()) {
            const f = frameOf(w), b = w.get_buffer_rect();
            if (f.width <= 0 || f.height <= 0 || w.get_wm_class() === DRAG)
                continue;
            if (w.get_frame_rect().width <= 0 && !w.minimized)
                this._heal(w, f.width, f.height);
            const app = tracker.get_window_app(w), full = w.get_maximized() === Meta.MaximizeFlags.BOTH;
            if (!full && !w.is_fullscreen()) {
                this._setBig(w, false);  // the app or GNOME took it out of the maximized state
                const [sw, sh] = this._shadows.get(w) ?? [0, 0];  // none for a moment after leaving the maximized state
                this._shadows.set(w, [Math.max(sw, b.width - f.width), Math.max(sh, b.height - f.height)]);
            }
            // Where a GTK program offers what its menus do: see burger.rs.
            const bus = w.gtk_unique_bus_name, at = w.gtk_window_object_path;
            list.push({
                id: w.get_id(), title: w.get_title() ?? '',
                app: app?.get_name() ?? w.get_wm_class() ?? '',
                appId: app?.get_id() ?? w.get_wm_class() ?? '',
                pid: w.get_pid(), kind: KINDS[w.get_window_type()] ?? 'normal', wmClass: w.get_wm_class() ?? '',
                popup: POPUPS.includes(w.get_window_type()),
                parent: w.get_transient_for()?.get_id() ?? 0,
                x: f.x, y: f.y, w: f.width, h: f.height,
                resizable: w.resizeable, minimized: w.minimized,
                maximized: full && !this._big.has(w), big: this._big.has(w), focus: w.has_focus(), full: w.is_fullscreen(),
                gtk: bus && at ? [bus, w.gtk_application_object_path ?? '', at] : undefined,
            });
            margins.push([w.get_id(), f.x - b.x, f.y - b.y,
                b.x + b.width - f.x - f.width, b.y + b.height - f.y - f.height, w.get_pid()]);
        }
        for (const {id, title, x, y, w, h, radius, form} of this._dialogs()) {
            list.push({
                id, title, app: 'GNOME', appId: 'org.gnome.Shell', popup: false, dialog: true, radius, form, parent: 0,
                x, y, w, h, resizable: false, minimized: false, maximized: false, focus: true,
            });
            margins.push([id, x, y, w, h, 0]);  // the area itself
        }
        return [JSON.stringify(list), margins];
    }

    _find(id) {
        for (const w of this._windows.keys()) {
            if (w.get_id() === Number(id))
                return w;
        }
        return null;
    }

    ListAsync(_params, invocation) {
        invocation.return_value(new GLib.Variant('(sa(tiiiii))', this._snapshot()));
    }

    Activate(id) {
        const win = this._find(id);
        if (win)
            Main.activateWindow(win);  // also leaves the overview and switches workspace
    }

    // Above the others, without the keyboard: something is dragged over it.
    Raise(id) {   // 0: the one in use, once it is over
        const win = id ? this._find(id) : global.display.focus_window;
        if (win?.minimized)
            win.unminimize();
        win?.raise();
    }

    Close(id) {
        this._find(id)?.delete(global.get_current_time());
    }

    // Told to the Mac once the app has been asked: no new size soon after that means that it refuses.
    Resize(id, w, h) {
        const win = this._find(id);
        if (win?.resizeable && !win.is_fullscreen())  // allows_resize() says no to a maximized window
            this._resize(win, w, h);
        this._emit('Resized', new GLib.Variant('(t)', [Number(id)]));
    }

    _resize(win, w, h) {
        // The whole monitor, not the work area: the Mac's screen may be taller than what GNOME's bars leave.
        const area = global.display.get_monitor_geometry(win.get_monitor());
        w = Math.min(w, area.width);
        h = Math.min(h, area.height);
        // GNOME cannot capture more than a screenful, and that includes the shadow: a larger window would lose its
        // right and bottom edges. A maximized one has no shadow, so make the work area exactly the size we want.
        const [sw, sh] = this._shadows.get(win) ?? [0, 0];
        if (w + sw > area.width || h + sh > area.height) {
            const work = win.get_work_area_current_monitor();
            this._gap = [Math.max(0, area.x + area.width - work.x - w), Math.max(0, area.y + area.height - work.y - h)];
            this._setBig(win, true, area);
            if (win.get_maximized() !== Meta.MaximizeFlags.BOTH)
                win.maximize(Meta.MaximizeFlags.BOTH);
            this._changed();
            return;
        }
        this._setBig(win, false);
        if (win.get_maximized())
            win.unmaximize(Meta.MaximizeFlags.BOTH);
        // Keep it fully on the monitor, otherwise its menus would be squeezed.
        const f = frameOf(win);
        const x = Math.max(area.x, Math.min(f.x, area.x + area.width - w));
        const y = Math.max(area.y, Math.min(f.y, area.y + area.height - h));
        win.move_resize_frame(false, x, y, w, h);
    }

    // The work area of a big window ends right and bottom where the Mac window does.
    _setBig(win, on, area = null) {
        if (on)
            this._big.add(win);
        else if (!this._big.delete(win) || this._big.size)
            return;
        const [right, bottom] = on ? this._gap : [0, 0], [r, b] = this._struts;
        if (on) {
            r.set_position(area.x + area.width - right, area.y);
            b.set_position(area.x, area.y + area.height - bottom);
        }
        r.set_size(right, right ? area.height : 0);
        b.set_size(bottom ? area.width : 0, bottom);
    }

    Minimize(id, on) {
        const win = this._find(id);
        if (on)
            win?.minimize();
        else
            win?.unminimize();
    }

    Maximize(id, on) {
        const win = this._find(id);
        if (on)
            win?.maximize(Meta.MaximizeFlags.BOTH);
        else
            win?.unmaximize(Meta.MaximizeFlags.BOTH);
    }

    // A video, a presentation: the Mac shows them full screen too, and may be the one that ends it.
    Fullscreen(id, on) {
        const win = this._find(id);
        if (on)
            win?.make_fullscreen();
        else
            win?.unmake_fullscreen();
    }

    // Its last picture may be missing or an old one.
    Redraw(id) {
        const win = this._find(id);
        if (win)
            this._refilm(win);
    }

    // The mouse of the Mac is somewhere else: nothing stays lit under the pointer, and no tooltip comes up.
    Leave() {
        const {x, y, width, height} = Main.layoutManager.primaryMonitor, r = x + width - 1;
        const covered = (px, py) => [...this._windows.keys()].some(w => {
            const f = frameOf(w);
            return !w.minimized && px >= f.x && px < f.x + f.width && py >= f.y && py < f.y + f.height;
        });
        const p = [[r, y + Math.floor(height / 2)], [r, y + height - 1], [r, y + Math.floor(height / 4)]].find(q => !covered(...q));
        if (!p)
            return;
        this._pointer ??= Clutter.get_default_backend().get_default_seat().create_virtual_device(Clutter.InputDeviceType.POINTER_DEVICE);
        this._pointer.notify_absolute_motion(GLib.get_monotonic_time(), ...p);
    }

    // The Mac's own version of a system dialog was answered.
    Answer(id, values, button) {
        for (const [d, a] of this._areas) {
            if (a.id !== Number(id) || d.state !== 0)
                continue;
            const form = formOf(d.dialogLayout._dialog);
            form.filter(e => e.kind === 'entry').forEach((e, i) => e.actor.clutter_text.set_text(values[i] ?? ''));
            const b = form.filter(e => e.kind === 'button')[button];
            b?.actor.emit('clicked', 1);
        }
    }

    // Text no key gives (emoji, dictation, accents held down): straight to the focused field, like an input method.
    // Some apps (Edge, Electron) do not listen to it: those get it pasted, and the clipboard is put back.
    Type(text, paste) {
        if (Main.inputMethod.currentFocus) {
            Main.inputMethod.commit(text);
            return 'typed';
        }
        if (!paste)
            return '';
        const board = St.Clipboard.get_default(), type = St.ClipboardType.CLIPBOARD;
        board.get_text(type, (_b, old) => {
            board.set_text(type, text);
            this._seat ??= Clutter.get_default_backend().get_default_seat().create_virtual_device(Clutter.InputDeviceType.KEYBOARD_DEVICE);
            for (const [key, state] of [[29, 1], [47, 1], [47, 0], [29, 0]])
                this._seat.notify_key(GLib.get_monotonic_time(), key, state);
            if (old)
                setTimeout(() => board.get_text(type, (_c, now) => now === text && board.set_text(type, old)), 500);
        });
        return 'pasted';
    }

    SetClipboard(mime, data) {
        St.Clipboard.get_default().set_content(St.ClipboardType.CLIPBOARD, mime, new TextEncoder().encode(data));
    }

    Launch(id) {
        const app = Shell.AppSystem.get_default().lookup_app(id);
        if (app?.get_n_windows() && !app.can_open_new_window())
            app.activate();
        else
            app?.open_new_window(-1);
    }

    // Files with a program: started from here, its window may take the focus.
    Open(id, uris) {
        const app = Shell.AppSystem.get_default().lookup_app(id);
        try { return app?.app_info.launch_uris(uris, global.create_app_launch_context(0, -1)) ?? false; } catch (e) { logError(e); return false; }
    }

    Apps() {
        return JSON.stringify(Shell.AppSystem.get_default().get_installed().filter(i => i.should_show() && i.get_id() !== 'tuxlight-open.desktop')
            .map(i => ({id: i.get_id(), name: i.get_name(), icon: i.get_icon()?.to_string() ?? ''})));
    }

    // The same object as long as a window looks the same. While the overview is open GNOME draws a dimmed one less sharp.
    _look(w, actor, ...rects) {
        const shape = JSON.stringify([Main.overview.visible, rects.map(r => [r.x, r.y, r.width, r.height]), shapeOf(actor)]), old = this._looks.get(w);
        if (old?.shape === shape)
            return old;
        old?.over();
        const id = actor.connect('damaged', () => look.over());
        const look = {shape, over: () => {
            actor.disconnect(id);
            this._looks.delete(w);
        }};
        this._looks.set(w, look);
        return look;
    }

    // The looks this program has a picture of. The Mac throws away the one of a window that leaves its list for a moment, and
    // does not say so: forgotten after 10 s without a question, so when the launcher opens again, and every 30 s while it stays.
    _given(who) {
        const now = GLib.get_monotonic_time() / 1e6;
        this._askers.forEach((a, k) => (now - a.last > 10 || now - a.first > 30) && this._askers.delete(k));
        const asker = this._askers.get(who) ?? {first: now, has: new WeakSet()};
        asker.last = now;
        this._askers.set(who, asker);
        return asker.has;
    }

    // What a window looks like now, without its shadow, minimized or not. Empty when GNOME has no picture of it, or when the
    // one who asks has it already: the launcher wants all of them every 3 s, and a full-size PNG of each is a lot of work.
    async PreviewAsync([id], invocation) {
        let bytes = new Uint8Array();
        try {
            const w = this._find(id), f = frameOf(w), b = w.get_buffer_rect();
            const actor = w.get_compositor_private();
            if (w.minimized)
                actor.set_position(b.x, b.y);  // GNOME's animation leaves it where it ended; showing the window again resets it
            const look = this._look(w, actor, f, b), given = this._given(invocation.get_sender());
            if (given.has(look))
                return;
            const texture = actor.paint_to_content(null).get_texture();
            const k = texture.get_width() / b.width, stream = Gio.MemoryOutputStream.new_resizable();
            const [x, y] = [(f.x - b.x) * k, (f.y - b.y) * k].map(Math.round);
            await Shell.Screenshot.composite_to_stream(texture, x, y, Math.min(Math.round(f.width * k), texture.get_width() - x),
                Math.min(Math.round(f.height * k), texture.get_height() - y), 1, null, 0, 0, 1, stream);
            stream.close(null);
            bytes = stream.steal_as_bytes().toArray();
            given.add(look);
        } catch (e) {
            console.debug(`Tuxlight: no preview of ${id}: ${e}`);
        } finally {
            invocation.return_value(new GLib.Variant('(ay)', [bytes]));
        }
    }

    // While a Mac shows our windows, their buttons go to the left, where the Mac draws its own over them.
    // The user's setting comes back as soon as the last Mac is gone, whatever the way it left.
    ClientAsync([macButtons], invocation) {
        const who = invocation.get_sender();
        if (macButtons && !this._clients.has(who)) {
            this._clients.set(who, Gio.bus_watch_name(Gio.BusType.SESSION, who, Gio.BusNameWatcherFlags.NONE, null, () => this._leave(who)));
            this._applyButtons();
        } else if (!macButtons) {
            this._leave(who);
        }
        invocation.return_value(null);
    }

    _leave(who) {
        const watch = this._clients.get(who);
        if (!watch)
            return;
        Gio.bus_unwatch_name(watch);
        this._clients.delete(who);
        if (!this._clients.size)
            [...this._big].forEach(w => this._setBig(w, false));  // plain maximized windows again
        this._applyButtons();
    }

    _applyButtons() {
        const now = this._wm.get_string('button-layout');
        if (this._clients.size && now !== LAYOUT) {
            GLib.mkdir_with_parents(GLib.get_user_state_dir(), 0o700);
            GLib.file_set_contents(this._saved, now);
            this._wm.set_string('button-layout', LAYOUT);
            [...this._windows.keys()].forEach(w => this._refilm(w));
        } else if (!this._clients.size && GLib.file_test(this._saved, GLib.FileTest.EXISTS)) {
            const [, bytes] = GLib.file_get_contents(this._saved);
            if (now === LAYOUT)
                this._wm.set_string('button-layout', new TextDecoder().decode(bytes));
            GLib.unlink(this._saved);
        }
    }
}
