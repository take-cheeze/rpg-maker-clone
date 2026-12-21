- **Wio Terminal (mrbbc):** Bump `3rd/nfcxx` for `RECV_GUARD_TABLE` under
  `--strip-symtab`/`--sym-names` (`nfcxx#2836`) and `bits_each` under
  `MRBBC_RC=1` without tracing GC (`nfcxx#2840`). Pass `--native-owners` and
  drop three stale entries from `app/wio/qspi_xip_hot.txt` (`mrb_m1294_r`,
  `mrb_m2658_r`, `mrbbc_setconst_i`), plus add optional `MRBBC_RT_EXTRA` for
  runtime-flag experiments (`8,677` direct static sends, `442,012 B` FLASH,
  `27,868 B` RAM, `1,266,772 B` QSPI).
