#!/usr/bin/env ruby
# frozen_string_literal: true

# Writes scripts/mrbbc/include/nfcx_presym.h, the mrbbc build's presym table: every symbol the native sources name with the fork's
# symbol macros (MRB_SYM, MRB_IVSYM, ...). nfcxx's mruby_compat reads it from the include path, in the format of the pinned
# nfcxx's own generator, which this runs over the sources below. Rerun it when a native source adds a symbol
# (scripts/mrbbc/presym_check.rb fails until then).
#
#   ruby scripts/mrbbc/gen_presym.rb [OUT_HEADER]
require 'rbconfig'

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

    system(RbConfig.ruby, GENERATOR, out, *SOURCES, out: File::NULL) || abort("gen_presym: #{GENERATOR} failed")
  end
end

if $PROGRAM_NAME == __FILE__
  out = ARGV.fetch(0, NfcxPresym::HEADER)
  NfcxPresym.generate(out)
  puts "gen_presym: #{File.read(out).scan(/^  MRB_\w+ = /).size} symbols -> #{out}"
end
