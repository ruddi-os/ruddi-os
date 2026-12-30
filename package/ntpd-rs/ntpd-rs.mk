################################################################################
#
# ntpd-rs
#
################################################################################

NTPD_RS_VERSION = 1.9.0
# The release as published on crates.io: the daemon crate with its
# Cargo.lock. Buildroot vendors the dependencies at download time.
NTPD_RS_SITE = https://static.crates.io/crates/ntpd
NTPD_RS_SOURCE = ntpd-$(NTPD_RS_VERSION).crate
NTPD_RS_LICENSE = Apache-2.0 or MIT
NTPD_RS_LICENSE_FILES = LICENSE-APACHE LICENSE-MIT
NTPD_RS_DEPENDENCIES = host-pkgconf openssl

# Use the system OpenSSL instead of aws-lc-rs (needs cmake and has no
# tested ARMv6 support). Leave out SRV lookups, which pull in a DNS
# resolver that RuDDI OS does not want inside its time daemon, and PPS.
NTPD_RS_CARGO_BUILD_OPTS = --no-default-features --features openssl,rustcrypto
NTPD_RS_CARGO_INSTALL_OPTS = --no-default-features --features openssl,rustcrypto
NTPD_RS_CARGO_ENV = OPENSSL_NO_VENDOR=1

# After vendoring, the .crate file is a gzip tarball, but Buildroot picks
# the extractor by the file name (and gzip insists on a .gz name).
define NTPD_RS_EXTRACT_CMDS
	$(ZCAT) <$(NTPD_RS_DL_DIR)/$(NTPD_RS_SOURCE) | \
		$(TAR) --strip-components=1 -C $(@D) $(TAR_OPTIONS) -
endef

define NTPD_RS_USERS
	ntpd-rs -1 ntpd-rs -1 * - - - ntpd-rs time daemon
endef

# RuDDI OS needs the daemon and ntp-ctl, not the metrics web exporter.
# Default settings, the start wrapper and the unit come from this package.
define NTPD_RS_INSTALL_RUDDI_FILES
	rm -f $(TARGET_DIR)/usr/bin/ntp-metrics-exporter
	$(INSTALL) -D -m 0644 $(NTPD_RS_PKGDIR)/ntp.toml \
		$(TARGET_DIR)/usr/share/ntpd-rs/ntp.toml
	$(INSTALL) -D -m 0755 $(NTPD_RS_PKGDIR)/ntpd-rs-start \
		$(TARGET_DIR)/usr/libexec/ruddi/ntpd-rs-start
endef
NTPD_RS_POST_INSTALL_TARGET_HOOKS += NTPD_RS_INSTALL_RUDDI_FILES

define NTPD_RS_INSTALL_INIT_SYSTEMD
	$(INSTALL) -D -m 0644 $(NTPD_RS_PKGDIR)/ntpd-rs.service \
		$(TARGET_DIR)/usr/lib/systemd/system/ntpd-rs.service
endef

$(eval $(cargo-package))
