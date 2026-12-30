#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Runs the real post-build.sh on a stand-in target directory (the rootfs
# overlay plus the few files Buildroot packages would have installed) and
# checks what it generates.

set -euo pipefail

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

target="$work/target"
mkdir -p "$target/etc/systemd/system/multi-user.target.wants" "$target/usr/lib/systemd/system" "$target/root/.ssh"
cp -r "$root/board/ruddi/common/overlay/." "$target/"
chmod -R a-x "$target/usr/libexec/ruddi" "$target/usr/lib/rauc" "$target/usr/bin/ruddi-tryboot-reboot"
units="$target/usr/lib/systemd/system"
# Units as the packages install them (with their [Install] sections, which
# "systemctl preset-all" reads).
cat >"$units/dropbear.service" <<'UNIT'
[Service]
ExecStart=/usr/bin/dropbear -F -R
[Install]
WantedBy=multi-user.target
UNIT
cat >"$units/wpa_supplicant.service" <<'UNIT'
[Service]
Type=dbus
BusName=fi.w1.wpa_supplicant1
ExecStart=/usr/bin/wpa_supplicant -u
[Install]
WantedBy=multi-user.target
Alias=dbus-fi.w1.wpa_supplicant1.service
UNIT
for t in wpa_supplicant@ wpa_supplicant-nl80211@ wpa_supplicant-wired@; do
	printf '[Unit]\nRequires=sys-subsystem-net-devices-%%i.device\n[Service]\nExecStart=/usr/bin/wpa_supplicant -i%%I\n[Install]\nWantedBy=multi-user.target\n' >"$units/$t.service"
done
printf '[Service]\nExecStart=/bin/true\n[Install]\nWantedBy=network-online.target\n' >"$units/systemd-networkd-wait-online.service"
# RAUC's units with Buildroot's enable drop-in, timesyncd, and ntpd-rs as its
# package installs it.
printf '[Service]\nType=dbus\nBusName=de.pengutronix.rauc\nExecStart=/usr/bin/rauc service\n[Install]\nWantedBy=multi-user.target\n' >"$units/rauc.service"
printf '[Service]\nType=oneshot\nExecStart=/usr/bin/rauc status mark-good\n[Install]\nWantedBy=multi-user.target\n' >"$units/rauc-mark-good.service"
printf '[Service]\nExecStart=/usr/lib/systemd/systemd-timesyncd\n[Install]\nWantedBy=sysinit.target\n' >"$units/systemd-timesyncd.service"
printf '[Service]\nType=notify\nExecStart=/usr/libexec/ruddi/ntpd-rs-start\n[Install]\nWantedBy=multi-user.target\n' >"$units/ntpd-rs.service"
printf '#!/bin/sh\n' >"$target/usr/bin/ntp-daemon"
chmod 0755 "$target/usr/bin/ntp-daemon"
# getty@ as Buildroot leaves it: no default instance.
printf '[Service]\nExecStart=-/usr/bin/agetty %%I\n[Install]\nWantedBy=getty.target\nDefaultInstance=tty1\n' >"$units/getty@.service"
mkdir -p "$units/getty@.service.d"
printf '[Install]\nDefaultInstance=\n' >"$units/getty@.service.d/buildroot-console.conf"
mkdir -p "$target/usr/lib/systemd/system-preset" "$target/usr/bin"
# linux-pam as its package installs it (a few of the files), and the files for
# PAM of Dropbear and BusyBox.
mkdir -p "$target/usr/lib/security/pam_filter" "$target/usr/lib/pam.d" "$target/etc/security" "$target/usr/sbin"
touch "$target/usr/lib/security/pam_"{exec,permit,deny,unix,rootok}.so "$target/usr/lib/security/pam_filter/upperLOWER"
printf 'auth required pam_unix.so nullok\n' | tee "$target/usr/lib/pam.d/login" >"$target/etc/pam.d/su"
touch "$target/etc/security/limits.conf" "$target/usr/sbin/unix_chkpwd" "$target/usr/sbin/mkhomedir_helper"
chmod 4755 "$target/usr/sbin/unix_chkpwd"
printf '[Service]\nExecStart=/usr/sbin/pam_namespace_helper\n[Install]\nWantedBy=multi-user.target\n' >"$units/pam_namespace.service"
printf '/bin/sh\n/bin/ash\n' >"$target/etc/shells"
# kbd's data as its package installs it (a few of the folders).
mkdir -p "$target/usr/share/keymaps/i386/qwerty" "$target/usr/share/keymaps/i386/include" \
	"$target/usr/share/keymaps/i386/neo" "$target/usr/share/keymaps/sun" "$target/usr/share/consolefonts"
printf 'keymaps 0-127\n' >"$target/usr/share/keymaps/i386/qwerty/fi.map.gz"
# systemd's etc.conf and factory files: locale.conf and vconsole.conf must be
# copied, the existing issue kept, nsswitch.conf (no factory file) left alone.
mkdir -p "$target/usr/lib/tmpfiles.d" "$target/usr/share/factory/etc"
printf 'L /etc/os-release - - - - ../usr/lib/os-release\nC! /etc/locale.conf - - - -\nC! /etc/nsswitch.conf - - - -\nC! /etc/vconsole.conf - - - -\nC! /etc/issue - - - -\n' \
	>"$target/usr/lib/tmpfiles.d/etc.conf"
printf 'LANG="C.UTF-8"\n' >"$target/usr/share/factory/etc/locale.conf"
printf '#KEYMAP=us\n' >"$target/usr/share/factory/etc/vconsole.conf"
printf 'factory issue\n' >"$target/usr/share/factory/etc/issue"
printf 'RuDDI OS\n' >"$target/etc/issue"
# Buildroot's own preset for wpa_supplicant.
printf 'disable wpa_supplicant@.service\ndisable wpa_supplicant-nl80211@.service\ndisable wpa_supplicant-wired@.service\n' \
	>"$target/usr/lib/systemd/system-preset/50-wpa_supplicant.preset"
printf '#!/bin/sh\n' >"$target/usr/bin/wpa_supplicant"
chmod 0755 "$target/usr/bin/wpa_supplicant"
# ruddi-core as its package installs it (reference units from ruddi-core).
printf '#!/bin/sh\n' >"$target/usr/bin/ruddi-sysd"
chmod 0755 "$target/usr/bin/ruddi-sysd"
cat >"$units/ruddi-restore-time.service" <<'UNIT'
[Unit]
DefaultDependencies=no
[Service]
Type=oneshot
ExecStart=/usr/bin/ruddi-sysd restore-time
[Install]
WantedBy=sysinit.target
UNIT
printf '[Unit]\nDefaultDependencies=no\n[Service]\nType=oneshot\nExecStart=/usr/bin/ruddi-sysd prepare-network\n[Install]\nWantedBy=sysinit.target\n' >"$units/ruddi-network-setup.service"
printf '[Socket]\nListenStream=/run/ruddi/sysd.sock\n[Install]\nWantedBy=sockets.target\n' >"$units/ruddi-sysd.socket"
printf '[Service]\nType=notify\nExecStart=/usr/bin/ruddi-sysd serve\n[Install]\nWantedBy=multi-user.target\n' >"$units/ruddi-sysd.service"
printf '[Unit]\nDefaultDependencies=no\n[Service]\nType=oneshot\nExecStart=/usr/bin/ruddi-sysd provision\n[Install]\nWantedBy=sysinit.target\n' >"$units/ruddi-provision.service"
printf '[Service]\nUser=ruddi-net\nExecStart=/usr/bin/ruddi-sysd watch-ra\n[Install]\nWantedBy=multi-user.target\n' >"$units/ruddi-ra-watch.service"
printf '[Service]\nType=oneshot\nUser=ruddi-net\nExecStart=/usr/bin/ruddi-sysd fetch-update\n' >"$units/ruddi-update-fetch.service"
printf '#!/bin/sh\n' >"$target/usr/bin/ruddi-dnsd"
chmod 0755 "$target/usr/bin/ruddi-dnsd"
printf '[Service]\nType=notify\nExecStart=/usr/bin/ruddi-dnsd\n[Install]\nWantedBy=multi-user.target\n' >"$units/ruddi-dnsd.service"
printf '[Socket]\nListenStream=/run/ruddi/dnsd.sock\nService=ruddi-dnsd.service\n[Install]\nWantedBy=sockets.target\n' >"$units/ruddi-dnsd-control.socket"
printf '#!/bin/sh\n' >"$target/usr/bin/ruddi-apid"
chmod 0755 "$target/usr/bin/ruddi-apid"
printf '[Socket]\nListenStream=443\nListenStream=80\n[Install]\nWantedBy=sockets.target\n' >"$units/ruddi-apid.socket"
printf '[Unit]\nRequires=ruddi-apid.socket\n[Service]\nType=notify\nUser=ruddi-api\nExecStart=/usr/bin/ruddi-apid\n[Install]\nWantedBy=multi-user.target\n' >"$units/ruddi-apid.service"
printf '#!/bin/sh\n' >"$target/usr/bin/ruddi-dhcpd"
chmod 0755 "$target/usr/bin/ruddi-dhcpd"
printf '[Unit]\nConditionPathExists=/run/ruddi/dhcpd.toml\n[Service]\nType=notify\nExecStart=/usr/bin/ruddi-dhcpd\n[Install]\nWantedBy=multi-user.target\n' >"$units/ruddi-dhcpd.service"
printf '[Service]\nType=oneshot\nExecStart=/usr/bin/ruddi-listc update\n' >"$units/ruddi-lists.service"
printf '[Timer]\nOnBootSec=3min\nOnUnitActiveSec=1d\n[Install]\nWantedBy=timers.target\n' >"$units/ruddi-lists.timer"
# systemd's own sockets, one of them linked the way systemd installs it, and
# its library with the list of features it was built with.
for t in creds report-basic; do
	printf '[Socket]\nListenStream=/run/x\nAccept=yes\n[Install]\nWantedBy=sockets.target\n' >"$units/systemd-$t.socket"
done
mkdir -p "$units/sockets.target.wants"
ln -s ../systemd-creds.socket "$units/sockets.target.wants/systemd-creds.socket"
printf 'x\0+PAM -AUDIT +SECCOMP -GCRYPT\0x' >"$target/usr/lib/systemd/libsystemd-shared-262.so"
ln -s /usr/lib/systemd/system/dropbear.service "$target/etc/systemd/system/multi-user.target.wants/dropbear.service"
ln -s ../run/systemd/resolve/resolv.conf "$target/etc/resolv.conf"
# Buildroot's systemd package writes this hosts line.
printf 'passwd:         files systemd\nhosts:          resolve [!UNAVAIL=return] files myhostname dns\nnetworks:       files dns\n' >"$target/etc/nsswitch.conf"
ln -s ../usr/share/zoneinfo/Etc/UTC "$target/etc/localtime"
echo Etc/UTC >"$target/etc/timezone"

BASE_DIR="$work" RUDDI_VERSION=0.1.0-test SOURCE_DATE_EPOCH=1796307000 \
	bash "$root/board/ruddi/common/post-build.sh" "$target" "$root/board/ruddi/rpi1" >"$work/log" 2>&1 || {
	cat "$work/log"
	exit 1
}

check "build.conf build" "RUDDI_BUILD=rpi1" "$(grep '^RUDDI_BUILD=' "$target/usr/lib/ruddi/build.conf")"
check "build.conf zram" "RUDDI_ZRAM_ALGORITHM=lz4" "$(grep '^RUDDI_ZRAM_ALGORITHM=' "$target/usr/lib/ruddi/build.conf")"
check "build.conf update URL (empty)" "RUDDI_UPDATE_URL=" "$(grep '^RUDDI_UPDATE_URL=' "$target/usr/lib/ruddi/build.conf")"
check "update keys directory, empty" "directory 0" "$(stat -c %F "$target/usr/lib/ruddi/update-keys") $(find "$target/usr/lib/ruddi/update-keys" -type f | wc -l)"
check "os-release" 'PRETTY_NAME="RuDDI OS 0.1.0-test (rpi1)"' "$(grep '^PRETTY_NAME=' "$target/usr/lib/os-release")"
check "fstab data" "/dev/disk/by-partuuid/52554444-07" "$(awk '$2 == "/data" { print $1 }' "$target/etc/fstab")"
check "nothing runs from /tmp and /dev/shm" 2 "$(awk '($2 == "/tmp" || $2 == "/dev/shm") && $4 ~ /noexec/' "$target/etc/fstab" | wc -l)"
check "fstab no placeholders" 0 "$(grep -c @ "$target/etc/fstab" || true)"
check "rauc compatible" "compatible=ruddi-rpi1" "$(grep '^compatible=' "$target/etc/rauc/system.conf")"
check "rauc slot B root" "device=/dev/disk/by-partuuid/52554444-06" "$(sed -n '/^\[slot.rootfs.1\]/,/^$/s/^device=//p' "$target/etc/rauc/system.conf" | sed 's/^/device=/')"
check "rauc mounts under /run (root is read-only)" "mountprefix=/run/rauc" "$(grep '^mountprefix=' "$target/etc/rauc/system.conf")"
check "rauc no placeholders" 0 "$(grep -c @ "$target/etc/rauc/system.conf" || true)"
check "keyring is the dev CA" "$(cat "$work/ruddi-dev-keys/ca.cert.pem")" "$(cat "$target/etc/rauc/keyring.pem")"
check "data-prepare requires p7, not bound to it" 'Requires=dev-disk-by\x2dpartuuid-52554444\x2d07.device' \
	"$(grep '^Requires=' "$target/usr/lib/systemd/system/ruddi-data-prepare.service.d/device.conf")"
check "data-prepare runs before fsck of p7" 'Before=systemd-fsck@dev-disk-by\x2dpartuuid-52554444\x2d07.service' \
	"$(grep '^Before=' "$target/usr/lib/systemd/system/ruddi-data-prepare.service.d/device.conf")"
check "/data before local-fs.target" 1 "$(grep -c 'x-systemd.before=local-fs.target' "$target/etc/fstab")"
check "data-prepare waits for p7" 'After=dev-disk-by\x2dpartuuid-52554444\x2d07.device' \
	"$(grep '^After=' "$target/usr/lib/systemd/system/ruddi-data-prepare.service.d/device.conf")"
check "resolv.conf" "nameserver 127.0.0.1" "$(head -n 1 "$target/etc/resolv.conf")"
check "lookups go to the DNS engine, not resolved" "hosts:          files myhostname dns" "$(grep '^hosts:' "$target/etc/nsswitch.conf")"
check "nsswitch keeps its other lines" "networks:       files dns" "$(grep '^networks:' "$target/etc/nsswitch.conf")"
check "zram enabled" /usr/lib/systemd/system/ruddi-zram.service "$(readlink "$target/etc/systemd/system/swap.target.wants/ruddi-zram.service")"
check "dnsd enabled" /usr/lib/systemd/system/ruddi-dnsd.service "$(readlink "$target/etc/systemd/system/multi-user.target.wants/ruddi-dnsd.service")"
check "apid socket enabled" /usr/lib/systemd/system/ruddi-apid.socket "$(readlink "$target/etc/systemd/system/sockets.target.wants/ruddi-apid.socket")"
check "apid enabled" /usr/lib/systemd/system/ruddi-apid.service "$(readlink "$target/etc/systemd/system/multi-user.target.wants/ruddi-apid.service")"
check "dnsd control socket enabled" /usr/lib/systemd/system/ruddi-dnsd-control.socket "$(readlink "$target/etc/systemd/system/sockets.target.wants/ruddi-dnsd-control.socket")"
check "dhcpd enabled (starts only with DHCP on)" /usr/lib/systemd/system/ruddi-dhcpd.service "$(readlink "$target/etc/systemd/system/multi-user.target.wants/ruddi-dhcpd.service")"
check "os-release image version" "IMAGE_VERSION=0.1.0-test" "$(grep '^IMAGE_VERSION=' "$target/usr/lib/os-release")"
check "os-release variant" "VARIANT_ID=rpi1" "$(grep '^VARIANT_ID=' "$target/usr/lib/os-release")"
check "list timer enabled" /usr/lib/systemd/system/ruddi-lists.timer "$(readlink "$target/etc/systemd/system/timers.target.wants/ruddi-lists.timer")"
check "preset disables the list service" 1 "$(grep -cx 'disable ruddi-lists.service' "$target/usr/lib/systemd/system-preset/10-ruddi.preset")"
check "no DNS stand-in left" "" "$(find "$target/etc/systemd/system" "$target/usr/lib/systemd/system" -name 'ruddi-dns-standin*' -o -name 'dnsmasq*')"
check "wifi starts with wlan0" /usr/lib/systemd/system/ruddi-wifi.service "$(readlink "$target/etc/systemd/system/sys-subsystem-net-devices-wlan0.device.wants/ruddi-wifi.service")"
check "sysd socket enabled" /usr/lib/systemd/system/ruddi-sysd.socket "$(readlink "$target/etc/systemd/system/sockets.target.wants/ruddi-sysd.socket")"
check "sysd enabled" /usr/lib/systemd/system/ruddi-sysd.service "$(readlink "$target/etc/systemd/system/multi-user.target.wants/ruddi-sysd.service")"
check "network-setup enabled" /usr/lib/systemd/system/ruddi-network-setup.service "$(readlink "$target/etc/systemd/system/sysinit.target.wants/ruddi-network-setup.service")"
check "restore-time enabled" /usr/lib/systemd/system/ruddi-restore-time.service "$(readlink "$target/etc/systemd/system/sysinit.target.wants/ruddi-restore-time.service")"
preset="$target/usr/lib/systemd/system-preset/10-ruddi.preset"
check "preset enables sysd" 1 "$(grep -cx 'enable ruddi-sysd.service' "$preset")"
check "preset disables stock wpa_supplicant" 1 "$(grep -cx 'disable wpa_supplicant.service' "$preset")"
check "preset disables dropbear" 1 "$(grep -cx 'disable dropbear.service' "$preset")"
check "localtime from /data" /data/state/localtime "$(readlink "$target/etc/localtime")"
check "no stale /etc/timezone" no "$([ -e "$target/etc/timezone" ] && echo yes || echo no)"
check "clock floor" 1796307000 "$(stat -c %Y "$target/usr/lib/clock-epoch")"
check "ssh unit enabled (gated by /data/ssh/enabled)" /usr/lib/systemd/system/ruddi-ssh.service "$(readlink "$target/etc/systemd/system/multi-user.target.wants/ruddi-ssh.service")"
check "stock dropbear masked" /dev/null "$(readlink "$target/etc/systemd/system/dropbear.service")"
check "stock dropbear not wanted" no "$([ -e "$target/etc/systemd/system/multi-user.target.wants/dropbear.service" ] || [ -L "$target/etc/systemd/system/multi-user.target.wants/dropbear.service" ] && echo yes || echo no)"
check "/root/.ssh is a plain directory" "directory 700" "$(stat -c '%F %a' "$target/root/.ssh")"
check "shells: ruddi-login once" "/bin/sh /bin/ash /usr/bin/ruddi-login" "$(paste -sd ' ' "$target/etc/shells")"
check "PAM: only what sshd needs" "pam_deny.so pam_exec.so pam_permit.so" \
	"$(find "$target/usr/lib/security" -mindepth 1 -printf '%f\n' | sort | paste -sd ' ')"
check "PAM: only our services" "other sshd" "$(find "$target/etc/pam.d" -type f -printf '%f\n' | sort | paste -sd ' ')"
check "PAM: everything else denied" "" "$(sed 's/#.*//; /^$/d' "$target/etc/pam.d/other" | grep -v 'required[[:space:]]*pam_deny.so$' || true)"
check "PAM: no other files" "" "$(ls -d "$target/usr/lib/pam.d" "$target/etc/security" "$units/pam_namespace.service" \
	"$target/usr/sbin/unix_chkpwd" "$target/usr/sbin/mkhomedir_helper" 2>/dev/null)"
check "PAM: nothing setuid" "" "$(find "$target" -perm /6000 -type f)"
check "prompts start ruddi-login" 2 "$(cat "$units"/{getty@,serial-getty@}.service.d/10-ruddi-login.conf |
	grep -c '^ExecStart=-/usr/bin/agetty --login-program /usr/bin/ruddi-login --login-options "console -- \\\\u" ')"
check "firewall enabled" /usr/lib/systemd/system/ruddi-firewall.service "$(readlink "$target/etc/systemd/system/sysinit.target.wants/ruddi-firewall.service")"
for t in creds report-basic journalctl storage-block; do
	check "systemd-$t.socket masked" /dev/null "$(readlink "$target/etc/systemd/system/systemd-$t.socket")"
done
check "only root may call RAUC" 0 "$(grep -c 'context="default"' "$target/usr/share/dbus-1/system.d/de.pengutronix.rauc.conf" || true)"
check "locale.conf from factory" 'LANG="C.UTF-8"' "$(cat "$target/etc/locale.conf")"
check "vconsole.conf from factory" '#KEYMAP=us' "$(cat "$target/etc/vconsole.conf")"
check "existing /etc/issue kept" 'RuDDI OS' "$(cat "$target/etc/issue")"
check "nsswitch.conf kept (no factory file)" "passwd:         files systemd" "$(head -n 1 "$target/etc/nsswitch.conf")"
check "login prompt on the screen" /usr/lib/systemd/system/getty@.service "$(readlink "$target/etc/systemd/system/getty.target.wants/getty@tty1.service")"
check "preset names the tty1 prompt" 1 "$(grep -cx 'enable getty@.service tty1' "$preset")"
check "keymaps: Finnish kept" yes "$([ -e "$target/usr/share/keymaps/i386/qwerty/fi.map.gz" ] && echo yes)"
check "keymaps: includes kept" yes "$([ -d "$target/usr/share/keymaps/i386/include" ] && echo yes)"
check "keymaps: rare layouts and other machines removed" "" "$(ls -d "$target/usr/share/keymaps/i386/neo" "$target/usr/share/keymaps/sun" 2>/dev/null)"
check "no console fonts" "" "$(ls -d "$target/usr/share/consolefonts" 2>/dev/null)"
check "preset enables the trial guard" 1 "$(grep -cx 'enable ruddi-trial-guard.timer' "$preset")"
check "preset: rauc only on demand" 1 "$(grep -cx 'disable rauc.service' "$preset")"
check "preset: no boot-time mark-good" 1 "$(grep -cx 'disable rauc-mark-good.service' "$preset")"
check "preset enables ntpd-rs" 1 "$(grep -cx 'enable ntpd-rs.service' "$preset")"
check "preset disables timesyncd" 1 "$(grep -cx 'disable systemd-timesyncd.service' "$preset")"
check "preset enables provisioning" 1 "$(grep -cx 'enable ruddi-provision.service' "$preset")"
check "preset enables the RA watch" 1 "$(grep -cx 'enable ruddi-ra-watch.service' "$preset")"
check "wait-online masked" /dev/null "$(readlink "$target/etc/systemd/system/systemd-networkd-wait-online.service")"
check "/data mount point" yes "$([ -d "$target/data" ] && echo yes)"
check "backend executable" yes "$([ -x "$target/usr/lib/rauc/ruddi-tryboot-backend" ] && echo yes)"
check "scripts executable" yes "$([ -x "$target/usr/libexec/ruddi/zram-setup" ] && [ -x "$target/usr/bin/ruddi-tryboot-reboot" ] && echo yes)"

# What Buildroot does next: "systemctl preset-all" on the target. Needs a
# host systemctl; the result must be the same set of units.
if command -v systemctl >/dev/null 2>&1; then
	systemctl --root="$target" preset-all >"$work/preset.log" 2>&1 || {
		cat "$work/preset.log"
		fail=$((fail + 1))
	}
	wants() { # target unit
		readlink "$target/etc/systemd/system/$1.wants/$2" || echo missing
	}
	check "after preset-all: sysd" /usr/lib/systemd/system/ruddi-sysd.service "$(wants multi-user.target ruddi-sysd.service)"
	check "after preset-all: sysd socket" /usr/lib/systemd/system/ruddi-sysd.socket "$(wants sockets.target ruddi-sysd.socket)"
	check "after preset-all: network-setup" /usr/lib/systemd/system/ruddi-network-setup.service "$(wants sysinit.target ruddi-network-setup.service)"
	check "after preset-all: restore-time" /usr/lib/systemd/system/ruddi-restore-time.service "$(wants sysinit.target ruddi-restore-time.service)"
	check "after preset-all: zram" /usr/lib/systemd/system/ruddi-zram.service "$(wants swap.target ruddi-zram.service)"
	check "after preset-all: wifi" /usr/lib/systemd/system/ruddi-wifi.service "$(wants sys-subsystem-net-devices-wlan0.device ruddi-wifi.service)"
	check "after preset-all: ssh unit" /usr/lib/systemd/system/ruddi-ssh.service "$(wants multi-user.target ruddi-ssh.service)"
	check "after preset-all: dnsd" /usr/lib/systemd/system/ruddi-dnsd.service "$(wants multi-user.target ruddi-dnsd.service)"
	check "after preset-all: apid socket" /usr/lib/systemd/system/ruddi-apid.socket "$(wants sockets.target ruddi-apid.socket)"
	check "after preset-all: apid" /usr/lib/systemd/system/ruddi-apid.service "$(wants multi-user.target ruddi-apid.service)"
	check "after preset-all: dnsd control socket" /usr/lib/systemd/system/ruddi-dnsd-control.socket "$(wants sockets.target ruddi-dnsd-control.socket)"
	check "after preset-all: dhcpd" /usr/lib/systemd/system/ruddi-dhcpd.service "$(wants multi-user.target ruddi-dhcpd.service)"
	check "after preset-all: list timer" /usr/lib/systemd/system/ruddi-lists.timer "$(wants timers.target ruddi-lists.timer)"
	check "after preset-all: list service not wanted" "" "$(find "$target/etc/systemd/system" -name 'ruddi-lists.service')"
	check "after preset-all: no wpa_supplicant units" "" \
		"$(find "$target/etc/systemd/system" -name 'wpa_supplicant*' -o -name 'dbus-fi.w1.wpa_supplicant1.service' | sort)"
	check "after preset-all: dropbear still masked" /dev/null "$(readlink "$target/etc/systemd/system/dropbear.service")"
	check "after preset-all: no dropbear link" missing "$(wants multi-user.target dropbear.service)"
	check "after preset-all: tty1 prompt" /usr/lib/systemd/system/getty@.service "$(wants getty.target getty@tty1.service)"
	check "after preset-all: trial guard" /usr/lib/systemd/system/ruddi-trial-guard.timer "$(wants timers.target ruddi-trial-guard.timer)"
	check "after preset-all: rauc not linked" missing "$(wants multi-user.target rauc.service)"
	check "after preset-all: no mark-good at boot" missing "$(wants multi-user.target rauc-mark-good.service)"
	check "after preset-all: ntpd-rs" /usr/lib/systemd/system/ntpd-rs.service "$(wants multi-user.target ntpd-rs.service)"
	check "after preset-all: no timesyncd" missing "$(wants sysinit.target systemd-timesyncd.service)"
	check "after preset-all: provisioning" /usr/lib/systemd/system/ruddi-provision.service "$(wants sysinit.target ruddi-provision.service)"
	check "after preset-all: RA watch" /usr/lib/systemd/system/ruddi-ra-watch.service "$(wants multi-user.target ruddi-ra-watch.service)"
	check "after preset-all: firewall" /usr/lib/systemd/system/ruddi-firewall.service "$(wants sysinit.target ruddi-firewall.service)"
	check "after preset-all: systemd's sockets still masked" "/dev/null /dev/null" \
		"$(readlink "$target/etc/systemd/system/systemd-creds.socket") $(readlink "$target/etc/systemd/system/systemd-report-basic.socket")"
	check "after preset-all: update fetch stays static" "" "$(find "$target/etc/systemd/system" -name 'ruddi-update-fetch.service')"
else
	echo "post-build: no systemctl on this machine, preset-all not checked"
fi

# A build without ruddi-core and without wpa_supplicant (stand-in for a
# minimal build): no links to units that are not there.
target2="$work/target2"
mkdir -p "$target2/usr/lib/systemd/system" "$target2/root"
cp -r "$root/board/ruddi/common/overlay/." "$target2/"
mkdir -p "$work/keys"
printf 'untrusted comment: test key\nRWQtest\n' >"$work/keys/test.pub"
BASE_DIR="$work" RUDDI_VERSION=0.1.0-test RUDDI_UPDATE_KEYS="$work/keys" RUDDI_UPDATE_URL=https://updates.example/ \
	bash "$root/board/ruddi/common/post-build.sh" "$target2" "$root/board/ruddi/rpi2" >"$work/log2" 2>&1 || {
	cat "$work/log2"
	exit 1
}
check "no sysd links without ruddi-core" "" "$(find "$target2/etc/systemd/system" -name 'ruddi-sysd*' -o -name 'ruddi-restore-time*' -o -name 'ruddi-network-setup*' -o -name 'ruddi-dnsd*' -o -name 'ruddi-dhcpd*' -o -name 'ruddi-apid*' -o -name 'ruddi-lists*')"
check "no wifi link without wpa_supplicant" "" "$(find "$target2/etc/systemd/system" -name 'ruddi-wifi*')"
check "minimal build: /root/.ssh directory" "directory 700" "$(stat -c '%F %a' "$target2/root/.ssh")"
check "no ntpd-rs link without ntpd-rs" "" "$(find "$target2/etc/systemd/system" -name 'ntpd-rs*')"
check "update key copied" "$(cat "$work/keys/test.pub")" "$(cat "$target2/usr/lib/ruddi/update-keys/test.pub")"
check "build.conf update URL" "RUDDI_UPDATE_URL=https://updates.example/" "$(grep '^RUDDI_UPDATE_URL=' "$target2/usr/lib/ruddi/build.conf")"

# systemd without system call filters must not get into an image.
printf 'x\0+PAM -AUDIT -SECCOMP -GCRYPT\0x' >"$target2/usr/lib/systemd/libsystemd-shared-262.so"
check "systemd without seccomp stops the build" "1 1" "$(
	BASE_DIR="$work" RUDDI_VERSION=2026.12.0-test \
		bash "$root/board/ruddi/common/post-build.sh" "$target2" "$root/board/ruddi/rpi2" >"$work/log3" 2>&1
	echo "$? $(grep -c 'without libseccomp' "$work/log3")"
)"

echo "post-build: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
