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
    # Build progress lines are left out: module paths in them can hold "error:" (run 4: "crates/thiserror:libthiserror").
    msg=$(grep -avE '^\[ *[0-9]+% [0-9]+/[0-9]+\]' "$2" \
            | grep -aE '(^|[^[:alnum:]_])(error|fatal):|FAIL|LIKELY CRASH|build stopped|^\*\*|^#### ' \
            | awk '!seen[$0]++' | cut -c1-400 | tail -15 || true)
    [ -n "$msg" ] || msg=$(tail -20 "$2" | cut -c1-400 || true)
  fi
  msg=${msg:0:4000}
  msg=${msg//'%'/'%25'}; msg=${msg//$'\r'/'%0D'}; msg=${msg//$'\n'/'%0A'}
  echo "::error title=$1::${msg:-$1}"
}
gh_note() {    # gh_note <notice|warning|error> <title> <message>   (GitHub only; the title has no ":" or ",")
  [ "${GITHUB_ACTIONS:-}" = true ] || return 0
  local m=$3; m=${m//'%'/'%25'}; m=${m//$'\r'/'%0D'}; m=${m//$'\n'/'%0A'}
  echo "::$1 title=$2::$m"
}
# The build tool's own out/error.log holds each failed step in full ("FAILED:", "Outputs:", "Error:", "Command:",
# "Output:"). One error note per failed step, at most 5 (GitHub keeps 10 per step): run 4's note had the name of the
# failed step but not what it printed.
annotate_failed_steps() {   # annotate_failed_steps <error.log>
  [ "${GITHUB_ACTIONS:-}" = true ] && [ -s "$1" ] || return 0
  local total i msg
  total=$(grep -ac '^FAILED: ' "$1" || true)
  if [ "${total:-0}" -eq 0 ]; then
    gh_note error "Build errors" "$(grep -av '^$' "$1" | cut -c1-400 | head -40)"
    return 0
  fi
  for i in $(seq 1 $(( total < 5 ? total : 5 ))); do
    msg=$(awk -v want="$i" '/^FAILED: /{ k++ } k == want' "$1" | grep -av '^$' | cut -c1-400 | head -50)
    gh_note error "Build step $i of $total failed" "${msg:0:6000}"
  done
}
# The build's first step (the build tool's product-config pass, with WRITE_SOONG_VARIABLES=true) writes two JSON files
# from our device config: out/soong/soong.<product>.variables, which the build reads at once, and
# soong.<product>.extra.variables, which nothing reads until the step that merges the two (merge_json, for
# product_config.json): 53 minutes into run 4. Make writes values into them as they are, without escaping, and one
# quoted value (TARGET_RECOVERY_PIXEL_FORMAT := "ABGR_8888") broke the second file. Run the same pass and the build's
# own merge_json.py right after lunch instead, which takes seconds. The build writes both files again itself.
product_config_check() {
  local out=${OUT_DIR:-out} tmp v x rc=0
  v=$out/soong/soong.$TARGET_PRODUCT.variables
  x=$out/soong/soong.$TARGET_PRODUCT.extra.variables
  tmp=$(mktemp -d)
  mkdir -p "$tmp/tmp" && date +%s > "$tmp/build_date.txt"
  rm -f "$v" "$x"
  # the environment the build tool gives this pass (build/soong/ui/build/dumpvars.go); config.mk insists on the first 3
  OUT_DIR=$out TMPDIR=$tmp/tmp BUILD_DATETIME_FILE=$tmp/build_date.txt CALLED_FROM_SETUP=true \
    WRITE_SOONG_VARIABLES=true DUMP_MANY_VARS=TARGET_PRODUCT \
    prebuilts/build-tools/linux-x86/bin/ckati -f build/make/core/config.mk dump-many-vars \
    "MAKECMDGOALS=adbd recoveryimage" > "$tmp/kati.out" 2> "$tmp/kati.err" || rc=$?
  if [ "$rc" -ne 0 ] || [ ! -s "$v" ] || [ ! -s "$x" ]; then
    # Not shown to be our config's fault: leave it to the build, which runs the same pass first thing.
    tail -5 "$tmp/kati.err"
    echo "WARNING: the product-config pass did not run here (exit $rc); the build runs it itself"
    gh_note warning "Product config check skipped" "the product-config pass did not run here (exit $rc)"
    rm -rf "$tmp"; return 0
  fi
  if python3 -I build/soong/scripts/merge_json.py "$tmp/product_config.json" "$v" "$x" > "$tmp/merge.log" 2>&1; then
    echo "product config: both JSON files are valid and merge cleanly"
    rm -rf "$tmp"; return 0
  fi
  {
    grep -av 'identical values' "$tmp/merge.log"
    python3 -I - "$v" "$x" <<'PY'
import json, sys
for f in sys.argv[1:]:
    try:
        json.load(open(f))
    except ValueError as e:
        n, lines = getattr(e, "lineno", 0), open(f).read().splitlines()
        if 0 < n <= len(lines):
            print(f"{f.rsplit('/', 1)[-1]} line {n}: {lines[n - 1].strip()}")
PY
    echo "A value in our device config probably has a quote or a backslash in it: make copies values into JSON unescaped."
  } > "$tmp/report.txt" 2>&1
  cat "$tmp/report.txt"
  echo "FAIL: the build would stop at product_config.json (merge_json), as run 4 did after 53 minutes"
  gh_note error "Product config check failed" "$(cut -c1-400 "$tmp/report.txt" | head -30)"
  rm -rf "$tmp"
  return 1
}
# GitHub only: give the build its own systemd scope. GitHub's runner is a systemd service, and systemd's default for
# a service is OOMPolicy=stop: when the kernel kills any one of its processes for lack of memory, systemd stops the
# whole service, the runner included. That ended run 3 (exit 143, every later step skipped, so no logs either). In
# a scope of its own with OOMPolicy=continue, a process killed for lack of memory only fails the build, which then
# reports and uploads its logs like any other failure. The build also becomes the kernel's first choice to kill.
contain_build() {
  local before unit policy="?" scope="m31-build-$$.scope" i mem
  before=$(cut -d: -f3 /proc/$$/cgroup 2>/dev/null)
  unit=${before##*/}
  case "$unit" in *.service|*.scope) policy=$(systemctl show -p OOMPolicy --value "$unit" 2>/dev/null || echo "?") ;; esac
  if sudo -n busctl call org.freedesktop.systemd1 /org/freedesktop/systemd1 org.freedesktop.systemd1.Manager \
       StartTransientUnit 'ssa(sv)a(sa(sv))' "$scope" fail 2 PIDs au 1 $$ OOMPolicy s continue 0 > /dev/null 2>&1; then
    for i in 1 2 3 4 5 6 7 8 9 10; do grep -q "$scope" /proc/$$/cgroup && break; sleep 0.5; done
  fi
  echo 500 2>/dev/null > /proc/$$/oom_score_adj || true
  mem="RAM $(awk '/^MemTotal:/ { printf "%.1f", $2 / 1048576 }' /proc/meminfo) GB, swap $(awk '/^SwapTotal:/ { printf "%.1f", $2 / 1048576 }' /proc/meminfo) GB"
  if [ "$(cat /sys/module/zswap/parameters/enabled 2>/dev/null)" = Y ]; then
    mem="$mem, zswap $(cat /sys/module/zswap/parameters/compressor) up to $(cat /sys/module/zswap/parameters/max_pool_percent)% of RAM"
  fi
  if grep -q "$scope" /proc/$$/cgroup; then
    echo "the build runs in its own systemd scope $scope (moved out of $before, OOMPolicy=$policy); $mem"
    gh_note notice "The build runs in its own systemd scope" "$scope (moved out of $before whose OOMPolicy is $policy). $mem"
  else
    echo "WARNING: could not give the build its own systemd scope; still in $before (OOMPolicy=$policy); $mem"
    gh_note warning "The build could not get its own systemd scope" "still in $before (OOMPolicy=$policy): a process killed for lack of memory would stop the whole runner, as in run 3. $mem"
  fi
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
product_config_check || exit 1
if [ "${LUNCH_ONLY:-0}" = 1 ]; then echo "lunch OK; LUNCH_ONLY=1, so not building"; exit 0; fi
if [ "${GITHUB_ACTIONS:-}" = true ]; then contain_build || true; fi   # never stops the build itself
start=$(date +%s)
# memory, swap and disk every 15 s into resources.tsv (and, on GitHub, notes anyone can read on the run's page)
FOX_VOL="$FOX" bash "$S/52-gh-resource-monitor.sh" "$LOG" "$LOG_DIR/resources.tsv" &
mon=$!
set +e                                   # m is an envsetup.sh function too; take its exit code from PIPESTATUS
# -k 0: after a failed step, go on with every step that doesn't need it, so one run shows all the failures that don't
# depend on each other (run 4 stopped at its first). A build that works is the same either way.
m -j"$JOBS" -k 0 adbd recoveryimage 2>&1 | tee "$LOG"
build_rc=${PIPESTATUS[0]}
kill -TERM "$mon" 2>/dev/null; wait "$mon" 2>/dev/null
set -e
echo "build ended after $(( ($(date +%s) - start) / 60 )) min with exit code $build_rc; log $LOG; free $(free_gb "$FOX") GB"
if [ "$build_rc" -ne 0 ]; then
  echo "FAIL: the OrangeFox build failed (see the end of $LOG)"
  E=${OUT_DIR:-out}/error.log
  if [ -s "$E" ]; then
    echo "--- the steps that failed ($(grep -ac '^FAILED: ' "$E" || true) in $E; each one in full there):"
    grep -a '^FAILED: ' "$E" | cut -c1-300 | head -20 || true
    annotate_failed_steps "$E"
  fi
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
