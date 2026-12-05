- **RPG Maker U2U demo projects load**: `game.rmu2uproject` detection plus a new
  `mruby-rpgu2u` data layer parses `data/MapInfos.json`, `data/System.json`,
  `data/P2dMap*.json` (part tree, double-encoded ground layers) and tileset
  `settings.json`, and walks the start map. Events are empty in the demo, so
  gameplay is map exploration only for now. Covered by
  `scripts/rpgu2u/testbed_check.rb`.
