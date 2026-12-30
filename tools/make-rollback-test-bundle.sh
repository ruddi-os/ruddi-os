#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Makes an update bundle that is meant to fail its health check, for the
# forced-rollback test on a real device (plan section 10, hardware gate).
# It is the build's own system with the DNS server switched off (and the web
# UI removed), so ruddi-sysd's checks after the trial boot fail and the
# device must go back to the release it came from by itself, without anyone
# touching it.
#
# Usage: bash tools/make-rollback-test-bundle.sh <build> [version]
#   <build>    rpi1 | rpi2 | rpi3-5 | qemu-aarch64, already built
#   [version]  default: the build's version with "-rollback-test" added, so
#              it is newer than the release before and older than the build
#              itself (semantic version order)
# Output: output/<build>/images/ruddi-os-v<version>-<build>-rollback-test.raucb
# Signed with the same key as the build's own bundle (RUDDI_RAUC_KEY_DIR, or
# the development key in output/<build>/ruddi-dev-keys).
#
# Test: install the build's release on the device, then this bundle with
# `ruddictl update install --yes /data/<file>`. The device restarts into it,
# the checks fail ("DNS does not answer"), and about 12 minutes after that
# start it restarts into the release it came from. Then install the real
# bundle of the same build: it must be accepted and kept.

set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
build=${1:?usage: tools/make-rollback-test-bundle.sh <build> [version]}
out="$root/output/$build"
images="$out/images"
host="$out/host"
if [ ! -s "$images/rootfs.squashfs" ] || [ ! -s "$images/boot-a.vfat" ]; then
	echo "make-rollback-test-bundle: build $build first (tools/build.sh $build)" >&2
	exit 1
fi

conf="$out/target/usr/lib/ruddi/build.conf"
built=$(sed -n 's/^RUDDI_VERSION=//p' "$conf")
version=${2:-$built-rollback-test}
case $version in
*-*) ;;
*) echo "make-rollback-test-bundle: '$version' needs a suffix (like 0.1.0-rollback-test)" >&2; exit 1 ;;
esac
# shellcheck source=board/ruddi/common/version.sh
. "$root/board/ruddi/common/version.sh"
version=$(RUDDI_VERSION=$version ruddi_version)
name=$(ruddi_image_name "$version" "$build")
keys=${RUDDI_RAUC_KEY_DIR:-$out/ruddi-dev-keys}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/bundle"

# fakeroot keeps the owners and modes of every file through the round trip.
cat >"$work/edit.sh" <<EOF
set -eu
"$host/bin/unsquashfs" -q -d "$work/root" "$images/rootfs.squashfs" >/dev/null
r="$work/root"
ln -sf /dev/null "\$r/etc/systemd/system/ruddi-dnsd.service"
rm -rf "\$r/usr/share/ruddi/ui"
sed -i "s/^RUDDI_VERSION=.*/RUDDI_VERSION=$version/" "\$r/usr/lib/ruddi/build.conf"
sed -i -e "s/^PRETTY_NAME=.*/PRETTY_NAME=\"RuDDI OS $version ($build, DNS off for a rollback test)\"/" \
	-e "s/^VERSION_ID=.*/VERSION_ID=$version/" \
	-e "s/^IMAGE_VERSION=.*/IMAGE_VERSION=$version/" "\$r/usr/lib/os-release"
"$host/bin/mksquashfs" "\$r" "$work/bundle/rootfs.squashfs" -noappend -b 128K -comp zstd -quiet >/dev/null
EOF
"$host/bin/fakeroot" -- sh "$work/edit.sh"

cp "$images/boot-a.vfat" "$work/bundle/boot.vfat"
install -m 0755 "$root/board/ruddi/common/rauc/hook.sh" "$work/bundle/hook.sh"
cat >"$work/bundle/manifest.raucm" <<EOF
[update]
compatible=ruddi-$build
version=$version
build=$(date -u +%Y%m%d%H%M%S)

[bundle]
format=verity

[hooks]
filename=hook.sh

[image.rootfs]
filename=rootfs.squashfs

[image.boot]
filename=boot.vfat
hooks=post-install
EOF
rm -f "$images/$name.raucb"
PATH="$host/bin:$host/sbin:$PATH" rauc bundle \
	--cert="$keys/signing.cert.pem" --key="$keys/signing.key.pem" \
	"$work/bundle" "$images/$name.raucb" >/dev/null
echo "make-rollback-test-bundle: $images/$name.raucb"
