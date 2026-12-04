# The no-Float build (the default; WIO_NO_FLOAT=0 keeps Float): the app's own units must see MRB_NO_FLOAT too, as mruby's units do, or
# mrb_state's layout differs between libmruby and the firmware (wio_game_open refuses it).
import os

Import("env")  # noqa: F821

if os.environ.get("WIO_NO_FLOAT") != "0":
    env.Append(CPPDEFINES=["MRB_NO_FLOAT"])  # noqa: F821
