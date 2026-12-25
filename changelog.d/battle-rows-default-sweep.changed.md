- **RPG2003 rows swept.** Pinned `Battle#toggle_row` /
  `#can_leave_front_row?` (a departed front-row ally is not cover for
  leaving the front), the battle-start front-row safety net in
  `#initialize` (including an incapacitated front-row ally not counting,
  and the write-through to the persistent actor), and `#row_adjusted?`'s
  edition / side / row gates plus the offense-bonus-before-defender-penalty
  order in a real swing. No behaviour change.
