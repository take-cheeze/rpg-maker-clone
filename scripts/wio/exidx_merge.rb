#!/usr/bin/env ruby
# frozen_string_literal: true

# EXIDX_MERGE: ld drops an .ARM.exidx entry equal to the one before it (EXIDX_CANTUNWIND, or the same inline unwind
# descriptor), and thousands of functions share about a hundred descriptors. The firmware is linked once, then again
# with its .text input sections grouped by descriptor, leaving about one entry per group. Only the order changes: each
# function is covered by its own unwind entry or an equal one, which check proves against the first link.
# app/wio/exidx_merge.py hands the link here; WIO_EXIDX_MERGE=0 links once.
#
# Usage: exidx_merge.rb BUILD_DIR FIRMWARE.elf OBJDUMP -- LINK_COMMAND...
require 'shellwords'
require_relative 'wio_elf'
require_relative 'veneer_place'

module ExidxMerge
  # The internal-flash code: qspi_xip.ld splits it around the QSPI sections.
  TEXT_OUTPUTS = %w[.text .text_rest].freeze
  ANCHOR = '/* EXIDX_ORDER (app/wio/exidx_merge.py) */'

  module_function

  def prel31(word, place)
    off = word & 0x7fff_ffff
    off -= 0x8000_0000 if off.anybits?(0x4000_0000)
    (place + off) & 0xffff_ffff
  end

  def cantunwind_or_inline?(word) = word == 1 || word.anybits?(0x8000_0000)

  # Sorted [start, descriptor]: the inline word or 1 (CANTUNWIND), or [:extab, size] for an out-of-line entry.
  def exidx(path)
    elf = WioElf.new(path)
    ex_sec = elf['.ARM.exidx']
    ex = elf.body(ex_sec)
    tab_sec = elf['.ARM.extab']
    tab_end = tab_sec ? tab_sec.addr + tab_sec.size : 0
    raw = (ex.bytesize / 8).times.map do |i|
      w0, w1 = ex.unpack('VV', offset: i * 8)
      place = ex_sec.addr + (i * 8)
      [prel31(w0, place), w1, prel31(w1, place + 4)]
    end
    tabs = raw.reject { |_, w1, _| cantunwind_or_inline?(w1) }.map { |_, _, t| t }.uniq.sort
    ends = tabs.zip(tabs.drop(1) + [tab_end]).to_h
    # Only the size of an out-of-line entry: an LSDA's type-table references are relative to where the table lands.
    out = raw.map { |start, w1, t| [start, cantunwind_or_inline?(w1) ? w1 : [:extab, ends[t] - t]] }
    # By start alone, keeping the table's order for one start: an empty function (one whose body is only
    # __builtin_unreachable) has an entry at the same address as the next function's, and descriptors do not compare.
    out.each_with_index.sort_by { |e, i| [e[0], i] }.map(&:first)
  end

  # name => [address, size] of each FUNC symbol defined once.
  def functions(path)
    out = {}
    WioElf.new(path).functions.each do |name, value, size, shndx|
      (out[name] ||= []) << [value & ~1, size] if size != 0 && shndx != 0
    end
    out.select { |_, v| v.size == 1 }.transform_values(&:first)
  end

  def bisect_left(a, x) = a.bsearch_index { |v| v >= x } || a.size
  def bisect_right(a, x) = a.bsearch_index { |v| v > x } || a.size

  # The descriptors covering [lo, lo + size), as [offset, descriptor] runs. An address below the first entry has
  # none, which the unwinder treats as it does EXIDX_CANTUNWIND (1): the throw fails there.
  def unwind_of(entries, starts, lo, size)
    i = bisect_right(starts, lo) - 1
    runs = [[0, i >= 0 ? entries[i][1] : 1]]
    ([i + 1, 0].max...bisect_left(starts, lo + size)).each do |j|
      runs << [entries[j][0] - lo, entries[j][1]] if entries[j][1] != runs[-1][1]
    end
    runs
  end

  # [name, addr, size] of each input section the map places in the TEXT_OUTPUTS output sections.
  def text_input_sections(map_path)
    out = []
    inside = false
    pending = nil
    File.binread(map_path).split("\n", -1).each do |line|
      if !line.empty? && !line.start_with?(' ')
        inside = TEXT_OUTPUTS.include?(line.split[0])
        next
      end
      next unless inside

      if (m = /\A (\.text\S*)\s*\z/.match(line))
        pending = m[1]
        next
      end
      m = /\A (\.text\S*)?\s+0x([0-9a-f]+)\s+0x([0-9a-f]+)\s+\S/.match(line)
      out << [m[1] || pending, m[2].to_i(16), m[3].to_i(16)] if m && (m[1] || pending)
      pending = nil
    end
    out
  end

  def order(elf, map_path)
    entries = exidx(elf)
    starts = entries.map(&:first)
    keys = {}
    text_input_sections(map_path).each do |name, addr, size|
      next if size.zero?

      runs = unwind_of(entries, starts, addr, size)
      key = runs.size == 1 && runs[0][1].is_a?(Integer) ? runs[0][1] : nil
      (keys[name] ||= []) << key unless keys[name]&.include?(key)
    end
    groups = {}
    keys.each do |name, ks|
      # A name shared by several input sections moves all of them, so only when they agree.
      (groups[ks[0]] ||= []) << name if ks.size == 1 && !ks[0].nil?
    end
    groups.keys.sort.flat_map { |key| groups[key].sort.map { |name| "*(#{name})" } }
  end

  # Every function keeps the unwind entries it had in the first link (a moved one is otherwise unwound wrongly).
  def check(first, second)
    a = exidx(first)
    b = exidx(second)
    sa = a.map(&:first)
    sb = b.map(&:first)
    # The linker's veneers come and go with VENEER_PLACE's moves (scripts/wio/veneer_place.rb); a throw never starts
    # in or unwinds through one.
    fa, fb = [first, second].map { |e| functions(e).reject { |n, _| n.end_with?('_veneer') } }
    bad = fa.keys.select { |n| fb.key?(n) && unwind_of(a, sa, *fa[n]) != unwind_of(b, sb, *fb[n]) }
    unless bad.empty? && fa.keys.sort == fb.keys.sort
      abort "exidx_merge: the reordered link changed unwind entries of #{bad.empty? ? 'the symbol set' : bad.first(5)}"
    end
    [a.size, b.size]
  end

  def ldscript(cmd)
    cmd.each_with_index do |arg, i|
      return [i + 1, cmd[i + 1]] if arg == '-T'
      return [nil, arg.delete_prefix('-Wl,-T')] if arg.start_with?('-Wl,-T')
    end
    abort 'exidx_merge: no -T linker script in the link command'
  end

  def find(name, cmd)
    return name if File.file?(name)

    cmd.each do |arg|
      return File.join(arg[2..], name) if arg.start_with?('-L') && File.file?(File.join(arg[2..], name))
    end
    abort "exidx_merge: linker script #{name} not found"
  end

  def execute(cmd)
    line = cmd.shelljoin
    puts line
    $stdout.flush
    system(*cmd) ? 0 : ($?.exitstatus || 1)
  end

  def link(build, elf, objdump, cmd)
    idx, script = ldscript(cmd)
    abort 'exidx_merge: expected `-T SCRIPT` in the link command' if idx.nil?
    order_ld = File.join(build, 'exidx_order.ld')
    text = File.read(find(script, cmd))
    # A script that marks the place (qspi_xip.ld) gets the order there, else right after the vector table.
    anchor = text.include?(ANCHOR) ? ANCHOR : 'KEEP(*(.isr_vector))'
    abort "exidx_merge: #{script} has no single #{anchor} to order .text after" if text.scan(anchor).size != 1
    text = text.sub(anchor) { "#{anchor}\n\t\tINCLUDE \"#{order_ld}\"" }
    # VENEER_PLACE (scripts/wio/veneer_place.rb): the second link takes the internal pins from veneer_internal.ld.
    pins = 'INCLUDE qspi_xip_internal.ld'
    veneer = nil
    if ENV['WIO_VENEER_PLACE'] != '0' && text.scan(pins).size == 1
      veneer = File.join(build, 'veneer_internal.ld')
      File.write(veneer, File.read(find('qspi_xip_internal.ld', cmd)))
      text = text.sub(pins) { "INCLUDE \"#{veneer}\"" }
    end
    merged = File.join(build, 'exidx_merge.ld')
    File.write(merged, text)
    cmd = cmd.dup
    cmd[idx] = merged
    File.write(order_ld, '')
    first = File.join(build, 'exidx_first.elf')
    first_map = File.join(build, 'exidx_first.map')
    # The first link only measures; it may overflow FLASH where the merged one fits.
    pass1 = cmd.map { |a| a == elf ? first : a } + ['-Wl,--noinhibit-exec', "-Wl,-Map=#{first_map}"]
    return 1 unless execute(pass1).zero?

    lines = order(first, first_map)
    File.write(order_ld, "#{lines.join("\n")}\n")
    placed = nil
    if veneer
      abort 'exidx_merge: no objdump next to the objcopy for veneer_place' if objdump.to_s.empty?
      placed = VeneerPlace.plan(first, first_map, objdump, find('qspi_xip_text.ld', cmd))
      File.write(veneer, VeneerPlace.internal_fragment(find('qspi_xip_internal.ld', cmd), placed))
    end
    status = execute(cmd)
    return status.zero? ? 1 : status if !status.zero? || !File.file?(elf)

    before, after = check(first, elf)
    puts "exidx_merge: #{lines.size} sections grouped, .ARM.exidx #{before} -> #{after} entries"
    if placed
      VeneerPlace.verify(elf, placed)
      puts "veneer_place: #{placed.up.size} functions to internal flash, #{placed.down.size} to QSPI; " \
           "#{placed.veneers} veneers in the first link, #{placed.veneers - placed.before + placed.after} expected"
    end
    0
  end
end

if $PROGRAM_NAME == __FILE__
  sep = ARGV.index('--')
  abort "usage: #{$PROGRAM_NAME} BUILD_DIR FIRMWARE.elf OBJDUMP -- LINK_COMMAND..." unless sep == 3
  exit ExidxMerge.link(ARGV[0], ARGV[1], ARGV[2], ARGV[(sep + 1)..])
end
