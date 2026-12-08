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
    # bare statement, so a lone one is unwrapped.
    INIT_UNWRAP = %w[Define Default Image Transform Screen Style Testcase].freeze
    # Structure only: no statement of their own in the source.
    SILENT = %w[Pass PostUserStatement EndTranslate].freeze

    # screens: always empty, compiled screens stay unknown.
    attr_reader :stmts, :labels, :defines, :defaults, :images, :unknowns, :transforms, :screens

    def self.load(bytes, name)
      new(read_ast(bytes, name), name)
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
      while pos + 12 <= bytes.size
        slot = word(bytes, pos)
        break if slot.zero?
        if slot == 1
          start = word(bytes, pos + 4)
          len = word(bytes, pos + 8)
          raise Error, "#{name}: slot 1 past the end" if start + len > bytes.size
          return bytes[start, len]
        end
        pos += 12
      end
      raise Error, "#{name}: no slot 1 in the RPC2 header"
    end

    def self.word(b, at)
      b.getbyte(at) | (b.getbyte(at + 1) << 8) | (b.getbyte(at + 2) << 16) | (b.getbyte(at + 3) << 24)
    end

    def initialize(nodes, name = "<rpyc>")
      @name = name
      @stmts = []
      @labels = {}
      @defines = {}
      @defaults = {}
      @images = {}
      @unknowns = []
      # ATL is not read from compiled scripts; a Transform stays unknown.
      @transforms = {}
      @screens = {}
      emit_block(nodes, 0)
    end

    private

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
        if node?(n, "TranslateString")
          lang = str(n["language"])
          i += 1 while i + 1 < nodes.size && node?(nodes[i + 1], "TranslateString") && str(nodes[i + 1]["language"]) == lang
          add(:unknown, indent, Renpy.translate_skip(lang, "strings"), nil, n)
        else
          emit_node(n, indent)
        end
        i += 1
      end
    end

    def node?(n, short)
      n.is_a?(PyObject) && n.short == short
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
      when :image then @images[text] = who
      when :unknown then @unknowns.push([@name, ln, text])
      end
    end

    def emit_node(n, indent)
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
        add(:say, indent, str(n["what"]), str(n["who"]), n)
      when "Menu"
        emit_menu(n, indent)
      when "Jump"
        emit_goto(n, indent, :jump, "target")
      when "Call"
        emit_goto(n, indent, :call, "label")
      when "Return"
        add(:return, indent, nil, nil, n)
      when "Scene"
        spec = n["imspec"]
        add(:scene, indent, spec.nil? ? nil : imspec_text(spec), nil, n)
      when "Show"
        add(:show, indent, imspec_text(n["imspec"]), nil, n)
      when "Hide"
        add(:hide, indent, imspec_text(n["imspec"]), nil, n)
      when "With"
        # `show x with d` compiles to With(None, paired=d), Show, With(d):
        # the paired one is bookkeeping, the trailing one the transition.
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
          add(:unknown, indent, "image #{name}: (ATL)", nil, n)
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
        if lang.nil?
          emit_block(n["block"], indent)
        else
          add(:unknown, indent, Renpy.translate_skip(lang, str(n["identifier"]).to_s), nil, n)
        end
      when "TranslateBlock", "TranslateEarlyBlock", "TranslatePython"
        add(:unknown, indent, Renpy.translate_skip(str(n["language"]).to_s, "block"), nil, n)
      else
        add(:unknown, indent, describe(n), nil, n) unless SILENT.include?(n.short)
      end
    end

    # Captions (no block) are says inside the menu, as in the source; a
    # choice's condition other than True rides in `who`.
    def emit_menu(n, indent, caption = nil)
      add(:menu, indent, nil, nil, n)
      add(:say, indent + STEP, str(caption["what"]), str(caption["who"]), caption) unless caption.nil?
      items = n["items"]
      return unless items.is_a?(Array)
      items.each do |item|
        next unless item.is_a?(Array)
        label = str(item[0])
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

    # ParameterInfo (parameters: [(name, default)], extrapos, extrakw) or
    # the newer Signature (parameters: {name: Parameter(name, kind,
    # default)}) back to the source's parameter list; nil without one.
    def params_text(info)
      return nil unless info.is_a?(PyObject)
      list = info["parameters"]
      list = list.values if list.is_a?(Hash)
      parts = []
      (list.is_a?(Array) ? list : []).each do |p|
        if p.is_a?(Array)
          name = str(p[0])
          default = p[1]
        elsif p.is_a?(PyObject)
          name = str(p["name"])
          default = p["default"]
          name = "*#{name}" if p["kind"] == 2
          name = "**#{name}" if p["kind"] == 4
        else
          next
        end
        parts.push(default.nil? ? name : "#{name}=#{str(default)}")
      end
      parts.push("*#{str(info['extrapos'])}") unless info["extrapos"].nil?
      parts.push("**#{str(info['extrakw'])}") unless info["extrakw"].nil?
      parts.join(", ")
    end

    # ArgumentInfo (arguments: [(name or None, expr)]) back to source.
    def args_text(info)
      return nil unless info.is_a?(PyObject)
      list = info["arguments"]
      return nil unless list.is_a?(Array)
      list.map do |a|
        a.is_a?(Array) && !a[0].nil? ? "#{str(a[0])}=#{str(a[1])}" : str(a.is_a?(Array) ? a[1] : a).to_s
      end.join(", ")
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
      lines = source_of(n["code"]).to_s.split("\n").reject do |l|
        l.strip.empty? || l.strip.start_with?("#")
      end
      if dollar && lines.size == 1
        # Classified as the `$` line it was, so assignments run.
        Script.parse("$ #{lines[0].strip}", @name).stmts.each { |s| add(s.kind, indent, s.text, s.who, n) }
        return
      end
      add(:python_line, indent, "#{opener}#{store_suffix(n)}:", nil, n)
      lines.each { |l| add(:python_line, indent + STEP + l[/\A */].size, l.strip, nil, n) }
    end

    def emit_init(n, indent)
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
        if INIT_UNWRAP.include?(child.short)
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
        add(:unknown, indent, "define #{name} #{op} #{expr}", nil, n)
      end
    end

    # pause / nvl / window / play / stop / queue are creator-defined
    # statements in Ren'Py; their source line goes through Script.parse so
    # both paths classify them identically.
    def emit_user(n, indent)
      line = str(n["line"]).to_s.strip
      if line.match?(/\A(?:show|hide|call)\s+screen\b/)
        add(:unknown, indent, line, nil, n)
        return
      end
      sub = Script.parse(line, @name).stmts
      add(:unknown, indent, line, nil, n) if sub.empty?
      sub.each { |s| add(s.kind, indent + s.indent, s.text, s.who, n) }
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
