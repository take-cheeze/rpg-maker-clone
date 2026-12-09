# frozen_string_literal: true

# Generates scripts/renpy/fixtures/rpa/game/data.rpa, the committed RPA-3.0 fixture scripts/renpy/testbed_check.rb
# reads. The index is a zlib'd protocol-4 pickle, written byte for byte as Python's own pickler writes it
# (pickle_writer.rb). Run:
#   ruby scripts/renpy/gen_rpa_fixture.rb
require 'fileutils'
require_relative 'rpa_writer'

OUT = File.join(__dir__, 'fixtures', 'rpa', 'game', 'data.rpa')

MEMBERS = {
  'game/script.rpy' => "label start:\n    \"from the archive\"\n".b,
  'game/images/bg.png' => (0...64).to_a.pack('C*')
}.freeze

FileUtils.mkdir_p(File.dirname(OUT))
File.binwrite(OUT, RpaWriter.archive(MEMBERS))
puts "wrote #{OUT} #{File.size(OUT)} bytes"
