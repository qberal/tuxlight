"""What Spotlight and Shortcuts will read about the actions of a built app. usage: actions.py [app]"""
import glob, json, os, plistlib, subprocess, sys
A = sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(os.path.abspath(__file__)) + "/../mac/build.noindex/Tuxlight.app"
d = json.load(open(A + "/Contents/Resources/Metadata.appintents/extract.actionsdata")); texts, bad = set(), 0
def keys(o):
    if isinstance(o, dict):
        texts.update(o[k] for k in ("key", "formatString") if isinstance(o.get(k), str))
        for v in o.values(): keys(v)
    elif isinstance(o, list): [keys(v) for v in o]
keys(d["actions"]); keys(d["entities"]); keys(d["enums"])
for n, a in sorted(d["actions"].items()):
    asked = [p["name"] for p in a["parameters"] if not p.get("isOptional")]; said = json.dumps(a.get("actionConfiguration") or {})
    ok = a.get("isDiscoverable", True) and all(p in said for p in asked); bad += not ok   # Spotlight leaves out an action whose summary lacks something it needs
    print("ok  " if ok else "RATE", n, "|", a["title"]["key"], "|", asked)
for l in glob.glob(A + "/Contents/Resources/fr.lproj/Localizable.strings"):
    t = plistlib.loads(subprocess.check_output(["plutil", "-convert", "xml1", "-o", "-", l]))
    for k in sorted(k for k in t if "${" in k and k not in texts): bad += 1; print("RATE in French for nothing:", k)
    for k in sorted(texts - t.keys()): bad += 1; print("RATE not in French:", k)
print(len(texts), "texts"); sys.exit(bad > 0)
