#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Sets the executable bit on every script in the tree. Needed when the tree
# was copied somewhere that drops file modes. After running it in a git
# checkout, commit the mode changes (git add -u).

set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

chmod 0755 \
	board/ruddi/common/post-build.sh \
	board/ruddi/common/post-image.sh \
	board/ruddi/common/rauc/hook.sh \
	board/ruddi/common/overlay/usr/lib/rauc/ruddi-tryboot-backend \
	board/ruddi/common/overlay/usr/bin/ruddi-tryboot-reboot \
	board/ruddi/common/overlay/usr/libexec/ruddi/* \
	tools/*.sh \
	tools/test/*.sh
