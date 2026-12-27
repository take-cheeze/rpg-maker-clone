# Compiled Ren'Py scripts (.rpyc), read without running any of their Python.
#
# Container (renpy/script.py read_rpyc_data): "RENPY RPC2" followed by
# (slot, start, length) little-endian 32-bit triples ending at slot 0; each
# slot is a zlib stream. Slot 1 is the pickle of (data, stmts) before
# Ren'Py's static transforms -- the tree as parsed. A file without the magic
# is the older form: the whole file is that zlib stream.
#
# The pickled renpy.ast nodes come back from Unpickler as PyObject data and
# are translated here into the same Stmt list Script.parse produces for the
# source, nested blocks flattened by indent so the runtime's block logic
# (collect_choices) reads both alike.
module Renpy
  class Compiled
    RPC2 = "RENPY RPC2"
    # Column step of one nested block, as in the .rpy sources.
    STEP = 4
    # Ren'Py's parser wraps these in an Init node; Script.parse sees the
    # bare statement, so a lone one (or a layeredimage) is unwrapped.
    INIT_UNWRAP = %w[Define Default Image Transform Screen Style Testcase].freeze
    # Structure only: no statement of their own in the source.
    SILENT = %w[Pass PostUserStatement EndTranslate].freeze

    attr_reader :stmts, :labels, :defines, :defaults, :images, :unknowns, :transforms, :screens, :styles, :layered,
                :translations, :tl_strings, :tl_python, :tl_styles

    # cds: creator-defined statements, as Renpy.cds_scan finds them; the ones
    # this file registers join them.
    def self.load(bytes, name, cds = {})
      new(read_ast(bytes, name), name, cds)
    end

    # The top-level node list of a .rpyc file's slot 1. Every Error raised
    # here names the file.
    def self.read_ast(bytes, name)
      raw = Renpy.zlib_inflate(slot1(bytes, name), name)
      begin
        pair = Unpickler.new(raw).run
      rescue Error => e
        raise Error, "#{name}: #{e.message}"
      end
      unless pair.is_a?(Array) && pair.size == 2 && pair[1].is_a?(Array)
        raise Error, "#{name}: not a (data, stmts) pickle"
      end
      pair[1]
    end

    def self.slot1(bytes, name)
      return bytes unless bytes.start_with?(RPC2)
      pos = RPC2.size
      while pos + 12 <= bytes.bytesize
        slot = word(bytes, pos)
        break if slot.zero?
        if slot == 1
          start = word(bytes, pos + 4)
          len = word(bytes, pos + 8)
          raise Error, "#{name}: slot 1 past the end" if start + len > bytes.bytesize
          return bytes.byteslice(start, len)
        end
        pos += 12
      end
      raise Error, "#{name}: no slot 1 in the RPC2 header"
    end

    def self.word(b, at)
      b.getbyte(at) | (b.getbyte(at + 1) << 8) | (b.getbyte(at + 2) << 16) | (b.getbyte(at + 3) << 24)
    end

    def initialize(nodes, name = "<rpyc>", cds = {})
      @name = name
      @cds = cds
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
      emit_block(file_body(nodes), 0)
    end

    private

    # Ren'Py's parser ends every file's node list with a Return of its own
    # (renpy/parser.py parse); the source has no such statement.
    def file_body(nodes)
      return nodes unless nodes.is_a?(Array) && node?(nodes.last, "Return") && nodes.last["expression"].nil?
      nodes[0...-1]
    end

    # A menu's say caption compiles to Say(interact=False) just before the
    # Menu; it goes back inside the menu, where the source has it. A run of
    # TranslateStrings is one `translate x strings:` block.
    def emit_block(nodes, indent)
      return unless nodes.is_a?(Array)
      i = 0
      while i < nodes.size
        n = nodes[i]
        nxt = nodes[i + 1]
        if say_caption?(n) && nxt.is_a?(PyObject) && nxt.short == "Menu"
          emit_menu(nxt, indent, n)
          i += 2
          next
        end
        trans = paired_with(nodes, i)
        unless trans.nil?
          emit_node(nxt, indent, " with #{trans}")
          i += 3
          next
        end
        if node?(n, "TranslateString")
          old = str(n["old"])
          new = str(n["new"])
          (@tl_strings[str(n["language"]) || "None"] ||= {})[old] = new unless old.nil? || new.nil?
        else
          emit_node(n, indent)
        end
        i += 1
      end
    end

    # `show x with d` compiles to With(None, paired=d), Show, With(d); it
    # reads back as the one statement the source has. d, or nil.
    def paired_with(nodes, i)
      n = nodes[i]
      return nil unless node?(n, "With") && !n["paired"].nil?
      img = nodes[i + 1]
      last = nodes[i + 2]
      return nil unless img.is_a?(PyObject) && %w[Show Scene Hide].include?(img.short) && img["imspec"].is_a?(Array)
      return nil unless node?(last, "With") && last["paired"].nil? && str(last["expr"]) == str(n["paired"])
      str(n["paired"])
    end

    def with_text(text, suffix)
      text.nil? ? nil : text + suffix
    end

    def node?(n, short)
      n.is_a?(PyObject) && n.short == short
    end

    def emit_say(n, indent)
      add(:say, indent, str(n["what"]), str(n["who"]), n)
      @stmts.last.attrs = Renpy.say_attrs_of(list(n["attributes"]).map { |a| str(a) },
                                             list(n["temporary_attributes"]).map { |a| str(a) }, str(n["with_"]))
      return if n["arguments"].nil?
      @stmts.last.attrs = (@stmts.last.attrs || [[], [], nil]) + [args_text(n["arguments"]).to_s]
    end

    # The statements the block emits, kept out of the script's own list.
    def aside
      main = @stmts
      @stmts = []
      yield
      out = @stmts
      @stmts = main
      out
    end

    def say_caption?(n)
      node?(n, "Say") && n["interact"] == false
    end

    def add(kind, indent, text, who, node)
      ln = node.is_a?(PyObject) ? node["linenumber"] : nil
      ln = 0 unless ln.is_a?(Integer)
      @stmts.push(Stmt.new(kind, indent, text, who, ln))
      case kind
      when :label then @labels[text] = @stmts.size - 1
      when :define then @defines[text] = who
      when :default then @defaults[text] = who
      when :image then @images[text] = who unless who.nil?
      when :unknown then @unknowns.push([@name, ln, text])
      end
    end

    # suffix: a paired `with` clause to append to a show / scene / hide.
    def emit_node(n, indent, suffix = "")
      unless n.is_a?(PyObject)
        add(:unknown, indent, "not an AST node (#{n.class})", nil, nil)
        return
      end
      case n.short
      when "Label"
        name = str(n["_name"]) || str(n["name"])
        if name.is_a?(String)
          add(:label, indent, name, params_text(n["parameters"]), n)
        else
          add(:unknown, indent, "label without a name", nil, n)
        end
        emit_block(n["block"], indent + STEP)
      when "Say", "TranslateSay"
        if n.short == "TranslateSay" && !n["language"].nil?
          (@translations[str(n["language"])] ||= {})[str(n["identifier"]).to_s] = aside { emit_say(n, 0) }
        else
          emit_say(n, indent)
          @stmts.last.tl = [str(n["identifier"]), 1] if n.short == "TranslateSay" && !n["identifier"].nil?
        end
      when "Menu"
        emit_menu(n, indent)
      when "Jump"
        emit_goto(n, indent, :jump, "target")
      when "Call"
        emit_goto(n, indent, :call, "label")
      when "Return"
        add(:return, indent, nil, nil, n)
      when "Scene"
        emit_show(n, indent, suffix, :scene)
      when "Show"
        emit_show(n, indent, suffix)
      when "ShowLayer", "Camera"
        emit_show_layer(n, indent)
      when "Transform"
        emit_transform(n, indent)
      when "Screen"
        emit_screen(n, indent)
      when "Style"
        emit_style(n)
      when "Hide"
        add(:hide, indent, with_text(imspec_text(n["imspec"]), suffix), nil, n)
      when "With"
        # A paired one paired_with did not fold is bookkeeping; the trailing
        # one is the transition.
        add(:with, indent, str(n["expr"]), nil, n) if n["paired"].nil?
      when "Python"
        emit_python(n, indent, n["hide"] ? "python hide" : "python", true)
      when "EarlyPython"
        emit_python(n, indent, "python early", false)
      when "Init"
        emit_init(n, indent)
      when "Define"
        emit_define(n, indent)
      when "Image"
        name = names(n["imgname"])
        if n["code"].nil?
          add(:image, indent, name, nil, n)
          store_atl("image #{name}", n["atl"], line_of(n))
        else
          add(:image, indent, name, source_of(n["code"]), n)
        end
      when "UserStatement"
        emit_user(n, indent)
      when "If"
        emit_if(n, indent)
      when "While"
        add(:while, indent, str(n["condition"]), nil, n)
        emit_block(n["block"], indent + STEP)
      when "Default"
        emit_default(n, indent)
      when "Translate"
        # Dialogue of the default language is wrapped in Translate(None).
        lang = str(n["language"])
        id = str(n["identifier"]).to_s
        if lang.nil?
          first = @stmts.size
          emit_block(n["block"], indent)
          @stmts[first].tl = [id, @stmts.size - first] if @stmts.size > first && !id.empty?
        else
          (@translations[lang] ||= {})[id] = aside { emit_block(n["block"], 0) }
        end
      when "TranslatePython"
        lines = source_of(n["code"]).to_s.split("\n").reject { |l| l.strip.empty? || l.strip.start_with?("#") }
        (@tl_python[str(n["language"]).to_s] ||= []).push(lines.map { |l| [l[/\A */].size, l.strip] })
      when "TranslateBlock", "TranslateEarlyBlock"
        # `translate x style y:` -- its styles, kept for the language.
        main = @styles
        @styles = (@tl_styles[str(n["language"]).to_s] ||= {})
        list(n["block"]).each do |c|
          if node?(c, "Style")
            emit_style(c)
          else
            @unknowns.push([@name, line_of(n), Renpy.translate_skip(str(n["language"]).to_s, "block")])
          end
        end
        @styles = main
      else
        add(:unknown, indent, describe(n), nil, n) unless SILENT.include?(n.short)
      end
    end

    # Captions (no block) are says inside the menu, as in the source; a
    # choice's condition other than True rides in `who`.
    def emit_menu(n, indent, caption = nil)
      add(:menu, indent, nil, args_text(n["arguments"]), n)
      add(:unknown, indent + STEP, "set #{str(n['set'])}", nil, n) unless n["set"].nil?
      add(:say, indent + STEP, str(caption["what"]), str(caption["who"]), caption) unless caption.nil?
      items = n["items"]
      return unless items.is_a?(Array)
      item_args = list(n["item_arguments"])
      items.each_with_index do |item, i|
        next unless item.is_a?(Array)
        label = str(item[0])
        add(:unknown, indent + STEP, "#{label.inspect} (#{args_text(item_args[i])}): arguments not read", nil, n) unless item_args[i].nil?
        if item[2].nil?
          add(:say, indent + STEP, label, nil, n)
        else
          cond = str(item[1])
          add(:choice, indent + STEP, label, cond == "True" ? nil : cond, n)
          emit_block(item[2], indent + 2 * STEP)
        end
      end
    end

    def emit_goto(n, indent, kind, field)
      target = str(n[field]).to_s
      args = kind == :call ? args_text(n["arguments"]) : nil
      if n["expression"]
        add(kind == :call ? :call_expr : :jump_expr, indent, target, args, n)
        return
      end
      global = str(n["global_label"])
      target = global + target if target.start_with?(".") && global.is_a?(String)
      add(kind, indent, target, args, n)
    end

    # Signature (8.2+: parameters {name: Parameter(name, kind, default)})
    # or ParameterInfo (parameters [(name, default)], positional, extrapos,
    # extrakw) back to the source's parameter list; nil without one.
    def params_text(info)
      return nil unless info.is_a?(PyObject)
      ps = info["parameters"]
      return signature_text(ps.values) if ps.is_a?(Hash)
      # ParameterInfo lists keyword-only parameters among the rest: those
      # missing from `positional` go after the * (or *extrapos).
      pos = info["positional"]
      parts = []
      kwonly = []
      list(ps).each do |p|
        next unless p.is_a?(Array)
        text = p[1].nil? ? str(p[0]) : "#{str(p[0])}=#{str(p[1])}"
        (!pos.is_a?(Array) || pos.include?(str(p[0])) ? parts : kwonly).push(text)
      end
      extra = info["extrapos"]
      parts.push("*#{str(extra)}") unless extra.nil?
      parts.push("*") if extra.nil? && !kwonly.empty?
      parts.concat(kwonly)
      parts.push("**#{str(info['extrakw'])}") unless info["extrakw"].nil?
      parts.join(", ")
    end

    # Parameter.kind is inspect's: 0 positional-only, 2 *args, 3
    # keyword-only, 4 **kwargs; the source marks 0 and 3 with / and *.
    def signature_text(params)
      parts = []
      prev = nil
      params.each do |p|
        next unless p.is_a?(PyObject)
        kind = p["kind"]
        parts.push("/") if prev == 0 && kind != 0
        parts.push("*") if kind == 3 && prev != 2 && prev != 3
        prev = kind
        name = str(p["name"])
        name = "*#{name}" if kind == 2
        name = "**#{name}" if kind == 4
        parts.push(p["default"].nil? ? name : "#{name}=#{str(p['default'])}")
      end
      parts.push("/") if prev == 0
      parts.join(", ")
    end

    # ArgumentInfo (arguments: [(name or None, expr)]) back to source; the
    # * and ** arguments are flagged by index (8.x starred_indexes /
    # doublestarred_indexes) or held apart (7.x extrapos / extrakw).
    def args_text(info)
      return nil unless info.is_a?(PyObject)
      args = info["arguments"]
      return nil unless args.is_a?(Array)
      star = list(info["starred_indexes"])
      dstar = list(info["doublestarred_indexes"])
      parts = []
      args.each_with_index do |a, i|
        text = str(a.is_a?(Array) ? a[1] : a).to_s
        if star.include?(i)
          parts.push("*#{text}")
        elsif dstar.include?(i)
          parts.push("**#{text}")
        elsif a.is_a?(Array) && !a[0].nil?
          parts.push("#{str(a[0])}=#{text}")
        else
          parts.push(text)
        end
      end
      parts.push("*#{str(info['extrapos'])}") unless info["extrapos"].nil?
      parts.push("**#{str(info['extrakw'])}") unless info["extrakw"].nil?
      parts.join(", ")
    end

    # Ren'Py compiles `else:` to a last entry whose condition is "True";
    # read back as else, it runs the same.
    def emit_if(n, indent)
      entries = n["entries"]
      return unless entries.is_a?(Array)
      entries.each_with_index do |(cond, block), i|
        c = str(cond)
        if i.zero?
          add(:if, indent, c, nil, n)
        elsif c == "True" && i == entries.size - 1
          add(:else, indent, nil, nil, n)
        else
          add(:elif, indent, c, nil, n)
        end
        emit_block(block, indent + STEP)
      end
    end

    def emit_default(n, indent)
      add(:default, indent, store_prefix(n) + str(n["varname"]).to_s, source_of(n["code"]), n)
    end

    # A one-line bare Python node is a `$` line; anything else is an opener
    # plus its body lines, the shape Script.parse gives a python: block.
    def emit_python(n, indent, opener, dollar)
      source = source_of(n["code"]).to_s
      Renpy.cds_scan(source, @cds)
      lines = source.split("\n").reject do |l|
        l.strip.empty? || l.strip.start_with?("#")
      end
      if dollar && lines.size == 1 && !n["hide"] && store_suffix(n).empty?
        # Classified as the `$` line it was, so assignments run.
        Script.parse("$ #{lines[0].strip}", @name).stmts.each { |s| add(s.kind, indent, s.text, s.who, n) }
        return
      end
      add(:python_line, indent, "#{opener}#{store_suffix(n)}:", nil, n)
      lines.each { |l| add(:python_line, indent + STEP + l[/\A */].size, l.strip, nil, n) }
    end

    def emit_init(n, indent)
      first = @stmts.size
      emit_init_block(n, indent)
      s = @stmts[first]
      s.prio = n["priority"] if !s.nil? && n["priority"].is_a?(Integer) && %i[define define_op default init_begin python_line].include?(s.kind)
    end

    def emit_init_block(n, indent)
      block = n["block"]
      prio = n["priority"]
      prio = 0 unless prio.is_a?(Integer)
      # `translate x strings:` may come wrapped in an Init.
      if block.is_a?(Array) && !block.empty? && block.all? { |c| node?(c, "TranslateString") }
        emit_block(block, indent)
        return
      end
      if block.is_a?(Array) && block.size == 1 && block[0].is_a?(PyObject)
        child = block[0]
        if INIT_UNWRAP.include?(child.short) || (child.short == "UserStatement" && str(child["line"]).to_s.start_with?("layeredimage"))
          emit_node(child, indent)
          return
        elsif child.short == "Python"
          emit_python(child, indent, prio.zero? ? "init python" : "init #{prio} python", false)
          return
        end
      end
      add(:init_begin, indent, prio.zero? ? "init:" : "init #{prio}:", nil, n)
      emit_block(block, indent + STEP)
    end

    def emit_define(n, indent)
      name = store_prefix(n) + str(n["varname"]).to_s
      expr = source_of(n["code"])
      op = str(n["operator"]) || "="
      index = n["index"]
      if op == "=" && index.nil?
        add(:define, indent, name, expr, n)
      else
        name += "[#{source_of(index)}]" unless index.nil?
        add(:define_op, indent, name, "#{op} #{expr}", n)
      end
    end

    # pause / nvl / window / play / stop / queue and show / hide / call
    # screen are creator-defined statements in Ren'Py; their source line
    # goes through Script.parse so both paths classify them identically.
    def emit_user(n, indent)
      line = str(n["line"]).to_s.strip
      # A creator-defined statement with block="script" keeps its body as
      # compiled nodes, run in line as Script does for the .rpy.
      if (cd = Renpy.cds_match(@cds, line))
        add(:custom, indent, line[cd[0].size..].strip, cd[0], n)
        if n["code_block"].is_a?(Array) then emit_block(n["code_block"], indent + STEP)
        else @stmts.last.block = block_source(n["block"], STEP).map { |l| [line_of(n), l[/\A */].size, l.strip] }
        end
        return
      end
      if n["code_block"].is_a?(Array)
        add(:unknown, indent, "#{line} (creator-defined statement)", nil, n)
        emit_block(n["code_block"], indent + STEP)
        return
      end
      # A block statement (layeredimage) keeps its body lines: written back
      # as source, it parses as the .rpy does.
      li = line.start_with?("layeredimage")
      line = ([line] + block_source(n["block"], STEP)).join("\n") if li
      sc = Script.parse(line, @name)
      sc.layered.each { |k, v| @layered[k] = v }
      # Its unread lines are unknowns of the block, not statements.
      sc.unknowns.each { |_, _, text| @unknowns.push([@name, line_of(n), text]) } if li
      sub = sc.stmts
      add(:unknown, indent, line, nil, n) if sub.empty?
      sub.each { |s| add(s.kind, indent + s.indent, s.text, s.who, n) }
    end

    # Ren'Py 7 keeps (file, line, text, block) tuples, 8 GroupedLine objects
    # whose arguments end in (..., text, block).
    def block_source(block, indent)
      out = []
      list(block).each do |b|
        parts = b.is_a?(PyObject) ? b.args : list(b)
        text = parts.select { |x| x.is_a?(String) }.last
        next if text.nil?
        out.push(" " * indent + text)
        out.concat(block_source(parts.select { |x| x.is_a?(Array) }.last, indent + STEP))
      end
      out
    end

    def line_of(n)
      ln = n["linenumber"]
      ln.is_a?(Integer) ? ln : 0
    end

    # renpy.atl / renpy.sl2.slast nodes carry (filename, line) in loc /
    # location instead of linenumber.
    def loc_line(n, fallback)
      return fallback unless n.is_a?(PyObject)
      loc = n["loc"] || n["location"]
      loc.is_a?(Array) && loc[1].is_a?(Integer) ? loc[1] : fallback
    end

    def list(v)
      v.is_a?(Array) ? v : []
    end

    # A `show ...:` block is keyed "file:line" in #transforms, as Script does.
    # A `scene` may name no image.
    def emit_show(n, indent, suffix = "", kind = :show)
      text = with_text(n["imspec"].nil? ? nil : imspec_text(n["imspec"]), suffix)
      unless node?(n["atl"], "RawBlock")
        add(kind, indent, text, nil, n)
        return
      end
      key = "#{@name}:#{line_of(n)}"
      add(kind, indent, text, key, n)
      store_atl(key, n["atl"], line_of(n))
    end

    # ShowLayer / Camera (layer, at_list, atl) as Script's :show_layer /
    # :camera.
    def emit_show_layer(n, indent)
      at = n["at_list"]
      text = ([str(n["layer"]) || "master"] + (at.is_a?(Array) && !at.empty? ? ["at #{list_text(at)}"] : [])).join(" ")
      kind = n.short == "Camera" ? :camera : :show_layer
      key = node?(n["atl"], "RawBlock") ? "#{@name}:#{line_of(n)}" : nil
      add(kind, indent, text, key, n)
      store_atl(key, n["atl"], line_of(n)) unless key.nil?
    end

    def emit_transform(n, indent)
      name = str(n["varname"])
      unless name.is_a?(String) && node?(n["atl"], "RawBlock")
        add(:unknown, indent, describe(n), nil, n)
        return
      end
      add(:transform, indent, name, nil, n)
      store_atl(name, n["atl"], line_of(n), params_text(n["parameters"]))
    end

    # The RawBlock is written back as ATL source and read by ATL.parse, so
    # compiled and source transforms share one reader and its limits.
    def store_atl(key, block, line, params = nil)
      lines = []
      atl_lines(block, STEP, line, lines) if node?(block, "RawBlock")
      instrs, bad = ATL.parse(lines, params)
      @transforms[key] = instrs
      bad.each { |ln, text| @unknowns.push([@name, ln, "atl: #{text}"]) }
    end

    def atl_lines(block, indent, line, out)
      out.push([line, indent, "animation"]) if block["animation"] == true
      list(block["statements"]).each do |st|
        ln = loc_line(st, line)
        text = st.is_a?(PyObject) ? atl_text(st) : nil
        if text.nil?
          @unknowns.push([@name, ln, "atl: #{st.is_a?(PyObject) ? st.cls : st.class} not read"])
        elsif text.is_a?(String)
          out.push([ln, indent, text])
        else
          text.each do |opener, b|
            bl = loc_line(b, ln)
            out.push([bl, indent, "#{opener}:"])
            atl_lines(b, indent + STEP, bl, out) if node?(b, "RawBlock")
          end
        end
      end
    end

    # One raw ATL statement as its source line, or [[opener, RawBlock], ...]
    # for a block statement; nil for a node this reader does not know.
    def atl_text(st)
      case st.short
      when "RawMultipurpose"
        t = multipurpose_text(st)
        t.empty? ? nil : t
      when "RawRepeat"
        st["repeats"].nil? ? "repeat" : "repeat #{str(st['repeats'])}"
      when "RawTime" then "time #{str(st['time'])}"
      when "RawContainsExpr" then "contains #{str(st['expression'])}"
      when "RawFunction" then "function #{str(st['expr'])}"
      when "RawEvent" then "event #{str(st['name'])}"
      when "RawBlock" then [["block", st]]
      when "RawParallel" then list(st["blocks"]).map { |b| ["parallel", b] }
      when "RawChild" then list(st["children"]).map { |b| ["contains", b] }
      when "RawChoice"
        list(st["choices"]).map { |c| [str(c[0]) == "1.0" ? "choice" : "choice #{str(c[0])}", c[1]] }
      when "RawOn"
        h = st["handlers"]
        # A Ren'Py 7 (Python 2) dict pickles unordered; the blocks' lines
        # give back the source order.
        h.is_a?(Hash) ? h.keys.map { |k| ["on #{str(k)}", h[k]] }.sort_by { |_, b| loc_line(b, 0) } : nil
      end
    end

    # warper and duration, then properties, splines and bare expressions:
    # one line parse_atl reads back as the same statement.
    def multipurpose_text(st)
      words = []
      dur = str(st["duration"]).to_s
      if !st["warp_function"].nil?
        words.push("warp", str(st["warp_function"]), dur)
      elsif !st["warper"].nil?
        words.push(str(st["warper"]), dur)
      end
      words.push(str(st["revolution"])) unless st["revolution"].nil?
      circles = str(st["circles"])
      words.push("circles", circles) unless circles.nil? || circles == "0"
      list(st["properties"]).each { |p| words.push(str(p[0]), str(p[1])) if p.is_a?(Array) }
      # A spline's knots come first in its list, its end value last.
      list(st["splines"]).each do |sp|
        next unless sp.is_a?(Array) && sp[1].is_a?(Array) && !sp[1].empty?
        words.push(str(sp[0]), str(sp[1].last))
        sp[1][0...-1].each { |k| words.push("knot", str(k)) }
      end
      list(st["expressions"]).each do |e|
        next unless e.is_a?(Array)
        words.push(str(e[0]))
        words.push("with", str(e[1])) unless e[1].nil?
      end
      words.join(" ")
    end

    # An SL2 screen (renpy.sl2.slast.SLScreen) is written back as screen
    # language for Renpy.parse_screen; the pre-SL2 ScreenLangScreen is used
    # when its code holds a source string.
    def emit_screen(n, indent)
      s = n["screen"]
      ln = line_of(n)
      name = s.is_a?(PyObject) ? str(s["name"]) : nil
      lines = []
      params = nil
      if name.is_a?(String) && s.short == "SLScreen"
        # tag is the one screen property kept only as an attribute.
        lines.push([ln, STEP, "tag #{str(s['tag'])}"]) unless s["tag"].nil?
        sl_children(s, STEP, ln, lines)
        params = params_text(s["parameters"])
      elsif name.is_a?(String) && s.short == "ScreenLangScreen" && source_of(s["code"]).is_a?(String)
        source_of(s["code"]).split("\n").each_with_index do |l, i|
          t = l.strip
          lines.push([ln + 1 + i, l[/\A */].size, t]) unless t.empty? || t.start_with?("#")
        end
      else
        add(:unknown, indent, describe(n), nil, n)
        return
      end
      @screens[name] = Renpy.parse_screen(name, ln, lines, params)
    end

    # renpy.ast.Style back to `style` statement words for Renpy.style_statement,
    # so compiled and source styles share one reader. Ren'Py applies clear,
    # take and del before the properties, as the words do here.
    def emit_style(n)
      name = str(n["style_name"])
      ln = line_of(n)
      if name.nil?
        @unknowns.push([@name, ln, describe(n)])
        return
      end
      words = []
      words.push("is #{str(n['parent'])}") unless n["parent"].nil?
      words.push("clear") if n["clear"] == true
      words.push("take #{str(n['take'])}") unless n["take"].nil?
      words.push("variant #{sl_value(n['variant'])}") unless n["variant"].nil?
      list(n["delattr"]).each { |a| @unknowns.push([@name, ln, "style #{name}: del #{str(a)}"]) }
      props = n["properties"]
      # A Ren'Py 7 (Python 2) dict is unordered; PyExpr's line restores the
      # statement order a later property may depend on.
      keys = props.is_a?(Hash) ? props.keys : []
      keys = keys.each_with_index.sort_by { |k, i| [expr_line(props[k]), i] }.map(&:first)
      keys.each { |k| words.push("#{str(k)} #{sl_value(props[k])}") }
      Renpy.style_statement(@styles, name, "", words).each { |u| @unknowns.push([@name, ln, u]) }
    end

    # A PyExpr's source line (NEWOBJ args (text, filename, line, ...)), or 0.
    def expr_line(v)
      ln = v.is_a?(PyObject) ? v.args[2] : nil
      ln.is_a?(Integer) ? ln : 0
    end

    # A block's keyword properties go one per line, as the source may have
    # them, then its children.
    def sl_children(node, indent, line, out)
      sl_children_from(node, indent, line, out, 0)
    end

    # skip: leading children that are parse bookkeeping (sl_unpack). A
    # keyword named like a screen statement is left to sl_open's head line.
    def sl_children_from(node, indent, line, out, skip)
      list(node["keyword"]).each do |kv|
        next unless kv.is_a?(Array) && !sl_statement_word?(kv)
        out.push([line, indent, "#{str(kv[0])} #{sl_value(kv[1])}"])
      end
      if node?(node["atl_transform"], "RawBlock")
        out.push([line, indent, "at transform:"])
        atl_lines(node["atl_transform"], indent + STEP, line, out)
      end
      list(node["children"])[skip..].each { |c| sl_node(c, indent, line, out) }
    end

    # `input default "x"` with the keyword on a line of its own would read
    # as the `default` statement, so it stays on its displayable's line.
    def sl_statement_word?(kv)
      SCREEN_STATEMENTS.include?(str(kv[0]))
    end

    def sl_node(c, indent, line, out)
      ln = loc_line(c, line)
      kind = c.is_a?(PyObject) ? c.short : nil
      case kind
      when "SLDisplayable"
        head = ([sl_word(c)] + list(c["positional"]).map { |p| sl_value(p) }).join(" ")
        sl_open(head, c, indent, ln, out)
      when "SLIf", "SLShowIf"
        list(c["entries"]).each_with_index do |e, i|
          next unless e.is_a?(Array)
          head = if e[0].nil? then "else"
                 elsif i.zero? then "#{kind == 'SLIf' ? 'if' : 'showif'} #{str(e[0])}"
                 else "elif #{str(e[0])}"
                 end
          # Each branch's SLBlock is located at its own if/elif/else line.
          bl = loc_line(e[1], ln)
          out.push([bl, indent, "#{head}:"])
          sl_children(e[1], indent + STEP, bl, out) if e[1].is_a?(PyObject)
        end
      when "SLFor"
        head = "for #{sl_for_target(c)}"
        head += " index #{str(c['index_expression'])}" unless c["index_expression"].nil?
        sl_open("#{head} in #{str(c['expression'])}", c, indent, ln, out)
      when "SLUse"
        args = args_text(c["args"])
        head = args.nil? ? "use #{str(c['target'])}" : "use #{str(c['target'])}(#{args})"
        if c["block"].is_a?(PyObject)
          sl_open(head, c["block"], indent, ln, out)
        else
          out.push([ln, indent, head])
        end
      when "SLPython"
        src = source_of(c["code"]).to_s.split("\n").reject { |l| l.strip.empty? }
        if src.size == 1
          out.push([ln, indent, "$ #{src[0].strip}"])
        else
          out.push([ln, indent, "python:"])
          src.each { |l| out.push([ln, indent + STEP + l[/\A */].size, l.strip]) }
        end
      when "SLDefault"
        out.push([ln, indent, "default #{str(c['variable'])} = #{str(c['expression'])}"])
      when "SLPass" then out.push([ln, indent, "pass"])
      when "SLTransclude" then out.push([ln, indent, "transclude"])
      when "SLBlock" then sl_children(c, indent, ln, out)
      else
        @unknowns.push([@name, ln, "screen: #{c.is_a?(PyObject) ? c.cls : c.class} not read"])
      end
    end

    def sl_open(head, c, indent, ln, out)
      kws = list(c["keyword"]).select { |kv| kv.is_a?(Array) }
      inline = kws.select { |kv| sl_statement_word?(kv) }
      head = ([head] + inline.map { |kv| "#{str(kv[0])} #{sl_value(kv[1])}" }).join(" ")
      body = kws.size > inline.size || !list(c["children"]).empty? || node?(c["atl_transform"], "RawBlock")
      out.push([ln, indent, body ? "#{head}:" : head])
      return unless body
      if c.short == "SLFor" && !sl_unpack(c).nil?
        sl_children_from(c, indent + STEP, ln, out, 1)
      else
        sl_children(c, indent + STEP, ln, out)
      end
    end

    # `for a, b in ...` is parsed as `for _sl2_i in ...` plus a first child
    # SLPython "a, b = _sl2_i" (renpy/sl2/slparser.py ForParser); the
    # pattern, or nil.
    def sl_unpack(c)
      return nil unless str(c["variable"]) == "_sl2_i"
      first = list(c["children"])[0]
      return nil unless node?(first, "SLPython")
      src = source_of(first["code"]).to_s
      m = src.match(/\A(.*?)\s*=\s*_sl2_i\s*\z/)
      m.nil? ? nil : m[1]
    end

    def sl_for_target(c)
      sl_unpack(c) || str(c["variable"])
    end

    # A value with a space at top level would split into two screen tokens;
    # parenthesised it is the same Python expression.
    def sl_value(v)
      s = str(v).to_s
      Renpy.screen_tokens(s).size > 1 ? "(#{s})" : s
    end

    # SL2 keeps the displayable's callable, not the statement word; the word
    # comes back from the callable and, for shared ones, the default style.
    SL_WORDS = {
      "Text" => "text", "_textbutton" => "textbutton", "_label" => "label",
      "Null" => "null", "Button" => "button", "_imagebutton" => "imagebutton",
      "sl2bar" => "bar", "sl2vbar" => "vbar", "Bar" => "bar", "sl2viewport" => "viewport",
      "Viewport" => "viewport", "sl2vpgrid" => "vpgrid", "Grid" => "grid", "Side" => "side",
      "Input" => "input", "Timer" => "timer", "OnEvent" => "on", "_key" => "key",
      "Transform" => "transform", "_imagemap" => "imagemap", "_hotspot" => "hotspot",
      "_hotbar" => "hotbar", "MouseArea" => "mousearea", "Drag" => "drag", "DragGroup" => "draggroup", "AreaPicker" => "areapicker"
    }.freeze

    def sl_word(c)
      # Ren'Py 8 keeps the statement word; 7 has only the callable.
      return c["name"] if c["name"].is_a?(String)
      d = c["displayable"]
      fn = d.is_a?(PyGlobal) ? d.name.split(".").last : str(d).to_s
      style = str(c["style"])
      case fn
      when "MultiBox"
        return style if %w[vbox hbox fixed].include?(style)
        kw = c["default_keywords"]
        layout = kw.is_a?(Hash) ? str(kw["layout"]) : nil
        { "vertical" => "vbox", "horizontal" => "hbox" }[layout] || "fixed"
      when "Window" then style == "frame" ? "frame" : "window"
      when "sl2add" then style.nil? ? "add" : "image"
      else SL_WORDS[fn] || fn
      end
    end

    def describe(n)
      case n.short
      when "Transform"
        "transform #{str(n['varname'])}"
      when "Style"
        "style #{str(n['style_name'])}"
      else
        "#{n.cls} statement"
      end
    end

    # (name, expression, tag, at_list, layer, zorder, behind) -- or the old
    # (name, at_list, layer) -- back to show/scene/hide source words.
    def imspec_text(spec)
      return nil unless spec.is_a?(Array)
      if spec.size >= 6
        name, expr, tag, at, layer, zorder, behind = spec
      else
        name, at, layer = spec
      end
      words = [expr.nil? ? names(name) : "expression #{str(expr)}"]
      words.push("as #{str(tag)}") unless tag.nil?
      words.push("at #{list_text(at)}") if at.is_a?(Array) && !at.empty?
      words.push("onlayer #{str(layer)}") unless layer.nil?
      words.push("zorder #{str(zorder)}") unless zorder.nil?
      words.push("behind #{list_text(behind)}") if behind.is_a?(Array) && !behind.empty?
      words.join(" ")
    end

    def list_text(a)
      a.map { |v| str(v) }.join(", ")
    end

    def names(t)
      t.is_a?(Array) ? t.map { |v| str(v) }.join(" ") : str(t).to_s
    end

    # "store" is the default namespace; "store.x" reads back as `x.`.
    def store_prefix(n)
      s = str(n["store"])
      s.is_a?(String) && s.start_with?("store.") ? "#{s[6..]}." : ""
    end

    def store_suffix(n)
      s = str(n["store"])
      s.is_a?(String) && s.start_with?("store.") ? " in #{s[6..]}" : ""
    end

    # PyCode pickles its state as (version, source, location, mode, ...).
    def source_of(code)
      return nil unless code.is_a?(PyObject)
      st = code.state
      return str(st[1]) if st.is_a?(Array) && st.size >= 2
      str(code["source"])
    end

    # Text of a str or of a str subclass (renpy PyExpr: NEWOBJ args
    # (text, filename, line, ...)).
    def str(v)
      return v if v.nil? || v.is_a?(String)
      return v.args[0] if v.is_a?(PyObject) && v.args[0].is_a?(String)
      v.to_s
    end
  end
end
