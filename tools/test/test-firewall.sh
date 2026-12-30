#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Loads the firewall in a network namespace that stands in for the device
# and checks from another one what gets through, in both directions. Needs
# root, nft, ip, setpriv, unshare, ping and python3; without them it is
# skipped. The IPv6 checks need a kernel with IPv6.

set -uo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
rules="$root/board/ruddi/common/overlay/usr/lib/ruddi/firewall.nft"

if [ "${1:-}" != --inside ]; then
	for t in nft ip setpriv unshare ping python3; do
		command -v "$t" >/dev/null || { echo "firewall: skipped, no $t"; exit 0; }
	done
	[ "$(id -u)" -eq 0 ] || { echo "firewall: skipped, needs root"; exit 0; }
	exec unshare --net --mount --pid --mount-proc --kill-child --fork bash "$0" --inside
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
pass=0
fail=0
check() { # description expected actual
	if [ "$2" = "$3" ]; then
		pass=$((pass + 1))
	else
		fail=$((fail + 1))
		echo "FAIL: $1: expected '$2', got '$3'"
	fi
}

# The users the rules name, with the ids they have here.
cp /etc/passwd "$work/passwd"
uid=901
for u in ruddi-api ruddi-dns ruddi-dhcp ruddi-net ntpd-rs systemd-resolve; do
	grep -q "^$u:" "$work/passwd" || echo "$u:x:$uid:$uid::/:/bin/false" >>"$work/passwd"
	uid=$((uid + 1))
done
chmod 755 "$work"
mount --bind "$work/passwd" /etc/passwd

# "eth0" is the device; the namespace "lan" is everybody else.
mount -t tmpfs tmpfs /run
mkdir -p /run/netns
ip netns add lan
ip link add eth0 type veth peer name peer netns lan
ip link set lo up
ip addr add 192.168.7.1/24 dev eth0
ip addr add 203.0.113.1/24 dev eth0
v6=
if [ -e /proc/net/if_inet6 ]; then
	v6=1
else
	echo "firewall: this kernel has no IPv6, those checks are left out"
fi
[ -z "$v6" ] || ip -6 addr add 2001:db8:7::1/64 dev eth0 nodad
ip link set eth0 up
lan() { ip netns exec lan "$@"; }
lan ip link set lo up
lan ip addr add 192.168.7.9/24 dev peer
lan ip addr add 203.0.113.9/24 dev peer
[ -z "$v6" ] || lan ip -6 addr add 2001:db8:7::9/64 dev peer nodad
lan ip link set peer up
sleep 1

nft -f "$rules" || { echo "firewall: FAILED to load"; exit 1; }
# Twice: a restart of the service must work.
nft -f "$rules" || { echo "firewall: FAILED to load again"; exit 1; }

# Listeners on every port of interest, on both sides.
cat >"$work/serve.py" <<'P'
import os, select, socket
s = []
family, any = (socket.AF_INET6, "::") if os.path.exists("/proc/net/if_inet6") else (socket.AF_INET, "")
for p in (22, 53, 80, 443, 123, 4460, 5353, 8080, 9999, 40000):
    for kind in (socket.SOCK_STREAM, socket.SOCK_DGRAM):
        if kind == socket.SOCK_STREAM and p == 40000: continue
        x = socket.socket(family, kind)
        x.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        x.bind((any, p)); kind == socket.SOCK_STREAM and x.listen(16); s.append(x)
print("ready", flush=True)
while True:
    for x in select.select(s, [], [])[0]:
        if x.type == socket.SOCK_STREAM: x.accept()[0].close()
        else:
            d, a = x.recvfrom(5000)
            try: x.sendto(d, a)
            except OSError: pass
P
# Prints yes, no (told so) or silent.
cat >"$work/try.py" <<'P'
import socket, sys
proto, src, dst, port = sys.argv[1:5]
f = socket.AF_INET6 if ":" in dst else socket.AF_INET
s = socket.socket(f, socket.SOCK_STREAM if proto == "tcp" else socket.SOCK_DGRAM)
s.settimeout(0.7)
try:
    if src != "-": s.bind((src, int(sys.argv[5]) if len(sys.argv) > 5 else 0))
    s.connect((dst, int(port)))
    if proto == "udp": s.send(b"x"); s.recv(10)
    print("yes")
except (TimeoutError, socket.timeout): print("silent")
except OSError: print("no")
P
python3 "$work/serve.py" >"$work/ready1" &
ip netns exec lan python3 "$work/serve.py" >"$work/ready2" &
for _ in $(seq 100); do
	[ -s "$work/ready1" ] && [ -s "$work/ready2" ] && break
	sleep 0.1
done

in4() { lan python3 "$work/try.py" "$1" 192.168.7.9 192.168.7.1 "$2"; }
public() { lan python3 "$work/try.py" "$1" 203.0.113.9 203.0.113.1 "$2"; }
in6() { lan python3 "$work/try.py" "$1" 2001:db8:7::9 2001:db8:7::1 "$2"; }

for p in 22 53 80 443; do check "home to tcp $p" yes "$(in4 tcp $p)"; done
for p in 53 123 5353; do check "home to udp $p" yes "$(in4 udp $p)"; done
check "home to an unlisted tcp port" no "$(in4 tcp 8080)"
check "home to an unlisted udp port" no "$(in4 udp 9999)"
check "a port in the range for answers" yes "$(in4 udp 40000)"
# Public addresses: only DNS, whose own list of clients decides.
for p in 22 80 443; do
	check "public IPv4 to tcp $p" no "$(public tcp $p)"
	[ -z "$v6" ] || check "public IPv6 to tcp $p" no "$(in6 tcp $p)"
done
check "public to udp 123" no "$(public udp 123)"
check "public to dns" yes "$(public udp 53)"
[ -z "$v6" ] || check "public IPv6 to dns" yes "$(in6 udp 53)"
# What systemd-networkd adds for NFTSet=prefix:inet:ruddi:onlink4.
nft add element inet ruddi onlink4 '{ 203.0.113.0/24 }'
nft add element inet ruddi onlink6 '{ 2001:db8:7::/64 }'
check "on the wire, public IPv4 to tcp 443" yes "$(public tcp 443)"
[ -z "$v6" ] || check "on the wire, public IPv6 to tcp 443" yes "$(in6 tcp 443)"
check "ping" 0 "$(lan ping -c1 -W1 192.168.7.1 >/dev/null 2>&1; echo $?)"
[ -z "$v6" ] || check "ping6" 0 "$(lan ping -6 -c1 -W1 2001:db8:7::1 >/dev/null 2>&1; echo $?)"
# A long IPv6 answer arrives in parts.
[ -z "$v6" ] || check "fragments" 0 "$(lan ping -6 -c1 -W1 -s 4000 2001:db8:7::1 >/dev/null 2>&1; echo $?)"

as() { # user proto dst port [source port]
	local id src=-
	id=$(awk -F: -v u="$1" '$1 == u { print $3 }' /etc/passwd)
	[ -z "${5:-}" ] || src=0.0.0.0
	setpriv --reuid "$id" --clear-groups --inh-caps +net_bind_service --ambient-caps +net_bind_service \
		python3 "$work/try.py" "$2" "$src" "$3" "$4" ${5:+"$5"}
}
out=192.168.7.9
check "the API opens nothing" "no no" "$(as ruddi-api tcp $out 443) $(as ruddi-api udp $out 53)"
check "the API on the device itself" yes "$(as ruddi-api tcp 127.0.0.1 80)"
check "dhcpd: no tcp" no "$(as ruddi-dhcp tcp $out 443)"
check "dhcpd: only from its own port" "no yes" "$(as ruddi-dhcp udp $out 9999) $(as ruddi-dhcp udp $out 9999 67)"
check "manifest download: only tcp" "yes no" "$(as ruddi-net tcp $out 443) $(as ruddi-net udp $out 53)"
check "time: only its own port" "yes no no" \
	"$(as ntpd-rs udp $out 123) $(as ntpd-rs udp $out 53) $(as ntpd-rs tcp $out 443)"
check "mDNS only" "yes no no" \
	"$(as systemd-resolve udp $out 5353) $(as systemd-resolve udp $out 53) $(as systemd-resolve tcp $out 53)"
check "dnsd: any server" "yes yes yes" \
	"$(as ruddi-dns udp $out 53) $(as ruddi-dns tcp $out 443) $(as ruddi-dns tcp $out 8080)"
check "root" "yes yes" "$(python3 "$work/try.py" tcp - $out 443) $(python3 "$work/try.py" udp - $out 9999)"
# An answer of the API's own listener, over a connection from outside.
python3 - "$(awk -F: '$1 == "ruddi-api" { print $3 }' /etc/passwd)" <<'P' &
import os, socket, sys
s = socket.socket(); s.bind(("192.168.7.1", 0)); s.listen(1)
open("/run/port", "w").write(str(s.getsockname()[1]))
os.setuid(int(sys.argv[1]))
c, _ = s.accept(); c.sendall(b"y" * 100000); c.close()
P
for _ in $(seq 50); do [ -s /run/port ] && break; sleep 0.1; done
nft insert rule inet ruddi input tcp dport "$(cat /run/port)" accept
check "the API answers" 100000 "$(lan python3 -c "
import socket
s = socket.create_connection(('192.168.7.1', $(cat /run/port)), 2); n = 0
while (d := s.recv(65536)): n += len(d)
print(n)")"

# Many refusals: only some get an answer.
check "refusals are limited" yes "$(lan python3 - <<'P'
import socket
told = 0
for i in range(300):
    s = socket.socket(); s.settimeout(0.002)
    try: s.connect(("192.168.7.1", 8080))
    except ConnectionRefusedError: told += 1
    except OSError: pass
print("yes" if 5 <= told <= 120 else told)
P
)"

if [ "$fail" -eq 0 ]; then
	echo "firewall: $pass checks passed"
else
	echo "firewall: $fail of $((pass + fail)) checks FAILED"
	exit 1
fi
