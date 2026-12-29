- **3rd/nfcxx** updated to `4ca98f88c` to pull in `BY_NAME_KEPT` dispatch trimming
  (`nfcxx#3207`, −422 B `.text`), `nb4` static resolution (`nfcxx#3219`, −106
  sites), recursive `method_cannot_unwind` widening (`nfcxx#3220`), expanded
  flat-slot ivars (`nfcxx#3221`), compact `RECV_GUARD_TABLE` with hot-first
  indexing (`nfcxx#3222`, −2,070 B guard data), default `--ivar-slot-hints`
  (`nfcxx#3229`), `MRBBC_NO_WORLD_IMAGE` (`nfcxx#3231`, −14.2 KiB on
  Cortex-M4), `MRBBC_NO_WORLD_DUMP` (`nfcxx#3237`, −5.4 KiB on Cortex-M4), and
  compact `mrbbc_garms` parsing in `scripts/mrbbc-used-builtins.rb`
  (`nfcxx#3249`).
- **Desktop/wasm `mrbbc` lowering** (`scripts/mrbbc/desktop.rb`) passes
  `--no-closed-consts` and `--no-const-final` until desktop/wasm carry a
  `--closed-host`/`--closed-native` manifest (Wio keeps both enabled
  explicitly).
- **RGSS z-order cache** (`mruby-rgss/src/lib.cxx`) stores `_zobjs` as a module
  ivar on `RGSS` instead of a reassigned constant, fixing Wio's
  `FrozenError: can't redefine constant RGSS::_zobjs: constants are final`.
