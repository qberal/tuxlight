// "Demandeur": one window, three rows of questions, the answer goes to the title.
imports.gi.versions.Gtk = '4.0'; imports.gi.versions.Adw = '1';
const {Adw, Gtk, GLib} = imports.gi;
const app = new Adw.Application({application_id: 'io.github.qberal.Demandeur'});
app.connect('activate', () => {
    const w = new Adw.ApplicationWindow({application: app, title: 'Demandeur', default_width: 500, default_height: 400});
    const box = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL}), view = new Adw.ToolbarView({content: box});
    view.add_top_bar(new Adw.HeaderBar());
    const row = (label, f) => { const b = new Gtk.Button({label, vexpand: true}); b.connect('clicked', f); box.append(b); };
    row('dans la fenetre', () => {
        const d = new Adw.AlertDialog({heading: 'Supprimer le fichier ?', body: 'Il ne pourra pas être récupéré.'});
        d.add_response('non', 'Annuler'); d.add_response('oui', 'Supprimer'); d.set_response_appearance('oui', Adw.ResponseAppearance.DESTRUCTIVE); d.default_response = 'non'; d.close_response = 'non';
        d.connect('response', (_, r) => { w.title = `Demandeur interne=${r}`; }); d.present(w);
    });
    row('fenetre modale', () => {
        const d = new Gtk.AlertDialog({message: 'Quitter sans enregistrer ?', detail: 'Les changements seront perdus.', buttons: ['Annuler', 'Quitter'], modal: true, cancel_button: 0, default_button: 1});
        d.choose(w, null, (s, r) => { let n = '?'; try { n = s.choose_finish(r); } catch (e) { n = 'fermee'; } w.title = `Demandeur modale=${n}`; });
    });
    row('mot de passe', () => {
        const d = new Gtk.Window({title: 'Déverrouiller', transient_for: w, modal: true, resizable: false}), v = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL, spacing: 12, margin_top: 20, margin_bottom: 20, margin_start: 20, margin_end: 20});
        const e = new Gtk.PasswordEntry({show_peek_icon: false}), h = new Gtk.Box({spacing: 8}), ok = new Gtk.Button({label: 'Déverrouiller'}), no = new Gtk.Button({label: 'Annuler'});
        v.append(new Gtk.Label({label: 'Saisissez le mot de passe du coffre'})); v.append(e); h.append(no); h.append(ok); v.append(h); d.set_child(v);
        no.connect('clicked', () => { w.title = 'Demandeur mdp=annule'; d.close(); });
        ok.connect('clicked', () => { w.title = `Demandeur mdp=${e.text}`; d.close(); }); d.present();
    });
    w.content = view; w.present();
});
app.run([]);
