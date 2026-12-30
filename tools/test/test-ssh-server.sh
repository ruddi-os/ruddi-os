#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Tests ssh-server, which starts Dropbear: passwords only when ruddi-sysd
# says so, and one host key for good.
#
# Usage: tools/test/test-ssh-server.sh
# RUDDI_TEST_SHELL="busybox sh" runs the script with that shell.

set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
script="$root/board/ruddi/common/overlay/usr/libexec/ruddi/ssh-server"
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

mkdir -p "$work/ssh"
printf '#!/bin/sh\necho "$@"\n' >"$work/dropbear"
# shellcheck disable=SC2016 # for the stand-in
printf '#!/bin/sh\necho "$@" >>"%s/keys"\necho key >"$4"\n' "$work" >"$work/dropbearkey"
chmod 0755 "$work/dropbear" "$work/dropbearkey"

run() {
	RUDDI_SSH_DIR="$work/ssh" RUDDI_DROPBEAR="$work/dropbear" RUDDI_DROPBEARKEY="$work/dropbearkey" \
		${RUDDI_TEST_SHELL:-sh} "$script"
}

key="$work/ssh/dropbear_ed25519_host_key"
common="-F -E -j -k -T 6 -D $work/ssh -p 22 -r $key"
check "keys only" "-s $common" "$(run)"
check "makes a host key" "-t ed25519 -f $key" "$(cat "$work/keys")"
: >"$work/ssh/password"
check "with passwords" "$common" "$(run)"
rm "$work/ssh/password"
check "keys only again" "-s $common" "$(run)"
check "keeps the host key" 1 "$(wc -l <"$work/keys")"
: >"$key"
run >/dev/null
check "an empty host key is made again" 2 "$(wc -l <"$work/keys")"

echo "ssh-server: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
