# ADR-0003: systemd as init, BusyBox init + s6 as the fallback

Status: accepted for M0-M1, 2026-12-20; revisit with the S1 numbers from a Pi 1

## Context
The plan (section 3.2) picks systemd for sandboxing, socket activation, the
watchdog and networkd, and names BusyBox init + s6 as the fallback if boot
time or RAM on a Pi 1 is too high.

## Decision
All builds use systemd (glibc, minimal: networkd, resolved for mDNS only,
timesyncd until ntpd-rs, no hwdb, no vconsole, no hostnamed or timedated).
Journal in RAM only.

## Revisit when
Spike S1 measures boot time and idle RAM on a Pi 1 or Zero. If systemd is the
reason the `lite` budget (plan goal 3) cannot be met, switch rpi1 to the
fallback. The daemons only use the portable `LISTEN_FDS` and `sd_notify`
protocols, so they do not care.
