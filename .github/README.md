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
| `49-gh-prepare-runner.sh <mount>` | GitHub machine only: installs build tools, frees disk space, adds swap with zswap in front of it, makes one btrfs volume with zstd compression from the free space of every disk. |
| `50-sync-fox.sh <dir> <branch> [<reports>]` | Downloads the OrangeFox source a few projects at a time and drops each project's git data right after its checkout (the build never needs it), recording every revision first. |
| `46-build-recovery.sh <fox tree>` | `lunch twrp_m31-bp2a-eng`, then a check of the two JSON files the build writes from our config (below), then `m -k 0 adbd recoveryimage` (on GitHub in a systemd scope of its own, see below), then runs 44. |
| `52-gh-resource-monitor.sh <log> <tsv>` | Runs beside the build (46 starts it): memory, swap, disk and build phase every 15 s into `resources.tsv`; on GitHub also notes on the run page (below). |
| `44-pack-recovery.sh <recovery.img>` | Repacks with the exact stock header values and the smallest LZMA/XZ ramdisk, then checks everything (below). |
| `45-recovery-prebuilts.sh` | PC only: refreshes `prebuilt/` from our kernel build and the stock firmware. |
| `51-fox-lunch-check.sh [<dir>]` | PC only, before every push: runs the real `lunch` (46 with `LUNCH_ONLY=1`, the build step's settings) on a partial fox_16.0 tree of about 2.6 GB, with 46's JSON check. It catches device-config mistakes in a few minutes; run 2 failed on one 40 minutes in, run 4 on another 53 minutes into the build. |
| `bootimg.py`, `dtimg.py`, `10-cpu-check.py` | Boot image reader, Samsung DT-table tool, ARMv8.0 instruction check. Standard library only. |
| `53-cpu-check-tests.sh` | Self-test of the ARMv8.0 check: 32 hand-made ARM64 cases, each form of CPU check it must accept and the near misses it must refuse. 47 runs it where the ARM64 binutils are installed, and 44 runs it before every use of the check. It also fails if any one of the check's rules is removed (tested by breaking each rule in turn). |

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
6. Build (46) and pack (44). Right after lunch, 46 runs the build's first step on its own: the product-config pass
   that writes `out/soong/soong.twrp_m31.variables` and `soong.twrp_m31.extra.variables` from our config. Then it
   merges the two with the build's own `merge_json.py`, which takes seconds. Make copies values into these files
   without escaping them, so a value in quotes breaks the second one. Nothing reads that file until the merge step
   for `product_config.json`. In run 4 that was 53 minutes into the build, over
   `TARGET_RECOVERY_PIXEL_FORMAT := "ABGR_8888"`.
   The build runs with `-k 0`: after a failed step it goes on with every step that doesn't need it, so one run shows
   all the failures that don't depend on each other. 44 refuses the image if any of these fail:
   - the ramdisk is over 15.5 MiB (the M31 bootloader's limit);
   - the image doesn't fit the recovery partition;
   - a binary uses instructions the Cortex-A73/A53 can't run, or can't be checked. A newer instruction is only
     accepted where the code itself proves it runs after a check of the CPU: the compiler's atomics and SME helpers,
     or code chosen by CPU at start-up (`10-cpu-check.py` lists the exact forms). The note names each file it
     refuses, with its instructions. Run 5 built the recovery in 19 minutes (with the cache) and stopped here: the
     first version of the check didn't know those helpers. OrangeFox's static busybox and magiskboot contain them,
     and Android 16's `setjmp` brings the SME ones into every static program;
   - the header differs from the stock recovery's;
   - the parts in the image differ from what went in.
7. Save the compiler cache, even after a failed build, then upload:
   - **`recovery-m31-run<N>`**: `recovery-m31.img` and its `.sha256`;
   - **`logs-run<N>`**: every step's output (`lint`, `prepare`, `sync`, `makefile-check`, `build-step`, `lunch`,
     `build-*`, `pack`), the build system's own logs (`fox-*.log`), memory/swap/disk every 15 s during the build
     (`resources.tsv`), CPU check, ramdisk file list, disk/memory and source-size reports, source revisions.

   The run page also gets notes (annotations), which GitHub's API serves without signing in; the full job log needs
   a signed-in account, and a machine that dies uploads no logs at all. During the build: where it runs (its own
   systemd scope), progress after 10 minutes and then every 30 (phase, free RAM, swap, biggest process, free disk),
   a warning when memory or disk runs low, an error for each process the kernel kills for lack of memory, and a
   summary at the end. A failure in lunch, the JSON check, the build or the repack shows as an error note with the
   error lines. Each failed build step gets a note of its own with its command and everything it printed, up to 5
   steps. These come from the build system's own `error.log`, which is also in the logs as `fox-error.log`.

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
- 49 stops at once if the volume can't be big enough.

The expected peak is about 35 GB of a roughly 44 GB volume on a private machine.

Run 3 (public) got through the download and then lost the whole machine about 16 minutes into the build: exit
code 143, every later step skipped, no logs. That is what happens when the kernel kills a process for lack of
memory. GitHub's runner is a systemd service, and systemd's default for a service is `OOMPolicy=stop`: when any
process of the service is killed that way, systemd stops all of it, the runner included (reproduced on systemd
255). Soong's analysis of the whole tree needs about as much memory as the machine has; soong_ui itself warns at
16 GB and below. Since run 4:
- 46 moves the build into a systemd scope of its own with `OOMPolicy=continue`, so a process killed for lack of
  memory only fails the build, which then reports and uploads its logs like any other failure;
- the swap file is 24 GB on machines with 12 GB of RAM or more (12 GB below that), with zswap in front of it:
  swapped-out pages stay compressed in RAM, and only the coldest go to the disk;
- 52 records memory, swap and disk during the build and writes the notes described above.

Run 4 confirmed both the cause and the fix. The runner's own service had `OOMPolicy=stop`. In a scope of its own,
the build's analysis step (soong_build, 13.1 GB at its peak) pushed swap to 13.3 GB, with zswap holding 5.4 GB in
0.8 GB of RAM, and nothing was killed. Free RAM was back to 10 GB by minute 40. Run 4 then stopped on our config,
not on memory (see step 6 above).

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
