# The Maniac Patch for a build without room for it (wio): the names mrblib/game/maniac.rb gives the rest of the engine,
# doing nothing. scripts/wio/mrbbc_mruby.bash and mruby-rpg2k/mrbgem.rake swap the two.
module Game
  module Maniac
    class << self
      def active?; false end

      def active=(on); on end

      def patched_game?(_dir); false end

      def code?(_code); false end

      def expand_strings(text, _state); text end

      def draw_pictures(_scene, _pics, _cam_x, _cam_y, _shake); false end

      def hide_pictures; end

      def dispose_pictures; end

      def lasting_pictures(_pics); {} end
    end

    class Strings
      def initialize; @data = {} end

      def to_h; @data end

      def replace(data); @data = data || {} end
    end
  end

  class Interpreter
    def maniac_command(cmd); cmd end
  end
end
