require 'shellwords'

# Where bc2cpp is, and the program it compiles (tools/bc2cpp_tree.rb).
require_relative 'tools/bc2cpp_tree'
# The gem trees the closed build loads from the repository root (mruby-*-compiled, mruby-fiber-placeholder) are written
# there from compiled_gems.yml by CompiledGemSources.write!, which every such conf.gem line calls first.
require_relative 'tools/bc2cpp/compiled_gem_sources'

# The uni-algo modules this project never calls, switched off so their Unicode
# tables are never compiled in. This is the mirror of
# cmake/uni-algo-trim.cmake's RPG2K_UNI_ALGO_TRIM_DEFINES -- that file applies
# the same list to the CMake `uni-algo` target (which compiles the tables
# themselves, in its src/data.cpp), this one applies it to the mruby gems that
# include uni-algo's headers, so the two agree about which modules exist.
# **Keep the two lists in sync**; the reasoning, the measured sizes and which
# three uni-algo features this repo does use are all documented there rather
# than duplicated here. Note that the NFKC/NFKD define in that file is
# deliberately *not* mirrored here -- it is scoped to uni-algo's own data
# translation unit because uni-algo 1.2.0 cannot compile `impl_norm.h` with it
# set; see the comment beside RPG2K_UNI_ALGO_TRIM_DEFINES_DATA_ONLY.
#
# Called from rpg_maker_gems below rather than from each build block: the gems
# that include uni-algo's headers (mruby-rgss, mruby-lcf) are exactly the ones
# that method declares, so every build with those gems gets the flags and no
# build block can forget them.
UNI_ALGO_TRIM_DEFINES = %w[
  UNI_ALGO_DISABLE_CASE
  UNI_ALGO_DISABLE_PROP
  UNI_ALGO_DISABLE_SCRIPT
  UNI_ALGO_DISABLE_SEGMENT_GRAPHEME
  UNI_ALGO_DISABLE_SEGMENT_WORD
].freeze

# WIO_WORLD_STRIP (scripts/wio/world_strip.rb): wio is VM-free, so its firmware runs only what bc2cpp compiles from the
# closed world, and the wio-only rewrites go into that world's sources rather than into rbfiles. Wraps
# compiled_gems.rb's bc2cpp_closed_world_srcs for the wio build, points bc2cpp at the matching signatures, and makes the
# scripts and the pass set codegen prerequisites so a change to either regenerates.
def wio_strip_world(conf)
  require File.join(BC2CPP_TREE, 'tools/bc2cpp/compiled_gems')
  require_relative 'scripts/wio/world_strip'
  names = WioWorldStrip.passes
  out_dir = "#{conf.build_dir}/wio_world_strip"
  stamp = "#{out_dir}/passes"
  FileUtils.mkdir_p(out_dir)
  File.write(stamp, "#{names.join("\n")}\n") unless File.exist?(stamp) && File.read(stamp) == "#{names.join("\n")}\n"
  inputs = [stamp, *WioWorldStrip.scripts, File.expand_path('scripts/wio/world_strip.rb', __dir__)]
  unless names.empty?
    # rbs_signatures.rb's default: the world's sig/ and bc2cpp's own.
    bc2cpp_sig = File.expand_path('../../sig', File.realpath(File.join(BC2CPP_TREE, 'tools/bc2cpp')))
    ENV['BC2CPP_SIG_DIRS'] = WioWorldStrip.sig_dirs(out_dir, ENV['BC2CPP_SIG_DIRS'], ["#{__dir__}/sig", bc2cpp_sig])
  end
  mapped = {}
  lock = Mutex.new
  Object.class_eval do
    alias_method :wio_unstripped_closed_world_srcs, :bc2cpp_closed_world_srcs
    alias_method :wio_unstripped_closed_world_prerequisites, :bc2cpp_closed_world_prerequisites
    define_method(:bc2cpp_closed_world_srcs) do |spec, gems_root|
      srcs = wio_unstripped_closed_world_srcs(spec, gems_root)
      next srcs unless spec.build.name == conf.name

      lock.synchronize { mapped[srcs] ||= WioWorldStrip.world(srcs, out_dir, names) }
    end
    define_method(:bc2cpp_closed_world_prerequisites) do |gems_root|
      wio_unstripped_closed_world_prerequisites(gems_root) + inputs
    end
  end
end

# VM-free builds: the closed build, and wio, which is a closed world built under bc2cpp only (MRUBY_TARGET=wio aborts
# without RPGMAKER_BC2CPP=1). They define MRB_VM_FREE, so no bytecode may run: the core and every gem run their compiled
# class units instead of loading mrblib (MRB_CORE_CLASS_UNITS, bc2cpp_blank_units, bc2cpp_blank_core_units,
# bc2cpp_drop_mrblib).
def bc2cpp_vm_free?(build)
  build.name == 'closed' || (build.name == 'wio' && ENV['RPGMAKER_BC2CPP'] == '1')
end

# UNIT_BLANK (tools/bc2cpp/unit_blank.rb): a compiled gem's mrblib copy without the top-level class and module statements
# its generation emitted as units (the *_units.txt manifest). Those units run from gem_init, so the VM must not run them
# again. Called last in the gem's stanza: the copies depend on the generation that writes the manifest.
def bc2cpp_blank_units(spec)
  return unless bc2cpp_vm_free?(spec.build)

  compiled = BC2CPP_COMPILED_GEMS["#{spec.name}-compiled"]
  return unless compiled

  require File.join(BC2CPP_TREE, 'tools/bc2cpp/compiled_gems')
  require File.join(BC2CPP_TREE, 'tools/bc2cpp/unit_blank')
  dir = "#{spec.build.build_dir}/mrbgems/#{spec.name}-compiled"
  manifest = "#{dir}/#{compiled[:out_symbol]}_units.txt"
  generated = "#{dir}/#{compiled[:out_symbol]}_gen.cpp"
  blank_rb = File.join(BC2CPP_TREE, 'tools/bc2cpp/unit_blank.rb')
  out_dir = "#{spec.build_dir}/mrblib_units"
  # VM-free: the gem's mrblib bytecode is not loaded at all; its class bodies run as the units the generation emitted.
  spec.rbfiles = []
end

# UNIT_BLANK for mruby's core extension gems (BC2CPP_CORE_MRBLIB_GEMS, BC2CPP_EXTERNAL_MRBLIB_GEMS): their top-level class
# and module statements that the core generation emitted as units are removed from the copies the VM loads, as
# bc2cpp_blank_units does for the engine gems. mruby's own top-level mrblib/*.rb is no gem and is not rewritten here.
# Called once the gem declarations are in place (VM-free builds only).
def bc2cpp_blank_core_units(conf)
  return unless bc2cpp_vm_free?(conf) && conf.gems.any? { |g| g.name == 'mruby-core-compiled' }

  require File.join(BC2CPP_TREE, 'tools/bc2cpp/compiled_gems')
  require File.join(BC2CPP_TREE, 'tools/bc2cpp/unit_blank')
  symbol = BC2CPP_COMPILED_GEMS.fetch('mruby-core-compiled')[:out_symbol]
  core_dir = "#{conf.build_dir}/mrbgems/mruby-core-compiled"
  manifest = "#{core_dir}/#{symbol}_units.txt"
  generated = "#{core_dir}/#{symbol}_gen.cpp"
  blank_rb = File.join(BC2CPP_TREE, 'tools/bc2cpp/unit_blank.rb')
  stubbed = BC2CPP_CORE_MRBLIB_GEMS + BC2CPP_EXTERNAL_MRBLIB_GEMS
  conf.gems.each do |spec|
    next unless stubbed.include?(spec.name)
    raise "bc2cpp_blank_core_units: #{spec.name} already has a build_config_initializer" if spec.build_config_initializer

    spec.build_config_initializer = proc do
      # VM-free: the gem's mrblib bytecode is not loaded at all; its class bodies run as the units the generation emitted.
      self.rbfiles = []
    end
  end
end

# VM-free: every gem's mrblib bytecode is dropped, not only the ones the generation blanks. A gem's
# rbfiles are set when its setup runs and its build-config initializer runs after that, so the empty list is set last.
def bc2cpp_drop_mrblib(conf)
  return unless bc2cpp_vm_free?(conf)

  conf.gems.each do |spec|
    previous = spec.build_config_initializer
    spec.build_config_initializer = proc do
      instance_eval(&previous) if previous
      self.rbfiles = []
    end
  end
end

# Wio's integer model, 32-bit mrb_int and no mruby-bigint (see rpg_maker_gems): wio unless WIO_BIGINT=1, and the
# closed host build with BC2CPP_CLOSED_WIO_INT=1 (the host sweep of that model, scripts/bc2cpp/host_sweep.bash).
# ROM_CLASS_GRAPH=0: no MRB_ROM_CLASS_GRAPH in the wio and closed builds, so no class can come from a ROM class graph.
def rom_class_graph?
  ENV['ROM_CLASS_GRAPH'] != '0'
end

def wio_integer_model?(conf)
  (conf.name == 'wio' && ENV['WIO_BIGINT'] != '1') || (conf.name == 'closed' && ENV['BC2CPP_CLOSED_WIO_INT'] == '1')
end

# Gems shared by every build variant (the actual game libraries).
#
# include_mvjs: false drops mruby-mvjs (RPG Maker MV/MZ via embedded
# QuickJS). Only the psp cross-build passes this: mruby-mvjs's mrbgem.rake
# links against qjs (quickjs-ng, cross-compiled by the *root* CMakeLists.txt
# for the desktop/wasm targets only -- app/psp's standalone CMake project has
# no equivalent) and optionally EGL/GLESv2 for MZ's WebGL renderer, neither
# of which exists for MIPS/pspdev. RPG Maker MV/MZ support was never in scope
# for the PSP port, so this drops a gem that cannot link rather than attempting
# to port quickjs and a software GL stack to the PSP as a side effect of
# wiring RPG2k up.
def rpg_maker_gems(conf, include_mvjs: true)
  single_format_only = %w[psp wio maix closed].include?(conf.name)
  # uni-algo is C++-only, so only the C++ compiler needs these.
  conf.cxx.defines += UNI_ALGO_TRIM_DEFINES
  # Opt-in: a dead bc2cpp_nomethod site aborts
  # without dispatching. Off unless BC2CPP_NOMETHOD_VERIFY=1, so no shipped build changes.
  conf.cxx.defines << 'BC2CPP_NOMETHOD_VERIFY' if ENV['BC2CPP_NOMETHOD_VERIFY'] == '1'
  # UNREGISTERED_VERIFY: every registration the static dispatch lists drop is a stub that aborts when
  # looked up by name (codegen_emit.rb). Off unless BC2CPP_UNREGISTERED_VERIFY=1.
  conf.cxx.defines << 'BC2CPP_UNREGISTERED_VERIFY' if ENV['BC2CPP_UNREGISTERED_VERIFY'] == '1'
  # CLASS_REACH_VERIFY (class_reach.rb): an owner call that finds an unlisted definer aborts, and the left-out entries
  # are the aborting stubs above. Off unless BC2CPP_CLASS_REACH_VERIFY=1.
  if ENV['BC2CPP_CLASS_REACH_VERIFY'] == '1'
    conf.cxx.defines << 'BC2CPP_CLASS_REACH_VERIFY'
    conf.cxx.defines << 'BC2CPP_UNREGISTERED_VERIFY' unless ENV['BC2CPP_UNREGISTERED_VERIFY'] == '1'
  end
  # FRAMEFREE_VERIFY: a native the closed build calls without a frame aborts when it reaches a service that reads the
  # frame (vm.c mrb_direct_frame_needed) instead of pushing it. Off unless BC2CPP_FRAMEFREE_VERIFY=1.
  if ENV['BC2CPP_FRAMEFREE_VERIFY'] == '1'
    conf.cc.defines << 'MRB_FRAMEFREE_VERIFY'
    conf.cxx.defines << 'MRB_FRAMEFREE_VERIFY'
  end
  # IVAR_SYM's kill switch: RData ivar slot entries named by their "@name" string (3rd/mruby data.h), as bc2cpp's
  # generated fallback spells them. Every unit of a build must agree, so it is a build-wide define.
  if ENV['MRB_DATA_IVAR_BY_NAME'] == '1'
    conf.cc.defines << 'MRB_DATA_IVAR_BY_NAME'
    conf.cxx.defines << 'MRB_DATA_IVAR_BY_NAME'
  end
  if ENV['BC2CPP_METHOD_LOOKUP_HOOK'] == '1'
    conf.cc.defines << 'MRB_USE_METHOD_LOOKUP_HOOK'
    conf.cxx.defines << 'MRB_USE_METHOD_LOOKUP_HOOK'
  end
  # Opt-in: the strict-hint survey mode, each distinct violation logged once and dispatched.
  conf.cxx.defines << 'BC2CPP_HINT_VIOLATION_LOG' if ENV['BC2CPP_HINT_VIOLATION_LOG'] == '1'
  # Wio only: a no-Float VM (MRB_NO_FLOAT), about 47 KB smaller across internal flash and QSPI. Build-wide: every unit
  # must agree (app/wio/nofloat_define.py, scripts/wio/world_strip.rb). WIO_NO_FLOAT=0 keeps Float.
  if conf.name == 'wio' && ENV['WIO_NO_FLOAT'] != '0'
    conf.cc.defines << 'MRB_NO_FLOAT'
    conf.cxx.defines << 'MRB_NO_FLOAT'
  end


  conf.gem core: 'mruby-array-ext'
  conf.gem core: 'mruby-hash-ext'
  # Enumerable#sort_by / min_by / max_by / group_by etc. mruby-array-ext does not
  # supply these — they live in mruby-enum-ext and are absent from the default
  # gem set, so calling e.g. Array#sort_by raises NoMethodError in the built
  # engine (the RPG2000 battle turn-order and message-pacing code both use it),
  # while the CRuby host checks pass. See scripts/rpg2k/boot_check.bash.
  conf.gem core: 'mruby-enum-ext'
  conf.gem core: 'mruby-io'
  # Dir: mruby-io stopped shipping it in mruby 4.0 -- the class moved to this
  # dedicated core gem (with its own hal-posix-dir/hal-win-dir backend, chosen
  # automatically the same way mruby-io picks its HAL). Nothing in the shared
  # list declared it, so the desktop binary only ever had Dir by accident:
  # mruby-rgss declares it as a *test* dependency below and the host build's
  # enable_test leaked that into the game link, while every cross target
  # (Android confirmed on-device) died in mrb_open() with "NameError:
  # uninitialized constant Dir" the moment mruby-rpgxp's rgss_library.rb --
  # which patches Dir.glob over it -- loaded. Declare it for real.
  #
  # wio/maix are the exceptions: their bare arm-none-eabi/riscv64-unknown-elf
  # newlibs have no dirent implementation at all (a hard #error in
  # <dirent.h>, unlike PSP's own pspsdk newlib -- confirmed for real on the
  # Kendryte riscv64-unknown-elf toolchain, same as wio's arm-none-eabi),
  # reachable there needs Dir at all in the first place: mruby-rpgxp is the
  # only real caller (rgss_library.rb's Dir.glob patch) and it is already
  # excluded from wio's/maix's own single_format_only gem set below, so unlike the
  # desktop/android history above, there is no live NameError risk to guard
  # against by keeping it. The native `closed` bc2cpp build (below) leaves it
  # out too: its gem set is the RPG2000/2003-only desktop host's.
  conf.gem core: 'mruby-dir' unless %w[wio maix closed].include?(conf.name)
  # VM-start counter (measurement only, scripts/bc2cpp/vm_start_counter.patch). Compiled into the VM when
  # BC2CPP_VM_START_COUNTER=1; off otherwise, so no shipped build changes.
  conf.cc.defines << 'BC2CPP_VM_START_COUNTER' if ENV['BC2CPP_VM_START_COUNTER'] == '1'
  # MRB_CORE_CLASS_UNITS (mruby tasks/mrblib.rake): a VM-free build runs the core's compiled class bodies, not the core mrblib.
  conf.cc.defines << 'MRB_CORE_CLASS_UNITS' if bc2cpp_vm_free?(conf)
  # MRB_VM_FREE (vm.c): the closed build has no bytecode interpreter; mrb_vm_exec raises.
  conf.cc.defines << 'MRB_VM_FREE' if conf.name == 'closed'
  conf.cxx.defines << 'MRB_VM_FREE' if conf.name == 'closed'
  # The closed target compiles mruby's vm.c as C++ (vm-cxx.cxx), so the same define goes there too.
  conf.cxx.defines << 'BC2CPP_VM_START_COUNTER' if ENV['BC2CPP_VM_START_COUNTER'] == '1'
  conf.gem core: 'mruby-numeric-ext'
  # Range#cover? lives here, not in core Range. Five call sites in mruby-rpg2k
  # (Game::Shop#equip?, the special-item checks in game.rb / item_menu.rb)
  # used it while nothing declared the gem, so a shop whose highlighted good
  # was equipment -- and the Item screen with a special item -- raised
  # NoMethodError in the built engine while the CRuby host checks passed.
  conf.gem core: 'mruby-range-ext'
  # Symbol's Comparable (and casecmp/upcase/...) come from mruby-symbol-ext.
  # The closed world's bc2cpp model (compiled_gems.rb) assumes Symbol includes
  # Comparable, so a VM-free build has to load the gem that declares it (the wio
  # stanza declares it for wio). A condition here is one compiled_gems.rb can read.
  conf.gem core: 'mruby-symbol-ext' if conf.name == 'closed'
  # Comparable's methods (clamp, between?, the operators' Ruby bodies) come from
  # mruby-compar-ext. The closed world's bc2cpp model (compiled_gems.rb) assumes
  # Comparable is defined and its owner is compiled, so a VM-free build loads it.
  conf.gem core: 'mruby-compar-ext' if conf.name == 'closed'
  # Fiber: the RGSS script host drives the game's bundled blocking main loop
  # (`$scene.main while $scene`) one frame at a time through a Fiber so the web
  # build's per-frame emscripten callback keeps control each frame. Not in the
  # default gem set.
  # The VM-free builds (closed, wio) have no mruby-fiber: the C++ Fiber is their Fiber (none at all when bc2cpp proves
  # no Fiber is made), and a source-less gem of that name satisfies mruby-enumerator's add_dependency.
  if %w[closed wio].include?(conf.name)
    CompiledGemSources.write!(__dir__, __dir__)
    conf.gem "#{MRUBY_ROOT}/../../mruby-fiber-placeholder"
  else
    conf.gem core: 'mruby-fiber'
  end
  # Kernel#exit / SystemExit: the stock RMXP Interpreter calls `exit` to abort on
  # runaway common-event recursion; the script host provides it so that raises a
  # catchable SystemExit the driver ends the game on, rather than a NoMethodError.
  conf.gem core: 'mruby-exit'
  # Kernel#sprintf / #format and String#%: the RGSS script host runs the game's
  # bundled scripts, which format numbers with sprintf ("%02d" clocks, "%04d"
  # ids, "%+d", "%0*d", …). Not in the default gem set, so pull it in explicitly.
  conf.gem core: 'mruby-sprintf'
  # Kernel#Integer(): every RGSS game clamps its battler stats through it —
  # `n = [[Integer(n), 1].max, 999999].min` in Game_Battler_1, which runs the
  # moment a party member is built — so a game's own engine died on New Game
  # with "undefined method 'Integer'" without this. Same gem supplies Float() /
  # String() / Array(), which community scripts reach for.
  #
  # RPG2000/2003-only targets carry no game Ruby and use seeded LCGs; their
  # runtime does not call these factories or the random APIs below.
  conf.gem core: 'mruby-kernel-ext' unless single_format_only
  # Kernel#rand: a game's own scripts roll dice constantly — `Game_Player`
  # makes its encounter count with `rand(n) + rand(n) + 1` the moment New Game
  # places the party, damage variance uses it, and RPG::Weather scatters its
  # drops with it. This engine's own code deliberately uses seeded LCGs instead
  # (its runs are diffed frame by frame against the genuine runtimes), which is
  # why the gem was never needed until games ran their own code.
  conf.gem core: 'mruby-random' unless single_format_only
  # The Math module. `Game_Character#jump` — stock RMXP, run by every game the
  # moment an event or a move route jumps — sizes its arc with
  # `Math.sqrt(x_plus * x_plus + y_plus * y_plus).round`, and community scripts
  # reach for sin/cos to move things in circles. Not in the default gem set:
  # mruby keeps Math in its own core gem (mrbgems/math.gembox).
  #
  # wio gets app/wio/mruby-math-wio instead: only Math::PI/E and Math.sin.
  # Nothing there can call the rest -- no game Ruby exists on wio (see
  # mruby-kernel-ext above) and the engine's own gems use only those two --
  # while mruby-math's ~30 registered functions keep every libm routine
  # behind them (erf, cbrt, the hyperbolics, ...) linked. 20.8 KB.
  # scripts/wio/dropped_gems_check.rb keeps the engine inside that set.
  if conf.name == 'wio'
    conf.gem "#{MRUBY_ROOT}/../../app/wio/mruby-math-wio"
  else
    conf.gem core: 'mruby-math'
  end
  # Time. Stock `Scene_Load` picks the newest save with `latest_time =
  # Time.at(0)` and `Window_SaveFile` stamps each slot with `file.mtime` — and
  # mruby-io's File#mtime answers a Time, so the save and load screens of every
  # game need this gem even though nothing in the engine's own code does. Only a
  # test dependency of mruby-io, so it does not come along for the ride.
  # Not on wio: it has no set real-time clock and no game Ruby. A save there
  # logs the missing clock and stamps NO_CLOCK_TIMESTAMP (game/lsd_io.rb);
  # WIO_WORLD_STRIP's opt-in clock pass rewrites the Time uses away.
  conf.gem core: 'mruby-time' unless conf.name == 'wio'
  # mruby 4.0 removed the mruby-print gem; Kernel#p / #print live in the core
  # now, and mruby-io (above) supplies Kernel#print / #puts / #printf.

  # mruby 4.0's compiler emits any integer literal wider than 32 bits as a bignum
  # pool entry, and a 32-bit mrb_int needs mruby-bigint at runtime to load one
  # or to hold an Integer result past 32 bits. Wio's Ruby has neither
  # (scripts/wio/bignum_literal_check.rb; the LCF codecs and the wide engine
  # arithmetic are native), so it leaves the gem out. wio and closed take it in
  # their own blocks (wio_integer_model?), where the kill switches are read: this
  # condition stays one bc2cpp's gem-list reader evaluates (compiled_gems.rb).
  conf.gem core: 'mruby-bigint' unless %w[wio closed].include?(conf.name)

  # Only the maix smoke evaluates Ruby source at runtime. Closed RPG2k hosts initialize through native APIs.
  conf.gem core: 'mruby-compiler' if conf.name == 'maix'

  conf.gem "#{MRUBY_ROOT}/../mruby-stringio"
  # RPG2000/2003 saves use LCF; the other makers load Marshal game data/scripts.
  conf.gem "#{MRUBY_ROOT}/../mruby-marshal" unless single_format_only

  # psp/wio/maix ship one RPG Maker format only, RPG2000/2003
  # -- unlike desktop/wasm/android, which run whichever format a game
  # directory on disk turns out to be (rpg_maker_gem_dispatch below picks the
  # matching one at runtime). mruby-rpgxp (RPG Maker XP), mruby-rpgvx (VX/VX
  # Ace, itself add_dependency'd on rpgxp) and mruby-wolf (WOLF RPG Editor)
  # are dead weight there: 30,812 + 11,994 + 82,367 = 125,173 bytes of the
  # ~639 KB this project's mrblib compiles to in total, measured with real
  # `mrbc -g` the same way the debug-tools trim was. mruby-onig-regexp
  # goes with them: profiling
  # mruby-rpg2k/mruby-lcf/mruby-rgss's own mrblib for Regexp/=~/.match/.scan
  # found none (mruby-rpg2k/mrblib/main.rb even says so outright, "this mruby
  # build bundles neither a regexp engine nor String#strip") -- every real
  # user is one of the three gems this drops (mruby-wolf's Picture window-
  # shape tags, mruby-rpgxp's Dir.glob fallback, mruby-mvjs's JSON/HTML
  # scanning), so nothing left needs it once they're gone.
  # `closed` is the sealed RPG2000/2003 desktop host, the native bc2cpp build (its stanza below).
  # bc2cpp compiles closed-world programs only. RPGMAKER_BC2CPP=1
  # adds the compiled gems to the single-format builds, whose only Ruby is the
  # closed world; every other build (desktop, wasm, android, and the bootstrap
  # host of a cross build) loads or defines Ruby at runtime and stays the plain
  # mruby build.
  bc2cpp = ENV['RPGMAKER_BC2CPP'] && single_format_only

  conf.gem "#{MRUBY_ROOT}/../mruby-onig-regexp" do
    bundle_onigmo
  end unless single_format_only

  conf.gem "#{MRUBY_ROOT}/../../mruby-lcf"
  # An opt-in parallel build path -- RPGMAKER_BC2CPP=1
  # swaps a hand-picked, provably-safe subset of LCF::File's own bytecode
  # methods (header/schema/terminate_root?/rpg2003?/maker/key?/to_lcf) for
  # C++ generated at build time by tools/bc2cpp/bc2cpp.rb from that exact
  # same mrblib source, with the ordinary interpreter (mruby-lcf, just
  # above) as the unconditional fallback for everything this doesn't
  # override. Never part of the default build for any target -- this whole
  # gem doesn't even exist in the gem list unless the env var is set.
  # On single-format builds the closed world is all the Ruby
  # there is, so the compiled gems may replace a proven-dead by-name fallback
  # with a raise (tools/bc2cpp/compiled_gems.rb re-checks the real gem list).
  CompiledGemSources.write!(__dir__, __dir__) if bc2cpp
  conf.gem "#{MRUBY_ROOT}/../../mruby-lcf-compiled" if bc2cpp
  # mruby-rgss owns the shared RGSS namespace (Bitmap, Sprite, Viewport, Window,
  # ...). Every maker gem below loads after it and *reopens* that namespace, so a
  # class one of them defines under RGSS replaces mruby-rgss's for the whole
  # process -- which is what RPG2k's window did to the native RGSS::Window until
  # it became RPG2k::Window. Keep maker-specific classes under the maker's own
  # namespace.
  conf.gem "#{MRUBY_ROOT}/../../mruby-rgss"
  # Same opt-in mechanism as mruby-lcf-compiled/
  # mruby-rpg2k-compiled above, this time for all 17 of RGSS::Sprite's
  # real bytecode-defined methods.
  conf.gem "#{MRUBY_ROOT}/../../mruby-rgss-compiled" if bc2cpp
  conf.gem "#{MRUBY_ROOT}/../../mruby-rpg2k"
  # Same opt-in mechanism, this time for 25
  # of Game::Picture's 26 real methods (everything but #initialize), plus
  # all 6 of Game::EnemyAction's own real methods.
  conf.gem "#{MRUBY_ROOT}/../../mruby-rpg2k-compiled" if bc2cpp
  # mruby's own Ruby (core mrblib, numeric-ext, range-ext) compiled
  # by the same pipeline, methods listed in tools/bc2cpp/core_methods.txt only.
  conf.gem "#{MRUBY_ROOT}/../../mruby-core-compiled" if bc2cpp
  unless single_format_only
    conf.gem "#{MRUBY_ROOT}/../../mruby-rpgxp"
    conf.gem "#{MRUBY_ROOT}/../../mruby-rpgvx"
    conf.gem "#{MRUBY_ROOT}/../../mruby-wolf"
    conf.gem "#{MRUBY_ROOT}/../../mruby-rpgu2u"
    conf.gem "#{MRUBY_ROOT}/../../mruby-renpy"
    conf.gem "#{MRUBY_ROOT}/../../mruby-mvjs" if include_mvjs
  end

  # wio is VM-free under bc2cpp: its Ruby is compiled, so the bytecode interpreter (vm.c, about 28 KB of flash) and its
  # native continuation dispatch have nothing to run. mrb_vm_exec raises instead, as in the closed build.
  vm_free = bc2cpp && conf.name == 'wio'
  if bc2cpp && !vm_free
    require File.join(BC2CPP_TREE, 'tools/bc2cpp/native_vm_build')
    NativeVM.configure(conf)
  end
  if vm_free
    conf.cc.defines << 'MRB_VM_FREE'
    conf.cxx.defines << 'MRB_VM_FREE'
    # The VM-free image has no lv/debug_info (MRB_NO_IREP_DEBUG is already set for wio below), and the bc2cpp proc
    # stand-ins write irep->lv only when it exists.
  end

  rpg_maker_gem_dispatch(conf, include_mvjs: include_mvjs, single_format_only: single_format_only)
end

# mrb_open() eagerly runs *every* configured gem's init -- defining every
# class and method mruby-rpg2k, mruby-rpgxp, mruby-rpgvx and mruby-mvjs carry,
# whichever single one of them a run actually uses (measured ~1.2-1.4 MB of
# live heap for rpg2k+lcf+rgss's mrblib alone, before
# rpgxp/rpgvx/mvjs are even counted). src/main.cxx knows which maker a game
# directory is before it opens mruby (RPG_RT.ldb / Game.ini / js/rpg_core.js /
# .rvdata* are plain filesystem checks), so it can skip initialising the ones
# it will never use -- but mruby's own generated mrb_init_mrbgems() (called
# from mrb_open()) is one flat, unconditional loop with no per-gem opt-out.
#
# This generates a small sibling to that file, built from the *same* resolved
# `conf.gems` mrbgems.rake itself computed (gems.setup_build / gems.check
# already ran by the time this file task's recipe actually runs, since Rake
# loads every task file -- including this one -- before invoking any of
# them), so it can never drift out of sync with build_config.rb's own gem
# list the way a hand-copied call order would: it walks each maker's own
# `add_dependency` chain (mruby-lcf for mruby-rpg2k; mruby-eval and the
# Binding/Method/Proc-ext trio mruby-rpgxp's own eval dependency pulls in;
# ...) to find the gems *only* that one maker needs, and puts everything
# else -- including a gem two makers both happen to need, e.g. mruby-rgss
# itself, which every maker gem depends on -- in the always-init group. The
# split reuses the *same* generated GENERATED_TMP_mrb_<funcname>_gem_init
# entry points mrb_init_mrbgems already calls, so it costs nothing beyond
# which function calls which of them. See src/main.cxx's "Deferred per-maker
# gem init" section for the call side.
def rpg_maker_gem_dispatch(conf, include_mvjs:, single_format_only: false)
  # single_format_only (psp/wio/maix/closed, see rpg_maker_gems) compiles mruby-rpg2k
  # alone -- the closure/dispatch machinery below still runs, generating a
  # trivial rpg_maker_init_rpg2k_gem with nothing to dispatch *between*, so
  # the two builds keep exactly one code path instead of a parallel
  # single-maker special case.
  maker_gem_names = if single_format_only
                        %w[mruby-rpg2k]
                      else
                        %w[mruby-rpg2k mruby-rpgxp mruby-rpgvx mruby-wolf mruby-rpgu2u mruby-renpy] +
                          (include_mvjs ? %w[mruby-mvjs] : [])
                      end
  src = "#{conf.build_dir}/mrbgems/rpg_maker_gem_dispatch.c"

  # Gems declared directly, at the top of rpg_maker_gems, rather than pulled
  # in only as some other gem's add_dependency: those calls are this
  # project's own explicit "every build variant needs this" list (see that
  # method's comment), so they stay in the always-init group even where one
  # happens to *also* sit on a single maker's dependency chain -- mruby-lcf
  # is only add_dependency'd by mruby-rpg2k, but it is its own top-level
  # conf.gem call too, so it is not this dispatch's call to demote.
  explicit_shared_names = %w[
    mruby-array-ext mruby-hash-ext mruby-enum-ext mruby-io mruby-dir
    mruby-numeric-ext mruby-range-ext mruby-fiber mruby-exit mruby-sprintf mruby-kernel-ext
    mruby-random mruby-math mruby-time mruby-bigint mruby-stringio
    mruby-marshal mruby-onig-regexp mruby-lcf mruby-rgss
  ]

  file src => "#{conf.build_dir}/mrbgems/gem_init.c" do |t|
    active = conf.gems.select(&:generate_functions)
    by_name = active.each_with_object({}) { |g, h| h[g.name] = g }
    makers = maker_gem_names.map do |name|
      by_name.fetch(name) do
        fail "rpg_maker_gem_dispatch: gem '#{name}' is not active/generating"
      end
    end

    # Every (transitive) prerequisite a maker gem's own add_dependency chain
    # reaches, not counting a *sibling* maker reached along the way (rpgvx
    # depends on rpgxp, but rpgxp's own private prerequisites -- eval and
    # friends -- belong to rpgxp's bucket, not rpgvx's; rpgvx gets them by
    # calling rpg_maker_init_rpgxp_gem itself, below).
    closure_of = lambda do |root|
      seen = {}
      stack = [root]
      until stack.empty?
        g = stack.pop
        next if seen[g.name]
        seen[g.name] = true
        next if g.name != root.name && maker_gem_names.include?(g.name)
        g.dependencies.each do |dep|
          dep_gem = by_name[dep[:gem]]
          stack << dep_gem if dep_gem
        end
      end
      seen.keys - maker_gem_names
    end

    # A prerequisite more than one maker's closure claims (mruby-rgss itself,
    # chief among them -- every maker gem depends on it) can only ever be
    # initialised once, so it has to live in the always-init group rather
    # than any single maker's bucket.
    maker_closures = makers.map { |m| closure_of.call(m) }
    claim_counts = Hash.new(0)
    maker_closures.each { |cl| cl.each { |n| claim_counts[n] += 1 } }
    private_names = maker_closures.map do |cl|
      cl.select { |n| claim_counts[n] == 1 && !explicit_shared_names.include?(n) }
    end
    all_private_names = private_names.flatten

    # A non-maker gem that depends directly on a maker gem (the opt-in
    # RPGMAKER_BC2CPP `mruby-rpg2k-compiled` -> `mruby-rpg2k`) needs what that
    # maker defines -- its init does mrb_module_get(M, "Game") -- so it cannot
    # sit in the always-init group, which runs before any maker. Initialise it
    # right after its maker, inside that maker's own init function. It also
    # stays out of the shared group, so a build that never picks that maker
    # (a single-format build) does not run it at all.
    after_maker = maker_gem_names.to_h { |name| [name, []] }
    active.each do |g|
      next if maker_gem_names.include?(g.name) || all_private_names.include?(g.name)

      owner = g.dependencies.map { |dep| dep[:gem] }.find { |dep| maker_gem_names.include?(dep) }
      after_maker[owner] << g if owner
    end
    all_after_maker = after_maker.values.flatten

    shared = active.reject do |g|
      maker_gem_names.include?(g.name) || all_private_names.include?(g.name) || all_after_maker.include?(g)
    end
    maker_private = maker_gem_names.each_with_index.to_h do |name, i|
      [name, active.select { |g| private_names[i].include?(g.name) }]
    end

    mkdir_p File.dirname(t.name)
    open(t.name, 'w') do |f|
      f.puts '/* Generated by build_config.rb (rpg_maker_gem_dispatch).'
      f.puts ' * See its comment for what this is and why it exists. */'
      f.puts
      f.puts '#include <mruby.h>'
      f.puts '#include <mruby/error.h>'
      f.puts
      (shared + maker_private.values.flatten + makers + all_after_maker).uniq.each do |g|
        f.puts "void GENERATED_TMP_mrb_#{g.funcname}_gem_init(mrb_state*);"
      end
      f.puts

      # GEM_ARENA: as mruby's own mrb_init_mrbgems, each gem's init runs inside an arena save/restore, or what it
      # created stays protected for the life of the process (the compiled gems' inits leave thousands of entries).
      # The arena's capacity is given back after the last gem: it only grows (gc_arena_keep).
      f.puts 'static void rpg_maker_gem_arena_trim(mrb_state *mrb) {'
      f.puts '#ifndef MRB_GC_FIXED_ARENA'
      f.puts '  if (mrb->gc.arena_capa > MRB_GC_ARENA_SIZE && mrb->gc.arena_idx <= MRB_GC_ARENA_SIZE) {'
      f.puts '    mrb->gc.arena = (struct RBasic**)mrb_realloc(mrb, mrb->gc.arena, sizeof(struct RBasic*) * MRB_GC_ARENA_SIZE);'
      f.puts '    mrb->gc.arena_capa = MRB_GC_ARENA_SIZE;'
      f.puts '  }'
      f.puts '#endif'
      f.puts '}'
      f.puts
      emit_call = lambda do |g|
        f.puts '  {'
        f.puts '    int ai = mrb_gc_arena_save(mrb);'
        f.puts "    GENERATED_TMP_mrb_#{g.funcname}_gem_init(mrb);"
        f.puts '    mrb_gc_arena_restore(mrb, ai);'
        f.puts '  }'
        f.puts '  if (mrb->exc) mrb_exc_raise(mrb, mrb_obj_value(mrb->exc));'
      end

      f.puts 'void rpg_maker_init_shared_gems(mrb_state *mrb) {'
      shared.each(&emit_call)
      f.puts '  rpg_maker_gem_arena_trim(mrb);'
      f.puts '}'

      # single_format_only's maker_gem_names is just ['mruby-rpg2k'], so
      # rpgxp/rpgvx/wolf/mvjs all come out nil here -- guard each of their
      # blocks the same way mvjs already had to (include_mvjs: false), rather
      # than assuming every maker this dispatch has ever known about is
      # still active.
      rpg2k, rpgxp, rpgvx, wolf, rpgu2u, renpy, mvjs = maker_gem_names.zip(makers).to_h.values_at(
        *%w[mruby-rpg2k mruby-rpgxp mruby-rpgvx mruby-wolf mruby-rpgu2u mruby-renpy mruby-mvjs]
      )
      f.puts
      f.puts 'void rpg_maker_init_rpg2k_gem(mrb_state *mrb) {'
      maker_private['mruby-rpg2k'].each(&emit_call)
      emit_call.call(rpg2k)
      after_maker['mruby-rpg2k'].each(&emit_call)
      f.puts '  rpg_maker_gem_arena_trim(mrb);'
      f.puts '}'
      if rpgxp
        f.puts
        f.puts 'void rpg_maker_init_rpgxp_gem(mrb_state *mrb) {'
        maker_private['mruby-rpgxp'].each(&emit_call)
        emit_call.call(rpgxp)
        after_maker['mruby-rpgxp'].each(&emit_call)
        f.puts '  rpg_maker_gem_arena_trim(mrb);'
        f.puts '}'
      end
      if rpgvx
        f.puts
        f.puts 'void rpg_maker_init_rpgvx_gem(mrb_state *mrb) {'
        f.puts '  rpg_maker_init_rpgxp_gem(mrb); /* RGSS2/3 extends RGSS */'
        maker_private['mruby-rpgvx'].each(&emit_call)
        emit_call.call(rpgvx)
        after_maker['mruby-rpgvx'].each(&emit_call)
        f.puts '  rpg_maker_gem_arena_trim(mrb);'
        f.puts '}'
      end
      if wolf
        f.puts
        f.puts 'void rpg_maker_init_wolf_gem(mrb_state *mrb) {'
        maker_private['mruby-wolf'].each(&emit_call)
        emit_call.call(wolf)
        after_maker['mruby-wolf'].each(&emit_call)
        f.puts '  rpg_maker_gem_arena_trim(mrb);'
        f.puts '}'
      end
      if rpgu2u
        f.puts
        f.puts 'void rpg_maker_init_rpgu2u_gem(mrb_state *mrb) {'
        maker_private['mruby-rpgu2u'].each(&emit_call)
        emit_call.call(rpgu2u)
        after_maker['mruby-rpgu2u'].each(&emit_call)
        f.puts '  rpg_maker_gem_arena_trim(mrb);'
        f.puts '}'
      end
      if renpy
        f.puts
        f.puts 'void rpg_maker_init_renpy_gem(mrb_state *mrb) {'
        maker_private['mruby-renpy'].each(&emit_call)
        emit_call.call(renpy)
        after_maker['mruby-renpy'].each(&emit_call)
        f.puts '  rpg_maker_gem_arena_trim(mrb);'
        f.puts '}'
      end
      if mvjs
        f.puts
        f.puts 'void rpg_maker_init_mvjs_gem(mrb_state *mrb) {'
        maker_private['mruby-mvjs'].each(&emit_call)
        emit_call.call(mvjs)
        after_maker['mruby-mvjs'].each(&emit_call)
        f.puts '  rpg_maker_gem_arena_trim(mrb);'
        f.puts '}'
      end
    end
  end

  conf.libmruby_objs << conf.objfile(src.sub(/\.c$/, ''))
  file conf.objfile(src.sub(/\.c$/, '')) => src
end

# When cross-compiling (Emscripten, Android, or the Wio Terminal below) the
# host build only exists to produce the `mrbc` bytecode compiler, which must
# run natively during the cross build; the actual libmruby.a is produced by
# the cross build.
emscripten = ENV['MRUBY_TARGET'] == 'emscripten'
wio = ENV['MRUBY_TARGET'] == 'wio'
maix = ENV['MRUBY_TARGET'] == 'maix'
psp = ENV['MRUBY_TARGET'] == 'psp'
android = ENV['MRUBY_TARGET'] == 'android'
# Not a device: the sealed RPG2000/2003 closed world built natively for bc2cpp (its stanza below).
closed = ENV['MRUBY_TARGET'] == 'closed'
cross = emscripten || wio || maix || psp || android
# The Wio target is closed-world only: its libmruby is always the bc2cpp build.
abort 'MRUBY_TARGET=wio requires RPGMAKER_BC2CPP=1 (the Wio build is closed-world only)' if wio && ENV['RPGMAKER_BC2CPP'] != '1'

# INTERPRETED_SENDS: the closed build compiles its class bodies, so the proof counts no lookup for what they call
# (attr_writer, public, ...), but an interpreted build runs its mrblib in the VM, which looks every send up by name.
# The excluded keys whose name some mrblib spells as an identifier stay, and every operator does: the VM's fast
# paths cover only some operand types (OP_GETIDX sends Array#[] for a range or a second argument).
def bc2cpp_interpreted_sends(keys)
  require 'set'
  words = Set.new
  Dir["#{__dir__}/{3rd/*,3rd/mruby/mrbgems/*,mruby-*,app/**}/mrblib/**/*.rb"].each do |file|
    File.read(file).scan(/[A-Za-z_]\w*/) { |word| words << word }
  end
  keys.select do |key|
    name = key.split('#', 2)[1]
    !name.match?(/\A[A-Za-z_]/) || words.include?(name.sub(/[?!=]\z/, ''))
  end
end

# CORE_NATIVE_CANDIDATES: the core ROM method-table entries the proof lists (StaticDispatchLists#core_excluded) are
# left out of a build's tables at compile time, through the header MRB_MT_EXCLUDE_HEADER names
# (3rd/mruby/include/mruby/class.h). Written only when it changes, so an unchanged list rebuilds nothing. Both
# compilers get the define: enable_cxx_exception compiles mruby's C as C++.
#
# The lists come from BC2CPP_STATIC_DISPATCH_LISTS (scripts/bc2cpp/static_dispatch_lists.bash writes them); a build
# started without them stops here, and so does one whose lists were computed from other sources. 'none' (the
# presym phase of closed_build.bash, which compiles no core C) leaves nothing out.
#
# The lists are proven for one world (`world`, the file's own; tools/bc2cpp/lists_world.rb) and a build takes only
# lists of the world it names. The closed world: the RPG2000/2003 engine's mrblib, every core and external gem's
# mrblib, every native source under src/, app/, include/, the engine gems and 3rd/mruby, and the closed build's
# generated code. A build may take it only when everything it can run is inside that world, so:
#   - closed, and the interpreted psp and maix builds: single format (no game Ruby, no other maker gem), the same
#     engine mrblib less some files (psp's debug tools), and native sources the proof already reads. An interpreted
#     build (interpreted: true) takes core_excluded only: engine_rom and core_rows count an engine send the closed
#     build compiles to a direct call as no lookup, but the interpreter looks it up by name (RGSS.window_title=)
#     and of core_excluded it leaves in what some mrblib names (bc2cpp_interpreted_sends);
#   - not psp/maix with RPGMAKER_BC2CPP=1: their generated code is not the closed build's, and a by-name fallback it
#     emits may name a core method the closed generation never did;
#   - not wio: it takes lists of its own world (`BC2CPP_LISTS_WORLD=wio scripts/bc2cpp/static_dispatch_lists.bash`),
#     proven over its gem set, app/wio's HAL and Math gems and env:wio's wio_rgss_boot_main.cxx. Being VM-free it
#     loads no mrblib (bc2cpp_drop_mrblib), so the schema blob never runs. Its compiled world is the WIO_WORLD_STRIP
#     rewrite of the one the lists are proven over, which only deletes methods and moves their bodies to their callers,
#     so it calls nothing the lists leave out;
#   - not desktop, wasm or android: they run a game's own Ruby (RGSS scripts, eval), which may name anything.
def bc2cpp_core_mt_exclude(conf, verify: true, interpreted: false, world: 'closed')
  require File.join(BC2CPP_TREE, 'tools/bc2cpp/core_native_candidates')
  require File.join(BC2CPP_TREE, 'tools/bc2cpp/static_dispatch_lists')
  lists = StaticDispatchLists.current(required: true)
  unless lists.digest == 'none' || lists.world == world
    raise "#{conf.name}: #{StaticDispatchLists::PATH_ENV} holds lists proven for the #{lists.world} world, not #{world}; " \
          "run BC2CPP_LISTS_WORLD=#{world} scripts/bc2cpp/static_dispatch_lists.bash"
  end
  # verify: false for the device builds, whose Ruby (the apt or Alpine one) may lack the Prism the digest needs. They
  # take the file CI's `bc2cpp-lists` job computed from the same commit (docs/bc2cpp-unregistered-methods.md).
  StaticDispatchLists.verify_current!(lists, __dir__) if verify
  mruby = File.expand_path('3rd/mruby', __dir__)
  # The external core gems' ROM tables are the core's too (static_dispatch_registrations.rb reads the same ones).
  require File.join(BC2CPP_TREE, 'tools/bc2cpp/compiled_gems')
  sources = Dir["#{mruby}/src/*.c"] + Dir["#{mruby}/mrbgems/*/{src,core}/**/*.c"] +
            BC2CPP_EXTERNAL_MRBLIB_GEMS.flat_map { |g| Dir[File.expand_path("3rd/#{g}/src/**/*.c", __dir__)] }
  # ENGINE_ROM: the engine gems' ROM tables name their class the same way (MRB_MT_CLASS), so their entries the proof lists
  # (StaticDispatchLists#engine_rom) are left out at compile time too.
  engine = CoreNativeCandidates.engine_entries(Dir["#{__dir__}/mruby-{rgss,lcf}/src/**/*.{c,cc,cpp,cxx}"].sort)
  # Operator names are keyed by the proof's verdict (INDEX_CLOSED admission):
  # only listed ones are excluded, so naming them here maps keys to entries.
  # CORE_ROWS: the core entries only proven-receiver calls look up stay as rows (StaticDispatchLists#core_rows).
  excluded = lists.core_excluded.to_a
  excluded -= bc2cpp_interpreted_sends(excluded) if interpreted
  text = CoreNativeCandidates.header(excluded,
                                     CoreNativeCandidates.entries(sources.sort, operator_names: true),
                                     interpreted ? [] : lists.engine_rom.to_a, engine,
                                     rows: interpreted ? [] : lists.core_rows.to_a,
                                     engine_rows: interpreted ? [] : lists.engine_rows.to_a,
                                     # FRAME_FREE_FLAG: only a compiled build calls a native without its frame.
                                     frame_free_fns: interpreted ? [] : lists.frame_free_fns.to_a)
  path = File.join(conf.build_dir, 'include', 'bc2cpp_mt_exclude.h')
  FileUtils.mkdir_p(File.dirname(path))
  File.write(path, text) unless File.exist?(path) && File.read(path) == text
  [conf.cc, conf.cxx].each { |tool| tool.defines << %(MRB_MT_EXCLUDE_HEADER='"#{path}"') }
end

if wio
  # wio's own RAM/flash margin is tight enough
  # that the GOTHIC (JIS0208 kanji) face's SD offload -- previously
  # a no-op-unless-set escape hatch, same as every other opt-in knob in this
  # series -- is now this target's *default*, not something a caller has to
  # remember to ask for. `||=` so an explicit override (e.g. a measurement
  # build that wants the old compiled-in GOTHIC array back) still wins.
  # SHINONOME_GOTHIC_SD_FILE is read by gen_shinonome_data.rb from inside
  # mruby-rgss's own build_dir (mrbgem.rake's `chdir:`), so a bare filename
  # lands there rather than needing an absolute path computed this early.
  # RGSS_SHINONOME_GOTHIC_SD_PATH is the on-device path baked into the
  # firmware; no real SD deployment step writes gothic.bin there yet, so this
  # only fixes what the
  # *build* produces -- getting the generated file onto a real card remains
  # future work.
  ENV['SHINONOME_GOTHIC_SD_FILE'] ||= 'gothic.bin'
  ENV['RGSS_SHINONOME_GOTHIC_SD_PATH'] ||= '/gothic.bin'
end

# MRUBY_MRBC_RB: on unless MRUBY_MRBC_RB=0. mruby's own gem build (every gem's mrblib, the core mrblib and mrbtest's test files,
# each compiled to a C array by `mrbc -B<sym> -o- -S [-s] files`) runs nfcxx's Ruby mrbc emitter in-process (3rd/nfcxx/bc2cpp/
# tools/mrbc_rb: one Prism load for the whole rake process, no process start per file) instead of the C mrbc, and the C mrbc is not
# built unless something needs it (below). It is off by itself, with a one-line notice, when its prerequisites do not hold, so a
# build never breaks for lack of them. MRUBY_MRBC_RB=1 skips those checks (a missing prerequisite then stops the build).
mrbc_rb_dir = File.expand_path('3rd/nfcxx/bc2cpp/tools/mrbc_rb', __dir__)
mrbc_rb_unmet = lambda do
  # The bc2cpp closed-world builds keep the C mrbc: their checks read build/host/mrbc/bin/mrbc as the oracle.
  return 'the bc2cpp closed-world build keeps the C mrbc' if closed || (!ENV.fetch('RPGMAKER_BC2CPP', '').empty? && !wio)
  # scripts/mruby-ninja-rake.rb plans mruby's rake without running it; the emitter would run at planning time.
  return 'rake is run by scripts/mruby-ninja-rake.rb' if defined?(RakeShim)
  return '3rd/nfcxx is not checked out' unless File.exist?(File.join(mrbc_rb_dir, 'mruby_build.rb'))

  begin
    require 'prism'
  rescue LoadError
    return "Prism is not installed for Ruby #{RUBY_VERSION} (gem install prism, or bundle exec)"
  end
  return "Prism #{Prism::VERSION} is older than 1.0" if Gem::Version.new(Prism::VERSION) < Gem::Version.new('1.0')

  nil
end
use_mrbc_rb =
  case ENV['MRUBY_MRBC_RB']
  when '0' then false
  when '1' then true
  when nil, ''
    if Rake.application.top_level_tasks.include?('host_mrbc')
      false # `rake host_mrbc` asks for the C mrbc itself (the bc2cpp checks, the fallback build below)
    else
      why_not = mrbc_rb_unmet.call
      warn "build_config.rb: MRUBY_MRBC_RB is off (#{why_not}); building the C mrbc. MRUBY_MRBC_RB=0 silences this." if why_not
      why_not.nil?
    end
  else raise "MRUBY_MRBC_RB must be 0 or 1, not #{ENV['MRUBY_MRBC_RB'].inspect}"
  end

MRuby::Build.new do |conf|
  toolchain :gcc

  enable_debug

  if cross
    # Force native host compilers so `mrbc` runs on the build machine even when
    # CMake hands us a cross compiler via CC/CXX (emscripten's em++, or
    # Android's NDK clang++ -- root CMakeLists.txt's ANDROID branch configures
    # this whole project against the NDK toolchain, this "host" build included,
    # so without the override toolchain :gcc's own ENV['CC']/ENV['CXX'] fallback
    # would pick that cross compiler right back up). For the Wio and PSP builds
    # the host toolchain is invoked natively already, so the default cc/c++ are
    # fine.
    if emscripten || android
      conf.cc.command = ENV['HOST_CC'] || 'cc'
      conf.cxx.command = ENV['HOST_CXX'] || 'c++'
      conf.linker.command = ENV['HOST_CXX'] || 'c++'
    end

    if android
      # toolchain :gcc above already read ENV['CFLAGS']/ENV['CXXFLAGS'] (both
      # set by root CMakeLists.txt's ANDROID branch to CMAKE_C_FLAGS, which
      # the NDK's android.toolchain.cmake seeds with cross-target flags:
      # -DANDROID, -D_FORTIFY_SOURCE=2, -fstack-protector-strong, ...) into
      # conf.cc.flags/conf.cxx.flags before this block ever ran. Those are
      # exactly right for the android cross target below (mruby's own
      # :android toolchain hardcodes its own real cross flags and never reads
      # CFLAGS/CXXFLAGS at all), but this "host" build compiles NATIVELY (the
      # command override just above) to produce mrbc -- and Android's
      # -DANDROID on a native compile broke it outright: it changes which
      # branch of mruby-compiler/core/parse.y's generated C++ lexer compiles,
      # and the result no longer compiles ("'mrb_reserved_word' was not
      # declared in this scope"). Reset to gcc.rake's own plain
      # native-compiler defaults (what it would have used with
      # CFLAGS/CXXFLAGS unset) plus enable_debug's -g3 -O0 from above, instead
      # of the cross target's flags.
      conf.cc.flags = [%w[-std=gnu99], %w[-g -O3 -Wall -Wundef], %w[-g3 -O0]]
      conf.cxx.flags = [%w[-g -O3 -Wall -Wundef], %w[-g3 -O0]]
      conf.linker.flags = []
    end

    conf.gem core: 'mruby-bin-mrbc'
    rpg_maker_gems(conf)
    # mruby-rbs: the RBS parser (3rd/rbs fork) for host tooling. The embedded and cross targets do not link it.
    # mruby-require goes first: mruby-rbs registers its script names as require features.
    conf.gem File.expand_path('3rd/nfcxx/bc2cpp/host-libs/mruby-require', __dir__)
    conf.gem File.expand_path('3rd/nfcxx/bc2cpp/host-libs/mruby-rbs', __dir__)
    # MRUBY_FORCE_NO_CXX_EXCEPTION (set by scripts/maix/mruby_build.bash for
    # the maix cross target) also stops load_gems.rb from enabling C++
    # exceptions in THIS host build -- which then compiles the same .cxx gem
    # sources exception-free-or-not per its own flags below. Without the flag
    # they keep referencing the C++ runtime (__cxa_throw and friends) while
    # the host link stays plain gcc, and mrbc fails to link. Our sources use
    # no try/catch/throw (same verification as the cross half), so compiling
    # them exception-free here changes nothing but the link.
    conf.cxx.flags << '-fno-exceptions' if ENV['MRUBY_FORCE_NO_CXX_EXCEPTION']
    # mruby 4.0 always enables presym (MRB_NO_PRESYM / disable_presym were
    # removed) and serializes bytecode symbols by name, so the host mrbc and the
    # cross targets (emscripten, wio) stay compatible even though their presym
    # tables differ.
  else
    enable_test

    [cc, cxx].each do |t|
      t.flags = t.flags.flatten.delete_if { |v| v == "-O0" }
    end

    rpg_maker_gems(conf)
  end

  if use_mrbc_rb
    require File.join(mrbc_rb_dir, 'mruby_build')
    # What the emitter does not cover (mrbtest's test/t/*.rb under `rake test`; MRBC_FALLBACK names another mrbc instead) goes to
    # the C mrbc, which is not part of this build any more: it is built when the first such file turns up, by a second rake
    # (the `host_mrbc` task, MRUBY_MRBC_RB=0) in its own build dir, so it cannot disturb this one.
    fallback_dir = File.join(File.dirname(conf.build_dir), 'mrbc-fallback')
    MrbcRb::MrubyBuild.fallback_provider = lambda do
      env = { 'MRUBY_MRBC_RB' => '0', 'MRUBY_BUILD_DIR' => fallback_dir, 'MRBC_FALLBACK' => nil }
      warn "build_config.rb: the emitter does not cover a file; building the C mrbc in #{fallback_dir}"
      unless system(env, RbConfig.ruby, '-S', 'rake', 'host_mrbc', chdir: MRUBY_ROOT, out: $stderr)
        raise "building the fallback C mrbc failed (rake host_mrbc, MRUBY_BUILD_DIR=#{fallback_dir})"
      end

      conf.exefile(File.join(fallback_dir, 'host', 'mrbc', 'bin', 'mrbc'))
    end
    # `conf.mrbcfile =` makes mruby use the wrapper for every gem (and the cross builds take the host's) and skip its own bootstrap
    # mrbc build; MRBC_FALLBACK still wins over the provider.
    conf.mrbcfile = MrbcRb::MrubyBuild::WRAPPER
    # enable_debug adds `-g` to mrbc's options: `-g -S` of several files is reproduced (file name symbol ids, file_syms.rb).
    # The set is the presyms of this fork's bootstrap mrbc, so the output is byte for byte the C mrbc's (3rd/nfcxx's own
    # bootstrap set is mruby's: two ids short). A stale file would only change the placeholder ids, which every gem_init.c
    # overwrites at start-up.
    ENV['MRBC_RB_PRESYM'] ||= File.expand_path('scripts/build/mrbc_rb_presym.txt', __dir__)
  end
end

if wio
  # Cross build for the Wio Terminal (Seeed, ATSAMD51 / Cortex-M4F). Produces a
  # libmruby.a that the PlatformIO firmware (app/wio, platformio.ini) links. The
  # host build above supplies mrbc.
  #
  # NOTE: this is the starting point for the wio port, not a finished, fitting
  # build. The full
  # gem set (onigmo via mruby-onig-regexp, uni-algo) is expected to overrun the
  # 512 KB internal flash; trimming those is a follow-up. It is only built
  # when MRUBY_TARGET=wio, so it never affects the desktop or wasm builds.
  MRuby::CrossBuild.new('wio') do |conf|
    toolchain :gcc

    # A real `pio run -e wio_rgss_boot` link surfaced a whole class of bogus
    # undefined references (__aeabi_read_tp, from stack-protector code no
    # bare-metal newlib here implements) that turned out to have nothing to
    # do with mruby-rgss at all: a bare `arm-none-eabi-gcc` resolves via PATH
    # to this machine's distro package (13.2.1, built with
    # -fstack-protector-strong baked into ITS OWN defaults) rather than
    # PlatformIO's own bundled toolchain (7.2.1, which the final link always
    # uses) -- two different compiler majors, silently disagreeing on ABI
    # and codegen defaults, is not something any amount of flag-matching can
    # paper over. Prefer PlatformIO's own copy so the object files this rake
    # build produces are built by the exact same compiler that links them;
    # fall back to plain PATH resolution (the prior behaviour) where that
    # package isn't installed, e.g. a standalone measurement-only build (see
    # RGSS_WIO_STUB_HEADERS above) never needs a real link to agree with.
    pio_gcc_bin = "#{ENV['HOME']}/.platformio/packages/toolchain-gccarmnoneeabi/bin"
    gcc_prefix = Dir.exist?(pio_gcc_bin) ? "#{pio_gcc_bin}/" : ''
    # WIO_COMPILER_LAUNCHER (CI: sccache) wraps the compilers; the link and archive steps are not cached.
    launcher = ENV['WIO_COMPILER_LAUNCHER'].to_s.empty? ? '' : "#{ENV['WIO_COMPILER_LAUNCHER']} "
    conf.cc.command = "#{launcher}#{gcc_prefix}arm-none-eabi-gcc"
    conf.cxx.command = "#{launcher}#{gcc_prefix}arm-none-eabi-g++"
    conf.linker.command = "#{gcc_prefix}arm-none-eabi-gcc"
    # gcc-ar loads the LTO plugin, so the archive index lists the LTO objects' symbols.
    wio_lto = ENV['WIO_LTO'] != '0'
    conf.archiver.command = "#{gcc_prefix}arm-none-eabi-#{wio_lto ? 'gcc-ar' : 'ar'}"

    # onigmo's (old) config.sub needs a triplet it recognizes to enter
    # cross-compile mode; arm-none-eabi is such a bare-metal triple.
    conf.host_target = 'arm-none-eabi'

    enable_debug

    # enable_debug also appends ` -g` to mrbc's own compile options (default
    # "-B%{funcname} -o-", see mruby's Command::Mrbc#initialize), which embeds
    # line-number/local-variable debug tables in every gem's compiled mrblib
    # bytecode -- the game's own Ruby (mruby-rpg2k, mruby-rgss, mruby-lcf,
    # mruby's own core mrblib, ...), not mruby's C core. Unlike the C-level
    # -g3 kept below (native DWARF, never mapped into RAM -- ELF debug
    # sections sit outside every PT_LOAD segment), mrb_load_irep parses these
    # Ruby-level tables into live heap structures the moment the interpreter
    # boots -- already measured on PSP at
    # roughly 240-350 KB of live RAM for the very same rpg2k+lcf+rgss mrblib
    # stack on PSP, and made this same fix there. Wio never got the sibling
    # fix: real host-side `mrbc` runs on this project's own rpg2k mrblib (16
    # files, minus the debug-menu/battle files already trimmed above) show
    # `-g` alone costs 85,188 bytes on that slice alone, before rgss/lcf/core
    # are even counted -- and unlike PSP's ~24 MB+ budget, wio's 192 KB RAM
    # has nowhere to absorb a boot-time cost of that shape at all (a hidden-RAM
    # bug invisible to every static relink
    # measurement this series relies on; this is the same class of risk).
    conf.mrbc.compile_options =
      conf.mrbc.compile_options.split(' ').reject { |o| o == '-g' }.join(' ')

    # --remove-lv (MRB_DUMP_NO_LVAR) drops a *second* debug-only table, the
    # separate local-variable name array -- it exists purely for
    # introspection/backtraces (`Kernel#local_variables`, a debugger) this
    # firmware never calls, confirmed by grepping every rpg2k/rgss/lcf .rb
    # file for eval/instance_eval/class_eval/binding, all absent. Passing it
    # to mrbc alone does *not* work here, though: this build's own
    # Command::Mrbc#run always adds `-S` (mrbgem.rake's `cdump: true`,
    # mruby's default), which routes through mruby's own src/cdump.c rather
    # than the *binary* .mrb path (src/dump.c) -- and cdump.c's own two
    # `if (irep->lv)` checks never look at MRB_DUMP_NO_LVAR at all, unlike
    # dump.c's `lv_defined = (flags & MRB_DUMP_NO_LVAR) ? FALSE : ...`. A
    # real gap in mruby's own C-struct dumper (confirmed: a real relink with
    # 3rd/mruby/src/cdump.c locally patched to also check the flag recovers
    # a further 43,416 bytes on top of the `-g` strip above), not something
    # fixable from this file alone -- 3rd/mruby is the real upstream
    # mruby/mruby, not a fork this project can push a patch to. Get the same
    # effect from this side of the fence instead: wrap conf.mrbc's own `run`
    # to strip the `<name>_lv_<N>` array mruby's compiler always populates
    # (mrbgems/mruby-compiler/core/codegen.c does this unconditionally for
    # every scope with named locals -- there is no compile-time flag to stop
    # it at the source) out of the C source cdump.c already wrote, the same
    # way a build-time generator is patched rather than the C++ it fed
    # instead of leaving the runtime construction broken.
    conf.mrbc.define_singleton_method(:run) do |out, *args, **kwargs|
      method(:run).super_method.call(out, *args, **kwargs)
      path = out.path
      src = File.read(path)
      src.gsub!(/^mrb_DEFINE_SYMS_VAR\(\w+_lv_\d+, .*\);\n/, '')
      src.gsub!(/^(  )(\w+_lv_\d+),\n/, "\\1NULL,\t\t\t\t\t/* lv */\n")
      File.write(path, src)
    end

    # Cortex-M4F with hardware single-precision FPU. Must be identical on the
    # compile and link lines so the mruby objects match the firmware's ABI.
    cpu_flags = %w[-mcpu=cortex-m4 -mthumb -mfloat-abi=hard -mfpu=fpv4-sp-d16]

    # Dev/measurement escape hatch, a no-op unless set: wio.cxx's real HAL
    # (mruby-rgss/src/wio.cxx) needs Arduino.h/TFT_eSPI.h, which normally only
    # exist inside a PlatformIO build (app/wio's own env:wio already has
    # them). Pointing this at a directory with minimal declaration-only stubs
    # of both lets `MRUBY_TARGET=wio rake` produce a real, complete libmruby.a
    # standalone -- e.g. for a real arm-none-eabi-size measurement -- without
    # a PlatformIO project. NOT suitable for an actual PlatformIO link: TFT_eSPI
    # is a real stateful C++ class (fields, a Print base), and wio.cxx embeds a
    # `TFT_eSPI g_tft` global by value, so the object's size and layout must
    # match the real class exactly -- a declarations-only stub compiles fine
    # but silently gives g_tft the wrong (too small, unrelated) layout, which
    # the real library's own methods then read/write past. See
    # RGSS_WIO_ARDUINO_INCLUDES below for the real-headers alternative this
    # implies. Nothing in this repo sets either by default.
    [conf.cc, conf.cxx].each { |t| t.include_paths << ENV['RGSS_WIO_STUB_HEADERS'] } if ENV['RGSS_WIO_STUB_HEADERS']

    # Real-link escape hatch, a no-op unless set: points wio.cxx's compile at
    # the actual PlatformIO framework headers (Arduino.h, TFT_eSPI.h and their
    # own transitive includes -- CMSIS, the SAMD51 device headers, the board's
    # variant.h) instead of the measurement-only stub above, so the resulting
    # wio.o is truly ABI-compatible with a real `pio run -e wio_rgss_boot`
    # link: same extern "C" linkage and parameter types for pinMode/
    # digitalRead/delay/millis (the stub had the wrong types and was missing
    # extern "C" entirely, so the linker looked for mangled C++ symbols no
    # framework object ever defines), and the same true TFT_eSPI layout.
    # RGSS_WIO_ARDUINO_INCLUDES is a colon-separated list of -I directories --
    # the exact set (extracted from a real `pio run -v` compile of a
    # PlatformIO-framework file, since the PlatformIO package cache paths are
    # host- and package-version-specific and cannot be hardcoded here). The
    # defines below are true Wio Terminal board/toolchain constants, not host
    # paths, so they are hardcoded rather than threaded through the
    # environment -- they only apply once real Arduino headers are actually
    # in play.
    if ENV['RGSS_WIO_ARDUINO_INCLUDES']
      ENV['RGSS_WIO_ARDUINO_INCLUDES'].split(':').each { |p| conf.cxx.include_paths << p }
      conf.cxx.defines +=
        %w[PLATFORMIO=60200 __SAMD51P19A__ SEEED_WIO_TERMINAL SEEED_GROVE_UI_WIRELESS __SAMD51__
           __FPU_PRESENT ARM_MATH_CM4 VARIANT_QSPI_BAUD_DEFAULT=50000000 TXRXLED_ENABLE ROLE=0
           ARDUINO=10805 F_CPU=120000000L USBCON USB_VID=0x2886 USB_PID=0x802D ARDUINO_ARCH_SAMD
           USB_CONFIG_POWER=100]
    end

    # IMPLICIT_STATE (bc2cpp implicit_state.rb): the firmware opens one
    # mrb_state, so the compiled code reads it from a global instead of
    # passing it to every call. BC2CPP_IMPLICIT_STATE=0 turns it off.
    conf.cxx.defines << 'BC2CPP_IMPLICIT_STATE=1'

    # Not gated behind RGSS_WIO_ARDUINO_INCLUDES above: this is a real,
    # always-applicable fix, found the same way (a real `pio run -e
    # wio_rgss_boot` link). GCC's C++11 thread-safe static-local-variable
    # guards (mruby-rgss's stb_image-derived decoders and mruby-lcf's cp932
    # conversion both have function-local statics with non-trivial init)
    # compile, on ARM EABI, to an inline fast path that reads the current
    # thread id via __aeabi_read_tp -- a helper no arm-none-eabi newlib
    # multilib in this toolchain actually defines (single-threaded bare-metal
    # firmware has no thread pointer to read), so the link fails outright.
    # PlatformIO's own Arduino framework compiles already build every C++
    # file with this same flag for the same reason; libmruby.a just never
    # picked it up before there was a real, non-stub link to catch it.
    conf.cxx.flags << '-fno-threadsafe-statics'

    # mruby-lcf and mruby-rgss both need C++17 (uni-algo's own conv.h hard-
    # errors below it, and mruby-lcf/src/lcf.cxx includes <optional>). Every
    # other cross build here (host, wasm) gets this for free because the
    # system/emsdk compiler's OWN default standard happens to already be new
    # enough -- but PlatformIO's bundled arm-none-eabi-g++ is GCC 7.2.1,
    # whose default (gnu++14) is not, and using PlatformIO's own toolchain
    # (see the gcc_prefix comment above) is exactly what surfaced this.
    conf.cxx.flags << '-std=gnu++17'

    # unlike -fno-exceptions (reverted -- mruby's own
    # core needs real C++ exceptions whenever any gem has a C++ source),
    # -fno-rtti has no auto-re-enabling gem-loader hook to fight and no
    # other blocker once lib.cxx's own one real `typeid` use (a
    # per-type diagnostic label on each DataType<T>::data_type)
    # is replaced with a plain static name each wrapped type supplies
    # itself. Matches PlatformIO's own Arduino framework build
    # (platformio.ini's own comment on this).
    conf.cxx.flags << '-fno-rtti'

    [conf.cc, conf.cxx].each do |t|
      t.flags = t.flags.flatten.delete_if { |v| v == '-O0' }
      t.flags += cpu_flags
      # mruby's own gcc.rake defaults to -O3 (dropping only the debug
      # build's -O0 above leaves that -O3 in place, same as PSP's own cross
      # build); PSP has UMD-backed storage to spare, but the Wio Terminal's
      # 512 KB internal flash does not -- a real `pio run -e wio_rgss_boot`
      # link overflows FLASH by over 1.5 MB even before this. -Os (GCC's
      # last -O flag wins) trades some speed for meaningfully smaller code,
      # the same tradeoff PlatformIO's own Arduino framework build already
      # makes for this board. Still nowhere near enough on its own to fit.
      t.flags << '-Os'
      # LTO for libmruby only: its objects carry LTO bytecode that the firmware link (app/wio/lto_link.py)
      # optimises as one unit. The Arduino core must stay non-LTO: its exception_table is referenced by the linker
      # script's KEEP alone, which an LTO'd startup object loses (no vector table, no boot), as
      # scripts/wio/vector_table_check.rb checks. WIO_LTO=0 turns it off.
      t.flags << '-flto' if wio_lto
      # Free: drops the per-object GCC-version comment string.
      t.flags << '-fno-ident'
      # More aggressive than the default -fmerge-constants: deduplicates
      # equal-valued constants across translation units too. GCC's own docs
      # flag this as not strictly conforming for constants whose identity
      # could matter (distinct addresses expected for two "different"
      # equal-valued literals) -- nothing in this project's own code relies
      # on that.
      t.flags << '-fmerge-all-constants'
      # Measurement only: forcing mruby's own core off the
      # real-C++-exception path (see the "Tried and reverted" comment
      # below) needs -fno-exceptions too, once MRUBY_FORCE_NO_CXX_EXCEPTION
      # has kept load_gems.rb from ever calling enable_cxx_exception.
      t.flags << '-fno-exceptions' if ENV['MRUBY_FORCE_NO_CXX_EXCEPTION']
      # Neither this rake-driven compile nor mruby's own gcc.rake defaults set
      # these, so every mrbgem's whole .text/.data/.bss lands in one section
      # per object file -- env:wio_rgss_boot's real link already passes
      # `-Wl,--gc-sections` (PlatformIO's own Arduino build already
      # needs it for the same reason), but that can only drop a section
      # entirely, so one live symbol anywhere in a .o keeps every other
      # unused function and global data table in that same file too. Splitting
      # each function/global into its own section lets --gc-sections actually
      # prune at that granularity instead. Confirmed real, not just reasoned
      # about in the abstract: a real env:wio_rgss_boot link's own flash
      # overflow dropped by 196,012 bytes from this alone, and
      # mruby-rgss/src/iterm.cxx and sixel.cxx (dead PNG/sixel-encoding code
      # on wio -- see terminal.cxx's own file comment) are now provably
      # absent from the linked image's own map file, closing
      # the previously flagged gap without ever needing an explicit
      # PSP_BUILD/WIO_TERMINAL guard on either file.
      t.flags << '-ffunction-sections' << '-fdata-sections'
      # Bare-metal newlib falls through mruby's string.c to a 1 MiB default cap
      # (see below); game data (maps/images loaded as strings, and whole packed
      # archives read in one shot by RGSSAD.open) can exceed that many times
      # over, so disable the cap outright (0 = unlimited), matching what
      # mruby already does for free on Linux/macOS/BSD. Actual RAM fit is a
      # separate concern handled by the streaming rework (P3).
      t.defines << 'MRB_STR_LENGTH_MAX=0'
      # The micro-controller tuning knobs from mruby's own mrbconf.h (the
      # MRB_CONSTRAINED_BASELINE_PROFILE set, minus MRB_NO_METHOD_CACHE which
      # costs dispatch speed on a CPU-bound handheld): a smaller GC heap page
      # (64 vs 1024 objects) cuts the slack an under-filled last page wastes
      # and lets the sweep free a page once its few objects are dead, and a
      # smaller initial khash bucket count (16 vs 32) shrinks the symbol and
      # instance-variable tables that start nearly empty. Both are pure
      # footprint wins with no behaviour change -- the same object graph just
      # allocates in smaller, tighter units.
      t.defines << 'MRB_HEAP_PAGE_SIZE=64'
      # Fixed buffers sized for 192 KB of RAM: mrb_state's tables (12.6 KB at mruby's defaults), a readable IO's read
      # buffer and the symbol name pool's chunk (4 KB each, STDIN's and the first symbol's at boot). The gray stack
      # overflows into a heap rescan (gray_overflow), the caches only miss more, the IO buffer grows when a read needs
      # it and a long symbol name gets a chunk of its own, so results are the same. WIO_STATE_TABLES=default keeps
      # mruby's sizes. MRB_STATE_LAYOUT: platformio.ini repeats the three that size mrb_state, for the app's own code.
      unless ENV['WIO_STATE_TABLES'] == 'default'
        t.defines << 'MRB_GRAY_STACK_SIZE=256' << 'MRB_METHOD_CACHE_SIZE=64' << 'MRB_ROWS_CACHE_SIZE=16'
        t.defines << 'MRB_IO_BUF_SIZE=512' << 'MRB_SYM_POOL_CHUNK_SIZE=1024'
      end
      t.defines << 'KHASH_INITIAL_SIZE=16'
      # KEPT_HINT_BITS (bc2cpp callee_arena.rb): the kept-roots record's hint gets 256 entries instead of 1024, 1.5 KB of
      # .bss; a miss only records a root again. Every unit of the link shares the record, so it is set for all of them.
      t.defines << 'BC2CPP_KEPT_HINT_BITS=8'
      # Schoolbook-only bigint multiply/square/to_s (mruby-bigint MRB_BIGINT_SCHOOLBOOK): the same results, only
      # operands past ~1000 bits get slower, and the Karatsuba/Toom-3/D&C code is not linked. WIO_BIGINT_FAST=1 keeps it.
      t.defines << 'MRB_BIGINT_SCHOOLBOOK' unless ENV['WIO_BIGINT_FAST'] == '1'
      # No lv/debug_info fields in mrb_irep: this build already compiles its
      # Ruby without -g and strips lv (above), and links no compiler/binding.
      # 8 bytes of flash per irep.
      # Not under bc2cpp: the bc2cpp proc stand-ins write irep->lv, which only exists with debug info.
      t.defines << 'MRB_NO_IREP_DEBUG' unless ENV['RPGMAKER_BC2CPP']
      # Mirrors PSP_BUILD below: gates the wio.cxx HAL in the mruby-rgss gem
      # on and the desktop-only sixel/iTerm2 terminal.cxx backend off (that
      # file's own guard is `#if !defined(PSP_BUILD) && !defined(WIO_TERMINAL)`).
      # PlatformIO's app/wio build already defines this for the app half
      # (platformio.ini's `-DWIO_TERMINAL`); this rake-driven libmruby.a needs
      # its own copy since it never sees that build's flags.
      t.defines << 'WIO_TERMINAL'
      # RGSS_WIO_EXTERNAL_HAL=1: the same engine on another Cortex-M4F board (app/sl6806), whose firmware defines
      # wio.hxx's display/input calls and mrb_ro_data_p itself instead of wio.cxx's Wio Terminal ones.
      t.defines << 'RGSS_WIO_EXTERNAL_HAL' if ENV['RGSS_WIO_EXTERNAL_HAL'] == '1'
      # mrb_ro_data_p (mruby-rgss/src/wio.cxx): a String over flash bytes keeps pointing at them instead of copying.
      # mruby's value.h defines mrb_ro_data_p to FALSE unless MRB_LINK_TIME_RO_DATA_P is set too.
      t.defines << 'MRB_USE_CUSTOM_RO_DATA_P' << 'MRB_LINK_TIME_RO_DATA_P'
      # A nested class keeps its outer class instead of a path String (148 of them at the title, about 8 KB); the
      # path is made when something asks for it.
      t.defines << 'MRB_NO_CLASS_PATH_CACHE'
      # mrb_class, mrb_type, mrb_integer_func and mrb_int_value are one out-of-line function each (3rd/mruby common.h).
      t.defines << 'MRB_OUTLINE_HELPERS'
      # Every symbol on wio is a compile-time presym or inline symbol; omit runtime symtbl/symhash interning. Interning
      # any other name raises. WIO_NO_RUNTIME_SYMBOLS=0 keeps the runtime table.
      t.defines << 'MRB_NO_RUNTIME_SYMBOLS' if ENV['WIO_NO_RUNTIME_SYMBOLS'] != '0'
      # No presym name table either (scripts/wio/presym_names.rb turns a log's symbols back into names): a name only
      # becomes a symbol while compiling (3rd/mruby include/mruby/presym/strict.h), and a symbol's text is its number.
      t.defines << 'MRB_NO_PRESYM_NAMES' if ENV['WIO_NO_RUNTIME_SYMBOLS'] != '0' && ENV['WIO_NO_PRESYM_NAMES'] != '0'
      # bc2cpp's declared-type guards are assumptions, not checks (TRUST_DECLARED): the compiled world's RBS declarations
      # are trusted, and a wrong one is undefined behaviour instead of a raised violation. WIO_TRUST_DECLARED=0 keeps them.
      t.defines << 'BC2CPP_TRUST_DECLARED' if ENV['WIO_TRUST_DECLARED'] != '0'
      # The boot's classes can come from a ROM class graph the firmware links (scripts/wio/rom_graph.bash): const in
      # flash, with their changing parts in RAM. Without one linked, every class is on the heap as before.
      t.defines << 'MRB_ROM_CLASS_GRAPH' if rom_class_graph?
      # ROM_CLASS_CELLS (bc2cpp's program_class_slots.rb): the compiled gems' class slots are cells the link makes,
      # const for a class the linked graph holds (scripts/wio/rom_graph_cells.rb).
      t.defines << 'BC2CPP_ROM_CLASS_CELLS' if rom_class_graph?
      # mrbc's own `-g` is stripped (Ruby-level
      # line-number/local-variable debug tables baked into compiled
      # bytecode); enable_debug's `-g3` on this same cc/cxx loop is its
      # harmless C-level sibling (native DWARF, never mapped into RAM -- ELF
      # debug sections sit outside every PT_LOAD segment, same reasoning
      # as on PSP). MRB_DEBUG is a
      # third, different thing enable_debug also defines here: a C
      # preprocessor flag (mruby.h) that turns mrb_assert(...) -- used
      # ~100 times across mruby's own core (vm.c/gc.c/class.c/dump.c/...,
      # not counting mrbgems) -- from a no-op into a real libc assert(),
      # each one a real branch plus a string literal holding the assertion
      # source text and file/line for every call site. Real, unavoidable
      # flash cost for checks that would only ever fire on an actual mruby
      # VM/GC bug (this project's own code, not a game's), which a device
      # with no attached debugger and no serial console wired to it in this
      # firmware could not usefully report anyway -- a failed assert here
      # just calls abort() into nothing. Not part of the mrbc `-g` fix (a
      # different mechanism, mrbc vs cc/cxx), so removed separately.
      t.defines.delete('MRB_DEBUG')
    end
    conf.linker.flags += cpu_flags
    conf.linker.flags << '-flto' if wio_lto

    # Own HAL for mruby-io (see its own file comment): this board's bare
    # newlib is close enough to POSIX for plain file I/O (open/read/write/
    # lseek/fstat/unlink all compile and, with app/wio/src/wio_game_rom.cxx's
    # syscalls linked in by the firmware, work), but has none
    # of hal-posix-io's wider POSIX surface (lstat, symlinks, fork/exec,
    # select) -- and none of that surface is reachable from a real
    # RPG2000/2003 game running through this exporter's own file access
    # anyway. Added before rpg_maker_gems (which pulls in mruby-io itself) so
    # mruby-io's own "no HAL specified" auto-selection never fires here.
    conf.gem "#{MRUBY_ROOT}/../../app/wio/hal-wio-io"

    rpg_maker_gems(conf)
    conf.gem core: 'mruby-bigint' unless wio_integer_model?(conf)
    # Core method-table omission for wio, from lists proven for the wio world (bc2cpp_core_mt_exclude). Under bc2cpp
    # only.
    bc2cpp_core_mt_exclude(conf, world: 'wio') if ENV['RPGMAKER_BC2CPP']
    # VM-free (bc2cpp_vm_free?), as the closed stanza: mruby-enumerator, mruby-string-ext, mruby-symbol-ext and
    # mruby-compar-ext arrive only as dependencies, which mruby resolves after this block, so they are declared here for
    # the mrblib drop to reach them (rpg_maker_gems declares the last two for closed only, in a form compiled_gems.rb reads).
    conf.gem core: 'mruby-enumerator'
    conf.gem core: 'mruby-string-ext'
    conf.gem core: 'mruby-symbol-ext'
    conf.gem core: 'mruby-compar-ext'
    bc2cpp_blank_core_units(conf)
    bc2cpp_drop_mrblib(conf)
    wio_strip_world(conf)

    # Tried and reverted: -fno-exceptions, matching PlatformIO's own Arduino
    # framework build (platformio.ini's own comment on this). This project's
    # own .cxx files (mruby-rgss/src, mruby-lcf/src, app/wio/src) have no
    # try/catch/throw at all, but that turned out not to be the real
    # question -- mruby's own gem loader (lib/mruby/build/load_gems.rb)
    # auto-enables MRB_USE_CXX_EXCEPTION the moment any gem has a .cxx
    # source (mruby-rgss/mruby-lcf/mruby-marshal all do here), which
    # compiles mruby's own core error.c as C++ (build/wio/.../error-cxx.cxx)
    # and implements Ruby's own begin/rescue/ensure -- MRB_TRY/MRB_CATCH,
    # src/throw.h -- as real C++ throw/catch rather than setjmp/longjmp,
    # specifically because longjmp does not run C++ destructors and would
    # leak/corrupt any C++ object on the stack being unwound through. A
    # real, load-bearing use of exceptions this build cannot do without:
    # -fno-exceptions fails to even compile mruby's own core
    # ("'e' was not declared in this scope" inside MRB_CATCH's own
    # expansion). Not attempted further.
  end
end


if maix
  # Cross build for the Sipeed Maix Amigo (Kendryte K210, RV64IMACFD).
  # Produces a libmruby.a that the PlatformIO firmware (app/maix,
  # platformio.ini env:maix_amigo) links; the host build above supplies mrbc.
  #
  # NOTE: like the PSP/Wio builds this is the starting point for the port
  # (see app/maix/README.md), not a finished, linked build. The bring-up
  # firmware links neither libmruby nor any input bridge yet; this cross
  # target exists so the interpreter can be layered on in the next slice.
  # It is only built when MRUBY_TARGET=maix, so it never affects the desktop
  # or wasm builds.
  MRuby::CrossBuild.new('maix') do |conf|
    toolchain :gcc

    # Same two-compiler problem the wio stanza above documents: prefer
    # PlatformIO's own Kendryte toolchain (GCC 8.2.0, the exact compiler the
    # final firmware link uses) so the object files this rake build produces
    # agree with it; fall back to plain PATH resolution (e.g. a hand-
    # installed Kendryte toolchain) where PlatformIO never ran.
    pio_gcc_bin = "#{ENV['HOME']}/.platformio/packages/toolchain-kendryte210/bin"
    gcc_prefix = Dir.exist?(pio_gcc_bin) ? "#{pio_gcc_bin}/" : ''
    conf.cc.command = "#{gcc_prefix}riscv64-unknown-elf-gcc"
    conf.cxx.command = "#{gcc_prefix}riscv64-unknown-elf-g++"
    conf.linker.command = "#{gcc_prefix}riscv64-unknown-elf-gcc"
    conf.archiver.command = "#{gcc_prefix}riscv64-unknown-elf-ar"

    # A triplet mruby's own build (and mruby-io's HAL selection) accepts for
    # a bare-metal cross; the real compiler is still riscv64-unknown-elf-gcc.
    conf.host_target = 'riscv64-unknown-elf'

    enable_debug

    # Strip mrbc's own `-g` (Ruby-level line-number tables baked into the
    # bytecode, parsed into live heap at boot) the same way the psp/wio
    # stanzas do -- see the wio stanza's own comment for the measurement.
    conf.mrbc.compile_options =
      conf.mrbc.compile_options.split(' ').reject { |o| o == '-g' }.join(' ')

    # Drop the local-variable name arrays out of cdump'd sources the same way
    # (same mechanism and reasoning -- see the wio stanza's own comment).
    conf.mrbc.define_singleton_method(:run) do |out, *args, **kwargs|
      method(:run).super_method.call(out, *args, **kwargs)
      path = out.path
      src = File.read(path)
      src.gsub!(/^mrb_DEFINE_SYMS_VAR\(\w+_lv_\d+, .*\);\n/, '')
      src.gsub!(/^(  )(\w+_lv_\d+),\n/, "\\1NULL,\t\t\t\t\t/* lv */\n")
      File.write(path, src)
    end

    # K210 ABI. Must be identical on the compile and link lines so the mruby
    # objects match the firmware's ABI -- mirrors platform-kendryte210's own
    # machine_flags (builder/frameworks/_bare.py), the flags the firmware
    # half already builds with.
    cpu_flags = %w[-mcmodel=medany -mabi=lp64f -march=rv64imafc]

    [conf.cc, conf.cxx].each do |t|
      t.flags = t.flags.flatten.delete_if { |v| v == '-O0' }
      t.flags += cpu_flags
      # -Os like the firmware half (the platform's own _bare.py builds -Os
      # too); with 8 MB of flash this is hygiene rather than the Wio
      # Terminal's survival, but it costs nothing.
      t.flags << '-Os'
      # Free: drops the per-object GCC-version comment string.
      t.flags << '-fno-ident'
      # Deduplicates equal-valued constants across translation units; see
      # the wio stanza's own comment for the (inapplicable here) caveat.
      t.flags << '-fmerge-all-constants'
      # Single-threaded Arduino firmware has no thread pointer for the
      # thread-safe-static-local fast path to read; the wio stanza's own
      # comment covers the failure mode. Verified by every real maix
      # firmware link since (the failure it guards is a link error, so a
      # successful link is the check).
      t.flags << '-fno-threadsafe-statics'
      # The Kendryte link drops every .eh_frame section (its linker script
      # has no output section for them), so mruby's C++-exception control
      # flow (MRB_TRY/MRB_CATCH as real throw/catch) cannot unwind at all --
      # the first rescued Ruby exception kills the firmware, confirmed by
      # actually raising one on-device. Keep load_gems.rb from ever enabling
      # it (see its MRUBY_FORCE_NO_CXX_EXCEPTION escape hatch, which
      # scripts/maix/mruby_build.bash sets) and compile without exceptions
      # instead: setjmp/longjmp, mruby's own portable fallback, needs no
      # unwind tables. Our own .cxx sources use no try/catch/throw (same
      # verification the wio stanza's own "Tried and reverted" comment
      # records), so nothing here misses them.
      t.flags << '-fno-exceptions' if ENV['MRUBY_FORCE_NO_CXX_EXCEPTION']
      # mruby-lcf and mruby-rgss both need C++17 (uni-algo's conv.h hard-
      # errors below it); the platform's bundled GCC 8.2.0 defaults to
      # gnu++14, and the firmware half already passes -std=gnu++17 itself
      # (the platform's own _bare.py CXXFLAGS).
      t.flags << '-std=gnu++17'
      # One section per function/global so the firmware link's own
      # -Wl,--gc-sections (already in the platform's LINKFLAGS) can prune
      # at that granularity -- same reasoning as the wio stanza.
      t.flags << '-ffunction-sections' << '-fdata-sections'
      # Bare-metal newlib falls through mruby's string.c to a 1 MiB default
      # cap; game data loaded as strings can exceed that many times over, so
      # disable the cap outright (0 = unlimited), matching the wio/psp
      # builds. Actual RAM fit is a later slice's concern.
      t.defines << 'MRB_STR_LENGTH_MAX=0'
      # Gates the maix HAL (once it exists) in the mruby-rgss gem on and the
      # desktop-only sixel/iTerm2 terminal.cxx backend off (that file's own
      # guard is `#if !defined(PSP_BUILD) && !defined(WIO_TERMINAL) &&
      # !defined(MAIX_BUILD)`). Like WIO_TERMINAL for the wio build, this
      # rake-driven libmruby.a needs its own copy since it never sees the
      # firmware build's flags.
      t.defines << 'MAIX_BUILD'
      # This toolchain's libstdc++ was configured without C99 stdio, so
      # std::snprintf/vsnprintf/fprintf (used across mruby-rgss) are
      # undeclared even though newlib provides them underneath -- confirmed
      # by compiling, not just reasoned about. Re-enabling the declarations
      # is safe exactly because the functions exist; whether the final
      # firmware link's own newlib stubs satisfy them is re-checked when a
      # firmware first links this archive (same caveat as
      # -fno-threadsafe-statics above). The sibling gap, std::lround
      # (TR1-gated, and the TR1 macro itself cannot go on: newlib genuinely
      # lacks the long-double companions), is handled at the call sites
      # instead: the kept code spells it ::lround, identical everywhere.
      t.defines << '_GLIBCXX_USE_C99_STDIO=1'
      # The same micro-controller knobs as the wio/psp builds above (see the
      # wio stanza's comment): a 256-object GC heap page and 16-entry
      # initial khash buckets, pure footprint wins with no behaviour change.
      t.defines << 'MRB_HEAP_PAGE_SIZE=256'
      t.defines << 'KHASH_INITIAL_SIZE=16'
    end
    conf.linker.flags += cpu_flags

    # Own HAL for mruby-io: same situation as the wio build above (see its
    # comment) -- this board's bare newlib is close enough to POSIX for
    # plain file I/O (open/read/write/lseek/fstat/unlink all compile) but
    # has none of hal-posix-io's wider surface (st_atim, lstat -- confirmed
    # for real on the Kendryte toolchain, same as wio's arm-none-eabi), and
    # none of that surface is reachable from a real RPG2000/2003 game
    # anyway. hal-wio-io is shared as-is despite the name: it is already
    # board-agnostic code (plain newlib syscalls only, plus ENOSYS stubs
    # whose init symbols derive from its directory name), so renaming it
    # would churn the wio build for no behavioural gain. Added before
    # rpg_maker_gems (which pulls in mruby-io itself) so mruby-io's own
    # "no HAL specified" auto-selection never fires here.
    conf.gem "#{MRUBY_ROOT}/../../app/wio/hal-wio-io"

    # The firmware link's --gc-sections (above) then drops a left-out entry's C function too.
    bc2cpp_core_mt_exclude(conf, verify: false, interpreted: true) unless ENV['RPGMAKER_BC2CPP']
    rpg_maker_gems(conf)
  end
end

if closed
  # `closed`: the sealed RPG2000/2003 desktop host, built natively for CI's `bc2cpp-build` job and for
  # local profiling (scripts/bc2cpp/closed_build.bash, docs/ci.md). bc2cpp compiles closed-world builds
  # only, and this is the standard one: the desktop host's gem set with the RPG2000/2003 format alone
  # (rpg_maker_gems with single_format_only), so bc2cpp analyses the program the desktop app runs for an
  # RPG2000/2003 game. A plain host compiler builds it.
  #
  # C++ exceptions are on: bc2cpp's generated C++ lowers block `break`, non-local `return` and `raise`
  # with real C++ throw/catch, which needs MRB_USE_CXX_EXCEPTION. What it checks: the generation of the
  # compiled gems and the compilation of the generated code, with exceptions.
  MRuby::Build.new('closed') do |conf|
    toolchain :gcc

    # enable_debug's -O0 becomes -O1: the generated files are large, and -O1 compiles them faster than -O0 on the
    # CI runner (about 16% less wall time on the closed build in one local pair of runs). BC2CPP_CLOSED_OPTIMIZE=1 drops the flag
    # (leaving mruby's default -O3) for timing and profiling runs (scripts/bc2cpp/trace_host.bash).
    enable_debug
    if ENV['BC2CPP_CLOSED_OPTIMIZE'] == '1'
      [conf.cc, conf.cxx].each { |t| t.flags = t.flags.flatten.delete_if { |v| v == '-O0' } }
    else
      [conf.cc, conf.cxx].each { |t| t.flags = t.flags.flatten.map { |v| v == '-O0' ? '-O1' : v } }
    end
    # The C++ exception mode the generated code assumes (load_gems.rb would also turn it on for the
    # gems' .cxx sources; this says so outright).
    enable_cxx_exception
    # GC_SECTIONS: one section per function and object, so a host that links with -Wl,--gc-sections
    # (scripts/bc2cpp/trace_host.bash, as the wio and maix builds already do) drops what nothing
    # references: a C function whose method-table entry the closed build leaves out, a compiled
    # entry no registration names.
    [conf.cc, conf.cxx].each { |t| t.flags << '-ffunction-sections' << '-fdata-sections' }

    [conf.cc, conf.cxx].each { |t| t.defines << 'MRB_INT32' } if wio_integer_model?(conf)
    # As the wio build: the host sweep plays the class paths that build makes on demand.
    [conf.cc, conf.cxx].each { |t| t.defines << 'MRB_NO_CLASS_PATH_CACHE' }
    # As the wio build: the classes a linked ROM class graph holds (trace_host.bash BC2CPP_HOST_ROM_GRAPH=1).
    [conf.cc, conf.cxx].each { |t| t.defines << 'MRB_ROM_CLASS_GRAPH' } if rom_class_graph?
    bc2cpp_core_mt_exclude(conf)
    rpg_maker_gems(conf)
    conf.gem core: 'mruby-bigint' unless wio_integer_model?(conf)
    # mruby-enumerator arrives only as a dependency (mruby-set, mruby-enum-chain, mruby-enum-lazy), which mruby resolves
    conf.gem core: 'mruby-enumerator'
    # mruby-string-ext arrives only as a dependency, which mruby resolves after this block; declared here so the
    # mrblib drop below reaches it (its Ruby is compiled into core_compiled's class units).
    conf.gem core: 'mruby-string-ext'
    bc2cpp_blank_core_units(conf)
    bc2cpp_drop_mrblib(conf)
  end
end

if psp
  # Cross build for the Sony PlayStation Portable (Allegrex, MIPS32 R4000 with a
  # VFPU). Produces a libmruby.a that the pspdev EBOOT (app/psp, its
  # CMakeLists.txt) links; the host build above supplies mrbc.
  #
  # NOTE: like the Wio build this is the starting point for the port, not a
  # finished, fitting build. The bring-up EBOOT
  # links neither libmruby nor the input bridge yet; this cross target exists so
  # the interpreter can be layered on in the next slice. It is only built when
  # MRUBY_TARGET=psp, so it never affects the desktop or wasm builds.
  MRuby::CrossBuild.new('psp') do |conf|
    toolchain :gcc

    conf.cc.command = 'psp-gcc'
    conf.cxx.command = 'psp-g++'
    conf.linker.command = 'psp-gcc'
    conf.archiver.command = 'psp-ar'

    # onigmo's (old) config.sub needs a triplet it recognizes to enter
    # cross-compile mode; mipsel-unknown-linux keeps the 32-bit little-endian
    # word size and only forces cross mode (the real compiler is still psp-gcc).
    conf.host_target = 'mipsel-unknown-linux'

    enable_debug

    # enable_debug also appends ` -g` to mrbc's own compile options (default
    # "-B%{funcname} -o-", see mruby's Command::Mrbc#initialize), which embeds
    # line-number/local-variable debug tables in every gem's compiled mrblib
    # bytecode -- the game's own Ruby (mruby-rpg2k, mruby-rgss, mruby-lcf, ...),
    # not mruby's C core. Unlike the C-level -g3 kept below (native DWARF, never
    # mapped into RAM -- ELF debug sections sit outside every PT_LOAD segment),
    # mrb_load_irep parses these Ruby-level tables into live heap structures the
    # moment the interpreter boots: measured at roughly 240-350 KB of live RAM
    # for the rpg2k+lcf+rgss mrblib stack alone,
    # against a heap that has to cover the whole game too. It
    # buys nothing on a device with no interactive Ruby debugger attached to it,
    # so strip it from mrbc the same way -O0 is stripped from cc/cxx below.
    # (mruby's own mruby-bin-strip gem -- not part of this project's gem set --
    # removes the same debug tables after the fact and gives byte-identical
    # output to this, so this is equivalent to stripping post-compile.)
    conf.mrbc.compile_options =
      conf.mrbc.compile_options.split(' ').reject { |o| o == '-g' }.join(' ')

    # Allegrex ABI. -G0 disables gp-relative small-data addressing (pspsdk links
    # expect this); PSP_BUILD gates the psp.cxx / psp_input_bridge.cxx HAL in the
    # mruby-rgss gem on. Must be identical on compile and link lines so the mruby
    # objects match the EBOOT's ABI.
    cpu_flags = %w[-G0]

    # pspsdk's own headers (pspctrl.h, pspdisplay.h, pspkernel.h, ... --
    # needed once PSP_BUILD turns on the real psp.cxx / psp_input_bridge.cxx
    # HAL below) live outside psp-gcc's baked-in sysroot; psp-cmake's
    # toolchain file adds this automatically for CMake's own compiles (main.cxx,
    # uni-algo), but this Rakefile drives psp-gcc/psp-g++ directly and
    # gets none of that, so ask pspsdk's own discovery tool for the path
    # instead of hardcoding one.
    pspsdk_include = "#{`psp-config --pspsdk-path`.strip}/include"

    [conf.cc, conf.cxx].each do |t|
      t.flags = t.flags.flatten.delete_if { |v| v == '-O0' }
      t.flags += cpu_flags
      t.include_paths << pspsdk_include
      t.defines << 'PSP_BUILD'
      # newlib on the PSP defines none of __linux__/__APPLE__/__*BSD__, so
      # mruby's string.c falls through to the 1 MiB MRB_STR_LENGTH_MAX cap and
      # rejects larger strings. Game data (maps, images loaded as strings, and
      # whole packed archives read in one shot by RGSSAD.open) can exceed that
      # many times over, so disable the cap outright (0 = unlimited), matching
      # the wasm/Wio builds and what mruby already does for free on
      # Linux/macOS/BSD.
      t.defines << 'MRB_STR_LENGTH_MAX=0'
      # Same micro-controller knobs as the Wio build above (see its comment):
      # a 256-object GC heap page and 16-entry initial khash buckets cut the
      # interpreter's live footprint on the PSP's ~24 MB without any
      # behaviour change.
      t.defines << 'MRB_HEAP_PAGE_SIZE=256'
      t.defines << 'KHASH_INITIAL_SIZE=16'
      # stb_image's FILE*-based stbi_load(path, ...) is only ever called by
      # mruby-mvjs's mvcanvas.cxx (MV/MZ's Image loader); this cross-build
      # excludes mvjs (include_mvjs: false below) and mruby-rgss's own loader
      # always reads bytes itself and decodes via stbi_load_from_memory (see
      # bmp_decode_into, mruby-rgss/src/lib.cxx), so the stdio path is dead
      # code here. Dropping it removes newlib's stdio-backed stb decode path
      # (and the buffered-FILE state it pulls in) from the one PT_LOAD-mapped
      # EBOOT that would otherwise carry it unused.
      t.defines << 'STBI_NO_STDIO'
    end
    conf.linker.flags += cpu_flags

    # Own HAL for mruby-io, as on wio and maix: hal-posix-io needs st_atim, which pspdev's newlib lacks.
    conf.gem "#{MRUBY_ROOT}/../../app/wio/hal-wio-io"

    # Only the table rows go: app/psp links without --gc-sections, so a left-out entry's C function stays.
    bc2cpp_core_mt_exclude(conf, verify: false, interpreted: true) unless ENV['RPGMAKER_BC2CPP']
    rpg_maker_gems(conf, include_mvjs: false)
  end
end

if emscripten
  MRuby::CrossBuild.new('emscripten') do |conf|
    toolchain :clang

    conf.cc.command = 'emcc'
    conf.cxx.command = 'em++'
    conf.linker.command = 'emcc'
    conf.archiver.command = 'emar'

    # autotools inside mruby-onig-regexp needs a `--host` triplet that its
    # (old) config.sub recognizes to enter cross-compilation mode. onigmo's
    # config.sub does not know the real `*-emscripten` system, so use the
    # closest triplet it accepts; it keeps the 32-bit wasm word size and only
    # forces cross-compile mode (the actual compiler is still emcc).
    conf.host_target = 'wasm32-unknown-linux'

    enable_debug

    [conf.cc, conf.cxx].each do |t|
      t.flags = t.flags.flatten.delete_if { |v| v == "-O0" }
      # On native platforms mruby defaults MRB_STR_LENGTH_MAX to 0 (unlimited),
      # but Emscripten defines none of __linux__/__APPLE__/__*BSD__, so
      # string.c falls through to a 1 MiB cap and rejects larger strings with
      # "string too long". Game data (maps, images loaded as strings) routinely
      # exceeds 1 MiB, and RGSSAD.open reads a whole packed archive into a
      # single String, so any fixed cap just moves the crash to a bigger file
      # (e.g. a real archive of 5.5 MiB blew past a prior 4 MiB cap here).
      # Disable the cap outright, matching the native builds.
      t.defines << 'MRB_STR_LENGTH_MAX=0'
    end

    rpg_maker_gems(conf)
  end
end

if android
  # Cross build for Android (NDK, via mruby's own built-in :android toolchain
  # -- tasks/toolchains/android.rake, upstream mruby, not something this
  # project carries). Produces a libmruby.a that app/android's Gradle build
  # links, through root CMakeLists.txt's own ANDROID branch.
  #
  # NOTE: like the Wio and PSP builds, this is the starting point for the
  # port -- a single ABI (arm64-v8a, matching app/android/app/build.gradle's
  # abiFilters) rather than the full armeabi-v7a/arm64-v8a/x86/x86_64 set a
  # Play Store release would ship. Adding a second ABI is a matter of
  # widening both that abiFilters list and the ANDROID_ARCH root
  # CMakeLists.txt is configured with per build -- mruby's own toolchain
  # already parameterizes on it (MRuby::Toolchain::Android::ARCHITECTURES).
  # It is only built when MRUBY_TARGET=android, so it never affects the
  # desktop or wasm builds.
  MRuby::CrossBuild.new('android') do |conf|
    # ANDROID_NDK_HOME/ANDROID_ARCH/ANDROID_PLATFORM come from root
    # CMakeLists.txt's ANDROID branch (the real NDK path and the ABI/API level
    # CMake itself was configured with via android.toolchain.cmake), so this
    # target always matches whatever the surrounding C++ build is doing rather
    # than a second, independently-maintained guess at the same values.
    toolchain :android,
              ndk_home: ENV['ANDROID_NDK_HOME'],
              arch: ENV['ANDROID_ARCH'],
              sdk_version: Integer(ENV.fetch('ANDROID_PLATFORM', '28'))

    # The real triple mruby's :android toolchain targets (aarch64 for
    # arm64-v8a); needed for mruby-onig-regexp's autotools-built onigmo to
    # enter cross-compile mode. Only covers the one ABI this port currently
    # builds -- widening ARCHITECTURES support above needs a matching case
    # here.
    conf.host_target = 'aarch64-linux-android'

    enable_debug

    [conf.cc, conf.cxx].each do |t|
      t.flags = t.flags.flatten.delete_if { |v| v == '-O0' }
      # Bionic (Android's libc) is Linux-based and mruby's string.c already
      # detects __linux__ to default MRB_STR_LENGTH_MAX to unlimited, unlike
      # the Wio/PSP bare-metal targets above -- so no override is needed here.
    end

    rpg_maker_gems(conf)
  end
end

# Builds only the host's gem-free bootstrap mrbc (bin/mrbc, lib/libmruby_core.a,
# include/) -- all the bc2cpp CI check jobs need, without the gem build.
desc 'build only the host bootstrap mrbc'
task host_mrbc: MRuby.targets['host'].mrbcfile

# PRESYM_COMPACT (3rd/mruby lib/mruby/presym.rb): every build's presym names compressed and decoded on demand;
# MRB_PRESYM_COMPACT=0 restores the plain table.
MRuby.targets.each_value { |build| build.presym_compact = ENV['MRB_PRESYM_COMPACT'] != '0' }
