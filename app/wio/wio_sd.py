# WIO_SD: game data from the microSD card (app/wio/src/wio_sd.cxx). Builds the part of Seeed_Arduino_FS that reads a
# card -- FatFs and the SPI card driver, not its Arduino File/FS classes -- from the patched copy
# scripts/wio/wio_sd.rb makes. WIO_SD=0 at build time leaves all of it out.
#
# The env lists Seeed_Arduino_FS in lib_deps, so PlatformIO installs it, and in lib_ignore, so the unpatched copy is
# not built.
import os
import subprocess

Import("env")  # noqa: F821

ENABLED = os.environ.get("WIO_SD") != "0"
LIB = "Seeed Arduino FS"

if ENABLED:
    src = os.path.join(env.subst("$PROJECT_LIBDEPS_DIR"), env.subst("$PIOENV"), LIB, "src")  # noqa: F821
    dst = os.path.join(env.subst("$BUILD_DIR"), "wio_sd_src")  # noqa: F821
    script = os.path.join(env.subst("$PROJECT_DIR"), "scripts", "wio", "wio_sd.rb")  # noqa: F821
    sources = subprocess.check_output(["ruby", script, src, dst], text=True).split()
    # The card driver's framework libraries, which the dependency finder only adds for the project's own sources.
    framework = env.PioPlatform().get_package_dir("framework-arduino-samd-seeed")  # noqa: F821
    libs = [os.path.join(framework, "libraries", d) for d in ("SPI", "Adafruit_ZeroDMA")]
    env.Append(CPPDEFINES=[("WIO_SD", 1)], CPPPATH=[dst] + libs)  # noqa: F821
    env.BuildSources(  # noqa: F821
        os.path.join("$BUILD_DIR", "wio_sd"), dst, src_filter=["-<*>"] + ["+<%s>" % s for s in sources]
    )
else:
    env.Append(CPPDEFINES=[("WIO_SD", 0)])  # noqa: F821
