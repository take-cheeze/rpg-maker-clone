- **Wio Terminal (mrbbc):** Bump `3rd/nfcxx` to `5d0129974` (includes
  `nfcxx#2851` `sym_iv_fn` fix and `nfcxx#2858` `sym_static_name` in
  `mrbbc_visibility*`/`mrbbc_defined`), switch `scripts/wio/mrbbc_mruby.bash`
  from `--strip-symtab` to `--no-sym-names` (re-enabling `--def-rows3` with
  `mrbbc_defn = 0 B` and `mrbbc_gnames = 340 B`), keep `--sym-map` ahead of
  IR `mrbbc_symtab` in `scripts/wio/mrbbc_names.rb`, and drop the stale
  `mrb_m2657_r` entry from `app/wio/qspi_xip_hot.txt` (`1,262,692 B` QSPI,
  **−38,208 B**; `8,703` direct static sends).
