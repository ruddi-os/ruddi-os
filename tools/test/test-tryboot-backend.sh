#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Scenario tests for the RAUC tryboot backend, run on the build host.
# The bootsel partition is a plain directory and the kernel command line a
# file, so the backend's decisions can be checked without a Pi. What only real
# firmware can show (does the Pi honour tryboot?) is spike S2
# (docs/s2-tryboot-test.md).

set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
backend="$root/board/ruddi/common/overlay/usr/lib/rauc/ruddi-tryboot-backend"
template="$root/board/ruddi/common/autoboot.txt"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

pass=0
fail=0

export RUDDI_NO_MOUNT=1
export RUDDI_BOOTSEL_MNT="$work/bootsel"
export RUDDI_RUN_DIR="$work/run"
export RUDDI_STATE_DIR="$work/data/rauc"
export RUDDI_CMDLINE="$work/cmdline"

reset() {
	rm -rf "$work/bootsel" "$work/run" "$work/data"
	mkdir -p "$work/bootsel" "$work/data"
	cp "$template" "$work/bootsel/autoboot.txt"
}

boot() { # slot: simulate the kernel command line of a boot from that slot
	case $1 in
	A) part=05 ;;
	B) part=06 ;;
	esac
	echo "root=PARTUUID=52554444-$part rootfstype=squashfs ro rootwait rauc.slot=$1 quiet" >"$RUDDI_CMDLINE"
	# /run is a tmpfs: a reboot empties it.
	rm -rf "$RUDDI_RUN_DIR"
}

be() { ${RUDDI_TEST_SHELL:-sh} "$backend" "$@" 2>>"$work/stderr"; }

primary_in_file() {
	sed -n '3s/^boot_partition=//p' "$work/bootsel/autoboot.txt"
}

check() { # description expected actual
	if [ "$2" = "$3" ]; then
		pass=$((pass + 1))
	else
		fail=$((fail + 1))
		echo "FAIL: $1: expected '$2', got '$3'"
	fi
}

check_fails() { # description command...
	desc=$1
	shift
	if "$@" >/dev/null 2>&1; then
		fail=$((fail + 1))
		echo "FAIL: $desc: expected an error"
	else
		pass=$((pass + 1))
	fi
}

# 1. Fresh image: A is primary and booted, both slots good.
reset
boot A
check "fresh: primary" A "$(be get-primary)"
check "fresh: current" A "$(be get-current)"
check "fresh: committed" A "$(be get-committed)"
check "fresh: state A" good "$(be get-state A)"
check "fresh: state B" good "$(be get-state B)"

# 2. Update from A to B, as 'rauc install' does it: mark the target bad, write
#    it, then set it primary. Nothing on the FAT partition may change yet.
before=$(cat "$work/bootsel/autoboot.txt")
be set-state B bad
check "install: B bad while written" bad "$(be get-state B)"
be set-primary B
check "install: B pending as primary" B "$(be get-primary)"
check "install: B good again after set-primary" good "$(be get-state B)"
check "install: autoboot.txt untouched" "$before" "$(cat "$work/bootsel/autoboot.txt")"
check "install: pending file" B "$(cat "$RUDDI_RUN_DIR/tryboot-pending")"
check "install: committed is still A" A "$(be get-committed)"

# 3. Trial boot of B (reboot argument "0 tryboot"). autoboot.txt still says A.
boot B
check "trial: current" B "$(be get-current)"
check "trial: primary is still A" A "$(be get-primary)"
check "trial: committed is still A" A "$(be get-committed)"
check "trial: file still 2" 2 "$(primary_in_file)"

# 4. Health check passed: mark B good. That commits B.
size_before=$(wc -c <"$work/bootsel/autoboot.txt")
be set-state B good
check "commit: file now 3" 3 "$(primary_in_file)"
check "commit: primary" B "$(be get-primary)"
check "commit: committed" B "$(be get-committed)"
check "commit: same length" "$size_before" "$(wc -c <"$work/bootsel/autoboot.txt")"
check "commit: [tryboot] points at A" "boot_partition=2" "$(sed -n 5p "$work/bootsel/autoboot.txt")"

# 5. Normal reboot stays on B. Marking it good again changes nothing.
boot B
cp "$work/bootsel/autoboot.txt" "$work/before"
be set-state B good
check "steady: mark-good is a no-op" "$(cat "$work/before")" "$(cat "$work/bootsel/autoboot.txt")"

# 6. Update from B to A whose trial fails: mark the trial slot bad, reboot
#    normally, and B is still the default.
be set-state A bad
be set-primary A
boot A
check "failed trial: primary still B" B "$(be get-primary)"
be set-state A bad
check "failed trial: file still 3" 3 "$(primary_in_file)"
check "failed trial: A bad" bad "$(be get-state A)"
boot B
check "after rollback: current" B "$(be get-current)"
check "after rollback: primary" B "$(be get-primary)"

# 7. A hang during the trial: the watchdog resets the board and the next boot
#    is normal, so B comes back without anyone marking anything.
be set-state A bad
be set-primary A
boot A
boot B
check "hang: primary" B "$(be get-primary)"
check "hang: pending forgotten" "" "$(cat "$RUDDI_RUN_DIR/tryboot-pending" 2>/dev/null || true)"

# 8. Marking the running default bad moves normal boots to the other slot,
#    unless that slot is bad too.
reset
boot A
be set-state A bad
check "mark-bad primary: file now 3" 3 "$(primary_in_file)"
reset
boot A
be set-state B bad
check_fails "mark-bad both: refused" be set-state A bad
check "mark-bad both: file still 2" 2 "$(primary_in_file)"

# 9. Installing while a trial is running (booted B, default A): RAUC targets A,
#    the fallback. B must become the default before A is overwritten.
reset
boot A
be set-state B bad
be set-primary B
boot B
be set-state A bad
check "install during trial: B committed first" 3 "$(primary_in_file)"

# 10. A damaged or hand-edited autoboot.txt is never guessed at.
reset
boot A
printf '[all]\ntryboot_a_b=1\nboot_partition=4\n[tryboot]\nboot_partition=3\n' >"$work/bootsel/autoboot.txt"
check_fails "corrupt: get-primary fails" be get-primary
check_fails "corrupt: set-state good fails" be set-state A good
printf '[all]\r\ntryboot_a_b=1\r\nboot_partition=2\r\n[tryboot]\r\nboot_partition=3\r\n' >"$work/bootsel/autoboot.txt"
check_fails "CRLF: refused" be get-primary
rm "$work/bootsel/autoboot.txt"
check_fails "missing: refused" be get-primary

# 11. Bad input.
reset
boot A
check_fails "unknown slot" be get-state C
check_fails "unknown command" be frobnicate
check_fails "unknown state" be set-state A maybe
echo "root=/dev/mmcblk0p5 quiet" >"$RUDDI_CMDLINE"
check_fails "no rauc.slot" be get-current

# 12. /data not writable: bad marks fall back to /run.
reset
boot A
chmod 500 "$work/data"
RUDDI_STATE_DIR="$work/data/rauc" be set-state B bad
check "ro data: bad mark kept in /run" bad "$(be get-state B)"
chmod 700 "$work/data"

echo "tryboot backend: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
