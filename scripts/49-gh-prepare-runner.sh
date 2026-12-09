#!/usr/bin/env bash
# GitHub build machine only (needs sudo): build tools, free disk space, swap, and one compressed build volume.
#
#   49-gh-prepare-runner.sh <mount point, e.g. /fox>
#
# GitHub's standard Linux machines (2026): private repos get 2 CPUs, 8 GB RAM and ONE 75 GB disk; public repos
# get 4 CPUs, 16 GB RAM and one 150 GB disk (older machines also had a second, temporary disk at /mnt, used here
# when present). The OrangeFox fox_16.0 source and build need more than a private machine has free. So: delete
# preinstalled toolchains we never use, add swap, and build on btrfs with zstd compression (source code and build
# output take about half the space) spread over the free space of every disk. Without btrfs, LVM + ext4, which
# only works on the big machines.
#
# Sizes measured 2026-12-09: the fox_16.0 checkout holds about 62 GB of files (clang 14, rust 12, sdk 5.3,
# abi-dumps 4), plus about 23 GB of git data that 50-sync-fox.sh drops as it goes. zstd stores the checkout in
# about 24 GB; with the build output the volume peaks at about 35 GB.
#
# Memory: Soong's analysis of the whole tree needs about as much as the 16 GB machine has (soong_ui itself warns at
# 16 GB and below). Run 3 ran out about 16 minutes into the build. So: 24 GB of swap on that machine, and zswap,
# which keeps swapped-out pages compressed in RAM and writes only the coldest to the swap file. Soong's analysis
# program is written in Go and touches its whole heap at every garbage collection: from a plain swap file, that
# means waiting on the disk for page after page.
#
# Environment: SWAP_GB (12 on machines with under 12 GB RAM, else 24), ZSWAP_POOL_PCT (35: the most RAM zswap
# may use), ROOT_RESERVE_GB (5: left free on / for the runner, apt, logs and the compiler-cache archive), COMPRESS
# (btrfs compression, zstd:3), MIN_BTRFS_GB (38), MIN_EXT4_GB (100), REPORT_DIR (write runner-disk.txt there).
set -euo pipefail
MNT=${1:?mount point, e.g. /fox}
GiB=$((1024 * 1024 * 1024))
ram_gb=$(awk '/^MemTotal:/ {printf "%d", $2 / 1048576 + 0.5}' /proc/meminfo)
SWAP_GB=${SWAP_GB:-$([ "$ram_gb" -lt 12 ] && echo 12 || echo 24)}
ZSWAP_SYS=${ZSWAP_SYS:-/sys/module/zswap/parameters}
ROOT_RESERVE_GB=${ROOT_RESERVE_GB:-5}
COMPRESS=${COMPRESS:-zstd:3}
MIN_BTRFS_GB=${MIN_BTRFS_GB:-38}
MIN_EXT4_GB=${MIN_EXT4_GB:-100}
REPORT_DIR=${REPORT_DIR:-}

show() { echo "--- $1"; df -h / /mnt 2>/dev/null || df -h /; free -h | head -3; }
show "before: $(nproc) CPUs"

# 1. tools first (they go to /), then cleanup
sudo apt-get update -qq
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
  bc binutils-aarch64-linux-gnu bison btrfs-compsize btrfs-progs build-essential ccache cpio curl file flex git \
  gnupg gperf libssl-dev libxml2-utils lvm2 lz4 python3 python-is-python3 rsync unzip xsltproc xz-utils zip \
  zlib1g-dev > /dev/null
sudo curl -fsSL https://storage.googleapis.com/git-repo-downloads/repo -o /usr/local/bin/repo
# (the launcher starts with #!/bin/sh and finds python itself, so check its content, not its first line)
grep -q 'gerrit.googlesource.com/git-repo' /usr/local/bin/repo || { echo "repo download is not the repo launcher"; exit 1; }
sudo chmod a+rx /usr/local/bin/repo
git config --global user.name "m31-ci"
git config --global user.email "m31-ci@localhost"
git config --global color.ui false

sudo rm -rf /usr/share/dotnet /usr/local/lib/android /opt/ghc /usr/local/.ghcup /opt/hostedtoolcache \
  /usr/local/share/boost /usr/share/swift /usr/local/share/powershell /usr/local/share/chromium \
  /usr/local/lib/node_modules /opt/microsoft /opt/google /opt/az /usr/lib/google-cloud-sdk /usr/share/miniconda \
  /usr/local/aws-cli /usr/local/aws-sam-cli /usr/local/julia* /usr/lib/jvm /usr/lib/firefox \
  /usr/local/share/vcpkg /usr/share/kotlinc /usr/local/graalvm /opt/pipx /usr/lib/mono /usr/share/gradle* \
  /usr/share/apache-maven* /usr/share/sbt /opt/mssql-tools /usr/lib/llvm-1[0-9] /usr/local/n \
  "$HOME/.rustup" "$HOME/.cargo" "$HOME/.dotnet" || true
sudo docker system prune -af > /dev/null 2>&1 || true
sudo apt-get clean
show "after cleanup"
if [ -n "$REPORT_DIR" ]; then
  mkdir -p "$REPORT_DIR"
  { show "after cleanup"; echo "--- biggest folders left on / (GB):"; sudo du -x -BG -d 3 / 2>/dev/null | sort -rn | head -25; } \
    > "$REPORT_DIR/runner-disk.txt" 2>&1 || true
fi

# 2. swap: a plain swap file (never on a loop device); on the second disk if there is one
second_disk=""
if mountpoint -q /mnt && [ "$(findmnt -n -o SOURCE /mnt)" != "$(findmnt -n -o SOURCE /)" ]; then second_disk=/mnt; fi
sudo swapoff -a || true
sudo rm -f /mnt/swapfile /swapfile
SWAPF=${second_disk:-}/m31-swapfile
sudo fallocate -l "${SWAP_GB}G" "$SWAPF"
sudo chmod 600 "$SWAPF"
sudo mkswap -q "$SWAPF"
sudo swapon "$SWAPF"
# zswap in front of it (see the top). Built into Ubuntu's kernels, off by default; skipped if this kernel lacks it.
zswap_on() {
  [ -e "$ZSWAP_SYS/enabled" ] || { echo "zswap: not in this kernel, plain swap only"; return 0; }
  local c
  for c in zstd lz4 lzo-rle lzo; do
    echo "$c" | sudo tee "$ZSWAP_SYS/compressor" > /dev/null 2>&1 && [ "$(cat "$ZSWAP_SYS/compressor")" = "$c" ] && break
  done
  echo zsmalloc | sudo tee "$ZSWAP_SYS/zpool" > /dev/null 2>&1
  echo "${ZSWAP_POOL_PCT:-35}" | sudo tee "$ZSWAP_SYS/max_pool_percent" > /dev/null 2>&1
  echo Y | sudo tee "$ZSWAP_SYS/enabled" > /dev/null 2>&1
  echo "zswap: enabled=$(cat "$ZSWAP_SYS/enabled") compressor=$(cat "$ZSWAP_SYS/compressor") zpool=$(cat "$ZSWAP_SYS/zpool" 2>/dev/null) max_pool_percent=$(cat "$ZSWAP_SYS/max_pool_percent")"
}
zswap_on || echo "zswap: could not be set up, plain swap only"   # (|| also keeps a failure inside from ending the script)
swapon --show

# 3. one build volume over the free space of every disk
files=()
root_free=$(df --output=avail -B1 / | tail -1)
root_size=$(( (root_free - ROOT_RESERVE_GB * GiB) / GiB ))
if [ "$root_size" -ge 10 ]; then sudo fallocate -l "${root_size}G" /m31-vol-root.img; files+=(/m31-vol-root.img); fi
if [ -n "$second_disk" ]; then
  mnt_free=$(df --output=avail -B1 /mnt | tail -1)
  mnt_size=$(( (mnt_free - GiB) / GiB ))
  if [ "$mnt_size" -ge 10 ]; then sudo fallocate -l "${mnt_size}G" /mnt/m31-vol-mnt.img; files+=(/mnt/m31-vol-mnt.img); fi
fi
[ ${#files[@]} -gt 0 ] || { echo "::error::no disk space to build on"; exit 1; }
loops=()
for f in "${files[@]}"; do
  loops+=("$(sudo losetup --find --show --direct-io=on "$f" 2>/dev/null || sudo losetup --find --show "$f")")
done
sudo mkdir -p "$MNT"
if sudo modprobe btrfs 2>/dev/null && grep -qw btrfs /proc/filesystems; then
  fs=btrfs
  # single data/metadata copies (no duplicates on a scratch volume); every device named at mount time
  sudo mkfs.btrfs -q -f -L m31build -d single -m single "${loops[@]}"
  devopts=$(printf ',device=%s' "${loops[@]}")
  sudo mount -o "noatime,compress-force=${COMPRESS}${devopts}" "${loops[0]}" "$MNT"
  min=$MIN_BTRFS_GB
else
  fs=ext4
  echo "::warning::btrfs is not available on this machine: building on ext4 without compression"
  sudo pvcreate -qq -y "${loops[@]}"
  sudo vgcreate -qq m31vg "${loops[@]}"
  sudo lvcreate -qq -y -l 100%FREE -n build m31vg
  sudo mkfs.ext4 -q -m 0 -E lazy_itable_init=1,lazy_journal_init=1,nodiscard /dev/m31vg/build
  sudo mount -o noatime /dev/m31vg/build "$MNT"
  min=$MIN_EXT4_GB
fi
sudo chown "$(id -u):$(id -g)" "$MNT"
show "build volume at $MNT ($fs)"
df -h "$MNT"
vol_gb=$(df --output=size -BG "$MNT" | tail -1 | tr -dc 0-9)
if [ -n "$REPORT_DIR" ]; then
  { echo "--- build volume: $fs, ${vol_gb} GB, $(findmnt -n -o OPTIONS "$MNT")"
    echo "--- swap:"; swapon --show; grep -H . "$ZSWAP_SYS"/* 2>/dev/null || echo "(no zswap)"
  } >> "$REPORT_DIR/runner-disk.txt"
fi
if [ "$vol_gb" -lt "$min" ]; then
  echo "::error::the build volume is ${vol_gb} GB ($fs); the OrangeFox source and build need at least ${min} GB on $fs"
  exit 1
fi
