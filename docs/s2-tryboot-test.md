# Spike S2: tryboot A/B on real hardware

The A/B switch can only be tested on real boards, because QEMU does not run
the Raspberry Pi firmware. This is the procedure from plan section 12 (S2).
**Start with a Pi 1 or Zero**: tryboot there is undocumented, and the answer
decides whether the rpi1 build needs the U-Boot fallback (plan R12). Then Pi 2,
Pi 3 (or Zero 2 W), Pi 4 and Pi 5.

## What you need

- A development image of the board's build: `tools/build.sh --dev rpi1`
  (root can log in on the console without a password; never ship this).
- A second bundle with a different version, from the same build:
  `RUDDI_VERSION=0.0.2-s2 tools/build.sh --dev rpi1`, then copy
  `output/rpi1/images/ruddi-os-v0.0.2-rpi1-s2.raucb` (named
  `ruddi-os-rpi1-0.0.2-s2.raucb` before 0.0.13) to a FAT32 USB stick or
  a web server on the LAN. To install from the stick:
  `mkdir /tmp/usb`, `mount /dev/sda1 /tmp/usb`,
  `rauc install /tmp/usb/<file>.raucb`.
- Images older than 0.0.6-s2 need two workarounds: `mount -t tmpfs tmpfs /mnt`
  before `rauc install` (again after every reboot), and
  `systemctl reboot --reboot-argument='0 tryboot'` instead of
  `ruddi-tryboot-reboot`. What counts is the version that is running, not
  the bundle's.
- A USB serial adapter on GPIO 14/15 (115200 8N1) is the most useful tool:
  the firmware and kernel messages show which partition booted.
- For test 7, a way to cut power (a smart plug or relay).

Write the first image to the card, boot, log in as root.

## Tests

Record the result of each test per board in the table at the end.

1. **Baseline.** `cat /proc/cmdline` shows `rauc.slot=A`.
   `rauc status` shows A booted, A primary, both good.
   `/usr/lib/rauc/ruddi-tryboot-backend get-primary` prints `A`.
   On Pi 4/5 only: `od -An -tu4 /proc/device-tree/chosen/bootloader/partition`
   shows 2. Record whether `/proc/device-tree/chosen/bootloader/tryboot`
   exists on this model.

2. **Install.** `rauc install /path/to/ruddi-os-v0.0.2-<build>-s2.raucb`.
   Expect success, `rauc status` shows B as primary (pending) and
   `/run/ruddi/tryboot-pending` contains `B`. Mount partition 1 read-only and
   check `autoboot.txt` is unchanged (`boot_partition=2` under `[all]`).
   Mount partition 3 and check its `cmdline.txt` says `-06` and
   `rauc.slot=B`.

3. **Trial boot.** `ruddi-tryboot-reboot`. Expect: the board boots from
   partition 3, `/proc/cmdline` has `rauc.slot=B`, `/etc/os-release` shows
   `0.0.2-s2`. **This is the key result for Pi 1/Zero and Pi 2/3.**
   If it boots A instead, tryboot is not honoured on this model: record it,
   and stop here for this board.

4. **Fallback without commit.** Do not mark anything. `systemctl reboot`.
   Expect slot A (the trial flag lasts one boot).

5. **Commit.** Repeat 2 and 3, then `rauc status mark-good`. Expect
   `autoboot.txt` now has `boot_partition=3` under `[all]` and `2` under
   `[tryboot]`, and the file is still 64 bytes. `systemctl reboot`: expect B.

6. **Failed health check.** From B, install the first version's bundle (into
   A), trial-boot it, then `rauc status mark-bad` and `systemctl reboot`.
   Expect B, and `rauc status` shows A bad.

7. **Crash and hang during the trial.** Install and trial-boot again, then
   `echo 1 > /proc/sys/kernel/sysrq; echo c > /proc/sysrq-trigger` (kernel
   crash; `panic=10` reboots it). Expect the old slot. Repeat with
   `sysctl kernel.panic=0` first, so the crash does not reboot by itself:
   now only the hardware watchdog (armed by systemd, 15 s) can reset the
   board. Expect the old slot within about 20 s.

8. **Power cut during commit.** In a loop: install, trial-boot, then cut power
   at random moments around `rauc status mark-good`. After each cut the board
   must boot either slot, never neither. Run at least 100 cycles per board.
   Then corrupt `autoboot.txt` on purpose (write garbage into it from a PC)
   and record what the firmware does (boots partition 1? 2? nothing?).

9. **Hang before systemd.** Record whether a board that hangs before systemd
   starts the watchdog (for example a `cmdline.txt` with `init=/bin/false`
   in the trial slot) recovers by itself. This tells us whether we need the
   firmware to arm the watchdog earlier.

## Results

| Test | Pi 1 / Zero | Pi 2 | Pi 3 / Zero 2 W | Pi 4 | Pi 5 |
|---|---|---|---|---|---|
| 1 baseline | pass (B+, 0.0.1-s2 on A) | | | | |
| 2 install | pass, with a workaround (note 2) | | | | |
| 3 trial boot (tryboot honoured?) | **pass: tryboot honoured** (note 3) | | | | |
| 4 fallback without commit | not confirmed yet (note 4) | | | | |
| 5 commit | pass (note 5) | | | | |
| 6 failed health check | | | | | |
| 7 crash / watchdog | | | | | |
| 8 power cut, damaged autoboot.txt | | | | | |
| 9 hang before systemd | | | | | |

Firmware versions tested (`vcgencmd version`, and `rpi-eeprom-update` on
Pi 4/5):

- Pi 1 B+: rpi-firmware 063bcab6 (`start.elf` built 2025-12-08) in both
  slots and on partition 1.

### Pi 1 B+ notes (2026-12-27)

Board: Raspberry Pi 1 B+ v1.2 (2014), HDMI screen, no serial adapter.

1. **Boot needs `start.elf` on partition 1.** The first image (only
   `autoboot.txt` and `bootcode.bin` on partition 1) did not boot at all:
   power light only, no activity blinking, no picture. With `start.elf` and
   `fixup.dat` added, `bootcode.bin` accepts partition 1, reads
   `autoboot.txt` and boots slot A. The build now copies both (Pi 1-3).
   Which `start.elf` then runs, partition 1's or the slot's, is still open:
   the "which firmware" test image answers it (`dmesg`, line
   "Attached to firmware from").
2. **Install:** RAUC could not create its mount point under `/mnt/rauc` on
   the read-only root ("Read-only file system"). Worked after
   `mount -t tmpfs tmpfs /mnt`. Fixed from 0.0.6-s2: `mountprefix=/run/rauc`.
   Checked with a full install in the emulated Pi Zero: success, B pending,
   slot B `cmdline.txt` says `-06` and `rauc.slot=B`, `autoboot.txt`
   unchanged.
3. **Trial boot:** `ruddi-tryboot-reboot` failed with "Too many arguments."
   (systemd 262 refuses `systemctl reboot "0 tryboot"`). Worked with
   `systemctl reboot --reboot-argument='0 tryboot'`: the Pi booted
   partition 3 and showed 0.0.4-s2. Fixed from 0.0.6-s2; in the emulator the
   kernel logs "Restarting system with command '0 tryboot'".
   `tools/test/test-tryboot-reboot.sh` now checks the form against the
   image's own `systemctl`.
4. A plain `systemctl reboot` came back on 0.0.1-s2 (A), but it is not clear
   whether a trial boot had run before it. To be confirmed in the next round
   (from B, trial-boot the new version in A, then a plain reboot must return
   to B).
5. After a second trial boot into B, `rauc status mark-good` ("Marked slot
   rootfs.1 as good"), then `systemctl reboot`: the Pi stayed on 0.0.4-s2.
   Running mark-good again prints the same message. `autoboot.txt` after the
   commit was not inspected.

## If tryboot fails on a model

That build gets the fallback from plan R12: U-Boot with a redundant raw
environment, behind the same RAUC slot names and the same sysd contract
(docs/boot-and-update.md). Nothing in ruddi-core changes.

## Forced rollback through ruddi-sysd (from 0.0.13)

The release gate (plan section 10) asks for one real update with a forced
rollback on each build. `bash tools/make-rollback-test-bundle.sh <build>`
makes `ruddi-os-v<version>-<build>-rollback-test.raucb`: the build's system
with the DNS server switched off and the web UI removed, so the checks after
the trial boot fail. (The 0.0.13 one for the Pi 1 was made by hand and only
lacks the web UI.)

1. Run the previous release on the device. Copy both bundles to `/data`
   (USB stick: `mkdir /tmp/usb`, `mount /dev/sda1 /tmp/usb`,
   `cp /tmp/usb/*.raucb /data/`).
2. `ruddictl update install --yes /data/<file>-rollback-test.raucb`. The
   device restarts into the other slot, the checks fail, and about 12 minutes
   after that start it restarts into the release it came from by itself.
   `ruddictl update status` tells what happened.
3. `ruddictl update install --yes /data/<file>.raucb` with the real bundle.
   It restarts, passes its checks, and is kept a minute later.
4. `rm /data/*.raucb`.

`tools/power-cut-qemu.py rollback` runs the same steps in QEMU.
