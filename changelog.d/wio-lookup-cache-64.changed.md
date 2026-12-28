- **Wio Terminal:** Default `MRBBC_LOOKUP_CACHE` to 64 instead of 128 in
  `scripts/wio/mrbbc_mruby.bash` (`WIO_LOOKUP_CACHE` still overrides it),
  saving 1,536 B of static `.bss` (`meth_cache` drops from 3,072 B to
  1,536 B).
