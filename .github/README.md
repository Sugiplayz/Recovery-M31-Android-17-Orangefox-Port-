# Galaxy M31 recovery (OrangeFox fox_16.0): build repo

This repo builds our own OrangeFox recovery for the Samsung Galaxy M31 (SM-M315F, Exynos 9611). It is the first
piece of a self-made One UI 9 port. The build runs on GitHub's machines because the OrangeFox source and build
need about 70–90 GB of disk, more than the PC has free.

## What is in this repo, and what is not

| Path | What it is |
|---|---|
| `recovery/device_samsung_m31/` | The device tree. Every value comes from the official M315FXXS4CXB1 firmware or our kernel source; its `README.md` says where. |
| `…/prebuilt/Image` | Our own kernel (Linux 4.14 "Something New" + Android 17 support), built from source. |
| `…/prebuilt/dtb/dtb.dtb`, `…/prebuilt/recovery_dtbo` | The stock CXB1 device-tree tables, unchanged. They are the same on every M31 and contain nothing phone-specific. |
| `…/prebuilt/SHA256SUMS` | Checked before every build and pack. |
| `scripts/` | The build and check scripts only (table below). |
| `.github/workflows/build-recovery.yml` | The build. |

**Not in this repo, on purpose:** phone backups, EFS images, firmware packages and the ROM work. `.gitignore`
is an allow-list: anything new stays out unless it is added to that list by name.

| Script | Job |
|---|---|
| `47-lint-recovery-tree.sh [<fox tree>]` | Fast checks of the tree: syntax, makefiles, init scripts, fstab, `twrp.flags`, personal data, checksums. Runs 48. |
| `48-fox-makefile-check.sh [<fox tree>]` | Evaluates OrangeFox's own makefiles with our settings, so a wrong or obsolete flag fails in seconds, not an hour into the build. |
| `49-gh-prepare-runner.sh <mount>` | GitHub machine only: installs build tools, frees disk space, adds 16 GB swap, joins both disks into one volume. |
| `46-build-recovery.sh <fox tree>` | `lunch twrp_m31-bp2a-eng`, `m adbd recoveryimage`, then runs 44. |
| `44-pack-recovery.sh <recovery.img>` | Repacks with the exact stock header values and the smallest LZMA/XZ ramdisk, then checks everything (below). |
| `45-recovery-prebuilts.sh` | PC only: refreshes `prebuilt/` from our kernel build and the stock firmware. |
| `bootimg.py`, `dtimg.py`, `10-cpu-check.py` | Boot image reader, Samsung DT-table tool, ARMv8.0 instruction check. Standard library only. |

## How a build runs

It starts by itself on every push to `main` that changes the tree, the scripts or the workflow. You can also start
it by hand: **Actions → Build M31 recovery → Run workflow**. If a build ever fails because of the compiler cache,
untick "Use the compiler cache" there.

1. Lint the tree (47). This takes seconds and stops bad input before anything is downloaded.
2. Prepare the machine (49).
3. Restore the compiler cache from the last run.
4. Download the OrangeFox fox_16.0 source, with up to 4 tries. The exact source revisions are saved as
   `manifest-pinned.xml`.
5. Check OrangeFox's makefiles against the downloaded source (48).
6. Build (46) and pack (44). 44 refuses the image if any of these fail:
   - the ramdisk is over 15.5 MiB (the M31 bootloader's limit);
   - the image doesn't fit the recovery partition;
   - a binary uses instructions the Cortex-A73/A53 can't run, or can't be checked;
   - the header differs from the stock recovery's;
   - the parts in the image differ from what went in.
7. Save the compiler cache, even after a failed build, then upload:
   - **`recovery-m31-run<N>`**: `recovery-m31.img` and its `.sha256`;
   - **`logs-run<N>`**: build log, CPU check, ramdisk file list, disk/memory report and the pinned manifest.

   Artifacts are kept for 7 days.

The first run takes about 3–5 hours: downloading the source plus a full build on 2 CPUs. Later runs reuse the
compiler cache. The build stops itself at about 5 h 40 min so that the cache is still saved. Running it again
then continues faster.

## Limits of a free private repo (check Settings → Billing and plans)

- About 2,000 build minutes a month. One full build uses up to about 355.
- 500 MB of artifact storage. One run's image plus logs is about 50 MB and is kept for 7 days.
- The compiler cache lives in the separate Actions cache, which holds up to 10 GB per repo.
- Machines for private repos have 2 CPUs and 7 GB RAM; the build adds 16 GB of swap.

## Safety

Nothing in this repo flashes anything. A built image is:
1. downloaded;
2. checked again on the PC (sha256, header, sizes);
3. flashed by hand to the recovery partition only, and only after the phone's owner approves.

The rollback is the TWRP 3.7.1 image backed up from the phone.

## Credits

OrangeFox Recovery Project and TeamWin (recovery source). Exynos9611Development and At30c (kernel).
