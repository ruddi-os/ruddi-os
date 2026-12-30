# Reproducible builds

The same commit gives the same system, whoever builds it. Then a release can
be checked: build it yourself and compare. It also protects against a build
computer that was tampered with, because a second one would give another
result.

## What makes it so

- Every source is pinned by hash, the toolchain and the build container by
  version.
- `BR2_REPRODUCIBLE` removes build times and paths. `tools/build.sh` sets
  `SOURCE_DATE_EPOCH` to the time of the last commit; it ends up in every file
  and in the bundle's `build=`. With changes that are not committed it uses the
  current time instead and prints it: set `SOURCE_DATE_EPOCH` to that value to
  build the same image again. Commit before you build a release: a clock
  without a battery starts at this time until the first answer from a time
  server.
- The FAT partitions get a fixed serial number and label time (`--invariant` in
  `genimage.cfg.in`).
- ruddi-core and the web interface come as archives that are reproducible
  themselves (ruddi-core: `tools/repro-test.sh`).

## What to compare

`SHA256SUMS` lists the card image and the bundle. Compare what is inside them:

| File | |
|---|---|
| `rootfs.squashfs`, `boot-a.vfat` | must be the same |
| `*.raucb` | differs: RAUC adds a random salt, and the signature has a time |
| `*.img` | made from the two files above, plus an empty `/data` |

```
sh tools/repro-test.sh rpi1     # builds again, compares
```
