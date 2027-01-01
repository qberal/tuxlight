"""Files of the PC opened on the Mac, or not (see run-headless.sh)."""
import os, sys, signal
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_host.py")).read(); exec(src[:src.index('\nopen(OUT')])
T = os.environ["T"]; HOME = os.path.expanduser("~"); mine = HOME + "/.cache/tuxlight/essai ouvrir é.pdf"; os.makedirs(os.path.dirname(mine), exist_ok=True)
pdf = b"%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj\n3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF"
open(mine, "wb").write(pdf); out = T + "/dehors.pdf"; open(out, "wb").write(pdf); text = T + "/notes.txt"; open(text, "w").write("bonjour")
LOG = OUT + "/open.log"; open(LOG, "w").close(); src = src.replace("/host.log", "/open.log"); exec(src[src.index("class Host"):src.index("fails = 0")])
default = lambda kind: subprocess.run(["gio", "mime", kind], capture_output=True, text=True, env={**os.environ, "LC_ALL": "C"}).stdout.split("\n")[0].split(": ")[-1]
LIST = T + "/config/ubuntu-mimeapps.list"
# A program that is running all along, like Nautilus: it must notice both changes.
old = subprocess.Popen(["gjs", "-c", "const {Gio, GLib} = imports.gi; let l = ''; GLib.timeout_add(0, 50, () => { const n = Gio.AppInfo.get_default_for_type('application/pdf', false)?.get_id(); if (n !== l) print(l = n); return true; }); new GLib.MainLoop(null, false).run()"], stdout=subprocess.PIPE, text=True, bufsize=1)
seen = []; threading.Thread(target=lambda: [seen.append(l.strip()) for l in old.stdout], daemon=True).start()
h = Host(TL_TRACE="1"); h.wait(lambda: h.hello); h.wait(lambda: any("ready" in o for _, o in h.said))
print("avant", default("application/pdf"), default("text/plain")); usual = default("application/pdf")
tell = lambda **o: h.send("J", 0, json.dumps(o).encode())
PDF = "application/pdf"; OURS = "tuxlight-open.desktop"; time.sleep(.5)
tell(openers=[PDF, "x-scheme-handler/https"], offers=True); check("la liste arrive", bool(h.wait(lambda: os.path.exists(LIST), 2)), os.path.exists(LIST) and open(LIST).read().count(OURS))
check("PDF pour nous", default(PDF) == OURS, default(PDF)); check("le texte reste au PC", default("text/plain") == "org.gnome.TextEditor.desktop", default("text/plain"))
check("un programme deja ouvert l'a vu", bool(h.wait(lambda: OURS in seen, 3)), seen)
def ask(what, answer, **more):
    t = time.monotonic(); p = subprocess.Popen(["gio", "open", *what] if not more.get("launch") else [ROOT + "/linux/target/release/tuxlight", "open", *what], stderr=subprocess.DEVNULL)
    o = h.wait(lambda: next((o["open"] for s, o in h.said if s >= t and "open" in o), None), 4); d = f"{(time.monotonic() - t) * 1000:.0f} ms"
    if o and answer is not None: time.sleep(more.get("think", 0)); tell(opened=o["key"], **answer)
    return o, d, p
win = lambda *w: next((x for x in h.windows if any(k.lower() in (x["title"] + x["appId"]).lower() for k in w) and not x["popup"]), None)
# A name in an old encoding, from an old archive or a USB stick, is no text: the Mac cannot be asked about it, it opens here.
old_name = os.fsencode(T) + b"/vieux \xe9t\xe9.txt"; open(old_name, "wb").write(b"bonjour"); address = "file://" + T + "/vieux%20%E9t%E9.txt"; there = lambda: win("vieux")
def gone(): w = there(); w and h.send("Q", 0, struct.pack("<Q", w["id"])); h.wait(lambda: not there(), 3); time.sleep(1)   # the editor is still leaving
for how, what in (("adresse", [address]), ("chemin", [old_name]), ("avec un autre", [mine, address])):
    o, d, p = ask(what, dict(pc=[]), launch=True); check(f"nom mal code ({how}) : ouvert ici", bool(h.wait(there, 8)), [w["title"] for w in h.windows]); check("  le Mac n'est interroge que sur le reste", (o and o["files"]) == ([{"path": ".cache/tuxlight/essai ouvrir é.pdf", "type": PDF}] if len(what) > 1 else None), o); check("  sans erreur", p.wait(10) == 0, p.returncode); gone()
o, d, p = ask([mine], dict(pc=[])); check("demande au Mac", bool(o and o["files"] == [{"path": ".cache/tuxlight/essai ouvrir é.pdf", "type": PDF}]), (o, d)); time.sleep(1.2); check("rien ne s'ouvre ici", not win("evince", "essai ouvrir"), [w["title"] for w in h.windows])
o, d, p = ask([out], dict(pc=[])); f = o and HOME + "/" + o["files"][0]["path"]; check("hors du dossier : une copie en lecture seule", bool(f and open(f, "rb").read() == pdf and os.stat(f).st_mode & 0o222 == 0), (f, d))
big = f"/var/tmp/tuxlight-essai-{os.getpid()}.pdf"; open(big, "wb").write(pdf); os.truncate(big, 3 << 30)   # elsewhere, neither home nor /tmp; takes no room
o, d, p = ask([big], dict(pc=[])); f = o and o["files"][0]["path"]; check("grand fichier d'un autre disque : pas de copie", bool(f and os.readlink(HOME + "/" + f) == "tuxlight:" + big), (f, d)); os.remove(big)
o, d, p = ask([mine], dict(pc=[0])); t = time.monotonic(); w = h.wait(lambda: win("evince", "essai ouvrir"), 8); check("le PC l'ouvre", bool(w), w and (w["title"], w["appId"], f"{(time.monotonic() - t) * 1000:.0f} ms")); check("devant", bool(h.wait(lambda: win("evince", "essai ouvrir")["focus"], 2)))
if w: h.send("Q", 0, struct.pack("<Q", w["id"])); h.wait(lambda: not win("evince", "essai ouvrir"), 3)
o, d, p = ask([mine, text], dict(pc=[1]), launch=True); check("deux fichiers, un ici", bool(o and len(o["files"]) == 2 and h.wait(lambda: win("notes.txt"), 8)), (o and [f["type"] for f in o["files"]], [w["title"] for w in h.windows])); check("pas l'autre", not win("evince", "essai ouvrir"))
o, d, p = ask(["https://exemple.test/a?b=c&d=e"], dict(pc=[])); check("lien", bool(o and o["urls"] == ["https://exemple.test/a?b=c&d=e"]), (o, d))
o, d, p = ask([mine], dict(wait=True)); time.sleep(6); check("attend que l'on choisisse", not win("evince", "essai ouvrir")); tell(opened=o["key"], pc=[0]); check("puis ouvre", bool(h.wait(lambda: win("evince", "essai ouvrir"), 8)))
w = win("evince", "essai ouvrir"); h.send("Q", 0, struct.pack("<Q", w["id"])) if w else None; h.wait(lambda: not win("evince", "essai ouvrir"), 3)
t = time.monotonic(); tell(openThere=[".cache/tuxlight/essai ouvrir é.pdf"]); check("envoye par le Mac, ouvert ici", bool(h.wait(lambda: win("evince", "essai ouvrir"), 8)), f"{(time.monotonic() - t) * 1000:.0f} ms")
tell(openers=[], offers=True); time.sleep(.6); check("tout au PC, le Mac reste propose", default(PDF) == usual and os.path.exists(T + "/data/applications/" + OURS)); tell(openers=[PDF], offers=True); time.sleep(.6)
# A second session takes over; the first one leaves without taking anything away.
one = h; h = Host(); h.wait(lambda: any("ready" in o for _, o in h.said)); tell(openers=[PDF], offers=True); time.sleep(.8); one.close(); time.sleep(.5); check("l'autre session garde la liste", default(PDF) == OURS); o, d, p = ask([out], dict(pc=[])); check("et repond", bool(o), d)
h.p.send_signal(signal.SIGKILL) if hasattr(h, "p") else None; time.sleep(.3); print("tue :", os.path.exists(LIST)); n = len(seen)
h = Host(); check("Evince est la", bool(h.wait(lambda: win("evince", "essai ouvrir")))); [h.send("Q", 0, struct.pack("<Q", w["id"])) for w in h.windows if "vince" in w["appId"]]; h.wait(lambda: not win("evince", "essai ouvrir"), 3)
check("fermé", not win("evince", "essai ouvrir")); t = time.monotonic(); subprocess.Popen(["gio", "open", mine]); check("sans Mac, comme avant", bool(h.wait(lambda: win("evince", "essai ouvrir"), 8)), f"{(time.monotonic() - t) * 1000:.0f} ms")
h.wait(lambda: any("ready" in o for _, o in h.said)); tell(openers=[PDF], offers=True); time.sleep(.5); h.close(); time.sleep(.6); check("tout est enleve", not os.path.exists(LIST) and not os.path.exists(T + "/data/applications/" + OURS) and default(PDF) == usual, default(PDF)); check("vu aussi", seen[-1:] == [usual], seen)
old.kill(); os.remove(mine); print("--- journal"); print("\n".join([l[:300].rstrip() for l in open(LOG) if not __import__("re").search("crop | sent |repeat| list |stream", l)][-25:])); sys.exit(1 if fails else 0)
