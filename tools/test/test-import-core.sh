#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Tests tools/import-core.sh on a copy of the tree, with tarballs laid out
# the way ruddi-core's tools/package.sh makes them.

set -eu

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

# The files a tarball must have, from the lists in ruddi-core.mk (the same
# lists import-core.sh checks against).
mkvar() { # variable name in ruddi-core.mk; prints its words
	awk -v v="$1" '
		!on && $1 == v && $2 == "=" { on = 1; $1 = ""; $2 = "" }
		on { line = $0; more = sub(/\\$/, "", line); print line; if (!more) exit }
	' "$root/package/ruddi-core/ruddi-core.mk"
}
core_files() {
	echo LICENSE
	for f in $(mkvar RUDDI_CORE_PROGRAMS); do echo "usr/bin/$f"; done
	for f in $(mkvar RUDDI_CORE_UNITS); do echo "usr/lib/systemd/system/$f"; done
	for f in $(mkvar RUDDI_CORE_TMPFILES); do echo "usr/lib/tmpfiles.d/$f"; done
	for f in $(mkvar RUDDI_CORE_DATA); do echo "usr/share/ruddi/$f"; done
}
[ "$(core_files | grep -c '^usr/lib/systemd/system/')" -ge 7 ] || {
	echo "test-import-core: could not read the unit list from ruddi-core.mk" >&2
	exit 1
}

# fake <dir> <version> <build> [file to leave out] [license text]
fake() {
	stage="$work/stage-$2-$3"
	rm -rf "$stage"
	mkdir -p "$stage/usr/bin" "$stage/usr/lib/systemd/system" "$stage/usr/lib/tmpfiles.d" "$stage/usr/share/ruddi"
	for f in $(core_files); do
		[ "$f" = "${4:-}" ] && continue
		if [ "$f" = LICENSE ]; then
			echo "license ${5:-AGPL}" >"$stage/$f"
		else
			echo "$2 $3 $f" >"$stage/$f"
		fi
	done
	mkdir -p "$1"
	name="ruddi-core-$2-$3.tar.gz"
	tar -C "$stage" -cf - . | gzip -n >"$1/$name"
	(cd "$1" && sha256sum "$name" >"$name.sha256")
}

# fresh: a new copy of the parts of the tree the script touches.
fresh() {
	rm -rf "$work/tree"
	mkdir -p "$work/tree/tools" "$work/tree/package"
	cp "$root/tools/import-core.sh" "$work/tree/tools/"
	cp -r "$root/package/ruddi-core" "$work/tree/package/"
}
run() { # args...
	BR2_DL_DIR="$work/tree/dl" sh "$work/tree/tools/import-core.sh" "$@" >"$work/log" 2>&1
}
hashfile="$work/tree/package/ruddi-core/ruddi-core.hash"
mkfile="$work/tree/package/ruddi-core/ruddi-core.mk"

# All three builds of one version.
for b in rpi1 rpi2 rpi3-5; do fake "$work/rel" 0.2.0 "$b"; done
fresh
if run "$work/rel"; then r=0; else r=$?; fi
check "import succeeds" 0 "$r"
check "version pinned" "RUDDI_CORE_VERSION = 0.2.0" "$(grep '^RUDDI_CORE_VERSION' "$mkfile")"
check "license hash" "$(echo "license AGPL" | sha256sum | cut -d' ' -f1)" \
	"$(awk '$3 == "LICENSE" { print $2 }' "$hashfile")"
check "three hashes" 3 "$(grep -c '^sha256  [0-9a-f]\{64\}  ruddi-core-0\.2\.0-' "$hashfile")"
check "rpi3-5 hash is the tarball's" "$(cut -d' ' -f1 "$work/rel/ruddi-core-0.2.0-rpi3-5.tar.gz.sha256")" \
	"$(awk '$3 == "ruddi-core-0.2.0-rpi3-5.tar.gz" { print $2 }' "$hashfile")"
check "copied to the download directory" yes \
	"$(cmp -s "$work/rel/ruddi-core-0.2.0-rpi1.tar.gz" "$work/tree/dl/ruddi-core/ruddi-core-0.2.0-rpi1.tar.gz" && echo yes)"
check "rest of the .mk kept" "$(grep -vc '^RUDDI_CORE_VERSION' "$root/package/ruddi-core/ruddi-core.mk")" \
	"$(grep -vc '^RUDDI_CORE_VERSION' "$mkfile")"

# One build only: the others get no hash.
fake "$work/one" 0.3.0 rpi1
fresh
if run "$work/one"; then r=0; else r=$?; fi
check "partial import succeeds" 0 "$r"
check "partial import says what is missing" 1 "$(grep -c 'no tarball for: rpi2 rpi3-5' "$work/log")"
check "partial import has one tarball hash" 1 "$(grep -c '^sha256 .*\.tar\.gz$' "$hashfile")"

# Two versions: refused unless one is named.
fake "$work/rel" 0.1.9 rpi2
fresh
if run "$work/rel"; then r=0; else r=$?; fi
check "two versions refused" 1 "$r"
check "two versions: nothing changed" "$(cat "$root/package/ruddi-core/ruddi-core.hash")" "$(cat "$hashfile")"
if run "$work/rel" 0.2.0; then r=0; else r=$?; fi
check "named version accepted" 0 "$r"
check "named version pinned" "RUDDI_CORE_VERSION = 0.2.0" "$(grep '^RUDDI_CORE_VERSION' "$mkfile")"

# A tarball that does not match its .sha256.
fake "$work/bad" 0.4.0 rpi2
echo extra >>"$work/bad/ruddi-core-0.4.0-rpi2.tar.gz"
fresh
if run "$work/bad"; then r=0; else r=$?; fi
check "hash mismatch refused" 1 "$r"
check "hash mismatch: nothing changed" "$(cat "$root/package/ruddi-core/ruddi-core.hash")" "$(cat "$hashfile")"

# A tarball without one of the units.
fake "$work/short" 0.5.0 rpi3-5 usr/lib/systemd/system/ruddi-sysd.socket
fresh
if run "$work/short"; then r=0; else r=$?; fi
check "missing unit refused" 1 "$r"
check "missing unit named" 1 "$(grep -c 'has no usr/lib/systemd/system/ruddi-sysd.socket' "$work/log")"

# A tarball without a program or the tmpfiles entry (the lists come from
# ruddi-core.mk).
fake "$work/nodnsd" 0.5.1 rpi1 usr/bin/ruddi-dnsd
fresh
if run "$work/nodnsd"; then r=0; else r=$?; fi
check "missing program refused" 1 "$r"
check "missing program named" 1 "$(grep -c 'has no usr/bin/ruddi-dnsd' "$work/log")"
fake "$work/notmpfiles" 0.5.2 rpi2 usr/lib/tmpfiles.d/ruddi-core.conf
fresh
if run "$work/notmpfiles"; then r=0; else r=$?; fi
check "missing tmpfiles entry refused" 1 "$r"
check "missing tmpfiles entry named" 1 "$(grep -c 'has no usr/lib/tmpfiles.d/ruddi-core.conf' "$work/log")"
fake "$work/nooui" 0.5.3 rpi3-5 usr/share/ruddi/oui.bin
fresh
if run "$work/nooui"; then r=0; else r=$?; fi
check "missing data file refused" 1 "$r"
check "missing data file named" 1 "$(grep -c 'has no usr/share/ruddi/oui.bin' "$work/log")"

# A tarball without the license text.
fake "$work/nolicense" 0.6.0 rpi1 LICENSE
fresh
if run "$work/nolicense"; then r=0; else r=$?; fi
check "missing LICENSE refused" 1 "$r"

# Builds with different license texts.
fake "$work/twolic" 0.7.0 rpi1
fake "$work/twolic" 0.7.0 rpi2 "" GPL
fresh
if run "$work/twolic"; then r=0; else r=$?; fi
check "different LICENSE refused" 1 "$r"

# No tarballs at all.
mkdir -p "$work/empty"
fresh
if run "$work/empty"; then r=0; else r=$?; fi
check "empty directory refused" 1 "$r"

echo "import-core: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
