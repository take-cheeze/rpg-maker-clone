# The slice of Python a Ren'Py script needs for game state: `if`/`while`
# conditions, menu choice conditions, `$`/`default`/`define` right-hand
# sides and `[var]` interpolation. Python values map onto Ruby ones: None
# nil, True/False true/false, int Integer, float Float, str String, list and
# tuple and set Array (a set is a list without duplicates), dict Hash, class
# instances Renpy::PyInstance. Calls reach the builtins and methods in
# Expr.builtin / Expr.method_call, `def`s and lambdas (Renpy::PyFunc) and
# classes in the store; anything else is UnsupportedCall.
#
# Pure Ruby in the mruby/CRuby common subset (see script.rb), so the CRuby
# harness and the per-gem tests exercise this exact source.
module Renpy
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

  class Expr
    TWO_CHAR_OPS = %w[== != <= >= // **].freeze
    # `=` only for keyword arguments; anywhere else the parser rejects it.
    ONE_CHAR_OPS = %w[+ - * / % ( ) [ ] { } : , < > =].freeze
    # range() builds a list; past this it is refused rather than allocated.
    MAX_RANGE = 1_000_000
    CMP_OPS = %w[== != < <= > >=].freeze
    # Words the grammar owns; a bare one where a value belongs is an error.
    RESERVED = %w[and or not in is if else for lambda].freeze
    # Builtins a bare name reaches as a value (`key=len`, `isinstance(x, int)`).
    BUILTIN_VALUES = %w[len str bool int float abs min max round range list enumerate sum any all sorted
                        reversed zip isinstance set dict tuple map filter hasattr getattr setattr].freeze
    CALL_BUILTINS = (BUILTIN_VALUES + %w[super object.__init__ renpy.random.randint random.randint renpy.random.choice
                                         random.choice renpy.random.random random.random renpy.input]).freeze
    # Keywords each builtin takes; nil: any (dict).
    BUILTIN_KW = { "round" => %w[ndigits], "sorted" => %w[key reverse], "min" => %w[key default],
                   "max" => %w[key default], "sum" => %w[start], "dict" => nil,
                   "renpy.input" => %w[prompt default allow exclude length with_none pixel_width screen mask
                                       copypaste multiline] }.freeze

    # The value of `src` against `store`, or nil (None) after logging when
    # the source is outside the subset or fails the way Python would raise.
    # Inside a Python `try` an evaluation failure propagates to its handler;
    # a parse failure is the subset's limit, not Python's, and never does.
    def self.value(src, store)
      node = nil
      begin
        node = new(src).parse
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        $stderr.puts "[RENPY] expr: #{e.message}: #{src.to_s.strip}"
        return nil
      end
      evaluate(node, store)
    rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
      raise e if Python.trying? && !e.is_a?(UnsupportedCall)
      $stderr.puts "[RENPY] expr: #{e.message}: #{src.to_s.strip}"
      nil
    end

    # Python truthiness.
    def self.truthy?(v)
      return false if v.nil? || v == false
      return v != 0 if v.is_a?(Integer) || v.is_a?(Float)
      return !v.empty? if v.is_a?(String) || v.is_a?(Array) || v.is_a?(Hash)
      true
    end

    # Python str(): what `[var]` interpolation shows.
    def self.to_str(v)
      return v if v.is_a?(String)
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
    def self.repr(v)
      if v.nil?
        "None"
      elsif v == true
        "True"
      elsif v == false
        "False"
      elsif v.is_a?(String)
        quote(v)
      elsif v.is_a?(Array)
        "[" + v.map { |e| repr(e) }.join(", ") + "]"
      elsif v.is_a?(Hash)
        "{" + v.map { |k, e| "#{repr(k)}: #{repr(e)}" }.join(", ") + "}"
      elsif v.is_a?(PyFunc)
        "<function #{v.name}>"
      elsif v.is_a?(PyInstance)
        Python.dunder_str(v, "__repr__") || "<#{v.cls.name} object>"
      elsif v.is_a?(PyClass)
        "<class '#{v.name}'>"
      elsif v.is_a?(PyMethod)
        "<bound method #{v.fn.name}>"
      elsif v.is_a?(PyModule)
        "<module '#{v.name}'>"
      else
        v.to_s
      end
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

    def self.evaluate(node, store)
      case node[0]
      when :lit
        node[1]
      when :name
        lookup(node[1], store)
      when :list
        node[1].map { |n| evaluate(n, store) }
      when :dict
        h = {}
        node[1].each { |k, v| h[evaluate(k, store)] = evaluate(v, store) }
        h
      when :index
        index(evaluate(node[1], store), evaluate(node[2], store))
      when :slice
        lo = node[2].nil? ? nil : evaluate(node[2], store)
        hi = node[3].nil? ? nil : evaluate(node[3], store)
        slice(evaluate(node[1], store), lo, hi)
      when :call
        args, kw = call_args(node[2], node[3], store)
        call(node[1], args, store, kw)
      when :mcall
        recv = evaluate(node[1], store)
        args, kw = call_args(node[3], node[4], store)
        call_method(recv, node[2], args, kw, store, node[2])
      when :callv
        f = evaluate(node[1], store)
        args, kw = call_args(node[2], node[3], store)
        Python.call_value(f, args, kw, store)
      when :attr
        Python.getattr(evaluate(node[1], store), node[2])
      when :ifexp
        truthy?(evaluate(node[1], store)) ? evaluate(node[2], store) : evaluate(node[3], store)
      when :lambda
        Python.make_lambda(node, store)
      when :comp
        comprehension(node, store)
      when :set
        uniq(node[1].map { |n| evaluate(n, store) })
      when :not
        !truthy?(evaluate(node[1], store))
      when :and
        a = evaluate(node[1], store)
        truthy?(a) ? evaluate(node[2], store) : a
      when :or
        a = evaluate(node[1], store)
        truthy?(a) ? a : evaluate(node[2], store)
      when :neg
        -num(evaluate(node[1], store))
      when :pos
        num(evaluate(node[1], store))
      when :bin
        binop(node[1], evaluate(node[2], store), evaluate(node[3], store))
      when :cmp
        # Chained, as Python: a < b < c is a < b and b < c, b evaluated once.
        ops = node[1]
        rands = node[2]
        left = evaluate(rands[0], store)
        i = 0
        while i < ops.size
          right = evaluate(rands[i + 1], store)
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
      if name.include?(".")
        found, v = resolve(name, store)
        return v if found
      end
      return nil if name.start_with?("persistent.")
      return PyFunc.new(name, [], {}, [], name) if BUILTIN_VALUES.include?(name)
      raise ExprError, "name '#{name}' is not defined"
    end

    # [found, value] for a name, a dotted one walking attributes from the
    # longest prefix the store holds; dotted store keys (persistent.x,
    # config.name) win over attributes.
    def self.resolve(name, store)
      return [true, store[name]] if store.key?(name)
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
    def self.call_args(arg_nodes, kw_nodes, store)
      args = []
      arg_nodes.each do |n|
        if n[0] == :star
          args.concat(iter_values(evaluate(n[1], store)))
        else
          args.push(evaluate(n, store))
        end
      end
      kw = []
      kw_nodes.each do |k, n|
        v = evaluate(n, store)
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

    # List, set and dict comprehensions and generator expressions (read as
    # lists); the targets live in their own scope, as in Python 3.
    def self.comprehension(node, store)
      out = node[1] == :dict ? {} : []
      comp_loop(node, 0, Scope.new({}, store), out)
      node[1] == :set ? uniq(out) : out
    end

    def self.comp_loop(node, k, scope, out)
      clauses = node[3]
      if k == clauses.size
        raise ExprError, "comprehension of more than #{MAX_RANGE} items" if out.size >= MAX_RANGE
        if node[1] == :dict
          out[evaluate(node[2][0], scope)] = evaluate(node[2][1], scope)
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
      iter_values(evaluate(c[2], scope)).dup.each do |v|
        Python.assign(c[1], v, scope, [])
        comp_loop(node, k + 1, scope, out)
      end
    end

    def self.uniq(list)
      out = []
      list.each { |v| out.push(v) unless contains?(out, v) }
      out
    end

    def self.type_name(v)
      if v.nil? then "NoneType"
      elsif v == true || v == false then "bool"
      elsif v.is_a?(Integer) then "int"
      elsif v.is_a?(Float) then "float"
      elsif v.is_a?(String) then "str"
      elsif v.is_a?(Array) then "list"
      elsif v.is_a?(Hash) then "dict"
      elsif v.is_a?(PyFunc) then "function"
      elsif v.is_a?(PyInstance) then v.cls.name
      elsif v.is_a?(PyClass) then "type"
      elsif v.is_a?(PyMethod) then "method"
      elsif v.is_a?(PyModule) then "module"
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
      case op
      when "+"
        if (a.is_a?(String) && b.is_a?(String)) || (a.is_a?(Array) && b.is_a?(Array))
          a + b
        else
          num(a) + num(b)
        end
      when "-"
        num(a) - num(b)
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

    def self.compare(op, a, b)
      case op
      when "==" then eq?(a, b)
      when "!=" then !eq?(a, b)
      when "in" then contains?(b, a)
      when "not in" then !contains?(b, a)
      when "is" then a.equal?(b)
      when "is not" then !a.equal?(b)
      else
        c = order(op, a, b)
        case op
        when "<" then c < 0
        when "<=" then c <= 0
        when ">" then c > 0
        else c >= 0
        end
      end
    end

    def self.eq?(a, b)
      return num(a) == num(b) if numeric?(a) && numeric?(b)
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
      if numeric?(a) && numeric?(b)
        c = num(a) <=> num(b)
      elsif (a.is_a?(String) && b.is_a?(String)) || (a.is_a?(Array) && b.is_a?(Array))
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
      return container.key?(x) if container.is_a?(Hash)
      raise ExprError, "argument of type #{type_name(container)} is not iterable"
    end

    def self.int_arg(v)
      raise ExprError, "#{type_name(v)} is not an integer" unless v.is_a?(Integer)
      v
    end

    def self.index(c, k)
      if c.is_a?(Hash)
        raise ExprError, "KeyError: #{repr(k)}" unless c.key?(k)
        return c[k]
      end
      raise ExprError, "'#{type_name(c)}' object is not subscriptable" unless c.is_a?(Array) || c.is_a?(String)
      i = int_arg(k)
      i += c.size if i < 0
      raise ExprError, "index #{k} out of range" if i < 0 || i >= c.size
      c[i]
    end

    # Python slices clamp out-of-range bounds instead of raising.
    def self.slice(c, lo, hi)
      raise ExprError, "'#{type_name(c)}' object is not subscriptable" unless c.is_a?(Array) || c.is_a?(String)
      a, b = slice_bounds(c.size, lo, hi)
      c[a, b - a]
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
    def self.iter_values(v)
      return v if v.is_a?(Array)
      return v.keys if v.is_a?(Hash)
      raise ExprError, "'#{type_name(v)}' object is not iterable" unless v.is_a?(String)
      out = []
      i = 0
      while i < v.size
        out.push(v[i])
        i += 1
      end
      out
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
      return builtin(name, args, store, kwargs) if CALL_BUILTINS.include?(name)
      return Renpy.gui_call(name, args, store) if GUI_CALLS.include?(name)
      dot = name.rindex(".")
      unless dot.nil?
        rfound, recv = resolve(name[0...dot], store)
        return call_method(recv, name[(dot + 1)..], args, kwargs, store, name) if rfound
      end
      raise UnsupportedCall, "call to #{name}() not supported"
    end

    def self.builtin(name, args, store, kwargs)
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
        args.empty? ? [] : iter_values(args[0]).dup
      when "set"
        want_args(name, args, 0, 1)
        args.empty? ? [] : uniq(iter_values(args[0]))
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
        iter_values(args[0]).each { |v| return !want if truthy?(v) != want }
        want
      when "sorted"
        want_args(name, args, 1, 1)
        sort_values(iter_values(args[0]), kw["key"], truthy?(kw["reverse"]), store)
      when "reversed"
        want_args(name, args, 1, 1)
        iter_values(args[0]).reverse
      when "zip"
        lists = args.map { |a| iter_values(a) }
        n = lists.empty? ? 0 : lists.map { |l| l.size }.min
        out = []
        out.push(lists.map { |l| l[out.size] }) while out.size < n
        out
      when "map", "filter"
        want_args(name, args, 2, 2)
        f = args[0]
        seq = iter_values(args[1])
        return seq.map { |v| Python.call_value(f, [v], [], store) } if name == "map"
        seq.select { |v| truthy?(f.nil? ? v : Python.call_value(f, [v], [], store)) }
      when "isinstance"
        want_args(name, args, 2, 2)
        instance?(args[0], args[1])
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
        Python.setattr(args[0], args[1], args[2])
        nil
      when "super"
        want_args(name, args, 0, 0)
        Python.super_of(store)
      when "object.__init__"
        # super().__init__(...) past the user classes: an exception class
        # keeps its arguments, as BaseException does.
        obj = args[0]
        obj.attrs["args"] = args[1, args.size - 1] if obj.is_a?(PyInstance) && !obj.cls.exc_names.nil?
        nil
      when "enumerate"
        want_args(name, args, 1, 1)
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
      when "renpy.input"
        renpy_input(args, kw)
      else
        raise UnsupportedCall, "call to #{name}() not supported"
      end
    end

    # renpy.input(prompt, default=""): there is no text entry, so the
    # default comes back, cut to length and allow / exclude, and logged.
    def self.renpy_input(args, kw)
      want_args("renpy.input", args, 0, 2)
      prompt = args.empty? ? kw["prompt"] : args[0]
      text = to_str(args.size > 1 ? args[1] : (kw["default"] || ""))
      allow = kw["allow"]
      exclude = kw.key?("exclude") ? kw["exclude"].to_s : "{}"
      text = text.chars.select { |c| (!allow.is_a?(String) || allow.include?(c)) && !exclude.include?(c) }.join
      len = kw["length"]
      text = text[0, len] if len.is_a?(Integer) && len > 0
      $stderr.puts "[RENPY-INPUT] renpy.input(#{repr(prompt)}): no text entry; returns #{repr(text)}"
      text
    end

    # A method call on a value: attributes of objects, classes and modules
    # are called; anything else is Expr.method_call's builtin methods.
    def self.call_method(recv, meth, args, kwargs, store, name)
      return Python.call_value(Python.getattr(recv, meth), args, kwargs, store) if Python.object?(recv)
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
      raise ExprError, "#{name}() takes no keyword arguments" unless kwargs.empty?
      method_call(recv, meth, args, name)
    end

    # Python's sort is stable, reverse included; Ruby's is not, so ties
    # fall back to the original position.
    def self.sort_values(seq, key, reverse, store)
      keys = seq.map { |v| key.nil? ? v : Python.call_value(key, [v], [], store) }
      idx = []
      idx.push(idx.size) while idx.size < seq.size
      idx = idx.sort do |a, b|
        c = order("<", keys[a], keys[b])
        c = -c if reverse
        c == 0 ? a <=> b : c
      end
      idx.map { |i| seq[i] }
    end

    # isinstance(): builtin types are the builtin function values (int is
    # also true for bool, as in Python), classes by inheritance.
    def self.instance?(v, t)
      if t.is_a?(Array)
        t.each { |x| return true if instance?(v, x) }
        return false
      end
      return v.is_a?(PyInstance) && v.cls.subclass_of?(t) if t.is_a?(PyClass)
      raise ExprError, "isinstance() arg 2 must be a type" unless t.is_a?(PyFunc) && !t.builtin.nil?
      case t.builtin
      when "int" then v.is_a?(Integer) || v == true || v == false
      when "float" then v.is_a?(Float)
      when "str" then v.is_a?(String)
      when "bool" then v == true || v == false
      when "list", "tuple", "set" then v.is_a?(Array)
      when "dict" then v.is_a?(Hash)
      else raise ExprError, "isinstance() arg 2 must be a type"
      end
    end

    # Methods on a store value. List methods mutate it in place, as Python's
    # do, so the store (and a save) holds the change.
    def self.method_call(recv, meth, args, name)
      if recv.is_a?(Array)
        case meth
        when "append"
          want_args(name, args, 1, 1)
          recv.push(args[0])
          return nil
        when "extend"
          want_args(name, args, 1, 1)
          raise ExprError, "extend() needs a list" unless args[0].is_a?(Array)
          recv.concat(args[0])
          return nil
        when "pop"
          want_args(name, args, 0, 1)
          raise ExprError, "pop from empty list" if recv.empty?
          i = args.empty? ? -1 : int_arg(args[0])
          i += recv.size if i < 0
          raise ExprError, "pop index out of range" if i < 0 || i >= recv.size
          return recv.delete_at(i)
        when "index", "remove", "count"
          want_args(name, args, 1, 1)
          hits = []
          recv.each_with_index { |e, i| hits.push(i) if eq?(e, args[0]) }
          return hits.size if meth == "count"
          raise ExprError, "#{repr(args[0])} is not in list" if hits.empty?
          return hits[0] if meth == "index"
          recv.delete_at(hits[0])
          return nil
        end
      elsif recv.is_a?(String)
        case meth
        when "upper", "lower", "strip"
          want_args(name, args, 0, 0)
          return recv.upcase if meth == "upper"
          return meth == "lower" ? recv.downcase : recv.strip
        when "startswith", "endswith"
          want_args(name, args, 1, 1)
          raise ExprError, "#{meth}() needs a str" unless args[0].is_a?(String)
          return meth == "startswith" ? recv.start_with?(args[0]) : recv.end_with?(args[0])
        when "join"
          want_args(name, args, 1, 1)
          parts = iter_values(args[0])
          parts.each { |x| raise ExprError, "join() needs str items, not #{type_name(x)}" unless x.is_a?(String) }
          return parts.join(recv)
        when "split"
          want_args(name, args, 0, 1)
          return recv.split if args.empty? || args[0].nil?
          raise ExprError, "split() needs a non-empty str" unless args[0].is_a?(String) && !args[0].empty?
          return recv.split(args[0], -1)
        when "replace"
          want_args(name, args, 2, 2)
          raise ExprError, "replace() needs str arguments" unless args[0].is_a?(String) && args[1].is_a?(String)
          return recv.gsub(args[0], args[1])
        end
      elsif recv.is_a?(Hash)
        case meth
        when "get"
          want_args(name, args, 1, 2)
          return recv.key?(args[0]) ? recv[args[0]] : args[1]
        when "keys"
          want_args(name, args, 0, 0)
          return recv.keys
        when "values"
          want_args(name, args, 0, 0)
          return recv.values
        when "items"
          want_args(name, args, 0, 0)
          return recv.keys.map { |k| [k, recv[k]] }
        end
      end
      raise UnsupportedCall, "call to #{name}() not supported on #{type_name(recv)}"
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
      seq.each do |v|
        k = key.nil? ? v : Python.call_value(key, [v], [], store)
        c = order(name == "min" ? "<" : ">", k, best_k)
        next unless name == "min" ? c < 0 : c > 0
        best = v
        best_k = k
      end
      best
    end

    # Python 3 rounds halves to even; with ndigits a float stays a float.
    def self.py_round(x, digits)
      if digits.nil?
        return x if x.is_a?(Integer)
        f = x.floor
        d = x - f
        return f + 1 if d > 0.5 || (d == 0.5 && f % 2 != 0)
        return f
      end
      return x if x.is_a?(Integer) && digits >= 0
      raise ExprError, "round() of an int to negative digits not supported" if x.is_a?(Integer)
      x.round(digits).to_f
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
    # [:comp, :list|:set|:dict, elt, [[:for, target, iter] | [:if, cond]..]].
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
      first = parse_add
      ops = []
      rands = [first]
      while (op = cmp_op)
        ops.push(op)
        rands.push(parse_add)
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
            hi = op?("]") ? nil : parse_test
            expect("]")
            node = [:slice, node, lo, hi]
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
      when :str
        # Adjacent literals concatenate, as in Python.
        s = ""
        while peek[0] == :str
          s += peek[1]
          @pos += 1
        end
        [:lit, s]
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
          items = parse_items(")")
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
          a = [:comp, :list, a, parse_comp] if kw?("for")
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

    def read_string(s, i, toks)
      q = s[i]
      out = ""
      j = i + 1
      while j < s.size
        c = s[j]
        if c == q
          toks.push([:str, out])
          return j + 1
        end
        if c == "\\" && j + 1 < s.size
          e = s[j + 1]
          out += if e == "n"
                   "\n"
                 elsif e == "t"
                   "\t"
                 elsif e == "r"
                   "\r"
                 elsif e == "\\" || e == "'" || e == '"'
                   e
                 else
                   c + e
                 end
          j += 2
        else
          out += c
          j += 1
        end
      end
      raise ExprError, "unterminated string"
    end
  end

  # Ren'Py's `[name]` substitution in dialogue and choice captions, done
  # before text tags are read (expand_text). `[[` is a literal `[`; a
  # backslash pair passes through untouched for expand_text to unescape.
  # Conversions !r !u !l !c apply; a :format spec is logged and dropped.
  def self.interpolate(text, store)
    s = text.to_s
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
        close = s.index("]", i + 1)
        if close.nil?
          out += s[i..]
          break
        end
        out += substitute(s[(i + 1)...close], store)
        i = close + 1
      else
        out += c
        i += 1
      end
    end
    out
  end

  def self.substitute(field, store)
    field, fmt = field.split(":", 2)
    field, conv = field.split("!", 2)
    $stderr.puts "[RENPY] interpolate: format spec :#{fmt} not applied" unless fmt.nil?
    v = Expr.value(field, store)
    str = conv.to_s.include?("r") ? Expr.repr(v) : Expr.to_str(v)
    str = str.upcase if conv.to_s.include?("u")
    str = str.downcase if conv.to_s.include?("l")
    str = str[0].upcase + str[1..] if conv.to_s.include?("c") && !str.empty?
    str
  end


  # A `def` (body: its [indent, text] lines), a lambda (expr: its body
  # node) or, with `builtin`, a name bound to the Expr.builtin of that name.
  # closure is the scope it was defined in; owner the class whose body
  # defined it (for super()); kind a decorator (:static, :classmethod,
  # :property).
  class PyFunc
    attr_reader :name, :params, :defaults, :body, :builtin
    attr_accessor :closure, :star, :dstar, :expr, :owner, :kind

    def initialize(name, params, defaults, body, builtin = nil)
      @name = name
      @params = params
      @defaults = defaults
      @body = body
      @builtin = builtin
    end
  end

  # A `class`: ns holds its body's names (methods, class attributes); base
  # is the single PyClass it inherits from, exc_base the builtin exception
  # it derives from, if any.
  class PyClass
    attr_reader :name, :base, :ns, :exc_base

    def initialize(name, base, ns, exc_base)
      @name = name
      @base = base
      @ns = ns
      @exc_base = exc_base
    end

    # [found, value] of a name on this class or the nearest base holding it.
    def find(attr)
      c = self
      until c.nil?
        return [true, c.ns[attr]] if c.ns.key?(attr)
        c = c.base
      end
      [false, nil]
    end

    def subclass_of?(other)
      c = self
      until c.nil?
        return true if c.equal?(other)
        c = c.base
      end
      false
    end

    # The names `except` matches this class by, or nil when it is not an
    # exception class.
    def exc_names
      names = []
      c = self
      until c.nil?
        names.push(c.name)
        return names + Python.exc_chain(c.exc_base) unless c.exc_base.nil?
        c = c.base
      end
      nil
    end
  end

  class PyInstance
    attr_reader :cls, :attrs

    def initialize(cls)
      @cls = cls
      @attrs = {}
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

  # super(): attribute lookup from start (the defining class's base) bound
  # to obj.
  class PySuper
    attr_reader :start, :obj

    def initialize(start, obj)
      @start = start
      @obj = obj
    end
  end

  # `import random as r`: r's attributes are the dotted builtins of name.
  class PyModule
    attr_reader :name

    def initialize(name)
      @name = name
    end
  end

  # One function call's names: its locals, then the scope it was defined in
  # (the store, Python's globals, or an enclosing call's Scope). Dotted names
  # (persistent.x) and `global` ones write the store.
  class Scope
    attr_reader :globals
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
      @locals.key?(name) || @globals.key?(name)
    end

    def [](name)
      @locals.key?(name) ? @locals[name] : @globals[name]
    end

    def []=(name, v)
      if @global_names[name]
        root[name] = v
      elsif name.include?(".")
        @globals[name] = v
      else
        @locals[name] = v
      end
    end

    def declare_global(name)
      @global_names[name] = true
    end
  end

  # Statement-level Python: `python:` / `init python:` block bodies and `$`
  # lines. Runs assignments (= += -= *= /= //= %=, chained) to names,
  # attributes, subscripts, slices and tuples, bare calls, `pass`,
  # if/elif/else, for/while (with else) and break/continue, `def` with
  # return, `class`, try/except/else/finally and raise, `global`, and imports
  # of the modules the subset provides. Any other line (with, an unknown
  # module, a call outside Expr.call) is logged and skipped, with its body.
  module Python
    # A loop stops (logged) past this many passes rather than hang the game.
    MAX_LOOP = 100_000
    # Each Python call nests many Ruby frames; stop well before the VM does.
    MAX_DEPTH = 64
    # Modules whose names Expr already provides: importing one is a no-op.
    MODULES = %w[renpy random store].freeze
    RANDOM_NAMES = %w[randint choice random].freeze
    IDENT = /\A[A-Za-z_]\w*\z/
    DECORATORS = { "staticmethod" => :static, "classmethod" => :classmethod, "property" => :property }.freeze
    # Builtin exceptions, each to its base: what `except Base` also catches.
    EXC_PARENT = { "BaseException" => nil, "Exception" => "BaseException", "ArithmeticError" => "Exception",
                   "ZeroDivisionError" => "ArithmeticError", "OverflowError" => "ArithmeticError",
                   "LookupError" => "Exception", "KeyError" => "LookupError", "IndexError" => "LookupError",
                   "ValueError" => "Exception", "TypeError" => "Exception", "NameError" => "Exception",
                   "AttributeError" => "Exception", "RuntimeError" => "Exception",
                   "RecursionError" => "RuntimeError", "NotImplementedError" => "RuntimeError",
                   "AssertionError" => "Exception", "StopIteration" => "Exception" }.freeze
    # Which Python exception an evaluation failure is, by its message.
    EXC_MESSAGES = [[/\AKeyError/, "KeyError"], [/division by zero/, "ZeroDivisionError"],
                    [/out of range/, "IndexError"], [/is not defined/, "NameError"],
                    [/\AAttributeError/, "AttributeError"], [/recursion depth/, "RecursionError"],
                    [/invalid literal|could not convert|is not in list|empty sequence|empty range|unpack/,
                     "ValueError"]].freeze

    # Runs lines, [indent, text] pairs of one block; returns the names
    # assigned, in order.
    def self.run(lines, store)
      assigned = []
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

    # A statement's evaluation failure: inside `try` it propagates to the
    # handlers; elsewhere it is logged and the statement skipped.
    def self.failure(e, msg)
      raise e if trying? && !e.is_a?(UnsupportedCall)
      $stderr.puts msg
    end

    def self.object?(v)
      v.is_a?(PyInstance) || v.is_a?(PyClass) || v.is_a?(PySuper) || v.is_a?(PyModule)
    end

    def self.callable?(v)
      v.is_a?(PyFunc) || v.is_a?(PyMethod) || v.is_a?(PyClass) || v.is_a?(PyModule)
    end

    # A value that repr() writes and Expr.value reads back: what a save may
    # hold.
    def self.plain?(v)
      return true if v.nil? || v == true || v == false || v.is_a?(Integer) || v.is_a?(Float) || v.is_a?(String)
      if v.is_a?(Array)
        v.each { |e| return false unless plain?(e) }
        return true
      end
      return false unless v.is_a?(Hash)
      v.each { |k, e| return false unless plain?(k) && plain?(e) }
      true
    end

    def self.getattr(v, attr)
      if v.is_a?(PyInstance)
        return v.attrs[attr] if v.attrs.key?(attr)
        return v.cls if attr == "__class__"
        found, x = v.cls.find(attr)
        return bind(x, v, v.cls) if found
      elsif v.is_a?(PyClass)
        return v.name if attr == "__name__"
        found, x = v.find(attr)
        return x.is_a?(PyFunc) && x.kind == :classmethod ? PyMethod.new(v, x) : x if found
      elsif v.is_a?(PySuper)
        found, x = v.start.nil? ? [false, nil] : v.start.find(attr)
        return bind(x, v.obj, v.obj.cls) if found
        return PyMethod.new(v.obj, PyFunc.new("__init__", [], {}, [], "object.__init__")) if attr == "__init__"
      elsif v.is_a?(PyModule)
        return PyModule.new("#{v.name}.#{attr}")
      end
      raise ExprError, "AttributeError: '#{Expr.type_name(v)}' object has no attribute '#{attr}'"
    end

    # A class attribute read through an instance: functions become bound
    # methods unless a decorator says otherwise.
    def self.bind(x, obj, cls)
      return x unless x.is_a?(PyFunc) && x.builtin.nil?
      return x if x.kind == :static
      return PyMethod.new(cls, x) if x.kind == :classmethod
      return invoke(x, [obj], [], nil) if x.kind == :property
      PyMethod.new(obj, x)
    end

    def self.setattr(v, attr, x)
      if v.is_a?(PyInstance)
        v.attrs[attr] = x
      elsif v.is_a?(PyClass)
        v.ns[attr] = x
      else
        raise ExprError, "AttributeError: '#{Expr.type_name(v)}' object attribute '#{attr}' is read-only"
      end
    end

    def self.call_value(f, args, kwargs, store)
      return invoke(f, args, kwargs, store) if f.is_a?(PyFunc)
      return invoke(f.fn, [f.recv] + args, kwargs, store) if f.is_a?(PyMethod)
      return instantiate(f, args, kwargs, store) if f.is_a?(PyClass)
      return Expr.builtin(f.name, args, store, kwargs) if f.is_a?(PyModule)
      raise ExprError, "'#{Expr.type_name(f)}' object is not callable"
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
      PySuper.new(s.fn.owner.base, s[s.fn.params[0]])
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

    # What `except ... as e` binds and str(e) shows: the message without the
    # exception name, or a user exception's instance.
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
        if (m = code.match(/\Aif\s+(.+?)\s*:\s*\z/m))
          i, sig = run_if(lines, i, j, to, m[1], store, assigned)
          return sig unless sig.nil?
          next
        end
        if code.match?(/\Atry\s*:\s*\z/)
          i, sig = run_try(lines, i, j, to, store, assigned)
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
        elsif code.end_with?(":")
          $stderr.puts "[RENPY-PY] skipped: #{code}"
        elsif !code.empty?
          sig = run_simple(code, store, assigned)
        end
        $stderr.puts "[RENPY-PY] skipped: decorator @#{deco} on #{code}" unless deco.nil? || code.start_with?("def")
        deco = nil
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
        if !taken && (cond.nil? || Expr.truthy?(Expr.value(cond, store)))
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
      @trying = (@trying || 0) + 1
      begin
        sig = run_block(lines, i + 1, j, store, assigned)
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        err = e
      ensure
        @trying -= 1
      end
      pending = nil
      begin
        if !err.nil?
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
            $stderr.puts "[RENPY-PY] except #{names[0]}: #{err.is_a?(PyException) ? err.msg : exc_value(err)}"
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
            break
          end
        elsif sig.nil? && !els.nil?
          sig = run_block(lines, els[0] + 1, els[1], store, assigned)
        end
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        pending = e
      end
      unless fin.nil?
        fsig = run_block(lines, fin[0] + 1, fin[1], store, assigned)
        # A return/break in finally discards the exception, as in Python.
        unless fsig.nil?
          sig = fsig
          pending = nil
        end
      end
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
        $stderr.puts "[RENPY-PY] skipped: #{code} (#{e.message})"
        return
      end
      f = PyFunc.new(name, params, defaults, body)
      f.star = star
      f.dstar = dstar
      # Methods see the module's names, not the class body's, as in Python.
      f.closure = store.is_a?(Scope) && store.class_body ? store.globals : store
      unless deco.nil?
        f.kind = DECORATORS[deco]
        $stderr.puts "[RENPY-PY] skipped: decorator @#{deco} (not supported); #{name} left undecorated" if f.kind.nil?
      end
      store[name] = f
      assigned.push(name)
    end

    # `class Name(Base):` runs its body into the class namespace. Single
    # inheritance from a user class or a builtin exception; `object` is no
    # base at all.
    def self.define_class(name, bases, body, code, store, assigned)
      base = nil
      exc_base = nil
      unless bases.empty? || bases == "object"
        if EXC_PARENT.key?(bases)
          exc_base = bases
        else
          begin
            raise ExprError, "more than one base class not supported" if split_top(bases).size > 1
            base = Expr.evaluate(Expr.new(bases).parse, store)
            raise ExprError, "base #{bases} is not a class" unless base.is_a?(PyClass)
          rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
            $stderr.puts "[RENPY-PY] skipped: #{code} (#{e.message})"
            return
          end
        end
      end
      ns = {}
      scope = Scope.new(ns, store)
      scope.class_body = true
      stray(run_block(body, 0, body.size, scope, []))
      cls = PyClass.new(name, base, ns, exc_base)
      ns.each_value { |f| f.owner = cls if f.is_a?(PyFunc) && f.builtin.nil? && f.owner.nil? }
      store[name] = cls
      assigned.push(name)
    end

    # Calls a PyFunc: arguments bind to a fresh local scope over the scope
    # it was defined in.
    def self.invoke(fn, args, kwargs, store)
      return Expr.builtin(fn.builtin, args, store || {}, kwargs) unless fn.builtin.nil?
      locals = bind_args(fn, args, kwargs)
      @depth = 0 if @depth.nil?
      raise ExprError, "maximum recursion depth exceeded in #{fn.name}()" if @depth >= MAX_DEPTH
      parent = fn.closure
      parent = store.is_a?(Scope) ? store.root : store if parent.nil?
      scope = Scope.new(locals, parent || {})
      scope.fn = fn
      sig = nil
      @depth += 1
      begin
        return Expr.evaluate(fn.expr, scope) unless fn.expr.nil?
        sig = run_block(fn.body, 0, fn.body.size, scope, [])
      ensure
        @depth -= 1
      end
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
        target = Expr.new(tuple_src(target_src)).parse
        raise ExprError, "cannot assign to #{target_src}" unless assignable?(target)
      rescue ExprError => e
        $stderr.puts "[RENPY-PY] skipped: #{code} (#{e.message})"
        return [nil, true]
      end
      begin
        seq = Expr.iter_values(Expr.evaluate(Expr.new(tuple_src(iter_src)).parse, store))
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        failure(e, "[RENPY-PY] skipped: #{code} (#{e.message})")
        return [nil, true]
      end
      k = 0
      # By index over the live list: items the body appends are visited too.
      while k < seq.size
        if k >= MAX_LOOP
          $stderr.puts "[RENPY-PY] #{code} stopped after #{MAX_LOOP} passes"
          return [nil, true]
        end
        begin
          assign(target, seq[k], store, assigned)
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
      while Expr.truthy?(Expr.value(cond, store))
        if n >= MAX_LOOP
          $stderr.puts "[RENPY-PY] while #{cond}: stopped after #{MAX_LOOP} passes"
          return [nil, true]
        end
        n += 1
        sig = run_block(lines, i + 1, j, store, assigned)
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
      if (m = code.match(/\Aglobal\s+(.+)\z/m))
        m[1].split(",").each { |n| store.declare_global(n.strip) } if store.is_a?(Scope)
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
      return run_expr(code, store) if parts.nil?
      lhs, op, rhs = parts
      lhss = [lhs]
      # a = b = 0: every target but the last value takes the same value.
      while op == "=" && !(more = split_assign(rhs)).nil? && more[1] == "=" && target?(more[0])
        lhss.push(more[0])
        rhs = more[2]
      end
      targets = nil
      node = nil
      begin
        targets = lhss.map { |l| Expr.new(tuple_src(l)).parse }
        node = Expr.new(tuple_src(rhs)).parse
        targets.each_with_index do |t, k|
          raise ExprError, "cannot assign to #{lhss[k]}" unless assignable?(t) && (op == "=" || t[0] != :list)
        end
      rescue ExprError => e
        $stderr.puts "[RENPY-PY] skipped: #{code} (#{e.message})"
        return nil
      end
      v = nil
      begin
        v = Expr.evaluate(node, store)
        v = augment(op, Expr.evaluate(targets[0], store), v) unless op == "="
      rescue UnsupportedCall => e
        $stderr.puts "[RENPY-PY] skipped: #{code} (#{e.message})"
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
      assignable?(Expr.new(tuple_src(src)).parse)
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
        return PyException.new(exc_chain(m[1]), msg)
      end
      v = Expr.evaluate(Expr.new(src).parse, store)
      v = instantiate(v, [], [], store) if v.is_a?(PyClass)
      if v.is_a?(PyInstance) && !v.cls.exc_names.nil?
        args = v.attrs["args"]
        msg = args.is_a?(Array) && args.empty? ? "" : Expr.to_str(v)
        return PyException.new(v.cls.exc_names, msg, v)
      end
      # `except E as e: ... raise e` re-raises what e was bound to.
      return @handling[-1] if !@handling.nil? && !@handling.empty? && v.equal?(exc_value(@handling[-1]))
      raise ExprError, "exceptions must derive from BaseException, not #{Expr.type_name(v)}"
    end

    # An expression statement: only a call has an effect; a bare string is
    # a docstring.
    def self.run_expr(code, store)
      node = nil
      begin
        node = Expr.new(code).parse
      rescue ExprError => e
        $stderr.puts "[RENPY-PY] skipped: #{code} (#{e.message})"
        return nil
      end
      return nil if node[0] == :lit && node[1].is_a?(String)
      # Outside try a value with no effect is skipped; inside, it is still
      # evaluated, since it may raise (`d[k]` probing for KeyError).
      unless node[0] == :call || node[0] == :mcall || node[0] == :callv || trying?
        $stderr.puts "[RENPY-PY] skipped: #{code} (no effect)"
        return nil
      end
      begin
        Expr.evaluate(node, store)
      rescue UnsupportedCall => e
        $stderr.puts "[RENPY-PY] skipped: #{code} (#{e.message})"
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
      bad = mods.reject { |m| MODULES.include?(m[0]) }.map { |m| m[0] }
      if !names.nil? && mods[0][0] == "random"
        bad = names.reject { |n| RANDOM_NAMES.include?(n[0]) }.map { |n| "random.#{n[0]}" }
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
      elsif mods[0][0] == "random"
        names.each do |n|
          as = n[1] || n[0]
          store[as] = PyFunc.new(as, [], {}, [], "random.#{n[0]}")
          assigned.push(as)
        end
      end
      $stderr.puts "[RENPY-PY] #{code}: provided by the subset"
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
        a, b = Expr.slice_bounds(c.size, lo, hi)
        c[a, b - a] = Expr.iter_values(v).dup
      else
        vals = Expr.iter_values(v)
        raise ExprError, "cannot unpack #{vals.size} values into #{node[1].size}" unless vals.size == node[1].size
        node[1].each_with_index { |t, k| assign(t, vals[k], store, assigned) }
      end
    end

    def self.set_item(c, k, v)
      if c.is_a?(Hash)
        c[k] = v
        return
      end
      raise ExprError, "'#{Expr.type_name(c)}' object does not support item assignment" unless c.is_a?(Array)
      i = Expr.int_arg(k)
      i += c.size if i < 0
      raise ExprError, "list assignment index out of range" if i < 0 || i >= c.size
      c[i] = v
    end

    # list += list extends in place, as Python's does.
    def self.augment(op, cur, v)
      return cur.concat(v) if op == "+" && cur.is_a?(Array) && v.is_a?(Array)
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

    # A bare tuple (`b, a`) parenthesised so Expr reads it as one value.
    def self.tuple_src(s)
      top_level(s).each { |k| return "(#{s})" if s[k] == "," }
      s
    end

    # [target, op, value] for the first top-level assignment in code (op "="
    # or the augmented operator), or nil when it is not an assignment.
    def self.split_assign(code)
      top_level(code).each do |k|
        next unless code[k] == "="
        prev = k > 0 ? code[k - 1] : ""
        # ==, !=, <=, >= compare; the second = of == is skipped by its prev.
        next if code[k + 1] == "=" || prev == "=" || prev == "!" || prev == "<" || prev == ">"
        op = "="
        cut = k
        if prev == "+" || prev == "-" || prev == "*" || prev == "%" || prev == "/"
          op = prev
          cut = k - 1
          if prev == "/" && k > 1 && code[k - 2] == "/"
            op = "//"
            cut = k - 2
          end
        end
        return [code[0...cut].strip, op, code[(k + 1)..].strip]
      end
      nil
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

  # Whether a store name belongs in a save slot: persistent fields live in
  # their own file; functions, modules, classes and objects have no repr to
  # read back (an object is logged, once per name, as left out).
  def self.slot_var?(name, v)
    return false if name.start_with?("persistent.") || v.is_a?(PyFunc) || v.is_a?(PyModule)
    return true if Python.plain?(v)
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
