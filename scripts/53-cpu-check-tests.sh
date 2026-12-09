#!/usr/bin/env bash
# Self-test of 10-cpu-check.py: hand-made ARM64 code for each form of CPU check it must accept, and the near
# misses it must refuse. Needs binutils-aarch64-linux-gnu (as, ld, objdump, readelf). 47 runs it.
#
#   53-cpu-check-tests.sh [-v]      exit 0 = every case got the expected verdict, 1 = not, 3 = tools missing
set -u
S=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
for t in as ld objdump readelf; do
  command -v "aarch64-linux-gnu-$t" > /dev/null || { echo "SKIP: aarch64-linux-gnu-$t not found"; exit 3; }
done
D=$(mktemp -d)
trap 'rm -rf "$D"' EXIT
cd "$D" || exit 1
AS="aarch64-linux-gnu-as -march=armv9-a+sve+lse+sme"
built=()
mk() { printf '%s\n' "$2" > "$1.s"; $AS "$1.s" -o "$1.o" && built+=("$1.o") || echo "assembly failed: $1"; }
mkexe() { printf '%s\n' "$2" > "$1.s"; $AS "$1.s" -o "$1.o" && aarch64-linux-gnu-ld -static -o "$1" "$1.o" && built+=("$1") \
            || echo "assembly failed: $1"; }
FEATS=$'\n.data\nfeats: .quad 0'
FLAG=$'\n.data\nflag: .byte 0'

# v8.1 atomics: checked only in the compiler's outline-atomics helper form
mk helper     $'.text\nh: bti c\nadrp x16, flag\nldrb w16, [x16, :lo12:flag]\ncbz w16, 1f\ncasal w0, w1, [x2]\nret\n1: ret'"$FLAG"
mk helper0    $'.text\nh: adrp x17, flag\nldrb w17, [x17]\ncbz w17, 1f\nldaddal w0, w0, [x1]\nret\n1: ret\n.data\n.balign 4096\nflag: .byte 0'
mk inline     $'.text\nf: ldaddal w0, w0, [x1]\nret'
mk otherreg   $'.text\nh: adrp x0, flag\nldrb w0, [x0, :lo12:flag]\ncbz w0, 1f\ncasal w0, w1, [x2]\nret\n1: ret'"$FLAG"
mk mismatch   $'.text\nh: adrp x16, flag\nldrb w17, [x16, :lo12:flag]\ncbz w16, 1f\ncasal w0, w1, [x2]\nret\n1: ret'"$FLAG"
mk between    $'.text\nh: adrp x16, flag\nldrb w16, [x16, :lo12:flag]\ncbz w16, 1f\nnop\ncasal w0, w1, [x2]\nret\n1: ret'"$FLAG"
mk lse_skip   $'.text\nf: adrp x14, feats\nldr x14, [x14, :lo12:feats]\ntbz x14, #7, 1f\nldaddal w0, w0, [x1]\n1: ret'"$FEATS"

# other features: no skip rule; in a static file only the IFUNC rule
mk sve        $'.text\nf: ld1b {z0.b}, p0/z, [x1]\nret'
mk dot        $'.text\nf: sdot v0.4s, v1.16b, v2.16b\nret'
mk sve_skip   $'.text\nf: adrp x14, feats\nldr x14, [x14, :lo12:feats]\ntbz x14, #30, 1f\nld1b {z0.b}, p0/z, [x1]\n1: ret'"$FEATS"
IFUNC=$'.globl foo\n.type foo, %gnu_indirect_function\n.set foo, sel'
mkexe near    $'.text\n.globl _start\n_start: bl foo\nmov x8, #93\nsvc #0\nsel: adr x0, foo_sve\nret\n'"$IFUNC"$'\nfoo_sve: ld1b {z0.b}, p0/z, [x1]\nret'
mkexe far     $'.text\n.globl _start\n_start: bl foo\nmov x8, #93\nsvc #0\nsel: adr x0, foo_sve\nret\n'"$IFUNC"$'\n.skip 200000\nfoo_sve: ld1b {z0.b}, p0/z, [x1]\nret'
mkexe mixed   $'.text\n.globl _start\n_start: bl foo\nldaddal w0, w0, [x1]\nmov x8, #93\nsvc #0\nsel: adr x0, foo_sve\nret\n'"$IFUNC"$'\nfoo_sve: ld1b {z0.b}, p0/z, [x1]\nret'

# SME behind a feature test that skips forward (compiler-rt __arm_za_disable, LLVM 18's byte flag, glibc)
T=$'adrp x14, feats\nldr x14, [x14, :lo12:feats]\ntbz x14, #42, 1f'
mk za_ok        $'.text\nf: bti c\n'"$T"$'\nmrs x14, tpidr2_el0\ncbz x14, 1f\nsmstop za\n1: ret'"$FEATS"
mk za_zero      $'.text\nf: '"$T"$'\nzero {za}\n1: ret'"$FEATS"
mk za_byte      $'.text\nf: adrp x16, flag\nldrb w16, [x16, :lo12:flag]\ncbz w16, 1f\nsmstop za\n1: ret'"$FLAG"
mk za_bare      $'.text\nf: smstop za\nret'
mk za_tbnz      $'.text\nf: adrp x14, feats\nldr x14, [x14, :lo12:feats]\ntbnz x14, #42, 1f\nsmstop za\n1: ret'"$FEATS"
mk za_reg       $'.text\nf: adrp x14, feats\nldr x15, [x14, :lo12:feats]\ntbz x15, #42, 1f\nsmstop za\n1: ret'"$FEATS"
mk za_in_before $'.text\nf: cbz x0, 2f\n'"$T"$'\nnop\n2: smstop za\n1: ret'"$FEATS"
mk za_in_after  $'.text\nf: cbz x0, 2f\n'"$T"$'\nsmstart za\nsmstart za\n2: nop\n1: ret'"$FEATS"
mk za_in_back   $'.text\nf: cbz x0, 2f\n'"$T"$'\n3: smstop za\n2: cbnz x1, 3b\n1: ret'"$FEATS"
mk za_label     $'.text\nf: '"$T"$'\ng: smstop za\n1: ret'"$FEATS"
mk za_far       $'.text\nf: '"$T"$'\nsmstop za\n.rept 150\nnop\n.endr\n1: ret'"$FEATS"
mk mix_lse      $'.text\nf: '"$T"$'\nsmstop za\nldaddal w0, w0, [x1]\n1: ret'"$FEATS"      # the skip covers SME only
mk mix_sve      $'.text\nf: '"$T"$'\nsmstop za\nld1b {z0.b}, p0/z, [x1]\n1: ret'"$FEATS"

# SME behind "bl <f>; tbz w0, #0" (compiler-rt's abort helper calling __arm_sme_state)
CALLER=$'.text\nhelper: stp x29, x30, [sp, #-32]!\nbl state\ntbz w0, #0, 2f\nsmstop sm\n2: ldp x29, x30, [sp], #32\nret\n'
state() {  # state <first instruction> <what the skip lands on> <feature register>
  printf 'state: bti c\n%s\nmov x1, xzr\nadrp %s, feats\nldr %s, [%s, :lo12:feats]\ntbz %s, #42, 1f\n' "$1" "$3" "$3" "$3" "$3"
  printf 'orr x0, x0, #0xc000000000000000\nmrs x16, svcr\nbfxil x0, x16, #0, #2\nmrs x1, tpidr2_el0\n1: %s\nret\n' "$2"
}
mk sm_ok     "$CALLER$(state 'mov x0, xzr' 'ret' x16)$FEATS"
mk sm_nozero "$CALLER$(state 'mov x0, x2' 'ret' x16)$FEATS"           # x0 not set to 0 first
mk sm_noret  "$CALLER$(state 'mov x0, xzr' 'mov x0, #1' x16)$FEATS"   # the skip lands on code that sets x0
mk sm_nop    "$CALLER$(state 'mov x0, xzr' 'nop' x16)$FEATS"          # not straight on ret: refused (strict)
mk sm_x0     "$CALLER$(state 'mov x0, xzr' 'ret' x0)$FEATS"           # the feature test overwrites x0
mk sm_tbnz   "${CALLER/tbz w0/tbnz w0}$(state 'mov x0, xzr' 'ret' x16)$FEATS"

python3 -I "$S/10-cpu-check.py" out.tsv "${built[@]}" > checker.log 2>&1 || { cat checker.log; echo "FAIL: the checker itself failed"; exit 1; }
EXPECT="helper:ok helper0:ok za_ok:ok za_zero:ok za_byte:ok za_in_after:ok sm_ok:ok near:maybe(ifunc)
inline:CRASH otherreg:CRASH mismatch:CRASH between:CRASH lse_skip:CRASH sve:CRASH dot:CRASH sve_skip:CRASH
far:CRASH mixed:CRASH za_bare:CRASH za_tbnz:CRASH za_reg:CRASH za_in_before:CRASH za_in_back:CRASH za_label:CRASH
za_far:CRASH mix_lse:CRASH mix_sve:CRASH sm_nozero:CRASH sm_noret:CRASH sm_nop:CRASH sm_x0:CRASH sm_tbnz:CRASH"
n=0; bad=0
for e in $EXPECT; do
  name=${e%%:*} want=${e#*:}; [ "$want" = CRASH ] && want="LIKELY CRASH"
  got=$(awk -F'\t' -v a="$name.o" -v b="$name" '$1 == a || $1 == b { print $NF }' out.tsv)
  n=$((n + 1))
  case "$got" in
    "$want"*) [ "${1:-}" = -v ] && echo "  ok    $name: $got" ;;
    *) echo "  WRONG $name: got '${got:-nothing}', expected '$want'"; bad=$((bad + 1)) ;;
  esac
done
if [ "$bad" -eq 0 ] && [ "${#built[@]}" -eq "$n" ]; then
  echo "ARMv8.0 check self-test: all $n cases as expected"
else
  echo "FAIL: ARMv8.0 check self-test: $bad of $n cases wrong (${#built[@]} built)"; exit 1
fi
