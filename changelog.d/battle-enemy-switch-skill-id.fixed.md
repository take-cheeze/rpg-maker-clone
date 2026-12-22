- **Fixed enemy Switch-type skills never flipping their switch.**
  `Game::Battle#skill_command_hash` threaded every effect field but dropped
  `switch_id`, so the log entry named the skill while carrying
  `switch_id: nil` -- and the scene flips switches off the log entry.
  Enemy switch skills now ride their switch id like player casts do.
