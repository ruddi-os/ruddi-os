#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Every check that runs without building an image. CI runs this on each push;
# run it before you commit.
#
# Usage: tools/check.sh [buildroot directory]
# Needs: shellcheck, genimage >= 20, mtools, dosfstools, e2fsprogs,
# squashfs-tools, sfdisk, openssl, rauc, jq, busybox (optional),
# systemctl (optional, checks the unit policy), python3 with magic and
# flake8 (for Buildroot's check-package).

set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

echo "== shellcheck"
shellcheck -x -e SC1091 \
	board/ruddi/common/*.sh \
	board/ruddi/common/rauc/hook.sh \
	board/ruddi/common/overlay/usr/lib/rauc/ruddi-tryboot-backend \
	board/ruddi/common/overlay/usr/bin/ruddi-tryboot-reboot \
	board/ruddi/common/overlay/usr/libexec/ruddi/* \
	package/ntpd-rs/ntpd-rs-start \
	tools/*.sh tools/test/*.sh

echo "== tryboot backend"
sh tools/test/test-tryboot-backend.sh
if command -v busybox >/dev/null 2>&1; then
	# The device runs it with BusyBox ash.
	RUDDI_TEST_SHELL="busybox sh" sh tools/test/test-tryboot-backend.sh
fi

echo "== tryboot reboot"
sh tools/test/test-tryboot-reboot.sh
if command -v busybox >/dev/null 2>&1; then
	RUDDI_TEST_SHELL="busybox sh" sh tools/test/test-tryboot-reboot.sh >/dev/null
fi

echo "== trial guard"
sh tools/test/test-trial-guard.sh
if command -v busybox >/dev/null 2>&1; then
	RUDDI_TEST_SHELL="busybox sh" sh tools/test/test-trial-guard.sh >/dev/null
fi

echo "== ssh server"
sh tools/test/test-ssh-server.sh
if command -v busybox >/dev/null 2>&1; then
	RUDDI_TEST_SHELL="busybox sh" sh tools/test/test-ssh-server.sh >/dev/null
fi

echo "== power-cut test script (offline parts)"
python3 tools/power-cut-qemu.py --self-test

echo "== list download test script (host side)"
python3 tools/list-download-qemu.py --self-test

echo "== version and file names"
bash tools/test/test-version.sh

echo "== post-build"
bash tools/test/test-post-build.sh

echo "== firewall"
bash tools/test/test-firewall.sh

echo "== component list"
sh tools/test/test-image-sbom.sh

echo "== ruddi-core import"
sh tools/test/test-import-core.sh

echo "== ruddi-webui import"
sh tools/test/test-import-webui.sh

echo "== image layout and bundle"
bash tools/test/test-image-layout.sh

echo "== defconfigs"
br=${1:-$root/buildroot}
[ -d "$br" ] || sh tools/fetch-buildroot.sh "$br"
sh tools/check-defconfigs.sh "$br"

echo "== check-package"
"$br/utils/check-package" --br2-external package/*/*

echo "== overlay layout (merged /usr and bin, as systemd needs)"
(cd "$br" && support/scripts/check-merged -t overlay -u -b "$root/board/ruddi/common/overlay")
echo "overlay ok"

echo "all checks passed"
