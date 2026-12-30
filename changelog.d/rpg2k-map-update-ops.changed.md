- **RPG2k `Scene::Map#update`** drops the redundant per-frame
  `respond_to?(:take_leader_graphic_dirty)` check on `Game::Party` and avoids
  allocating the `RGSS::Profiler.section(:"map.refresh_pages")` block when
  profiling is disabled.
