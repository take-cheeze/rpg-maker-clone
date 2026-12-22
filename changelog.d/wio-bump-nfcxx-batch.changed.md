- **Wio Terminal (mrbbc):** Bump `3rd/nfcxx` to `4b6962f62` (includes
  `nfcxx#2865` `core_freeze_ok`, `nfcxx#2870` `Object.include` const facts,
  `nfcxx#2873` base-class self-sends & `OP_GETMCNST` superclasses, and
  `nfcxx#2880` `iter_inline` with `native_owners`), and drop 3 stale entries
  from `app/wio/qspi_xip_hot.txt` (`_ZL12mrb_get_args*`,
  `_ZL14nfcx_data_slot*`, `mrb_symbol_value.*`). Direct static sends
  `8,703 → 10,005`, `mrbbc_find_and_call_nb4` `4,253 → 2,979`,
  `mrbbc_find_and_call_guard` `5,409 → 6,009`, `mrbbc_it_begin` `41 → 295`.
