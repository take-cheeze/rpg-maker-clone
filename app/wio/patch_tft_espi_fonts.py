# Lets a Wio Terminal environment opt out of the Seeed_Arduino_LCD (TFT_eSPI fork) bitmap fonts: a build that defines
# RPGMAKER_WIO_TFT_NO_EXTRA_FONTS drops them. scripts/wio/patch_tft_espi_fonts.rb patches the installed package.
import os
import subprocess

Import("env")  # noqa: F821  (injected by PlatformIO/SCons)

framework_dir = env.PioPlatform().get_package_dir("framework-arduino-samd-seeed")  # noqa: F821
if framework_dir:
    script = os.path.join(env.subst("$PROJECT_DIR"), "scripts", "wio", "patch_tft_espi_fonts.rb")  # noqa: F821
    subprocess.run(["ruby", script, framework_dir], check=True)
