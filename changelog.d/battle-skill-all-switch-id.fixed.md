- **Fixed all-target Switch-type skills never flipping their switch.**
  `Game::Battle#command_skill_all` had no `switch_id` parameter (unlike
  `#command_skill`), so a scope-1/4 switch skill cast through the volley path
  named itself on the log while carrying no switch id for the scene to flip.
  The id now rides the volley command like the single-target path.
