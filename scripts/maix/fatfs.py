# MAIX_WITH_SD: FatFs (3rd/fatfs) built with app/maix/fatfs/ffconf.h. ff.h includes the ffconf.h beside it, so the
# sources are copied into the build dir next to ours.
import os

Import("env")  # noqa: F821

FILES = ["ff.c", "ff.h", "ffunicode.c", "diskio.h"]

if "MAIX_WITH_SD" in env.subst("$BUILD_FLAGS"):  # noqa: F821
    project = env.subst("$PROJECT_DIR")  # noqa: F821
    dst = os.path.join(env.subst("$BUILD_DIR"), "maix_fatfs_src")  # noqa: F821
    os.makedirs(dst, exist_ok=True)
    sources = [os.path.join(project, "3rd", "fatfs", "source", f) for f in FILES]
    sources.append(os.path.join(project, "app", "maix", "fatfs", "ffconf.h"))
    for src in sources:
        if not os.path.isfile(src):
            raise SystemExit("maix fatfs: %s is missing (run scripts/checkout-submodules.bash)" % src)
        with open(src, "rb") as f:
            data = f.read()
        out = os.path.join(dst, os.path.basename(src))
        # An unchanged file keeps its mtime, so SCons does not rebuild it.
        if os.path.isfile(out):
            with open(out, "rb") as f:
                if f.read() == data:
                    continue
        with open(out, "wb") as f:
            f.write(data)
    env.Append(CPPPATH=[dst])  # noqa: F821
    env.BuildSources(os.path.join("$BUILD_DIR", "maix_fatfs"), dst)  # noqa: F821
