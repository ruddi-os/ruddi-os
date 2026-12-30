#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Kconfig silently drops lines of a fragment whose names are wrong or whose
# dependencies are missing. Compares linux.fragment with the kernel that was
# built. Fails if something that must be off is on. Options that are missing
# are only listed: some belong to another board.
#
# Usage: tools/check-kernel-config.sh output/<build>

set -eu

out=${1:?usage: tools/check-kernel-config.sh output/<build>}
fragment=$(cd "$(dirname "$0")/.." && pwd)/board/ruddi/common/linux.fragment
config=
for f in "$out"/build/linux-*/.config; do
	case $f in
	*linux-headers* | *linux-firmware* | *linux-pam*) ;;
	*) config=$f ;;
	esac
done
[ -s "$config" ] || { echo "check-kernel-config: no kernel in $out" >&2; exit 1; }

failed=0
# shellcheck disable=SC2013 # one word per line
for option in $(sed -n 's/^# \(CONFIG_[A-Z0-9_]*\) is not set$/\1/p' "$fragment"); do
	if grep -q "^$option=" "$config"; then
		echo "check-kernel-config: $(grep "^$option=" "$config") although it must be off" >&2
		failed=1
	fi
done
# shellcheck disable=SC2013
for line in $(grep '^CONFIG_[A-Z0-9_]*=[ym]$' "$fragment"); do
	grep -q "^${line%=*}=[ym]$" "$config" || echo "check-kernel-config: note: no $line in this kernel"
done
exit "$failed"
