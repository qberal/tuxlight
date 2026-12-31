"""Pictures filmed and sent in each tenth of a second at the end of out/join.log (TL_TRACE=1)."""
import re
t=[l.split() for l in open("out/join.log", errors="replace") if re.match(r"\[pc\] \d+ (capture|encode|sent)",l)]
for what in ("capture","sent"):
    c=[int(x[1]) for x in t if x[2]==what]; end=c[-1]; b={}
    for x in c:
        if x>end-7000: b[(x-end+7000)//100]=b.get((x-end+7000)//100,0)+1
    print(f"{what:8}"," ".join(str(b.get(i,0)) for i in range(71)))
m=[(int(a),int(b)) for a,b in re.findall(r"(\d+) bytes, (\d+) coarser", open("out/join.log", errors="replace").read())][-150:]
print("plus grossier", max(b for _,b in m), "taille mediane", sorted(a for a,_ in m)[len(m)//2])
