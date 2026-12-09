#!/usr/bin/env bash
# Runs beside the OrangeFox build (46-build-recovery.sh starts and stops it) and records memory, swap and disk use
# every 15 seconds, so a build that runs out of memory or disk shows where and when.
#
#   52-gh-resource-monitor.sh <build log to follow> <tsv file to write>      (stop it with SIGTERM: it then sums up)
#
# On GitHub it also writes annotations, the notes on a run's page. GitHub's API serves those to anyone, while the
# run's full log needs a signed-in account, and a machine that dies uploads no logs at all (run 3). A progress note
# after 10 minutes and then every 30, a warning when memory or disk runs low, an error for each process the kernel
# kills for lack of memory, and a summary at the end. GitHub keeps 10 notes of each kind per step: this writes at
# most 8 notices (46 writes one more) and 5 errors.
#
# Environment: MON_INTERVAL (seconds between samples, 15), MON_FIRST_NOTE_S (600), MON_NOTE_EVERY_S (1800),
# MON_MAX_NOTES (7 progress notes), FOX_VOL (where the build writes: 46 passes its tree; default /fox)
set -u
BUILD_LOG=${1:?build log to follow}
TSV=${2:?tsv file to write}
INTERVAL=${MON_INTERVAL:-15}
FIRST_S=${MON_FIRST_NOTE_S:-600}
EVERY_S=${MON_NOTE_EVERY_S:-1800}
MAX_NOTES=${MON_MAX_NOTES:-7}
VOL=${FOX_VOL:-/fox}
GH=0; [ "${GITHUB_ACTIONS:-}" = true ] && GH=1
PARENT=$PPID
T0=$(date +%s)

note() {   # note <notice|warning|error> <title> <message>
  local t=$2 m=${3:0:3000}
  if [ "$GH" = 1 ]; then
    t=${t//'%'/'%25'}; t=${t//:/'%3A'}; t=${t//,/'%2C'}
    m=${m//'%'/'%25'}; m=${m//$'\r'/'%0D'}; m=${m//$'\n'/'%0A'}
    echo "::$1 title=$t::$m"
  else
    echo "monitor: $2: $3"
  fi
}
gb() { awk -v m="${1:-0}" 'BEGIN { printf "%.1f", m / 1024 }'; }   # MB -> "x.y" GB
free_mb() { df --output=avail -BM "$1" 2>/dev/null | tail -1 | tr -dc 0-9; }

# Out-of-memory kills: the kernel counts them per cgroup (the build's own systemd scope, see 46), readable without
# sudo; the details (which process, how big) come from the kernel log.
EV=/sys/fs/cgroup$(cut -d: -f3 /proc/self/cgroup 2>/dev/null)/memory.events
oom_count() {
  if [ -r "$EV" ]; then awk '$1 == "oom_kill" { print $2 }' "$EV"
  else sudo -n dmesg 2>/dev/null | grep -ac 'Killed process'; fi
}
oom_seen=$(oom_count); oom_seen=${oom_seen:-0}
ooms=0

[ -s "$TSV" ] || printf 'utc\tmin\tmem_avail_mb\tswap_used_mb\tzswap_pool_mb\tzswap_holds_mb\tpsi_some60\tpsi_full60\troot_free_mb\tvol_free_mb\tload1\ttop_rss_mb\ttop_process\tphase\n' > "$TSV"

min_ma=999999 min_ma_at=0 max_sw=0 max_sw_at=0 max_top=0 max_top_at=0 max_top_comm=- max_psi=0
min_root=999999 min_vol=999999 warned_mem=0 warned_root=0 warned_vol=0 notes=0 next_note=$FIRST_S finished=0

sample() {
  local now el MemTotal=0 MemAvailable=0 SwapTotal=0 SwapFree=0 Zswap=0 Zswapped=0 sw some=- full=- root vol
  local load top_kb=0 top_comm=- top phase n new
  now=$(date +%s); el=$(( (now - T0) / 60 ))
  eval "$(awk '/^(MemTotal|MemAvailable|SwapTotal|SwapFree|Zswap|Zswapped):/ { sub(":", "", $1); printf "%s=%d\n", $1, $2 / 1024 }' /proc/meminfo)"
  sw=$(( SwapTotal - SwapFree ))
  if [ -r /proc/pressure/memory ]; then
    some=$(awk '/^some/ { sub("avg60=", "", $3); print $3 }' /proc/pressure/memory)
    full=$(awk '/^full/ { sub("avg60=", "", $3); print $3 }' /proc/pressure/memory)
  fi
  root=$(free_mb /); root=${root:-0}
  vol=-; [ -d "$VOL" ] && vol=$(free_mb "$VOL")
  load=$(cut -d' ' -f1 /proc/loadavg)
  read -r top_kb top_comm < <(ps -eo rss=,comm= --sort=-rss 2>/dev/null | head -1)
  top=$(( ${top_kb:-0} / 1024 ))
  phase=$(tail -c 300000 "$BUILD_LOG" 2>/dev/null | tr '\r' '\n' | grep -aE '^\[ *[0-9]+% [0-9]+/[0-9]+' | tail -1 | cut -c1-120)
  [ -n "$phase" ] || phase=$(tail -c 3000 "$BUILD_LOG" 2>/dev/null | tr '\r' '\n' | grep -av '^[[:space:]]*$' | tail -1 | cut -c1-120)
  phase=${phase//$'\t'/ }
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(date -u +%H:%M:%S)" "$el" "$MemAvailable" "$sw" \
    "$Zswap" "$Zswapped" "$some" "$full" "$root" "$vol" "$load" "$top" "${top_comm:--}" "${phase:--}" >> "$TSV"

  [ "$MemAvailable" -lt "$min_ma" ] && { min_ma=$MemAvailable; min_ma_at=$el; }
  [ "$sw" -gt "$max_sw" ] && { max_sw=$sw; max_sw_at=$el; }
  [ "$top" -gt "$max_top" ] && { max_top=$top; max_top_at=$el; max_top_comm=${top_comm:--}; }
  [ "$full" != - ] && awk -v a="$full" -v b="$max_psi" 'BEGIN { exit !(a > b) }' && max_psi=$full
  [ "$root" -lt "$min_root" ] && min_root=$root
  [ "$vol" != - ] && [ -n "$vol" ] && [ "$vol" -lt "$min_vol" ] && min_vol=$vol

  local state="RAM free $(gb "$MemAvailable") of $(gb "$MemTotal") GB, swap $(gb "$sw") of $(gb "$SwapTotal") GB (peak $(gb "$max_sw"))"
  [ "$Zswapped" -gt 0 ] && state="$state, zswap holds $(gb "$Zswapped") GB in $(gb "$Zswap") GB"
  state="$state, memory pressure ${full}%; biggest process ${top_comm:--} $(gb "$top") GB; free disk / $(gb "$root") GB"
  [ "$vol" != - ] && [ -n "$vol" ] && state="$state, $VOL $(gb "$vol") GB"

  n=$(oom_count); n=${n:-0}
  if [ "$n" -lt "$oom_seen" ]; then oom_seen=$n; fi        # kernel log wrapped around
  if [ "$n" -gt "$oom_seen" ]; then
    new=$(sudo -n dmesg 2>/dev/null | grep -a 'Killed process' | tail -n $(( n - oom_seen )) | sed -E 's/^\[[^]]*\] //' | cut -c1-300)
    ooms=$(( ooms + n - oom_seen )); oom_seen=$n
    [ "$ooms" -le 5 ] && note error "Out of memory: the kernel killed a build process" \
      "at $el min: ${new:-(no kernel log access)}"$'\n'"$state"$'\n'"phase: ${phase:--}"
  fi
  if [ "$warned_mem" = 0 ] && [ "$MemAvailable" -lt $(( MemTotal / 20 )) ] && { [ "$SwapTotal" = 0 ] || [ "$sw" -gt $(( SwapTotal * 3 / 4 )) ]; }; then
    warned_mem=1; note warning "Memory nearly exhausted" "at $el min: $state"$'\n'"phase: ${phase:--}"
  fi
  if [ "$warned_root" = 0 ] && [ "$root" -lt 2048 ]; then
    warned_root=1; note warning "System disk nearly full" "at $el min: $state"
  fi
  if [ "$warned_vol" = 0 ] && [ "$vol" != - ] && [ -n "$vol" ] && [ "$vol" -lt 8192 ]; then
    warned_vol=1; note warning "Build volume nearly full" "at $el min: $state"
  fi
  if [ "$finished" = 0 ] && [ $(( now - T0 )) -ge "$next_note" ] && [ "$notes" -lt "$MAX_NOTES" ]; then
    notes=$(( notes + 1 )); next_note=$(( next_note + EVERY_S ))
    note notice "Build at $el min" "${phase:--}"$'\n'"$state"
  fi
}

finish() {
  [ "$finished" = 1 ] && return; finished=1
  kill "$sleeper" 2>/dev/null
  sample
  local disk="/ $(gb "$min_root") GB"
  [ "$min_vol" != 999999 ] && disk="$disk, $VOL $(gb "$min_vol") GB"
  note notice "Memory and disk during the build ($(( ($(date +%s) - T0) / 60 )) min)" \
    "lowest free RAM $(gb "$min_ma") GB at $min_ma_at min; most swap used $(gb "$max_sw") GB at $max_sw_at min; biggest process $max_top_comm $(gb "$max_top") GB at $max_top_at min; memory pressure up to ${max_psi}%; processes killed for lack of memory: $ooms; least free disk $disk"
}

sleeper=""
trap 'finish; exit 0' TERM INT
while :; do
  sample
  kill -0 "$PARENT" 2>/dev/null || { finish; exit 0; }      # 46 is gone without stopping us
  sleep "$INTERVAL" & sleeper=$!
  wait "$sleeper"
done
