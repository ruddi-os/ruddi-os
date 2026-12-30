#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Runs the real post-image.sh on stand-in build outputs (fake firmware and
# kernel, a tiny SquashFS root) and checks the result:
#  - partition numbers, types, sizes and PARTUUIDs (the on-device contract);
#  - autoboot.txt on partition 1 and each slot's cmdline.txt;
#  - the RAUC bundle is signed by the dev CA and carries the hook;
#  - the bundle hook rewrites cmdline.txt correctly for slot B;
#  - data-prepare's sfdisk commands grow partitions 4 and 7 to the end of a
#    bigger card.
# Needs: genimage (v20, as in Buildroot 2026.11), mtools, dosfstools,
# e2fsprogs, squashfs-tools, sfdisk, openssl, rauc, jq.

set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

pass=0
fail=0
check() { # description expected actual
	if [ "$2" = "$3" ]; then
		pass=$((pass + 1))
	else
		fail=$((fail + 1))
		echo "FAIL: $1: expected '$2', got '$3'"
	fi
}

build=rpi3-5
bin="$work/images"
mkdir -p "$bin/rpi-firmware/overlays" "$work/build" "$work/rootfs/etc"

# Stand-ins for what Buildroot would have produced.
for f in bootcode.bin start.elf fixup.dat start_cd.elf fixup_cd.dat start4.elf fixup4.dat config.txt cmdline.txt; do
	echo "fake $f" >"$bin/rpi-firmware/$f"
done
echo "fake overlay" >"$bin/rpi-firmware/overlays/disable-bt.dtbo"
for dtb in bcm2710-rpi-3-b bcm2711-rpi-4-b bcm2712-rpi-5-b; do
	echo "fake dtb" >"$bin/$dtb.dtb"
done
head -c 1048576 /dev/urandom >"$bin/Image.gz"
echo "RuDDI OS test root" >"$work/rootfs/etc/issue"
mksquashfs "$work/rootfs" "$bin/rootfs.squashfs" -comp zstd -quiet -noappend >/dev/null

export BASE_DIR="$work"
export BUILD_DIR="$work/build"
export RUDDI_VERSION=v0.1.0-test
sh "$root/tools/gen-dev-keys.sh" "$work/ruddi-dev-keys" 2>/dev/null >/dev/null
bash "$root/board/ruddi/common/post-image.sh" "$bin" "$root/board/ruddi/$build" >"$work/post-image.log" 2>&1 || {
	cat "$work/post-image.log"
	exit 1
}

img="$bin/ruddi-os-v0.1.0-$build-test.img"
bundle="$bin/ruddi-os-v0.1.0-$build-test.raucb"
check "image exists" yes "$([ -s "$img" ] && echo yes)"
check "bundle exists" yes "$([ -s "$bundle" ] && echo yes)"
check "checksums" 2 "$(wc -l <"$bin/SHA256SUMS")"

# Partition table.
table=$(sfdisk -J "$img")
check "disk signature" "0x52554444" "$(jq -r .partitiontable.id <<<"$table")"
check "label" dos "$(jq -r .partitiontable.label <<<"$table")"
check "partition count" 7 "$(jq '.partitiontable.partitions | length' <<<"$table")"
mib=$((1024 * 1024 / 512))
expect_part() { # number type size_mib (0 = any) bootable
	local p
	p=$(jq -c --arg n "$img$1" '.partitiontable.partitions[] | select(.node == $n)' <<<"$table")
	check "p$1 type" "$2" "$(jq -r .type <<<"$p")"
	if [ "$3" -ne 0 ]; then
		check "p$1 size" $(($3 * mib)) "$(jq -r .size <<<"$p")"
	fi
	check "p$1 start aligned to 4 MiB" 0 $(($(jq -r .start <<<"$p") % (4 * mib)))
	check "p$1 bootable" "$4" "$(jq -r '.bootable // false' <<<"$p")"
}
expect_part 1 c 16 true
expect_part 2 c 64 false
expect_part 3 c 64 false
# genimage marks the extended partition as type 0x0f (extended, LBA).
check "p4 type" f "$(jq -r --arg n "${img}4" '.partitiontable.partitions[] | select(.node == $n) | .type' <<<"$table")"
expect_part 5 83 256 false
expect_part 6 83 256 false
expect_part 7 83 64 false

# Partition contents.
offset_of() { jq -r --arg n "$img$1" '.partitiontable.partitions[] | select(.node == $n) | .start * 512' <<<"$table"; }
fat_cat() { mtype -i "$img@@$(offset_of "$1")" "::$2"; }
check "autoboot.txt" "$(cat "$root/board/ruddi/common/autoboot.txt")" "$(fat_cat 1 autoboot.txt)"
check "bootcode.bin on p1" "fake bootcode.bin" "$(fat_cat 1 bootcode.bin)"
check "start.elf on p1, so bootcode.bin counts it as bootable" "fake start.elf" "$(fat_cat 1 start.elf)"
check "fixup.dat on p1" "fake fixup.dat" "$(fat_cat 1 fixup.dat)"
check "slot A keeps its own start.elf" "fake start.elf" "$(fat_cat 2 start.elf)"
check "no bootcode.bin in slot A" no "$(mdir -i "$img@@$(offset_of 2)" ::bootcode.bin >/dev/null 2>&1 && echo yes || echo no)"
check "kernel in slot B" yes "$(mdir -i "$img@@$(offset_of 3)" ::kernel8.img >/dev/null 2>&1 && echo yes)"
check "config.txt is ours" "$(cat "$root/board/ruddi/$build/config.txt")" "$(fat_cat 2 config.txt)"
cmd_a=$(fat_cat 2 cmdline.txt)
cmd_b=$(fat_cat 3 cmdline.txt)
check "slot A root" yes "$(grep -q 'root=PARTUUID=52554444-05 ' <<<"$cmd_a" && echo yes)"
check "slot A name" yes "$(grep -q 'rauc.slot=A ' <<<"$cmd_a" && echo yes)"
check "slot B root" yes "$(grep -q 'root=PARTUUID=52554444-06 ' <<<"$cmd_b" && echo yes)"
check "slot B name" yes "$(grep -q 'rauc.slot=B ' <<<"$cmd_b" && echo yes)"
check "no placeholders left" 0 "$(grep -c @ <<<"$cmd_a$cmd_b" || true)"
check "panic reboot" yes "$(grep -q 'panic=10' <<<"$cmd_a" && echo yes)"
check "memory cgroup turned back on" yes "$(grep -q ' cgroup_enable=memory ' <<<"$cmd_a" && grep -q ' cgroup_enable=memory ' <<<"$cmd_b" && echo yes)"
dd if="$img" of="$work/rootfs-b" bs=512 skip=$(($(offset_of 6) / 512)) count=$((256 * mib)) status=none
check "rootfs-b holds the SquashFS" "$(head -c 4 "$bin/rootfs.squashfs" | od -An -tx1)" "$(head -c 4 "$work/rootfs-b" | od -An -tx1)"
dd if="$img" of="$work/data" bs=512 skip=$(($(offset_of 7) / 512)) count=$((64 * mib)) status=none
check "data is ext4" "ruddi-data" "$(dumpe2fs -h "$work/data" 2>/dev/null | sed -n 's/^Filesystem volume name: *//p')"

# The bundle verifies against the development CA with the purpose check the
# device uses (system.conf.in), and fails with another CA or purpose.
purpose=$(sed -n 's/^check-purpose=//p' "$root/board/ruddi/common/rauc/system.conf.in")
check "system.conf checks the purpose" codesign "$purpose"
rauc_conf() { # keyring purpose
	printf '[system]\ncompatible=ruddi-%s\nbootloader=noop\n[keyring]\npath=%s\ncheck-purpose=%s\n' "$build" "$1" "$2" >"$work/system.conf"
	echo "$work/system.conf"
}
info=$(rauc info --conf="$(rauc_conf "$work/ruddi-dev-keys/ca.cert.pem" "$purpose")" --output-format=json "$bundle" 2>/dev/null)
check "bundle compatible" "ruddi-$build" "$(jq -r .compatible <<<"$info")"
check "bundle version" "0.1.0-test" "$(jq -r .version <<<"$info")"
check "boot image runs the post-install hook" post-install "$(jq -r '.images[] | select(has("boot")) | .boot.hooks | join(" ")' <<<"$info")"
check "bundle carries hook.sh" yes "$(unsquashfs -l "$bundle" 2>/dev/null | grep -qx 'squashfs-root/hook.sh' && echo yes)"
check "bundle images" "boot rootfs" "$(jq -r '[.images[] | keys[0]] | sort | join(" ")' <<<"$info")"
sh "$root/tools/gen-dev-keys.sh" "$work/other-keys" >/dev/null 2>&1
check "bundle rejected by another CA" fail \
	"$(rauc info --conf="$(rauc_conf "$work/other-keys/ca.cert.pem" "$purpose")" "$bundle" >/dev/null 2>&1 && echo ok || echo fail)"
check "bundle rejected without code-signing purpose" fail \
	"$(rauc info --conf="$(rauc_conf "$work/ruddi-dev-keys/ca.cert.pem" smimesign)" "$bundle" >/dev/null 2>&1 && echo ok || echo fail)"

# The bundle hook points a slot-B install at rootfs-b.
mkdir -p "$work/slot"
cp "$bin/cmdline-a.txt" "$work/slot/cmdline.txt"
echo "root=PARTUUID=52554444-05 rootfstype=squashfs ro rauc.slot=A quiet" >"$work/cmdline"
RUDDI_CMDLINE="$work/cmdline" RAUC_SLOT_CLASS=boot RAUC_SLOT_BOOTNAME=B RAUC_SLOT_MOUNT_POINT="$work/slot" \
	sh "$root/board/ruddi/common/rauc/hook.sh" slot-post-install
check "hook: slot B cmdline" "$(cat "$bin/cmdline-b.txt")" "$(cat "$work/slot/cmdline.txt")"
RUDDI_CMDLINE="$work/cmdline" RAUC_SLOT_CLASS=rootfs RAUC_SLOT_BOOTNAME=B RAUC_SLOT_MOUNT_POINT="$work/nowhere" \
	sh "$root/board/ruddi/common/rauc/hook.sh" slot-post-install
check "hook: ignores rootfs slots" 0 $?

# First boot on a bigger card: grow the extended and data partitions.
cp "$img" "$work/card.img"
truncate -s 2G "$work/card.img"
echo ", +" | sfdisk --quiet --no-reread --no-tell-kernel -N 4 "$work/card.img"
echo ", +" | sfdisk --quiet --no-reread --no-tell-kernel -N 7 "$work/card.img"
card=$(sfdisk -J "$work/card.img")
end_of() { jq -r --arg n "$work/card.img$1" '.partitiontable.partitions[] | select(.node == $n) | .start + .size' <<<"$card"; }
total=$(($(stat -c %s "$work/card.img") / 512))
check "grow: p4 reaches the end" "$total" "$(end_of 4)"
check "grow: p7 reaches the end" "$total" "$(end_of 7)"
check "grow: p5 unchanged" "$(jq -r --arg n "${img}5" '.partitiontable.partitions[] | select(.node == $n) | .start' <<<"$table")" \
	"$(jq -r --arg n "$work/card.img5" '.partitiontable.partitions[] | select(.node == $n) | .start' <<<"$card")"
check "grow: disk signature kept" "0x52554444" "$(jq -r .partitiontable.id <<<"$card")"
echo ", +" | sfdisk --quiet --no-reread --no-tell-kernel -N 7 "$work/card.img"
check "grow: idempotent" "$card" "$(sfdisk -J "$work/card.img")"

echo "image layout: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
