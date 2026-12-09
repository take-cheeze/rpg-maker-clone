# QSPI_XIP: links the firmware with app/wio/qspi_xip.ld, which runs the cold code from the external QSPI flash, and
# writes the second image that flash takes (firmware_qspi.bin, header filled in). WIO_QSPI_XIP=0 keeps the env's own
# all-internal link. Listed twice in extra_scripts: the pre pass sets up the link, the post pass the size check and
# objcopy (the platform's builder sets both after the pre scripts run). The linker scripts and the image are
# scripts/wio/qspi_xip.rb's work.
#
# custom_qspi_xip_ram (platformio.ini) overrides the RAM length, for the Renode boards with more of it.
import os
import subprocess

Import("env")  # noqa: F821

ENABLED = os.environ.get("WIO_QSPI_XIP") != "0"
SCRIPT = os.path.join(env.subst("$PROJECT_DIR"), "scripts", "wio", "qspi_xip.rb")  # noqa: F821


def _image(target, source, env):
    objcopy = env.subst("$OBJCOPY").split()[0]
    return subprocess.run(["ruby", SCRIPT, "image", target[0].get_abspath(), objcopy]).returncode


if ENABLED and not env.get("QSPI_XIP_PRE_DONE"):  # noqa: F821
    build = env.subst("$BUILD_DIR")  # noqa: F821
    os.makedirs(build, exist_ok=True)
    ram = env.GetProjectOption("custom_qspi_xip_ram", "")  # noqa: F821
    subprocess.run(["ruby", SCRIPT, "ldscript", build, ram], check=True)
    script = os.path.join(build, "qspi_xip.ld")
    # The board config too: the framework builder only sets its own linker script when the board names none.
    env.BoardConfig().update("build.ldscript", script)  # noqa: F821
    env.Replace(LDSCRIPT_PATH=script, QSPI_XIP_PRE_DONE=True)  # noqa: F821
    env.Append(LINKFLAGS=["-L" + build, "-Wl,--build-id=sha1"], CPPDEFINES=[("WIO_QSPI_XIP", 1)])  # noqa: F821
    env.AddPostAction("$BUILD_DIR/${PROGNAME}.elf", _image)  # noqa: F821
elif ENABLED:
    # Internal flash only, in the size check and in firmware.bin (what the bootloader writes): without the -R, -O
    # binary would pad from 0x4000 up to the QSPI window.
    env.Replace(SIZEPROGREGEXP=r"^(?:\.text|\.text_rest|\.note\.gnu\.build-id|\.data)\s+(\d+).*")  # noqa: F821
    sections = subprocess.check_output(["ruby", SCRIPT, "sections"], text=True).split()
    objcopy = env.subst("$OBJCOPY")  # noqa: F821
    env.Replace(OBJCOPY=" ".join([objcopy] + ["-R %s" % s for s in sections]))  # noqa: F821
