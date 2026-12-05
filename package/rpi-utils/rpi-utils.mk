################################################################################
#
# rpi-utils
#
################################################################################

RPI_UTILS_VERSION = 5c4dd6550911b84b9c58524ac1f082e1c506f0d1
RPI_UTILS_SITE = $(call github,raspberrypi,utils,$(RPI_UTILS_VERSION))
RPI_UTILS_LICENSE = BSD-3-Clause
RPI_UTILS_LICENSE_FILES = LICENCE
RPI_UTILS_DEPENDENCIES = dtc

# Only the two tools photOS needs, built directly instead of the whole
# CMake project (which pulls in many more dependencies)
define RPI_UTILS_BUILD_CMDS
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_LDFLAGS) \
		-o $(@D)/vcgencmd/vcgencmd $(@D)/vcgencmd/vcgencmd.c
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_LDFLAGS) \
		-o $(@D)/dtmerge/dtoverlay \
		$(@D)/dtmerge/dtoverlay_main.c $(@D)/dtmerge/utils.c $(@D)/dtmerge/dtoverlay.c -lfdt
endef

define RPI_UTILS_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/vcgencmd/vcgencmd $(TARGET_DIR)/usr/bin/vcgencmd
	$(INSTALL) -D -m 0755 $(@D)/dtmerge/dtoverlay $(TARGET_DIR)/usr/bin/dtoverlay
	ln -sf dtoverlay $(TARGET_DIR)/usr/bin/dtparam
endef

$(eval $(generic-package))
