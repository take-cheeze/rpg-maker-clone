MRuby::Gem::Specification.new('mruby-mvjs') do |spec|
  spec.license = 'MIT'
  spec.author = 'take-cheeze'
  spec.summary = 'RPG Maker MV support via an embedded JavaScript (quickjs-ng) runtime'

  # The game's own JavaScript draws and takes input through the shared engine
  # layer, and reads its data/asset files through mruby-io.
  add_dependency 'mruby-rgss'
  add_dependency 'mruby-io'
  # Ruby-side maker logic uses Array#- (MZ.runnable_scripts filters the engine
  # script list); it lives in the core mruby-array-ext gem, not mruby's base
  # Array. Declare the dependency so the gem — and its own test build — always
  # pull it in, rather than relying on the game's gem list or hand-rolling
  # the difference. (mruby core omits several stdlib methods into *-ext gems; the
  # rule is to depend on the providing core gem, see AGENTS.md.)
  add_dependency 'mruby-array-ext'
  # Integer#zero? (the probe frame counters in mv.rb / mz.rb) is another of
  # those: it lives in mruby-numeric-ext, not mruby's base Integer.
  add_dependency 'mruby-numeric-ext'

  # The embedded JavaScript engine (quickjs-ng, vendored at 3rd/quickjs). The
  # header is needed to compile src/mvjs.cxx in every build (native and wasm);
  # the static `qjs` library — built by the top-level CMake, which also links it
  # into the main executable — is linked into the mruby test binary here, along
  # with the C libraries quickjs depends on (libm and pthreads).
  # RPGMAKER_MVJS_ENGINE=nfcast (docs/mvjs-engine.md): nfcast-js behind the same API, compiled into the mrbbc archive
  # by scripts/mrbbc/desktop.rb, so there is no library to link.
  mvjs_nfcast = ENV["RPGMAKER_MVJS_ENGINE"] == "nfcast"
  if mvjs_nfcast
    cxx.include_paths << "#{dir}/src/nfcast"
    cxx.include_paths << ENV.fetch("RPGMAKER_NFCAST_JS_DIR", "#{dir}/../3rd/nfcxx/lib/ast/js")
  else
    cxx.include_paths << "#{dir}/../3rd/quickjs"
  end
  # stb_image.h for PNG decoding in the Image loader (mvcanvas.cxx). The
  # implementation (STB_IMAGE_IMPLEMENTATION) is compiled by mruby-rgss, so only
  # the header is needed here; the decode symbols resolve at link.
  cxx.include_paths << "#{dir}/../3rd/stb"
  # rgss_bitmap.hxx (repo include/) for the on-screen present path, which copies
  # the MV canvas into an RGSS::Bitmap. The accessor is defined in mruby-rgss.
  cxx.include_paths << "#{dir}/../include"
  linker.library_paths << "#{ENV["PROJECT_BUILD_DIR"]}/3rd/quickjs" unless mvjs_nfcast
  linker.libraries << "qjs" unless mvjs_nfcast
  linker.libraries << "m" << "pthread"

  # EGL (surfaceless) + GLES2 back the MZ WebGL renderer (src/mvgl.cxx,
  # milestone M6.3): a surfaceless EGL context renders through llvmpipe into an
  # FBO with no GPU/display, matching the software renderer. This is
  # optional — mvgl.cxx stubs itself out where the EGL headers are absent
  # (Emscripten's browser WebGL; a build without them, e.g. darwin) — so only
  # link the libraries when this build actually has the header. Probe with the
  # configured compiler so the check honours the same include paths the build
  # uses (apt's /usr/include, a nix buildInput, etc.); provided by
  # libgles2-mesa-dev / libegl1-mesa-dev on apt and by the `libglvnd` (headers +
  # dispatch) buildInput in flake.nix. (mvgl used OSMesa until Mesa dropped that
  # frontend; EGL surfaceless is its supported replacement.)
  #
  # The script-driven embedded ports (scripts/wio, scripts/maix, the psp
  # pipeline) and the `closed` target run this rake only to build mrbc plus their target lib:
  # no CMake project builds Effekseer under PROJECT_BUILD_DIR for them, and
  # their host sub-build never renders. They are excluded by target, like
  # emscripten, not by whether the machine's compiler happens to see EGL
  # headers (the nix dev shell has them).
  have_egl = false
  unless %w[emscripten wio maix psp closed].include?(ENV["MRUBY_TARGET"])
    have_egl =
      begin
        system("echo '#include <EGL/egl.h>' | #{cc.command} -E -x c - " \
               ">/dev/null 2>&1")
      rescue StandardError
        false
      end
    linker.libraries << "EGL" << "GLESv2" if have_egl
  end

  # Effekseer (github.com/effekseer/Effekseer, MIT, vendored at
  # 3rd/effekseer, pinned to release tag 1807): the real particle engine RPG
  # Maker MZ ships as `js/libs/effekseer.min.js`, built here as a native
  # renderer against the same mvgl.cxx GLES3 context above (mvefk.cxx). Gated
  # the same way as EGL above, plus its own GLES3 header probe -- the top
  # level CMakeLists.txt builds the Effekseer/EffekseerRendererCommon/
  # EffekseerRendererGL static libraries (also gated on both) into
  # PROJECT_BUILD_DIR/3rd/effekseer/Dev/Cpp/<lib>, so this only needs to find
  # their headers and link the result; see that file's own comments for why
  # GLES3 (not GLES2) and for the two small upstream-gap workarounds
  # (eglGetProcAddress's missing include, GL_BGRA/GL_DEPTH_COMPONENT32) those
  # libraries themselves needed to compile -- neither applies here since this
  # gem only consumes Effekseer's public headers, never GraphicsDevice.cpp or
  # GLExtension.cpp directly.
  if have_egl
    have_gles3 =
      begin
        system("echo '#include <GLES3/gl3.h>' | #{cc.command} -E -x c++ - " \
               ">/dev/null 2>&1")
      rescue StandardError
        false
      end
    if have_gles3
      effekseer_dir = "#{dir}/../3rd/effekseer/Dev/Cpp"
      cxx.include_paths << "#{effekseer_dir}/Effekseer"
      cxx.include_paths << "#{effekseer_dir}/EffekseerRendererCommon"
      cxx.include_paths << "#{effekseer_dir}/EffekseerRendererGL"
      cxx.defines << "__EFFEKSEER_RENDERER_GLES3__"
      # mvefk.cxx's own `__has_include` probe can't see this decision -- it
      # only sees whether *its* compiler invocation happens to find real
      # EGL/GLES3 headers, which is also true for the native "host" mruby
      # sub-build that a cross target (emscripten) builds internally to get
      # mrbc, since that host compiler really does have them on this
      # machine. But `have_egl`/`have_gles3` above are keyed off
      # `ENV["MRUBY_TARGET"]`, which a cross build sets for its *whole* rake
      # process -- both the cross target and that internal host build --
      # so this block never runs for either sub-build of an emscripten job,
      # even though the host sub-build's compiler capability probe alone
      # would say yes. Passing this define makes mvefk.cxx's guard agree
      # with *this* decision instead of re-probing capability on its own,
      # so it only compiles the real implementation where this exact
      # include/link wiring actually ran.
      cxx.defines << "MVJS_EFFEKSEER_BUILD_ENABLED"
      build_dir = ENV["PROJECT_BUILD_DIR"]
      linker.library_paths << "#{build_dir}/3rd/effekseer/Dev/Cpp/Effekseer"
      linker.library_paths <<
        "#{build_dir}/3rd/effekseer/Dev/Cpp/EffekseerRendererCommon"
      linker.library_paths <<
        "#{build_dir}/3rd/effekseer/Dev/Cpp/EffekseerRendererGL"
      # Link order matters for a static-library chain like this one (GNU ld
      # resolves left to right): EffekseerRendererGL depends on
      # EffekseerRendererCommon, which depends on Effekseer, so each must
      # come before what it depends on.
      linker.libraries << "EffekseerRendererGL" << "EffekseerRendererCommon" <<
        "Effekseer"
    end
  end
end
