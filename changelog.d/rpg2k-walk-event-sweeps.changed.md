- RPG Maker 2000/2003: a map frame no longer walks every event when a switch or variable changes (only the events whose
  pages read it are re-selected), draws only the rows of still events the view can reach, and leaves stored positions and
  draw signatures alone when they would not change. Walking a busy map takes about a third fewer instructions per frame.
