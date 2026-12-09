#!/usr/bin/env bash
# Repack our recovery with the exact stock CXB1 header values and check it against the M31's limits.
#
#   44-pack-recovery.sh <built recovery.img | ramdisk file> [out.img]
#
# Runs the same on the PC (WSL) and on the GitHub build machine: paths are relative to this script.
# Optional environment:
#   MKBOOTIMG   AOSP mkbootimg command (default "mkbootimg"; 46-build-recovery.sh passes the OrangeFox tree's own)
#   PACK_WORK   scratch folder (default /work/recovery/pack)
#   SELFTEST=1  accept a stock Samsung ramdisk (none of our files), to test this script
#
# Checks (any failure = no image):
#   - prebuilt kernel / DT tables / stock header file match prebuilt/SHA256SUMS
#   - ramdisk decompresses and holds init, the recovery binary and our M31 files
#   - every ELF in it passes the ARMv8.0 instruction check (Cortex-A73/A53 have no newer instructions; newer
#     ones only count as safe behind a check of the CPU, in the forms 10-cpu-check.py describes)
#   - compressed ramdisk <= 15.5 MiB (the bootloader loads it into a 16 MiB window at 0x84000000)
#   - whole image <= the recovery partition (71,106,560 B)
#   - header identical to the stock recovery.img (prebuilt/stock-recovery-header.txt), cmdline as intended,
#     kernel / ramdisk / DT tables in the image are exactly our inputs
# Output: out.img, out.img.sha256, and <out>-odin.tar (recovery.img inside, for Odin's AP slot).
set -euo pipefail
fail() { echo "FAIL: $*"; exit 1; }
IN=$(realpath "${1:?built recovery.img or ramdisk file}")
OUT=$(realpath -m "${2:-/work/recovery/out/recovery-m31.img}")
S=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
TREE=$(cd "$S/../recovery/device_samsung_m31/prebuilt" && pwd)
W=${PACK_WORK:-/work/recovery/pack}
case "$W" in /|/work|/tmp|"$HOME"|"") fail "PACK_WORK must be a scratch folder of its own, not '$W'" ;; esac
MKBOOTIMG=${MKBOOTIMG:-mkbootimg}
# Ubuntu's mkbootimg package lacks its gki module; 27-pack-boot.sh made a stub for it on the PC.
if [ "$MKBOOTIMG" = mkbootimg ] && [ -d /work/kernel/tools ]; then export PYTHONPATH=/work/kernel/tools; fi
BOOTIMG="python3 -I $S/bootimg.py"
rm -rf "$W"; mkdir -p "$W/root" "$(dirname "$OUT")"

# Header values. os_version / os_patch_level MUST be the same as in the ROM's boot.img: Samsung's keymaster
# binds keys to them. They also have to match prebuilt/stock-recovery-header.txt (checked below).
OS_VERSION=12.0.0
OS_PATCH=2024-02
BOARD=SRPSL10A004RU
# Stock: 'androidboot.selinux=permissive androidboot.selinux=permissive loop.max_part=7'. We drop the duplicate
# and add androidboot.hardware so init loads init.recovery.exynos9611.rc even if the bootloader doesn't pass it.
CMDLINE='androidboot.hardware=exynos9611 androidboot.selinux=permissive loop.max_part=7'
LIMIT_IMG=71106560
LIMIT_RD=$((15 * 1024 * 1024 + 512 * 1024))

# 0. inputs are the ones we checked in
(cd "$TREE" && sha256sum -c --quiet SHA256SUMS) || fail "prebuilt files do not match prebuilt/SHA256SUMS"
echo "prebuilt: kernel, DT tables and stock header file match SHA256SUMS"

# 1. ramdisk in
if [ "$(head -c 8 "$IN")" = "ANDROID!" ]; then
  $BOOTIMG extract "$IN" "$W/built" > /dev/null
  $BOOTIMG info "$IN" > "$W/built.info"
  cp "$W/built/ramdisk" "$W/ramdisk.in"
else
  cp "$IN" "$W/ramdisk.in"
fi
case "$(file -b "$W/ramdisk.in")" in
  LZMA*)  xz --format=lzma -dc "$W/ramdisk.in" > "$W/ramdisk.cpio" ;;
  XZ*)    xz -dc "$W/ramdisk.in" > "$W/ramdisk.cpio" ;;
  gzip*)  gzip -dc "$W/ramdisk.in" > "$W/ramdisk.cpio" ;;
  LZ4*|data) lz4 -dc "$W/ramdisk.in" > "$W/ramdisk.cpio" ;;
  *cpio*) cp "$W/ramdisk.in" "$W/ramdisk.cpio" ;;
  *) fail "unknown ramdisk format: $(file -b "$W/ramdisk.in")" ;;
esac
echo "ramdisk: $(stat -c %s "$W/ramdisk.in") B in, $(stat -c %s "$W/ramdisk.cpio") B uncompressed"

# 2. contents
(cd "$W/root" && cpio -idm --quiet --no-absolute-filenames < "$W/ramdisk.cpio")
NEED="init prop.default"
[ "${SELFTEST:-0}" = 1 ] || NEED="$NEED system/bin/recovery init.recovery.exynos9611.rc init.recovery.samsung.rc \
  init.recovery.usb.rc system/etc/recovery.fstab system/etc/twrp.flags"
# (-L too: /init is usually a link to /system/bin/init, which does not resolve on the PC)
for f in $NEED; do [ -e "$W/root/$f" ] || [ -L "$W/root/$f" ] || fail "missing /$f in the ramdisk"; done
echo "contents: $NEED present"
find "$W/root" -type f -exec sh -c 'head -c4 "$1" | grep -q "ELF" && echo "$1"' _ {} \; > "$W/elves.txt"
N_ELF=$(wc -l < "$W/elves.txt")
[ "$N_ELF" -gt 0 ] || fail "no ELF files found in the ramdisk"
# the checker first proves itself on hand-made code (53: forms it must accept, near misses it must refuse)
bash "$S/53-cpu-check-tests.sh" > "$W/cpu-selftest.log" 2>&1 || { cat "$W/cpu-selftest.log"; fail "the ARMv8.0 check failed its own self-test (53)"; }
python3 -I "$S/10-cpu-check.py" "$W/cpu.tsv" "@$W/elves.txt" > "$W/cpu.log" 2>&1 || { cat "$W/cpu.log"; fail "ARMv8.0 check failed (see above)"; }
[ $(( $(wc -l < "$W/cpu.tsv") - 1 )) -eq "$N_ELF" ] || fail "ARMv8.0 check scanned $(( $(wc -l < "$W/cpu.tsv") - 1 )) of $N_ELF ELF files (32-bit or non-ARM files?)"
if grep -q $'\terror:' "$W/cpu.tsv"; then
  grep $'\terror:' "$W/cpu.tsv" | sed "s|$W/root/|/|"
  fail "ARMv8.0 check could not read: $(grep $'\terror:' "$W/cpu.tsv" | cut -f1 | sed "s|$W/root/|/|" | head -8 | tr '\n' ' ')"
fi
if grep -q 'LIKELY CRASH' "$W/cpu.tsv"; then
  # one line per file: its place in the ramdisk, how it is linked, and its newer instructions (run 5 only said "FAIL")
  awk -F'\t' -v root="$W/root/" 'NR == 1 { for (i = 3; i <= NF - 2; i++) h[i] = $i; next }
    $NF ~ /LIKELY CRASH/ { f = $1; sub(root, "/", f); s = ""
      for (i = 3; i <= NF - 2; i++) if ($i > 0) s = s " " h[i] "=" $i
      printf "LIKELY CRASH: %s (%s):%s\n", f, $2, s }' "$W/cpu.tsv" | tee "$W/cpu-crash.txt"
  fail "ARMv8.0 check: $(wc -l < "$W/cpu-crash.txt") file(s) use newer instructions without checking the CPU: $(cut -d' ' -f3 "$W/cpu-crash.txt" | head -8 | tr '\n' ' ')"
fi
echo "ARMv8.0 check: $N_ELF ELF files, none with newer instructions outside a CPU check ($(grep -c 'maybe(' "$W/cpu.tsv" || true) choose code by CPU at start-up; $(awk -F'\t' 'NR > 1 && $(NF - 1) > 0' "$W/cpu.tsv" | wc -l) contain the compiler's CPU-checked helpers)"

# 3. smallest compression the kernel can read (CONFIG_RD_LZMA / CONFIG_RD_XZ; xz with CRC32, no BCJ)
xz --format=lzma -9e -c "$W/ramdisk.cpio" > "$W/rd.lzma"
xz --check=crc32 --lzma2=preset=9e -c "$W/ramdisk.cpio" > "$W/rd.xz"
BEST=$(ls -S "$W/rd.lzma" "$W/rd.xz" "$W/ramdisk.in" | tail -1)
case "$(file -b "$BEST")" in LZMA*|XZ*|gzip*) ;; *) BEST=$W/rd.lzma ;; esac
xz -t "$BEST" 2>/dev/null || xz --format=lzma -t "$BEST" 2>/dev/null || gzip -t "$BEST" || fail "recompressed ramdisk does not verify"
RD=$(stat -c %s "$BEST")
# every file with its size, biggest first: what to cut if the ramdisk is too big
(cd "$W/root" && find . -type f -printf '%s\t%p\n' | sort -rn) > "$W/ramdisk-files.tsv"
echo "ramdisk used: $(basename "$BEST") $RD B (limit $LIMIT_RD B, $(( (LIMIT_RD - RD) / 1024 )) KiB spare)"
if [ "$RD" -gt "$LIMIT_RD" ]; then
  echo "biggest files (uncompressed), full list in $W/ramdisk-files.tsv:"; head -15 "$W/ramdisk-files.tsv"
  fail "ramdisk too big for the bootloader's 16 MiB window"
fi

# 4. image
if [ -f /work/kernel/src/out/arch/arm64/boot/Image ] && ! cmp -s "$TREE/Image" /work/kernel/src/out/arch/arm64/boot/Image; then
  echo "NOTE: prebuilt/Image differs from the current kernel build (run 45-recovery-prebuilts.sh)"
fi
$MKBOOTIMG --header_version 2 --os_version $OS_VERSION --os_patch_level $OS_PATCH \
  --kernel "$TREE/Image" --ramdisk "$BEST" --dtb "$TREE/dtb/dtb.dtb" --recovery_dtbo "$TREE/recovery_dtbo" \
  --pagesize 0x00000800 --base 0x00000000 --kernel_offset 0x10008000 --ramdisk_offset 0x11000000 \
  --second_offset 0x00000000 --tags_offset 0x10000100 --dtb_offset 0x10000000 \
  --board $BOARD --cmdline "$CMDLINE" -o "$OUT"
printf 'SEANDROIDENFORCE' >> "$OUT"
SIZE=$(stat -c %s "$OUT")
echo "image: $SIZE B (partition $LIMIT_IMG B, $(( (LIMIT_IMG - SIZE) / 1024 )) KiB spare)"
[ "$SIZE" -le "$LIMIT_IMG" ] || fail "image bigger than the recovery partition"

# 5. header and parts, read back from the finished image
$BOOTIMG info "$OUT" --layout > "$W/new.layout"
grep -v '^#' "$TREE/stock-recovery-header.txt" > "$W/stock.layout"
diff "$W/stock.layout" "$W/new.layout" || fail "header differs from the stock recovery.img (diff above: stock < > ours)"
$BOOTIMG info "$OUT" > "$W/new.info"
[ "$(sed -n 's/^cmdline=//p' "$W/new.info")" = "$CMDLINE" ] || fail "cmdline in the image is not the intended one"
[ "$(sed -n 's/^trailer=//p' "$W/new.info")" = SEANDROIDENFORCE ] || fail "SEANDROIDENFORCE marker missing"
echo "header: identical to stock (addresses, page size, versions, board); cmdline as intended; SEANDROIDENFORCE"
$BOOTIMG extract "$OUT" "$W/check" > /dev/null
cmp -s "$W/check/kernel" "$TREE/Image" && cmp -s "$W/check/ramdisk" "$BEST" \
  && cmp -s "$W/check/dtb" "$TREE/dtb/dtb.dtb" && cmp -s "$W/check/recovery_dtbo" "$TREE/recovery_dtbo" \
  && echo "kernel, ramdisk, dtb, recovery_dtbo in the image: exactly our inputs" || fail "image parts differ from inputs"

# 6. outputs
(cd "$(dirname "$OUT")" && sha256sum "$(basename "$OUT")" > "$(basename "$OUT").sha256")
mkdir -p "$W/odin" && cp "$OUT" "$W/odin/recovery.img"
tar -C "$W/odin" -H ustar -cf "${OUT%.img}-odin.tar" recovery.img
echo "outputs:"; ls -l "$OUT" "$OUT.sha256" "${OUT%.img}-odin.tar" | awk '{print "  " $5 " B  " $9}'
cat "$OUT.sha256"
