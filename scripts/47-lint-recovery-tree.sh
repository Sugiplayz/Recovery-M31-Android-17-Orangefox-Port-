#!/usr/bin/env bash
# PC-side checks of our recovery tree and its scripts. Runs the same on the PC (WSL) and on the GitHub build
# machine; paths are relative to this script.
#
#   47-lint-recovery-tree.sh [<synced fox_16.0 tree>]
#
# With a synced tree, OrangeFox's makefiles are evaluated from it (48-fox-makefile-check.sh); without one, from
# the reference clones in /work/fox-ref if they exist.
set -u
S=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
T=$(cd "$S/../recovery/device_samsung_m31" && pwd)
rc=0
for f in "$T/vendorsetup.sh" "$S/44-pack-recovery.sh" "$S/45-recovery-prebuilts.sh" "$S/46-build-recovery.sh" \
         "$S/48-fox-makefile-check.sh" "$S/49-gh-prepare-runner.sh" "$S/50-sync-fox.sh" "$S/51-fox-lunch-check.sh" \
         "$S/52-gh-resource-monitor.sh" "$S/53-cpu-check-tests.sh"; do
  [ -f "$f" ] || continue
  bash -n "$f" && echo "shell syntax ok: $(basename "$f")" || rc=1; done
for f in "$S/bootimg.py" "$S/10-cpu-check.py" "$S/dtimg.py"; do
  [ -f "$f" ] || continue
  python3 -I -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$f" && echo "python syntax ok: $(basename "$f")" || rc=1; done
# vendorsetup.sh must not leak anything when sourced for another device
env -i bash -c "FOX_BUILD_DEVICE=other; source '$T/vendorsetup.sh'; [ -z \"\${OF_MAINTAINER:-}\" ]" && echo "vendorsetup.sh: inert for other devices" || { echo "vendorsetup.sh leaks"; rc=1; }
env -i bash -c "source '$T/vendorsetup.sh'; [ \"\$OF_SCREEN_H\" = 2340 ] && [ \"\$FOX_BUILD_DEVICE\" = m31 ]" && echo "vendorsetup.sh: sets m31 values" || rc=1
# Makefiles parse (with the AOSP variables they read stubbed)
for crypto in false true; do
  out=$(cd "$T" && make -s -f - M31_RECOVERY_CRYPTO=$crypto DEVICE_PATH=. <<'MK' 2>&1
include BoardConfig.mk
include device.mk
all: ; @echo "TW_INCLUDE_CRYPTO=[$(TW_INCLUDE_CRYPTO)] MKBOOTIMG_ARGS=[$(strip $(BOARD_MKBOOTIMG_ARGS))]"
MK
)
  echo "make (crypto=$crypto): $out"
  if [ $crypto = false ]; then case "$out" in TW_INCLUDE_CRYPTO=*) ;; *) rc=1 ;; esac; fi
done
# rc files: only known init keywords at line start
for f in "$T"/recovery/root/*.rc; do
  bad=$(grep -nvE '^\s*(#.*)?$|^(on|import|service) |^\s+(write|mkdir|symlink|mount|setprop|start|stop|rm|wait|exec|chown|chmod|restart|export|class|user|group|seclabel|disabled|oneshot|interface|socket|critical)\b' "$f")
  [ -z "$bad" ] && echo "rc keywords ok: $(basename "$f")" || { echo "unknown lines in $(basename "$f"):"; echo "$bad"; rc=1; }
done
# fstab: 5 fields per entry
awk '!/^#/ && NF && NF!=5 {print "fstab line " NR " has " NF " fields"; bad=1} END{exit bad}' "$T/recovery/root/system/etc/recovery.fstab" && echo "recovery.fstab: 5 fields per entry" || rc=1
# twrp.flags: <mount point> <fs> <device> [<device 2>] flags=... ; TWRP's parsers allow spaces inside "quotes"
# (partitionmanager.cpp stops splitting at flags=, Process_TW_Flags skips quoted text), so blank out quoted
# text before counting fields.
awk '!/^[ \t]*#/ && NF {
  line = $0
  if (gsub(/"/, "&", line) % 2) { print "twrp.flags line " NR ": unbalanced quotes"; bad = 1; next }
  gsub(/"[^"]*"/, "\"\"", line)
  n = split(line, a, " ")
  if (a[1] !~ /^\// || n < 4 || n > 5 || a[n] !~ /^flags=/ || (n == 5 && a[4] !~ /^\//)) { print "twrp.flags line " NR ": " $0; bad = 1 }
} END { exit bad }' "$T/recovery/root/system/etc/twrp.flags" && echo "twrp.flags: every entry is <mount> <fs> <device> [<device 2>] flags=..." || rc=1
# nothing personal in the tree. The patterns live outside the project, so this script can be shared:
# one extended regex per line in $P; the PC name (the WSL hostname) is always checked. Binary files are
# searched only for those private patterns: the kernel Image holds public kernel authors' e-mail addresses.
P=${M31_PRIVATE_PATTERNS:-$HOME/.config/m31port/private-patterns}
pats=$(hostname)
if [ -s "$P" ]; then pats="$pats|$(grep -v '^[[:space:]]*$' "$P" | paste -sd'|')"; else echo "NOTE: $P missing, only the PC name is checked"; fi
hits=$( { grep -rlIiE -e "$pats" -e '@gmail\.com' "$T"; grep -rlaiE -e "$pats" "$T"; } | sort -u)
if [ -n "$hits" ]; then echo "personal data found in:"; echo "$hits"; rc=1; else echo "no personal data in the tree (text and binary files)"; fi
(cd "$T/prebuilt" && sha256sum -c --quiet SHA256SUMS) && echo "prebuilt checksums ok" || { echo "prebuilt checksums FAIL"; rc=1; }
# the ARMv8.0 check's self-test needs the ARM64 binutils; GitHub runs this lint before 49 installs them (44 runs it
# again there, before the check is used)
st=$(bash "$S/53-cpu-check-tests.sh" 2>&1); case $? in
  0) echo "$st" | tail -1 ;;
  3) echo "NOTE: ARMv8.0 check self-test skipped here (${st#SKIP: })" ;;
  *) echo "$st"; rc=1 ;;
esac
bash "$S/48-fox-makefile-check.sh" ${1:+"$1"} || rc=1
exit $rc
