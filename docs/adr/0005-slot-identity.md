# ADR-0005: How each slot knows its root partition

Status: accepted, 2026-12-20

## Context
With tryboot and a full A/B layout, the firmware boots partition 2 or 3 and
reads that partition's `cmdline.txt`. Slot A's must say
`root=PARTUUID=…-05 rauc.slot=A`, slot B's `…-06 rauc.slot=B`. But an update
bundle carries one boot image, and RAUC can write it into either slot.

## Decision
- Root partitions are named by PARTUUID with a fixed MBR disk signature,
  `0x52554444`, so the same names work on SD cards and USB disks without an
  initramfs.
- The bundle carries slot A's boot image. A bundle hook
  (`board/ruddi/common/rauc/hook.sh`, `slot-post-install`) rewrites
  `cmdline.txt` in the freshly written boot slot for the slot it landed in.
  It takes the disk signature from the running system's command line.

## Alternatives considered
- Reading the boot partition from the firmware's device tree
  (`/chosen/bootloader/partition`): only the Pi 4/5 bootloader provides it,
  and the kernel needs `root=` before any userspace runs.
- An initramfs that works it out: more code in the boot path and more boot
  time on a Pi 1.
- Two boot images per bundle: RAUC has no per-slot images.

## Consequences
- The hook runs on the old system, so it uses only POSIX sh and sed.
- Two RuDDI OS disks attached to one device would have the same PARTUUIDs.
  Not supported.
