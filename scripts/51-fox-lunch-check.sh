#!/usr/bin/env bash
# Run the real "lunch twrp_m31-bp2a-eng" on the PC, before a push. It works on a partial fox_16.0 tree that holds
# only what lunch reads (about 2.6 GB, against about 85 GB for the full source download). It catches mistakes in
# the device config like run 2's in a few minutes, instead of 40 minutes into a GitHub run. It uses
# 46-build-recovery.sh with the same settings as the GitHub build step, stopping after lunch (LUNCH_ONLY=1), which
# includes 46's product-config check (the JSON files the build writes from our config; run 4 died on one).
#
#   51-fox-lunch-check.sh [<partial tree dir>]          (default /work/fox-mini)
#
# The tree is synced when it is missing or more than a day old, because OrangeFox moves its branches and GitHub
# always gets the newest. SYNC=1 forces a sync. Runs on the PC (WSL) only. The full build can't be checked here:
# it needs the whole source.
set -uo pipefail
S=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
T=${1:-/work/fox-mini}
BRANCH=${FOX_BRANCH:-fox_16.0}
MANIFEST_URL=${MANIFEST_URL:-https://gitlab.com/OrangeFox/Manifest.git}
# What lunch reads: the build system and its Go bootstrap, the release configs, the PGO profile list, TWRP/OrangeFox.
PROJECTS="build/make build/soong build/blueprint build/release external/golang-protobuf external/starlark-go
  prebuilts/go/linux-x86 prebuilts/build-tools toolchain/pgo-profiles vendor/twrp vendor/recovery bootable/recovery"
STAMP=$T/.m31-lunch-synced

if ! command -v repo > /dev/null; then    # Google's repo launcher, as on the GitHub machine
  B=${XDG_CACHE_HOME:-$HOME/.cache}/m31port/bin
  mkdir -p "$B" && curl -fsSL https://storage.googleapis.com/git-repo-downloads/repo -o "$B/repo" && chmod +x "$B/repo" \
    || { echo "FAIL: could not get the repo launcher"; exit 1; }
  export PATH="$B:$PATH"
fi

if [ "${SYNC:-0}" = 1 ] || [ ! -f "$STAMP" ] || [ -n "$(find "$STAMP" -mmin +1440 2>/dev/null)" ]; then
  mkdir -p "$T" && cd "$T" || exit 1
  if [ ! -d .repo ]; then
    repo init -q --depth=1 --no-clone-bundle -u "$MANIFEST_URL" -b "$BRANCH" || { echo "FAIL: repo init"; exit 1; }
  fi
  echo "syncing the partial tree in $T ($(echo $PROJECTS | wc -w) projects)..."
  # shellcheck disable=SC2086
  if ! repo sync -c -j4 --no-clone-bundle --no-tags --force-sync $PROJECTS > "$T/.m31-lunch-sync.log" 2>&1; then
    tail -20 "$T/.m31-lunch-sync.log"; echo "FAIL: repo sync"; exit 1
  fi
  date > "$STAMP"
fi
echo "partial tree: $T, synced $(cat "$STAMP")"

L=$(mktemp -d); trap 'rm -rf "$L"' EXIT
echo "running 46-build-recovery.sh with LUNCH_ONLY=1 and the GitHub build step's settings..."
LUNCH_ONLY=1 LOG_DIR="$L" OUT_IMG="$L/unused.img" MIN_FREE_GB=1 JOBS=$(( $(nproc) + 1 )) \
  USE_CCACHE=1 CCACHE_EXEC=/usr/bin/ccache CCACHE_DIR="$L/ccache" CCACHE_MAXSIZE=3G CCACHE_COMPRESS=true \
  bash "$S/46-build-recovery.sh" "$T" > "$L/46.out" 2>&1
rc=$?
if [ "$rc" = 0 ]; then
  grep -E '^(PLATFORM_VERSION|TARGET_PRODUCT|TARGET_BUILD_VARIANT|TARGET_ARCH|TARGET_ARCH_VARIANT|TARGET_CPU_VARIANT|BUILD_ID)=|^lunch:|^product config:' \
    "$L/46.out" | sed 's/^/  /'
  echo "lunch check: OK"
else
  grep -vE 'logParams|completion file' "$L/46.out" | tail -25
  echo "lunch check: FAILED (exit $rc)"
fi
exit "$rc"
