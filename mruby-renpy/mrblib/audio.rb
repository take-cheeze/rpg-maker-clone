# Audio statements and calls (renpy.org/doc/html/audio.html) over
# RGSS::Audio: music is the BGM channel; sound and audio are SE, or BGS
# when looping. Voice takes BGS, the one channel left (ME would pause the
# BGM): BGS loops, so a voice whose length the file header gives is stopped
# after one play, and any other voice falls back to SE. A looping sound and
# a voice share BGS and cut each other off. Fades between tracks and custom
# channels are logged, not honoured. Every action logs [RENPY-AUDIO].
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

  # config.voice_filename_format ("{filename}" by default) applied to a
  # `voice` statement's name.
  def self.voice_file(store, name)
    fmt = store["config.voice_filename_format"]
    fmt.is_a?(String) ? fmt.gsub("{filename}", name) : name
  end

  # A speaker's voice_tag listed in persistent._voice_mute.
  def self.voice_muted?(store, tag)
    return false if tag.nil?
    mute = store["persistent._voice_mute"]
    mute.is_a?(Array) && mute.include?(tag)
  end

  # Files over this are not scanned for a length.
  AUDIO_SCAN_MAX = 8 * 1024 * 1024

  # Play length in seconds of a WAV, Ogg Vorbis or Ogg Opus file, read
  # from its headers; nil for any other file, a missing one or a bad header.
  def self.audio_seconds(path)
    return nil unless File.exist?(path) && File.size(path) <= AUDIO_SCAN_MAX
    s = File.open(path, "rb") { |f| f.read }
    return nil if s.nil? || s.bytesize < 44
    if bytes_at?(s, 0, "RIFF") && bytes_at?(s, 8, "WAVE")
      wav_seconds(s)
    elsif bytes_at?(s, 0, "OggS")
      ogg_seconds(s)
    end
  end

  # String#index / [] count characters on a UTF-8 mruby; headers are bytes.
  def self.bytes_at?(s, at, pat)
    return false if at < 0 || at + pat.bytesize > s.bytesize
    i = 0
    while i < pat.bytesize
      return false unless s.getbyte(at + i) == pat.getbyte(i)
      i += 1
    end
    true
  end

  # Little-endian unsigned of n <= 4 bytes; a top byte at 0x80 or over
  # would need a bignum on 32-bit mrb_int, so it reads as nil.
  def self.le_uint(s, at, n)
    return nil if at + n > s.bytesize || s.getbyte(at + n - 1) >= 0x80
    v = 0
    (n - 1).downto(0) { |k| v = v * 256 + s.getbyte(at + k) }
    v
  end

  # The fmt chunk's byte rate over the data chunk's size.
  def self.wav_seconds(s)
    at = 12
    rate = nil
    while at + 8 <= s.bytesize
      size = le_uint(s, at + 4, 4)
      return nil if size.nil?
      rate = le_uint(s, at + 16, 4) if bytes_at?(s, at, "fmt ")
      if bytes_at?(s, at, "data")
        return nil if rate.nil? || rate.zero?
        return size.to_f / rate
      end
      at += 8 + size + (size & 1)
    end
    nil
  end

  # The last page's granule position over the stream's sample rate (Opus
  # always counts 48 kHz, less its pre-skip). The granule's high half must
  # be zero.
  def self.ogg_seconds(s)
    rate = nil
    skip = 0
    at = 27 + s.getbyte(26)
    if bytes_at?(s, at, "\x01vorbis")
      rate = le_uint(s, at + 12, 4)
    elsif bytes_at?(s, at, "OpusHead")
      rate = 48_000
      skip = le_uint(s, at + 10, 2)
    end
    return nil if rate.nil? || rate.zero? || skip.nil?
    i = s.bytesize - 27
    i -= 1 while i >= 0 && !(bytes_at?(s, i, "OggS") && s.getbyte(i + 4).zero?)
    return nil if i < 0 || le_uint(s, i + 10, 4) != 0
    g = le_uint(s, i + 6, 4)
    g.nil? || g < skip ? nil : (g - skip).to_f / rate
  end

  # The music channel as slot lines: music=track:loop:queue_loop:vol:rel,
  # then each playlist entry as mfile= and each queued one as mqueue=.
  def self.save_music_lines(m)
    return [] if m.nil?
    out = ["music=#{m['track']}:#{m['loop'] ? 1 : 0}:#{m['queue_loop'] ? 1 : 0}:#{m['vol']}:#{m['rel']}"]
    m["files"].each { |f| out.push("mfile=#{f}") }
    m["queue"].each { |f| out.push("mqueue=#{f}") }
    out
  end

  # save_music_lines read back (parse_save gathers each key's lines); nil
  # when the slot had no music or its line is malformed.
  def self.music_from_save(music, files, queue)
    return nil if music.nil? || music.empty? || files.nil? || files.empty?
    f = music[0].split(":")
    return nil unless f.size == 5 && f[0].match?(/\A\d+\z/)
    { "files" => files, "track" => f[0].to_i, "loop" => f[1] == "1", "queue" => queue || [],
      "queue_loop" => f[2] == "1", "vol" => f[3].to_i, "rel" => f[4].to_f }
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
      @voice_sustain = false
      # The channel the voice plays on (:bgs, :se; nil: none) and, on BGS,
      # the frames left before its one play ends.
      @voice_on = nil
      @voice_left = 0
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
        $stderr.puts "[RENPY-AUDIO] play music: fadeout of the old track not applied" if opts["fadeout"] && !@playlist.nil?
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
          if @voice_on == :bgs
            $stderr.puts "[RENPY-AUDIO] voice cut by the looping #{channel} (one BGS channel)"
            @voice_on = nil
          end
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
      when "sound", "audio"
        RGSS::Audio.se_stop
        if @sound_loop
          ms > 0 ? RGSS::Audio.bgs_fade(ms) : RGSS::Audio.bgs_stop
          @sound_loop = false
        end
      when "voice"
        stop_voice
        @voice_next = nil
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
      @music_pos = 0
    end

    # RGSS BGM loops on its own; bgm_pos wrapping back marks the end of a
    # track, where the queue, the next playlist entry or noloop's stop
    # takes over. A backend with no position (0) never advances.
    def tick_audio
      tick_voice if @voice_on == :bgs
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
        $stderr.puts "[RENPY-AUDIO] music: noloop track ended"
      elsif @playlist.size > 1
        start_track(0)
        $stderr.puts "[RENPY-AUDIO] music: playlist loops to #{@playlist[0]}"
      end
    end

    # `voice "f"` plays with the next line; `voice sustain` lets the one
    # playing run through the next line too. config.voice_filename_format
    # turns the name into the file played.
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
      @voice_next = Renpy.voice_file(@store, files[0])
      $stderr.puts "[RENPY-AUDIO] voice -> #{@voice_next} (with the next line)"
    end

    def play_voice(file, vol)
      stop_voice
      path = Renpy.audio_path(@project.dir, file)
      secs = Renpy.audio_seconds(File.join(@project.dir, path))
      if secs.nil?
        RGSS::Audio.se_play(path, vol)
        @voice_on = :se
        $stderr.puts "[RENPY-AUDIO] play voice -> #{file} (length unknown; on the SE channel)"
        return
      end
      if @sound_loop
        $stderr.puts "[RENPY-AUDIO] looping sound cut by the voice (one BGS channel)"
        @sound_loop = false
      end
      RGSS::Audio.bgs_play(path, vol)
      @voice_on = :bgs
      @voice_left = (secs * Renpy::TRANSITION_FPS).ceil
      $stderr.puts "[RENPY-AUDIO] play voice -> #{file} (BGS channel, #{@voice_left} frames)"
    end

    # A voice on SE stops every sound with it: SE stops as a whole.
    def stop_voice
      if @voice_on == :bgs
        RGSS::Audio.bgs_stop
      elsif @voice_on == :se
        RGSS::Audio.se_stop
      end
      @voice_on = nil
    end

    # BGS repeats the file; the voice ends once its length has played.
    def tick_voice
      @voice_left -= 1
      return if @voice_left > 0
      RGSS::Audio.bgs_stop
      @voice_on = nil
      $stderr.puts "[RENPY-AUDIO] voice ended"
    end

    # At each say: the pending voice starts, else the last one stops unless
    # sustained. A speaker whose voice_tag is in persistent._voice_mute
    # stays silent.
    def voice_for_line(ch = nil)
      tag = ch.nil? ? nil : ch[:voice_tag]
      if !@voice_next.nil? && Renpy.voice_muted?(@store, tag)
        $stderr.puts "[RENPY-AUDIO] voice #{@voice_next} muted (voice_tag #{tag})"
        stop_voice
        @voice_next = nil
      elsif !@voice_next.nil?
        play_voice(@voice_next, audio_volume("voice", nil))
        @voice_next = nil
      elsif !@voice_on.nil? && !@voice_sustain
        how = @voice_on == :se ? " (SE stopped)" : ""
        stop_voice
        $stderr.puts "[RENPY-AUDIO] voice stopped at the next line#{how}"
      end
      @voice_sustain = false
    end

    # renpy.music.play/queue/stop/set_volume and renpy.sound.*, mapped
    # onto the statements' paths.
    def run_audio_call(call, scope = @store)
      mod, fn, args = call
      pos, kw = Renpy.transition_args(args)
      val = lambda { |src| src.nil? ? nil : Renpy::Expr.value(src, scope) }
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
      return unless channel == "music" && !@playlist.nil?
      @music_vol = audio_volume("music", @music_rel)
      RGSS::Audio.bgm_volume(@music_vol)
    end

    # The music channel for rollback and saves: the playlist, the track
    # playing, the loop flag and the queue after it; nil when stopped.
    def music_state
      return nil if @playlist.nil?
      { "files" => @playlist.dup, "track" => @track, "loop" => @music_loop, "queue" => @music_queue.dup,
        "queue_loop" => @queue_loop, "vol" => @music_vol, "rel" => @music_rel }
    end

    # Puts music_state back; the track restarts from its beginning, since
    # RGSS cannot seek a playlist entry. tag names the log (ROLLBACK, RESTORE).
    def restore_music(m, tag = "ROLLBACK")
      return if m == music_state
      if m.nil?
        RGSS::Audio.bgm_stop
        @playlist = nil
        @music_queue = []
        $stderr.puts "[RENPY-#{tag}] music stopped"
        return
      end
      @playlist = m["files"].dup
      @music_loop = m["loop"]
      @music_queue = m["queue"].dup
      @queue_loop = m["queue_loop"]
      @music_vol = m["vol"]
      @music_rel = m["rel"]
      track = m["track"] < @playlist.size ? m["track"] : 0
      start_track(track)
      info = "track #{track + 1}/#{@playlist.size}#{@music_loop ? ', looped' : ''}"
      info += ", #{@music_queue.size} queued" unless @music_queue.empty?
      $stderr.puts "[RENPY-#{tag}] music #{@playlist[track]} (#{info})"
    end

    # Audio back from a rollback snapshot or a slot (Renpy.save_music_lines).
    def restore_audio(state)
      return restore_music(state["music"]) if state["live"]
      restore_music(Renpy.music_from_save(state["music"], state["mfile"], state["mqueue"]), "RESTORE")
    end
  end
end
