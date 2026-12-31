#!/bin/bash
# Mac app against the lasting session (lasting.sh): keys, shortcuts, reconnection, lock.
cd "$(dirname "$0")/.."
pc() { ssh -o BatchMode=yes "$(cat host)" "cd ~/src/tuxlight && $1"; }
ev() { pc "./tests/eval.sh '$1'"; }
title() { ev 'global.get_window_actors().map(a=>a.meta_window.title).filter(t=>/Edge/.test(t)).join()' | sed -E 's/ - Profil.*//;s/.*"\\?"?//'; }
say() { echo "$@" >> out/last/input; }
mark() { L=$(wc -l < out/last/mac.log); }
since() { tail -n +$((L+1)) out/last/mac.log | grep -vE "video|send [MaAIP]"; }
TLT_REMOTE='exec ~/src/tuxlight/tests/join.sh' tests/e2e.sh start - Edge | grep -E "^pid|shown"
P=$(cat out/last/mac.pid)
say "key Edge 15 cmd"; sleep 2                        # Cmd+R: reload with the current page.html
say "click Edge 250 174"; sleep .5
for k in 12 "23 option" "23 option,shift" 10 "45 option" "12 shift"; do say "key Edge $k"; sleep .15; done; sleep .7; echo "attendu a{[@~A : $(title)"
say "key Edge 12 cmd"; sleep .7; echo "Cmd+A : $(title)"; say "key Edge 7"; sleep .7; echo "remplace tout par x : $(title)"
mark; pkill -P $P ssh; sleep 4; echo "--- SSH seul meurt"; since
host() { tests/pc.sh 'pkill -KILL -f "linux/target/release/tuxlight host$"'; }   # those of the tests, not the installed one
mark; host; sleep 6; echo "--- le PC meurt"; since
mark; ev 'Main.screenShield.lock(false); 1' >/dev/null; sleep 1; host; sleep 3; echo "--- verrouille"; since
mark; ev 'Main.screenShield.deactivate(false); 1' >/dev/null; sleep 4; echo "--- deverrouille"; since; tail -1 out/last/stats.txt | cut -c1-200
