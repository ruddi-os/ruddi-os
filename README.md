# ruddi-os

The operating system layer of **RuDDI OS**: a read-only, A/B-updated
DNS, DHCP and IPAM appliance for every Raspberry Pi from Pi 1 to Pi 5.

This repository is a [Buildroot](https://buildroot.org) external tree. It
holds the board configuration, kernel options, partition layout, boot and
update machinery (Raspberry Pi firmware tryboot + RAUC), system services and
the image and bundle build. The RuDDI daemons come from ruddi-core and the
web UI from ruddi-webui, as hash-pinned release artifacts.

## Builds

| Build | Boards | Image |
|---|---|---|
| `rpi1` | Pi 1 A/A+/B/B+, Zero, Zero W, CM1 (ARMv6) | `ruddi-os-v<version>-rpi1.img` |
| `rpi2` | Pi 2 B (ARMv7) | `ruddi-os-v<version>-rpi2.img` |
| `rpi3-5` | Pi 3, Zero 2 W, CM0, CM3, Pi 4, 400, CM4, Pi 5, 500, CM5 (aarch64) | `ruddi-os-v<version>-rpi3-5.img` |
| `qemu-aarch64` | QEMU, for CI boot tests | `ruddi-os-v<version>-qemu-aarch64.img` |

Example: `ruddi-os-v0.1.0-rpi1.img.xz`. A version with a suffix puts the
suffix last: `RUDDI_VERSION=0.1.0-test` gives `ruddi-os-v0.1.0-rpi1-test.img`.

```sh
sh tools/build.sh rpi3-5     # needs podman or docker; see docs/building.md
make check                   # lint and tests, no image build
```

## What is in the image

- Read-only SquashFS root in two slots (A/B), switched by the Pi firmware's
  `tryboot` and RAUC, with automatic rollback if a new version does not come
  up healthy (docs/boot-and-update.md).
- `/data` (ext4) for configuration and state, grown to fill the card at first
  boot. Logs and everything else live in RAM.
- systemd, systemd-networkd (Ethernet, Wi-Fi client), mDNS as `ruddi.local`.
- Compressed swap in RAM (ZRAM) only; never swap on the card.
- Hardware watchdog, panic reboot, signed verity-format update bundles.
- SSH (Dropbear): off until turned on from the UI, with keys, or with the
  name and password of an administrator of the web interface.
- A login prompt on the screen for the same administrators.
- ruddi-core, pinned by hash (`tools/import-core.sh`, docs/building.md):
  `ruddi-sysd`, `ruddictl`, the DNS server `ruddi-dnsd` (sandboxed, port 53)
  and `ruddi-listc`, which updates the block lists daily.

## Status

Milestone M0 (spikes). The tree is complete enough to build, and its logic
is tested on the build host:

- all four defconfigs are checked against Buildroot 2026.11's Kconfig;
- the tryboot backend's decisions are tested through install, trial,
  commit, failed trial, hang and damaged-file scenarios;
- the disk image layout, the signed bundle and the bundle hook are checked
  by running the real post-image script on stand-in inputs;
- the unit policy is checked with `systemctl preset-all`, as Buildroot runs
  it, and the ruddi-core package through Buildroot's own download, hash
  check and install steps.

Next: first real builds (S1) and the tryboot test on hardware, Pi 1/Zero
first (docs/s2-tryboot-test.md).

## Layout

```
configs/             generated defconfigs; edit configs/fragments/
board/ruddi/common/  shared: kernel options, genimage layout, scripts, rootfs overlay, RAUC
board/ruddi/<build>/ per build: config.txt and build.env
package/             extra Buildroot packages (ruddi-core, ntpd-rs)
tools/               build container, build/check/test scripts
docs/                design notes, ADRs, hardware test plan
```

## License

AGPL-3.0-or-later, see `LICENSE`. Components in the images keep their own
licenses (`legal-info`).
