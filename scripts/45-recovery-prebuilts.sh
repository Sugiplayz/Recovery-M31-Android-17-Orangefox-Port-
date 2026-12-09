#!/usr/bin/env bash
# Fill our recovery tree's prebuilt/ folder: our own kernel Image + the stock CXB1 DT tables (official firmware),
# and the stock recovery.img header values as text (44-pack-recovery.sh compares against them, so the stock
# image itself is not needed on the build machine). Writes SHA256SUMS and PROVENANCE.txt next to them.
# Re-run after every kernel rebuild. Runs on the PC (WSL) only: it reads the unpacked firmware in /work.
set -euo pipefail
SD=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
T=$(cd "$SD/../recovery/device_samsung_m31" && pwd)/prebuilt
KSRC=/work/kernel/src
K=$KSRC/out/arch/arm64/boot/Image
S=/work/recovery-facts/stock          # stock CXB1 recovery.img, unpacked by 28-recovery-facts.sh
STOCK=/work/m31/ap/recovery.img
DTIMG="python3 -I $SD/dtimg.py"
BOOTIMG="python3 -I $SD/bootimg.py"
mkdir -p $T/dtb
cp $K $T/Image
cp $S/dtb $T/dtb/dtb.dtb
cp $S/recovery_dtbo $T/recovery_dtbo
cmp /work/kernel/boot/stock/dtb $S/dtb && echo "stock boot.img and recovery.img carry the same DT table"
$DTIMG show $T/dtb/dtb.dtb $T/recovery_dtbo
{
  echo "# Stock M31 recovery.img header (M315FXXS4CXB1, official Samsung firmware), by scripts/45-recovery-prebuilts.sh."
  echo "# sha256 of that recovery.img: $(sha256sum $STOCK | cut -d' ' -f1)"
  echo "# Stock cmdline (ours differs on purpose, see 44-pack-recovery.sh): $($BOOTIMG info $STOCK | sed -n 's/^cmdline=//p')"
  $BOOTIMG info $STOCK --layout
} > $T/stock-recovery-header.txt
cd $T
sha256sum Image dtb/dtb.dtb recovery_dtbo stock-recovery-header.txt > SHA256SUMS
# The Image's source (GPL): At30c's public branch plus our own commits, which go next to it as patch files.
UP=refs/remotes/at30c/m21s-oneui9-android17
URL=$(git -C $KSRC remote get-url at30c)
BASE=$(git -C $KSRC rev-parse --short=12 "$(git -C $KSRC merge-base $UP HEAD)")
rm -rf kernel-patches
git -C $KSRC format-patch -q --no-signature -o "$T/kernel-patches" "$UP..HEAD"
{
  echo "Image:          our kernel: $(strings Image | grep -m1 'Linux version')"
  echo "                source: $URL"
  echo "                branch ${UP##*/} at $BASE, plus our commits (kernel-patches/):"
  git -C $KSRC log --reverse --format='                  %h %s' $UP..HEAD
  echo "                to rebuild it: git clone -b ${UP##*/} $URL k; cd k; git checkout $BASE"
  echo "                  git am <this folder>/kernel-patches/*.patch; git submodule update --init"
  echo "                  python3 build_kernel.py --target m31 --oneui"
  echo "                  (clang, lld and llvm 18 from Ubuntu 24.04's archive, linked into toolchain/bin)"
  echo "dtb/dtb.dtb:    stock DT table from M315FXXS4CXB1 recovery.img (official Samsung firmware)"
  echo "recovery_dtbo:  stock recovery_dtbo from M315FXXS4CXB1 recovery.img (official Samsung firmware)"
  echo "stock-recovery-header.txt: header values of that stock recovery.img (text, made by scripts/bootimg.py)"
} > PROVENANCE.txt
cat SHA256SUMS PROVENANCE.txt stock-recovery-header.txt
