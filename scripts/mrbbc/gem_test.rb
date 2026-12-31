#!/usr/bin/env ruby
# frozen_string_literal: true

# The gems' unit tests (mruby-*/test) on nfcxx's mrbbc instead of mruby's `rake test`, as the desktop
# (scripts/mrbbc/desktop.rb) runs each engine:
# - a closed-world engine's gem: one program of the gem's mrblib and its dependencies', the assertions of
#   scripts/mrbbc/test/assert.rb and the gem's test/*.rb, lowered as a closed world and linked with the desktop's archive
#   in place of its world, and with the gem's test natives (test/*.c, test/*.cxx);
# - the XP / VX engine's gems: the desktop's archive as it is, its engine running the test files as a game's script
#   sections, compiled at run time into nfcast-rb's World (scripts/mrbbc/xp_world.cxx).
#
#   ruby scripts/mrbbc/gem_test.rb DESKTOP_DIR OUT_DIR [--lib LIB]... [--xp-tools DIR] [GEM...]
#
# DESKTOP_DIR is desktop.rb's BUILD_DIR. LIB: a library the natives call (uni-algo, GLES), linked after the
# archive. DIR: desktop.rb's RPGMAKER_XP_TOOLS (DESKTOP_DIR/xp-tools by default). GEM defaults to every gem below. A
# test the runtime cannot pass yet is listed in scripts/mrbbc/test/known_failures.txt: the run fails on any other
# failure, and on a listed test that passes.

require 'etc'
require 'fileutils'
require 'open3'
require 'set'
require 'shellwords'

ROOT = File.expand_path('../..', __dir__)
NFCXX = File.join(ROOT, '3rd/nfcxx')
RT = File.join(NFCXX, 'tests/mrbbc/runtime')
COMPAT = File.join(RT, 'mruby_compat')
require_relative 'world'

args = ARGV.dup
link_libs = []
while (i = args.index('--lib'))
  link_libs << args[i + 1]
  args.slice!(i, 2)
end
xp_tools = nil
if (i = args.index('--xp-tools'))
  xp_tools = File.expand_path(args[i + 1])
  args.slice!(i, 2)
end
abort "usage: #{$PROGRAM_NAME} DESKTOP_DIR OUT_DIR [--lib LIB]... [--xp-tools DIR] [GEM...]" if args.size < 2
desk = File.expand_path(args.shift)
xp_tools ||= File.join(desk, 'xp-tools')
out = File.expand_path(args.shift)
desk_work = File.join(desk, 'work')

def run!(*cmd, **opts)
  stdout, stderr, status = Open3.capture3(*cmd, **opts)
  raise "#{cmd.first(3).join(' ')} failed (#{status.exitstatus}):\n#{stderr}#{stdout}" unless status.success?

  stdout
end

def gem_rb(gem, *names)
  names.map { |n| File.join(ROOT, gem, 'mrblib', "#{n}.rb") }
end

rgss = Dir[File.join(ROOT, 'mruby-rgss/mrblib/*.rb')].sort
# Each gem's world: its mrblib after its dependencies', as mrbgem.rake loads them, in the desktop's variants: mruby-lcf's
# ROM schema, mruby-rpg2k without the WeakRef shim (mrbbc has a builtin one), Ren'Py without nfcast-py.
WORLDS = {
  'mruby-lcf' => lcf_mrblib_srcs(ROOT).sort,
  'mruby-rgss' => rgss,
  'mruby-rpg2k' => closed_world_mrblib_srcs(ROOT)
    .reject { |path| path.end_with?('/mruby-rpg2k/mrblib/weakref.rb') },
  'mruby-mvjs' => rgss + Dir[File.join(ROOT, 'mruby-mvjs/mrblib/*.rb')].sort,
  'mruby-rpgu2u' => rgss + gem_rb('mruby-rpgu2u', *%w[json data runtime]),
  'mruby-wolf' => rgss + gem_rb('mruby-wolf', *%w[wolf data_wolf data vars save_data interpreter runtime]),
  'mruby-nscr' => rgss + gem_rb('mruby-nscr', *%w[nscr archive fonts save plugin interpreter ponscripter lua runtime sound draw menu]),
  'mruby-renpy' => rgss + gem_rb('mruby-renpy', *%w[script atl stage expr archive rpyc runtime transition screen style
                                                  controls channel audio image layer statement pylib stdlib saves gallery drag model displayable]) +
    [File.join(ROOT, 'mruby-renpy/mrblib_mrbbc/native_py_off.rb')]
}.freeze
XP_GEMS = %w[mruby-rpgxp mruby-rpgvx].freeze
gems = args.empty? ? WORLDS.keys + XP_GEMS : args
gems.each { |g| abort "#{g}: no mrbbc test program" unless WORLDS.key?(g) || XP_GEMS.include?(g) }

FileUtils.mkdir_p(out)
# every world starts as the desktop's do (Enumerable, StringIO), with mruby's StopIteration#result, which mruby-lcf's
# loops read
stop_iteration = File.join(out, 'stop_iteration.rb')
File.write(stop_iteration, File.read(File.join(ROOT, 'scripts/mrbbc/mrblib/10error.rb'))[/^class StopIteration\b.*?^end\n/m])
prelude = [File.join(desk_work, 'enum.rb')] + Dir["#{ROOT}/3rd/mruby-stringio/mrblib/**/*.rb"].sort + [stop_iteration]
lower = File.join(desk_work, 'mrbbc_lower')
mrbc = ENV.fetch('MRBC', File.join(NFCXX, 'bc2cpp/tools/mrbc_rb/bin/mrbc_rb'))
defines = %w[-DMRBBC_VALUE=8 -DMRBBC_GC_CONSERVATIVE=1 -DMRBBC_LIBUV=1 -DMRBBC_ENC_MRUBY=1 -DMRBBC_ENV_WRITABLE=1
             -DMRBBC_SOURCE_POSITIONS=1 -DLCF_ROM_SCHEMA=1 -DRPGMAKER_MRBBC=1 -DRPG2K_SEALED_HOST=1 -DMRUBY_RELEASE_MAJOR=4 -DMRUBY_RELEASE_MINOR=0]
includes = [File.join(desk_work, 'gen'), COMPAT, RT] +
           %w[mruby-rgss/src mruby-lcf/src mruby-rpg2k/src include 3rd/stb].map { |d| File.join(ROOT, d) }
includes = includes.map { |d| "-I#{d}" }
cc = Shellwords.split(ENV.fetch('CC', 'cc'))
cxx = Shellwords.split(ENV.fetch('CXX', 'c++'))
cc_launcher = Shellwords.split(ENV.fetch('CMAKE_C_COMPILER_LAUNCHER', ''))
cxx_launcher = Shellwords.split(ENV.fetch('CMAKE_CXX_COMPILER_LAUNCHER', ''))
test_jobs = [Etc.nprocessors, Integer(ENV.fetch('MRBBC_TEST_JOBS', '3'))].min
closed_gems = gems.reject { |g| XP_GEMS.include?(g) }
xp_gems = gems.select { |g| XP_GEMS.include?(g) }
combine = closed_gems.size > 1 && ENV.fetch('MRBBC_GEM_TESTS', '').empty? && ENV['MRBBC_COMBINED_TESTS'] != '0'
# mruby-mvjs's WebGL renderer (mvgl.cxx) calls EGL and GLES, as the desktop's link has them (CMakeLists.txt's GL_LIBS)
gl, _err, gl_status = Open3.capture3('pkg-config', '--libs', 'egl', 'glesv2')
gl = gl_status.success? ? Shellwords.split(gl) : %w[-lEGL -lGLESv2]
libs = ['-Wl,--start-group', *link_libs, '-Wl,--end-group', *gl, *Shellwords.split(run!('pkg-config', '--libs', 'libuv'))]

# the desktop's archive without its closed world, whose entries (desktop.rb renames them closed_*) a test program's are
objects = File.read(File.join(desk_work, 'objects.txt')).split("\n") - [File.join(desk_work, 'world.o')]
archive = File.join(out, 'libmruby-tests.a')
if !File.exist?(archive) || objects.any? { |o| File.mtime(o) > File.mtime(archive) }
  FileUtils.rm_f(archive)
  run!(ENV.fetch('AR', 'ar'), 'rcs', archive, *objects)
end
ENTRIES = %w[mrbbc_user_call mrbbc_user_call_kw mrbbc_user_yield mrb_irep_0].freeze
native_name = /mrb_define_(?:method|class_method|module_function|singleton_method)\s*\(\s*\w+\s*,[^,;]+,\s*"([^"]+)"/m

main_src = File.join(__dir__, 'test/main.cxx')
section_names = Hash.new { |h, k| h[k] = {} }
# A test file's top-level statements, cut before each statement that follows an `assert`: [[the assert's name, source]].
def assert_chunks(path)
  require 'prism'
  lines = File.readlines(path)
  body = Prism.parse_file(path).value.statements.body
  chunks = []
  first = 0
  body.each_with_index do |node, i|
    next unless node.is_a?(Prism::CallNode) && node.receiver.nil? && node.name == :assert

    stop = i + 1 < body.size ? body[i + 1].location.start_line - 1 : lines.size
    arg = node.arguments&.arguments&.first
    name = arg.is_a?(Prism::StringNode) ? arg.unescaped : "#{File.basename(path)}:#{node.location.start_line}"
    chunks << [name, lines[first...stop].join]
    first = stop
  end
  chunks << ["#{File.basename(path)}:#{first + 1}", lines[first..].join] if lines[first..].any? { |l| l.match?(/^\s*[^#\s]/) }
  chunks
end
# nfcast-rb finds the runtime's functions with dlsym, as in the desktop's link (cmake/mrbbc-desktop.cmake)
link = lambda do |exe, objs, lib|
  run!(*cxx, '-rdynamic', '-o', exe, *objs, '-Wl,--whole-archive', lib, '-Wl,--no-whole-archive', *libs, '-ldl',
       '-lpthread')
end
# Compiles and links one closed-world mrbbc test executable for +srcs+ and +test_natives+.
compile_closed = lambda do |dir, srcs, test_natives, init_flags|
  FileUtils.mkdir_p(dir)
  exe = File.join(dir, 'test')
  program = File.join(dir, 'test.rb')
  text = srcs.map { |p| "#{p}\n#{File.read(p)}" }.join
  inputs = srcs + test_natives + [main_src, archive, lower, __FILE__]
  return [exe] if File.exist?(exe) && File.exist?(program) && File.read(program) == text &&
                  inputs.all? { |p| File.mtime(p) <= File.mtime(exe) }

  File.write(program, text)
  natives = File.read(File.join(desk_work, 'natives.txt')).split("\n") +
            test_natives.flat_map { |p| File.read(p).scan(native_name).flatten }
  # the files as one program, with their positions (as desktop.rb's world)
  run!(mrbc, '-g', '-o', File.join(dir, 'test.mrb'), *srcs)
  ir = run!(lower, '--value=8', '--pointer=8', '--source-positions', '--sym-names', *natives.uniq.map { |n| "--native-method=#{n}" },
            File.join(dir, 'test.mrb'))
  File.write(File.join(dir, 'test.ir'), ir)
  entry = ->(n) { "closed_#{n.delete_prefix('mrbbc_').delete_prefix('mrb_')}" }
  # Split and compile in parallel at -O0 by default: a single-TU combined test world at -O1 takes ~18 min on 1 core.
  world_opt = ENV.fetch('MRBBC_TEST_WORLD_OPT', '-O0')
  world_cc = [*cc_launcher, *cc, '-std=gnu99', world_opt, '-w', *defines, "-I#{RT}",
              *ENTRIES.map { |n| "-D#{n}=#{entry.call(n)}" }]
  pieces = File.join(dir, 'world-c')
  FileUtils.rm_rf(pieces)
  split_jobs = combine ? Etc.nprocessors : [Etc.nprocessors / test_jobs, 1].max
  split_c_script = File.join(NFCXX, 'scripts/pathb-c-split.rb')
  split_qbe_script = File.join(NFCXX, 'scripts/pathb-qbe-split.rb')
  split_qbe = !File.exist?(split_c_script) && File.exist?(split_qbe_script)
  if split_qbe
    cg_bin = File.join(desk_work, 'pathb-cg')
    run!(RbConfig.ruby, split_qbe_script, "--jobs=#{split_jobs}", "--cg=#{cg_bin}",
         File.join(dir, 'test.ir'), pieces)
  else
    run!(RbConfig.ruby, split_c_script, "--jobs=#{split_jobs}",
         "--cc=#{Shellwords.join(world_cc)}", File.join(dir, 'test.ir'), pieces)
  end
  run!(*cc, '-r', '-nostdlib', '-o', File.join(dir, 'world.c.o'), "@#{File.join(pieces, 'objects.txt')}")
  FileUtils.rm_rf(pieces)
  # the program's other symbols stay local: the archive has the XP engine's world
  redef = split_qbe ? ENTRIES.flat_map { |n| ['--redefine-sym', "#{n}=#{entry.call(n)}"] } : []
  run!(ENV.fetch('OBJCOPY', 'objcopy'), *redef, *ENTRIES.flat_map { |n| ['--keep-global-symbol', entry.call(n)] },
       File.join(dir, 'world.c.o'), File.join(dir, 'world.o'))
  objs = [File.join(dir, 'world.o'), File.join(dir, 'main.o')]
  run!(*cxx_launcher, *cxx, '-std=gnu++17', '-O1', *defines, *init_flags, *includes, '-c', main_src, '-o', objs.last)
  test_natives.each_with_index do |src, i|
    if src.end_with?('.c')
      # mruby_compat's C API is C++: the C file compiles as C++, its functions with C linkage, its mruby headers
      # included first so that they stay C++
      wrapper = File.join(dir, "native#{i}.cxx")
      File.write(wrapper, File.read(src).scan(/^#include <mruby[^>]*>$/).join("\n") +
                          "\nextern \"C\" {\n#include #{src.inspect}\n}\n")
      src = wrapper
    end
    objs << File.join(dir, "native#{i}.o")
    run!(*cxx_launcher, *cxx, '-std=gnu++17', '-O1', '-w', *defines, *includes, '-c', src, '-o', objs.last)
  end
  link.call(exe, objs, archive)
  [exe]
end

gem_tests = lambda do |gem|
  # native_py_test.rb tests nfcast-py, which the desktop leaves out (native_py_off.rb); it calls methods only a build
  # with it defines, which a closed world cannot lower
  tests = Dir[File.join(ROOT, gem, 'test/*.rb')].sort.reject { |p| p.end_with?('/mruby-renpy/test/native_py_test.rb') }
  # MRBBC_GEM_TESTS=FILE:FILE runs those files in the gem's world instead (to try one test)
  tests = ENV['MRBBC_GEM_TESTS'].split(':').map { |p| File.expand_path(p) } unless ENV.fetch('MRBBC_GEM_TESTS', '').empty?
  tests
end

# Builds GEM's test program. Returns the command that runs it.
build = lambda do |gem|
  dir = File.join(out, gem)
  FileUtils.mkdir_p(dir)
  tests = gem_tests.call(gem)
  test_natives = Dir[File.join(ROOT, gem, 'test/*.{c,cxx}')].sort
  report = "mt_report(#{gem.inspect})\n"
  exe = File.join(dir, 'test')
  if XP_GEMS.include?(gem)
    # One section per top-level assert, with the statements before it: a section the World refuses to compile fails
    # that test alone. The World cannot end the process (exit raises SystemExit), so the report does not exit.
    FileUtils.rm_rf(File.join(dir, 'sections'))
    FileUtils.mkdir_p(File.join(dir, 'sections'))
    sections = [File.join(__dir__, 'test/assert.rb')]
    chunks = tests.flat_map { |t| assert_chunks(t) } + [['report', "mt_report(#{gem.inspect}, false)\n"]]
    chunks.each_with_index do |(name, text), i|
      sections << File.join(dir, 'sections', format('%04d.rb', i))
      File.write(sections.last, text)
      section_names[gem][File.basename(sections.last)] = name
    end
    desk_lib = File.join(desk, 'libmruby.a')
    unless File.exist?(exe) && [main_src, desk_lib, __FILE__].all? { |p| File.mtime(p) <= File.mtime(exe) }
      main = File.join(dir, 'main.o')
      run!(*cxx_launcher, *cxx, '-std=gnu++17', '-O1', *defines, '-DGEM_TEST_XP=1', *includes, '-c', main_src, '-o', main)
      link.call(exe, [main], desk_lib)
    end
    next [exe, *sections]
  end
  report_rb = File.join(dir, 'report.rb')
  File.write(report_rb, report) unless File.exist?(report_rb) && File.read(report_rb) == report
  srcs = prelude + WORLDS.fetch(gem) + [File.join(__dir__, 'test/assert.rb')] + tests + [report_rb]
  init = test_natives.empty? ? [] : ["-DGEM_TEST_INIT=mrb_#{gem.tr('-', '_')}_gem_test"]
  compile_closed.call(dir, srcs, test_natives, init)
end

# Combines all closed-world gems into one mrbbc binary so shared mrblib (mruby-rgss, mruby-lcf, prelude) is lowered,
# compiled and linked once instead of per gem. MRBBC_COMBINED_TESTS=0 falls back to one binary per gem.

build_combined = lambda do |cgems|
  dir = File.join(out, 'combined')
  FileUtils.mkdir_p(dir)
  mrblib = []
  cgems.each { |g| WORLDS.fetch(g).each { |p| mrblib << p unless mrblib.include?(p) } }
  srcs = prelude + mrblib + [File.join(__dir__, 'test/assert.rb')]
  test_natives = []
  init_fns = []
  cgems.each do |g|
    marker_rb = File.join(dir, "begin_#{g}.rb")
    marker = "puts \"=== MT_GEM: #{g} ===\"\n"
    File.write(marker_rb, marker) unless File.exist?(marker_rb) && File.read(marker_rb) == marker
    report_rb = File.join(dir, "report_#{g}.rb")
    report = "mt_report(#{g.inspect}, false)\n"
    File.write(report_rb, report) unless File.exist?(report_rb) && File.read(report_rb) == report
    srcs << marker_rb
    srcs.concat(gem_tests.call(g))
    srcs << report_rb
    tn = Dir[File.join(ROOT, g, 'test/*.{c,cxx}')].sort
    unless tn.empty?
      test_natives.concat(tn)
      init_fns << "mrb_#{g.tr('-', '_')}_gem_test"
    end
  end
  finish_rb = File.join(dir, 'finish.rb')
  File.write(finish_rb, "mt_finish\n") unless File.exist?(finish_rb) && File.read(finish_rb) == "mt_finish\n"
  srcs << finish_rb
  init_flags = []
  unless init_fns.empty?
    hdr = File.join(dir, 'combined_init.h')
    decls = init_fns.map { |f| "void #{f}(mrb_state* M);" }.join(' ')
    calls = init_fns.map { |f| "#{f}(M);" }.join(' ')
    body = "#define GEM_TEST_INIT_DECLS #{decls}\n#define GEM_TEST_INIT_CALLS #{calls}\n"
    File.write(hdr, body) unless File.exist?(hdr) && File.read(hdr) == body
    init_flags = ['-include', hdr]
  end
  compile_closed.call(dir, srcs, test_natives, init_flags)
end

# The lowering of one world takes a few GB, so few run at once.
failures = []
queue = Queue.new
queue << :combined if combine
(combine ? xp_gems : gems).each { |g| queue << g }
exes = {}
Array.new(test_jobs) do
  Thread.new do
    while (item = (queue.pop(true) rescue nil)) # rubocop:disable Style/RescueModifier -- an empty queue ends the worker
      begin
        exes[item] = item == :combined ? build_combined.call(closed_gems) : build.call(item)
      rescue RuntimeError => e
        failures << "#{item}: build failed: #{e.message.lines.first(30).join}"
      end
    end
  end
end.each(&:join)

known = Hash.new { |h, k| h[k] = Set.new }
File.foreach(File.join(__dir__, 'test/known_failures.txt')) do |line|
  next if line.start_with?('#') || line.strip.empty?

  gem, name = line.chomp.split("\t", 2)
  known[gem] << name
end
# The tests run where mruby's `rake test` ran them, two levels under the repository: some read fixtures
# from ../../data. They write their scratch files there too, so it is a directory of the build's.
cwd = File.join(out, 'run/a/b')
FileUtils.mkdir_p(cwd)
data_link = File.join(out, 'run/data')
FileUtils.ln_s(File.join(ROOT, 'data'), data_link) unless File.symlink?(data_link)
# the XP engine compiles a game's scripts with the desktop's tools (scripts/mrbbc/xp_world.cxx)
tools = { 'NFCAST_RB_MRBC' => File.join(xp_tools, 'mrbc_rb'), 'NFCAST_RB_LOWER' => File.join(xp_tools, 'mrbbc_lower') }
check_gem_output = lambda do |gem, output, status|
  unless output.match?(/^#{Regexp.escape(gem)} on mrbbc: Total: /)
    failures << "#{gem}: the program ended before its report (status #{status.exitstatus.inspect})"
    return
  end
  failed = output.scan(/^Fail: (.*?)(?: did not load)?$/).flatten.map { |n| section_names[gem].fetch(n, n) }.to_set
  (failed - known[gem]).each { |n| failures << "#{gem}: failed: #{n}" }
  (known[gem] - failed).each { |n| failures << "#{gem}: passes now, take it off known_failures.txt: #{n}" }
end
if combine && exes[:combined]
  output, status = Open3.capture2e(tools, *exes[:combined], chdir: cwd)
  puts output
  output = output.scrub
  sections = {}
  cur = nil
  output.each_line do |line|
    if (m = line.match(/\A=== MT_GEM: (.+) ===\s*\z/))
      cur = m[1]
      sections[cur] = +''
    elsif cur
      sections[cur] << line
    end
  end
  closed_gems.each { |gem| check_gem_output.call(gem, sections.fetch(gem, ''), status) }
end
(combine ? xp_gems : gems).each do |gem|
  next unless exes[gem]

  output, status = Open3.capture2e(tools, *exes[gem], chdir: cwd)
  puts output
  check_gem_output.call(gem, output.scrub, status)
end
unless failures.empty?
  warn failures.join("\n")
  exit 1
end
puts "mruby gem tests on mrbbc: #{gems.size} gems, #{known.values.sum(&:size)} known failures"
