- **RPG2k `Scene::Map` per-frame fast paths**: skip `RGSS::Profiler.section`
  block allocations for `animate_events` and `render` when profiling is off,
  avoid `.clear` on empty `@started_auto`/`@started_common`, skip idle
  per-frame helper calls (`step_ownerless_map_animation`,
  `update_closing_windows`, `watch_bgm_loop` once unavailable,
  `update_vehicle_flashes` with no vehicles, `Game::DynRPG.frame` with no Ruby
  hooks, and `tick_flash(nil)` for the player), and gate
  `screen.flash_color` array allocation on `screen.flashing?`.
