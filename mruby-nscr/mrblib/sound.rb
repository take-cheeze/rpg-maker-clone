class NScripter
  # What plays on the numbered sound channels, how loud, and the fades on them.
  # The one for `wave` is NScr::Interpreter::WAVE_CHANNEL, and `loopbgm` has two
  # after it: the intro's and the loop's.
  class Sounds
    # Channel 0 speaks: voicevol is its volume, sevol every other's.
    VOICE = 0
    LOOPBGM = NScr::Interpreter::WAVE_CHANNEL + 1
    LOOPBGM_TAIL = LOOPBGM + 1
    CHANNELS = (0..LOOPBGM_TAIL).freeze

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
      # channel => what starts when its sound ends
      @follows = {}
    end

    def volume(channel)
      @volumes[channel] || (channel == VOICE ? @voice : @se)
    end

    def play(channel, path, looped, keeps_volume)
      @fades.delete(channel)
      @follows.delete(channel)
      @volumes.delete(channel) unless keeps_volume
      RGSS::Audio.chan_play(channel, path, volume(channel), looped)
    end

    # The whole file once, then from from_ms over and over.
    def play_then_loop(channel, path, from_ms, keeps_volume)
      play(channel, path, false, keeps_volume)
      @follows[channel] = [:again, path, from_ms]
    end

    def loopbgm(intro, loop_path)
      play(LOOPBGM, intro, false, false)
      # decoded now and held silent, so that no load delays it later
      RGSS::Audio.chan_play(LOOPBGM_TAIL, loop_path, 0, true)
      RGSS::Audio.chan_pause(LOOPBGM_TAIL, true)
      @volumes.delete(LOOPBGM_TAIL)
      RGSS::Audio.chan_volume(LOOPBGM_TAIL, volume(LOOPBGM_TAIL))
      @follows[LOOPBGM] = [:resume, LOOPBGM_TAIL]
    end

    def stop_loopbgm
      stop(LOOPBGM)
      stop(LOOPBGM_TAIL)
    end

    # channel -1 is all of them.
    def stop(channel)
      return CHANNELS.each { |no| stop(no) } if channel < 0
      @fades.delete(channel)
      @follows.delete(channel)
      RGSS::Audio.chan_stop(channel)
    end

    def playing?(channel)
      @follows.key?(channel) || RGSS::Audio.chan_pos(channel) >= 0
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
      @follows.keys.each { |channel| follow(channel) } unless @follows.empty?
      return if @fades.empty?
      @fades.keys.each { |channel| step_fade(channel) }
    end

    private

    def follow(channel)
      return if RGSS::Audio.chan_pos(channel) >= 0
      kind, what, from_ms = @follows.delete(channel)
      return RGSS::Audio.chan_pause(what, false) if kind == :resume
      RGSS::Audio.chan_play(channel, what, volume(channel), true, from_ms)
    end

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
