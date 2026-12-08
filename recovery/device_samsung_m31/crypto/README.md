# Decryption (FBE) for our M31 recovery: facts and plan

Status: **not built yet.** Decryption comes in its own build after the plain recovery works on the phone,
and after the ROM's vendor is final. The keys can only be read with the same keymaster stack the ROM uses.

## Facts (official firmware)

| | A51 HWI5 vendor (planned ROM vendor) | M31 CXB1 vendor (stock) |
|---|---|---|
| /data encryption | `fileencryption=ice`: FBE **v1**, no metadata encryption, `checkpoint=fs` | same |
| keymaster | `android.hardware.keymaster@4.0-service`, 64-bit | different binary |
| gatekeeper | `android.hardware.gatekeeper@1.0-service`, 64-bit | different binary |
| TEEGRIS daemon | `tzdaemon` (+ `tzts_daemon`) | `tzdaemon` **identical** |
| keymaster TA `…4b45594d5354` | A51 build | **different** |
| gatekeeper TA `…474154454b45` | A51 build | **different** |
| `ro.vendor.build.security_patch` | empty | empty |

keymaster needs: `libkeymaster4.so`, `android.hardware.keymaster@4.0.so`, `libskeymaster4device.so`, plus
system libraries the recovery builds itself (libhidlbase, libutils, libcutils, libbase, liblog, libc++).
tzdaemon needs `libteecl.so`, `libuuid.so`; tzts_daemon also `libiwt.so`.

## Rules (data safety)

1. **Same stack as the ROM.** Services, libraries and TAs are copied from the vendor the ROM ships, checked by
   sha256. If the ROM moves to M31 TAs, the recovery moves with it.
2. **Same OS version and patch level.** The recovery's boot header `os_version` / `os_patch_level` must equal
   the ROM boot.img's (both are set in `scripts/44-pack-recovery.sh` and the ROM's boot packing). Samsung's
   keymaster binds keys to these. A mismatch means "cannot decrypt" at best, and at worst a key upgrade
   that the ROM can no longer read.
3. **Vendor patch property stays empty**, as in both vendors.
4. **First decryption test on throwaway data**: a fresh One UI 9 setup with a test PIN and no personal data,
   never on the phone's real data first.

## Size

The bootloader takes a ramdisk of about 16 MiB at most, and the decryption parts were reported to add about
3 MB. Measured budget, smallest first:
1. xz -9e for the ramdisk (`44-pack-recovery.sh` already does this: the stock ramdisk shrank from 15.2 to
   10.4 MiB);
2. only the TAs that keymaster and gatekeeper actually load;
3. if it still doesn't fit: move part of the recovery's files into the kernel's built-in initramfs. The
   kernel's load window is about 63 MiB and our kernel uses 36 MiB.
