#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Buildroot post-build script for every RuDDI OS build.
# Arguments: $1 = target directory, $2 = board/ruddi/<build> directory
# (from BR2_ROOTFS_POST_SCRIPT_ARGS).

set -euo pipefail

TARGET_DIR=$1
BOARD_DIR=$2
COMMON_DIR=$(cd "$(dirname "$0")" && pwd)

# shellcheck source=board/ruddi/common/layout.env
. "$COMMON_DIR/layout.env"
# shellcheck source=board/ruddi/rpi3-5/build.env
. "$BOARD_DIR/build.env"
# shellcheck source=board/ruddi/common/version.sh
. "$COMMON_DIR/version.sh"
VERSION=$(ruddi_version)

# Scripts from the overlay must be executable on the device, even if this tree
# was copied without file modes.
chmod 0755 "$TARGET_DIR/usr/lib/rauc/ruddi-tryboot-backend" \
	"$TARGET_DIR/usr/bin/ruddi-tryboot-reboot" \
	"$TARGET_DIR"/usr/libexec/ruddi/*

# Mount point for the data partition.
mkdir -p "$TARGET_DIR/data"

# Values for scripts on the device.
mkdir -p "$TARGET_DIR/usr/lib/ruddi"
cat >"$TARGET_DIR/usr/lib/ruddi/build.conf" <<CONF
RUDDI_BUILD=$RUDDI_BUILD
RUDDI_PROFILE=$RUDDI_PROFILE
RUDDI_VERSION=$VERSION
RUDDI_DISK_SIGNATURE=$RUDDI_DISK_SIGNATURE
RUDDI_ZRAM_ALGORITHM=$RUDDI_ZRAM_ALGORITHM
RUDDI_UPDATE_URL=${RUDDI_UPDATE_URL:-}
CONF

# Public keys for update manifests (minisign), for ruddi-sysd: a release build
# has RUDDI_UPDATE_KEYS=<directory with *.pub files>. No keys means online
# updates stay off.
install -d -m 0755 "$TARGET_DIR/usr/lib/ruddi/update-keys"
if [ -n "${RUDDI_UPDATE_KEYS:-}" ]; then
	set -- "$RUDDI_UPDATE_KEYS"/*.pub
	if [ ! -e "$1" ]; then
		echo "post-build: no *.pub files in $RUDDI_UPDATE_KEYS" >&2
		exit 1
	fi
	install -m 0644 "$@" "$TARGET_DIR/usr/lib/ruddi/update-keys/"
fi

cat >"$TARGET_DIR/usr/lib/os-release" <<CONF
NAME="RuDDI OS"
ID=ruddi
PRETTY_NAME="RuDDI OS $VERSION ($RUDDI_BUILD)"
VERSION_ID=$VERSION
VARIANT_ID=$RUDDI_BUILD
IMAGE_ID=ruddi-os-$RUDDI_BUILD
IMAGE_VERSION=$VERSION
HOME_URL="https://codeberg.org/RuDDI-OS/ruddi-os"
CONF
ln -sf ../usr/lib/os-release "$TARGET_DIR/etc/os-release"

sed -e "s/@DISK_SIGNATURE@/$RUDDI_DISK_SIGNATURE/g" \
	"$COMMON_DIR/fstab.in" >"$TARGET_DIR/etc/fstab"

# RAUC: one compatible string per build, so a bundle never lands on the
# wrong build (plan section 9.5).
mkdir -p "$TARGET_DIR/etc/rauc"
sed -e "s/@DISK_SIGNATURE@/$RUDDI_DISK_SIGNATURE/g" \
	-e "s/@COMPATIBLE@/ruddi-$RUDDI_BUILD/g" \
	"$COMMON_DIR/rauc/system.conf.in" >"$TARGET_DIR/etc/rauc/system.conf"

# Keyring: the release CA for release builds, otherwise a development CA
# that lives only in this output directory (never in git). Every build signs
# its bundle with that development key (post-image.sh); for a release,
# ruddi-release replaces the signature on the offline computer.
if [ -z "${RUDDI_RAUC_KEY_DIR:-}" ]; then
	sh "$COMMON_DIR/../../../tools/gen-dev-keys.sh" "$BASE_DIR/ruddi-dev-keys"
fi
if [ -n "${RUDDI_RAUC_KEYRING:-}" ]; then
	install -m 0644 "$RUDDI_RAUC_KEYRING" "$TARGET_DIR/etc/rauc/keyring.pem"
else
	install -m 0644 "${RUDDI_RAUC_KEY_DIR:-$BASE_DIR/ruddi-dev-keys}/ca.cert.pem" \
		"$TARGET_DIR/etc/rauc/keyring.pem"
fi

# ruddi-data-prepare must wait for the data partition to appear, and finish
# before fsck looks at it. Requires, not BindsTo: growing the partition makes
# the device unit drop for a moment, and that must not stop the service.
data_unit="dev-disk-by\\x2dpartuuid-${RUDDI_DISK_SIGNATURE}\\x2d07.device"
fsck_unit="systemd-fsck@${data_unit%.device}.service"
mkdir -p "$TARGET_DIR/usr/lib/systemd/system/ruddi-data-prepare.service.d"
cat >"$TARGET_DIR/usr/lib/systemd/system/ruddi-data-prepare.service.d/device.conf" <<CONF
[Unit]
Requires=$data_unit
After=$data_unit
Before=$fsck_unit
CONF

# The device resolves through its own DNS engine.
rm -f "$TARGET_DIR/etc/resolv.conf"
printf 'nameserver 127.0.0.1\nnameserver ::1\n' >"$TARGET_DIR/etc/resolv.conf"
# ...and asks it directly. Buildroot's systemd package puts "resolve" first
# on the hosts line, which sends every lookup (list downloads, update
# checks) through systemd-resolved; resolved here only answers mDNS. With
# it in the path, resolved's DNSSEC checks on the DNS engine's answers made
# lookups fail on real hardware. Without the file, glibc asks DNS too.
if [ -f "$TARGET_DIR/etc/nsswitch.conf" ]; then
	sed -i 's/^hosts:.*/hosts:          files myhostname dns/' "$TARGET_DIR/etc/nsswitch.conf"
fi

# Units. Buildroot runs "systemctl preset-all" when it makes the root
# filesystem, and that enables every unit no preset file names. So this
# preset file is the image's unit policy: RuDDI OS units are enabled, and
# package units that must not run are disabled. It sorts before the
# packages' presets, and the first match wins. The links made here match.
preset="$TARGET_DIR/usr/lib/systemd/system-preset/10-ruddi.preset"
mkdir -p "${preset%/*}"
echo "# RuDDI OS unit policy, written by post-build.sh." >"$preset"

enable_unit() { # unit target
	if [ ! -e "$TARGET_DIR/usr/lib/systemd/system/$1" ]; then
		echo "post-build: no unit $1 to enable" >&2
		exit 1
	fi
	echo "enable $1" >>"$preset"
	mkdir -p "$TARGET_DIR/etc/systemd/system/$2.wants"
	ln -sf "/usr/lib/systemd/system/$1" "$TARGET_DIR/etc/systemd/system/$2.wants/$1"
}
disable_unit() { # unit
	echo "disable $1" >>"$preset"
	find "$TARGET_DIR/etc/systemd/system" -path "*.wants/$1" -delete
}

enable_unit ruddi-zram.service swap.target
enable_unit ruddi-ssh.service multi-user.target
# The firewall, before any network interface comes up.
enable_unit ruddi-firewall.service sysinit.target

# Reboots out of a trial boot that sysd has not committed in 20 minutes.
enable_unit ruddi-trial-guard.timer timers.target

# Sockets of systemd that any user may connect to and that start a program
# of root. Nothing here uses them (docs/hardening.md). Some are linked into
# sockets.target by systemd itself, so they are masked, not just disabled.
for unit in systemd-ask-password systemd-creds systemd-factory-reset \
	systemd-journalctl systemd-journalctl-metrics systemd-mute-console \
	systemd-networkd-resolve-hook systemd-networkd-varlink-metrics \
	systemd-report systemd-report-basic systemd-report-cgroup \
	systemd-report-files systemd-report-sign-plain systemd-report-sign-tsm \
	systemd-storage-block systemd-storage-fs; do
	disable_unit "$unit.socket"
	ln -sf /dev/null "$TARGET_DIR/etc/systemd/system/$unit.socket"
done

# RAUC's D-Bus service does the installs for ruddi-sysd. It starts on demand
# (D-Bus activation), so it needs no link. Only sysd marks a slot good, after
# its health checks, so RAUC's own boot-time mark-good stays off.
disable_unit rauc.service
disable_unit rauc-mark-good.service

# Time: ntpd-rs when it is in the build (plan 5.3).
if [ -x "$TARGET_DIR/usr/bin/ntp-daemon" ]; then
	enable_unit ntpd-rs.service multi-user.target
	disable_unit systemd-timesyncd.service
fi

# ruddi-core (sysd, the clock restore and the network settings), when it is
# in the build.
if [ -e "$TARGET_DIR/usr/bin/ruddi-sysd" ]; then
	enable_unit ruddi-restore-time.service sysinit.target
	enable_unit ruddi-network-setup.service sysinit.target
	enable_unit ruddi-sysd.socket sockets.target
	enable_unit ruddi-sysd.service multi-user.target
	# First-boot provisioning, factory reset and /data repair, once
	# ruddi-core ships it.
	if [ -e "$TARGET_DIR/usr/lib/systemd/system/ruddi-provision.service" ]; then
		enable_unit ruddi-provision.service sysinit.target
	fi
	# Reports routers that point clients at other DNS servers over IPv6.
	if [ -e "$TARGET_DIR/usr/lib/systemd/system/ruddi-ra-watch.service" ]; then
		enable_unit ruddi-ra-watch.service multi-user.target
	fi
fi
# The DNS daemon and the daily list update. ruddi-lists.service itself runs
# only from its timer or when sysd starts it.
if [ -e "$TARGET_DIR/usr/bin/ruddi-dnsd" ]; then
	enable_unit ruddi-dnsd.service multi-user.target
	# Its control socket (ruddictl, ruddi-apid); ruddi-dnsd.service
	# Requires= it. ruddi-core ships it from 0.5.0.
	if [ -e "$TARGET_DIR/usr/lib/systemd/system/ruddi-dnsd-control.socket" ]; then
		enable_unit ruddi-dnsd-control.socket sockets.target
	fi
	enable_unit ruddi-lists.timer timers.target
	disable_unit ruddi-lists.service
fi

# The web API and web UI (ports 80 and 443, from systemd's socket). Nothing
# else in the image may listen on those ports. After an update, sysd's health
# check asks it for GET /healthz, which needs the web UI files too.
if [ -e "$TARGET_DIR/usr/bin/ruddi-apid" ]; then
	enable_unit ruddi-apid.socket sockets.target
	enable_unit ruddi-apid.service multi-user.target
fi

# The DHCP server. Enabled, but it starts only while DHCP is turned on: its
# unit needs /run/ruddi/dhcpd.toml, which ruddi-sysd writes only then. Off
# by default, since most networks already have a DHCP server.
if [ -e "$TARGET_DIR/usr/bin/ruddi-dhcpd" ]; then
	enable_unit ruddi-dhcpd.service multi-user.target
fi

# Wi-Fi: only ruddi-wifi.service, which starts when wlan0 appears.
if [ -x "$TARGET_DIR/usr/bin/wpa_supplicant" ]; then
	enable_unit ruddi-wifi.service sys-subsystem-net-devices-wlan0.device
fi
for unit in wpa_supplicant.service wpa_supplicant@.service \
	wpa_supplicant-nl80211@.service wpa_supplicant-wired@.service; do
	disable_unit "$unit"
done

# A login prompt on the screen (tty1). systemd-getty-generator adds the one
# on the serial console from console=. Buildroot clears getty@'s default
# instance, so name tty1 here. Both take the administrators of the web
# interface (ruddi-login, getty@.service.d); in development builds also root,
# without a password.
echo "enable getty@.service tty1" >>"$preset"
mkdir -p "$TARGET_DIR/etc/systemd/system/getty.target.wants"
ln -sf /usr/lib/systemd/system/getty@.service \
	"$TARGET_DIR/etc/systemd/system/getty.target.wants/getty@tty1.service"

# SSH runs only as ruddi-ssh.service (off unless turned on). It reads
# authorized_keys from /data/ssh (dropbear -D). /root/.ssh stays an empty
# directory: systemd's tmpfiles wants it to exist and be a directory.
disable_unit dropbear.service
ln -sf /dev/null "$TARGET_DIR/etc/systemd/system/dropbear.service"
rm -rf "$TARGET_DIR/root/.ssh"
install -d -m 0700 "$TARGET_DIR/root/.ssh"
# The shell of administrators who sign in over SSH with a password. Dropbear
# accepts only shells from this file.
grep -qsx /usr/bin/ruddi-login "$TARGET_DIR/etc/shells" ||
	echo /usr/bin/ruddi-login >>"$TARGET_DIR/etc/shells"

# PAM is here for one thing: Dropbear asks ruddi-login about a password
# (etc/pam.d/sshd). Its other modules and helpers, one of them setuid, would
# only be more ways in.
pam_modules="$TARGET_DIR/usr/lib/security"
if [ -d "$pam_modules" ]; then
	if [ ! -e "$pam_modules/pam_exec.so" ]; then
		echo "post-build: linux-pam was built without pam_exec" >&2
		exit 1
	fi
	find "$pam_modules" -mindepth 1 ! -name pam_exec.so ! -name pam_permit.so \
		! -name pam_deny.so -delete
	rm -rf "$TARGET_DIR/usr/lib/pam.d" "$TARGET_DIR/etc/security" \
		"$TARGET_DIR/usr/lib/systemd/system/pam_namespace.service"
	for f in faillock mkhomedir_helper pam_namespace_helper \
		pam_timestamp_check pwhistory_helper unix_chkpwd unix_update; do
		rm -f "$TARGET_DIR/usr/bin/$f" "$TARGET_DIR/usr/sbin/$f"
	done
	find "$TARGET_DIR/etc/pam.d" -mindepth 1 ! -name sshd ! -name other -delete
fi

# systemd's tmpfiles copies some files from /usr/share/factory/etc at boot
# when /etc lacks them ("C" lines in etc.conf). /etc is read-only, so do it
# now.
etc_conf="$TARGET_DIR/usr/lib/tmpfiles.d/etc.conf"
if [ -f "$etc_conf" ]; then
	sed -n 's|^C!*[[:space:]][[:space:]]*/etc/\([^[:space:]]*\)[[:space:]].*[[:space:]]-$|\1|p' "$etc_conf" |
		while read -r f; do
			src="$TARGET_DIR/usr/share/factory/etc/$f"
			if [ ! -e "$TARGET_DIR/etc/$f" ] && [ ! -L "$TARGET_DIR/etc/$f" ] && [ -e "$src" ]; then
				cp -a "$src" "$TARGET_DIR/etc/$f"
			fi
		done
fi

# Every unit's system call filter needs libseccomp in systemd. Without it
# systemd ignores the filters and only says so in the journal, so check it
# here (docs/hardening.md).
systemd_lib=$(find "$TARGET_DIR/usr/lib/systemd" -maxdepth 1 -name 'libsystemd-shared-*.so' 2>/dev/null | head -n 1)
if [ -n "$systemd_lib" ] && ! grep -q '+SECCOMP' "$systemd_lib"; then
	echo "post-build: systemd was built without libseccomp (BR2_PACKAGE_LIBSECCOMP)" >&2
	exit 1
fi

# Console keyboard (kbd): systemd-vconsole-setup loads the keymap at boot
# (Finnish/Swedish by default, BR2_PACKAGE_SYSTEMD_VCONSOLE_DEFAULT_KEYMAP).
# No console font is set, so the font data is not needed. Keep the PC
# keymaps of the common layouts.
if [ -d "$TARGET_DIR/usr/share/keymaps" ]; then
	rm -rf "$TARGET_DIR"/usr/share/keymaps/{amiga,atari,mac,pine,ppc,sun}
	for d in "$TARGET_DIR"/usr/share/keymaps/i386/*; do
		case ${d##*/} in
		qwerty | qwertz | azerty | dvorak | colemak | include) ;;
		*) rm -rf "$d" ;;
		esac
	done
	rm -rf "$TARGET_DIR"/usr/share/{consolefonts,consoletrans,unimaps}
fi

# A DNS server must not wait minutes for "network online" at boot.
disable_unit systemd-networkd-wait-online.service
ln -sf /dev/null "$TARGET_DIR/etc/systemd/system/systemd-networkd-wait-online.service"

# Time zone: ruddi-sysd keeps /data/state/localtime pointing into
# /usr/share/zoneinfo. Without /data the link dangles and libc uses UTC.
# /etc/timezone would only repeat Buildroot's build-time default.
ln -sfn /data/state/localtime "$TARGET_DIR/etc/localtime"
rm -f "$TARGET_DIR/etc/timezone"

# Clock floor: systemd and ruddi-restore-time never set the clock earlier
# than the mtime of this file (SOURCE_DATE_EPOCH in reproducible builds).
touch -d "@${SOURCE_DATE_EPOCH:-$(date +%s)}" "$TARGET_DIR/usr/lib/clock-epoch"
