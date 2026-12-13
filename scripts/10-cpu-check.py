#!/usr/bin/env python3
"""Find instructions an ARMv8.0 CPU (M31: Cortex-A73 + A53) cannot run, in 64-bit ARM ELF files.

  python3 -I 10-cpu-check.py <out.tsv> <file-or-dir | @list.txt> [...]

Uses aarch64-linux-gnu-objdump and aarch64-linux-gnu-readelf. A newer instruction is not always a crash: code
can test the CPU first and run it only on newer CPUs. An instruction counts as checked (column "guarded") only
when the code around it proves that; every other one is a hit.
- v8.1 atomics, only in the compiler's outline-atomics helpers (compiler-rt, libgcc). They load a flag that
  start-up code sets from the CPU's feature bits and skip the atomic when it is 0:
  "adrp x16, <flag>; ldrb w16, [x16, ...]; cbz w16, <old way>; <atomic>". Run 5 found these in OrangeFox's
  static busybox and magiskboot, which the first version of this check flagged.
- SME instructions, only behind one of these two tests:
  * a feature test that skips forward: "adrp xN, <word>; ldr(b) xN|wN, [xN, ...]; tbz|cbz xN|wN, ..., <after>"
    (at most MAX_SKIP bytes), with the instruction between the test and <after>, in the same function, and no
    branch from anywhere else landing between the test and the instruction (branches are followed until
    nothing changes, so a branch in from outside that lands later, then jumps back, also counts);
  * "bl <f>; tbz w0, #0, <after>", where the code at <f> sets x0 to 0 and then a feature test as above jumps
    straight to "ret": without the feature, <f> returns 0 and the test skips.
  These are the compiler's SME support routines (compiler-rt __arm_za_disable, __arm_sme_restore, and its
  abort helper calling __arm_sme_state; glibc __libc_arm_za_disable). Android 16's setjmp and longjmp call
  __arm_za_disable, so every static program that uses them carries this code. The rules stop at SME on
  purpose: "adrp; ldr; cbz" is also how compiled C tests a global ("if (ptr) {...}"), and SME instructions are
  the only ones that never turn up in ordinary code.
Whole files:
- Dynamically linked files that use getauxval (they read the CPU's feature bits): verdict maybe(dispatch).
- Static files whose C library picks function variants by CPU at start-up (IFUNC, R_AARCH64_IRELATIVE
  relocations): the newer instructions left must sit next to those selectors (within IFUNC_WINDOW), and no v8.1
  atomic may be left. Example: glibc's SVE memcpy in a static 7za. Verdict maybe(ifunc).
A file compiled for a newer CPU still fails: the compiler puts v8.1 atomics inline all over it.
"""
import bisect, os, re, shutil, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor

OBJDUMP = "aarch64-linux-gnu-objdump"
READELF = "aarch64-linux-gnu-readelf"
LSE = "lse_atomic(v8.1)"
SME = "sme(v9)"
FEATS = {
    LSE:                re.compile(r"\t(ldadd|ldclr|ldeor|ldset|ldsmax|ldsmin|ldumax|ldumin|swp|casp?)(a|l|al)?(b|h)?\s"),
    "rdm(v8.1)":        re.compile(r"\tsqrdml[as]h\s"),
    "fp16(v8.2)":       re.compile(r"\tf(add|sub|mul|mla|mls|div|max|min|maxnm|minnm|abd|sqrt|neg|abs|cvtzs|cvtzu|cmeq|cmge|cmgt|fma|fms)\s+(v\d+\.(4|8)h|h\d+,)"),
    "dotprod(v8.2)":    re.compile(r"\t[su]dot\s"),
    "rcpc(v8.3)":       re.compile(r"\tldapr"),
    "i8mm(v8.6)":       re.compile(r"\t(smmla|ummla|usmmla|usdot|sudot)\s"),
    "bf16(v8.6)":       re.compile(r"\tbf(dot|mmla|mlal[bt]|cvtn?2?)\s"),
    "sve/sve2(v9)":     re.compile(r"\s(z\d+\.[bhsdq]|p\d+/[zm])"),
    SME:                re.compile(r"\t(smstart|smstop|fmopa|zero\s+\{za)"),
}
INSN = re.compile(r"^\s*([0-9a-f]+):\t")              # "  2d12d0:\tcasal\tw0, w1, [x2]"
TARGET = r"(?:0x)?([0-9a-f]+)\b"                       # "0x356b10" (stripped file) or "14 <h+0x14>"
BRANCH = re.compile(r"\t(?:b|bl|b\.[a-z]+|cbn?z|tbn?z)\t(?:[wx]\d+, )?(?:#\d+, )?" + TARGET)
# outline-atomics helper: the three instructions right before a v8.1 atomic, on one register (x16/x17)
G_ADRP = re.compile(r"\tadrp\tx(1[67]),")
G_LDRB = re.compile(r"\tldrb\tw(1[67]), \[x(1[67])[,\]]")
G_CBZ = re.compile(r"\tcbz\tw(1[67]),")
# feature test: a word loaded through adrp, then skip forward when the tested bit (or the whole value) is 0
F_ADRP = re.compile(r"\tadrp\tx(\d+),")
F_LOAD = re.compile(r"\tldrb?\t[wx](\d+), \[x(\d+)[,\]]")
F_TEST = re.compile(r"\t(?:tbz\t[wx](\d+), #\d+|cbz\t[wx](\d+)), " + TARGET)
CALL = re.compile(r"\tbl\t" + TARGET)
RESULT_TEST = re.compile(r"\ttbz\t[wx]0, #0, " + TARGET)
ZERO = re.compile(r"\tmov\tx(\d+), (?:xzr|#0x0)\s*$")
HARMLESS = re.compile(r"\t(?:bti|paciasp|nop)\b")
RET = re.compile(r"\tret\s*$")
MAX_SKIP = 512                                          # bytes; the SME routines skip about 0x40
IFUNC_WINDOW = 64 * 1024


def is_elf64(p):
    try:
        with open(p, "rb") as f:
            h = f.read(20)
        return h[:4] == b"\x7fELF" and h[4] == 2 and h[18:20] == b"\xb7\x00"
    except OSError:
        return False


def run(cmd):
    return subprocess.run(cmd, capture_output=True, text=True, errors="replace")


def helper_guarded(prev):
    """prev = the last three instructions, oldest first: adrp xN / ldrb wN, [xN..] / cbz wN, all on one N."""
    a, l, c = (G_ADRP.search(prev[0]), G_LDRB.search(prev[1]), G_CBZ.search(prev[2]))
    return bool(a and l and c) and a.group(1) == l.group(1) == l.group(2) == c.group(1)


def feature_test(prev, line, addr):
    """(target, register) when line skips forward on a word loaded by the two instructions before it."""
    t, l, a = F_TEST.search(line), F_LOAD.search(prev[2]), F_ADRP.search(prev[1])
    if not (t and l and a):
        return None
    reg, target = t.group(1) or t.group(2), int(t.group(3), 16)
    if reg == l.group(1) == l.group(2) == a.group(1) and addr < target <= addr + MAX_SKIP:
        return target, reg
    return None


def zero_without_feature(p, fn):
    """True when the code at fn sets x0 to 0, then a feature test (not on x0) jumps straight to "ret"."""
    out = run([OBJDUMP, "-d", "--no-show-raw-insn", f"--start-address={fn:#x}", f"--stop-address={fn + 0x80:#x}", p])
    code = [(int(m.group(1), 16), l) for l in out.stdout.splitlines() for m in [INSN.match(l)] if m]
    i, zeroed = 0, False
    while i < len(code) and (HARMLESS.search(code[i][1]) or ZERO.search(code[i][1])):
        z = ZERO.search(code[i][1])
        zeroed = zeroed or bool(z and z.group(1) == "0")
        i += 1
    if not zeroed or i + 2 >= len(code) or not code[i][0] == fn + 4 * i:
        return False
    ft = feature_test(["", code[i][1], code[i + 1][1]], code[i + 2][1], code[i + 2][0])
    return bool(ft) and ft[1] != "0" and any(a == ft[0] and RET.search(l) for a, l in code)


def checked_spans(p, skips, hits, branches):
    """The (start, end, run) spans whose SME instructions only run after a CPU test (see the module doc)."""
    branches.sort()
    targets = [t for t, _ in branches]
    verified, spans = {}, []
    for lo, hi, rn, fn in skips:
        if not any(lo < a < hi and r == rn for a, k, r in hits if k == SME):
            continue                                    # nothing of interest behind this test
        end, changed = hi, True
        while changed:                                  # a branch in from outside (lo, end) ends the span there
            changed = False
            for t, s in branches[bisect.bisect_right(targets, lo):bisect.bisect_left(targets, end)]:
                if not lo < s < end:
                    end, changed = t, True
                    break
        if fn is not None:
            if fn not in verified:
                verified[fn] = zero_without_feature(p, fn)
            if not verified[fn]:
                continue
        spans.append((lo, end, rn))
    return spans


def scan(p):
    counts = {k: 0 for k in FEATS}
    guarded = 0
    hits = []                                           # (address, feature, run) not in the atomics-helper form
    skips = []                                          # (test address, target, run, called function or None)
    branches = []                                       # (target, source) of every direct branch
    try:
        # Read as it comes: the disassembly of a large library (100+ MB) is gigabytes of text.
        err = tempfile.TemporaryFile()
        proc = subprocess.Popen([OBJDUMP, "-d", "--no-show-raw-insn", p], stdout=subprocess.PIPE, stderr=err,
                                text=True, errors="replace")
        prev, rn, tab = ["", "", ""], 0, False
        for line in proc.stdout:
            line = line.rstrip("\n")
            tab = tab or "\t" in line
            m = INSN.match(line)
            if not m:                                   # a label, "...", a blank line: the run of code ends
                prev, rn = ["", "", ""], rn + 1
                continue
            addr = int(m.group(1), 16)
            for k, rx in FEATS.items():
                if rx.search(line):
                    if k == LSE and helper_guarded(prev):
                        guarded += 1
                    else:
                        hits.append((addr, k, rn))
            b = BRANCH.search(line)
            if b:
                branches.append((int(b.group(1), 16), addr))
                ft = feature_test(prev, line, addr)
                r, c = RESULT_TEST.search(line), CALL.search(prev[2])
                if ft:
                    skips.append((addr, ft[0], rn, None))
                elif r and c and addr < int(r.group(1), 16) <= addr + MAX_SKIP:
                    skips.append((addr, int(r.group(1), 16), rn, int(c.group(1), 16)))
            prev = prev[1:] + [line]
        proc.wait()
        # objdump failing (unreadable file, wrong format) must not look like "no new instructions found"
        if proc.returncode != 0 or not tab:
            err.seek(0)
            return p, None, f"objdump exit {proc.returncode}: {err.read().decode(errors='replace').strip()[:200]}", 0
        if skips and any(k == SME for _, k, _ in hits):
            spans = checked_spans(p, skips, hits, branches)
            left = [(a, k, r) for a, k, r in hits
                    if not (k == SME and any(lo < a < end and r == sr for lo, end, sr in spans))]
            guarded += len(hits) - len(left)
            hits = left
        for _, k, _ in hits:
            counts[k] += 1
        newer_at = [a for a, k, _ in hits if k != LSE]  # for the IFUNC rule
        info = run([READELF, "-l", "-d", "-r", "-W", p])   # program headers, dynamic section, relocations
        if info.returncode != 0:
            return p, None, f"readelf exit {info.returncode}: {info.stderr.strip()[:200]}", 0
        # dynamically linked = has a program interpreter (executables) or needs other libraries (libraries too)
        if re.search(r"^\s+INTERP\s", info.stdout, re.M) or "(NEEDED)" in info.stdout:
            dyn = run([OBJDUMP, "-T", p]).stdout
            dispatch = "yes" if ("getauxval" in dyn or "__getauxval" in dyn) else "no"
            selectors = []
        else:                                           # static or static-pie
            selectors = [int(l.split()[-1], 16) for l in info.stdout.splitlines() if "R_AARCH64_IRELATIVE" in l]
            dispatch = "static+ifunc" if selectors else "static"
    except Exception as e:
        return p, None, str(e), 0
    if not any(counts.values()):
        verdict = "ok"
    elif dispatch == "yes":
        verdict = "maybe(dispatch)"
    elif (selectors and not counts[LSE]
          and all(min(selectors) - IFUNC_WINDOW <= a <= max(selectors) + IFUNC_WINDOW for a in newer_at)):
        verdict = "maybe(ifunc)"
    else:
        verdict = "LIKELY CRASH if that code runs"
    return p, counts, (dispatch, verdict), guarded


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
    for tool in (OBJDUMP, READELF):
        if shutil.which(tool) is None:
            print(f"ERROR: {tool} not found (Ubuntu: apt install binutils-aarch64-linux-gnu)", flush=True)
            sys.exit(3)
    print(f"scanning {len(files)} ELF64 files", flush=True)
    errors = 0
    with open(out, "w") as o, ThreadPoolExecutor(4) as ex:
        o.write("file\tdispatch\t" + "\t".join(FEATS) + "\tguarded\tverdict\n")
        for p, c, d, g in ex.map(scan, files):
            if c is None:
                errors += 1
                o.write(f"{p}\terror:{d}\n"); continue
            dispatch, verdict = d
            o.write(f"{p}\t{dispatch}\t" + "\t".join(str(c[k]) for k in FEATS) + f"\t{g}\t{verdict}\n")
    if errors:
        print(f"ERROR: {errors} file(s) could not be scanned (see 'error:' rows in {out})", flush=True)
        sys.exit(2)
    print("done", flush=True)


if __name__ == "__main__":
    main()
