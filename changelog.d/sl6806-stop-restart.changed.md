- **SL6806: a stop screen restarts on a key press** ("Press any key to restart", volume key or
  touch), as the Wio Terminal's does, and the out-of-memory stop keeps serving USB so a new build
  can still be uploaded. The device scenario file (`wio_scenario.txt`) is now deleted as soon as
  it is read, so a scenario that stops the game cannot repeat on the restart.
