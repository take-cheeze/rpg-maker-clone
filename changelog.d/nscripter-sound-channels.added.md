- NScripter sound channels are separate: `dwave`, `dwaveload`, `dwaveplay`,
  `dwavestop`, `chvol` and `voicevol` work on the channel they name, volumes
  change what already plays, and Lua's `NSOggVolume`, `NSOggFade` and
  `NSOggIsPlaying` work.
