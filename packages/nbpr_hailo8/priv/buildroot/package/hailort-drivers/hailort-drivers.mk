################################################################################
#
# hailort-drivers
#
################################################################################

HAILORT_DRIVERS_VERSION = 4.24.0
# Pinned to v4.24.0's commit rather than the tag, because the tag moves: in
# September 2026 Hailo re-pointed `v4.24.0` at 5d9ce886, which deletes
# `download_firmware_hailo10h.sh` and nothing else, and the tag's tarball no
# longer matched the hash that had verified the original. A commit can't move.
HAILORT_DRIVERS_COMMIT = 2789e0ff8b75ffdbaf8f7235f55aef3c06a2ed24
HAILORT_DRIVERS_SITE = $(call github,hailo-ai,hailort-drivers,$(HAILORT_DRIVERS_COMMIT))
HAILORT_DRIVERS_LICENSE = GPL-2.0-only
HAILORT_DRIVERS_LICENSE_FILES = LICENSE
HAILORT_DRIVERS_DEPENDENCIES = linux hailort

# The PCIe driver lives under linux/pcie in the upstream tree.
HAILORT_DRIVERS_MODULE_SUBDIRS = linux/pcie

define HAILORT_DRIVERS_BUILD_CMDS
	$(MAKE) $(LINUX_MAKE_FLAGS) -C $(LINUX_DIR) M=$(@D)/$(HAILORT_DRIVERS_MODULE_SUBDIRS) modules
endef

define HAILORT_DRIVERS_INSTALL_TARGET_CMDS
	mkdir -p $(TARGET_DIR)/lib/modules/$(LINUX_VERSION_PROBED)/kernel/drivers/media/pci/hailo
	rm -f $(TARGET_DIR)/lib/modules/$(LINUX_VERSION_PROBED)/kernel/drivers/media/pci/hailo/hailo_pci.ko
	$(INSTALL) -D -m 0644 $(@D)/linux/pcie/hailo_pci.ko \
		$(TARGET_DIR)/lib/modules/$(LINUX_VERSION_PROBED)/kernel/drivers/media/pci/hailo/hailo_pci.ko
endef

$(eval $(kernel-module))
$(eval $(generic-package))
