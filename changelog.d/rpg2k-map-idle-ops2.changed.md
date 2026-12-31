- Reduced idle per-frame calls in RPG2k's `Scene::Map` by guarding
  `RGSS::Profiler.section` calls in `#render` behind `RGSS::Profiler.enabled?`,
  caching `screen.shake_offset` in `#render`, skipping `#step_vehicle_routes`
  when `@vehicle_routes` is empty (deleting finished routes), unrolling
  `Game::State#tick_timer` and reading `@timers` directly in
  `#timer_seconds`/`#timer2_seconds`, skipping `Game::Screen#approach` in
  `#update_pan` when already at target, and skipping `.to_i` in
  `Game::Screen#tint_equal?` when no tint transition is active.
