# Firewall

`/usr/lib/ruddi/firewall.nft` (nftables), loaded by `ruddi-firewall.service`
before the first network interface comes up. It has no settings. Everything
that is not listed here is refused.

## Who reaches what

| Port | From | Decided further by |
|---|---|---|
| 53 UDP, TCP (DNS) | everywhere | `dns.allow_clients`: `ruddi-dnsd` refuses others with a reason |
| 22, 80, 443 TCP (SSH, web interface) | home network | SSH is off by default; sign-in |
| 123 UDP (time) | home network | nothing listens while serving time is off |
| 5353 UDP (`<name>.local`) | home network | |
| 67, 68, 546 UDP (DHCP) | everywhere: a device that asks has no address yet | |
| ping and the ICMP that IP needs | everywhere | redirects are dropped |
| 32768 to 60999 UDP | everywhere | answers to the device's own questions |

The **home network** is every private address (10/8, 172.16/12, 192.168/16,
100.64/10, 169.254/16, `fc00::/7`, `fe80::/10`) and every network the device
is directly connected to. systemd-networkd adds the second kind when an
address comes or goes (`NFTSet=` in the `.network` files), which matters in
homes with public addresses.

The device is no router: it forwards nothing.

## What the daemons may send

| User | May |
|---|---|
| `ruddi-api` | answer, never open a connection |
| `ruddi-dhcp` | DHCP |
| `ruddi-net` (update check) | TCP |
| `ntpd-rs` | time (UDP port 123) |
| `systemd-resolve` | mDNS |
| `ruddi-dns`, root | everything: any DNS server, block lists, bundles |

## Why it keeps no list of connections

A home DNS server sees thousands of short exchanges. Connection tracking would
cost a Pi 1 more than all of these rules, and its table can be filled from the
network. So a TCP packet that does not open a connection passes (the kernel
answers a stray one with a reset), and UDP answers come in on the ports the
kernel gives to clients, where no service listens.

## Looking at it

```
nft list ruleset          # rules with counters
nft list set inet ruddi onlink4
```

`tools/test/test-firewall.sh` loads the rules in a network of its own and
tries every line of the tables above.
