- RPG2000: the map and battle scenes check for a missing graphic, an undeclared event page field or an unlisted
  Teleport destination map instead of rescuing whatever a method raised; an unexpected error in those scenes now
  surfaces instead of being logged and skipped. `RGSS::Bitmap.try_load` loads a graphic or returns nil.
