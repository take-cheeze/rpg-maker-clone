# EXIDX_MERGE: links the firmware twice, the second time with its .text input sections grouped by unwind descriptor,
# so ld's merging of equal .ARM.exidx entries leaves about one per group; VENEER_PLACE moves functions across the
# internal/QSPI split between the links. The links, the order and the check are scripts/wio/exidx_merge.rb's.
# WIO_EXIDX_MERGE=0 links once.
import os
import shlex
import subprocess

Import("env")  # noqa: F821

SCRIPT = os.path.join(env.subst("$PROJECT_DIR"), "scripts", "wio", "exidx_merge.rb")  # noqa: F821


def _link(target, source, env):
    cmd = shlex.split(env.subst(LINKCOM, target=target, source=source))
    objcopy = env.subst("$OBJCOPY").split()[0]
    objdump = env.WhereIs(os.path.basename(objcopy).replace("objcopy", "objdump")) or ""
    # The link runs with the env's PATH, which finds the toolchain.
    run_env = {k: str(v) for k, v in env["ENV"].items()}
    args = ["ruby", SCRIPT, env.subst("$BUILD_DIR"), str(target[0]), objdump, "--"] + cmd
    return subprocess.run(args, env=run_env).returncode


if os.environ.get("WIO_EXIDX_MERGE") != "0":
    LINKCOM = env["LINKCOM"]  # noqa: F821
    env.Replace(LINKCOM=_link)  # noqa: F821
