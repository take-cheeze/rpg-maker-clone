# Audio statements and calls (renpy.org/doc/html/audio.html) over
# RGSS::Audio: music is the BGM channel; sound and audio are SE, or BGS
# when looping; voice is SE too, since RGSS has no voice channel. RGSS has
# one stream per channel, so overlapping sounds, fades between tracks and
# custom channels are logged, not honoured. Every action logs [RENPY-AUDIO].
module Renpy
  # Statement options that take a value, and the bare ones.
  AUDIO_VALUE_OPTS = %w[fadein fadeout volume].freeze
  AUDIO_FLAG_OPTS = %w[loop noloop if_changed].freeze

  # The leading expression of s and the text after it: a quoted string or
  # a bracketed list stays one piece whatever spaces it holds.
  def self.lead_expr(s)
    s = s.to_s.strip
    depth = 0
    quote = nil
    i = 0
    while i < s.size
      c = s[i]
      if !quote.nil?
        if c == "\\"
          i += 1
        elsif c == quote
          quote = nil
        end
      elsif c == '"' || c == "'"
        quote = c
      elsif c == "[" || c == "("
        depth += 1
      elsif c == "]" || c == ")"
        depth -= 1
      elsif depth <= 0 && (c == " " || c == "\t")
        return [s[0, i], s[i, s.size - i].strip]
      end
      i += 1
    end
    [s, ""]
  end

  # "fadein 1.5 volume 0.5 loop" -> [{"fadein" => 1.5, "volume" => 0.5,
  # "loop" => true}, unread words]: seconds and 0..1 volumes, as written.
  def self.audio_opts(words)
    opts = {}
    bad = []
    i = 0
    while i < words.size
      w = words[i]
      if AUDIO_VALUE_OPTS.include?(w) && words[i + 1].to_s.match?(/\A(\d+\.?\d*|\.\d+)\z/)
        opts[w] = words[i + 1].to_f
        i += 2
      elsif AUDIO_FLAG_OPTS.include?(w)
        opts[w] = true
        i += 1
      else
        bad.push(w)
        i += 1
      end
    end
    [opts, bad]
  end

  # A `renpy.music.play(...)`-style line as [module, function, argument
  # text]; nil for any other line.
  def self.audio_call(text)
    m = text.to_s.strip.match(/\Arenpy\.(music|sound)\.(play|stop|queue|set_volume)\((.*)\)\z/m)
    m.nil? ? nil : [m[1], m[2], m[3]]
  end

  # Ren'Py names audio files from game/; RGSS::Audio resolves from the
  # project root, so a name found under game/ is handed over with it.
  def self.audio_path(dir, file)
    File.exist?(File.join(dir, "game", file)) ? "game/#{file}" : file
  end

  # config.main_menu_music, played when the title menu shows.
  def self.title_music(project)
    src = project.defines["config.main_menu_music"]
    return nil if src.nil?
    v = Expr.value(src, {})
    return v if v.is_a?(String)
    $stderr.puts "[RENPY-AUDIO] config.main_menu_music #{src}: not a file name; not played" unless v.nil?
    nil
  end
end

class RenpyVN
  private

  def play_title_music
    file = Renpy.title_music(@project)
    return if file.nil?
    prefs = {}
    Renpy.load_persistent(@project.dir, prefs)
    RGSS::Audio.bgm_play(Renpy.audio_path(@project.dir, file), (Renpy.pref_volume(prefs, "music") * 100).round)
    $stderr.puts "[RENPY-AUDIO] title music -> #{file}"
  end

  class PlayScene
    private

    def init_audio
      # [file, RGSS volume] of the music channel, for rollback; nil when stopped.
      @music = nil
      # The music playlist, the track playing, whether the list loops, the
      # files `queue music` put after it, and bgm_pos last frame.
      @playlist = nil
      @track = 0
      @music_loop = true
      @music_queue = []
      @queue_loop = true
      @music_pos = 0
      # The playing track's RGSS volume and its volume clause (0..1).
      @music_vol = 100
      @music_rel = 1.0
      # renpy.music.set_volume per channel, 0..1.
      @chan_volume = {}
      @sound_loop = false
      # `voice` waits for the next line; sustain keeps it past one.
      @voice_next = nil
      @voice_on = false
      @voice_sustain = false
    end

    # A play / stop / queue / voice statement; rest is its text after the
    # keyword, channel its first word.
    def run_audio(kind, rest, channel)
      return run_voice(rest.strip) if kind == :voice
      tail = rest.sub(/\A\S+\s*/, "")
      if kind == :stop
        opts, bad = Renpy.audio_opts(tail.split)
        log_bad_opts(bad)
        return audio_stop(channel, opts)
      end
      src, words = Renpy.lead_expr(tail)
      opts, bad = Renpy.audio_opts(words.split)
      log_bad_opts(bad)
      files = audio_files(src)
      if files.empty?
        $stderr.puts "[RENPY-AUDIO] #{kind} #{channel}: no file"
        return
      end
      kind == :play ? audio_play(channel, files, opts) : audio_queue(channel, files, opts)
    end

    def log_bad_opts(words)
      words.each { |w| $stderr.puts "[RENPY-AUDIO] option #{w} not applied" }
    end

    # A file expression as file names: a quoted name or list is evaluated,
    # a known store name read; anything else is a bare path.
    def audio_files(src)
      return [] if src.empty?
      v = src
      if src.match?(/\A["'\[(]/) || (src.match?(/\A[A-Za-z_][\w.]*\z/) && @store.key?(src))
        v = Renpy::Expr.value(src, @store)
      end
      list = v.is_a?(Array) ? v : [v]
      files = list.select { |f| f.is_a?(String) }
      $stderr.puts "[RENPY-AUDIO] #{src}: #{list.size - files.size} non-file entries dropped" if files.size < list.size
      files
    end

    # Volume clause times the channel's set_volume and its mixer's
    # preference, as an RGSS 0..100.
    def audio_volume(channel, rel)
      mix = Renpy.pref_volume(@store, Renpy.mixer_of(channel))
      ((rel || 1.0) * (@chan_volume[channel] || 1.0) * mix * 100).round
    end

    def audio_play(channel, files, opts)
      vol = audio_volume(channel, opts["volume"])
      fadein = ((opts["fadein"] || 0) * 1000).round
      case channel
      when "music"
        if opts["if_changed"] && !@playlist.nil? && @playlist == files
          $stderr.puts "[RENPY-AUDIO] play music: already playing (if_changed)"
          return
        end
        $stderr.puts "[RENPY-AUDIO] play music: fadeout of the old track not applied" if opts["fadeout"] && !@music.nil?
        @playlist = files
        @music_loop = !opts["noloop"]
        @music_queue = []
        @music_rel = opts["volume"] || 1.0
        @music_vol = vol
        start_track(0, fadein)
        list = files.size > 1 ? " (playlist of #{files.size}#{@music_loop ? ', looped' : ''})" : ""
        $stderr.puts "[RENPY-AUDIO] play music -> #{files.join(', ')}#{list}"
      when "sound", "audio", "voice"
        return play_voice(files[0], vol) if channel == "voice"
        if opts["loop"]
          RGSS::Audio.bgs_play(Renpy.audio_path(@project.dir, files[0]), vol)
          @sound_loop = true
          $stderr.puts "[RENPY-AUDIO] play #{channel} -> #{files[0]} (looping on the BGS channel)"
        else
          RGSS::Audio.se_play(Renpy.audio_path(@project.dir, files[0]), vol)
          $stderr.puts "[RENPY-AUDIO] play #{channel} -> #{files[0]}"
        end
        $stderr.puts "[RENPY-AUDIO] #{channel}: #{files.size - 1} more files not played (SE has no queue)" if files.size > 1
        $stderr.puts "[RENPY-AUDIO] #{channel}: fadein not applied" if fadein > 0
        $stderr.puts "[RENPY-AUDIO] #{channel}: fadeout of the old sound not applied" if opts["fadeout"]
      else
        $stderr.puts "[RENPY-AUDIO] play #{channel}: channel not backed"
      end
    end

    # `queue music` plays after the current track (at once when idle);
    # the other channels have no queue, so the file plays now.
    def audio_queue(channel, files, opts)
      if channel != "music" || @playlist.nil?
        $stderr.puts "[RENPY-AUDIO] queue #{channel}: #{channel == 'music' ? 'idle' : 'no queue'}; playing now"
        return audio_play(channel, files, opts)
      end
      @music_queue.concat(files)
      @queue_loop = !opts["noloop"]
      $stderr.puts "[RENPY-AUDIO] queue music -> #{files.join(', ')} (after the current track)"
    end

    def audio_stop(channel, opts)
      ms = ((opts["fadeout"] || 0) * 1000).round
      how = ms > 0 ? " fadeout #{ms} ms" : ""
      case channel
      when "music"
        ms > 0 ? RGSS::Audio.bgm_fade(ms) : RGSS::Audio.bgm_stop
        @playlist = nil
        @music_queue = []
        @music = nil
      when "sound", "audio"
        RGSS::Audio.se_stop
        if @sound_loop
          ms > 0 ? RGSS::Audio.bgs_fade(ms) : RGSS::Audio.bgs_stop
          @sound_loop = false
        end
      when "voice"
        RGSS::Audio.se_stop
        @voice_on = false
      else
        $stderr.puts "[RENPY-AUDIO] stop #{channel}: channel not backed"
        return
      end
      $stderr.puts "[RENPY-AUDIO] stop #{channel}#{how}"
    end

    def start_track(i, fadein = 0)
      @track = i
      f = @playlist[i]
      RGSS::Audio.bgm_play(Renpy.audio_path(@project.dir, f), @music_vol, 100, 0, fadein)
      @music = [f, @music_vol]
      @music_pos = 0
    end

    # RGSS BGM loops on its own; bgm_pos wrapping back marks the end of a
    # track, where the queue, the next playlist entry or noloop's stop
    # takes over. A backend with no position (0) never advances.
    def tick_audio
      return if @playlist.nil?
      pos = RGSS::Audio.bgm_pos
      last = @music_pos
      @music_pos = pos
      return unless pos < last
      if !@music_queue.empty?
        @playlist = @music_queue
        @music_queue = []
        @music_loop = @queue_loop
        start_track(0)
        $stderr.puts "[RENPY-AUDIO] music: queued #{@playlist[0]}"
      elsif @track + 1 < @playlist.size
        start_track(@track + 1)
        $stderr.puts "[RENPY-AUDIO] music: next track #{@playlist[@track]}"
      elsif !@music_loop
        RGSS::Audio.bgm_stop
        @playlist = nil
        @music = nil
        $stderr.puts "[RENPY-AUDIO] music: noloop track ended"
      elsif @playlist.size > 1
        start_track(0)
        $stderr.puts "[RENPY-AUDIO] music: playlist loops to #{@playlist[0]}"
      end
    end

    # `voice "f"` plays with the next line; `voice sustain` lets the one
    # playing run through the next line too.
    def run_voice(src)
      if src == "sustain"
        @voice_sustain = true
        $stderr.puts "[RENPY-AUDIO] voice sustain"
        return
      end
      files = audio_files(src)
      if files.empty?
        $stderr.puts "[RENPY-AUDIO] voice #{src}: no file"
        return
      end
      @voice_next = files[0]
      $stderr.puts "[RENPY-AUDIO] voice -> #{files[0]} (with the next line)"
    end

    def play_voice(file, vol)
      RGSS::Audio.se_play(Renpy.audio_path(@project.dir, file), vol)
      @voice_on = true
      $stderr.puts "[RENPY-AUDIO] play voice -> #{file} (voice on the SE channel)"
    end

    # At each say: the pending voice starts, else the last one stops unless
    # sustained. SE stops as a whole, so sounds playing stop with it.
    def voice_for_line
      if !@voice_next.nil?
        play_voice(@voice_next, audio_volume("voice", nil))
        @voice_next = nil
      elsif @voice_on && !@voice_sustain
        RGSS::Audio.se_stop
        @voice_on = false
        $stderr.puts "[RENPY-AUDIO] voice stopped at the next line (SE stopped)"
      end
      @voice_sustain = false
    end

    # renpy.music.play/queue/stop/set_volume and renpy.sound.*, mapped
    # onto the statements' paths.
    def run_audio_call(call)
      mod, fn, args = call
      pos, kw = Renpy.transition_args(args)
      val = lambda { |src| src.nil? ? nil : Renpy::Expr.value(src, @store) }
      # channel's place: play/queue(filenames, channel), stop(channel,
      # fadeout), set_volume(volume, delay, channel).
      at = { "play" => 1, "queue" => 1, "stop" => 0, "set_volume" => 2 }[fn]
      channel = val.call(kw["channel"] || pos[at]) || (mod == "sound" ? "sound" : "music")
      $stderr.puts "[RENPY-AUDIO] renpy.#{mod}.#{fn}(#{args})"
      case fn
      when "play", "queue"
        v = val.call(pos[0] || kw["filenames"] || kw["filename"])
        files = (v.is_a?(Array) ? v : [v]).select { |f| f.is_a?(String) }
        return $stderr.puts("[RENPY-AUDIO] renpy.#{mod}.#{fn}: no file") if files.empty?
        opts = {}
        %w[fadein fadeout].each { |k| opts[k] = val.call(kw[k]).to_f if kw[k] }
        opts["volume"] = val.call(kw["relative_volume"]).to_f if kw["relative_volume"]
        opts["if_changed"] = true if Renpy::Expr.truthy?(val.call(kw["if_changed"]))
        # loop=None: the channel's default, looping only for music.
        lp = kw["loop"].nil? ? nil : val.call(kw["loop"])
        lp = channel == "music" if lp.nil?
        if Renpy::Expr.truthy?(lp)
          opts["loop"] = true
        else
          opts["noloop"] = true
        end
        fn == "play" ? audio_play(channel, files, opts) : audio_queue(channel, files, opts)
      when "stop"
        opts = {}
        opts["fadeout"] = val.call(kw["fadeout"] || pos[1]).to_f if kw["fadeout"] || pos[1]
        audio_stop(channel, opts)
      else
        set_channel_volume(channel, val.call(pos[0] || kw["volume"]), kw["delay"] || pos[1])
      end
    end

    # The music channel's change applies to the playing track; a delay
    # (a volume fade) is not applied.
    def set_channel_volume(channel, v, delay)
      unless v.is_a?(Numeric)
        $stderr.puts "[RENPY-AUDIO] set_volume #{channel}: #{Renpy::Expr.repr(v)} is not a number"
        return
      end
      @chan_volume[channel] = v.to_f
      $stderr.puts "[RENPY-AUDIO] #{channel} volume #{v}#{delay.nil? ? '' : " (delay #{delay} not applied)"}"
      return unless channel == "music" && !@music.nil?
      @music_vol = audio_volume("music", @music_rel)
      RGSS::Audio.bgm_volume(@music_vol)
      @music = [@music[0], @music_vol]
    end
  end
end
