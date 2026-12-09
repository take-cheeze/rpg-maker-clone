- **Board tools are Ruby**: the Wio, Maix and SL6806 serial uploaders
  (`scripts/wio/sd_upload.rb`, `scripts/maix/sd_upload.rb`,
  `scripts/sl6806/serial_upload.rb`), `scripts/maix/lcd_decode.rb`,
  `scripts/wio/gen_test_melody.rb` and the wasm dev server `scripts/serve.rb`
  replace their Python versions with the same options and output. The
  uploaders need no pyserial: they set the port up with `stty`. The Maix
  PlatformIO hooks that patch framework files or embed the game do that work
  in Ruby.
