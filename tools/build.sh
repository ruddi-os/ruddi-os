#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Builds a RuDDI OS image.
#
# Usage: tools/build.sh [--dev] [--no-container] <build> [make arguments]
#   <build>         rpi1 | rpi2 | rpi3-5 | qemu-aarch64
#   --dev           add configs/fragments/dev.config (passwordless root on the
#                   console; for hardware spikes only, never for release)
#   --no-container  build on this machine instead of in tools/Dockerfile
#
# Output: output/<build>/images/ruddi-os-v<version>-<build>.img, .raucb and
# .cdx.json, the list of what is in it
# (RUDDI_VERSION=0.1.0-test gives ruddi-os-v0.1.0-<build>-test.img).
# Downloads are cached in dl/ and shared by all builds.

set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
dev=0
container=1
while [ $# -gt 0 ]; do
	case "$1" in
	--dev) dev=1 ;;
	--no-container) container=0 ;;
	-*) echo "build.sh: unknown option $1" >&2; exit 1 ;;
	*) break ;;
	esac
	shift
done
build=${1:?usage: tools/build.sh [--dev] [--no-container] rpi1|rpi2|rpi3-5|qemu-aarch64}
shift
[ -f "$root/configs/ruddi_${build}_defconfig" ] || { echo "build.sh: unknown build '$build'" >&2; exit 1; }

# The date in every file of the image, so that the same commit gives the same
# image (docs/reproducible-builds.md). It is also the earliest time the
# device's clock starts from, so it must not be Buildroot's own date.
# A checkout with changes that are not committed is not that commit: its date
# could be weeks old. Set SOURCE_DATE_EPOCH yourself to repeat such a build.
if [ -z "${SOURCE_DATE_EPOCH:-}" ]; then
	if git -C "$root" rev-parse --verify -q HEAD >/dev/null 2>&1 &&
		[ -z "$(git -C "$root" status --porcelain --untracked-files=no 2>/dev/null)" ]; then
		SOURCE_DATE_EPOCH=$(git -C "$root" log -1 --format=%ct)
	else
		SOURCE_DATE_EPOCH=$(date +%s)
		echo "build.sh: not a clean git checkout: using the current time (SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH)" >&2
	fi
fi
export SOURCE_DATE_EPOCH

if [ "$container" -eq 1 ]; then
	engine=$(command -v podman || command -v docker || true)
	[ -n "$engine" ] || { echo "build.sh: needs podman or docker (or --no-container)" >&2; exit 1; }
	"$engine" build --quiet --tag ruddi-os-builder "$root/tools" >/dev/null
	inner="sh tools/build.sh --no-container"
	[ "$dev" -eq 1 ] && inner="$inner --dev"
	# Files in output/ and dl/ must belong to the person running the build.
	case "$engine" in
	*podman) owner="--userns=keep-id" ;;
	*) owner="--user=$(id -u):$(id -g)" ;;
	esac
	# shellcheck disable=SC2086 # $inner and $owner are lists of words
	exec "$engine" run --rm $owner \
		--volume "$root:/src" --workdir /src --env HOME=/tmp \
		--env RUDDI_VERSION="${RUDDI_VERSION:-}" \
		--env RUDDI_UPDATE_URL="${RUDDI_UPDATE_URL:-}" \
		--env SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH" \
		ruddi-os-builder $inner "$build" "$@"
fi

# A release accepts updates signed with the release keys, whose public halves
# are in release-keys/. A card with other keys could never be updated, so a
# version without a suffix is not built without them.
if [ "$dev" -eq 0 ] && [ -z "${RUDDI_RAUC_KEYRING:-}" ]; then
	if [ -s "$root/release-keys/rauc-keyring.pem" ]; then
		export RUDDI_RAUC_KEYRING="$root/release-keys/rauc-keyring.pem"
		export RUDDI_UPDATE_KEYS="$root/release-keys/update-keys"
	else
		case "${RUDDI_VERSION:-0.0.0-dev}" in
		*-*) echo "build.sh: TEST KEYS: this image only accepts updates signed on this computer" >&2 ;;
		*)
			echo "build.sh: no release keys in release-keys/ (docs/building.md, \"Signing keys\")." >&2
			echo "  For a test, use --dev or a version such as $RUDDI_VERSION-test." >&2
			exit 1
			;;
		esac
	fi
fi

# Buildroot runs these directly; make sure they are executable even if the
# tree was copied without file modes.
sh "$root/tools/fix-modes.sh"
sh "$root/tools/fetch-buildroot.sh"
out="$root/output/$build"
export BR2_DL_DIR="$root/dl"
make -C "$root/buildroot" O="$out" BR2_EXTERNAL="$root" "ruddi_${build}_defconfig"
if [ "$dev" -eq 1 ]; then
	"$root/buildroot/support/kconfig/merge_config.sh" -m -O "$out" \
		"$out/.config" "$root/configs/fragments/dev.config"
	make -C "$root/buildroot" O="$out" olddefconfig
	echo "build.sh: DEVELOPMENT build: root can log in without a password" >&2
fi
# ruddi-core comes as a pinned tarball; say how to pin one before Buildroot
# fails on a missing hash.
if grep -q '^BR2_PACKAGE_RUDDI_CORE=y' "$out/.config"; then
	core_build=$(sed -n 's/^BR2_PACKAGE_RUDDI_CORE_BUILD="\(.*\)"/\1/p' "$out/.config")
	core_version=$(sed -n 's/^RUDDI_CORE_VERSION = //p' "$root/package/ruddi-core/ruddi-core.mk")
	if ! grep -q " ruddi-core-$core_version-$core_build\.tar\.gz\$" \
		"$root/package/ruddi-core/ruddi-core.hash"; then
		echo "build.sh: no ruddi-core tarball pinned for $core_build:" >&2
		echo "  run: sh tools/import-core.sh <dir with ruddi-core-*-$core_build.tar.gz>" >&2
		exit 1
	fi
fi
make -C "$root/buildroot" O="$out" "$@"
if [ $# -eq 0 ]; then
	sh "$root/tools/check-kernel-config.sh" "$out"
	# What is in the image, for every release (docs/reproducible-builds.md).
	list=$(sed -n 's/^[0-9a-f]*  \(ruddi-os-v.*\)\.img$/\1.cdx.json/p' "$out/images/SHA256SUMS")
	make --no-print-directory -s -C "$root/buildroot" O="$out" show-info >"$out/show-info.json"
	python3 "$root/buildroot/utils/generate-cyclonedx" --in-file "$out/show-info.json" |
		python3 "$root/tools/image-sbom.py" "$out" >"$out/images/$list"
	(cd "$out/images" && sha256sum "$list" >>SHA256SUMS)
fi
ls -l "$out"/images/ruddi-os-* 2>/dev/null || true
