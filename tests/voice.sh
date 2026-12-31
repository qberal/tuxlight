#!/bin/bash
# The Mac's microphone (an A of 440 Hz instead of the room) recorded by a program of the PC, in the lasting session. TL_ARGS: more options for the app, TL_ENV: for the host
cd "$(dirname "$0")/.."; export TLT_HIDE='video|send |helper|title bar|read |tell|ask|adopt'
TLT_FLAGS="--quiet --channel essai --microphone tone ${TL_ARGS:-}" TLT_REMOTE="export TL_MIC_LAST=1 ${TL_ENV:-}; exec ~/src/tuxlight/tests/join.sh" tests/e2e.sh start - Edge >/dev/null
grep -h "over UDP" out/last/mac.log || echo "par SSH"
tests/pc.sh 'export $(cat out/session.env); N=$(pw-dump | grep -o "tuxlight-mic-[0-9]*" | tail -1); timeout 7 pw-record --target $N --rate 48000 --channels 1 --format s16 out/mic.raw; python3 -c "
import struct
d=open(\"out/mic.raw\",\"rb\").read(); d=d[len(d)%2+(44 if d[:4]==b\"RIFF\" else 0):]; v=struct.unpack(f\"<{len(d)//2}h\",d); i=next((i for i,x in enumerate(v) if abs(x)>500),0); v=v[i:-4800]
h=[i//48 for i in range(0,len(v)-480,480) if max(map(abs,v[i:i+480]))<500]
print(f\"{sum(a<0<=b for a,b in zip(v,v[1:]))*48000/max(1,len(v)):.1f} Hz, amplitude {max(map(abs,v),default=0)}, {len(v)/48000:.1f} s, {len(h)*10} ms de trous a {h}\")"; rm out/mic.raw'
tests/e2e.sh stop
