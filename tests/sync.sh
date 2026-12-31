#!/bin/bash
# Copies the Linux side to the PC and builds it; builds the Mac app at the same time.
cd "$(dirname "$0")/.."
(./mac/build.sh 2>&1 | grep -E "error:|\.app$") &
H=$(cat host); tests/pc.sh true; O="-o ControlPath=/tmp/tuxlight-tests-$(id -u).sock"
tests/pc.sh 'mkdir -p linux/src tests'
rsync -a -e "ssh $O" --exclude target net "$H":src/tuxlight/
scp -q $O -r linux/{Cargo.toml,Cargo.lock,build.rs,wrapper.h,src,tuxlight@qberal.github.io} "$H":src/tuxlight/linux/ 2>/dev/null; scp -q $O tests/* "$H":src/tuxlight/tests/
tests/pc.sh 'cd linux && PATH=$HOME/.cargo/bin:$PATH cargo build --release --message-format short 2>&1 | grep -E "^(src|error|warning)|Finished" | sort -u | head -60'
wait
