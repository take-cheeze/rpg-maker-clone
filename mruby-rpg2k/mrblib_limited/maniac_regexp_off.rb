# mrblib/game/maniac_regexp.rb for a build without room for a regular expression engine (maix,
# scripts/maix/mruby_build.bash): no expression is one, so a search finds nothing and a replacement changes nothing.
module Game
  class Interpreter
    def maniac_regexp(_source)
      Game::Maniac.warn_once('regular expressions')
      nil
    end

    # Never reached. The compiler wants each called name to have a method.
    def maniac_regexp_replace(text, _search, _with, _first); text end
  end
end
