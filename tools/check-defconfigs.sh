#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Checks every configs/ruddi_*_defconfig against a Buildroot tree:
#  1. it matches what tools/gen-defconfigs.sh generates from the fragments;
#  2. Buildroot accepts every option as written. Kconfig silently drops an
#     option whose name is wrong or whose dependencies are not met, so each
#     line is compared with the resulting .config.
#
# Usage: check-defconfigs.sh <buildroot directory>
# Needs only a host compiler for Kconfig; it downloads nothing.

set -eu

br=$(cd "${1:?usage: $0 <buildroot directory>}" && pwd)
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

status=0

mkdir -p "$work/gen/configs" "$work/gen/tools"
cp -r "$root/configs/fragments" "$work/gen/configs/"
cp "$root/tools/gen-defconfigs.sh" "$work/gen/tools/"
sh "$work/gen/tools/gen-defconfigs.sh"
for f in "$root"/configs/ruddi_*_defconfig; do
	name=${f##*/}
	if ! cmp -s "$f" "$work/gen/configs/$name"; then
		echo "FAIL $name is out of date: run tools/gen-defconfigs.sh"
		status=1
	fi
done

for f in "$root"/configs/ruddi_*_defconfig; do
	name=${f##*/}
	out="$work/${name%_defconfig}"
	if ! make -s -C "$br" O="$out" BR2_EXTERNAL="$root" "$name" >"$out.log" 2>&1; then
		echo "FAIL $name: Buildroot rejected it"
		cat "$out.log"
		status=1
		continue
	fi
	bad=0
	while IFS= read -r line; do
		case "$line" in
		BR2_*=*)
			sym=${line%%=*}
			if ! grep -qxF "$line" "$out/.config"; then
				got=$(grep -E "^(# )?${sym}[= ]" "$out/.config" || echo "(absent)")
				echo "FAIL $name: wanted '$line', got '$got'"
				bad=1
			fi
			;;
		"# BR2_"*" is not set")
			sym=${line#\# }
			sym=${sym%% *}
			if grep -q "^$sym=" "$out/.config"; then
				echo "FAIL $name: wanted '$line', got '$(grep "^$sym=" "$out/.config")'"
				bad=1
			fi
			;;
		esac
	done <"$f"
	if [ "$bad" -eq 0 ]; then
		echo "ok   $name"
	else
		status=1
	fi
done

exit "$status"
