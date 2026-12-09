# Galaxy M31 recovery (OrangeFox fox_16.0): build repo

This repo builds our own OrangeFox recovery for the Samsung Galaxy M31 (SM-M315F, Exynos 9611). It is the first
piece of a self-made One UI 9 port. The build runs on GitHub's machines because the OrangeFox source alone holds
about 62 GB of files (measured 2026-12-09), more than the PC has free.

> **Not tested on a phone yet.** Builds from this repo are for the project's own testing. Don't flash them.

## What is in this repo, and what is not

| Path | What it is |
|---|---|
| `recovery/device_samsung_m31/` | The device tree. Every value comes from the official M315FXXS4CXB1 firmware or our kernel source; its `README.md` says where. |
| `…/prebuilt/Image` | Our own kernel (Linux 4.14 "Something New" + Android 17 support), built from source: At30c's public branch plus our two commits, which are in `…/prebuilt/kernel-patches/`. `…/prebuilt/PROVENANCE.txt` names the exact upstream commit and how to rebuild the Image. |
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
| `49-gh-prepare-runner.sh <mount>` | GitHub machine only: installs build tools, frees disk space, adds swap, makes one btrfs volume with zstd compression from the free space of every disk. |
| `50-sync-fox.sh <dir> <branch> [<reports>]` | Downloads the OrangeFox source a few projects at a time and drops each project's git data right after its checkout (the build never needs it), recording every revision first. |
| `46-build-recovery.sh <fox tree>` | `lunch twrp_m31-bp2a-eng`, `m adbd recoveryimage`, then runs 44. |
| `44-pack-recovery.sh <recovery.img>` | Repacks with the exact stock header values and the smallest LZMA/XZ ramdisk, then checks everything (below). |
| `45-recovery-prebuilts.sh` | PC only: refreshes `prebuilt/` from our kernel build and the stock firmware. |
| `51-fox-lunch-check.sh [<dir>]` | PC only, before every push: runs the real `lunch` (46 with `LUNCH_ONLY=1`, the build step's settings) on a partial fox_16.0 tree of about 2.6 GB. It catches device-config mistakes in a few minutes; run 2 failed on one 40 minutes in. |
| `bootimg.py`, `dtimg.py`, `10-cpu-check.py` | Boot image reader, Samsung DT-table tool, ARMv8.0 instruction check. Standard library only. |

## How a build runs

It starts by itself on every push to `main` that changes the tree, the scripts or the workflow. You can also start
it by hand: **Actions → Build M31 recovery → Run workflow**. If a build ever fails because of the compiler cache,
untick "Use the compiler cache" there.

1. Lint the tree (47). This takes seconds and stops bad input before anything is downloaded.
2. Prepare the machine (49).
3. Download the OrangeFox fox_16.0 source (50). It stops at once if the disk fills up and retries network
   failures. The exact source revisions are saved as `source-revisions.txt`, the sizes as `source-size.txt`.
4. Restore the compiler cache from the last run. This comes after the download, so the cache doesn't take space
   the source needs.
5. Check OrangeFox's makefiles against the downloaded source (48).
6. Build (46) and pack (44). 44 refuses the image if any of these fail:
   - the ramdisk is over 15.5 MiB (the M31 bootloader's limit);
   - the image doesn't fit the recovery partition;
   - a binary uses instructions the Cortex-A73/A53 can't run, or can't be checked;
   - the header differs from the stock recovery's;
   - the parts in the image differ from what went in.
7. Save the compiler cache, even after a failed build, then upload:
   - **`recovery-m31-run<N>`**: `recovery-m31.img` and its `.sha256`;
   - **`logs-run<N>`**: every step's output (`lint`, `prepare`, `sync`, `makefile-check`, `build-step`, `lunch`,
     `build-*`, `pack`), the build system's own logs (`fox-*.log`), CPU check, ramdisk file list, disk/memory and
     source-size reports, source revisions.

   A failure in lunch, the build or the repack also shows as an error note on the run page, with the error lines.
   GitHub's API serves those notes without signing in; the full job log needs a signed-in account.

   Artifacts are kept for 7 days.

The first run takes about 3–5 hours on a private machine (2 CPUs), less on a public one. Later runs reuse the
compiler cache. The build stops itself at about 5 h 40 min so that the cache is still saved. Running it again
then continues faster.

## The machine, and how the build fits on it

GitHub's standard Linux machines (2026), according to GitHub's docs and its runner-images maintainers:

| | Private repo | Public repo |
|---|---|---|
| CPUs / RAM | 2 / 8 GB | 4 / 16 GB |
| Disk | one 75 GB disk | one 150 GB disk |
| Build minutes | about 2,000 a month free | free, no monthly limit |

This repo is public since run 2, so it builds on the bigger machine.

Run 1 (private) failed because a plain `repo sync` needs room for the checkout (about 62 GB) and its git data
(about 23 GB) at the same time, on a 35 GB volume. Since run 2:
- the volume is btrfs with zstd compression, so the checkout takes about 24 GB;
- 50 drops each project's git data right after its checkout;
- the swap file is 12 GB on machines with under 12 GB RAM, otherwise 8 GB;
- 49 stops at once if the volume can't be big enough.

The expected peak is about 35 GB of a roughly 44 GB volume on a private machine. On a private machine, the 8 GB
of RAM is the remaining risk for Android 16's build analysis; the 12 GB swap file covers it, slowly.

Other limits: artifacts are kept for 7 days. Private repos get 500 MB of artifact storage, and one run's image plus
logs is about 50 MB. The compiler cache lives in the separate Actions cache, which holds up to 10 GB per repo.

## Safety

Nothing in this repo flashes anything. A built image is:
1. downloaded;
2. checked again on the PC (sha256, header, sizes);
3. flashed by hand to the recovery partition only, and only after the phone's owner approves.

The rollback is the TWRP 3.7.1 image backed up from the phone.

## Credits

OrangeFox Recovery Project and TeamWin (recovery source). Exynos9611Development and At30c (kernel).
