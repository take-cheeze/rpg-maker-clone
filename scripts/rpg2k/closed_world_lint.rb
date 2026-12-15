#!/usr/bin/env ruby
# frozen_string_literal: true
# encoding: UTF-8
#
# RuboCop-style lint for the Ruby that bc2cpp and mrbbc compile as a closed
# world (mruby-rpg2k, mruby-lcf, mruby-rgss, mruby-mvjs, mruby-rpgu2u,
# mruby-wolf and mruby-renpy mrblib). Each cop flags a construct that lets a
# call reach a method the whole-program analysis cannot see, so a devirtualized
# call site has to keep its dynamic fallback. Parsed with CRuby's bundled Prism,
# so it needs no gem.
#
#   ruby scripts/rpg2k/closed_world_lint.rb                  # check
#   ruby scripts/rpg2k/closed_world_lint.rb --regenerate-baseline  # shrink only
#
# Existing offences live in scripts/rpg2k/closed_world_lint_baseline.txt. The
# check fails on an offence not in the baseline, and on a baseline entry that no
# longer occurs (a ratchet: fixed code must leave the baseline too). A use that
# is genuinely data-driven is allowed in place with a trailing or preceding
#   # rpg2k-lint:allow Cop/Name -- reason
# comment; the reason is required.

BC2CPP_TREE = File.expand_path('../../3rd/nfcxx/bc2cpp', __dir__) unless defined?(BC2CPP_TREE)
require File.join(BC2CPP_TREE, 'tools/bc2cpp/ruby_parse_cache')
require 'set'

ROOT = File.expand_path('../..', __dir__) unless defined?(ROOT)
GEMS = %w[mruby-rpg2k mruby-lcf mruby-rgss mruby-mvjs mruby-rpgu2u mruby-wolf mruby-renpy].freeze
BASELINE = File.join(__dir__, 'closed_world_lint_baseline.txt')

COPS = {
  'Dynamic/MethodMissing' => 'method_missing/respond_to_missing? answers names no class defines',
  'Dynamic/Send' => 'send/public_send/__send__ with a computed name',
  'Dynamic/ConstReflection' => 'const_get/const_set/remove_const/autoload/const_missing',
  'Dynamic/IvarReflection' => 'instance_variable_get/set/defined?/remove_instance_variable',
  'Dynamic/MethodDefinition' => 'define_method/alias/undef/remove_method installed at runtime',
  'Dynamic/GlobalVariableReassignment' => 'a global variable may be written more than once in the closed world',
  'Dynamic/ConstantReassignment' => 'a constant written at more than one site, in a repeatable or conditional context, ' \
                                    'or by ||=/&&=/op=',
  'Dynamic/Eval' => 'eval family, instance_exec/class_exec, binding, method objects',
  'Dynamic/Extend' => 'extend on an object other than self',
  'Dynamic/RescueModifier' => '`expr rescue value` turns any StandardError into control flow',
  'Dynamic/CoreReopen' => 'a class/module body reopens a core class, adding methods to every receiver of it'
}.freeze

SEND = %i[send public_send __send__].to_set
CONST = %i[const_get const_set remove_const autoload].to_set
IVAR = %i[instance_variable_get instance_variable_set instance_variable_defined?
          remove_instance_variable].to_set
DEFINE = %i[define_method define_singleton_method alias_method undef_method remove_method].to_set
EVAL = %i[eval instance_eval class_eval module_eval instance_exec class_exec module_exec
          binding method public_method instance_method].to_set

Offence = Struct.new(:cop, :file, :line, :snippet) do
  def key = [cop, file, snippet]
end

class Linter < Prism::Visitor
  attr_reader :offences, :global_writes, :constant_writes

  def initialize(file, allowed)
    super()
    @file = file
    @allowed = allowed
    @offences = []
    @global_writes = []
    @constant_writes = []
    @nesting = []
    @repeatable_write_depth = 0
    @conditional_write_depth = 0
  end

  %i[block lambda while until for].each do |kind|
    define_method("visit_#{kind}_node") do |node|
      @repeatable_write_depth += 1
      super(node)
    ensure
      @repeatable_write_depth -= 1
    end
  end

  # A write that may not run (bc2cpp's CONST_CONDITIONAL refuses to fold its reads): under a condition or a rescue.
  %i[if unless case case_match and or rescue].each do |kind|
    define_method("visit_#{kind}_node") do |node|
      @conditional_write_depth += 1
      super(node)
    ensure
      @conditional_write_depth -= 1
    end
  end

  def visit_begin_node(node)
    return super(node) unless node.rescue_clause

    @conditional_write_depth += 1
    begin
      super(node)
    ensure
      @conditional_write_depth -= 1
    end
  end

  %i[global_variable_write global_variable_or_write global_variable_and_write
     global_variable_operator_write global_variable_target].each do |kind|
    define_method("visit_#{kind}_node") do |node|
      @global_writes << [node.name, @file, node.location.start_line, node.slice.lines.first.strip,
                         @repeatable_write_depth.positive?]
      super(node)
    end
  end

  def visit_def_node(node)
    add('Dynamic/MethodMissing', node) if %i[method_missing respond_to_missing?].include?(node.name)
    add('Dynamic/ConstReflection', node) if node.name == :const_missing
    @repeatable_write_depth += 1
    super(node)
  ensure
    @repeatable_write_depth -= 1
  end

  def visit_call_node(node)
    name = node.name
    if SEND.include?(name)
      first = node.arguments&.arguments&.first
      add('Dynamic/Send', node) unless first.is_a?(Prism::SymbolNode)
    end
    add('Dynamic/ConstReflection', node) if CONST.include?(name)
    add('Dynamic/IvarReflection', node) if IVAR.include?(name)
    add('Dynamic/MethodDefinition', node) if DEFINE.include?(name)
    add('Dynamic/Eval', node) if EVAL.include?(name) && eval_call?(node)
    add('Dynamic/Extend', node) if name == :extend && node.receiver && !node.receiver.is_a?(Prism::SelfNode)
    super
  end

  # The core classes whose method set the closed world fixes at build time; a body that reopens one adds to that set.
  CORE_CLASSES = %w[Array BasicObject Class Comparable Enumerable Exception FalseClass Float Hash Integer Kernel Module
                    NilClass Numeric Object Proc Range String Struct Symbol TrueClass].freeze

  def visit_class_node(node)
    add('Dynamic/CoreReopen', node) if core_path?(node.constant_path)
    nested(node) { super }
  end

  def visit_module_node(node)
    add('Dynamic/CoreReopen', node) if core_path?(node.constant_path)
    nested(node) { super }
  end

  # CONSTANT_ONCE: bc2cpp may resolve a constant read to its one definition, which holds only when each constant
  # has one write site that runs once. Keyed by the lexical nesting the write sits in.
  %i[constant_write constant_path_write constant_target constant_path_target].each do |kind|
    define_method("visit_#{kind}_node") do |node|
      name = constant_written(node)
      @constant_writes << [(@nesting + [name]).join('::'), @file, node.location.start_line,
                           node.slice.lines.first.strip,
                           @repeatable_write_depth.positive? || @conditional_write_depth.positive?]
      super(node)
    end
  end

  %i[constant_or_write constant_and_write constant_operator_write
     constant_path_or_write constant_path_and_write constant_path_operator_write].each do |kind|
    define_method("visit_#{kind}_node") do |node|
      add('Dynamic/ConstantReassignment', node)
      super(node)
    end
  end

  def visit_alias_method_node(node)
    add('Dynamic/MethodDefinition', node)
    super
  end

  def visit_undef_node(node)
    add('Dynamic/MethodDefinition', node)
    super
  end

  def visit_rescue_modifier_node(node)
    add('Dynamic/RescueModifier', node)
    super
  end

  private

  def constant_written(node)
    case node
    when Prism::ConstantPathWriteNode then node.target.slice
    when Prism::ConstantPathTargetNode then node.slice
    else node.name.to_s
    end
  end

  def nested(node)
    @nesting.push(node.constant_path.slice)
    yield
  ensure
    @nesting.pop
  end

  # Top-level only: `class RPG2k::Array` names the engine's own class.
  def core_path?(path)
    path.is_a?(Prism::ConstantReadNode) && CORE_CLASSES.include?(path.name.to_s)
  end

  # `method`/`binding` are also common local or attribute names; only a bare or
  # self call with the reflective shape counts.
  def eval_call?(node)
    # `MV::JS.eval`: a singleton method of the named class (a native one), not Kernel#eval
    receiver = node.receiver
    if node.name == :eval && (receiver.is_a?(Prism::ConstantReadNode) || receiver.is_a?(Prism::ConstantPathNode))
      return receiver.slice.delete_prefix('::') == 'Kernel'
    end
    return true unless %i[method public_method instance_method binding].include?(node.name)

    node.name == :binding ? node.arguments.nil? : !node.arguments.nil?
  end

  def add(cop, node)
    line = node.location.start_line
    return if @allowed[line]&.include?(cop)

    snippet = node.slice.lines.first.strip.gsub(/\s+/, ' ')[0, 100]
    @offences << Offence.new(cop, @file, line, snippet)
  end
end

ALLOW = /#\s*rpg2k-lint:allow\s+(\S+)\s+--\s+\S/

def lint_file(path, source: nil, root: ROOT, constant_writes: nil)
  rel = path.delete_prefix("#{root}/")
  result = source ? RubyParseCache.parse(source, path) : RubyParseCache.parse_file(path)
  raise "#{rel}: #{result.errors.map(&:message).join('; ')}" unless result.errors.empty?

  # An allow comment covers its own line and, when alone on its line, the next.
  allowed = Hash.new { |h, k| h[k] = Set.new }
  bad = []
  result.comments.each do |c|
    text = c.location.slice
    next unless text.include?('rpg2k-lint:allow')

    m = text.match(ALLOW)
    unless m && COPS.key?(m[1])
      bad << "#{rel}:#{c.location.start_line}: malformed rpg2k-lint:allow (need `Cop/Name -- reason`)"
      next
    end
    line = c.location.start_line
    allowed[line] << m[1]
    allowed[line + 1] << m[1]
  end
  linter = Linter.new(rel, allowed)
  result.value.accept(linter)
  linter.constant_writes.each do |write|
    constant_writes&.push(write) unless allowed[write[2]].include?('Dynamic/ConstantReassignment')
  end
  [linter.offences, bad, linter.global_writes, allowed]
end

def load_baseline
  return Hash.new(0) unless File.exist?(BASELINE)

  File.readlines(BASELINE, chomp: true).each_with_object(Hash.new(0)) do |l, h|
    next if l.empty? || l.start_with?('#')

    count, cop, file, snippet = l.split("\t", 4)
    h[[cop, file, snippet]] = count.to_i
  end
end

def global_reassignment_offences(global_writes)
  global_writes.flat_map do |name, writes|
    conflicting = writes.size > 1 ? writes : writes.select { |_file, _line, _snippet, repeatable| repeatable }
    next [] if conflicting.empty?

    conflicting.map { |file, line, snippet, _repeatable| Offence.new('Dynamic/GlobalVariableReassignment', file, line, snippet) }
  end
end

# A constant written at two sites, or at one site that may run more than once or not at all.
def constant_reassignment_offences(constant_writes)
  constant_writes.group_by(&:first).flat_map do |_name, writes|
    conflicting = writes.size > 1 ? writes : writes.select(&:last)
    conflicting.map { |_n, file, line, snippet, _repeatable| Offence.new('Dynamic/ConstantReassignment', file, line, snippet) }
  end
end

# Lints every closed-world gem file and compares the offences with the baseline.
# Shared by the CLI below and by bc2cpp's closed-world cross-check.
def closed_world_lint_run(root: ROOT)
  files = GEMS.flat_map { |g| Dir[File.join(root, g, 'mrblib', '**', '*.rb')] }.sort
  offences = []
  malformed = []
  global_writes = Hash.new { |h, k| h[k] = [] }
  constant_writes = []
  files.each do |f|
    o, bad, writes, allowed = lint_file(f, root: root, constant_writes: constant_writes)
    offences.concat(o)
    malformed.concat(bad)
    writes.each do |name, file, line, snippet, repeatable|
      global_writes[name] << [file, line, snippet, repeatable] unless allowed[line].include?('Dynamic/GlobalVariableReassignment') ||
                                                                     allowed[line - 1].include?('Dynamic/GlobalVariableReassignment')
    end
  end
  offences.concat(global_reassignment_offences(global_writes))
  offences.concat(constant_reassignment_offences(constant_writes))
  # Defaults to 0: a baseline entry whose offences are all fixed is simply absent.
  counts = Hash.new(0).merge(offences.group_by(&:key).transform_values(&:size))
  baseline = load_baseline
  { files: files, offences: offences, malformed: malformed, counts: counts, baseline: baseline,
    new_offences: offences.select { |o| counts[o.key] > baseline[o.key] },
    stale: baseline.select { |key, n| counts[key] < n } }
end

return unless $PROGRAM_NAME == __FILE__

run = closed_world_lint_run
files = run[:files]
offences = run[:offences]
malformed = run[:malformed]
counts = run[:counts]

if ARGV.include?('--regenerate-baseline')
  grown = counts.select { |key, n| n > load_baseline[key] }
  if !grown.empty? && File.exist?(BASELINE) && !ARGV.include?('--accept-new')
    grown.each_key { |(cop, file, snippet)| warn "new: #{file}: #{cop}: #{snippet}" }
    abort 'refusing to add offences to the baseline; fix them, allow them in place, or pass --accept-new'
  end
  File.open(BASELINE, 'w') do |io|
    io.puts '# rpg2k_closed_world_lint.rb baseline: count<TAB>cop<TAB>file<TAB>snippet.'
    io.puts '# Regenerate with --regenerate-baseline; entries may only disappear.'
    counts.sort.each { |(cop, file, snippet), n| io.puts [n, cop, file, snippet].join("\t") }
  end
  puts "wrote #{counts.size} baseline entries (#{offences.size} offences)"
  exit 0
end

new_offences = run[:new_offences]
stale = run[:stale]

by_cop = offences.group_by(&:cop).transform_values(&:size)
COPS.each_key { |cop| puts format('  %-26s %4d', cop, by_cop.fetch(cop, 0)) }
malformed.each { |m| warn m }
new_offences.uniq(&:key).each do |o|
  warn "#{o.file}:#{o.line}: #{o.cop}: #{COPS[o.cop]}\n    #{o.snippet}"
end
stale.each do |(cop, file, snippet), n|
  warn "#{file}: #{cop}: baseline expects #{n}, found #{counts[[cop, file, snippet]]} -- " \
       "remove it with --regenerate-baseline\n    #{snippet}"
end

if new_offences.empty? && stale.empty? && malformed.empty?
  puts "rpg2k closed-world lint: PASS (#{offences.size} baselined offence(s) in #{files.size} files)"
else
  warn 'rpg2k closed-world lint: FAIL'
  exit 1
end
