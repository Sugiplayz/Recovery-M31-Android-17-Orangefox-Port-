#
# Copyright (C) 2026 The M31 One UI 9 port
# SPDX-License-Identifier: Apache-2.0
#
# Our own OrangeFox (fox_16.0) device tree for the Samsung Galaxy M31 (SM-M315F, Exynos 9611, non-A/B, super).
# Every value below comes from the M31's official CXB1 firmware or from our own kernel source; README.md lists
# where each one comes from.
#

DEVICE_PATH := device/samsung/m31

# ---------------------------------------------------------------------------------------------------------
# Architecture
# Cortex-A73 + Cortex-A53 are ARMv8.0. Plain armv8-a, generic tuning: nothing in the recovery may use newer
# instructions (same rule as the ARMv8.0 checks for the ROM). 64-bit only (see twrp_m31.mk).
# ---------------------------------------------------------------------------------------------------------
TARGET_ARCH := arm64
TARGET_ARCH_VARIANT := armv8-a
TARGET_CPU_ABI := arm64-v8a
TARGET_CPU_ABI2 :=
TARGET_CPU_VARIANT := generic
TARGET_CPU_SMP := true
TARGET_SUPPORTS_64_BIT_APPS := true

# ---------------------------------------------------------------------------------------------------------
# Platform
# ---------------------------------------------------------------------------------------------------------
BOARD_VENDOR := samsung
TARGET_SOC := exynos9611
TARGET_BOARD_PLATFORM := exynos9611
TARGET_BOOTLOADER_BOARD_NAME := exynos9611
TARGET_NO_BOOTLOADER := true
TARGET_NO_RADIOIMAGE := true

ALLOW_MISSING_DEPENDENCIES := true
BUILD_BROKEN_DUP_RULES := true
BUILD_BROKEN_ELF_PREBUILT_PRODUCT_COPY_FILES := true

# ---------------------------------------------------------------------------------------------------------
# Kernel: our own (Linux 4.14 "Something New" + Android 17 support), built from source, raw Image.
# Header v2 layout, addresses, page size and board name are the stock CXB1 recovery.img's.
# dtb and recovery_dtbo are the stock CXB1 ones (Samsung DT-table format), the same pairing the kernel's own
# installer uses (it swaps only the Image and keeps the phone's DT).
# The final recovery.img is repacked by scripts/44-pack-recovery.sh with the exact stock header values
# (os_version / os_patch_level / board / cmdline) and checked against the bootloader's ramdisk limit.
# ---------------------------------------------------------------------------------------------------------
TARGET_PREBUILT_KERNEL := $(DEVICE_PATH)/prebuilt/Image
BOARD_KERNEL_IMAGE_NAME := Image
BOARD_BOOT_HEADER_VERSION := 2
BOARD_KERNEL_BASE := 0x10000000
BOARD_KERNEL_PAGESIZE := 2048
BOARD_KERNEL_CMDLINE := androidboot.hardware=exynos9611 androidboot.selinux=permissive loop.max_part=7
BOARD_MKBOOTIMG_ARGS += --header_version $(BOARD_BOOT_HEADER_VERSION)
BOARD_MKBOOTIMG_ARGS += --kernel_offset 0x00008000 --ramdisk_offset 0x01000000
BOARD_MKBOOTIMG_ARGS += --tags_offset 0x00000100 --dtb_offset 0x00000000
BOARD_MKBOOTIMG_ARGS += --board SRPSL10A004RU
BOARD_INCLUDE_DTB_IN_BOOTIMG := true
BOARD_PREBUILT_DTBIMAGE_DIR := $(DEVICE_PATH)/prebuilt/dtb
BOARD_INCLUDE_RECOVERY_DTBO := true
BOARD_PREBUILT_DTBOIMAGE := $(DEVICE_PATH)/prebuilt/recovery_dtbo

# Ramdisk: LZMA (our kernel has CONFIG_RD_LZMA/RD_XZ). The M31 bootloader loads the ramdisk into a 16 MiB
# window (0x84000000): the stock ramdisk is 15.2 MiB and boots, a 17.4 MB one was reported to bootloop.
# 44-pack-recovery.sh refuses anything over 15.5 MiB.
BOARD_RAMDISK_USE_LZMA := true
LZMA_RAMDISK_TARGETS := recovery

# ---------------------------------------------------------------------------------------------------------
# Partitions (sizes from the CXB1 PIT, 4096-byte blocks)
# ---------------------------------------------------------------------------------------------------------
BOARD_FLASH_BLOCK_SIZE := 131072
BOARD_BOOTIMAGE_PARTITION_SIZE := 61865984
BOARD_RECOVERYIMAGE_PARTITION_SIZE := 71106560
BOARD_DTBOIMG_PARTITION_SIZE := 8388608
BOARD_CACHEIMAGE_PARTITION_SIZE := 209715200
BOARD_CACHEIMAGE_FILE_SYSTEM_TYPE := ext4
BOARD_USES_METADATA_PARTITION := true

# Dynamic partitions (only used at build time; the recovery reads the real layout from the phone's super).
BOARD_SUPER_PARTITION_SIZE := 6539968512
BOARD_SUPER_PARTITION_GROUPS := m31_dynamic_partitions
BOARD_M31_DYNAMIC_PARTITIONS_SIZE := 6535774208
BOARD_M31_DYNAMIC_PARTITIONS_PARTITION_LIST := system system_ext vendor product odm

# The M31 is not A/B: one set of partitions, no _a/_b slots. Android 16's build/make/core/board_config.mk sets
# AB_OTA_UPDATER := true when a device leaves it empty, and then the recovery (ro.build.ab_update=true) looks for
# slot names in super and cannot open system/vendor/product/odm (phone test 1, 2026-12-10).
AB_OTA_UPDATER := false

# ---------------------------------------------------------------------------------------------------------
# File systems
# ---------------------------------------------------------------------------------------------------------
TARGET_USERIMAGES_USE_EXT4 := true
TARGET_USERIMAGES_USE_F2FS := true
BOARD_USERDATAIMAGE_FILE_SYSTEM_TYPE := f2fs
BOARD_HAS_LARGE_FILESYSTEM := true
TARGET_COPY_OUT_VENDOR := vendor
# No TARGET_COPY_OUT_PRODUCT / _SYSTEM_EXT / _ODM: Android 16 then demands a filesystem type to build those
# images (build/make/core/board_config.mk: check_image_config), and a recovery build makes none of them. The
# recovery still mounts all five logical partitions from twrp.flags. (Run 2 stopped in lunch on exactly this.)

# ---------------------------------------------------------------------------------------------------------
# Recovery
# ---------------------------------------------------------------------------------------------------------
TARGET_RECOVERY_FSTAB := $(DEVICE_PATH)/recovery/root/system/etc/recovery.fstab
TARGET_SYSTEM_PROP += $(DEVICE_PATH)/system.prop
RECOVERY_SDCARD_ON_DATA := true

# Screen: EA8076 AMOLED 1080x2340, Exynos DPU fbdev. Pixel format as used by every 9611 recovery tree.
TW_THEME := portrait_hdpi
# No quotes: the build copies this value as-is into a JSON file (soong.<product>.extra.variables), where quotes
# break it (run 4). TWRP's minuitwrp drops quotes anyway, and ro.minui.pixel_format must not have them.
TARGET_RECOVERY_PIXEL_FORMAT := ABGR_8888
# Panel driver ea8076_m31: UI range 0..255 (256..365 is outdoor HBM, not used here), default 128.
TW_BRIGHTNESS_PATH := "/sys/class/backlight/panel/brightness"
TW_MAX_BRIGHTNESS := 255
TW_DEFAULT_BRIGHTNESS := 128

# Samsung: sec_vibrator (/sys/class/timed_output/vibrator/enable), "Reboot to download", no bootloader mode.
TW_USE_SAMSUNG_HAPTICS := true
TW_HAS_DOWNLOAD_MODE := true
TW_NO_REBOOT_BOOTLOADER := true

# USB: our own configfs setup (adb + MTP over FunctionFS), see recovery/root/init.recovery.usb.rc.
TW_EXCLUDE_DEFAULT_USB_INIT := true

# Battery % straight from sysfs (/sys/class/power_supply/battery/{capacity,status}, registered by our kernel's
# drivers/battery_v2/sec_battery.c) instead of the health service, which the recovery may not run.
TW_USE_LEGACY_BATTERY_SERVICES := true

# Backup folder name = model only ("SM-M315F"), the same folder the TWRP 3.7.1 on the phone uses, so its backups
# show up for restore. (TWRP's cpuinfo suffix is never added: data.cpp opens a relative path, and our kernel
# prints no "Hardware" line anyway.)
TW_USE_MODEL_HARDWARE_ID_FOR_DEVICE_ID := true

TW_USE_TOOLBOX := true
TW_EXCLUDE_APEX := true
TW_NO_LEGACY_PROPS := true
TW_NO_BIND_SYSTEM := true
TW_DEVICE_VERSION := m31port

# Size: stay inside the bootloader's 16 MiB ramdisk window (see above).
TW_EXTRA_LANGUAGES := false
TW_EXCLUDE_NANO := true
TW_EXCLUDE_BASH := true
TW_EXCLUDE_LPDUMP := true
TW_NO_EXFAT_FUSE := true

# ---------------------------------------------------------------------------------------------------------
# Decryption (FBE) - OFF in the first build, switched on with M31_RECOVERY_CRYPTO=true once the size budget
# is proven on the phone. Our ROM's vendor uses FBE v1 ("fileencryption=ice"), no metadata encryption,
# keymaster 4.0 + gatekeeper 1.0 on Samsung TEEGRIS. The vendor services and TEE files must come from the
# exact vendor the ROM ships (crypto/ holds the list and init scripts).
# The recovery's boot header os_version/os_patch_level must equal the ROM boot.img's, or keymaster sees a
# different OS patch level than the one the keys were made with (see README.md, "Decryption rules").
# ---------------------------------------------------------------------------------------------------------
ifeq ($(M31_RECOVERY_CRYPTO),true)
    TW_INCLUDE_CRYPTO := true
    TW_INCLUDE_CRYPTO_FBE := true
    TW_USE_FSCRYPT_POLICY := 1
    -include $(DEVICE_PATH)/crypto/BoardConfigCrypto.mk
endif
