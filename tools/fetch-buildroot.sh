#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Fetches the pinned Buildroot release (tools/buildroot.version) into
# ./buildroot and checks that it is exactly the pinned commit.
# Buildroot is used as released, never forked (plan section 9.2).
#
# Usage: fetch-buildroot.sh [directory]   (default: <repo>/buildroot)

set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=tools/buildroot.version
. "$root/tools/buildroot.version"
dir=${1:-$root/buildroot}

if [ -d "$dir/.git" ]; then
	have=$(git -C "$dir" rev-parse HEAD)
	if [ "$have" = "$BUILDROOT_COMMIT" ]; then
		exit 0
	fi
	echo "fetch-buildroot: $dir is at $have, not $BUILDROOT_VERSION; remove it to refetch" >&2
	exit 1
fi

for url in $BUILDROOT_URLS; do
	rm -rf "$dir.tmp"
	if git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$BUILDROOT_VERSION" "$url" "$dir.tmp"; then
		have=$(git -C "$dir.tmp" rev-parse HEAD)
		if [ "$have" = "$BUILDROOT_COMMIT" ]; then
			mv "$dir.tmp" "$dir"
			echo "fetch-buildroot: Buildroot $BUILDROOT_VERSION ($BUILDROOT_COMMIT) in $dir" >&2
			exit 0
		fi
		echo "fetch-buildroot: $url gave $have for $BUILDROOT_VERSION, expected $BUILDROOT_COMMIT" >&2
	fi
done
rm -rf "$dir.tmp"
echo "fetch-buildroot: could not fetch Buildroot $BUILDROOT_VERSION" >&2
exit 1
