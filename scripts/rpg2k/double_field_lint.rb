#!/usr/bin/env ruby
# frozen_string_literal: true

# A save's :double fields are Floats on a Float build and Integers in 1/1024 units on a no-Float one (the Wio and
# SL6806 firmware): code that reads one without converting it runs fine on the PC and is 1024 times off on the device.
# So every read of a :double field by name in mruby-rpg2k/mrblib (`rec[:current_zoom]`) must be
#
#   - the argument of Picture.fixed_of, which converts it on both builds,
#   - inside a FLOAT-BEGIN/END block, whose no-Float form converts it (gen_rpg2k_nofloat.rb), or
#   - on a line marked `# double-field: <why>` (or under such a comment line), where the reason says what converts
#     it or why it needs no conversion.
#
# And the converters take only their own type: Picture.fixed_of only :double fields, Picture.fixed_of_int only :int
# ones (an :int field through fixed_of is taken as already fixed on a no-Float build).
#
# Usage: ruby scripts/rpg2k/double_field_lint.rb   (exits non-zero on a finding)

ROOT = File.expand_path('../..', __dir__)
SCHEMA = File.join(ROOT, 'mruby-lcf', 'mrblib', 'schema.rb')
MRBLIB = File.join(ROOT, 'mruby-rpg2k', 'mrblib')
CONVERTERS = { 'Picture.fixed_of(' => :double, 'Picture.fixed_of_int(' => :int }.freeze
MARK = '# double-field:'
# Option hashes that share a field's name but are not save records.
NOT_RECORDS = /\bopts\z/

# name => type, for the names every table gives the same type.
def field_types(schema_text)
  types = Hash.new { |h, k| h[k] = [] }
  schema_text.scan(/name: :(\w+), type: :(\w+)/) { |name, type| types[name] << type.to_sym }
  types.select { |_, t| t.uniq.size == 1 }.transform_values(&:first)
end

# The converter whose parentheses hold column `col` of `line`, if any.
def enclosing_converter(line, col)
  CONVERTERS.each_key do |call|
    start = 0
    while (at = line.index(call, start))
      depth = 0
      close = nil
      (at + call.size - 1...line.size).each do |i|
        depth += 1 if line[i] == '('
        depth -= 1 if line[i] == ')'
        if depth.zero?
          close = i
          break
        end
      end
      return call if at < col && (close.nil? || col < close)

      start = at + 1
    end
  end
  nil
end

def lint(path, text, types)
  findings = []
  in_float = false
  marked = false
  text.each_line.with_index(1) do |line, n|
    marked_above = marked
    marked = line.lstrip.start_with?(MARK)
    in_float = true if line =~ /^\s*# FLOAT-BEGIN /
    if line =~ /^\s*# FLOAT-END /
      in_float = false
      next
    end
    code = line.sub(/\s*#(?![{]).*$/, '')
    code.to_enum(:scan, /(\w*)\[:(\w+)\]/).each do
      m = Regexp.last_match
      receiver, name = m[1], m[2]
      type = types[name]
      next unless type
      next if receiver.match?(NOT_RECORDS)

      call = enclosing_converter(code, m.begin(2))
      if call && CONVERTERS[call] != type
        findings << "#{path}:#{n}: #{name} is #{type}, but #{call.chomp('(')} takes #{CONVERTERS[call]} fields"
      elsif type == :double && !call && !in_float && !line.include?(MARK) && !marked_above
        findings << "#{path}:#{n}: #{name} is a :double save field read with no conversion " \
                    "(Picture.fixed_of, a FLOAT block, or `#{MARK} <why>`)"
      end
    end
  end
  findings
end

def self_test(types)
  bad = <<~RUBY
    a = pic[:current_zoom]
    b = Picture.fixed_of(pic[:zoom])
    c = Picture.fixed_of_int(pic[:current_zoom])
  RUBY
  good = <<~RUBY
    a = Picture.fixed_of(moving ? pic[:current_zoom] : pic[:finish_x])
    b = Picture.fixed_of_int(pic[:zoom])
    c = opts[:show_x]
    d = title[:timestamp] #{MARK} compared only with others in the same units
    #{MARK} converted below
    f = scr[:tint_current_red]
    # FLOAT-BEGIN x
    e = hero[:flash_current_level]
    # FLOAT-END x
  RUBY
  found = lint('bad', bad, types)
  return "self-test: expected 3 findings in the bad sample, got #{found.inspect}" unless found.size == 3

  found = lint('good', good, types)
  "self-test: expected no findings in the good sample, got #{found.inspect}" unless found.empty?
end

types = field_types(File.read(SCHEMA))
abort "double_field_lint: no :double fields read from #{SCHEMA}" if types.none? { |_, t| t == :double }
if (err = self_test(types))
  abort "double_field_lint: #{err}"
end

files = Dir.glob(File.join(MRBLIB, '**', '*.rb')).sort
findings = files.flat_map { |f| lint(f.delete_prefix("#{ROOT}/"), File.read(f), types) }
if findings.empty?
  puts "double_field_lint: #{files.size} files, every :double save field read converts it"
else
  findings.each { |f| warn f }
  abort "double_field_lint: #{findings.size} finding(s)"
end
