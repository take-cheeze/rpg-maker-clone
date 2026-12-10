#!/usr/bin/env bash

# Boot the built engine on the committed Ren'Py sample bed and confirm it
# reaches the first dialogue line headlessly.
#
# Why this exists: the Ren'Py runtime shell (mruby-renpy/mrblib/runtime.rb)
# only runs inside the built engine, and the parser checks
# (scripts/renpy/testbed_check.rb, mruby-renpy/test/renpy_test.rb) load the
# parser source under *CRuby*. That cannot see mruby/CRuby divergence in the
# runtime shell, so this boots the real binary on data/renpy-sample with
# --renpy_start (skips the title menu into `start`) and asserts the start
# scene and the first dialogue line are both logged.
#
# With RENPY_MODE=choice it instead passes --renpy_choice_test (tap confirm
# through dialogue, pick the second menu entry) and asserts the probe
# reports playing out the right branch as [RENPY-CHOICE-PLAY].
#
# With RENPY_MODE=rpyc (bed scripts/renpy/fixtures/rpyc) the script exists
# only as compiled .rpyc files: they must load and reach the first line.
#
# Usage: [RENPY_MODE=play|choice|refusal|continue|rpyc] \
#   ./scripts/renpy/boot_check.bash [server_num] [bed]
#   server_num  xvfb-run --server-num to use (default 116, 117 for the choice
#               mode in CI; see the reserved numbers note in CMakeLists.txt:
#               exe_open=99, render_probe=98, audio_probe=97, error_dump=96,
#               MV smokes=100..108, rpg2k boot=109, MZ=111,
#               rpgxp boot=112..115, alloc=122, RGSSAD=120, so 116/117 are
#               free; refusal/continue/rpyc use 118/119/124).

set -u
SERVER_NUM="${1:-116}"
BED="${2:-data/renpy-sample}"
BIN="${BIN:-./build/rpg_maker_clone}"
MODE="${RENPY_MODE:-play}"
# The choice probe plays the whole sample up to its menu, so it gets the
# longer limit; every run lasts its full limit.
TIMEOUT_MS=6000
[ "$MODE" = "choice" ] && TIMEOUT_MS=15000

if [ ! -d "$BED/game" ]; then
  echo "boot_check: no bed at $BED; skipping"
  exit 0
fi
if [ ! -x "$BIN" ]; then
  echo "boot_check: no built binary at $BIN; build first"
  exit 1
fi

run_engine() {
  RC=0
  OUT="$(xvfb-run --server-num="$SERVER_NUM" \
    "--server-args=-screen 0 640x480x24" \
    "$BIN" --test_play "$@" --timeout_ms="$TIMEOUT_MS" \
    --game_dir "$BED" 2>&1)" || RC=$?
  echo "$OUT" | grep -E 'RENPY-SCENE|RENPY-DIALOGUE|RENPY-CHOICE|RENPY-SCRIPT|RENPY-BG|RENPY-SHOW|RENPY-AT|RENPY-ATL|RENPY-WRAP|RENPY-OVERFLOW|RENPY-HIDE|RENPY-WITH|RENPY-MOVE|RENPY-SAVE|RENPY-CONTINUE|RENPY-LOAD|RENPY-SLOTS|RENPY-RESTORE|RENPY-NVL|RENPY-IF|RENPY-WHILE|RENPY-VAR|RENPY-PY|RENPY-PERSISTENT|RENPY-SPEAKER|RENPY-SCREEN|RENPY-PAUSE|RENPY-WINDOW|RENPY-TEXT|RENPY-IMAGE|RENPY-LABEL|RENPY-CALL|RENPY-MENU|RENPY-SIDE|RENPY-CPS|RENPY-INPUT|RENPY-WHEEL|RENPY-STYLE|RENPY-AUDIO|RENPY-ATTR|RENPY-ANIM|RENPY-PREFS|RENPY-LAYER|RENPY-JUMP|RENPY-CTC|RENPY-CONFIRM|RENPY-NATIVE' || true
}

if [ "$MODE" = "continue" ]; then
  # Two passes: a play pass writes the save slot (each say saves), then a
  # Continue pass must restore it. The bed's save/ is gitignored.
  rm -rf "$BED/save"
  run_engine --renpy_start
  echo "$OUT" | grep -q '\[RENPY-SAVE\] slot=1 pc=' || { echo "boot_check: play pass wrote no save; full output:"; echo "$OUT"; exit 1; }
  run_engine --renpy_continue_test
  echo "$OUT" | grep -q '\[RENPY-CONTINUE\] slot=1 pc=' || { echo "boot_check: Continue read no save; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-RESTORE\] pc=' || { echo "boot_check: state not restored; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-AT\] eileen default 628,688' || { echo "boot_check: sprite position not restored; full output:"; echo "$OUT"; exit 1; }
  # The bed's `default`s are saved and restored; its `define`s are not.
  defaults=$(cat "$BED"/game/*.rpy | grep -c '^default ')
  echo "$OUT" | grep -q "\[RENPY-RESTORE\] pc=.* vars=$defaults\$" || { echo "boot_check: store not restored ($defaults defaults); full output:"; echo "$OUT"; exit 1; }
  rm -rf "$BED/save"
  echo "boot_check: ok ($MODE)"
  exit 0
fi

if [ "$MODE" = "choice" ]; then
  run_engine --renpy_choice_test
elif [ "$MODE" = "refusal" ]; then
  run_engine --renpy_start
else
  run_engine --renpy_start
fi

if [ "$MODE" = "refusal" ]; then
  # A compiled-only tree is refused at boot: the refusal logs and the run
  # ends non-zero, so it can never be mistaken for a game that started.
  echo "$OUT" | grep -q 'refusing to run a compiled-only tree' || { echo "boot_check: no refusal line; full output:"; echo "$OUT"; exit 1; }
  [ "$RC" -ne 0 ] || { echo "boot_check: refused tree exited 0; full output:"; echo "$OUT"; exit 1; }
elif [ "$MODE" = "rpyc" ]; then
  echo "$OUT" | grep -q 'game/script.rpyc: compiled script loaded' || { echo "boot_check: script.rpyc not loaded; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-BG\] bg room -> game/bg.png' || { echo "boot_check: compiled image statement not drawn; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-DIALOGUE\] Eileen: Compiled hello.' || { echo "boot_check: compiled dialogue missing; full output:"; echo "$OUT"; exit 1; }
elif [ "$MODE" = "choice" ]; then
  echo "$OUT" | grep -q '\[RENPY-CHOICE-PLAY\] picked="Go right"' || { echo "boot_check: second choice not picked; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q 'dialogue="Eileen: You went right."' || { echo "boot_check: right branch dialogue missing; full output:"; echo "$OUT"; exit 1; }
  # RENPY_NATIVE_PY=1 on a -DRENPY_NATIVE_PY=ON build: the blocks run on
  # nfcast-py, whose logs differ from the Ruby interpreter's checked below.
  if [ "${RENPY_NATIVE_PY:-}" = 1 ]; then
    echo "$OUT" | grep -qF '[RENPY-NATIVE] python block done' || { echo "boot_check: no block ran on nfcast-py; full output:"; echo "$OUT"; exit 1; }
    if echo "$OUT" | grep -qF '[RENPY-NATIVE] python block stopped'; then echo "boot_check: a block stopped on nfcast-py; full output:"; echo "$OUT"; exit 1; fi
    echo "$OUT" | grep -qF '[RENPY-NATIVE] imports re; the block runs on the Ruby interpreter' || { echo "boot_check: re block not routed to the Ruby interpreter; full output:"; echo "$OUT"; exit 1; }
    echo "$OUT" | grep -qF '[RENPY-PY] print: pylib cave 42' || { echo "boot_check: re/datetime block missing; full output:"; echo "$OUT"; exit 1; }
    echo "$OUT" | grep -qF '[RENPY-DIALOGUE] Eileen: Paused 2 beats in a python loop.' || { echo "boot_check: nfcast-py renpy.pause loop; full output:"; echo "$OUT"; exit 1; }
    echo "$OUT" | grep -qF "[RENPY-DIALOGUE] Eileen: Jumped out of a python block; trail ['peeked', 'left', 'closed']." || { echo "boot_check: nfcast-py renpy.jump; full output:"; echo "$OUT"; exit 1; }
    echo "boot_check: ok ($MODE, nfcast-py)"
    exit 0
  fi
  # The 24x32 sprite re-shown `at left` on the 1280x720 screen: x 0,
  # bottom-aligned; the long bed line wraps onto more than one row.
  echo "$OUT" | grep -q '\[RENPY-AT\] eileen left 0,688' || { echo "boot_check: sprite not moved to left; full output:"; echo "$OUT"; exit 1; }
  # `at slide`: the bed's ATL transform runs from `left` to xalign 1.0.
  echo "$OUT" | grep -q '\[RENPY-ATL\] eileen slide: linear 0.05 xalign 1.0 (0,688 -> 1256,688)' || { echo "boot_check: ATL step not run; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-ATL\] eileen slide: end at 1256,688' || { echo "boot_check: ATL did not finish; full output:"; echo "$OUT"; exit 1; }
  # `with move` slides the sprite from default to left; `moveinright` brings
  # it in past the right edge; `scene ... with wipeleft` wipes over stills.
  echo "$OUT" | grep -qF '[RENPY-MOVE] eileen 628,688 -> 0,688' || { echo "boot_check: move transition did not slide; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-WITH] move linear 30 frames' || { echo "boot_check: move transition not started; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-MOVE] eileen 1280,688 -> 1256,688' || { echo "boot_check: moveinright did not enter from the edge; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-WITH] crop wipeleft 60 frames' || { echo "boot_check: wipeleft not started; full output:"; echo "$OUT"; exit 1; }
  # pixellate, then a MultipleTransition through a white Solid whose first
  # phase is the `define`d slowdissolve (the probe's tap skips the rest).
  echo "$OUT" | grep -qF '[RENPY-WITH] pixellate 5 steps 60 frames' || { echo "boot_check: pixellate not started; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-WITH] multiple 2 phases 90 frames' || { echo "boot_check: MultipleTransition not started; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-WITH] multiple: scene Solid("#fff")' || { echo "boot_check: MultipleTransition scene not drawn; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-WITH] dissolve 60 frames (slowdissolve)' || { echo "boot_check: MultipleTransition phase not resolved through define; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-WRAP\] [2-9] rows' || { echo "boot_check: long line not wrapped; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-OVERFLOW\] page 2/[2-9]' || { echo "boot_check: overlong line not paged; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-HIDE\] eileen' || { echo "boot_check: sprite not hidden on the way to the menu; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-NVL\] nvl show' || { echo "boot_check: nvl show not applied; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-NVL\] 2 lines' || { echo "boot_check: nvl page not accumulated; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-NVL\] nvl clear' || { echo "boot_check: nvl clear not applied; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-NVL\] nvl hide' || { echo "boot_check: nvl hide not applied; full output:"; echo "$OUT"; exit 1; }
  # The third NVL line waits at its {w}; the probe's tap shows the rest.
  echo "$OUT" | grep -qF '[RENPY-NVL] stage 2/2' || { echo "boot_check: NVL {w} line not paced; full output:"; echo "$OUT"; exit 1; }
  # Pauses hold the script: the probe's taps end them (or the frames run out).
  echo "$OUT" | grep -q '\[RENPY-WINDOW\] show' || { echo "boot_check: window show not logged; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-PAUSE\] 0.5 30 frames' || { echo "boot_check: timed pause not started; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-PAUSE\] renpy.pause(0.1) 6 frames' || { echo "boot_check: renpy.pause not run; full output:"; echo "$OUT"; exit 1; }
  # renpy.pause inside a python for loop waits each pass; renpy.say under if.
  [ "$(echo "$OUT" | grep -c '\[RENPY-PAUSE\] renpy.pause(0.05) 3 frames')" -ge 2 ] || { echo "boot_check: nested renpy.pause did not wait per pass; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-DIALOGUE] Eileen: Paused 2 beats in a python loop.' || { echo "boot_check: nested renpy.say missing; full output:"; echo "$OUT"; exit 1; }
  # A wait inside a generator body and a renpy.pause on a function's local.
  echo "$OUT" | grep -qF '[RENPY-DIALOGUE] Eileen: Said inside a generator.' || { echo "boot_check: renpy.say in a generator did not wait; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-PAUSE] renpy.pause(k) 3 frames' || { echo "boot_check: renpy.pause on a local not run; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-DIALOGUE] Eileen: Heard one, two.' || { echo "boot_check: generator joined after its wait missing; full output:"; echo "$OUT"; exit 1; }
  # renpy.say's who and with_ from a function's locals, a Character held in
  # a local called with interact=False, and renpy.jump out of a block.
  echo "$OUT" | grep -qF '[RENPY-DIALOGUE] Eileen: Said by a speaker held in a local.' || { echo "boot_check: renpy.say with a local speaker missing; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-WITH] dissolve 3 frames (Dissolve(0.05))' || { echo "boot_check: renpy.say with_ from a local not run; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-DIALOGUE] Eileen: Said by calling a Character.' || { echo "boot_check: Character call from a local missing; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-PY] say interact=False: shown, not waited on' || { echo "boot_check: interact=False not applied; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-PY] closing abandoned generator drift_gen()' || { echo "boot_check: abandoned generator not closed; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-JUMP] python block -> drift_done' || { echo "boot_check: renpy.jump not run; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF "[RENPY-DIALOGUE] Eileen: Jumped out of a python block; trail ['peeked', 'left', 'closed']." || { echo "boot_check: finally blocks did not run on renpy.jump; full output:"; echo "$OUT"; exit 1; }
  # A zip in the store keeps its generator past the abandonment.
  [ "$(echo "$OUT" | grep -c 'closing abandoned generator')" -eq 1 ] || { echo "boot_check: a store-held generator was closed; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-SCREEN] hud: bar animated to 10' || { echo "boot_check: AnimatedValue bar in a shown screen did not animate; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-SCREEN] pick_one: bar AnimatedValue 100 -> 10 over 0.05s' || { echo "boot_check: AnimatedValue bar in a called screen not started; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-INPUT] with None after the input' || { echo "boot_check: renpy.input did not run its with None; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-INPUT] with_none=False: no with None' || { echo "boot_check: renpy.input with_none=False not honoured; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF "[RENPY-PY] print: pockets ['coin', 'key'] root 10 x" || { echo "boot_check: print/dict.fromkeys/math/removesuffix not run; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF "[RENPY-PY] print: pylib cave 42 a#b# Wed 20 Mar 2024 .rpy True" || { echo "boot_check: re/datetime/os.path not run; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-DIALOGUE] Eileen: The ticker returned 3.' || { echo "boot_check: creator-defined displayable did not end its screen; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-DIALOGUE] Eileen: The action returned YES.' || { echo "boot_check: Action subclass not run; full output:"; echo "$OUT"; exit 1; }
  # Characters as values: a store variable holding one speaks as it, one
  # made in Python inherits kind=, a dynamic and a [var] name read the store
  # at the line; none is left out of the save. renpy.call returns past its
  # python statement.
  echo "$OUT" | grep -qF '[RENPY-DIALOGUE] Eileen: Said by a Character held in a variable.' || { echo "boot_check: held Character not used; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-DIALOGUE] Guest: <Said by a Character made in Python.>' || { echo "boot_check: Python-made Character not used; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-DIALOGUE] Lucy: A dynamic name.' || { echo "boot_check: dynamic name not evaluated; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-DIALOGUE] Player: Named after the player.' || { echo "boot_check: [var] name not substituted; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF "[RENPY-DIALOGUE] Eileen: Cast ['Guest', 'Lucy', True, False]." || { echo "boot_check: Character attributes wrong; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF 'ADVCharacter value not saved' && { echo "boot_check: a Character left out of the save; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-CALL] python block -> aside' || { echo "boot_check: renpy.call not run; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-DIALOGUE] Eileen: Back from renpy.call.' || { echo "boot_check: renpy.call did not return; full output:"; echo "$OUT"; exit 1; }
  # Generators: a statement's temporary closes as it ends; one only a shown
  # screen or a pending renpy.call argument holds stays open while they do.
  echo "$OUT" | grep -qF "[RENPY-DIALOGUE] Eileen: Kept so far: ['temp', 'after temp']." || { echo "boot_check: temporary not closed at its statement, or a screen-held generator closed; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF "[RENPY-PY] closing hidden screen's generator keep_gen()" || { echo "boot_check: hidden screen's generator not closed; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF "[RENPY-DIALOGUE] Eileen: Holding a call argument; kept ['temp', 'after temp', 'screen']." || { echo "boot_check: renpy.call argument closed; full output:"; echo "$OUT"; exit 1; }
  # The font size preference redraws the line on screen at once, the say
  # screen laid out again at the bigger rows.
  echo "$OUT" | grep -qF '[RENPY-TEXT] font size 1.5, rows 42 px: redrawn now' || { echo "boot_check: font size change not redrawn at once; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-SCREEN] say: window 40,520 1200x200, dialogue at 64,572 1150 wide, 3 rows' || { echo "boot_check: say screen not laid out at the font size; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-PAUSE\] click until confirm' || { echo "boot_check: click pause not started; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-WINDOW\] hide' || { echo "boot_check: window hide not logged; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-WINDOW\] auto' || { echo "boot_check: window auto not logged; full output:"; echo "$OUT"; exit 1; }
  # The tagged bed line expands: a wait marker is reported and the styled
  # text reaches the dialogue log intact.
  echo "$OUT" | grep -q '\[RENPY-TEXT\] wait' || { echo "boot_check: text wait marker not logged; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q 'Tagged {b}bold{/b} and {color=#f00}red{/color}, then {w} wait.' || { echo "boot_check: tagged dialogue missing; full output:"; echo "$OUT"; exit 1; }
  # The paced line: a timed {w=0.2}, a {p} row break, then {nw} runs on
  # into the extend.
  echo "$OUT" | grep -q '\[RENPY-TEXT\] wait 12 frames' || { echo "boot_check: timed text wait missing; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-TEXT\] page' || { echo "boot_check: text page wait missing; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-TEXT\] nowait' || { echo "boot_check: nowait not logged; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-DIALOGUE\] Eileen: Paced .*{nw} {u}and{/u} {s}ends{/s}\.' || { echo "boot_check: nowait line not extended; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-AUDIO\] play sound -> audio/beep.wav' || { echo "boot_check: sound not played; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-AUDIO\] stop sound' || { echo "boot_check: sound not stopped; full output:"; echo "$OUT"; exit 1; }
  # A two-track playlist, then a fading stop.
  echo "$OUT" | grep -qF '[RENPY-AUDIO] play music -> audio/beep.wav, audio/beep.wav (playlist of 2, looped)' || { echo "boot_check: playlist not played; full output:"; echo "$OUT"; exit 1; }
  # A queued track after the playlist, then a voice named through
  # config.voice_filename_format on its own BGS channel, and sustained.
  echo "$OUT" | grep -qF '[RENPY-AUDIO] queue music -> audio/beep.wav (after the current track)' || { echo "boot_check: music not queued; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-AUDIO] play voice -> audio/beep.wav (BGS channel, 6 frames)' || { echo "boot_check: voice not played; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-AUDIO] voice sustain' || { echo "boot_check: voice sustain not logged; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-AUDIO] stop music fadeout 1000 ms' || { echo "boot_check: music not faded out; full output:"; echo "$OUT"; exit 1; }
  # voice_prefs' one button: voice mute, VoiceReplay and mixer mute; then
  # the transitions preference at none cuts a dissolve.
  echo "$OUT" | grep -qF '[RENPY-AUDIO] voice_tag eileen muted' || { echo "boot_check: ToggleVoiceMute not run; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-AUDIO] VoiceReplay audio/beep.wav' || { echo "boot_check: VoiceReplay not run; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF "[RENPY-PREFS] mute = {'music': True}" || { echo "boot_check: music mute not set; full output:"; echo "$OUT"; exit 1; }
  # town_map's imagemap: the confirm tap picks its first hotspot.
  echo "$OUT" | grep -qF '[RENPY-SCREEN] call pick "Park"' || { echo "boot_check: imagemap hotspot not picked; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-DIALOGUE] Eileen: Map picked park.' || { echo "boot_check: imagemap Return not in the store; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-SCREEN] town_map: imagemap alpha: hotspots hit by their rectangle' || { echo "boot_check: imagemap alpha not logged; full output:"; echo "$OUT"; exit 1; }
  # The HUD's music slider takes the pointer over dialogue; its gold bar is read-only.
  echo "$OUT" | grep -qF '[RENPY-SCREEN] show hud (3 bars, 1 adjustable over the game)' || { echo "boot_check: HUD bars not live; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-AUDIO] music at 64 under the voice (emphasize audio)' || { echo "boot_check: emphasize audio not applied; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-PREFS] high_contrast = True' || { echo "boot_check: high contrast text not set; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-PREFS] show_empty_window = False' || { echo "boot_check: show empty window not set; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-WITH] dissolve: skipped (transitions preference none)' || { echo "boot_check: transitions preference not applied; full output:"; echo "$OUT"; exit 1; }
  # preferences.font_size scales the next line's text and its rows.
  echo "$OUT" | grep -qF '[RENPY-PREFS] font_size = 1.5' || { echo "boot_check: font size preference not set; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-TEXT] font size 1.5: rows 42 px' || { echo "boot_check: font size not applied to dialogue; full output:"; echo "$OUT"; exit 1; }
  # Game state: the while loop runs to its bound, the elif branch is taken
  # and interpolates the store, and the choice whose condition fails is
  # hidden (the probe's second entry would otherwise be "Go left").
  echo "$OUT" | grep -q '\[RENPY-WHILE\] line [0-9]*: visits < max_visits -> false' || { echo "boot_check: while did not exit; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-IF\] line [0-9]*: elif visits == max_visits and gold >= 10 -> true' || { echo "boot_check: elif not taken; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-DIALOGUE\] Eileen: Visited 3 times with 10 gold.' || { echo "boot_check: interpolated dialogue missing; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-CHOICE\] hidden: Secret path' || { echo "boot_check: conditional choice not hidden; full output:"; echo "$OUT"; exit 1; }
  # init python's def + for loop (odd numbers below 6, plus 1) feeds [tally].
  echo "$OUT" | grep -q '\[RENPY-DIALOGUE\] Eileen: Tally 10\.' || { echo "boot_check: python def/for result missing; full output:"; echo "$OUT"; exit 1; }
  # A generator joined into [launch]; the caught exception's class tested
  # with isinstance and named through type().
  echo "$OUT" | grep -qF '[RENPY-DIALOGUE] Eileen: Countdown 3, 2, 1; caught ValueError.' || { echo "boot_check: python generator/isinstance result missing; full output:"; echo "$OUT"; exit 1; }
  # An endless generator cut by islice, and send() into a paused yield.
  echo "$OUT" | grep -qF '[RENPY-DIALOGUE] Eileen: Endless [1, 2, 3], sent total 12.' || { echo "boot_check: lazy generator result missing; full output:"; echo "$OUT"; exit 1; }
  # init python's class: a constructor with *items, a method whose try/except
  # skips a duplicate, and a generator expression sorted for [bag.summary()].
  echo "$OUT" | grep -qF "[RENPY-DIALOGUE] Eileen: Eileen's bag: KEY, MAP." || { echo "boot_check: python class result missing; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-PY] except ValueError:' || { echo "boot_check: python except not logged; full output:"; echo "$OUT"; exit 1; }
  # An f-string with a :.2f spec, % formatting and a [::-1] step slice.
  echo "$OUT" | grep -qF '[RENPY-DIALOGUE] Eileen: Pouch: 2 items, 2.50 each (neelie).' || { echo "boot_check: f-string/% format result missing; full output:"; echo "$OUT"; exit 1; }
  # Speakers: extend appends to Eileen's line, an NVL-kind character fills
  # the NVL page outside `nvl show`, a string speaker and centered resolve.
  echo "$OUT" | grep -q '\[RENPY-DIALOGUE\] Eileen: Tagged .* wait\. And more\.' || { echo "boot_check: extend not appended; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-SPEAKER\] s -> "Sam" kind=nvl color=#ffc8c8' || { echo "boot_check: NVL character not resolved; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-NVL\] 1 line,' || { echo "boot_check: NVL character line not on the NVL page; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-DIALOGUE\] Sylvie: A string speaker\.' || { echo "boot_check: string speaker missing; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-DIALOGUE\] Centered text\.' || { echo "boot_check: centered line missing; full output:"; echo "$OUT"; exit 1; }
  # {cps=40} types its words out; the probe's next tap shows the rest.
  echo "$OUT" | grep -qF '[RENPY-CPS] typing stage 0' || { echo "boot_check: {cps} line not typed out; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qE '\[RENPY-CPS\] (shown at once|typed in)' || { echo "boot_check: {cps} line never finished; full output:"; echo "$OUT"; exit 1; }
  # call screen: the probe's confirm tap picks the first live textbutton,
  # whose action list sets a variable and returns into the script.
  echo "$OUT" | grep -q '\[RENPY-SCREEN\] show hud' || { echo "boot_check: screen not shown; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-SCREEN\] call pick "Happy"' || { echo "boot_check: screen button not picked; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-SCREEN\] action Return(1)' || { echo "boot_check: screen Return not run; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-DIALOGUE\] Eileen: Screen returned 1, mood happy\.' || { echo "boot_check: screen result not in the store; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-SCREEN\] hide hud' || { echo "boot_check: screen not hidden; full output:"; echo "$OUT"; exit 1; }
  # The probe types nothing, so renpy.input keeps its default. The extras
  # screen's on "show", input and `at` ATL are run or logged as accepted.
  echo "$OUT" | grep -qF "[RENPY-INPUT] renpy.input('Your name?'): no text entry; returns 'Player'" || { echo "boot_check: renpy.input default not returned; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-DIALOGUE] Eileen: Hello, Player.' || { echo "boot_check: renpy.input result not in the store; full output:"; echo "$OUT"; exit 1; }
  # A masked renpy.input logs its ignored copypaste; a DictInputValue input
  # shows its masked value and the caret keys it lacks.
  echo "$OUT" | grep -qF "[RENPY-INPUT] renpy.input('Password?'): no text entry; returns 'hunter2'" || { echo "boot_check: masked renpy.input default not returned; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-INPUT] renpy.input copypaste: no clipboard; ignored' || { echo "boot_check: renpy.input copypaste not logged; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-SCREEN] extras: input: shows "cat"; typing edits it' || { echo "boot_check: DictInputValue input not shown; full output:"; echo "$OUT"; exit 1; }
  # label speakers: expression speakers, [ ] fields with nested brackets,
  # flags and format specs, ctc indicators, a confirmed MainMenu (the probe
  # answers No) and renpy.input through the game's screen.
  echo "$OUT" | grep -qF '[RENPY-SPEAKER] expression store.e -> "Eileen" kind=adv' || { echo "boot_check: store.e speaker not resolved; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-DIALOGUE] Eileen: Last toy rope, pet CAT, 3.33 each, [kept].' || { echo "boot_check: nested interpolation not applied; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-SPEAKER] expression crew[1] -> "Nia" kind=adv' || { echo "boot_check: list speaker not resolved; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-CTC] pause text "..." fixed at' || { echo "boot_check: ctc_pause not drawn; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-CTC] last image "ctc_arrow" fixed at' || { echo "boot_check: ctc image not drawn; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-CTC] last text ">>" nestled-close at' || { echo "boot_check: nestled ctc not drawn; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF "[RENPY-CONFIRM] probe answers No (the game's confirm screen)" || { echo "boot_check: MainMenu confirm not asked; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF "[RENPY-INPUT] screen code_input: the game's input screen" || { echo "boot_check: renpy.input screen= not used; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-DIALOGUE] Eileen: Code abc.' || { echo "boot_check: renpy.input default lost; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-SCREEN] extras: input copypaste: no clipboard; ignored' || { echo "boot_check: input copypaste not logged; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-SCREEN] extras: input: Left/Right, Home and End move the caret, Delete removes the character after it; no word jumps' || { echo "boot_check: input caret keys not logged; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-SCREEN] extras: on "show"' || { echo "boot_check: on show not run; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-SCREEN] extras: input: shows "Player"; typing edits it' || { echo "boot_check: screen input not drawn; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-SCREEN] extras: at fade_in: animated ATL; drawn at its end' || { echo "boot_check: screen at transform not applied; full output:"; echo "$OUT"; exit 1; }
  # The bed's own choice and say screens: the menu draws through the
  # former, the dialogue is drawn at the latter's window, namebox and
  # say_dialogue places; the quick menu overlay runs every button.
  echo "$OUT" | grep -qF "[RENPY-SCREEN] choice: 2 options through the game's screen" || { echo "boot_check: choice screen not used; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF "[RENPY-SCREEN] say: window 40,520 1200x200, dialogue at 64,572 1150 wide, 5 rows, from the game's screen" || { echo "boot_check: say screen not used; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF "[RENPY-SCREEN] overlay quick_menu: 5 buttons run here" || { echo "boot_check: quick menu overlay not shown; full output:"; echo "$OUT"; exit 1; }
  # extras' on "show" opens the built-in preferences screen (the bed has no
  # screen preferences); the probe's next confirm lands on its Return.
  echo "$OUT" | grep -qF '[RENPY-PREFS] open (built-in screen)' || { echo "boot_check: preferences screen not opened; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-PREFS] closed' || { echo "boot_check: preferences screen not closed; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF "[RENPY-PREFS] volumes = {'music': 0.8}" || { echo "boot_check: preferences.set_volume not kept; full output:"; echo "$OUT"; exit 1; }
  # Both place their window and box through `style` statements and gui.* defines.
  echo "$OUT" | grep -qF "[RENPY-STYLE] choice: styles choice_button_text, choice_vbox" || { echo "boot_check: choice styles not applied; full output:"; echo "$OUT"; exit 1; }
  # Script features: a Solid background, a parameterised call whose binding
  # is undone at return, the menu's say caption, a side image and a skipped
  # translate block.
  echo "$OUT" | grep -qF '[RENPY-BG] bg black -> image:bg black' || { echo "boot_check: Solid background not drawn; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF "[RENPY-LABEL] greet(name='Eileen', polite=True)" || { echo "boot_check: label parameters not bound; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-DIALOGUE] Eileen: Nice to meet you, Eileen.' || { echo "boot_check: parameter not interpolated; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-LABEL] return restores name, polite' || { echo "boot_check: parameters not restored at return; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-MENU] caption: Where to?' || { echo "boot_check: menu caption not shown; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-SIDE] eileen -> side eileen' || { echo "boot_check: side image not drawn; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF 'skipped: translate french strings (not the default language)' || { echo "boot_check: translate block not skipped; full output:"; echo "$OUT"; exit 1; }
  # Say attributes swap the shown sprite and its side image; `@` ones last
  # one line. A layeredimage, a parameterised transform and an ATL image.
  echo "$OUT" | grep -qF '[RENPY-ATTR] eileen happy -> eileen sad' || { echo "boot_check: say attributes not applied; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-SIDE] eileen -> side eileen sad' || { echo "boot_check: side image did not follow attributes; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-ATTR] eileen temporary attributes end -> eileen sad' || { echo "boot_check: temporary attributes not undone; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-IMAGE] sprite blush: layers game/images/eileen happy.png + transform' || { echo "boot_check: layeredimage not composed; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-AT] sprite bob(0.25) 314,688' || { echo "boot_check: transform parameter not bound; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-ANIM] blinker: 2 frames' || { echo "boot_check: ATL image not started; full output:"; echo "$OUT"; exit 1; }
  # An `on show, replace` handler runs parallel blocks (one a choice); the
  # `on hide` handler keeps the hidden sprite until it ends.
  echo "$OUT" | grep -qF '[RENPY-ATL] sprite flicker: linear 0.05 alpha 1.0' || { echo "boot_check: ATL on replace/parallel not run; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-HIDE] sprite (on hide plays first)' || { echo "boot_check: on hide did not hold the sprite; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-HIDE] sprite: on hide ended' || { echo "boot_check: on hide never ended; full output:"; echo "$OUT"; exit 1; }
  # A say's attributes on a hidden tag are remembered for the next show; an
  # ambiguous show is skipped; show layer and camera transform the master
  # layer; a rotated image is placed by its rotate box.
  echo "$OUT" | grep -qF '[RENPY-ATTR] eileen (remembered sad) -> eileen sad' || { echo "boot_check: remembered attributes not shown; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF "[RENPY] show: Showing 'lucy happy' is ambiguous, possible images include: lucy happy coat, lucy happy hat; not shown" || { echo "boot_check: ambiguous show not reported; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-LAYER] master show layer: origin -64,-36 zoom 1.1 rotate 0 alpha 1' || { echo "boot_check: show layer not applied; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-LAYER] master camera: origin -52,-36 zoom 1.1 rotate 0 alpha 1' || { echo "boot_check: camera not applied; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-LAYER] master camera cleared' || { echo "boot_check: camera not cleared; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-AT] tilted left 8,684' || { echo "boot_check: rotated image not placed by its box; full output:"; echo "$OUT"; exit 1; }
  # An ATL rotate adds to the image's own (45+30), in a tight box about the
  # turned foot (rotate_pad False, transform_anchor True); the screens
  # layer takes a transform, the overlay layer only logs.
  echo "$OUT" | grep -qF '[RENPY-AT] tilted spin 638,687' || { echo "boot_check: nested rotation not composed; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-LAYER] screens show layer: origin -64,-36 zoom 1.1 rotate 0 alpha 1' || { echo "boot_check: screens layer not transformed; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY] show layer overlay: only the master and screens layers are drawn here; not applied' || { echo "boot_check: overlay layer not reported; full output:"; echo "$OUT"; exit 1; }
  # A creator-defined statement's script block runs in line (its Python is
  # logged as not run); an ATL block's repeat loops it, then the transform ends.
  echo "$OUT" | grep -qF '[RENPY] skipped: sidenote: (creator-defined statement sidenote)' || { echo "boot_check: creator-defined statement not reported; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF "[RENPY-DIALOGUE] Eileen: A creator-defined statement's block runs in line." || { echo "boot_check: creator-defined block not run; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -qF '[RENPY-ATL] eileen pulse: end at' || { echo "boot_check: ATL block repeat did not end; full output:"; echo "$OUT"; exit 1; }
else
  echo "$OUT" | grep -q '\[RENPY-SCENE\] start' || { echo "boot_check: no start scene; full output:"; echo "$OUT"; exit 1; }
  # The line is "[greeting].", set by the sample's init python block.
  echo "$OUT" | grep -q '\[RENPY-DIALOGUE\] Eileen: Hello, world\.' || { echo "boot_check: no dialogue line by the resolved speaker; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-SPEAKER\] e -> "Eileen" kind=adv color=#c8ffc8' || { echo "boot_check: speaker not resolved; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-BG\] bg room -> game/images/bg room.png' || { echo "boot_check: background not drawn from images tree; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-SHOW\] eileen happy -> game/images/eileen happy.png' || { echo "boot_check: sprite not shown; full output:"; echo "$OUT"; exit 1; }
  # No `at`: Ren'Py's default transform, bottom-centred (1280x720, 24x32).
  echo "$OUT" | grep -q '\[RENPY-AT\] eileen default 628,688' || { echo "boot_check: sprite not placed at default; full output:"; echo "$OUT"; exit 1; }
  # The scene's `with dissolve` blends over 0.5s; with no input it runs out.
  echo "$OUT" | grep -q '\[RENPY-WITH\] dissolve 30 frames' || { echo "boot_check: with-clause dissolve not started; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-WITH\] done at 30/30' || { echo "boot_check: dissolve did not run to its end; full output:"; echo "$OUT"; exit 1; }
  echo "$OUT" | grep -q '\[RENPY-WITH\] none (instant)' || { echo "boot_check: with None not logged; full output:"; echo "$OUT"; exit 1; }
fi
echo "boot_check: ok ($MODE)"
