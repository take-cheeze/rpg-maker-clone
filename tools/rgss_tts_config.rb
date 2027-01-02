# frozen_string_literal: true

# Which builds have RGSS::Tts registered.
#
# The module is available on every build by default so scripts can call it
# uniformly; the actual speech backend is installed by the executable (desktop:
# VOICEVOX or awa-tts, other envs: awa-tts where the platform audio backend can
# play PCM). Set RGSS_NO_TTS=1 to opt out and compile the empty stand-in
# instead (no RGSS::Tts constant, no native method, no backend table).
module RgssTtsConfig
  # Source swapped for the limited/no-tts builds (repo-relative).
  RPG2K_TTS_RB = 'mruby-rpg2k/mrblib/scene/map_tts.rb'
  RPG2K_TTS_OFF_RB = 'mruby-rpg2k/mrblib_limited/map_tts_off.rb'
  # mruby-rgss compiles tts.cxx for builds with RGSS::Tts, tts_off.cxx for opt-out.
  RGSS_TTS_CXX = 'mruby-rgss/src/tts.cxx'
  RGSS_TTS_OFF_CXX = 'mruby-rgss/src/tts_off.cxx'

  def self.backend_possible?(build_name)
    return false if %w[1 true yes].include?(ENV.fetch('RGSS_NO_TTS', '').downcase)
    true
  end
end
