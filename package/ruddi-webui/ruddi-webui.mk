################################################################################
#
# ruddi-webui
#
################################################################################

# The built web interface (Vite's dist/ with .br and .gz copies next to the
# files), one tarball for every board, checked by hash. Pin a new version
# with tools/import-webui.sh.
RUDDI_WEBUI_VERSION = 0.9.0
RUDDI_WEBUI_SITE = https://codeberg.org/RuDDI-OS/ruddi-webui/releases/download/v$(RUDDI_WEBUI_VERSION)
RUDDI_WEBUI_LICENSE = AGPL-3.0-or-later
# RUDDI_WEBUI_LICENSE_FILES: this release has no LICENSE at the top.
# The files are at the top of the tarball, not in a directory.
RUDDI_WEBUI_STRIP_COMPONENTS = 0

# Static files only: nothing to compile.
RUDDI_WEBUI_ADD_TOOLCHAIN_DEPENDENCY = NO

RUDDI_WEBUI_UI_PATH = $(TARGET_DIR)/usr/share/ruddi/ui

# A fresh copy each time, so no file of an older version stays behind. The
# glob skips Buildroot's own dot files in the build directory (and a .vite/
# folder, if the tarball has one). Readable by everyone: ruddi-apid runs as
# ruddi-api.
define RUDDI_WEBUI_INSTALL_TARGET_CMDS
	test -f $(@D)/index.html
	rm -rf $(RUDDI_WEBUI_UI_PATH)
	mkdir -p $(RUDDI_WEBUI_UI_PATH)
	cp -R $(@D)/* $(RUDDI_WEBUI_UI_PATH)/
	find $(RUDDI_WEBUI_UI_PATH) -type d -exec chmod 0755 {} +
	find $(RUDDI_WEBUI_UI_PATH) -type f -exec chmod 0644 {} +
endef

$(eval $(generic-package))
