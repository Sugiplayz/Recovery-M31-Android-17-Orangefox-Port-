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
#   LUNCH_ONLY   1 = stop after a good lunch (51-fox-lunch-check.sh uses this on a partial tree)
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
LUNCH_LOG=$LOG_DIR/lunch.log

free_gb() { df -BG --output=avail "$1" | tail -1 | tr -dc 0-9; }
# On GitHub a failure also becomes an annotation: it shows on the run page, and GitHub's API serves it without
# signing in (the full job log needs a signed-in account).
annotate() {   # annotate <title> [<log: its error lines, else its last lines, go into the message>]
  [ "${GITHUB_ACTIONS:-}" = true ] || return 0
  local msg=""
  if [ -n "${2:-}" ] && [ -f "$2" ]; then
    msg=$(grep -aE 'error:|FAIL|fatal:|build stopped|^\*\*' "$2" | cut -c1-400 | tail -15 || true)
    [ -n "$msg" ] || msg=$(tail -20 "$2" | cut -c1-400 || true)
  fi
  msg=${msg:0:4000}
  msg=${msg//'%'/'%25'}; msg=${msg//$'\r'/'%0D'}; msg=${msg//$'\n'/'%0A'}
  echo "::error title=$1::${msg:-$1}"
}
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
# lunch has to run in this shell (it exports the build variables), so its output goes to a file first
lunch twrp_m31-bp2a-eng > "$LUNCH_LOG" 2>&1
lunch_rc=$?
set -eu
cat "$LUNCH_LOG"
if ! { [ "$lunch_rc" -eq 0 ] && [ "${TARGET_PRODUCT:-}" = twrp_m31 ] && [ -n "${ANDROID_PRODUCT_OUT:-}" ]; }; then
  echo "FAIL: lunch twrp_m31-bp2a-eng did not work (exit $lunch_rc)"
  annotate "lunch twrp_m31-bp2a-eng failed (exit $lunch_rc)" "$LUNCH_LOG"
  exit 1
fi
# TWRP's roomservice.py runs inside lunch. When a product isn't found it looks for TeamWin's own tree for the
# device, downloads it over device/samsung/m31 and tries again. Make sure lunch read our tree, unchanged.
if ! diff -rq "$TREE" device/samsung/m31 > /dev/null 2>&1 || [ -e .repo/local_manifests/roomservice.xml ]; then
  echo "FAIL: device/samsung/m31 is not our tree any more after lunch (TWRP's roomservice.py replaced it?)"
  annotate "device/samsung/m31 is not our tree after lunch"
  exit 1
fi
echo "lunch: TARGET_PRODUCT=$TARGET_PRODUCT TARGET_RELEASE=${TARGET_RELEASE:-?} variant=$TARGET_BUILD_VARIANT out=$ANDROID_PRODUCT_OUT"
if [ "${LUNCH_ONLY:-0}" = 1 ]; then echo "lunch OK; LUNCH_ONLY=1, so not building"; exit 0; fi
start=$(date +%s)
set +e                                   # m is an envsetup.sh function too; take its exit code from PIPESTATUS
m -j"$JOBS" adbd recoveryimage 2>&1 | tee "$LOG"
build_rc=${PIPESTATUS[0]}
set -e
echo "build ended after $(( ($(date +%s) - start) / 60 )) min with exit code $build_rc; log $LOG; free $(free_gb "$FOX") GB"
if [ "$build_rc" -ne 0 ]; then
  echo "FAIL: the OrangeFox build failed (see the end of $LOG)"
  annotate "OrangeFox build failed (exit $build_rc)" "$LOG"
  exit "$build_rc"
fi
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
set +e
bash "$S/44-pack-recovery.sh" "$P/recovery.img" "$OUT_IMG" 2>&1 | tee "$LOG_DIR/pack.log"
pack_rc=${PIPESTATUS[0]}
set -e
if [ "$pack_rc" -ne 0 ]; then
  echo "FAIL: repacking or checking the image failed (exit $pack_rc)"
  annotate "repack/check failed (exit $pack_rc)" "$LOG_DIR/pack.log"
  exit "$pack_rc"
fi
