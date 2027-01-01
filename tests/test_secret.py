"""What a password manager marks never goes to the Mac: not when it is copied, and not later either. When its window closes, GNOME
offers the text again, without the mark and in one type only; a text typed by pasting puts it back in the same way."""
import os
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_host.py")).read(); src = src.replace('"/host.log"', '"/secret.log"'); exec(src[:src.index('\nopen(OUT')])
open(OUT + "/secret.log", "w").close()
app = subprocess.Popen(["gnome-text-editor", "--standalone"], stderr=subprocess.DEVNULL)
paste = lambda *a: subprocess.run(["timeout", "4", "wl-paste", "-n", *a], capture_output=True).stdout
h = Host(); h.wait(lambda: h.windows, 8); time.sleep(.5); h.send("t", 0, b"\1\1"); time.sleep(.3)
MARK, UTF8 = "x-kde-passwordManagerHint::secret", "text/plain;charset=utf-8::"

def fresh(sec, n=[0]):
    h.wait(lambda: len(h.copied) > n[0], sec); time.sleep(.05); got = h.copied[n[0]:]; n[0] = len(h.copied); return [g.get(1, g.get(3)) for g in got]
def copier(*a):
    p = subprocess.Popen(["gjs", ROOT + "/tests/copy.js", *a], stderr=subprocess.DEVNULL)
    if not h.wait(lambda: any(w["title"] == "Copieur" and w["focus"] for w in h.windows), 5): check("  fenetre qui copie", False)
    time.sleep(.2); h.key(30); return p
def kept(name, word, *a, type=None, soon=None):
    """The copy, then the end of its window: nothing for the Mac, and the PC can still paste it, as without us."""
    p = copier(*a, MARK); p.wait(); g = fresh(.8); q = paste(*(["-t", type] if type else [])); check(name, g == [] and h.coming == [] and q in (word, soon), (g, h.coming, q[:30])); h.coming.clear()
def other(name, word):
    subprocess.run(["wl-copy"], input=word, timeout=5); g = fresh(2); check(name, g == [word], g)

kept("la fenetre se ferme", b"secret 1", "--close=600", UTF8 + "secret 1"); other("  la copie d'apres part", b"apres 1")
for ms in (0, 20, 60, 90): kept(f"elle se ferme {ms} ms apres", b"vite %d" % ms, f"--close={ms}", UTF8 + f"vite {ms}", soon=b"" if ms == 0 else None)   # so soon that GNOME may have nothing to keep
other("  la copie d'apres part", b"apres 2")
p = copier("--close=2500", UTF8 + "secret 2", MARK); time.sleep(.5); subprocess.run(["wl-copy", "--clear"], timeout=5); g = fresh(1); check("la copie est effacee", g == [] and paste() == b"", g); p.wait(); check("  puis la fenetre se ferme", fresh(.6) == [])
p = copier("--close=300", UTF8 + "un seul type"); p.wait(); g = fresh(1); check("un autre texte, dans un seul type aussi : il part", g == [b"un seul type"], g)
kept("avec des accents", "clé œ".encode(), "--close=600", "text/plain::clé œ", "UTF8_STRING::clé œ")
kept("un grand", b"s" * 9000, "--close=600", UTF8 + "s" * 9000)
kept("une image", b"pas un vrai png", "--close=600", "image/png::pas un vrai png", type="image/png")
other("  la copie d'apres part", b"apres 3")
p = copier("--close=4000", UTF8 + "secret 3", MARK); time.sleep(.5); h.json(type="\U0001f600", paste=True); time.sleep(.2); q = paste(); g = fresh(2.2); check("un texte tape par collage pendant qu'il est la", q == "\U0001f600".encode() and g == [] and paste() == b"secret 3", (q, g, paste())); p.wait(); g = fresh(.8); check("  puis la fenetre se ferme", g == [], g)
h.send("t", 0, b"\0\1"); time.sleep(.2); p = copier("--close=1200", UTF8 + "secret 4", MARK); time.sleep(.4); h.send("t", 0, b"\1\1"); p.wait(); g = fresh(.8); check("copie pendant que le partage est coupe", g == [] and paste() == b"secret 4", g)
other("le meme texte, copie ailleurs sans la marque : il part", b"secret 4")
h.close(); app.terminate(); print(open(OUT + "/secret.log").read()[-600:]); sys.exit(1 if fails else 0)
