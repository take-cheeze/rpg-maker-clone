- The mrbbc desktop build (`-DRPGMAKER_MRBBC=ON`) also runs **RPG Maker U2U**
  projects. CI boots a committed U2U project on both builds
  (`scripts/rpgu2u/boot_check.bash`) and runs mruby-rpgu2u's unit tests
  compiled by mrbbc (`scripts/rpgu2u/mrbbc_unit_check.bash`).
