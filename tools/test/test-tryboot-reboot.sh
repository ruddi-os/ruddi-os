#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Tests for ruddi-tryboot-reboot: it refuses when no update is pending, and it
# asks systemctl for a reboot with the "0 tryboot" argument in a form that
# systemctl really accepts. The last part runs a real systemctl in --dry-run
# mode: the image's own version (Buildroot's host-systemd, from any build in
# output/) when there is one, else this machine's. A stub cannot catch a form
# that systemd has dropped, as "systemctl reboot ARG" was (S2, 2026-12-27).
#
# Usage: tools/test/test-tryboot-reboot.sh
# RUDDI_SYSTEMCTL=<path> picks the systemctl to check against.

set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
script="$root/board/ruddi/common/overlay/usr/bin/ruddi-tryboot-reboot"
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

# A systemctl stand-in that records its arguments, one per line.
mkdir -p "$work/bin"
cat >"$work/bin/systemctl" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" >"$RUDDI_TEST_ARGS"
EOF
chmod 0755 "$work/bin/systemctl"

run() {
	RUDDI_TRYBOOT_PENDING="$work/pending" RUDDI_TEST_ARGS="$work/args" \
		PATH="$work/bin:$PATH" ${RUDDI_TEST_SHELL:-sh} "$script" 2>"$work/stderr"
}

# 1. Nothing installed: refuse, and do not reboot.
if run; then r=0; else r=$?; fi
check "refuses without a pending update" 1 "$r"
check "no reboot without a pending update" no "$([ -e "$work/args" ] && echo yes || echo no)"

# 2. An update is pending: one reboot, with the tryboot argument.
echo B >"$work/pending"
if run; then r=0; else r=$?; fi
check "runs systemctl when an update is pending" 0 "$r"
check "systemctl arguments" "reboot
--reboot-argument=0 tryboot" "$(cat "$work/args")"
check "says which slot" "ruddi-tryboot-reboot: trial boot of slot B" "$(cat "$work/stderr")"

# 3. A real systemctl accepts those arguments. --dry-run stops it before it
# would reboot; without a running systemd it fails later, at the bus, which
# is fine. What must not happen is an argument error.
real=${RUDDI_SYSTEMCTL:-}
if [ -z "$real" ]; then
	for candidate in "$root"/output/*/host/bin/systemctl; do
		if [ -x "$candidate" ]; then
			real=$candidate
			break
		fi
	done
fi
[ -n "$real" ] || real=$(command -v systemctl || true)
arg_error='Too many arguments|unrecognized option|Unknown option|invalid option|Invalid argument|Failed to parse'
if [ -n "$real" ]; then
	echo "tryboot-reboot: checking against $real ($("$real" --version | head -n 1))"
	set --
	while IFS= read -r a; do
		set -- "$@" "$a"
	done <"$work/args"
	out=$("$real" --dry-run "$@" 2>&1 </dev/null) || true
	check "real systemctl accepts the arguments" no \
		"$(printf '%s\n' "$out" | grep -qE "$arg_error" && echo yes || echo no)"
	# The check above can tell: the old form is refused by this systemctl.
	out=$("$real" --dry-run reboot "0 tryboot" 2>&1 </dev/null) || true
	check "real systemctl refuses the old form" yes \
		"$(printf '%s\n' "$out" | grep -qE "$arg_error" && echo yes || echo no)"
else
	echo "tryboot-reboot: no systemctl on this machine, real arguments not checked"
fi

echo "tryboot-reboot: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
