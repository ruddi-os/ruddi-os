#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# The same commit must give the same system (docs/reproducible-builds.md).
# Takes the finished build in output/<build> as the first one, moves it to
# output/<build>.first, builds everything again and compares. As slow as a
# build from scratch, and it needs as much disk space again.
#
# Usage: tools/repro-test.sh [--dev] [--no-container] <build>
#        tools/repro-test.sh --compare <images directory> <images directory>

set -eu

root=$(cd "$(dirname "$0")/.." && pwd)

files_in() { # rootfs.squashfs: a line with type, owner, size and hash per file
	dir=$(mktemp -d)
	unsquashfs -quiet -no-progress -dest "$dir/root" "$1" >/dev/null 2>&1 || true
	unsquashfs -lln "$1" | sort -k 6
	(cd "$dir/root" && find . -type f -exec sha256sum {} + | sort -k 2)
	rm -rf "$dir"
}

compare() {
	differs=0
	for name in rootfs.squashfs boot-a.vfat; do
		if cmp -s "$1/$name" "$2/$name"; then
			echo "repro-test: $name is the same"
		else
			echo "repro-test: $name differs" >&2
			differs=1
		fi
	done
	if ! cmp -s "$1/rootfs.squashfs" "$2/rootfs.squashfs"; then
		files_in "$1/rootfs.squashfs" >"$2/repro-first.txt"
		files_in "$2/rootfs.squashfs" >"$2/repro-second.txt"
		diff "$2/repro-first.txt" "$2/repro-second.txt" | head -n 40 >&2 || true
	fi
	return "$differs"
}

if [ "${1:-}" = --compare ]; then
	compare "${2:?}" "${3:?}"
	exit
fi

for build in "$@"; do :; done
out=$root/output/${build:?usage: tools/repro-test.sh [--dev] [--no-container] <build>}
[ -s "$out/images/rootfs.squashfs" ] || { echo "repro-test: build $build first (tools/build.sh)" >&2; exit 1; }
[ ! -e "$out.first" ] || { echo "repro-test: $out.first is in the way" >&2; exit 1; }
RUDDI_VERSION=$(unsquashfs -cat "$out/images/rootfs.squashfs" usr/lib/os-release | sed -n 's/^IMAGE_VERSION=//p')
export RUDDI_VERSION
mv "$out" "$out.first"
# The development key goes into the image.
mkdir -p "$out"
[ ! -d "$out.first/ruddi-dev-keys" ] || cp -a "$out.first/ruddi-dev-keys" "$out/"
sh "$root/tools/build.sh" "$@"
compare "$out.first/images" "$out/images"
