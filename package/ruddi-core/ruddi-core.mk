################################################################################
#
# ruddi-core
#
################################################################################

# Prebuilt static (musl) binaries from the ruddi-core repository, one
# tarball per image build, made by its tools/package.sh and checked by hash.
# Pin a new version with tools/import-core.sh.
RUDDI_CORE_VERSION = 0.9.6
RUDDI_CORE_BUILD = $(call qstrip,$(BR2_PACKAGE_RUDDI_CORE_BUILD))
RUDDI_CORE_SITE = https://codeberg.org/RuDDI-OS/ruddi-core/releases/download/v$(RUDDI_CORE_VERSION)
RUDDI_CORE_SOURCE = ruddi-core-$(RUDDI_CORE_VERSION)-$(RUDDI_CORE_BUILD).tar.gz
RUDDI_CORE_LICENSE = AGPL-3.0-or-later
RUDDI_CORE_LICENSE_FILES = LICENSE

# The binaries are static and already built: nothing to compile here.
RUDDI_CORE_ADD_TOOLCHAIN_DEPENDENCY = NO

# What the package installs. tools/import-core.sh reads these lists and
# refuses a tarball that lacks any of the files.
RUDDI_CORE_PROGRAMS = ruddi-sysd ruddictl ruddi-listc ruddi-dnsd ruddi-dhcpd ruddi-apid ruddi-login
RUDDI_CORE_UNITS = \
	ruddi-apid.service \
	ruddi-apid.socket \
	ruddi-dhcpd.service \
	ruddi-dnsd-control.socket \
	ruddi-dnsd.service \
	ruddi-lists.service \
	ruddi-lists.timer \
	ruddi-login-users.path \
	ruddi-login-users.service \
	ruddi-network-setup.service \
	ruddi-provision.service \
	ruddi-ra-watch.service \
	ruddi-restore-time.service \
	ruddi-sysd.service \
	ruddi-sysd.socket \
	ruddi-update-fetch.service
RUDDI_CORE_TMPFILES = ruddi-core.conf
# Read-only data in /usr/share/ruddi (oui.bin: MAC vendor names for the API).
RUDDI_CORE_DATA = oui.bin

define RUDDI_CORE_INSTALL_TARGET_CMDS
	$(foreach f,$(RUDDI_CORE_PROGRAMS),\
		$(INSTALL) -D -m 0755 $(@D)/usr/bin/$(f) \
			$(TARGET_DIR)/usr/bin/$(f)$(sep))
	$(foreach f,$(RUDDI_CORE_DATA),\
		$(INSTALL) -D -m 0644 $(@D)/usr/share/ruddi/$(f) \
			$(TARGET_DIR)/usr/share/ruddi/$(f)$(sep))
endef

# Enabled by the image's preset policy (board/ruddi/common/post-build.sh).
define RUDDI_CORE_INSTALL_INIT_SYSTEMD
	$(foreach f,$(RUDDI_CORE_UNITS),\
		$(INSTALL) -D -m 0644 $(@D)/usr/lib/systemd/system/$(f) \
			$(TARGET_DIR)/usr/lib/systemd/system/$(f)$(sep))
	$(foreach f,$(RUDDI_CORE_TMPFILES),\
		$(INSTALL) -D -m 0644 $(@D)/usr/lib/tmpfiles.d/$(f) \
			$(TARGET_DIR)/usr/lib/tmpfiles.d/$(f)$(sep))
endef

# Contract: sysd reads these from the flat files (no NSS). Members of
# ruddi-sysd may connect to /run/ruddi/sysd.sock; ruddi-api gets the
# admin role and reads /data/history and dnsd's control socket through its
# group. ruddi-dns runs ruddi-dnsd and the list downloads (it owns
# /data/lists); ruddi-dhcp runs ruddi-dhcpd (it owns /data/state/dhcp).
# ruddi-net runs sysd's unprivileged helpers (manifest download, router
# advertisement watch). The users are in the image's flat files, so they
# exist before systemd-tmpfiles-setup gives those directories their groups.
define RUDDI_CORE_USERS
	- -1 ruddi-sysd -1 - - - - RuDDI system daemon clients
	ruddi-api -1 ruddi-api -1 * - - ruddi-sysd RuDDI API daemon
	ruddi-dns -1 ruddi-dns -1 * - - - RuDDI DNS daemon
	ruddi-dhcp -1 ruddi-dhcp -1 * - - - RuDDI DHCP daemon
	ruddi-net -1 ruddi-net -1 * - - - RuDDI network helpers
endef

$(eval $(generic-package))
