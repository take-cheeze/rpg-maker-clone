- The browser build can run on nfcxx's mrbbc runtime instead of the mruby VM
  (`emcmake cmake -DRPGMAKER_MRBBC=ON`), every engine included: WOLF RPG
  Editor's and Ren'Py's fibers switch with JSPI, and a browser without it
  loads a second build (`-DRPGMAKER_MRBBC_FIBERS=asyncify`) from `asyncify/`;
  an RPG Maker XP / VX game's scripts are compiled as they load by
  `xp-tools.js`, which the page fetches for such a game. The deployed page
  stays on the VM for now.
