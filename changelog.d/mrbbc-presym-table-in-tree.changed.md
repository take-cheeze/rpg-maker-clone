- mrbbc builds take their presym table from `scripts/mrbbc/include/nfcx_presym.h` (regenerated with
  `scripts/mrbbc/gen_presym.rb`, kept current by a `ruby-checks` step) once `3rd/nfcxx` stops shipping its own, so a new
  `MRB_SYM` in a native source no longer needs an nfcxx change. The native engine-unit tests that compile against
  nfcxx's `mruby_compat` moved here too (`scripts/mrbbc/compat/`); the profiler, codec and RGSS::Audio units run in the
  mrbbc workflow.
