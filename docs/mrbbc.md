# mrbbc

Every engine and every target runs on nfcxx's `mrbbc`: Ruby is compiled to RITE by nfcxx's `mrbc_rb`, lowered to C by
`mrbbc_lower`, and compiled with the runtime (`3rd/nfcxx/tests/mrbbc/runtime`) and its `mruby_compat` C API, which the
gems' natives (`mruby-*/src`) are written against. There is no bytecode interpreter in any build. The desktop and the
browser lower the RPG2000/2003, MV/MZ, U2U, WOLF RPG Editor, Ren'Py and NScripter world ahead of time (`scripts/mrbbc/desktop.rb`,
`scripts/mrbbc/world.rb` lists its sources); RPG Maker XP and VX compile a game's own scripts when it starts.
`scripts/wio/mrbbc_mruby.bash`, `scripts/maix/mruby_build.bash` and `scripts/psp/mrbbc_mruby.rb` build the device
worlds (RPG2000/2003 only).

The native bridge check compiles the complete `mruby-lcf/mrblib/lcf.rb`, including real record/table
construction, dense and sparse iteration, CP932 fields and byte-exact serialization.
Event and move-command checks cover signed parameters, event indexing and command caching.
The check loads mruby's core `Enumerable` module (excluding `#hash`/`#sort`), the enumerator gem's Enumerable extensions, `StopIteration` class and
the complete StringIO Ruby source. It checks line iteration, open cleanup,
nonblocking IO, fiber identity across resumes and GC, and hosted file mapping:

```sh
bash 3rd/nfcxx/scripts/setup-mrbbc.sh
bash 3rd/nfcxx/scripts/setup-qbe.sh
bundle exec ruby scripts/mrbbc/engine_check.rb
```

Initialize `3rd/nfcxx`, `3rd/uni-algo`, `3rd/mruby-stringio`, and nfcxx's `3rd/qbe` and
`3rd/naraku` submodules first. The check needs a native C11/C++17 compiler
and make, plus libuv development files and pkg-config. It tests 8-, 4- and 16-byte values under GC stress; `MRBBC_VALUES=8`
selects one layout. Four-byte values on a 64-bit host do not validate a 32-bit target.

The bridge loads mruby’s Enumerator cursor methods for explicitly wrapped
iterators, including lazy `next`, `peek`, `feed`, and `rewind`. The remaining
Enumerator and Enumerable methods are outside the check. Blockless StringIO
iteration still collects lines eagerly through mrbbc’s `to_enum` fallback.
Builtin Array/Hash ancestry is not changed by this harness.
`Kernel#loop` returns the result carried by `StopIteration`, including subclasses
and re-raised exceptions. Breaks, nonlocal returns and other exceptions keep their
normal control flow.

The bridge forwards blocks through runtime method names to native LCF iterators
and checks keyword splats and block-form `instance_eval` through StringIO.

## Presym table and native unit tests

mrbbc builds name the natives' `MRB_SYM` symbols from `scripts/mrbbc/include/nfcx_presym.h`, which nfcxx's `mruby_compat`
finds on the include path. A native source that adds a symbol needs `ruby scripts/mrbbc/gen_presym.rb`;
`scripts/mrbbc/presym_check.rb` fails until the committed header matches.

`scripts/mrbbc/compat/run_engine_units.sh` (profiler, CP932 codec) and `run_rgss_audio.sh` (RGSS::Audio's ROM table)
compile the native sources against `mruby_compat` and run them. `sdl_backends/run_sdl_backends.sh` runs the SDL audio,
window/input and VOICEVOX TTS backends for real; it needs SDL2, SDL2_mixer, Xvfb and xdotool and is not run in CI.

## Arduino sketches on the Wio

`app/wio/mrbbc/build.sh [--arduino] [--elf] PROGRAM.rb OUTDIR` lowers a Ruby program with nfcxx's mrbbc for the Wio
Terminal's Cortex-M4F (value 4 by default, `MRBBC_VALUE`) and leaves `NAME.o`, `mrbrt.o` and `libnaraku.a` in OUTDIR.
`mrbrt.o` is the runtime trimmed to the builtins that this program reaches, so it is for this `NAME.o` only.
`--arduino` adds the Arduino binding, `mrbbc_arduino.o`: `pinMode`, `digitalWrite`, `digitalRead`, `analogRead`,
`analogWrite`, `delay`, `millis`, `micros`, the pin constants and `Serial` (the Ruby API is described at the top of
`app/wio/mrbbc/mrbbc_arduino.c`). The Regexp engine (Naraku) is linked only when the program names `Regexp`, `URI` or
`grapheme_clusters`, and such a program does not fit the Wio's 512 KiB flash. Link `NAME.o`, `mrbbc_arduino.o`, `mrbrt.o`, `libnaraku.a` and `-lm` with a sketch; every object
needs the same `MRBBC_VALUE`. The sketch defines the five `mrbbc_arduino_serial_*` shims of `mrbbc_arduino.h` (weak
no-op defaults leave Serial silent):

```cpp
#include <Arduino.h>
#include "mrbbc_arduino.h"    // and 3rd/nfcxx/tests/mrbbc/runtime/mrbrt.h

extern "C" void mrb_irep_0(MV *ret);

void mrbbc_arduino_serial_begin(long baud) { Serial.begin(baud); }
size_t mrbbc_arduino_serial_write(const char *data, size_t size) {
  return Serial.write(reinterpret_cast<const uint8_t *>(data), size);
}
int mrbbc_arduino_serial_available(void) { return Serial.available(); }
int mrbbc_arduino_serial_read(void) { return Serial.read(); }
void mrbbc_arduino_serial_flush(void) { Serial.flush(); }

static void program(MV *ret) {
  mrbbc_arduino_init();       // allocates, so it runs under the collector
  mrb_irep_0(ret);
}

void setup() { Serial.begin(115200); }

void loop() {
  MV ret = {};
  MrbbcCallError error;
  switch (mrbbc_run_status(program, &ret, &error)) {
    case MRBBC_RUN_OK: mrbbc_print(&ret); break;
    case MRBBC_RUN_EXIT: Serial.println(mrbbc_run_exit_status()); break;
    default: Serial.println(error.message); break;  // an uncaught error, error.kind is its class
  }
  delay(1000);
}
```

`puts` and `p` write to newlib's stdout: route it to the port with the core's `_write`. `app/wio/mrbbc/arduino_test.sh`
(CI: `mrbbc.yml`'s `wio-arduino`) builds `arduino/*.rb` with `--arduino --elf`, links `arduino_stubs.c` in place of the
core and the sketch, runs each on `qemu-system-arm -M mps2-an386` and compares the output with `arduino/*.expected`. It
needs `arm-none-eabi-gcc` with newlib, `qemu-system-arm` and `bundle exec` (mrbc_rb's Prism).
