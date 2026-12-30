#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Tests for the trial boot time limit (overlay/usr/libexec/ruddi/trial-guard)
# with stand-ins for the tryboot backend, rauc and systemctl.

set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
guard="$root/board/ruddi/common/overlay/usr/libexec/ruddi/trial-guard"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

pass=0
fail=0

cat >"$work/backend" <<'STUB'
#!/bin/sh
case $1 in
get-current) [ -n "$STUB_BOOTED" ] || exit 1; echo "$STUB_BOOTED" ;;
get-committed) [ -n "$STUB_COMMITTED" ] || exit 1; echo "$STUB_COMMITTED" ;;
*) exit 2 ;;
esac
STUB
cat >"$work/bin/rauc" <<'STUB'
#!/bin/sh
echo "$*" >>"$STUB_LOG/rauc"
STUB
cat >"$work/bin/systemctl" <<'STUB'
#!/bin/sh
echo "$*" >>"$STUB_LOG/systemctl"
STUB
chmod 755 "$work/backend" "$work/bin/rauc" "$work/bin/systemctl"

export PATH="$work/bin:$PATH"
export STUB_LOG="$work/log"
export RUDDI_TRYBOOT_BACKEND="$work/backend"
export RUDDI_TRIAL_GUARD_STATE="$work/data/rauc/trial-guard"

run() { # booted committed
	rm -rf "$STUB_LOG"
	mkdir -p "$STUB_LOG"
	STUB_BOOTED=$1 STUB_COMMITTED=$2 ${RUDDI_TEST_SHELL:-sh} "$guard" 2>"$work/stderr"
}

check() { # description expected actual
	if [ "$2" = "$3" ]; then
		pass=$((pass + 1))
	else
		fail=$((fail + 1))
		echo "FAIL: $1: expected '$2', got '$3'"
	fi
}

logged() { cat "$STUB_LOG/$1" 2>/dev/null || true; }
state() { cat "$RUDDI_TRIAL_GUARD_STATE" 2>/dev/null || echo none; }

run A A
check "normal boot: no reboot" "" "$(logged systemctl)"
check "normal boot: nothing marked" "" "$(logged rauc)"

run B A
check "uncommitted trial: reboot" "reboot" "$(logged systemctl)"
check "uncommitted trial: slot marked bad" "status mark-bad booted" "$(logged rauc)"
check "uncommitted trial: slot remembered" B "$(state)"

run B A
check "same slot again: no second reboot" "" "$(logged systemctl)"
check "same slot again: says why" 1 "$(grep -c 'already rebooted' "$work/stderr")"

run A A
check "back on the committed slot: forgotten" none "$(state)"

run B A
check "a later trial of B: reboot again" "reboot" "$(logged systemctl)"

run B B
check "committed trial: no reboot" "" "$(logged systemctl)"
check "committed trial: forgotten" none "$(state)"

run "" A
check "unknown booted slot: no reboot" "" "$(logged systemctl)"

run B ""
check "unreadable autoboot.txt: no reboot" "" "$(logged systemctl)"

# /data missing or read-only: still reboot out of the trial.
rm -rf "$work/data"
: >"$work/data"
run A B
check "no /data: reboot anyway" "reboot" "$(logged systemctl)"
check "no /data: says so" 1 "$(grep -c 'could not record' "$work/stderr")"

echo "trial guard: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
