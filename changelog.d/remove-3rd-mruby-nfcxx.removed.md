- Remove the `3rd/mruby` and `3rd/mgem-list` submodules along with
  `build_config.rb` and `cmake/build-mruby.cmake`, making `3rd/nfcxx`'s `mrbbc`
  runtime the default for desktop and Wio builds.
- The default desktop build runs RPG Maker 2000/2003 games only; RPG Maker XP
  needs `-DRPGMAKER_MRBBC_XP=ON`. VX, VX Ace, MV, MZ, WOLF RPG Editor and
  Ren'Py games no longer run on the desktop build.
