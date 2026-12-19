# WIO_F_CPU: the CPU clock in Hz, 180000000 by default: an overclock of the SAMD51, which is rated for 120000000.
# scripts/wio/mrbbc_mruby.bash reads the same variable for the compiled Ruby.
import os

Import("env")

hz = os.environ.get("WIO_F_CPU") or "180000000"
# PlatformIO has copied the board's value into BOARD_F_CPU before this runs.
env.Replace(BOARD_F_CPU=f"{int(hz)}L")
