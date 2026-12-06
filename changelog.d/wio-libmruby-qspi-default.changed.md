- **Wio Terminal**: the engine's native code (mruby's C, the RGSS natives, image decoding) runs from the QSPI flash
  unless the Renode traces show a frame running it, which frees about 68 KB of internal flash.
