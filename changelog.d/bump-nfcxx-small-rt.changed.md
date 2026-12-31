- Bump `3rd/nfcxx` to `8d9e9500e` (from `1c75602c0`), pulling in `mrbbc` /
  `mrbrt` updates including gating `iv_poison` under `IVL_DIRECT_OK` and
  `dyn_sends`/`kw_shape_cache`/`dyn_attr_cells`/`core_own_op`/`object_op_def`/
  `scope_memo` caches under `MRBBC_SMALL_SYMBOLS` (`nfcxx#3345`, `nfcxx#3358`),
  guarding `ractor_*` helpers under `!WORKERS_ON` / `MRBBC_SMALL_SYMBOLS`
  (`nfcxx#3347`), fixing the GCC 15 `-Werror=free-nonheap-object` false
  positive in `emit_str_word` (`nfcxx#3361`), `Set#each` fast path and
  `iter_slow` split (`nfcxx#3338`), `gc_alloc_dirty` in container constructors
  (`nfcxx#3343`), tiny-string inline allocation/copy (`nfcxx#3348`), cached
  `Set` ivar symbol fast paths (`nfcxx#3349`), closed-world `String#==`/`!=`
  fast path (`nfcxx#3350`), type flow behind a computed-send guard
  (`nfcxx#3340`), in-place packed string reads (`nfcxx#3339`), and rare-marked
  slow arms (`nfcxx#3353`).
