# The regular expressions of the Maniac Patch's text commands (Interpreter in maniac.rb). They are apart because a build
# without room for a regular expression engine (maix) has mrblib_limited/maniac_regexp_off.rb instead: nothing else in
# the world may name Regexp.
module Game
  class Interpreter
    # nil for an expression that is not one.
    def maniac_regexp(source)
      Regexp.new(source)
    rescue StandardError => e
      $stderr.puts "[RPG2k] Maniac Patch: regular expression #{source}: #{e.message}"
      nil
    end

    def maniac_regexp_replace(text, search, with, first)
      if first
        m = search.match(text)
        return m ? m.pre_match + maniac_regexp_expand(with, m) + m.post_match : text
      end
      text.gsub(search) { maniac_regexp_expand(with, Regexp.last_match) }
    end

    # `$1` to `$99`, `$&`, `` $` ``, `$'` and `$$` of a replacement.
    def maniac_regexp_expand(with, match)
      return with unless with.include?('$')

      parts = with.split('$', -1)
      out = +parts[0]
      i = 1
      while i < parts.size
        part = parts[i]
        digits = 0
        digits += 1 while digits < 2 && digits < part.size && part.getbyte(digits).between?(48, 57)
        digits = 1 if digits == 2 && part[0, 2].to_i >= match.size
        if digits > 0 && part[0, digits].to_i > 0
          out << match[part[0, digits].to_i].to_s << part[digits, part.size]
        elsif part.start_with?('&') then out << match[0] << part[1, part.size]
        elsif part.start_with?('`') then out << match.pre_match << part[1, part.size]
        elsif part.start_with?("'") then out << match.post_match << part[1, part.size]
        elsif part.empty? && i + 1 < parts.size
          i += 1
          out << '$' << parts[i]
        else out << '$' << part
        end
        i += 1
      end
      out
    end
  end
end
