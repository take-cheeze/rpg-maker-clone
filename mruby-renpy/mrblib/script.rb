# Ren'Py script layer: project detection plus a line parser for the M1 subset.
#
# Written in the mruby/CRuby common subset so the exact same source loads
# under mruby in the game build and under CRuby in
# scripts/renpy/testbed_check.rb, the way mruby-rpgu2u's data.rb and
# mruby-wolf's wolf.rb do.
#
# M1 parses .rpy TEXT only. Ren'Py also runs .rpyc files without a matching
# .rpy and .rpa archives (renpy.org/doc/html/language_basics.html: the game
# directory is scanned for .rpy and .rpyc, combined into the script; .rpa
# archives are used automatically). Those are detected and refused with a
# clear log line at boot, the same discipline as Wolf Pro-protected refusal:
# never silently run half a game.
module Renpy
  class Error < StandardError; end

  # One parsed statement: kind, indent level, payload, source line.
  Stmt = Struct.new(:kind, :indent, :text, :who, :line_no)

  # Statement kinds M1 executes or skips deliberately:
  #   :label :say :menu :choice :scene :show :hide :with :jump :call :return
  #   :define :image :init_begin (non-python init block, recorded not executed)
  #   :python_line (`$`, `python:`/`init python:` openers and their bodies --
  #   skipped, logged) :unknown (logged, skipped)
  class Script
    attr_reader :stmts, :labels, :defines, :images, :unknowns

    def self.parse(text, name = "<script>")
      new(text, name)
    end

    def initialize(text, name = "<script>")
      @stmts = []
      @labels = {}
      @defines = {}
      @images = {}
      @unknowns = []
      logical = join_lines(text)
      indent_stack = [0]
      block_stack = [nil]
      # A `python:` / `init python:` block's body is Python, not Ren'Py: every
      # line indented past the opener is a skipped python line. Tracked here
      # (not in classify, which sees one line at a time) as an indent stack.
      py_stack = []
      logical.each_with_index do |(ln, raw), i|
        next if raw.strip.empty? || raw.strip.start_with?("#")
        indent = raw[/\A */].size
        while !py_stack.empty? && indent <= py_stack.last
          py_stack.pop
        end
        if !py_stack.empty?
          stmt = Stmt.new(:python_line, indent, raw.strip, nil, ln)
          @stmts.push(stmt)
          next
        end
        stmt = classify(raw, ln)
        if stmt
          stmt.line_no = ln
          @stmts.push(stmt)
          case stmt.kind
          when :label
            @labels[stmt.text] = @stmts.size - 1
          when :define
            @defines[stmt.text] = stmt.who
          when :image
            @images[stmt.text] = stmt.who
          when :python_line
            py_stack.push(stmt.indent) if stmt.text.end_with?(":")
          when :menu
            indent_stack.push(stmt.indent + 1)
            block_stack.push(:menu)
          when :choice
            nil
          when :unknown
            @unknowns.push([name, ln, stmt.text])
          end
        end
        _ = i
        _ = block_stack
      end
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

    private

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
        depth, in_str = scan_line(line, depth, in_str)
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

    def scan_line(line, depth, in_str)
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
        elsif c == "#" && depth == 0
          break
        end
        i += 1
      end
      [depth, in_str]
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

    # Splits a say line into [who, text]: `"text"` or `who "text"`.
    def split_say(line)
      m = line.match(/\A(?:([A-Za-z_]\w*)\s+)?("(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*')\s*\z/m)
      return nil if m.nil?
      [m[1], unquote(m[2])]
    end

    def unquote(s)
      q = s[0]
      inner = s[1...-1]
      inner = inner.gsub("\\n", "\n").gsub("\\t", "\t")
      inner = inner.gsub("\\" + q, q).gsub("\\\\", "\\")
      inner
    end

    def classify(raw, _ln)
      indent = raw[/\A */].size
      line = strip_comment(raw.strip)
      return nil if line.empty?
      mk = ->(kind, text = nil, who = nil) { Stmt.new(kind, indent, text, who, 0) }
      if (m = line.match(/\Alabel\s+([A-Za-z_]\w*)\s*:\s*\z/))
        return mk.call(:label, m[1])
      end
      if (m = line.match(/\Amenu\s*:\s*\z/))
        return mk.call(:menu, nil)
      end
      if (m = line.match(/\A"((?:[^"\\]|\\.)*)"\s*:\s*\z/m) || line.match(/\A'((?:[^'\\]|\\.)*)'\s*:\s*\z/m))
        return mk.call(:choice, unquote(m[0][0] + m[1] + m[0][0]))
      end
      if (say = split_say(line))
        return mk.call(:say, say[1], say[0])
      end
      if (m = line.match(/\Ajump\s+([A-Za-z_]\w*)/))
        return mk.call(:jump, m[1])
      end
      if (m = line.match(/\Acall\s+([A-Za-z_]\w*)/))
        return mk.call(:call, m[1])
      end
      if line.match(/\Areturn\s*\z/)
        return mk.call(:return, nil)
      end
      if (m = line.match(/\Ascene\s*(.*?)\s*\z/))
        return mk.call(:scene, m[1].empty? ? nil : m[1])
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
      if (m = line.match(/\Anvl\s+(clear|show|hide)\b/))
        return mk.call(:nvl, m[1])
      end
      if line.match(/\Apause\b/)
        return mk.call(:pause, line.sub(/\Apause\s*/, ""))
      end
      if (m = line.match(/\Awindow\s+(show|hide|auto)\b/))
        return mk.call(:window, m[1])
      end
      if (m = line.match(/\Adefine\s+([A-Za-z_][\w.]*)\s*=\s*(.+?)\s*\z/))
        return mk.call(:define, m[1], m[2])
      end
      if (m = line.match(/\Aimage\s+(.+?)\s*=\s*(.+?)\s*\z/))
        return mk.call(:image, m[1].strip, m[2].strip)
      end
      if line.match(/\Ainit\s+python\b.*:\s*\z/)
        return mk.call(:python_line, line)
      end
      if line.match(/\Ainit\b.*:\s*\z/) || line == "init:"
        return mk.call(:init_begin, line)
      end
      if line.start_with?("$")
        return mk.call(:python_line, line[1..].strip)
      end
      if line.match(/\Apython\b.*:\s*\z/)
        return mk.call(:python_line, line)
      end
      mk.call(:unknown, line)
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
  # the words before any property keyword, the tag its first word. Pure
  # string logic, covered by the per-gem unit tests.
  def self.show_parts(text)
    words = text.strip.split
    cut = words.index { |w| SHOW_PROPS.include?(w) } || words.size
    name = words[0...cut].join(" ")
    [name, name.split.first]
  end

  # Ren'Py image resolution, without any rendering: an `image` statement
  # naming a file wins; otherwise the game/images/ tree is searched
  # recursively for a basename matching the image name case-insensitively.
  # Returns the game-relative path, or nil. Pure project + filesystem logic,
  # so the CRuby harness covers it without RGSS; PlayScene#set_background
  # only draws what this resolves.
  def self.resolve_image(project, name)
    file = project.images[name]
    return File.join("game", file) unless file.nil? || file.empty?
    find_image("#{project.dir}/game/images", "game/images", name.downcase)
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

  # A whole project: the game/ dir plus every .rpy parsed in name order,
  # flattened into one statement list the way Ren'Py combines all files
  # into a single script (first label definition wins).
  class Project
    attr_reader :dir, :stmts, :labels, :defines, :images, :unknowns,
                :rpyc_only, :rpa_files

    def self.project?(dir)
      game = "#{dir}/game"
      return false unless File.directory?(game)
      found = false
      Dir.foreach(game) do |e|
        found = true if e.end_with?(".rpy") || e.end_with?(".rpyc")
      end
      found
    # StandardError, as find_image: no SystemCallError in this mruby.
    rescue StandardError
      false
    end

    def initialize(dir)
      @dir = dir
      @stmts = []
      @labels = {}
      @defines = {}
      @images = {}
      @unknowns = []
      @rpyc_only = []
      @rpa_files = []
      load_scripts
    end

    def read(rel)
      path = "#{@dir}/#{rel}"
      File.open(path, "rb") { |f| f.read }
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

    # config.screen_width/height out of options.rpy; Ren'Py default 1280x720.
    def screen_size
      w = 1280
      h = 720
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
      rpy = []
      rpyc = []
      Dir.foreach(game) do |e|
        next if e == "." || e == ".."
        rpy.push(e) if e.end_with?(".rpy")
        rpyc.push(e) if e.end_with?(".rpyc")
        @rpa_files.push(e) if e.end_with?(".rpa")
      end
      rpy.sort.each do |e|
        src = read("game/#{e}")
        sc = Script.parse(src, e)
        base = @stmts.size
        sc.stmts.each { |s| @stmts.push(s) }
        sc.labels.each { |k, v| @labels[k] = base + v unless @labels.key?(k) }
        sc.defines.each { |k, v| @defines[k] = v }
        # An image statement names a file (possibly quoted) for the image;
        # store it unquoted so the runtime can join it onto the game dir.
        sc.images.each { |k, v| @images[k] = v.gsub(/\A["']|["']\z/, "") }
        sc.unknowns.each { |u| @unknowns.push(u) }
      end
      have_rpy = {}
      rpy.each { |e| have_rpy[e.sub(/\.rpy\z/, "")] = true }
      rpyc.sort.each do |e|
        @rpyc_only.push(e) unless have_rpy[e.sub(/\.rpyc\z/, "")]
      end
    end
  end
end
