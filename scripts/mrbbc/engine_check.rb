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
natives = %w[mapped_file ber_at ber_next row_end size ber_shift append_ber ber_value cp932_to_utf8 utf8_to_cp932 pack_int32 unpack_int32
             initialize get set each to_a to_lcf unpack enabled= enabled? stats reset
             getbyte pos pos= eof? seek read write close closed? rewind]
Dir.mktmpdir('mrbbc-engine') do |dir|
  run.call({ 'cp932_table' => File.join(root, 'data/unicode-mappings/bestfit932.txt') },
           RbConfig.ruby, File.join(root, 'mruby-lcf/cp932_to_unicode.rb'), chdir: dir)
  codec_path = File.join(root, 'mruby-lcf/mrblib/lcf.rb')
  parsed = Prism.parse_file(codec_path)
  abort "cannot parse #{codec_path}: #{parsed.errors.map(&:message).join(', ')}" unless parsed.success?
  codec = parsed.value.statements.body.find { |node| node.is_a?(Prism::ModuleNode) && node.constant_path.full_name == 'LCF' }
  abort 'LCF module not found' unless codec

  names = %i[map_io read_ber write_ber byte_str empty_str chunk_str pool_str]
  methods = codec.body.body.select { |node| node.is_a?(Prism::DefNode) && names.include?(node.name) }
  abort 'LCF primitive methods changed' unless methods.map(&:name).sort == names.sort

  table = codec.body.body.find { |node| node.is_a?(Prism::ClassNode) && node.constant_path.full_name == 'Array2D' }
  abort 'LCF::Array2D class not found' unless table

  index = table.body.body.find { |node| node.is_a?(Prism::ClassNode) && node.constant_path.full_name == 'RowIndex' }
  names = %i[each_peek peek_step sparse_peek_step read_row_bytes read_row_slice]
  iterators = table.body.body.select { |node| node.is_a?(Prism::DefNode) && names.include?(node.name) }
  abort 'LCF iteration methods changed' unless index && iterators.map(&:name).sort == names.sort

  stream_path = File.join(root, '3rd/mruby-stringio/mrblib/stringio.rb')
  stream_parsed = Prism.parse_file(stream_path)
  abort "cannot parse #{stream_path}: #{stream_parsed.errors.map(&:message).join(', ')}" unless stream_parsed.success?
  stream_class = stream_parsed.value.statements.body.find { |node| node.is_a?(Prism::ClassNode) && node.constant_path.full_name == 'StringIO' }
  lcf_stream = parsed.value.statements.body.find { |node| node.is_a?(Prism::ClassNode) && node.constant_path.full_name == 'StringIO' }
  abort 'StringIO pushback definitions not found' unless stream_class && lcf_stream

  stream_members = stream_class.body.body.select do |node|
    (node.is_a?(Prism::DefNode) && node.name == :ungetc) ||
      (node.is_a?(Prism::ConstantWriteNode) && node.name == :READABLE) ||
      (node.is_a?(Prism::CallNode) && node.name == :attr_accessor)
  end
  ungetbyte = lcf_stream.body.body.find { |node| node.is_a?(Prism::DefNode) && node.name == :ungetbyte }
  abort 'StringIO pushback definitions changed' unless stream_members.size == 3 && ungetbyte

  error_path = File.join(root, '3rd/mruby/mrblib/10error.rb')
  errors = Prism.parse_file(error_path)
  abort "cannot parse #{error_path}: #{errors.errors.map(&:message).join(', ')}" unless errors.success?
  stop_iteration = errors.value.statements.body.find { |node| node.is_a?(Prism::ClassNode) && node.constant_path.full_name == 'StopIteration' }
  abort 'mruby StopIteration definition not found' unless stop_iteration

  primitive_path = File.join(dir, 'lcf_primitives.rb')
  File.write(primitive_path, "#{stop_iteration.location.slice}\nmodule LCF\n#{methods.map { |node| node.location.slice }.join("\n")}\n" \
                            "class Array2D\n#{index.location.slice}\n#{iterators.map { |node| node.location.slice }.join("\n")}\nend\nend\n" \
                            "class StringIO\n#{stream_members.map { |node| node.location.slice }.join("\n")}\n#{ungetbyte.location.slice}\nend\n")
  values.each do |value|
    env = { 'BC2CPP_NO_MRBC' => '1', 'BC2CPP_MRBBC_LOWER' => lower, 'OUT_DIR' => dir, 'OUT_SYMBOL' => 'engine',
            'BC2CPP_MRBBC_NATIVE' => natives.join(',') }
    ir = run.call(env, RbConfig.ruby, File.join(nfcxx, 'bc2cpp/tools/bc2cpp/bc2cpp.rb'),
                  '--backend=mrbbc', "--mrbbc-value=#{value}", primitive_path, File.join(__dir__, 'engine.rb'))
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
