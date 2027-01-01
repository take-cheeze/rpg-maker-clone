#!/usr/bin/env ruby
# encoding: UTF-8
#
# Integration check for U2U Luau plugins -- annotation vocabulary only, no
# execution. The demo ships a Luau runtime (LuauCAbi.dll) but no .luau files
# and no plugin loader UI, so nothing here runs a plugin. What can be
# validated cheaply and deterministically under plain CRuby is what the
# plugin manager and annotation parser need in order to load one: annotation
# blocks that parse, tags the demo's parser vocabulary knows, typed params
# with coherent defaults, struct/command references that resolve, and a
# plugins.json whose entries point at real files with declared params.
#
# The vocabulary (tags, types, struct marker) is reconstructed from the
# demo's recovered P2dPluginAnnotationParser literals. Unknown tags or types
# FAIL here on purpose: real release files carrying new vocabulary must grow
# the lists below deliberately, not slip through silently.
#
# Usage:
#   ruby scripts/rpgu2u/luau_check.rb [DIR ...]
# With no arguments it checks scripts/rpgu2u/fixtures. A DIR may be a
# fixtures-style dir (Example.luau + plugins.json) or a real project's
# luau/plugins dir (checked against ../plugins.json). Exits non-zero on any
# violation.

require "json"

# Tags the demo's parser vocabulary recovers (see the unofficial plugin
# guide's annotation section). Presence in the binary proves the literal,
# not per-tag dispatch -- but an unknown tag proves the file needs a newer
# vocabulary than this check knows.
KNOWN_TAGS = %w[
  plugindesc author help param text type default min max decimals desc
  command arg option value dir parent base orderAfter orderBefore require
].freeze

# Scalar/object types with UI/value-codec evidence in the demo.
KNOWN_TYPES = %w[
  string number boolean select combo file
  actor class skill item weapon armor enemy state switch variable
  common_event animation tileset multiline_string luau
].freeze

Param = Struct.new(:name, :type, :default, :min, :max, :line)
Command = Struct.new(:name, :text, :args)
Argument = Struct.new(:name, :type, :default)
StructDef = Struct.new(:name, :params)

class Checker
  def initialize
    @errors = 0
  end

  attr_reader :errors

  def fail(msg)
    @errors += 1
    warn "  FAIL #{msg}"
  end

  # Split source into annotation blocks: --[[ ... ]] (optional : after the
  # opener) and --[[~struct~Name: ... ]]. Returns [kind, name, body, lineno].
  def blocks(src)
    out = []
    pos = 0
    while (open = src.index("--[[", pos))
      close = src.index("]]", open + 4)
      if close.nil?
        fail "unterminated annotation block at line #{src[0...open].count("\n") + 1}"
        break
      end
      head = src[open + 4...close]
      lineno = src[0...open].count("\n") + 1
      if head.start_with?("~struct~")
        name = head[/\A~struct~([^:\s]+)\s*:?/, 1]
        if name.nil? || name.empty?
          fail "bad struct marker at line #{lineno}"
        else
          out.push [:struct, name, head, lineno]
        end
      else
        out.push [:main, nil, head.sub(/\A:/, ""), lineno]
      end
      pos = close + 2
    end
    out
  end

  # Parse one block body into tag entries: [[tag, rest, lineno]]. A tag line
  # starts with @word; continuation lines append to the previous tag.
  def tags(body, base_line)
    entries = []
    current = nil
    body.each_line.with_index do |line, i|
      if line =~ /^\s*@([A-Za-z]+)\s*(.*)$/
        current = [$1, $2.strip, base_line + i]
        entries.push current
      elsif current
        current[1] = "#{current[1]} #{line.strip}".strip
      end
    end
    entries
  end

  def check_file(path)
    puts "== #{path}"
    src = File.open(path, "rb") { |f| f.read }.force_encoding("UTF-8")
    unless src.valid_encoding?
      fail "#{path}: not valid UTF-8"
      return
    end
    structs = {}
    commands = []
    params = []
    current_param = nil
    current_command = nil
    current_struct = nil
    blocks(src).each do |kind, name, body, lineno|
      if kind == :struct
        if structs.key?(name)
          fail "#{path}:#{lineno}: duplicate struct #{name}"
          next
        end
        current_struct = StructDef.new(name, [])
        structs[name] = current_struct
        current_param = nil
        current_command = nil
      else
        current_struct = nil
      end
      tags(body, lineno).each do |tag, rest, tline|
        unless KNOWN_TAGS.include?(tag)
          fail "#{path}:#{tline}: unknown tag @#{tag}"
          next
        end
        case tag
        when "param"
          fail "#{path}:#{tline}: empty @param" if rest.empty?
          current_param = Param.new(rest, nil, nil, nil, nil, tline)
          (current_struct ? current_struct.params : params).push current_param
          current_command = nil
        when "command"
          fail "#{path}:#{tline}: empty @command" if rest.empty?
          current_command = Command.new(rest, nil, [])
          commands.push current_command
          current_param = nil
        when "arg"
          if current_command.nil?
            fail "#{path}:#{tline}: @arg outside @command"
          else
            fail "#{path}:#{tline}: empty @arg" if rest.empty?
            current_command.args.push Argument.new(rest, nil, nil)
          end
          current_param = nil
        when "struct"
          fail "#{path}:#{tline}: @struct is not a tag (structs use --[[~struct~Name:]])"
        else
          apply_option(path, tline, tag, rest, current_param, current_command)
        end
      end
    end
    check_types(path, params, structs)
    commands.each { |c| check_command(path, c, structs) }
    puts "  ok: #{params.size} params, #{structs.size} structs, #{commands.size} commands"
  end

  def apply_option(path, line, tag, rest, param, command)
    if %w[text desc].include?(tag) && param.nil? && !command.nil?
      command.text = rest if tag == "text"
      return
    end
    target = param || (command && command.args.last)
    if %w[type default min max decimals text desc dir].include?(tag) && target.nil?
      fail "#{path}:#{line}: @#{tag} outside @param/@arg"
      return
    end
    case tag
    when "type" then target.type = rest
    when "default" then target.default = rest
    when "min" then target.min = rest
    when "max" then target.max = rest
    end
  end

  # Innermost type name, unwrapping struct<>/[] layers: "struct<Reward>[]"
  # means an array of the Reward struct.
  def base_type(type)
    return nil if type.nil?
    t = type
    loop do
      case t
      when /\Astruct<(.+)>\z/ then t = $1
      when /\A(.+)\[\]\z/ then t = $1
      else return t
      end
    end
  end

  def check_types(path, params, structs)
    params.each do |p|
      if p.type.nil? || p.type.empty?
        fail "#{path}:#{p.line}: @param #{p.name} has no @type"
        next
      end
      base = base_type(p.type)
      unless KNOWN_TYPES.include?(base) || structs.key?(base)
        fail "#{path}:#{p.line}: unknown type #{p.type}"
        next
      end
      check_default(path, p.line, p.name, base, p.default, structs) unless p.default.nil?
      check_range(path, p) if p.min || p.max
    end
  end

  def check_default(path, line, name, base, value, structs)
    case base
    when "number"
      fail "#{path}:#{line}: @param #{name} default #{value.inspect} is not numeric" unless value =~ /\A-?\d+(\.\d+)?\z/
    when "boolean"
      fail "#{path}:#{line}: @param #{name} default #{value.inspect} is not boolean" unless %w[true false].include?(value)
    else
      if base.end_with?("[]") || structs.key?(base)
        begin
          JSON.parse(value)
        rescue JSON::ParserError
          fail "#{path}:#{line}: @param #{name} default is not JSON"
        end
      end
    end
  end

  def check_range(path, p)
    %w[min max].each do |k|
      v = k == "min" ? p.min : p.max
      next if v.nil?
      fail "#{path}:#{p.line}: @param #{p.name} #{k} #{v.inspect} is not numeric" unless v =~ /\A-?\d+(\.\d+)?\z/
    end
    return if p.min.nil? || p.max.nil?
    fail "#{path}:#{p.line}: @param #{p.name} min #{p.min} > max #{p.max}" if p.min.to_f > p.max.to_f
  end

  def check_command(path, c, structs)
    if c.args.empty?
      fail "#{path}: @command #{c.name} has no @arg"
      return
    end
    c.args.each do |a|
      if a.type.nil? || a.type.empty?
        fail "#{path}: @command #{c.name} arg #{a.name} has no @type"
        next
      end
      base = base_type(a.type)
      unless KNOWN_TYPES.include?(base) || structs.key?(base)
        fail "#{path}: @command #{c.name} arg #{a.name} unknown type #{a.type}"
      end
    end
  end

  def check_manifest(dir)
    path = File.join(dir, "plugins.json")
    unless File.file?(path)
      fail "#{dir}: no plugins.json"
      return
    end
    entries = JSON.parse(File.open(path, "rb") { |f| f.read })
    unless entries.is_a?(Array)
      fail "#{path}: top level is not an array"
      return
    end
    entries.each do |e|
      name = e["name"]
      if name.nil? || name.empty?
        fail "#{path}: entry without name"
        next
      end
      script = File.join(dir, "#{name}.luau")
      fail "#{path}: #{name}.luau missing" unless File.file?(script)
      params = e["parameters"] || {}
      unless params.is_a?(Hash)
        fail "#{path}: #{name} parameters not an object"
        next
      end
      declared = param_names(File.join(dir, "#{name}.luau"))
      params.each_key do |k|
        fail "#{path}: #{name} parameter #{k} not declared by @param" unless declared.include?(k)
      end
    end
    puts "  ok: #{entries.size} plugin entries"
  rescue JSON::ParserError => e
    fail "#{path}: invalid JSON (#{e.message.lines.first.strip})"
  end

  # @param names declared anywhere in the file (main blocks and structs).
  def param_names(path)
    return [] unless File.file?(path)
    src = File.open(path, "rb") { |f| f.read }.force_encoding("UTF-8")
    names = []
    blocks(src).each do |_kind, _name, body, base|
      tags(body, base).each do |tag, rest, _|
        names.push rest if tag == "param" && !rest.empty?
      end
    end
    names
  end
end

dirs = ARGV.dup
env_bed = ENV['RPGU2U_BED']
dirs << env_bed if env_bed && !env_bed.to_s.empty?
dirs = [File.expand_path("fixtures", __dir__)] if dirs.empty?
checker = Checker.new
dirs.each do |dir|
  if File.file?(dir)
    checker.check_file(dir)
    checker.check_manifest(File.dirname(dir))
  else
    Dir.glob(File.join(dir, "*.luau")).sort.each { |f| checker.check_file(f) }
    checker.check_manifest(dir)
  end
end
exit checker.errors.zero? ? 0 : 1
