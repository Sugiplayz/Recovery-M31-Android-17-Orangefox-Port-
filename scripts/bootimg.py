#!/usr/bin/env python3
"""Read Android boot/recovery image headers (versions 0-2) and extract their parts. Standard library only.

  bootimg.py info IMG [--layout]   header fields as key=value lines; --layout: only the fields that must match
                                   the stock image (addresses, page size, versions, board, header size)
  bootimg.py extract IMG OUTDIR    write kernel, ramdisk, second, recovery_dtbo, dtb (those present) to OUTDIR

Layout follows AOSP mkbootimg/unpack_bootimg: header page, kernel, ramdisk, second, recovery_dtbo, dtb, each
padded to the page size. Anything after the last part (Samsung's SEANDROIDENFORCE, an AVB footer) is ignored.
"""
import os
import struct
import sys

LAYOUT_KEYS = ("header_version", "page_size", "kernel_addr", "ramdisk_addr", "second_addr", "tags_addr",
               "dtb_addr", "os_version", "os_patch_level", "board", "header_size")


def parse(data):
    if data[:8] != b"ANDROID!":
        raise SystemExit("not an Android boot image (no ANDROID! magic)")
    (kernel_size, kernel_addr, ramdisk_size, ramdisk_addr, second_size, second_addr,
     tags_addr, page_size, header_version, os_packed) = struct.unpack_from("<10I", data, 8)
    if header_version > 2:
        raise SystemExit(f"header version {header_version}: only versions 0-2 are handled")
    if page_size not in (2048, 4096, 8192, 16384):
        raise SystemExit(f"unexpected page size {page_size}")
    h = {
        "header_version": header_version,
        "page_size": page_size,
        "kernel_size": kernel_size, "kernel_addr": f"0x{kernel_addr:08x}",
        "ramdisk_size": ramdisk_size, "ramdisk_addr": f"0x{ramdisk_addr:08x}",
        "second_size": second_size, "second_addr": f"0x{second_addr:08x}",
        "tags_addr": f"0x{tags_addr:08x}",
        "board": data[48:64].split(b"\0", 1)[0].decode("ascii", "replace"),
        "cmdline": data[64:576].split(b"\0", 1)[0].decode("ascii", "replace"),
        "id": data[576:608].hex(),
        "extra_cmdline": data[608:1632].split(b"\0", 1)[0].decode("ascii", "replace"),
    }
    os_version, os_patch = os_packed >> 11, os_packed & 0x7FF
    h["os_version"] = f"{os_version >> 14}.{(os_version >> 7) & 0x7F}.{os_version & 0x7F}" if os_version else "0.0.0"
    h["os_patch_level"] = f"{(os_patch >> 4) + 2000:04d}-{os_patch & 0xF:02d}" if os_patch else "none"
    rdtbo_size = rdtbo_off = dtb_size = 0
    if header_version >= 1:
        rdtbo_size, rdtbo_off, header_size = struct.unpack_from("<IQI", data, 1632)
        h.update(recovery_dtbo_size=rdtbo_size, recovery_dtbo_offset=rdtbo_off, header_size=header_size)
    if header_version >= 2:
        dtb_size, dtb_addr = struct.unpack_from("<IQ", data, 1648)
        h.update(dtb_size=dtb_size, dtb_addr=f"0x{dtb_addr:08x}")

    def pages(n):
        return (n + page_size - 1) // page_size

    k = page_size                                          # the header takes one page
    r = k + pages(kernel_size) * page_size
    s = r + pages(ramdisk_size) * page_size
    after_second = s + pages(second_size) * page_size
    parts = {"kernel": (k, kernel_size), "ramdisk": (r, ramdisk_size), "second": (s, second_size)}
    if rdtbo_size:
        if rdtbo_off != after_second:
            raise SystemExit(f"recovery_dtbo_offset {rdtbo_off} is not where the parts end ({after_second})")
        parts["recovery_dtbo"] = (rdtbo_off, rdtbo_size)
    if dtb_size:
        parts["dtb"] = (after_second + pages(rdtbo_size) * page_size, dtb_size)
    end = max(off + size for off, size in parts.values())
    if end > len(data):
        raise SystemExit(f"image is truncated: parts end at {end}, file has {len(data)} bytes")
    h["parts_end"] = end
    h["trailer"] = data[(end + page_size - 1) // page_size * page_size:][:16].split(b"\0", 1)[0].decode("ascii", "replace")
    return h, parts


def main(argv):
    if len(argv) >= 2 and argv[0] == "info":
        with open(argv[1], "rb") as f:
            h, _ = parse(f.read())
        keys = LAYOUT_KEYS if "--layout" in argv[2:] else sorted(h)
        for key in keys:
            if key in h:
                print(f"{key}={h[key]}")
    elif len(argv) == 3 and argv[0] == "extract":
        with open(argv[1], "rb") as f:
            data = f.read()
        _, parts = parse(data)
        os.makedirs(argv[2], exist_ok=True)
        for name, (off, size) in parts.items():
            if size:
                with open(os.path.join(argv[2], name), "wb") as o:
                    o.write(data[off:off + size])
                print(f"{name}: {size} B at {off}")
    else:
        print(__doc__)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
