- **Ren'Py** pacing, audio and transition gaps: `{w}`/`{p}` and typewriter
  text on the NVL page and for `centered`, NVL menus, `nvl show/hide`
  transitions and `config.adv_nvl_transition`, `pause ... hard`,
  `renpy.pause`/`renpy.transition` inside `python:` blocks, menu captions that
  finish typing before a pick; music playlists, `queue music`,
  `stop ... fadeout`, looping sounds, `voice`/`voice sustain`,
  `renpy.music.*`/`renpy.sound.play` and `config.main_menu_music`;
  `ComposeTransition` with a wipe or move, nested `MultipleTransition` and
  `AlphaDissolve` with its control as a mask. Covered by
  `scripts/renpy/testbed_check.rb` and the sample game's boot check.
