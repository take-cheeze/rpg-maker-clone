# PlatformIO pre-script: bounds framework-maixduino's I2C wait loops with a
# real timeout. The work is in patch_wire_i2c_timeout.rb.
import subprocess
from os.path import join

Import("env")  # noqa: F821  (injected by PlatformIO/SCons)

framework_dir = env.PioPlatform().get_package_dir("framework-maixduino")  # noqa: F821
if framework_dir:
    subprocess.run(["ruby", join(env["PROJECT_DIR"], "app", "maix", "patch_wire_i2c_timeout.rb"),  # noqa: F821
                    framework_dir], check=True)
