#!/usr/bin/env ruby
# frozen_string_literal: true

# HEAPWALK_SITES: a mrbbc heap snapshot's live bytes by allocating Ruby method. mrbbc's small objects come from pooled
# chunks, which hides who made them, so build the libmruby with MRBBC_EXTRA_FLAGS=-DMRBBC_MALLOC_OBJECTS (every object
# its own block; scripts/wio/mrbbc_mruby.bash) and link env:wio_renode_game_heapwalk_big, then run
# scripts/wio/renode_game.bash --board big --heapwalk DIR. Method names come from the build's world.ir
# (BUILD_DIR/mrbbc/world.ir, see scripts/wio/mrbbc_names.rb).
#
#   scripts/wio/heapwalk_sites.rb ELF WORLD_IR SNAP.out [OLDER_SNAP.out] [--top N] [--depth N]
# With a second snapshot, the growth since it. MALLOC_OBJECTS makes the collector grow its 32 KB object set in steps; that block
# lands on whichever site allocated at that moment, so ignore a lone 32772-byte block.
require 'optparse'
require_relative 'mrbbc_names'

top = 30
depth = 4
OptionParser.new do |o|
  o.on('--top N', Integer) { |v| top = v }
  o.on('--depth N', Integer, 'frames of the allocating stack that name a site (default 4)') { |v| depth = v }
end.parse!
elf, ir, snap, older = ARGV
abort 'usage: heapwalk_sites.rb ELF WORLD_IR SNAP.out [OLDER.out] [--top N] [--depth N]' unless snap

names = MrbbcNames.names(File.readlines(ir))
nm = ENV.fetch('ARM_NM', 'arm-none-eabi-nm')
syms = IO.popen([nm, '-C', '-S', '--defined-only', elf], &:readlines).filter_map do |l|
  f = l.chomp.split(' ', 4)
  [f[0].to_i(16) & ~1, f[1].to_i(16), f[3]] if f.size == 4 && f[2].match?(/\A[tTwW]\z/)
end.sort_by(&:first)
addrs = syms.map(&:first)
fn = lambda do |a|
  a &= ~1
  i = (addrs.bsearch_index { |x| x > a } || addrs.size) - 1
  next format('0x%x', a) if i.negative?

  s, size, name = syms[i]
  name = format('0x%x', a) if size.positive? && a >= s + size + 4
  names[name] || name
end
# The allocator's own frames: what is left names the Ruby method (or native function) that asked for the block.
plumbing = /\A(malloc|calloc|realloc|free|operator new|operator delete|\(anonymous namespace\)::note|mrb_default_allocf|
  raw_alloc|gc_alloc_slow|gc_alloc|mrbbc_frame_alloc|mrbbc_gc_enter_heap|std::|__gnu)/x

# HEADER 'a4L11a64' (112 bytes), then n_blocks records of ptr, req, usable, 12 return addresses.
groups = lambda do |path|
  d = File.binread(path)
  n = d.unpack('a4L11a64')[8]
  agg = Hash.new { |h, k| h[k] = [0, 0] }
  n.times do |i|
    r = d.byteslice(112 + (i * 60), 60).unpack('L15')
    frames = r[3, 12].reject(&:zero?).map(&fn).drop_while { |f| f.match?(plumbing) }
    k = agg[frames.first(depth).join(' < ')]
    k[0] += r[2]
    k[1] += 1
  end
  agg
end

now = groups.call(snap)
before = older ? groups.call(older) : Hash.new { [0, 0] }
rows = (now.keys | before.keys).map { |k| [k, now[k][0] - before[k][0], now[k][1] - before[k][1]] }
puts "total #{rows.sum { |r| r[1] }} bytes"
rows.sort_by { |r| -r[1] }.first(top).each { |k, b, c| puts format('%+8d B %+5d  %s', b, c, k) }
