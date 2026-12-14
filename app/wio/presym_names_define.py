# The build without symbol names (MRB_NO_PRESYM_NAMES, build_config.rb's wio stanza, on by default): the app's own units
# see it too, so a name they pass mruby is a symbol while compiling (3rd/mruby include/mruby/presym/strict.h) instead
# of a lookup the firmware cannot make.
import os

Import("env")  # noqa: F821

if os.environ.get("WIO_MRBBC") != "1":
    env.Append(CCFLAGS=["-idirafter", env.subst("$PROJECT_DIR/3rd/mruby/include")])  # noqa: F821

if os.environ.get("WIO_NO_RUNTIME_SYMBOLS") != "0" and os.environ.get("WIO_NO_PRESYM_NAMES") != "0":
    env.Append(CPPDEFINES=["MRB_NO_PRESYM_NAMES"])  # noqa: F821
