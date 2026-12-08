#!/usr/bin/env bash
# GitHub build machine only (needs sudo): make room for the OrangeFox source and build, add swap, install tools.
#
#   49-gh-prepare-runner.sh <mount point, e.g. /fox>
#
# A GitHub-hosted Ubuntu runner has its system disk (/) plus usually a second, temporary disk (/mnt). The
# OrangeFox fox_16.0 source and build need about 70-90 GB, more than either has free. So: delete preinstalled
# toolchains we never use, put a swap file on /mnt, then join the free space of both disks into one ext4 volume
# (LVM over two preallocated files) mounted at <mount point>.
set -euo pipefail
MNT=${1:?mount point, e.g. /fox}
GiB=$((1024 * 1024 * 1024))
SWAP_GB=${SWAP_GB:-16}
ROOT_RESERVE_GB=${ROOT_RESERVE_GB:-6}     # left free on / for the runner itself, apt, logs
MIN_VOLUME_GB=${MIN_VOLUME_GB:-80}

show() { echo "--- $1"; df -h / /mnt 2>/dev/null || df -h /; free -h | head -2; }
show "before: $(nproc) CPUs"

# 1. tools first (they go to /), then cleanup
sudo apt-get update -qq
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
  bc binutils-aarch64-linux-gnu bison build-essential ccache cpio curl file flex git gnupg gperf \
  libssl-dev libxml2-utils lvm2 lz4 python3 python-is-python3 rsync unzip xsltproc xz-utils zip zlib1g-dev > /dev/null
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
  /usr/local/aws-cli /usr/local/aws-sam-cli /usr/local/julia* /usr/lib/jvm /usr/lib/firefox || true
sudo docker system prune -af > /dev/null 2>&1 || true
sudo apt-get clean
show "after cleanup"

# 2. swap: a plain swap file (never on a loop device); on the temporary disk if there is one
second_disk=""
if mountpoint -q /mnt && [ "$(findmnt -n -o SOURCE /mnt)" != "$(findmnt -n -o SOURCE /)" ]; then second_disk=/mnt; fi
sudo swapoff -a || true
sudo rm -f /mnt/swapfile /swapfile
SWAPF=${second_disk:-}/m31-swapfile
sudo fallocate -l ${SWAP_GB}G "$SWAPF"
sudo chmod 600 "$SWAPF"
sudo mkswap -q "$SWAPF"
sudo swapon "$SWAPF"

# 3. one build volume over the free space of both disks
pvs=()
root_free=$(df --output=avail -B1 / | tail -1)
root_size=$(( (root_free - ROOT_RESERVE_GB * GiB) / GiB ))
if [ "$root_size" -ge 10 ]; then sudo fallocate -l ${root_size}G /m31-pv-root.img; pvs+=(/m31-pv-root.img); fi
if [ -n "$second_disk" ]; then
  mnt_free=$(df --output=avail -B1 /mnt | tail -1)
  mnt_size=$(( (mnt_free - GiB) / GiB ))
  if [ "$mnt_size" -ge 10 ]; then sudo fallocate -l ${mnt_size}G /mnt/m31-pv-mnt.img; pvs+=(/mnt/m31-pv-mnt.img); fi
fi
[ ${#pvs[@]} -gt 0 ] || { echo "no disk space to build on"; exit 1; }
loops=()
for f in "${pvs[@]}"; do
  loops+=("$(sudo losetup --find --show --direct-io=on "$f" 2>/dev/null || sudo losetup --find --show "$f")")
done
sudo pvcreate -qq -y "${loops[@]}"
sudo vgcreate -qq m31vg "${loops[@]}"
sudo lvcreate -qq -y -l 100%FREE -n build m31vg
sudo mkfs.ext4 -q -m 0 -E lazy_itable_init=1,lazy_journal_init=1,nodiscard /dev/m31vg/build
sudo mkdir -p "$MNT"
sudo mount -o noatime /dev/m31vg/build "$MNT"
sudo chown "$(id -u):$(id -g)" "$MNT"
show "build volume at $MNT"
df -h "$MNT"
vol_gb=$(df --output=size -BG "$MNT" | tail -1 | tr -dc 0-9)
if [ "$vol_gb" -lt "$MIN_VOLUME_GB" ]; then
  echo "WARNING: build volume is only ${vol_gb} GB (OrangeFox fox_16.0 source + build need about 70-90 GB)"
fi
