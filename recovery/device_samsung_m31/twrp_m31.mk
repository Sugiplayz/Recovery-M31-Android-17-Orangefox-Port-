#
# Copyright (C) 2026 The M31 One UI 9 port
# SPDX-License-Identifier: Apache-2.0
#

# Common AOSP product config. 64-bit only: every binary the recovery runs, including the vendor
# keymaster/gatekeeper/TEEGRIS services, is arm64.
$(call inherit-product, $(SRC_TARGET_DIR)/product/base.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/core_64_bit_only.mk)

# TWRP / OrangeFox product config
$(call inherit-product, vendor/twrp/config/common.mk)

# Device specifics
$(call inherit-product, device/samsung/m31/device.mk)

## Device identifier. This must come after all inclusions.
PRODUCT_DEVICE := m31
PRODUCT_NAME := twrp_m31
PRODUCT_BRAND := samsung
PRODUCT_MODEL := SM-M315F
PRODUCT_MANUFACTURER := samsung
