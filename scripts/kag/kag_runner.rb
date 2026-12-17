# encoding: UTF-8
#
# Conservative structural RUNNER for the KAG-family scenario nodes produced by
# scripts/kag/kag_scenario.rb (KiriKiri2/KAG3 and TyranoScript common subset).
#
# This walks the parsed node list and executes only the unconditional,
# headless structural foundation:
#   * `*label` index + instruction pointer (pc)
#   * `[jump target=*l]`, `[call target=*l]`, `[return]` with a call stack
#   * ordered text / generic-tag / message-wait event trace for a future host
#
# It is engine-neutral: it only EMITS events (a future tag handler or the
# TyranoScript HostBridge is a consumer); it implements NO game tag builtins,
# NO TJS2/expression evaluation, NO variables, NO conditionals, loops or
# macros. Anything in that unsupported set is reported as a structured
# residual and stops the run rather than being guessed or mis-executed.
#
# Event shapes (appended to #events):
#   [:text,   string]
#   [:tag,    name, attrs]          # generic tag the runner does not handle
#   [:wait,   kind]                # message/wait marker: cm / er / p
#   [:residual, kind, tag, line]   # unsupported construct diagnostic; also
#                                  # collected in #residuals
#
# Residual kinds: :conditional, :loop, :macro, :expression, :unresolved_target.

require_relative 'kag_scenario'

module KagScenario
  class Runner
    # Message/wait markers recorded as [:wait, kind]. In headless TRACE mode
    # they never block: the wait is noted and the walk continues so a whole
    # linear script completes.
    WAIT_TAGS = %w[cm er p].freeze

    # Flow/expression constructs the runner deliberately does not execute.
    # Block openers AND their continuations/closers are listed so a linear
    # walk can never silently fall through an if/else/endif or loop body.
    RESIDUAL_TAGS = {
      'if' => :conditional, 'elsif' => :conditional,
      'else' => :conditional, 'endif' => :conditional,
      'loop' => :loop, 'endloop' => :loop,
      'while' => :loop, 'endwhile' => :loop,
      'macro' => :macro, 'endmacro' => :macro,
      # TyranoScript/KAG expression-evaluation tag; TJS is never evaluated.
      'eval' => :expression
    }.freeze

    # In KAG tag syntax an attribute value beginning with `&` is a TJS
    # expression (e.g. storage="&f.file"), not a literal string.
    EXPRESSION_PREFIX = '&'

    attr_reader :nodes, :label_index, :events, :residuals, :stack, :pc,
                :halt_line, :halt_reason

    def initialize(nodes)
      @nodes = nodes
      @label_index = {}
      nodes.each_with_index do |node, i|
        @label_index[node[1]] = i if node[0] == :label
      end

      @events = []
      @residuals = []
      @stack = []
      @pc = 0
      @halted = false
      @halt_line = nil
      @halt_reason = nil
      @ran = false
    end

    # Convenience: parse is the caller's job (KagScenario.parse / parse_file);
    # this runs an already-parsed node list and returns the runner itself.
    def self.run(nodes)
      new(nodes).run
    end

    # Normalise a jump/call target to a label-index key: labels may be written
    # with or without the leading `*`, and quoted vs bare attribute values
    # reach us already unquoted (`"*next"` and `*next"` both parse to "*next").
    def self.normalize_label(ref)
      ref.to_s.strip.sub(/\A\*/, '')
    end

    def run
      return self if @ran

      @ran = true
      pc = 0
      size = @nodes.size

      while pc < size
        node = @nodes[pc]
        nxt = pc + 1

        case node[0]
        when :comment, :label
          # Comments emit nothing; a reached label is a no-op (labels only
          # matter as jump/call targets via the index).
        when :text
          @events << [:text, node[1]]
        when :tag
          name = node[1]
          attrs = node[2] || {}
          line = node[3]

          kind = residual_kind(name, attrs)
          if kind
            # Conservative stop: do not guess branch truthiness, do not skip
            # to a matching endif/endloop (that would silently jump OUT of a
            # block), do not eval an expression. The valid event prefix plus
            # this residual is the result; the caller sees halted?/residuals.
            record_residual(kind, name, line)
            @halted = true
            @halt_reason = kind
            @halt_line = line
            @pc = pc
            return self
          end

          case name
          when 'jump'
            pos = resolve_target(attrs['target'], line, name)
            if pos.nil?
              @halted = true
              @halt_reason = :unresolved_target
              @halt_line = line
              @pc = pc
              return self
            end
            nxt = pos
          when 'call'
            pos = resolve_target(attrs['target'], line, name)
            if pos.nil?
              @halted = true
              @halt_reason = :unresolved_target
              @halt_line = line
              @pc = pc
              return self
            end
            # Return address is the node after the call tag; [return] pops it.
            @stack << pc + 1
            nxt = pos
          when 'return'
            if @stack.empty?
              # [return] with no active call: nowhere to go back to. End the
              # run rather than guessing a destination; this is not a residual
              # because return itself is supported control flow.
              nxt = size
            else
              nxt = @stack.pop
            end
          when *WAIT_TAGS
            @events << [:wait, name]
          else
            # Generic tag the runner does not model (bg, chara, r, ...): emit
            # it for a future host/tag-handler. Control/wait/residual tags
            # never reach this branch.
            @events << [:tag, name, attrs]
          end
        end

        pc = nxt
      end

      @pc = pc
      self
    end

    def halted?
      @halted
    end

    def finished?
      !@halted && @pc >= @nodes.size
    end

    private

    # Return a residual kind if this tag/attribute is unsupported, else nil.
    def residual_kind(name, attrs)
      kind = RESIDUAL_TAGS[name]
      return kind if kind

      # Expression sigil on an otherwise data tag (e.g. storage="&f.x"):
      # reported, never evaluated. Scope variables f./sf./tf./mp. only appear
      # inside such expressions or in exp="..." conditions (caught by the
      # if/eval tag names above), so no loose filename substring scanning.
      attrs.each_value do |value|
        return :expression if value.is_a?(String) && value.start_with?(EXPRESSION_PREFIX)
      end
      nil
    end

    def resolve_target(target, line, name)
      key = self.class.normalize_label(target)
      pos = @label_index[key]
      if pos.nil?
        record_residual(:unresolved_target, name, line, target)
      end
      pos
    end

    def record_residual(kind, name, line, _target = nil)
      record = [:residual, kind, name, line]
      @residuals << record
      # Also surface in the ordered trace so the stop point is visible to a
      # host reading events; diagnostics are not host tag calls.
      @events << record
    end
  end
end
