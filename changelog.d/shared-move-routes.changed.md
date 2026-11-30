- **Wio: events with equal custom move routes share one decoded command list.**
  `Scene::Map` reads a page's route once per distinct route of the visit
  (`#custom_route`) instead of decoding a command Array for every event: map 166
  has 382 custom-route pages with 14 distinct routes, map 114 506 with 2. Each
  event still has its own `Game::MoveRoute` state.
