#
# Copyright (C) 2026 The M31 One UI 9 port
# SPDX-License-Identifier: Apache-2.0
#
# OrangeFox build settings for our own M31 recovery. OrangeFox reads FOX_*/OF_* from the environment, not from
# .mk files. scripts/46-build-recovery.sh sources this file explicitly; sourcing it twice is harmless.

if [ "${FOX_BUILD_DEVICE:-m31}" = "m31" ]; then
    export FOX_BUILD_DEVICE=m31
    export LC_ALL=C

    # Identity (no personal names)
    export OF_MAINTAINER="m31port"
    export FOX_VARIANT="M31-port"
    export FOX_MAINTAINER_PATCH_VERSION=1

    # Not a Xiaomi phone: no MIUI features, no OTA tricks, no splash partition.
    # (fox_16.0 stops with an error on the old names OF_VANILLA_BUILD and FOX_USE_LZMA_COMPRESSION: orangefox.mk.)
    export FOX_VANILLA_BUILD=1
    export OF_DISABLE_MIUI_SPECIFIC_FEATURES=1
    export OF_NO_SPLASH_CHANGE=1
    export OF_NO_TREBLE_COMPATIBILITY_CHECK=1

    # Never change a ROM behind the user's back after flashing: our ROM decides dm-verity and encryption.
    export OF_KEEP_DM_VERITY=1
    export OF_KEEP_FORCED_ENCRYPTION=1
    export OF_DONT_PATCH_ENCRYPTED_DEVICE=1

    # Screen: 1080x2340, centred notch -> clock on the left
    export OF_SCREEN_H=2340
    export OF_STATUS_H=100
    export OF_STATUS_INDENT_LEFT=60
    export OF_STATUS_INDENT_RIGHT=60
    export OF_CLOCK_POS=1
    export OF_ALLOW_DISABLE_NAVBAR=0
    export OF_USE_GREEN_LED=0
    export OF_FLASHLIGHT_ENABLE=0

    # Size: the bootloader only takes a ramdisk of up to ~16 MiB (see BoardConfig.mk)
    export OF_USE_LZMA_COMPRESSION=1
    export FOX_DELETE_AROMAFM=1
    export FOX_DELETE_MAGISK_ADDON=1      # root is KernelSU, not Magisk
    export FOX_REMOVE_AAPT=1
    export FOX_REMOVE_BASH=1
    export FOX_EXCLUDE_NANO_EDITOR=1
    export FOX_REMOVE_ZIP_BINARY=1
    export FOX_USE_XZ_UTILS=0
    export FOX_USE_BASH_SHELL=0
    export FOX_ASH_IS_BASH=0
    export FOX_USE_TAR_BINARY=0
    export FOX_USE_SED_BINARY=0
    export FOX_USE_GREP_BINARY=0
    export OF_ENABLE_LPTOOLS=0

    # Format Data also clears /metadata (stale FBE keys / checkpoint state)
    export OF_WIPE_METADATA_AFTER_DATAFORMAT=1

    # No OrangeFox installer zip: it would hold the image before scripts/44-pack-recovery.sh gives it the exact
    # stock header. We flash only the repacked image (TWRP "Install Image" or the Odin tar 44 makes).
    export FOX_DISABLE_UPDATEZIP=1

    # Decryption build only (M31_RECOVERY_CRYPTO=true): keymaster 4.0 vendor HAL, no metadata encryption
    if [ "${M31_RECOVERY_CRYPTO:-false}" = "true" ]; then
        export OF_DEFAULT_KEYMASTER_VERSION=4.0
        export OF_FBE_METADATA_MOUNT_IGNORE=1
    fi
fi
