- **Fixed combo'd all-target skills hitting foes felled by an earlier
  repeat.** `Game::Battle#apply_command_all` computed its live target list
  once up front, so a combo repeat kept swinging at a target the first
  repeat had already killed. Repeats now skip targets that have fallen
  since, mirroring the single-target `#apply_command` death break.
