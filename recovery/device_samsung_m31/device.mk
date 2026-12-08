#
# Copyright (C) 2026 The M31 One UI 9 port
# SPDX-License-Identifier: Apache-2.0
#

LOCAL_PATH := device/samsung/m31

# Dynamic partitions: the M31 has one "super" partition (non-A/B).
PRODUCT_USE_DYNAMIC_PARTITIONS := true

# The M31 launched with Android 10 (ro.product.first_api_level=29 in its vendor).
PRODUCT_SHIPPING_API_LEVEL := 29

# A recovery-only build ships no kernel config for the OTA VINTF check to read.
PRODUCT_OTA_ENFORCE_VINTF_KERNEL_REQUIREMENTS := false

# No fastbootd: Samsung phones have no fastboot; flashing is Odin/Heimdall (download mode) or this recovery.

# No PRODUCT_SOONG_NAMESPACES: this tree has no Soong (Android.bp) modules, and a namespace entry without a
# soong_namespace module is at best unused.
