# encoding: UTF-8
#
# Thin, dependency-free host-CRuby seam between the static KAG/Tyrano `.ks`
# parser (KagScenario) and the TJS2 tree-walk runtime (TjsInterpreter).
#
# Architecture: KAG3 / KiriKiri delegate tag expressions and scenario variable
# expansion to TJS2 (the original engine evaluates `[if exp="..."]`,
# `[eval exp="..."]`, `&expr` and value refs through the TJS2 VM with the KAG
# variable dictionaries `f` / `sf` / `tf` / `mp` in scope). This module is the
# expression/variable half of that integration, composed over the existing
# public parser + interpreter API -- it is NOT a KAG scenario runner:
#
#   * extracts expression sources with small pure string helpers: the `exp`
#     tag attribute and leading `&` (TJS expression) / `*` (value/expansion)
#     markers on whole attr/text values;
#   * strips ONLY those KAG marker wrappers (`&`, `*`, and the `exp="..."`
#     attribute wrapper the .ks parser already unquoted) -- it never `eval`s
#     KAG text as Ruby and never uses send/const_get/method_missing;
#   * evaluates the inner TJS2 source through TjsParser + TjsInterpreter with a
#     root Scope holding `f`, `sf`, `tf`, `mp` as ordinary Ruby Hash objects
#     (member `.` and index `[]` reads/writes, comparisons and arithmetic);
#   * returns plain Ruby values on success.
#
# Conservative residual boundary (deliberately NOT executed): jump/call and
# scenario control flow, line `*labels`, `*label` file/destination attributes,
# macro definitions/invocations and tag builtins/media actions, plus `&`/`*`
# markers embedded in prose rather than occupying a whole simple value
# position. Those yield a structured Residual (or nil for plain text with no
# whole-value marker) and an optional narrow `[KAG-TJS] unsupported expression
# form:` log line. A single expression's narrow parse/InterpreterError is
# caught ONLY around that one expression and returned as a recoverable
# ExpressionFailure; real Ruby bugs (NoMethodError/NameError/...) are NOT
# swallowed.

require_relative 'kag_scenario'
require_relative '../tjs2/tjs_lexer'
require_relative '../tjs2/tjs_parser'
require_relative '../tjs2/tjs_interpreter'

module KagTjsBridge
  # KAG variable dictionary root names. `f` = frame/local variables,
  # `sf` = system variables, `tf` = temp variables, `mp` = macro parameters.
  # They are passed as Ruby Hashes; the TJS member/index path reads/writes
  # string keys on them directly.
  KAG_SCOPES = %w[f sf tf mp].freeze

  # Jump/call/flow tags whose `*label` / file attributes are control
  # destinations rather than TJS value expressions. The bridge never runs
  # scenario flow, so these tags are residual as a whole and their attributes
  # are never evaluated.
  JUMP_CALL_TAGS = %w[jump call].freeze

  # KAG macro definition tags. Macro bodies/invocations are a later stream.
  MACRO_TAGS = %w[macro endmacro].freeze

  # Attribute names that carry a label/file destination rather than an
  # expression/value parameter. A leading `*` in one of these is a KAG label
  # reference (`[jump target="*next"]`, `[call storage="*sub"]`), not a value
  # expansion, and must not be stripped + evaluated as a TJS variable.
  DESTINATION_ATTRS = %w[target storage label to].freeze

  # Name of the fresh global the single-expression wrapper assigns its result
  # to so the public run/lookup API can hand back one value without changing
  # the caller's expression semantics.
  RESULT_VAR = '__kag_bridge_result__'
  private_constant :RESULT_VAR

  # A deliberately-unexecuted KAG form. `reason` is a stable Symbol
  # (:control_flow, :label_definition, :label_ref, :macro, :tag_builtin);
  # `form` is the tag name / node kind, `source` the original node or marker
  # string, and `message` a short human explanation.
  Residual = Struct.new(:reason, :form, :source, :message, keyword_init: true) do
    def residual?
      true
    end

    def ok?
      false
    end

    def value
      nil
    end
  end

  # A KAG expression the bridge tried to evaluate through TJS2 but which
  # failed with the narrow, recoverable parse/InterpreterError. This is a
  # returned result, not a crash, and it is NOT a broad rescue: only
  # TjsInterpreter::InterpreterError is caught around one expression.
  ExpressionFailure = Struct.new(:source, :error_class, :message, keyword_init: true) do
    def residual?
      true
    end

    def ok?
      false
    end

    def value
      nil
    end

    def reason
      :expression_error
    end
  end

  class << self
    # Injectable sink for narrow residual diagnostics (defaults to $stderr).
    # Set to nil or an IO-like object (e.g. StringIO) to silence/capture logs.
    attr_accessor :logger
  end
  self.logger = $stderr

  # --- pure string helpers (no evaluation) -----------------------------------

  # Split a whole attribute/text value that is a leading KAG value marker.
  #
  #   marker_ref("&f.name")   # => ["&", "f.name"]
  #   marker_ref("*target")   # => ["*", "target"]
  #   marker_ref("plain")     # => nil   (no leading marker)
  #   marker_ref("* bullet")  # => nil   ("* " is prose/bullet, not a ref)
  #
  # Only a marker immediately followed by a non-space expression is recognised;
  # embedded markers in larger prose ("hi &f.name;") are not whole-value refs
  # and return nil (the caller treats them as non-evaluated text).
  def self.marker_ref(value)
    return nil unless value.is_a?(String)

    s = value.strip
    return nil if s.length < 2

    marker = s[0]
    return nil unless marker == '&' || marker == '*'
    # A space directly after the marker means prose/bullet (`* item`) or a
    # spaced `& f.x`, not a tight value reference.
    return nil if s[1] =~ /\s/

    inner = s[1..].to_s.strip
    return nil if inner.empty?

    [marker, inner]
  end

  # Read the inner TJS expression source from a parsed tag attribute Hash's
  # `exp` key. The .ks parser already removed the `exp="..."` / `exp='...'`
  # wrapper and unquoted the value, so this is the raw inner expression
  # (e.g. `f.x == 1`). Returns nil when the tag carries no `exp` expression.
  def self.exp_source(attrs)
    return nil unless attrs.is_a?(Hash)

    v = attrs['exp']
    return nil unless v.is_a?(String)
    return nil if v.strip.empty?

    v
  end

  # --- evaluation core --------------------------------------------------------

  # Build a fresh TJS Interpreter whose global Scope defines each root name in
  # `variables` (conventionally the f/sf/tf/mp Hashes, plus any extra host
  # globals the caller wants bare TJS refs to resolve to).
  def self.build_interpreter(variables)
    interp = TjsInterpreter::Interpreter.new
    (variables || {}).each do |name, value|
      interp.global.define(name.to_s, value)
    end
    interp
  end

  # Lex + parse + evaluate ONE TJS expression source with the KAG variable
  # dictionaries in scope, returning its plain Ruby value. Narrow
  # TjsInterpreter::InterpreterError (including recovered parse/error nodes)
  # propagates to the caller; use try_eval for the recoverable wrapper.
  def self.eval_source(source, variables = {})
    src = source.to_s
    return nil if src.strip.empty?

    interp = build_interpreter(variables)
    # Evaluate a single expression and capture its value through the public
    # run/lookup API without changing the expression's own semantics.
    program = TjsParser.parse("var #{RESULT_VAR} = (#{src});")
    interp.run(program)
    interp.lookup(RESULT_VAR)
  end

  # Recoverable evaluation: like eval_source but converts the narrow
  # expression/parse InterpreterError into an ExpressionFailure result instead
  # of raising. No other exception class is rescued (real bugs propagate).
  def self.try_eval(source, variables = {})
    eval_source(source, variables)
  rescue TjsInterpreter::InterpreterError => e
    ExpressionFailure.new(
      source: source.to_s,
      error_class: e.class.name,
      message: e.message.to_s
    )
  end

  # Extract a leading &/* marker from a whole value and evaluate its inner TJS
  # source. Returns the plain value / ExpressionFailure, or nil when the value
  # is not a whole-value marker reference.
  def self.eval_value(value, variables = {})
    ref = marker_ref(value)
    return nil unless ref

    _marker, inner = ref
    try_eval(inner, variables)
  end

  # --- parsed node processing -------------------------------------------------

  # Process one KagScenario node array. Returns a plain evaluated value, a
  # Residual / ExpressionFailure, or nil (no expression in this node).
  def self.process_node(node, variables = {})
    return nil unless node.is_a?(Array)

    kind = node[0]
    case kind
    when :comment
      nil
    when :label
      # A line-anchored `*name` is a label definition / control metadata, not a
      # value expansion. Never evaluate it as a TJS variable.
      residual(:label_definition, 'label', node,
               "line label *#{node[1]} is control metadata, not a TJS value ref")
    when :text
      process_text_node(node, variables)
    when :tag
      process_tag_node(node, variables)
    else
      nil
    end
  end

  # Process an ordered list of parsed KagScenario nodes, returning an aligned
  # Array of per-node results (values / Residuals / failures / nils).
  def self.process(nodes, variables = {})
    (nodes || []).map { |node| process_node(node, variables) }
  end

  # Parse a synthetic .ks string and process all of its nodes. Convenience for
  # the "given scenario text" entry point; composes over KagScenario.parse and
  # never executes scenario control flow.
  def self.process_source(text, variables = {})
    process(KagScenario.parse(text.to_s), variables)
  end

  def self.process_text_node(node, variables)
    text = node[1].to_s
    ref = marker_ref(text)
    # Only a whole-value marker ref is evaluated. Embedded interpolation in
    # prose (`Hello &f.name;`) and `* bullet` narration are deliberately not
    # inline-executed by this thin seam -> nil (no whole expression result).
    return nil unless ref

    _marker, inner = ref
    try_eval(inner, variables)
  end

  def self.process_tag_node(node, variables)
    _kind, name, attrs, _line = node
    tname = name.to_s.downcase
    attrs = attrs.is_a?(Hash) ? attrs : {}

    # 1) Jump/call/flow tags: never run scenario flow and never evaluate their
    #    `*label` / file destination attributes as TJS.
    if JUMP_CALL_TAGS.include?(tname)
      return residual(:control_flow, tname, node,
                      "[#{tname}] is jump/call control flow; the expression " \
                      'bridge does not run scenario flow or evaluate * label ' \
                      'destinations')
    end

    # 2) Macro definitions (and macro invocation bodies) are not executed.
    if MACRO_TAGS.include?(tname)
      return residual(:macro, tname, node,
                      "KAG macro form [#{tname}] is not executed by the " \
                      'expression-only bridge')
    end

    # 3) Explicit `exp="..."` expression attribute (KAG3/Tyrano condition/eval
    #    delegation). Evaluate ONLY the expression; [if]/[while] block and
    #    branch execution, jumps and tag semantics are NOT performed (there is
    #    no scenario control runner).
    exp = exp_source(attrs)
    return try_eval(exp, variables) if exp

    # 4) Leading &/* value markers on ordinary expression/value parameters.
    #    First defend destination attributes: a `*label` in target/storage/...
    #    is a flow/file destination even on a non-jump tag, not a value ref.
    dest_key, dest_value = find_destination_star(attrs)
    if dest_key
      return residual(:label_ref, tname, node,
                      "#{dest_key}=#{dest_value.inspect} is a label/file " \
                      'destination, not a TJS value expansion')
    end

    marker_results = {}
    attrs.each do |key, value|
      next unless value.is_a?(String)

      ref = marker_ref(value)
      next unless ref

      _marker, inner = ref
      marker_results[key] = try_eval(inner, variables)
    end

    # 5) No expression parameter: the tag's action (media/builtin/message) is
    #    out of scope for the expression seam. Structured residual, no log
    #    line (this is a tag action, not a declined expression form).
    if marker_results.empty?
      return residual(:tag_builtin, tname, node,
                      "tag action/builtin not executed by the expression-only " \
                      "bridge: [#{tname}]", emit_log: false)
    end

    return marker_results.values.first if marker_results.size == 1

    marker_results
  end

  # Find a `*`-prefixed destination attribute (target/storage/label/to) whose
  # value is a KAG label/file reference. Returns [key, value] or nil.
  def self.find_destination_star(attrs)
    attrs.each do |key, value|
      next unless value.is_a?(String)
      next unless DESTINATION_ATTRS.include?(key.to_s.downcase)

      ref = marker_ref(value)
      return [key, value] if ref && ref[0] == '*'
    end
    nil
  end

  # Build (and optionally log) a structured residual.
  def self.residual(reason, form, source, message, emit_log: true)
    r = Residual.new(reason: reason, form: form.to_s, source: source,
                     message: message.to_s)
    log_residual(r) if emit_log
    r
  end

  def self.log_residual(result)
    sink = KagTjsBridge.logger
    return unless sink.respond_to?(:puts)

    sink.puts("[KAG-TJS] unsupported expression form: #{result.message}")
  end
end
