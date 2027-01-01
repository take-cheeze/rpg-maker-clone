#!/usr/bin/env ruby
# frozen_string_literal: true

# The desktop's libmruby on nfcxx's mrbbc runtime instead of the mruby VM (CMake's RPGMAKER_MRBBC): one runtime, its mruby
# C API layer (mruby_compat) and the native gems, under two lowerings of the Ruby, emitted as C:
# - the RPG2000/2003, MV/MZ, U2U, WOLF RPG Editor and Ren'Py closed world;
# - the XP / VX / VX Ace engine in module mode, which nfcast-rb's World adopts and then loads the game's scripts beside
#   (scripts/mrbbc/xp_world.cxx, with the programs it runs them through in xp-tools/).
# The game picks one of the two at startup (src/main.cxx's engine init); the other's code stays unrun, so the two never
# share classes. src/*.cxx compiles against mruby_compat's headers and links this archive.
#
#   ruby scripts/mrbbc/desktop.rb BUILD_DIR
#
# Writes BUILD_DIR/libmruby.a. mrbbc_lower is built into BUILD_DIR/work (BC2CPP_MRBBC_LOWER names another); the Ruby is
# compiled by nfcxx's mrbc_rb (MRBC names another mrbc).
#
# RPGMAKER_MRBBC_TARGET=emscripten builds the browser's archive with emcc instead (CC, CXX and AR name the Emscripten
# tools): the closed world only, lowered for wasm32's 4-byte values and pointers, with the POSIX host layer. The XP / VX
# engine is left out: its scripts' run-time compile has no subprocess in a browser.

require 'etc'
require 'fileutils'
require 'open3'
require 'set'
require 'shellwords'

# the Nix build sandbox has no locale: the Ruby sources are UTF-8, here and in the programs run below
ENV['LC_ALL'] ||= 'C.UTF-8'
Encoding.default_external = Encoding::UTF_8

ROOT = File.expand_path('../..', __dir__)
NFCXX = File.join(ROOT, '3rd/nfcxx')
RT = File.join(NFCXX, 'tests/mrbbc/runtime')
COMPAT = File.join(RT, 'mruby_compat')
require_relative 'world'

abort "usage: #{$PROGRAM_NAME} BUILD_DIR" unless ARGV.size == 1
out = File.expand_path(ARGV[0])
work = File.join(out, 'work')
xp_work = File.join(work, 'xp')
FileUtils.mkdir_p(xp_work)
WASM = ENV['RPGMAKER_MRBBC_TARGET'] == 'emscripten'
abort "RPGMAKER_MRBBC_TARGET=#{ENV['RPGMAKER_MRBBC_TARGET']}: only emscripten" if ENV.fetch('RPGMAKER_MRBBC_TARGET', '') !~ /\A(emscripten)?\z/

# The target's tools: CC, CXX, AR and OBJCOPY, each a command line (a cross build gives the compiler its flags there).
# HOST_CXX builds the lowerer, which runs on the build machine.
def tool(name, default) = Shellwords.split(ENV.fetch(name, default))
CC = tool('CC', 'cc')
CXX = tool('CXX', 'c++')
# Reuse CMake's compiler launcher (e.g. sccache in CI) for -c compilations on native targets; emcc is not supported.
CC_LAUNCHER = WASM ? [] : Shellwords.split(ENV.fetch('CMAKE_C_COMPILER_LAUNCHER', ''))
CXX_LAUNCHER = WASM ? [] : Shellwords.split(ENV.fetch('CMAKE_CXX_COMPILER_LAUNCHER', ''))

# notes: the stderr lines a successful run still shows
def run!(*cmd, notes: nil, **opts)
  stdout, stderr, status = Open3.capture3(*cmd, **opts)
  abort "#{cmd.first(3).join(' ')} failed (#{status.exitstatus}):\n#{stderr}#{stdout}" unless status.success?

  warn stderr.lines.grep(notes).join if notes&.match?(stderr)
  stdout
end

# 1. Only the native gems linked into the desktop archive contribute methods.
external = Dir["#{ROOT}/3rd/mruby-stringio/mrblib/**/*.rb"].sort
# Enumerable is Ruby (mruby's, scripts/mrbbc/mrblib), not a runtime builtin; Enumerable#hash is left out as in the Wio build
# (scripts/wio/mrbbc_mruby.bash)
enum_rb = File.join(work, 'enum.rb')
File.write(enum_rb, File.read(File.join(ROOT, 'scripts/mrbbc/mrblib/enum.rb')).sub(/\n  def hash\n.*?\n  end\n/m, "\n"))
# the closed world. mrbbc has a builtin WeakRef, which its lowering calls by name (__getobj__).
# mruby-rpg2k/mrblib/weakref.rb, the shim for the builds without one, would make that name a program method and take the
# call off the builtin path.
closed_srcs = [enum_rb] + external + closed_world_mrblib_srcs(ROOT)
                                     .reject { |path| path.end_with?('/mruby-rpg2k/mrblib/weakref.rb') }
# RPG Maker MV/MZ: the game's JavaScript runs in nfcast-js (mruby-mvjs/src); only the Ruby host joins the world
closed_srcs += Dir["#{ROOT}/mruby-mvjs/mrblib/*.rb"].sort
# RPG Maker U2U shares the world: it draws through mruby-rgss and has no natives. Its mrbgem.rake's rbfiles order.
closed_srcs += %w[json data runtime].map { |f| "#{ROOT}/mruby-rpgu2u/mrblib/#{f}.rb" }
# WOLF RPG Editor, in mrbgem.rake's load order
closed_srcs += %w[wolf data_wolf data vars save_data interpreter runtime].map { |f| "#{ROOT}/mruby-wolf/mrblib/#{f}.rb" }
# Ren'Py's .rpy and Python are data to this world (expr.rb interprets them); its files in mrbgem.rake's load order,
# without the nfcast-py engine (native_py.rb)
closed_srcs += %w[script atl stage expr archive rpyc runtime transition screen style controls channel audio image layer statement pylib stdlib saves gallery drag model displayable]
               .map { |name| "#{ROOT}/mruby-renpy/mrblib/#{name}.rb" } + ["#{ROOT}/mruby-renpy/mrblib_mrbbc/native_py_off.rb"]
# NScripter: Ruby only, in mrbgem.rake's load order
closed_srcs += %w[nscr archive fonts save plugin interpreter ponscripter lua runtime sound draw menu].map { |f| "#{ROOT}/mruby-nscr/mrblib/#{f}.rb" }
# RPG Tsukuru Dante98 / Dante98 II: OpenDT's engines are native; this is their frame loop
closed_srcs << "#{ROOT}/mruby-dante98/mrblib/dante98.rb"
# the XP module: rgss_library.rb without the fill-ins for mruby (Errno, Module, Time, String, Dir): the runtime has its
# own, and these reopen classes it does not let a program reopen
library = File.join(xp_work, 'rgss_library.rb')
File.write(library, File.read("#{ROOT}/mruby-rpgxp/mrblib/rgss_library.rb")
                        .sub(/^class SystemCallError < StandardError.*?(?=^class Win32API)/m, ''))
xp_files = %w[lib rgss_data rgss_library script_host rgssad].map { |f| "#{ROOT}/mruby-rpgxp/mrblib/#{f}.rb" }
xp_files[2] = library
xp_files << "#{ROOT}/mruby-rpgxp/mrblib/win32api_host.rb"
xp_files << "#{ROOT}/mruby-rpgxp/mrblib/trgssx.rb"
xp_files << "#{ROOT}/mruby-rpgxp/mrblib/tktk_bitmap.rb"
xp_files << "#{ROOT}/mruby-rpgxp/mrblib/user32.rb"
xp_files << "#{ROOT}/mruby-rpgxp/mrblib/gdi32_region.rb"
xp_files << "#{ROOT}/mruby-rpgxp/mrblib/gdi32.rb"
xp_files << "#{ROOT}/mruby-rpgxp/mrblib/win32_system.rb"
xp_files += %w[win32_user rs_input zlib encoding dl].map { |f| "#{ROOT}/mruby-rpgxp/mrblib/#{f}.rb" }
# VX / VX Ace (mruby-rpgvx) run on the same engine: its sources in its gem's load order
vx_files = %w[lib rgss2_data rgss2_runtime rgss_data].map { |f| "#{ROOT}/mruby-rpgvx/mrblib/#{f}.rb" }
xp_srcs = [enum_rb] + external + Dir["#{ROOT}/mruby-rgss/mrblib/*.rb"].sort +
          xp_files + Dir["#{ROOT}/mruby-rpgxp/mrblib_mrbbc/*.rb"].sort + vx_files
# each world's lowering is given the natives of the gems its engines start (the XP engine starts none of MV/MZ's or
# WOLF's)
xp_native_dirs = %w[3rd/mruby-stringio 3rd/mruby-marshal mruby-lcf mruby-rpg2k]
native_dirs = xp_native_dirs + %w[mruby-mvjs mruby-wolf mruby-dante98 mruby-nscr]
# the desktop's own: the terminal displays stay (src/main.cxx offers them), the TTS is the real one (src/voicevox_tts.cxx
# installs a backend), the PSP and M5Stack backends go
gem_srcs_of = lambda do |dirs|
  dirs.flat_map { |dir| Dir["#{ROOT}/#{dir}/src/**/*.{c,cc,cpp,cxx}"] }
      .concat(closed_world_rgss_native_srcs(ROOT)).sort
      .reject { |p| p.match?(%r{/(psp|psp_input_bridge|m5stack)\.cxx\z}) }
      .map { |p| p.end_with?('/tts_off.cxx') ? p.sub(%r{tts_off\.cxx\z}, 'tts.cxx') : p }
end
gem_srcs = gem_srcs_of.call(native_dirs)
gen = File.join(work, 'gen')
FileUtils.mkdir_p(gen)
# ROM_SCHEMA (mruby-lcf/mrbgem.rake): the world reads LCF::Schema through mrblib_rom/schema.rb's handles, whose tables are
# generated here and read by lcf.cxx (LCF_ROM_SCHEMA)
lcf = File.join(ROOT, 'mruby-lcf')
schema_rom = File.join(gen, 'schema_rom.cxx') # .cxx: gen_presym.rb reads its symbols
run!(RbConfig.ruby, File.join(lcf, 'gen_schema_rom.rb'), File.join(lcf, 'mrblib/schema.rb'), File.join(lcf, 'mrblib/lcf.rb'),
     '--cc', schema_rom)
# The presym table of every native source this archive and src/*.cxx compile (scripts/mrbbc/gen_presym.rb's, wider).
presym_dirs = (native_dirs + %w[mruby-rgss .]).map { |d| File.join(ROOT, d, 'src') } + [gen]
run!(RbConfig.ruby, File.join(COMPAT, 'gen_presym.rb'), File.join(gen, 'nfcx_presym.h'), *presym_dirs)
# Resolve ROM method tokens with the same operator spellings as mruby_compat.
symbols = File.read(File.join(gen, 'nfcx_presym.h')).scan(/"([^"]+)", \/\* (MRB_\w+) \*\//).to_h { |name, id| [id, name] }
name_re = /"((?:[^"\\]|\\.)*)"/
define_method = /mrb_define_(?:method|class_method|module_function|private_method|singleton_method)/
symbol_arg = /(MRB_(?:OPSYM|SYM(?:_[QBE])?))\(\s*(\w+)\s*\)/
natives_of = lambda do |paths|
  natives = Set.new
  paths.each do |path|
    src = File.read(path)
    src.scan(/(?:MRB_MT_ENTRY|#{define_method}_(?:id|raw))\s*\([^;]*?,\s*#{symbol_arg}/) do |macro, id|
      natives << symbols.fetch("#{macro}__#{id}")
    end
    src.scan(/#{define_method}\s*\(\s*\w+\s*,[^,;]+,\s*#{name_re}/m) do |m|
      natives << unescape_c_string(m.first)
    end
    src.scan(/mrb_define_alias\s*\(\s*\w+\s*,[^,;]+,\s*#{name_re}/m) { |m| natives << unescape_c_string(m.first) }
  end
  (natives.to_a - %w[new]).sort
end
# a header may define natives too (mruby-rgss/src/plugin_host.hxx); a name the lowering is not told of is refused
native_headers = ->(dirs) { (dirs + %w[mruby-rgss]).flat_map { |dir| Dir["#{ROOT}/#{dir}/src/*.{h,hpp,hxx}"] }.sort }
closed_natives = natives_of.call(gem_srcs + native_headers.call(native_dirs))
xp_natives = (natives_of.call(gem_srcs_of.call(xp_native_dirs) + native_headers.call(xp_native_dirs)) + ['__world_eval']).sort
# NATIVE_OWNERS: every class or module the closed world's C sources could define a method on, so that the lowering binds a
# name a native has too (`size`, `x`) on the classes that are not here (mrbbc_lower --native-owners). C code reaches a class
# by a name or by a field of the state, so the list is every capitalized name the sources spell as a string or a symbol,
# and the core classes whose field they read: more than the owners, which only costs bindings. A class reached with no
# name (the class of a value) is not seen: no source defines a method on one.
CORE_CLASS_FIELDS = {
  'object_class' => 'Object', 'class_class' => 'Class', 'module_class' => 'Module', 'string_class' => 'String',
  'array_class' => 'Array', 'hash_class' => 'Hash', 'integer_class' => 'Integer', 'float_class' => 'Float',
  'symbol_class' => 'Symbol', 'proc_class' => 'Proc', 'range_class' => 'Range', 'nil_class' => 'NilClass',
  'true_class' => 'TrueClass', 'false_class' => 'FalseClass', 'kernel_module' => 'Kernel',
  'eException_class' => 'Exception', 'eStandardError_class' => 'StandardError'
}.freeze
native_owners_of = lambda do |paths|
  owners = Set.new(%w[File IO StringIO])
  paths.each do |path|
    src = File.read(path)
    src.scan(/"((?:[A-Z][A-Za-z0-9_]*)(?:::[A-Z][A-Za-z0-9_]*)*)"/) { |m| owners.merge(m.first.split('::')) }
    src.scan(/MRB_SYM\(\s*([A-Z][A-Za-z0-9_]*)\s*\)/) { |m| owners << m.first }
    CORE_CLASS_FIELDS.each { |field, name| owners << name if src.match?(/->\s*#{field}\b/) }
  end
  owners.to_a.sort
end
# (the app's own sources set constants and call into the world too)
closed_owner_srcs = gem_srcs + native_headers.call(native_dirs) + Dir["#{ROOT}/src/*.{cxx,h,hxx}"].sort +
                    Dir["#{COMPAT}/*.{h,cpp}"].sort
File.write(File.join(work, 'native_owners.txt'), native_owners_of.call(closed_owner_srcs).join("\n") + "\n")
closed_flags_owners = "--native-owners=#{File.join(work, 'native_owners.txt')}"
# TYPE_FLOW: every name the C sources spell, as a string or a symbol, may be a call of a method with arguments the lowering does
# not see, and every `@name` a store (mrbbc_lower --native-names).
native_names_of = lambda do |paths|
  src = paths.map { |path| File.read(path) }.join("\n")
  names = src.scan(/"(@?[A-Za-z_][A-Za-z0-9_]*[?!=]?)"/).flatten
  { '' => '', '_Q' => '?', '_B' => '!', '_E' => '=' }.each do |suffix, mark|
    names += src.scan(/MRB_SYM#{suffix}\(\s*(\w+)\s*\)/).flatten.map { |n| n + mark }
  end
  names += src.scan(/MRB_IVSYM\(\s*(\w+)\s*\)/).flatten.map { |n| "@#{n}" }
  names.uniq.sort
end
File.write(File.join(work, 'native_names.txt'), native_names_of.call(closed_owner_srcs).join("\n") + "\n")
# The engine whose objects only its own Ruby makes and changes (no native, no Marshal.load, not the XP world), and the closed
# world's other engines, which never hold one. A new engine that does hold one must not be in the second list.
TYPE_FLOW_IN = %w[RPG2k RPG2k3 Game LCF].freeze
TYPE_FLOW_APART = %w[Dante98 MV MZ NScr NScripter Tyrano Renpy RenpyVN RPGU2U U2u Wolf WolfRPG].freeze
type_flow_flags = ["--native-names=#{File.join(work, 'native_names.txt')}"] +
                  TYPE_FLOW_IN.map { |m| "--type-flow-in=#{m}" } + TYPE_FLOW_APART.map { |m| "--type-flow-apart=#{m}" }
# scripts/mrbbc/gem_test.rb lowers the gems' tests against the same natives
File.write(File.join(work, 'natives.txt'), closed_natives.join("\n"))
File.write(File.join(xp_work, 'natives.txt'), xp_natives.join("\n"))

# 2. Lower and emit C, the two worlds at once, overlapped with independent codegen/host builds.
# mrbc_rb run by this Ruby, not its `/usr/bin/env ruby` line: the Nix build sandbox has no /usr/bin/env
mrbc = ENV.key?('MRBC') ? [ENV['MRBC']] : [RbConfig.ruby, File.join(NFCXX, 'bc2cpp/tools/mrbc_rb/bin/mrbc_rb')]
lower = ENV.fetch('BC2CPP_MRBBC_LOWER', File.join(work, 'mrbbc_lower'))
lower_dir = File.join(NFCXX, 'tools/mrbbc')
srcs_lower = %w[mrb_rite mrb_lower mrbbc_lower_main].map { |f| File.join(lower_dir, "#{f}.cpp") }
# Start table codegen, Naraku, and (on non-WASM) pathb-cg in parallel with mrbbc_lower and IR lowering.
ENV['MRBBC_NARAKU_DIR'] = File.join(work, 'naraku')
naraku_env = { 'CC' => Shellwords.join(CC), 'AR' => Shellwords.join(tool('AR', 'ar')) }
# Naraku longjmps: the browser's C uses the same exception and longjmp scheme as the runtime (below)
if WASM
  naraku_env['CFLAGS'] = ENV['RPGMAKER_MRBBC_FIBERS'] == 'asyncify' ? '-fexceptions' : '-fwasm-exceptions -sSUPPORT_LONGJMP=wasm'
end
codegen_thread = Thread.new do
  run!({ 'cp932_table' => File.join(ROOT, 'data/unicode-mappings/bestfit932.txt') }, RbConfig.ruby,
       File.join(ROOT, 'mruby-lcf/cp932_to_unicode.rb'), chdir: gen)
  run!({ 'jis0208_table' => File.join(ROOT, 'data/unicode-mappings/JIS0208.TXT') }, RbConfig.ruby,
       File.join(ROOT, 'mruby-rgss/gen_shinonome_data.rb'), chdir: gen)
end
naraku_thread = Thread.new { run!(naraku_env, 'bash', File.join(RT, 'naraku.sh')).lines.map(&:strip) }
tools_out = ENV.fetch('RPGMAKER_XP_TOOLS', File.join(out, 'xp-tools'))
qbe_target = ENV['XP_TOOLS_QBE_TARGET'].to_s
compiler = File.join(tools_out, 'mrbc_rb')
qbe_cmd = File.join(work, 'pathb-cg')
# pathb-cg emits the host's objects unless given the target: the split and the tools' build both run it through this
qbe_for_target = qbe_target.empty? ? qbe_cmd : File.join(work, 'qbe-target')
unless qbe_target.empty?
  File.write(qbe_for_target, "#!/bin/sh\nexec #{Shellwords.escape(qbe_cmd)} -t #{Shellwords.escape(qbe_target)} \"$@\"\n")
  File.chmod(0o755, qbe_for_target)
end
pathb_cg_thread = unless WASM
                    Thread.new do
                      cg_srcs = Dir[File.join(NFCXX, 'tools/{pathb-cg,qbe-as}/*.cpp')].sort
                                   .reject { |s| s.end_with?('/qbe-as/main.cpp', '/qbe-as/lib.cpp') }
                      abort 'nfcxx has no tools/pathb-cg: is 3rd/nfcxx checked out?' if cg_srcs.empty?
                      cg_deps = cg_srcs + Dir[File.join(NFCXX, 'tools/{pathb-cg,qbe-as}/*.h')]
                      if !File.executable?(qbe_cmd) || cg_deps.any? { |f| File.mtime(f) > File.mtime(qbe_cmd) }
                        cg_dir = File.join(work, 'pathb-cg-obj')
                        FileUtils.mkdir_p(cg_dir)
                        host_cxx = tool('HOST_CXX', ENV.fetch('CXX', 'c++'))
                        cg_objs = cg_srcs.map { |s| File.join(cg_dir, "#{s.split('/').last(2).join('-').delete_suffix('.cpp')}.o") }
                        cg_queue = Queue.new
                        cg_srcs.zip(cg_objs).each { |pair| cg_queue << pair }
                        cg_fail = []
                        Array.new([Etc.nprocessors, 8].min) do
                          Thread.new do
                            while (pair = (cg_queue.pop(true) rescue nil)) # rubocop:disable Style/RescueModifier -- empty queue ends worker
                              s, o = pair
                              run!(*CXX_LAUNCHER, *host_cxx, '-O2', '-std=c++17', '-pthread', '-c', s, '-o', o)
                            end
                          rescue RuntimeError => e
                            cg_fail << e.message
                          end
                        end.each(&:join)
                        abort "pathb-cg compile failed:\n#{cg_fail.first}" unless cg_fail.empty?
                        run!(*host_cxx, '-pthread', *cg_objs, '-o', qbe_cmd)
                        FileUtils.rm_rf(cg_dir)
                      end
                    end
                  end
unless ENV.key?('BC2CPP_MRBBC_LOWER')
  tools = lower_dir
  if !File.exist?(lower) || Dir[File.join(tools, '*.[ch]pp')].any? { |f| File.mtime(f) > File.mtime(lower) }
    run!(*tool('HOST_CXX', ENV.fetch('CXX', 'c++')), '-std=c++17', '-O2', "-I#{tools}", '-o', lower, *srcs_lower)
  end
end
# wasm32's ILP32, its 31-bit small integers as the VM's 32-bit mrb_int on the page
word = WASM ? %w[--value=4 --pointer=4] : %w[--value=8 --pointer=8]
# The browser's world is lowered for size, as the Wio build's is: without inline caches, versioned loops and regions, inlined
# entries, Float and multiply fast paths, direct runtime calls and receiver guards, and with one shared flat dispatch. It is
# about a quarter of the default's code, at about the same frame time on the page. RPGMAKER_MRBBC_LOWER_FLAGS replaces these flags.
WASM_LOWER_FLAGS = '--no-ver-loops --no-ver-regions --no-ic --no-enter-inline --no-rt-direct --shared-dispatch ' \
                   '--flat-dispatch --no-flt-inline --no-mul-inline --no-recv-guards'
closed_flags = Shellwords.split(ENV.fetch('RPGMAKER_MRBBC_LOWER_FLAGS', WASM ? WASM_LOWER_FLAGS : ''))
# Desktop and wasm have no --closed-host/--closed-native manifest yet; nfcxx defaults closed_consts and const_final on.
closed_flags << '--no-closed-consts' unless closed_flags.include?('--closed-consts') || closed_flags.include?('--no-closed-consts')
closed_flags << '--no-const-final' unless closed_flags.include?('--no-const-final')
if closed_flags.any? { |f| f.start_with?('--prune-uncalled') }
  # the names C code may call by name: the string literals and MRB_SYM names of every source this archive and the app compile
  csrc = (presym_dirs + [COMPAT, RT]).flat_map { |d| Dir["#{d}/**/*.{c,cc,cpp,cxx,h,hxx}"] }.map { |f| File.read(f) }.join("\n")
  keep = csrc.scan(/"([A-Za-z_][A-Za-z0-9_]*[?!=]?)"/).flatten
  { '' => '', '_Q' => '?', '_B' => '!', '_E' => '=' }.each do |suffix, mark|
    keep += csrc.scan(/MRB_[IOS]?SYM#{suffix}\((\w+)\)/).flatten.map { |n| n + mark }
  end
  File.write(File.join(work, 'keep_names.txt'), keep.uniq.sort.join("\n") + "\n")
  closed_flags << "--keep-names=#{File.join(work, 'keep_names.txt')}"
end
# LCF's event accessors, called from the closed world without a native's frame (lcf_modfn.cxx defines the entries, declared in
# the header the world's C includes)
# (copied, as that directory's nfcx_presym.h is not this build's)
FileUtils.cp(File.join(ROOT, 'scripts/mrbbc/include/nfcx_modfn_shims.h'), gen)
modfn_h = File.read(File.join(gen, 'nfcx_modfn_shims.h'))
modfn = modfn_h.scan(/^int nfcx_modfn_(lcf_(\w+))\(MV\* ret,\s+([^)]*)\);/)
               .map { |symbol, method, params| "LCF #{method} #{symbol} #{params.split(',').size}" }
raise 'nfcx_modfn_shims.h has a declaration not of the form read here' unless modfn.size == modfn_h.scan(/^int /).size
File.write(File.join(work, 'module_natives.txt'), modfn.join("\n") + "\n")
closed_flags << "--module-natives=#{File.join(work, 'module_natives.txt')}"
closed_flags.push(closed_flags_owners, *type_flow_flags) unless ENV['RPGMAKER_MRBBC_NATIVE_OWNERS'] == '0'
# No native here has a name like `size` or `<<` on Array, String or Hash, so those need no lookup; the runtime refuses a native
# that breaks this. (Not in the browser's world, which is lowered for size.)
closed_flags << '--no-core-natives' unless WASM
# A whole-program optimization the lowering turned off, with the call that did it: one new call in any engine's Ruby slows
# them all, and nothing else shows it. (The XP world is a module, which has none of them.)
LOWER_NOTES = /: off \(|direct_static_sends: 0 sends/
# As one C file of 270 MB the closed world takes the compiler over 20 minutes and 10 GB: it is written and compiled in
# pieces. (The browser's stays whole: it is lowered for size, and emcc's per-chunk overhead makes splitting slower.)
split_c_script = File.join(NFCXX, 'scripts/pathb-c-split.rb')
split_qbe_script = File.join(NFCXX, 'scripts/pathb-qbe-split.rb')
split_qbe = !WASM && !File.exist?(split_c_script) && File.exist?(split_qbe_script)
split_world = !WASM && (File.exist?(split_c_script) || split_qbe)

# pathb-cg's AArch64 backend does not support -p (PIC); when a PIC shared link
# is required (Android) keep the world single-TU and compile it with the C
# compiler so -fPIC applies, instead of emitting non-PIC objects via qbe split.
qbe_pic = !qbe_target.empty? && Shellwords.join(CC).include?('-fPIC')
if qbe_pic && split_qbe
  split_qbe = false
  split_world = !WASM && File.exist?(split_c_script)
end
reuse_world = ENV['RPGMAKER_MRBBC_REUSE_WORLD'].to_s
if WASM && !reuse_world.empty? && File.exist?(File.join(reuse_world, 'world.c')) &&
   File.exist?(File.join(reuse_world, 'xp', 'world.c'))
  # JSPI and Asyncify lower identical Ruby sources with identical flags; copy the already-emitted C worlds.
  FileUtils.cp(File.join(reuse_world, 'world.c'), File.join(work, 'world.c'))
  FileUtils.cp(File.join(reuse_world, 'xp', 'world.c'), File.join(xp_work, 'world.c'))
else
  worlds_to_lower = [[work, closed_srcs, closed_natives, closed_flags]]
  worlds_to_lower << [xp_work, xp_srcs, xp_natives, ['--module=0,0']]
  worlds_to_lower.map do |dir, srcs, natives, mode|
    Thread.new do
      # the sources as one program (mrbc compiles several files as their concatenation), with their debug information: the
      # lowering keeps each frame's file and line (--source-positions; caller, and RGSS::ErrorReport's script location)
      run!(*mrbc, '-g', '-o', File.join(dir, 'world.mrb'), *srcs)
      # --sym-names: the natives intern names from C (mrb_iv_get, mrb_funcall), so every symbol keeps its string
      ir = run!(lower, *word, '--source-positions', '--sym-names', *mode, *natives.map { |n| "--native-method=#{n}" },
                File.join(dir, 'world.mrb'), notes: (LOWER_NOTES if dir == work))
      File.write(File.join(dir, 'world.ir'), ir)
      next if split_world && dir == work

      File.write(File.join(dir, 'world.c'),
                 run!(RbConfig.ruby, File.join(NFCXX, 'scripts/pathb-c-emit.rb'), File.join(dir, 'world.ir')))
    end
  end.each(&:join)
end

# 3. Compile and link.
codegen_thread.join
naraku_inc, naraku_lib = naraku_thread.value
pathb_cg_thread&.join
# MRBBC_ENC_MRUBY and MRBBC_ENV_WRITABLE: mruby's strings (no encoding errors, no transcoding) and ENV, as the VM's;
# MRBBC_SOURCE_POSITIONS: the frame records the worlds' --source-positions lowering fills (every unit agrees on their size)
# MRBBC_PACK_LONG=4: pack's `l!` is 32-bit Windows' long, as the games' scripts pack structures for their DLLs
defines = %w[-DMRBBC_ENC_MRUBY=1 -DMRBBC_ENV_WRITABLE=1 -DMRBBC_SOURCE_POSITIONS=1 -DLCF_ROM_SCHEMA=1 -DRPGMAKER_MRBBC=1
             -DMRBBC_PACK_LONG=4
             -DRPG2K_SEALED_HOST=1 -DMRUBY_RELEASE_MAJOR=4 -DMRUBY_RELEASE_MINOR=0]
# wasm keeps a C function's locals off the stack a conservative scan reads, so the browser's collector has the precise roots
# (the lowered frames, and the arena for the natives' objects: mruby_compat's nfcx_ruby_enter)
defines += if WASM
             # the fibers' switch: JSPI, or Asyncify for the browsers without it (RPGMAKER_MRBBC_FIBERS=asyncify)
             %W[-DMRBBC_VALUE=4 -DMRBBC_GC_CONSERVATIVE=0 -DMRBBC_HOST_IO=1
                -DMRBBC_FIBER_#{ENV['RPGMAKER_MRBBC_FIBERS'] == 'asyncify' ? 'ASYNCIFY' : 'JSPI'}=1]
           else
             %w[-DMRBBC_VALUE=8 -DMRBBC_GC_CONSERVATIVE=1 -DMRBBC_LIBUV=1]
           end
# the page's settings (CMakeLists.txt's EMSCRIPTEN branch): SDL's ports, and wasm's exceptions and longjmp (JS's under
# Asyncify, which does not support wasm's)
if WASM
  defines += ENV['RPGMAKER_MRBBC_FIBERS'] == 'asyncify' ? %w[-fexceptions] : %w[-fwasm-exceptions -sSUPPORT_LONGJMP=wasm]
  defines += %w[-sUSE_SDL=2 -sUSE_SDL_MIXER=2 -sSDL2_MIXER_FORMATS=ogg,mid]
end
includes = [gen, COMPAT, RT, File.join(ROOT, 'mruby-rgss/src'), File.join(ROOT, 'mruby-lcf/src'),
            File.join(ROOT, 'mruby-rpg2k/src'), File.join(ROOT, '3rd/mruby-marshal/include'), File.join(ROOT, '3rd/uni-algo/include'),
            File.join(ROOT, '3rd/stb'), File.join(ROOT, 'include')].map { |d| "-I#{d}" }
# MV / MZ's JavaScript engine (mruby-mvjs): nfcxx's nfcast-js behind QuickJS's API, which the host sources are written
# to (mruby-mvjs/src/nfcast/quickjs.h). Its sources join the archive.
nfcast_js = ENV.fetch('RPGMAKER_NFCAST_JS_DIR', File.join(NFCXX, 'lib/ast/js'))
unless File.exist?(File.join(nfcast_js, 'nfcast_js.hpp'))
  abort "no nfcast-js at #{nfcast_js} (3rd/nfcxx predates it; RPGMAKER_NFCAST_JS_DIR names another)"
end
includes += ["-I#{File.join(ROOT, 'mruby-mvjs/src/nfcast')}", "-I#{nfcast_js}"]
# \p{...} in regular expressions takes naraku's Unicode tables, when nfcxx's naraku submodule is checked out
naraku = File.expand_path('../../../3rd/naraku', nfcast_js)
if File.exist?(File.join(naraku, 'src/encoding/charset/generated/char_prop_range_unicode.h'))
  defines << '-DNFCAST_JS_NARAKU'
  includes << "-I#{naraku}"
end
includes << "-I#{File.join(ROOT, '3rd/opendt/src')}"
# RPGMAKER_MVJS_EFFEKSEER=1: CMake built Effekseer (EFFEKSEER_LIBS), so mvefk.cxx compiles the renderer against it
# (as mruby-mvjs/mrbgem.rake's GLES3 branch)
if ENV['RPGMAKER_MVJS_EFFEKSEER'] == '1'
  efk = File.join(ROOT, '3rd/effekseer/Dev/Cpp')
  includes += %w[Effekseer EffekseerRendererCommon EffekseerRendererGL].map { |d| "-I#{File.join(efk, d)}" }
  defines += %w[-D__EFFEKSEER_RENDERER_GLES3__ -DMVJS_EFFEKSEER_BUILD_ENABLED]
end
# src/main.cxx's gem entry points (the mruby build generates them): the shared gems, then the engine's natives (RPG2k's,
# MV/MZ's or WOLF's) and the closed world's top level, which defines every class and method; or the XP engine's adoption
init = File.join(gen, 'mrbbc_desktop_init.c')
File.write(init, <<~C)
  #include "mruby.h"
  void mrb_mruby_stringio_gem_init(mrb_state *M);
  void mrb_mruby_marshal_gem_init(mrb_state *M);
  void mrb_mruby_lcf_gem_init(mrb_state *M);
  void mrb_mruby_rgss_gem_init(mrb_state *M);
  void mrb_mruby_rpg2k_gem_init(mrb_state *M);
  void mrb_mruby_rpgxp_engine_adopt(mrb_state *M);
  void closed_irep_0(MV *ret);
  void rpg_maker_init_shared_gems(mrb_state *M) {
    mrb_mruby_stringio_gem_init(M);
    mrb_mruby_marshal_gem_init(M);
    mrb_mruby_lcf_gem_init(M);
    mrb_mruby_rgss_gem_init(M);
  }
  void mrb_mruby_mvjs_gem_init(mrb_state *M);
  void mrb_mruby_wolf_gem_init(mrb_state *M);
  void mrb_mruby_dante98_gem_init(mrb_state *M);
  void mrb_mruby_nscr_gem_init(mrb_state *M);
  /* the engine family this process runs: 1 the closed world, 2 the XP engine. The two number their methods alike, so
     only one may run (scripts/mrbbc/xp_world.cxx's mrbbc_user_call). */
  static int family;
  static void enter(mrb_state *M, int f) {
    if (family && family != f)
      mrb_raise(M, mrb_class_get(M, "NotImplementedError"), "an XP / VX game and another engine in one process");
    family = f;
  }
  static void run_world(mrb_state *M) {
    static int done;
    MV ret = mrb_nil_value();
    enter(M, 1);
    if (done) return;
    done = 1;
    closed_irep_0(&ret);
  }
  void rpg_maker_init_rpg2k_gem(mrb_state *M) {
    mrb_mruby_rpg2k_gem_init(M);
    run_world(M);
  }
  void rpg_maker_init_mvjs_gem(mrb_state *M) {
    mrb_mruby_mvjs_gem_init(M);
    run_world(M);
  }
  void rpg_maker_init_rpgu2u_gem(mrb_state *M) { rpg_maker_init_rpg2k_gem(M); }
  void rpg_maker_init_wolf_gem(mrb_state *M) {
    mrb_mruby_wolf_gem_init(M);
    run_world(M);
  }
  void rpg_maker_init_dante98_gem(mrb_state *M) {
    mrb_mruby_dante98_gem_init(M);
    run_world(M);
  }
  void rpg_maker_init_renpy_gem(mrb_state *M) {
    run_world(M);
  }
  void rpg_maker_init_nscr_gem(mrb_state *M) {
    mrb_mruby_nscr_gem_init(M);
    run_world(M);
  }
  void rpg_maker_init_rpgxp_gem(mrb_state *M) {
    enter(M, 2);
    mrb_mruby_rpgxp_engine_adopt(M);
  }
  void rpg_maker_init_rpgvx_gem(mrb_state *M) { rpg_maker_init_rpgxp_gem(M); }
C
cxx_srcs = gem_srcs.reject { |p| p.end_with?('.c') } +
           [File.join(COMPAT, 'mruby_c.cpp'), File.join(gen, 'cp932.cc'), File.join(gen, 'shinonome.cxx'), schema_rom]
c_srcs = gem_srcs.select { |p| p.end_with?('.c') } + [init]
nfcast = File.join(NFCXX, 'lib/ast/rb')
xp_c = File.read(File.join(xp_work, 'world.c'))
# a lowered function returns void, or int (a status); reused wasm xp/world.c already has `static`
count = ->(kind) { xp_c.scan(/^(?:static )?(?:void|int) mrb_#{kind}(\d+)\(/).flatten.map(&:to_i).max.to_i + 1 }
includes += ["-I#{nfcast}"]
# the glue and the World; their settings are the runtime's
# (the browser's are typed, so more of them: fewer, each about 200 bytes of the page; nfcast_rb.cpp's static build)
defines += ["-DNFCAST_RB_TRAMPOLINES=#{WASM ? 2048 : 8192}", "-DNFCAST_RB_ROOT=#{NFCXX.inspect}", "-DXP_METHODS=#{count.call('m')}",
            "-DXP_BLOCKS=#{count.call('b')}"]
cxx_srcs += [File.join(ROOT, 'scripts/mrbbc/xp_world.cxx'), File.join(ROOT, 'scripts/mrbbc/lcf_modfn.cxx'), File.join(nfcast, 'nfcast_rb.cpp')]
cxx_srcs += Dir[File.join(nfcast_js, '*.cpp')].sort
# NScripter's Lua (mruby-nscr/src/nslua.cxx) is nfcxx's, without its compiling tiers
nfcast_lua = File.join(NFCXX, 'lib/ast')
includes += ["-I#{nfcast_lua}", "-I#{File.join(NFCXX, 'tools/lua54bc')}"]
lua_srcs = %w[core ops parse nodes lib bytecode notier].map { |n| File.join(nfcast_lua, "nfcast_#{n}.cpp") }
lua_srcs << File.join(NFCXX, 'tools/lua54bc/lua54_chunk.cpp')
cxx_srcs += lua_srcs
cxx20 = lua_srcs + [File.join(ROOT, 'mruby-nscr/src/nslua.cxx')]
if WASM
  # the browser has no dlsym, and calls a pointer only with its callee's signature: the interpreter calls the runtime
  # through a table of it (nfcast_rb_static.hpp), written from mrbrt.h
  defines << '-DNFCAST_RB_STATIC_CALLS=1'
  run!(RbConfig.ruby, File.join(nfcast, 'gen_static_table.rb'), File.join(gen, 'nfcast_rb_static_table.inc'), 'mrbbc_',
       File.join(RT, 'mrbrt.h'))
  table = File.join(gen, 'nfcast_rb_static.cpp')
  File.write(table, <<~CPP)
    extern "C" {
    #include "mrbrt.h"
    }
    #include "nfcast_rb_static.hpp"
    static const nfcast_rb::StaticSym kSyms[] = {
    #include "nfcast_rb_static_table.inc"
    };
    NFCAST_RB_STATIC_LOOKUP(kSyms)
  CPP
  cxx_srcs << table
  # The XP world's functions made local (the C the desktop's objcopy makes them local in its object): only its entries
  # meet the closed world's at the link
  File.write(File.join(xp_work, 'world.c'), xp_c.gsub(/^(void|int) (mrb_[mkb]\d)/, 'static \\1 \\2'))
end
jobs = []
objects = []
# the natives and the runtime, which every call of the world goes through; for size under Asyncify, whose instrumentation
# adds about half again and must stay below Cloudflare's 25 MiB a file
opt = WASM && ENV['RPGMAKER_MRBBC_FIBERS'] == 'asyncify' ? '-Oz' : '-O2'
# the browser's world is sized for a download (RPGMAKER_MRBBC_WORLD_OPT overrides its level)
world_opt = ENV.fetch('RPGMAKER_MRBBC_WORLD_OPT', WASM ? '-Os' : '-O1')
cxx_srcs.uniq.each_with_index do |src, i|
  obj = File.join(work, "#{i}_#{File.basename(src)}.o")
  objects << obj
  std = cxx20.include?(src) ? '-std=gnu++20' : '-std=gnu++17'
  jobs << [*CXX_LAUNCHER, *CXX, std, opt, '-w', *defines, *includes, '-c', src, '-o', obj]
end
c_srcs.each_with_index do |src, i|
  obj = File.join(work, "c#{i}_#{File.basename(src)}.o")
  objects << obj
  jobs << [*CC_LAUNCHER, *CC, '-std=gnu11', opt, '-w', *defines, *includes, '-c', src, '-o', obj]
end
# the runtime's host I/O (files, the clock) is libuv's, or plain POSIX calls' with RPGMAKER_MRBBC_HOST_IO=posix (a
# target without libuv: Android) and in the browser (Emscripten's file system)
posix_io = WASM || ENV['RPGMAKER_MRBBC_HOST_IO'] == 'posix'
uv_cflags = posix_io ? [] : Shellwords.split(run!('pkg-config', '--cflags', 'libuv'))
[['mrbrt.c', ["-I#{naraku_inc}", *uv_cflags]], [posix_io ? 'mrbrt_posix.c' : 'mrbrt_uv.c', uv_cflags]].each do |name, extra|
  obj = File.join(work, "#{name}.o")
  objects << obj
  jobs << [*CC_LAUNCHER, *CC, '-std=gnu99', opt, '-w', *defines, "-I#{RT}", *extra, '-c', File.join(RT, name), '-o', obj]
end
# The two worlds' entries, renamed apart (closed_* and xp_*); the runtime's calls into the program go to the one that
# runs (scripts/mrbbc/xp_world.cxx defines the process's). Every other symbol of a world is made local, so the two
# worlds' numbered functions do not meet at the link.
ENTRIES = %w[mrbbc_user_call mrbbc_user_call_kw mrbbc_user_yield mrb_irep_0].freeze
worlds = { 'closed' => work, 'xp' => xp_work }
pieces = File.join(work, 'world-c')
split_cmd = nil
world_objects = worlds.map do |prefix, dir|
  obj = File.join(dir, 'world.c.o')
  renames = ENTRIES.map { |n| "-D#{n}=#{prefix}_#{n.delete_prefix('mrbbc_').delete_prefix('mrb_')}" }
  compile = [*CC_LAUNCHER, *CC, '-std=gnu99', world_opt, '-w', *defines, "-I#{RT}", "-I#{gen}", *renames]
  if split_world && dir == work
    FileUtils.rm_rf(pieces)
    if split_qbe
      split_cmd = [RbConfig.ruby, split_qbe_script, "--cg=#{qbe_for_target}",
                   File.join(dir, 'world.ir'), pieces]

    else
      split_cmd = [RbConfig.ruby, split_c_script, "--cc=#{Shellwords.join(compile)}",
                   File.join(dir, 'world.ir'), pieces]
    end
  else
    # Queue large single-file worlds first to minimize tail latency.
    jobs.unshift([*compile, '-c', File.join(dir, 'world.c'), '-o', obj])
  end
  [prefix, obj]
end
# nfcast-rb's World, its runtime entries renamed for xp_world.cxx to call
world_cpp = File.join(work, 'nfcast_rb_world.cpp.o')
objects << world_cpp
jobs << [*CXX_LAUNCHER, *CXX, '-std=gnu++17', opt, '-w', *defines, *includes,
         '-Dmrbbc_user_call=nfcast_world_user_call', '-Dmrbbc_user_yield=nfcast_world_user_yield', '-c',
         File.join(nfcast, 'nfcast_rb_world.cpp'), '-o', world_cpp]
# Emscripten fetches and builds SDL's ports at their first use, and parallel first uses race on the download
if WASM
  warm = File.join(work, 'ports.c')
  File.write(warm, "#include <SDL_mixer.h>\n")
  run!(*CC, *defines, '-c', warm, '-o', "#{warm}.o")
end
# Overlap native XP tools (mrbc_rb) with the runtime/gem C++ compiles on non-WASM targets.
xp_tools_thread = unless WASM
                    FileUtils.mkdir_p(tools_out)
                    if qbe_target.empty?
                      FileUtils.cp(lower, File.join(tools_out, 'mrbbc_lower'))
                    else
                      jobs << [*CXX, '-std=c++17', '-O2', "-I#{lower_dir}", *tool('XP_TOOLS_LDFLAGS', ''), '-o',
                               File.join(tools_out, 'mrbbc_lower'), *srcs_lower]
                    end
                    inputs = Dir[File.join(NFCXX, '{bc2cpp/tools/{mrbc_rb,bc2cpp,script_world},tests/mrbbc/runtime}/**/*.{rb,c,h}'),
                                 File.join(NFCXX, 'scripts/pathb-qbe-emit.rb')] + [lower]
                    if !File.executable?(compiler) || inputs.any? { |f| File.mtime(f) > File.mtime(compiler) }
                      Thread.new do
                        # build.rb runs the generator with no target option
                        env = { 'QBE' => qbe_for_target, 'BC2CPP_MRBBC_LOWER' => lower }
                        env['MRBBC_HOST_BACKEND'] = 'posix' if posix_io
                        if CC.size > 1
                          # build.rb runs CC as one word
                          cc = File.join(work, 'tools-cc')
                          File.write(cc, "#!/bin/sh\nexec #{Shellwords.join(CC)} \"$@\"\n")
                          File.chmod(0o755, cc)
                          env['CC'] = cc
                        end
                        run!(env, RbConfig.ruby, File.join(NFCXX, 'bc2cpp/tools/mrbc_rb/native/build.rb'), '-o', compiler)
                      end
                    end
                  end
failures = []
queue = Queue.new
jobs.each { |j| queue << j }
workers = Array.new([Etc.nprocessors, 8].min) do
  Thread.new do
    while (job = (queue.pop(true) rescue nil))
      _o, err, status = Open3.capture3(*job)
      failures << "#{job[-3]}:\n#{job.first(4).join(" ")}\n#{err.lines.first(20).join}" unless status.success?
    end
  end
end
workers.each(&:join)
abort "compile failures (#{failures.size}):\n#{failures.join("\n")}" unless failures.empty?
# Run split script with the full machine after the C++ jobs so it does not compete for CPU/RAM.
if split_cmd
  pathb_cg_thread&.join if split_qbe
  run!(*split_cmd)
end
if split_world
  run!(*CC, '-r', '-nostdlib', '-o', File.join(work, 'world.c.o'), "@#{File.join(pieces, 'objects.txt')}")
  FileUtils.rm_rf(pieces)
end
world_objects.each do |prefix, obj|
  # the browser's XP world is local by its C (above)
  next objects << obj if WASM

  local = File.join(File.dirname(obj), 'world.o')
  redef = if split_qbe && prefix == 'closed'
            ENTRIES.flat_map { |n| ['--redefine-sym', "#{n}=#{prefix}_#{n.delete_prefix('mrbbc_').delete_prefix('mrb_')}"] }
          else
            []
          end
  keep = ENTRIES.flat_map { |n| ['--keep-global-symbol', "#{prefix}_#{n.delete_prefix('mrbbc_').delete_prefix('mrb_')}"] }
  run!(*tool('OBJCOPY', 'objcopy'), *redef, *keep, obj, local)
  objects << local
end

# Naraku's objects join the archive, so the link needs only it. Its members repeat base names across directories, which
# `ar x` would overwrite: the objects are taken from its build tree.
rx_objects = Dir[File.join(work, 'naraku/naraku/build/static/**/*.o')].sort
lib = File.join(out, 'libmruby.a')
FileUtils.rm_f(lib)
run!(*tool('AR', 'ar'), 'rcs', lib, *objects, *rx_objects)
# the archive's members: scripts/mrbbc/gem_test.rb links them with a gem's tests in place of a world
File.write(File.join(work, 'objects.txt'), (objects + rx_objects).join("\n"))
puts lib
if WASM
  # the browser's script compiler (scripts/mrbbc/xp_tools.rb), next to the page (skipped by the Asyncify fallback, which
  # shares the JSPI build's xp-tools)
  unless ENV['RPGMAKER_MRBBC_SKIP_XP_TOOLS'] == '1'
    run!({ 'BC2CPP_MRBBC_LOWER' => lower }, RbConfig.ruby, File.join(ROOT, 'scripts/mrbbc/xp_tools.rb'), File.dirname(out))
  end
  exit
end
xp_tools_thread&.join
