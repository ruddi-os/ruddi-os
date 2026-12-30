#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Boots the qemu-aarch64 build: same disk layout and userspace as the Pi
# builds, with the kernel loaded directly (QEMU cannot run the Pi firmware,
# so tryboot is not exercised here; that is spike S2 on hardware).
# The disk is a copy grown to 1 GiB, so first boot grows /data as on a card.
# DNS on the guest is forwarded to localhost:5353 (udp).
#
# Usage: tools/run-qemu.sh [output/qemu-aarch64/images]

set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
images=${1:-$root/output/qemu-aarch64/images}
img=
for f in "$images"/ruddi-os-v*-qemu-aarch64*.img; do
	img=$f
done
[ -e "$img" ] || { echo "run-qemu.sh: no image in $images (tools/build.sh qemu-aarch64)" >&2; exit 1; }
disk="$images/qemu-disk.img"

cp "$img" "$disk"
truncate -s 1G "$disk"

exec qemu-system-aarch64 \
	-M virt -cpu cortex-a53 -smp 2 -m 512 -nographic \
	-kernel "$images/Image" \
	-append "$(cat "$images/cmdline-a.txt")" \
	-drive "file=$disk,if=virtio,format=raw" \
	-netdev user,id=net0,hostfwd=udp::5353-:53 \
	-device virtio-net-pci,netdev=net0
