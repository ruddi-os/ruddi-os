# ADR-0002: Bootlin "bleeding-edge" glibc toolchains

Status: accepted, 2026-12-20

## Context
systemd needs glibc and kernel headers 5.14 or newer. Bootlin's "stable"
toolchains in Buildroot 2026.11 (2026.08-1) have headers 5.10, so with them
Buildroot silently drops systemd from the configuration.
`tools/check-defconfigs.sh` caught this.

## Decision
All builds use Bootlin's prebuilt **glibc bleeding-edge 2026.08-1**
toolchains (gcc 16, kernel headers 6.12): armv6-eabihf, armv7-eabihf and
aarch64.

## Why
- Headers 6.12 match the Raspberry Pi kernel the images run (6.12.61).
- gcc 16 has been released since spring 2026; "bleeding-edge" is Bootlin's
  name for "newest release", not a snapshot.
- Prebuilt toolchains keep CI builds short. A Buildroot-built toolchain stays
  the fallback if a reproducibility review (M6) needs every byte built from
  source.

## Consequences
Our own Rust binaries are unaffected: they are static musl builds from
ruddi-core (plan 3.2).
