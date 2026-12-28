- **rpg2k battle: `release_by_attack` now shakes states off ally targets
  only.** Wine-confirmed against genuine RPG_RT.exe: a 100% state on a
  hero clears after one landed basic attack, while the same state on an
  enemy persists through landed attacks. `Game::Battle#shake_off_states`
  no longer rolls (or draws from the RNG) for enemy targets.
