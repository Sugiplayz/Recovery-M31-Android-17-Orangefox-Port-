#!/usr/bin/env bash
# Build our own M31 recovery inside a synced OrangeFox fox_16.0 tree, then repack and check it (44-pack-recovery.sh).
#
#   46-build-recovery.sh <fox_16.0 tree> [crypto]
#
# Runs the same on the PC (WSL) and on the GitHub build machine. Optional environment:
#   JOBS         parallel jobs (default 3: this laptop crashed once under a full-speed build)
#   OUT_IMG      final image (default /work/recovery/out/recovery-m31[-crypto].img)
#   LOG_DIR      where the build log goes (default /work/recovery)
#   MIN_FREE_GB  refuse to start with less free space than this where the tree is (default 15)
set -euo pipefail
FOX=$(realpath "${1:?path to the synced OrangeFox fox_16.0 tree}")
MODE=${2:-}
S=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
TREE=$(cd "$S/../recovery/device_samsung_m31" && pwd)
JOBS=${JOBS:-3}
LOG_DIR=${LOG_DIR:-/work/recovery}
OUT_IMG=${OUT_IMG:-/work/recovery/out/recovery-m31${MODE:+-$MODE}.img}
mkdir -p "$LOG_DIR"
LOG=$LOG_DIR/build-$(date +%Y%m%d-%H%M).log

free_gb() { df -BG --output=avail "$1" | tail -1 | tr -dc 0-9; }
[ -f "$FOX/build/envsetup.sh" ] && [ -f "$FOX/bootable/recovery/orangefox.mk" ] || { echo "$FOX is not an OrangeFox tree"; exit 1; }
[ "$(free_gb "$FOX")" -ge "${MIN_FREE_GB:-15}" ] || { echo "Less than ${MIN_FREE_GB:-15} GB free at $FOX, not starting"; exit 1; }

cd "$FOX"
mkdir -p device/samsung
rm -rf device/samsung/m31
cp -a "$TREE" device/samsung/m31
if [ "$MODE" = crypto ]; then export M31_RECOVERY_CRYPTO=true; else export M31_RECOVERY_CRYPTO=false; fi
# AOSP's envsetup.sh is not written for "set -eu": source it with both off, then check lunch's result ourselves.
# (bp2a = OrangeFox fox_16.0's release name, vendor/twrp/vars/aosp_target_release)
set +eu
source device/samsung/m31/vendorsetup.sh
source build/envsetup.sh
lunch twrp_m31-bp2a-eng
lunch_rc=$?
set -eu
[ "$lunch_rc" -eq 0 ] && [ "${TARGET_PRODUCT:-}" = twrp_m31 ] && [ -n "${ANDROID_PRODUCT_OUT:-}" ] \
  || { echo "FAIL: lunch twrp_m31-bp2a-eng did not work (exit $lunch_rc)"; exit 1; }
echo "lunch: TARGET_PRODUCT=$TARGET_PRODUCT TARGET_RELEASE=${TARGET_RELEASE:-?} variant=$TARGET_BUILD_VARIANT out=$ANDROID_PRODUCT_OUT"
start=$(date +%s)
set +e                                   # m is an envsetup.sh function too; take its exit code from PIPESTATUS
m -j"$JOBS" adbd recoveryimage 2>&1 | tee "$LOG"
build_rc=${PIPESTATUS[0]}
set -e
echo "build ended after $(( ($(date +%s) - start) / 60 )) min with exit code $build_rc; log $LOG; free $(free_gb "$FOX") GB"
[ "$build_rc" -eq 0 ] || { echo "FAIL: the OrangeFox build failed (see the end of $LOG)"; exit "$build_rc"; }
P=$ANDROID_PRODUCT_OUT
ls -la "$P"/recovery.img "$P"/ramdisk-recovery.* "$P"/OrangeFox*.img 2>/dev/null || true
# OrangeFox's last step copies its final image back over recovery.img (OrangeFox_vendor.sh, Fox_After_Recovery_Image).
# Repack with the build's own mkbootimg (the host tool the build just made, else the tree's script).
if [ -x "${ANDROID_HOST_OUT:-}/bin/mkbootimg" ]; then
  export MKBOOTIMG="$ANDROID_HOST_OUT/bin/mkbootimg"
elif [ -f "$FOX/system/tools/mkbootimg/mkbootimg.py" ]; then
  export MKBOOTIMG="python3 $FOX/system/tools/mkbootimg/mkbootimg.py"
fi
echo "mkbootimg for the repack: ${MKBOOTIMG:-mkbootimg (PATH)}"
bash "$S/44-pack-recovery.sh" "$P/recovery.img" "$OUT_IMG"
