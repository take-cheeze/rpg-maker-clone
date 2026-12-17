#!/usr/bin/env ruby
# frozen_string_literal: true

# The Ruby names of an mrbbc world's functions, read from mrbbc_lower's IR: mrb_mN is `Owner#name` (`Owner.name` for a
# singleton method) and a block mrb_bN is `<method>/bK`, K its order among the blocks its function makes (`<body Owner>`
# for a class body's). A name keeps meaning one function across builds whose method numbers differ (the Wio world's
# rewrites, another world), which is what app/wio/mrbbc_hot.txt needs.
#
#   ruby scripts/wio/mrbbc_names.rb place WORLD.ir HOT_LIST OUT [WORLD.o OBJDUMP]
require 'open3'
require 'set'

module MrbbcNames
  OUTLINED = /\A(?:OUTLINED_FUNCTION_|outlined_ir_func_)\d+\z/
  # The generated functions routed to QSPI by app/wio/qspi_xip_placement.txt.
  QSPI_FUNCTION = /\Amrb_(?:m|b|k|irep_)/

  module_function

  def unescape(s)
    s.gsub(/\\(\d{3}|.)/) { |m| m[1..].match?(/\A\d{3}\z/) ? m[1..].to_i(8).chr : m[1..] }
  end

  # { 'mrb_m12' => 'Foo#bar', 'mrb_b3' => 'Foo#bar/b0', ... } for the IR's lines
  def names(lines)
    data = {}
    symtab = []
    defn = {}
    drom = {}
    funcs = {}
    cur = nil
    lines.each do |l|
      if l.start_with?('(data "')
        m = l.match(/\A\(data "(\w+)" .*?\(string "((?:[^"\\]|\\.)*)"\)\)/)
        data[m[1]] = unescape(m[2]).b if m
      elsif l.start_with?('(global "mrbbc_symtab"')
        symtab = l.scan(/@"(\w+)"/).flatten
      elsif (m = l.match(/\A\(global "(mrbbc_defn\d*)"/))
        defn[m[1]] = l.scan(/@"(\w+)"/).flatten
      elsif (m = l.match(/\A\(global "(mrbbc_drom\d+)".*?\(addr 12 \(ptr char\) @"(mrbbc_defn\d*)" (\d+)\)/))
        # DEF_ROM node: its run of the def tables' rows starts at byte M[3] of the names (one pointer a name).
        drom[m[1]] = [:defn, m[2], m[3].to_i / 4]
      elsif (m = l.match(/\A\(global "(mrbbc_drom\d+)".*?\(addr 16 \(ptr char\) @"(mrbbc_defi\d*)" (\d+)\)/))
        # DEF_ROM node with --sym-ids (def_idx): 6-byte rows in mrbbc_defi (2-byte method id+flags, min, max, 2-byte symtab index).
        drom[m[1]] = [:defi, m[2], m[3].to_i / 6]
      elsif (m = l.match(/\A\(function "(\w+)"/))
        cur = funcs[m[1]] = []
      elsif cur && l.include?('call ')
        cur << l
      end
    end
    str = ->(key) { data[key]&.delete("\0") }
    out = {}
    owner = { 'mrb_irep_0' => 'Object' }
    queue = ['mrb_irep_0']
    seen = {}
    until queue.empty?
      f = queue.shift
      next if seen[f] || !funcs[f]

      seen[f] = true
      me = owner[f]
      made = nil # the class or module the body made last: the next class body called is its
      funcs[f].each do |l|
        if (m = l.match(/&"mrbbc_(?:class|module)" (?:%\d+ )+@"(\w+)"/))
          made = me == 'Object' ? str.call(m[1]) : "#{me}::#{str.call(m[1])}"
        end
        if (m = l.match(/&"mrbbc_(?:class|module)_in" (?:%\d+ )+@"\w+" %\d+ @"(\w+)"/))
          made = str.call(m[1])
        end
        l.scan(/&"(mrb_k\d+)"/).flatten.each do |k|
          owner[k] ||= made || "#{me}::<sclass>"
          queue << k
        end
        if (m = l.match(/&"mrbbc_def_rom" %\d+ @"(mrbbc_drom\d+)" %\d+ \(const int (\d+)\) \(const long (\d+)\) \(const long (\d+)\)/))
          kind, table, first = drom.fetch(m[1])
          sep = %w[1 4].include?(m[2]) ? '.' : '#'
          start = first + m[3].to_i
          if kind == :defi
            info = data.fetch(table)
            (start...start + m[4].to_i).each do |i|
              row = info.byteslice(6 * i, 6)
              next unless row

              w = row.byteslice(0, 2).unpack1('v')
              sym_i = row.byteslice(4, 2).unpack1('v')
              out["mrb_m#{w & 0x3fff}"] ||= "#{me}#{sep}#{str.call(symtab[sym_i])}"
            end
          else
            names = defn.fetch(table)
            info = data.fetch(table.sub('defn', 'defi'))
            (start...start + m[4].to_i).each do |i|
              w = info.byteslice(4 * i, 2)&.unpack1('v')
              out["mrb_m#{w & 0x3fff}"] ||= "#{me}#{sep}#{str.call(names.fetch(i))}" if w
            end
          end
        elsif (m = l.match(/&"mrbbc_def_table(?:_slice)?" %\d+ @"(mrbbc_defn\d*)" @"(mrbbc_defi\d*)" (?:\(const long (\d+)\) )?\(const long (\d+)\) %\d+ \(const int (\d+)\)/))
          # A slice names only this owner's rows. Older separate tables always start at zero.
          names = defn.fetch(m[1])
          info = data.fetch(m[2])
          sep = %w[1 4].include?(m[5]) ? '.' : '#'
          start = m[3].to_i
          (start...start + m[4].to_i).each do |i|
            dn = names.fetch(i)
            w = info.byteslice(4 * i, 2)&.unpack1('v')
            out["mrb_m#{w & 0x3fff}"] ||= "#{me}#{sep}#{str.call(dn)}" if w
          end
        elsif (m = l.match(/&"mrbbc_def_in_mode_i" %\d+ \(const int (\d+)\) \(const int (\d+)\)/))
          out["mrb_m#{m[2]}"] ||= "#{me}##{str.call(symtab[m[1].to_i])}"
        elsif (m = l.match(/&"mrbbc_def_in_mode" %\d+ @"(\w+)" \(const int (\d+)\)/))
          out["mrb_m#{m[2]}"] ||= "#{me}##{str.call(m[1])}"
        elsif (m = l.match(/&"mrbbc_def_singleton(?:_mode)?" %\d+ @"(\w+)" \(const int (\d+)\)/))
          out["mrb_m#{m[2]}"] ||= "#{me}.#{str.call(m[1])}"
        end
      end
    end
    blocks = Hash.new { |h, k| h[k] = [] }
    funcs.each do |f, ls|
      ls.each do |l|
        m = l.match(/&"mrbbc_(?:block|block_rec|block_nested|lambda)" [^(]*\(const long (\d+)\)/)
        blocks[f] << "mrb_b#{m[1]}" if m && !blocks[f].include?("mrb_b#{m[1]}")
      end
    end
    loop do
      added = false
      blocks.each do |f, bs|
        base = out[f] || (owner[f] && "<body #{owner[f]}>")
        next unless base

        bs.each_with_index do |b, i|
          next if out[b]

          out[b] = "#{base}/b#{i}"
          added = true
        end
      end
      break unless added
    end
    out.select { |k, _| k.start_with?('mrb_m', 'mrb_b') }
  end

  # A hot list's names: a name has a `#` in it, so a comment is a whole line that starts with one
  def hot_list(path)
    File.readlines(path).map(&:strip).reject { |l| l.empty? || l.start_with?('#') }
  end

  # Keep shared sequences reached from internal code beside their callers.
  def internal_outlines(relocations, hot)
    edges = Hash.new { |h, k| h[k] = Set.new }
    section = nil
    relocations.each_line do |line|
      if line.start_with?('RELOCATION RECORDS FOR ')
        section = line[/\ARELOCATION RECORDS FOR \[\.text\.([^\]]+)\]:/, 1]
        next
      end
      next unless section

      target = line.split[2]&.delete_prefix('.text.')
      next unless target&.match?(OUTLINED)

      edges[section] << target
    end
    internal = edges.keys.reject { |name| name.match?(OUTLINED) || name.match?(QSPI_FUNCTION) } + hot
    seen = Set.new
    until internal.empty?
      name = internal.pop
      next unless seen.add?(name)

      internal.concat(edges[name].to_a)
    end
    seen.grep(OUTLINED).sort
  end
end

if $PROGRAM_NAME == __FILE__
  abort 'usage: mrbbc_names.rb place WORLD.ir HOT_LIST OUT [WORLD.o OBJDUMP]' unless [4, 6].include?(ARGV.size) && ARGV[0] == 'place'
  _, ir, hot, out, object, objdump = ARGV
  fn = MrbbcNames.names(File.foreach(ir)).invert
  want = MrbbcNames.hot_list(hot)
  found = want.filter_map { |n| fn[n] }
  rules = found.map { |f| "internal #{f}\n" }
  if object
    relocations, status = Open3.capture2({ 'LC_ALL' => 'C' }, objdump, '-r', object)
    abort "mrbbc placement: #{objdump} -r #{object} failed" unless status.success?

    rules.concat(MrbbcNames.internal_outlines(relocations, found).map { |f| "internal #{f}\n" })
    rules.concat(["text OUTLINED_FUNCTION_*\n", "text outlined_ir_func_*\n"])
  end
  File.write(out, rules.join)
  puts "mrbbc hot list: #{found.size} of #{want.size} names are in this world (#{out})"
end
