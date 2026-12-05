- The title screen reads its launcher flags (preview map, battle troop, the
  debug-tool flags, HideTitle, any save) straight from the engine instead of
  wrapping each read in a rescue, which trims the Wio firmware.
