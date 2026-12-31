- **Runtime (mrbbc):** Bump `3rd/nfcxx` from `0033f1acd` to `8b36e1697`
  (`nfcxx#3313`, `nfcxx#3314`, `nfcxx#3316`, and related `mrbbc`/`mrbrt`
  changes): inline class accessors to flat `MObj` slot access and inline the
  `guard_run` fast path (`#3313`), per-method reopen tracking allowing direct
  binding for first-body defs on reopened classes (`#3314`), `PROVEN_ARM` for
  non-accessor methods in `guard_table_mode()` (`#3316`), `MRBBC_THREADS` /
  `ThreadRactor` / `--thread-state` (`#3302`), direct `pathb-cg --obj`
  assembly (`#3309`), `DYN_SEND_CACHE` and runtime dispatch/arg-count/ensure
  fixes (`#3308`, `#3317`, `#3325`), `pathb-cg` and `ENTER_INLINE` codegen
  optimizations (`#3319`, `#3321`), and `nfcast-rb` OSR `FRAME_DEAD` skipping
  (`#3320`).
