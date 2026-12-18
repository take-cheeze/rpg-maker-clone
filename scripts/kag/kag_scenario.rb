# encoding: UTF-8
#
# Dependency-free host-CRuby lexer/parser for KAG-family scenario scripts
# (`.ks`), the shared line-oriented syntax behind KiriKiri2 / KAG3 and
# TyranoScript: `;` comments, `*labels`, square-bracket tags
# (`[name attr="v" bare flag]`) and plain dialogue/narration text.
#
# This is the conservative common-subset foundation only. It parses text into
# an ordered node list; it does NOT execute tags, interpret TJS2 (`.tjs`), or
# provide the TyranoScript JS/web runtime, and it does not model every
# KAG3/TyranoScript dialect-specific tag. Real-game encoding (e.g. cp932) and
# tag builtins are later streams.
#
# Expression / value-ref markers are DATA, never evaluated: a leading `&`
# (TJS/expression expansion, e.g. `&f.name`, `storage="&sf.file"`, `exp="&x"`)
# or `*` (label/value reference, e.g. `target="*next"`, bare `target=*common`)
# is preserved verbatim inside text segments and raw attribute strings. The
# structural flow/control/macro/eval tags (`jump call return link button
# choice`, the `cm er p` waits, and `if elsif else endif loop endloop macro
# endmacro eval`) are recorded as the same generic name+raw-attrs nodes as any
# unknown tag; their KAG3/TJS or Tyrano JS semantics are residual to the
# TJS2 + KAG3/krkr runtime and the TyranoScript web/JS host. There is no
# KagScenario::Runner and no eval/send/const_get -- parse/tokenize only.
#
# Node shapes (line is always the last element, 1-based; arity is fixed because
# downstream probes destructure these positionally):
#   [:comment, text, line]
#   [:label,   name, line]
#   [:tag,     name, attrs, line]   # attrs is an insertion-ordered Hash;
#                                  # a valueless bare flag maps to true
#   [:text,    string, line]

module KagScenario
  # Parse a `.ks` string into an ordered Array of node arrays.
  def self.parse(text)
    nodes = []
    # KAG/Tyrano scenarios ship with CRLF (Windows) or LF; normalise first so
    # line numbers and chomp behave the same for both.
    normalized = text.to_s.gsub("\r\n", "\n").gsub("\r", "\n")
    normalized.each_line.with_index(1) do |raw, lineno|
      line = raw.chomp("\n")
      # Blank / whitespace-only lines carry no node.
      next if line.strip.empty?

      parse_line(line, lineno, nodes)
    end
    nodes
  end

  # Parse a `.ks` file from disk (UTF-8; synthetic fixtures and modern
  # TyranoScript/KAG3 exports are UTF-8; legacy cp932 beds are a later stream).
  def self.parse_file(path)
    parse(File.read(path, encoding: 'UTF-8'))
  end

  # Parse one non-blank source line, appending its nodes in source order.
  def self.parse_line(line, lineno, nodes)
    stripped = line.lstrip

    # `;` starts a comment that runs to end of line, so a `[tag]` or `*label`
    # after it is comment text, not a node. Comment detection therefore
    # precedes label/tag detection.
    if stripped.start_with?(';')
      nodes << [:comment, stripped.rstrip, lineno]
      return
    end

    # A label is a line-anchored definition: `*` immediately followed by the
    # name. A `*` separated from text by a space (e.g. a `* bullet` narration
    # line) is dialogue, not a label.
    if (m = stripped.match(/\A\*([A-Za-z0-9_.]+)/))
      # KAG3 labels may carry trailing parameters/attributes after the name;
      # the 3-element node models only the name, so the tail is intentionally
      # not tag-parsed here.
      nodes << [:label, m[1], lineno]
      return
    end

    # Otherwise the line is text with zero or more `[...]` tag segments mixed
    # in. Walk the brackets so text/tag/text on one line keeps source order.
    pos = 0
    len = line.length
    while pos < len
      bracket = line.index('[', pos)
      if bracket.nil?
        emit_text(nodes, line[pos...len], lineno)
        break
      end

      emit_text(nodes, line[pos...bracket], lineno)

      close = find_tag_end(line, bracket)
      if close.nil?
        # A lone `[` in dialogue, an unclosed quote or a truncated/malformed
        # tag: keep the rest as literal text rather than aborting the parse.
        emit_text(nodes, line[bracket...len], lineno)
        break
      end

      name, attrs = parse_tag(line[(bracket + 1)...close])
      nodes << [:tag, name, attrs, lineno]
      pos = close + 1
    end
  end

  # Find the index of the `]` that closes the tag whose opening `[` is at
  # `open_pos`. The scan is quote- and escape-aware so a `]`, comma, `=`, colon
  # or parenthesis inside a quoted attribute value (e.g.
  # `[tip text="a [b] (c=d)"]`) does not end the tag, and so balanced nested
  # `[`/`]` outside quotes are respected. Returns nil when no matching close
  # exists; the caller then treats the remainder as literal text. Scanning
  # only -- nothing is interpolated or evaluated.
  def self.find_tag_end(line, open_pos)
    depth = 1 # we are inside the opening '['
    i = open_pos + 1
    len = line.length
    quote = nil
    while i < len
      ch = line[i]
      if quote
        if ch == '\\' && i + 1 < len
          i += 2 # skip an escaped character (e.g. \" or \') verbatim
          next
        elsif ch == quote
          quote = nil
        end
      else
        case ch
        when '"', "'" then quote = ch
        when '[' then depth += 1
        when ']'
          depth -= 1
          return i if depth.zero?
        end
      end
      i += 1
    end
    nil
  end

  # Append a text segment unless it is empty or pure indentation/separating
  # whitespace (the spaces around a standalone `[cm]` tag are not dialogue).
  def self.emit_text(nodes, text, lineno)
    return if text.nil? || text.empty?
    return if text.strip.empty?

    nodes << [:text, text, lineno]
  end

  # Parse the content between a tag's brackets into `[name, attrs_hash]`.
  #
  #   parse_tag('bg storage="room.jpg"')            # => ["bg", {"storage"=>"room.jpg"}]
  #   parse_tag('chara_new x=100 y=200')            # => ["chara_new", {"x"=>"100", "y"=>"200"}]
  #   parse_tag('cm')                               # => ["cm", {}]
  #   parse_tag('foo enabled /')                    # => ["foo", {"enabled"=>true}]
  #   parse_tag('link a=1, b="x, y" /')             # => ["link", {"a"=>"1", "b"=>"x, y"}]
  #   parse_tag('/endmacro')                        # => ["/endmacro", {}]
  #
  # Bare values stay Strings (numbers are not coerced); a bare word with no
  # `=` is a valueless/boolean flag and maps to `true`. Commas are accepted as
  # optional attribute separators outside quotes (trailing commas/spaces are
  # tolerated). Leading `&` / `*` value-ref markers are kept verbatim in both
  # quoted and bare values -- never evaluated.
  def self.parse_tag(inner)
    s = inner.to_s.strip
    # An optional leading `/` records a closing/end tag such as `[/link]`
    # raw; the common self-closing form is `[foo /]`, where the slash follows
    # whitespace and is skipped below rather than becoming part of the name.
    name = s[%r{\A/?[A-Za-z0-9_.]+}] || ''
    rest = name.empty? ? s : s[name.length..].to_s

    attrs = {}
    i = 0
    rlen = rest.length
    while i < rlen
      # Whitespace and/or commas separate attributes; a comma inside a quoted
      # value is consumed by the quoted-value scanner and never reaches here.
      if rest[i] =~ /[\s,]/
        i += 1
        next
      end

      if rest[i] == '/'
        # A self-closing marker (`[foo /]` or `[foo/]`); not an attribute.
        i += 1
        next
      end

      # Attribute key: up to whitespace, comma, `=`, `/`, or end.
      j = i
      j += 1 while j < rlen && rest[j] !~ %r{[\s=/,]}
      key = rest[i...j]
      i = j

      # Be lenient about optional spaces around `=` (KAG/Tyrano omit them).
      k = i
      k += 1 while k < rlen && rest[k] =~ /\s/
      if k < rlen && rest[k] == '='
        k += 1 # consume '='
        k += 1 while k < rlen && rest[k] =~ /\s/

        if rest[k] == '"' || rest[k] == "'"
          quote = rest[k]
          k += 1
          vstart = k
          # Quoted value: read to the matching unescaped quote, keeping spaces
          # and any `/ = , : ( ) [ ]` inside the quotes verbatim. A backslash
          # escaped quote (`\"` or `\'`) does NOT close the value; the raw
          # source spelling (including the backslash escapes) is preserved --
          # no unescaping, interpolation or evaluation happens here.
          while k < rlen
            c = rest[k]
            if c == '\\' && k + 1 < rlen
              k += 2 # keep the escaped pair raw; skip e.g. \" or \'
              next
            end
            break if c == quote

            k += 1
          end
          value = rest[vstart...k]
          k += 1 if k < rlen && rest[k] == quote # consume closing quote
          attrs[key] = value
          i = k
        else
          # Bare/unquoted value: one token up to whitespace, a comma separator
          # or a `/` self-close marker. Leading `&`/`*` refs are part of the
          # token and kept verbatim (e.g. `*next`, `&sf.file`).
          vstart = k
          k += 1 while k < rlen && rest[k] !~ %r{[\s/,]}
          attrs[key] = rest[vstart...k]
          i = k
        end
      else
        # No `=`: a valueless/boolean flag (e.g. `[tag enabled]`).
        attrs[key] = true
      end
    end

    [name, attrs]
  end
end
