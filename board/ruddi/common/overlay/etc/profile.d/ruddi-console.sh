# SPDX-License-Identifier: AGPL-3.0-or-later
#
# systemctl and journalctl on the console and over SSH. The only pager in
# the image is busybox less, which misreads systemd's 256-colour codes (they
# show up as text such as ":5:245m") and does not quit after short output.
# So print directly, in the 16 basic colours. For long output, pipe it:
#   journalctl -b | less
export SYSTEMD_PAGER=cat
export SYSTEMD_COLORS=16
