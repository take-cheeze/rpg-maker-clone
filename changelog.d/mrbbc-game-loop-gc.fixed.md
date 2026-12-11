- The mrbbc desktop build now frees memory while a game runs: the game loop was outside an mrbbc run, where the
  collector never works, so memory grew for as long as the game was played.
