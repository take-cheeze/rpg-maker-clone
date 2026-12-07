#!/usr/bin/env ruby
# frozen_string_literal: true

require 'open3'
require 'prism'
require 'rbconfig'
require 'shellwords'
require 'tmpdir'

root = File.expand_path('../..', __dir__)
nfcxx = File.join(root, '3rd/nfcxx')
runtime = File.join(nfcxx, 'tests/mrbbc/runtime')
lower = ENV.fetch('BC2CPP_MRBBC_LOWER', File.join(nfcxx, 'build/mrbbc/mrbbc_lower'))
qbe = ENV.fetch('QBE', File.join(nfcxx, 'build/qbe/qbe'))
abort 'run bash 3rd/nfcxx/scripts/setup-mrbbc.sh first' unless File.executable?(lower)
abort 'run bash 3rd/nfcxx/scripts/setup-qbe.sh first' unless File.executable?(qbe)
values = ENV.fetch('MRBBC_VALUES', '8 4 16').split
abort 'MRBBC_VALUES must contain 8, 4 or 16' if values.empty? || (values - %w[8 4 16]).any?

run = lambda do |*args, **options|
  stdout, stderr, status = Open3.capture3(*args, **options)
  $stderr.write(stderr)
  abort "failed (#{status.exitstatus || "signal #{status.termsig}"}): #{args.inspect}\n#{stdout}" unless status.success?

  stdout
end

onig_inc, onig_lib = run.call('bash', File.join(runtime, 'onigmo.sh')).lines.map(&:strip)
uv_flags = Shellwords.split(run.call('pkg-config', '--cflags', '--libs', 'libuv'))
natives = %w[enabled= enabled? stats reset]
%w[mruby-lcf/src/lcf.cxx 3rd/mruby-stringio/src/stringio.c].each do |source|
  rows = File.read(File.join(root, source)).scan(/MRB_MT_ENTRY\([^,]+,\s*MRB_SYM(_[QEB])?\((\w+)\)/m)
  abort "native method table not found in #{source}" if rows.empty?

  natives.concat(rows.map { |suffix, name| name + { '_Q' => '?', '_E' => '=', '_B' => '!' }.fetch(suffix, '') })
end
natives.uniq!
Dir.mktmpdir('mrbbc-engine') do |dir|
  run.call({ 'cp932_table' => File.join(root, 'data/unicode-mappings/bestfit932.txt') },
           RbConfig.ruby, File.join(root, 'mruby-lcf/cp932_to_unicode.rb'), chdir: dir)
  codec_path = File.join(root, 'mruby-lcf/mrblib/lcf.rb')
  enum_path = File.join(root, '3rd/mruby/mrblib/enum.rb')
  enum_parsed = Prism.parse_file(enum_path)
  abort "cannot parse #{enum_path}: #{enum_parsed.errors.map(&:message).join(', ')}" unless enum_parsed.success?
  enum_module = enum_parsed.value.statements.body.find { |node| node.is_a?(Prism::ModuleNode) && node.constant_path.full_name == 'Enumerable' }
  abort 'Enumerable module not found' unless enum_module

  entries = enum_module.body.body.find { |node| node.is_a?(Prism::DefNode) && node.name == :entries }
  to_a = enum_module.body.body.find { |node| node.is_a?(Prism::AliasMethodNode) && node.new_name.value == 'to_a' }
  abort 'Enumerable entries/to_a definitions not found' unless entries && to_a

  none = enum_module.body.body.find { |node| node.is_a?(Prism::ConstantWriteNode) && node.name == :NONE }
  abort 'Enumerable NONE definition not found' unless none

  cursor_path = File.join(root, '3rd/mruby/mrbgems/mruby-enumerator/mrblib/enumerator.rb')
  cursor = Prism.parse_file(cursor_path)
  abort "cannot parse #{cursor_path}: #{cursor.errors.map(&:message).join(', ')}" unless cursor.success?
  cursor_class = cursor.value.statements.body.find { |node| node.is_a?(Prism::ClassNode) && node.constant_path.full_name == 'Enumerator' }
  abort 'Enumerator class not found' unless cursor_class
  cursor_names = %i[initialize each __enumerator_block_call next next_values peek peek_values rewind feed produce with_object with_index each_with_index inspect size]
  cursor_methods = cursor_class.body.body.grep(Prism::DefNode).select { |node| cursor_names.include?(node.name) }
  abort 'Enumerator cursor definitions changed' unless cursor_methods.map(&:name).sort == cursor_names.sort

  private_defs = cursor_class.body.body.grep(Prism::CallNode).select { |node| node.name == :private }
  initialize_copy = private_defs.find { |node| node.arguments&.arguments&.any? { |arg| arg.is_a?(Prism::DefNode) && arg.name == :initialize_copy } }
  abort 'Enumerator initialize_copy definition not found' unless initialize_copy

  generator_names = %w[Generator Yielder]
  generator_classes = cursor_class.body.body.grep(Prism::ClassNode).select { |node| generator_names.include?(node.constant_path.full_name) }
  abort 'Enumerator generator definitions changed' unless generator_classes.map { |node| node.constant_path.full_name }.sort == generator_names.sort

  kernel_module = cursor.value.statements.body.find { |node| node.is_a?(Prism::ModuleNode) && node.constant_path.full_name == 'Kernel' }
  to_enum = kernel_module&.body&.body&.find { |node| node.is_a?(Prism::DefNode) && node.name == :to_enum }
  enum_for = kernel_module&.body&.body&.find { |node| node.is_a?(Prism::AliasMethodNode) && node.new_name.value == 'enum_for' }
  abort 'Kernel to_enum/enum_for definitions not found' unless to_enum && enum_for

  stream_path = File.join(root, '3rd/mruby-stringio/mrblib/stringio.rb')
  error_path = File.join(root, '3rd/mruby/mrblib/10error.rb')
  errors = Prism.parse_file(error_path)
  abort "cannot parse #{error_path}: #{errors.errors.map(&:message).join(', ')}" unless errors.success?
  stop_iteration = errors.value.statements.body.find { |node| node.is_a?(Prism::ClassNode) && node.constant_path.full_name == 'StopIteration' }
  abort 'mruby StopIteration definition not found' unless stop_iteration

  primitive_path = File.join(dir, 'core_support.rb')
  File.write(primitive_path, "module Enumerable\n#{none.location.slice}\n#{entries.location.slice}\n#{to_a.location.slice}\nend\n" \
                            "#{stop_iteration.location.slice}\nclass Enumerator\n  include Enumerable\n" \
                            "#{cursor_methods.map { |node| node.location.slice }.join("\n")}\n  private :__enumerator_block_call\n#{initialize_copy.location.slice}\n" \
                            "#{generator_classes.map { |node| node.location.slice }.join("\n")}\nend\n" \
                            "module Kernel\n#{to_enum.location.slice}\n#{enum_for.location.slice}\nend\n")
  values.each do |value|
    env = { 'BC2CPP_NO_MRBC' => '1', 'BC2CPP_MRBBC_LOWER' => lower, 'OUT_DIR' => dir, 'OUT_SYMBOL' => 'engine',
            'BC2CPP_MRBBC_NATIVE' => natives.join(',') }
    ir = run.call(env, RbConfig.ruby, File.join(nfcxx, 'bc2cpp/tools/bc2cpp/bc2cpp.rb'),
                  '--backend=mrbbc', "--mrbbc-value=#{value}", primitive_path, stream_path, codec_path, File.join(__dir__, 'lcf_events.rb'), File.join(__dir__, 'engine.rb'), File.join(__dir__, 'iteration.rb'))
    File.write(File.join(dir, 'engine.ir'), ir)
    File.write(File.join(dir, 'engine.ssa'), run.call(RbConfig.ruby, File.join(nfcxx, 'scripts/pathb-qbe-emit.rb'), File.join(dir, 'engine.ir')))
    File.write(File.join(dir, 'engine.s'), run.call(qbe, File.join(dir, 'engine.ssa')))
    flags = ["-DMRBBC_VALUE=#{value}", '-DMRBBC_GC_CONSERVATIVE=1', '-DMRBBC_LIBUV=1']
    sources = [File.join(__dir__, 'engine_driver.cxx'), File.join(root, 'mruby-lcf/src/lcf.cxx'),
               File.join(root, 'mruby-rgss/src/profiler.cxx'), File.join(runtime, 'mruby_compat/mruby_c.cpp'),
               File.join(dir, 'cp932.cc')]
    includes = [runtime, File.join(runtime, 'mruby_compat'), dir, File.join(root, 'include'),
                File.join(root, 'mruby-rgss/src'), File.join(root, '3rd/uni-algo/include')].map { |path| "-I#{path}" }
    objects = sources.each_with_index.map do |source, i|
      object = File.join(dir, "native#{i}.o")
      run.call(ENV.fetch('CXX', 'c++'), '-std=c++17', '-O1', *flags, *includes, '-c', source, '-o', object)
      object
    end
    stream = File.join(dir, 'stringio.o')
    run.call(ENV.fetch('CC', 'cc'), '-std=c11', '-O1', *flags, *includes, '-c',
             File.join(root, '3rd/mruby-stringio/src/stringio.c'), '-o', stream)
    objects << stream
    %w[mrbrt.c mrbrt_uv.c].each do |source|
      object = File.join(dir, "#{source}.o")
      run.call(ENV.fetch('CC', 'cc'), '-std=c99', '-O1', *flags, *uv_flags, "-I#{onig_inc}", '-c', File.join(runtime, source), '-o', object)
      objects << object
    end
    binary = File.join(dir, 'engine')
    run.call(ENV.fetch('CXX', 'c++'), File.join(dir, 'engine.s'), *objects, onig_lib, *uv_flags, '-lm', '-o', binary)
    fixture = File.join(dir, 'mapped.lcf')
    File.write(fixture, 'mapped LCF bytes')
    output = run.call({ 'MRBBC_GC_THRESHOLD' => '1' }, binary, fixture)
    abort "unexpected engine output: #{output.inspect}" unless output == "mrbbc engine bridge OK\n"

    puts "mrbbc engine bridge: value=#{value} passed"
  end
end
