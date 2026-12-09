# PlatformIO pre-build script: embed data/maix-hello into the firmware.
# embed_game.rb writes the header; this only adds its directory to CPPPATH.
import os
import subprocess

Import("env")  # noqa: F821  (injected by PlatformIO/SCons)

REPO_ROOT = env["PROJECT_DIR"]  # noqa: F821
# BUILD_DIR holds construction variables ($PROJECT_BUILD_DIR/$PIOENV) --
# subst them first, or the header lands in a literal $-named directory.
OUT_DIR = os.path.join(env.subst("$BUILD_DIR"), "generated")  # noqa: F821

subprocess.run(["ruby", os.path.join(REPO_ROOT, "app", "maix", "embed_game.rb"),
                os.path.join(REPO_ROOT, "data", "maix-hello"),
                os.path.join(OUT_DIR, "maix_game_data.h")], check=True)
env.Append(CPPPATH=[OUT_DIR])  # noqa: F821
