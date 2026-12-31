- Skip `mrbbc_core_arity.inc` on Wio Terminal (`-DMRBBC_NO_CORE_ARITY=1` in
  `scripts/wio/mrbbc_mruby.bash`, opt out with `WIO_CORE_ARITY=1`) to save
  internal flash; bad builtin arity raises `NotImplementedError` instead of
  `ArgumentError`.
