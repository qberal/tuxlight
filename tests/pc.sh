#!/bin/bash
# From the Mac: runs a command in ~/src/tuxlight on the PC, over one shared connection. usage: pc.sh 'command' (or a script on stdin)
cd "$(dirname "$0")/.."; H=$(cat host); S=/tmp/tuxlight-tests-$(id -u).sock
[ -S $S ] || ssh -MNf -o ControlPersist=1800 -S $S -o BatchMode=yes "$H"
if [ $# -gt 0 ]; then exec ssh -S $S -o BatchMode=yes "$H" "cd ~/src/tuxlight; $*"; else exec ssh -S $S -o BatchMode=yes "$H" 'cd ~/src/tuxlight; bash -s'; fi
