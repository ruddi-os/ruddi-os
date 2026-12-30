#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# RAUC bundle hook, shipped inside every RuDDI OS bundle.
#
# The bundle carries one boot image, built for slot A. After RAUC writes it
# into a boot slot, this hook points that slot's cmdline.txt at its own root
# partition and slot name, so that slot B boots rootfs-b and tells RAUC it is
# slot B. It runs on the old system, so it must only use what every RuDDI OS
# release has: POSIX sh, sed, grep, mv, sync.

set -eu

die() { echo "ruddi bundle hook: error: $*" >&2; exit 1; }

case "${1:-}" in
slot-post-install)
	[ "${RAUC_SLOT_CLASS:-}" = boot ] || exit 0

	case "${RAUC_SLOT_BOOTNAME:-}" in
	A) root_part=05 ;;
	B) root_part=06 ;;
	*) die "unexpected slot bootname '${RAUC_SLOT_BOOTNAME:-}'" ;;
	esac

	# Keep the disk signature of the running system, so the hook works for
	# any card this image was written to.
	sig=$(sed -n 's/.*root=PARTUUID=\([0-9a-f]\{8\}\)-[0-9a-f]\{2\}.*/\1/p' "${RUDDI_CMDLINE:-/proc/cmdline}")
	[ -n "$sig" ] || die "cannot read the disk signature from root= in /proc/cmdline"

	cmdline="${RAUC_SLOT_MOUNT_POINT:?}/cmdline.txt"
	[ -f "$cmdline" ] || die "no cmdline.txt in the new boot slot"

	sed -e "s/root=PARTUUID=[0-9a-f]\{8\}-[0-9a-f]\{2\}/root=PARTUUID=${sig}-${root_part}/" \
		-e "s/rauc\.slot=[A-Za-z0-9]*/rauc.slot=${RAUC_SLOT_BOOTNAME}/" \
		"$cmdline" >"${cmdline}.new"

	grep -q "root=PARTUUID=${sig}-${root_part} " "${cmdline}.new" || die "root= was not rewritten"
	grep -q "rauc\.slot=${RAUC_SLOT_BOOTNAME} " "${cmdline}.new" || die "rauc.slot= was not rewritten"

	# The slot is inactive while it is being installed, so a power cut here
	# only spoils this install, never the running system.
	mv "${cmdline}.new" "$cmdline"
	sync
	;;
*)
	exit 0
	;;
esac
