- The browser build can run on nfcxx's mrbbc runtime instead of the mruby VM
  (`emcmake cmake -DRPGMAKER_MRBBC=ON`), WOLF RPG Editor and Ren'Py included:
  their fibers switch with JSPI, and a browser without it loads a second build
  (`-DRPGMAKER_MRBBC_FIBERS=asyncify`) from `asyncify/`. RPG Maker XP / VX are
  not in it yet; the deployed page stays on the VM.
