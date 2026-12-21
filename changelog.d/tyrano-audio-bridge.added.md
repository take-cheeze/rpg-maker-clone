- **Tyrano (mvjs)**: add a minimal Howl/Howler bridge that queues audio ops
  (`bgm_play`/`bgm_fade`/`bgm_volume`/`bgm_stop`, `se_play`/`se_stop`) for
  `RGSS::Audio` and drain them each frame (`Tyrano#pump_audio`), so
  `[playbgm]`/`[playse]`/stop tags play through the engine's audio layer.
