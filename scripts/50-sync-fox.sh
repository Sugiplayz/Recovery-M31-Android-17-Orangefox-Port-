#!/usr/bin/env bash
# Download the OrangeFox source (shallow) and keep only the checked-out files.
#
#   50-sync-fox.sh <dir> <branch> [<report dir>]
#
# repo normally keeps every project's git data (.repo/project-objects) next to its checkout, so the disk must hold
# both at once: more than a GitHub machine for private repos has. Here repo syncs a few projects at a time and each
# project's git data is deleted right after its checkout. The build never needs git: OrangeFox reads it only for
# version labels and copes when it is missing (orangefox.mk, Android.mk, OrangeFox_vendor.sh).
# The exact revision of every project is written to <report dir>/source-revisions.txt first.
#
# Environment: MANIFEST_URL (OrangeFox's), BATCH (projects per repo call, 8), JOBS (4), KEEP_GIT=1 keeps git data,
# RETRY_SLEEP (seconds between attempts, 60).
set -uo pipefail
DIR=${1:?usage: 50-sync-fox.sh <dir> <branch> [<report dir>]}
BRANCH=${2:?branch, e.g. fox_16.0}
REPORT=${3:-$DIR}
MANIFEST_URL=${MANIFEST_URL:-https://gitlab.com/OrangeFox/Manifest.git}
BATCH=${BATCH:-8}
JOBS=${JOBS:-4}
KEEP_GIT=${KEEP_GIT:-0}
RETRY_SLEEP=${RETRY_SLEEP:-60}

log() { echo "[$(date +%H:%M:%S)] $*"; }
die() { echo "::error::$*"; df -h "$DIR" 2>/dev/null; exit 1; }
nospace() { grep -qiE 'no space left on device|ENOSPC|disk quota exceeded' "$1"; }

mkdir -p "$DIR" "$REPORT" || die "cannot create $DIR / $REPORT"
REPORT=$(cd "$REPORT" && pwd)
cd "$DIR" || die "cannot enter $DIR"
TMPLOG=$(mktemp)
trap 'rm -f "$TMPLOG"' EXIT

ok=0
for attempt in 1 2 3; do
  if repo init -q --depth=1 --no-clone-bundle -u "$MANIFEST_URL" -b "$BRANCH" > "$TMPLOG" 2>&1; then ok=1; break; fi
  cat "$TMPLOG"; nospace "$TMPLOG" && die "out of disk space during repo init"
  [ "$attempt" -lt 3 ] && { log "repo init failed (attempt $attempt); retrying in $RETRY_SLEEP s"; sleep "$RETRY_SLEEP"; }
done
[ "$ok" = 1 ] || die "repo init failed 3 times"

# "path : name" for every project repo would sync (--all: also the ones not checked out yet)
mapfile -t LIST < <(repo list --all 2>/dev/null)
[ "${#LIST[@]}" -gt 0 ] || die "repo list returned no projects"
PATHS=() NAMES=()
for line in "${LIST[@]}"; do
  PATHS+=("${line%% : *}")
  NAMES+=("${line#* : }")
done
total=${#PATHS[@]}
log "$total projects, $BATCH per batch, git data $([ "$KEEP_GIT" = 1 ] && echo kept || echo dropped after checkout)"

REV="$REPORT/source-revisions.txt"
: > "$REV"
start=$(date +%s)
for ((i = 0; i < total; i += BATCH)); do
  batch=("${PATHS[@]:i:BATCH}")
  ok=0
  for attempt in 1 2 3 4; do
    if repo sync -c -j"$JOBS" --no-clone-bundle --no-tags --force-sync --retry-fetches=3 "${batch[@]}" > "$TMPLOG" 2>&1; then
      ok=1; break
    fi
    tail -25 "$TMPLOG"
    nospace "$TMPLOG" && die "out of disk space while downloading projects $((i + 1))-$((i + ${#batch[@]})) of $total"
    log "batch $((i / BATCH + 1)) failed (attempt $attempt)"
    [ "$attempt" -lt 4 ] && { log "retrying in $RETRY_SLEEP s"; sleep "$RETRY_SLEEP"; }
  done
  [ "$ok" = 1 ] || die "download failed 4 times for: ${batch[*]}"

  for ((j = i; j < i + ${#batch[@]}; j++)); do
    p=${PATHS[j]} n=${NAMES[j]}
    [ -d "$p" ] || die "project $p is missing after its sync"
    printf '%s %s %s\n' "$(git -C "$p" rev-parse HEAD 2>/dev/null || echo unknown)" "$p" "$n" >> "$REV"
    if [ "$KEEP_GIT" != 1 ]; then
      rm -rf "$p/.git" ".repo/projects/$p.git" ".repo/project-objects/$n.git"
    fi
  done
  log "$((i + ${#batch[@]}))/$total synced; volume used/free: $(df -h --output=used,avail . | tail -1 | xargs)"
done
log "all $total projects in $(( ($(date +%s) - start) / 60 )) min"

# sizes: what the files hold (apparent) per top-level folder, and what the volume really uses (after compression)
du -s --apparent-size -BM -- * .repo 2>/dev/null | sort -rn > "$TMPLOG"
{
  echo "source checkout: $(awk '{s += $1} END {printf "%.1f", s / 1024}' "$TMPLOG") GB apparent;" \
       "volume used: $(df -BG --output=used . | tail -1 | xargs), free: $(df -BG --output=avail . | tail -1 | xargs)"
  if command -v compsize > /dev/null; then sudo -n compsize -x . 2>/dev/null | head -8; fi
  echo "biggest top-level folders (apparent MB):"
  head -15 "$TMPLOG"
} > "$REPORT/source-size.txt" 2>&1
cat "$REPORT/source-size.txt"
