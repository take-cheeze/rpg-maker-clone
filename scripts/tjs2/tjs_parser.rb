# encoding: UTF-8
#
# Dependency-free host-CRuby recursive-descent parser/AST for the common
# ECMAScript-like core of TJS2 (`.tjs`), the KiriKiri2 / KAG3 scripting
# language. It consumes the tokens from tjs_lexer.rb.
#
# Conservative scope -- it models the widely-documented common subset only:
#   blocks `{ ... }`, `var`, `if/else`, `while`, C-style `for`, `for...in`, `for...of`, `return`,
#   function declarations and expressions, expression statements;
#   expressions: number/string/boolean/null literals, identifiers, member
#   `.` and index `[]`, call `()`, `new`, binary/unary/assignment operators,
#   Array `[...]` and common Object `{ key: value }` literals.
#
# Node shapes are simple arrays; the source line is carried on every node:
#   [:program, body, 1]
#   [:block, stmts, line]
#   [:var, [[name, init_or_nil], ...], line]
#   [:expr_stmt, expr, line]
#   [:if, cond, then_stmt, else_stmt_or_nil, line]
#   [:while, cond, body, line]
#   [:do_while, body, cond, line]
#   [:switch, expr, cases, line]   # cases: [:case, value, stmts, line] / [:default, stmts, line]
#   [:class, name, base_or_nil, body, line]
#   [:property, name, getter, setter, line]
#   [:try, try_body, catch_param, catch_body, finally_body, line]
#   [:throw, expr_or_nil, line]
#   [:invalidate, expr, line]
#   [:for, init, cond, update, body, line]   # init is a :var node or expr/nil
#   [:for_in, var_name, has_var, iterable, body, line]
#   [:for_of, var_name, has_var, iterable, body, line]
#   [:return, expr_or_nil, line]
#   [:break, line] / [:continue, line]
#   [:function, name_or_nil, params, body_block, line]
#   [:literal, value, line]                  # Integer/Float/String/true/false/nil
#   [:regex, pattern, flags, line]             # regex literal /.../flags (parsed; residual at eval)
#   [:ref, name, line]
#   [:this_expr, line]
#   [:array, [expr, ...], line]
#   [:object, [[key, value_expr], ...], line]
#   [:dictionary, [[key_expr, value_expr], ...], line]  # TJS2 %[k,v,...] ordered map
#   [:member, object_expr, property_name, line]
#   [:index, object_expr, index_expr, line]
#   [:call, callee_expr, [arg_expr, ...], line]
#   [:opt_chain, receiver_expr, [step, ...], line]  # a?.b / a?.[i] / a?.()
#   [:new, callee_expr, [arg_expr, ...], line]
#   [:binop, op, left, right, line]
#   [:ternary, cond_expr, then_expr, else_expr, line]  # cond ? a : b
#   [:unary, op, operand, line]
#   [:postfix, op, operand, line]           # x++ / x--
#   [:assign, op, target, value_expr, line]  # =, +=, -=, ...
#   [:unknown_expr, hint, line]             # skipped/unsupported expression
#   [:skip_stmt, keyword, line]             # generically skipped statement
#   [:error_stmt, message, line]             # recovered malformed statement
#
# The parser is tolerant: unfamiliar/krkr-specific constructs are skipped or
# recovered and recorded in `diagnostics` instead of raising. It does NOT
# evaluate source and never uses Ruby eval/send/const_get/method_missing.

require_relative 'tjs_lexer'

module TjsParser
  # Parse source text into a program node. Never raises for lex/parse issues:
  # malformed or unsupported input is recovered and/or recorded.
  def self.parse(text)
    Parser.new(TjsLexer.tokenize(text)).parse_program
  end

  def self.parse_file(path)
    parse(File.read(path, encoding: 'UTF-8'))
  end

  # Parse and also return diagnostics: `[program_node, diagnostics]`.
  # Each diagnostic is `[level, message, line]` where level is :error for
  # malformed input or :residual for a known unsupported/krkr construct that
  # was skipped generically.
  def self.parse_with_diagnostics(text)
    parser = Parser.new(TjsLexer.tokenize(text))
    node = parser.parse_program
    [node, parser.diagnostics]
  end

  # Parse an already-tokenized token array (used by tests).
  def self.parse_tokens(tokens)
    Parser.new(tokens).parse_program
  end

  # The recursive-descent parser. Public entry points are on the TjsParser
  # module; this class is internal.
  class Parser
    attr_reader :diagnostics

    # Binary operator precedence (higher binds tighter). Assignment and the
    # ternary are handled outside the precedence table. Almost all modelled
    # operators are left-associative; exponentiation `**` is the exception and
    # is right-associative (`2 ** 3 ** 2` parses as `2 ** (3 ** 2)`) as in
    # JS/TJS2.
    PREC = {
      '||' => 2, '??' => 2, '&&' => 3,
      '|' => 4, '^' => 5, '&' => 6,
      '==' => 7, '!=' => 7, '===' => 7, '!==' => 7,
      '<' => 8, '>' => 8, '<=' => 8, '>=' => 8,
      'in' => 8, 'instanceof' => 8, 'incontextof' => 7,
      '<<' => 9, '>>' => 9,
      '+' => 10, '-' => 10,
      '*' => 11, '/' => 11, '%' => 11,
      '**' => 12
    }.freeze

    ASSIGN_OPS = %w[= += -= *= /= %= &= |= ^=].freeze
    UNARY_OPS = %w[! - + ~ ++ -- & *].freeze
    UNARY_KEYWORDS = %w[typeof void delete].freeze
    BINARY_KEYWORDS = %w[in instanceof incontextof].freeze

    # Statement-start keywords that are valid TJS2/JS but beyond the modelled
    # common core. They are skipped generically (balanced block / to the next
    # statement boundary) and recorded as residual rather than mis-parsed.
    UNSUPPORTED_STMT = %w[
      const let with debugger
      enum export import extends
    ].freeze

    def initialize(tokens)
      @tokens = tokens
      @pos = 0
      @diagnostics = []
    end

    # --- program / statements -------------------------------------------------

    def parse_program
      body = []
      body << parse_statement until eof?
      [:program, body, 1]
    end

    def parse_statement
      t = peek
      case t[0]
      when :eof
        nil
      when :op
        case t[1]
        when ';' then advance; nil
        when '{' then parse_block
        else expression_statement
        end
      when :keyword
        parse_keyword_statement(t)
      else
        # :ident, :number, :string, :unknown -- an expression statement (or a
        # recovered unknown token); parse_expression always makes progress.
        expression_statement
      end
    end

    def parse_keyword_statement(t)
      line = t[2]
      case t[1]
      when 'var' then parse_var
      when 'if' then parse_if
      when 'while' then parse_while
      when 'do' then parse_do
      when 'class' then parse_class
      when 'property' then parse_property
      when 'for' then parse_for
      when 'switch' then parse_switch
      when 'try' then parse_try
      when 'throw' then parse_throw
      when 'return' then parse_return
      when 'function' then parse_function
      when 'break' then advance; [:break, line]
      when 'invalidate' then parse_invalidate
      when 'continue' then advance; [:continue, line]
      when *UNSUPPORTED_STMT
        skip_unsupported_statement(t[1])
      else
        # A keyword in expression position (`this`, `true`, `new`, ...) or an
        # unexpected one; let expression parsing / primary recovery handle it.
        expression_statement
      end
    end

    def parse_block
      open = peek
      line = open[2]
      unless at_op?('{')
        @diagnostics << [:error, "expected '{' but found #{peek[0]} #{peek[1].inspect}", line]
        return [:block, [], line]
      end
      advance # consume {

      stmts = []
      stmts << parse_statement until eof? || at_op?('}')

      if at_op?('}')
        advance # consume }
      else
        # Tolerant of an unclosed block at EOF (mirrors kag bracket leniency).
        @diagnostics << [:error, "unterminated block, expected '}'", line]
      end
      [:block, stmts, line]
    end

    def parse_var
      line = peek[2]
      advance # consume var (only `var` reaches here; const/let are skipped)

      declarators = []
      loop do
        name = nil
        nt = peek
        if nt[0] == :ident || nt[0] == :keyword
          name = nt[1]
          advance
        else
          @diagnostics << [:error, "expected variable name but found #{nt[0]}", nt[2]]
          break if at_op?(';') || at_op?('}') || eof?

          advance # make progress past the bad token
        end

        init = nil
        if at_op?('=')
          advance
          init = parse_expression
        end
        declarators << [name, init]

        if at_op?(',')
          advance
        else
          break
        end
      end

      advance if at_op?(';')
      [:var, declarators, line]
    end

    def parse_if
      line = peek[2]
      advance # consume if
      cond = parse_paren_expression
      then_stmt = parse_statement
      else_stmt = nil
      if at_kw?('else')
        advance # consume else
        else_stmt = parse_statement
      end
      [:if, cond, then_stmt, else_stmt, line]
    end

    def parse_while
      line = peek[2]
      advance # consume while
      cond = parse_paren_expression
      body = parse_statement
      [:while, cond, body, line]
    end

    def parse_do
      line = peek[2]
      advance # consume do
      body = parse_statement
      if at_kw?('while')
        advance # consume while
      else
        @diagnostics << [:error, "expected 'while' after do body", line]
      end
      cond = parse_paren_expression
      advance if at_op?(';')
      [:do_while, body, cond, line]
    end

    def parse_switch
      line = peek[2]
      advance # consume switch
      expr = parse_paren_expression
      cases = []
      unless at_op?('{')
        @diagnostics << [:error, "expected '{' after switch expression", line]
        return [:switch, expr, cases, line]
      end
      advance # consume {
      until eof? || at_op?('}')
        t = peek
        if t[0] == :keyword && t[1] == 'case'
          advance # consume case
          val = parse_expression
          if at_op?(':')
            advance
          else
            @diagnostics << [:error, "expected ':' after case value", t[2]]
          end
          stmts = []
          until eof? || at_op?('}') || (peek[0] == :keyword && (peek[1] == 'case' || peek[1] == 'default'))
            st = parse_statement
            stmts << st unless st.nil?
          end
          cases << [:case, val, stmts, t[2]]
        elsif t[0] == :keyword && t[1] == 'default'
          advance # consume default
          if at_op?(':')
            advance
          else
            @diagnostics << [:error, "expected ':' after default", t[2]]
          end
          stmts = []
          until eof? || at_op?('}') || (peek[0] == :keyword && peek[1] == 'case')
            st = parse_statement
            stmts << st unless st.nil?
          end
          cases << [:default, stmts, t[2]]
        else
          @diagnostics << [:error, "unexpected token in switch: #{t[0]} #{t[1].inspect}", t[2]]
          advance
        end
      end
      advance if at_op?('}')
      [:switch, expr, cases, line]
    end

    def parse_class
      line = peek[2]
      advance # consume class
      name = nil
      nt = peek
      if nt[0] == :ident || nt[0] == :keyword
        name = nt[1]
        advance
      end
      base = nil
      if at_kw?('extends')
        advance
        bt = peek
        if bt[0] == :ident || bt[0] == :keyword
          base = bt[1]
          advance
        end
      end
      body = nil
      if at_op?('{')
        body = parse_block
      else
        @diagnostics << [:error, "expected '{' after class name", line]
      end
      [:class, name, base, body, line]
    end

    def parse_property
      line = peek[2]
      advance # consume property
      name = nil
      nt = peek
      if nt[0] == :ident || nt[0] == :keyword
        name = nt[1]
        advance
      end
      getter_node = nil
      setter_node = nil
      if at_op?('{')
        advance # consume {
        until eof? || at_op?('}')
          t = peek
          if (t[0] == :ident || t[0] == :keyword) && t[1] == 'getter'
            advance # consume getter
            if at_op?('(')
              advance
              advance if at_op?(')')
            end
            getter_node = parse_block
          elsif (t[0] == :ident || t[0] == :keyword) && t[1] == 'setter'
            advance # consume setter
            params = []
            if at_op?('(')
              advance
              pt = peek
              if pt[0] == :ident || pt[0] == :keyword
                params << pt[1]
                advance
              end
              advance if at_op?(')')
            end
            body = parse_block
            setter_node = [:function, nil, params, body, t[2]]
          else
            @diagnostics << [:error, "expected getter or setter in property", (t[2] rescue line)]
            advance
          end
        end
        advance if at_op?('}')
      else
        @diagnostics << [:error, "expected '{' after property name", line]
      end
      [:property, name, getter_node, setter_node, line]
    end

    def parse_try
      line = peek[2]
      advance # consume try
      try_body = parse_statement
      catch_param = nil
      catch_body = nil
      if at_kw?('catch')
        advance # consume catch
        if at_op?('(')
          advance
          nt = peek
          if nt[0] == :ident || nt[0] == :keyword
            catch_param = nt[1]
            advance
          end
          advance if at_op?(')')
        end
        catch_body = parse_statement
      end
      finally_body = nil
      if at_kw?('finally')
        advance # consume finally
        finally_body = parse_statement
      end
      [:try, try_body, catch_param, catch_body, finally_body, line]
    end

    def parse_throw
      line = peek[2]
      advance # consume throw
      expr = nil
      unless at_op?(';') || at_op?('}') || eof?
        expr = parse_expression
      end
      advance if at_op?(';')
      [:throw, expr, line]
    end

    # C-style `for (init; cond; update) body`, plus the modelled
    # `for (var x in iterable) body` / `for (x in iterable) body`
    # enumeration form. `for...of` is not modelled and is recorded as a residual
    # skip_stmt instead of being silently mis-parsed.
    def parse_for
      line = peek[2]
      advance # consume for

      unless at_op?('(')
        @diagnostics << [:error, "expected '(' after for", line]
        return [:for, nil, nil, nil, parse_statement, line]
      end
      advance # consume (

      # Detect for-in / for-of before attempting C-style init parsing.
      has_var = at_kw?('var')
      ident_offset = has_var ? 1 : 0
      t_ident = peek_ahead(ident_offset)
      t_next = peek_ahead(ident_offset + 1)

      if (t_ident[0] == :ident || t_ident[0] == :keyword) &&
         t_next[0] == :keyword && t_next[1] == 'in'
        # for-in (supported): `for (var x in iterable) body` or
        # `for (x in iterable) body`.
        advance if has_var # consume var
        var_name = peek[1]
        advance # consume the loop variable name
        advance if at_kw?('in') # consume in
        iterable = parse_expression
        advance if at_op?(')')
        body = parse_statement
        return [:for_in, var_name, has_var, iterable, body, line]
      end

      if (t_ident[0] == :ident || t_ident[0] == :keyword) &&
         t_next[0] == :keyword && t_next[1] == 'of'
        # for-of (supported): `for (var x of iterable) body` or
        # `for (x of iterable) body`. Iterates Array elements (and Hash values).
        advance if has_var # consume var
        var_name = peek[1]
        advance # consume the loop variable name
        advance if at_kw?('of') # consume of
        iterable = parse_expression
        advance if at_op?(')')
        body = parse_statement
        return [:for_of, var_name, has_var, iterable, body, line]
      end

      # init
      init = nil
      if at_op?(';')
        advance # empty init
      elsif at_kw?('var')
        # parse_var consumes the `;` separator after the declaration.
        init = parse_var
      else
        init = parse_expression
        advance if at_op?(';')
      end

      # condition
      cond = nil
      unless at_op?(';')
        cond = parse_expression
      end
      advance if at_op?(';')

      # update
      update = nil
      unless at_op?(')')
        update = parse_expression
      end
      advance if at_op?(')')

      body = parse_statement
      [:for, init, cond, update, body, line]
    end

    def parse_return
      line = peek[2]
      advance # consume return
      expr = nil
      unless at_op?(';') || at_op?('}') || eof?
        expr = parse_expression
      end
      advance if at_op?(';')
      [:return, expr, line]
    end

    # Function declaration (statement) or expression. The `function` keyword is
    # the current token in both cases; name may be nil for anonymous exprs.
    def parse_invalidate
      line = peek[2]
      advance # consume invalidate
      expr = parse_expression
      advance if at_op?(';')
      [:invalidate, expr, line]
    end

    def parse_function
      line = peek[2]
      advance # consume function

      name = nil
      if peek[0] == :ident || peek[0] == :keyword
        name = peek[1]
        advance
      end

      params = []
      if at_op?('(')
        advance
        until eof? || at_op?(')')
          if at_op?(',') || at_op?(')')
            # Empty parameter (void) in TJS2 test code.
            params << [nil, nil]
          else
            pt = peek
            if pt[0] == :ident || pt[0] == :keyword
              param_name = pt[1]
              advance
              default_node = nil
              if at_op?('=')
                advance
                default_node = parse_expression
              end
              params << [param_name, default_node]
            else
              @diagnostics << [:error, "expected parameter name but found #{pt[0]}", pt[2]]
              advance unless at_op?(')') || eof?
            end
          end

          if at_op?(',')
            advance
          elsif at_op?(')') || eof?
            break
          end
        end
        advance if at_op?(')')
      else
        @diagnostics << [:error, "expected '(' in function", line]
      end

      body = parse_block
      [:function, name, params, body, line]
    end

    def expression_statement
      line = peek[2]
      expr = parse_expression
      advance if at_op?(';')
      [:expr_stmt, expr, line]
    end

    # --- expressions ----------------------------------------------------------

    def parse_expression
      parse_assignment
    end

    def parse_assignment
      left = parse_binary(0)
      t = peek
      if t[0] == :op && ASSIGN_OPS.include?(t[1])
        op = t[1]
        advance
        rhs = parse_assignment # right-associative: a = b = 1
        return [:assign, op, left, rhs, left[2]]
      end
      parse_ternary_tail(left)
    end

    # `cond ? then_expr : else_expr`. The condition/branches reuse the
    # assignment expression parser so ternaries are right-associative and
    # branch bodies may contain assignments (`a ? b = 1 : c`). Returns the
    # `cond` node unchanged when no `?` follows.
    def parse_ternary_tail(cond)
      return cond unless at_op?('?')

      line = peek[2]
      advance # consume ?
      then_expr = parse_assignment

      unless at_op?(':')
        @diagnostics << [:error, "expected ':' in ternary expression but found #{peek[0]} #{peek[1].inspect}", peek[2]]
      end
      advance if at_op?(':')
      else_expr = parse_assignment

      [:ternary, cond, then_expr, else_expr, line]
    end

    def parse_binary(min_prec)
      left = parse_unary
      loop do
        text = binary_op_text(peek)
        prec = text ? PREC[text] : nil
        break if prec.nil? || prec < min_prec

        advance # consume operator
        # Exponentiation is right-associative: the right operand may keep the
        # same precedence (`2 ** 3 ** 2` -> `2 ** (3 ** 2)`). All other
        # modelled binary operators are left-associative (prec + 1).
        next_min = (text == '**') ? prec : prec + 1
        right = parse_binary(next_min)
        left = [:binop, text, left, right, left[2]]
      end
      left
    end

    def parse_unary
      t = peek
      if t[0] == :op && UNARY_OPS.include?(t[1])
        op = t[1]
        line = t[2]
        advance
        operand = parse_unary
        return [:unary, op, operand, line]
      end
      if t[0] == :keyword && UNARY_KEYWORDS.include?(t[1])
        # `void` may be used as a standalone literal (undefined) in TJS2 test
        # code; only treat it as a unary operator when an operand follows.
        if t[1] == 'void'
          nxt = peek_ahead(1)
          # `void` is a unary operator only when an expression follows;
          # otherwise it is a standalone literal (undefined) in TJS2 test code.
          can_start_expr = (nxt[0] == :ident || nxt[0] == :number || nxt[0] == :string ||
                            nxt[0] == :keyword || nxt[0] == :unknown ||
                            (nxt[0] == :op && ['(', '[', '{', '%', '!', '-', '+', '~', '++', '--', '&', '*'].include?(nxt[1])))
          if !can_start_expr
            # fall through to parse_postfix -> parse_primary (literal nil)
          else
            op = t[1]
            line = t[2]
            advance
            operand = parse_unary
            return [:unary, op, operand, line]
          end
        else
          op = t[1]
          line = t[2]
          advance
          operand = parse_unary
          return [:unary, op, operand, line]
        end
      end
      parse_postfix
    end

    def parse_postfix
      expr = parse_primary
      loop do
        t = peek
        if t[0] == :op && t[1] == '?.'
          # Optional chain: `a?.b`, `a?.[i]`, `a?.()` and continuations. The
          # helper consumes the rest of the postfix chain itself.
          return parse_optional_chain(expr)
        elsif t[0] == :op && t[1] == '.'
          line = t[2]
          advance # consume .
          nt = peek
          if nt[0] == :ident || nt[0] == :keyword
            prop = nt[1]
            advance
            expr = [:member, expr, prop, line]
          else
            @diagnostics << [:error, "expected property name after '.'", line]
            expr = [:unknown_expr, 'malformed member access', line]
          end
        elsif t[0] == :op && t[1] == '['
          line = t[2]
          advance # consume [
          idx = parse_expression
          advance if at_op?(']')
          expr = [:index, expr, idx, line]
        elsif t[0] == :op && t[1] == '('
          line = t[2]
          args = parse_arg_list
          expr = [:call, expr, args, line]
        elsif t[0] == :op && (t[1] == '++' || t[1] == '--')
          op = t[1]
          line = t[2]
          advance
          expr = [:postfix, op, expr, line]
        else
          break
        end
      end
      expr
    end

    # Parse an optional-chaining tail beginning at the current `?.` token,
    # with `receiver` being the expression before it. Consumes the whole
    # following postfix chain (`.prop`, `?.prop`, `[i]`, `?.[i]`, `(args)`,
    # `?.(args)`, including mixed continuations like `a?.b.c`). Emits
    # [:opt_chain, receiver, steps, line] where each step is
    # [:member, prop, optional], [:index, index_expr, optional] or
    # [:call, arg_exprs, optional]. The evaluator short-circuits the remaining
    # steps to undefined when an optional step's receiver is null/undefined.
    def parse_optional_chain(receiver)
      line = peek[2]
      steps = []

      loop do
        t = peek
        optional = false

        if t[0] == :op && t[1] == '?.'
          optional = true
          advance # consume ?.
        elsif t[0] == :op && t[1] == '.'
          advance # consume . (normal continuation within an optional chain)
        elsif t[0] == :op && (t[1] == '[' || t[1] == '(')
          # Bare computed/call continuation after a member step: a?.b[0],
          # a?.b(). The `[`/`(` itself is consumed by the step parser below.
        else
          break
        end

        nt = peek
        if nt[0] == :ident || nt[0] == :keyword
          prop = nt[1]
          advance
          steps << [:member, prop, optional]
        elsif at_op?('[')
          advance # consume [
          idx = parse_expression
          advance if at_op?(']')
          steps << [:index, idx, optional]
        elsif at_op?('(')
          args = parse_arg_list
          steps << [:call, args, optional]
        else
          @diagnostics << [:error, "expected property name, '[' or '(' after optional chain", line]
          break
        end
      end

      [:opt_chain, receiver, steps, line]
    end

    def parse_arg_list
      advance # consume (
      args = []
      until eof? || at_op?(')')
        if at_op?(',') || at_op?(')')
          # Empty argument (void) in TJS2 test code.
          args << [:literal, nil, peek[2]]
        else
          args << parse_expression
        end
        if at_op?(',')
          advance
        elsif at_op?(')') || eof?
          break
        else
          @diagnostics << [:error, "expected ',' or ')' in arguments", peek[2]]
          advance # guarantee progress on malformed input
        end
      end
      advance if at_op?(')')
      args
    end

    def parse_primary
      t = peek
      line = t[2]
      case t[0]
      when :number
        advance
        [:literal, t[1], line]
      when :regex
        advance
        [:regex, t[1], t[2], line]
      when :string
        advance
        [:literal, t[1], line]
      when :ident
        advance
        [:ref, t[1], line]
      when :keyword
        parse_primary_keyword(t)
      when :op
        parse_primary_op(t)
      when :unknown
        advance
        @diagnostics << [:error, "unknown character #{t[1].inspect}", line]
        [:unknown_expr, 'unknown token', line]
      when :eof
        @diagnostics << [:error, 'unexpected end of input', line]
        [:unknown_expr, 'end-of-input', line]
      else
        advance unless eof?
        [:unknown_expr, 'unexpected token', line]
      end
    end

    def parse_primary_keyword(t)
      line = t[2]
      case t[1]
      when 'true' then advance; [:literal, true, line]
      when 'false' then advance; [:literal, false, line]
      when 'null', 'undefined', 'void' then advance; [:literal, nil, line]
      when 'this' then advance; [:this_expr, line]
      when 'super' then advance; [:super_expr, line]
      when 'function' then parse_function
      when 'new' then parse_new
      else
        if eof?
          [:unknown_expr, "keyword #{t[1]}", line]
        else
          advance
          @diagnostics << [:error, "unexpected keyword #{t[1]} in expression", line]
          [:unknown_expr, 'unexpected keyword', line]
        end
      end
    end

    def parse_primary_op(t)
      line = t[2]
      case t[1]
      when '('
        advance
        e = parse_expression
        advance if at_op?(')')
        e
      when '['
        parse_array_literal
      when '{'
        parse_object_literal
      when '%'
        parse_percent_prefix(line)
      else
        # An operator that cannot start an expression (e.g. `)`, `;`, `,`, `]`).
        if eof?
          [:unknown_expr, 'end-of-input', line]
        else
          advance
          @diagnostics << [:error, "unexpected operator #{t[1]} in expression", line]
          [:unknown_expr, 'unexpected operator', line]
        end
      end
    end

    # `%` is modulo in infix position, but TJS2 also uses `%[...]` for ordered
    # Dictionary literals. In prefix position followed by `[`, parse the
    # dictionary; a lone `%` in prefix position is a recovered error (modulo is
    # binary).
    def parse_percent_prefix(line)
      if peek_ahead(1)[0] == :op && peek_ahead(1)[1] == '['
        parse_dictionary_literal(line)
      else
        advance # consume lone %
        @diagnostics << [:error, "unexpected '%' in prefix position (modulo is binary; dictionary is %[...])", line]
        [:unknown_expr, 'unexpected %', line]
      end
    end

    # TJS2 ordered Dictionary literal `%[key1, value1, key2, value2, ...]`: a
    # flat alternating list of key/value expressions (a trailing comma is
    # tolerated; `%[]` is an empty Dictionary). Unlike the JS-style Object
    # literal `{ key: value }`, keys are arbitrary expressions (commonly string
    # literals). The evaluator builds an ordered map (Ruby Hash). The current
    # token is `%` and the next token is `[`.
    def parse_dictionary_literal(line)
      advance # consume %
      advance # consume [

      pairs = []
      until eof? || at_op?(']')
        key_node = parse_expression
        value_node = nil

        if at_op?(':') || at_op?('=>')
          # TJS2 colon/arrow form: `%[key: value, ...]` or `%[key => value, ...]`.
          advance # consume : or =>
          value_node = parse_expression
        elsif at_op?(',')
          # TJS2 alternating form: the comma directly after the key separates
          # it from the value (`%[k, v, ...]`).
          advance # consume key/value comma
          if at_op?(']') || eof?
            # `%[k,]`: a trailing comma right after a key with no value. The
            # pair is incomplete; record an undefined value instead of
            # mis-pairing the next element.
            value_node = [:literal, nil, line]
          else
            value_node = parse_expression
          end
        else
          @diagnostics << [:error, "expected ',' after dictionary key but found #{peek[0]} #{peek[1].inspect}", peek[2]]
          if at_op?(']') || eof?
            value_node = nil
          else
            # Tolerant recovery for an unexpected separator (e.g. a JS-style
            # `key: value` colon): skip it and still try to parse a value.
            advance
            value_node = parse_expression
          end
        end

        pairs << [key_node, value_node]

        # Pair separator / trailing comma, or end of the dictionary.
        if at_op?(',')
          advance # consume comma between pairs or a trailing comma
          break if at_op?(']') || eof?
        elsif at_op?(']') || eof?
          break
        else
          @diagnostics << [:error, "expected ',' or ']' in dictionary literal but found #{peek[0]} #{peek[1].inspect}", peek[2]]
          advance unless eof?
        end
      end

      advance if at_op?(']')
      [:dictionary, pairs, line]
    end

    def parse_new
      line = peek[2]
      advance # consume new
      callee = parse_primary
      args = []
      loop do
        if at_op?('.')
          advance
          nt = peek
          prop = (nt[0] == :ident || nt[0] == :keyword) ? nt[1] : nil
          advance if prop
          callee = [:member, callee, prop, line]
        elsif at_op?('[')
          advance
          idx = parse_expression
          advance if at_op?(']')
          callee = [:index, callee, idx, line]
        elsif at_op?('(')
          args = parse_arg_list
          break
        else
          break
        end
      end
      [:new, callee, args, line]
    end

    def parse_array_literal
      line = peek[2]
      advance # consume [
      elements = []
      until eof? || at_op?(']')
        if at_op?(',')
          elements << nil # elision/hole
          advance
          next
        end
        elements << parse_expression
        if at_op?(',')
          advance
        elsif at_op?(']') || eof?
          break
        else
          @diagnostics << [:error, "expected ',' or ']' in array literal", peek[2]]
          advance
        end
      end
      advance if at_op?(']')
      [:array, elements, line]
    end

    def parse_object_literal
      line = peek[2]
      advance # consume {
      pairs = []
      until eof? || at_op?('}')
        kt = peek
        key = nil
        if kt[0] == :ident || kt[0] == :keyword
          key = kt[1]
          advance
        elsif kt[0] == :string || kt[0] == :number
          key = kt[1].to_s
          advance
        else
          @diagnostics << [:error, "expected object key but found #{kt[0]}", kt[2]]
          advance unless at_op?('}') || eof?
        end

        if at_op?(':')
          advance
        else
          @diagnostics << [:error, "expected ':' after object key", peek[2]]
        end

        value = parse_expression
        pairs << [key, value]

        if at_op?(',')
          advance
        elsif at_op?('}') || eof?
          break
        else
          @diagnostics << [:error, "expected ',' or '}' in object literal", peek[2]]
          advance
        end
      end
      advance if at_op?('}')
      [:object, pairs, line]
    end

    # --- tolerant skipping / recovery ----------------------------------------

    # Skip a statement-start keyword the common core does not model (switch,
    # try/catch, class, do-while, const/let, ...). Consumes the keyword and then
    # either a balanced `{...}` block or through to the next depth-0 `;` /
    # enclosing `}`. Records a residual diagnostic. Always makes progress.
    def skip_unsupported_statement(keyword)
      line = peek[2]
      @diagnostics << [:residual, "unsupported statement '#{keyword}' skipped generically", line]
      advance # consume keyword
      skip_to_statement_boundary
      [:skip_stmt, keyword, line]
    end

    def skip_to_statement_boundary
      depth = 0
      until eof?
        t = peek
        if depth.zero? && t[0] == :op
          return if t[1] == '}'
          if t[1] == ';'
            advance
            return
          end
        end

        if t[0] == :op
          txt = t[1]
          if txt == '{' || txt == '(' || txt == '['
            depth += 1
          elsif txt == '}' || txt == ')' || txt == ']'
            if depth > 0
              depth -= 1
            elsif txt == '}'
              return # leave enclosing block's } for parse_block
            end
          end
        end
        advance
      end
    end

    # --- small helpers --------------------------------------------------------

    def parse_paren_expression
      if at_op?('(')
        advance
        e = parse_expression
        advance if at_op?(')')
        e
      else
        @diagnostics << [:error, "expected '(' but found #{peek[0]} #{peek[1].inspect}", peek[2]]
        nil
      end
    end

    def binary_op_text(t)
      return t[1] if t[0] == :op
      return t[1] if t[0] == :keyword && BINARY_KEYWORDS.include?(t[1])

      nil
    end

    def peek
      @tokens[@pos] || eof_token
    end

    def peek_ahead(offset)
      @tokens[@pos + offset] || eof_token
    end

    def advance
      t = peek
      @pos += 1 unless eof?
      t
    end

    def eof?
      peek[0] == :eof
    end

    def at_op?(text)
      t = peek
      t[0] == :op && t[1] == text
    end

    def at_kw?(word)
      t = peek
      t[0] == :keyword && t[1] == word
    end

    def eof_token
      last_line = @tokens.last ? @tokens.last[2] : 1
      [:eof, nil, last_line]
    end
  end
end
