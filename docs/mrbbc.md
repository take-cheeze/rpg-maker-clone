# mrbbc migration

The native bridge check compiles Ruby with `bc2cpp --backend=mrbbc`, emits native
code through QBE and links the unchanged LCF codec, RGSS Profiler and StringIO sources.
It compiles the complete `mruby-lcf/mrblib/lcf.rb`, including real record/table
construction, dense and sparse iteration, CP932 fields and byte-exact serialization.
Event and move-command checks cover signed parameters, event indexing and command caching.
The check loads mruby's core `Enumerable` module (excluding `#hash`/`#sort`), the enumerator gem's Enumerable extensions, `StopIteration` class and
the complete StringIO Ruby source. It checks line iteration, open cleanup,
nonblocking IO, fiber identity across resumes and GC, and hosted file mapping:

```sh
bash 3rd/nfcxx/scripts/setup-mrbbc.sh
bash 3rd/nfcxx/scripts/setup-qbe.sh
bundle exec ruby scripts/mrbbc/engine_check.rb
```

Initialize `3rd/nfcxx`, `3rd/uni-algo`, `3rd/mruby-stringio`, `3rd/mruby`, and nfcxx's `3rd/qbe` and
`3rd/mruby-onig-regexp` submodules first. The check needs a native C11/C++17 compiler
and make, plus libuv development files and pkg-config. It tests 8-, 4- and 16-byte values under GC stress; `MRBBC_VALUES=8`
selects one layout. Four-byte values on a 64-bit host do not validate a 32-bit target.

This is the native bridge stage of the migration. Full game lowering, graphics
bindings and cross-target code generation are not integrated yet; shipped builds
still use the C++ backend.

The bridge loads mruby’s Enumerator cursor methods for explicitly wrapped
iterators, including lazy `next`, `peek`, `feed`, and `rewind`. The remaining
Enumerator and Enumerable methods are outside the check. Blockless StringIO
iteration still collects lines eagerly through mrbbc’s `to_enum` fallback.
Builtin Array/Hash ancestry is not changed by this harness.
`Kernel#loop` returns the result carried by `StopIteration`, including subclasses
and re-raised exceptions. Breaks, nonlocal returns and other exceptions keep their
normal control flow.

The bridge forwards blocks through runtime method names to native LCF iterators
and checks keyword splats and block-form `instance_eval` through StringIO.

## Presym table and native unit tests

mrbbc builds name the natives' `MRB_SYM` symbols from `include/mrbbc/nfcx_presym.h`, which nfcxx's `mruby_compat`
finds on the include path. A native source that adds a symbol needs `ruby scripts/mrbbc/gen_presym.rb`;
`scripts/mrbbc/presym_check.rb` fails until the committed header matches.

`scripts/mrbbc/compat/run_engine_units.sh` (profiler, CP932 codec) and `run_rgss_audio.sh` (RGSS::Audio's ROM table)
compile the native sources against `mruby_compat` and run them. `sdl_backends/run_sdl_backends.sh` runs the SDL audio,
window/input and VOICEVOX TTS backends for real; it needs SDL2, SDL2_mixer, Xvfb and xdotool and is not run in CI.
