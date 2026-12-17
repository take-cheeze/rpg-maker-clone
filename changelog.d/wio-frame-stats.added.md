- **Wio Terminal: `WIO_FRAME_STATS` timing build, scenario `tap` lines, and the device scripts find the board by id.**
  `-DWIO_FRAME_STATS` logs every 60 frames the time in the panel push, the frame-pacing wait, audio calls and card
  opens, with the slowest frame, and a line for each frame over 100 ms and each card open over 20 ms.
  `/rpg2k/wio_scenario.txt` takes `tap FRAME KEY [EVERY]` (UP, DOWN, LEFT, RIGHT, A, B, C) to press buttons in an
  unattended run. `wio_flash.rb`, `sd_upload.rb`, `sd_get.rb` and `wio_capture.rb` use the Wio's
  `/dev/serial/by-id` port (or `WIO_PORT`) instead of `/dev/ttyACM0`, which another board can take.
