# The Maniac Patch for a build without room for it (wio): the names mrblib/game/maniac.rb gives the rest of the engine,
# doing nothing, and those of mrblib/scene/battle_maniac.rb. scripts/wio/mrbbc_mruby.bash and mruby-rpg2k/mrbgem.rake
# swap them.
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

      def draw_battle_pictures(_scene, _pics, _cam_x, _cam_y, _shake); end

      def text_image(_scene, _pic); end

      def save_data(_pics); end

      def saved_specs(_bytes); {} end

      def restore_picture(_state, _id, _opts, _rec, _specs); false end

      def battle; end

      def open_battle(_scene, _fight, _state, _resolver, _map); end

      def close_battle(_state); end
    end

    # Never made: .battle is always nil here. The compiler wants each called name to have a method.
    class BattleEvents
      TARGET = 2

      def rows?; true end

      def party_mask; end

      def hook?(_kind); false end

      def gauge_rise(_battler, by); by end

      def target(_battler, asked); asked end

      def state_begun(_battler, _id); end

      def stat_changed(_battler, _which, _by); end
    end

    class Strings
      def initialize; @data = {} end

      def to_h; @data end

      def replace(data); @data = data || {} end
    end
  end

  class Interpreter
    def maniac_command(cmd); cmd end

    def maniac_loops?; false end

    def maniac_saved_loops(_depth, _list, _index); end

    def maniac_restore_loops(_depth, _list, _index, _saved); end
  end
end

class RPG2k
  module Scene
    class Battle
      def start_maniac_events; end

      def drive_maniac_events; false end

      def tell_maniac_number(_entry); end
    end
  end
end

# Launch options that only the desktop program takes, fixed here so that this build compiles nothing for them.
RPG2K_MAP_EDITOR = false
RPG2K_CHIPSET_EDITOR = false
RPG2K_PREVIEW_ANIMATION = 0
