# encoding: UTF-8
#
# Dependency-free host-CRuby lexer for the TJS2 scripting language (`.tjs`),
# the ECMAScript-like language used by KiriKiri2 / KAG3.
#
# This is the conservative common-core foundation only. It tokenizes source
# into simple arrays and never raises on unfamiliar input: krkr-specific or
# otherwise unknown characters become `:unknown` tokens, and an unterminated
# block comment or string is consumed to end of file/line tolerantly (mirroring
# the kag parser's unclosed-bracket/comment leniency). It does not execute
# anything and has no krkr builtins.
#
# Token shapes (every token is `[kind, value, line]`, line is 1-based):
#   [:ident,   name, line]      identifier / `$`-global, non-reserved
#   [:keyword, word, line]      reserved word (var, if, function, return, ...)
#   [:number,  Integer|Float, line]  decimal, float or 0x hex
#   [:string,  decoded, line]   single- or double-quoted, escapes processed
#   [:op,      text, line]      operator or punctuation (+, ==, (, {, ;, ...)
#   [:unknown, char, line]      anything not recognised; never a hard error
#
# Comments (`//` to end of line and `/* ... */`, possibly multi-line) are
# skipped entirely. Source is normalised from CRLF/CR to LF first so line
# numbers match the kag lexer behaviour.

module TjsLexer
  # Reserved words. `true`/`false`/`null`/`undefined` are lexed as keywords and
  # the parser maps them to literal AST nodes; the wider modern-JS words
  # (const/let/class/...) are recognised so they do not look like identifiers,
  # even though the common-core parser only models a subset of statements.
  KEYWORDS = %w[
    var if else while do for in of return function new break continue property super invalidate
    switch case default throw try catch finally typeof instanceof delete
    void this true false null undefined const let class extends incontextof
  ].freeze

  # Longest-first operator/punctuation table. The lexer tries lengths 3, 2 then
  # 1, so `===` wins over `==` + `=`. This is the classic ECMAScript/TJS2
  # common operator set including the nullish/optional-chaining/exponentiation
  # spellings `??`, `?.` and `**`; a few newer spellings (`=>`, `>>>=`) are not
  # special-cased and lex as shorter operators / unknown chars, which the
  # parser recovers from without crashing.
  OPS = %w[
    === !==
    == != <= >= && || ?? ++ -- += -= *= /= %= &= |= ^= << >> =>
    ** ?.
    + - * / % = < > ! & | ^ ~ ? : ( ) { } [ ] ; , .
  ].freeze

  def self.tokenize(text)
    Lexer.new(text.to_s).run
  end

  def self.tokenize_file(path)
    tokenize(File.read(path, encoding: 'UTF-8'))
  end

  # Internal scanner; not meant to be used directly outside TjsLexer.
  class Lexer
    def initialize(src)
      @src = src.gsub("\r\n", "\n").gsub("\r", "\n")
      @n = @src.length
      @pos = 0
      @line = 1
      @tokens = []
    end

    def run
      @last_kind = nil
      @last_value = nil
      @last_size = 0
      until eof?
        c = cur
        if c == "\n"
          @line += 1
          @pos += 1
        elsif c =~ /[ \t]/
          # spaces and tabs only; CR was normalised away in initialize.
          @pos += 1
        elsif c == '/' && (peek(1) == '/' || peek(1) == '*')
          scan_comment
        elsif c == '/' && regex_context? && regex_closing_on_line?
          scan_regex
        elsif c == '"' || c == "'"
          scan_string(c)
        elsif c =~ /[A-Za-z_$]/
          scan_ident
        elsif c =~ /[0-9]/ || (c == '.' && peek(1) =~ /[0-9]/)
          scan_number
        else
          scan_operator_or_unknown
        end
        if @tokens.size > @last_size
          @last_kind = @tokens.last[0]
          @last_value = @tokens.last[1]
          @last_size = @tokens.size
        end
      end
      @tokens
    end

    private

    def regex_context?
      return true if @last_kind.nil?
      case @last_kind
      when :number, :string, :regex, :ident then false
      when :keyword
        !%w[true false null undefined this].include?(@last_value)
      when :op
        ![')', ']', '}', '++', '--'].include?(@last_value)
      else
        true
      end
    end

    def regex_closing_on_line?
      i = @pos + 1
      in_class = false
      while i < @n
        ch = @src[i]
        break if ch == "\n"
        if ch == "\\"
          i += 2
          next
        end
        if ch == '['
          in_class = true
        elsif ch == ']'
          in_class = false
        elsif ch == '/' && !in_class
          return true
        end
        i += 1
      end
      false
    end

    def scan_regex
      line = @line
      @pos += 1 # consume opening /
      buf = +''
      in_class = false
      until eof?
        ch = cur
        break if ch == "\n"
        if ch == "\\"
          buf << ch
          @pos += 1
          buf << cur unless eof?
          @pos += 1 unless eof?
          next
        elsif ch == '['
          in_class = true
          buf << ch
          @pos += 1
        elsif ch == ']'
          in_class = false
          buf << ch
          @pos += 1
        elsif ch == '/' && !in_class
          @pos += 1 # consume closing /
          break
        else
          buf << ch
          @pos += 1
        end
      end
      flags = +''
      while !eof? && cur =~ /[a-zA-Z]/
        flags << cur
        @pos += 1
      end
      @tokens << [:regex, buf, flags, line]
    end


    def eof?
      @pos >= @n
    end

    def cur
      @src[@pos]
    end

    def peek(offset = 1)
      @src[@pos + offset]
    end

    def scan_comment
      if peek(1) == '/'
        # Line comment: consume through (but not including) the newline, which
        # the main loop then counts so following tokens keep correct lines.
        @pos += 2
        @pos += 1 while !eof? && cur != "\n"
      else
        # Block comment: consume through the closing `*/`, tracking newlines.
        # An unclosed comment runs to EOF and is accepted tolerantly.
        @pos += 2 # consume `/*`
        until eof?
          if cur == '*' && peek(1) == '/'
            @pos += 2
            break
          end
          @line += 1 if cur == "\n"
          @pos += 1
        end
      end
    end

    def scan_string(quote)
      line = @line
      @pos += 1 # opening quote
      buf = +''
      closed = false
      until eof?
        c = cur
        if c == quote
          @pos += 1
          closed = true
          break
        elsif c == "\n"
          # A raw newline before the closing quote: TJS strings normally do
          # not span lines. Be tolerant -- emit what was captured and leave the
          # newline unconsumed so the main loop counts it.
          break
        elsif c == '\\'
          buf << scan_escape
        else
          buf << c
          @pos += 1
        end
      end
      # `closed` false means an unterminated string; we still emit the captured
      # text rather than raising. (No extra unknown token: the content is the
      # best-effort string value.)
      _ = closed
      @tokens << [:string, buf, line]
    end

    def scan_escape
      @pos += 1 # consume backslash
      return '' if eof? # trailing backslash at EOF

      e = cur
      @pos += 1
      case e
      when 'n' then "\n"
      when 'r' then "\r"
      when 't' then "\t"
      when 'b' then "\b"
      when 'f' then "\f"
      when 'v' then "\v"
      when '0' then "\0"
      when '\\' then '\\'
      when "'" then "'"
      when '"' then '"'
      when 'x' then scan_hex_escape(2, 'C')
      when 'u' then scan_hex_escape(4, 'U')
      else e # unknown escape: keep the escaped character literally
      end
    end

    # Read `digits` hex digits after `\x`/`\u`; pack as a byte (`C`) or UTF-8
    # codepoint (`U`). On a malformed escape, give back the marker character.
    def scan_hex_escape(digits, pack_format)
      hex = @src[@pos, digits].to_s
      if hex =~ /\A[0-9a-fA-F]{#{digits}}/
        @pos += digits
        [hex.to_i(16)].pack(pack_format)
      else
        pack_format == 'U' ? 'u' : 'x'
      end
    end

    def scan_ident
      line = @line
      start = @pos
      @pos += 1 while !eof? && cur =~ /[A-Za-z0-9_$]/
      word = @src[start...@pos]
      kind = KEYWORDS.include?(word) ? :keyword : :ident
      @tokens << [kind, word, line]
    end

    def scan_number
      line = @line
      start = @pos

      # Hexadecimal integer: 0xNNNN
      if cur == '0' && (peek(1) == 'x' || peek(1) == 'X') && peek(2) =~ /[0-9a-fA-F]/
        @pos += 2 # consume 0x
        hstart = @pos
        @pos += 1 while !eof? && cur =~ /[0-9a-fA-F]/
        hex = @src[hstart...@pos]
        @tokens << [:number, hex.to_i(16), line]
        return
      end

      is_float = false

      # Integer part (absent for a leading-dot float like `.5`).
      if cur =~ /[0-9]/
        @pos += 1 while !eof? && cur =~ /[0-9]/
      end

      # Fractional part. A lone `.` followed by a non-digit is member access
      # (`obj.foo`), not a number, and is lexed as an operator by the caller.
      if cur == '.' && peek(1) =~ /[0-9]/
        is_float = true
        @pos += 1 # consume dot
        @pos += 1 while !eof? && cur =~ /[0-9]/
      end

      # Exponent: e[+-]digits. If the digits are missing it is not a valid
      # exponent; rewind to the `e` so it lexes as an identifier next.
      if cur == 'e' || cur == 'E'
        save = @pos
        @pos += 1 # consume e/E
        @pos += 1 if cur == '+' || cur == '-'
        if cur =~ /[0-9]/
          is_float = true
          @pos += 1 while !eof? && cur =~ /[0-9]/
        else
          @pos = save
        end
      end

      text = @src[start...@pos]
      value = is_float ? text.to_f : text.to_i
      @tokens << [:number, value, line]
    end

    def scan_operator_or_unknown
      line = @line
      [3, 2, 1].each do |len|
        next if len > @n - @pos

        cand = @src[@pos, len]
        next unless OPS.include?(cand)

        @pos += len
        @tokens << [:op, cand, line]
        return
      end

      # No operator matched: consume one character as an unknown token rather
      # than aborting the whole lex. This is where krkr-specific or exotic
      # source lands for a later real-probe bed.
      ch = cur
      @pos += 1
      @tokens << [:unknown, ch, line]
    end
  end
end
