#
# Copyright (C) 2026 The M31 One UI 9 port
# SPDX-License-Identifier: Apache-2.0
#
# Our own OrangeFox (fox_16.0) device tree for the Samsung Galaxy M31 (SM-M315F).
# Only active when building for m31.

LOCAL_PATH := $(call my-dir)

ifeq ($(TARGET_DEVICE),m31)
include $(call all-makefiles-under,$(LOCAL_PATH))
endif
