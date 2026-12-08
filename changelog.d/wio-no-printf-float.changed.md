- **Wio Terminal: no float printf in the no-Float firmware.** The Arduino
  core's `dtostrf` forced newlib's float printf and `dtoa` into the image;
  the no-Float build now links its own, and `Color#to_s`/`Tone#to_s` print
  their whole-number components there, so that code is gone from internal
  flash. `scripts/wio/float_printf_check.rb` fails an image that would still
  need it.
