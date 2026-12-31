#!/bin/bash
# Mac app against a password question of GNOME itself: wrong, then right; and one closed on the PC.
cd "$(dirname "$0")/.."; export TLT_HIDE='video|send |helper|title bar|decoder|read '
TLT_REMOTE='exec ~/src/tuxlight/tests/join.sh' tests/e2e.sh start - Edge | grep -E "shown" || { echo "pas de fenetre"; exit 1; }
ask() { tests/pc.sh <<'P'
cat > out/ask.js <<'J'
import('resource:///org/gnome/shell/ui/modalDialog.js').then(M => { const St = imports.gi.St, d = new M.ModalDialog(), t = new St.Label({text: 'Authentification requise'}), u = new St.Label({text: 'Entrez le mot de passe du trousseau'}), p = new St.PasswordEntry({hint_text: 'Mot de passe', width: 300}); globalThis.reponse = 'rien'; globalThis.dlg = d;
 for (const x of [t, u, p]) d.contentLayout.add_child(x);
 d.setButtons([{label: 'Annuler', action: () => { globalThis.reponse = 'annule'; d.close(); }}, {label: 'Déverrouiller', default: true, action: () => { globalThis.reponse = p.text; if (p.text === 'bon') d.close(); else { p.text = ''; u.text = 'Ce mot de passe ne convient pas, essayez encore'; } }}]); d.open(); }); 1
J
tests/eval.sh "$(cat out/ask.js)" >/dev/null
P
}
r() { tests/pc.sh 'tests/eval.sh "globalThis.reponse"'; }
ask; sleep .8; tests/play.sh "press Déverrouiller faux" 1.2; r; tests/play.sh "press Déverrouiller bon" 1; r
ask; sleep .8; tests/pc.sh 'tests/eval.sh "globalThis.dlg.close(); 1"' >/dev/null; tests/play.sh "press Annuler" .6; grep -c "dialog shown" out/last/mac.log
