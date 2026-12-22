- **Fixed elemental attribute flags matching every attribute on real databases.**
  `Party#skill_attributes`, `Actor#weapon_attributes` and `Actor#weapon_roll_data`
  read 0/1 byte arrays with a bare `if on` — 0 is truthy in Ruby, so every
  attribute id matched, not just the flagged ones. The flag is now tested for
  nonzero, like the state-flag readers already were.
