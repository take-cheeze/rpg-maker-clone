package org.rpg2k.android;

import android.system.ErrnoException;
import android.system.Os;
import android.util.Log;
import java.io.File;
import org.libsdl.app.SDLActivity;

/**
 * Thin SDLActivity subclass: names the two native libraries this build
 * actually produces (root CMakeLists.txt's ANDROID branch, plus the
 * SDL2/SDL2_mixer .so's it builds alongside it) and points --game_dir at this app's own
 * external-files directory, the Android equivalent of app/psp's fixed
 * ms0:/PSP/GAME/rpg2k Memory Stick path: `adb push` an RPG Maker project's
 * files there and it is what boots.
 */
public class RpgMakerCloneActivity extends SDLActivity {
    @Override
    protected String[] getLibraries() {
        return new String[] {
            "SDL2",
            "SDL2_mixer",
            "rpg_maker_clone"
        };
    }

    @Override
    protected String[] getArguments() {
        setXpToolsEnv();
        String gameDir = getExternalFilesDir(null) + "/game";
        // Ensure the directory itself exists, not just its `files` parent:
        // getExternalFilesDir(null) creates that parent as a side effect, but
        // the `game` subdirectory below it is only ever a string here. Any
        // Android storage backend lets the owning app mkdir its own tree, but
        // some (the AVD's FUSE-backed emulated storage, confirmed the hard
        // way in the android-smoke CI job) refuse `adb push` the same mkdir
        // once the app itself has not created it first -- doing it here
        // covers every backend and every caller, `adb push` included.
        new java.io.File(gameDir).mkdirs();
        java.util.ArrayList<String> args = new java.util.ArrayList<>();
        args.add("--game_dir");
        args.add(gameDir);
        // CI hook: `adb shell am start ... --es rpg2k_extra_args "..."` lets
        // the android-smoke CI job (.github/workflows/build.yml) pass the
        // same self-driving flags scripts/rpg2k/boot_check.bash uses on
        // desktop (--test_play --rpg2k_new_game --timeout_ms=..., see
        // src/main.cxx) without any touch-input automation. Absent from every
        // real launch, so getStringExtra returns null and ordinary installs
        // are unaffected.
        String extraArgs = getIntent() != null
            ? getIntent().getStringExtra("rpg2k_extra_args") : null;
        if (extraArgs != null && !extraArgs.trim().isEmpty()) {
            for (String arg : extraArgs.trim().split("\\s+")) {
                args.add(arg);
            }
        }
        return args.toArray(new String[0]);
    }

    /**
     * The mrbbc build's XP / VX engine compiles a game's scripts with two
     * programs, packaged as native libraries (app/build.gradle) since only
     * those are installed executable. The engine finds them, and a scratch
     * directory, through the environment (scripts/mrbbc/xp_world.cxx).
     */
    private void setXpToolsEnv() {
        String libDir = getApplicationInfo().nativeLibraryDir;
        String[][] vars = {
            {"NFCAST_RB_MRBC", libDir + "/libmrbc_rb.so"},
            {"NFCAST_RB_LOWER", libDir + "/libmrbbc_lower.so"},
        };
        try {
            for (String[] v : vars) {
                if (new File(v[1]).canExecute()) {
                    Os.setenv(v[0], v[1], true);
                }
            }
            Os.setenv("TMPDIR", getCacheDir().getPath(), false);
        } catch (ErrnoException e) {
            Log.e("RPG2K", "[RPGXP] setenv failed: " + e.getMessage());
        }
    }
}
