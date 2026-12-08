#!/usr/bin/env ruby
# frozen_string_literal: true

# PROFILE: turns the "[PROF]" lines of a WIO_PROFILE_HZ firmware's serial log
# (app/wio/src/wio_profile.cxx) into a profile, against the ELF that firmware
# was linked as:
#
#   scripts/wio/profile_report.rb LOG FIRMWARE.elf [--slow MS] [--top N]
#
# Each sample is the interrupted PC and LR, weighted by the stride it was
# taken at (the firmware thins long frames out). "inclusive" ranks every
# function on a sample's chain, with the return addresses the firmware found
# on the stack: that is where the bc2cpp-compiled Ruby methods show up. "self" ranks the function the PC
# was in; "caller" ranks the function LR points into, which is the caller
# only when the sample hit a leaf that had not saved LR yet: read it as a
# hint. --slow MS keeps only frames that took at least MS milliseconds.
# Addresses are also split by where the code runs from: internal flash, the
# QSPI window (app/wio/qspi_xip.ld) or RAM; on the SL6806
# (app/sl6806/src/sl6806_profile.cxx), its SRAM or its SPI flash.
# NM names the nm to use (default: PlatformIO's arm-none-eabi-nm).

require 'optparse'

slow = 0
top = 25
OptionParser.new do |o|
  o.banner = 'usage: profile_report.rb LOG FIRMWARE.elf [--slow MS] [--top N]'
  o.on('--slow MS', Integer) { |v| slow = v }
  o.on('--top N', Integer) { |v| top = v }
end.parse!
abort 'usage: profile_report.rb LOG FIRMWARE.elf [--slow MS] [--top N]' unless ARGV.size == 2
log, elf = ARGV

nm = ENV['NM'] || File.expand_path('~/.platformio/packages/toolchain-gccarmnoneeabi/bin/arm-none-eabi-nm')
syms = []
IO.popen([nm, '-n', '-S', '-C', '--defined-only', elf], &:read).each_line do |l|
  addr, size, type, name = l.chomp.split(' ', 4)
  next unless name && 'tTwW'.include?(type)

  syms << [addr.to_i(16), size.to_i(16), name]
end
abort "#{nm} found no functions in #{elf}" if syms.empty?
starts = syms.map(&:first)

def region(addr)
  if addr < 0x0008_0000 then 'internal flash'
  elsif addr.between?(0x0400_0000, 0x04ff_ffff) then 'QSPI'
  elsif addr.between?(0x2000_0000, 0x2003_ffff) then 'RAM'
  elsif addr.between?(0x0080_0000, 0x008f_ffff) then 'SL6806 SRAM'
  elsif addr.between?(0x00c0_0000, 0x00ff_ffff) then 'SL6806 SPI flash'
  else 'other'
  end
end

symbolize = lambda do |addr|
  a = addr & ~1
  i = starts.bsearch_index { |s| s > a }
  i = (i || starts.size) - 1
  return format('?? 0x%08x', a) if i.negative?

  start, size, name = syms[i]
  return format('?? 0x%08x', a) if size.positive? && a >= start + size

  name.length > 110 ? "#{name[0, 107]}..." : name
end

# A frame is a "[PROF] <ms> <dropped> <stride> ..." line and its "[PROF] + 0 0 ..." continuations.
frames = []
File.foreach(log, encoding: 'binary') do |l|
  next unless (m = l.match(/\[PROF\] (\+|\d+) (\d+) (\d+)((?: [0-9a-f]{8}:[0-9a-f]{8}(?:,[0-9a-f]{8})*)*)/))

  # [pc, lr, stride, [return addresses...]]
  parse = lambda do |stride|
    m[4].split.map do |w|
      pc, rest = w.split(':')
      lr, *ret = rest.split(',')
      [pc.to_i(16), lr.to_i(16), stride, ret.map { |h| h.to_i(16) }]
    end
  end
  if m[1] == '+'
    frames.last[:samples].concat(parse.call(frames.last[:stride])) if frames.last
  else
    stride = m[3].to_i
    frames << { ms: m[1].to_i, dropped: m[2].to_i, stride: stride, samples: parse.call(stride) }
  end
end
abort "no [PROF] lines in #{log} (was the firmware built with -DWIO_PROFILE_HZ?)" if frames.empty?

all_ms = frames.sum { |f| f[:ms] }
picked = frames.select { |f| f[:ms] >= slow }
samples = picked.flat_map { |f| f[:samples] }
dropped = picked.sum { |f| f[:dropped] }
picked_ms = picked.sum { |f| f[:ms] }

puts format('%d frames, %.1f s; %s%d frames, %.1f s (%.0f%% of the time), %d samples, %d dropped',
            frames.size, all_ms / 1000.0, slow.positive? ? "at least #{slow} ms: " : '',
            picked.size, picked_ms / 1000.0, all_ms.positive? ? 100.0 * picked_ms / all_ms : 0,
            samples.size, dropped)
abort 'no samples' if samples.empty?

hist = Hash.new(0)
picked.each { |f| hist[[(f[:ms] / 10) * 10, 100].min] += 1 }
puts "\nframe times (ms):"
hist.sort.each { |b, n| puts format('  %-6s %6d', b == 100 ? '100+' : "#{b}-#{b + 9}", n) }

# Counts are weighted ticks: a sample taken at stride 4 stands for 4.
table = lambda do |title, key|
  counts = Hash.new(0)
  samples.each { |s| counts[key.call(s)] += s[2] }
  total = counts.values.sum
  puts "\n#{title}:"
  counts.sort_by { |_, n| -n }.first(top).each { |k, n| puts format('  %5.1f%% %6d  %s', 100.0 * n / total, n, k) }
end

table.call('where the code runs', ->(s) { region(s[0] & ~1) })
table.call('self (the function the PC was in)', ->(s) { symbolize.call(s[0]) })
table.call('caller (where LR points; a hint)', ->(s) { symbolize.call(s[1]) })

# Inclusive: every function on a sample's chain (PC, LR and the return
# addresses found on the stack) counts once for it.
incl = Hash.new(0)
samples.each do |pc, lr, stride, ret|
  [pc, lr, *ret].map { |a| symbolize.call(a) }.uniq.each { |f| incl[f] += stride }
end
total = samples.sum { |s| s[2] }
puts "\ninclusive (on the chain; stale stack words can add false callers):"
incl.sort_by { |_, n| -n }.first(top).each { |k, n| puts format('  %5.1f%% %6d  %s', 100.0 * n / total, n, k) }
