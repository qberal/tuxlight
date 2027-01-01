"""The archives of dots.sh and what must come out of them. usage: dots.py make|check <folder>"""
import io, itertools, os, subprocess, sys, tarfile, unicodedata
what, D = sys.argv[1:]; T = 1000000000; mac = lambda *a: subprocess.run(a, check=True, capture_output=True, text=True).stdout

def genuine(name, folder=False):
    """(content, what the tar of macOS writes beside it), for something with an attribute, and a resource fork if it is a file"""
    p = f"{D}/g/{name}"; os.makedirs(p if folder else D + "/g", exist_ok=True)
    if not folder: open(p, "w").write("content of " + name); open(p + "/..namedfork/rsrc", "w").write("fork of " + name)
    mac("xattr", "-w", "user.mark", "mark of " + name, p); t = tarfile.open(fileobj=io.BytesIO(subprocess.run(["/usr/bin/tar", "-C", D + "/g", "-cf", "-", name], check=True, capture_output=True).stdout))
    return b"content of " + name.encode(), next(t.extractfile(m).read() for m in t if m.name.startswith("._"))
A, a = genuine("a"); B, b = genuine("b"); C, c = genuine("c"); E, e = genuine("été"); _, d = genuine("d", True); N = b"just some notes\n"; DIR = None
# name -> what is in the folder, in the order of the archive: (name, content, mode); what must be there: name -> (content, name of its mark)
one = {"a": (A, "a")}; both = {"a": (A, ""), "._a": "same"}; wrong = a[:26] + b"\xff" * 200
cases = {
    "apres": ([("a", A), ("._a", a)], one), "avant": ([("._a", a), ("a", A)], one), "lecture seule, apres": ([("a", A, 0o444), ("._a", a, 0o444)], one), "lecture seule, avant": ([("._a", a, 0o444), ("a", A, 0o444)], one),
    "pas un vrai, apres": ([("a", A), ("._a", N)], both), "pas un vrai, avant": ([("._a", N), ("a", A)], both), "vide, apres": ([("a", A), ("._a", b"")], both), "vide, avant": ([("._a", b""), ("a", A)], both),
    "coupe, apres": ([("a", A), ("._a", a[:100])], both), "coupe, avant": ([("._a", a[:100]), ("a", A)], both), "coupe tres court, apres": ([("a", A), ("._a", a[:20])], both), "abime, apres": ([("a", A), ("._a", wrong)], both), "abime, avant": ([("._a", wrong), ("a", A)], both),
    "sans son fichier": ([("._a", a)], {"._a": "same"}), "sans son fichier, puis un autre": ([("._a", a), ("b", B)], {"._a": "same", "b": (B, "")}), "un vrai fichier": ([("._notes", N), ("b", B)], {"._notes": "same", "b": (B, "")}), "un vrai fichier, a la fin": ([("b", B), ("._notes", N)], {"._notes": "same", "b": (B, "")}),
    "dossier, apres": ([("d", DIR), ("d/b", B), ("._d", d)], {"d": (DIR, "d"), "d/b": (B, "")}), "dossier, avant": ([("._d", d), ("d", DIR), ("d/b", B)], {"d": (DIR, "d"), "d/b": (B, "")}), "un dossier ._d": ([("d", DIR), ("._d", DIR), ("._d/b", B), ("._d/._b", b)], {"d": (DIR, ""), "._d": (DIR, ""), "._d/b": (B, "b")}),
    "sous-dossiers": ([("d", DIR), ("d/d", DIR), ("d/d/._b", b), ("d/._a", a), ("d/d/b", B), ("d/a", A), ("._a", N)], {"d": (DIR, ""), "d/d": (DIR, ""), "d/d/b": (B, "b"), "d/a": (A, "a"), "._a": "same"}),
    "accents": ([("._été", e), ("été", E), ("d", DIR), ("d/été", E), ("d/._été", e)], {"été": (E, "été"), "d": (DIR, ""), "d/été": (E, "été")}), "accents, l'autre facon": ([("._" + unicodedata.normalize("NFD", "été"), e), ("été", E)], {"été": (E, "été")}),
    "DS_Store": ([(".DS_Store", N), ("a", A), ("._.DS_Store", N)], {".DS_Store": "same", "a": (A, ""), "._.DS_Store": "same"}), "un lien": ([("._l", a), ("l", "->a"), ("a", A)], {"._l": "same", "l": ("->a", ""), "a": (A, "")}), "un lien, apres": ([("l", "->a"), ("._l", a), ("a", A)], {"._l": "same", "l": ("->a", "a"), "a": (A, "")}), "dossier en lecture seule": ([("d", DIR, 0o555), ("d/._a", a), ("d/a", A), ("d/b", B), ("d/._b", b)], {"d": (DIR, ""), "d/a": (A, "a"), "d/b": (B, "b")}),
    # the Mac cannot hold that name: one file is missing, whatever it is called
    "nom impossible": ([("a", A), ("\udcff: Failed to restore metadata", B)], None), "nomme ._": ([("._", a), ("b", B)], {"._": "same", "b": (B, "")}),
}
orders = {f"ordre {n}": ([x for x in o], {"a": (A, "a"), "b": (B, "b"), "c": (C, "c")}) for n, o in enumerate(itertools.permutations([("a", A), ("b", B), ("c", C), ("._a", a), ("._b", b), ("._c", c)]))}
plain = {"sans ._": ([(f"f{i}", N) for i in range(50)] + [("d", DIR), ("d/a", A)], {f"f{i}": (N, "") for i in range(50)} | {"d": (DIR, ""), "d/a": (A, "")})}

def archive(l, top):
    out = io.BytesIO(); t = tarfile.open(fileobj=out, mode="w", format=tarfile.GNU_FORMAT)
    for name, data, *mode in ([("0/x", DIR)] if top else []) + [("0/x/" * top + "0/" * (not top) + n, *r) for n, *r in l]:
        i = tarfile.TarInfo(name); i.mtime = T; i.mode = mode[0] if mode else 0o755 if data is DIR else 0o644
        if data is DIR: i.type = tarfile.DIRTYPE
        elif isinstance(data, str): i.type = tarfile.SYMTYPE; i.linkname = data[2:]
        else: i.size = len(data)
        t.addfile(i, io.BytesIO(data) if isinstance(data, bytes) else None)
    end = t.offset; t.close(); return out.getvalue()[:end + 1024]   # the PC ends after two empty blocks, and not at a multiple of 10 KB

every = cases | orders | plain
if what == "make":
    for n, (l, _) in every.items(): open(f"{D}/tars/{n}.tar", "wb").write(archive(l, True))
    open(D + "/tars/seul.tar", "wb").write(archive([("._notes", N)], False)); open(D + "/list", "w").write("".join(n + "/x\n" for n in every) + "seul/._notes\n"); sys.exit()

at = dict(l.rstrip("\n").split("\t") for l in open(D + "/said")); bad = 0
def fault(n):
    """None: as it must be"""
    l, want = every[n]; x = at.get(n + "/x"); nfc = lambda s: unicodedata.normalize("NFC", s)
    if want is None: return "acceptee, il manque un fichier" if x else None
    if not x: return "la copie a echoue"
    got = {nfc(os.path.relpath(os.path.join(d, f), x)) for d, ds, fs in os.walk(x) for f in ds + fs}; sent = {nfc(n): d for n, d, *_ in l}
    if got != set(want): return f"{sorted(got)} au lieu de {sorted(want)}"
    for f, w in want.items():
        p = x + "/" + f; data, mark = (sent[f], "") if w == "same" else w
        if isinstance(data, str): ok = os.readlink(p) == data[2:]
        elif data is DIR: ok = os.path.isdir(p)
        else: ok = open(p, "rb").read() == data
        if not ok: return f + " : mauvais contenu"
        if os.lstat(p).st_mtime != T: return f + " : date perdue"
        if f.startswith("."): continue
        m = subprocess.run(["xattr", "-sp", "user.mark", p], capture_output=True, text=True).stdout.strip()
        if m != (mark and "mark of " + mark): return f"{f} : attribut « {m} » au lieu de « {mark} »"
        if mark and isinstance(data, bytes) and open(p + "/..namedfork/rsrc").read() != "fork of " + mark: return f + " : mauvaise ressource"
    if os.stat(x).st_mtime != T: return "date du dossier perdue"
def said(n, f):
    global bad; bad += f is not None; print(f"ok    {n}" if f is None else f"ECHEC {n} : {f}")
for n in cases | plain: said(n, fault(n))
p = at.get("seul/._notes"); said("un ._ glisse seul", None if p and open(p, "rb").read() == N else "la copie a echoue")
f = [fault(n) for n in orders]; n = {k: sum(k in (x or "") for x in f) for k in ("echoue", "attribut", "au lieu de [")}
said("trois fichiers et leurs ._ dans les 720 ordres", None if not any(f) else f"{sum(x is not None for x in f)} faux : {n['echoue']} copies echouees, {n['attribut']} avec un mauvais attribut ou aucun, {n['au lieu de [']} avec des ._ en trop ou en moins")
sys.exit(bad > 0)
