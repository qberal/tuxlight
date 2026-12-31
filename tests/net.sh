#!/bin/bash
# A bad network on demand, for the tests only: on the PC, a container whose ports lead to the PC's own SSH (2222) and UDP ports
# (48800+n to 47800+n), and that delays, loses and slows down what goes through it. Neither the Wi-Fi nor the real session notices.
# usage: net.sh start [profile] | set <profile> | show | stop      a profile: a name below, or 'down;up' in the words of tc netem
cd "$(dirname "$0")/.."; N=tl-net; BR=tl-net0
root() { docker run --rm --privileged --pid=host ubuntu:24.04 nsenter -t 1 -m -u -i -n -p -- "$@"; }
in_it() { docker exec $N "$@"; }
# limit: packets waiting or on their way; the room a router has before it drops.
profile() { case "$1" in
  direct) echo ";";;
  wifi)   echo "delay 2ms 2ms loss gemodel 0.4% 40% 60% 0% rate 60mbit limit 400;delay 2ms 2ms loss gemodel 0.4% 40% 60% 0% rate 60mbit limit 400";;    # a busy Wi-Fi: about 0.6 % lost, several in a row
  30)     echo "delay 15ms loss 0.02% rate 200mbit limit 1500;delay 15ms loss 0.02% rate 50mbit limit 1500";;      # a server in the country, two good connections
  80)     echo "delay 40ms loss 0.1% rate 100mbit limit 1500;delay 40ms loss 0.1% rate 50mbit limit 1500";;       # across an ocean
  150)    echo "delay 75ms loss 0.1% rate 100mbit limit 2500;delay 75ms loss 0.1% rate 50mbit limit 2500";;       # the other side of the world
  4g)     echo "delay 25ms 8ms loss 0.5% rate 15mbit limit 420;delay 25ms 8ms loss 0.5% rate 5mbit limit 160";;    # with 300 ms of waiting room
  awful)  echo "delay 60ms 30ms loss gemodel 2% 60% 100% 0% rate 3mbit limit 120;delay 60ms 30ms loss 3% rate 1mbit limit 60";;
  *)      echo "$1";;
esac; }
shape() {
  local p; p=$(profile "$1"); echo "$1" > out/net.profile
  in_it bash -c 'D=$1; U=$2; IF=eth0; tc qdisc del dev $IF root 2>/dev/null
    tc qdisc add dev $IF root handle 1: prio bands 3 priomap 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
    [ -n "$D" ] && tc qdisc add dev $IF parent 1:1 handle 10: netem $D
    [ -n "$U" ] && tc qdisc add dev $IF parent 1:2 handle 20: netem $U
    GW=$(ip route | awk "/default/ {print \$3}"); tc filter add dev $IF parent 1: protocol ip prio 1 u32 match ip dst $GW/32 flowid 1:2' _ "${p%%;*}" "${p#*;}"
}
case "$1" in
  start)
    mkdir -p out; "$0" stop
    docker network create -o com.docker.network.bridge.name=$BR $N >/dev/null
    # The programs of the PC itself (tc, iptables): the image has none, and nothing has to be downloaded.
    docker run -d --rm --name $N --network $N --cap-add NET_ADMIN --sysctl net.ipv4.ip_forward=1 -v /usr:/usr:ro -v /etc/alternatives:/etc/alternatives:ro -p 2222:2222 -p 48800-48819:48800-48819/udp ubuntu:24.04 sleep 100000 >/dev/null || exit 1
    in_it bash -c 'GW=$(ip route | awk "/default/ {print \$3}")
      iptables -t nat -A PREROUTING -p tcp --dport 2222 -j DNAT --to $GW:22
      for i in $(seq 0 19); do iptables -t nat -A PREROUTING -p udp --dport $((48800 + i)) -j DNAT --to $GW:$((47800 + i)); done
      iptables -t nat -A POSTROUTING -d $GW -j MASQUERADE'
    # Whole packets, as on a wire: 64 kB lost at once would not be a fair loss.
    root sh -c "for i in \$(ls /sys/class/net/$BR/brif); do ethtool -K \$i tso off gso off gro off tx off >/dev/null 2>&1; done; ethtool -K $BR tso off gso off gro off >/dev/null 2>&1"
    in_it bash -c 'ethtool -K eth0 tso off gso off gro off >/dev/null 2>&1'
    shape "${2:-direct}"; "$0" show;;
  set) shape "$2";;
  show) cat out/net.profile; in_it tc -s qdisc show dev eth0;;
  stop) docker rm -f $N >/dev/null 2>&1; docker network rm $N >/dev/null 2>&1; true;;
esac
