#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Buildroot post-image script for every RuDDI OS build. Produces:
#   ruddi-os-v<version>-<build>.img      the disk image (genimage.cfg.in)
#   ruddi-os-v<version>-<build>.raucb    the signed RAUC update bundle
# A version with a suffix puts it last: 0.1.0-test on rpi1 gives
# ruddi-os-v0.1.0-rpi1-test.img (board/ruddi/common/version.sh).
#   SHA256SUMS
# Arguments: $1 = images directory, $2 = board/ruddi/<build> directory.

set -euo pipefail

BINARIES_DIR=$1
BOARD_DIR=$2
COMMON_DIR=$(cd "$(dirname "$0")" && pwd)

# shellcheck source=board/ruddi/common/layout.env
. "$COMMON_DIR/layout.env"
# shellcheck source=board/ruddi/rpi3-5/build.env
. "$BOARD_DIR/build.env"
# shellcheck source=board/ruddi/common/version.sh
. "$COMMON_DIR/version.sh"
VERSION=$(ruddi_version)
NAME=$(ruddi_image_name "$VERSION" "$RUDDI_BUILD")

boot_dir="$BINARIES_DIR/ruddi-boot"
bootsel_dir="$BINARIES_DIR/ruddi-bootsel"
rm -rf "$boot_dir" "$bootsel_dir"
mkdir -p "$boot_dir" "$bootsel_dir"

# Boot slot contents: firmware, kernel, DTBs, overlays, config.txt.
if [ -d "$BINARIES_DIR/rpi-firmware" ]; then
	for f in "$BINARIES_DIR"/rpi-firmware/*; do
		case "${f##*/}" in
		# bootcode.bin is read from partition 1 only (Pi 1-3); config.txt
		# and cmdline.txt come from this tree.
		bootcode.bin | config.txt | cmdline.txt) ;;
		*) cp -r "$f" "$boot_dir/" ;;
		esac
	done
	if [ -e "$BINARIES_DIR/rpi-firmware/bootcode.bin" ]; then
		cp "$BINARIES_DIR/rpi-firmware/bootcode.bin" "$bootsel_dir/"
		# bootcode.bin only counts a partition as bootable if start.elf is
		# on it. Without these the Pi 1 shows nothing and never reads
		# autoboot.txt (spike S2, Pi 1 B+). The slots keep their own copies.
		cp "$BINARIES_DIR/rpi-firmware/start.elf" \
			"$BINARIES_DIR/rpi-firmware/fixup.dat" "$bootsel_dir/"
	fi
fi
if [ -e "$BOARD_DIR/config.txt" ]; then
	cp "$BOARD_DIR/config.txt" "$boot_dir/config.txt"
fi
for dtb in "$BINARIES_DIR"/*.dtb; do
	[ -e "$dtb" ] && cp "$dtb" "$boot_dir/"
done
cp "$BINARIES_DIR/$RUDDI_KERNEL_IMAGE" "$boot_dir/$RUDDI_KERNEL_NAME"
cp "$COMMON_DIR/autoboot.txt" "$bootsel_dir/autoboot.txt"

# One cmdline.txt per slot. A bundle carries slot A's; its hook rewrites it
# when it is installed into slot B (board/ruddi/common/rauc/hook.sh).
for slot in A B; do
	case $slot in
	A) root_part=05 ;;
	B) root_part=06 ;;
	esac
	sed -e "s/@DISK_SIGNATURE@/$RUDDI_DISK_SIGNATURE/" \
		-e "s/@ROOT_PART@/$root_part/" \
		-e "s/@SLOT@/$slot/" \
		-e "s/@CONSOLE@/$RUDDI_CONSOLE/" \
		-e "s/@KERNEL_ARGS@/${RUDDI_KERNEL_ARGS:+ $RUDDI_KERNEL_ARGS}/" \
		"$COMMON_DIR/cmdline.txt.in" >"$BINARIES_DIR/cmdline-${slot,,}.txt"
done

file_list() { # directory, relative to BINARIES_DIR
	local f
	for f in "$BINARIES_DIR/$1"/*; do
		printf '\t\t\t"%s",\n' "$1/${f##*/}"
	done
}

genimage_cfg="$BINARIES_DIR/genimage.cfg"
awk -v boot="$(file_list ruddi-boot)" \
	-v bootsel="$(file_list ruddi-bootsel)" \
	-v image="$NAME.img" \
	-v sig="0x$RUDDI_DISK_SIGNATURE" '
	/^@BOOT_FILES@$/ { print boot; next }
	/^@BOOTSEL_FILES@$/ { print bootsel; next }
	{ gsub(/@IMAGE_NAME@/, image); gsub(/@DISK_SIGNATURE_HEX@/, sig); print }
' "$COMMON_DIR/genimage.cfg.in" >"$genimage_cfg"

rootpath_tmp=$(mktemp -d)
trap 'rm -rf "$rootpath_tmp"' EXIT
rm -rf "${BUILD_DIR:-$BINARIES_DIR/..}/genimage.tmp"
genimage \
	--rootpath "$rootpath_tmp" \
	--tmppath "${BUILD_DIR:-$BINARIES_DIR/..}/genimage.tmp" \
	--inputpath "$BINARIES_DIR" \
	--outputpath "$BINARIES_DIR" \
	--config "$genimage_cfg"

# Signed RAUC bundle (plan section 4.3). The boot image is slot A's.
if command -v rauc >/dev/null 2>&1; then
	keys=${RUDDI_RAUC_KEY_DIR:-${BASE_DIR:-$BINARIES_DIR/..}/ruddi-dev-keys}
	bundle_dir="$BINARIES_DIR/rauc-bundle"
	rm -rf "$bundle_dir"
	mkdir -p "$bundle_dir"
	cp "$BINARIES_DIR/rootfs.squashfs" "$bundle_dir/rootfs.squashfs"
	cp "$BINARIES_DIR/boot-a.vfat" "$bundle_dir/boot.vfat"
	install -m 0755 "$COMMON_DIR/rauc/hook.sh" "$bundle_dir/hook.sh"
	cat >"$bundle_dir/manifest.raucm" <<MANIFEST
[update]
compatible=ruddi-$RUDDI_BUILD
version=$VERSION
build=$(date -u -d "@${SOURCE_DATE_EPOCH:-$(date +%s)}" +%Y%m%d%H%M%S)

[bundle]
format=verity

[hooks]
filename=hook.sh

[image.rootfs]
filename=rootfs.squashfs

[image.boot]
filename=boot.vfat
hooks=post-install
MANIFEST
	rm -f "$BINARIES_DIR/$NAME.raucb"
	rauc bundle \
		--cert="$keys/signing.cert.pem" \
		--key="$keys/signing.key.pem" \
		"$bundle_dir" "$BINARIES_DIR/$NAME.raucb"
fi

(
	cd "$BINARIES_DIR"
	outputs=("$NAME.img")
	if [ -e "$NAME.raucb" ]; then
		outputs+=("$NAME.raucb")
	fi
	sha256sum "${outputs[@]}" >SHA256SUMS
)

echo "post-image: $BINARIES_DIR/$NAME.img"
