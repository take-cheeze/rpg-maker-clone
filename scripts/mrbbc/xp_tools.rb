#!/usr/bin/env ruby
# frozen_string_literal: true

# The browser's XP / VX script compiler (the run-time compile of scripts/mrbbc/xp_world.cxx, which the desktop runs as
# programs): nfcxx's mrbc_rb, lowered and compiled with emcc as its native build is with pathb-cg (its Ruby, the gem's Prism
# and its C parser), and mrbbc_lower, in one Emscripten module (xp-tools.js and xp-tools.wasm) that the page loads before
# an XP or VX game starts. src/xp_tools_post.js is its JavaScript side: compile(source, ...) runs the two in turn.
#
#   bundle exec ruby scripts/mrbbc/xp_tools.rb OUT_DIR       (emcc on PATH; CC names another)
require 'etc'
require 'fileutils'
require 'open3'
require 'rbconfig'

ROOT = File.expand_path('../..', __dir__)
NFCXX = File.join(ROOT, '3rd/nfcxx')
RT = File.join(NFCXX, 'tests/mrbbc/runtime')
ENV['BC2CPP_WORLD_ROOT'] = ROOT
require File.join(NFCXX, 'bc2cpp/tools/mrbc_rb/native/build')

abort "usage: #{$PROGRAM_NAME} OUT_DIR" unless ARGV.size == 1
out = File.expand_path(ARGV[0])
js = File.join(out, 'xp-tools.js')
wasm = File.join(out, 'xp-tools.wasm')
if ENV['RPGMAKER_XP_TOOLS_CACHED'] == '1' && File.exist?(js) && File.exist?(wasm)
  puts js
  exit
end
work = File.join(out, 'xp-tools-work')
FileUtils.mkdir_p(work)

def run!(env, *cmd)
  stdout, stderr, status = Open3.capture3(env, *cmd)
  abort "#{cmd.first(3).join(' ')} failed (#{status.exitstatus}):\n#{stderr}#{stdout[0, 4000]}" unless status.success?

  stdout
end

emcc = ENV.fetch('CC', 'emcc')
emxx = ENV.fetch('CXX', 'em++')
# mrbc_rb's world: value 8 (it computes with 64-bit integers, as nfcxx's other browser programs do), wasm32's pointers
lower = File.join(out, 'mrbbc', 'work', 'mrbbc_lower')
lower = ENV.fetch('BC2CPP_MRBBC_LOWER', lower)
abort "no mrbbc_lower at #{lower} (scripts/mrbbc/desktop.rb builds it)" unless File.executable?(lower)
sources = MrbcRbNative.ruby_sources(work)
env = ENV.keys.grep(/\A(?:BC2CPP_|OUT_DIR\z|OUT_SYMBOL\z)/).to_h { |key| [key, nil] }
env.merge!('BC2CPP_NO_MRBC' => '1', 'BC2CPP_WORLD_ROOT' => work, 'OUT_DIR' => work, 'OUT_SYMBOL' => 'program',
           'BC2CPP_MRBBC_LOWER' => lower, 'BC2CPP_MRBBC_NO_CONST_FINAL' => '1')
c = File.join(work, 'mrbc_rb.c')
File.binwrite(c, run!(env, RbConfig.ruby, File.join(NFCXX, 'bc2cpp/tools/bc2cpp/bc2cpp.rb'), '--mrbbc-value=8',
                      '--mrbbc-pointer=4', '--mrbbc-emit=c',
                      *MrbcRbNative::NATIVE_METHODS.map { |m| "--mrbbc-native=#{m}" }, *sources))

naraku_inc, naraku_lib = run!({ 'CC' => emcc, 'AR' => 'emar' },
                              'bash', File.join(RT, 'naraku.sh'), File.join(work, 'naraku')).lines.map(&:strip)
cflags = %w[-std=gnu99 -O2 -w -DMRBBC_VALUE=8 -DMRBBC_HOST_IO=1 -DMRBBC_RETURN_STATUS=1]
prism = MrbcRbNative.gem_root
prism_flags = ['-std=c99', '-O2', '-w', "-I#{File.join(prism, 'include')}"]
here = File.join(NFCXX, 'bc2cpp/tools/mrbc_rb/native')
tools = File.join(NFCXX, 'tools/mrbbc')
objects = []
jobs = []
obj = ->(src) { File.join(work, "#{objects.size}_#{File.basename(src)}.o").tap { |o| objects << o } }
jobs << [emcc, *cflags, "-I#{RT}", '-c', c, '-o', obj.call(c)]
%w[mrbrt.c mrbrt_posix.c].each { |f| jobs << [emcc, *cflags, "-I#{naraku_inc}", "-I#{RT}", '-c', File.join(RT, f), '-o', obj.call(f)] }
MrbcRbNative.prism_c_sources.each { |src| jobs << [emcc, *prism_flags, '-c', src, '-o', obj.call(src)] }
jobs << [emcc, *cflags, *prism_flags.drop(1), "-I#{RT}", "-I#{here}", '-c', File.join(here, 'prism_native.c'), '-o',
         obj.call('prism_native.c')]
# the two programs' entries, called by xp_tools_post.js
jobs << [emcc, *cflags, "-I#{RT}", "-I#{here}", '-Dmain=mrbc_rb_main', '-c', File.join(here, 'native_main.c'), '-o',
         obj.call('native_main.c')]
%w[mrb_rite mrb_lower mrbbc_lower_main].each do |f|
  extra = f == 'mrbbc_lower_main' ? ['-Dmain=mrbbc_lower_main'] : []
  jobs << [emxx, '-std=c++17', '-O2', '-w', "-I#{tools}", *extra, '-c', File.join(tools, "#{f}.cpp"), '-o', obj.call(f)]
end
shim = File.join(work, 'lower_entry.cpp')
File.write(shim, "int mrbbc_lower_main(int argc, char **argv);\n" \
                 "extern \"C\" int xp_lower_main(int argc, char **argv) { return mrbbc_lower_main(argc, argv); }\n")
jobs << [emxx, '-std=c++17', '-O2', '-c', shim, '-o', obj.call(shim)]
# Queue the largest TUs (mrb_lower.cpp, mrbc_rb.c) first and run a work-stealing pool instead of fixed batches.
jobs.unshift(jobs.delete_at(jobs.index { |j| j.any? { |a| a.end_with?('/mrb_lower.cpp') } }))
failures = []
queue = Queue.new
jobs.each { |j| queue << j }
Array.new([Etc.nprocessors, 8].min) do
  Thread.new do
    while (job = (queue.pop(true) rescue nil)) # rubocop:disable Style/RescueModifier -- empty queue ends worker
      _o, e, st = Open3.capture3(*job)
      failures << "#{job.last(3).first}: #{e.lines.first(10).join}" unless st.success?
    end
  end
end.each(&:join)
abort "compile failures:\n#{failures.join("\n")}" unless failures.empty?
run!({}, emxx, '-O2', '-sMODULARIZE=1', '-sEXPORT_NAME=createXpTools', '-sINVOKE_RUN=0', '-sEXIT_RUNTIME=0',
     '-sALLOW_MEMORY_GROWTH=1', '-sSTACK_SIZE=8MB', '-sFORCE_FILESYSTEM=1', '-sENVIRONMENT=web,worker,node',
     '-sEXPORTED_FUNCTIONS=_mrbc_rb_main,_xp_lower_main,_malloc,_free',
     '-sEXPORTED_RUNTIME_METHODS=FS,stringToUTF8OnStack,stackSave,stackRestore,stackAlloc',
     "--pre-js=#{File.join(ROOT, 'src/xp_tools_pre.js')}", "--post-js=#{File.join(ROOT, 'src/xp_tools_post.js')}", *objects, naraku_lib, '-lm', '-o', js)
puts js
