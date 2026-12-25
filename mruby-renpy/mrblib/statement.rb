# Creator-defined statements (renpy.register_statement): the Lexer their parse
# functions read lines with, and how they run in PlayScene.
#
# Ren'Py script that a parse function reads out of a block (renpy_statement,
# renpy_block) becomes statements after the end of the game's own, each run
# closed by a :cds_end that goes on behind the creator-defined statement.
module Renpy
  # The lexer's state is a PyNative :lexer, whose data holds
  #   :nodes the lines of its block, each [line number, text, nodes of its block]
  #   :at    the current one's index, -1 before the first advance
  #   :rest  what is left of the current line
  #   :chunk a proc that makes statements of nodes and answers their label
  module Lexer
    KEYWORDS = %w[as if in return with while].freeze
    METHODS = %w[word name integer float string triple_string image_name_component label_name simple_expression say_expression
                 comma_expression python_expression delimited_python python_string dotted_name arguments rest raw_rest rest_statement
                 match eol expect_eol keyword require error skip_whitespace checkpoint revert get_location has_block expect_block
                 expect_noblock subblock_lexer advance unadvance python_block renpy_statement renpy_block catch_error].freeze
    STRING = /\A[rRuUbB]?("""(?:[^\\]|\\.)*?"""|'''(?:[^\\]|\\.)*?'''|"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*')/m
    WORD = /\A(?:[A-Za-z_]|[^\x00-\x7f])(?:\w|[^\x00-\x7f])*/
    OPERATOR = /\A(?:<>|<<|<=|<|>>|>=|>|!=|==|\||\^|&|\+|-|\*\*|\*|\/\/|\/|%|~|@|:=|(?:or|and|not|in|is)\b)/
    CLOSE = { "(" => ")", "[" => "]", "{" => "}" }.freeze

    # A lexer over nodes; chunk may be nil, when no script can be read.
    def self.over(nodes, chunk = nil)
      PyNative.new(:lexer, { nodes: nodes, at: -1, rest: "", chunk: chunk })
    end

    # The lexer a parse function gets: text is the statement's line past its
    # name, block its [line number, indent, text] lines.
    def self.for_statement(line_no, text, block, chunk)
      l = over([[line_no, text, nest(block || [])]], chunk)
      advance(l.data)
      l
    end

    # [line number, indent, text] lines as nodes.
    def self.nest(lines)
      top = []
      stack = [[-1, top]]
      lines.each do |ln, indent, text|
        stack.pop while stack.size > 1 && stack.last[0] >= indent
        node = [ln, text, []]
        stack.last[1].push(node)
        stack.push([indent, node[2]])
      end
      top
    end

    # nodes as source lines, with each line's number.
    def self.source(nodes, depth = 0, out = [])
      nodes.each do |ln, text, block|
        out.push([ln, "    " * depth + text])
        source(block, depth + 1, out)
      end
      out
    end

    def self.advance(d)
      d[:at] += 1 if d[:at] < d[:nodes].size
      load_line(d)
    end

    def self.load_line(d)
      node = d[:nodes][d[:at]] if d[:at] >= 0
      d[:rest] = node.nil? ? "" : node[1].lstrip
      !node.nil?
    end

    def self.node(d)
      d[:at] < 0 ? nil : d[:nodes][d[:at]]
    end

    def self.block(d)
      n = node(d)
      n.nil? ? [] : n[2]
    end

    def self.error(d, msg)
      n = node(d)
      raise ExprError, n.nil? ? msg : "#{msg} (line #{n[0]})"
    end

    # Takes what rx (anchored) matches off the line, or answers nil.
    def self.take(d, rx)
      m = d[:rest].match(rx)
      return nil if m.nil?
      drop(d, m[0].size)
      m[0]
    end

    def self.drop(d, n)
      d[:rest] = d[:rest][n..].lstrip
    end

    def self.name(d)
      m = d[:rest].match(WORD)
      return nil if m.nil? || KEYWORDS.include?(m[0])
      drop(d, m[0].size)
      m[0]
    end

    # How many characters of s the bracket it starts with spans, or nil.
    def self.bracket(s)
      return nil if s.empty? || !CLOSE.key?(s[0])
      stack = []
      i = 0
      while i < s.size
        c = s[i]
        if (c == '"' || c == "'") && (m = s[i..].match(STRING))
          i += m[0].size
          next
        end
        if CLOSE.key?(c) then stack.push(CLOSE[c])
        elsif c == stack.last
          stack.pop
          return i + 1 if stack.empty?
        end
        i += 1
      end
      nil
    end

    # Ren'Py's simple expression: names, strings, numbers and brackets, with
    # dots, calls and subscripts behind them, joined by operators.
    def self.simple_expression(d, comma = false, operator = true)
      from = d[:rest]
      loop do
        while operator && take(d, OPERATOR); end
        break if d[:rest].empty?
        n = bracket(d[:rest])
        if !n.nil? then drop(d, n)
        elsif !(take(d, STRING) || name(d) || take(d, /\A(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?/)) then break
        end
        loop do
          if take(d, /\A\./)
            error(d, "expecting name after dot.") if take(d, /\A\w+/).nil?
          elsif !(n = bracket(d[:rest])).nil? then drop(d, n)
          else break
          end
        end
        next if operator && !take(d, OPERATOR).nil?
        next if comma && !take(d, /\A,/).nil?
        break
      end
      text = from[0, from.size - d[:rest].size].strip
      text.empty? ? nil : text
    end

    # The Python up to delim, outside strings and brackets.
    def self.delimited(d, delim)
      s = d[:rest]
      i = 0
      while i < s.size
        if delim.include?(s[i])
          drop(d, i)
          return s[0, i].strip
        end
        m = s[i..].match(STRING)
        i += m.nil? ? bracket(s[i..]) || 1 : m[0].size
      end
      error(d, "reached end of line when expecting '#{delim}'.")
    end

    def self.regexp(d, token)
      m = PyLib.compile(token, 0).data[:rx][:match].match(d[:rest], 0)
      return nil if m.nil?
      drop(d, m[0].size)
      m[0]
    end

    # The statement that starts at the current line; an if takes its branches.
    def self.statement_nodes(d)
      advance(d) if d[:at] < 0
      error(d, "expected a statement") if node(d).nil?
      from = d[:at]
      if node(d)[1].match?(/\Aif\b/)
        d[:at] += 1 while !d[:nodes][d[:at] + 1].nil? && d[:nodes][d[:at] + 1][1].match?(/\A(?:elif|else)\b/)
      end
      d[:rest] = ""
      d[:nodes][from..d[:at]]
    end

    def self.script(d, nodes)
      error(d, "this lexer reads no script") if d[:chunk].nil?
      d[:chunk].call(nodes)
    end

    def self.call(d, meth, args, kw, store)
      case meth
      when "match" then regexp(d, args[0].to_s)
      when "word", "keyword"
        m = d[:rest].match(WORD)
        return nil if m.nil? || (meth == "keyword" && m[0] != args[0])
        drop(d, m[0].size)
        m[0]
      when "name" then name(d)
      when "dotted_name" then take(d, /\A[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*/)
      when "integer" then take(d, /\A[-+]?\d+/)
      when "float" then take(d, /\A[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?/)
      when "image_name_component"
        m = d[:rest].match(/\A[-\w]+/)
        return nil if m.nil? || KEYWORDS.include?(m[0])
        drop(d, m[0].size)
        m[0]
      when "string"
        s = d[:rest].match(/\A[rR]?("""|''')/).nil? ? take(d, /\A[rR]?(?:"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*')/m) : nil
        s.nil? ? nil : Renpy.unquote(s.sub(/\A[rR]/, ""))
      when "triple_string"
        s = take(d, /\A("""|''')(?:[^\\]|\\.)*?\1/m)
        s.nil? ? nil : s[3...-3].split(/\n[ \t]*\n/).map { |t| t.strip.gsub(/\s+/, " ") }.reject(&:empty?)
      when "python_string" then take(d, STRING)
      when "label_name" then take(d, /\A(?:\.[A-Za-z_]\w*|[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)?)/)
      when "simple_expression", "say_expression", "comma_expression"
        simple_expression(d, meth == "comma_expression" || Expr.truthy?(kw["comma"]), meth != "say_expression")
      when "python_expression" then delimited(d, ":")
      when "delimited_python" then delimited(d, args[0].to_s)
      when "arguments"
        n = d[:rest].start_with?("(") ? bracket(d[:rest]) : nil
        return nil if n.nil?
        src = d[:rest][1, n - 2]
        drop(d, n)
        PyNative.new(:arguments, { src: src })
      when "rest", "raw_rest", "rest_statement"
        s = d[:rest]
        d[:rest] = ""
        s
      when "eol" then d[:rest].empty?
      when "expect_eol"
        error(d, "expected end of line before #{d[:rest].inspect}") unless d[:rest].empty?
        nil
      when "skip_whitespace" then nil
      when "require"
        Expr.want_args(meth, args, 1, 2)
        token = args[0]
        value = token.is_a?(String) ? regexp(d, token) : Python.call_value(token, [], [], store)
        error(d, "expected #{kw['name'] || args[1] || Expr.repr(token)}") if value.nil?
        value
      when "error" then error(d, args[0].to_s)
      when "checkpoint" then PyNative.new(:lexer_state, { at: d[:at], rest: d[:rest] })
      when "revert"
        d[:at] = args[0].data[:at]
        d[:rest] = args[0].data[:rest]
        nil
      when "get_location" then ["game", node(d).nil? ? 0 : node(d)[0]]
      when "has_block" then !block(d).empty?
      when "expect_block"
        error(d, "#{args[0]} expects a non-empty block.") if block(d).empty?
        nil
      when "expect_noblock"
        error(d, "#{args[0]} does not expect a block.") unless block(d).empty?
        nil
      when "subblock_lexer" then over(block(d), d[:chunk])
      when "advance" then advance(d)
      when "unadvance"
        d[:at] -= 1 if d[:at] >= 0
        load_line(d)
      when "python_block" then source(block(d)).map { |l| "#{l[1]}\n" }.join
      when "renpy_statement" then script(d, statement_nodes(d))
      when "renpy_block"
        from = [d[:at], 0].max
        nodes = d[:nodes][from..] || []
        d[:at] = d[:nodes].size
        d[:rest] = ""
        error(d, "expected a non-empty block.") if nodes.empty? && !Expr.truthy?(args[0] || kw["empty"])
        script(d, nodes)
      when "catch_error" then PyNative.new(:catch_error, {})
      end
    end

    def self.attribute(d, attr)
      case attr
      when "init" then false
      when "init_priority" then 0
      when "text" then d[:rest]
      when "number" then node(d).nil? ? 0 : node(d)[0]
      when "filename" then "game"
      when "line" then d[:at]
      when "eob" then d[:at] >= d[:nodes].size
      when "subblock" then source(block(d)).map { |l| l[1] }
      end
    end

    # What Lexer.arguments answered, against scope: (positional, keyword).
    def self.evaluate(obj, scope)
      pos = []
      kw = {}
      Renpy.split_args(obj.data[:src]).each do |a|
        a = a.strip
        next if a.empty?
        if (m = a.match(/\A([A-Za-z_]\w*)\s*=(?!=)\s*(.*)\z/m)) then kw[m[1]] = Expr.value(m[2], scope)
        elsif a.start_with?("**") then kw.merge!(Expr.value(a[2..], scope))
        elsif a.start_with?("*") then pos.concat(Expr.value(a[1..], scope))
        else pos.push(Expr.value(a, scope))
        end
      end
      [pos, kw]
    end
  end

  # renpy.register_statement's arguments by name. The rest (lint, predict,
  # scry, warp, translation_strings, reachable, ...) is for the SDK's tools.
  STATEMENT_ARGS = %w[name parse lint execute predict next scry block init translatable execute_init init_priority label warp
                      translation_strings force_begin_rollback post_execute post_label].freeze

  def self.register_statement(args, kw, registry)
    d = {}
    args.each_with_index { |a, i| d[STATEMENT_ARGS[i]] = a unless STATEMENT_ARGS[i].nil? }
    kw.each { |k, v| d[k] = v }
    registry[d["name"].to_s.strip.split.join(" ")] = d
    nil
  end
end

class RenpyVN
  class PlayScene
    # Parses every creator-defined statement, once per script location, and
    # runs the init-time functions. @stmts and the labels grow by the script
    # their parse functions read and by a :cds_post for what runs behind them.
    def prepare_statements(registry, cds)
      @custom = {}
      @post = {}
      return if @stmts.none? { |s| s.kind == :custom }
      @stmts = @stmts.dup
      # Falling off the game's own script does not run what follows.
      @stmts.push(Renpy::Stmt.new(:cds_stop, 0, nil, nil, 0))
      i = 0
      while i < @stmts.size
        prepare_statement(i, registry, cds) if @stmts[i].kind == :custom
        i += 1
      end
      @owner = owners(@stmts)
    end

    def prepare_statement(i, registry, cds)
      s = @stmts[i]
      spec = registry[s.who]
      if spec.nil?
        $stderr.puts "[RENPY] line #{s.line_no}: creator-defined statement #{s.who} unsupported"
        return
      end
      # block="atl": the block is a transform, handed to execute as atl=.
      atl = spec["block"].to_s.start_with?("atl") ? statement_atl(i, s) : nil
      parsed = nil
      unless spec["parse"].nil?
        block = spec["block"].to_s.start_with?("atl") ? nil : s.block
        lexer = Renpy::Lexer.for_statement(s.line_no, s.text, block, lambda { |nodes| add_script(i, nodes, cds) })
        parsed = Renpy::Python.parse_statement(spec["parse"], lexer, @store)
      end
      @custom[i] = [spec, parsed, atl]
      name_statement(i, spec["label"], parsed)
      return if spec["post_execute"].nil? && spec["post_label"].nil?
      @post[i] = @stmts.size
      @stmts.push(Renpy::Stmt.new(:cds_post, 0, nil, i, s.line_no))
      name_statement(@post[i], spec["post_label"], parsed)
    rescue Renpy::ExprError => e
      $stderr.puts "[RENPY] line #{s.line_no}: #{s.who} parse failed: #{e.message}"
    end

    # Statement i's ATL block as a transform value (renpy.show takes it in
    # at_list); nil without a block.
    def statement_atl(i, s)
      return nil if s.block.nil? || s.block.empty?
      instrs, bad = Renpy::ATL.parse(s.block)
      bad.each { |ln, text| $stderr.puts "[RENPY] line #{ln}: atl: #{text} not read" }
      key = "statement #{s.line_no}:#{i}"
      @project.transforms[key] = instrs
      Renpy::PyNative.new(:atl, { name: key })
    end

    # The statement's own label, where a label function gives one.
    def name_statement(i, fn, parsed)
      return if fn.nil?
      name = Renpy::Python.call_value(fn, [parsed], [], @store)
      @project.labels[name] = i if name.is_a?(String) && !name.empty?
    end

    # Statements of the nodes a parse function read, for statement i; the
    # label that starts them.
    def add_script(i, nodes, cds)
      lines = Renpy::Lexer.source(nodes)
      base = @stmts.size
      label = "creator-defined statement #{base}"
      sc = Renpy::Script.parse(lines.map { |l| "#{l[1]}\n" }.join, label, cds)
      # A line that is no statement ends the parse; a statement read in part
      # (a say's arguments) runs, as in the game's own script.
      if sc.stmts.all? { |s| s.kind == :unknown } && !sc.unknowns.empty?
        raise Renpy::ExprError, "expected statement: #{sc.unknowns[0][2]}"
      end
      sc.unknowns.each { |_, ln, text| $stderr.puts "[RENPY] line #{lines[0][0] + ln - 1}: not read: #{text}" }
      # Which game line each line of the text is (a string may span several).
      numbers = []
      lines.each { |ln, text| text.split("\n", -1).size.times { numbers.push(ln) } }
      sc.stmts.each do |s|
        s.line_no = numbers[s.line_no - 1] || s.line_no
        @stmts.push(s)
      end
      sc.labels.each { |k, v| @project.labels[k] = base + v }
      sc.transforms.each { |k, v| @project.transforms[k] = v }
      @stmts.push(Renpy::Stmt.new(:cds_end, 0, nil, i, 0))
      @project.labels[label] = base
      label
    end

    # Runs the functions the statements registered for init time (key
    # "execute_init", and "execute" with init=True) or for the defaults.
    def run_statements_at(key)
      @custom.each_value do |spec, parsed|
        run_statement(spec[key], parsed) unless spec[key].nil?
        run_statement(spec["execute"], parsed) if key == "execute_init" && Renpy::Expr.truthy?(spec["init"]) && !spec["execute"].nil?
      end
    end

    def execute_statement(fn, parsed, atl)
      return run_statement(fn, parsed) if atl.nil?
      Renpy::Python.call_value(fn, [parsed], [["atl", atl]], @store)
    rescue Renpy::ExprError => e
      $stderr.puts "[RENPY-PY] uncaught #{e.message}"
      nil
    end

    def run_statement(fn, *args)
      Renpy::Python.call_value(fn, args, [], @store)
    rescue Renpy::ExprError => e
      $stderr.puts "[RENPY-PY] uncaught #{e.message}"
      nil
    end

    # Where control goes behind creator-defined statement i and its block.
    def past_statement(i)
      @post[i] || leave(i, block_end(i))
    end

    # Runs the statement at @pc: execute, then where next says. True when it
    # waits, the rest following once it goes on.
    def run_custom
      i = @pc
      spec, parsed, atl = @custom[i]
      body = block_end(i) > i + 1
      @pc = body && !spec.nil? ? i + 1 : past_statement(i)
      return false if spec.nil?
      execute = Renpy::Expr.truthy?(spec["init"]) ? nil : spec["execute"]
      return false if execute.nil? && spec["next"].nil?
      run_block_lines([]) do
        execute_statement(execute, parsed, atl) unless execute.nil?
        choose_next(i, spec["next"], parsed, body) unless spec["next"].nil?
      end
    end

    def choose_next(i, fn, parsed, body)
      args = [parsed]
      if spec_script?(i)
        into = "creator-defined statement #{i} block"
        @project.labels[into] = i + 1
        args.push(body ? into : nil)
      end
      label = run_statement(fn, *args)
      if label.nil? then @pc = past_statement(i)
      elsif @project.labels.key?(label) then @pc = @project.labels[label]
      else
        $stderr.puts "[RENPY] line #{@stmts[i].line_no}: #{@stmts[i].who}: next gave no label: #{Renpy::Expr.repr(label)}"
        @pc = past_statement(i)
      end
    end

    def spec_script?(i)
      @custom[i][0]["block"].to_s.start_with?("script")
    end

    # Behind statement i: its post_execute, then the next one.
    def run_post(i)
      spec, parsed = @custom[i]
      @pc = leave(i, block_end(i))
      return false if spec["post_execute"].nil?
      run_block_lines([]) { run_statement(spec["post_execute"], parsed) }
    end
  end
end
