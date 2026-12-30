# ADR-0006: dm-verity for the root file system

Status: tried, works, not in 0.1.0; 2026-12-28

## Context
The plan (section 7, M6) asks for a trial of dm-verity: the kernel compares
every block it reads from the root with a hash, and an error stops the read.
Two things could come of it:

- **Damage is found.** Cheap SD cards flip bits after some years. SquashFS has
  no checksums.
- **Tampering is found.** Only if the hash itself cannot be changed. It is in
  `cmdline.txt` on the boot partition, and a Pi without signed boot starts
  whatever is there. So on a Pi 1 to 3 dm-verity is no protection against
  somebody who is root or holds the card. Signed boot exists on the Pi 4 and 5
  only.

## What was tried
The `qemu-aarch64` image 0.0.15, kernel 6.18 with one more option,
`CONFIG_DM_INIT`. No initramfs: the kernel sets the device up from its command
line.

```
veritysetup format --hash-offset=<size> rootfs.squashfs rootfs.squashfs
dm-mod.create="vroot,,,ro,0 73912 verity 1 PARTUUID=52554444-05 PARTUUID=52554444-05
  4096 4096 9239 9240 sha256 <root hash> <salt>" dm-mod.waitfor=PARTUUID=52554444-05 root=/dev/dm-0
```

| | Without | With dm-verity |
|---|---|---|
| Starts, all units | yes | yes |
| Size of the root | 37.84 MB | 38.15 MB (0.8 % more) |
| Read from the root until 15 s after the login prompt | 30 MB | 28 MB |
| One byte changed in `ruddictl` | **the program runs, with other content than was built** | read error, kernel log names the block |
| One byte changed in `wpa_supplicant` | read error (the damaged block did not unpack) | read error |

What it would cost on a Pi 1, calculated and not measured: the kernel's
SHA-256 for ARMv6 needs about 35 cycles per byte (its source says so), so
30 MB take about 1.5 s of a 700 MHz core, spread over the start. Later
almost everything comes from the page cache.

## Decision
Not in 0.1.0. It changes how every board finds its root, so the start, the
update, going back and the power-cut tests would all have to be repeated on
real boards, just before the first release. The gain is finding damage; the
threat model does not get better by it.

It is worth doing after 0.1.0, for the damage alone.

## What is needed then
- `CONFIG_DM_INIT=y`. The hash tree is appended to `rootfs.squashfs` in
  `post-image.sh`, and the line above goes into `cmdline.txt`. Hash and root
  come in one bundle, so they always belong together.
- The bundle hook must rewrite the partition in `dm-mod.create=` as well, and
  read the disk signature from there. A bundle from before the change cannot
  be installed on a system from after it, because its hook looks for
  `root=PARTUUID=`. Going back to the other slot still works.
- The command line grows by about 330 characters. ARM allows 1024, with what
  the firmware adds (about 250).
- `ruddi-sysd` should tell the owner: a diagnostic when the kernel reports a
  damaged block, with "install the release again" as the way out.
- A damaged block that is needed to start must not end in a restart loop.
  During a trial start the firmware goes back by itself; on the committed slot
  the plain read error (dm-verity's default) is better than
  `restart_on_corruption`.

## Alternative
`ruddi-sysd` could read the running slot once a month with low priority and
compare it with the hash that RAUC noted at the install
(`/data/rauc/central.raucs`). That finds the same damage, later, and changes
nothing at the start. It does not cover a card that was never updated, because
nobody noted a hash.
