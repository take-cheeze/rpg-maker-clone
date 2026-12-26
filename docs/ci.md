# Continuous integration

[`.github/workflows/build.yml`](../.github/workflows/build.yml) is the CI
workflow. It runs on pull requests (whatever their base branch), pushes to `master`, merge-queue
runs, manual dispatch and (for the Cloudflare preview only) `/preview` comments.
Deployment is covered in [deploy.md](deploy.md).

Every engine runs on nfcxx's `mrbbc` runtime ([mrbbc.md](mrbbc.md)); no job builds or tests a mruby VM.

| Job | What it covers |
| --- | --- |
| `build` | the desktop binary (`cmake -S . -B build` under `bundle exec`: mrbc_rb reads the bundle's prism), CTest without the gem tests, and every engine's smokes on that binary: RPG2000/2003 (boot, battle, allocation regression), RPG XP (script host, battle, save; two games), RGSSAD packed assets, MV and MZ (every `--mv_*` and `MZ_MODE` pass), Ren'Py (boot, choice, refusal, rpyc, continue), NScripter, U2U and WOLF RPG Editor; pre-commit |
| `mruby-test` | every gem's unit tests (`mruby-*/test`) compiled by mrbbc with its engine's world (`scripts/mrbbc/gem_test.rb`, CTest's `mruby_test`) |
| `dll-hosts` | the emulator for games' Windows DLLs, interpreted and translated ahead of time (`tools/dynrpg-emu/test.bash`, `tools/rgss-dll-host/test.bash`) |
| `ruby-checks` | the CRuby-hosted checks over `mruby-*/mrblib` and the repository's scripts, and the Ruby coverage report |
| `wasm` | the browser page: the JSPI build, the Asyncify fallback (`asyncify/`) and the XP / VX script compiler (`xp-tools.*`), the 25 MiB per-file check, and each engine's game in headless Chrome (three chains of smokes at once). A pull request skips the Asyncify build and its smokes. Its artifact is what `deploy-pages` and `preview-cloudflare` publish |
| `wio`, `sl6806`, `cardputer`, `maix`, `psp`, `android` | the device builds (below), with `maix-smoke`, `psp-smoke`, `psp-smoke-game`, `android-smoke`, `nano7-qemu` and `m5stack*` running them in emulators |
| `flake` | `nix build '.?submodules=1#build'`; on a pull request only when the `flake` filter matches (below) |

## Native cache restore scheduling

The native build restores its Nix, RTP, Wine prefix and test-game caches as
foreground steps after checkout. Their `hashFiles` keys need the checked-out
flake, installer scripts and sample assets; running before checkout produces
empty hashes and prefix-only keys such as `nix-Linux-`.

JavaScript actions can read `GITHUB_EVENT_PATH` during
initialization, while runner 2.337.0 rewrites that shared event file before
every step. Starting another step while a cache action initializes can expose
an empty event payload and fail with `SyntaxError: Unexpected end of JSON
input` before the build begins. The runner's
[`WriteWebhookPayload`](https://github.com/actions/runner/blob/v2.337.0/src/Runner.Worker/ExecutionContext.cs)
uses `File.WriteAllText`, and
[`ActionRunner`](https://github.com/actions/runner/blob/v2.337.0/src/Runner.Worker/ActionRunner.cs)
calls it before each action.

Cache restore timeouts still report stalled backends. Independent shell
validation and asset downloads continue as background steps; their existing
barriers still propagate failures before the build or link consumes them.

## Native SDL probes

On Linux, `exe_open`, `render_probe`, `audio_probe` and `error_dump` use reserved
Xvfb displays and set `SDL_VIDEODRIVER=x11` through CTest. This ensures SDL uses
the virtual display even when the parent environment describes a Wayland
session. The audio probe retains `SDL_AUDIODRIVER=dummy`. Normal desktop runs
continue to select their backend through SDL's usual configuration.

## Desktop build

The binary picks the engine from the game. RPG Maker XP, VX and VX Ace run an engine compiled ahead of time, and the
game's own scripts are compiled when the game starts and run in nfcxx's nfcast-rb, by the two programs in `xp-tools/`
next to the binary (copy that directory along with it); it needs no Ruby. A gem test the runtime cannot pass yet is
listed in `scripts/mrbbc/test/known_failures.txt`; `mruby-test` fails on any other failure and on a listed test that
passes.

## Device jobs

`android` (with `android-smoke`), `maix` (with `maix-smoke`) and `psp` do not run on a
`pull_request`: a push to `master`, a merge-queue run and a manual dispatch run them (`psp` there
still only when `app/psp/**`, `scripts/psp/**`, the `3rd/nfcxx` pin or the workflow changed). Their builds take long and a pull
request rarely touches a device, so a device regression shows up in the merge queue or on `master`.
To check a branch earlier, use `workflow_dispatch` on it. The smoke jobs need their build job, so
they are skipped with it. `wasm` still runs on every pull request.

On a pull request `wasm` builds the JSPI page only. The Asyncify fallback (about a third of the job) and the smokes
without JSPI run where the page is published (a push to `master`, a `/preview`), in the merge queue and on a manual
dispatch, so a change that breaks only the fallback shows up there; a failed `wasm` on `master` publishes nothing.

`flake` builds what `build` builds, in Nix's sandbox. On a pull request it runs only when the `flake` filter
matches; every other run keeps it.

`wio` runs on a push to `master`, on `workflow_dispatch` and on a pull request that touches `app/wio/`, not in the
merge queue. It builds the libmruby on mrbbc, links the `wio` firmware (the link fails if internal flash or the QSPI
window overflows), the SD uploader and the Renode firmwares (`app/wio/README.md`), and plays them under Renode. The
runs of the game under Renode are `continue-on-error` until they have run green on `master`.

`sl6806` runs on the same triggers as `wio`, on a pull request that touches `app/sl6806/`, its scripts, `3rd/sl6806`
or the engine. It builds the wio libmruby with the SL6806's HAL (`scripts/sl6806/build.bash`), links the firmware and
packs `scripts/gen/walk-game.rb`'s game, and uploads `payload.bin`, `xip.bin` and `game.bin` (`app/sl6806/README.md`).

`cardputer` builds the wio libmruby for Xtensa and links the Cardputer ADV firmware with ESP-IDF
(`scripts/cardputer/build.bash`, `app/cardputer/README.md`); it only builds, nothing runs the firmware.

`nano7-qemu` keeps its filter: on a pull request it runs only when its own files changed.

| Filter | Files that count as related |
| --- | --- |
| `flake` | `flake.nix`, `flake.lock`, `CMakeLists.txt`, `cmake/**`, `.gitmodules`, the submodule pins (`3rd/*`), `Gemfile*`, `scripts/nix/**`, `scripts/mrbbc/**`, the submodule checkout and skip scripts, the workflow |
| `nano7` | `app/nano7/**`, `app/shared/**`, `scripts/nano7/**`, `scripts/export_nano7_map*.rb`, `scripts/stage_nano7_walk_app.bash`, `scripts/download/nepheshel.bash`, the workflow |

The PSP runs RPG2000/2003 only: an XP or VX project reports `RPG2K_PSP_GAME_START RPGXP unsupported`.

## Parallel groups

The `build` and `ruby-checks` jobs run independent commands in a `parallel:` step group, which the runner
caps at about a dozen at a time. Every command of a group is reported, a failed command fails the group with its
status, and the steps after a failed group do not run.

## Cross-PR interaction (merge queue)

A pull request is tested against the `master` it branched from. Two PRs that
are each green can still break `master` together. The workflow listens for
`merge_group` events so it can be a merge queue's gate, but **the repository
owner has to turn the protection on** (Settings, not code):

1. **Preferred: a merge queue.** Settings, Rules, Rulesets (or Branches, branch
   protection rule for `master`): enable **Require merge queue**. Keep the
   required status checks (at least `build`, `mruby-test`, `ruby-checks` and `wasm`) and
   set a build concurrency of 1 to 3. The queue then runs this workflow on each
   PR merged onto the current `master` and the PRs ahead of it, and merges only
   on success. Auto-merge keeps working: it enqueues the PR.
2. **Cheaper alternative.** Enable **Require branches to be up to date before
   merging** on the same protection rule. A PR must then contain the latest
   `master` before it merges, so CI has seen the combination, at the cost of
   re-running CI after every other merge.

Notes for the queue run: `deploy-pages` still needs a `push` to `master`, and
`preview-cloudflare` only an `issue_comment`, so neither fires on `merge_group`.
The `changes` job's path filter (dorny/paths-filter) has not been exercised on a
`merge_group` run; watch the first queued PR for it. A required check must be reported on
`merge_group` as well as on `pull_request`; every job here has no event filter
beyond excluding `issue_comment`, so it is.

### RPG2k developer tools on wio

`scripts/wio/debug_scenes_check.rb` (the `ruby-checks` job) fails unless the wio world leaves out the files
`tools/rpg2k_debug_tools_config.rb` names (Scene::DebugMenu, Scene::MapViewer, Scene::ChipsetEditor and their entry
points in `scene/map_debug.rb`), compiles `mrblib_limited/map_debug_off.rb` in their place, names none of the three
classes, and every other build (or `WIO_DEBUG_SCENES=1`) keeps them. The build itself stops when a reference survives.

### RGSS::Tts in limited builds (ADR 0417)

`scripts/tts_limited_check.rb` (the `ruby-checks` job, no submodules needed) evaluates the real `mruby-rgss` and
`mruby-rpg2k` `mrbgem.rake` files for every build name and fails unless `tts.cxx`, `RGSS_NO_TTS` and the
`speak_message` source (`map_tts.rb` against `map_tts_off.rb`) are exactly what `tools/rgss_tts_config.rb` says, and
`speak_message` behaves as before where Tts exists.
