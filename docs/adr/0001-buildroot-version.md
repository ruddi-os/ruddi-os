# ADR-0001: Buildroot 2026.11 now, 2027.02 LTS when it is released

Status: accepted, 2026-12-20

## Context
The plan says to track Buildroot's LTS branch. Since 2025, Buildroot makes
only the first release of every odd year an LTS, with three years of support
(buildroot.org/lts.html). So the current LTS is 2025.02, and the next is
2027.02, due in about two months. 2026.02 is not an LTS.

## Decision
Build on **2026.11** (commit `fdd5941e9753`, pinned in
`tools/buildroot.version`), and move to **2027.02.x LTS** once it is out,
before milestone M2.

## Why
- 2026.11 ships what the plan needs: RAUC 1.15.2, systemd 262, Rust 1.99,
  genimage 20 and recent Raspberry Pi firmware. 2025.02 would mean older
  firmware (tryboot behaviour is what spike S2 tests) and an older Rust for
  ntpd-rs.
- 2026.11 to 2027.02 is a small step; 2025.02 to 2027.02 would be a large one.
- No device runs RuDDI OS yet, so the short (three month) support of 2026.11
  does not reach anyone.

## Consequences
- `tools/check-defconfigs.sh` must pass against the new release before the
  pin moves.
- Kernel and firmware versions follow Buildroot's Raspberry Pi defconfigs of
  the pinned release.
