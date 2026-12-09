- **Ren'Py voice channel and playlist state**: `voice` plays on its own BGS
  channel for the file's length (WAV, Ogg Vorbis, Opus), with
  `config.voice_filename_format`, `renpy.music.play(channel="voice")` and
  `Character(voice_tag=)` muting through `persistent._voice_mute`. Rollback
  and save slots restore the music playlist, its current track, the loop
  flag and the queued tracks.
