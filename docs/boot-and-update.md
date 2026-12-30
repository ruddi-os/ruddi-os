# Boot and A/B updates

How a RuDDI OS device boots, how it switches between its two system slots,
and what the update service (`ruddi-sysd` in ruddi-core) must do. Plan
sections 4.2 to 4.6 are the requirements; this file is the design that meets
them, and the contract between ruddi-os and ruddi-core.

## Disk layout

MBR partition table, disk signature `0x52554444` ("RUDD"). Partition N is
`PARTUUID=52554444-0N`. Source of truth: `board/ruddi/common/genimage.cfg.in`
and `board/ruddi/common/layout.env`.

| # | Name | FS | Size | Mounted | Contents |
|---|---|---|---|---|---|
| 1 | bootsel | FAT16 | 16 MiB | only by the tryboot backend, briefly | `autoboot.txt`; on Pi 1-3 also `bootcode.bin`, `start.elf`, `fixup.dat` |
| 2 | boot-a | FAT16 | 64 MiB | no | firmware, kernel, DTBs, overlays, `config.txt`, `cmdline.txt` for slot A |
| 3 | boot-b | FAT16 | 64 MiB | no | the same for slot B |
| 4 | extended | | rest | | holds 5-7 |
| 5 | rootfs-a | SquashFS (zstd) | 256 MiB | `/` (ro) when A is booted | |
| 6 | rootfs-b | SquashFS (zstd) | 256 MiB | `/` (ro) when B is booted | |
| 7 | data | ext4 | 64 MiB, grown at first boot | `/data` (rw) | config, keys, RAUC state, SSH, Wi-Fi |

Partition numbers and sizes can never change in an update, so the root slots
are sized well above what the image needs today (spike S1 measures it).

Everything else is in RAM: `/run`, `/tmp` (32 MiB cap), `/var` (tmpfs filled
from a factory copy at boot), the journal.

The fixed disk signature means two RuDDI OS cards attached to one device at
the same time would clash. That is not a supported setup.

## How each model boots

| Build | Models | First stage | Reads `autoboot.txt` | Kernel |
|---|---|---|---|---|
| rpi1 | Pi 1, Zero, Zero W, CM1 | ROM → `bootcode.bin` on partition 1 | `bootcode.bin` (works on a Pi 1 B+, S2) | `kernel.img` |
| rpi2 | Pi 2 | ROM → `bootcode.bin` on partition 1 | `bootcode.bin` (S2) | `kernel7.img` |
| rpi3-5 | Pi 3, Zero 2 W, CM0, CM3 | ROM → `bootcode.bin` on partition 1 | `bootcode.bin` (S2) | `kernel8.img` |
| rpi3-5 | Pi 4, 400, CM4 | EEPROM bootloader | EEPROM | `kernel8.img` |
| rpi3-5 | Pi 5, 500, CM5 | EEPROM bootloader | EEPROM | `kernel8.img` (no `kernel_2712.img`, so the firmware falls back to it) |

On Pi 1-3, `bootcode.bin` reads `autoboot.txt` only if partition 1 also
holds `start.elf`: the firmware counts a partition as bootable only when
`start.elf` is on it. Without it a Pi 1 B+ showed nothing at all, not even
an LED error code (S2, 2026-12-27). So partition 1 carries `start.elf` and
`fixup.dat` from the same firmware as the slots.

`autoboot.txt` (slot A committed):

```
[all]
tryboot_a_b=1
boot_partition=2
[tryboot]
boot_partition=3
```

On a normal boot the firmware boots partition 2. When the previous reboot
set the one-shot tryboot flag (reboot argument `0 tryboot`), it boots partition 3
for that one boot. `tryboot_a_b=1` makes it read the ordinary `config.txt`
from whichever partition it picked, so both boot partitions are complete and
identical except for `cmdline.txt`.

Each slot's `cmdline.txt` names its own root and slot:

```
root=PARTUUID=52554444-05 rootfstype=squashfs ro rootwait rauc.slot=A panic=10 fsck.repair=yes net.ifnames=0 console=serial0,115200 console=tty1 quiet
```

No initramfs and no U-Boot. `panic=10` (and `kernel.panic_on_oops=1`) turn a
crash into a reboot, and systemd feeds the hardware watchdog (15 s), so a
trial boot that crashes or hangs ends in a reset, and the next boot is a
normal one.

## Switching slots: the tryboot backend

RAUC drives updates; `/usr/lib/rauc/ruddi-tryboot-backend` is its custom
bootloader backend (RAUC 1.15.2 has no built-in one for tryboot). It keeps
state in three places:

- **`autoboot.txt`**: the committed ("primary") slot. The only persistent boot
  state. Rewritten only to commit a slot that has booted, or to move away
  from a slot marked bad. Both states have the same length, so a rewrite
  overwrites one sector in place (opened without truncation) and never
  touches the FAT itself. Anything but the two known states is refused, not
  guessed at.
- **`/run/ruddi/tryboot-pending`**: RAUC asked for a slot to become primary.
  Lost on reboot by design.
- **`/data/rauc/bad-A`, `bad-B`**: slots marked bad (falls back to `/run` if
  `/data` is not writable).

| RAUC call | What the backend does |
|---|---|
| `get-primary` | the pending slot if there is one, else the slot in `autoboot.txt` |
| `get-current` | `rauc.slot=` from the kernel command line |
| `set-primary X` | if X is already committed: nothing. Else record X as pending. No FAT write. |
| `get-state X` | `bad` if X is marked bad, else `good` |
| `set-state X good` | clear the bad mark. If X is the booted slot and not committed: **commit X** (rewrite `autoboot.txt`). |
| `set-state X bad` | mark X bad, cancel a pending trial of X. If X is committed: commit the other slot (unless it is bad too, then refuse). |

`tools/test/test-tryboot-backend.sh` runs these rules through install,
trial, commit, failed trial, hang, install-during-trial and damaged-file
scenarios (37 checks, with dash and BusyBox ash).

## Update flow, and what ruddi-sysd does

1. `rauc install <bundle or URL>`. RAUC checks the signature against
   `/etc/rauc/keyring.pem` (code-signing certificates only, verity bundles
   only), marks the inactive slot bad, writes `rootfs` and `boot` into it, and
   runs the bundle's hook, which points the new boot slot's `cmdline.txt` at
   its own root (`board/ruddi/common/rauc/hook.sh`). Then it calls
   `set-primary`, which only records the slot as pending.
2. `ruddi-tryboot-reboot`: reboots with
   `systemctl reboot --reboot-argument="0 tryboot"`, only if an install is
   pending. (The older form `systemctl reboot "0 tryboot"` is refused by this
   systemd with "Too many arguments".)
3. The new slot boots once. sysd runs the health check (plan 4.3, step 4).
4. Pass: `rauc status mark-good`. The backend rewrites `autoboot.txt`; from
   now on normal boots use the new slot.
5. Fail: `rauc status mark-bad`, then a normal `systemctl reboot`. The old
   slot boots, because `autoboot.txt` never changed.
6. Hang or crash: the watchdog or `panic=10` resets the board, the tryboot
   flag is gone, the old slot boots.

**Contract for ruddi-sysd (ruddi-core):**

- Use only `rauc install`, `rauc status [--output-format=json]`,
  `rauc status mark-good|mark-bad|mark-active`, and `ruddi-tryboot-reboot`
  (or its one line, `systemctl reboot --reboot-argument="0 tryboot"`).
  Never edit `autoboot.txt` or the boot partitions directly. RAUC runs as
  its D-Bus service (`rauc.service`, started on demand), so installs and
  the backend run there, outside sysd's sandbox. RAUC's own
  `rauc-mark-good.service` is off: only sysd marks a slot good.
- `mark-active` on the other slot arms a trial of it (the manual rollback
  path): reboot with tryboot, then mark-good commits it. On the committed
  slot it clears an armed trial.
- `/usr/lib/rauc/ruddi-tryboot-backend get-committed` prints the slot that
  normal boots use, even while an install is pending.
- Trial guard: `ruddi-trial-guard.timer` runs 20 minutes after boot. If the
  booted slot is still not the committed one, it marks it bad and reboots
  normally, at most once per slot (`/data/rauc/trial-guard`). sysd may stop
  the timer when it takes charge of a longer trial itself.
- Partition 1 (`bootsel`): mount it only while holding `flock` on
  `/run/ruddi/tryboot.lock` (the backend mounts at `/run/ruddi/bootsel`),
  `noatime,nodev,nosuid,noexec`, read-only unless writing, then sync and
  unmount. `ruddi-provision.service` (from ruddi-core) is enabled in
  `sysinit.target` when the package installs it.
- `/usr/lib/ruddi/build.conf` has `RUDDI_UPDATE_URL` (may be empty), and
  `/usr/lib/ruddi/update-keys/*.pub` holds the update-manifest keys
  (minisign; none yet, so online updates stay off).
- A trial boot is: `rauc status` shows booted slot ≠ primary slot. Run the
  health check only then; on a normal boot `mark-good` is harmless (no write).
- Do not start an install while a trial is running. If one is started anyway,
  the backend first commits the running slot, because the install overwrites
  the old one.
- The RAUC `compatible` is `ruddi-rpi1`, `ruddi-rpi2`, `ruddi-rpi3-5` or
  `ruddi-qemu-aarch64`; read it from `/etc/rauc/system.conf` or
  `/usr/lib/ruddi/build.conf` (`RUDDI_BUILD`).
- SSH on/off: write the admin's public key to `/data/ssh/authorized_keys`,
  create `/data/ssh/enabled`, `systemctl start ruddi-ssh`. Off: remove
  `enabled`, `systemctl stop ruddi-ssh`. Passwords: create or remove
  `/data/ssh/password`, `systemctl restart ruddi-ssh`.
- Wi-Fi: write `/data/network/wpa_supplicant-wlan0.conf` (mode 0600), then
  `systemctl restart ruddi-wifi`. The unit starts by itself when `wlan0`
  appears and that file exists, so boards without Wi-Fi never wait for it.

**What the image provides for ruddi-core** (its `docs/os-contract.md`):

- `package/ruddi-core` installs `ruddi-sysd`, `ruddictl`, `ruddi-dnsd`,
  `ruddi-dhcpd`, `ruddi-apid`, `ruddi-listc` and `ruddi-login` in
  `/usr/bin`, the reference
  units, `/usr/lib/tmpfiles.d/ruddi-core.conf` and the data in
  `/usr/share/ruddi` (`oui.bin`, MAC vendor names for the API, since 0.8.0)
  from the pinned tarball, checked by hash. `tools/import-core.sh` pins a new version and refuses a
  tarball that lacks any file the package installs.
- `package/ruddi-webui` installs the built web interface in
  `/usr/share/ruddi/ui` (one tarball for every board, pinned by hash with
  `tools/import-webui.sh`). `ruddi-apid` serves it, with the `.br` and `.gz`
  copies next to the files. Without it `GET /healthz` answers 503, so the
  health check after an update would fail: every image with ruddi-apid
  needs it.
- Users and groups in the flat files, all without login: group `ruddi-sysd`
  (member `ruddi-api`); users with their own groups `ruddi-api` (runs
  `ruddi-apid`, reads `/data/history` and the DNS control socket through its
  group), `ruddi-dns` (runs `ruddi-dnsd` and the list updates, owns
  `/data/lists`), `ruddi-dhcp` (runs `ruddi-dhcpd`, owns `/data/state/dhcp`)
  and `ruddi-net`. They exist before `systemd-tmpfiles-setup`, which gives
  those directories their groups.
- `ruddi-restore-time.service`, `ruddi-provision.service`,
  `ruddi-network-setup.service` (sysinit), `ruddi-sysd.socket`,
  `ruddi-dnsd-control.socket`, `ruddi-apid.socket` (sockets),
  `ruddi-sysd.service`, `ruddi-dnsd.service`, `ruddi-apid.service`,
  `ruddi-dhcpd.service`, `ruddi-ra-watch.service` and `ruddi-lists.timer`
  are enabled by the image's preset policy
  (`/usr/lib/systemd/system-preset/10-ruddi.preset`, written by
  `post-build.sh`). `ruddi-dhcpd.service` starts only while DHCP is on
  (it needs `/run/ruddi/dhcpd.toml`, which sysd writes then).
  `ruddi-lists.service` runs only from its timer or when sysd starts it;
  `ruddi-update-fetch.service` is static and only sysd starts it. Units a
  package installs but RuDDI OS does not run (stock `dropbear`,
  `wpa_supplicant*`, `systemd-networkd-wait-online`) are disabled there.
- Web: `ruddi-apid.socket` listens on ports 80 and 443 (IPv4 and IPv6);
  nothing else in the image may. Port 80 redirects to HTTPS except
  `/healthz`, which sysd's health check asks after an update.
  `/etc/os-release` has `VARIANT_ID` (`rpi1`, `rpi2`, `rpi3-5`, `qemu`) and
  `IMAGE_ID`/`IMAGE_VERSION`, which the web UI shows.
- DNS: `ruddi-dnsd` owns port 53. `/etc/resolv.conf` is
  `nameserver 127.0.0.1` and `::1`, and the `hosts:` line of
  `/etc/nsswitch.conf` is `files myhostname dns`, so the device itself
  resolves through it (list downloads, update checks). systemd-resolved
  stays only for mDNS (`ruddi.local`), with its stub listener, DNSSEC and
  DNS over TLS off. Buildroot puts `resolve` first on that line; with it
  there, resolved's DNSSEC checks on dnsd's answers made every list
  download fail on 0.1.0-rc.2 (`tools/list-download-qemu.py` tests it). `curl` (OpenSSL) and the CA bundle are in the image for
  `https://` block lists.
- `/usr/lib/clock-epoch` has the build time (`SOURCE_DATE_EPOCH` when set)
  as its mtime: the clock floor for systemd and `ruddi-restore-time`.
- Network settings: `ruddi-network-setup.service` runs once per boot, before
  systemd-networkd, `ruddi-wifi` and `ruddi-ssh`. It undoes an unconfirmed
  network change, sets the host name and writes
  `/run/systemd/network/10-ruddi-{wired,wireless}.network`. Those sort before
  the image's `/etc/systemd/network/20-wired.network` and
  `30-wireless.network`, which stay as the DHCP fallback when `/data` is
  missing. sysd applies changes with `networkctl reload`. The host name
  comes only from sysd: hostnamed is not in the image, and the fallback files
  set `UseHostname=no`.
- `RuntimeWatchdogSec=15s`, so the chain is BCM2835 watchdog, systemd, sysd.
- Users and group `ruddi-net` for sysd's unprivileged helpers.
- Console: agetty (util-linux) shows `/etc/issue` and then
  `/run/issue.d/*.issue`; `agetty --reload` refreshes a shown prompt. It
  starts `ruddi-login` instead of `login` (`getty@.service.d`,
  `serial-getty@.service.d`), so administrators of the web interface can sign
  in there.
- Passwords over SSH: Dropbear is built with PAM, and `/etc/pam.d/sshd` starts
  `ruddi-login`. The names of the administrators come from `/run/userdb`
  through nss-systemd (`passwd: files systemd` in `/etc/nsswitch.conf`), with
  `/usr/bin/ruddi-login` as their shell, which is in `/etc/shells`.
- LEDs: `/sys/class/leds/ACT` (and `PWR` where the board has one), with the
  `timer`, `heartbeat`, `pattern` and `default-on` triggers built in. GPIO:
  `/dev/gpiochip0` (character device uAPI v2), so sysd reads a reset button
  on a pin from its config, with pull-up bias. Avoid GPIO 2 and 3: they are
  I2C, used by RTC add-on boards.
- Time: ntpd-rs (`ntpd-rs.service`, user `ntpd-rs`). It reads
  `/data/ntp/ntp.toml` if that validates (`ntp-ctl validate --config`),
  else `/usr/share/ntpd-rs/ntp.toml`. sysd writes the file atomically,
  validates it first, and restarts the service. The defaults use IP
  addresses only (no DNS needed for time) and do not serve the LAN; add a
  `[[server]]` section for that. ntpd-rs clears the kernel's unsynchronised
  flag once synced, which is what sysd reads. Its state: `ntp-ctl status`
  (socket `/run/ntpd-rs/observe`, root only).
- tmpfs: `/tmp` 32 MiB, `/var` 64 MiB, the journal in `/run` 16 MiB.
- Console keyboard on the screen: Finnish/Swedish (`fi`) by default, loaded
  by systemd-vconsole-setup (`BR2_PACKAGE_SYSTEMD_VCONSOLE_DEFAULT_KEYMAP`).
  `loadkeys us` switches until the next boot; the PC keymaps of the common
  layouts are in `/usr/share/keymaps/i386`. The serial console and SSH use
  the layout of the computer you connect from.
- `/data/state` (0755), `/data/network`, `/data/ssh`, `/data/secrets`,
  `/data/rauc` (0700) and `/run/ruddi` (0755) come from tmpfiles; sysd
  creates `/data/config` itself.
- Time zone data in `/usr/share/zoneinfo`. `/etc/localtime` is a link to
  `/data/state/localtime`, which sysd points at the configured zone; without
  `/data` the link dangles and everything runs on UTC.
- Kernel: PSI, ZRAM (`zram0`), `raspberrypi-hwmon`, `/dev/kmsg`, packet
  sockets (`AF_PACKET`, for DHCP clients with no address yet), the GPIO
  character device,
  `rauc.slot=A|B` on the command line, and the memory cgroup controller, so
  `MemoryMax=` in the units applies. The Pi device tree adds
  `cgroup_disable=memory` to every boot; the Pi builds' `cmdline.txt` ends
  with `cgroup_enable=memory` (`RUDDI_KERNEL_ARGS` in `build.env`).

## Power loss

| Moment of the power cut | Result |
|---|---|
| During `rauc install` | Only the inactive slot is damaged; the next boot is the old slot. The install is retried. |
| After install, before the trial reboot | Normal boot of the old slot. Pending is lost (it was in `/run`). |
| During the trial boot | Normal boot of the old slot. |
| During the `autoboot.txt` commit | One sector is being rewritten. Either state is valid; a torn sector is the risk spike S2 measures (plan R13). Recovery: rewrite partition 1 from the release image. |
| During first-boot growth of `/data` | `ruddi-data-prepare` is idempotent and finishes on the next boot. |

## Recovery

If `autoboot.txt` is damaged the firmware's behaviour is what S2 records.
The fix is to write partition 1 again from any release image of the same
build (`dd` of the first 20 MiB, or copy `autoboot.txt` with any PC; it is a
FAT partition). The backend refuses to act on a damaged file rather than
guess which slot is good.

## Not covered by A/B

- `bootcode.bin`, `start.elf` and `fixup.dat` on partition 1 (Pi 1-3) are
  never updated by RAUC. They change rarely; a new set would be a separate,
  deliberate step. Whether the firmware runs partition 1's `start.elf` or
  the slot's is still being tested in S2.
- The Pi 4/5 EEPROM bootloader: separate, opt-in (plan 4.3).
