- With `-DRPGMAKER_MRBBC=ON`, CTest's `mruby_test` runs every gem's unit tests
  compiled by mrbbc instead of the mruby VM's `rake test`
  (`scripts/mrbbc/gem_test.rb`), and the desktop mrbbc CI job runs them.
