- **SL6806**: `SL6806_MRBBC=1 scripts/sl6806/build.bash` builds the firmware on
  nfcxx's mrbbc engine library instead of the mruby VM; CI's `sl6806-mrbbc` job
  builds it without `3rd/mruby`.
