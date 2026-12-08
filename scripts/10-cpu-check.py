#!/usr/bin/env python3
"""Find instructions an ARMv8.0 CPU (M31: Cortex-A73 + A53) cannot run, in ELF libraries.

  python3 -I 10-cpu-check.py <out.tsv> <file-or-dir> [...]

Uses aarch64-linux-gnu-objdump. A hit is not always a crash: libraries that check the CPU first
(they import getauxval / read AT_HWCAP) only run those paths on newer CPUs -> column 'dispatch'.
"""
import os, re, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

OBJDUMP = "aarch64-linux-gnu-objdump"
FEATS = {
    "lse_atomic(v8.1)": re.compile(r"\t(ldadd|ldclr|ldeor|ldset|ldsmax|ldsmin|ldumax|ldumin|swp|casp?)(a|l|al)?(b|h)?\s"),
    "rdm(v8.1)":        re.compile(r"\tsqrdml[as]h\s"),
    "fp16(v8.2)":       re.compile(r"\tf(add|sub|mul|mla|mls|div|max|min|maxnm|minnm|abd|sqrt|neg|abs|cvtzs|cvtzu|cmeq|cmge|cmgt|fma|fms)\s+(v\d+\.(4|8)h|h\d+,)"),
    "dotprod(v8.2)":    re.compile(r"\t[su]dot\s"),
    "rcpc(v8.3)":       re.compile(r"\tldapr"),
    "i8mm(v8.6)":       re.compile(r"\t(smmla|ummla|usmmla|usdot|sudot)\s"),
    "bf16(v8.6)":       re.compile(r"\tbf(dot|mmla|mlal[bt]|cvtn?2?)\s"),
    "sve/sve2(v9)":     re.compile(r"\s(z\d+\.[bhsdq]|p\d+/[zm])"),
    "sme(v9)":          re.compile(r"\t(smstart|smstop|fmopa|zero\s+\{za)"),
}


def is_elf64(p):
    try:
        with open(p, "rb") as f:
            h = f.read(20)
        return h[:4] == b"\x7fELF" and h[4] == 2 and h[18:20] == b"\xb7\x00"
    except OSError:
        return False


def scan(p):
    counts = {k: 0 for k in FEATS}
    try:
        proc = subprocess.run([OBJDUMP, "-d", "--no-show-raw-insn", p], capture_output=True, text=True, errors="replace")
        # objdump failing (unreadable file, wrong format) must not look like "no new instructions found"
        if proc.returncode != 0 or "\t" not in proc.stdout:
            return p, None, f"objdump exit {proc.returncode}: {proc.stderr.strip()[:200]}"
        for line in proc.stdout.splitlines():
            if "\t" not in line:
                continue
            for k, rx in FEATS.items():
                if rx.search(line):
                    counts[k] += 1
        dyn = subprocess.run([OBJDUMP, "-T", p], capture_output=True, text=True, errors="replace").stdout
        dispatch = "getauxval" in dyn or "__getauxval" in dyn
    except Exception as e:
        return p, None, str(e)
    return p, counts, "yes" if dispatch else "no"


def main():
    out, targets = sys.argv[1], sys.argv[2:]
    files = []
    expanded = []
    for t in targets:                                   # @list.txt = one path per line
        if t.startswith("@"):
            expanded += [l.strip() for l in open(t[1:]) if l.strip()]
        else:
            expanded.append(t)
    for t in expanded:
        if os.path.isdir(t):
            for r, _, fs in os.walk(t):
                files += [os.path.join(r, f) for f in fs if not os.path.islink(os.path.join(r, f))]
        else:
            files.append(t)
    files = [f for f in files if is_elf64(f)]
    if shutil.which(OBJDUMP) is None:
        print(f"ERROR: {OBJDUMP} not found (Ubuntu: apt install binutils-aarch64-linux-gnu)", flush=True)
        sys.exit(3)
    print(f"scanning {len(files)} ELF64 files", flush=True)
    errors = 0
    with open(out, "w") as o, ThreadPoolExecutor(4) as ex:
        o.write("file\tdispatch\t" + "\t".join(FEATS) + "\tverdict\n")
        for p, c, d in ex.map(scan, files):
            if c is None:
                errors += 1
                o.write(f"{p}\terror:{d}\n"); continue
            bad = {k: v for k, v in c.items() if v}
            verdict = "ok" if not bad else ("maybe(dispatch)" if d == "yes" else "LIKELY CRASH if that code runs")
            o.write(f"{p}\t{d}\t" + "\t".join(str(c[k]) for k in FEATS) + f"\t{verdict}\n")
    if errors:
        print(f"ERROR: {errors} file(s) could not be scanned (see 'error:' rows in {out})", flush=True)
        sys.exit(2)
    print("done", flush=True)


if __name__ == "__main__":
    main()
