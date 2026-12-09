#!/usr/bin/env ruby
# frozen_string_literal: true

# The committed presym table (scripts/mrbbc/include/nfcx_presym.h) is what gen_presym.rb writes from today's sources: a symbol a
# native source names and the table lacks does not compile in the mrbbc build.
require 'tmpdir'
require_relative 'gen_presym'

want = Dir.mktmpdir('presym') do |dir|
  path = File.join(dir, 'nfcx_presym.h')
  NfcxPresym.generate(path)
  File.read(path)
end
have = File.read(NfcxPresym::HEADER)
names = ->(text) { text.scan(/^  (MRB_\w+) = /).flatten }
if have == want
  puts "presym_check: ok (#{names.(want).size} symbols)"
  exit
end

missing = names.(want) - names.(have)
stale = names.(have) - names.(want)
puts "  missing: #{missing.join(' ')}" unless missing.empty?
puts "  stale: #{stale.join(' ')}" unless stale.empty?
abort 'presym_check: scripts/mrbbc/include/nfcx_presym.h is out of date; run ruby scripts/mrbbc/gen_presym.rb'
