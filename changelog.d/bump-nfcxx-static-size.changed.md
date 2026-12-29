- **3rd/nfcxx** updated to `1db3e87b6` to pull in `BY_NAME_KEPT` dispatch trimming
  (`nfcxx#3207`, −422 B `.text`), `nb4` static resolution (`nfcxx#3219`, −106
  sites), recursive `method_cannot_unwind` widening (`nfcxx#3220`), expanded
  flat-slot ivars (`nfcxx#3221`), compact `RECV_GUARD_TABLE` with hot-first
  indexing (`nfcxx#3222`, −2,070 B guard data), default `--ivar-slot-hints`
  (`nfcxx#3229`), and `MRBBC_NO_WORLD_DUMP` (`nfcxx#3237`, −5.4 KiB on
  Cortex-M4).
