class NScripter
  # What plays on the numbered sound channels, how loud, and the fades on them.
  # The one for `wave` is NScr::Interpreter::WAVE_CHANNEL.
  class Sounds
    # Channel 0 speaks: voicevol is its volume, sevol every other's.
    VOICE = 0
    CHANNELS = (0..NScr::Interpreter::WAVE_CHANNEL).freeze

    def initialize
      reset_volumes
    end

    def reset_volumes
      @se = 100
      @voice = 100
      # those of chvol, until the channel's next sound, sevol or voicevol
      @volumes = {}
      # channel => [from, to, frames, frames done, whether it stops then]
      @fades = {}
    end

    def volume(channel)
      @volumes[channel] || (channel == VOICE ? @voice : @se)
    end

    def play(channel, path, looped, keeps_volume)
      @fades.delete(channel)
      @volumes.delete(channel) unless keeps_volume
      RGSS::Audio.chan_play(channel, path, volume(channel), looped)
    end

    # channel -1 is all of them.
    def stop(channel)
      return CHANNELS.each { |no| stop(no) } if channel < 0
      @fades.delete(channel)
      RGSS::Audio.chan_stop(channel)
    end

    def playing?(channel)
      RGSS::Audio.chan_pos(channel) >= 0
    end

    def se_volume=(volume)
      @se = volume
      CHANNELS.each { |channel| apply_default(channel) if channel != VOICE }
    end

    def voice_volume=(volume)
      @voice = volume
      apply_default(VOICE)
    end

    def set_volume(channel, volume)
      @fades.delete(channel)
      @volumes[channel] = volume
      RGSS::Audio.chan_volume(channel, volume)
    end

    # from and to in hundredths of a decibel, frames long.
    def fade(channel, from, to, frames, stops)
      @volumes[channel] = NScr::Interpreter.percent(to)
      @fades[channel] = [from, to, frames, 0, stops]
      step_fade(channel)
    end

    def update
      return if @fades.empty?
      @fades.keys.each { |channel| step_fade(channel) }
    end

    private

    def apply_default(channel)
      @fades.delete(channel)
      @volumes.delete(channel)
      RGSS::Audio.chan_volume(channel, volume(channel))
    end

    def step_fade(channel)
      from, to, frames, done, stops = @fades[channel]
      if done < frames
        @fades[channel][3] = done + 1
        level = from + (to - from) * done / frames
        return RGSS::Audio.chan_volume(channel, NScr::Interpreter.percent(level))
      end
      @fades.delete(channel)
      return stop(channel) if stops
      RGSS::Audio.chan_volume(channel, volume(channel))
    end
  end
end
