- **Wio Terminal (mrbbc):** Add opt-in `WIO_RC=1` in
  `scripts/wio/mrbbc_mruby.bash` to build with reference counting and no
  tracing GC (`-DMRBBC_RC=1 -DMRBBC_RC_DEFERRED=1 -DMRBBC_RC_CYCLES=1
  -DMRBBC_GC_CONSERVATIVE=0` and `--rc-heap-counts`), pinning the mode in the
  staged `mrbrt.h`.
