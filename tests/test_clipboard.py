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
p = several("text/plain;charset=utf-8::motdepasse", "x-kde-passwordManagerHint::secret"); g = fresh(2.5); check("mot de passe : reste sur le PC", g == [], g); p.wait(); g = fresh(.8); check("  aussi quand sa fenetre se ferme", g == [], g)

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

# A Mac that looks at the numbers: what is large is said before it comes, and may be overtaken (see clipboard.rs).
h.send("t", 0, b"\1\1"); time.sleep(.2); no = lambda n: struct.pack("<I", n)
coming = lambda n, *kinds: h.send("i", 0, no(n) + bytes(kinds)); come = lambda n, *p: h.send("T", 0, b"".join(p) + piece(8, no(n)))
copy(b"ancien"); g = fresh(); check("PC -> Mac : un mot, avec son numero", len(g) == 1 and g[0][1] == b"ancien" and len(g[0].get(8, b"")) == 4 and h.coming == [], (g, h.coming)); last = struct.unpack("<I", g[0].get(8, no(0)))[0]
k = len(h.copied); copy(png, "--type", "image/png"); g = fresh(6); check("PC -> Mac : une image, annoncee avant", h.coming == [(k, no(last + 1) + b"\3")] and g and g[0].get(8) == no(last + 1) and g[0][3] == png, (h.coming, k, last, [list(x) for x in g])); h.coming.clear()
copy(b"vieux"); fresh(); coming(1, 3); time.sleep(.3); t = time.monotonic(); q = paste(); dt = time.monotonic() - t; check("colle avant que l'image soit la : ce qui etait la, sans attendre", q == b"vieux" and dt < 1, (q, dt)); come(1, piece(3, png)); time.sleep(.3); check("  puis l'image", paste("-t", "image/png") == png)
coming(2, 3); come(3, piece(1, b"mot")); time.sleep(.3); q = paste(); come(2, piece(3, png)); time.sleep(.5); check("un mot copie apres l'image : il est la avant elle", q == b"mot", q); check("  et reste", paste() == b"mot", paste()[:40])
coming(4, 3); time.sleep(.3); copy(b"du PC"); g = fresh(); come(4, piece(3, png)); time.sleep(.5); check("copie sur le PC pendant qu'elle arrive : ca part au Mac", [x.get(1) for x in g] == [b"du PC"], g); check("  et reste", paste() == b"du PC", paste()[:40])
p = subprocess.Popen(["gjs", ROOT + "/tests/copy.js"], stderr=subprocess.DEVNULL); check("  fenetre sans champ de texte", bool(h.wait(lambda: any(w["title"] == "Copieur" and w["focus"] for w in h.windows), 4))); time.sleep(.2)   # pasted for real
coming(5, 1); time.sleep(.2); t = time.monotonic(); h.json(type="\U0001f600", paste=True); time.sleep(.2); q = paste(); dt = time.monotonic() - t; check("texte tape par collage pendant qu'un grand texte arrive : sans attendre", q == "\U0001f600".encode() and dt < 1, (q[:20], dt)); time.sleep(.8); come(5, piece(1, big)); g = fresh(1.2); check("  le Mac n'en voit rien, et le grand texte est la", g == [] and paste() == big, [list(x) for x in g]); p.wait()
for n in range(6, 16): coming(n, 1)
for n in range(6, 16): come(n, piece(1, b"%d" % n * 5000))
time.sleep(.6); check("dix grands textes a la suite : le dernier", paste() == b"15" * 5000, paste()[:20]); check("  sans echo", fresh(.5) == [])
coming(16, 1); h.send("i", 0, no(16)); time.sleep(.1); copy(b"apres"); g = fresh(); check("elle ne viendra pas, dit le Mac : la copie d'apres part", [x.get(1) for x in g] == [b"apres"], g)
come(20, piece(1, big)); coming(20, 1); time.sleep(.2); copy(b"de plus"); g = fresh(); check("elle arrive avant son annonce (un paquet perdu) : rien n'est en suspens", [x.get(1) for x in g] == [b"de plus"] and paste() == b"de plus", g)
coming(21, 1); time.sleep(.2); h.send("t", 0, b"\0\1"); h.send("t", 0, b"\1\1"); time.sleep(.2); come(21, piece(1, b"21" * 5000)); time.sleep(.3); check("arret et reprise pendant qu'elle arrive : elle est la", paste() == b"21" * 5000)
coming(22, 3); time.sleep(.3); fresh(.1); copy(b"au meme instant"); time.sleep(.02); come(22, piece(3, png)); g = fresh(); check("copie sur le PC juste avant qu'elle arrive : ca part au Mac", [x.get(1) for x in g] == [b"au meme instant"] and paste() == b"au meme instant", [list(x) for x in g])
p = several("text/plain;charset=utf-8::" + "s" * 9000, "x-kde-passwordManagerHint::secret"); g = fresh(1.5); check("mot de passe : pas meme annonce", g == [] and h.coming == [], h.coming); p.wait(); g = fresh(.8); check("  ni quand sa fenetre se ferme", g == [] and h.coming == [], h.coming)
h.send("t", 0, b"\1"); time.sleep(.2); copy(b"vieux Mac"); g = fresh(); check("un Mac sans numeros : comme avant", g == [{1: b"vieux Mac"}] and h.coming == [], g)
h.send("T", 0, piece(1, b"survit")); time.sleep(.5); h.close(); time.sleep(.5); check("reste colle apres le depart du Mac", paste() == b"survit", paste()); check("sortie propre", h.p.poll() == 0, h.p.poll())
app.terminate(); print(open(OUT + "/clipboard.log").read()[-900:]); sys.exit(1 if fails else 0)
