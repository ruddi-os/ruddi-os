# Power-cut tests in QEMU

Plan section 4.6 says a power cut at any moment must leave a device that
boots and works, with its settings intact. `tools/power-cut-qemu.py` checks
that automatically: it boots the qemu-aarch64 image again and again, cuts the
power at random moments (it kills QEMU, so nothing is flushed or unmounted),
and then checks that the next boot is healthy.

The real-card result comes from the power-cut rig on hardware (plan
sections 10 and 11). This test is the quick, repeatable part that runs
anywhere.

## Running it

Build the qemu-aarch64 image first (`tools/build.sh qemu-aarch64`), then:

```sh
python3 tools/power-cut-qemu.py                 # all four scenarios, 10 cuts each
python3 tools/power-cut-qemu.py --cycles 50 update commit
python3 tools/power-cut-qemu.py boot            # no cuts: the CI boot test
python3 tools/power-cut-qemu.py rollback        # no cuts: a whole update through ruddi-sysd
python3 tools/power-cut-qemu.py --self-test     # offline parts only (tools/check.sh)
```

It needs `qemu-system-aarch64`, `sfdisk`, mtools (`mtype`) and `fsck.fat`.
Each run prints its random seed; `--seed` repeats the same cut times.
The disk image and one console log per boot stay in the `--work`
directory (a new temporary directory by default), so a failure can be read
afterwards. A boot takes about 25 s to the login prompt on a 4-core x86-64
machine without KVM.

## What it checks

The card is a 1 GiB raw image, so the first boot grows `/data` as it does on
a real card. Before each boot the script plays the Pi firmware: it reads
`autoboot.txt` from partition 1 of the image and boots the slot that the
firmware would boot (`[all]` normally, `[tryboot]` for a trial boot), with
that slot's `cmdline-a.txt` or `cmdline-b.txt`.

A boot is healthy when:

- `systemctl is-system-running --wait` says `running` (no failed units),
- `/data` is mounted as a writable ext4,
- the tryboot backend can read `autoboot.txt` (`get-committed`),
- `ruddictl diag` shows none of `config_fallback`, `data_unavailable` or
  `data_recreated`, which would mean the cut lost settings or data.

| Scenario | Where the power is cut | Passes when |
|---|---|---|
| `firstboot` | anywhere in the very first boot of a new card, including while `/data` is grown and created | the next boot is healthy |
| `running` | half the cycles anywhere during boot; the other half after a healthy boot, while ruddi-sysd saves the settings over and over (`ruddictl update mode manual` / `automatic` in a loop) | every boot is healthy and the settings are readable after the last cut |
| `update` | while `rauc install` writes the other slot | the device boots the same committed slot, healthy, every time, and a whole install works after the last cut |
| `commit` | on a trial boot, while the tryboot backend commits and un-commits the slot in a loop, so `autoboot.txt` is rewritten all the time | `autoboot.txt` is always one of its two valid states, `fsck.fat` finds nothing on partition 1 but the dirty flag, and the default slot boots healthy |

In `commit`, ruddi-sysd and the trial guard are stopped first, because they
would commit or roll back the trial by themselves.

## Whole update through ruddi-sysd (`rollback`)

This scenario cuts nothing. It runs an update the way a device does, with
the real ruddi-sysd, RAUC and tryboot backend, and the script as the
firmware:

1. `ruddictl update install` of a release that fails its health check on
   purpose (`bash tools/make-rollback-test-bundle.sh qemu-aarch64` makes it:
   the build's own system with the DNS server switched off). sysd installs
   it and restarts for the trial.
2. The trial boot runs the other slot. sysd's checks fail, and it gives up
   12 minutes after the start and restarts. The next normal boot must be the
   old slot with the old release, healthy.
3. `ruddictl update install` of the build's real bundle. On its trial boot
   sysd must commit it within a minute or two, and normal boots must then use
   the new slot.

It takes about 20 minutes, mostly waiting for sysd to give up.

## What it cannot show

- **The firmware.** QEMU cannot run the Raspberry Pi firmware, so the script
  reads `autoboot.txt` as the firmware would, but how the real firmware
  treats a damaged file is spike S2 on hardware.
- **Torn writes.** A cut here loses whatever the guest had not written yet,
  but every write the guest made reaches the image whole. An SD card can
  tear a write, reorder writes in its own cache, or lose data it was moving
  for wear levelling. Only the rig shows those.
- **Pi hardware:** watchdog, LED, the reset button and Wi-Fi are not
  emulated.

## Results

| Date | Image | Cuts per scenario | Result |
|---|---|---|---|
| 2026-12-28 | v0.0.13 qemu-aarch64 (ruddi-core 0.8.0, web UI 0.5.0), clean build | 20 each: firstboot, running, update, commit (seed 20261229) | 80 cuts, all passed. One cut 5.9 s into the first boot left data-prepare to grow `/data` on the next boot, which it did. |
| 2026-12-28 | same image | rollback (seed 8) | Passed: the failing release went back to slot A by itself 726 s after its trial start; the good release was committed in slot B 84 s after its trial start. |
| 2026-12-29 | v0.0.15 qemu-aarch64 (ruddi-core 0.9.1, web UI 0.5.0, hardening: firewall, system call filters, Landlock, RAUC for root only), clean build | 20 each: firstboot, running, update, commit (seed 20261230) | 80 cuts, all passed. |
| 2026-12-29 | same image | rollback | Passed: the failing release went back to slot A by itself 730 s after its trial start; the good release was committed in slot B 103 s after its trial start. |
| 2026-12-30 | v0.1.0-rc.2 qemu-aarch64 (ruddi-core 0.9.2, web UI 0.6.0, hardening), development login | 20 each: firstboot, running, update, commit (seed 20261232) | 80 cuts, all passed. |
| 2026-12-30 | same image | rollback | Passed: the failing release went back to slot A by itself 733 s after its trial start; the good release was committed in slot B 99 s after its trial start. |
| 2026-12-30 | v0.1.0-rc.6 qemu-aarch64 built from scratch (ruddi-core 0.9.5, web UI 0.8.1, password login with PAM), development login | 20 each: firstboot, running, update, commit (seed 20261236) | 80 cuts, all passed. |
| 2026-12-30 | same image | rollback | Passed: the failing release went back to slot A by itself 735 s after its trial start; the good release was committed in slot B 117 s after its trial start. |
