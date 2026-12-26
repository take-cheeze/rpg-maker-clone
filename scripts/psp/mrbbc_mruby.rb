#!/usr/bin/env ruby
# frozen_string_literal: true

# The PSP's libmruby on nfcxx's mrbbc runtime instead of the mruby VM (app/psp's RPG2K_PSP_MRBBC): the RPG2000/2003
# closed world lowered for ILP32 (--value=4 --pointer=4) and compiled by nfcxx's own code generator for the PSP
# (tools/pathb-cg's mips_psp, 3rd/nfcxx/docs/notes/pathb-psp.md; PSP_WORLD_BACKEND=c emits C for psp-gcc instead, as
# before), the runtime, its mruby C API layer (mruby_compat) and the native gems, cross-compiled with psp-gcc. XP / VX need nfcast-rb's run-time loader, which
# the PSP cannot host, so only RPG2k is in the world (app/psp/main.cxx reports the others as unsupported).
#
#   ruby scripts/psp/mrbbc_mruby.rb BUILD_DIR
#
# Writes BUILD_DIR/libmruby.a and BUILD_DIR/gen/nfcx_presym.h (main.cxx compiles against it). Needs psp-gcc, psp-g++,
# psp-ar and psp-config on PATH, a host C++ compiler for mrbbc_lower, and Ruby >= 3.4 for nfcxx's mrbc_rb (MRBC names
# another mrbc).

require 'etc'
require 'fileutils'
require 'open3'
require 'set'

ROOT = File.expand_path('../..', __dir__)
NFCXX = File.join(ROOT, '3rd/nfcxx')
RT = File.join(NFCXX, 'tests/mrbbc/runtime')
COMPAT = File.join(RT, 'mruby_compat')
require_relative '../mrbbc/world'

abort "usage: #{$PROGRAM_NAME} BUILD_DIR" unless ARGV.size == 1
out = File.expand_path(ARGV[0])
work = File.join(out, 'work')
gen = File.join(out, 'gen')
FileUtils.mkdir_p([work, gen])

def run!(*cmd, **opts)
  stdout, stderr, status = Open3.capture3(*cmd, **opts)
  abort "#{cmd.first(3).join(' ')} failed (#{status.exitstatus}):\n#{stderr}#{stdout}" unless status.success?

  stdout
end

# 1. The closed world, as the desktop's (scripts/mrbbc/desktop.rb) without its other engines. mrbbc has a builtin WeakRef,
# which its lowering calls by name: mruby-rpg2k/mrblib/weakref.rb would take the call off the builtin path.
enum_rb = File.join(work, 'enum.rb')
File.write(enum_rb, File.read(File.join(ROOT, 'scripts/mrbbc/mrblib/enum.rb')).sub(/\n  def hash\n.*?\n  end\n/m, "\n"))
srcs = [enum_rb] + Dir["#{ROOT}/3rd/mruby-stringio/mrblib/**/*.rb"].sort +
       closed_world_mrblib_srcs(ROOT).reject { |path| path.end_with?('/mruby-rpg2k/mrblib/weakref.rb') }
# the PSP's HAL stays (PSP_BUILD), the other boards' and the TTS backend go (tts_off.cxx is the no-op RGSS::Tts)
gem_dirs = %w[3rd/mruby-stringio 3rd/mruby-marshal mruby-lcf mruby-rpg2k mruby-rgss]
gem_srcs = (gem_dirs
  .flat_map { |dir| Dir["#{ROOT}/#{dir}/src/**/*.{c,cc,cpp,cxx}"] })
           .reject { |p| p.match?(%r{/(m5stack|wio|wio_audio|wio_input_bridge|tts|psp_io_stubs)\.cxx?\z}) }.sort

# ROM_SCHEMA (mruby-lcf/mrbgem.rake): the world reads LCF::Schema through mrblib_rom/schema.rb's handles
lcf = File.join(ROOT, 'mruby-lcf')
schema_rom = File.join(gen, 'schema_rom.cxx')
run!(RbConfig.ruby, File.join(lcf, 'gen_schema_rom.rb'), File.join(lcf, 'mrblib/schema.rb'), File.join(lcf, 'mrblib/lcf.rb'),
     '--cc', schema_rom)
presym_dirs = gem_dirs.map { |d| File.join(ROOT, d, 'src') } +
              [File.join(ROOT, 'app/psp'), gen]
run!(RbConfig.ruby, File.join(COMPAT, 'gen_presym.rb'), File.join(gen, 'nfcx_presym.h'), *presym_dirs)
symbols = File.read(File.join(gen, 'nfcx_presym.h')).scan(%r{"([^"]+)", /\* (MRB_\w+) \*/}).to_h { |name, id| [id, name] }
name_re = /"((?:[^"\\]|\\.)*)"/
define_method = /mrb_define_(?:method|class_method|module_function|private_method|singleton_method)/
symbol_arg = /(MRB_(?:OPSYM|SYM(?:_[QBE])?))\(\s*(\w+)\s*\)/
# a header may define natives too (mruby-rgss/src/plugin_host.hxx); the lowering refuses a call of a name it is not told of
native_headers = gem_dirs.flat_map { |dir| Dir["#{ROOT}/#{dir}/src/**/*.{h,hpp,hxx}"] }.sort
natives = Set.new
(gem_srcs + native_headers).each do |path|
  src = File.binread(path) # (bytes: a source's encoding is not the locale's)
  src.scan(/(?:MRB_MT_ENTRY|#{define_method}_(?:id|raw))\s*\([^;]*?,\s*#{symbol_arg}/) do |macro, id|
    natives << symbols.fetch("#{macro}__#{id}")
  end
  src.scan(/#{define_method}\s*\(\s*\w+\s*,[^,;]+,\s*#{name_re}/m) { |m| natives << unescape_c_string(m.first) }
  src.scan(/mrb_define_alias\s*\(\s*\w+\s*,[^,;]+,\s*#{name_re}/m) { |m| natives << unescape_c_string(m.first) }
end
natives = (natives.to_a - %w[new]).sort

# 2. Lower for ILP32 and emit C.
mrbc = ENV.fetch('MRBC', File.join(NFCXX, 'bc2cpp/tools/mrbc_rb/bin/mrbc_rb'))
tools = File.join(NFCXX, 'tools/mrbbc')
lower = File.join(work, 'mrbbc_lower')
if !File.exist?(lower) || Dir[File.join(tools, '*.[ch]pp')].any? { |f| File.mtime(f) > File.mtime(lower) }
  run!(ENV.fetch('HOST_CXX', 'c++'), '-std=c++17', '-O2', "-I#{tools}", '-o', lower,
       *%w[mrb_rite mrb_lower mrbbc_lower_main].map { |f| File.join(tools, "#{f}.cpp") })
end
program = File.join(work, 'world.rb')
File.write(program, srcs.map { |p| File.read(p).chomp + "\n" }.join)
run!(mrbc, '-o', File.join(work, 'world.mrb'), program)
natives_txt = File.join(work, 'natives.txt')
File.write(natives_txt, natives.join("\n") + "\n")
# Every byte of .text is live RAM on the PSP, so the world takes the Wio's size-over-speed lowering
# (scripts/wio/mrbbc_mruby.bash): 3.7 MB of MIPS code. The default lowering is four times the C, and inline caches alone
# add 2 MB of code and 1.4 MB of BSS for a fifth off a map frame.
size = %w[--no-ic --no-ver-loops --no-ver-regions --no-enter-inline --no-rt-direct --shared-dispatch --flat-dispatch
          --no-flt-inline --no-mul-inline]
# --sym-names: see scripts/mrbbc/desktop.rb
ir = run!(lower, '--value=4', '--pointer=4', '--sym-names', *size, "--native-methods=#{natives_txt}", File.join(work, 'world.mrb'))
File.write(File.join(work, 'world.ir'), ir)
backend = ENV.fetch('PSP_WORLD_BACKEND', 'pathb')
abort "PSP_WORLD_BACKEND is pathb or c, not #{backend}" unless %w[pathb c].include?(backend)
if backend == 'c'
  world = File.join(work, 'world.c')
  File.write(world, run!(RbConfig.ruby, File.join(NFCXX, 'scripts/pathb-c-emit.rb'), File.join(work, 'world.ir')))
else
  # nfcxx's code generator, built by the host's C++ compiler at its first use. Smaller than psp-gcc -Os's code
  # (3,363,421 bytes loaded against 3,735,681). --gc-data: without the strings of symbol names that nothing names, which
  # a C compiler drops (78 KB). The converter walks the world's largest functions by recursion: it needs all the stack
  # it may have.
  world = File.join(work, 'world.s')
  run!({ 'CXX' => ENV.fetch('HOST_CXX', 'c++') }, RbConfig.ruby, File.join(NFCXX, 'scripts/pathb-cg.rb'), '--quiet')
  stack = Process.getrlimit(Process::RLIMIT_STACK)[1]
  run!({ 'RUBY_THREAD_VM_STACK_SIZE' => (1 << 30).to_s }, RbConfig.ruby, File.join(NFCXX, 'scripts/pathb-ssa-build'),
       '--no-unwind', '--gc-data', '--target=mips_psp', '-o', world, File.join(work, 'world.ir'), rlimit_stack: [stack, stack])
end

# 3. Cross-compile.
run!({ 'cp932_table' => ENV.fetch('cp932_table', File.join(ROOT, 'data/unicode-mappings/bestfit932.txt')) },
     RbConfig.ruby, File.join(lcf, 'cp932_to_unicode.rb'), chdir: gen)
run!({ 'jis0208_table' => ENV.fetch('jis0208_table', File.join(ROOT, 'data/unicode-mappings/JIS0208.TXT')) },
     RbConfig.ruby, File.join(ROOT, 'mruby-rgss/gen_shinonome_data.rb'), chdir: gen)
cc = ENV.fetch('PSP_CC', 'psp-gcc')
cxx = ENV.fetch('PSP_CXX', 'psp-g++')
ar = ENV.fetch('PSP_AR', 'psp-ar')
pspsdk = run!('psp-config', '--pspsdk-path').strip
# -G0: pspsdk's libraries use no gp-relative small data (app/psp/CMakeLists.txt). STBI_NO_STDIO: mruby-rgss decodes from
# memory only. A section for each function and object: the EBOOT's link leaves out what nothing reaches (--gc-sections in
# app/psp/CMakeLists.txt), above all of the runtime, which is one file.
flags = %W[-G0 -Os -ffunction-sections -fdata-sections -DPSP_BUILD -DSTBI_NO_STDIO -DMRBBC_VALUE=4 -DMRBBC_GC_CONSERVATIVE=1 -DMRBBC_COMPAT_INT32=1 -DRPGMAKER_MRBBC=1
           -DLCF_ROM_SCHEMA=1 -DRPG2K_SEALED_HOST=1 -DMRUBY_RELEASE_MAJOR=4 -DMRUBY_RELEASE_MINOR=0
           -I#{pspsdk}/include]
includes = [gen, COMPAT, RT, File.join(ROOT, 'mruby-rgss/src'), File.join(ROOT, 'mruby-lcf/src'),
            File.join(ROOT, 'mruby-rpg2k/src'), File.join(ROOT, '3rd/mruby-marshal/include'),
            File.join(ROOT, '3rd/uni-algo/include'), File.join(ROOT, '3rd/stb'), File.join(ROOT, 'include')].map { |d| "-I#{d}" }
# app/psp/main.cxx's gem entry points (the mruby build's gem init calls them from mrb_open): the shared gems, then
# RPG2k's natives and the world's top level, which defines every class and method
init = File.join(gen, 'mrbbc_psp_init.c')
File.write(init, <<~C)
  #include "mruby.h"
  void mrb_mruby_stringio_gem_init(mrb_state *M);
  void mrb_mruby_marshal_gem_init(mrb_state *M);
  void mrb_mruby_lcf_gem_init(mrb_state *M);
  void mrb_mruby_rgss_gem_init(mrb_state *M);
  void mrb_mruby_rpg2k_gem_init(mrb_state *M);
  void mrb_irep_0(MV *ret);
  void rpg_maker_init_shared_gems(mrb_state *M) {
    mrb_mruby_stringio_gem_init(M);
    mrb_mruby_marshal_gem_init(M);
    mrb_mruby_lcf_gem_init(M);
    mrb_mruby_rgss_gem_init(M);
  }
  void rpg_maker_init_rpg2k_gem(mrb_state *M) {
    MV ret = mrb_nil_value();
    mrb_mruby_rpg2k_gem_init(M);
    mrb_irep_0(&ret);
  }
C
jobs = []
objects = []
add = lambda do |compiler, std, src, extra = []|
  obj = File.join(work, "#{objects.size}_#{File.basename(src)}.o")
  objects << obj
  jobs << [compiler, std, *flags, *extra, '-c', src, '-o', obj]
end
cxx_srcs = gem_srcs.reject { |p| p.end_with?('.c') } +
           [File.join(COMPAT, 'mruby_c.cpp'), File.join(gen, 'cp932.cc'), File.join(gen, 'shinonome.cxx'), schema_rom]
# The drawing is a frame's other hot path: -O2, as the VM build compiles every gem (mruby's -O3), for 150 KB.
hot = %w[gfx_own.cxx lib.cxx psp.cxx].map { |f| File.join(ROOT, 'mruby-rgss/src', f) }
cxx_srcs.each { |src| add.call(cxx, '-std=gnu++17', src, ['-w', *(hot.include?(src) ? ['-O2'] : []), *includes]) }
(gem_srcs.select { |p| p.end_with?('.c') } + [init]).each { |src| add.call(cc, '-std=gnu11', src, ['-w', *includes]) }
# The runtime's file system is newlib's POSIX layer (pspsdk's libcglue); Regexp is Naraku's only if the world names it.
# mruby's strings and ENV, as the VM build's (scripts/mrbbc/desktop.rb).
rt_flags = ["-I#{RT}", '-DMRBBC_HOST_IO=1', '-DMRBBC_LIBUV=1', '-DMRBBC_ENC_MRUBY=1', '-DMRBBC_ENV_WRITABLE=1']
rx_objs = []
if ir.match?(/\(string "(Regexp|URI|grapheme_clusters)\\000"\)/)
  # -fno-pic: naraku's Makefile asks for -fPIC, which the PSP's static link has no use for
  rx_inc, _rx_lib = run!({ 'CC' => cc, 'AR' => ar, 'CFLAGS' => '-G0 -Os -fno-pic -ffunction-sections -fdata-sections' },
                            'bash', File.join(RT, 'naraku.sh'), File.join(work, 'naraku')).lines.map(&:strip)
  rt_flags << "-I#{rx_inc}"
  # its members repeat base names, which `ar x` would overwrite: the objects come from its build tree
  rx_objs = Dir[File.join(work, 'naraku/naraku/build/static/**/*.o')]
else
  rt_flags << '-DMRBBC_NO_REGEXP=1'
end
# The runtime's dispatch is the hot path: -O2 takes a fifth off a map frame for 250 KB. A map frame reads more constants and
# methods than the small-target lookup caches hold (about 200 KB of tables here), and the shared send sites take a table of
# inline caches.
add.call(cc, '-std=gnu99', File.join(RT, 'mrbrt.c'),
         ['-w', '-O2', '-DMRBBC_LOOKUP_CACHE=4096', '-DMRBBC_CONST_CACHE=4096', '-DMRBBC_SEND_CACHE=1024', *rt_flags])
add.call(cc, '-std=gnu99', File.join(RT, 'mrbrt_posix.c'), ['-w', "-I#{RT}"])
# (-O2 is for the assembler here: it fills the delay slots)
add.call(cc, '-std=gnu99', world, backend == 'c' ? ['-w', "-I#{RT}"] : ['-O2'])
failures = []
queue = Queue.new
jobs.each { |j| queue << j }
Array.new([Etc.nprocessors, 16].min) do
  Thread.new do
    while (job = (queue.pop(true) rescue nil))
      _o, err, status = Open3.capture3(*job)
      failures << "#{job[-3]}:\n#{err.lines.first(30).join}" unless status.success?
    end
  end
end.each(&:join)
abort "compile failures (#{failures.size}):\n#{failures.join("\n")}" unless failures.empty?

lib = File.join(out, 'libmruby.a')
FileUtils.rm_f(lib)
run!(ar, 'rcs', lib, *objects, *rx_objs)
puts lib
