#!/usr/bin/env python3
"""Android DT table images (the mkdtimg format). The M31 bootloader reads this format for the 'dtb' section of
boot/recovery images, for recovery_dtbo and for the dtbo partition, and picks the entry whose custom fields
(hardware revision range) match the board. A raw .dtb in its place is not found.

  dtimg.py build OUT  FDT:id:rev:c0:c1:c2:c3 [FDT:...]    (numbers: hex with 0x or decimal)
  dtimg.py show  IMG...
  dtimg.py extract IMG OUTDIR                            (one file per entry)
"""
import os, struct, sys
HDR = struct.Struct('>8I'); ENT = struct.Struct('>8I')
MAGIC, FDT_MAGIC, PAGE = 0xd7b7ab1e, b'\xd0\x0d\xfe\xed', 2048

def build(entries):
    off = HDR.size + len(entries) * ENT.size
    ents, blobs = b'', b''
    for fdt, f in entries:
        if fdt[:4] != FDT_MAGIC or struct.unpack_from('>I', fdt, 4)[0] != len(fdt):
            raise SystemExit('not a complete FDT blob')
        ents += ENT.pack(len(fdt), off + len(blobs), *f)
        blobs += fdt
    return HDR.pack(MAGIC, off + len(blobs), HDR.size, ENT.size, len(entries), HDR.size, PAGE, 0) + ents + blobs

def parse(d):
    magic, total, hsz, esz, n, eoff, page, ver = HDR.unpack_from(d, 0)
    if magic != MAGIC: raise SystemExit('not a DT table')
    out = []
    for i in range(n):
        e = ENT.unpack_from(d, eoff + i * esz)
        out.append((d[e[1]:e[1] + e[0]], e[2:]))
    return total, page, ver, out

def main(a):
    if a[0] == 'build':
        ents = []
        for spec in a[2:]:
            p, *nums = spec.split(':')
            if len(nums) != 6: raise SystemExit(f'{spec}: need FDT:id:rev:c0:c1:c2:c3')
            ents.append((open(p, 'rb').read(), tuple(int(x, 0) for x in nums)))
        open(a[1], 'wb').write(build(ents))
        print(f'{a[1]}: {len(ents)} entries, {os.path.getsize(a[1])} B')
    elif a[0] == 'show':
        for p in a[1:]:
            total, page, ver, ents = parse(open(p, 'rb').read())
            print(f'{p}: total {total} B, page {page}, version {ver}')
            for i, (fdt, f) in enumerate(ents):
                print(f'   entry {i}: {len(fdt)} B  id {f[0]:#x} rev {f[1]:#x} custom {[hex(x) for x in f[2:]]}')
    elif a[0] == 'extract':
        os.makedirs(a[2], exist_ok=True)
        for i, (fdt, f) in enumerate(parse(open(a[1], 'rb').read())[3]):
            open(os.path.join(a[2], f'entry{i}.dtb'), 'wb').write(fdt)
    else:
        raise SystemExit(__doc__)

if __name__ == '__main__':
    main(sys.argv[1:] or ['help'])
