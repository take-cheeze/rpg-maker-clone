# WIO_F_CPU: the CPU clock in Hz. Above 120000000 is an overclock the SAMD51 is not rated for.
# scripts/wio/mrbbc_mruby.bash reads the same variable for the compiled Ruby.
import os

Import("env")

hz = os.environ.get("WIO_F_CPU")
if hz:
    # PlatformIO has copied the board's value into BOARD_F_CPU before this runs.
    env.Replace(BOARD_F_CPU=f"{int(hz)}L")
