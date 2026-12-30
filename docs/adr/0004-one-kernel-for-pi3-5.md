# ADR-0004: One 4K-page kernel for the whole rpi3-5 build

Status: accepted, 2026-12-20 (revisit after S1 measurements)

## Context
The plan's rpi3-5 build covers Pi 3, Zero 2 W, CM0, CM3, Pi 4, CM4, Pi 5 and
CM5. Raspberry Pi ships two arm64 kernels: `kernel8.img` (bcm2711 config,
4K pages) and `kernel_2712.img` (bcm2712 config, 16K pages, Pi 5 only).
Buildroot builds one kernel per configuration.

## Decision
Ship only `kernel8.img`, built from `bcm2711_defconfig`, which includes the
Pi 5 drivers (RP1, BCM2712). A Pi 5 looks for `kernel_2712.img` first and
falls back to `kernel8.img` when it is absent (Raspberry Pi config.txt
documentation, "kernel").

## Why
- One kernel to build, test and update instead of two.
- 4K pages use less memory per process and per page-cache entry, which
  suits a small appliance. The 16K kernel is faster mainly for memory-heavy
  desktop work.

## Consequences
- If S1 or later measurements show a real gain from the 16K kernel on Pi 5,
  add a second kernel package that installs `kernel_2712.img`.
