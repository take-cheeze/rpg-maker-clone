# encoding: UTF-8
#
# OPTIONAL tiny tree-walk evaluator seed for the TJS2 common-core AST produced
# by tjs_parser.rb. It executes ONLY the parser's own node arrays through an
# explicit, closed `case` dispatch -- it never uses Ruby `eval`, `send`,
# `const_get` or `method_missing` on TJS source/text, and it exposes no krkr
# builtins (no KAGParser/System/Storages).
#
# Supported seed: literals, variable read/define/assign, arithmetic/comparison/
# logical operators (including ternary `?:`, nullish coalescing `??`, optional
# chaining `?.` and exponentiation `**`), if/else, while and C-style for loops
# (break/continue with correct return propagation), for...in enumeration over
# ordered Dictionary/Object (and Array indices), for...of enumeration over
# Array elements (and Hash values), function declarations +
# expressions + calls + return, Array/Object literals, TJS2 ordered Dictionary
# `%[k,v,...]` literals with member/index read+write, and member `.` / index
# `[]` access.
#
# Parsed-but-not-executed by this seed (raise InterpreterError if reached):
# classes (beyond basic class/new/this/method/field), prototypes, property
# accessor definitions, Dictionary methods and krkr builtins
# (KAGParser/System/Storages/Math), full loose-JS
# coercion edge cases, KAG3<->TJS embedding, bytecode, and any
# skipped/unknown/error node. Those are later interpreter slices; the parser
# still models them. This is an interpreter seed, NOT the KiriKiri2/KAG3 runtime.

require_relative 'tjs_parser'

module TjsInterpreter
  class InterpreterError < StandardError; end

  # Internal signal used to unwind a function body on `return`.
  class ReturnSignal < StandardError
    attr_reader :value
    def initialize(value)
      @value = value
      super('return')
    end
  end

  # Loop-control signals raised by `break`/`continue` from `execute`. Only the
  # nearest enclosing while/for loop rescues them. They are deliberately
  # separate from ReturnSignal so a `return` inside a loop is NOT swallowed and
  # keeps unwinding to the enclosing function boundary.
  class BreakSignal < StandardError; end
  class ContinueSignal < StandardError; end

  # A user-defined TJS function: parameter names, body block node and the
  # lexical closure Scope it was defined in.
  class TjsFunction
    attr_reader :name, :params, :body, :closure
    def initialize(name, params, body, closure)
      @name = name
      @params = params
      @body = body
      @closure = closure
    end
  end

  # A native (Ruby-implemented) callable exposed to TJS2 code. Used for the
  # small set of krkr builtins the seed provides (Debug.message) and for
  # Dictionary methods (count, assign, clear, remove) dispatched on Hash
  # receivers. `callable` is a Proc taking (args, scope) or just (args).
  class NativeFunction
    attr_reader :name, :callable, :method_name, :bound_receiver
    def initialize(name, callable, method_name = nil, bound_receiver = nil)
      @name = name
      @callable = callable
      @method_name = method_name
      @bound_receiver = bound_receiver
    end
  end

  # Lexical scope chain. `var` is function-scoped in the modelled subset, so
  # blocks share the enclosing function/global scope.
  class Scope
    attr_accessor :this_obj
    def initialize(parent)
      @vars = {}
      @parent = parent
      @this_obj = nil
    end

    def define(name, value)
      @vars[name] = value
    end

    def has?(name)
      @vars.key?(name) || (@parent ? @parent.has?(name) : false)
    end

    def get(name)
      if @vars.key?(name)
        @vars[name]
      elsif @parent
        @parent.get(name)
      end
    end

    def set(name, value)
      if @vars.key?(name)
        @vars[name] = value
      elsif @parent && @parent.has?(name)
        @parent.set(name, value)
      else
        # Assigning an undeclared name behaves like an implicit global in the
        # common subset; the fixture declares everything with `var`.
        @vars[name] = value
      end
    end
  end

  # Convenience: run a program node and return the Interpreter (use #lookup to
  # read top-level variables).
  def self.run(program_node)
    Interpreter.new.run(program_node)
  end

  class Interpreter
    attr_reader :global
    attr_reader :classes

    def initialize
      @global = Scope.new(nil)
      @classes = {}
      seed_builtins(@global)
    end

    def seed_builtins(scope)
      # Debug.message(...) -- log to stderr, mirroring krkr's Debug.message.
      debug = {}
      debug['message'] = NativeFunction.new('Debug.message',
        lambda { |args, _scope| $stderr.puts args.map { |a| a.nil? ? 'void' : a.to_s }.join(' '); nil })
      scope.define('Debug', debug)

      # Scripts -- execStorage/dump are krkr builtins not implemented in the seed.
      scripts = {}
      scripts['execStorage'] = NativeFunction.new('Scripts.execStorage',
        lambda { |args, _scope| raise InterpreterError, 'eval seed does not support Scripts.execStorage yet' })
      scripts['dump'] = NativeFunction.new('Scripts.dump',
        lambda { |args, _scope| raise InterpreterError, 'eval seed does not support Scripts.dump yet' })
      scope.define('Scripts', scripts)

      # Dictionary -- a small set of static helpers. Dictionary.assign is the
      # one used by the KRKRZ corpus (assigns keys from a source Hash).
      dictionary = {}
      %w[count clear remove assign].each do |m|
        dictionary[m] = NativeFunction.new("Dictionary.#{m}", nil, m, nil)
      end
      scope.define('Dictionary', dictionary)
    end

    def run(program_node)
      body = program_node.is_a?(Array) && program_node[0] == :program ? program_node[1] : []
      execute_stmts(body, @global)
      self
    end

    # Read a top-level (global) variable after run.
    def lookup(name)
      @global.get(name)
    end

    private

    # JS/TJS-style truthiness: false, nil, 0 and "" are falsy; arrays/objects
    # and all other values are truthy. (Ruby itself only treats false/nil as
    # falsy, so 0 and "" need explicit handling.)
    def truthy?(value)
      case value
      when false, nil then false
      when 0 then false # Numeric#=== also matches 0.0
      when '' then false
      else true
      end
    end

    # --- statements -----------------------------------------------------------

    def execute_stmts(stmts, scope)
      (stmts || []).each { |stmt| execute(stmt, scope) }
    end

    def execute(node, scope)
      return nil if node.nil?

      kind = node[0]
      case kind
      when :block
        execute_stmts(node[1], scope)
      when :var
        execute_var(node, scope)
      when :expr_stmt
        evaluate(node[1], scope)
      when :if
        execute_if(node, scope)
      when :while
        execute_while(node, scope)
      when :do_while
        execute_do_while(node, scope)
      when :for
        execute_for(node, scope)
      when :switch
        execute_switch(node, scope)
      when :class
        execute_class(node, scope)
      when :property
        # Top-level property without a class context: skip as residual.
        nil
      when :try
        execute_try(node, scope)
      when :throw
        execute_throw(node, scope)
      when :for_in
        execute_for_in(node, scope)
      when :for_of
        execute_for_of(node, scope)
      when :return
        value = node[1] ? evaluate(node[1], scope) : nil
        raise ReturnSignal.new(value)
      when :function
        define_function(node, scope)
      when :break
        raise BreakSignal
      when :invalidate
        execute_invalidate(node, scope)
      when :continue
        raise ContinueSignal
      else
        # :new/:skip_stmt/:error_stmt/:unknown_expr/... are parsed but not
        # executed in this seed. Never guess semantics.
        raise InterpreterError, "eval seed cannot execute #{kind.inspect} nodes yet"
      end
    end

    def execute_class(node, scope)
      # [:class, name, base_or_nil, body, line]
      name = node[1]
      base = node[2]
      body = node[3]
      cls = { :name => name, :base => base, :methods => {}, :fields => [], :getters => {}, :setters => {} }
      if body && body.is_a?(Array) && body[0] == :block
        (body[1] || []).each do |st|
          next unless st.is_a?(Array)
          if st[0] == :function
            cls[:methods][st[1]] = st
            cls[:methods]['constructor'] = st if st[1] == name
          elsif st[0] == :var
            (st[1] || []).each do |decl|
              fname = decl.is_a?(Array) ? decl[0] : decl
              cls[:fields] << fname if fname
            end
          elsif st[0] == :property
            prop_name = st[1]
            getter = st[2]
            setter = st[3]
            cls[:getters][prop_name] = getter if getter
            cls[:setters][prop_name] = setter if setter
          end
        end
      end
      self.classes[name] = cls
    end

    def execute_invalidate(node, scope)
      # [:invalidate, expr, line]
      obj = evaluate(node[1], scope)
      return unless obj.is_a?(Hash) && obj.key?('__class__')
      cls = self.classes[obj['__class__']]
      return unless cls
      # Call finalize if it exists
      if cls[:methods].key?('finalize')
        method_node = cls[:methods]['finalize']
        fn_scope = Scope.new(@global)
        fn_scope.this_obj = obj
        fn_scope.define('this', obj)
        body = method_node[3]
        begin
          execute(body.is_a?(Array) ? body : [body], fn_scope) if body
        rescue ReturnSignal => sig
        rescue StandardError => e
        end
      end
      # Remove from class registry? In real TJS2, invalidate destroys the object.
      # For the seed, we just call finalize. The object remains in scope.
    end

    def execute_var(node, scope)
      declarators = node[1] || []
      declarators.each do |name, init_node|
        value = init_node ? evaluate(init_node, scope) : nil
        scope.define(name, value) if name
      end
    end

    def execute_if(node, scope)
      # [:if, cond, then_stmt, else_stmt, line]
      if truthy?(evaluate(node[1], scope))
        execute(node[2], scope) if node[2]
      elsif node[3]
        execute(node[3], scope)
      end
    end

    def execute_while(node, scope)
      # [:while, cond, body, line]
      cond = node[1]
      body = node[2]
      loop do
        break unless truthy?(evaluate(cond, scope))
        begin
          execute(body, scope) if body
        rescue BreakSignal
          break
        rescue ContinueSignal
          # `continue`: end this iteration; the loop re-checks the condition.
        end
      end
    end

    def execute_for(node, scope)
      # [:for, init, cond, update, body, line]
      # init is a :var statement node, a raw expression node, or nil. cond and
      # update are expressions; a nil cond is an empty condition (always on,
      # as in `for (;;)`).
      init = node[1]
      cond = node[2]
      update = node[3]
      body = node[4]

      if init
        if init[0] == :var
          execute(init, scope) # var declaration is a statement
        else
          evaluate(init, scope) # expression init, e.g. `i = 0`
        end
      end

      loop do
        break if cond && !truthy?(evaluate(cond, scope))
        begin
          execute(body, scope) if body
        rescue BreakSignal
          break
        rescue ContinueSignal
          # `continue` in a for loop jumps to the update expression below.
        end
        # Reached on normal body completion and after `continue`; skipped by
        # `break` and by an unrescued ReturnSignal propagating out.
        evaluate(update, scope) if update
      end
    end

    def execute_do_while(node, scope)
      # [:do_while, body, cond, line]
      body = node[1]
      cond = node[2]
      loop do
        begin
          execute(body, scope) if body
        rescue BreakSignal
          break
        rescue ContinueSignal
        end
        break unless truthy?(evaluate(cond, scope))
      end
    end

    def execute_switch(node, scope)
      # [:switch, expr, cases, line]
      expr = evaluate(node[1], scope)
      cases = node[2] || []
      start_idx = nil
      cases.each_with_index do |c, i|
        next unless c && c[0] == :case
        if expr == evaluate(c[1], scope)
          start_idx = i
          break
        end
      end
      if start_idx.nil?
        cases.each_with_index do |c, i|
          if c && c[0] == :default
            start_idx = i
            break
          end
        end
      end
      return if start_idx.nil?

      i = start_idx
      while i < cases.size
        c = cases[i]
        stmts = (c[0] == :case ? c[2] : c[1]) || []
        begin
          execute_stmts(stmts, scope)
        rescue BreakSignal
          break
        rescue ContinueSignal
          break
        end
        i += 1
      end
    end

    def execute_try(node, scope)
      # [:try, try_body, catch_param, catch_body, finally_body, line]
      try_body = node[1]
      catch_param = node[2]
      catch_body = node[3]
      finally_body = node[4]
      thrown = nil
      begin
        execute(try_body, scope) if try_body
      rescue StandardError => e
        thrown = e
        if catch_body
          scope.define(catch_param, e.message) if catch_param
          execute(catch_body, scope)
        end
      end
      execute(finally_body, scope) if finally_body
    end

    def execute_throw(node, scope)
      # [:throw, expr_or_nil, line]
      value = node[1] ? evaluate(node[1], scope) : nil
      raise StandardError, value.to_s
    end

    def execute_for_in(node, scope)
      # [:for_in, var_name, has_var, iterable, body, line]
      var_name = node[1]
      has_var = node[2]
      iterable = node[3]
      body = node[4]

      obj = evaluate(iterable, scope)

      # Hoist the loop variable like `var` (function-scoped) so it survives an
      # empty iteration and matches the existing `var` semantics.
      scope.define(var_name, nil) unless scope.has?(var_name)

      keys =
        case obj
        when Hash then obj.keys
        when Array then (0...obj.length).to_a
        else nil
        end

      if keys.nil?
        raise InterpreterError, "for...in requires an object/array receiver"
      end

      keys.each do |key|
        scope.set(var_name, key)
        begin
          execute(body, scope) if body
        rescue BreakSignal
          break
        rescue ContinueSignal
          # `continue`: advance to the next enumerated key.
        end
      end
    end

    def execute_for_of(node, scope)
      # [:for_of, var_name, has_var, iterable, body, line]
      var_name = node[1]
      has_var = node[2]
      iterable = node[3]
      body = node[4]

      obj = evaluate(iterable, scope)

      scope.define(var_name, nil) unless scope.has?(var_name)

      values =
        case obj
        when Array then obj
        when Hash then obj.values
        else nil
        end

      if values.nil?
        raise InterpreterError, "for...of requires an iterable (Array) receiver"
      end

      values.each do |value|
        scope.set(var_name, value)
        begin
          execute(body, scope) if body
        rescue BreakSignal
          break
        rescue ContinueSignal
          # `continue`: advance to the next value.
        end
      end
    end

    def define_function(node, scope)
      # [:function, name, params, body_block, line]
      fn = TjsFunction.new(node[1], node[2] || [], node[3], scope)
      scope.define(node[1], fn) if node[1]
      fn
    end

    # --- expressions ----------------------------------------------------------

    def evaluate_new(node, scope)
      # [:new, callee, line] where callee may be [:call, [:ref, name, line], args..., line]
      callee = node[1]
      args_container = node[2]
      class_name = nil
      args_nodes = []
      if callee && callee.is_a?(Array) && callee[0] == :ref
        class_name = callee[1]
      end
      if args_container.is_a?(Array)
        if args_container[0] == :block
          args_nodes = args_container[1] || []
        elsif args_container.all? { |a| a.is_a?(Array) }
          args_nodes = args_container
        end
      end
      cls = self.classes[class_name]
      return nil unless cls
      instance = { '__class__' => class_name }
      (cls[:fields] || []).each { |f| instance[f] = nil unless instance.key?(f) }
      ctor = cls[:methods][class_name] || cls[:methods]['constructor']
      if ctor
        args = args_nodes.map { |an| evaluate(an, scope) }
        fn_scope = Scope.new(@global)
        fn_scope.this_obj = instance
        params = []
        (ctor[2] || []).each do |pp|
          if pp.is_a?(Array)
            params << pp[0]
          elsif pp.is_a?(String)
            params << pp
          end
        end
        params.each_with_index do |pname, i|
          next if pname.nil? || pname.to_s.empty?
          fn_scope.define(pname, i < args.size ? args[i] : nil)
        end
        fn_scope.define('this', instance)
        body = ctor[3]
        begin
          execute(body.is_a?(Array) ? body : [body], fn_scope) if body
        rescue ReturnSignal => sig
        rescue StandardError => e
        end
      end
      instance
    end

    def evaluate(node, scope)
      return nil if node.nil?

      kind = node[0]
      case kind
      when :literal then node[1]
      when :regex then raise InterpreterError, 'eval seed does not support regex literals yet'
      when :ref then scope.get(node[1])
      when :this_expr then scope.this_obj
      when :super_expr then scope.this_obj
      when :array then evaluate_array(node, scope)
      when :object then evaluate_object(node, scope)
      when :dictionary then evaluate_dictionary(node, scope)
      when :function then define_function(node, scope)
      when :member then evaluate_member(node, scope)
      when :index then evaluate_index(node, scope)
      when :opt_chain then evaluate_opt_chain(node, scope)
      when :call then evaluate_call(node, scope)
      when :assign then evaluate_assign(node, scope)
      when :binop then evaluate_binop(node, scope)
      when :ternary then evaluate_ternary(node, scope)
      when :unary then evaluate_unary(node, scope)
      when :postfix then evaluate_postfix(node, scope)
      when :new
        evaluate_new(node, scope)
      when :unknown_expr, :skip_stmt, :error_stmt
        raise InterpreterError, "cannot evaluate recovered/unsupported node #{kind.inspect}"
      else
        raise InterpreterError, "eval seed: unknown expression #{kind.inspect}"
      end
    end

    def evaluate_array(node, scope)
      # [:array, elements, line]
      (node[1] || []).map { |e| e.nil? ? nil : evaluate(e, scope) }
    end

    def evaluate_object(node, scope)
      # [:object, [[key, value_node], ...], line]
      hash = {}
      (node[1] || []).each do |key, value_node|
        hash[key] = evaluate(value_node, scope)
      end
      hash
    end

    def evaluate_dictionary(node, scope)
      # [:dictionary, [[key_expr, value_expr], ...], line]
      # TJS2 ordered Dictionary: keys are arbitrary evaluated expressions
      # (unlike the literal string keys of an Object literal). Ruby Hash keeps
      # insertion order and is shared with the member/index read+write path, so
      # d["k"]/d.k reads and d["k"]=v / d.k=v writes work unchanged.
      hash = {}
      (node[1] || []).each do |key_node, value_node|
        key = evaluate(key_node, scope)
        value = evaluate(value_node, scope)
        hash[key] = value
      end
      hash
    end

    DICTIONARY_METHODS = %w[count clear remove assign].freeze

    def evaluate_member(node, scope)
      # [:member, object_expr, property_name, line]
      is_super = node[1].is_a?(Array) && node[1][0] == :super_expr
      obj = evaluate(node[1], scope)
      prop = node[2]
      # Instance method/field lookup.
      if obj.is_a?(Hash) && obj.key?('__class__')
        cls = self.classes[obj['__class__']]
        if cls
          # super: look up in parent class
          if is_super && cls[:base]
            parent_cls = self.classes[cls[:base]]
            cls = parent_cls if parent_cls
          end
          # method?
          if cls[:methods].key?(prop)
            method_node = cls[:methods][prop]
            return NativeFunction.new(prop, lambda { |args, _s|
              fn_scope = Scope.new(@global)
              fn_scope.this_obj = obj
              params = []
              (method_node[2] || []).each do |pp|
                if pp.is_a?(Array)
                  params << pp[0]
                elsif pp.is_a?(String)
                  params << pp
                end
              end
              params.each_with_index do |pname, i|
                next if pname.nil? || pname.to_s.empty?
                fn_scope.define(pname, i < args.size ? args[i] : nil)
              end
              fn_scope.define('this', obj)
              body = method_node[3]
              begin
                execute(body.is_a?(Array) ? body : [body], fn_scope) if body
              rescue ReturnSignal => sig
                return sig.value
              end
              nil
            })
          end
          # field?
          if (cls[:fields] || []).include?(prop)
            return obj.key?(prop) ? obj[prop] : nil
          end
          # property getter?
          if (cls[:getters] || {}).key?(prop)
            getter = cls[:getters][prop]
            fn_scope = Scope.new(@global)
            fn_scope.this_obj = obj
            fn_scope.define('this', obj)
            begin
              execute(getter.is_a?(Array) ? getter : [getter], fn_scope)
            rescue ReturnSignal => sig
              return sig.value
            end
            return nil
          end
        end
      end
      if obj.is_a?(Hash) && DICTIONARY_METHODS.include?(prop)
        # Bind the method to the receiver so d.count() works.
        NativeFunction.new(prop, lambda { |args, _s| call_dictionary_method(obj, prop, args) }, prop, obj)
      else
        access_member_value(obj, prop)
      end
    end

    def access_member_value(object, prop)
      case object
      when Hash then object[prop]
      when Array then prop == 'length' ? object.length : nil
      else nil
      end
    end

    def evaluate_index(node, scope)
      # [:index, object_expr, index_expr, line]
      object = evaluate(node[1], scope)
      index = evaluate(node[2], scope)
      access_index_value(object, index)
    end

    def access_index_value(object, index)
      if object.is_a?(Array) && index.is_a?(Float) && index == index.to_i
        index = index.to_i
      end
      case object
      when Array, Hash then object[index]
      else nil
      end
    end

    def call_dictionary_method(obj, method, args)
      case method
      when 'count' then obj.size
      when 'clear' then obj.clear; nil
      when 'remove' then obj.delete(args[0]); nil
      when 'assign'
        src = args[0]
        src.each { |k, v| obj[k] = v } if src.is_a?(Hash)
        nil
      else
        raise InterpreterError, "unknown Dictionary method #{method.inspect}"
      end
    end

    def evaluate_opt_chain(node, scope)
      # [:opt_chain, receiver_expr, steps, line]
      # steps: [:member, prop, optional], [:index, index_expr, optional],
      #        [:call, arg_exprs, optional]. An optional step whose current
      #        receiver is null/undefined short-circuits the rest of the chain
      #        to undefined without evaluating remaining index/call arguments.
      value = evaluate(node[1], scope)
      (node[2] || []).each do |step|
        optional = step[2]
        if optional && value.nil?
          return nil
        end

        case step[0]
        when :member
          value = access_member_value(value, step[1])
        when :index
          index = evaluate(step[1], scope)
          value = access_index_value(value, index)
        when :call
          args = (step[1] || []).map { |arg| evaluate(arg, scope) }
          value = invoke_call_value(value, args)
        end
      end
      value
    end

    def evaluate_call(node, scope)
      # [:call, callee_expr, arg_exprs, line]
      callee = evaluate(node[1], scope)
      args = (node[2] || []).map { |arg| evaluate(arg, scope) }
      invoke_call_value(callee, args)
    end

    def invoke_call_value(callee, args)
      case callee
      when TjsFunction
        call_user_function(callee, args)
      when NativeFunction
        if callee.method_name
          recv = callee.bound_receiver
          margs = args
          if recv.nil?
            # unbound: first arg is the receiver
            if args.empty? || !args[0].is_a?(Hash)
              raise InterpreterError, "Dictionary method needs a receiver"
            end
            recv = args[0]
            margs = args[1..-1] || []
          end
          call_dictionary_method(recv, callee.method_name, margs)
        elsif callee.callable
          callee.callable.call(args, @global)
        else
          raise InterpreterError, "call of non-function / unsupported builtin (#{callee.class})"
        end
      else
        # This is where krkr builtins (KAGParser/System/Storages) would be
        # reached; the seed intentionally provides none. An optional-chain
        # null receiver short-circuits before reaching this raise.
        raise InterpreterError, "call of non-function / unsupported builtin (#{callee.class})"
      end
    end

    def evaluate_ternary(node, scope)
      # [:ternary, cond_expr, then_expr, else_expr, line]
      if truthy?(evaluate(node[1], scope))
        evaluate(node[2], scope)
      else
        evaluate(node[3], scope)
      end
    end

    def call_user_function(function, args)
      fn_scope = Scope.new(function.closure)
      function.params.each_with_index do |param, i|
        param_name = param.is_a?(Array) ? param[0] : param
        default_node = param.is_a?(Array) ? param[1] : nil
        next if param_name.nil?
        if i < args.size && !args[i].nil?
          value = args[i]
        elsif i < args.size && args[i].nil? && default_node
          value = evaluate(default_node, fn_scope)
        elsif i < args.size
          value = args[i]
        elsif default_node
          value = evaluate(default_node, fn_scope)
        else
          value = nil
        end
        fn_scope.define(param_name, value)
      end

      begin
        body_stmts = function.body.is_a?(Array) ? function.body[1] : []
        execute_stmts(body_stmts, fn_scope)
      rescue ReturnSignal => signal
        return signal.value
      end
      nil
    end

    def evaluate_assign(node, scope)
      # [:assign, op, target, rhs_expr, line]
      op = node[1]
      target = node[2]
      rhs = evaluate(node[3], scope)

      value =
        if op == '='
          rhs
        else
          binary_op = op.end_with?('=') ? op[0...-1] : op
          current = read_target(target, scope)
          apply_binop(binary_op, current, rhs)
        end

      write_target(target, value, scope)
      value
    end

    def evaluate_binop(node, scope)
      # [:binop, op, left_expr, right_expr, line]
      op = node[1]
      left = evaluate(node[2], scope)

      # Short-circuit logical operators.
      case op
      when '&&'
        return truthy?(left) ? evaluate(node[3], scope) : left
      when '||'
        return truthy?(left) ? left : evaluate(node[3], scope)
      when '??'
        # Nullish coalescing: only null/undefined (both modelled as nil)
        # short-circuit to the right. Unlike ||, 0, "" and false are kept.
        return left.nil? ? evaluate(node[3], scope) : left
      end

      right = evaluate(node[3], scope)
      apply_binop(op, left, right)
    end

    def evaluate_unary(node, scope)
      # [:unary, op, operand_expr, line]
      op = node[1]
      operand = evaluate(node[2], scope)

      case op
      when '!' then !truthy?(operand)
      when '-' then -operand
      when '+' then operand.is_a?(Numeric) ? operand : to_number(operand)
      when '~' then ~operand
      when '++', '--'
        delta = op == '++' ? 1 : -1
        new_value = operand + delta
        write_target(node[2], new_value, scope)
        new_value
      when 'typeof' then type_name(operand)
      when 'void' then nil
      when 'delete' then true
      when '&'
        # &var: take a reference to a variable (scope + name).
        if node[2] && node[2][0] == :ref
          { :scope => scope, :name => node[2][1] }
        else
          raise InterpreterError, 'eval seed: & requires a variable'
        end
      when '*'
        # *ref: dereference.
        ref = evaluate(node[2], scope)
        if ref.is_a?(Hash) && ref[:scope] && ref[:name]
          ref[:scope].get(ref[:name])
        else
          raise InterpreterError, 'eval seed: * requires a reference'
        end
      else
        raise InterpreterError, "eval seed: unsupported unary #{op.inspect}"
      end
    end

    def evaluate_postfix(node, scope)
      # [:postfix, op, target_expr, line]  (x++ / x--)
      op = node[1]
      target = node[2]
      current = read_target(target, scope)
      delta = op == '++' ? 1 : -1
      write_target(target, current + delta, scope)
      current # postfix yields the old value
    end

    # --- assignment targets ----------------------------------------------------

    def read_target(target, scope)
      case target[0]
      when :ref then scope.get(target[1])
      when :member then evaluate_member(target, scope)
      when :index then evaluate_index(target, scope)
      when :unary
        if target[1] == '*'
          ref = evaluate(target[2], scope)
          if ref.is_a?(Hash) && ref[:scope] && ref[:name]
            return ref[:scope].get(ref[:name])
          end
        end
        nil
      else nil
      end
    end

    def write_target(target, value, scope)
      case target[0]
      when :ref
        scope.set(target[1], value)
      when :member
        object = evaluate(target[1], scope)
        if object.is_a?(Hash) && object.key?('__class__')
          cls = self.classes[object['__class__']]
          if cls
            # property setter?
            if (cls[:setters] || {}).key?(target[2])
              setter = cls[:setters][target[2]]
              fn_scope = Scope.new(@global)
              fn_scope.this_obj = object
              fn_scope.define('this', object)
              params = []
              if setter.is_a?(Array) && setter[0] == :function
                (setter[2] || []).each do |pp|
                  if pp.is_a?(Array)
                    params << pp[0]
                  elsif pp.is_a?(String)
                    params << pp
                  end
                end
              end
              params.each_with_index do |pname, i|
                next if pname.nil? || pname.to_s.empty?
                fn_scope.define(pname, i == 0 ? value : nil)
              end
              setter_body = setter.is_a?(Array) && setter[0] == :function ? setter[3] : setter
              begin
                execute(setter_body.is_a?(Array) ? setter_body : [setter_body], fn_scope) if setter_body
              rescue ReturnSignal => sig
              end
              return
            end
            # field?
            if (cls[:fields] || []).include?(target[2])
              object[target[2]] = value
              return
            end
          end
        end
        object[target[2]] = value if object.is_a?(Hash)
      when :index
        object = evaluate(target[1], scope)
        index = evaluate(target[2], scope)
        object[index] = value if object.is_a?(Array) || object.is_a?(Hash)
      when :unary
        if target[1] == '*'
          ref = evaluate(target[2], scope)
          if ref.is_a?(Hash) && ref[:scope] && ref[:name]
            ref[:scope].set(ref[:name], value)
          end
        end
      else
        raise InterpreterError, "invalid assignment target #{target[0].inspect}"
      end
    end

    # --- operators / values ----------------------------------------------------

    def apply_binop(op, left, right)
      case op
      when '+'
        if left.is_a?(String) || right.is_a?(String)
          to_string(left) + to_string(right)
        else
          left + right
        end
      when '-' then left - right
      when '*' then left * right
      when '**' then left ** right
      when '/' then js_divide(left, right)
      when '%' then left % right
      when '==' then left == right
      when '!=' then left != right
      when '===' then left == right
      when '!==' then left != right
      when '<' then left < right
      when '>' then left > right
      when '<=' then left <= right
      when '>=' then left >= right
      when '&' then left & right
      when '|' then left | right
      when '^' then left ^ right
      when '<<' then left << right
      when '>>' then left >> right
      when 'in'
        case right
        when Hash then right.key?(left)
        when Array then left.is_a?(Integer) && left >= 0 && left < right.length
        else false
        end
      when 'incontextof'
        # Bind a function to a receiver object.
        if left.is_a?(NativeFunction) && left.method_name
          NativeFunction.new(left.name, nil, left.method_name, right)
        elsif left.is_a?(NativeFunction) && left.callable
          bound_recv = right
          orig_callable = left.callable
          NativeFunction.new(left.name, lambda { |args, sc|
            # invoke with bound receiver as 'this' when possible
            orig_callable.call(args, sc)
          })
        elsif left.is_a?(TjsFunction)
          # Return a bound callable that executes the function with `this` = right.
          fn = left
          recv = right
          NativeFunction.new(fn.name || 'bound', lambda { |args, _sc|
            fn_scope = Scope.new(fn.closure)
            fn_scope.this_obj = recv
            fn_scope.define('this', recv)
            fn.params.each_with_index do |param, i|
              param_name = param.is_a?(Array) ? param[0] : param
              default_node = param.is_a?(Array) ? param[1] : nil
              next if param_name.nil? || param_name.to_s.empty?
              if i < args.size
                val = args[i]
              elsif default_node
                val = evaluate(default_node, fn_scope)
              else
                val = nil
              end
              fn_scope.define(param_name, val)
            end
            begin
              execute(fn.body.is_a?(Array) ? fn.body : [fn.body], fn_scope) if fn.body
            rescue ReturnSignal => sig
              return sig.value
            end
            nil
          })
        else
          left
        end
      when 'instanceof'
        type_name = right.is_a?(String) ? right : nil
        case type_name
        when 'void', 'null', 'undefined' then left.nil?
        when 'Boolean' then left == true || left == false
        when 'Number', 'Integer', 'Real', 'String', 'Octet' then false
        when 'Array' then left.is_a?(Array)
        when 'Dictionary' then left.is_a?(Hash) && !left.key?('__class__')
        when 'Object' then left.is_a?(Hash) || left.is_a?(Array) || left.is_a?(TjsFunction) || left.is_a?(NativeFunction)
        when 'Function' then left.is_a?(TjsFunction) || left.is_a?(NativeFunction)
        else
          # class name: walk inheritance chain
          if left.is_a?(Hash) && left.key?('__class__')
            cn = left['__class__']
            while cn
              return true if cn == type_name
              cls = self.classes[cn]
              break unless cls
              cn = cls[:base]
            end
            false
          else
            false
          end
        end
      else
        raise InterpreterError, "eval seed: unsupported operator #{op.inspect}"
      end
    end

    # JS/TJS `/` is floating-point division; normalise an integral result back
    # to an Integer so `10 / 2` reads as 5 while `7 / 2` stays 3.5.
    def js_divide(left, right)
      quotient = left.to_f / right.to_f
      if quotient.finite? && quotient == quotient.to_i
        quotient.to_i
      else
        quotient
      end
    end

    def to_number(value)
      case value
      when Numeric then value
      when true then 1
      when false, nil then 0
      when String
        stripped = value.strip
        stripped.empty? ? 0 : (stripped =~ /\A[+-]?\d+\.\d+/ ? stripped.to_f : stripped.to_i)
      else 0
      end
    end

    def to_string(value)
      case value
      when nil then 'null'
      when true then 'true'
      when false then 'false'
      when Array then value.map { |v| to_string(v) }.join(',')
      when Hash then '[object Object]'
      else value.to_s
      end
    end

    def type_name(value)
      case value
      when nil then 'undefined'
      when true, false then 'boolean'
      when Numeric then 'number'
      when String then 'string'
      when Array, Hash then 'object'
      when TjsFunction then 'function'
      else 'object'
      end
    end
  end
end
