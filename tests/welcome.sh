#!/bin/bash
# The welcome against a throwaway Linux in a container (Docker): a wrong password, the right one, our key, then what it finds there.
# The window is a real one, its captures are in out/shots. usage: welcome.sh [shots]
cd "$(dirname "$0")/.."; A=mac/build.noindex/Tuxlight.app/Contents/MacOS/Tuxlight; IN=$PWD/out/welcome.in; LOG=out/welcome.log; D="$HOME/Library/Application Support/Tuxlight.essai"; F=0
ok() { if echo "$2" | grep -qF -- "$3"; then echo "ok    $1"; else echo "ECHEC $1 : $2"; F=1; fi; }
docker image inspect tl-sshd >/dev/null 2>&1 || docker build -q --platform linux/amd64 -t tl-sshd - >/dev/null <<'D'
FROM ubuntu:24.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -qq -y openssh-server sudo procps >/dev/null && mkdir -p /run/sshd && useradd -m -s /bin/bash -G sudo lea && echo 'lea:manchot' | chpasswd
CMD ["/usr/sbin/sshd","-D","-e"]
D
docker rm -f tl-pc >/dev/null 2>&1; docker run -d --platform linux/amd64 --name tl-pc --hostname atelier -p 127.0.0.1:2299:22 tl-sshd >/dev/null
for h in 127.0.0.1 localhost; do ssh-keygen -R "[$h]:2299" >/dev/null 2>&1; done; [ ! -d "$D" ] || rm -r "$D"; defaults delete io.github.qberal.tuxlight.essai host 2>/dev/null
# Another PC, known since before: nothing may happen to it.
mkdir -p "$D"; chmod 700 "$D"; printf '# x\nHost ancien\n  HostName localhost\n  User lea\n  Port 2299\n  IdentityFile "%s/key"\n  IdentitiesOnly yes\n  IdentityAgent none\nMatch all\n  Include ~/.ssh/config\n' "$D" > "$D/ssh_config"
: > "$IN"; : > $LOG; "$A" --welcome --channel essai --host rien --input "$IN" -AppleLanguages "(fr)" > $LOG 2>&1 & P=$!; trap 'kill $P 2>/dev/null; docker rm -f tl-pc >/dev/null 2>&1; for h in 127.0.0.1 localhost; do ssh-keygen -R "[$h]:2299" >/dev/null 2>&1; done' EXIT
say() { echo "$*" >> "$IN"; }
state() { for i in $(seq "${2:-60}"); do say state; sleep .5; S=$(grep "welcome " $LOG | tail -1); case $S in *"$1"*) break;; esac; done; echo "$S"; }
shot() { [ -n "${SHOTS:-}" ] || return; sleep .9; screencapture -x -o -l"$(out/wins | awk '$2=="Tuxlight" && $3>=700{print $1; exit}')" "out/shots/$1.png"; }
SHOTS=${1:-}; [ -x out/wins ] || SHOTS=; sleep 2; shot 1-accueil
say page pick; sleep 2; shot 2-choix
say other 127.0.0.1:2299 lea; say next; ok "demande un mot de passe" "$(state "welcome password")" "welcome password"; shot 3-mot-de-passe
say password faux; ok "mauvais mot de passe" "$(state "refus")" "Mot de passe refusé"; shot 4-refus
say password manchot; S=$(state "Pas de bureau"); ok "nom de la machine" "$S" "atelier"; ok "pas de GNOME" "$S" "Pas de bureau GNOME"; shot 5-sans-gnome
ok "cle deposee, une fois" "$(docker exec tl-pc grep -c Tuxlight /home/lea/.ssh/authorized_keys)" 1
ok "la cle suffit" "$(ssh -F "$D/ssh_config" -o BatchMode=yes atelier id -un 2>&1)" lea
ok "l'autre PC garde ses reglages" "$(ssh -F "$D/ssh_config" -G ancien | grep -c -e '^port 2299' -e '^hostname localhost')" 2
ok "ceux de l'utilisateur sont lus apres" "$(tail -3 "$D/ssh_config" | tr -d '\n')" "Match all  Include ~/.ssh/config"
ok "aucun mot de passe sur le disque" "$(grep -rl manchot "$D" $LOG 2>/dev/null | wc -l | tr -d ' ')" 0
ok "le tube est parti" "$(ls "$D" | grep -c ask)" 0
# A GNOME that is not one: what comes after, up to the libraries that are missing.
docker exec tl-pc bash -c 'printf "#!/bin/sh\necho GNOME Shell 46.2\n" > /usr/bin/gnome-shell; chmod 755 /usr/bin/gnome-shell; cp /usr/bin/sleep /tmp/gnome-shell; mkdir -p /dev/dri; touch /dev/dri/renderD128; su lea -c "XDG_SESSION_TYPE=wayland setsid /tmp/gnome-shell 10000 >/dev/null 2>&1 &"'
say admin rien; S=$(state "refus" 90); ok "envoi et controle des bibliotheques" "$S" "Mot de passe refus"; ok "GNOME reconnu" "$S" "GNOME 46.2"; shot 6-refus-admin
say admin manchot; S=$(state "ne démarre pas" 100); ok "bibliotheques installees" "$S" "Tout est là"; shot 7-sans-session
ok "programme en place" "$(docker exec -u lea tl-pc bash -c 'ls ~/.local/bin/tuxlight ~/.local/share/gnome-shell/extensions/*/extension.js | wc -l')" 2
ok "rien de reste" "$(docker exec -u lea tl-pc bash -c 'ls ~/.local/share/tuxlight 2>/dev/null | wc -l')" 0
say page options; shot 8-options
# And away again: nothing stays there, nor here.
"$A" --leave --channel essai --host atelier; ok "le PC a tout rendu" "$(docker exec -u lea tl-pc bash -c 'ls -d ~/.local/bin/tuxlight ~/.local/share/tuxlight ~/.local/share/gnome-shell/extensions/tuxlight* 2>/dev/null | wc -l; grep -c Tuxlight ~/.ssh/authorized_keys' | tr '\n' ' ')" "0 0"
ok "l'autre PC est encore la" "$(grep '^Host' "$D/ssh_config")" "Host ancien"
docker exec -i tl-pc tee -a /home/lea/.ssh/authorized_keys < "$D/key.pub" >/dev/null; "$A" --leave --channel essai --host ancien
ok "la cle est partie du Mac" "$(ls "$D" 2>/dev/null | wc -l | tr -d ' ')" 0
exit $F
