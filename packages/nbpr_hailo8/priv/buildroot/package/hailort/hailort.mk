################################################################################
#
# hailort
#
################################################################################

HAILORT_VERSION = 4.24.0
HAILORT_SITE = $(call github,hailo-ai,hailort,v$(HAILORT_VERSION))
# HailoRT's CMake fetches the third-party code it compiles in (see
# LICENSE-3RD-PARTY.md) into hailort/external/<dep>-src at configure time, so
# these licence files only exist once the package has been configured. NBPR
# always builds before it collects legal-info.
HAILORT_LICENSE = MIT, BSD-3-Clause (protobuf, CLI11), BSD-2-Clause (xxHash, readerwriterqueue), MPL-2.0 (Eigen), MIT (nlohmann_json, DotWriter)
HAILORT_LICENSE_FILES = hailort/LICENSE hailort/LICENSE-3RD-PARTY.md \
	hailort/external/protobuf-src/LICENSE \
	hailort/external/cli11-src/LICENSE \
	hailort/external/json-src/LICENSE.MIT \
	hailort/external/dotwriter-src/LICENSE \
	hailort/external/readerwriterqueue-src/LICENSE.md \
	hailort/external/xxhash-src/LICENSE \
	hailort/external/eigen-src/COPYING.MPL2 \
	hailort/external/eigen-src/COPYING.README \
	hailort/external/eigen-src/COPYING.BSD \
	hailort/external/eigen-src/COPYING.LGPL \
	hailort/external/eigen-src/COPYING.MINPACK \
	hailort/external/eigen-src/COPYING.APACHE
HAILORT_SUPPORTS_IN_SOURCE_BUILD = NO
HAILORT_INSTALL_STAGING = YES

HAILORT_DEPENDENCIES = spdlog_hailort

# HailoRT vendors and builds its own protobuf (v21.12). It links
# libhailort against libprotobuf-lite dynamically, but doesn't install
# the shared object into the target. Copy it out of the build tree so
# libhailort can resolve it at runtime. The soname (.so.32) tracks the
# bundled protobuf version; bump it alongside HAILORT_VERSION if protobuf
# changes.
define HAILORT_INSTALL_PROTOBUF_LITE
	$(INSTALL) -D -m 0644 $(@D)/buildroot-build/_deps/protobuf-build/libprotobuf-lite.so.32 \
		$(TARGET_DIR)/usr/lib/libprotobuf-lite.so.32
endef

HAILORT_POST_INSTALL_TARGET_HOOKS += HAILORT_INSTALL_PROTOBUF_LITE

$(eval $(cmake-package))
