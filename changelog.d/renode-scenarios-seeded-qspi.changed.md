- The Wio Renode runs stop once the game is done, and the device scenarios start from a QSPI cache one boot filled
  (`scripts/wio/renode_scenarios.rb`), which takes the scenario step from about 320 to 200 seconds on four cores.
