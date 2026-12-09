# Our own recovery for the Galaxy M31 (SM-M315F): OrangeFox fox_16.0 device tree

Written 2026-12-08 for the M31 One UI 9 port. **Status: tree written and checked on the PC. Not built yet.**
The OrangeFox fox_16.0 source and build need about 70–90 GB, more than the PC has free, so it is built on
GitHub's machines (`.github/workflows/build-recovery.yml`, see `.github/README.md`).

Why fox_16.0: it is OrangeFox's current branch and the newest TWRP-based code. That matters for reading
Android 14+ encrypted data, which TWRP 3.7.1 and fox_12.1 can't do.

## Facts used, and where they come from

| Item | Value | Source |
|---|---|---|
| Recovery partition | 71,106,560 B | CXB1 PIT (17,360 × 4096) |
| Boot / dtbo / super | 61,865,984 / 8,388,608 / 6,539,968,512 B | CXB1 PIT |
| Boot image header | v2, page 2048, kernel 0x10008000, ramdisk 0x11000000, tags 0x10000100, dtb 0x10000000, board `SRPSL10A004RU`, os 12.0.0 / 2024-02 | stock CXB1 recovery.img |
| Stock cmdline | `androidboot.selinux=permissive loop.max_part=7` | stock CXB1 recovery.img |
| dtb section | Samsung DT table, 1 entry, hardware revision 0..0xff | stock image (`scripts/dtimg.py` rebuilds it byte for byte) |
| recovery_dtbo | DT table, 2 entries (rev 0, rev 1..0xff) = dtbo partition content | stock image |
| Ramdisk limit | 16 MiB window at 0x84000000 (DT `linux,initrd-start`); stock ramdisk 15.2 MiB boots; a 17.4 MB one was reported to bootloop | DT + stock + omegas-super notes |
| Storage | UFS `13520000.ufs` | our DT, kernel installer script |
| USB | DWC3 `13200000.dwc3`, configfs, FunctionFS | our DT, kernel config |
| Screen | EA8076, 1080×2340, 60 Hz | M31 dtbo (`resolution`, `timing,refresh`) |
| Brightness | `/sys/class/backlight/panel/brightness`, UI 0..255 (HBM to 365), default 128 | `ea8076_m31_param.h` |
| Vibrator | sec_vibrator, `/sys/class/timed_output/vibrator/enable` | kernel `drivers/vibrator/common` |
| exFAT microSD | native (`CONFIG_SDFAT_USE_FOR_EXFAT=y`) | our kernel config |
| /data | f2fs, FBE v1 (`fileencryption=ice`), `checkpoint=fs`, no metadata encryption | A51 HWI5 + M31 vendor fstabs |
| Pixel format | ABGR_8888 | every Exynos 9611 recovery tree (to confirm on the phone) |
| Battery % | `/sys/class/power_supply/battery/{capacity,status}`, read directly (`TW_USE_LEGACY_BATTERY_SERVICES`) | kernel `drivers/battery_v2/sec_battery.c` |
| Backup folder | `TWRP/BACKUPS/SM-M315F` (model only), the same folder the phone's TWRP 3.7.1 uses | `ro.product.model`; TWRP `data.cpp` |

## What's in here

- `BoardConfig.mk`: hardware, kernel, partitions, recovery settings. ARMv8.0 only, 64-bit only.
- `vendorsetup.sh`: OrangeFox settings (size limits, never patch ROMs, screen).
- `recovery/root/`: our init scripts (UFS links, Samsung EFS directories, USB adb + MTP), fstab, `twrp.flags`.
- `prebuilt/`: **our kernel** Image + the stock CXB1 DT tables (`SHA256SUMS`, `PROVENANCE.txt`), and
  `stock-recovery-header.txt`, the stock header values that `44-pack-recovery.sh` checks the result against.
  `kernel-patches/` holds our two kernel commits; with At30c's public commit named in `PROVENANCE.txt` they are
  the Image's complete source.
- `crypto/`: decryption facts and plan. Switched off (`M31_RECOVERY_CRYPTO=true` stops the build with an error).

## Safety choices

- The recovery has **no menu entry** for the bootloader, param, modem, PIT, keystorage, vbmeta or EFS-as-files.
  EFS appears only as a raw image for backup and exact restore, and is never mounted.
- OrangeFox is told never to patch a ROM after flashing (dm-verity, forced encryption): our ROM decides.
- Header values match stock, so the bootloader sees the same layout it always does.

## Build, pack, check

```
scripts/47-lint-recovery-tree.sh [<fox tree>] # PC checks of this tree (runs 48 too)
scripts/48-fox-makefile-check.sh [<fox tree>] # OrangeFox's own makefiles evaluated with our settings
scripts/51-fox-lunch-check.sh [<dir>]         # the real lunch on a partial fox_16.0 tree (PC, before a push)
scripts/45-recovery-prebuilts.sh              # our kernel + stock DT tables into prebuilt/ (PC only)
scripts/46-build-recovery.sh <fox_16.0 tree>  # lunch, JSON check, m -k 0 adbd recoveryimage (52 beside it), then:
scripts/44-pack-recovery.sh <recovery.img>    # repack with exact stock header, smallest of lzma/xz, all checks
scripts/52-gh-resource-monitor.sh <log> <tsv> # memory/swap/disk during the build; notes on the GitHub run page
scripts/53-cpu-check-tests.sh                 # self-test of the ARMv8.0 check (47 and 44 run it)
scripts/49-gh-prepare-runner.sh /fox          # GitHub machine only: tools, swap + zswap, compressed btrfs volume
scripts/50-sync-fox.sh /fox/src fox_16.0 out  # download, dropping each project's git data after checkout
```
On GitHub every push to `main` that touches this tree, the scripts or the workflow runs: lint → prepare the
machine → download fox_16.0 → makefile check against the real source → build → pack and check → upload.
The source holds about 62 GB of files (measured 2026-12-09); see `.github/README.md` for how it fits.

`47-lint-recovery-tree.sh` passes (2026-12-08): shell and Python syntax, vendorsetup.sh inert for other
devices, makefiles parse, init keywords, fstab and `twrp.flags` fields (quoted names with spaces allowed, as
TWRP's parser does), no personal data in text or binary files, prebuilt checksums, and no `$(error)` in
OrangeFox's own makefiles with our settings. It was also checked against planted bad input.
`44-pack-recovery.sh` refuses an image if the ramdisk is over 15.5 MiB, the image doesn't fit the partition,
any binary has instructions the A73/A53 can't run (or can't be checked), our files are missing, or the header
differs from stock (`prebuilt/stock-recovery-header.txt`). A newer instruction only passes where the code proves
a CPU check comes first (the compiler's outline atomics and SME helpers, or start-up dispatch). The check
(`scripts/10-cpu-check.py`) is tested on 32 hand-made cases (`scripts/53-cpu-check-tests.sh`), OrangeFox's prebuilts,
the stock recovery, and the S26 FE's ramdisks: its 3 static programs from the same Android 16 toolchain pass, and
all 177 of its programs built for newer CPUs fail. It reads and writes images with `scripts/bootimg.py`
(checked against AOSP's unpack_bootimg on the stock recovery and boot images).
Self-test done: stock ramdisk + our kernel → 47.8 MB image, ramdisk 10.4 MiB, header identical.
`46-build-recovery.sh` was run against a stand-in OrangeFox tree: it packs on success and stops on a failed
lunch, a failed build or a wrong folder, and lists each failed step from the build's `error.log`. Its JSON check
(right after lunch) was run on the real lunch: it passes with this tree, and it stops the run 4 mistake.

### fox_16.0 notes (found by reading its source, before the first build)

- `OF_VANILLA_BUILD` and `FOX_USE_LZMA_COMPRESSION` are old names that now stop the build with an error;
  the tree uses `FOX_VANILLA_BUILD` and `OF_USE_LZMA_COMPRESSION`.
- `FOX_DISABLE_UPDATEZIP=1`: no OrangeFox installer zip. Only the image repacked by 44 is ever flashed.
- No `PRODUCT_SOONG_NAMESPACES`: the tree has no Soong modules.
- No quotes around values that make copies into JSON (`soong.<product>.extra.variables`, for example
  `TARGET_RECOVERY_PIXEL_FORMAT`): make doesn't escape them, and the build stops at `product_config.json` (run 4).
  `TW_BRIGHTNESS_PATH` keeps its quotes. It only goes into a C define, and TWRP's Soong config drops the quotes.

## Phone test plan (only with the user's go-ahead)

1. Fresh backups (TWRP backup + F: images are already done; refresh first).
2. Flash **only the recovery partition** (current TWRP: Install → Image → Recovery, or Odin AP tar).
   System and data aren't touched, and a normal boot doesn't use the recovery.
3. Check: screen colours and touch, brightness, vibration, adb + MTP on the PC, mounts (data, system on
   EROFS, microSD), backup of boot/EFS images, reboot to system/download.
4. **Rollback:** flash back the TWRP 3.7.1 image (`F:\M31-backups\images\recovery.img`) the same way. If the
   recovery won't start: hold Volume Down + Power to restart into the system, or use download mode + Odin.

## Credits

OrangeFox Recovery Project and TeamWin (recovery source). Exynos9611Development and At30c (kernel).
Reference trees (no license, read for facts only, nothing copied): omegas-super/ofox_m31,
Yilliee/recovery_universal9611-common, soulr344/android_device_samsung_m31.
