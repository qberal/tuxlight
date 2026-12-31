#!/bin/bash
# Drags the edges of a window of the running test app like a hand, 60 times a second, and says how far behind it the window is and
# its picture, how many sizes the picture went through, and whether the opposite edges moved. usage: pull.sh [title] [width height]
cd "$(dirname "$0")/.."; T=${1:-Edge}; tests/play.sh "place $T 300 120" .3 "size $T ${2:-800} ${3:-600}" 1.2 >/dev/null
for g in "240 180" "240 180 left top" "-240 -180" "200 0" "300 200 back"; do
  tests/play.sh "size $T ${2:-800} ${3:-600}" .9 >/dev/null; L=$(wc -l < out/last/mac.log); echo "pull $T $g" >> out/last/input; sleep 2.3
  tail -n +$((L+1)) out/last/mac.log | python3 -c "
import re,sys
g='$g'.split(); left='left' in g; top='top' in g; lag=[]; late=[]; sizes=0; fixed=set(); v=abs(float(g[0]))/60*(2 if 'back' in g else 1); t=[]; end=None
for l in sys.stdin:
    if l.startswith('[mac] picture'): sizes+=1; t.append(int(l.split()[-2]))
    m=re.search(r'hand (-?\d+),(-?\d+) window \((.*?), (.*?), (.*?), (.*?)\) picture \((.*?),',l)
    if m:
        hx,hy,x,y,w,h,pw=map(float,m.groups()); lag.append(abs(hx-(x+1 if left else x+w-1))/v*16.7); late.append(abs(w-pw)/v*16.7)
        fixed.add((x+w if left else x, y if top else y+h)); end=(w,h)
q=lambda l,p: sorted(l[1:-2])[int(p*(len(l)-4))]
print(f\"{'$g':18} bord {q(lag,.5):3.0f} ms, 95% {q(lag,.95):3.0f} | image {q(late,.5):4.0f} ms, 95% {q(late,.95):4.0f} | {sizes} tailles | coin fixe {'oui' if len(fixed)==1 else sorted(fixed)[:4]} | fin {end}\")"
done
