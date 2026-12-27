# Ren'Py script layer: project detection plus a line parser for the M1 subset.
#
# Written in the mruby/CRuby common subset so the exact same source loads
# under mruby in the game build and under CRuby in
# scripts/renpy/testbed_check.rb, the way mruby-rpgu2u's data.rb and
# mruby-wolf's wolf.rb do.
#
# The game directory's .rpy and .rpyc files (and .rpyc inside .rpa archives)
# are combined into one script, as Ren'Py does
# (renpy.org/doc/html/language_basics.html). A .rpyc goes through
# Renpy::Compiled (rpyc.rb); one that cannot be read is logged and left out,
# and a tree where nothing loads is refused at boot, never half-run.
module Renpy
  class Error < StandardError; end

  # One parsed statement: kind, indent level, payload, source line.
  # attrs: a say's [attributes, temporary attributes, with] (image.rb), else nil.
  # tl: on the first statement of a translatable group (a say, with the
  # voice lines before it), [translation identifier, statements in it].
  # prio: the init priority of a :define, :default, :init_begin or init
  # python opener.
  Stmt = Struct.new(:kind, :indent, :text, :who, :line_no, :attrs, :block, :tl, :prio)

  # Statement kinds M1 executes or skips deliberately:
  #   :label :say :menu :choice :scene :show :hide :with :jump :call :return
  #   :label who = its parameter list ("name, polite=True"), or nil
  #   :call who = its argument list, or nil; :jump_expr / :call_expr (text =
  #   the target expression, who = call_expr's `pass` arguments)
  #   :define :default (text = name, who = expression) :image
  #   :define_op (text = the target, a define of an item included, who = the
  #   operator and the value)
  #   :init_begin (non-python init block; Project#inits runs it)
  #   :assign (`$ name = expr`; `+=`/`-=` are folded into the expression)
  #   :if :elif :while (text = condition) :else -- blocks by indentation
  #   :choice (who = its `if` condition, or nil)
  #   :call_screen :show_screen :hide_screen (text = screen name); `screen`
  #   blocks are not statements, they land in #screens (screen.rb)
  #   :custom who = registered statement name, text = its arguments, block =
  #   its block's [line, indent, text] lines unless they are statements
  #   :python_line (other `$` lines, `python:`/`init python:` openers and
  #   their bodies -- run by Renpy::Python) :unknown (logged, skipped)
  #   :transform (text = name; its ATL body is in #transforms, not stmts)
  #   :scene and :show with an ATL block: who = its #transforms key
  #   :show_layer :camera (text = layer and `at` clause; who = its ATL
  #   block's #transforms key, or nil)
  #   :menu who = its argument list; :nvl who = its transition; :voice
  #   (text = the file expression, or "sustain")
  #   :image with who nil: an `image x:` ATL block (#transforms "image x")
  #   or a `layeredimage` (#layered)
  class Script
    attr_reader :stmts, :labels, :defines, :defaults, :images, :unknowns, :transforms, :screens, :styles, :layered
    # `translate` blocks by language: translations {identifier => [Stmt]},
    # tl_strings {old => new}, tl_python [[[indent, line], ...], ...],
    # tl_styles {name => Style}.
    attr_reader :translations, :tl_strings, :tl_python, :tl_styles

    # cds: creator-defined statements, as Renpy.cds_scan finds them.
    def self.parse(text, name = "<script>", cds = {})
      new(text, name, cds)
    end

    # A Python file as the [indent, line] rows Python.run takes.
    def self.python_lines(text)
      rows = new("").joined(text).map { |_, line| line }
      new("init python:\n" + rows.map { |r| "    #{r}\n" }.join, "<module>").stmts[1..].map { |s| [s.indent - 4, s.text] }
    end

    def initialize(text, name = "<script>", cds = {})
      @cds = cds
      @stmts = []
      @labels = {}
      @defines = {}
      @defaults = {}
      @images = {}
      @unknowns = []
      # Name -> ATL instructions; a `show ...:` block is keyed "file:line".
      @transforms = {}
      @screens = {}
      @styles = {}
      @layered = {}
      @translations = {}
      @tl_strings = {}
      @tl_python = {}
      @tl_styles = {}
      # The global label `label .x` / `jump .x` resolve against.
      @global_label = nil
      # What `init offset = N` adds to the init priorities after it.
      @init_offset = 0
      # A UTF-8 byte order mark (the SDK's own games start with one) is not
      # part of the first statement.
      text = text.byteslice(3, text.bytesize - 3) if text.getbyte(0) == 0xEF && text.getbyte(1) == 0xBB && text.getbyte(2) == 0xBF
      logical = join_lines(text)
      indent_stack = [0]
      block_stack = [nil]
      # A `python:` / `init python:` block's body is Python, not Ren'Py: every
      # line indented past the opener is a python line. Tracked here
      # (not in classify, which sees one line at a time) as an indent stack.
      py_stack = []
      # An ATL block's body is ATL, not statements: [opener indent, key, lines].
      atl = nil
      # The `screen` being read: [name, line, indent, body lines]; its body
      # is screen language, collected whole for Renpy.parse_screen.
      scr = nil
      # The `style` statement being read: [name, line, indent, header rest,
      # body lines]; style.rb folds it into #styles.
      sty = nil
      # Opener indent of a block being skipped (testcases, `translate x style`).
      trn = nil
      # The `translate` block being read: [indent, language, what, raw lines, line].
      tlb = nil
      # The creator-defined statement whose block is being read: [indent, lines].
      cbl = nil
      # The `layeredimage` being read: [name, line, indent, body lines].
      lim = nil
      logical.each_with_index do |(ln, raw), i|
        next if raw.strip.empty? || raw.strip.start_with?("#")
        indent = raw[/\A */].size
        unless cbl.nil?
          if indent > cbl[0]
            body = strip_comment(raw.strip)
            cbl[1].push([ln, indent, body]) unless body.empty?
            next
          end
          cbl = nil
        end
        unless trn.nil?
          next if indent > trn
          trn = nil
        end
        unless tlb.nil?
          if indent > tlb[0]
            tlb[3].push([ln, raw])
            next
          end
          end_translate(tlb, name)
          tlb = nil
        end
        unless atl.nil?
          if indent > atl[0]
            atl[2].push([ln, indent, strip_comment(raw.strip)])
            next
          end
          end_atl(atl, name)
          atl = nil
        end
        unless scr.nil?
          if indent > scr[2]
            body = strip_comment(raw.strip)
            scr[3].push([ln, indent, body]) unless body.empty?
            next
          end
          @screens[scr[0]] = Renpy.parse_screen(scr[0], scr[1], scr[3], scr[4])
          scr = nil
        end
        unless lim.nil?
          if indent > lim[2]
            lim[3].push([ln, indent, strip_comment(raw.strip)])
            next
          end
          end_layered(lim, name)
          lim = nil
        end
        unless sty.nil?
          if indent > sty[2]
            body = strip_comment(raw.strip)
            sty[4].push(body) unless body.empty?
            next
          end
          end_style(sty, name)
          sty = nil
        end
        while !py_stack.empty? && indent <= py_stack.last
          py_stack.pop
        end
        if !py_stack.empty?
          stmt = Stmt.new(:python_line, indent, raw.strip, nil, ln)
          @stmts.push(stmt)
          next
        end
        if (m = strip_comment(raw.strip).match(/\Ascreen\s+([A-Za-z_]\w*)\s*(?:\((.*)\))?[^()]*:\z/m))
          scr = [m[1], ln, indent, [], m[2]]
          next
        end
        if (m = strip_comment(raw.strip).match(/\Alayeredimage\s+(.+?)\s*:\z/))
          lim = [m[1], ln, indent, []]
          @stmts.push(Stmt.new(:image, indent, m[1], nil, ln))
          next
        end
        if (m = strip_comment(raw.strip).match(/\Astyle\s+([A-Za-z_]\w*)\s*(.*?)\s*:?\z/m))
          sty = [m[1], ln, indent, m[2], []]
          next
        end
        # A language's strings, dialogue, python and styles are kept for
        # when it is chosen.
        if (m = strip_comment(raw.strip).match(/\Atranslate\s+(\w+)\s+(.+?)\s*:\z/m))
          tlb = [indent, m[1], m[2], [], ln]
          next
        end
        # Ren'Py's automated-test scripts (testcases.rpy) never run in a
        # game: one logged unknown per block, its body skipped.
        if (m = strip_comment(raw.strip).match(/\A(testsuite|testcase)\s+(\w+)\s*:\z/))
          trn = indent
          text = "#{m[1]} #{m[2]}: test script, not run"
          @stmts.push(Stmt.new(:unknown, indent, text, nil, ln))
          @unknowns.push([name, ln, text])
          next
        end
        if (cd = Renpy.cds_match(@cds, strip_comment(raw.strip)))
          args = strip_comment(raw.strip)[cd[0].size..].strip
          @stmts.push(Stmt.new(:custom, indent, args, cd[0], ln))
          cbl = [indent, @stmts.last.block = []] unless cd[1].to_s.start_with?("script")
          next
        end
        @label_around = nil
        stmt = classify(raw, ln)
        around = @label_around
        push_label(around[1], indent, ln) if !around.nil? && around[0] == :before
        if stmt
          stmt.line_no = ln
          stmt.prio += @init_offset unless stmt.prio.nil?
          @stmts.push(stmt)
          case stmt.kind
          when :label
            @labels[stmt.text] = @stmts.size - 1
          when :define
            @defines[stmt.text] = stmt.who
          when :default
            @defaults[stmt.text] = stmt.who
          when :image
            if stmt.who.nil?
              atl = [stmt.indent, "image #{stmt.text}", []]
            else
              @images[stmt.text] = stmt.who
            end
          when :python_line
            py_stack.push(stmt.indent) if stmt.text.end_with?(":")
          when :transform
            atl = [stmt.indent, stmt.text, [], stmt.who]
            stmt.who = nil
          when :scene, :show, :show_layer, :camera
            if stmt.text.to_s.end_with?(":")
              stmt.text = stmt.text[0...-1].rstrip
              stmt.who = "#{name}:#{ln}"
              atl = [stmt.indent, stmt.who, []]
            end
          when :menu
            indent_stack.push(stmt.indent + 1)
            block_stack.push(:menu)
          when :choice
            nil
          when :unknown
            @unknowns.push([name, ln, stmt.text])
          end
        end
        push_label(around[1], indent, ln) if !around.nil? && around[0] == :after
        _ = i
        _ = block_stack
      end
      end_atl(atl, name) unless atl.nil?
      @screens[scr[0]] = Renpy.parse_screen(scr[0], scr[1], scr[3], scr[4]) unless scr.nil?
      end_style(sty, name) unless sty.nil?
      end_layered(lim, name) unless lim.nil?
      end_translate(tlb, name) unless tlb.nil?
      assign_tl_ids
    end

    # tlb: see initialize. `strings` holds old/new pairs, `python` code, and
    # anything else is the identifier of the dialogue its body replaces.
    def end_translate(tlb, name)
      _, lang, what, lines, = tlb
      if what == "strings"
        table = (@tl_strings[lang] ||= {})
        old = nil
        lines.each do |ln, raw|
          m = strip_comment(raw.strip).match(/\A(old|new)\s+(.+)\z/m)
          lit = m.nil? ? nil : Renpy.literal_of(m[2])
          if lit.nil?
            @unknowns.push([name, ln, "translate #{lang} strings: #{raw.strip}"])
          elsif m[1] == "old"
            old = lit
          elsif !old.nil?
            table[old] = lit
            old = nil
          end
        end
      elsif (sm = what.match(/\Astyle\s+([A-Za-z_]\w*)\s*(.*)\z/m))
        body = lines.map { |_, raw| strip_comment(raw.strip) }.reject(&:empty?)
        Renpy.style_statement((@tl_styles[lang] ||= {}), sm[1], sm[2], body).each { |u| @unknowns.push([name, tlb[4], u]) }
      elsif what == "python"
        base = lines.empty? ? 0 : lines[0][1][/\A */].size
        (@tl_python[lang] ||= []).push(lines.map { |_, raw| [raw[/\A */].size - base, raw.strip] })
      else
        # `nointeract`: a menu's caption, which its menu shows.
        sub = Script.new(lines.map { |_, raw| raw.sub(NOINTERACT, "\\1\\2") }.join("\n"), name, @cds)
        first = lines.empty? ? 0 : lines[0][0] - 1
        sub.stmts.each { |st| st.line_no = st.line_no.to_i + first }
        sub.unknowns.each { |u| @unknowns.push([name, u[1].to_i + first, u[2]]) }
        (@translations[lang] ||= {})[what] = sub.stmts
      end
    end

    # Gives each say (with the voice lines just before it) the identifier
    # Ren'Py's translation files name it by: the label it is under and the
    # first 8 hex digits of the MD5 of its code, numbered when repeated; an
    # `id` clause sets it outright.
    def assign_tl_ids
      label = nil
      taken = {}
      group = []
      @stmts.each_with_index do |s, i|
        label = close_tl_group(group, label, taken) if !group.empty? && s.indent != @stmts[group[0]].indent
        if s.kind == :say && s.who.nil? && menu_caption?(i)
          # A menu's bare caption is no say: its translation is a string.
          close_tl_group(group, label, taken)
        elsif s.kind == :say
          group.push(i)
          close_tl_group(group, label, taken)
        elsif s.kind == :voice
          group.push(i)
        else
          close_tl_group(group, label, taken)
          label = s.text if s.kind == :label && !s.text.start_with?("_")
        end
      end
      close_tl_group(group, label, taken)
    end

    def close_tl_group(group, label, taken)
      return label if group.empty?
      id = nil
      code = ""
      group.each do |k|
        s = @stmts[k]
        id = s.tl[0] if s.kind == :say && !s.tl.nil?
        s.tl = nil
        code += Renpy.tl_code(s, s.kind == :say && menu_caption?(k)) + "\r\n"
      end
      if id.nil?
        base = (label.nil? ? "" : label.gsub(".", "_") + "_") + Renpy.md5_hex(code)[0, 8]
        id = base
        n = 0
        while taken.key?(id)
          n += 1
          id = "#{base}_#{n}"
        end
      end
      taken[id] = true
      @stmts[group[0]].tl = [id, group.size]
      group.clear
      label
    end

    # Whether the say at idx is a menu's caption: directly inside `menu:`.
    def menu_caption?(idx)
      j = idx - 1
      j -= 1 while j >= 0 && @stmts[j].indent >= @stmts[idx].indent
      j >= 0 && @stmts[j].kind == :menu
    end

    def end_layered(lim, name)
      li, bad = Renpy.parse_layered(lim[3])
      @layered[lim[0]] = li
      bad.each { |ln, text| @unknowns.push([name, ln, "layeredimage #{lim[0]}: #{text}"]) }
    end

    # What the style statement could not apply is an unknown, logged at boot.
    def end_style(sty, name)
      Renpy.style_statement(@styles, sty[0], sty[3], sty[4]).each { |u| @unknowns.push([name, sty[1], u]) }
    end

    # Block context of stmt index in a flat list: the enclosing :menu, if any.
    def menu_of(idx)
      j = idx - 1
      while j >= 0
        s = @stmts[j]
        return j if s.kind == :menu && s.indent < @stmts[idx].indent
        return nil if s.indent < @stmts[idx].indent && s.kind != :choice
        j -= 1
      end
      nil
    end

    SCREEN_STMTS = { "call" => :call_screen, "show" => :show_screen, "hide" => :hide_screen }.freeze

    def joined(text)
      join_lines(text)
    end

    private

    # `menu name:` and `call x from name` define a label at that spot, an
    # empty Label node beside the statement in Ren'Py's AST as well.
    def push_label(label, indent, ln)
      @stmts.push(Stmt.new(:label, indent, label, nil, ln))
      @labels[label] = @stmts.size - 1
    end

    # atl[3]: a transform's parameter list, kept as its first instruction.
    def end_atl(atl, name)
      instrs, bad = ATL.parse(atl[2], atl[3])
      @transforms[atl[1]] = instrs
      bad.each { |ln, text| @unknowns.push([name, ln, "atl: #{text}"]) }
    end

    # A logical line starts at a line start and ends at the line end, unless
    # the line ends inside a string or with unmatched ( [ { (language_basics).
    # M1 folds only backslash continuations and open-paren runs; multi-line
    # strings keep their newlines inside the one logical line. The paren
    # depth and string state carry across the appended lines; each new line
    # is scanned once, from the state the lines before it left.
    def join_lines(text)
      out = []
      buf = nil
      start_ln = 0
      depth = 0
      in_str = nil
      text.each_line.with_index(1) do |raw, ln|
        line = raw.chomp
        if buf.nil?
          start_ln = ln
          buf = line
        else
          buf += "\n" + line
        end
        depth, in_str, cut = scan_line(line, depth, in_str)
        # A comment inside brackets would swallow the lines joined after it.
        buf = buf[0, buf.size - line.size + cut].rstrip unless cut.nil?
        if buf.end_with?("\\") && in_str.nil?
          buf = buf[0...-1]
          next
        end
        if depth == 0 && in_str.nil?
          out.push([start_ln, buf])
          buf = nil
        end
      end
      out.push([start_ln, buf]) unless buf.nil?
      out
    end

    # [depth, open quote, where a comment inside brackets starts or nil]
    def scan_line(line, depth, in_str)
      cut = nil
      esc = false
      i = 0
      while i < line.size
        c = line[i]
        if in_str
          if esc
            esc = false
          elsif c == "\\"
            esc = true
          elsif c == in_str
            in_str = nil
          end
        elsif c == '"' || c == "'"
          in_str = c
        elsif c == "(" || c == "[" || c == "{"
          depth += 1
        elsif c == ")" || c == "]" || c == "}"
          depth -= 1 if depth > 0
        elsif c == "#"
          cut = i if depth > 0
          break
        end
        i += 1
      end
      [depth, in_str, cut]
    end

    def strip_comment(line)
      depth = 0
      in_str = nil
      esc = false
      i = 0
      while i < line.size
        c = line[i]
        if in_str
          if esc
            esc = false
          elsif c == "\\"
            esc = true
          elsif c == in_str
            in_str = nil
          end
        elsif c == '"' || c == "'"
          in_str = c
        elsif c == "#" && depth == 0
          return line[0...i].rstrip
        end
        i += 1
      end
      line
    end

    # Splits a say line into [who, text]: `"text"`, `who "text"` or
    # `"Name" "text"`. A string speaker keeps its quotes, so Renpy.speaker
    # can tell a literal name from a variable.
    NOINTERACT = /(["'])\s+nointeract\b(\s*(?:\(.*\))?(?:\s+with\s.*)?\s*)\z/m.freeze

    def split_say(line)
      # `id name` fixes the line's translation id (assign_tl_ids).
      idm = line.match(/\A(.*["'])\s+id\s+([A-Za-z_]\w*)\s*\z/m)
      unless idm.nil?
        line = idm[1]
        @say_id = idm[2]
      end
      m = line.match(/\A(?:([A-Za-z_]\w*|"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*')\s+)?("(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*')\s*\z/m)
      return [m[1], unquote(m[2]), nil] unless m.nil?
      Renpy.say_attributes(line) || say_arguments(line)
    end

    # `who "text" (a=1) with t`: the say, its arguments fourth in the attrs.
    def say_arguments(line)
      at = 0
      while (q = line.index(/["']\s*\(/, at))
        from = line.index("(", q + 1)
        to = Renpy.bracket_end(line, from)
        say = to.nil? ? nil : split_say(line[0...from] + line[to..])
        unless say.nil?
          attrs = say[2] || [[], [], nil]
          return [say[0], say[1], attrs + [line[(from + 1)...(to - 1)].strip]]
        end
        at = q + 1
      end
      nil
    end

    def unquote(s)
      Renpy.unquote(s)
    end

    # `.x` names a label local to the last global label, as Ren'Py's
    # parser qualifies it.
    def local_label(name)
      return name unless name.start_with?(".")
      @global_label.nil? ? name[1..] : @global_label + name
    end

    def classify(raw, ln)
      indent = raw[/\A */].size
      line = strip_comment(raw.strip)
      return nil if line.empty?
      mk = ->(kind, text = nil, who = nil) { Stmt.new(kind, indent, text, who, 0) }
      if (m = line.match(/\Alabel\s+((?:[A-Za-z_]\w*)?(?:\.[A-Za-z_]\w*)?)\s*(?:\((.*)\))?\s*:\s*\z/m)) && !m[1].empty?
        @global_label = m[1] unless m[1].include?(".")
        return mk.call(:label, local_label(m[1]), m[2].nil? ? nil : Renpy.norm_args(m[2]))
      end
      if (m = line.match(/\Amenu\s*([A-Za-z_]\w*)?\s*(?:\((.*)\))?\s*:\s*\z/m))
        @label_around = [:before, m[1]] unless m[1].nil?
        # who: the menu's arguments (`menu (nvl=True):`), nil without any.
        return mk.call(:menu, nil, m[2].nil? ? nil : Renpy.norm_args(m[2]))
      end
      if (m = line.match(/\A"((?:[^"\\]|\\.)*)"\s*:\s*\z/m) || line.match(/\A'((?:[^'\\]|\\.)*)'\s*:\s*\z/m))
        return mk.call(:choice, unquote(m[0][0] + m[1] + m[0][0]))
      end
      if (m = line.match(/\A("(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*')\s+if\s+(.+?)\s*:\s*\z/m))
        return mk.call(:choice, unquote(m[1]), m[2])
      end
      if (m = line.match(/\A(if|elif|while)\s+(.+?)\s*:\s*\z/m))
        return mk.call(m[1].to_sym, m[2])
      end
      if line.match(/\Aelse\s*:\s*\z/)
        return mk.call(:else, nil)
      end
      # Before say: `voice "f.ogg"` reads like a line by a speaker `voice`.
      if (m = line.match(/\Avoice\s+(.+?)\s*\z/))
        return mk.call(:voice, m[1])
      end
      @say_id = nil
      if line.match?(NOINTERACT) && (say = split_say(line.sub(NOINTERACT, "\\1\\2")))
        say[1] += "{nw}"
        st = mk.call(:say, say[1], say[0])
        st.attrs = say[2]
        return st
      end
      if (say = split_say(line))
        st = mk.call(:say, say[1], say[0])
        st.attrs = say[2]
        st.tl = [@say_id] unless @say_id.nil?
        return st
      end
      if (m = line.match(/\A(call|show|hide)\s+screen\s+([A-Za-z_]\w*)(?:\s*\((.*)\))?/m))
        return mk.call(SCREEN_STMTS[m[1]], m[2], m[3])
      end
      if (m = line.match(/\Ajump\s+expression\s+(.+?)\s*\z/m))
        return mk.call(:jump_expr, m[1])
      end
      if (m = line.match(/\Ajump\s+(\.?[A-Za-z_][\w.]*)/))
        return mk.call(:jump, local_label(m[1]))
      end
      if (m = line.match(/\Acall\s+expression\s+(.+?)(?:\s+pass\s*\((.*)\))?(?:\s+from\s+([A-Za-z_]\w*))?\s*\z/m))
        @label_around = [:after, m[3]] unless m[3].nil?
        return mk.call(:call_expr, m[1], m[2].nil? ? nil : Renpy.norm_args(m[2]))
      end
      if (m = line.match(/\Acall\s+(\.?[A-Za-z_][\w.]*)\s*(?:\((.*)\))?(?:\s+from\s+([A-Za-z_]\w*))?\s*\z/m))
        @label_around = [:after, m[3]] unless m[3].nil?
        return mk.call(:call, local_label(m[1]), m[2].nil? ? nil : Renpy.norm_args(m[2]))
      end
      if (m = line.match(/\Acall\s+(\.?[A-Za-z_][\w.]*)/))
        return mk.call(:call, local_label(m[1]))
      end
      if line.match(/\Areturn\s*\z/)
        return mk.call(:return, nil)
      end
      if (m = line.match(/\Ascene\s*(.*?)\s*\z/))
        return mk.call(:scene, m[1].empty? ? nil : m[1])
      end
      if (m = line.match(/\Atransform\s+([A-Za-z_]\w*)\s*(?:\((.*)\))?\s*:\z/m))
        # who carries the parameters to end_atl only; the stmt drops them.
        return mk.call(:transform, m[1], m[2].nil? ? nil : Renpy.norm_args(m[2]))
      end
      # `show layer` and `camera` are statements of their own, as in Ren'Py's parser.
      if (m = line.match(/\A(?:show\s+layer\s+(.+?)|camera\b(.*?))\s*\z/))
        return mk.call(:show_layer, m[1]) unless m[1].nil?
        t = m[2].strip
        # camera's layer defaults to master.
        t = "master #{t}".rstrip if t.empty? || t.start_with?(":") || t.split[0] == "at"
        return mk.call(:camera, t)
      end
      if (m = line.match(/\Ashow\s+(.+?)\s*\z/))
        return mk.call(:show, m[1])
      end
      if (m = line.match(/\Ahide\s+(.+?)\s*\z/))
        return mk.call(:hide, m[1])
      end
      if line.match(/\Awith\s+/)
        return mk.call(:with, line.sub(/\Awith\s+/, ""))
      end
      if (m = line.match(/\Anvl\s+(clear|show|hide)\b\s*(.*?)\s*\z/))
        # who: `nvl show dissolve`'s transition, nil without one.
        return mk.call(:nvl, m[1], m[2].empty? ? nil : m[2])
      end
      if line.match(/\Apause\b/)
        return mk.call(:pause, line.sub(/\Apause\s*/, ""))
      end
      if (m = line.match(/\Awindow\s+(show|hide|auto)\b/))
        return mk.call(:window, m[1])
      end
      if (m = line.match(/\A(play|stop|queue)\s+(.+?)\s*\z/))
        # Audio statements (renpy.org/doc/html/audio.html): the channel is
        # the first word after the keyword; everything else (file and
        # options, or just fadeout) stays in text for the runtime to sort
        # out -- an option it does not know is logged, never an error.
        rest = m[2]
        channel = rest.split.first
        return mk.call(m[1].to_sym, rest, channel)
      end
      if (m = line.match(/\A(define|default)\s+(?:([-+]?\d+)\s+)?([A-Za-z_][\w.]*)\s*=\s*(.+?)\s*\z/m))
        return init_stmt(mk.call(m[1].to_sym, m[3], m[4]), m[2])
      end
      if (m = line.match(/\Adefine\s+(?:([-+]?\d+)\s+)?([A-Za-z_][\w.]*(?:\[.+?\])?)\s*(\+=|\|=|=)\s*(.+?)\s*\z/m))
        return init_stmt(mk.call(:define_op, m[2], "#{m[3]} #{m[4]}"), m[1])
      end
      if (m = line.match(/\Aimage\s+([^=]+?)\s*=\s*(.+?)\s*\z/m))
        return mk.call(:image, m[1].strip, m[2].strip)
      end
      if (m = line.match(/\Aimage\s+([^=]+?)\s*:\z/))
        return mk.call(:image, m[1])
      end
      if (m = line.match(/\Ainit\s+(?:([-+]?\d+)\s+)?python\b.*:\s*\z/))
        return init_stmt(mk.call(:python_line, line), m[1])
      end
      if (m = line.match(/\Ainit\s+offset\s*=\s*([-+]?\d+)\s*\z/))
        @init_offset = m[1].to_i
        return nil
      end
      # The empty statement; the .rpyc keeps a Pass node, read as nothing.
      return nil if line == "pass"
      # One statement on the `init N` line itself.
      if (m = line.match(/\Ainit\s+(?:([-+]?\d+)\s+)?((?:define|default|image)\s.+)\z/m))
        stmt = classify(m[2], ln)
        stmt.prio = m[1].to_i unless stmt.nil? || stmt.prio.nil?
        return stmt
      end
      if (m = line.match(/\Ainit\b\s*([-+]?\d+)?.*:\s*\z/))
        return init_stmt(mk.call(:init_begin, line), m[1])
      end
      if line.start_with?("$")
        py = line[1..].strip
        m = py.match(/\A([A-Za-z_][\w.]*)\s*([-+]?=)\s*(.*?)\s*\z/m)
        # `x == y` matches with a right side starting "=": not an assignment.
        if m.nil? || m[3].start_with?("=")
          return mk.call(:python_line, py)
        end
        expr = m[2] == "=" ? m[3] : "#{m[1]} #{m[2][0]} (#{m[3]})"
        return mk.call(:assign, m[1], expr)
      end
      if line.match(/\Apython\b.*:\s*\z/)
        return mk.call(:python_line, line)
      end
      mk.call(:unknown, line)
    end

    def init_stmt(stmt, prio)
      stmt.prio = prio.to_i
      stmt
    end
  end

  # Still-image extensions Ren'Py scans for (renpy.org/doc/html/
  # displaying_images.html: .jpg, .jpeg, .png, .webp, .avif, .svg).
  IMAGE_EXTS = %w[.png .jpg .jpeg .webp .avif .svg].freeze

  # Property keywords that can follow an image name in show/scene/hide
  # (renpy.org/doc/html/displaying_images.html: at, as, behind, onlayer,
  # zorder, plus the with clause). Image names never contain them, so the
  # name is everything before the first one.
  SHOW_PROPS = %w[at as behind onlayer zorder with].freeze

  # Splits a show/hide/scene remainder into [image name, tag]: the name is
  # the words before any property keyword, the tag the word after `as`, else
  # the name's first word. Pure string logic, covered by the per-gem unit
  # tests.
  def self.show_parts(text)
    words = text.strip.split
    cut = words.index { |w| SHOW_PROPS.include?(w) } || words.size
    name = words[0...cut].join(" ")
    as = words[cut..].index("as")
    [name, as.nil? ? name.split.first : (words[cut + as + 1] || name.split.first)]
  end

  # The transform names of a show's `at` clause, split at top-level commas
  # ("at left, Position(xalign=0.3, yalign=1)" -> two names); [] when the
  # statement has no `at`.
  def self.show_at(text)
    words = text.strip.split
    i = words.index("at")
    return [] if i.nil?
    rest = words[(i + 1)..]
    cut = rest.index { |w| SHOW_PROPS.include?(w) } || rest.size
    transform_names(rest[0...cut].join(" "))
  end

  # The transforms of an at clause, split at its outer commas.
  def self.transform_names(clause)
    names = []
    buf = ""
    depth = 0
    j = 0
    while j < clause.size
      c = clause[j]
      depth += 1 if c == "("
      depth -= 1 if c == ")" && depth > 0
      if c == "," && depth == 0
        names.push(buf.strip)
        buf = ""
      else
        buf += c
      end
      j += 1
    end
    names.push(buf.strip)
    names.reject { |n| n.empty? }
  end

  # The transition of a show/scene/hide's trailing `with` clause, or nil.
  def self.with_clause(text)
    t = text.to_s[/\bwith\s+(.+?)\s*\z/, 1]
    t.nil? || t.empty? ? nil : t
  end

  # Frames per second of Graphics.update, the clock transitions count in.
  TRANSITION_FPS = 60
  # Built-in transitions blended here (renpy.org/doc/html/transitions.html),
  # as the Dissolve/Fade calls Ren'Py defines them with.
  TRANSITIONS = {
    "dissolve" => "Dissolve(0.5)",
    "fade" => "Fade(0.5, 0.0, 0.5)",
    "flash" => 'Fade(0.1, 0.0, 0.5, color="#fff")'
  }.freeze

  # A `with` expression as the blend to run, frame counts at TRANSITION_FPS:
  # { kind: "dissolve", frames: n } or { kind: "fade", out:, hold:, in:,
  # color: "#rgb" }; { kind: "none" } for None; nil for anything not blended.
  # defs (Project#defines) resolves `define`d names, nested ones included.
  def self.transition_spec(src, defs = nil)
    src = defined_transition(src.to_s.strip, defs)
    return { kind: "none" } if src.empty? || src == "None"
    sub = src.match(/\ASubTransition\s*\((.*)\)\z/m)
    return sub_transition(sub[1], defs) unless sub.nil?
    m = src.match(/\A(Dissolve|Fade)\s*\((.*)\)\z/m)
    # Moves, wipes, slides and the approximated ones (transition.rb).
    return motion_spec(src, defs) if m.nil?
    pos = []
    kw = {}
    split_args(m[2]).each do |a|
      km = a.match(/\A([A-Za-z_]\w*)\s*=\s*(.*)\z/m)
      if km.nil?
        pos.push(a)
      else
        kw[km[1]] = km[2].strip
      end
    end
    if m[1] == "Dissolve"
      f = transition_frames(pos[0] || kw["time"])
      return f.nil? ? nil : warped({ kind: "dissolve", frames: f }, kw["time_warp"])
    end
    o = transition_frames(pos[0] || kw["out_time"])
    h = transition_frames(pos[1] || kw["hold_time"])
    i = transition_frames(pos[2] || kw["in_time"])
    return nil if o.nil? || h.nil? || i.nil?
    out = { kind: "fade", out: o, hold: h, in: i, color: literal_of(kw["color"]) || "#000" }
    out[:widget] = kw["widget"] unless kw["widget"].nil? || kw["widget"] == "None"
    out
  end

  # SubTransition((x, y, w, h), trans): trans inside the rectangle, a cut
  # around it. Only a Dissolve or Fade is cut to it (:rect).
  def self.sub_transition(args, defs)
    pos, kw = transition_args(args)
    inner = transition_spec(pos[1] || kw["trans"] || "None", defs)
    rect = Expr.value(pos[0] || kw["rect"] || "None", {})
    return inner if inner.nil? || inner[:kind] == "none"
    return nil unless rect.is_a?(Array) && rect.size == 4 && rect.all? { |n| n.is_a?(Integer) }
    return inner.merge(rect: rect) if inner[:kind] == "dissolve" || inner[:kind] == "fade"
    inner.merge(approx: "SubTransition: runs on the whole screen")
  rescue ExprError
    nil
  end

  # Seconds as a literal ("0.5", "1", ".25") to whole frames; nil otherwise.
  def self.transition_frames(secs)
    s = secs.to_s.strip
    return nil unless s.match?(/\A(\d+\.?\d*|\.\d+)\z/)
    (s.to_f * TRANSITION_FPS).round.to_i
  end

  # Built-in position transforms (renpy.org/doc/html/transforms.html
  # #built-in-transforms) as [xpos, xanchor, ypos, yanchor] in halves of the
  # screen / image size, so placement stays integer: xalign a is
  # xpos = xanchor = a. `default` is what a show without `at` gets.
  TRANSFORMS = {
    "default" => [1, 1, 2, 2],
    "center" => [1, 1, 2, 2],
    "left" => [0, 0, 2, 2],
    "right" => [2, 2, 2, 2],
    "truecenter" => [1, 1, 1, 1],
    "top" => [1, 1, 0, 0],
    "topleft" => [0, 0, 0, 0],
    "topright" => [2, 2, 0, 0],
    "offscreenleft" => [0, 2, 2, 2],
    "offscreenright" => [2, 0, 2, 2],
  }.freeze

  # Top-left [x, y] of an img_w x img_h image under transform name on a
  # scr_w x scr_h screen, or nil for a transform not in TRANSFORMS.
  def self.place(name, img_w, img_h, scr_w, scr_h)
    t = TRANSFORMS[name]
    return nil if t.nil?
    [(scr_w * t[0] - img_w * t[1]) / 2, (scr_h * t[2] - img_h * t[3]) / 2]
  end

  # Breaks styled text runs ([[text, style], ...], flow markers already
  # dropped) into rows no wider than width: at spaces, at "\n", and between
  # any two characters of 3+ bytes in UTF-8 (CJK has no spaces to break at).
  # A word wider than a whole row breaks at a character. The caller owns
  # the font metrics: measure.call(text, style) is the drawn width. Returns
  # rows of [[text, style], ...]; adjacent runs of one style are merged.
  def self.wrap_segments(segs, width, measure)
    rows = [[]]
    x = 0
    segs.each do |seg|
      st = seg[1]
      wrap_tokens(seg[0]).each do |tok|
        if tok == "\n"
          rows.push([])
          x = 0
          next
        end
        space = tok.end_with?(" ")
        word = space ? tok[0, tok.size - 1] : tok
        unless word.empty?
          ww = measure.call(word, st)
          if x > 0 && x + ww > width
            rows.push([])
            x = 0
          end
          if ww > width
            k = 0
            while k < word.size
              c = word[k]
              cw = measure.call(c, st)
              if x > 0 && x + cw > width
                rows.push([])
                x = 0
              end
              wrap_push(rows.last, c, st)
              x += cw
              k += 1
            end
          else
            wrap_push(rows.last, word, st)
            x += ww
          end
        end
        # Wraps happen only before a word, so a space ends its row and never
        # starts a wrapped one.
        next unless space
        wrap_push(rows.last, " ", st)
        x += measure.call(" ", st)
      end
    end
    rows
  end

  # Wrapped rows cut into pages of at most max_rows each, for a say window
  # that cannot grow to show them all. A cap below 1 still yields one row a
  # page, so confirming always makes progress.
  def self.paginate(rows, max_rows)
    n = max_rows < 1 ? 1 : max_rows
    return [rows] if rows.size <= n
    pages = []
    i = 0
    while i < rows.size
      pages.push(rows[i, n])
      i += n
    end
    pages
  end

  # Index of the first NVL line to keep when lines of these pixel heights
  # (oldest first, the newest last) share a page avail pixels tall: 0 when
  # they all fit, else the newest alone -- the page clears rather than scrolls.
  def self.nvl_page_start(heights, avail)
    sum = 0
    heights.each { |h| sum += h }
    sum <= avail || heights.size <= 1 ? 0 : heights.size - 1
  end

  # Words with their one trailing space, "\n", and each 3+-byte character
  # on its own.
  def self.wrap_tokens(str)
    out = []
    buf = ""
    i = 0
    while i < str.size
      c = str[i]
      if c == "\n" || c.bytesize >= 3
        out.push(buf) unless buf.empty?
        out.push(c)
        buf = ""
      elsif c == " "
        out.push(buf + " ")
        buf = ""
      else
        buf += c
      end
      i += 1
    end
    out.push(buf) unless buf.empty?
    out
  end

  def self.wrap_push(row, text, style)
    last = row.last
    if !last.nil? && last[1] == style
      last[0] = last[0] + text
    else
      row.push([text, style])
    end
  end

  # A quoted Python string literal's text: \n, \t, \\ and the escaped quote
  # are decoded.
  def self.unquote(s)
    q = s[0]
    inner = s[1...-1]
    inner = inner.gsub("\\n", "\n").gsub("\\t", "\t")
    inner = inner.gsub("\\" + q, q).gsub("\\\\", "\\")
    inner
  end

  # A string literal (optionally wrapped in _() for translation) as its text;
  # nil for anything else: None, a variable, an expression.
  def self.literal_of(v)
    v = v.to_s.strip
    m = v.match(/\A_\(\s*(.*?)\s*\)\z/m)
    v = m[1] unless m.nil?
    m = v.match(/\A[rRuU]?("(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*')\z/m)
    m.nil? ? nil : unquote(m[1])
  end

  # Splits call arguments at top-level commas, keeping strings and nested
  # brackets whole.
  # s cut at spaces outside brackets and quotes.
  def self.split_words(s)
    out = []
    until s.empty?
      w, s = lead_expr(s)
      out.push(w) unless w.empty?
    end
    out
  end

  # Call arguments read in scope: [positional values, {name => value}].
  def self.call_values(src, scope)
    pos = []
    kw = {}
    split_args(src).each do |a|
      m = a.match(/\A([A-Za-z_]\w*)\s*=(?!=)\s*(.*)\z/m)
      if !m.nil?
        kw[m[1]] = Expr.value(m[2], scope)
      elsif a.start_with?("**")
        more = Expr.value(a[2..], scope)
        more.is_a?(Hash) ? kw.merge!(more) : $stderr.puts("[RENPY] #{a}: not a dict; dropped")
      elsif a.start_with?("*")
        more = Expr.value(a[1..], scope)
        more.nil? ? $stderr.puts("[RENPY] #{a}: nothing to unpack; dropped") : pos.concat(Expr.iter_values(more))
      else
        pos.push(Expr.value(a, scope))
      end
    end
    [pos, kw]
  end

  def self.split_args(s)
    out = []
    buf = ""
    depth = 0
    in_str = nil
    esc = false
    i = 0
    while i < s.size
      c = s[i]
      if in_str
        if esc
          esc = false
        elsif c == "\\"
          esc = true
        elsif c == in_str
          in_str = nil
        end
      elsif c == '"' || c == "'"
        in_str = c
      elsif c == "(" || c == "[" || c == "{"
        depth += 1
      elsif c == ")" || c == "]" || c == "}"
        depth -= 1
      elsif c == "," && depth == 0
        out.push(buf.strip)
        buf = ""
        i += 1
        next
      end
      buf += c
      i += 1
    end
    out.push(buf.strip) unless buf.strip.empty?
    out
  end

  # A parameter or argument list in one spelling ("a, b=1"), so the .rpy
  # parser and the .rpyc translator agree on it.
  def self.norm_args(s)
    split_args(s).map do |a|
      m = a.match(/\A(\**[A-Za-z_]\w*)\s*=(?!=)\s*(.*)\z/m)
      m.nil? ? a : "#{m[1]}=#{m[2]}"
    end.join(", ")
  end

  # The unknown-statement text of a translate block that is not read.
  def self.translate_skip(lang, what)
    "translate #{lang} #{what} (not applied)"
  end

  # A statement as Ren'Py's get_code writes it, which a translation
  # identifier is the digest of. caption: a menu's, said without waiting.
  def self.tl_code(s, caption = false)
    return "voice #{s.text}" if s.kind == :voice
    a = s.attrs || []
    parts = []
    parts.push(s.who) unless s.who.nil?
    parts.concat(a[0]) unless a[0].nil?
    parts.push("@").concat(a[1]) unless a[1].nil? || a[1].empty?
    what = ""
    prev = nil
    # A space after a space is escaped, so the lexer does not fold them.
    s.text.to_s.gsub("\\", "\\\\").gsub("\n", "\\n").gsub('"', '\\"').each_char do |c|
      what += c == " " && prev == " " ? "\\ " : c
      prev = c
    end
    parts.push("\"#{what}\"")
    parts.push("nointeract") if caption
    parts.push("(#{norm_args(a[3])})") unless a[3].nil?
    parts.push("with", a[2]) unless a[2].nil?
    parts.join(" ")
  end

  MD5_SHIFTS = [7, 12, 17, 22, 5, 9, 14, 20, 4, 11, 16, 23, 6, 10, 15, 21].freeze

  # MD5 of a string as hex. Words are [high, low] 16-bit halves: mrb_int is
  # 32-bit on the cross targets, where a whole word would be a bignum.
  def self.md5_hex(str)
    bytes = str.bytes
    bits = bytes.size * 8
    bytes.push(0x80)
    bytes.push(0) while bytes.size % 64 != 56
    4.times { |i| bytes.push((bits >> (8 * i)) & 0xff) }
    4.times { bytes.push(0) }
    st = [[0x6745, 0x2301], [0xefcd, 0xab89], [0x98ba, 0xdcfe], [0x1032, 0x5476]]
    at = 0
    while at < bytes.size
      m = (0...16).map do |k|
        o = at + k * 4
        [bytes[o + 2] | (bytes[o + 3] << 8), bytes[o] | (bytes[o + 1] << 8)]
      end
      a, b, c, d = st
      64.times do |i|
        f = [0, 0]
        g = i
        2.times do |h|
          f[h] = case i / 16
                 when 0 then (b[h] & c[h]) | ((b[h] ^ 0xffff) & d[h])
                 when 1 then (d[h] & b[h]) | ((d[h] ^ 0xffff) & c[h])
                 when 2 then b[h] ^ c[h] ^ d[h]
                 else c[h] ^ (b[h] | (d[h] ^ 0xffff))
                 end
        end
        g = (5 * i + 1) % 16 if i / 16 == 1
        g = (3 * i + 5) % 16 if i / 16 == 2
        g = (7 * i) % 16 if i / 16 == 3
        k = Math.sin(i + 1).abs * 65536.0
        kh = k.floor
        f = md5_add(md5_add(md5_add(f, a), [kh, ((k - kh) * 65536.0).floor]), m[g])
        a = d
        d = c
        c = b
        b = md5_add(b, md5_rotl(f, MD5_SHIFTS[(i / 16) * 4 + i % 4]))
      end
      st = [md5_add(st[0], a), md5_add(st[1], b), md5_add(st[2], c), md5_add(st[3], d)]
      at += 64
    end
    hex = "0123456789abcdef"
    out = ""
    st.each do |hi, lo|
      [lo & 0xff, lo >> 8, hi & 0xff, hi >> 8].each { |v| out += hex[v >> 4] + hex[v & 15] }
    end
    out
  end

  def self.md5_add(x, y)
    lo = x[1] + y[1]
    [(x[0] + y[0] + (lo >> 16)) & 0xffff, lo & 0xffff]
  end

  def self.md5_rotl(x, n)
    hi, lo = x
    if n >= 16
      hi, lo = lo, hi
      n -= 16
    end
    return [hi, lo] if n == 0
    [((hi << n) | (lo >> (16 - n))) & 0xffff, ((lo << n) | (hi >> (16 - n))) & 0xffff]
  end

  # The language whose translate blocks apply (nil: the game's own) and
  # its string table, set by the runtime (PlayScene#set_language).
  def self.language
    @language
  end

  def self.set_language(lang, strings, known = [])
    @language = lang
    @tl_table = strings
    @known_languages = known
  end

  def self.known_languages
    @known_languages || []
  end

  # Ren'Py translates a whole displayed string before it substitutes.
  def self.translate_string(s)
    t = @tl_table
    return s if t.nil?
    t[s] || s
  end

  # A `define` right-hand side `Character(...)` / `NVLCharacter(...)` as a
  # Hash of the arguments the say renderer uses (:name, :kind, :color,
  # :what_color, :what_prefix, :what_suffix), holding only those given; nil
  # for any other value. :kind is the source word: adv, nvl, or the name of
  # a character to inherit from (renpy.org/doc/html/dialogue.html).
  def self.character_of(rhs)
    m = rhs.to_s.strip.match(/\A(Character|NVLCharacter|ADVCharacter)\s*\((.*)\)\z/m)
    return nil if m.nil?
    ch = {}
    ch[:kind] = "nvl" if m[1] == "NVLCharacter"
    pos = 0
    split_args(m[2]).each do |a|
      km = a.match(/\A([A-Za-z_]\w*)\s*=\s*(.*)\z/m)
      key = km.nil? ? [:name, :kind][pos] : km[1].to_sym
      val = km.nil? ? a : km[2].strip
      pos += 1 if km.nil?
      case key
      when :name
        # Only None means "no name"; a variable name is shown as written.
        ch[:name] = val == "None" ? nil : (literal_of(val) || val)
      when :kind
        ch[:kind] = val
      when :color, :who_color
        ch[:color] = literal_of(val)
      when :what_color, :what_prefix, :what_suffix, :image, :voice_tag
        ch[key] = literal_of(val)
      when :ctc, :ctc_pause, :ctc_timedpause
        ch[key] = ctc_of(val)
      when :ctc_position
        ch[key] = literal_of(val)
      when :what_slow_cps
        ch[:slow_cps] = val.to_f if val.match?(/\A\d+(\.\d*)?\z/)
      when :dynamic
        # The name is then an expression, read at each line (PyRef.live_name).
        ch[:dynamic] = val == "True"
      end
    end
    ch
  end

  # A Character's ctc= source as [:image, name] (a string names an image,
  # as displayable() reads it) or [:text, str] for Text("..."); nil for None
  # or anything else (logged).
  def self.ctc_of(src)
    lit = literal_of(src)
    return [:image, lit] unless lit.nil?
    m = src.to_s.strip.match(/\AText\((.*)\)\z/m)
    text = m.nil? ? nil : literal_of(split_args(m[1])[0])
    return [:text, text] unless text.nil?
    $stderr.puts "[RENPY-CTC] ctc #{src}: not an image name or Text(); not drawn" unless src.to_s.strip == "None"
    nil
  end

  # Speakers Ren'Py defines itself: `narrator` (a say with no who) and `adv`
  # speak nameless in the window, `nvl` on the NVL page, `centered`
  # mid-screen with no window.
  BUILTIN_SPEAKERS = { "narrator" => "adv", "adv" => "adv", "nvl" => "nvl", "centered" => "centered" }.freeze

  # The character a say's who resolves to: a quoted literal name, a define'd
  # Character (kind= inheriting from adv/nvl or another character), a
  # built-in, else the bare word as the name. A game may redefine the
  # narrator, so a nil who looks `narrator` up too. The result always has
  # :name and :kind ("adv", "nvl" or "centered").
  def self.speaker(defines, who, depth = 0)
    who = "narrator" if who.nil?
    lit = literal_of(who)
    return { name: lit, kind: "adv" } unless lit.nil?
    ch = character_of(defines[who])
    if ch.nil?
      # The narrator is a Character of kind adv, so a redefined adv's
      # arguments (ctc=, colours) reach it too.
      return speaker(defines, "adv", depth + 1) if who == "narrator" && !character_of(defines["adv"]).nil?
      b = BUILTIN_SPEAKERS[who]
      return { name: nil, kind: b } unless b.nil?
      return { name: who, kind: "adv" }
    end
    parent = ch[:kind] || "adv"
    # depth bounds a kind= cycle between defines.
    base = parent != who && depth < 8 ? speaker(defines, parent, depth + 1) : { name: nil, kind: "adv" }
    out = base.dup
    ch.each { |k, v| out[k] = v unless k == :kind }
    out
  end

  # Text tags (renpy.org/doc/html/text.html) the say renderer draws with a
  # style change. Opening and closing forms share the name.
  TEXT_STYLE_TAGS = %w[b i u s].freeze
  # Tags whose argument follows an `=` (and plain). Only color and size are
  # drawn; the rest are known so they are not logged as unknown.
  TEXT_ARG_TAGS = %w[color size font k outlinecolor alpha a cps plain].freeze
  # Flow-control tags: they do not style, they pace the text.
  TEXT_MARKERS = { "w" => :wait, "p" => :page, "nw" => :nowait, "fast" => :fast }.freeze

  # Expands one string of dialogue into [[text, style], ...] plus marker
  # entries [[:wait, nil], ...], in order. style is a Hash of the attributes
  # active for that run: :bold, :italic, :underline, :strike, :color, :size,
  # :font. An unknown tag is dropped from the text and reported as
  # [:unknown, name], so the caller can log it; escapes are
  # \n, \\, \[, \{ and the doubled {{ }}. Pure string logic, unit-tested.
  def self.expand_text(text)
    out = []
    style = {}
    open_tags = []
    buf = ""
    flush = lambda do
      unless buf.empty?
        out.push([buf, style.dup])
        buf = ""
      end
    end
    s = text.to_s
    i = 0
    while i < s.size
      c = s[i]
      if c == "\\" && i + 1 < s.size
        nxt = s[i + 1]
        if nxt == "n"
          buf += "\n"
        elsif nxt == "\\" || nxt == "[" || nxt == "{"
          buf += nxt
        else
          buf += c + nxt
        end
        i += 2
      elsif c == "{" && s[i + 1] == "{"
        buf += "{"
        i += 2
      elsif c == "}" && s[i + 1] == "}"
        buf += "}"
        i += 2
      elsif c == "{"
        close = s.index("}", i + 1)
        if close.nil?
          buf += c
          i += 1
        else
          tag = s[(i + 1)...close].strip
          i = close + 1
          case tag_of(tag)
          when :close
            # Match by tag name: an open entry carries its argument too
            # ("color=#f00" closes on {/color}). A stray close is dropped
            # without splitting the text, as Ren'Py ignores it.
            name = tag[1..]
            at = open_tags.rindex { |t| t.split("=", 2)[0] == name }
            unless at.nil?
              flush.call
              open_tags.delete_at(at)
              style = style_of(open_tags)
            end
          when :marker
            flush.call
            name, arg = tag.split("=", 2)
            out.push([TEXT_MARKERS[name], arg])
          when :style
            flush.call
            open_tags.push(tag)
            style = style_of(open_tags)
          when :gap
            flush.call
            out.push(text_gap(tag, style))
          else
            flush.call
            out.push([:unknown, tag.split("=", 2)[0]])
          end
        end
      else
        buf += c
        i += 1
      end
    end
    flush.call
    out
  end

  # A say's expand_text entries cut at its {w}/{p} waits into stages
  # [[runs, wait], ...]: runs are the styled runs a stage adds; wait ends it,
  # [:wait|:page, frames] (frames nil: confirm only), nil on the last stage,
  # or :nowait there for {nw}. {p}'s next stage starts on a new row; {fast}
  # drops the waits (and {nw}) before it, as Ren'Py starts the line there.
  def self.text_stages(segs)
    stages = [[[], nil]]
    nowait = false
    segs.each do |seg|
      kind = seg[0]
      if seg[1].is_a?(Hash)
        stages.last[0].push(seg)
      elsif kind == :wait || kind == :page
        stages.last[1] = [kind, seg[1].nil? ? nil : transition_frames(seg[1])]
        stages.push([kind == :page ? [["\n", {}]] : [], nil])
      elsif kind == :fast
        # :fast marks the runs shown at once, never typed out.
        runs = []
        stages.each do |st|
          st[0].each do |r|
            fst = r[1].dup
            fst[:fast] = true
            runs.push([r[0], fst])
          end
        end
        stages = [[runs, nil]]
        nowait = false
      elsif kind == :nowait
        nowait = true
      end
    end
    stages.last[1] = :nowait if nowait
    stages
  end

  # {space=N} as a " " run N pixels wide, {vspace=N} as a line break with
  # N pixels under it (style :space / :vspace; PlayScene#wrap_runs).
  def self.text_gap(tag, style)
    name, arg = tag.split("=", 2)
    st = style.dup
    st[name.to_sym] = arg.to_s.strip.match?(/\A\d+\z/) ? arg.to_i : 0
    [name == "space" ? " " : "\n", st]
  end

  # :close for /name, :marker for w/p/nw/fast, :gap for space/vspace,
  # :style for a known style tag,
  # nil for anything else (kept literal).
  def self.tag_of(tag)
    return :close if tag.start_with?("/")
    name = tag.split("=", 2)[0]
    return :marker if TEXT_MARKERS.key?(name)
    return :gap if name == "space" || name == "vspace"
    return :style if TEXT_STYLE_TAGS.include?(name) || TEXT_ARG_TAGS.include?(name)
    nil
  end

  # The style a stack of open tags produces: later tags win for the
  # argument tags, the boolean ones toggle by presence.
  def self.style_of(open_tags)
    st = {}
    open_tags.each do |t|
      name, arg = t.split("=", 2)
      case name
      when "b" then st[:bold] = true
      when "i" then st[:italic] = true
      when "u" then st[:underline] = true
      when "s" then st[:strike] = true
      when "color" then st[:color] = arg
      when "size" then st[:size] = arg
      when "font" then st[:font] = arg
      # {cps=N} sets the speed, {cps=*N} scales it (see Renpy.run_cps).
      when "cps"
        if arg.to_s.start_with?("*")
          st[:cps_mult] = (st[:cps_mult] || 1.0) * arg[1..].to_f
        else
          st[:cps] = arg.to_f
        end
      end
    end
    st
  end

  # Ren'Py image resolution, without any rendering: an `image` statement
  # naming a file wins; otherwise the game/images/ tree is searched
  # recursively for a basename matching the image name case-insensitively.
  # Returns the game-relative path, or nil. Pure project + filesystem logic,
  # so the CRuby harness covers it without RGSS; PlayScene#set_background
  # only draws what this resolves.
  def self.resolve_image(project, name)
    spec = image_spec(project, name)
    spec.nil? || spec[0] != :file ? nil : spec[1]
  end

  # What an image name displays, as data PlayScene#build_image draws:
  #   [:file, rel] [:solid, "#rgb"(, w, h)] [:composite, w, h, [[x, y, spec], ...]]
  #   [:transform, spec, {prop => Float, crop Array, rotate_pad bool}, [ignored prop names]]
  #   [:scale, spec, w, h] [:flip, spec, horizontal, vertical]
  #   [:python, displayable] [:pattern, "blinds" or "squares"] (displayable.rb)
  #   [:unsupported, what] -- logged by the runtime, never drawn
  # nil when the name resolves to nothing.
  def self.image_spec(project, name, depth = 0)
    src = project.images[name]
    if src.nil? || src.empty?
      own = image_block_spec(project, name, depth)
      return own unless own.nil?
      return [:pattern, PATTERNS[name]] if PATTERNS.key?(name)
      expr = show_expression(name)
      return python_spec(project, expr[0], depth) unless expr.nil?
      rel = find_image("#{project.dir}/game/images", "game/images", name.downcase)
      return [:file, rel] unless rel.nil?
      # Not an image's name: a file or a colour, as `show expression` gives.
      return [:file, File.join("game", name)] if IMAGE_EXTS.include?(File.extname(name).downcase)
      return [:solid, name] if name.start_with?("#")
      return BUILTIN_IMAGES.key?(name) ? [:solid, BUILTIN_IMAGES[name]] : nil
    end
    spec = displayable_spec(project, src, depth)
    return spec unless spec[0] == :python
    # One object an image, however often it is shown.
    obj = PyLib.image_object(name, src)
    obj.is_a?(String) || obj.nil? ? spec : [:python, obj]
  end

  # Images Ren'Py's own common code defines, used when the game has none
  # of that name.
  BUILTIN_IMAGES = { "black" => "#000" }.freeze

  # The size a Solid is given, a Float being a fraction of the room.
  def self.solid_size(kw, scope = {})
    pair = Expr.value(kw["xysize"] || "None", scope) || [Expr.value(kw["xsize"] || "None", scope), Expr.value(kw["ysize"] || "None", scope)]
    pair.compact.empty? ? [] : pair
  end

  # What a [:solid, colour(, w, h)] fills of a w x h room.
  def self.solid_box(spec, w, h)
    [[spec[2], w], [spec[3], h]].map { |own, room| own.is_a?(Float) ? (own * room).round : own || room }
  end

  # Displayable classes drawn here; LayeredImage, Movie and the rest are
  # reported as unsupported.
  IMAGE_CALLS = %w[Solid Composite LiveComposite Transform Image im.Scale im.Flip im.Grayscale im.Sepia].freeze
  # Transform properties applied to the image; others are logged as ignored.
  # rotate turns the sprite showing it (image.rb); crop cuts the drawn child.
  IMAGE_PROPS = %w[zoom xzoom yzoom alpha xalign yalign rotate].freeze
  # Transform properties that need a displayable object to draw them.
  DRAWN_PROPS = %w[xysize size xsize ysize maxsize fit corner1 corner2 crop_relative xtile ytile xpan ypan additive blend nearest fps
                   zpos zzoom xrotate yrotate zrotate orientation matrixanchor matrixtransform point_to perspective gl_cull_face].freeze

  # A string is a colour ("#..."), a file (has a dot) or another image's
  # name, as renpy.easy.displayable reads it. Project#merge stores literals
  # unquoted, so both spellings arrive here.
  def self.displayable_spec(project, src, depth)
    return [:unsupported, "image reference loop"] if depth > 8
    s = src.to_s.strip
    m = s.match(/\A([A-Za-z_][\w.]*)\s*\((.*)\)\z/m)
    if !m.nil? && m[1] == "Movie"
      # [:movie, file, the still shown where it cannot play (or nil),
      # {"loop", "size", "mask" (a second file, or true for side_mask),
      # "channel"}];
      # PlayScene#movie_bitmap opens it.
      _, kw = transition_args(m[2])
      still = [kw["image"], kw["start_image"]].find { |v| !v.nil? && v != "None" }
      still = displayable_spec(project, still, depth + 1) unless still.nil?
      play = literal_of(kw["play"].to_s)
      return still || [:unsupported, "Movie"] if play.nil?
      size = Expr.value(kw["size"] || "None", {})
      return [:movie, play, still, { "loop" => kw["loop"] != "False", "size" => int_pair?(size) ? size : nil,
                                     "mask" => kw["side_mask"] == "True" ? true : literal_of(kw["mask"].to_s),
                                     "channel" => literal_of(kw["channel"].to_s) }]
    end
    unless m.nil?
      spec = IMAGE_CALLS.include?(m[1]) ? call_spec(project, m[1], split_args(m[2]), depth) : nil
      # A displayable of the game's own, or one only Python makes, alone or
      # inside a Transform or Composite: Python's value of the whole.
      made = spec.nil? || python_part?(spec) ? python_spec(project, s, depth) : nil
      return made || spec || [:unsupported, m[1]]
    end
    lit = literal_of(s) || s
    return [:solid, lit] if lit.start_with?("#")
    return [:file, File.join("game", lit)] if lit.include?(".")
    named = s.match?(/\A[A-Za-z_]\w*\z/) ? PyLib.quiet_value(s) : nil
    # `image x = my_widget`: a name holding a displayable.
    return [:python, named] if PyLib.displayable?(named)
    spec = image_spec(project, lit, depth + 1)
    spec = python_spec(project, s, depth) if spec.nil? && !named.nil?
    spec.nil? ? [:unsupported, "no image #{lit.inspect}"] : spec
  end

  def self.call_spec(project, fn, args, depth)
    pos = []
    kw = {}
    args.each do |a|
      km = a.match(/\A([A-Za-z_]\w*)\s*=(?!=)\s*(.*)\z/m)
      if km.nil?
        pos.push(a)
      else
        kw[km[1]] = km[2].strip
      end
    end
    child = lambda { |src| src.nil? ? [:unsupported, "#{fn} without a child"] : displayable_spec(project, src, depth + 1) }
    case fn
    when "Solid"
      color = literal_of(pos[0] || kw["color"])
      color.nil? ? [:unsupported, "Solid(#{args.join(', ')})"] : [:solid, color] + solid_size(kw)
    when "Image"
      file = literal_of(pos[0] || kw["filename"])
      file.nil? ? [:unsupported, "Image(#{args.join(', ')})"] : [:file, File.join("game", file)]
    when "Composite", "LiveComposite"
      size = Expr.value(pos[0] || kw["size"] || "None", {})
      return [:unsupported, "#{fn} size"] unless int_pair?(size)
      parts = []
      i = 1
      while i + 1 < pos.size
        at = Expr.value(pos[i], {})
        return [:unsupported, "#{fn} position #{pos[i]}"] unless int_pair?(at)
        parts.push([at[0], at[1], child.call(pos[i + 1])])
        i += 2
      end
      [:composite, size[0], size[1], parts]
    when "Transform"
      # PyLib.render_transform's own drawing knows all of these.
      return nil if kw.keys.any? { |k| k == "shader" || DRAWN_PROPS.include?(k) }
      props = {}
      ignored = []
      kw.each do |k, v|
        next if k == "child"
        if k == "matrixcolor"
          m = ColorMatrix.parse(v)
          m.nil? ? ignored.push(k) : props[k] = m
          next
        end
        if k == "blur"
          n = Expr.value(v, {})
          n.is_a?(Numeric) ? props[k] = n.to_f : ignored.push(k)
          next
        end
        next if k == "mesh" || k == "mesh_pad"
        n = Expr.value(v, {})
        if IMAGE_PROPS.include?(k) && n.is_a?(Numeric)
          props[k] = n.to_f
        elsif k == "crop" && n.is_a?(Array) && n.size == 4 && n.all? { |c| c.is_a?(Numeric) }
          props[k] = n
        elsif k == "rotate_pad" && (n == true || n == false)
          props[k] = n
        else
          ignored.push(k)
        end
      end
      [:transform, child.call(pos[0] || kw["child"]), props, ignored]
    when "im.Grayscale", "im.Sepia"
      m = ColorMatrix.parse(fn == "im.Sepia" ? "SepiaMatrix()" : "SaturationMatrix(0.0)")
      [:transform, child.call(pos[0] || kw["im"]), { "matrixcolor" => m }, []]
    when "im.Scale"
      w = Expr.value(pos[1] || kw["width"] || "None", {})
      h = Expr.value(pos[2] || kw["height"] || "None", {})
      return [:unsupported, "im.Scale size"] unless int_pair?([w, h])
      [:scale, child.call(pos[0]), w, h]
    else # im.Flip
      hz = Expr.truthy?(Expr.value(kw["horizontal"] || pos[1] || "False", {}))
      vt = Expr.truthy?(Expr.value(kw["vertical"] || pos[2] || "False", {}))
      [:flip, child.call(pos[0]), hz, vt]
    end
  end

  def self.int_pair?(v)
    v.is_a?(Array) && v.size == 2 && v[0].is_a?(Integer) && v[1].is_a?(Integer)
  end

  # The first unsupported part of a spec, or nil when all of it draws.
  def self.image_unsupported(spec)
    case spec[0]
    when :unsupported then spec[1]
    when :composite
      spec[3].each do |part|
        u = image_unsupported(part[2])
        return u unless u.nil?
      end
      nil
    when :transform, :scale, :flip, :place then image_unsupported(spec[1])
    when :movie then spec[2].nil? ? nil : image_unsupported(spec[2])
    when :layers, :choose, :atl then image_block_unsupported(spec)
    end
  end

  # One-line summary of a spec for the log.
  def self.describe_image(spec)
    case spec[0]
    when :file then spec[1]
    when :solid then "solid #{spec[1]}"
    when :composite then "composite #{spec[1]}x#{spec[2]} of #{spec[3].map { |p| describe_image(p[2]) }.join(', ')}"
    when :transform
      props = spec[2].keys.sort.map { |k| k == "matrixcolor" ? k : "#{k}=#{spec[2][k]}" }.join(" ")
      "transform #{props} of #{describe_image(spec[1])}"
    when :scale then "scale #{spec[2]}x#{spec[3]} of #{describe_image(spec[1])}"
    when :python then "displayable #{PyLib.native_name(spec[1])}"
    when :pattern then "tile #{spec[1]}"
    when :flip then "flip#{spec[2] ? ' h' : ''}#{spec[3] ? ' v' : ''} of #{describe_image(spec[1])}"
    when :layers, :choose, :atl then describe_image_block(spec)
    when :movie then "movie #{spec[1]}"
    when :place then "#{describe_image(spec[1])} at #{spec[2].keys.sort.map { |k| "#{k}=#{spec[2][k]}" }.join(' ')}"
    else "unsupported #{spec[1]}"
    end
  end

  def self.find_image(dir, rel, wanted)
    found = nil
    Dir.foreach(dir) do |e|
      next if e == "." || e == ".."
      if File.directory?("#{dir}/#{e}")
        found = find_image("#{dir}/#{e}", "#{rel}/#{e}", wanted)
        break unless found.nil?
      else
        base = e.sub(/\.[^.]*\z/, "")
        if base.downcase == wanted &&
           IMAGE_EXTS.include?(File.extname(e).downcase)
          found = "#{rel}/#{e}"
          break
        end
      end
    end
    found
  # StandardError: this mruby build defines no SystemCallError (CI), so
  # any failure of the optional lookup above means no image.
  rescue StandardError
    nil
  end

  # Save slots: save/<n>.rpysave (1-based) under the project. Slot 1 is the
  # autosave written at every say (what Continue resumes); the rest are only
  # written from the in-game save picker. Path, listing, labels and parsing
  # live here so the CRuby harness covers them without RGSS.
  AUTO_SLOT = 1
  SAVE_SLOTS = 4

  def self.slot_path(dir, slot)
    "#{dir}/save/#{slot}.rpysave"
  end

  # The picker row for a slot: the line it resumes at, or "empty".
  def self.slot_label(project, slot)
    name = slot == AUTO_SLOT ? "Auto" : "Slot #{slot}"
    st = parse_save(project.dir, slot)
    return "#{name}: empty" if st.nil?
    s = project.stmts[st["pc"].to_i]
    line = "pc #{st['pc']}"
    unless s.nil? || s.kind != :say
      who = Renpy.speaker(project.defines, s.who)[:name]
      line = who.nil? || who.empty? ? s.text : "#{who}: #{s.text}"
    end
    "#{name}: #{line}"
  end

  # One slot as {"pc" => n, "call" => [..], "bg" => rel,
  # "shown" => [[tag, rel], ...], "at" => [[tag, transform], ...],
  # "vars" => [[name, repr], ...], "scope" => [[frame, name, repr], ...]},
  # or nil when there is none. `at` and `scope` lines are separate so a slot
  # written before they existed still loads (every tag at default, no
  # scopes). A var's repr is read back with Renpy::Expr.value.
  def self.parse_save(dir, slot)
    path = slot_path(dir, slot)
    return nil unless File.exist?(path)
    state = { "call" => [], "shown" => [], "at" => [], "vars" => [], "scope" => [], "layers" => [] }
    File.open(path, "r") do |f|
      f.each_line do |l|
        l = l.chomp
        k, v = l.split("=", 2)
        next if v.nil?
        case k
        when "pc" then state["pc"] = v
        when "call" then state["call"].push(v.to_i)
        when "bg", "chans", "screens" then state[k] = v
        when "music", "mfile", "mqueue" then (state[k] ||= []).push(v)
        when "shown"
          tag, rel = v.split(":", 2)
          state["shown"].push([tag, rel])
        when "at"
          tag, name = v.split(":", 2)
          state["at"].push([tag, name])
        when "z"
          tag, z = v.split(":", 2)
          (state["z"] ||= {})[tag] = z.to_i
        when "from"
          # The built-in position a tag's ATL transform started from.
          tag, name = v.split(":", 2)
          (state["from"] ||= []).push([tag, name])
        when "kept"
          # What the transforms before a tag's own left it (ATL#kept).
          tag, repr = v.split(":", 2)
          (state["kept"] ||= []).push([tag, repr]) unless repr.nil?
        when "layer"
          # kind|frames|block key|statement text (see layer_rows).
          row = v.split("|", 4)
          state["layers"].push(row) if row.size == 4
        when "var"
          name, repr = v.split(":", 2)
          state["vars"].push([name, repr]) unless repr.nil?
        when "scope"
          # frame:name[:repr]; no repr means the name was unset before the call.
          frame, name, repr = v.split(":", 3)
          state["scope"].push([frame.to_i, name, repr]) unless name.nil?
        end
      end
    end
    state["pc"].nil? ? nil : state
  rescue StandardError
    nil
  end

  # Adds every renpy.register_statement("name", ..., block=...) in text to
  # cds as name => its block argument ("script", "True", ... or nil).
  def self.cds_scan(text, cds)
    at = 0
    while (i = text.index("renpy.register_statement(", at))
      at = i + 25
      depth = 1
      j = at
      while j < text.size && depth > 0
        c = text[j]
        depth += 1 if c == "("
        depth -= 1 if c == ")"
        j += 1
      end
      args = text[at...j - 1]
      m = args.match(/\A\s*(?:name\s*=\s*)?["']([^"']+)["']/)
      next if m.nil?
      b = args.match(/\bblock\s*=\s*(["']?)([\w-]+)\1/)
      cds[m[1].strip.split.join(" ")] = b.nil? || b[2] == "False" ? nil : b[2]
    end
    cds
  end

  # [name, block] of the registered statement line starts with (the
  # longest name wins, as in Ren'Py's statement trie), or nil.
  def self.cds_match(cds, line)
    best = nil
    cds.each_key do |name|
      next unless line.start_with?(name)
      rest = line[name.size]
      next unless rest.nil? || rest == " " || rest == ":"
      best = name if best.nil? || name.size > best.size
    end
    best.nil? ? nil : [best, cds[best]]
  end

  # A whole project: the game/ dir plus every .rpy parsed in name order,
  # flattened into one statement list the way Ren'Py combines all files
  # into a single script (first label definition wins).
  class Project
    # rpyc_only: loose .rpyc files with no .rpy. compiled: the .rpyc scripts
    # that loaded; compiled_failed: [name, message] for those that did not.
    # cds: the creator-defined statements, name => block argument.
    attr_reader :dir, :stmts, :labels, :defines, :defaults, :images, :unknowns, :transforms, :screens,
                :cds, :styles, :layered, :rpyc_only, :rpa_files, :archives, :compiled, :compiled_failed,
                :translations, :tl_strings, :tl_python, :tl_index, :tl_styles, :tl_regions, :inits

    def self.each_script(game, prefix = "", &block)
      Dir.foreach("#{game}/#{prefix}") do |e|
        next if e.start_with?(".")
        rel = prefix + e
        path = "#{game}/#{rel}"
        if File.directory?(path)
          next if rel == "saves" || rel == "cache"
          # mruby-io raises NotImplementedError for symlink? on Windows.
          next if File::ALT_SEPARATOR.nil? && File.symlink?(path)
          each_script(game, rel + "/", &block)
        elsif e.end_with?(".rpy") || e.end_with?(".rpyc") || (prefix.empty? && e.end_with?(".rpa"))
          block.call(rel)
        end
      end
    end

    def self.project?(dir)
      game = "#{dir}/game"
      return false unless File.directory?(game)
      # A translation alone is not a game.
      each_script(game) { |e| return true unless e.end_with?(".rpa") || (e.start_with?("tl/") && !e.start_with?("tl/None/")) }
      false
    end

    def initialize(dir)
      @dir = dir
      @stmts = []
      @labels = {}
      @defines = {}
      @defaults = {}
      @images = {}
      @unknowns = []
      @transforms = {}
      @screens = {}
      @styles = {}
      @layered = {}
      @translations = {}
      @tl_strings = {}
      @tl_python = {}
      @tl_styles = {}
      @rpyc_only = []
      @rpa_files = []
      @archives = {}
      @compiled = []
      @compiled_failed = []
      load_scripts
      StdLib.add_screens(self)
    end

    # A loose file shadows the archives, as in Ren'Py; a name that only an
    # archive holds comes from there.
    def read(rel)
      path = "#{@dir}/#{rel}"
      begin
        return File.open(path, "rb") { |f| f.read }
      rescue StandardError
        # StandardError: no SystemCallError in this mruby; a missing loose
        # file just means "look in the archives".
      end
      @archives.each_value do |a|
        return a.read(rel) if a.exist?(rel)
      end
      raise Error, "#{rel}: not found on disk or in any archive"
    end

    # A sound's path as RGSS::Audio finds it, from the project's folder; the
    # name is as the game gives it, from game/ or game/audio/.
    def audio_path(file, channel = nil)
      info = channel.nil? ? nil : Renpy.channel_info(channel.split(" ")[0])
      file = "#{info[2]}#{file}#{info[3]}" unless info.nil?
      ["game/", "game/audio/"].each do |dir|
        rel = dir + file
        return rel if File.exist?("#{@dir}/#{rel}") || @archives.values.any? { |a| a.exist?(rel) }
      end
      file
    end

    # nil when there is no such file.
    def audio_bytes(file)
      read(audio_path(file))
    rescue Error => e
      $stderr.puts "[RENPY-AUDIO] #{e.message}"
      nil
    end

    # {text of a line => its translation}, of the lines that have one.
    def dialogue_map(language)
      blocks = @translations[language] || {}
      out = {}
      @stmts.each_with_index do |s, i|
        next if s.tl.nil?
        line = @stmts[i, s.tl[1]].find { |t| t.kind == :say }
        said = (blocks[s.tl[0]] || []).find { |t| t.kind == :say }
        out[line.text] = said.text unless line.nil? || said.nil?
      end
      out
    end

    # The languages with a translate block, besides the game's own.
    def languages
      (@translations.keys + @tl_strings.keys + @tl_python.keys + @tl_styles.keys).uniq.reject { |l| l == "None" }.sort
    end

    # The game's styles with those of `translate key style` over them;
    # true when that changed any.
    def language_styles(key)
      return false if @tl_styles[key].nil? && @base_styles.nil?
      @base_styles ||= Renpy.style_merge({}, @styles)
      @styles.keys.each { |k| @styles.delete(k) }
      Renpy.style_merge(@styles, @base_styles)
      Renpy.style_merge(@styles, @tl_styles[key]) unless @tl_styles[key].nil?
      true
    end

    def title
      opt = nil
      begin
        opt = read("game/options.rpy")
      # StandardError, as find_image: no SystemCallError in this mruby;
      # Error is one of its subclasses anyway.
      rescue StandardError
        opt = nil
      end
      if opt
        m = opt.match(/config\.name\s*=\s*["']([^"']+)["']/)
        return m[1] unless m.nil?
      end
      File.basename(@dir)
    end

    # config.screen_width/height out of gui.init(w, h), a define or
    # options.rpy; Ren'Py default 1280x720.
    # The file statement i stands in, as Ren'Py names it.
    def file_of(i)
      f = @files.reverse.find { |from, _| from <= i }
      f.nil? ? nil : f[1]
    end

    def screen_size
      w, h = Renpy.gui_screen_size(@stmts, 1280, 720)
      begin
        opt = read("game/options.rpy")
        mw = opt.match(/config\.screen_width\s*=\s*(\d+)/)
        mh = opt.match(/config\.screen_height\s*=\s*(\d+)/)
        w = mw[1].to_i if mw
        h = mh[1].to_i if mh
      rescue StandardError
        nil
      end
      [w, h]
    end

    private

    def load_scripts
      game = "#{@dir}/game"
      # [first statement, file] of each script in #stmts.
      @files = []
      rpy = []
      rpyc = []
      Project.each_script(game) do |e|
        rpy.push(e) if e.end_with?(".rpy")
        rpyc.push(e) if e.end_with?(".rpyc")
        @rpa_files.push(e) if e.end_with?(".rpa")
      end
      # Open archives before the scripts are read, so a project whose .rpy
      # files live inside one still loads (loose files shadow them). A
      # corrupt archive is refused by name and the others still open.
      @rpa_files.sort.each do |e|
        begin
          @archives[e] = Archive.open("#{game}/#{e}")
        rescue Error => err
          $stderr.puts "[RENPY] game/#{e}: #{err.message}"
        end
      end
      # One script per game-relative name, combined in name order as Ren'Py
      # does: a .rpy wins over its .rpyc, a loose .rpyc over an archived one.
      units = {}
      rpy.each { |e| units[e.sub(/\.rpy\z/, "")] = [e] }
      rpyc.sort.each do |e|
        base = e.sub(/\.rpyc\z/, "")
        next if units.key?(base)
        @rpyc_only.push(e)
        units[base] = [e]
      end
      @archives.each do |file, a|
        a.entries.each_key do |m|
          next unless m.end_with?(".rpyc")
          base = m.sub(%r{\Agame/}, "").sub(/\.rpyc\z/, "")
          units[base] = [m, file, a] unless units.key?(base)
        end
      end
      # Statements registered anywhere parse in every file.
      texts = {}
      cds = @cds = {}
      units.each do |base, u|
        next unless u[0].end_with?(".rpy")
        texts[base] = read("game/#{u[0]}")
        Renpy.cds_scan(texts[base], cds)
      end
      units.keys.sort.each do |base|
        e, file, a = units[base]
        sc = e.end_with?(".rpy") ? Script.parse(texts[base], e, cds) : load_compiled(e, file, a, cds)
        next if sc.nil?
        @files.push([@stmts.size, "game/#{base}.rpy"])
        merge(sc)
      end
      order_inits
      index_translations
    end

    # `python early` runs while Ren'Py still reads the scripts.
    EARLY = -1_000_000

    # What runs before the game starts, by priority and then in script order:
    # [:define, stmt] or [:python, [[indent, line], ...]]. The definitions a
    # name keeps in #defines and #defaults are the last to run.
    def order_inits
      found = {}
      put = ->(prio, entry) { (found[prio] ||= []).push(entry) }
      i = 0
      while i < @stmts.size
        i = add_init(i, nil, put)
      end
      @inits = []
      last = { define: {}, default: {} }
      found.keys.sort.each do |prio|
        found[prio].each do |e|
          @inits.push(e) unless e[0] == :default
          last[e[0]][e[1].text] = e[1].who if last.key?(e[0])
        end
      end
      @defines.merge!(last[:define])
      # Replaced whole: a `default` may read one of a lower priority.
      @defaults.replace(last[:default])
    end

    # Reads statement i for order_inits; inside an `init:` block prio is the
    # block's. Returns the index to go on from.
    def add_init(i, prio, put)
      s = @stmts[i]
      case s.kind
      when :define, :default then put.call(prio || s.prio || 0, [s.kind, s])
      when :define_op then put.call(prio || s.prio || 0, [:python, [[0, "#{s.text} #{s.who}"]]])
      when :python_line
        early = s.text.match?(/\Apython\s+early\b/)
        return i + 1 unless s.text.end_with?(":") && (early || s.text.start_with?("init"))
        j = block_after(i)
        put.call(early ? EARLY : s.prio || 0, [:python, @stmts[(i + 1)...j].map { |b| [b.indent, b.text] }])
        return j
      when :init_begin then return add_init_block(i, put)
      end
      i + 1
    end

    # An `init:` block's own Python (`$` lines, `python:`, `if`, `while`), and
    # the other statements that run then.
    def add_init_block(i, put)
      prio = @stmts[i].prio || 0
      stop = block_after(i)
      lines = []
      i += 1
      while i < stop
        s = @stmts[i]
        head = init_line(s)
        if head.nil?
          put.call(prio, [:python, lines]) unless lines.empty? || s.indent > lines[0][0]
          lines = [] unless lines.empty? || s.indent > lines[0][0]
          i = add_init(i, prio, put)
          next
        end
        lines.push([s.indent, head])
        # An opener's block may hold only statements that are not Python.
        lines.push([@stmts[i + 1].indent, "pass"]) if head.end_with?(":") && i + 1 < stop && @stmts[i + 1].indent > s.indent
        i += 1
        next unless s.kind == :python_line && s.text.end_with?(":")
        while i < stop && @stmts[i].indent > s.indent
          lines.push([@stmts[i].indent, @stmts[i].text])
          i += 1
        end
      end
      put.call(prio, [:python, lines]) unless lines.empty?
      stop
    end

    # Statement s as a line of Python, nil when it is none.
    def init_line(s)
      case s.kind
      when :assign then "#{s.text} = #{s.who}"
      when :if, :elif, :while then "#{s.kind} #{s.text}:"
      when :else then "else:"
      when :python_line
        return s.text unless s.text.end_with?(":")
        s.text.match?(/\A(init|python\s+early)\b/) ? nil : "if True:"
      end
    end

    def block_after(i)
      j = i + 1
      j += 1 while j < @stmts.size && @stmts[j].indent > @stmts[i].indent
      j
    end

    # tl_index[language][identifier]: the say that replaces a line, or, for
    # a block of anything else, where it starts in #stmts: a region after
    # the scripts that the line calls, a return before and at the end of it.
    def index_translations
      @tl_index = {}
      # Where the called blocks start: nothing before it is one.
      @tl_regions = @stmts.size
      @translations.each do |lang, blocks|
        idx = (@tl_index[lang] = {})
        blocks.each do |id, body|
          next if body.empty?
          if body.size == 1 && body[0].kind == :say
            idx[id] = body[0]
            next
          end
          @stmts.push(Stmt.new(:return, 0, nil, nil, 0))
          idx[id] = @stmts.size
          body.each { |s| @stmts.push(s) }
          @stmts.push(Stmt.new(:return, body[0].indent, nil, nil, body.last.line_no))
        end
      end
    end

    # A .rpyc that cannot be read is recorded and logged, never half-run.
    def load_compiled(member, file, archive, cds)
      name = archive.nil? ? "game/#{member}" : "game/#{file}:#{member}"
      bytes = archive.nil? ? read("game/#{member}") : archive.read(member)
      sc = Compiled.load(bytes, name, cds)
      @compiled.push(name)
      sc
    rescue Error => err
      # Compiled's and Archive's messages already start with the file name.
      @compiled_failed.push([name, err.message])
      $stderr.puts "[RENPY] #{err.message}"
      nil
    end

    def merge(sc)
      base = @stmts.size
      sc.stmts.each { |s| @stmts.push(s) }
      sc.labels.each { |k, v| @labels[k] = base + v unless @labels.key?(k) }
      sc.defines.each { |k, v| @defines[k] = v }
      sc.defaults.each { |k, v| @defaults[k] = v }
      # An image statement names a file (possibly quoted) for the image;
      # store it unquoted so the runtime can join it onto the game dir.
      sc.images.each { |k, v| @images[k] = v.to_s.gsub(/\A["']|["']\z/, "") }
      sc.unknowns.each { |u| @unknowns.push(u) }
      sc.transforms.each { |k, v| @transforms[k] = v }
      sc.screens.each { |k, v| @screens[k] = v }
      sc.layered.each { |k, v| @layered[k] = v }
      Renpy.style_merge(@styles, sc.styles)
      sc.translations.each { |lang, h| h.each { |id, body| (@translations[lang] ||= {})[id] = body } }
      sc.tl_strings.each { |lang, h| h.each { |old, new| (@tl_strings[lang] ||= {})[old] = new } }
      sc.tl_python.each { |lang, blocks| (@tl_python[lang] ||= []).concat(blocks) }
      sc.tl_styles.each { |lang, st| Renpy.style_merge((@tl_styles[lang] ||= {}), st) }
    end
  end
end
