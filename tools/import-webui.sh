#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
# Pin a ruddi-webui release in this tree. Takes the directory with the
# release build of the web interface:
#   ruddi-webui-<version>.tar.gz and .tar.gz.sha256
# (Vite's dist/ at the top of the tarball, .br and .gz copies next to the
# files). Checks the tarball against its .sha256 and its contents, copies it
# into the download directory (so no network is needed), and rewrites
# package/ruddi-webui: the version in ruddi-webui.mk and ruddi-webui.hash.
# Usage: sh tools/import-webui.sh <dir> [version]
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
src=${1:?usage: sh tools/import-webui.sh <dir> [version]}
want=${2:-}
pkg=$root/package/ruddi-webui
dl=${BR2_DL_DIR:-$root/dl}/ruddi-webui

die() { echo "import-webui: $*" >&2; exit 1; }

[ -d "$src" ] || die "no such directory: $src"

version=
for f in "$src"/ruddi-webui-*.tar.gz; do
	[ -f "$f" ] || continue
	name=${f##*/}
	v=${name#ruddi-webui-}
	v=${v%.tar.gz}
	case $v in
	'' | *[!0-9A-Za-z.+~-]*) die "unexpected file name: $name" ;;
	esac
	[ -n "$want" ] && [ "$v" != "$want" ] && continue
	[ -n "$version" ] && die "several versions in $src ($version, $v): give the version"
	version=$v
done
[ -n "$version" ] || die "no ruddi-webui-<version>.tar.gz in $src"

name=ruddi-webui-$version.tar.gz
[ -f "$src/$name.sha256" ] || die "missing $name.sha256"
sum=$(awk -v n="$name" '$2 == n || $2 == "*" n { print $1 }' "$src/$name.sha256")
case $sum in
[0-9a-f]*) [ ${#sum} -eq 64 ] || die "bad hash in $name.sha256" ;;
*) die "no hash for $name in $name.sha256" ;;
esac
actual=$(sha256sum "$src/$name" | awk '{ print $1 }')
[ "$actual" = "$sum" ] || die "$name does not match $name.sha256"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT INT TERM

# Plain relative paths only, with index.html at the top (apid refuses a
# folder without it).
tar -tzf "$src/$name" | sed 's|^\./||' >"$tmp/list" || die "$name is not a gzip tarball"
grep -qx 'index.html' "$tmp/list" || die "$name has no index.html at the top"
if grep -E '^/|(^|/)\.\.(/|$)' "$tmp/list" | grep -q .; then
	die "$name has absolute paths or .. in it"
fi

{
	echo "# ruddi-webui $version, the release build of the web interface."
	echo "# Written by tools/import-webui.sh; do not edit by hand."
	printf 'sha256  %s  %s\n' "$sum" "$name"
} >"$tmp/hash"

# Buildroot checks the license text by hash (legal-info) when the tarball
# has one.
license_files=
if grep -qx 'LICENSE' "$tmp/list"; then
	member=LICENSE
	tar -tzf "$src/$name" | grep -qx './LICENSE' && member=./LICENSE
	lic=$(tar -xzOf "$src/$name" "$member" | sha256sum | awk '{ print $1 }')
	printf 'sha256  %s  LICENSE\n' "$lic" >>"$tmp/hash"
	license_files=LICENSE
fi

mkdir -p "$dl"
cp "$src/$name" "$dl/$name.tmp"
mv "$dl/$name.tmp" "$dl/$name"

if [ -n "$license_files" ]; then
	lic_line="RUDDI_WEBUI_LICENSE_FILES = $license_files"
else
	lic_line="# RUDDI_WEBUI_LICENSE_FILES: this release has no LICENSE at the top."
fi
sed -e "s/^RUDDI_WEBUI_VERSION = .*/RUDDI_WEBUI_VERSION = $version/" \
	-e "s/^RUDDI_WEBUI_LICENSE_FILES = .*/$lic_line/" \
	-e "s/^# RUDDI_WEBUI_LICENSE_FILES: .*/$lic_line/" \
	"$pkg/ruddi-webui.mk" >"$tmp/mk"
grep -qxF "$lic_line" "$tmp/mk" ||
	die "could not set the license files in ruddi-webui.mk"
grep -q "^RUDDI_WEBUI_VERSION = $version\$" "$tmp/mk" ||
	die "could not set the version in ruddi-webui.mk"
cp "$tmp/mk" "$pkg/ruddi-webui.mk"
cp "$tmp/hash" "$pkg/ruddi-webui.hash"

echo "import-webui: $name ok"
[ -n "$license_files" ] || echo "import-webui: $name has no LICENSE at the top (legal-info will list none)"
echo "import-webui: pinned ruddi-webui $version"
