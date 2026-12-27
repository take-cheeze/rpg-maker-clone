# The slice of Python a Ren'Py script needs for game state: `if`/`while`
# conditions, menu choice conditions, `$`/`default`/`define` right-hand
# sides and `[var]` interpolation. Python values map onto Ruby ones: None
# nil, True/False true/false, int Integer, float Float, str String, list and
# tuple and set Array (a set is a list without duplicates), dict Hash, class
# instances Renpy::PyInstance, generators and iterators Renpy::PyIter. Calls
# reach the builtins and methods in Expr.builtin / Expr.method_call, `def`s
# and lambdas (Renpy::PyFunc) and classes in the store; anything else is
# UnsupportedCall. A class's dunder methods (comparisons, operators,
# __contains__, __iter__, __next__, __getitem__, __call__, __bool__, __len__,
# __hash__) take part in the matching builtin operations.
#
# Pure Ruby in the mruby/CRuby common subset (see script.rb), so the CRuby
# harness and the per-gem tests exercise this exact source.
module Renpy
  class PySet < Array
  end

  class ExprError < Error; end
  # A call outside the supported builtins: a python statement holding one is
  # skipped whole rather than run with a None in its place.
  class UnsupportedCall < ExprError; end
  # A Python exception in flight: `raise`, or a failure inside `try` (see
  # Python.exc_names). names is the class chain, most derived first.
  class PyException < ExprError
    attr_reader :names, :msg, :value

    def initialize(names, msg, value = nil)
      super(msg.empty? ? names[0] : "#{names[0]}: #{msg}")
      @names = names
      @msg = msg
      @value = value
    end
  end

  # An exception thrown into a generator at its paused yield (close(),
  # throw()): it propagates out of the body even where an ordinary failure
  # would be logged and the statement skipped (Python.failure).
  class PyThrown < PyException
  end

  # What an abandoned PyTask is resumed with at its wait (PyTask#abandon):
  # raised there, it unwinds the block through its finally blocks and with
  # exits. Not an ExprError, so no Python `except` takes it.
  class TaskAbort < StandardError
  end

  class Expr
    TWO_CHAR_OPS = %w[== != <= >= // ** << >>].freeze
    # `=` only for keyword arguments; anywhere else the parser rejects it.
    ONE_CHAR_OPS = %w[+ - * / % ( ) [ ] { } : , < > = | & ^ ~].freeze
    # range() builds a list; past this it is refused rather than allocated.
    MAX_RANGE = 1_000_000
    CMP_OPS = %w[== != < <= > >=].freeze
    # Ren'Py's layout.* yes/no prompts (common/00layout.rpy); a game's own
    # `define layout.X` wins, being a store name.
    LAYOUT = { "ARE_YOU_SURE" => "Are you sure?",
               "QUIT" => "Are you sure you want to quit?",
               "MAIN_MENU" => "Are you sure you want to return to the main menu?\nThis will lose unsaved progress.",
               "LOADING" => "Loading will lose unsaved progress.\nAre you sure you want to do this?",
               "OVERWRITE_SAVE" => "Are you sure you want to overwrite your save?",
               "END_REPLAY" => "Are you sure you want to end the replay?",
               "DELETE_SAVE" => "Are you sure you want to delete this save?" }.freeze
    # Words the grammar owns; a bare one where a value belongs is an error.
    RESERVED = %w[and or not in is if else for lambda yield].freeze
    # Builtins a bare name reaches as a value (`key=len`, `isinstance(x, int)`).
    BUILTIN_VALUES = %w[len str bool int float abs min max round range list enumerate sum any all sorted
                        reversed zip isinstance set frozenset dict tuple map filter partial hasattr getattr setattr divmod _
                        chr ord hex oct bin repr type issubclass iter next hash pow callable].freeze
    CALL_BUILTINS = (BUILTIN_VALUES + %w[super object.__init__ renpy.random.randint random.randint renpy.random.choice
                                         random.choice renpy.random.random random.random renpy.input
                                         itertools.islice itertools.count print eval dict.fromkeys
                                         renpy.random.shuffle random.shuffle renpy.random.sample random.sample
                                         renpy.random.uniform random.uniform renpy.random.randrange random.randrange
                                         math.floor math.ceil math.sqrt math.cos]).freeze
    # Calls that bind a leading callable without invoking it: their first
    # positional argument is deferred to a lazy PyUnresolved marker when it
    # cannot resolve (see Expr.bound_callable), so storing one in a transition
    # list binds instead of skipping the whole definition. renpy.curry joins
    # this list if/when that path lands.
    LAZY_BIND_CALLS = %w[partial].freeze
    # Keywords each builtin takes; nil: any (dict).
    BUILTIN_KW = { "round" => %w[ndigits], "sorted" => %w[key reverse], "min" => %w[key default],
                   "max" => %w[key default], "sum" => %w[start], "dict" => nil,
                   "renpy.input" => %w[prompt default allow exclude length with_none pixel_width screen mask
                                       copypaste multiline],
                   "print" => %w[sep end] }.freeze
    # Operator to its dunder method; the reflected one is "__r" + name[2..].
    BIN_DUNDERS = { "+" => "__add__", "-" => "__sub__", "*" => "__mul__", "/" => "__truediv__",
                    "//" => "__floordiv__", "%" => "__mod__", "**" => "__pow__", "|" => "__or__", "&" => "__and__",
                    "^" => "__xor__", "<<" => "__lshift__", ">>" => "__rshift__" }.freeze
    # Rich comparisons and the reflection tried when the left side has none.
    CMP_DUNDERS = { "<" => "__lt__", "<=" => "__le__", ">" => "__gt__", ">=" => "__ge__" }.freeze
    CMP_REFLECT = { "<" => ">", "<=" => ">=", ">" => "<", ">=" => "<=" }.freeze
    # The builtin values type() hands back and isinstance() accepts.
    TYPE_NAMES = %w[int float str bool list tuple set dict type NoneType function method module generator
                    iterator].freeze
    # Keeps hashes in the fixnum range of a 32-bit mrb_int (see AGENTS.md).
    HASH_MASK = 0x3fff_ffff
    # [[fill]align][sign][#][0][width][,][.precision][type] of str.format.
    FORMAT_SPEC = /\A(?:(.)?([<>=^]))?([-+ ])?(#)?(0)?(\d+)?([,_])?(?:\.(\d+))?([bcdeEfFgGnosxX%])?\z/

    # Entries a memo of parsed source keeps before it starts over.
    MEMO_MAX = 4000

    # src parsed, once: a loop's body is read anew each pass. Evaluating a
    # tree leaves it as it is.
    def self.tree(src)
      @trees = {} if @trees.nil? || @trees.size >= MEMO_MAX
      @trees[src] ||= new(src).parse
    end

    # The value of `src` against `store`, or nil (None) after logging when
    # the source is outside the subset or fails the way Python would raise.
    # Inside a Python `try` an evaluation failure propagates to its handler;
    # a parse failure is the subset's limit, not Python's, and never does.
    def self.value(src, store)
      node = nil
      begin
        node = tree(src)
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        $stderr.puts "[RENPY] expr: #{e.message}: #{src.to_s.strip}"
        return nil
      end
      evaluate(node, store)
    rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
      raise e if (Python.trying? && !e.is_a?(UnsupportedCall)) || e.is_a?(PyThrown)
      $stderr.puts "[RENPY] expr: #{e.message}: #{src.to_s.strip}"
      nil
    end

    # Python truthiness.
    def self.truthy?(v)
      return false if v.nil? || v == false
      return v != 0 if v.is_a?(Integer) || v.is_a?(Float)
      return !v.empty? if v.is_a?(String) || v.is_a?(Array) || v.is_a?(Hash)
      return true unless v.is_a?(PyInstance)
      %w[__bool__ __nonzero__].each do |m|
        found, r = Python.dunder(v, m, [])
        return truthy?(r) if found
      end
      found, r = Python.dunder(v, "__len__", [])
      !found || truthy?(r)
    end

    # Python str(): what `[var]` interpolation shows.
    def self.to_str(v)
      return v if v.is_a?(String)
      return v.str if v.is_a?(PyRef) && v.character?
      return PyLib.native_str(v) if v.is_a?(PyNative)
      if v.is_a?(PyInstance)
        s = Python.dunder_str(v, "__str__")
        return s unless s.nil?
        # An exception instance shows its message, as Python's str(e).
        args = v.attrs["args"]
        return args.size == 1 ? to_str(args[0]) : repr(args) if args.is_a?(Array) && !v.cls.exc_names.nil?
      end
      repr(v)
    end

    # Python repr(), which value() reads back (the save format relies on it).
    # path holds the lists and dicts being written: one inside itself shows
    # as [...] / {...}, as in Python.
    def self.repr(v, path = [])
      if v.nil?
        "None"
      elsif v == true
        "True"
      elsif v == false
        "False"
      elsif v.is_a?(String)
        quote(v)
      elsif (v.is_a?(Array) || v.is_a?(Hash)) && path.any? { |p| p.equal?(v) }
        v.is_a?(Array) ? "[...]" : "{...}"
      elsif v.is_a?(Array)
        path.push(v)
        s = "[" + v.map { |e| repr(e, path) }.join(", ") + "]"
        path.pop
        return v.empty? ? "set()" : "{" + s[1...-1] + "}" if v.is_a?(PySet)
        s
      elsif v.is_a?(Hash)
        path.push(v)
        s = "{" + v.map { |k, e| "#{repr(k, path)}: #{repr(e, path)}" }.join(", ") + "}"
        path.pop
        s
      elsif v.is_a?(PyFunc)
        TYPE_NAMES.include?(v.builtin) ? "<class '#{v.name}'>" : "<function #{v.name}>"
      elsif v.is_a?(PyIter)
        "<#{v.kind} object>"
      elsif v.is_a?(PyInstance)
        s = Python.dunder_str(v, "__repr__")
        return s unless s.nil?
        args = v.attrs["args"]
        return "#{v.cls.name}(#{args.map { |e| repr(e) }.join(', ')})" if args.is_a?(Array) && !v.cls.exc_names.nil?
        "<#{v.cls.name} object>"
      elsif v.is_a?(PyClass)
        "<class '#{v.name}'>"
      elsif v.is_a?(PyMethod)
        "<bound method #{v.fn.name}>"
      elsif v.is_a?(PyModule)
        "<module '#{v.name}'>"
      elsif v.is_a?(PyRef)
        # A transition's text nests in another's (MultipleTransition([...])).
        v.character? ? "<Character #{v.args.nil? ? v.src : repr(v.args["name"])}>" : v.src
      elsif v.is_a?(PyUnresolved)
        # A deferred direct call captured in transition arguments repr's as
        # its stable source-ish text (WipeMove(0.5)); a bare lazy binding has
        # no call text and keeps the marker's own repr.
        v.call_text.nil? ? v.to_s : v.call_text
      else
        v.to_s
      end
    end

    # repr() for a save slot: an instance becomes __pyobj__('Class', {attrs}),
    # which Expr.load rebuilds. A list, dict or object reached more than once
    # (refs, from shared_refs over every value one save writes) is written as
    # __ref__(n, value) the first time and __ref__(n) after, so shared
    # references and cycles load back shared.
    def self.dump(v, refs = nil)
      refs = shared_refs([v]) if refs.nil?
      ref = container?(v) ? refs[v.object_id] : nil
      unless ref.nil?
        return "__ref__(#{ref[0]})" if ref[1]
        ref[1] = true
      end
      body = if v.is_a?(Array)
               items = "[" + v.map { |e| dump(e, refs) }.join(", ") + "]"
               v.is_a?(PySet) ? "set(#{items})" : items
             elsif v.is_a?(Hash)
               dump_pairs(v, refs)
             elsif v.is_a?(PyInstance)
               "__pyobj__(#{quote(v.cls.name)}, #{dump_pairs(v.attrs, refs)})"
             elsif v.is_a?(PyRef)
               v.dump(refs)
             else
               repr(v)
             end
      ref.nil? ? body : "__ref__(#{ref[0]}, #{body})"
    end

    def self.dump_pairs(h, refs)
      "{" + h.map { |k, e| "#{dump(k, refs)}: #{dump(e, refs)}" }.join(", ") + "}"
    end

    # A Character made in Python counts too: two names holding one load
    # back holding one.
    def self.container?(v)
      v.is_a?(Array) || v.is_a?(Hash) || v.is_a?(PyInstance) || (v.is_a?(PyRef) && !v.args.nil?)
    end

    # object_id => [ref number, written yet] for each list, dict and object
    # reached more than once from values.
    def self.shared_refs(values)
      refs = {}
      seen = {}
      values.each { |v| count_refs(v, seen, refs) }
      refs
    end

    def self.count_refs(v, seen, refs)
      return unless container?(v)
      id = v.object_id
      if seen.key?(id)
        refs[id] = [refs.size + 1, false] unless refs.key?(id)
        return
      end
      seen[id] = true
      if v.is_a?(Array)
        v.each { |e| count_refs(e, seen, refs) }
      elsif v.is_a?(PyRef)
        count_refs(v.args, seen, refs)
      else
        (v.is_a?(Hash) ? v : v.attrs).each do |k, e|
          count_refs(k, seen, refs)
          count_refs(e, seen, refs)
        end
      end
    end

    # Reads a dump() back; memo (ref number => value) is shared by every
    # line of one save. An object's class is looked up by name in store
    # and the object rebuilt without calling __init__, as pickle does; a
    # class the store lacks is logged and its object read as None.
    def self.load(src, store, memo = {})
      load_node(new(src).parse, store, memo)
    rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
      $stderr.puts "[RENPY] load: #{e.message}: #{src.to_s.strip}"
      nil
    end

    def self.load_node(node, store, memo = {}, ref = nil)
      case node[0]
      when :list
        out = []
        memo[ref] = out unless ref.nil?
        node[1].each { |n| out.push(load_node(n, store, memo)) }
        out
      when :dict
        h = {}
        memo[ref] = h unless ref.nil?
        node[1].each { |k, v| h[load_node(k, store, memo)] = load_node(v, store, memo) }
        h
      when :call
        return load_ref(node[2], store, memo) if node[1] == "__ref__"
        if node[1] == "set" && node[2].size == 1 && node[2][0][0] == :list
          out = PySet.new
          memo[ref] = out unless ref.nil?
          node[2][0][1].each { |n| out.push(load_node(n, store, memo)) }
          return out
        end
        if node[1] == "__pyref__"
          v = load_pyref(node[2], store, memo)
          memo[ref] = v unless ref.nil?
          return v
        end
        raise ExprError, "call to #{node[1]}() in saved data" unless node[1] == "__pyobj__" && node[2].size == 2
        load_object(node[2], store, memo, ref)
      else
        v = evaluate(node, {})
        memo[ref] = v unless ref.nil?
        v
      end
    end

    # __ref__(n, value) registers value before reading its items (a cycle
    # refers back to it); __ref__(n) is that value again.
    def self.load_ref(args, store, memo)
      n = args[0]
      raise ExprError, "bad __ref__ in saved data" unless !n.nil? && n[0] == :lit && n[1].is_a?(Integer) && args.size <= 2
      return load_node(args[1], store, memo, n[1]) if args.size == 2
      raise ExprError, "__ref__(#{n[1]}) before its value" unless memo.key?(n[1])
      memo[n[1]]
    end

    # PyRef#dump read back. A define's Character is the store's own value,
    # so it follows the script's current define.
    def self.load_pyref(args, store, memo)
      kind = args.empty? ? nil : load_node(args[0], store, memo)
      src = args.size < 2 ? nil : load_node(args[1], store, memo)
      raise ExprError, "bad __pyref__ in saved data" unless src.is_a?(String) && args.size <= 3 &&
                                                            (kind == "character" || kind == "transition")
      return PyRef.new(:transition, src) if kind == "transition"
      if args.size == 3
        a = load_node(args[2], store, memo)
        raise ExprError, "bad __pyref__ arguments in saved data" unless a.is_a?(Hash) && PyRef::CHARACTER_CALLS.include?(src)
        return PyRef.character_call(src, [], a.to_a)
      end
      v = store[src]
      return v if v.is_a?(PyRef) && v.character? && v.args.nil? && v.src == src
      b = PyRef.builtin(src)
      return b if !b.nil? && b.character?
      $stderr.puts "[RENPY] load: Character #{src} is no longer defined; its name speaks"
      PyRef.new(:character, src)
    end

    def self.load_object(args, store, memo, ref)
      name = load_node(args[0], store, memo).to_s
      raise ExprError, "object attributes must be a dict" unless args[1][0] == :dict
      found, cls = resolve(name, store)
      found, cls = [true, Python.exc_class(name)] if !found && Python::EXC_PARENT.key?(name)
      obj = found && cls.is_a?(PyClass) ? PyInstance.new(cls) : nil
      memo[ref] = obj unless ref.nil?
      # Attributes are read even for a missing class: they may hold the
      # first copy of a reference a later value repeats.
      args[1][1].each do |k, v|
        key = load_node(k, store, memo)
        x = load_node(v, store, memo)
        obj.attrs[key] = x unless obj.nil?
      end
      $stderr.puts "[RENPY-PY] load: class #{name} not defined; its object reads as None" if obj.nil?
      obj
    end

    # A single-quoted literal with no raw newline, so it fits one save line.
    def self.quote(s)
      out = "'"
      i = 0
      while i < s.size
        c = s[i]
        out += if c == "\\"
                 "\\\\"
               elsif c == "'"
                 "\\'"
               elsif c == "\n"
                 "\\n"
               elsif c == "\r"
                 "\\r"
               elsif c == "\t"
                 "\\t"
               else
                 c
               end
        i += 1
      end
      out + "'"
    end

    # defer: an outer known transition/displayable capture is evaluating its
    # argument subtree, so an unresolvable direct call there is stored as a
    # logged placeholder instead of aborting the outer call. It is a local
    # context (mirrors lazy_callable), never a global rescue: top-level and
    # ordinary evaluation start with defer false and stay strict.
    def self.evaluate(node, store, defer: false)
      case node[0]
      when :lit
        node[1]
      when :name
        lookup(node[1], store)
      when :list
        node[1].map { |n| evaluate(n, store, defer: defer) }
      when :dict
        h = {}
        node[1].each { |k, v| h[key(evaluate(k, store, defer: defer))] = evaluate(v, store, defer: defer) }
        h
      when :index
        index(evaluate(node[1], store, defer: defer), evaluate(node[2], store, defer: defer))
      when :slice
        lo = node[2].nil? ? nil : evaluate(node[2], store, defer: defer)
        hi = node[3].nil? ? nil : evaluate(node[3], store, defer: defer)
        step = node[4].nil? ? nil : evaluate(node[4], store, defer: defer)
        slice(evaluate(node[1], store, defer: defer), lo, hi, step)
      when :fstr
        fstring(node[1], store)
      when :call
        unless Python.task.nil?
          r = Python.hooked_call(node, store)
          return r[0] unless r.nil?
        end
        name = node[1]
        # partial()/curry only store their callable; an unresolvable name in
        # that binding slot must not skip the whole enclosing transition/list.
        lazy_bind = LAZY_BIND_CALLS.include?(name)
        # A known transition/displayable capture (MultipleTransition,
        # ImageDissolve, ...) is a headless degrade boundary: `capture` opens
        # the deferral context for this call's argument subtree, while
        # `defer` is the context inherited from an outer capture.
        capture = PyRef::TRANSITION_CALLS.include?(name)
        arg_defer = defer || capture
        args, kw = call_args(node[2], node[3], store,
                             lazy_callable: lazy_bind, defer_calls: arg_defer)
        begin
          call(name, args, store, kw)
        rescue UnsupportedCall => e
          # Strict outside a captured transition/displayable argument subtree:
          # re-raise and let the statement skip exactly as before. Only an
          # outer capture's inherited context defers, and only the unknown
          # callable dispatch (UnsupportedCall), not argument Type/value errors.
          raise unless defer
          # Log the recovered error (visible, [RENPY]-tagged) and keep the
          # call's source-ish text as a lazy unresolved placeholder. Its repr
          # round-trips through the outer PyRef.transition_call so the outer
          # transition binds and headless transition.rb degrades it; the
          # marker raises the original NameError only if actually invoked.
          parts = args.map { |a| repr(a) }
          kw.each { |k, v| parts.push("#{k}=#{repr(v)}") }
          text = "#{name}(#{parts.join(', ')})"
          $stderr.puts "[RENPY] deferred unknown call in transition arguments: #{e.message}: #{text}"
          PyUnresolved.new(name, text)
        end
      when :yield
        Python.yield_value(node[1].nil? ? nil : evaluate(node[1], store, defer: defer))
      when :yield_from
        Python.yield_from(evaluate(node[1], store, defer: defer))
      when :mcall
        recv = evaluate(node[1], store, defer: defer)
        args, kw = call_args(node[3], node[4], store, defer_calls: defer)
        call_method(recv, node[2], args, kw, store, node[2])
      when :callv
        f = evaluate(node[1], store, defer: defer)
        args, kw = call_args(node[2], node[3], store, defer_calls: defer)
        Python.call_value(f, args, kw, store)
      when :attr
        Python.getattr(evaluate(node[1], store, defer: defer), node[2])
      when :ifexp
        if truthy?(evaluate(node[1], store, defer: defer))
          evaluate(node[2], store, defer: defer)
        else
          evaluate(node[3], store, defer: defer)
        end
      when :lambda
        Python.make_lambda(node, store)
      when :comp
        comprehension(node, store)
      when :set
        uniq(node[1].map { |n| evaluate(n, store, defer: defer) })
      when :not
        !truthy?(evaluate(node[1], store, defer: defer))
      when :and
        a = evaluate(node[1], store, defer: defer)
        truthy?(a) ? evaluate(node[2], store, defer: defer) : a
      when :or
        a = evaluate(node[1], store, defer: defer)
        truthy?(a) ? a : evaluate(node[2], store, defer: defer)
      when :neg
        v = evaluate(node[1], store, defer: defer)
        found, r = Python.dunder(v, "__neg__", [])
        found ? r : -num(v)
      when :pos
        num(evaluate(node[1], store, defer: defer))
      when :bin
        binop(node[1], evaluate(node[2], store, defer: defer), evaluate(node[3], store, defer: defer))
      when :cmp
        # Chained, as Python: a < b < c is a < b and b < c, b evaluated once.
        ops = node[1]
        rands = node[2]
        left = evaluate(rands[0], store, defer: defer)
        i = 0
        while i < ops.size
          right = evaluate(rands[i + 1], store, defer: defer)
          return false unless compare(ops[i], left, right)
          left = right
          i += 1
        end
        true
      else
        raise ExprError, "bad node #{node[0]}"
      end
    end

    # Unset persistent fields read as None in Ren'Py; any other unknown name
    # is Python's NameError.
    def self.lookup(name, store)
      return store[name] if store.key?(name)
      # The root store module as a value: setattr(store, dynamic_name, v).
      # `store.x` reads are special-cased below straight through the scope.
      return PyModule.new("store") if name == "store" || name == "renpy.store"
      if name.include?(".")
        own = in_store(name)
        return lookup(own, store_root(store)) unless own.nil?
        return LAYOUT[name[7..]] if name.start_with?("layout.") && LAYOUT.key?(name[7..])
        found, v = resolve(name, store)
        return v if found
      end
      return nil if name.start_with?("persistent.")
      return builtin_value(name) if BUILTIN_VALUES.include?(name)
      return Python.exc_class(name) if Python::EXC_PARENT.key?(name)
      ref = PyRef.builtin(name)
      return ref unless ref.nil?
      found, v = PyLib.lookup(name, store)
      return v if found
      raise ExprError, "name '#{name}' is not defined"
    end

    # One value per builtin name, so `type(1) == int` and `is` hold.
    def self.builtin_value(name)
      @builtin_values = {} if @builtin_values.nil?
      @builtin_values[name] = PyFunc.new(name, [], {}, [], name) unless @builtin_values.key?(name)
      @builtin_values[name]
    end

    # x of `store.x` (Ren'Py's store module: past the names of the calling
    # function), nil for any other name.
    def self.in_store(name)
      return name[6..] if name.start_with?("store.") && name.size > 6
      name.start_with?("renpy.store.") && name.size > 12 ? name[12..] : nil
    end

    def self.store_root(store)
      store.is_a?(Scope) ? store.root : store
    end

    # [found, value] for a name, a dotted one walking attributes from the
    # longest prefix the store holds; dotted store keys (persistent.x,
    # config.name) win over attributes.
    def self.resolve(name, store)
      return [true, store[name]] if store.key?(name)
      own = in_store(name)
      return resolve(own, store_root(store)) unless own.nil?
      parts = name.split(".")
      k = parts.size - 1
      while k > 0
        pre = parts[0, k].join(".")
        if store.key?(pre)
          v = store[pre]
          while k < parts.size
            return [false, nil] unless Python.object?(v)
            v = Python.getattr(v, parts[k])
            k += 1
          end
          return [true, v]
        end
        k -= 1
      end
      [false, nil]
    end

    # Positional and keyword argument values, `*seq` and `**dict` spread.
    # lazy_callable: the first positional node is partial()/curry's callable
    # binding, evaluated through bound_callable so an unresolvable bare name is
    # stored as a PyUnresolved marker instead of aborting argument evaluation.
    # defer_calls: this call is a known transition/displayable capture (or sits
    # in one's argument subtree), so direct unknown calls in these arguments
    # evaluate to logged placeholders rather than raising (see Expr.evaluate).
    def self.call_args(arg_nodes, kw_nodes, store, lazy_callable: false, defer_calls: false)
      args = []
      arg_nodes.each_with_index do |n, i|
        if n[0] == :star
          args.concat(iter_values(evaluate(n[1], store, defer: defer_calls)))
        elsif lazy_callable && i == 0
          args.push(bound_callable(n, store))
        else
          args.push(evaluate(n, store, defer: defer_calls))
        end
      end
      kw = []
      kw_nodes.each do |k, n|
        v = evaluate(n, store, defer: defer_calls)
        unless k.nil?
          kw.push([k, v])
          next
        end
        raise ExprError, "argument after ** must be a dict, not #{type_name(v)}" unless v.is_a?(Hash)
        v.each do |kk, vv|
          raise ExprError, "keywords must be strings" unless kk.is_a?(String)
          kw.push([kk, vv])
        end
      end
      [args, kw]
    end

    # Evaluates partial()/curry's bound callable (its first positional arg).
    # functools.partial stores that value without calling it, so a bare game
    # name this runtime cannot resolve (a KS transition/factory class) must
    # not raise here and skip the whole enclosing definition: keep it as a
    # lazy PyUnresolved marker instead. The marker raises only if the partial
    # is later invoked (Python.call_value); ordinary name lookups elsewhere
    # keep their normal NameError.
    def self.bound_callable(node, store)
      evaluate(node, store)
    rescue ExprError => e
      # why: defer ONLY a failed bare name lookup (NameError), and only when
      # the callable expression itself is that name. A nested error inside a
      # larger expression, an UnsupportedCall, or an AttributeError re-raises;
      # this is a narrow rescue, not method_missing/send/const_get/eval.
      raise unless node[0] == :name
      m = e.message.match(/\Aname '(.+)' is not defined\z/)
      raise if m.nil?
      PyUnresolved.new(m[1])
    end

    # List, set and dict comprehensions and generator expressions (a lazy
    # PyGen whose loop yields each value); the targets live in their own
    # scope, as in Python 3.
    def self.comprehension(node, store)
      scope = Scope.new({}, store)
      if node[1] == :gen
        gen = nil
        gen = PyGen.new("<genexpr>", lambda { comp_loop(node, 0, scope, gen) }, scope)
        return gen
      end
      out = node[1] == :dict ? {} : []
      comp_loop(node, 0, scope, out)
      node[1] == :set ? uniq(out) : out
    end

    def self.comp_loop(node, k, scope, out)
      clauses = node[3]
      if k == clauses.size
        if out.is_a?(PyGen)
          Python.gen_yield(evaluate(node[2], scope))
          return
        end
        raise ExprError, "comprehension of more than #{MAX_RANGE} items" if out.size >= MAX_RANGE
        if node[1] == :dict
          out[Expr.key(evaluate(node[2][0], scope))] = evaluate(node[2][1], scope)
        else
          out.push(evaluate(node[2], scope))
        end
        return
      end
      c = clauses[k]
      if c[0] == :if
        comp_loop(node, k + 1, scope, out) if truthy?(evaluate(c[1], scope))
        return
      end
      each_value(evaluate(c[2], scope)) do |v|
        Python.assign(c[1], v, scope, [])
        comp_loop(node, k + 1, scope, out)
      end
    end

    def self.uniq(list)
      out = PySet.new
      list.each { |v| out.push(v) unless contains?(out, v) }
      out
    end

    def self.type_name(v)
      if v.nil? then "NoneType"
      elsif v == true || v == false then "bool"
      elsif v.is_a?(Integer) then "int"
      elsif v.is_a?(Float) then "float"
      elsif v.is_a?(String) then "str"
      elsif v.is_a?(PySet) then "set"
      elsif v.is_a?(Array) then "list"
      elsif v.is_a?(Hash) then "dict"
      elsif v.is_a?(PyFunc) then "function"
      elsif v.is_a?(PyInstance) then v.cls.name
      elsif v.is_a?(PyClass) then "type"
      elsif v.is_a?(PyMethod) then "method"
      elsif v.is_a?(PyModule) then "module"
      elsif v.is_a?(PyIter) then v.kind
      elsif v.is_a?(PyRef) then v.character? ? "ADVCharacter" : "Transition"
      elsif v.is_a?(PyNative) then PyLib.type_name(v)
      else v.class.to_s
      end
    end

    def self.numeric?(v)
      v.is_a?(Integer) || v.is_a?(Float) || v == true || v == false
    end

    # bool is an int subclass in Python: True + 1 == 2.
    def self.num(v)
      return v if v.is_a?(Integer) || v.is_a?(Float)
      return 1 if v == true
      return 0 if v == false
      raise ExprError, "#{type_name(v)} is not a number"
    end

    def self.binop(op, a, b)
      return instance_binop(op, a, b) if a.is_a?(PyInstance) || b.is_a?(PyInstance)
      return PyLib.binop(op, a, b) if a.is_a?(PyNative) || b.is_a?(PyNative)
      return percent_format(a, b) if op == "%" && a.is_a?(String)
      case op
      when "+"
        if (a.is_a?(String) && b.is_a?(String)) || (a.is_a?(Array) && b.is_a?(Array))
          a + b
        else
          num(a) + num(b)
        end
      when "-"
        return pick(a, b, false) if a.is_a?(PySet) && b.is_a?(PySet)
        num(a) - num(b)
      when "|", "&", "^", "<<", ">>" then bit_op(op, a, b)
      when "**"
        x = num(a)
        y = num(b)
        # A negative int exponent gives a float in Python, not a Rational.
        x.is_a?(Float) || y.is_a?(Float) || y < 0 ? x.to_f**y : x**y
      when "*"
        if (a.is_a?(String) || a.is_a?(Array)) && b.is_a?(Integer)
          b > 0 ? a * b : a[0, 0]
        elsif a.is_a?(Integer) && (b.is_a?(String) || b.is_a?(Array))
          a > 0 ? b * a : b[0, 0]
        else
          num(a) * num(b)
        end
      when "/"
        d = num(b)
        raise ExprError, "division by zero" if d == 0
        num(a).to_f / d
      when "//", "%"
        x = num(a)
        d = num(b)
        raise ExprError, "division by zero" if d == 0
        # Ruby's Integer / and % round toward negative infinity, as Python's.
        if op == "%"
          x % d
        elsif x.is_a?(Integer) && d.is_a?(Integer)
          x / d
        else
          (x.to_f / d).floor.to_f
        end
      else
        raise ExprError, "operator #{op} not supported"
      end
    end

    def self.set_of(items)
      PySet.new.concat(items)
    end

    # The items of set a that are in b (wanted: true) or are not.
    def self.pick(a, b, wanted)
      set_of(a.select { |x| contains?(b, x) == wanted })
    end

    def self.bit_op(op, a, b)
      if a.is_a?(PySet) && b.is_a?(PySet)
        case op
        when "|" then return set_of(a + pick(b, a, false))
        when "&" then return pick(a, b, true)
        when "^" then return set_of(pick(a, b, false) + pick(b, a, false))
        end
      end
      return a.merge(b) if op == "|" && a.is_a?(Hash) && b.is_a?(Hash)
      x = num(a)
      y = num(b)
      unless x.is_a?(Integer) && y.is_a?(Integer)
        raise ExprError, "unsupported operand type(s) for #{op}: '#{type_name(a)}' and '#{type_name(b)}'"
      end
      raise ExprError, "ValueError: negative shift count" if y < 0 && (op == "<<" || op == ">>")
      r = case op
          when "|" then x | y
          when "&" then x & y
          when "^" then x ^ y
          when "<<" then x * 2**y
          else x / 2**y
          end
      # Two truth values stay one.
      (a == true || a == false) && (b == true || b == false) && !op.include?("<") && !op.include?(">") ? r == 1 : r
    end

    # a.__op__(b), else b.__rop__(a).
    def self.instance_binop(op, a, b)
      name = BIN_DUNDERS[op]
      raise ExprError, "operator #{op} not supported" if name.nil?
      found, r = Python.dunder(a, name, [b])
      return r if found
      found, r = Python.dunder(b, "__r#{name[2..]}", [a])
      return r if found
      raise ExprError, "unsupported operand type(s) for #{op}: '#{type_name(a)}' and '#{type_name(b)}'"
    end

    # a.__lt__(b) and the like, else the reflection on b; nil when neither
    # side defines one.
    def self.rich_compare(op, a, b)
      found, r = Python.dunder(a, CMP_DUNDERS[op], [b])
      return truthy?(r) if found
      found, r = Python.dunder(b, CMP_DUNDERS[CMP_REFLECT[op]], [a])
      found ? truthy?(r) : nil
    end

    def self.compare(op, a, b)
      case op
      when "==" then eq?(a, b)
      when "!=" then ne?(a, b)
      when "in" then contains?(b, a)
      when "not in" then !contains?(b, a)
      when "is" then a.equal?(b)
      when "is not" then !a.equal?(b)
      else
        if a.is_a?(PyInstance) || b.is_a?(PyInstance)
          r = rich_compare(op, a, b)
          raise ExprError, "'#{op}' not supported between #{type_name(a)} and #{type_name(b)}" if r.nil?
          return r
        end
        c = order(op, a, b)
        case op
        when "<" then c < 0
        when "<=" then c <= 0
        when ">" then c > 0
        else c >= 0
        end
      end
    end

    def self.ne?(a, b)
      found, r = Python.dunder(a, "__ne__", [b])
      found ? truthy?(r) : !eq?(a, b)
    end

    def self.eq?(a, b)
      return num(a) == num(b) if numeric?(a) && numeric?(b)
      if a.is_a?(PyInstance) || b.is_a?(PyInstance)
        found, r = Python.dunder(a, "__eq__", [b])
        found, r = Python.dunder(b, "__eq__", [a]) unless found
        return found ? truthy?(r) : a.equal?(b)
      end
      if a.is_a?(PySet) || b.is_a?(PySet)
        return a.is_a?(PySet) && b.is_a?(PySet) && a.size == b.size && a.all? { |x| contains?(b, x) }
      end
      if a.is_a?(Array) && b.is_a?(Array)
        return false unless a.size == b.size
        i = 0
        while i < a.size
          return false unless eq?(a[i], b[i])
          i += 1
        end
        return true
      end
      a == b
    end

    def self.order(op, a, b)
      c = nil
      if a.is_a?(PyInstance) || b.is_a?(PyInstance)
        # sorted/min/max: ordered by __lt__ (or its reflection) alone.
        lt = rich_compare("<", a, b)
        unless lt.nil?
          return -1 if lt
          return rich_compare("<", b, a) ? 1 : 0
        end
      elsif numeric?(a) && numeric?(b)
        c = num(a) <=> num(b)
      elsif (a.is_a?(String) && b.is_a?(String)) || (a.is_a?(Array) && b.is_a?(Array)) || a.is_a?(PyNative)
        c = a <=> b
      end
      raise ExprError, "'#{op}' not supported between #{type_name(a)} and #{type_name(b)}" if c.nil?
      c
    end

    def self.contains?(container, x)
      if container.is_a?(String)
        raise ExprError, "'in <string>' requires str, not #{type_name(x)}" unless x.is_a?(String)
        return container.include?(x)
      end
      if container.is_a?(Array)
        container.each { |e| return true if eq?(e, x) }
        return false
      end
      return container.key?(key(x)) if container.is_a?(Hash)
      if container.is_a?(PyIter)
        # Pulled only up to the match, as Python consumes an iterator.
        each_value(container) { |e| return true if eq?(e, x) }
        return false
      end
      found, r = Python.dunder(container, "__contains__", [x])
      return truthy?(r) if found
      return contains?(iter_values(container), x) if container.is_a?(PyInstance) && container.cls.find("__iter__")[0]
      raise ExprError, "argument of type #{type_name(container)} is not iterable"
    end

    # mruby's small hashes compare keys without calling #hash, so an
    # unhashable instance (see PyInstance#hash) is checked here explicitly.
    def self.key(k)
      k.hash if k.is_a?(PyInstance)
      k
    end

    def self.int_arg(v)
      raise ExprError, "#{type_name(v)} is not an integer" unless v.is_a?(Integer)
      v
    end

    def self.index(c, k)
      if c.is_a?(Hash)
        raise ExprError, "KeyError: #{repr(k)}" unless c.key?(key(k))
        return c[k]
      end
      found, r = Python.dunder(c, "__getitem__", [k])
      return r if found
      raise ExprError, "'#{type_name(c)}' object is not subscriptable" unless c.is_a?(Array) || c.is_a?(String)
      i = int_arg(k)
      i += c.size if i < 0
      raise ExprError, "index #{k} out of range" if i < 0 || i >= c.size
      c[i]
    end

    # Python slices clamp out-of-range bounds instead of raising.
    def self.slice(c, lo, hi, step = nil)
      raise ExprError, "'#{type_name(c)}' object is not subscriptable" unless c.is_a?(Array) || c.is_a?(String)
      if step.nil? || step == 1
        a, b = slice_bounds(c.size, lo, hi)
        return c[a, b - a]
      end
      out = slice_indices(c.size, lo, hi, step).map { |i| c[i] }
      c.is_a?(String) ? out.join : out
    end

    # The indices an extended slice [lo:hi:step] picks, as CPython's
    # PySlice_AdjustIndices clamps them.
    def self.slice_indices(n, lo, hi, step)
      step = int_arg(step)
      raise ExprError, "ValueError: slice step cannot be zero" if step == 0
      a = lo.nil? ? (step < 0 ? n - 1 : 0) : slice_clamp(int_arg(lo), n, step)
      b = hi.nil? ? (step < 0 ? -1 : n) : slice_clamp(int_arg(hi), n, step)
      out = []
      i = a
      while step > 0 ? i < b : i > b
        out.push(i)
        i += step
      end
      out
    end

    def self.slice_clamp(i, n, step)
      if i < 0
        i += n
        return step < 0 ? -1 : 0 if i < 0
      elsif i >= n
        return step < 0 ? n - 1 : n
      end
      i
    end

    # [start, end] of a slice over n items, clamped, end never below start.
    def self.slice_bounds(n, lo, hi)
      a = lo.nil? ? 0 : int_arg(lo)
      b = hi.nil? ? n : int_arg(hi)
      a += n if a < 0
      b += n if b < 0
      a = 0 if a < 0
      a = n if a > n
      b = n if b > n
      b = a if b < a
      [a, b]
    end

    def self.want_args(name, args, min, max)
      return if args.size >= min && args.size <= max
      raise ExprError, "#{name}() takes #{min == max ? min : "#{min} to #{max}"} arguments (#{args.size} given)"
    end

    # What a for loop or an unpacking walks: a list itself, a dict's keys,
    # a str's characters.
    # An iterator (a generator, iter()'s value, an object with __next__) is
    # drained, so a second pass over it sees nothing, as in Python.
    def self.iter_values(v)
      return v if v.is_a?(Array)
      return v.keys if v.is_a?(Hash)
      return v.rest if v.is_a?(PyIter)
      found, r = Python.dunder(v, "__iter__", [])
      if found
        return drain(r) if r.is_a?(PyInstance) && r.cls.find("__next__")[0]
        raise ExprError, "iter() returned non-iterator of type '#{type_name(r)}'" if r.equal?(v)
        return iter_values(r)
      end
      raise ExprError, "'#{type_name(v)}' object is not iterable" unless v.is_a?(String)
      out = []
      i = 0
      while i < v.size
        out.push(v[i])
        i += 1
      end
      out
    end

    # Calls it.__next__() until StopIteration, at most MAX_LOOP times.
    def self.drain(it)
      out = []
      f = Python.getattr(it, "__next__")
      while true
        if out.size >= Python::MAX_LOOP
          $stderr.puts "[RENPY-PY] iterator #{type_name(it)} stopped after #{Python::MAX_LOOP} items"
          return out
        end
        begin
          out.push(Python.call_value(f, [], [], nil))
        rescue PyException => e
          return out if e.names.include?("StopIteration")
          raise e
        end
      end
    end

    # iter(v): an iterator over v, which an object's __iter__ supplies.
    def self.make_iter(v)
      return v if v.is_a?(PyIter)
      return PyIter.new(v, "iterator") if v.is_a?(Array)
      if v.is_a?(PyInstance)
        found, r = Python.dunder(v, "__iter__", [])
        raise ExprError, "'#{type_name(v)}' object is not iterable" unless found
        return r if r.is_a?(PyIter) || (r.is_a?(PyInstance) && r.cls.find("__next__")[0])
        return make_iter(r)
      end
      PyIter.new(iter_values(v).dup, "iterator")
    end

    # next(it[, default]); StopIteration once it is done and no default.
    def self.next_item(args, store)
      want_args("next", args, 1, 2)
      it = args[0]
      raise ExprError, "'#{type_name(it)}' object is not an iterator" unless iterator?(it)
      ok, v = pull(it)
      return v if ok
      return args[1] if args.size > 1
      raise stop_iteration(it.is_a?(PyGen) ? it.retval : nil)
    end

    # itertools.islice(it, stop) / (it, start, stop[, step]): lazy, so it
    # takes a finite run from an endless iterator.
    def self.islice(args)
      want_args("islice", args, 2, 4)
      it = make_iter(args[0])
      bounds = args[1, args.size - 1].map { |a| a.nil? ? nil : int_arg(a) }
      bounds.unshift(0) if bounds.size == 1
      start, stop, step = bounds
      start = 0 if start.nil?
      step = 1 if step.nil?
      raise ExprError, "ValueError: islice() indices must be None or non-negative" if start < 0 || (!stop.nil? && stop < 0) || step < 1
      pos = 0
      want = start
      src = lambda do
        while stop.nil? || want < stop
          ok, v = pull(it)
          return [false, nil] unless ok
          pos += 1
          next if pos - 1 < want
          want += step
          return [true, v]
        end
        [false, nil]
      end
      PyIter.new(nil, "islice", src, [it])
    end

    # StopIteration(value): a generator's return value rides on it.
    def self.stop_iteration(value)
      args = value.nil? ? [] : [value]
      obj = Python.exc_object("StopIteration", args)
      obj.attrs["value"] = value
      PyException.new(Python.exc_chain("StopIteration"), value.nil? ? "" : to_str(value), obj)
    end

    def self.iterator?(v)
      v.is_a?(PyIter) || (v.is_a?(PyInstance) && v.cls.find("__next__")[0])
    end

    # [true, next value] of an iterator, or [false, nil] once it is done.
    def self.pull(it)
      return it.advance if it.is_a?(PyIter)
      begin
        [true, Python.call_value(Python.getattr(it, "__next__"), [], [], nil)]
      rescue PyException => e
        raise e unless e.names.include?("StopIteration")
        [false, nil]
      end
    end

    # The iterator to pull v's values from one at a time, or nil when v is
    # a list, dict or str, which are walked whole.
    def self.lazy_source(v)
      return v if iterator?(v)
      return nil unless v.is_a?(PyInstance) && v.cls.find("__iter__")[0]
      make_iter(v)
    end

    # Yields v's values; an iterator is pulled one value at a time, so a
    # consumer that stops early (a genexp's next(), break) ends an endless
    # one. Past Python::MAX_LOOP values it stops, logged.
    def self.each_value(v)
      it = lazy_source(v)
      if it.nil?
        iter_values(v).dup.each { |x| yield x }
        return
      end
      n = 0
      while true
        ok, x = pull(it)
        return unless ok
        n += 1
        if n > Python::MAX_LOOP
          $stderr.puts "[RENPY-PY] #{type_name(it)} stopped after #{Python::MAX_LOOP} items"
          return
        end
        yield x
      end
    end

    # A lazy iterator over rows of iterators' values (zip, enumerate, map,
    # filter of an iterator): row is called with the next values and returns
    # [ok, value], or nil to skip (filter); f is the function row calls.
    def self.lazy_rows(kind, srcs, row, f = nil)
      its = srcs.map { |s| make_iter(s) }
      src = lambda do
        while true
          vals = []
          k = 0
          while k < its.size
            ok, x = pull(its[k])
            return [false, nil] unless ok
            vals.push(x)
            k += 1
          end
          r = row.call(vals)
          return r unless r.nil?
        end
      end
      PyIter.new(nil, kind, src, f.nil? ? its : its + [f])
    end

    # hash(): equal values hash alike (1, 1.0 and True; equal tuples), and an
    # object by its __hash__ (PyInstance#hash).
    def self.hash_value(v)
      return 0 if v.nil? || v == false
      return 1 if v == true
      return v & HASH_MASK if v.is_a?(Integer)
      return v.to_i & HASH_MASK if v.is_a?(Float) && v.finite? && v == v.floor
      return v.hash & HASH_MASK if v.is_a?(Float) || v.is_a?(String) || v.is_a?(PyInstance)
      if v.is_a?(Array)
        h = 0x345678
        # Masked before multiplying so no step leaves the 32-bit fixnums.
        v.each { |e| h = (((h & 0xfffff) * 31) + (hash_value(e) & 0xfffff)) & HASH_MASK }
        return h
      end
      raise ExprError, "TypeError: unhashable type: '#{type_name(v)}'" if v.is_a?(Hash)
      v.object_id & HASH_MASK
    end

    def self.range(args)
      want_args("range", args, 1, 3)
      lo = args.size == 1 ? 0 : int_arg(args[0])
      hi = int_arg(args.size == 1 ? args[0] : args[1])
      step = args.size == 3 ? int_arg(args[2]) : 1
      raise ExprError, "range() arg 3 must not be zero" if step == 0
      n = step > 0 ? (hi - lo + step - 1) / step : (lo - hi - step - 1) / -step
      raise ExprError, "range() of #{n} items is too large" if n > MAX_RANGE
      out = []
      while out.size < n
        out.push(lo)
        lo += step
      end
      out
    end

    # A callable store value (a `def`, a lambda, a class, a bound method),
    # then the safe builtins; a dotted name not listed there is a method on
    # the value its prefix names.
    def self.call(name, args, store, kwargs = [])
      found, f = resolve(name, store)
      return Python.call_value(f, args, kwargs, store) if found && Python.callable?(f)
      own = in_store(name)
      return call(own, args, store_root(store), kwargs) unless own.nil?
      return builtin(name, args, store, kwargs) if CALL_BUILTINS.include?(name)
      return Renpy.gui_call(name, args, store) if GUI_CALLS.include?(name)
      return Python.instantiate(Python.exc_class(name), args, kwargs, store) if Python::EXC_PARENT.key?(name)
      return PyLib.call(name, args, kwargs, store) if PyLib.call?(name)
      dot = name.rindex(".")
      unless dot.nil?
        rfound, recv = resolve(name[0...dot], store)
        return call_method(recv, name[(dot + 1)..], args, kwargs, store, name) if rfound
      end
      return PyRef.transition_call(name, args, kwargs) if PyRef::TRANSITION_CALLS.include?(name)
      return PyRef.character_call(name, args, kwargs) if PyRef::CHARACTER_CALLS.include?(name)
      # build.* configures distribution packaging.
      return nil if name.start_with?("build.")
      return StdLib.open_builtin(args, kwargs.to_h, store) if name == "open"
      lib, f = PyLib.lookup(name, store)
      return Python.call_value(f, args, kwargs, store) if lib && Python.callable?(f)
      raise UnsupportedCall, "call to #{name}() not supported"
    end

    def self.builtin(name, args, store, kwargs)
      return PyLib.call(name, args, kwargs, store) if PyLib.call?(name)
      kw = {}
      kwargs.each do |k, v|
        allowed = BUILTIN_KW[name]
        raise ExprError, "#{name}() takes no keyword arguments" unless BUILTIN_KW.key?(name)
        raise ExprError, "#{name}() got an unexpected keyword argument '#{k}'" unless allowed.nil? || allowed.include?(k)
        kw[k] = v
      end
      case name
      when "len"
        want_args(name, args, 1, 1)
        v = args[0]
        return Python.call_value(Python.getattr(v, "__len__"), [], [], store) if v.is_a?(PyInstance)
        raise ExprError, "object of type #{type_name(v)} has no len()" unless v.is_a?(String) || v.is_a?(Array) || v.is_a?(Hash)
        v.size
      when "str"
        want_args(name, args, 0, 1)
        args.empty? ? "" : to_str(args[0])
      when "repr"
        want_args(name, args, 1, 1)
        repr(args[0])
      when "bool"
        want_args(name, args, 0, 1)
        !args.empty? && truthy?(args[0])
      when "int"
        want_args(name, args, 0, 1)
        args.empty? ? 0 : to_int(args[0])
      when "float"
        want_args(name, args, 0, 1)
        args.empty? ? 0.0 : to_float(args[0])
      when "abs"
        want_args(name, args, 1, 1)
        num(args[0]).abs
      when "min", "max"
        extreme(name, args, kw, store)
      when "round"
        args += [kw["ndigits"]] if kw.key?("ndigits")
        want_args(name, args, 1, 2)
        py_round(num(args[0]), args.size > 1 ? int_arg(args[1]) : nil)
      when "range"
        range(args)
      when "list", "tuple"
        want_args(name, args, 0, 1)
        args.empty? ? [] : iter_values(args[0]).to_a.dup
      when "_"
        # Gettext identity in the default language: no translation runs.
        return args[0]
      when "set", "frozenset"
        want_args(name, args, 0, 1)
        args.empty? ? PySet.new : uniq(iter_values(args[0]))
      when "dict"
        want_args(name, args, 0, 1)
        h = {}
        if args[0].is_a?(Hash)
          h = args[0].dup
        elsif !args.empty?
          iter_values(args[0]).each do |pair|
            kv = iter_values(pair)
            raise ExprError, "dict() needs pairs" unless kv.size == 2
            h[kv[0]] = kv[1]
          end
        end
        kw.each { |k, v| h[k] = v }
        h
      when "sum"
        want_args(name, args, 1, 2)
        total = args.size > 1 ? args[1] : (kw.key?("start") ? kw["start"] : 0)
        iter_values(args[0]).each { |v| total = binop("+", total, v) }
        total
      when "any", "all"
        want_args(name, args, 1, 1)
        want = name == "all"
        seq = iter_values(args[0])
        i = 0
        while i < seq.size
          return !want if truthy?(seq[i]) != want
          i += 1
        end
        want
      when "sorted"
        want_args(name, args, 1, 1)
        sort_values(iter_values(args[0]), kw["key"], truthy?(kw["reverse"]), store)
      when "reversed"
        want_args(name, args, 1, 1)
        iter_values(args[0]).reverse
      when "zip"
        # Over an iterator, lazily: zip(endless(), xs) stops with xs.
        return lazy_rows("zip", args, lambda { |vals| [true, vals] }) if args.any? { |a| !lazy_source(a).nil? }
        lists = args.map { |a| iter_values(a) }
        n = lists.empty? ? 0 : lists.map { |l| l.size }.min
        out = []
        out.push(lists.map { |l| l[out.size] }) while out.size < n
        out
      when "partial"
        # functools.partial binds lazily: the callable is checked on invoke.
        PyPartial.new(args[0], args[1..], kw)
      when "map", "filter"
        want_args(name, args, 2, 2)
        f = args[0]
        unless lazy_source(args[1]).nil?
          return lazy_rows(name, [args[1]], lambda { |vals| [true, Python.call_value(f, vals, [], store)] }, f) if name == "map"
          return lazy_rows(name, [args[1]], lambda { |vals| truthy?(f.nil? ? vals[0] : Python.call_value(f, vals, [], store)) ? [true, vals[0]] : nil }, f)
        end
        # While loops, not blocks: a wait in f pauses the PyTask's Fiber,
        # which cannot cross a C-implemented iterator on mruby.
        seq = iter_values(args[1])
        out = []
        i = 0
        while i < seq.size
          v = seq[i]
          r = f.nil? ? v : Python.call_value(f, [v], [], store)
          out.push(name == "map" ? r : v) if name == "map" || truthy?(r)
          i += 1
        end
        out
      when "isinstance"
        want_args(name, args, 2, 2)
        instance?(args[0], args[1])
      when "issubclass"
        want_args(name, args, 2, 2)
        subclass?(args[0], args[1])
      when "type"
        want_args(name, args, 1, 1)
        args[0].is_a?(PyInstance) ? args[0].cls : builtin_value(type_name(args[0]))
      when "iter"
        want_args(name, args, 1, 1)
        make_iter(args[0])
      when "next"
        next_item(args, store)
      when "hash"
        want_args(name, args, 1, 1)
        hash_value(args[0])
      when "hasattr", "getattr"
        want_args(name, args, 2, name == "getattr" ? 3 : 2)
        raise ExprError, "attribute name must be string" unless args[1].is_a?(String)
        begin
          v = Python.getattr(args[0], args[1])
          return name == "hasattr" ? true : v
        rescue ExprError => e
          raise e unless e.message.start_with?("AttributeError") && (name == "hasattr" || args.size == 3)
          return name == "hasattr" ? false : args[2]
        end
      when "setattr"
        want_args(name, args, 3, 3)
        raise ExprError, "attribute name must be string" unless args[1].is_a?(String)
        if args[0].is_a?(PyModule) && args[0].name == "store"
          store_root(store)[args[1]] = args[2]
        else
          Python.setattr(args[0], args[1], args[2])
        end
        nil
      when "super"
        # super(Class, obj), the Python 2 spelling, as well as super().
        want_args(name, args, 0, 2)
        return Python.super_of(store) if args.empty?
        raise ExprError, "TypeError: super() needs a class and an object" unless args.size == 2 && args[0].is_a?(PyClass)
        PySuper.new(args[0], args[1])
      when "object.__init__"
        # super().__init__(...) past the user classes: an exception class
        # keeps its arguments, as BaseException does.
        obj = args[0]
        obj.attrs["args"] = args[1, args.size - 1] if obj.is_a?(PyInstance) && !obj.cls.exc_names.nil?
        nil
      when "enumerate"
        want_args(name, args, 1, 1)
        unless lazy_source(args[0]).nil?
          n = -1
          return lazy_rows(name, args, lambda { |vals| [true, [n += 1, vals[0]]] })
        end
        out = []
        iter_values(args[0]).each_with_index { |v, i| out.push([i, v]) }
        out
      # `import random` makes the stdlib names the same builtins.
      when "renpy.random.randint", "random.randint"
        want_args(name, args, 2, 2)
        a = int_arg(args[0])
        b = int_arg(args[1])
        raise ExprError, "empty range for randint(#{a}, #{b})" if b < a
        a + rand(b - a + 1)
      when "renpy.random.choice", "random.choice"
        want_args(name, args, 1, 1)
        seq = args[0]
        raise ExprError, "choice() needs a list or str" unless seq.is_a?(Array) || seq.is_a?(String)
        raise ExprError, "cannot choose from an empty sequence" if seq.empty?
        seq[rand(seq.size)]
      when "renpy.random.random", "random.random"
        want_args(name, args, 0, 0)
        rand
      when "renpy.random.shuffle", "random.shuffle", "renpy.random.sample", "random.sample",
           "renpy.random.uniform", "random.uniform", "renpy.random.randrange", "random.randrange"
        random_call(name[(name.rindex(".") + 1)..], args)
      when "math.floor", "math.ceil", "math.sqrt", "math.cos"
        want_args(name, args, 1, 1)
        x = num(args[0])
        return x.floor if name == "math.floor"
        return x.ceil if name == "math.ceil"
        return Math.cos(x) if name == "math.cos"
        raise ExprError, "ValueError: math domain error" if x < 0
        Math.sqrt(x)
      when "pow"
        want_args(name, args, 2, 3)
        r = binop("**", args[0], args[1])
        args.size == 3 ? binop("%", r, args[2]) : r
      when "eval"
        # Against the calling function's names; the globals and locals
        # arguments are not modelled.
        want_args(name, args, 1, 1)
        raise ExprError, "TypeError: eval() arg 1 must be a string" unless args[0].is_a?(String)
        evaluate(new(args[0].strip).parse, store)
      when "callable"
        want_args(name, args, 1, 1)
        Python.callable?(args[0])
      when "print"
        # Ren'Py sends print to its log; so does this.
        sep = kw.key?("sep") && !kw["sep"].nil? ? to_str(kw["sep"]) : " "
        $stderr.puts "[RENPY-PY] print: #{args.map { |a| to_str(a) }.join(sep)}"
        nil
      when "dict.fromkeys"
        want_args(name, args, 1, 2)
        out = {}
        iter_values(args[0]).each { |k| out[key(k)] = args[1] }
        out
      when "renpy.input"
        renpy_input(args, kw, store)
      when "itertools.islice"
        islice(args)
      when "itertools.count"
        want_args("count", args, 0, 2)
        n = args.empty? ? 0 : num(args[0])
        step = args.size > 1 ? num(args[1]) : 1
        src = lambda do
          v = n
          n += step
          [true, v]
        end
        PyIter.new(nil, "count", src)
      when "divmod"
        want_args(name, args, 2, 2)
        [binop("//", args[0], args[1]), binop("%", args[0], args[1])]
      when "chr"
        want_args(name, args, 1, 1)
        c = int_arg(args[0])
        raise ExprError, "ValueError: chr() arg not in range(0x110000)" if c < 0 || c > 0x10ffff
        # String#<< with an Integer appends the UTF-8 encoded code point.
        "".dup << c
      when "ord"
        want_args(name, args, 1, 1)
        raise ExprError, "ord() expected a character, but got #{repr(args[0])}" unless args[0].is_a?(String) && args[0].size == 1
        args[0].ord
      when "hex", "oct", "bin"
        want_args(name, args, 1, 1)
        n = int_arg(args[0])
        base = { "hex" => 16, "oct" => 8, "bin" => 2 }[name]
        (n < 0 ? "-0" : "0") + "xob"[[16, 8, 2].index(base)] + n.abs.to_s(base)
      else
        raise UnsupportedCall, "call to #{name}() not supported"
      end
    end

    # random.shuffle (in place), sample, uniform and randrange.
    def self.random_call(meth, args)
      case meth
      when "shuffle"
        want_args(meth, args, 1, 1)
        seq = args[0]
        raise ExprError, "shuffle() needs a list" unless seq.is_a?(Array)
        i = seq.size - 1
        while i > 0
          j = rand(i + 1)
          seq[i], seq[j] = seq[j], seq[i]
          i -= 1
        end
        nil
      when "sample"
        want_args(meth, args, 2, 2)
        pool = iter_values(args[0]).dup
        k = int_arg(args[1])
        raise ExprError, "ValueError: Sample larger than population or is negative" if k < 0 || k > pool.size
        out = []
        out.push(pool.delete_at(rand(pool.size))) while out.size < k
        out
      when "uniform"
        want_args(meth, args, 2, 2)
        a = num(args[0])
        a + (num(args[1]) - a) * rand
      else
        want_args(meth, args, 1, 3)
        start, stop = args.size == 1 ? [0, int_arg(args[0])] : [int_arg(args[0]), int_arg(args[1])]
        step = args.size == 3 ? int_arg(args[2]) : 1
        raise ExprError, "ValueError: zero step for randrange()" if step == 0
        n = step > 0 ? (stop - start + step - 1) / step : (start - stop - step - 1) / -step
        raise ExprError, "ValueError: empty range for randrange()" if n <= 0
        start + step * rand(n)
      end
    end

    # renpy.input(prompt, default=""): inside a python block the interpreter
    # opens a text entry (PyTask#input) and the block waits for Enter;
    # anywhere else, or when it declines, the default comes back, cut to
    # length and allow / exclude, and logged.
    # with_none (else config.implicit_with_none, True by default) is handed
    # to the opener, which runs the `with None` after the input.
    def self.renpy_input(args, kw, store = {})
      want_args("renpy.input", args, 0, 2)
      prompt = args.empty? ? kw["prompt"] : args[0]
      text = to_str(args.size > 1 ? args[1] : (kw["default"] || ""))
      exclude = kw.key?("exclude") ? kw["exclude"].to_s : "{}"
      entry = TextEntry.new(text, kw["allow"], exclude, kw["length"], kw["mask"], truthy?(kw["multiline"]))
      $stderr.puts "[RENPY-INPUT] renpy.input copypaste: no clipboard; ignored" if truthy?(kw["copypaste"])
      pw = kw["pixel_width"]
      scr = kw["screen"]
      entry.screen = scr.nil? ? nil : to_str(scr)
      wn = kw["with_none"]
      wn = store.key?("config.implicit_with_none") ? store["config.implicit_with_none"] : true if wn.nil?
      task = Python.state[4]
      opener = task.nil? ? nil : task.input
      if !opener.nil? && opener.call(prompt.nil? ? "" : to_str(prompt), entry, pw.is_a?(Integer) && pw > 0 ? pw : nil, truthy?(wn))
        return entry.text if Python.wait_task("renpy.input")
      end
      $stderr.puts "[RENPY-INPUT] renpy.input(#{repr(prompt)}): no text entry; returns #{repr(entry.text)}"
      entry.text
    end

    # A method call on a value: attributes of objects, classes and modules
    # are called; anything else is Expr.method_call's builtin methods.
    def self.call_method(recv, meth, args, kwargs, store, name)
      return Python.call_value(Python.getattr(recv, meth), args, kwargs, store) if Python.object?(recv)
      return iter_method(recv, meth, args, name) if recv.is_a?(PyIter)
      if recv.is_a?(Array) && meth == "sort"
        want_args(name, args, 0, 0)
        kw = {}
        kwargs.each do |k, v|
          raise ExprError, "sort() got an unexpected keyword argument '#{k}'" unless k == "key" || k == "reverse"
          kw[k] = v
        end
        recv.replace(sort_values(recv, kw["key"], truthy?(kw["reverse"]), store))
        return nil
      end
      kw = {}
      kwargs.each { |k, v| kw[k] = v }
      return format_str(recv, args, kw) if recv.is_a?(String) && meth == "format"
      if recv.is_a?(Hash) && meth == "update"
        want_args(name, args, 0, 1)
        args.each { |a| method_call(recv, "update", [a], name) }
        kw.each { |k, v| recv[k] = v }
        return nil
      end
      if recv.is_a?(String) && args.empty? && kwargs.size == 1 &&
         [%w[splitlines keepends], %w[expandtabs tabsize]].include?([meth, kwargs[0][0]])
        return method_call(recv, meth, [kwargs[0][1]], name)
      end
      raise ExprError, "#{name}() takes no keyword arguments" unless kwargs.empty?
      method_call(recv, meth, args, name)
    end

    # it.__next__(), and a generator's send(v) (what its paused `yield`
    # returns) and close(). close() drops the paused body without running
    # its `finally`.
    def self.iter_method(it, meth, args, name)
      if meth == "__next__"
        want_args(name, args, 0, 0)
        return next_item([it], nil)
      end
      raise UnsupportedCall, "call to #{name}() not supported on #{type_name(it)}" unless it.is_a?(PyGen)
      case meth
      when "send"
        want_args(name, args, 1, 1)
        ok, v = it.advance(args[0])
        return v if ok
        raise stop_iteration(it.retval)
      when "close"
        want_args(name, args, 0, 0)
        return Python.close_gen(it)
      when "throw"
        # throw(type[, value]): the old two-argument form makes value its args.
        want_args(name, args, 1, 2)
        return Python.throw_gen(it, Python.exception_from(args[0], args.size > 1 && !args[1].nil? ? [args[1]] : [], nil))
      end
      raise UnsupportedCall, "call to #{name}() not supported on generator"
    end

    # Python's sort is stable, reverse included. A merge sort in while
    # loops rather than Array#sort: a key or __lt__ that waits pauses the
    # PyTask's Fiber, which cannot cross mruby's C sort!.
    def self.sort_values(seq, key, reverse, store)
      n = seq.size
      keys = []
      keys.push(key.nil? ? seq[keys.size] : Python.call_value(key, [seq[keys.size]], [], store)) while keys.size < n
      idx = []
      idx.push(idx.size) while idx.size < n
      width = 1
      while width < n
        merged = []
        lo = 0
        while lo < n
          mid = lo + width < n ? lo + width : n
          hi = mid + width < n ? mid + width : n
          a = lo
          b = mid
          while a < mid || b < hi
            take_b = false
            if a >= mid
              take_b = true
            elsif b < hi
              # Equal keys keep the left run first, so the sort is stable.
              ka = keys[idx[a]]
              kb = keys[idx[b]]
              take_b = (reverse ? order("<", ka, kb) : order("<", kb, ka)) < 0
            end
            if take_b
              merged.push(idx[b])
              b += 1
            else
              merged.push(idx[a])
              a += 1
            end
          end
          lo = hi
        end
        idx = merged
        width *= 2
      end
      out = []
      out.push(seq[idx[out.size]]) while out.size < n
      out
    end

    # isinstance(): builtin types are the builtin function values (int is
    # also true for bool, as in Python), classes by inheritance.
    def self.instance?(v, t)
      if t.is_a?(Array)
        t.each { |x| return true if instance?(v, x) }
        return false
      end
      return v.is_a?(PyInstance) && v.cls.subclass_of?(t) if t.is_a?(PyClass)
      raise ExprError, "isinstance() arg 2 must be a type" unless t.is_a?(PyFunc) && TYPE_NAMES.include?(t.builtin)
      case t.builtin
      when "int" then v.is_a?(Integer) || v == true || v == false
      when "set" then v.is_a?(PySet)
      when "list", "tuple" then v.is_a?(Array) && !v.is_a?(PySet)
      else type_name(v) == t.builtin
      end
    end

    # issubclass(): user and exception classes by inheritance, builtin
    # types by name (bool is an int).
    def self.subclass?(c, t)
      if t.is_a?(Array)
        t.each { |x| return true if subclass?(c, x) }
        return false
      end
      raise ExprError, "TypeError: issubclass() arg 1 must be a class" unless c.is_a?(PyClass) || type_value?(c)
      raise ExprError, "TypeError: issubclass() arg 2 must be a class" unless t.is_a?(PyClass) || type_value?(t)
      return c.subclass_of?(t) if c.is_a?(PyClass) && t.is_a?(PyClass)
      return false if c.is_a?(PyClass) || t.is_a?(PyClass)
      c.equal?(t) || (c.builtin == "bool" && t.builtin == "int")
    end

    def self.type_value?(v)
      v.is_a?(PyFunc) && TYPE_NAMES.include?(v.builtin)
    end

    # Methods on a store value. List methods mutate it in place, as Python's
    # do, so the store (and a save) holds the change.
    def self.method_call(recv, meth, args, name)
      r = if recv.is_a?(PySet)
            set_method(recv, meth, args, name)
          elsif recv.is_a?(Array)
            list_method(recv, meth, args, name)
          elsif recv.is_a?(String)
            str_method(recv, meth, args, name)
          elsif recv.is_a?(Hash)
            dict_method(recv, meth, args, name)
          else
            [false]
          end
      raise UnsupportedCall, "call to #{name}() not supported on #{type_name(recv)}" unless r[0]
      r[1]
    end

    def self.set_method(recv, meth, args, name)
      case meth
      when "add", "discard", "remove"
        want_args(name, args, 1, 1)
        x = args[0]
        if meth == "add"
          recv.push(x) unless contains?(recv, x)
        else
          i = recv.index { |v| eq?(v, x) }
          raise ExprError, "KeyError: #{repr(x)}" if i.nil? && meth == "remove"
          recv.delete_at(i) unless i.nil?
        end
      when "update"
        args.each { |arg| each_value(arg) { |v| recv.push(v) unless contains?(recv, v) } }
      when "clear", "copy", "pop"
        want_args(name, args, 0, 0)
        return [true, recv.dup] if meth == "copy"
        if meth == "pop"
          raise ExprError, "KeyError: pop from an empty set" if recv.empty?
          return [true, recv.pop]
        end
        recv.clear
      when "union", "intersection", "difference", "symmetric_difference"
        op = { "union" => "|", "intersection" => "&", "difference" => "-", "symmetric_difference" => "^" }[meth]
        return [true, args.inject(set_of(recv)) { |s, x| binop(op, s, uniq(iter_values(x))) }]
      when "intersection_update", "difference_update"
        args.each { |x| recv.replace(binop(meth == "difference_update" ? "-" : "&", recv, uniq(iter_values(x)))) }
      when "issubset", "issuperset", "isdisjoint"
        want_args(name, args, 1, 1)
        other = uniq(iter_values(args[0]))
        return [true, recv.none? { |x| contains?(other, x) }] if meth == "isdisjoint"
        small, big = meth == "issubset" ? [recv, other] : [other, recv]
        return [true, small.all? { |x| contains?(big, x) }]
      else
        return [false]
      end
      [true, nil]
    end

    # [handled, result] of a list method.
    def self.list_method(recv, meth, args, name)
      case meth
      when "append"
        want_args(name, args, 1, 1)
        recv.push(args[0])
      when "extend"
        want_args(name, args, 1, 1)
        recv.concat(iter_values(args[0]).dup)
      when "insert"
        want_args(name, args, 2, 2)
        i = int_arg(args[0])
        i += recv.size if i < 0
        i = 0 if i < 0
        i = recv.size if i > recv.size
        recv.insert(i, args[1])
      when "pop"
        want_args(name, args, 0, 1)
        raise ExprError, "pop from empty list" if recv.empty?
        i = args.empty? ? -1 : int_arg(args[0])
        i += recv.size if i < 0
        raise ExprError, "pop index out of range" if i < 0 || i >= recv.size
        return [true, recv.delete_at(i)]
      when "index", "remove", "count"
        want_args(name, args, 1, 1)
        hits = []
        recv.each_with_index { |e, i| hits.push(i) if eq?(e, args[0]) }
        return [true, hits.size] if meth == "count"
        raise ExprError, "#{repr(args[0])} is not in list" if hits.empty?
        return [true, hits[0]] if meth == "index"
        recv.delete_at(hits[0])
      when "reverse", "clear"
        want_args(name, args, 0, 0)
        meth == "clear" ? recv.clear : recv.reverse!
      when "copy"
        want_args(name, args, 0, 0)
        return [true, recv.dup]
      else
        return [false]
      end
      [true, nil]
    end

    def self.str_method(recv, meth, args, name)
      case meth
      # A file's bytes are read as text already.
      when "decode", "encode" then return [true, recv]
      when "upper", "lower", "title", "capitalize"
        want_args(name, args, 0, 0)
        return [true, recv.upcase] if meth == "upper"
        return [true, recv.downcase] if meth == "lower"
        return [true, recv.empty? ? "" : recv[0].upcase + recv[1..].downcase] if meth == "capitalize"
        return [true, title(recv)]
      when "strip", "lstrip", "rstrip"
        want_args(name, args, 0, 1)
        return [true, py_strip(recv, meth, args[0])]
      when "startswith", "endswith"
        want_args(name, args, 1, 1)
        subs = args[0].is_a?(Array) ? args[0] : [args[0]]
        subs.each do |x|
          raise ExprError, "#{meth}() needs a str or a tuple of str" unless x.is_a?(String)
          return [true, true] if meth == "startswith" ? recv.start_with?(x) : recv.end_with?(x)
        end
        return [true, false]
      when "find", "rfind", "index", "rindex", "count"
        want_args(name, args, 1, 3)
        raise ExprError, "#{meth}() needs a str" unless args[0].is_a?(String)
        a, b = slice_bounds(recv.size, args[1], args[2])
        hits = find_all(recv[a, b - a], args[0])
        return [true, hits.size] if meth == "count"
        raise ExprError, "ValueError: substring not found" if hits.empty? && meth.end_with?("index")
        return [true, -1] if hits.empty?
        return [true, a + (meth.start_with?("r") ? hits[-1] : hits[0])]
      when "zfill"
        want_args(name, args, 1, 1)
        sign = recv.start_with?("-") || recv.start_with?("+") ? recv[0] : ""
        return [true, sign + "0" * [int_arg(args[0]) - recv.size, 0].max + recv[sign.size..]]
      when "ljust", "rjust", "center"
        want_args(name, args, 1, 2)
        fill = args.size > 1 ? args[1] : " "
        raise ExprError, "#{meth}() fill must be one character" unless fill.is_a?(String) && fill.size == 1
        return [true, pad(recv, int_arg(args[0]), fill, { "ljust" => "<", "rjust" => ">", "center" => "^" }[meth])]
      when "isdigit", "isalpha", "isalnum", "isspace", "isupper", "islower", "isnumeric", "isdecimal"
        want_args(name, args, 0, 0)
        return [true, char_test(recv, meth == "isnumeric" || meth == "isdecimal" ? "isdigit" : meth)]
      when "casefold"
        want_args(name, args, 0, 0)
        return [true, recv.downcase]
      when "removeprefix", "removesuffix"
        want_args(name, args, 1, 1)
        x = args[0]
        raise ExprError, "#{meth}() needs a str" unless x.is_a?(String)
        return [true, recv[x.size..]] if meth == "removeprefix" && !x.empty? && recv.start_with?(x)
        return [true, recv[0, recv.size - x.size]] if meth == "removesuffix" && !x.empty? && recv.end_with?(x)
        return [true, recv]
      when "join"
        want_args(name, args, 1, 1)
        parts = iter_values(args[0])
        parts.each { |x| raise ExprError, "join() needs str items, not #{type_name(x)}" unless x.is_a?(String) }
        return [true, parts.join(recv)]
      when "split", "rsplit"
        want_args(name, args, 0, 2)
        n = args.size > 1 ? int_arg(args[1]) : -1
        sep = args[0]
        raise ExprError, "#{meth}() needs a non-empty str" unless sep.nil? || (sep.is_a?(String) && !sep.empty?)
        return [true, py_split(recv, sep, n, meth == "rsplit")]
      when "replace"
        want_args(name, args, 2, 2)
        raise ExprError, "replace() needs str arguments" unless args[0].is_a?(String) && args[1].is_a?(String)
        return [true, recv.gsub(args[0], args[1])]
      when "partition", "rpartition"
        want_args(name, args, 1, 1)
        sep = args[0]
        raise ExprError, "#{meth}() needs a str" unless sep.is_a?(String)
        raise ExprError, "ValueError: empty separator" if sep.empty?
        i = meth == "partition" ? recv.index(sep) : recv.rindex(sep)
        return [true, meth == "partition" ? [recv, "", ""] : ["", "", recv]] if i.nil?
        return [true, [recv[0, i], sep, recv[(i + sep.size)..]]]
      when "splitlines"
        want_args(name, args, 0, 1)
        return [true, splitlines(recv, truthy?(args[0]))]
      when "expandtabs"
        want_args(name, args, 0, 1)
        return [true, expandtabs(recv, args.empty? ? 8 : int_arg(args[0]))]
      end
      [false]
    end

    # str.split / rsplit: at most n cuts (n < 0: all), counted from the
    # right for rsplit; sep nil splits on whitespace runs and drops the ends.
    def self.py_split(s, sep, n, right)
      if sep.nil?
        s = right ? s.rstrip : s.lstrip
        words = s.split
        return words if n < 0 || words.size <= n + 1
        return words if words.empty?
        out = []
        if right
          while out.size < n
            m = s.match(/\A(.*\S)\s+(\S+)\z/m)
            out.unshift(m[2])
            s = m[1]
          end
          return [s] + out
        end
        while out.size < n
          m = s.match(/\A(\S+)\s+(.*)\z/m)
          out.push(m[1])
          s = m[2]
        end
        return out + [s]
      end
      return s.split(sep, -1) if n < 0
      out = []
      while out.size < n
        i = right ? s.rindex(sep) : s.index(sep)
        break if i.nil?
        if right
          out.unshift(s[(i + sep.size)..])
          s = s[0, i]
        else
          out.push(s[0, i])
          s = s[(i + sep.size)..]
        end
      end
      right ? [s] + out : out + [s]
    end

    # str.splitlines over \n, \r\n and \r; keepends keeps each break. By
    # split, as s[i] is slow in a long text that is not ASCII.
    def self.splitlines(s, keepends)
      out = []
      rows = s.split("\n", -1)
      rows.each_with_index do |row, k|
        ended = k < rows.size - 1
        crlf = ended && row.end_with?("\r")
        cells = (crlf ? row[0, row.size - 1] : row).split("\r", -1)
        cells = [""] if cells.empty?
        cells.each_with_index do |cell, n|
          last = n == cells.size - 1
          break if last && !ended && cell.empty?
          brk = !last ? "\r" : (crlf ? "\r\n" : "\n")
          out.push(keepends && (ended || !last) ? cell + brk : cell)
        end
      end
      out
    end

    # str.expandtabs: each tab pads to the next multiple of size, the
    # column counted from the last line break.
    def self.expandtabs(s, size)
      out = ""
      col = 0
      i = 0
      while i < s.size
        c = s[i]
        if c == "\t"
          n = size > 0 ? size - col % size : 0
          out += " " * n
          col += n
        else
          out += c
          col = c == "\n" || c == "\r" ? 0 : col + 1
        end
        i += 1
      end
      out
    end

    def self.dict_method(recv, meth, args, name)
      case meth
      when "get"
        want_args(name, args, 1, 2)
        return [true, recv.key?(args[0]) ? recv[args[0]] : args[1]]
      when "keys", "values", "items", "copy"
        want_args(name, args, 0, 0)
        return [true, recv.keys] if meth == "keys"
        return [true, recv.values] if meth == "values"
        return [true, recv.dup] if meth == "copy"
        return [true, recv.keys.map { |k| [k, recv[k]] }]
      when "setdefault"
        want_args(name, args, 1, 2)
        recv[args[0]] = args[1] unless recv.key?(args[0])
        return [true, recv[args[0]]]
      when "pop"
        want_args(name, args, 1, 2)
        return [true, recv.delete(args[0])] if recv.key?(args[0])
        raise ExprError, "KeyError: #{repr(args[0])}" if args.size < 2
        return [true, args[1]]
      when "update"
        want_args(name, args, 1, 1)
        if args[0].is_a?(Hash)
          args[0].each { |k, v| recv[k] = v }
        else
          iter_values(args[0]).each do |pair|
            kv = iter_values(pair)
            raise ExprError, "dictionary update sequence element has length #{kv.size}; 2 is required" unless kv.size == 2
            recv[kv[0]] = kv[1]
          end
        end
        return [true, nil]
      when "clear"
        want_args(name, args, 0, 0)
        recv.clear
        return [true, nil]
      when "popitem"
        want_args(name, args, 0, 0)
        raise ExprError, "KeyError: 'popitem(): dictionary is empty'" if recv.empty?
        k = recv.keys[-1]
        return [true, [k, recv.delete(k)]]
      end
      [false]
    end

    # Start offsets of the non-overlapping occurrences of sub in s; an empty
    # sub matches between every character, as Python's count/find do.
    def self.find_all(s, sub)
      out = []
      i = 0
      while i <= s.size
        k = s.index(sub, i)
        break if k.nil?
        out.push(k)
        i = sub.empty? ? k + 1 : k + sub.size
      end
      out
    end

    def self.py_strip(s, meth, chars)
      if chars.nil?
        return s.strip if meth == "strip"
        return meth == "lstrip" ? s.lstrip : s.rstrip
      end
      raise ExprError, "#{meth}() arg must be str or None" unless chars.is_a?(String)
      a = 0
      b = s.size
      a += 1 while meth != "rstrip" && a < b && chars.include?(s[a])
      b -= 1 while meth != "lstrip" && b > a && chars.include?(s[b - 1])
      s[a, b - a]
    end

    def self.letter?(c)
      (c >= "a" && c <= "z") || (c >= "A" && c <= "Z")
    end

    # str.title: a letter after a non-letter is upper-cased, the rest
    # lower-cased (ASCII letters only).
    def self.title(s)
      out = ""
      prev = false
      i = 0
      while i < s.size
        c = s[i]
        cur = letter?(c)
        out += if cur
                 prev ? c.downcase : c.upcase
               else
                 c
               end
        prev = cur
        i += 1
      end
      out
    end

    def self.char_test(s, meth)
      return false if s.empty?
      cased = false
      i = 0
      while i < s.size
        c = s[i]
        digit = c >= "0" && c <= "9"
        ok = case meth
             when "isdigit" then digit
             when "isalpha" then letter?(c)
             when "isalnum" then digit || letter?(c)
             when "isspace" then c == " " || c == "\t" || c == "\n" || c == "\r"
             when "isupper" then !(c >= "a" && c <= "z")
             else !(c >= "A" && c <= "Z")
             end
        return false unless ok
        cased = true if letter?(c)
        i += 1
      end
      meth == "isupper" || meth == "islower" ? cased : true
    end

    # s padded to width with fill: align < > ^ (and = treated as >).
    def self.pad(s, width, fill, align)
      n = width - s.size
      return s if n <= 0
      return s + fill * n if align == "<"
      return fill * (n / 2) + s + fill * (n - n / 2) if align == "^"
      fill * n + s
    end

    # str.format: {} / {0} / {name}, then .attr / [key] accessors, !r / !s
    # and a :spec (which may itself hold {} fields).
    def self.format_str(fmt, args, kw, auto = [0])
      out = ""
      i = 0
      while i < fmt.size
        c = fmt[i]
        if (c == "{" || c == "}") && fmt[i + 1] == c
          out += c
          i += 2
          next
        end
        raise ExprError, "ValueError: Single '}' encountered in format string" if c == "}"
        if c != "{"
          out += c
          i += 1
          next
        end
        close = brace_end(fmt, i)
        field = fmt[(i + 1)...close]
        i = close + 1
        spec = ""
        cut = field.index(":")
        unless cut.nil?
          spec = format_str(field[(cut + 1)..], args, kw, auto)
          field = field[0...cut]
        end
        conv = nil
        bang = field.index("!")
        unless bang.nil?
          conv = field[(bang + 1)..]
          field = field[0...bang]
        end
        out += format_value(format_field(field, args, kw, auto), conv, spec)
      end
      out
    end

    # Index of the } closing the { at i, nested fields counted.
    def self.brace_end(s, i)
      depth = 0
      j = i
      while j < s.size
        depth += 1 if s[j] == "{"
        depth -= 1 if s[j] == "}"
        return j if depth.zero?
        j += 1
      end
      raise ExprError, "ValueError: expected '}' before end of string"
    end

    def self.format_field(field, args, kw, auto)
      m = field.match(/\A([^.\[]*)(.*)\z/m)
      head = m[1]
      v = nil
      if head.empty?
        raise ExprError, "IndexError: Replacement index #{auto[0]} out of range" if auto[0] >= args.size
        v = args[auto[0]]
        auto[0] += 1
      elsif head.match?(/\A\d+\z/)
        raise ExprError, "IndexError: Replacement index #{head} out of range" if head.to_i >= args.size
        v = args[head.to_i]
      else
        raise ExprError, "KeyError: #{repr(head)}" unless kw.key?(head)
        v = kw[head]
      end
      rest = m[2]
      until rest.empty?
        if (a = rest.match(/\A\.(\w+)(.*)\z/m))
          v = Python.getattr(v, a[1])
        elsif (a = rest.match(/\A\[([^\]]*)\](.*)\z/m))
          v = index(v, a[1].match?(/\A\d+\z/) ? a[1].to_i : a[1])
        else
          raise ExprError, "ValueError: bad format field #{field}"
        end
        rest = a[2]
      end
      v
    end

    # One replacement field's text: the !conversion, then the spec.
    def self.format_value(v, conv, spec)
      if conv == "r"
        v = repr(v)
      elsif conv == "s"
        v = to_str(v)
      elsif !conv.nil?
        raise ExprError, "ValueError: Unknown conversion specifier #{conv}"
      end
      spec.empty? ? to_str(v) : format_spec(v, spec)
    end

    # format(v, spec) for the builtin types.
    def self.format_spec(v, spec)
      m = spec.match(FORMAT_SPEC)
      raise ExprError, "ValueError: Invalid format specifier '#{spec}'" if m.nil?
      fill = m[1] || " "
      align = m[2]
      sign = m[3] || "-"
      width = m[6].nil? ? 0 : m[6].to_i
      prec = m[8].nil? ? nil : m[8].to_i
      type = m[9]
      unless m[5].nil? || !align.nil?
        fill = "0"
        align = "="
      end
      unless numeric?(v)
        raise ExprError, "ValueError: Unknown format code '#{type}' for object of type '#{type_name(v)}'" unless type.nil? || type == "s"
        s = to_str(v)
        s = s[0, prec] unless prec.nil?
        return pad(s, width, fill, align || "<")
      end
      x = num(v)
      body = nil
      case type
      when "d", "n", "x", "X", "o", "b", "c"
        raise ExprError, "ValueError: Unknown format code '#{type}' for object of type 'float'" unless x.is_a?(Integer)
        if type == "c"
          body = "".dup << x
        else
          base = { "x" => 16, "X" => 16, "o" => 8, "b" => 2 }[type] || 10
          body = x.abs.to_s(base)
          body = body.upcase if type == "X"
          body = "0" + type + body if !m[4].nil? && base != 10
        end
      when "f", "F", "e", "E", "g", "G", "%"
        f = type == "%" ? x.to_f * 100 : x.to_f
        # Ruby's format has no %F.
        body = format("%.#{prec || 6}#{type == '%' || type == 'F' ? 'f' : type}", f.abs)
        body = body.upcase if type == "F"
        body += "%" if type == "%"
      else
        if x.is_a?(Float) && !prec.nil?
          body = format("%.#{prec}g", x.abs)
        else
          body = x.is_a?(Float) ? repr(x.abs) : x.abs.to_s
        end
      end
      body = group(body, m[7]) unless m[7].nil?
      neg = x < 0 || (x.is_a?(Float) && x.zero? && 1.0 / x < 0)
      sg = if neg then "-"
           elsif sign == "+" then "+"
           elsif sign == " " then " "
           else ""
           end
      return sg + pad(body, width - sg.size, fill, ">") if align == "="
      pad(sg + body, width, fill, align || ">")
    end

    # Thousands separators in the integer part of digits.
    def self.group(digits, sep)
      int = digits
      frac = ""
      dot = digits.index(".")
      unless dot.nil?
        int = digits[0...dot]
        frac = digits[dot..]
      end
      out = ""
      k = 0
      while k < int.size
        out = sep + out if k > 0 && (k % 3).zero?
        out = int[int.size - 1 - k] + out
        k += 1
      end
      out + frac
    end

    # printf-style `fmt % args`, a dict on the right the mapping. Lists and
    # tuples are one type here: a list is the argument tuple unless fmt has
    # one conversion and the list is not one item long.
    def self.percent_format(fmt, arg)
      args = arg.is_a?(Array) ? arg : [arg]
      args = [arg] if arg.is_a?(Array) && arg.size != 1 && fmt.split("%%").join.count("%") == 1
      out = ""
      used = 0
      i = 0
      while i < fmt.size
        c = fmt[i]
        if c != "%"
          out += c
          i += 1
          next
        end
        m = fmt[(i + 1)..].match(/\A(\(([^)]*)\))?([-+ 0#]*)(\d+)?(?:\.(\d+))?([diouxXeEfFgGcrsa%])/)
        raise ExprError, "ValueError: unsupported format character at index #{i}" if m.nil?
        i += 1 + m[0].size
        if m[6] == "%"
          out += "%"
          next
        end
        v = nil
        if m[1].nil?
          raise ExprError, "not enough arguments for format string" if used >= args.size
          v = args[used]
          used += 1
        else
          raise ExprError, "format requires a mapping" unless arg.is_a?(Hash)
          raise ExprError, "KeyError: #{repr(m[2])}" unless arg.key?(m[2])
          v = arg[m[2]]
        end
        flags = m[3]
        type = m[6]
        type = "d" if type == "i" || type == "u"
        if type == "s" || type == "r" || type == "a"
          v = type == "s" ? to_str(v) : repr(v)
          type = "s"
        elsif type == "d" && v.is_a?(Float)
          v = v.to_i
        end
        spec = flags.include?("-") ? "<" : (type == "s" ? ">" : "")
        spec += "+" if flags.include?("+")
        spec += " " if flags.include?(" ") && !flags.include?("+")
        spec += "#" if flags.include?("#")
        spec += "0" if flags.include?("0") && !flags.include?("-") && type != "s"
        spec += m[4].to_s
        spec += ".#{m[5]}" unless m[5].nil?
        spec += type
        out += format_spec(v, spec)
      end
      raise ExprError, "not all arguments converted during string formatting" if used < args.size && !arg.is_a?(Hash)
      out
    end

    # An f-string's parts: literal text, or [node, conversion, spec node].
    def self.fstring(parts, store)
      out = ""
      parts.each do |p|
        if p.is_a?(String)
          out += p
        else
          spec = p[2].nil? ? "" : evaluate(p[2], store)
          out += format_value(evaluate(p[0], store), p[1], spec)
        end
      end
      out
    end

    def self.to_int(v)
      return v if v.is_a?(Integer)
      return v ? 1 : 0 if v == true || v == false
      if v.is_a?(Float)
        raise ExprError, "cannot convert #{v} to int" if v.nan? || v.infinite?
        return v.to_i
      end
      return v.strip.to_i if v.is_a?(String) && v.strip.match?(/\A[-+]?\d+\z/)
      raise ExprError, "invalid literal for int(): #{repr(v)}"
    end

    def self.to_float(v)
      return num(v).to_f if numeric?(v)
      return v.strip.to_f if v.is_a?(String) && v.strip.match?(/\A[-+]?(\d+\.?\d*|\.\d+)([eE][-+]?\d+)?\z/)
      raise ExprError, "could not convert #{repr(v)} to float"
    end

    def self.extreme(name, args, kw, store)
      raise ExprError, "#{name}() expected at least 1 argument" if args.empty?
      seq = args
      if args.size == 1
        seq = iter_values(args[0])
        if seq.empty?
          return kw["default"] if kw.key?("default")
          raise ExprError, "#{name}() arg is an empty sequence"
        end
      end
      key = kw["key"]
      best = seq[0]
      best_k = key.nil? ? best : Python.call_value(key, [best], [], store)
      # A while loop so a waiting key can pause the PyTask (sort_values).
      i = 1
      while i < seq.size
        v = seq[i]
        i += 1
        k = key.nil? ? v : Python.call_value(key, [v], [], store)
        c = order(name == "min" ? "<" : ">", k, best_k)
        next unless name == "min" ? c < 0 : c > 0
        best = v
        best_k = k
      end
      best
    end

    # Python 3's round (Ren'Py 8; Ren'Py 7's Python 2 rounds halves away
    # from zero): halves to even, judged on the float's exact binary value,
    # so round(2.675, 2) is 2.67. With ndigits a float stays a float.
    def self.py_round(x, digits)
      if digits.nil?
        return x if x.is_a?(Integer)
        raise ExprError, "ValueError: cannot convert float #{repr(x)} to integer" unless x.finite?
        return half_even(x)
      end
      if x.is_a?(Integer)
        return x if digits >= 0
        m = 10**-digits
        q = x / m
        r = x % m
        q += 1 if r * 2 > m || (r * 2 == m && q % 2 != 0)
        return q * m
      end
      return x if !x.finite? || digits > 22
      if digits < 0
        m = 10.0**-digits
        return (half_even(x / m) * m).to_f
      end
      m = 10.0**digits
      y = x * m
      # Past 2**52 every float is whole: nothing to round.
      return x if y.abs >= 4503599627370496.0
      # Float arithmetic only (no Integer past 32 bits; see AGENTS.md).
      d = y % 1.0
      f = y - d
      up = d > 0.5
      # x * m rounded to a half: the product's exact error picks the side,
      # a true tie goes to even.
      if d == 0.5
        err = product_error(x, m, y)
        up = err > 0 || (err == 0 && f % 2.0 != 0)
      end
      (up ? f + 1.0 : f) / m
    end

    # a * b - prod, exactly (Dekker's two-product).
    def self.product_error(a, b, prod)
      ah, al = split_float(a)
      bh, bl = split_float(b)
      ((ah * bh - prod) + ah * bl + al * bh) + al * bl
    end

    # a as hi + lo, each with at most 26 significant bits (Veltkamp).
    def self.split_float(a)
      c = 134217729.0 * a
      hi = c - (c - a)
      [hi, a - hi]
    end

    def self.half_even(x)
      f = x.floor
      d = x - f
      d > 0.5 || (d == 0.5 && f % 2 != 0) ? f + 1 : f
    end

    def initialize(src)
      @toks = tokenize(src.to_s)
      @pos = 0
    end

    # The whole source as one AST: [:lit, v], [:name, s], [:list, [n..]],
    # [:set, [n..]], [:dict, [[k, v]..]], [:index, n, i], [:slice, n, lo, hi],
    # [:call, name, [arg..], [[kw, arg]..]] (a [:star, n] arg, a nil kw for
    # **), [:mcall, n, name, args, kws], [:callv, n, args, kws], [:attr, n, name],
    # [:not|:neg|:pos, n], [:and|:or, a, b], [:bin, op, a, b],
    # [:cmp, [op..], [n..]], [:ifexp, cond, a, b],
    # [:lambda, params, [[p, dflt]..], star, dstar, body] and
    # [:comp, :list|:set|:dict|:gen, elt, [[:for, target, iter] | [:if, cond]..]],
    # [:yield, n] and [:yield_from, n].
    def parse
      node = parse_test
      raise ExprError, "unexpected #{peek[1]}" unless peek[0] == :eof
      node
    end

    private

    def peek
      @toks[@pos]
    end

    def kw?(word, at = @pos)
      t = @toks[at]
      t[0] == :name && t[1] == word
    end

    def op?(s)
      t = peek
      t[0] == :op && t[1] == s
    end

    def expect(s)
      raise ExprError, "expected #{s}" unless op?(s)
      @pos += 1
    end

    # A conditional expression or a lambda: the loosest-binding forms.
    def parse_test
      return parse_lambda if kw?("lambda")
      node = parse_or
      return node unless kw?("if")
      @pos += 1
      cond = parse_or
      raise ExprError, "expected else" unless kw?("else")
      @pos += 1
      [:ifexp, cond, node, parse_test]
    end

    def parse_lambda
      @pos += 1
      params = []
      defaults = []
      star = nil
      dstar = nil
      until op?(":")
        spread = op?("*") || op?("**") ? peek[1] : nil
        @pos += 1 unless spread.nil?
        t = peek
        raise ExprError, "expected a parameter name" unless t[0] == :name && !t[1].include?(".")
        @pos += 1
        if spread == "*"
          star = t[1]
        elsif spread == "**"
          dstar = t[1]
        else
          params.push(t[1])
          if op?("=")
            @pos += 1
            defaults.push([t[1], parse_or])
          end
        end
        break unless op?(",")
        @pos += 1
      end
      expect(":")
      [:lambda, params, defaults, star, dstar, parse_test]
    end

    # `for target in iter` clauses, each followed by any `if cond`s.
    def parse_comp
      clauses = []
      while kw?("for")
        @pos += 1
        items = [parse_primary]
        while op?(",")
          @pos += 1
          break if kw?("in")
          items.push(parse_primary)
        end
        raise ExprError, "expected in" unless kw?("in")
        @pos += 1
        clauses.push([:for, items.size == 1 ? items[0] : [:list, items], parse_or])
        while kw?("if")
          @pos += 1
          clauses.push([:if, parse_or])
        end
      end
      clauses
    end

    def parse_or
      node = parse_and
      while kw?("or")
        @pos += 1
        node = [:or, node, parse_and]
      end
      node
    end

    def parse_and
      node = parse_not
      while kw?("and")
        @pos += 1
        node = [:and, node, parse_not]
      end
      node
    end

    def parse_not
      if kw?("not")
        @pos += 1
        return [:not, parse_not]
      end
      parse_cmp
    end

    def parse_cmp
      first = parse_bits
      ops = []
      rands = [first]
      while (op = cmp_op)
        ops.push(op)
        rands.push(parse_bits)
      end
      ops.empty? ? first : [:cmp, ops, rands]
    end

    # The comparison operator at the cursor, consumed; nil when there is none.
    def cmp_op
      t = peek
      if t[0] == :op && CMP_OPS.include?(t[1])
        @pos += 1
        return t[1]
      end
      if kw?("in")
        @pos += 1
        return "in"
      end
      if kw?("not") && kw?("in", @pos + 1)
        @pos += 2
        return "not in"
      end
      if kw?("is")
        @pos += 1
        if kw?("not")
          @pos += 1
          return "is not"
        end
        return "is"
      end
      nil
    end

    # BIT_OPS from the loosest: a level's operands are the next one's.
    BIT_OPS = [%w[|], %w[^], %w[&], %w[<< >>]].freeze

    def parse_bits(level = 0)
      return parse_add if level == BIT_OPS.size
      node = parse_bits(level + 1)
      while peek[0] == :op && BIT_OPS[level].include?(peek[1])
        op = peek[1]
        @pos += 1
        node = [:bin, op, node, parse_bits(level + 1)]
      end
      node
    end

    def parse_add
      node = parse_mul
      while op?("+") || op?("-")
        op = peek[1]
        @pos += 1
        node = [:bin, op, node, parse_mul]
      end
      node
    end

    def parse_mul
      node = parse_unary
      while op?("*") || op?("/") || op?("//") || op?("%")
        op = peek[1]
        @pos += 1
        node = [:bin, op, node, parse_unary]
      end
      node
    end

    def parse_unary
      if op?("-")
        @pos += 1
        return [:neg, parse_unary]
      end
      if op?("+")
        @pos += 1
        return [:pos, parse_unary]
      end
      if op?("~")
        @pos += 1
        return [:bin, "-", [:neg, parse_unary], [:lit, 1]]
      end
      node = parse_primary
      return node unless op?("**")
      # ** binds tighter than a unary minus on its left, looser on its right.
      @pos += 1
      [:bin, "**", node, parse_unary]
    end

    # An atom and its trailers: x[i], x[a:b], f(x)[0], x.attr, x.m(),
    # f(a)(b).
    def parse_primary
      node = parse_atom
      while true
        if op?("[")
          @pos += 1
          lo = op?(":") ? nil : parse_test
          if op?(":")
            @pos += 1
            hi = op?("]") || op?(":") ? nil : parse_test
            step = nil
            if op?(":")
              @pos += 1
              step = op?("]") ? nil : parse_test
            end
            expect("]")
            node = [:slice, node, lo, hi, step]
          else
            expect("]")
            node = [:index, node, lo]
          end
        elsif op?(".")
          @pos += 1
          raise ExprError, "expected an attribute name" unless peek[0] == :name
          # The tokenizer keeps a dotted run (a.b.c) as one name.
          parts = peek[1].split(".")
          @pos += 1
          last = parts.pop
          parts.each { |a| node = [:attr, node, a] }
          if op?("(")
            @pos += 1
            args, kw = parse_args
            node = [:mcall, node, last, args, kw]
          else
            node = [:attr, node, last]
          end
        elsif op?("(")
          @pos += 1
          args, kw = parse_args
          node = [:callv, node, args, kw]
        else
          return node
        end
      end
    end

    def parse_atom
      t = peek
      case t[0]
      when :num
        @pos += 1
        [:lit, t[1]]
      when :str, :fstr
        # Adjacent literals concatenate, as in Python; any f-string among
        # them makes the whole an :fstr node.
        parts = []
        lit = ""
        while peek[0] == :str || peek[0] == :fstr
          if peek[0] == :str
            lit += peek[1]
          else
            fstring_parts(peek[1]).each do |p|
              if p.is_a?(String)
                lit += p
              else
                parts.push(lit) unless lit.empty?
                lit = ""
                parts.push(p)
              end
            end
          end
          @pos += 1
        end
        return [:lit, lit] if parts.empty?
        parts.push(lit) unless lit.empty?
        [:fstr, parts]
      when :name
        @pos += 1
        name = t[1]
        return [:lit, true] if name == "True"
        return [:lit, false] if name == "False"
        return [:lit, nil] if name == "None"
        raise ExprError, "unexpected #{name}" if RESERVED.include?(name)
        return [:name, name] unless op?("(")
        @pos += 1
        args, kw = parse_args
        [:call, name, args, kw]
      when :op
        if t[1] == "("
          @pos += 1
          if kw?("yield")
            node = parse_yield
            expect(")")
            return node
          end
          items = parse_items(")", :gen)
          return items if items[0] == :comp
          # (x) is grouping; (x,) and (x, y) are tuples, read as lists.
          return items[0] if items.size == 1 && !@trailing_comma
          return [:list, items]
        end
        if t[1] == "["
          @pos += 1
          items = parse_items("]")
          return items[0] == :comp ? items : [:list, items]
        end
        if t[1] == "{"
          @pos += 1
          return parse_braces
        end
        raise ExprError, "unexpected #{t[1]}"
      else
        raise ExprError, "unexpected end of expression"
      end
    end

    # `yield`, `yield v`, `yield a, b` or `yield from it` inside parentheses:
    # [:yield, n or nil] / [:yield_from, n].
    def parse_yield
      @pos += 1
      if kw?("from")
        @pos += 1
        return [:yield_from, parse_test]
      end
      return [:yield, nil] if op?(")")
      items = [parse_test]
      return [:yield, items[0]] unless op?(",")
      while op?(",")
        @pos += 1
        break if op?(")")
        items.push(parse_test)
      end
      [:yield, [:list, items]]
    end

    # Comma-separated expressions up to `close`, consumed; @trailing_comma
    # records whether the last one was followed by a comma. A `for` after
    # the first makes the whole a comprehension node, returned instead.
    def parse_items(close, kind = :list)
      items = []
      @trailing_comma = false
      until op?(close)
        items.push(parse_test)
        if items.size == 1 && kw?("for")
          node = [:comp, kind, items[0], parse_comp]
          expect(close)
          return node
        end
        @trailing_comma = false
        break unless op?(",")
        @pos += 1
        @trailing_comma = true
      end
      expect(close)
      items
    end

    # Call arguments up to `)`, consumed: [positional, [[name, value]..]];
    # `*seq` is a [:star, n] positional, `**d` a keyword with a nil name, and
    # a lone generator expression needs no parentheses of its own.
    def parse_args
      args = []
      kw = []
      until op?(")")
        nxt = @toks[@pos + 1]
        if op?("**")
          @pos += 1
          kw.push([nil, parse_test])
        elsif op?("*")
          @pos += 1
          args.push([:star, parse_test])
        elsif peek[0] == :name && nxt[0] == :op && nxt[1] == "="
          name = peek[1]
          @pos += 2
          kw.push([name, parse_test])
        else
          raise ExprError, "positional argument follows keyword argument" unless kw.empty?
          a = parse_test
          a = [:comp, :gen, a, parse_comp] if kw?("for")
          args.push(a)
        end
        break unless op?(",")
        @pos += 1
      end
      expect(")")
      [args, kw]
    end

    # After `{`: a dict, a set, or a dict/set comprehension, `}` consumed.
    def parse_braces
      if op?("}")
        @pos += 1
        return [:dict, []]
      end
      first = parse_test
      unless op?(":")
        items = [first]
        if kw?("for")
          node = [:comp, :set, first, parse_comp]
          expect("}")
          return node
        end
        if op?(",")
          @pos += 1
          rest = parse_items("}")
          raise ExprError, "unexpected for" if rest[0] == :comp
          items.concat(rest)
        else
          expect("}")
        end
        return [:set, items]
      end
      @pos += 1
      pair = [first, parse_test]
      if kw?("for")
        node = [:comp, :dict, pair, parse_comp]
        expect("}")
        return node
      end
      pairs = [pair]
      while op?(",")
        @pos += 1
        break if op?("}")
        k = parse_test
        expect(":")
        pairs.push([k, parse_test])
      end
      expect("}")
      [:dict, pairs]
    end

    def digit?(c)
      !c.nil? && c >= "0" && c <= "9"
    end

    # Python 3 identifiers may be non-ASCII; any multibyte char counts.
    def ident_start?(c)
      return false if c.nil?
      (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || c == "_" || c.getbyte(0) >= 128
    end

    def ident_char?(c)
      ident_start?(c) || digit?(c)
    end

    def tokenize(s)
      toks = []
      i = 0
      n = s.size
      while i < n
        c = s[i]
        if c == " " || c == "\t" || c == "\n" || c == "\r"
          i += 1
        elsif digit?(c) || (c == "." && digit?(s[i + 1]))
          i = read_number(s, i, toks)
        elsif c == "." && ident_start?(s[i + 1])
          # An attribute after a call, subscript or literal: f(x).y.
          toks.push([:op, "."])
          i += 1
        elsif (pre = str_prefix(s, i))
          i = read_string(s, i + pre.size, toks, pre.downcase)
        elsif ident_start?(c)
          j = i + 1
          # Dotted names (persistent.x, config.name) are one store key.
          j += 1 while j < n && (ident_char?(s[j]) || (s[j] == "." && ident_start?(s[j + 1])))
          toks.push([:name, s[i...j]])
          i = j
        elsif c == '"' || c == "'"
          i = read_string(s, i, toks)
        elsif TWO_CHAR_OPS.include?(s[i, 2])
          toks.push([:op, s[i, 2]])
          i += 2
        elsif ONE_CHAR_OPS.include?(c)
          toks.push([:op, c])
          i += 1
        else
          raise ExprError, "unexpected character #{c}"
        end
      end
      toks.push([:eof, "end of expression"])
      toks
    end

    def read_number(s, i, toks)
      n = s.size
      if s[i] == "0" && (s[i + 1] == "x" || s[i + 1] == "X")
        j = i + 2
        j += 1 while j < n && (digit?(s[j]) || (s[j] >= "a" && s[j] <= "f") || (s[j] >= "A" && s[j] <= "F") || s[j] == "_")
        toks.push([:num, s[(i + 2)...j].gsub("_", "").to_i(16)])
        return j
      end
      j = i
      float = false
      while j < n && (digit?(s[j]) || s[j] == "_" || s[j] == ".")
        float = true if s[j] == "."
        j += 1
      end
      if j < n && (s[j] == "e" || s[j] == "E")
        k = j + 1
        k += 1 if s[k] == "+" || s[k] == "-"
        if digit?(s[k])
          k += 1 while digit?(s[k])
          j = k
          float = true
        end
      end
      text = s[i...j].gsub("_", "")
      toks.push([:num, float ? text.to_f : text.to_i])
      j
    end

    # The r/f/b/u prefix (up to two letters) of a string literal at i, or nil.
    def str_prefix(s, i)
      j = i
      j += 1 while j < s.size && j - i < 2 && "rRfFbBuU".include?(s[j])
      return nil if j == i || !(s[j] == '"' || s[j] == "'")
      s[i...j]
    end

    # An f-string's text as literal strings and [node, conversion, spec]
    # fields; a spec with {} fields of its own is an :fstr node, else a
    # [:lit] one.
    def fstring_parts(text)
      out = []
      lit = ""
      i = 0
      while i < text.size
        c = text[i]
        if (c == "{" || c == "}") && text[i + 1] == c
          lit += c
          i += 2
          next
        end
        raise ExprError, "f-string: single '}' is not allowed" if c == "}"
        if c != "{"
          lit += c
          i += 1
          next
        end
        close = fstring_field_end(text, i)
        field = text[(i + 1)...close]
        i = close + 1
        cut = Python.top_level(field).find { |k| field[k] == ":" || (field[k] == "!" && field[k + 1] != "=") }
        src = cut.nil? ? field : field[0...cut]
        conv = nil
        spec = nil
        unless cut.nil?
          rest = field[cut..]
          if rest.start_with?("!")
            conv = rest[1]
            rest = rest[2..]
          end
          if rest.start_with?(":")
            sub = fstring_parts(rest[1..])
            spec = sub.all? { |p| p.is_a?(String) } ? [:lit, sub.join] : [:fstr, sub]
          end
        end
        out.push(lit) unless lit.empty?
        lit = ""
        out.push([Expr.new(Python.tuple_src(src)).parse, conv, spec])
      end
      out.push(lit) unless lit.empty?
      out
    end

    # Index of the } closing the field at i, past brackets and strings.
    def fstring_field_end(text, i)
      depth = 0
      q = nil
      j = i + 1
      while j < text.size
        c = text[j]
        if !q.nil?
          q = nil if c == q
        elsif c == "'" || c == '"'
          q = c
        elsif c == "{" || c == "[" || c == "("
          depth += 1
        elsif c == "]" || c == ")"
          depth -= 1
        elsif c == "}"
          return j if depth.zero?
          depth -= 1
        end
        j += 1
      end
      raise ExprError, "f-string: expecting '}'"
    end

    # prefix: the literal's lower-cased r/f/b/u letters. A raw string keeps
    # its backslashes; an f-string is an :fstr token for parse_atom.
    ESCAPES = { "n" => "\n", "t" => "\t", "r" => "\r", "\\" => "\\", "'" => "'", '"' => '"', "\n" => "",
                "a" => "\a", "b" => "\b", "f" => "\f", "v" => "\v" }.freeze
    NUMBER_ESCAPE = /\A\\(?:x(\h{2})|u(\h{4})|U(\h{8})|([0-7]{1,3}))/

    def read_string(s, i, toks, prefix = "")
      q = s[i]
      out = ""
      raw = prefix.include?("r")
      j = i + 1
      while j < s.size
        c = s[j]
        if c == q
          toks.push([prefix.include?("f") ? :fstr : :str, out])
          return j + 1
        end
        if raw && c == "\\" && j + 1 < s.size
          out += c + s[j + 1]
          j += 2
        elsif c == "\\" && j + 1 < s.size
          e = s[j + 1]
          code = e.match?(/[xuU0-7]/) ? s[j, 10].match(NUMBER_ESCAPE) : nil
          unless code.nil?
            digits = code[1] || code[2] || code[3]
            out += [digits.nil? ? code[4].to_i(8) : digits.to_i(16)].pack("U")
            j += code[0].size
            next
          end
          out += ESCAPES[e] || c + e
          j += 2
        else
          out += c
          j += 1
        end
      end
      raise ExprError, "unterminated string"
    end
  end

  # Ren'Py's `[expr]` substitution (renpy/substitutions.py) in dialogue,
  # captions, screen text and Character names, done before text tags are
  # read (expand_text). `[[` is a literal `[`; a backslash pair passes
  # through untouched for expand_text to unescape. The field is any
  # expression (nested brackets, strings), then !flags and :format.
  def self.interpolate(text, store, depth = 0)
    s = text.to_s
    s = translate_string(s) if depth == 0
    return s unless s.include?("[")
    out = ""
    i = 0
    while i < s.size
      c = s[i]
      if c == "\\" && i + 1 < s.size
        out += c + s[i + 1]
        i += 2
      elsif c == "[" && s[i + 1] == "["
        out += "["
        i += 2
      elsif c == "["
        field = interp_field(s, i + 1)
        if field.nil?
          $stderr.puts "[RENPY] interpolate: #{s.inspect} ends inside a [ ] field; kept as written"
          out += s[i..]
          break
        end
        out += substitute(field[0], field[1], field[2], store, depth)
        i = field[3]
      else
        out += c
        i += 1
      end
    end
    out
  end

  INTERP_FLAGS = "rstiqulc".freeze

  # The field opened at i (past its `[`): [expression, flags or nil,
  # format or nil, index past its `]`], nil when it never closes. `!` and
  # `:` split it only outside brackets, parentheses and strings, and `!=`
  # stays in the expression, as substitutions.parse reads it.
  def self.interp_field(s, i)
    start = i
    depth = 0
    while i < s.size
      c = s[i]
      if c == '"' || c == "'"
        i = interp_string_end(s, i)
        return nil if i.nil?
        next
      elsif c == "(" || c == "[" || c == "{"
        depth += 1
      elsif depth > 0 && (c == ")" || c == "]" || c == "}")
        depth -= 1
      elsif depth == 0 && c == "]"
        return [s[start...i], nil, nil, i + 1]
      elsif depth == 0 && ((c == "!" && s[i + 1] != "=") || c == ":")
        close = s.index("]", i + 1)
        return nil if close.nil?
        tail = s[(i + 1)...close]
        return [s[start...i]] + interp_tail(c, tail) + [close + 1]
      end
      i += 1
    end
    nil
  end

  # A field's `!flags:format` (after `!`) or `:format!flags` (after `:`)
  # as [flags, format], either nil when absent.
  def self.interp_tail(lead, tail)
    k = tail.index(lead == "!" ? ":" : "!")
    a = k.nil? ? tail : tail[0...k]
    b = k.nil? ? nil : tail[(k + 1)..]
    lead == "!" ? [a, b] : [b, a]
  end

  # Index past the string literal opening at i (triple quotes too), nil
  # when it does not close.
  def self.interp_string_end(s, i)
    q = s[i]
    q *= 3 if s[i, 3] == q * 3
    j = i + q.size
    while j < s.size
      return j + q.size if s[j, q.size] == q
      j += s[j] == "\\" ? 2 : 1
    end
    nil
  end

  # One field's text: `x=` shows `x=` then its repr; flags, then the format
  # spec, apply in Ren'Py's order (convert, then format()).
  def self.substitute(expr, conv, fmt, store, depth = 0)
    code = expr.strip
    lead = ""
    if code.end_with?("=") && !code.end_with?("==")
      lead = expr
      code = code[0...-1]
      conv = "r" if conv.nil? && fmt.nil?
    end
    flags = conv.to_s.split("")
    flags.each do |f|
      $stderr.puts "[RENPY] interpolate: [#{expr}!#{conv}]: unknown flag #{f}; ignored" unless f == "!" || INTERP_FLAGS.include?(f)
    end
    v = Expr.value(code, store)
    if flags.include?("r")
      v = Expr.repr(v)
    elsif flags.include?("s")
      v = Expr.to_str(v)
    end
    v = interp_convert(Expr.to_str(v), flags, store, depth) if flags.any? { |f| "tiqulc".include?(f) }
    lead + interp_format(v, fmt)
  end

  def self.interp_convert(str, flags, store, depth)
    str = translate_string(str) if flags.include?("t")
    str = interpolate(str, store, depth + 1) if flags.include?("i") && depth < 8
    str = str.gsub("{", "{{") if flags.include?("q")
    str = str.upcase if flags.include?("u")
    str = str.downcase if flags.include?("l")
    str = str[0].upcase + str[1..] if flags.include?("c") && !str.empty?
    str
  end

  def self.interp_format(v, fmt)
    return Expr.to_str(v) if fmt.nil? || fmt.empty?
    begin
      Expr.format_spec(v, fmt)
    rescue ExprError => e
      $stderr.puts "[RENPY] interpolate: format spec :#{fmt} not applied (#{e.message})"
      Expr.to_str(v)
    end
  end


  # A `def` (body: its [indent, text] lines), a lambda (expr: its body
  # node) or, with `builtin`, a name bound to the Expr.builtin of that name.
  # closure is the scope it was defined in; owner the class whose body
  # defined it (for super()); kind a decorator (:static, :classmethod,
  # :property, whose @x.setter function is setter); generator when its body
  # yields (see Python.run_yield).
  class PyFunc
    attr_reader :name, :params, :defaults, :body, :builtin
    attr_accessor :closure, :star, :dstar, :expr, :owner, :kind, :setter, :generator

    def initialize(name, params, defaults, body, builtin = nil)
      @name = name
      @params = params
      @defaults = defaults
      @body = body
      @builtin = builtin
    end
  end

  # A `class`: ns holds its body's names (methods, class attributes); bases
  # are the PyClasses it inherits from, exc_base the builtin exception it
  # derives from, if any. mro is the order names are looked up in.
  class PyClass
    attr_reader :name, :bases, :ns, :exc_base, :mro

    def initialize(name, bases, ns, exc_base)
      @name = name
      @bases = bases
      @ns = ns
      @exc_base = exc_base
      @mro = linearize
    end

    # Python's C3 order: a class before its bases, bases as listed.
    def linearize
      lists = @bases.map { |b| b.mro.dup }
      lists.push(@bases.dup)
      out = [self]
      until (lists = lists.reject { |l| l.empty? }).empty?
        from = lists.find { |l| lists.none? { |o| o.any? { |c| c.equal?(l[0]) && !c.equal?(o[0]) } } }
        if from.nil?
          raise ExprError, "TypeError: Cannot create a consistent method resolution order (MRO) for bases #{@bases.map { |b| b.name }.join(', ')}"
        end
        head = from[0]
        out.push(head)
        lists.each { |l| l.shift if l[0].equal?(head) }
      end
      out
    end

    # [found, value] of a name on this class or the nearest base holding it;
    # with `past`, on the classes after that one.
    def find(attr, past = nil)
      stand_in = nil
      @mro.each do |c|
        unless past.nil?
          past = nil if c.equal?(past)
          next
        end
        # A builtin exception's own __init__ keeps the arguments.
        return stand_in || [false, nil] if attr == "__init__" && c.exc_base == c.name
        next unless c.ns.key?(attr)
        v = c.ns[attr]
        # Ren'Py's Action, BarValue and InputValue have no __init__ of their
        # own: a class listed after them may.
        return [true, v] unless attr == "__init__" && v.is_a?(PyFunc) && PyLib::NO_INIT.include?(v.builtin)
        stand_in ||= [true, v]
      end
      stand_in || [false, nil]
    end

    def subclass_of?(other)
      return true if @mro.any? { |c| c.equal?(other) } || other.equal?(PyLib.object_class)
      # A builtin exception class (Python.exc_class) is matched by name.
      return false unless other.is_a?(PyClass) && other.bases.empty? && other.exc_base == other.name
      names = exc_names
      !names.nil? && names.include?(other.name)
    end

    # The names `except` matches this class by, or nil when it is not an
    # exception class.
    def exc_names
      roots = @mro.reject { |c| c.exc_base.nil? }
      return nil if roots.empty?
      names = @mro.map { |c| c.name }
      # uniq: a builtin exception's own class (Python.exc_class) is named
      # after its exc_base.
      roots.each { |c| names += Python.exc_chain(c.exc_base) }
      names.uniq
    end
  end

  class PyInstance
    attr_reader :cls, :attrs

    def initialize(cls)
      @cls = cls
      @attrs = {}
    end

    # As a dict key or `in` a dict: by __hash__ / __eq__ when the class
    # defines them; __eq__ alone makes it unhashable, as in Python 3.
    def hash
      found, f = @cls.find("__hash__")
      if found && f.is_a?(PyFunc)
        h = Python.call_value(Python.bind(f, self, @cls), [], [], nil)
        raise ExprError, "TypeError: __hash__ method should return an integer" unless h.is_a?(Integer)
        return h & Expr::HASH_MASK
      end
      raise ExprError, "TypeError: unhashable type: '#{@cls.name}'" if @cls.find("__eq__")[0]
      super
    end

    def eql?(other)
      return true if equal?(other)
      @cls.find("__eq__")[0] && Expr.eq?(self, other)
    end
  end

  # An iterator's values, handed out once each: a list iterator reads the
  # live list; a lazy one (items nil) asks source, a callable returning
  # [ok, value], for one value at a time (zip, islice, count, ...); holds
  # lists what source wraps, so Python.reach sees through it.
  class PyIter
    attr_reader :kind, :items, :holds

    def initialize(items, kind, source = nil, holds = [])
      @items = items
      @pos = 0
      @kind = kind
      @source = source
      @holds = holds
      @done = false
    end

    # [true, next value], or [false, nil] once exhausted.
    def advance
      if @items.nil?
        return [false, nil] if @done
        r = @source.call
        @done = true unless r[0]
        return r
      end
      return [false, nil] if @pos >= @items.size
      @pos += 1
      [true, @items[@pos - 1]]
    end

    # The values not yet handed out, which this hands out; an endless
    # iterator stops, logged, after Python::MAX_LOOP of them.
    def rest
      unless @items.nil?
        out = @pos >= @items.size ? [] : @items[@pos, @items.size - @pos]
        @pos = @items.size
        return out
      end
      out = []
      while true
        if out.size >= Python::MAX_LOOP
          $stderr.puts "[RENPY-PY] #{@kind} stopped after #{Python::MAX_LOOP} items"
          return out
        end
        ok, v = advance
        return out unless ok
        out.push(v)
      end
    end
  end

  # A generator: body (a callable) runs in a Fiber that each advance
  # resumes up to its next yield (Python.resume_gen); a send()'s value is
  # what that yield returns, and the body's return value ends up in retval.
  # scope (its frame's locals) and children (the generators made while it
  # ran) are what Python.close_unreached follows to find the live ones.
  # serial orders creation (Python.close_temps); traced: a traceback being
  # unwound or handled still holds its frame.
  class PyGen < PyIter
    attr_reader :name, :body, :scope, :children, :serial
    attr_accessor :fiber, :running, :done, :retval, :base_trying, :own_trying, :own_handling, :traced

    def initialize(name, body, scope = nil)
      super(nil, "generator")
      @name = name
      @body = body
      @scope = scope
      @children = []
      @own_trying = 0
      @base_trying = 0
      @running = false
      @traced = false
      @serial = Python.next_gen_serial
      Python.track_gen(self)
    end

    def advance(sent = nil)
      Python.resume_gen(self, sent)
    end

    # Drops the paused body and what it holds; it reads as exhausted after.
    def release
      @done = true
      @fiber = nil
      @body = nil
      @scope = nil
      @children = []
    end
  end

  # A Character or a transition as a Python value. src is the speaker's
  # name a say reads (a define or a built-in like narrator) or the
  # transition's expression text a `with` reads. A Character made in Python
  # has args (its constructor's arguments; src is the constructor's name).
  # spec is a Character's speaker Hash (Renpy.speaker's shape), nil when
  # unknown.
  class PyRef
    TRANSITION_CALLS = %w[Dissolve Fade MoveTransition CropMove PushMove Pixellate ComposeTransition
                          MultipleTransition ImageDissolve AlphaDissolve Swing Move NoTransition OldMoveTransition
                          MoveIn MoveOut ZoomInOut RevolveInOut MoveFactory].freeze
    CHARACTER_CALLS = %w[Character NVLCharacter ADVCharacter].freeze
    # Constructor arguments the speaker Hash carries, by its key.
    CHARACTER_KEYS = { "color" => :color, "who_color" => :color, "what_color" => :what_color,
                       "what_prefix" => :what_prefix, "what_suffix" => :what_suffix,
                       "image" => :image, "voice_tag" => :voice_tag, "ctc_position" => :ctc_position }.freeze
    # Click-to-continue images, kept as Renpy.ctc_of makes them.
    CTC_KEYS = { "ctc" => :ctc, "ctc_pause" => :ctc_pause, "ctc_timedpause" => :ctc_timedpause }.freeze

    attr_reader :kind, :src, :args
    attr_accessor :spec

    def initialize(kind, src, args = nil, spec = nil)
      @kind = kind
      @src = src
      @args = args
      @spec = spec
    end

    def character?
      @kind == :character
    end

    # Two refs to one define, or ad-hoc Characters made alike, are equal.
    def ==(other)
      other.is_a?(PyRef) && other.kind == @kind && other.src == @src && other.args == @args
    end

    def eql?(other)
      self == other
    end

    def hash
      @src.hash
    end

    # The store a dynamic name or a [var] in a name reads (str(e) gets no
    # store); the play scene sets it.
    def self.store=(store)
      @store = store
    end

    def self.store
      @store
    end

    # A built-in speaker or transition name (no store value shadows it),
    # else nil.
    def self.builtin(name)
      return PyRef.new(:character, name, nil, { name: nil, kind: BUILTIN_SPEAKERS[name] }) if BUILTIN_SPEAKERS.key?(name)
      return nil unless name.match?(/\A[a-z]\w*\z/) && !Renpy.transition_spec(name).nil?
      PyRef.new(:transition, name)
    end

    # Character(name, kind, **kw) called in Python: an ad-hoc Character.
    def self.character_call(name, args, kwargs)
      raise ExprError, "#{name}() takes at most 2 positional arguments" if args.size > 2
      a = {}
      a["name"] = args[0] unless args.empty?
      a["kind"] = args[1] if args.size > 1
      kwargs.each { |k, v| a[k] = v }
      a["kind"] = PyRef.builtin("nvl") if name == "NVLCharacter" && !a.key?("kind")
      PyRef.new(:character, name, a, spec_of(a))
    end

    # The speaker Hash of constructor arguments: kind= is the Character
    # inherited from; a name stays as given (see live_name).
    def self.spec_of(a)
      k = a["kind"]
      parent = k.is_a?(PyRef) && k.character?
      out = parent && !k.spec.nil? ? k.spec.dup : { name: nil, kind: "adv" }
      a.each do |key, v|
        if key == "name"
          out[:name] = v.nil? ? nil : Expr.to_str(v)
        elsif key == "kind"
          $stderr.puts "[RENPY-PY] Character kind=#{Expr.repr(v)}: not a Character; adv" unless parent
        elsif CHARACTER_KEYS.key?(key)
          out[CHARACTER_KEYS[key]] = v.nil? ? nil : Expr.to_str(v)
        elsif CTC_KEYS.key?(key)
          out[CTC_KEYS[key]] = v.is_a?(String) ? [:image, v] : nil
          $stderr.puts "[RENPY-CTC] Character #{key}=#{Expr.repr(v)}: not an image name; not drawn" unless v.nil? || v.is_a?(String)
        elsif key == "what_slow_cps"
          out[:slow_cps] = v.to_f if v.is_a?(Integer) || v.is_a?(Float)
        elsif key == "dynamic"
          out[:dynamic] = Expr.truthy?(v)
        else
          $stderr.puts "[RENPY-PY] Character #{key}=: not applied"
        end
      end
      out
    end

    # A speaker's name as shown: dynamic=True evaluates it, and a [var] in
    # any other name is substituted, both against store.
    def self.live_name(name, dynamic, store)
      return name if store.nil? || !name.is_a?(String)
      return Renpy.interpolate(name, store) unless dynamic
      Expr.to_str(Expr.value(name, store))
    end

    # str(e): the name as a say would show it.
    def str
      sp = @spec || { name: @src }
      name = PyRef.live_name(sp[:name], sp[:dynamic], PyRef.store)
      name.nil? ? "" : name
    end

    # e.name, e.who_args, e.what_args, ... as far as the speaker Hash
    # models them: [found, value].
    def attr(name)
      sp = @spec || { name: @src, kind: "adv" }
      case name
      when "name" then [true, sp[:name]]
      when "who_args" then [true, sp[:color].nil? ? {} : { "color" => sp[:color] }]
      when "what_args"
        h = {}
        h["color"] = sp[:what_color] unless sp[:what_color].nil?
        h["slow_cps"] = sp[:slow_cps] unless sp[:slow_cps].nil?
        [true, h]
      when "what_prefix" then [true, sp[:what_prefix] || ""]
      when "what_suffix" then [true, sp[:what_suffix] || ""]
      when "dynamic" then [true, sp[:dynamic] == true]
      when "mode" then [true, sp[:kind]]
      when "image_tag" then [true, sp[:image]]
      when "ctc" then [true, sp[:ctc].nil? ? nil : sp[:ctc][1]]
      else [false, nil]
      end
    end

    # The save text Expr.load_pyref reads back: a define by name, an ad-hoc
    # Character by its arguments, a transition by its text.
    def dump(refs)
      return "__pyref__('transition', #{Expr.repr(@src)})" unless character?
      return "__pyref__('character', #{Expr.repr(@src)})" if @args.nil?
      "__pyref__('character', #{Expr.repr(@src)}, #{Expr.dump(@args, refs)})"
    end

    def savable?
      return true if @args.nil?
      @args.values.all? { |v| v.is_a?(PyRef) ? v.savable? : Python.savable?(v) }
    end

    # Dissolve(0.5) and the like as the text a `with` reads back.
    # Given its screens (old_widget=, new_widget=), as Python code calls it
    # inside a transition of its own, it is the displayable of that instead.
    def self.transition_call(name, args, kwargs)
      sides, own = kwargs.partition { |k, _v| k == "old_widget" || k == "new_widget" }
      parts = args.map { |a| PyLib.arg_text(a) }
      own.each { |k, v| parts.push("#{k}=#{PyLib.arg_text(v)}") }
      ref = PyRef.new(:transition, "#{name}(#{parts.join(', ')})")
      sides.all? { |_k, v| v.nil? } ? ref : PyLib.transition_object(ref, [], sides)
    end
  end

  # What close() / throw() resumes a generator with: exc (a PyThrown) is
  # raised at its paused yield.
  class GenThrow
    attr_reader :exc

    def initialize(exc)
      @exc = exc
    end
  end

  # A python block that can wait for the player: it runs in a Fiber, and
  # hook (statement text -> nil, or a callable that runs the statement and
  # returns true when it waits) pauses it at a waiting call however deeply
  # nested (Python.run_hooked). assigned collects the names it set.
  class PyTask
    attr_reader :hook, :assigned, :input, :say, :gens, :heap

    # input: (prompt, Renpy::TextEntry, pixel_width or nil) -> true when it
    # opened an entry the block waits on (renpy.input), or nil. say: (PyRef,
    # args, kwargs, scope) -> the hook for a Character called as a function,
    # or nil. heap: the scene's PyHeap (default: one over store alone).
    def initialize(lines, store, hook, input = nil, say = nil, heap = nil, &body)
      @hook = hook
      @input = input
      @say = say
      @store = store
      @heap = heap || PyHeap.new(lambda { [store] })
      @assigned = []
      # Generators made at the block's own level (Python.track_gen).
      @gens = []
      task = self
      @fiber = Fiber.new do
        Python.restore_state([nil, nil, nil, nil, task])
        body.nil? ? Python.run(lines, store, task.assigned) : body.call
        nil
      end
    end

    # Runs the block on to its next wait; true while it is waiting. value
    # is what the call it waits at returns (renpy.pause: True if clicked).
    # A Ruby error out of the block stops it, logged, as an abandonment.
    def resume(value = nil)
      return false if @fiber.nil?
      @live_base = Python.live.size if @live_base.nil?
      outer = Python.state
      failed = nil
      begin
        @fiber.resume(value)
      rescue StandardError => e
        failed = e
      ensure
        Python.restore_state(outer)
      end
      if failed.nil?
        return true if @fiber.alive?
        # Done: what its own level left paused and the store does not hold
        # is dropped, as CPython does when the block's locals go.
        @fiber = nil
        drop_live
        gens = @gens
        @gens = []
        @heap.collect(gens, "unreachable")
        return false
      end
      $stderr.puts "[RENPY-PY] python block stopped: #{failed.class}: #{failed.message}"
      abandon("error")
      false
    end

    # Drops the block where it waits (renpy.jump, rollback, load): TaskAbort
    # raised at the wait runs its finally blocks and with exits, which cannot
    # wait (the hooks are off); then the generators it made that the store
    # no longer reaches are closed. Nothing of the block stays referenced.
    def abandon(why)
      fiber = @fiber
      @fiber = nil
      @hook = lambda { |_text, _scope| nil }
      @say = nil
      @input = nil
      if !fiber.nil? && fiber.alive?
        $stderr.puts "[RENPY-PY] python block abandoned (#{why})"
        outer = Python.state
        begin
          fiber.resume(TaskAbort.new(why))
        rescue TaskAbort
          # The unwinding reached the top of the block, as meant.
          nil
        ensure
          Python.restore_state(outer)
        end
        $stderr.puts "[RENPY-PY] python block kept running past #{why}; dropped" if fiber.alive?
      end
      drop_live
      gens = @gens
      @gens = []
      @heap.collect(gens, "abandoned")
    end

    # A block dropped without unwinding leaves its frames on Python.live.
    def drop_live
      return if @live_base.nil?
      live = Python.live
      live.pop while live.size > @live_base
      @live_base = nil
    end
  end

  # Where a scene keeps Python values: roots (a callable) gives the store
  # and every value the interpreter holds outside it (shown screens, call
  # arguments, saved label scopes, rollback). survivors are the generators
  # that outlived the block that made them; each collect closes those of
  # them, and of gens, that nothing reaches any more.
  class PyHeap
    attr_reader :survivors

    def initialize(roots)
      @roots = roots
      @survivors = []
    end

    def roots
      [@roots.call, Python.live]
    end

    def collect(gens, why)
      all = gens + @survivors
      return if all.empty?
      @survivors = []
      @survivors = Python.close_unreached(all, roots, why) + @survivors
    end
  end

  # The text of renpy.input or a screen `input`, edited by typed text
  # (RGSS::Input.text) at a caret: "\b" deletes before it, "\n" ends the
  # entry (Shift+Enter breaks a multiline one), other control characters
  # drop, and a character past length, outside allow / in exclude or past
  # the fit! width test (pixel_width) is refused, as Ren'Py's Input does.
  class TextEntry
    KEYS_NOTE = "Left/Right, Home and End move the caret, Delete removes the character after it; no word jumps"

    attr_reader :caret
    # renpy.input's screen= (nil: not given, the game's `input` if any).
    attr_accessor :screen

    def initialize(text, allow, exclude, length, mask = nil, multiline = false)
      @allow = allow.is_a?(String) ? allow : nil
      @exclude = exclude.is_a?(String) ? exclude : ""
      @length = length.is_a?(Integer) && length > 0 ? length : nil
      @mask = mask.is_a?(String) && !mask.empty? ? mask : nil
      @multiline = multiline == true
      @fits = nil
      @chars = []
      @caret = 0
      @done = false
      TextEntry.chars_of(text).each { |c| insert(c) if c != "\n" || @multiline }
    end

    # s cut into UTF-8 characters by bytes: the game's mruby has no
    # MRB_UTF8_STRING, so String#size and each_char count bytes there.
    def self.chars_of(s)
      out = []
      i = 0
      n = s.bytesize
      while i < n
        j = i + 1
        j += 1 while j < n && (s.getbyte(j) & 0xc0) == 0x80
        out.push(s.byteslice(i, j - i))
        i = j
      end
      out
    end

    def text
      @chars.join
    end

    # Replaces the text (cut by the same rules as typing).
    def text=(s)
      @chars = []
      @caret = 0
      TextEntry.chars_of(s).each { |c| insert(c) if c != "\n" || @multiline }
    end

    # What is drawn: the mask in place of each character when there is one.
    def shown
      shown_of(@chars)
    end

    # The drawn text left of the caret, which places it.
    def shown_before
      shown_of(@chars[0, @caret])
    end

    def done?
      @done
    end

    def multiline?
      @multiline
    end

    # nil puts the caret at the end.
    def caret=(i)
      i = @chars.size if i.nil? || i > @chars.size
      @caret = i < 0 ? 0 : i
    end

    # fits: shown text -> true when it is narrow enough. What is already too
    # wide is cut from the end.
    def fit!(fits)
      @fits = fits
      @chars.pop until @chars.empty? || fits.call(shown)
      self.caret = @caret
    end

    # True when typed changed the text or ended the entry.
    def feed(typed, shift = false)
      changed = false
      TextEntry.chars_of(typed).each do |c|
        break if @done
        if c == "\b"
          next if @caret == 0
          @caret -= 1
          @chars.delete_at(@caret)
        elsif (c == "\n" || c == "\r") && !(@multiline && shift)
          @done = true
        else
          next unless insert(c == "\r" ? "\n" : c)
        end
        changed = true
      end
      changed
    end

    # True when the caret or the text changed.
    def key(k)
      was = @caret
      case k
      when :left then self.caret = @caret - 1
      when :right then self.caret = @caret + 1
      when :word_left
        @caret -= 1 while @caret > 0 && separator?(@chars[@caret - 1])
        @caret -= 1 while @caret > 0 && !separator?(@chars[@caret - 1])
      when :word_right
        @caret += 1 while @caret < @chars.size && !separator?(@chars[@caret])
        @caret += 1 while @caret < @chars.size && separator?(@chars[@caret])
      when :home then @caret = 0
      when :end then @caret = @chars.size
      when :delete
        return false if @caret >= @chars.size
        @chars.delete_at(@caret)
        return true
      when :up, :down
        @caret = row_move(k == :up ? -1 : 1) if @multiline
      end
      @caret != was
    end

    private

    def separator?(c)
      c == " " || c == "\n" || c == "\t" || c == "\u3000"
    end

    def shown_of(chars)
      return chars.join if @mask.nil?
      chars.map { |c| c == "\n" ? c : @mask }.join
    end

    # The caret dy rows up or down at its column, clamped to that row.
    def row_move(dy)
      starts = [0]
      @chars.each_with_index { |c, i| starts.push(i + 1) if c == "\n" }
      row = starts.size - 1
      row -= 1 while starts[row] > @caret
      to = row + dy
      return @caret if to < 0 || to >= starts.size
      stop = to + 1 < starts.size ? starts[to + 1] - 1 : @chars.size
      col = starts[to] + @caret - starts[row]
      col > stop ? stop : col
    end

    def insert(c)
      return false unless takes?(c)
      @chars.insert(@caret, c)
      unless @fits.nil? || @fits.call(shown)
        @chars.delete_at(@caret)
        return false
      end
      @caret += 1
      true
    end

    # "\n" only reaches here in a multiline entry.
    def takes?(c)
      return false if !@length.nil? && @chars.size >= @length
      return true if c == "\n"
      return false if c.bytesize == 1 && (c.getbyte(0) < 32 || c.getbyte(0) == 127)
      (@allow.nil? || @allow.include?(c)) && !@exclude.include?(c)
    end
  end

  # A function bound to the instance (or, for a classmethod, the class)
  # that becomes its first argument.
  class PyMethod
    attr_reader :recv, :fn

    def initialize(recv, fn)
      @recv = recv
      @fn = fn
    end
  end

  # super(): attribute lookup past owner (the defining class) in the order of
  # obj's own class, bound to obj.
  class PySuper
    attr_reader :owner, :obj

    def initialize(owner, obj)
      @owner = owner
      @obj = obj
    end

    # The class obj is one of; obj itself in a classmethod.
    def cls
      @obj.is_a?(PyClass) ? @obj : @obj.cls
    end
  end

  # `import random as r`: r's attributes are the dotted builtins of name.
  class PyModule
    attr_reader :name

    def initialize(name)
      @name = name
    end
  end

  # A callable name partial()/curry bound at definition time that this runtime
  # could not resolve (a game-specific transition/factory class). It is stored
  # as the partial's fn so the enclosing definition (a transition list) binds;
  # Python.call_value raises/logs only if the binding is actually invoked, so a
  # headless store that never calls it degrades instead of skipping the whole
  # definition. Carries the original bare name for the log/error message.
  #
  # The same marker also stands for an entire unresolvable DIRECT call
  # (WipeMove(0.5), Wait(0)) captured while evaluating a known transition/
  # displayable argument list: call_text then holds the source-ish text
  # Expr.repr writes so the outer PyRef.transition_call binds and the headless
  # transition runtime degrades it. call_text is nil for a bare lazy binding.
  class PyUnresolved
    attr_reader :name, :call_text

    def initialize(name, call_text = nil)
      @name = name
      @call_text = call_text
    end
  end

  # functools.partial: a callable with bound leading args/kwargs.
  class PyPartial
    attr_reader :fn, :args, :kwargs

    def initialize(fn, args, kwargs = {})
      @fn = fn
      @args = args
      @kwargs = kwargs
    end
  end

  # renpy.curry(fn) is Partial(Partial, fn): the first call binds args into
  # a partial, the second invokes fn. A lazy wrapper so the outer call does
  # not invoke fn early (the SDK keeps Curry "essentially the same as Partial").
  class PyCurry
    attr_reader :fn

    def initialize(fn)
      @fn = fn
    end
  end

  # One function call's names: its locals, then the scope it was defined in
  # (the store, Python's globals, or an enclosing call's Scope). Dotted names
  # (persistent.x) and `global` ones write the store.
  class Scope
    attr_reader :globals, :locals
    attr_accessor :fn, :class_body

    def initialize(locals, globals)
      @locals = locals
      @globals = globals
      @global_names = {}
    end

    def root
      @globals.is_a?(Scope) ? @globals.root : @globals
    end

    def key?(name)
      return root.key?(name) if @global_names[name] == true
      @locals.key?(name) || @globals.key?(name)
    end

    # A `global` name reads the store past any enclosing call's local.
    def [](name)
      return root[name] if @global_names[name] == true
      @locals.key?(name) ? @locals[name] : @globals[name]
    end

    def []=(name, v)
      if @global_names[name] == :nonlocal
        enclosing(name)[name] = v
      elsif @global_names[name]
        root[name] = v
      elsif name.include?(".")
        @globals[name] = v
      else
        @locals[name] = v
      end
    end

    def local?(name)
      @locals.key?(name)
    end

    # `del name`.
    def delete(name)
      return enclosing(name).delete(name) if @global_names[name] == :nonlocal
      return Python.delete_name(root, name) if @global_names[name]
      raise ExprError, "name '#{name}' is not defined" unless @locals.key?(name)
      @locals.delete(name)
    end

    def declare_global(name)
      @global_names[name] = true
    end

    def declare_nonlocal(name)
      enclosing(name)
      @global_names[name] = :nonlocal
    end

    # The nearest enclosing call scope binding name, for `nonlocal`.
    def enclosing(name)
      s = @globals
      while s.is_a?(Scope)
        return s if s.local?(name)
        s = s.globals
      end
      raise ExprError, "SyntaxError: no binding for nonlocal '#{name}' found"
    end
  end

  # Statement-level Python: `python:` / `init python:` block bodies and `$`
  # lines. Runs assignments (= += -= *= /= //= %=, chained) to names,
  # attributes, subscripts, slices and tuples, bare calls, `pass`,
  # if/elif/else, for/while (with else) and break/continue, `def` with
  # return, `class`, try/except/else/finally and raise, `del`, `assert`,
  # `global`, `nonlocal`, `yield`, `with` over a class with __enter__/__exit__, and
  # imports of the modules the subset provides; one-line bodies (`if x: y`)
  # and `;`-joined statements are split first. Any other line (`with` over
  # anything else, an unknown module, a call outside Expr.call) is logged
  # and skipped, with its body.
  module Python
    # A loop stops (logged) past this many passes rather than hang the game.
    MAX_LOOP = 100_000
    # And past this many failing ones in a row.
    MAX_FAILED = 100
    @failures = 0
    # Each Python call nests many Ruby frames; stop well before the VM does.
    MAX_DEPTH = 64
    # A bare `yield` right side; a parenthesized one is an Expr node.
    YIELD_RHS = /\Ayield\b(.*)\z/m
    # Modules whose names Expr already provides: importing one is a no-op.
    MODULES = %w[renpy random store itertools math re datetime os os.path shutil time pygame renpy.uguu renpy.gl2.gl2mesh2].freeze
    # `from renpy.uguu import`: GL's numbers for a shader's GL properties.
    UGUU = { "GL_REPEAT" => 0x2901, "GL_CLAMP_TO_EDGE" => 0x812F, "GL_MIRRORED_REPEAT" => 0x8370 }.freeze
    # The names `from m import` binds, as the builtins "m.name".
    FROM_NAMES = { "random" => %w[randint choice random shuffle uniform randrange sample], "itertools" => %w[islice count],
                   "math" => %w[floor ceil sqrt cos], "datetime" => %w[date datetime timedelta],
                   "shutil" => %w[copy copy2 copyfile move],
                   "re" => %w[compile match search fullmatch sub subn findall finditer split escape],
                   "os.path" => %w[join basename dirname split splitext exists isfile isdir normpath] }.freeze
    IDENT = /\A[A-Za-z_]\w*\z/
    DECORATORS = { "staticmethod" => :static, "classmethod" => :classmethod, "property" => :property }.freeze
    # Builtin exceptions, each to its base: what `except Base` also catches.
    EXC_PARENT = { "BaseException" => nil, "Exception" => "BaseException", "ArithmeticError" => "Exception",
                   "ZeroDivisionError" => "ArithmeticError", "OverflowError" => "ArithmeticError",
                   "LookupError" => "Exception", "KeyError" => "LookupError", "IndexError" => "LookupError",
                   "ValueError" => "Exception", "TypeError" => "Exception", "NameError" => "Exception",
                   "AttributeError" => "Exception", "RuntimeError" => "Exception",
                   "RecursionError" => "RuntimeError", "NotImplementedError" => "RuntimeError",
                   "AssertionError" => "Exception", "StopIteration" => "Exception",
                   # Python's IOError is OSError itself.
                   "IOError" => "Exception", "OSError" => "IOError", "FileNotFoundError" => "OSError",
                   "IsADirectoryError" => "OSError",
                   "GeneratorExit" => "BaseException" }.freeze
    # Which Python exception an evaluation failure is, by its message.
    EXC_MESSAGES = [[/\AFileNotFoundError/, "FileNotFoundError"], [/\AIsADirectoryError/, "IsADirectoryError"],
                    [/\AOSError/, "OSError"], [/\AKeyError/, "KeyError"], [/division by zero/, "ZeroDivisionError"],
                    [/out of range/, "IndexError"], [/is not defined/, "NameError"],
                    [/\AAttributeError/, "AttributeError"], [/recursion depth/, "RecursionError"],
                    [/invalid literal|could not convert|is not in list|empty sequence|empty range|unpack/,
                     "ValueError"]].freeze

    # Runs lines, [indent, text] pairs of one block; returns the names
    # assigned, in order.
    def self.run(lines, store, assigned = [])
      lines = expand_inline(lines)
      begin
        stray(run_block(lines, 0, lines.size, store, assigned))
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        # Nothing should escape a top-level block; if it does, it is logged.
        $stderr.puts "[RENPY-PY] uncaught #{e.message}"
      end
      assigned
    end

    def self.trying?
      !@trying.nil? && @trying > 0
    end

    def self.in_function?
      !@depth.nil? && @depth > 0
    end

    # A skipped lexer operation would pass a partial result to execute.
    def self.parse_statement(parse, lexer, store)
      @parsing_statement = true
      call_value(parse, [lexer], [], store)
    ensure
      @parsing_statement = false
    end

    # A statement's evaluation failure: inside `try` it propagates to the
    # handlers; elsewhere it is logged and the statement skipped.
    def self.failure(e, msg)
      raise e if @parsing_statement || (trying? && !e.is_a?(UnsupportedCall)) || e.is_a?(PyThrown)
      skipped(msg)
    end

    def self.skipped(msg)
      @failures += 1
      $stderr.puts msg
    end

    def self.object?(v)
      v.is_a?(PyInstance) || v.is_a?(PyClass) || v.is_a?(PySuper) || v.is_a?(PyModule) || v.is_a?(PyNative) ||
        v.is_a?(PyFunc) ||
        (v.is_a?(PyRef) && v.character?)
    end

    def self.callable?(v)
      return v.cls.find("__call__")[0] if v.is_a?(PyInstance)
      v.is_a?(PyFunc) || v.is_a?(PyMethod) || v.is_a?(PyClass) || v.is_a?(PyModule) ||
        v.is_a?(PyPartial) || v.is_a?(PyCurry) || v.is_a?(PyRef)
    end

    # [found, result] of obj's dunder method name called with args; found is
    # false for a non-instance or a class without it.
    def self.dunder(obj, name, args)
      return [false, nil] unless obj.is_a?(PyInstance)
      found, f = obj.cls.find(name)
      return [false, nil] unless found && f.is_a?(PyFunc)
      [true, call_value(bind(f, obj, obj.cls), args, [], nil)]
    end

    # A value that repr() writes and Expr.value reads back: what persistent
    # data may hold.
    def self.plain?(v)
      savable?(v, false, [])
    end

    # What Expr.dump writes and Expr.load reads back: plain values and, with
    # objects, instances whose attributes are savable. A cycle only with
    # objects: repr (persistent data) has no __ref__ to close it.
    def self.savable?(v, objects = true, path = [])
      return true if v.nil? || v == true || v == false || v.is_a?(Integer) || v.is_a?(Float) || v.is_a?(String)
      return objects && v.savable? if v.is_a?(PyRef)
      return false unless v.is_a?(Array) || v.is_a?(Hash) || (objects && v.is_a?(PyInstance))
      return objects if path.any? { |p| p.equal?(v) }
      path.push(v)
      ok = true
      if v.is_a?(Array)
        v.each { |e| ok &&= savable?(e, objects, path) }
      else
        (v.is_a?(Hash) ? v : v.attrs).each { |k, e| ok &&= savable?(k, objects, path) && savable?(e, objects, path) }
      end
      path.pop
      ok
    end

    # A deep copy for rollback: lists, dicts and instances are copied (one
    # copy per original, via memo, so shared references stay shared within
    # a snapshot); scalars, functions, classes and modules are kept. With
    # store (restoring), an instance takes the store's class of its name and
    # a module-level function the store as its globals, since a rollback
    # rebuilds the store and the init-time classes.
    def self.snapshot(v, memo, store = nil)
      if v.is_a?(Array) || v.is_a?(Hash) || v.is_a?(PyInstance) || (v.is_a?(PyFunc) && !store.nil?)
        id = v.object_id
        return memo[id] if memo.key?(id)
      end
      if v.is_a?(Array)
        out = []
        memo[id] = out
        v.each { |e| out.push(snapshot(e, memo, store)) }
        out
      elsif v.is_a?(Hash)
        out = {}
        memo[id] = out
        v.each { |k, e| out[snapshot(k, memo, store)] = snapshot(e, memo, store) }
        out
      elsif module?(v) then v
      elsif v.is_a?(PyInstance)
        cls = v.cls
        cls = store[cls.name] if !store.nil? && store[cls.name].is_a?(PyClass) && store[cls.name].name == cls.name
        out = PyInstance.new(cls)
        memo[id] = out
        v.attrs.each { |k, e| out.attrs[k] = snapshot(e, memo, store) }
        out
      elsif v.is_a?(PyFunc) && !store.nil? && v.closure.is_a?(Hash) && !v.closure.equal?(store) &&
            !v.closure.key?("__name__")
        memo[id] = rebind(v, store)
      else
        v
      end
    end

    def self.rebind(f, closure)
      g = PyFunc.new(f.name, f.params, f.defaults, f.body, f.builtin)
      g.star = f.star
      g.dstar = f.dstar
      g.expr = f.expr
      g.owner = f.owner
      g.kind = f.kind
      g.setter = f.setter
      g.generator = f.generator
      g.closure = closure
      g
    end

    # A builtin exception's class: one per name, the value `ValueError`
    # reads as and the class of its instances.
    def self.exc_class(name)
      @exc_classes = {} if @exc_classes.nil?
      @exc_classes[name] = PyClass.new(name, [], {}, name) unless @exc_classes.key?(name)
      @exc_classes[name]
    end

    # A builtin exception's instance, so `except E as e` gives e.args.
    def self.exc_object(name, args)
      obj = PyInstance.new(exc_class(name))
      obj.attrs["args"] = args
      obj
    end

    def self.getattr(v, attr)
      return PyLib.getattr(v, attr) if v.is_a?(PyNative)
      if v.is_a?(PyInstance)
        return v.attrs[attr] if v.attrs.key?(attr)
        return v.cls if attr == "__class__"
        return v.attrs if attr == "__dict__"
        found, x = v.cls.find(attr)
        return bind(x, v, v.cls) if found
      elsif v.is_a?(PyClass)
        return v.name if attr == "__name__"
        return v.mro if attr == "__mro__"
        return v.bases if attr == "__bases__"
        found, x = v.find(attr)
        return x.is_a?(PyFunc) && x.kind == :classmethod ? PyMethod.new(v, x) : x if found
      elsif v.is_a?(PySuper)
        found, x = v.cls.find(attr, v.owner)
        return bind(x, v.obj, v.cls) if found
        return PyMethod.new(v.obj, PyFunc.new("__init__", [], {}, [], "object.__init__")) if attr == "__init__"
      elsif v.is_a?(PyModule)
        return PyModule.new("#{v.name}.#{attr}") unless v.name == "store" && !PyRef.store.nil?
        return PyRef.store if attr == "__dict__"
        return PyRef.store[attr] if PyRef.store.key?(attr)
      elsif v.is_a?(PyFunc)
        return v.name if attr == "__name__"
        if v.builtin == "datetime.date" || v.builtin == "datetime.datetime"
          method = "#{v.builtin}.#{attr}"
          return PyFunc.new(attr, [], {}, [], method) if PyLib.call?(method)
        end
      elsif v.is_a?(PyRef) && v.character?
        found, x = v.attr(attr)
        return x if found
      end
      raise ExprError, "AttributeError: '#{Expr.type_name(v)}' object has no attribute '#{attr}'"
    end

    # A class attribute read through an instance: functions become bound
    # methods unless a decorator says otherwise.
    def self.bind(x, obj, cls)
      return PyMethod.new(obj, x) if x.is_a?(PyFunc) && x.builtin.to_s.start_with?("<renpy.Displayable>")
      return x unless x.is_a?(PyFunc) && x.builtin.nil?
      return x if x.kind == :static
      return PyMethod.new(cls, x) if x.kind == :classmethod
      return invoke(x, [obj], [], nil) if x.kind == :property
      PyMethod.new(obj, x)
    end

    def self.setattr(v, attr, x)
      if v.is_a?(PyInstance)
        found, prop = v.cls.find(attr)
        if found && prop.is_a?(PyFunc) && prop.kind == :property
          raise ExprError, "AttributeError: can't set attribute '#{attr}'" if prop.setter.nil?
          invoke(prop.setter, [v, x], [], nil)
          return
        end
        v.attrs[attr] = x
      elsif v.is_a?(PyClass)
        v.ns[attr] = x
      elsif v.is_a?(PyNative)
        PyLib.setattr(v, attr, x)
      else
        raise ExprError, "AttributeError: '#{Expr.type_name(v)}' object attribute '#{attr}' is read-only"
      end
    end

    def self.call_value(f, args, kwargs, store)
      if f.is_a?(PyUnresolved)
        # The binding stored a name that could not resolve at definition time.
        # It only reaches here if the partial/curry is actually invoked; log
        # with the original NameError and raise rather than silently running.
        # The headless transition/statement runtime rescues this narrowly and
        # degrades (dissolve/skip); it does not run these game-specific sound
        # or ATL transitions, so definition-time binding is the win.
        msg = "name '#{f.name}' is not defined"
        $stderr.puts "[RENPY] partial/curry invoked with unresolved callable: #{msg}"
        raise ExprError, msg
      end
      return invoke(f, args, kwargs, store) if f.is_a?(PyFunc)
      return invoke(f.fn, [f.recv] + args, kwargs, store) if f.is_a?(PyMethod)
      return call_value(f.fn, f.args + args, kwargs, store) if f.is_a?(PyPartial)
      return PyPartial.new(f.fn, args, kwargs) if f.is_a?(PyCurry)
      return instantiate(f, args, kwargs, store) if f.is_a?(PyClass)
      return Expr.builtin(f.name, args, store, kwargs) if f.is_a?(PyModule)
      return say_call(f, args, kwargs, store) if f.is_a?(PyRef) && f.character?
      return PyLib.transition_object(f, args, kwargs) if f.is_a?(PyRef)
      return call_value(getattr(f, "__call__"), args, kwargs, store) if callable?(f)
      raise ExprError, "'#{Expr.type_name(f)}' object is not callable"
    end

    # e("Hello"): the task's say shows the line and the block waits on it,
    # as on renpy.say; None after.
    def self.say_call(ch, args, kwargs, store)
      say = @task.nil? ? nil : @task.say
      raise UnsupportedCall, "#{ch.src}(...) needs a python block that can wait" if say.nil?
      run_hooked("#{ch.src}(...)", say.call(ch, args, kwargs, store))
      nil
    end

    def self.instantiate(cls, args, kwargs, store)
      obj = PyInstance.new(cls)
      found, init = cls.find("__init__")
      if found
        call_value(bind(init, obj, cls), args, kwargs, store)
      elsif !cls.exc_names.nil?
        raise ExprError, "#{cls.name}() takes no keyword arguments" unless kwargs.empty?
        obj.attrs["args"] = args
      elsif !args.empty? || !kwargs.empty?
        raise ExprError, "#{cls.name}() takes no arguments"
      end
      obj
    end

    # super() inside a method: the nearest call scope whose function a class
    # body defined.
    def self.super_of(store)
      s = store
      s = s.globals while s.is_a?(Scope) && (s.fn.nil? || s.fn.owner.nil?)
      raise ExprError, "RuntimeError: super(): no arguments" unless s.is_a?(Scope) && !s.fn.params.empty?
      PySuper.new(s.fn.owner, s[s.fn.params[0]])
    end

    # __str__ / __repr__ of an instance, or nil when its class has none or
    # it fails (logged): repr() is called from saves and logs that must not
    # raise.
    def self.dunder_str(obj, name)
      found, f = obj.cls.find(name)
      return nil unless found && f.is_a?(PyFunc)
      s = invoke(f, [obj], [], nil)
      raise ExprError, "#{name} returned #{Expr.type_name(s)}, not str" unless s.is_a?(String)
      s
    rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
      $stderr.puts "[RENPY] expr: #{e.message}: #{obj.cls.name}.#{name}"
      nil
    end

    def self.make_lambda(node, store)
      defaults = {}
      node[2].each { |pname, d| defaults[pname] = Expr.evaluate(d, store) }
      f = PyFunc.new("<lambda>", node[1], defaults, [])
      f.star = node[3]
      f.dstar = node[4]
      f.expr = node[5]
      f.closure = store
      f
    end

    def self.exc_chain(name)
      out = []
      until name.nil?
        out.push(name)
        name = EXC_PARENT[name]
      end
      out
    end

    def self.exc_names(e)
      return e.names if e.is_a?(PyException)
      EXC_MESSAGES.each { |re, name| return exc_chain(name) if e.message.match?(re) }
      exc_chain("TypeError")
    end

    # e as a PyException carrying an exception instance: an evaluation
    # failure's message becomes the instance's args.
    def self.as_exception(e)
      return e if e.is_a?(PyException) && !e.value.nil?
      names = exc_names(e)
      msg = e.is_a?(PyException) ? e.msg : exc_value(e)
      PyException.new(names, msg, exc_object(names[0], msg.empty? ? [] : [msg]))
    end

    # What `except ... as e` binds (an exception instance once as_exception
    # made it one; str(e) shows its message), else the message text.
    def self.exc_value(e)
      if e.is_a?(PyException)
        return e.value.nil? ? e.msg : e.value
      end
      m = e.message.match(/\A[A-Z]\w*Error: (.*)\z/m)
      m.nil? ? e.message : m[1]
    end

    # Signals are [:return, v], [:break] and [:continue]; one reaching the
    # top of a block or function body had nothing to stop.
    def self.stray(sig)
      return if sig.nil?
      $stderr.puts "[RENPY-PY] skipped: '#{sig[0]}' outside #{sig[0] == :return ? 'function' : 'loop'}"
    end

    def self.body_end(lines, i, to)
      j = i + 1
      j += 1 while j < to && lines[j][0] > lines[i][0]
      j
    end

    # Runs lines[from...to]; returns the signal that cut it short, or nil.
    def self.run_block(lines, from, to, store, assigned)
      i = from
      deco = nil
      while i < to
        code = strip_comment(lines[i][1])
        j = body_end(lines, i, to)
        sig = nil
        s0 = gen_serial
        if (m = code.match(/\Aif\s+(.+?)\s*:\s*\z/m))
          i, sig = run_if(lines, i, j, to, m[1], store, assigned)
          end_statement(s0, store, sig)
          return sig unless sig.nil?
          next
        end
        if code.match?(/\Atry\s*:\s*\z/)
          i, sig = run_try(lines, i, j, to, store, assigned)
          end_statement(s0, store, sig)
          return sig unless sig.nil?
          next
        end
        if (m = code.match(/\A@([A-Za-z_][\w.]*)\s*\z/))
          deco = m[1]
          i = j
          next
        end
        if (m = code.match(/\Adef\s+([A-Za-z_]\w*)\s*\((.*)\)\s*(->.*)?:\s*\z/m))
          define(m[1], m[2], lines[(i + 1)...j], code, store, assigned, deco)
        elsif (m = code.match(/\Aclass\s+([A-Za-z_]\w*)\s*(\((.*)\))?\s*:\s*\z/m))
          define_class(m[1], m[3].to_s.strip, lines[(i + 1)...j], code, store, assigned)
        elsif (m = code.match(/\Afor\s+(.+?)\s+in\s+(.+?)\s*:\s*\z/m))
          sig, broke = run_for(m[1], m[2], lines, i, j, code, store, assigned)
          j, sig = loop_else(lines, i, j, to, broke, sig, store, assigned)
        elsif (m = code.match(/\Awhile\s+(.+?)\s*:\s*\z/m))
          sig, broke = run_while(m[1], lines, i, j, store, assigned)
          j, sig = loop_else(lines, i, j, to, broke, sig, store, assigned)
        elsif (m = code.match(/\Awith\s+(.+?)\s*:\s*\z/m))
          items = split_top(m[1]).map { |s| split_as(s.strip) }
          sig = run_with(items, 0, lines, i, j, code, store, assigned)
        elsif code.end_with?(":")
          $stderr.puts "[RENPY-PY] skipped: #{code}"
        elsif !code.empty?
          sig = run_simple(code, store, assigned)
        end
        $stderr.puts "[RENPY-PY] skipped: decorator @#{deco} on #{code}" unless deco.nil? || code.start_with?("def")
        deco = nil
        end_statement(s0, store, sig)
        return sig unless sig.nil?
        i = j
      end
      nil
    end

    # The if/elif/else chain at i (first body ending at j); returns the
    # index past the chain and the signal its taken branch raised.
    def self.run_if(lines, i, j, to, cond, store, assigned)
      taken = false
      k = i
      while true
        if !taken && (cond.nil? || condition(cond, store))
          taken = true
          sig = run_block(lines, k + 1, j, store, assigned)
          return [j, sig] unless sig.nil?
        end
        k = j
        return [k, nil] unless k < to && lines[k][0] == lines[i][0]
        code = strip_comment(lines[k][1])
        if (m = code.match(/\Aelif\s+(.+?)\s*:\s*\z/m))
          cond = m[1]
        elsif code.match?(/\Aelse\s*:\s*\z/)
          cond = nil
        else
          return [k, nil]
        end
        j = body_end(lines, k, to)
      end
    end

    # An if/while test; what it made and dropped closes before the body runs.
    def self.condition(cond, store)
      s0 = gen_serial
      ok = Expr.truthy?(Expr.value(cond, store))
      end_statement(s0, store, nil)
      ok
    end

    # The `else:` at a loop's indent right after its body (ending at j) runs
    # when the loop ended without break; returns [index past it, signal].
    def self.loop_else(lines, i, j, to, broke, sig, store, assigned)
      return [j, sig] unless j < to && lines[j][0] == lines[i][0] && strip_comment(lines[j][1]).match?(/\Aelse\s*:\s*\z/)
      e = body_end(lines, j, to)
      sig = run_block(lines, j + 1, e, store, assigned) if sig.nil? && !broke
      [e, sig]
    end

    # try at i (body ending at j) with its except/else/finally clauses;
    # returns the index past them and the signal that cut the block short.
    # An exception no clause takes propagates from a function or an outer
    # try, and is logged at the top level.
    def self.run_try(lines, i, j, to, store, assigned)
      handlers = []
      els = nil
      fin = nil
      k = j
      while k < to && lines[k][0] == lines[i][0]
        code = strip_comment(lines[k][1])
        e = body_end(lines, k, to)
        if (m = code.match(/\Aexcept\b(.*):\s*\z/m)) && els.nil? && fin.nil?
          handlers.push([m[1].strip, k, e])
        elsif code.match?(/\Aelse\s*:\s*\z/) && !handlers.empty? && els.nil? && fin.nil?
          els = [k, e]
        elsif code.match?(/\Afinally\s*:\s*\z/) && fin.nil?
          fin = [k, e]
        else
          break
        end
        k = e
      end
      err = nil
      sig = nil
      # An abandoned task's unwinding (TaskAbort): no handler takes it, the
      # finally still runs.
      abort = nil
      s0 = gen_serial
      @trying = (@trying || 0) + 1
      begin
        sig = run_block(lines, i + 1, j, store, assigned)
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        err = e
      rescue TaskAbort => e
        abort = e
      ensure
        @trying -= 1
      end
      pending = nil
      begin
        if !abort.nil?
          nil
        elsif !err.nil?
          pending = err
          names = exc_names(err)
          handlers.each do |spec, hk, he|
            var = nil
            if (m = spec.match(/\A(.*?)\s+as\s+([A-Za-z_]\w*)\z/m))
              spec = m[1]
              var = m[2]
            end
            types = spec.gsub("(", "").gsub(")", "").split(",").map { |t| t.strip }
            next unless spec.empty? || types.any? { |t| names.include?(t) }
            err = as_exception(err)
            $stderr.puts "[RENPY-PY] except #{names[0]}: #{err.msg}"
            # The raising statement's temporaries went as it unwound; the
            # traceback keeps the frames' until the handler is done.
            close_temps(s0, store, true)
            pending = nil
            unless var.nil?
              store[var] = exc_value(err)
              assigned.push(var)
            end
            @handling = [] if @handling.nil?
            @handling.push(err)
            begin
              sig = run_block(lines, hk + 1, he, store, assigned)
            ensure
              @handling.pop
            end
            end_statement(s0, store, sig)
            break
          end
        elsif sig.nil? && !els.nil?
          sig = run_block(lines, els[0] + 1, els[1], store, assigned)
        end
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        pending = e
      rescue TaskAbort => e
        abort = e
      end
      unless fin.nil?
        fsig = run_block(lines, fin[0] + 1, fin[1], store, assigned)
        raise abort unless abort.nil?
        # A return/break in finally discards the exception, as in Python.
        unless fsig.nil?
          sig = fsig
          pending = nil
        end
      end
      raise abort unless abort.nil?
      unless pending.nil?
        raise pending if trying? || in_function?
        $stderr.puts "[RENPY-PY] uncaught #{pending.message}"
      end
      [k, sig]
    end

    # Defaults are evaluated once, here, as Python does.
    def self.define(name, params_src, body, code, store, assigned, deco = nil)
      params = []
      defaults = {}
      star = nil
      dstar = nil
      begin
        split_top(params_src).each do |p|
          p = p.strip
          next if p.empty?
          if p.start_with?("**")
            dstar = p[2..].strip
            raise ExprError, "parameter #{p} not supported" unless dstar.match?(IDENT)
            next
          end
          if p.start_with?("*")
            star = p[1..].strip
            raise ExprError, "parameter #{p} not supported" unless star.match?(IDENT)
            next
          end
          pname, dflt = p.split("=", 2)
          pname = pname.strip
          raise ExprError, "parameter #{p} not supported" unless pname.match?(IDENT)
          params.push(pname)
          defaults[pname] = Expr.evaluate(Expr.new(dflt).parse, store) unless dflt.nil?
        end
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        skipped("[RENPY-PY] skipped: #{code} (#{e.message})")
        return
      end
      f = PyFunc.new(name, params, defaults, body)
      f.star = star
      f.dstar = dstar
      f.generator = yields?(body)
      # Methods see the module's names, not the class body's, as in Python.
      f.closure = store.is_a?(Scope) && store.class_body ? store.globals : store
      unless deco.nil?
        m = deco.match(/\A(\w+)\.setter\z/)
        prop = m.nil? || !store.key?(m[1]) ? nil : store[m[1]]
        if prop.is_a?(PyFunc) && prop.kind == :property
          prop.setter = f
          store[name] = prop
          assigned.push(name)
          return
        end
        f.kind = DECORATORS[deco]
        $stderr.puts "[RENPY-PY] skipped: decorator @#{deco} (not supported); #{name} left undecorated" if f.kind.nil? && deco != "gui.variant"
      end
      store[name] = f
      assigned.push(name)
      # gui.variant runs the function at once when its name is a variant
      # of this platform (small, touch, ... are not).
      call_value(f, [], [], store) if deco == "gui.variant" && Renpy.gui_call("renpy.variant", [name], store)
    end

    # Whether a def body yields, its nested defs and classes aside.
    def self.yields?(body)
      skip = nil
      body.each do |indent, text|
        next if !skip.nil? && indent > skip
        skip = nil
        code = strip_comment(text)
        if code.match?(/\A(def|class)\b/)
          skip = indent
          next
        end
        return true if code.match?(/\Ayield\b/) || code_only(code).match?(/\(\s*yield\b/)
        parts = split_assign(code)
        return true if !parts.nil? && parts[2].match?(YIELD_RHS)
      end
      false
    end

    # `yield v` / `yield from it` in a running generator: suspends its
    # Fiber (gen_yield). Returns [ok, value]: what a send() handed the
    # yield, or `yield from`'s result (the inner generator's return value).
    def self.run_yield(code, src, store)
      unless current_gen.is_a?(PyGen)
        $stderr.puts "[RENPY-PY] skipped: #{code} ('yield' outside function)"
        return [false, nil]
      end
      src = src.strip
      m = src.match(/\Afrom\b\s*(.+)\z/m)
      begin
        if m.nil?
          s0 = gen_serial
          v = src.empty? ? nil : Expr.evaluate(Expr.new(tuple_src(src)).parse, store)
          # The value's temporaries go before the generator pauses.
          end_statement(s0, [store, v], nil)
          return [true, yield_value(v)]
        end
        [true, yield_from(Expr.evaluate(Expr.new(tuple_src(m[1])).parse, store))]
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        failure(e, "[RENPY] expr: #{e.message}: #{code}")
        [false, nil]
      end
    end

    def self.current_gen
      @yields.nil? ? nil : @yields[-1]
    end

    # A yield's value: what send() handed in (None under next()); what
    # close() / throw() handed in is raised here instead.
    def self.yield_value(v)
      got = gen_yield(v)
      raise got.exc if got.is_a?(GenThrow)
      got
    end

    # `yield from v`: its values and send()s pass through, a throw() or
    # close() reaches an inner generator; returns that generator's return
    # value.
    def self.yield_from(v)
      it = Expr.make_iter(v)
      sent = nil
      while true
        if !sent.is_a?(GenThrow)
          ok, x = it.is_a?(PyGen) ? it.advance(sent) : Expr.pull(it)
        elsif !it.is_a?(PyGen)
          raise sent.exc
        elsif sent.exc.names[0] == "GeneratorExit"
          close_gen(it)
          raise sent.exc
        else
          begin
            ok, x = resume_gen(it, sent)
          rescue PyException => e
            # Out of the inner generator it is raised at this yield in turn.
            raise thrown(e)
          end
        end
        return it.is_a?(PyGen) ? it.retval : nil unless ok
        sent = gen_yield(x)
      end
    end

    # Hands v to the generator's consumer and waits to be resumed; returns
    # what it was resumed with (a send()'s value, nil under next(), or a
    # GenThrow). The generator's own try depth and active exceptions stay
    # with it while it is paused (resume_gen).
    def self.gen_yield(v)
      gen = current_gen
      raise ExprError, "SyntaxError: 'yield' outside function" unless gen.is_a?(PyGen)
      gen.own_trying = (@trying || 0) - gen.base_trying
      gen.own_handling = @handling
      Fiber.yield([:yield, v])
    end

    # Runs gen to its next yield: [true, value], or [false, nil] once its
    # body has returned (its value in gen.retval). sent is a send()'s value
    # or a GenThrow, raised at the paused yield. The interpreter's state
    # (call depth, try depth, handled exceptions) is the generator's while it
    # runs and the caller's again after; the wait hook stays the caller's,
    # so a wait in the body (run_hooked) passes up to the PyTask.
    def self.resume_gen(gen, sent)
      if gen.done || (gen.fiber.nil? && sent.is_a?(GenThrow))
        gen.done = true
        gen.retval = nil
        raise plain(sent.exc) if sent.is_a?(GenThrow)
        return [false, nil]
      end
      raise ExprError, "ValueError: generator already executing" if gen.running
      if gen.fiber.nil?
        raise ExprError, "TypeError: can't send non-None value to a just-started generator" unless sent.nil?
        body = gen.body
        gen.fiber = Fiber.new { [:return, body.call] }
      end
      outer = state
      raise ExprError, "maximum recursion depth exceeded in #{gen.name}()" if (outer[0] || 0) >= MAX_DEPTH
      gen.base_trying = outer[2] || 0
      restore_state([(outer[0] || 0) + 1, [gen], gen.base_trying + gen.own_trying, gen.own_handling, outer[4]])
      gen.running = true
      r = nil
      live.push(gen.scope)
      begin
        r = gen.fiber.resume(sent)
        r = gen.fiber.resume(forward_wait(gen)) while r == :wait
      rescue PyThrown => e
        raise plain(e)
      ensure
        live.pop
        gen.running = false
        gen.done = true unless gen.fiber.alive?
        restore_state(outer)
      end
      return [true, r[1]] if r[0] == :yield
      gen.retval = r[1]
      [false, nil]
    end

    # A wait the generator's body paused at: this Fiber pauses in turn,
    # out to the PyTask, and hands back what the task was resumed with.
    def self.forward_wait(gen)
      saved = state
      begin
        Fiber.yield(:wait)
      rescue FiberError => e
        $stderr.puts "[RENPY-PY] #{gen.name}(): cannot wait here (#{e.message}); the generator runs on"
        nil
      ensure
        restore_state(saved)
      end
    end

    # gen.close(): GeneratorExit at the paused yield, so its finally blocks
    # run; a generator that yields again instead is a RuntimeError.
    def self.close_gen(gen)
      if gen.fiber.nil? || gen.done
        gen.done = true
        return nil
      end
      r = nil
      begin
        r = resume_gen(gen, GenThrow.new(thrown(builtin_exception("GeneratorExit"))))
      rescue PyException => e
        return nil if e.names[0] == "GeneratorExit"
        raise e
      end
      raise builtin_exception("RuntimeError", "generator ignored GeneratorExit") if r[0]
      nil
    end

    # A new generator belongs to the innermost frame running: a generator
    # (its children), a function call (invoke's frame list), else the
    # running task's block; outside a task, to none.
    def self.track_gen(gen)
      list = gen_owner
      return if list.nil?
      # Finished ones are dropped as they pile up, so a long loop holds few.
      if list.size >= 64
        live = list.reject { |g| g.done && g.children.empty? }
        list.clear
        list.concat(live)
      end
      list.push(gen)
    end

    def self.gen_owner
      return nil if @task.nil?
      k = @yields.nil? ? 0 : @yields.size
      while k > 0
        k -= 1
        o = @yields[k]
        return o if o.is_a?(Array)
        return o.children if o.is_a?(PyGen)
      end
      @task.gens
    end

    # A function call's frame ends with gens made in it. On a return, the
    # ones nothing in roots reaches are closed, as CPython frees the frame's
    # locals; the rest pass to the enclosing frame. Unwinding (roots nil),
    # the traceback keeps the frame (its locals: scope), so they pass on,
    # traced, ahead of the enclosing frame's: CPython frees the innermost
    # frame first. Only a Python exception's unwinding (scope given) drops
    # the raising statement's temporaries on the way.
    def self.end_frame(gens, roots, scope = nil)
      if roots.nil?
        gens = close_unreached(gens, [scope, live_roots], nil) unless scope.nil?
        gens.each { |g| g.traced = true }
        dest = gen_owner
        dest.replace(gens + dest) unless dest.nil?
        return
      end
      kept = close_unreached(gens, [roots, live_roots], nil)
      dest = gen_owner
      dest.concat(kept) unless dest.nil?
    end

    def self.next_gen_serial
      @gen_serial = gen_serial + 1
    end

    def self.gen_serial
      @gen_serial || 0
    end

    # What the running Python holds besides the frame being checked: every
    # active call's arguments and locals, the running generators' frames
    # and the iterators for loops are pulling (pushed and popped as they
    # start and end, across tasks and generators).
    def self.live
      @live = [] if @live.nil?
      @live
    end

    def self.live_roots
      [live, @task.nil? ? nil : @task.heap.roots]
    end

    # A statement ended (sig: its signal): the generators made in it that
    # nothing holds are closed now, as CPython drops temporaries, except on
    # a return, whose frame's end does it with the value returned.
    def self.end_statement(s0, store, sig)
      return if gen_serial == s0 || @task.nil?
      return if !sig.nil? && sig[0] == :return
      close_temps(s0, store)
    end

    # Closes the running frame's generators made since serial s0 (untraced
    # only: not those a traceback holds) that neither store (the frame's
    # scope) nor live_roots reaches; the rest stay where they were.
    def self.close_temps(s0, store, untraced = false)
      list = gen_owner
      return if list.nil?
      cands = list.select { |g| g.serial > s0 && !(untraced && g.traced) }
      return if cands.empty?
      ids = {}
      cands.each { |g| ids[g.object_id] = true }
      before = list.dup
      # Out of the list while reached for: a running generator's children
      # would otherwise count as held.
      list.reject! { |g| ids[g.object_id] }
      kept = close_unreached(cands, [store, live_roots], nil)
      held = {}
      kept.each do |g|
        held[g.object_id] = true
        g.traced = false
      end
      was = {}
      before.each { |g| was[g.object_id] = true }
      list.replace(before.select { |g| !ids[g.object_id] || held[g.object_id] } + kept.reject { |g| was[g.object_id] })
    end

    # The generators of gens, and those they made, that no value reachable
    # from roots holds, closed as CPython collects them: GeneratorExit at
    # the paused yield runs their finally blocks; then they are released.
    # why (logged) closes them outside any task, so a wait there is logged,
    # not taken; nil closes them in the running frame. Returns the reached
    # ones still to be tracked.
    def self.close_unreached(gens, roots, why)
      seen = {}
      reach(roots, seen)
      visited = {}
      kept = []
      todo = gens.dup
      i = 0
      while i < todo.size
        g = todo[i]
        i += 1
        next if visited[g.object_id]
        visited[g.object_id] = true
        if seen[g.object_id]
          # A finished generator's frame is gone; what it made stands alone.
          if g.done
            todo.concat(g.children)
            g.children.clear
          else
            kept.push(g)
          end
          next
        end
        seen[g.object_id] = true
        todo.concat(g.children)
        close_dropped(g, why) unless g.done || g.fiber.nil?
        g.release
      end
      kept
    end

    def self.close_dropped(g, why)
      saved = state
      unless why.nil?
        $stderr.puts "[RENPY-PY] closing #{why} generator #{g.name}()"
        restore_state([nil, nil, nil, nil, nil])
      end
      begin
        close_gen(g)
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        $stderr.puts "[RENPY-PY] closing #{g.name}(): #{e.message}"
      ensure
        restore_state(saved)
      end
    end

    # Marks in seen every list, dict, object, scope, iterator and generator
    # v reaches. A finished generator holds nothing: its frame is gone.
    def self.reach(v, seen)
      stack = [v]
      until stack.empty?
        x = stack.pop
        next unless x.is_a?(Array) || x.is_a?(Hash) || x.is_a?(PyInstance) || x.is_a?(PyIter) ||
                    x.is_a?(Scope) || x.is_a?(PyFunc) || x.is_a?(PyMethod) || x.is_a?(PyClass) || x.is_a?(PySuper)
        next if seen[x.object_id]
        seen[x.object_id] = true
        if x.is_a?(Array)
          stack.concat(x)
        elsif x.is_a?(Hash)
          x.each do |k, e|
            stack.push(k)
            stack.push(e)
          end
        elsif x.is_a?(PyInstance)
          stack.push(x.attrs)
        elsif x.is_a?(PyGen)
          unless x.done
            stack.push(x.scope)
            stack.concat(x.children)
          end
        elsif x.is_a?(PyIter)
          stack.push(x.items) unless x.items.nil?
          stack.concat(x.holds)
        elsif x.is_a?(Scope)
          stack.push(x.locals)
          stack.push(x.globals)
        elsif x.is_a?(PyFunc)
          stack.push(x.closure)
          stack.push(x.defaults)
        elsif x.is_a?(PyMethod)
          stack.push(x.recv)
          stack.push(x.fn)
        elsif x.is_a?(PySuper)
          stack.push(x.obj)
        else
          stack.push(x.ns)
        end
      end
    end

    # gen.throw(exc): exc raised at the paused yield; the next value the
    # generator yields, StopIteration when it returns instead.
    def self.throw_gen(gen, exc)
      ok, v = resume_gen(gen, GenThrow.new(thrown(exc)))
      return v if ok
      raise Expr.stop_iteration(gen.retval)
    end

    def self.builtin_exception(name, msg = "")
      PyException.new(exc_chain(name), msg, exc_object(name, msg.empty? ? [] : [msg]))
    end

    def self.thrown(e)
      e.is_a?(PyThrown) ? e : PyThrown.new(e.names, e.msg, e.value)
    end

    # Out of the generator, a thrown exception is an ordinary one again.
    def self.plain(e)
      e.is_a?(PyThrown) ? PyException.new(e.names, e.msg, e.value) : e
    end

    # The interpreter's dynamic state, swapped at every Fiber switch.
    def self.state
      [@depth, @yields, @trying, @handling, @task]
    end

    def self.restore_state(s)
      @depth, @yields, @trying, @handling, @task = s
    end

    # The running PyTask, whose hook claims the waiting calls; nil outside one.
    def self.task
      @task
    end

    # Pauses the running PyTask until it is resumed; false (logged) where it
    # cannot wait.
    def self.wait_task(code)
      saved = state
      begin
        got = Fiber.yield(:wait)
        raise got if got.is_a?(TaskAbort)
        true
      rescue FiberError => e
        $stderr.puts "[RENPY-PY] #{code}: cannot wait here (#{e.message}); the block runs on"
        false
      ensure
        restore_state(saved)
      end
    end

    # A statement the wait hook claimed (renpy.pause, renpy.say, ...): hook
    # runs it, and when it waits for the player the PyTask's Fiber pauses
    # here, at any depth of if/for/while/def, until the task is resumed.
    # Returns what the task was resumed with, or idle when it did not wait.
    def self.run_hooked(code, hook, idle = nil)
      return idle unless hook.call
      saved = state
      begin
        got = Fiber.yield(:wait)
        raise got if got.is_a?(TaskAbort)
        got
      rescue FiberError => e
        $stderr.puts "[RENPY-PY] #{code}: cannot wait here (#{e.message}); the block runs on"
        idle
      ensure
        restore_state(saved)
      end
    end

    # A waiting call inside an expression (`x = renpy.pause(1)`): [result],
    # or nil when the hook does not claim it. The hook reads argument
    # source against scope: a name or literal stays as written (a speaker,
    # a transition); anything else is evaluated into a scratch local.
    def self.hooked_call(node, store)
      binds = []
      parts = []
      node[2].each do |a|
        return nil if a[0] == :star
        parts.push(hook_arg(a, binds))
      end
      node[3].each do |k, a|
        return nil if k.nil?
        parts.push("#{k}=#{hook_arg(a, binds)}")
      end
      text = "#{node[1]}(#{parts.join(', ')})"
      locals = {}
      hook = @task.hook.call(text, binds.empty? ? store : Scope.new(locals, store))
      return nil if hook.nil?
      binds.each { |n, a| locals[n] = Expr.evaluate(a, store) }
      # renpy.pause is True only when the player ended it.
      [run_hooked(text, hook, node[1] == "renpy.pause" ? false : nil)]
    end

    # A hooked call made through a value (Function(renpy.jump, "x")): its
    # arguments go to the hook as scratch locals.
    def self.hook_value(name, args, kwargs, store)
      locals = {}
      text = StdLib.call_source(name, args, kwargs, locals)
      hook = @task.nil? ? nil : @task.hook.call(text, Scope.new(locals, store))
      raise UnsupportedCall, "call to #{name}() not supported here" if hook.nil?
      run_hooked(text, hook, name == "renpy.pause" ? false : nil)
    end

    def self.hook_arg(a, binds)
      return a[1] if a[0] == :name
      v = a[1]
      return Expr.repr(v) if a[0] == :lit && (v.is_a?(String) || v.is_a?(Numeric) || v.nil? || v == true || v == false)
      n = "_renpy_arg#{binds.size}"
      binds.push([n, a])
      n
    end

    # `class Name(Base, ...):` runs its body into the class namespace.
    # `object` is no base at all; a single builtin exception is its exc_base.
    def self.define_class(name, src, body, code, store, assigned)
      bases = []
      exc_base = nil
      if EXC_PARENT.key?(src)
        exc_base = src
      elsif !src.empty?
        begin
          split_top(src).each do |b|
            base = Expr.evaluate(Expr.new(b).parse, store)
            raise ExprError, "base #{b} is not a class" unless base.is_a?(PyClass)
            bases.push(base) unless base.equal?(PyLib.object_class)
          end
          # An order the bases cannot have is refused before the body runs.
          PyClass.new(name, bases, {}, nil)
        rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
          failure(e, "[RENPY-PY] skipped: #{code} (#{e.message})")
          return
        end
      end
      ns = {}
      scope = Scope.new(ns, store)
      scope.class_body = true
      stray(run_block(body, 0, body.size, scope, []))
      cls = PyClass.new(name, bases, ns, exc_base)
      ns.each_value do |f|
        next unless f.is_a?(PyFunc) && f.builtin.nil? && f.owner.nil?
        f.owner = cls
        f.setter.owner = cls unless f.setter.nil?
      end
      store[name] = cls
      assigned.push(name)
    end

    # Calls a PyFunc: arguments bind to a fresh local scope over the scope
    # it was defined in. A generator's call returns a PyGen that runs the
    # body only as it is advanced.
    def self.invoke(fn, args, kwargs, store)
      return Expr.builtin(fn.builtin, args, store || {}, kwargs) unless fn.builtin.nil?
      locals = bind_args(fn, args, kwargs)
      @depth = 0 if @depth.nil?
      raise ExprError, "maximum recursion depth exceeded in #{fn.name}()" if @depth >= MAX_DEPTH
      parent = fn.closure
      parent = store.is_a?(Scope) ? store.root : store if parent.nil?
      scope = Scope.new(locals, parent || {})
      scope.fn = fn
      return PyGen.new(fn.name, lambda { run_body(fn, scope) }, scope) if fn.generator && fn.expr.nil?
      # The frame's generator list (track_gen); not a PyGen, so a yield in
      # a plain function's body is not a generator's.
      frame = []
      @yields = [] if @yields.nil?
      @yields.push(frame)
      live.push([args, kwargs, scope])
      @depth += 1
      returned = false
      aborted = false
      r = nil
      begin
        r = fn.expr.nil? ? run_body(fn, scope) : Expr.evaluate(fn.expr, scope)
        returned = true
      rescue TaskAbort => e
        aborted = true
        raise e
      ensure
        @depth -= 1
        @yields.pop
        live.pop
        unless frame.empty?
          end_frame(frame, returned ? [r, args, kwargs, fn.closure, store, scope.root] : nil, aborted ? nil : scope)
        end
      end
      r
    end

    def self.run_body(fn, scope)
      sig = run_block(fn.body, 0, fn.body.size, scope, [])
      return sig[1] if !sig.nil? && sig[0] == :return
      stray(sig)
      nil
    end

    # Positional, keyword, *args and **kwargs binding, then defaults.
    def self.bind_args(fn, args, kwargs)
      n = fn.params.size
      raise ExprError, "#{fn.name}() takes #{n} arguments (#{args.size} given)" if args.size > n && fn.star.nil?
      locals = {}
      k = 0
      while k < args.size && k < n
        locals[fn.params[k]] = args[k]
        k += 1
      end
      locals[fn.star] = args.size > n ? args[n, args.size - n] : [] unless fn.star.nil?
      extra = {}
      kwargs.each do |kname, v|
        if fn.params.include?(kname)
          raise ExprError, "#{fn.name}() got multiple values for argument '#{kname}'" if locals.key?(kname)
          locals[kname] = v
        elsif !fn.dstar.nil?
          extra[kname] = v
        else
          raise ExprError, "#{fn.name}() got an unexpected keyword argument '#{kname}'"
        end
      end
      locals[fn.dstar] = extra unless fn.dstar.nil?
      fn.params.each do |p|
        next if locals.key?(p)
        raise ExprError, "#{fn.name}() missing argument '#{p}'" unless fn.defaults.key?(p)
        locals[p] = fn.defaults[p]
      end
      locals
    end

    # Returns [signal, broke]: broke when the loop did not run to its end
    # (break, return, or a failure), so its `else` is skipped.
    def self.run_for(target_src, iter_src, lines, i, j, code, store, assigned)
      target = nil
      seq = nil
      begin
        target = tuple_tree(target_src)
        raise ExprError, "cannot assign to #{target_src}" unless assignable?(target)
      rescue ExprError => e
        skipped("[RENPY-PY] skipped: #{code} (#{e.message})")
        return [nil, true]
      end
      # An iterator is pulled one value per pass (an endless generator ends
      # at a break); a list by index, live: items the body appends are
      # visited too.
      it = nil
      v = nil
      begin
        v = Expr.evaluate(tuple_tree(iter_src), store)
        it = Expr.lazy_source(v)
        seq = Expr.iter_values(v) if it.nil?
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        failure(e, "[RENPY-PY] skipped: #{code} (#{e.message})")
        return [nil, true]
      end
      live.push(v)
      begin
        loop_over(target, it, seq, lines, i, j, code, store, assigned)
      ensure
        live.pop
      end
    end

    # run_for's passes over it (an iterator) or seq (a list).
    def self.loop_over(target, it, seq, lines, i, j, code, store, assigned)
      k = 0
      while it.nil? ? k < seq.size : true
        if k >= MAX_LOOP
          $stderr.puts "[RENPY-PY] #{code} stopped after #{MAX_LOOP} passes"
          return [nil, true]
        end
        begin
          if it.nil?
            item = seq[k]
          else
            ok, item = Expr.pull(it)
            break unless ok
          end
          assign(target, item, store, assigned)
        rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
          failure(e, "[RENPY] expr: #{e.message}: #{code}")
          return [nil, true]
        end
        k += 1
        sig = run_block(lines, i + 1, j, store, assigned)
        next if sig.nil? || sig[0] == :continue
        return [sig[0] == :break ? nil : sig, true]
      end
      [nil, false]
    end

    def self.run_while(cond, lines, i, j, store, assigned)
      n = 0
      failed = 0
      while condition(cond, store)
        if n >= MAX_LOOP
          $stderr.puts "[RENPY-PY] while #{cond}: stopped after #{MAX_LOOP} passes"
          return [nil, true]
        end
        n += 1
        before = @failures
        sig = run_block(lines, i + 1, j, store, assigned)
        # Python would have left the loop at the first failure.
        failed = @failures == before ? 0 : failed + 1
        if failed > MAX_FAILED
          $stderr.puts "[RENPY-PY] while #{cond}: stopped, as every pass fails"
          return [nil, true]
        end
        next if sig.nil? || sig[0] == :continue
        return [sig[0] == :break ? nil : sig, true]
      end
      [nil, false]
    end

    # One simple statement; returns its signal (break/continue/return) or nil.
    def self.run_simple(code, store, assigned)
      return nil if code == "pass"
      return [:break] if code == "break"
      return [:continue] if code == "continue"
      if (m = code.match(/\Areturn\b\s*(.*)\z/m))
        return [:return, m[1].empty? ? nil : Expr.value(tuple_src(m[1]), store)]
      end
      if (m = code.match(/\Araise\b\s*(.*)\z/m))
        run_raise(code, m[1], store)
        return nil
      end
      if (m = code.match(/\Ayield\b\s*(.*)\z/m))
        run_yield(code, m[1], store)
        return nil
      end
      if (m = code.match(/\Aglobal\s+(.+)\z/m))
        m[1].split(",").each { |n| store.declare_global(n.strip) } if store.is_a?(Scope)
        return nil
      end
      if (m = code.match(/\Anonlocal\s+(.+)\z/m))
        begin
          raise ExprError, "SyntaxError: nonlocal declaration not allowed at module level" unless store.is_a?(Scope)
          m[1].split(",").each { |n| store.declare_nonlocal(n.strip) }
        rescue ExprError => e
          skipped("[RENPY-PY] skipped: #{code} (#{e.message})")
        end
        return nil
      end
      if (m = code.match(/\Adel\s+(.+)\z/m))
        run_del(code, m[1], store)
        return nil
      end
      if (m = code.match(/\Aassert\s+(.+)\z/m))
        run_assert(code, m[1], store)
        return nil
      end
      if (m = code.match(/\Aimport\s+(.+)\z/m))
        import(code, m[1].split(",").map { |n| n.strip }, nil, store, assigned)
        return nil
      end
      if (m = code.match(/\Afrom\s+([\w.]+)\s+import\s+(.+)\z/m))
        import(code, [m[1]], m[2].gsub("(", "").gsub(")", "").split(",").map { |n| n.strip }, store, assigned)
        return nil
      end
      parts = split_assign(code)
      if parts.nil?
        hook = @task.nil? ? nil : @task.hook.call(code, store)
        hook.nil? ? run_expr(code, store) : run_hooked(code, hook)
        return nil
      end
      lhs, op, rhs = parts
      # `x = yield v` / `total += yield`: what send() hands in (None under
      # next()).
      if (ym = rhs.match(YIELD_RHS))
        ok, sent = run_yield(code, ym[1], store)
        return nil unless ok
        begin
          target = Expr.new(tuple_src(lhs)).parse
          raise ExprError, "cannot assign to #{lhs}" unless assignable?(target) && (op == "=" || target[0] != :list)
          sent = augment(op, Expr.evaluate(target, store), sent) unless op == "="
          assign(target, sent, store, assigned)
        rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
          failure(e, "[RENPY] expr: #{e.message}: #{code}")
        end
        return nil
      end
      lhss = [lhs]
      # a = b = 0: every target but the last value takes the same value.
      while op == "=" && !(more = split_assign(rhs)).nil? && more[1] == "=" && target?(more[0])
        lhss.push(more[0])
        rhs = more[2]
      end
      targets = nil
      node = nil
      begin
        targets = lhss.map { |l| tuple_tree(l) }
        node = tuple_tree(rhs)
        targets.each_with_index do |t, k|
          raise ExprError, "cannot assign to #{lhss[k]}" unless assignable?(t) && (op == "=" || t[0] != :list)
        end
      rescue ExprError => e
        skipped("[RENPY-PY] skipped: #{code} (#{e.message})")
        return nil
      end
      v = nil
      begin
        v = Expr.evaluate(node, store)
        v = augment(op, Expr.evaluate(targets[0], store), v) unless op == "="
      rescue UnsupportedCall => e
        skipped("[RENPY-PY] skipped: #{code} (#{e.message})")
        return nil
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        # As Expr.value: a failed right side stores None.
        failure(e, "[RENPY] expr: #{e.message}: #{code}")
      end
      begin
        targets.each { |t| assign(t, v, store, assigned) }
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        failure(e, "[RENPY] expr: #{e.message}: #{code}")
      end
      nil
    end

    # Whether src parses as an assignment target (a chained `a = b = 0`'s
    # middle; a lambda's `x=1` default does not).
    def self.target?(src)
      assignable?(tuple_tree(src))
    rescue ExprError
      false
    end

    # `raise X`, `raise X(msg)`, `raise obj`, or a bare re-raise in except.
    # Propagates inside try or a function; logged at the top level.
    def self.run_raise(code, src, store)
      src = src.strip
      m = src.match(/\A(.*?)\s+from\s+.*\z/m)
      src = m[1] unless m.nil?
      e = nil
      begin
        e = make_exception(src, store)
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => err
        e = err
      end
      raise e if trying? || in_function?
      $stderr.puts "[RENPY-PY] uncaught #{e.message} (#{code})"
    end

    def self.make_exception(src, store)
      if src.empty?
        return @handling[-1] unless @handling.nil? || @handling.empty?
        return PyException.new(exc_chain("RuntimeError"), "No active exception to reraise")
      end
      m = src.match(/\A([A-Za-z_]\w*)\s*(\((.*)\))?\z/m)
      if !m.nil? && EXC_PARENT.key?(m[1]) && !store.key?(m[1])
        args = m[3].nil? || m[3].strip.empty? ? [] : Expr.evaluate(Expr.new("[#{m[3]}]").parse, store)
        msg = args.size == 1 ? Expr.to_str(args[0]) : (args.empty? ? "" : Expr.repr(args))
        return PyException.new(exc_chain(m[1]), msg, exc_object(m[1], args))
      end
      v = Expr.evaluate(Expr.new(src).parse, store)
      # `except E as e: ... raise e` re-raises what e was bound to.
      return @handling[-1] if !@handling.nil? && !@handling.empty? && v.equal?(exc_value(@handling[-1]))
      exception_from(v, [], store)
    end

    # An exception class (called with args) or instance as a PyException.
    def self.exception_from(v, args, store)
      v = instantiate(v, args, [], store) if v.is_a?(PyClass)
      if v.is_a?(PyInstance) && !v.cls.exc_names.nil?
        vargs = v.attrs["args"]
        msg = vargs.is_a?(Array) && vargs.empty? ? "" : Expr.to_str(v)
        return PyException.new(v.cls.exc_names, msg, v)
      end
      raise ExprError, "exceptions must derive from BaseException, not #{Expr.type_name(v)}"
    end

    # `del a, d[k], l[i], l[a:b], obj.attr`.
    def self.run_del(code, src, store)
      split_top(src).each { |t| delete(Expr.new(t.strip).parse, store) }
    rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
      failure(e, "[RENPY] expr: #{e.message}: #{code}")
    end

    def self.delete(node, store)
      case node[0]
      when :name
        if store.is_a?(Scope)
          store.delete(node[1])
        else
          delete_name(store, node[1])
        end
      when :attr
        obj = Expr.evaluate(node[1], store)
        unless obj.is_a?(PyInstance) && obj.attrs.key?(node[2])
          raise ExprError, "AttributeError: '#{Expr.type_name(obj)}' object has no attribute '#{node[2]}'"
        end
        obj.attrs.delete(node[2])
      when :index
        del_item(Expr.evaluate(node[1], store), Expr.evaluate(node[2], store))
      when :slice
        c = Expr.evaluate(node[1], store)
        raise ExprError, "'#{Expr.type_name(c)}' object does not support item deletion" unless c.is_a?(Array)
        lo, hi, step = [node[2], node[3], node[4]].map { |n| n.nil? ? nil : Expr.evaluate(n, store) }
        idx = Expr.slice_indices(c.size, lo, hi, step || 1)
        idx.sort.reverse.each { |i| c.delete_at(i) }
      when :list
        node[1].each { |n| delete(n, store) }
      else
        raise ExprError, "cannot delete #{node[0]}"
      end
    end

    def self.delete_name(store, name)
      raise ExprError, "name '#{name}' is not defined" unless store.key?(name)
      store.delete(name)
    end

    def self.del_item(c, k)
      if c.is_a?(Hash)
        raise ExprError, "KeyError: #{Expr.repr(k)}" unless c.key?(k)
        c.delete(k)
        return
      end
      found = dunder(c, "__delitem__", [k])[0]
      return if found
      raise ExprError, "'#{Expr.type_name(c)}' object does not support item deletion" unless c.is_a?(Array)
      i = Expr.int_arg(k)
      i += c.size if i < 0
      raise ExprError, "list assignment index out of range" if i < 0 || i >= c.size
      c.delete_at(i)
    end

    # `assert cond[, msg]`: a failure is an AssertionError, which propagates
    # inside try or a function and is logged at the top level.
    def self.run_assert(code, src, store)
      parts = split_top(src)
      ok = true
      msg = ""
      begin
        ok = Expr.truthy?(Expr.evaluate(Expr.new(parts[0]).parse, store))
        msg = Expr.to_str(Expr.evaluate(Expr.new(parts[1]).parse, store)) if !ok && parts.size > 1
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        failure(e, "[RENPY] expr: #{e.message}: #{code}")
        return
      end
      return if ok
      e = PyException.new(exc_chain("AssertionError"), msg, exc_object("AssertionError", msg.empty? ? [] : [msg]))
      raise e if trying? || in_function?
      $stderr.puts "[RENPY-PY] assert failed: #{msg.empty? ? parts[0].strip : msg} (#{code})"
    end

    # `with a as x, b:` over instances with __enter__/__exit__, nested from
    # items[k]; __exit__ sees the exception type name (a str), the value and
    # None, and a true return swallows it. Other context managers (files,
    # locks, renpy's) are outside the subset: the statement is skipped with
    # its body, which would run without what the manager provides.
    def self.run_with(items, k, lines, i, j, code, store, assigned)
      return run_block(lines, i + 1, j, store, assigned) if k == items.size
      src, target = items[k]
      cm = nil
      begin
        cm = Expr.evaluate(Expr.new(src).parse, store)
        # A lexer's: what fails in the body is reported, and the parse goes on.
        if cm.is_a?(PyNative) && cm.kind == :catch_error
          begin
            return run_with(items, k + 1, lines, i, j, code, store, assigned)
          rescue ExprError => e
            $stderr.puts "[RENPY] #{e.message}"
            return nil
          end
        end
        unless cm.is_a?(PyInstance) && cm.cls.find("__enter__")[0] && cm.cls.find("__exit__")[0]
          raise UnsupportedCall, "#{Expr.type_name(cm)} is not a context manager the subset runs"
        end
        v = call_value(getattr(cm, "__enter__"), [], [], store)
        assign(Expr.new(tuple_src(target)).parse, v, store, assigned) unless target.nil?
      rescue UnsupportedCall => e
        skipped("[RENPY-PY] skipped: #{code} (#{e.message})")
        return nil
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        failure(e, "[RENPY-PY] skipped: #{code} (#{e.message})")
        return nil
      end
      sig = nil
      begin
        sig = run_with(items, k + 1, lines, i, j, code, store, assigned)
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        err = as_exception(e)
        raise e unless Expr.truthy?(call_value(getattr(cm, "__exit__"), [err.names[0], err.value, nil], [], store))
        $stderr.puts "[RENPY-PY] with: #{err.names[0]} suppressed by #{cm.cls.name}.__exit__"
        return nil
      rescue TaskAbort
        # The abandoned block's unwinding, which __exit__ sees but cannot stop.
        call_value(getattr(cm, "__exit__"), ["GeneratorExit", nil, nil], [], store)
        raise
      end
      call_value(getattr(cm, "__exit__"), [nil, nil, nil], [], store)
      sig
    end

    # Header keywords whose body may follow the colon on the same line.
    COMPOUND = /\A(if|elif|else|for|while|def|class|try|except|finally|with)\b/

    # lines with each one-line compound (`if x: a; b`) split into its header
    # and an indented body, and `a; b` into separate statements.
    def self.expand_inline(lines)
      out = []
      lines.each do |indent, text|
        code = strip_comment(text)
        cut = code.match?(COMPOUND) ? top_level(code).find { |k| code[k] == ":" } : nil
        rest = cut.nil? ? "" : code[(cut + 1)..].strip
        if rest.empty?
          split_semis(code).each { |s| out.push([indent, s]) }
        else
          out.push([indent, code[0..cut]])
          split_semis(rest).each { |s| out.push([indent + 1, s]) }
        end
      end
      out
    end

    def self.split_semis(code)
      parts = []
      start = 0
      top_level(code).each do |k|
        next unless code[k] == ";"
        parts.push(code[start...k].strip)
        start = k + 1
      end
      parts.push(code[start..].strip)
      parts.reject { |p| p.empty? }
    end

    # An expression statement: only a call has an effect; a bare string is
    # a docstring.
    def self.run_expr(code, store)
      node = nil
      begin
        node = Expr.tree(code)
      rescue ExprError => e
        skipped("[RENPY-PY] skipped: #{code} (#{e.message})")
        return nil
      end
      return nil if node[0] == :lit && node[1].is_a?(String)
      # Outside try a value with no effect is skipped; inside, it is still
      # evaluated, since it may raise (`d[k]` probing for KeyError).
      unless %i[call mcall callv yield yield_from].include?(node[0]) || trying?
        $stderr.puts "[RENPY-PY] skipped: #{code} (no effect)"
        return nil
      end
      begin
        Expr.evaluate(node, store)
      rescue UnsupportedCall => e
        skipped("[RENPY-PY] skipped: #{code} (#{e.message})")
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        failure(e, "[RENPY] expr: #{e.message}: #{code}")
      end
      nil
    end

    # `import m [as a], ...` (names nil) or `from m import n [as a], ...`.
    # Only the modules Expr already serves pass; `from random import` binds
    # its builtins, `import m as a` a module value a's calls go through.
    def self.import(code, mods, names, store, assigned)
      mods = mods.map { |n| split_as(n) }
      names = names.map { |n| split_as(n) } unless names.nil?
      begin
        mods = mods.reject { |m| own_module(m, names, store, assigned) }
      rescue ExprError => e
        failure(e, "[RENPY-PY] skipped: #{code} (#{e.message})")
        return
      end
      return if mods.empty?
      bad = mods.reject { |m| MODULES.include?(m[0]) }.map { |m| m[0] }
      if !names.nil? && FROM_NAMES.key?(mods[0][0])
        bad = names.reject { |n| FROM_NAMES[mods[0][0]].include?(n[0]) }.map { |n| "#{mods[0][0]}.#{n[0]}" }
      elsif !names.nil? && mods[0][0] == "renpy.uguu"
        bad = names.reject { |n| UGUU.key?(n[0]) }.map { |n| "renpy.uguu.#{n[0]}" }
      elsif !names.nil? && mods[0][0] == "renpy.gl2.gl2mesh2"
        bad = names.reject { |n| n[0] == "Mesh2" }.map { |n| "renpy.gl2.gl2mesh2.#{n[0]}" }
      elsif !names.nil? && mods[0][0] == "renpy"
        bad = names.map { |n| "renpy.#{n[0]}" }
      end
      unless bad.empty?
        $stderr.puts "[RENPY-PY] skipped: #{code} (#{bad.join(', ')} not provided)"
        return
      end
      if names.nil?
        mods.each do |m|
          next if m.size < 2 || m[1] == m[0]
          store[m[1]] = PyModule.new(m[0])
          assigned.push(m[1])
        end
      elsif FROM_NAMES.key?(mods[0][0])
        names.each do |n|
          as = n[1] || n[0]
          store[as] = PyFunc.new(as, [], {}, [], "#{mods[0][0]}.#{n[0]}")
          assigned.push(as)
        end
      elsif mods[0][0] == "renpy.uguu"
        names.each do |n|
          store[n[1] || n[0]] = UGUU[n[0]]
          assigned.push(n[1] || n[0])
        end
      elsif mods[0][0] == "renpy.gl2.gl2mesh2"
        names.each do |n|
          store[n[1] || n[0]] = PyModule.new("renpy.gl2.gl2mesh2.Mesh2")
          assigned.push(n[1] || n[0])
        end
      end
      $stderr.puts "[RENPY-PY] #{code}: provided by the subset"
    end

    # Binds what an import of one of the game's own modules, or of the store,
    # asks for; false when mod is neither.
    def self.own_module(mod, names, store, assigned)
      name, as = mod
      if %w[store renpy.store].include?(name)
        return false if names.nil? && as.nil?
        return bind_import(as, PyModule.new("store"), store, assigned) if names.nil?
        space = PyRef.store
      else
        return false if MODULES.include?(name)
        m = game_module(name)
        return false if m.nil?
        if names.nil?
          return bind_import(as, m, store, assigned) unless as.nil?
          # `import a.b` binds a.
          root = name.split(".")[0]
          return bind_import(root, game_module(root), store, assigned)
        end
        space = m.attrs
      end
      names = space.keys.reject { |k| k.start_with?("_") }.map { |k| [k] } if names[0][0] == "*"
      names.each do |n|
        v = space.key?(n[0]) ? space[n[0]] : game_module("#{name}.#{n[0]}")
        raise ExprError, "ImportError: cannot import name '#{n[0]}' from '#{name}'" if v.nil? && !space.key?(n[0])
        bind_import(n[1] || n[0], v, store, assigned)
      end
      true
    end

    def self.bind_import(name, v, store, assigned)
      store[name] = v
      assigned.push(name)
      true
    end

    def self.reset_modules
      @modules = {}
    end

    # A module's names are no part of the game's state.
    def self.module?(v)
      v.is_a?(PyInstance) && v.cls.equal?(@module_class)
    end

    # The module called name from the game's .py files, run once, or nil. A
    # folder without __init__.py is an empty package.
    def self.game_module(name)
      reset_modules if @modules.nil?
      return @modules[name] if @modules.key?(name)
      src = StdLib.module_source(name.gsub(".", "/"))
      return nil if src.nil?
      @module_class = PyClass.new("module", [], {}, nil) if @module_class.nil?
      m = @modules[name] = PyInstance.new(@module_class)
      m.attrs["__name__"] = name
      dot = name.rindex(".")
      up = dot.nil? ? nil : game_module(name[0...dot])
      up.attrs[name[(dot + 1)..]] = m unless up.nil?
      $stderr.puts "[RENPY-PY] module #{name} from the game's files"
      text = src.start_with?("\uFEFF") ? src[1..] : src
      run(Script.python_lines(text), m.attrs)
      m
    end

    # "m as a" -> ["m", "a"]; "m" -> ["m"].
    def self.split_as(src)
      m = src.match(/\A(.*?)\s+as\s+(\S+)\z/m)
      m.nil? ? [src] : [m[1], m[2]]
    end

    def self.assignable?(node)
      return true if node[0] == :name || node[0] == :index || node[0] == :slice || node[0] == :attr
      return false unless node[0] == :list
      node[1].each { |n| return false unless assignable?(n) }
      true
    end

    # Stores v into a name, an attribute, a subscript, a slice, or a
    # tuple/list of targets.
    def self.assign(node, v, store, assigned)
      case node[0]
      when :name
        name = node[1]
        own = Expr.in_store(name)
        return assign([:name, own], v, Expr.store_root(store), assigned) unless own.nil?
        dot = name.rindex(".")
        unless dot.nil? || store.key?(name)
          found, obj = Expr.resolve(name[0...dot], store)
          if found && object?(obj)
            setattr(obj, name[(dot + 1)..], v)
            return
          end
        end
        store[name] = v
        assigned.push(name)
      when :attr
        setattr(Expr.evaluate(node[1], store), node[2], v)
      when :index
        set_item(Expr.evaluate(node[1], store), Expr.evaluate(node[2], store), v)
      when :slice
        c = Expr.evaluate(node[1], store)
        raise ExprError, "'#{Expr.type_name(c)}' object does not support slice assignment" unless c.is_a?(Array)
        lo = node[2].nil? ? nil : Expr.evaluate(node[2], store)
        hi = node[3].nil? ? nil : Expr.evaluate(node[3], store)
        step = node[4].nil? ? nil : Expr.evaluate(node[4], store)
        vals = Expr.iter_values(v).dup
        if step.nil? || step == 1
          a, b = Expr.slice_bounds(c.size, lo, hi)
          c[a, b - a] = vals
          return
        end
        idx = Expr.slice_indices(c.size, lo, hi, step)
        unless idx.size == vals.size
          raise ExprError, "ValueError: attempt to assign sequence of size #{vals.size} to extended slice of size #{idx.size}"
        end
        idx.each_with_index { |i, k| c[i] = vals[k] }
      else
        vals = Expr.iter_values(v)
        raise ExprError, "cannot unpack #{vals.size} values into #{node[1].size}" unless vals.size == node[1].size
        node[1].each_with_index { |t, k| assign(t, vals[k], store, assigned) }
      end
    end

    def self.set_item(c, k, v)
      if c.is_a?(Hash)
        c[Expr.key(k)] = v
        return
      end
      return if dunder(c, "__setitem__", [k, v])[0]
      raise ExprError, "'#{Expr.type_name(c)}' object does not support item assignment" unless c.is_a?(Array)
      i = Expr.int_arg(k)
      i += c.size if i < 0
      raise ExprError, "list assignment index out of range" if i < 0 || i >= c.size
      c[i] = v
    end

    # list += list extends in place, as Python's does; an instance's
    # __iadd__ (and the like) comes before its __add__.
    def self.augment(op, cur, v)
      return cur.concat(v) if op == "+" && cur.is_a?(Array) && v.is_a?(Array)
      return cur.merge!(v) if op == "|" && cur.is_a?(Hash) && v.is_a?(Hash)
      return cur.replace(Expr.binop(op, cur, v)) if cur.is_a?(PySet) && v.is_a?(PySet)
      if cur.is_a?(PyInstance) && Expr::BIN_DUNDERS.key?(op)
        found, r = dunder(cur, "__i#{Expr::BIN_DUNDERS[op][2..]}", [v])
        return r if found
      end
      Expr.binop(op, cur, v)
    end

    # Indices of the characters of s outside string literals and brackets.
    def self.top_level(s)
      out = []
      depth = 0
      q = nil
      i = 0
      while i < s.size
        c = s[i]
        if !q.nil?
          if c == "\\"
            i += 1
          elsif c == q
            q = nil
          end
        elsif c == '"' || c == "'"
          q = c
        elsif c == "(" || c == "[" || c == "{"
          depth += 1
        elsif c == ")" || c == "]" || c == "}"
          depth -= 1
        elsif depth.zero?
          out.push(i)
        end
        i += 1
      end
      out
    end

    def self.split_top(s)
      parts = []
      start = 0
      top_level(s).each do |k|
        next unless s[k] == ","
        parts.push(s[start...k])
        start = k + 1
      end
      parts.push(s[start..])
      parts
    end

    # Expr.tree of a possibly bare tuple.
    def self.tuple_tree(s)
      @tuple_trees = {} if @tuple_trees.nil? || @tuple_trees.size >= Expr::MEMO_MAX
      @tuple_trees[s] ||= Expr.new(tuple_src(s)).parse
    end

    # A bare tuple (`b, a`) parenthesised so Expr reads it as one value.
    def self.tuple_src(s)
      top_level(s).each { |k| return "(#{s})" if s[k] == "," }
      s
    end

    # [target, op, value] for the first top-level assignment in code (op "="
    # or the augmented operator), or nil when it is not an assignment.
    def self.split_assign(code)
      @splits = {} if @splits.nil? || @splits.size >= Expr::MEMO_MAX
      return @splits[code] if @splits.key?(code)
      @splits[code] = read_assign(code)
    end

    def self.read_assign(code)
      top_level(code).each do |k|
        next unless code[k] == "="
        prev = k > 0 ? code[k - 1] : ""
        # ==, !=, <=, >= compare; the second = of == is skipped by its prev.
        twice = k > 1 && code[k - 2] == prev
        next if code[k + 1] == "=" || prev == "=" || prev == "!" || ((prev == "<" || prev == ">") && !twice)
        op = "="
        cut = k
        if "+-*%/|&^<>".include?(prev) && !prev.empty?
          op = twice && "/*<>".include?(prev) ? prev * 2 : prev
          cut = k - op.size
        end
        return [code[0...cut].strip, op, code[(k + 1)..].strip]
      end
      nil
    end

    # text with its string literals' contents left out.
    def self.code_only(text)
      out = ""
      q = nil
      i = 0
      while i < text.size
        c = text[i]
        if q.nil?
          q = c if c == '"' || c == "'"
          out += c
        elsif c == "\\"
          i += 1
        elsif c == q
          q = nil
          out += c
        end
        i += 1
      end
      out
    end

    # The line up to a `#` outside any string literal, stripped.
    def self.strip_comment(text)
      q = nil
      i = 0
      while i < text.size
        c = text[i]
        if q.nil?
          return text[0, i].strip if c == "#"
          q = c if c == '"' || c == "'"
        elsif c == "\\"
          i += 1
        elsif c == q
          q = nil
        end
        i += 1
      end
      text.strip
    end
  end

  # Persistent data: every persistent.* store name as a `name:repr` line in
  # save/persistent, shared by all slots and read back at boot.
  def self.persistent_path(dir)
    "#{dir}/save/persistent"
  end

  # Whether a store name belongs in a save slot (written with Expr.dump):
  # persistent fields live in their own file; functions, modules, classes
  # and cyclic or otherwise unsavable values have no dump to read back (one
  # is logged, once per name, as left out).
  def self.slot_var?(name, v)
    return false if name.start_with?("persistent.") || v.is_a?(PyFunc) || v.is_a?(PyModule)
    return true if Python.savable?(v)
    @unsaved = {} if @unsaved.nil?
    unless @unsaved[name]
      @unsaved[name] = true
      $stderr.puts "[RENPY-PY] #{name}: #{Expr.type_name(v)} value not saved (no repr to read back)"
    end
    false
  end

  def self.persistent_lines(store)
    out = []
    store.each { |name, v| out.push("#{name}:#{Expr.repr(v)}") if name.start_with?("persistent.") && Python.plain?(v) }
    out
  end

  # Rewrites the file when the fields changed; returns whether it did.
  def self.save_persistent(dir, store)
    lines = persistent_lines(store)
    return false if lines.empty?
    text = lines.join("\n") + "\n"
    path = persistent_path(dir)
    return false if File.exist?(path) && File.open(path, "r") { |f| f.read } == text
    Dir.mkdir("#{dir}/save") unless File.directory?("#{dir}/save")
    File.open(path, "w") { |f| f.write(text) }
    $stderr.puts "[RENPY-PERSISTENT] saved #{lines.size} field(s)"
    true
  end

  # Reads save/persistent into store; returns the number of fields.
  def self.load_persistent(dir, store)
    path = persistent_path(dir)
    return 0 unless File.exist?(path)
    n = 0
    File.open(path, "r") do |f|
      f.each_line do |l|
        name, repr = l.chomp.split(":", 2)
        next if repr.nil? || !name.start_with?("persistent.")
        store[name] = Expr.value(repr, {})
        n += 1
      end
    end
    $stderr.puts "[RENPY-PERSISTENT] loaded #{n} field(s)"
    n
  # StandardError: this mruby build defines no SystemCallError (CI).
  rescue StandardError => e
    $stderr.puts "[RENPY] persistent load failed: #{e.message}"
    0
  end
end
