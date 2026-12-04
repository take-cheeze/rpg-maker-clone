# mrbbc migration

The native bridge check compiles Ruby with `bc2cpp --backend=mrbbc`, emits native
code through QBE and links the unchanged LCF codec, RGSS Profiler and StringIO sources.
It also compiles the BER, string-pool and row-iteration methods selected from
`mruby-lcf/mrblib/lcf.rb`, plus the sparse row index. Row fixtures supply the records.
StringIO pushback uses the existing Ruby `ungetc` and LCF `ungetbyte` methods.
It checks file paths and LCF mapping callbacks through hosted I/O, and loads
mruby's `StopIteration` class and result accessor:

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

Enumerator objects, `Kernel#loop` termination by `StopIteration`, and exception
result preservation across re-raises are not integrated.
