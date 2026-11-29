# frozen_string_literal: true

require 'prism'
require 'set'

# DELETED_REFS: a method a WIO_WORLD_STRIP pass deletes must have no reference left in the stripped world, or the
# firmware raises NoMethodError where every other target works. A reference is a call, `super` in an override, a
# Symbol (`&:name`, `method(:name)`, `alias`) or a String naming it to a reflective send.
#
# Sound without receiver types: a reference counts unless it provably cannot reach the deleted def. That is shown only
# for a self call (the lexical class) or a constant receiver (`C.name`, `C.new.name`), and only when no class has both
# that class and the deleted def's owner among its ancestors. Any other receiver counts unless RECEIVER_WAIVERS names it.
module WioDeletedRefs
  # name => { receiver source => why it cannot be a deleted def's owner }.
  RECEIVER_WAIVERS = {
    'finished?' => {
      'battle' => 'the battle scenes\' Game::Battle; only Game::Interpreter#finished? is deleted'
    }
  }.freeze
  # Calls whose first argument names a method.
  REFLECTIVE = %w[send __send__ public_send method public_method instance_method respond_to? alias_method
                  define_method remove_method undef_method].freeze
  UNIVERSAL = %w[Object Kernel BasicObject].freeze
  SELF_BLOCKS = %w[instance_eval instance_exec class_eval class_exec module_eval module_exec new define].freeze

  module_function

  # `pairs`: [source path, stripped path] of every world file; `deleted`: [owner, singleton?, name] of each deleted
  # def. Returns [message, ...] with the source path and line, plus the waivers used as [name, receiver].
  def find(pairs, deleted, root: nil)
    by_name = deleted.group_by { |_, _, name| name }
    return [[], Set.new] if by_name.empty?

    trees = pairs.map { |src, out| [src, out, Prism.parse_file(out).value] }
    graph = ClassGraph.new(trees.map(&:last))
    found = []
    waived = Set.new
    trees.each do |src, out, tree|
      walk(tree, [], 'Object', nil) do |node, owner, def_name, nesting|
        name, hits, recv = reference(node, owner, def_name, nesting, by_name, graph)
        next unless hits && !hits.empty?

        if recv && RECEIVER_WAIVERS.dig(name, recv)
          waived << [name, recv]
          next
        end
        found << "#{where(src, out, node, root)}: #{node.slice.lines.first.strip[0, 80]} -- may reach " \
                 "#{hits.map { |o, s, n| "#{o}#{s ? '.' : '#'}#{n}" }.join(', ')}, which the wio strip deletes"
      end
    end
    [found, waived]
  end

  # [name, deleted defs it may reach, receiver source when it is unresolved] for a reference node, else nil.
  def reference(node, owner, def_name, nesting, by_name, graph)
    case node
    when Prism::CallNode
      if (cands = by_name[node.name.to_s])
        recv = node.receiver
        if recv.nil? || recv.is_a?(Prism::SelfNode)
          return [node.name.to_s, cands.select { |o, *| graph.may_share?(owner, o) }, nil]
        end

        cls = graph.static_class(recv, nesting)
        return [node.name.to_s, cands.select { |o, *| graph.may_share?(cls, o) }, nil] if cls

        return [node.name.to_s, cands, recv.slice]
      end
      arg = node.arguments&.arguments&.first
      if REFLECTIVE.include?(node.name.to_s) && arg.is_a?(Prism::StringNode) && (cands = by_name[arg.unescaped])
        return [arg.unescaped, cands, nil]
      end
    when Prism::SymbolNode
      # A `name:` label is a hash key or keyword, not a method reference.
      return nil if node.opening_loc.nil? && node.closing_loc&.slice == ':'

      cands = by_name[node.unescaped]
      return [node.unescaped, cands, nil] if cands
    when Prism::SuperNode, Prism::ForwardingSuperNode
      cands = by_name[def_name]
      return [def_name, cands.select { |o, *| o != owner && graph.may_share?(owner, o) }, nil] if cands
    end
    nil
  end

  # Yields every node with its lexical owner (nil: unknown), enclosing def name and constant nesting.
  def walk(node, nesting, owner, def_name, &block)
    return unless node.is_a?(Prism::Node)

    yield node, owner, def_name, nesting
    case node
    when Prism::ClassNode, Prism::ModuleNode
      inner = nesting + [node.constant_path.slice.delete_prefix('::')]
      walk(node.superclass, nesting, owner, def_name, &block) if node.is_a?(Prism::ClassNode)
      return walk(node.body, inner, inner.join('::'), nil, &block)
    when Prism::DefNode
      def_name = node.name.to_s
    when Prism::CallNode
      # A block these run with another self: its self calls have an unknown receiver.
      owner = nil if node.block && SELF_BLOCKS.include?(node.name.to_s)
    end
    node.compact_child_nodes.each { |c| walk(c, nesting, owner, def_name, &block) }
  end

  # `src:line` of a stripped node: the source line with the same text nearest the stripped line, since the strip
  # shifts lines; else the stripped copy's own path and line.
  def where(src, out, node, root)
    line = node.location.start_line
    rel = ->(p) { root ? p.delete_prefix("#{root}/") : p }
    return "#{rel.call(out)}:#{line}" if src == out

    text = File.readlines(out)[line - 1]
    src_lines = File.readlines(src)
    hits = src_lines.each_index.select { |i| src_lines[i] == text }
    return "#{rel.call(out)}:#{line} (stripped copy)" if hits.empty?

    "#{rel.call(src)}:#{hits.min_by { |i| (i + 1 - line).abs } + 1}"
  end

  # The world's classes and modules with their superclass and include/extend/prepend edges, resolved lexically.
  class ClassGraph
    def initialize(trees)
      @names = Set.new(UNIVERSAL)
      @edges = Hash.new { |h, k| h[k] = [] }
      pending = []
      trees.each { |t| collect(t, [], pending) }
      pending.each do |from, text, nesting|
        to = resolve(text, nesting)
        @edges[from] << to if to
      end
      @ancestors = {}
    end

    # Whether one object can have both `a` and `b` among its classes' ancestors: then a call made on self in `a`'s
    # code, or on an `a`, can dispatch to `b`'s method. A nil `a` (unresolved) shares with everything.
    def may_share?(a, b)
      return true if a.nil? || UNIVERSAL.include?(b)

      (@shared ||= {})[[a, b]] ||= (@names | [a, b]).any? { |x| ancestors(x).include?(a) && ancestors(x).include?(b) }
    end

    # The class a receiver statically is: a constant (its singleton) or `Constant.new`.
    def static_class(recv, nesting)
      case recv
      when Prism::ConstantReadNode, Prism::ConstantPathNode
        resolve(recv.slice, nesting)
      when Prism::CallNode
        static_class(recv.receiver, nesting) if recv.name == :new && recv.receiver
      end
    end

    def resolve(text, nesting)
      return text.delete_prefix('::') if text.start_with?('::') && @names.include?(text.delete_prefix('::'))

      nesting.size.downto(0) do |i|
        cand = (nesting[0, i] + [text]).join('::')
        return cand if @names.include?(cand)
      end
      nil
    end

    private

    def constant?(node)
      node.is_a?(Prism::ConstantReadNode) || node.is_a?(Prism::ConstantPathNode)
    end

    def ancestors(name)
      @ancestors[name] ||= begin
        seen = Set[name]
        queue = [name]
        until queue.empty?
          @edges[queue.shift].each { |n| queue << n if seen.add?(n) }
        end
        seen | UNIVERSAL
      end
    end

    def collect(node, nesting, pending)
      return unless node.is_a?(Prism::Node)

      case node
      when Prism::ClassNode, Prism::ModuleNode
        inner = nesting + [node.constant_path.slice.delete_prefix('::')]
        name = inner.join('::')
        @names << name
        if node.is_a?(Prism::ClassNode) && constant?(node.superclass)
          pending << [name, node.superclass.slice, nesting]
        end
        return collect(node.body, inner, pending)
      when Prism::CallNode
        if node.receiver.nil? && %i[include extend prepend].include?(node.name) && !nesting.empty?
          node.arguments&.arguments&.each do |arg|
            pending << [nesting.join('::'), arg.slice, nesting] if constant?(arg)
          end
        end
      end
      node.compact_child_nodes.each { |c| collect(c, nesting, pending) }
    end
  end
end
