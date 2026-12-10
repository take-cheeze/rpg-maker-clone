#!/usr/bin/env ruby
# frozen_string_literal: true

# The Ruby names of an mrbbc world's functions, read from mrbbc_lower's IR: mrb_mN is `Owner#name` (`Owner.name` for a
# singleton method) and a block mrb_bN is `<method>/bK`, K its order among the blocks its function makes (`<body Owner>`
# for a class body's). A name keeps meaning one function across builds whose method numbers differ (the Wio world's
# rewrites, another world), which is what app/wio/mrbbc_hot.txt needs.
#
#   ruby scripts/wio/mrbbc_names.rb place WORLD.ir HOT_LIST OUT
#     writes OUT: an `internal mrb_xN` line (scripts/wio/qspi_xip.rb) for each name of HOT_LIST the world has
module MrbbcNames
  module_function

  def unescape(s)
    s.gsub(/\\(\d{3}|.)/) { |m| m[1..].match?(/\A\d{3}\z/) ? m[1..].to_i(8).chr : m[1..] }
  end

  # { 'mrb_m12' => 'Foo#bar', 'mrb_b3' => 'Foo#bar/b0', ... } for the IR's lines
  def names(lines)
    data = {}
    symtab = []
    defn = {}
    funcs = {}
    cur = nil
    lines.each do |l|
      if l.start_with?('(data "')
        m = l.match(/\A\(data "(\w+)" .*?\(string "((?:[^"\\]|\\.)*)"\)\)/)
        data[m[1]] = unescape(m[2]).b if m
      elsif l.start_with?('(global "mrbbc_symtab"')
        symtab = l.scan(/@"(\w+)"/).flatten
      elsif (m = l.match(/\A\(global "(mrbbc_defn\d+)"/))
        defn[m[1]] = l.scan(/@"(\w+)"/).flatten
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
        l.scan(/&"(mrb_k\d+)"/).flatten.each do |k|
          owner[k] ||= made || "#{me}::<sclass>"
          queue << k
        end
        if (m = l.match(/&"mrbbc_def_table" %\d+ @"(mrbbc_defn\d+)" @"(mrbbc_defi\d+)" \(const long \d+\) %\d+ \(const int (\d+)\)/))
          # info: 4 bytes a def, the method number in bits 0-13 of the first little-endian word (mrbrt.c's def table)
          info = data[m[2]] || ''.b
          sep = %w[1 4].include?(m[3]) ? '.' : '#'
          (defn[m[1]] || []).each_with_index do |dn, i|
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
end

if $PROGRAM_NAME == __FILE__
  abort 'usage: mrbbc_names.rb place WORLD.ir HOT_LIST OUT' unless ARGV.size == 4 && ARGV[0] == 'place'
  _, ir, hot, out = ARGV
  fn = MrbbcNames.names(File.foreach(ir)).invert
  want = MrbbcNames.hot_list(hot)
  found = want.filter_map { |n| fn[n] }
  File.write(out, found.map { |f| "internal #{f}\n" }.join)
  puts "mrbbc hot list: #{found.size} of #{want.size} names are in this world (#{out})"
end
