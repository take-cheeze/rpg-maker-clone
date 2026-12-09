# PlatformIO pre-script: grows the K210 linker script's `ram` region to 8MB.
# The work is in patch_kendryte_ram_size.rb.
import subprocess
from os.path import join

Import("env")  # noqa: F821  (injected by PlatformIO/SCons)

framework_dir = env.PioPlatform().get_package_dir("framework-maixduino")  # noqa: F821
if framework_dir:
    subprocess.run(["ruby", join(env["PROJECT_DIR"], "app", "maix", "patch_kendryte_ram_size.rb"),  # noqa: F821
                    framework_dir], check=True)
