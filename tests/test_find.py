"""Files of the PC by their name, for Spotlight (see run-headless.sh)."""
import os, sys
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_host.py")).read(); exec(src[:src.index('\nopen(OUT')])
LOG = OUT + "/find.log"; open(LOG, "w").close(); src = src.replace("/host.log", "/find.log"); exec(src[src.index("class Host"):src.index("fails = 0")])
HOME = os.path.expanduser("~"); D = HOME + "/Tuxlight essai trouver"; os.makedirs(D + "/Été", exist_ok=True)
for f in ["zyxvut un.txt", "Été/Zyxvut deux.pdf", ".zyxvut caché"]: open(D + "/" + f, "w").write("essai")
h = Host(); h.wait(lambda: h.hello); h.wait(lambda: any("ready" in o for _, o in h.said)); key = 0
def find(text):
    global key; key += 1; k = key; t = time.monotonic(); h.send("J", 0, json.dumps({"find": text, "key": k}).encode())
    o = h.wait(lambda: next((o for _, o in h.said if o.get("found") == k), None), 5); return (o or {}).get("files"), f"{(time.monotonic() - t) * 1000:.0f} ms"
try:
    f, d = find(""); check("les derniers utilises", f is not None and len(f) <= 20 and all(os.path.exists(HOME + "/" + x["path"]) for x in f), (len(f or []), d))
    f, d = find("zyxvut"); print("premiere recherche :", len(f or []), d)
    h.wait(lambda: "files in" in open(LOG).read(), 45); print([l.strip() for l in open(LOG) if "find:" in l])
    f, d = find("ZYXVUT"); check("tous, sans les caches", sorted(os.path.basename(x["path"]) for x in f) == ["Zyxvut deux.pdf", "zyxvut un.txt"], (f, d))
    f, d = find("ete zyx"); check("dossier et accents", [x["path"] for x in f] == ["Tuxlight essai trouver/Été/Zyxvut deux.pdf"], (f, d))
    f, d = find("tuxlight essai trouver"); check("un dossier", f and f[0] == {"path": "Tuxlight essai trouver", "dir": True}, d)
    f, d = find("e"); check("une seule lettre", len(f) == 20, d); f, d = find("rien de tel zzqqxx"); check("rien", f == [], d)
finally:
    for f in ["zyxvut un.txt", "Été/Zyxvut deux.pdf", ".zyxvut caché"]: os.remove(D + "/" + f)
    os.rmdir(D + "/Été"); os.rmdir(D)
h.close(); sys.exit(1 if fails else 0)
