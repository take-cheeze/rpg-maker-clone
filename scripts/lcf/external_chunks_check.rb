#!/usr/bin/env ruby
# frozen_string_literal: true

# EXTERNAL_CHUNKS: a database whose troop and battle animation tables stay in its file (include/lcf_file_map.h) answers
# every row as the one read whole. The native cut is emulated here; LCF::PagedFile and Array1D#bind_table are the real ones.

require 'tempfile'

module LCF
  def cp932_to_utf8(s)
    s.dup.force_encoding('Windows-31J').encode('UTF-8', invalid: :replace, undef: :replace)
  end
  module_function :cp932_to_utf8
end

ROOT = File.expand_path('../..', __dir__)
mrblib = File.join(ROOT, 'mruby-lcf', 'mrblib')
load File.join(mrblib, 'lcf.rb')
require_relative 'native_stand_ins'
load File.join(mrblib, 'schema.rb')
load File.join(mrblib, 'lcf_file.rb')

def chunk(id, bytes) = LCF.write_ber(id).b + LCF.write_ber(bytes.bytesize).b + bytes

# A table of +count+ rows, each a name of +length+ bytes.
def table(count, length)
  rows = (1..count).map { |i| LCF.write_ber(i).b + chunk(1, ('a'.ord + i % 26).chr * (length + i)) + "\0".b }
  LCF.write_ber(count).b + rows.join
end

header = "\vLcfDataBase".b
troops = table(100, 90)
anims = table(3, 3000) # rows past LCF::LAZY_MIN
chunks = { 11 => table(2, 4), 15 => troops, 19 => anims, 20 => table(2, 4) }
whole = header + chunks.map { |id, b| chunk(id, b) }.join

ext = []
kept = header.dup
pos = header.bytesize
chunks.each do |id, b|
  c = chunk(id, b)
  if [15, 19].include?(id)
    ext.push(id, pos + LCF.write_ber(id).bytesize)
  else
    kept << c
  end
  pos += c.bytesize
end

file = Tempfile.new('external_chunks')
file.binmode
file.write(whole)
file.close
info = [file.path, whole.bytesize, *ext]
LCF.define_singleton_method(:external_chunks) { |s| s.equal?(kept) ? info : nil }

full = LCF::Database.new(whole.dup)
slim = LCF::Database.new(kept)
failures = 0
checks = 0
[15, 19].each do |id|
  f = full[id]
  s = slim[id]
  ids = (0...f.id_limit).to_a.shuffle(random: Random.new(1))
  ids.each do |i|
    a = f.peek(i)
    b = s[i]
    checks += 1
    next if a.nil? && b.nil?
    next if a && b && a.to_lcf.b == b.to_lcf.b

    failures += 1
    warn "  FAIL table #{id} row #{i}"
  end
end
checks += 1
begin
  slim.to_lcf
  failures += 1
  warn '  FAIL a database with external tables was written'
rescue RuntimeError
  # expected: writing would drop them
end
file.unlink
puts "external chunks check: #{checks} checks, #{failures} failures"
exit(failures.zero? ? 0 : 1)
