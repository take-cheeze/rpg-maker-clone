# mrbbc Wio size gap vs the C++ backend

The Wio mrbbc firmware and the C++ (bc2cpp) firmware link the same game world.
The measured sizes below are what they cost; the gap is what closing it needs.

Measured on `master` after PR #3864 (2026-12-14), both builds passing their
own checks (`scripts/wio/build.bash`, mrbbc with `WIO_MRBBC=1`):

| Region | C++ | mrbbc | Δ |
|---|---:|---:|---:|
| QSPI | 892,760 | 1,400,500 | +507,740 |
| Internal FLASH | 415,704 | 452,096 | +36,392 |
| Static RAM | 35,716 | 32,716 | −3,000 |

Linked-image census (`arm-none-eabi-nm -C -S`, by symbol class):

| Class | mrbbc | C++ | Δ |
|---|---:|---:|---:|
| World Ruby code / bc2cpp codegen | 1,066,144 | 319,913 | +746,231 |
| Runtime / mruby core | 114,515 | 50,783 | +63,732 |
| Data/BSS | 117,035 | 56,555 | +60,480 |
| libstdc++ | 58,504 | 36,464 | +22,040 |
| Natives/fw/libc | 400,815 | 847,858 | −447,043 |

## Why the world code is bigger

The mrbbc world is 4,047 functions (mean 263 B, median 128 B). Per function:

- A zero-call method costs ~22 B median (frame setup, `gc_leave`).
- Each generic send (`mrbbc_find_and_call_nb` + argument marshaling + the
  trailing unwind check) costs ~70–90 B at the site. 11,238 of 16,458 sends
  are generic; 5,220 bind direct.
- 7,620 unwind checks, 1,934 `method_enter_bind`, 1,291 `method_frame`.
- Metadata the C++ build does not carry: `defi`/`defn` tables 15,637 +
  15,636 B, `symtab` 14,172 B, `litnames` 4,556 B, `mrbbc_user_call_kw.tbl`
  15,640 B.

The C++ backend binds most sends statically (median function 18 B). The
lowering binds a send direct only under a proof (`direct_target_under`,
`recv_direct_prepare` in nfcxx's `mrb_lower.cpp`): the receiver's class must
be known on every path, the name must resolve to exactly one method, and
not have a block, keywords, a splat, or a visibility keyword in the program.
`--report-facts` on the Wio world: 78.3% of 17,860 send sites have receiver
fact `none`; all 504 `new` receivers are `none` in that report.

## Flag variants already measured (do not re-try)

`world.c` compiled with the build's clang `-Oz` + merge/outliner flags:

| Variant | Text Δ | BSS Δ |
|---|---:|---:|
| Current flags (baseline) | 1,241,446 | 0 |
| Inline caches on (`--no-ic` off, inlines on) | +840,172 | +1,213,728 |
| `RT_DIRECT` + `ENTER_INLINE` on | +96,390 | 0 |
| No prune (`WIO_MRBBC_PRUNE=0`) | +56,218 | 0 |
| gcc `-Os` instead of clang `-Oz` | +542,000 | — |
| `--without-unused-gems` | 0 (identical IR) | 0 |
| `--direct-static-sends` | 0 (already the default) | 0 |

The runtime compile is brake-equal: gcc `-Os` and clang `-Oz` both give
~218.8 KB text for `mrbrt.c` under the build's `RT_FLAGS`.

## What remains

1. **Smaller calls (in flight) and multi-arm dispatch.** The facts prove
   5,079 of 17,860 receivers (28.4%) — nested constants (`LCF::Array1D`,
   `Game::Party` through module bases), lexical reads in any scope, and
   subclass joins (nfcxx `mrbbc-receiver-facts`). Exact-class facts from
   `Class#new` results (233 sends on this world) bind along the class chain
   including prepends/includes (`chain_method_on`), but every target there
   is a native or an accessor, so binds stay at 2,228. Disabling the
   visibility gate alone adds 2 binds. The remaining dispatch blockers are
   `unique_method_on`'s single-definition rule (sibling classes define the
   same names — `save_put` alone has 284 proven sends) and native names
   (`read`); bc2cpp binds these with per-class arms (`colo`). The bigger
   measured win is the calling shape itself — passing the caller's
   registers as the argument vector instead of copying to a slot, the
   pending-exit flag returned from calls, packed argc/kw — worth ~156 KB
   of QSPI in nfcxx #2600.
2. **Dominance-based unwind-check elision.** ~332 checks are redundant even
   naively; sound elision needs every predecessor to have checked with no
   intervening call. Worth ≤15 KB; needs the dominator tree.
3. **Metadata encoding.** `defn[]` is a pointer table into `symtab` strings;
   16-bit indexes would halve it (~7.8 KB). The 650 name-only dispatch slots
   cost 4 B each in the union table (~2.6 KB) — already minimal.

Also measured and ruled out: the visibility gate (`g_visibility_used`) —
removing it adds 2 binds on the Wio world, so a per-method visibility scan
is not the lever. Direct binds must stay refused in class bodies and
blocks, which run while their class is being defined (a later def does
not exist yet at an earlier call; `rterr/cls_before_def`), through
reopened classes (their methods appear over time;
`direct_reopen_order`), and for names an accessor also defines
(`attr_reader` replaced by an explicit def later; `obj_stack`).

Item 1 is nfcxx lowering work (a PR there, then a pin bump here); item 2
lives in the same lowering. The build's flag set in
`scripts/wio/mrbbc_mruby.bash` is already the measured optimum among the
variants above.
