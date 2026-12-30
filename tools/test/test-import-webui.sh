#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Tests tools/import-webui.sh on a copy of the tree, with tarballs laid out
# the way ruddi-webui's release build makes them.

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

# fake <dir> <version> [license] [extra path]
fake() {
	stage="$work/stage-$2"
	rm -rf "$stage"
	mkdir -p "$stage/assets"
	echo "<!doctype html><title>$2</title>" >"$stage/index.html"
	echo "console.log('$2')" >"$stage/assets/index-abc.js"
	[ -n "${3:-}" ] && echo "license $3" >"$stage/LICENSE"
	mkdir -p "$1"
	name="ruddi-webui-$2.tar.gz"
	if [ -n "${4:-}" ]; then
		tar -C "$stage" -cf - --transform "s|^index.html|$4|" index.html assets | gzip -n >"$1/$name"
	else
		tar -C "$stage" -cf - . | gzip -n >"$1/$name"
	fi
	(cd "$1" && sha256sum "$name" >"$name.sha256")
}

fresh() {
	rm -rf "$work/tree"
	mkdir -p "$work/tree/tools" "$work/tree/package"
	cp "$root/tools/import-webui.sh" "$work/tree/tools/"
	cp -r "$root/package/ruddi-webui" "$work/tree/package/"
}
run() { # args...
	BR2_DL_DIR="$work/tree/dl" sh "$work/tree/tools/import-webui.sh" "$@" >"$work/log" 2>&1
}
mk() { grep "^$1 = " "$work/tree/package/ruddi-webui/ruddi-webui.mk" || true; }

# A release with a LICENSE.
fresh
fake "$work/r1" 0.3.0 AGPL
rc=0; run "$work/r1" || rc=$?
check "import succeeds" 0 "$rc"
check "version pinned" "RUDDI_WEBUI_VERSION = 0.3.0" "$(mk RUDDI_WEBUI_VERSION)"
check "license file named" "RUDDI_WEBUI_LICENSE_FILES = LICENSE" "$(mk RUDDI_WEBUI_LICENSE_FILES)"
check "tarball hash" "$(awk '{ print $1 }' "$work/r1/ruddi-webui-0.3.0.tar.gz.sha256")" \
	"$(awk '$3 == "ruddi-webui-0.3.0.tar.gz" { print $2 }' "$work/tree/package/ruddi-webui/ruddi-webui.hash")"
check "license hash" "$(echo 'license AGPL' | sha256sum | awk '{ print $1 }')" \
	"$(awk '$3 == "LICENSE" { print $2 }' "$work/tree/package/ruddi-webui/ruddi-webui.hash")"
check "copied to the download directory" yes "$([ -f "$work/tree/dl/ruddi-webui/ruddi-webui-0.3.0.tar.gz" ] && echo yes)"

# Then one without a LICENSE: the license line is turned off, and back on.
fake "$work/r2" 0.3.1
rc=0; run "$work/r2" || rc=$?
check "import without license succeeds" 0 "$rc"
check "no license files" "" "$(mk RUDDI_WEBUI_LICENSE_FILES)"
check "no license hash" 0 "$(grep -c ' LICENSE$' "$work/tree/package/ruddi-webui/ruddi-webui.hash" || true)"
rc=0; run "$work/r1" || rc=$?
check "license line comes back" "RUDDI_WEBUI_LICENSE_FILES = LICENSE" "$(mk RUDDI_WEBUI_LICENSE_FILES)"

# Refusals.
fresh
fake "$work/bad1" 0.4.0
echo "0000000000000000000000000000000000000000000000000000000000000000  ruddi-webui-0.4.0.tar.gz" >"$work/bad1/ruddi-webui-0.4.0.tar.gz.sha256"
rc=0; run "$work/bad1" || rc=$?
check "wrong hash refused" 1 "$rc"
check "nothing pinned after a refusal" "$(mk RUDDI_WEBUI_VERSION)" "$(grep '^RUDDI_WEBUI_VERSION = ' "$root/package/ruddi-webui/ruddi-webui.mk")"
fake "$work/bad2" 0.4.1 "" "app.html"
rc=0; run "$work/bad2" || rc=$?
check "no index.html refused" 1 "$rc"
check "says why" 1 "$(grep -c 'no index.html' "$work/log")"
fake "$work/two" 0.5.0
fake "$work/two" 0.5.1
rc=0; run "$work/two" || rc=$?
check "two versions need a name" 1 "$rc"
rc=0; run "$work/two" 0.5.1 || rc=$?
check "named version accepted" 0 "$rc"

echo "import-webui: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
