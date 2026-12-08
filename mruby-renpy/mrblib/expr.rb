# The slice of Python a Ren'Py script needs for game state: `if`/`while`
# conditions, menu choice conditions, `$`/`default`/`define` right-hand
# sides and `[var]` interpolation. Python values map onto Ruby ones: None
# nil, True/False true/false, int Integer, float Float, str String, list and
# tuple Array, dict Hash. Calls reach the builtins and methods in
# Expr.call / Expr.method_call and `def`s in the store (Renpy::PyFunc);
# anything else is UnsupportedCall.
#
# Pure Ruby in the mruby/CRuby common subset (see script.rb), so the CRuby
# harness and the per-gem tests exercise this exact source.
module Renpy
  class ExprError < Error; end
  # A call outside the supported builtins: a python statement holding one is
  # skipped whole rather than run with a None in its place.
  class UnsupportedCall < ExprError; end

  class Expr
    TWO_CHAR_OPS = %w[== != <= >= //].freeze
    # `=` only for keyword arguments; anywhere else the parser rejects it.
    ONE_CHAR_OPS = %w[+ - * / % ( ) [ ] { } : , < > =].freeze
    # range() builds a list; past this it is refused rather than allocated.
    MAX_RANGE = 1_000_000
    CMP_OPS = %w[== != < <= > >=].freeze
    # Words the grammar owns; a bare one where a value belongs is an error.
    RESERVED = %w[and or not in is].freeze

    # The value of `src` against `store`, or nil (None) after logging when
    # the source is outside the subset or fails the way Python would raise.
    def self.value(src, store)
      evaluate(new(src).parse, store)
    rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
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
        args = node[2].map { |n| evaluate(n, store) }
        call(node[1], args, store, node[3].map { |k, n| [k, evaluate(n, store)] })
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
      return nil if name.start_with?("persistent.")
      raise ExprError, "name '#{name}' is not defined"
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
      n = c.size
      a = lo.nil? ? 0 : int_arg(lo)
      b = hi.nil? ? n : int_arg(hi)
      a += n if a < 0
      b += n if b < 0
      a = 0 if a < 0
      a = n if a > n
      b = n if b > n
      b > a ? c[a, b - a] : c[0, 0]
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

    # A user `def` in the store, then the safe builtins; a dotted name not
    # listed here is a method on the store value its prefix names. Keywords
    # reach user functions; of the builtins only round() takes one.
    def self.call(name, args, store, kwargs = [])
      f = store[name]
      return Python.invoke(f, args, kwargs, store) if f.is_a?(PyFunc)
      unless kwargs.empty?
        raise ExprError, "#{name}() takes no keyword arguments" unless name == "round" && args.size == 1 &&
                                                                       kwargs.size == 1 && kwargs[0][0] == "ndigits"
        args += [kwargs[0][1]]
      end
      case name
      when "len"
        want_args(name, args, 1, 1)
        v = args[0]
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
        extreme(name, args)
      when "round"
        want_args(name, args, 1, 2)
        py_round(num(args[0]), args.size > 1 ? int_arg(args[1]) : nil)
      when "range"
        range(args)
      when "list"
        want_args(name, args, 0, 1)
        args.empty? ? [] : iter_values(args[0]).dup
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
      else
        dot = name.rindex(".")
        recv = dot.nil? ? nil : name[0...dot]
        raise UnsupportedCall, "call to #{name}() not supported" unless !recv.nil? && store.key?(recv)
        method_call(store[recv], name[(dot + 1)..], args, name)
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

    def self.extreme(name, args)
      raise ExprError, "#{name}() expected at least 1 argument" if args.empty?
      seq = args
      if args.size == 1
        seq = args[0]
        seq = seq.keys if seq.is_a?(Hash)
        raise ExprError, "#{type_name(seq)} object is not iterable" unless seq.is_a?(Array)
        raise ExprError, "#{name}() arg is an empty sequence" if seq.empty?
      end
      best = seq[0]
      seq.each do |v|
        c = order(name == "min" ? "<" : ">", v, best)
        best = v if name == "min" ? c < 0 : c > 0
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
    # [:dict, [[k, v]..]], [:index, n, i], [:slice, n, lo, hi],
    # [:call, name, [arg..], [[kw, arg]..]], [:not|:neg|:pos, n], [:and|:or, a, b],
    # [:bin, op, a, b], [:cmp, [op..], [n..]].
    def parse
      node = parse_or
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
      parse_primary
    end

    # An atom and its subscripts/slices: x[i], x[a:b], f(x)[0].
    def parse_primary
      node = parse_atom
      while op?("[")
        @pos += 1
        lo = op?(":") ? nil : parse_or
        if op?(":")
          @pos += 1
          hi = op?("]") ? nil : parse_or
          expect("]")
          node = [:slice, node, lo, hi]
        else
          expect("]")
          node = [:index, node, lo]
        end
      end
      node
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
          # (x) is grouping; (x,) and (x, y) are tuples, read as lists.
          return items[0] if items.size == 1 && !@trailing_comma
          return [:list, items]
        end
        if t[1] == "["
          @pos += 1
          return [:list, parse_items("]")]
        end
        if t[1] == "{"
          @pos += 1
          return [:dict, parse_pairs]
        end
        raise ExprError, "unexpected #{t[1]}"
      else
        raise ExprError, "unexpected end of expression"
      end
    end

    # Comma-separated expressions up to `close`, consumed; @trailing_comma
    # records whether the last one was followed by a comma.
    def parse_items(close)
      items = []
      @trailing_comma = false
      until op?(close)
        items.push(parse_or)
        @trailing_comma = false
        break unless op?(",")
        @pos += 1
        @trailing_comma = true
      end
      expect(close)
      items
    end

    # Call arguments up to `)`, consumed: [positional, [[name, value]..]].
    def parse_args
      args = []
      kw = []
      until op?(")")
        nxt = @toks[@pos + 1]
        if peek[0] == :name && nxt[0] == :op && nxt[1] == "="
          name = peek[1]
          @pos += 2
          kw.push([name, parse_or])
        else
          raise ExprError, "positional argument follows keyword argument" unless kw.empty?
          args.push(parse_or)
        end
        break unless op?(",")
        @pos += 1
      end
      expect(")")
      [args, kw]
    end

    # `key: value` pairs up to `}`, consumed.
    def parse_pairs
      pairs = []
      until op?("}")
        k = parse_or
        expect(":")
        pairs.push([k, parse_or])
        break unless op?(",")
        @pos += 1
      end
      expect("}")
      pairs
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


  # A `def` (body: its [indent, text] lines) or, with `builtin`, a name that
  # `from random import ...` bound to the Expr.call builtin of that name.
  class PyFunc
    attr_reader :name, :params, :defaults, :body, :builtin

    def initialize(name, params, defaults, body, builtin = nil)
      @name = name
      @params = params
      @defaults = defaults
      @body = body
      @builtin = builtin
    end
  end

  # One function call's names: its locals, then the store (Python's
  # globals). Dotted names (persistent.x) and `global` ones write the store.
  class Scope
    attr_reader :globals

    def initialize(locals, globals)
      @locals = locals
      @globals = globals
      @global_names = {}
    end

    def key?(name)
      @locals.key?(name) || @globals.key?(name)
    end

    def [](name)
      @locals.key?(name) ? @locals[name] : @globals[name]
    end

    def []=(name, v)
      if @global_names[name] || name.include?(".")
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
  # lines. Runs assignments (= += -= *= /= //= %=) to names, subscripts and
  # tuples, bare calls, `pass`, if/elif/else, for/while with break/continue,
  # `def` with return, `global`, and imports of the modules the subset
  # provides. Any other line (class, try, with, an unknown module, a call
  # outside Expr.call) is logged and skipped, with its indented body.
  module Python
    # A loop stops (logged) past this many passes rather than hang the game.
    MAX_LOOP = 100_000
    # Each Python call nests many Ruby frames; stop well before the VM does.
    MAX_DEPTH = 64
    # Modules whose names Expr already provides: importing one is a no-op.
    MODULES = %w[renpy random store].freeze
    RANDOM_NAMES = %w[randint choice random].freeze
    IDENT = /\A[A-Za-z_]\w*\z/

    # Runs lines, [indent, text] pairs of one block; returns the names
    # assigned, in order.
    def self.run(lines, store)
      assigned = []
      stray(run_block(lines, 0, lines.size, store, assigned))
      assigned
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
      while i < to
        code = strip_comment(lines[i][1])
        j = body_end(lines, i, to)
        sig = nil
        if (m = code.match(/\Aif\s+(.+?)\s*:\s*\z/m))
          i, sig = run_if(lines, i, j, to, m[1], store, assigned)
          return sig unless sig.nil?
          next
        end
        if (m = code.match(/\Adef\s+([A-Za-z_]\w*)\s*\((.*)\)\s*(->.*)?:\s*\z/m))
          define(m[1], m[2], lines[(i + 1)...j], code, store, assigned)
        elsif (m = code.match(/\Afor\s+(.+?)\s+in\s+(.+?)\s*:\s*\z/m))
          sig = run_for(m[1], m[2], lines, i, j, code, store, assigned)
        elsif (m = code.match(/\Awhile\s+(.+?)\s*:\s*\z/m))
          sig = run_while(m[1], lines, i, j, store, assigned)
        elsif code.end_with?(":")
          $stderr.puts "[RENPY-PY] skipped: #{code}"
        elsif !code.empty?
          sig = run_simple(code, store, assigned)
        end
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

    # Defaults are evaluated once, here, as Python does.
    def self.define(name, params_src, body, code, store, assigned)
      params = []
      defaults = {}
      begin
        split_top(params_src).each do |p|
          next if p.strip.empty?
          pname, dflt = p.split("=", 2)
          pname = pname.strip
          raise ExprError, "parameter #{p.strip} not supported" unless pname.match?(IDENT)
          params.push(pname)
          defaults[pname] = Expr.evaluate(Expr.new(dflt).parse, store) unless dflt.nil?
        end
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        $stderr.puts "[RENPY-PY] skipped: #{code} (#{e.message})"
        return
      end
      store[name] = PyFunc.new(name, params, defaults, body)
      assigned.push(name)
    end

    # Calls a PyFunc: arguments bind to a fresh local scope over the store.
    def self.invoke(fn, args, kwargs, store)
      return Expr.call(fn.builtin, args, store, kwargs) unless fn.builtin.nil?
      raise ExprError, "#{fn.name}() takes #{fn.params.size} arguments (#{args.size} given)" if args.size > fn.params.size
      locals = {}
      args.each_with_index { |v, k| locals[fn.params[k]] = v }
      kwargs.each do |k, v|
        raise ExprError, "#{fn.name}() got an unexpected keyword argument '#{k}'" unless fn.params.include?(k)
        raise ExprError, "#{fn.name}() got multiple values for argument '#{k}'" if locals.key?(k)
        locals[k] = v
      end
      fn.params.each do |p|
        next if locals.key?(p)
        raise ExprError, "#{fn.name}() missing argument '#{p}'" unless fn.defaults.key?(p)
        locals[p] = fn.defaults[p]
      end
      @depth = 0 if @depth.nil?
      raise ExprError, "maximum recursion depth exceeded in #{fn.name}()" if @depth >= MAX_DEPTH
      globals = store.is_a?(Scope) ? store.globals : store
      @depth += 1
      begin
        sig = run_block(fn.body, 0, fn.body.size, Scope.new(locals, globals), [])
      ensure
        @depth -= 1
      end
      return sig[1] if !sig.nil? && sig[0] == :return
      stray(sig)
      nil
    end

    def self.run_for(target_src, iter_src, lines, i, j, code, store, assigned)
      target = nil
      seq = nil
      begin
        target = Expr.new(tuple_src(target_src)).parse
        raise ExprError, "cannot assign to #{target_src}" unless assignable?(target)
        seq = Expr.iter_values(Expr.evaluate(Expr.new(tuple_src(iter_src)).parse, store))
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        $stderr.puts "[RENPY-PY] skipped: #{code} (#{e.message})"
        return nil
      end
      k = 0
      # By index over the live list: items the body appends are visited too.
      while k < seq.size
        if k >= MAX_LOOP
          $stderr.puts "[RENPY-PY] #{code} stopped after #{MAX_LOOP} passes"
          return nil
        end
        begin
          assign(target, seq[k], store, assigned)
        rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
          $stderr.puts "[RENPY] expr: #{e.message}: #{code}"
          return nil
        end
        k += 1
        sig = run_block(lines, i + 1, j, store, assigned)
        next if sig.nil? || sig[0] == :continue
        return sig[0] == :break ? nil : sig
      end
      nil
    end

    def self.run_while(cond, lines, i, j, store, assigned)
      n = 0
      while Expr.truthy?(Expr.value(cond, store))
        if n >= MAX_LOOP
          $stderr.puts "[RENPY-PY] while #{cond}: stopped after #{MAX_LOOP} passes"
          return nil
        end
        n += 1
        sig = run_block(lines, i + 1, j, store, assigned)
        next if sig.nil? || sig[0] == :continue
        return sig[0] == :break ? nil : sig
      end
      nil
    end

    # One simple statement; returns its signal (break/continue/return) or nil.
    def self.run_simple(code, store, assigned)
      return nil if code == "pass"
      return [:break] if code == "break"
      return [:continue] if code == "continue"
      if (m = code.match(/\Areturn\b\s*(.*)\z/m))
        return [:return, m[1].empty? ? nil : Expr.value(tuple_src(m[1]), store)]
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
      target = nil
      node = nil
      begin
        target = Expr.new(tuple_src(lhs)).parse
        node = Expr.new(tuple_src(rhs)).parse
        raise ExprError, "cannot assign to #{lhs}" unless assignable?(target) && (op == "=" || target[0] != :list)
      rescue ExprError => e
        $stderr.puts "[RENPY-PY] skipped: #{code} (#{e.message})"
        return nil
      end
      v = nil
      begin
        v = Expr.evaluate(node, store)
        v = augment(op, Expr.evaluate(target, store), v) unless op == "="
      rescue UnsupportedCall => e
        $stderr.puts "[RENPY-PY] skipped: #{code} (#{e.message})"
        return nil
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        # As Expr.value: a failed right side stores None.
        $stderr.puts "[RENPY] expr: #{e.message}: #{code}"
      end
      begin
        assign(target, v, store, assigned)
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        $stderr.puts "[RENPY] expr: #{e.message}: #{code}"
      end
      nil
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
      if node[0] != :call
        $stderr.puts "[RENPY-PY] skipped: #{code} (no effect)"
        return nil
      end
      begin
        Expr.evaluate(node, store)
      rescue UnsupportedCall => e
        $stderr.puts "[RENPY-PY] skipped: #{code} (#{e.message})"
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        $stderr.puts "[RENPY] expr: #{e.message}: #{code}"
      end
      nil
    end

    # `import m, ...` (names nil) or `from m import names`. Only the modules
    # Expr already serves pass; `from random import` binds its builtins.
    def self.import(code, mods, names, store, assigned)
      bad = mods.reject { |m| MODULES.include?(m) }
      if !names.nil? && mods[0] == "random"
        bad = names.reject { |n| RANDOM_NAMES.include?(n) }.map { |n| "random.#{n}" }
      elsif !names.nil? && mods[0] == "renpy"
        bad = names.map { |n| "renpy.#{n}" }
      end
      unless bad.empty?
        $stderr.puts "[RENPY-PY] skipped: #{code} (#{bad.join(', ')} not provided)"
        return
      end
      if !names.nil? && mods[0] == "random"
        names.each do |n|
          store[n] = PyFunc.new(n, [], {}, [], "random.#{n}")
          assigned.push(n)
        end
      end
      $stderr.puts "[RENPY-PY] #{code}: provided by the subset"
    end

    def self.assignable?(node)
      return true if node[0] == :name || node[0] == :index
      return false unless node[0] == :list
      node[1].each { |n| return false unless assignable?(n) }
      true
    end

    # Stores v into a name, a subscript, or a tuple/list of targets.
    def self.assign(node, v, store, assigned)
      case node[0]
      when :name
        store[node[1]] = v
        assigned.push(node[1])
      when :index
        set_item(Expr.evaluate(node[1], store), Expr.evaluate(node[2], store), v)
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
  # their own file and functions have no repr to read back.
  def self.slot_var?(name, v)
    !name.start_with?("persistent.") && !v.is_a?(PyFunc)
  end

  def self.persistent_lines(store)
    out = []
    store.each { |name, v| out.push("#{name}:#{Expr.repr(v)}") if name.start_with?("persistent.") && !v.is_a?(PyFunc) }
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
