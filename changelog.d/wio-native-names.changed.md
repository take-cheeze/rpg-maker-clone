- **Wio `mrbbc` build** (`scripts/wio/mrbbc_mruby.bash`) now passes
  `--native-names` and `--type-flow-in={RPG2k,RPG2k3,Game,LCF}` (matching
  `scripts/mrbbc/desktop.rb`) so `type_flow_prepare` runs on Wio instead of
  exiting with `"natives of unknown calls"`. Opt out with `WIO_TYPE_FLOW=0`.
