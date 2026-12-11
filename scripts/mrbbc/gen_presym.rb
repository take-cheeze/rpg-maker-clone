#!/usr/bin/env ruby
# frozen_string_literal: true

# Writes scripts/mrbbc/include/nfcx_presym.h, the mrbbc build's presym table: every symbol the native sources name with the fork's
# symbol macros (MRB_SYM, MRB_IVSYM, ...). nfcxx's mruby_compat reads it from the include path, in the format of the pinned
# nfcxx's own generator, which this runs over the sources below. Rerun it when a native source adds a symbol
# (scripts/mrbbc/presym_check.rb fails until then).
#
#   ruby scripts/mrbbc/gen_presym.rb [OUT_HEADER]
require 'rbconfig'
require 'tmpdir'

module NfcxPresym
  ROOT = File.expand_path('../..', __dir__)
  # Not under include/: bc2cpp reads every header there as a native source, and this table's names cost it types.
  HEADER = File.join(ROOT, 'scripts/mrbbc/include/nfcx_presym.h')
  NFCXX = ENV.fetch('NFCXX_DIR', File.join(ROOT, '3rd/nfcxx'))
  GENERATOR = File.join(NFCXX, 'tests/mrbbc/runtime/mruby_compat/gen_presym.rb')
  # the native sources an mrbbc build compiles against mruby_compat (the layer's own headers name no symbol)
  SOURCES = %w[mruby-rgss/src mruby-lcf/src app/wio/src 3rd/mruby-stringio/src].map { |dir| File.join(ROOT, dir) }.freeze

  module_function

  def generate(out)
    missing = [GENERATOR, *SOURCES].reject { |path| File.exist?(path) }
    abort "gen_presym: missing #{missing.join(', ')} (check out the submodules)" unless missing.empty?

    # the ROM schema's tables (mrbbc_mruby.bash) name the schema's symbols, and are generated at build time
    Dir.mktmpdir('presym-schema') do |dir|
      schema = %w[gen_schema_rom.rb mrblib/schema.rb mrblib/lcf.rb].map { |f| File.join(ROOT, 'mruby-lcf', f) }
      system(RbConfig.ruby, *schema, '--cc', File.join(dir, 'schema_rom.cc')) || abort('gen_presym: gen_schema_rom failed')
      # gen_presym.rb of the layer reads .cxx, not .cc
      File.rename(File.join(dir, 'schema_rom.cc'), File.join(dir, 'schema_rom.cxx'))
      system(RbConfig.ruby, GENERATOR, out, *SOURCES, dir, out: File::NULL) || abort("gen_presym: #{GENERATOR} failed")
    end
  end
end

if $PROGRAM_NAME == __FILE__
  out = ARGV.fetch(0, NfcxPresym::HEADER)
  NfcxPresym.generate(out)
  puts "gen_presym: #{File.read(out).scan(/^  MRB_\w+ = /).size} symbols -> #{out}"
end
