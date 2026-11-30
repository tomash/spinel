# Handover: bigdecimal reland (#12909) — verification, speedups, compiler bug

Not for merge: drop this commit before opening a PR. Written 2026-11-30.

## Branches

- `bigdecimal-fast-2` (d30c4467c): revert of the revert of #12909, plus the
  32-bit-safe division window and the `bigdecimal_math` split in four.
- `bigdecimal-speedups` (this branch) = `bigdecimal-fast-2` + one commit
  (b1419036b) making gamma/lgamma, multiplication and long division faster.
  Another agent has uncommitted work on `bigdecimal-fast-2` (a Float precision
  estimate in `__spouge_sum` and a per-precision `BigMath.PI` cache). Its
  estimate and this branch's `__log10_f` do the same job: keep one. The PI
  cache stacks on top of this branch.

## Why #12909 was reverted (matz, c85c53d27)

1. 32-bit lane: `integer overflow in *` in `bigdecimal_basic` and `bigdecimal_math`.
2. `bigdecimal_math` over the 10 s CPU limit on the promote lane and macOS.

## Verification of bigdecimal-fast-2 (this machine: 16 cores, Manjaro)

32-bit: spinel built with `make CC="clang -m32" SQLITE3_AVAILABLE=no all`
(see "Build notes"), tests at `OPT=-O0` as CI runs them.

- 32-bit: 16/16 pass (`bigdecimal_huge` is `# spinel: int64`, skipped by CI;
  run by hand it fails only on exponents past 2^31, as expected).
- Control: with the package from before d30c4467c, `basic` and `math` fail on
  32-bit with exactly CI's `integer overflow in * (RangeError)`. So reason 1 is
  fixed, and the tests catch it.
- Review of the fix: `__mul_mag` works digit by digit; only division packed
  words. With `DIV_PACK = 8` on 32-bit every intermediate stays below 10^9 <
  2^31, and the estimate from a 7-digit `blead` is off by at most one, which
  the correction loops handle.
- 64-bit: 17/17 pass under raise and wrap. Under promote,
  `bigdecimal_math_special` **timed out**: reason 2 was not fixed by the split.

| `math_special`, -O0 | raise | promote |
|---|---|---|
| bigdecimal-fast-2 | 6.17 s | 34.7 s |
| bigdecimal-speedups | **0.37 s** | **1.92 s** |

32-bit: 32.8 s (measured by the other agent) → 0.36 s.

Single calls at d30c4467c under promote: `lgamma(-1.5, 15)` 10.9 s,
`lgamma(-2.5, 15)` 10.8 s, `gamma(-1.5, 15)` 4.3 s. erf/erfc take milliseconds.

## The speedups (b1419036b), one step at a time (promote, -O0)

| step | promote |
|---|---|
| start | 34.7 s |
| Float log10 estimate in `__spouge_sum` (was a BigDecimal log per term, ~78 terms) | 2.87 s |
| Spouge term as `(a-k)**(k-1) * sqrt(a-k) / (x+k)`: the divisor is a few digits, short-path division | 2.67 s |
| `__mul_mag`: column sums, carry once at the end (columns < 81·n, safe on 32-bit) | 2.15 s |
| `__divmod_mag`: remainder in place in a padded dividend, no per-digit window shift | 1.92 s |

After: the whole package suite passes in raise, wrap and promote (64-bit) and
on 32-bit, and every output still matches its `.expected`. Other tests under
promote: `math_hyperbolic` 0.34 → 0.28 s, `power` 0.25 → 0.20 s, `math_trig`
0.16 → 0.14 s.

What's left (profile of promote `math_special`): ~50% in `sp_box_int`, since
every Integer op in the digit loops is boxed under promote. Next lever:
base-10^9 words instead of base-10 digits (big rewrite), or compiler range
inference proving the digit loops stay in range (compiler work, not package).
Not changed: `lgamma`'s reflection retry at 1.5× precision; it's the gem's
logic and changing it risks digit-exact agreement with CRuby.

## Compiler bug: exponential codegen — filed as matz/spinel#13072

Master's restored (pre-#12909) package: `require "bigdecimal"; p
BigDecimal("1.5")` takes ~35 s here (>500 s on a loaded 2-core box), 34.8 s
in codegen of `BigDecimal#__quotient`. Same on upstream master 6889589b6:
not a recent compiler regression. It started with package commit 4df8284c0
(`ix = ix > EXP_MAX / 4 ? EXP_MAX / 4 : ix + 16` and
`ix = EXP_MAX / 4 if ix > EXP_MAX / 4`): `__quotient` 1.8 ms → 35.7 s.

Minimal repro (8 terms: 21.8 s; 7: 2.8 s; each `+` ×10 codegen time):

```ruby
class N
  def >(other) = false
end
def f(x) = x > 1 + 2 + 3 + 4 + 5 + 6 + 7 + 8
p f(0)
p f(N.new)
```

Mechanism: poly receiver + user-defined operator → `emit_poly_builtin_default`
→ `an_builtin_answer`, which sets `an_builtin_only`; `infer_memo_usable()`
is then false, so the argument is re-inferred uncached at every level
(`cplan_resolve` → `cplan_nil_scalar_reach` → `nullable_int_value` →
`infer_type` …).

The #12909 package does **not** hit it: there `ix` infers as `int` (the typed
digit arrays make `precision` an Integer). `__quotient` codegen is 3.5 ms
(merge-base compiler) / 5.1 ms (master). So no package workaround is needed
for the reland; a full two-line build there is ~6.7 s, mostly the C compile.

How it was reduced: `bin/spinel-reduce` with an oracle that required "still
in codegen after N s" AND "compiles cleanly with `EXP_MAX` as a literal" (an
oracle on timing alone drifted to invalid programs), 1087 → 135 → 57 lines,
then by hand.

## Build notes

- Arch/Manjaro 32-bit: needs `lib32-glibc lib32-gcc-libs lib32-libxcrypt`.
  With `lib32-sqlite` installed, `make CC="clang -m32"` fails in
  `packages/sqlite3/build/cext` ("native recorder imports require a
  little-endian ELF64 or Mach-O64 object"). CI's runner has no i386 sqlite, so
  the probe skips it there. Pass `SQLITE3_AVAILABLE=no`. (Upstream could skip
  the sqlite3 cext when `SPINEL_INT_BITS=32`, as it does for ffi.)
- Single package tests: `make CC=... OPT=-O0 [SPINEL_INT_OVERFLOW=promote]
  build/test-results/pkg.bigdecimal.<name>.ok`.
- Per-phase compile timing: `bin/spinel -c --timing file.rb -o out.c`
  (prints `cg_method=` per method).
