#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Tests for board/ruddi/common/version.sh: which versions a build accepts and
# the file names they give (ruddi-os-v<version>-<build>[-<suffix>]). And for
# tools/build.sh: which of them need the release keys.

set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source=board/ruddi/common/version.sh
. "$root/board/ruddi/common/version.sh"

pass=0
fail=0
check() {
	if [ "$2" = "$3" ]; then
		pass=$((pass + 1))
	else
		fail=$((fail + 1))
		echo "FAIL: $1: expected '$2', got '$3'"
	fi
}

version_of() {
	RUDDI_VERSION=$1 ruddi_version 2>/dev/null || echo refused
}

check "plain" 0.0.13 "$(version_of 0.0.13)"
check "leading v dropped" 0.1.0 "$(version_of v0.1.0)"
check "suffix kept" 0.0.12-s2 "$(version_of 0.0.12-s2)"
check "dotted suffix" 0.1.0-rc.1 "$(version_of v0.1.0-rc.1)"
check "two parts refused" refused "$(version_of 0.1)"
check "dot after v refused" refused "$(version_of v.0.0.12)"
check "leading zero refused" refused "$(version_of 0.01.0)"
check "CalVer still parses as a version" 2027.1.0 "$(version_of 2027.1.0)"
check "space refused" refused "$(version_of '0.1.0 x')"
check "slash refused" refused "$(version_of '0.1.0-a/b')"
check "build metadata refused" refused "$(version_of 0.1.0+5)"
check "empty suffix refused" refused "$(version_of 0.1.0-)"
check "empty suffix part refused" refused "$(version_of 0.1.0-a..b)"

dev=$(RUDDI_VERSION='' ruddi_version)
check "development version" yes "$([[ $dev == 0.0.0-dev* ]] && echo yes)"

check "name" ruddi-os-v0.0.13-rpi1 "$(ruddi_image_name 0.0.13 rpi1)"
check "name with suffix" ruddi-os-v0.0.13-rpi3-5-test "$(ruddi_image_name 0.0.13-test rpi3-5)"
check "name with dotted suffix" ruddi-os-v0.1.0-rpi2-rc.1 "$(ruddi_image_name 0.1.0-rc.1 rpi2)"
check "name with dashes in suffix" ruddi-os-v0.1.0-rpi1-rollback-test "$(ruddi_image_name 0.1.0-rollback-test rpi1)"
check "development name" yes "$([[ $(ruddi_image_name "$dev" qemu-aarch64) == ruddi-os-v0.0.0-qemu-aarch64-dev* ]] && echo yes)"

# A tree in which the build stops right after the choice of keys.
tree=$(mktemp -d)
trap 'rm -rf "$tree"' EXIT
mkdir -p "$tree/tools" "$tree/configs" "$tree/release-keys"
cp "$root/tools/build.sh" "$tree/tools/"
touch "$tree/configs/ruddi_rpi1_defconfig"
# shellcheck disable=SC2016 # expanded by the script
echo 'echo "keys: ${RUDDI_RAUC_KEYRING:-its own} ${RUDDI_UPDATE_KEYS:-}"; exit 9' >"$tree/tools/fix-modes.sh"
keys_of() {
	env -u RUDDI_RAUC_KEYRING -u RUDDI_UPDATE_KEYS SOURCE_DATE_EPOCH=0 RUDDI_VERSION="$1" \
		sh "$tree/tools/build.sh" --no-container "${@:2}" rpi1 2>/dev/null | sed "s|$tree/||g" || true
}
check "release without keys refused" "" "$(keys_of 0.1.0)"
check "test version without release keys" "keys: its own " "$(keys_of 0.1.0-test)"
check "development build" "keys: its own " "$(keys_of 0.1.0 --dev)"
echo key >"$tree/release-keys/rauc-keyring.pem"
check "release keys" "keys: release-keys/rauc-keyring.pem release-keys/update-keys" "$(keys_of 0.1.0)"
check "test version with release keys" "keys: release-keys/rauc-keyring.pem release-keys/update-keys" \
	"$(keys_of 0.1.0-test)"
check "development build has its own keys" "keys: its own " "$(keys_of 0.1.0 --dev)"

echo "version: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
