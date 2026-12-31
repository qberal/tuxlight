"""System dialogs of GNOME Shell are listed, recorded and usable, and never crash the shell (the pointer moves over them)."""
import sys, os
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_host.py")).read().replace('"/host.log"', '"/dialog.log"')
exec(src[:src.index('\nopen(OUT')])
def ev(js): return subprocess.run(["gdbus", "call", "--session", "-d", "org.gnome.Shell", "-o", "/org/gnome/Shell", "-m", "org.gnome.Shell.Eval", js], capture_output=True, text=True).stdout
h = Host(); h.wait(lambda: h.hello, 8); sid = 0; time.sleep(.5)
for turn in range(6):
    ev("Main.openRunDialog(); 1" if turn % 2 else """import('resource:///org/gnome/shell/ui/modalDialog.js').then(M => { const d = new M.ModalDialog(), St = imports.gi.St;
        d.contentLayout.add_child(new St.Label({text: 'Essai Tuxlight'})); d.contentLayout.add_child(new St.Entry({width: 300})); d.setInitialKeyFocus(d.contentLayout.get_last_child());
        d.setButtons([{label: 'Fermer', action: () => d.close()}]); d.open(); }); 1"""); d = h.wait(lambda: next((w for w in h.windows if w.get("dialog")), None))
    if turn == 0: check("boite annoncee", bool(d), d)
    if not d: check("boite annoncee, tour %d" % turn, False); break
    sid += 1; h.send("O", sid, struct.pack("<Q", d["id"])); f = h.wait(lambda: h.frames.get(sid))
    if not f: check("image, tour %d" % turn, False); break
    if turn == 0: check("image a la bonne taille", (f[0]["w"], f[0]["h"]) == (d["w"], d["h"]), (f[0]["w"], f[0]["h"])); time.sleep(.3); dump("dialog", h.frames[sid])
    n = len(h.frames[sid])
    for i in range(120): h.send("M", sid, struct.pack("<ff", (i * 37) % (d["w"] + 60) - 30, (i * 23) % (d["h"] + 60) - 30)); time.sleep(.008)   # in and out of the area
    for c in (30, 48): h.key(c); time.sleep(.05)
    h.wait(lambda: len(h.frames[sid]) > n); ok = len(h.frames[sid]) > n
    if turn == 0: check("la frappe change l'image", ok); check("pas de masque sans transparence", sid not in h.masks)
    if turn % 2: h.key(1)
    else: h.click(sid, d["w"] / 2, d["h"] - 20)
    gone = h.wait(lambda: not any(w.get("dialog") for w in h.windows))
    if turn < 2: check("fermee par " + ("Echap" if turn % 2 else "son bouton"), bool(gone))
    if not gone: h.key(1); time.sleep(.4)
    h.send("X", sid)
check("GNOME toujours en vie", "true" in ev("1") and h.p.poll() is None); h.close(); check("sortie propre", h.p.poll() == 0, h.p.poll()); sys.exit(1 if fails else 0)
