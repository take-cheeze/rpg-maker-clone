- RPG Maker 2000/2003: a fire-and-forget forced move route now keeps
  sliding while the foreground interpreter waits on any waited-for command
  (Tint Screen, Move Picture, ...), not only Wait/Show Text/Proceed With
  Movement. Covered by a new `scripts/rpg2k/scene_check.rb` check. Also
  marked the remaining Full-site-sweep bullets whose follow-ups had already
  resolved them as done in `docs/TODO.md`.
