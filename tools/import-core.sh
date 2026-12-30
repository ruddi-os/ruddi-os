#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
# Pin a ruddi-core release in this tree. Takes the directory where
# ruddi-core's tools/package.sh left its output:
#   ruddi-core-<version>-<build>.tar.gz and .tar.gz.sha256
# checks each tarball against its .sha256 and its expected contents, copies
# it into the download directory (so no network is needed), and rewrites
# package/ruddi-core: the version in ruddi-core.mk and ruddi-core.hash.
# A build with no tarball gets no hash, so that build fails its hash check
# instead of using something unchecked.
# Usage: sh tools/import-core.sh <dir> [version]
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
src=${1:?usage: sh tools/import-core.sh <dir> [version]}
want=${2:-}
pkg=$root/package/ruddi-core
dl=${BR2_DL_DIR:-$root/dl}/ruddi-core

die() { echo "import-core: $*" >&2; exit 1; }

[ -d "$src" ] || die "no such directory: $src"

version=
found=
for build in rpi1 rpi2 rpi3-5; do
	for f in "$src"/ruddi-core-*-"$build".tar.gz; do
		[ -f "$f" ] || continue
		name=${f##*/}
		v=${name#ruddi-core-}
		v=${v%-"$build".tar.gz}
		case $v in
		'' | *[!0-9A-Za-z.+~-]*) die "unexpected file name: $name" ;;
		esac
		[ -n "$want" ] && [ "$v" != "$want" ] && continue
		if [ -z "$version" ]; then
			version=$v
		elif [ "$v" != "$version" ]; then
			die "several versions in $src ($version, $v): give the version"
		fi
		found="$found $build"
	done
done
[ -n "$version" ] || die "no ruddi-core-<version>-<build>.tar.gz in $src"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT INT TERM

# The files ruddi-core.mk installs; every tarball must have all of them.
mkvar() { # variable name in ruddi-core.mk; prints its words
	awk -v v="$1" '
		!on && $1 == v && $2 == "=" { on = 1; $1 = ""; $2 = "" }
		on { line = $0; more = sub(/\\$/, "", line); print line; if (!more) exit }
	' "$pkg/ruddi-core.mk"
}
{
	echo LICENSE
	for f in $(mkvar RUDDI_CORE_PROGRAMS); do echo "usr/bin/$f"; done
	for f in $(mkvar RUDDI_CORE_UNITS); do echo "usr/lib/systemd/system/$f"; done
	for f in $(mkvar RUDDI_CORE_TMPFILES); do echo "usr/lib/tmpfiles.d/$f"; done
	for f in $(mkvar RUDDI_CORE_DATA); do echo "usr/share/ruddi/$f"; done
} >"$tmp/want"
grep -q '^usr/bin/' "$tmp/want" || die "no RUDDI_CORE_PROGRAMS in ruddi-core.mk"

{
	echo "# ruddi-core $version, from ruddi-core's tools/package.sh."
	echo "# Written by tools/import-core.sh; do not edit by hand."
} >"$tmp/hash"

mkdir -p "$dl"
license=
for build in $found; do
	name=ruddi-core-$version-$build.tar.gz
	[ -f "$src/$name.sha256" ] || die "missing $name.sha256"
	sum=$(awk -v n="$name" '$2 == n || $2 == "*" n { print $1 }' "$src/$name.sha256")
	case $sum in
	[0-9a-f]*) [ ${#sum} -eq 64 ] || die "bad hash in $name.sha256" ;;
	*) die "no hash for $name in $name.sha256" ;;
	esac
	actual=$(sha256sum "$src/$name" | awk '{ print $1 }')
	[ "$actual" = "$sum" ] || die "$name does not match $name.sha256"

	tar -tzf "$src/$name" >"$tmp/list" || die "$name is not a gzip tarball"
	while read -r want_file; do
		grep -qxF "./$want_file" "$tmp/list" ||
			die "$name has no $want_file"
	done <"$tmp/want"
	if grep -v '^\./' "$tmp/list" | grep -q .; then
		die "$name: every path must start with ./ (as package.sh makes it)"
	fi

	# Buildroot checks the license text by hash too (legal-info).
	lic=$(tar -xzOf "$src/$name" ./LICENSE | sha256sum | awk '{ print $1 }')
	if [ -z "$license" ]; then
		license=$lic
	elif [ "$lic" != "$license" ]; then
		die "$name has a different LICENSE from the other builds"
	fi

	cp "$src/$name" "$dl/$name.tmp"
	mv "$dl/$name.tmp" "$dl/$name"
	printf 'sha256  %s  %s\n' "$sum" "$name" >>"$tmp/hash"
	echo "import-core: $name ok"
done

printf 'sha256  %s  LICENSE\n' "$license" >>"$tmp/hash"

sed "s/^RUDDI_CORE_VERSION = .*/RUDDI_CORE_VERSION = $version/" \
	"$pkg/ruddi-core.mk" >"$tmp/mk"
grep -q "^RUDDI_CORE_VERSION = $version\$" "$tmp/mk" ||
	die "could not set the version in ruddi-core.mk"
cp "$tmp/mk" "$pkg/ruddi-core.mk"
cp "$tmp/hash" "$pkg/ruddi-core.hash"

missing=
for build in rpi1 rpi2 rpi3-5; do
	case " $found " in *" $build "*) ;; *) missing="$missing $build" ;; esac
done
echo "import-core: pinned ruddi-core $version"
[ -z "$missing" ] || echo "import-core: no tarball for:$missing (those builds will fail their hash check)"
