################################################################################
#
# simple-server — the C/Mongoose orchestrator (:9090) + web UI (:8080),
# installed under /opt/simple-server together with the 21-module store
# and the UI assets, plus /etc/simple-server.conf.
#
# The source lives in the repository itself (this external tree's parent),
# so the package uses the "local" site method: Buildroot rsync-copies the
# repo into $(BUILD_DIR)/simple-server-$(VERSION)/ (VCS dirs excluded) and
# we cross-compile with the bootlin musl toolchain. Mongoose 7.14 is NOT
# vendored: scripts/build-os.sh stages mongoose.c/.h into $(DL_DIR)
# before the build (local-site packages skip the download machinery).
#
# On target the two services are supervised by runsv units shipped in the
# board overlay (/etc/sv/simple-server/run, /etc/sv/simple-webui/run).
#
################################################################################

SIMPLE_SERVER_VERSION = 1.2.0
SIMPLE_SERVER_SITE = $(BR2_EXTERNAL_SIMPLEPI_PATH)/..
SIMPLE_SERVER_SITE_METHOD = local
SIMPLE_SERVER_LICENSE = MIT

# musl + aarch64. Same flags as the repo Makefiles (-O2 orchestrator,
# -Os webui); $(TARGET_CFLAGS) carries buildroot's arch/PIE/hardening bits.
# Notes from the first real end-to-end build:
#   - SS_VERSION quotes are shell-escaped (\"...\") so gcc receives a C
#     string literal — unquoted, -DSS_VERSION=1.2.0 becomes a pp-number and
#     dies with "too many decimal points in number" at every use site.
#   - binaries go to $(@D)/.build/: the rsynced repo copy already contains
#     an orchestrator/ DIRECTORY, so -o $(@D)/orchestrator collides.
#   - -I$(DL_DIR): the amalgamated source includes "mongoose.h"; the file
#     is staged under its PLAIN name in $(DL_DIR) (versioned names would
#     break the #include resolution).
#   - the conf ships from os/package/simple-server/ ($(SITE) is the repo
#     ROOT, so the tree keeps its os/ prefix under $(@D)).
define SIMPLE_SERVER_BUILD_CMDS
	mkdir -p $(@D)/.build
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_LDFLAGS) -std=gnu11 \
		-I$(@D)/ui-c -I$(DL_DIR) -DSS_VERSION=\"$(SIMPLE_SERVER_VERSION)\" \
		-o $(@D)/.build/orchestrator \
		$(@D)/orchestrator/orchestrator.c $(DL_DIR)/mongoose.c
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_LDFLAGS) -std=gnu11 -Os \
		-DMG_ENABLE_LINES=0 -I$(@D)/ui-c -I$(DL_DIR) -DSS_VERSION=\"$(SIMPLE_SERVER_VERSION)\" \
		-o $(@D)/.build/webui \
		$(@D)/ui-c/webui.c $(DL_DIR)/mongoose.c
endef

define SIMPLE_SERVER_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/.build/orchestrator $(TARGET_DIR)/usr/bin/orchestrator
	$(INSTALL) -D -m 0755 $(@D)/.build/webui      $(TARGET_DIR)/usr/bin/webui
	mkdir -p $(TARGET_DIR)/opt/simple-server
	cp -r $(@D)/modstore $(TARGET_DIR)/opt/simple-server/modstore
	mkdir -p $(TARGET_DIR)/opt/simple-server/ui-c/www
	$(INSTALL) -D -m 0644 $(@D)/ui-c/www/index.html \
		$(TARGET_DIR)/opt/simple-server/ui-c/www/index.html
	$(INSTALL) -D -m 0644 $(@D)/os/package/simple-server/simple-server.conf \
		$(TARGET_DIR)/etc/simple-server.conf
	echo "$(SIMPLE_SERVER_VERSION)" > $(TARGET_DIR)/opt/simple-server/VERSION
endef

$(eval $(generic-package))
