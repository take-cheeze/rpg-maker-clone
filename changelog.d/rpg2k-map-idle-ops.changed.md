- Reduced idle per-frame work and allocations in RPG2k's `Scene::Map` by
  inlining player pixel, camera, and draw-charset lookups in `#render` /
  `#draw_player_frame`, returning a shared frozen `[0, 0]` from
  `Game::Screen#pan_offset` when unpanned, and checking cheap input/state guards
  before `#event_busy?`.
