################################################################################
#
# hailort-firmware
#
################################################################################

HAILORT_FIRMWARE_VERSION = 4.24.0
HAILORT_FIRMWARE_SITE = https://hailo-hailort.s3.eu-west-2.amazonaws.com/Hailo8/$(HAILORT_FIRMWARE_VERSION)/FW
HAILORT_FIRMWARE_SOURCE = hailo8_fw.$(HAILORT_FIRMWARE_VERSION).bin
HAILORT_FIRMWARE_LICENSE = Proprietary
HAILORT_FIRMWARE_REDISTRIBUTE = NO
# Hailo's firmware EULA lives in the hailort repo, not in the firmware
# download, and the firmware may only be distributed with it. Pinned to the
# commit of hailort's v$(HAILORT_FIRMWARE_VERSION) tag.
HAILORT_FIRMWARE_EULA_COMMIT = 63adffec12da88f1e7cfdc07f2e07681671e83e8
HAILORT_FIRMWARE_EXTRA_DOWNLOADS = https://raw.githubusercontent.com/hailo-ai/hailort/$(HAILORT_FIRMWARE_EULA_COMMIT)/hailort/hailo_firmware_eula
HAILORT_FIRMWARE_LICENSE_FILES = hailo_firmware_eula

define HAILORT_FIRMWARE_EXTRACT_CMDS
	cp $(HAILORT_FIRMWARE_DL_DIR)/$(HAILORT_FIRMWARE_SOURCE) $(@D)
	cp $(HAILORT_FIRMWARE_DL_DIR)/hailo_firmware_eula $(@D)
endef

define HAILORT_FIRMWARE_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0644 $(@D)/$(HAILORT_FIRMWARE_SOURCE) \
		$(TARGET_DIR)/lib/firmware/hailo/hailo8_fw.bin
endef

$(eval $(generic-package))
