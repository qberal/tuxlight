"""Drops of the Mac in apps of the PC, and what is dragged out of them (see run-headless.sh). Arguments: gtk, edge."""
import io, os, shutil, sys, tarfile, tempfile
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_host.py")).read(); exec(src[:src.index('\nopen(OUT')])
what = sys.argv[1:] or ["gtk", "edge"]; T = os.environ["T"]; HOME = os.path.expanduser("~")
os.makedirs(HOME + "/.cache/tuxlight", exist_ok=True); mine = HOME + f"/.cache/tuxlight/dépôt d'essai {what[0]}.txt"; open(mine, "w").write("x" * 1234); rel = os.path.relpath(mine, HOME)
# Dragged with it: a folder and a file from elsewhere, taken from where they are, one that nobody may read, one already gone, and one of /tmp, copied since a program may remove it.
far = tempfile.mkdtemp(dir="/var/tmp"); lot = f"{far}/clé d'essai"; os.makedirs(lot + "/dedans/plus loin"); open(lot + "/dedans/plus loin/été.txt", "w").write("e" * 40); film = f"{far}/un film.txt"; open(film, "w").write("f" * 300); shut = f"{far}/fermé.txt"; open(shut, "w").close(); os.chmod(shut, 0)
passes = T + "/de passage.txt"; open(passes, "w").write("p" * 26); os.environ["TL_GIVE"] = "|".join([mine, lot, film, shut, far + "/parti.txt", passes])
LOG = OUT + f"/drag-{what[0]}.log"; open(LOG, "w").close(); src = src.replace("/host.log", f"/drag-{what[0]}.log"); exec(src[src.index("class Host"):src.index("fails = 0")]); h = Host(TL_TRACE="1"); h.wait(lambda: h.hello)
win = lambda word: next((w for w in h.windows if word in w["title"] and not w["popup"]), None)
def move(sid, x, y): h.send("M", sid, struct.pack("<ff", x, y))
def begin(w, sid, x, y, **what):
    move(sid, x, y); t = time.monotonic(); h.send("d", sid, b"\1" + json.dumps(what).encode()); return t
def told(key, since, sec=2, only=None): return h.wait(lambda: next(((t, o["drag"][key]) for t, o in h.said if t >= since and "drag" in o and key in o["drag"] and only in (None, o["drag"][key])), None), sec)
def wants(since, sec=1.5): return told("wanted", since, sec, True)
def over(sid, x, y, n=8):
    for i in range(n): move(sid, x + i % 3, y + i); time.sleep(.016)
def end(w):
    w2 = h.wait(lambda: not [x for x in h.windows if "Tuxlight.Drag" in x["appId"]]); return bool(w2)

if "gtk" in what:
    app = subprocess.Popen(["gjs", ROOT + "/tests/drops.js"], stderr=subprocess.DEVNULL)
    w = h.wait(lambda: win("Depots"), 8); check("fenetre", bool(w)); time.sleep(.5); h.send("O", 1, struct.pack("<Q", w["id"])); h.wait(lambda: h.frames.get(1)); h.send("F", 1); time.sleep(.3)
    W, H = w["w"], w["h"]
    for name, x, y in (("premier", .75, .5), ("second", .6, .7)):
        t = begin(w, 1, W * x, H * y, paths=[rel]); s = told("started", t); check(f"{name} : le glisser part", bool(s), s and f"{(s[0] - t) * 1000:.0f} ms")
        over(1, W * x, H * y); a = wants(t); check("l'app en veut", bool(a and a[1]), a and f"{(a[0] - t) * 1000:.0f} ms"); check("survol vu", bool(h.wait(lambda: win("Depots survol"), 1)), win("Depots") and win("Depots")["title"])
        t2 = time.monotonic(); h.send("d", 1, b"\2"); r = h.wait(lambda: win("Depots recu"), 3); check("recu au bon endroit", bool(r and f"{mine}:1234 en" in r["title"]), r and (r["title"], f"{(time.monotonic() - t2) * 1000:.0f} ms", "vise", round(W * (x - .5)), round(H * y)))
        o = told("over", t2); check("fini", bool(o and o[1]), o); check("aucune fenetre a nous dans la liste", end(w)); time.sleep(.3)
    t = begin(w, 1, W * .2, H * .5, paths=[rel]); told("started", t); over(1, W * .2, H * .5); a = wants(t, .5); check("a gauche, l'app n'en veut pas", not (a and a[1]), a)
    t2 = time.monotonic(); h.send("d", 1, b"\2"); o = told("over", t2); check("refuse", bool(o and not o[1]), o); time.sleep(.3)
    t = begin(w, 1, W * .75, H * .5, paths=[rel]); told("started", t); over(1, W * .75, H * .5); wants(t); n = win("Depots")["title"]; h.send("d", 1, b"\0"); check("abandonne", bool(h.wait(lambda: win("Depots parti"), 2)), (n, win("Depots")["title"])); time.sleep(.3)
    # A file that arrives while the mouse is over the window.
    t = begin(w, 1, W * .75, H * .5, names=["essai de dépôt.txt"], moves=True); told("started", t); over(1, W * .75, H * .5); wants(t)
    down = subprocess.run(["xdg-user-dir", "DOWNLOAD"], capture_output=True, text=True).stdout.strip(); print("     dossier", down)
    os.makedirs(T + "/src", exist_ok=True); open(T + "/src/essai de dépôt.txt", "w").write("y" * 77); tar = subprocess.run(["tar", "-C", T + "/src", "-c", "essai de dépôt.txt"], capture_output=True).stdout; got = json.loads(subprocess.run([ROOT + "/linux/target/release/tuxlight", "receive"], input=tar, capture_output=True).stdout)
    h.send("d", 1, b"\2"); r = h.wait(lambda: win("Depots recu"), 3); check("envoye pendant le survol", bool(r and f"{got[0]}:77 en" in r["title"]), (got, r and r["title"])); os.path.exists(got[0]) and os.remove(got[0]); time.sleep(.3)
    # The mouse lets go before the app has answered, or before anything has started; and what lands after an upload.
    for name, wait, more in (("lache aussitot", 0, {}), ("lache a 30 ms", .03, {}), ("depose apres un envoi", None, dict(lands=True))):
        t = begin(w, 1, W * .75, H * .5, paths=[rel], **more)
        if wait is not None: time.sleep(wait); h.send("d", 1, b"\2")
        o = told("over", t); r = h.wait(lambda: win("Depots recu"), 1); check(name, bool(o and o[1] and r), (o and f"{(o[0] - t) * 1000:.0f} ms", win("Depots")["title"])); time.sleep(.3)
    t = begin(w, 1, W * .2, H * .5, paths=[rel], lands=True); o = told("over", t); check("depose ou l'app n'en veut pas", bool(o and not o[1]), o and f"{(o[0] - t) * 1000:.0f} ms"); time.sleep(.2)
    t = begin(w, 1, W * .75, H * .5, paths=[rel])   # the mouse runs away while it starts
    for k in range(20): move(1, W * .75 - 6 * k, H * .5); time.sleep(.004)
    a = told("started", t); check("la souris court", bool(a), a and f"{(a[0] - t) * 1000:.0f} ms"); move(1, W * .75, H * .5); check("toujours voulu", bool(wants(t))); h.send("d", 1, b"\2"); check("depose", bool(h.wait(lambda: win("Depots recu"), 2))); time.sleep(.3)
    # A file that is only lent to the Mac (files.rs) is never moved, whatever comes with it.
    lent = "/var/tmp/tuxlight-essai-film"; d = HOME + "/.cache/tuxlight/vers-le-mac/essai"; open(lent, "w").write("z" * 88); os.makedirs(d, exist_ok=True); os.path.lexists(d + "/film") or os.symlink("tuxlight:" + lent, d + "/film")
    for name, more in (("a deplacer", []), ("prete, a copier seulement", [os.path.relpath(d, HOME) + "/film"])):
        t = begin(w, 1, W * .75, H * .5, paths=[rel, *more], moves=True); told("started", t); over(1, W * .75, H * .5); wants(t); h.send("d", 1, b"\2"); good = lambda: (r := win("Depots recu")) and (f"{lent}:88" in r["title"]) == bool(more) and r["title"].endswith("deplacable") == (not more); check(name, bool(h.wait(good, 3)), win("Depots")["title"]); time.sleep(.3)
    os.remove(d + "/film"); os.rmdir(d); os.remove(lent)
    def pull(sid, x, y, dx, dy):
        t = time.monotonic(); move(sid, x, y); time.sleep(.08); h.send("B", 0, struct.pack("<IB", 0x110, 1)); time.sleep(.05)
        for k in range(1, 15): move(sid, x + dx * k / 14, y + dy * k / 14); time.sleep(.016)
        return t, h.wait(lambda: next((o["dragged"] for s, o in h.said if s >= t and o.get("dragged")), None), 2)
    def taken(sid): h.send("d", sid, b"\3"); time.sleep(.35)
    out = T + "/hors du dossier.txt"; open(out, "w").write("z" * 55)
    for name, y in (("fichier", .25), ("texte", .75)):   # out of the PC
        t, d = pull(1, W * .25, H * y, 56, 0); check(f"{name} pris dans l'app", bool(d and (d["files"][:-1] == [rel, lot + "/", film] if name == "fichier" else d["text"] == "bonjour du PC")), d); taken(1); check("repris par le Mac", bool(win("Depots annule")), win("Depots")["title"])
        if name == "fichier": check("la taille", d["size"] == 1234 + 40 + 300 + 26, d["size"]); gave = d["files"]
    # What the Mac fetches meanwhile: files and folders, two with the same name, and one that is no longer there.
    os.makedirs(T + "/lot/dossier é/dedans", exist_ok=True); open(T + "/lot/dossier é/dedans/x.txt", "w").write("x" * 9); os.path.lexists(T + "/lot/dossier é/lien") or os.symlink("nulle part", T + "/lot/dossier é/lien"); os.makedirs(T + "/lot/autre", exist_ok=True); open(T + "/lot/autre/hors du dossier.txt", "w").write("autre")
    ask = lambda *l: subprocess.run([ROOT + "/linux/target/release/tuxlight", "send"], input=json.dumps(l).encode(), capture_output=True)
    r = ask(rel, T + "/lot/dossier é/", out, T + "/lot/autre/hors du dossier.txt"); names = sorted(tarfile.open(fileobj=io.BytesIO(r.stdout)).getnames()); check("envoi vers le Mac", r.returncode == 0 and names == sorted(["0/" + os.path.basename(rel), "1/dossier é", "1/dossier é/dedans", "1/dossier é/dedans/x.txt", "1/dossier é/lien", "2/hors du dossier.txt", "3/hors du dossier.txt"]), (r.returncode, names, r.stderr[-200:]))
    os.remove(passes); r = ask(*gave); tar = tarfile.open(fileobj=io.BytesIO(r.stdout)); sizes = {m.name: m.size for m in tar if m.isfile()}
    check("ce qui a ete pris arrive entier", r.returncode == 0 and sizes == {"0/" + os.path.basename(rel): 1234, "1/clé d'essai/dedans/plus loin/été.txt": 40, "2/un film.txt": 300, "3/de passage.txt": 26}, (r.returncode, sizes, r.stderr[-200:]))
    r = ask(rel, "n'existe pas"); check("un fichier manque : c'est dit", r.returncode != 0, r.returncode)
    app.terminate()
if "edge" in what:
    page = """data:text/html,<title>Zone</title><body style='margin:0;font:16px sans-serif'><div id=z style='margin:200px 0 0 300px;width:300px;height:200px;background:%23cde'>ici</div><p style='margin:15px 20px'><a href='https://exemple.test/page'>un lien a prendre</a><p style='margin:20px 300px'><canvas id=c width=80 height=50 hidden></canvas><img id=i alt=photo><script>
c.getContext('2d').fillRect(0,0,80,50);i.src=c.toDataURL();z.ondragover=e=>{e.preventDefault();document.title='Zone survol '+e.dataTransfer.types.join('+')};z.ondragleave=e=>{document.title='Zone partie'};z.ondrop=e=>{e.preventDefault();let f=e.dataTransfer.files[0],p=e.offsetX+','+e.offsetY;if(f)f.text().then(t=>document.title='Zone recu '+f.name+' '+t.length+' en '+p);else document.title='Zone recu texte '+e.dataTransfer.getData('text')}</script>"""
    app = subprocess.Popen(["microsoft-edge", f"--user-data-dir={T}/edge", "--no-first-run", "--no-default-browser-check", "--password-store=basic", "--ozone-platform=wayland", "--app=" + page.replace("\n", "")], stderr=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
    w = h.wait(lambda: win("Zone"), 15); check("Edge", bool(w), w and (w["w"], w["h"])); time.sleep(1.5); w = win("Zone"); h.send("O", 2, struct.pack("<Q", w["id"])); h.wait(lambda: h.frames.get(2)); h.send("F", 2); time.sleep(.4)
    bar = 40; X, Y = 450, bar + 300
    for name, load in (("fichier", dict(paths=[rel])), ("fichier encore", dict(paths=[rel])), ("texte", dict(text="bonjour du Mac"))):
        t = begin(w, 2, X, Y, **load); s = told("started", t); check(f"{name} : le glisser part", bool(s), s and f"{(s[0] - t) * 1000:.0f} ms"); over(2, X, Y, 12); a = wants(t); check("la page en veut", bool(a and a[1]), a and f"{(a[0] - t) * 1000:.0f} ms"); print("     titre", win("Zone") and win("Zone")["title"])
        t2 = time.monotonic(); h.send("d", 2, b"\2"); r = h.wait(lambda: win("Zone recu"), 3); check("recu", bool(r and ("1234 en" in r["title"] or "bonjour du Mac" in r["title"])), r and (r["title"], f"{(time.monotonic() - t2) * 1000:.0f} ms")); o = told("over", t2); check("fini", bool(o and o[1]), o); time.sleep(.5)
    t = begin(w, 2, 100, Y, paths=[rel]); told("started", t); over(2, 100, Y); a = wants(t, .5); print("     a cote de la zone, voulu :", a and a[1]); h.send("d", 2, b"\0"); time.sleep(.4); check("rien d'ouvert a cote", bool(win("Zone")), [w["title"] for w in h.windows])
    def pull(sid, x, y, dx, dy):
        t = time.monotonic(); move(sid, x, y); time.sleep(.08); h.send("B", 0, struct.pack("<IB", 0x110, 1)); time.sleep(.05)
        for k in range(1, 15): move(sid, x + dx * k / 14, y + dy * k / 14); time.sleep(.016)
        return t, h.wait(lambda: next((o["dragged"] for s, o in h.said if s >= t and o.get("dragged")), None), 2)
    for name, x, y in (("lien", 40, 447), ("image", 330, 500)):
        t, d = pull(2, x, y, 90, 30); print("    ", name, d); ok = d and (d["urls"] == ["https://exemple.test/page"] if name == "lien" else d["files"]); check(f"{name} pris dans Edge", bool(ok))
        if d and d["files"]: f = HOME + "/" + d["files"][0]; print("    ", f, open(f, "rb").read(4), os.path.getsize(f))
        h.send("d", 2, b"\3"); time.sleep(.4)
    check("Edge intact", bool(win("Zone")), [w["title"] for w in h.windows])
    app.terminate(); time.sleep(.4); app.kill()
h.close(); os.remove(mine); shutil.rmtree(far); print("--- journal"); print("\n".join([l[:400] for l in open(OUT + f"/drag-{what[0]}.log") if not __import__("re").search("crop | sent |repeat| list ", l)][-45:])); sys.exit(1 if fails else 0)
