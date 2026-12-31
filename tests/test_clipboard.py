"""The clipboard through GNOME's remote desktop session, both ways."""
import os
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_host.py")).read(); src = src.replace('"/host.log"', '"/clipboard.log"'); exec(src[:src.index('\nopen(OUT')])
open(OUT + "/clipboard.log", "w").close()
app = subprocess.Popen(["gnome-text-editor", "--standalone"], stderr=subprocess.DEVNULL)   # as in real life, a window has the focus
copy = lambda data, *a: subprocess.run(["wl-copy", *a], input=data, timeout=5)
paste = lambda *a: subprocess.run(["timeout", "4", "wl-paste", "-n", *a], capture_output=True).stdout
piece = lambda k, d: struct.pack("<BI", k, len(d)) + d
h = Host(); h.wait(lambda: h.windows, 8); time.sleep(.5)
copy(b"avant"); time.sleep(.5); check("rien tant que le Mac ne demande pas", h.copied == [], h.copied)
h.send("t", 0, b"\1"); time.sleep(.3)

def fresh(sec=2, n=[0]):
    ok = h.wait(lambda: len(h.copied) > n[0], sec); got = h.copied[n[0]:]; n[0] = len(h.copied); return got if ok else []
t = time.monotonic(); copy("Été à l'œuvre 😀\n".encode()); g = fresh(); check("PC -> Mac : texte", g == [{1: "Été à l'œuvre 😀\n".encode()}], (g, f"{(time.monotonic() - t) * 1000:.0f} ms"))
png = b"\x89PNG\r\n\x1a\n" + os.urandom(6 << 20); t = time.monotonic(); copy(png, "--type", "image/png"); g = fresh(6); check("PC -> Mac : image de 6 Mio", len(g) == 1 and g[0].get(3) == png, f"{(time.monotonic() - t) * 1000:.0f} ms")
def several(*a):
    p = subprocess.Popen(["gjs", ROOT + "/tests/copy.js", *a], stderr=subprocess.DEVNULL); check("  fenetre qui copie", bool(h.wait(lambda: any(w["title"] == "Copieur" and w["focus"] for w in h.windows), 4))); time.sleep(.2); h.key(30); return p
p = several("text/plain;charset=utf-8::gras", "text/html::<b>gras</b>", "image/png::x"); g = fresh(4); check("PC -> Mac : texte + HTML", g == [{1: b"gras", 2: b"<b>gras</b>"}], g); p.wait()
p = several("text/plain;charset=utf-8::motdepasse", "x-kde-passwordManagerHint::secret"); g = fresh(2.5); check("mot de passe : reste sur le PC", g == [], g); p.wait(); fresh(.3)

h.send("T", 0, piece(1, "du Mac é".encode()) + piece(2, b"<i>du Mac</i>")); time.sleep(.3)
check("Mac -> PC : texte", paste() == "du Mac é".encode(), paste()); check("Mac -> PC : HTML", paste("-t", "text/html") == b"<i>du Mac</i>"); check("vieux types aussi", paste("-t", "UTF8_STRING") == "du Mac é".encode())
check("pas d'echo", fresh(.6) == [])
h.send("T", 0, piece(3, png)); time.sleep(.5); check("Mac -> PC : image de 6 Mio", paste("-t", "image/png") == png)
big = os.urandom(20 << 20).hex()[:30 << 20].encode(); h.send("T", 0, piece(1, big)); time.sleep(.5); check("Mac -> PC : texte de 30 Mio", paste() == big)
h.send("T", 0, piece(1, b"A")); time.sleep(.3); copy(b"A"); check("le meme texte ne revient pas", fresh(.6) == [])
h.send("T"); time.sleep(.1); copy(b"A"); check("sauf si le Mac a copie autre chose", fresh() == [{1: b"A"}])

copy(b"a garder"); fresh(); w = h.windows[0]; h.json(type="😀", paste=True); g = fresh(1.8); check("texte tape par collage : le Mac n'en voit rien", g == [] and paste() == b"a garder", (g, paste()))
h.send("t", 0, b"\0"); time.sleep(.2); copy(b"coupe"); check("arret", fresh(.6) == [])
h.send("t", 0, b"\1"); time.sleep(.2); copy(b"reprise"); check("reprise", fresh() == [{1: b"reprise"}])
h.send("T", 0, piece(1, b"survit")); time.sleep(.5); h.close(); time.sleep(.5); check("reste colle apres le depart du Mac", paste() == b"survit", paste()); check("sortie propre", h.p.poll() == 0, h.p.poll())
app.terminate(); print(open(OUT + "/clipboard.log").read()[-900:]); sys.exit(1 if fails else 0)
