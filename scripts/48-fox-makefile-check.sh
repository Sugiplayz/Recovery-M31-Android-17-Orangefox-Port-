#!/usr/bin/env bash
# Evaluate OrangeFox's own makefiles with our vendorsetup.sh environment and BoardConfig.mk (GNU make), so any
# $(error ...) rule in them (obsolete flags, conflicting settings, missing sources) fires here in seconds instead
# of an hour into a build. It does not prove the build works: AOSP build functions are undefined here.
#
#   48-fox-makefile-check.sh [<synced fox_16.0 tree>]
#
# Without a tree it uses the fox_16.0 reference clones in /work/fox-ref (FOX_REF to change), laid out like the
# real tree, with empty stand-ins for the sources OrangeFox insists on (all of them are in the fox_16.0 manifest).
set -euo pipefail
S=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
T=$(cd "$S/../recovery/device_samsung_m31" && pwd)
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
if [ -n "${1:-}" ]; then
  ROOT=$(realpath "$1")
else
  R=${FOX_REF:-/work/fox-ref}
  [ -f "$R/fox-recovery/orangefox.mk" ] || { echo "SKIP: no fox_16.0 tree given and no reference clones in $R"; exit 0; }
  ROOT=$W/root
  mkdir -p "$ROOT/bootable" "$ROOT/vendor"
  ln -s "$R/fox-recovery" "$ROOT/bootable/recovery"
  ln -s "$R/fox-vendor" "$ROOT/vendor/recovery"
  ln -s "$R/fox-vendor-twrp" "$ROOT/vendor/twrp"
  for d in libvterm nano libncurses bash lptools; do mkdir -p "$ROOT/external/$d"; touch "$ROOT/external/$d/Android.bp"; done
fi
for f in bootable/recovery/orangefox.mk vendor/twrp/config/BoardConfigTWRP.mk vendor/twrp/config/BoardConfigKernel.mk \
         vendor/twrp/config/BoardConfigSoong.mk vendor/twrp/build/tasks/kernel.mk; do
  [ -f "$ROOT/$f" ] || { echo "FAIL: $ROOT/$f missing"; exit 1; }
done
cat > "$W/eval.mk" <<'MK'
include $(DEVICE_PATH)/BoardConfig.mk
include vendor/twrp/config/BoardConfigTWRP.mk
include vendor/twrp/config/BoardConfigKernel.mk
include vendor/twrp/config/BoardConfigSoong.mk
LOCAL_PATH := bootable/recovery
include bootable/recovery/orangefox.mk
include vendor/twrp/build/tasks/kernel.mk
all:
	@echo "OrangeFox makefiles: no error rule fired (KERNEL_BIN=$(KERNEL_BIN), TW_EXCLUDE_NANO=$(TW_EXCLUDE_NANO))"
MK
cd "$ROOT"
set +e
env -i PATH=/usr/bin:/bin HOME="$HOME" M31_RECOVERY_CRYPTO=false bash -c "
  source '$T/vendorsetup.sh'
  make --no-print-directory -s -f '$W/eval.mk' DEVICE_PATH='$T' TARGET_DEVICE=m31 TARGET_DEVICE_DIR='$T' \
    PRODUCT_USE_DYNAMIC_PARTITIONS=true KERNEL_ARCH=arm64 all" > "$W/out.txt" 2>&1
rc=$?
set -e
grep -vE 'warning: (overriding|ignoring old) recipe' "$W/out.txt" || true
[ $rc -eq 0 ] || { echo "FAIL: an OrangeFox error rule fired (see above)"; exit 1; }
