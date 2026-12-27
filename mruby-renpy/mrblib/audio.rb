# Audio statements and calls (renpy.org/doc/html/audio.html) over
# RGSS::Audio: music is the BGM, streamed; every other channel is a
# RenpyVN::SoundChannel. Every action logs [RENPY-AUDIO].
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
  # "loop" => true}, unread words]: seconds and 0..1 volumes, as written or
  # as an expression in store.
  def self.audio_opts(words, store = nil)
    opts = {}
    bad = []
    i = 0
    while i < words.size
      w = words[i]
      if AUDIO_VALUE_OPTS.include?(w) && words[i + 1].to_s.match?(/\A(\d+\.?\d*|\.\d+)\z/)
        opts[w] = words[i + 1].to_f
        i += 2
      elsif !store.nil? && AUDIO_VALUE_OPTS.include?(w) && !words[i + 1].nil?
        v = Expr.value(words[i + 1], store)
        # None is the option left out.
        v.is_a?(Numeric) ? opts[w] = v.to_f : (v.nil? || bad.push("#{w} #{words[i + 1]}"))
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
  # text]; nil for any other line. register_channel is channel/mixer
  # configuration, but it rides the same prefix and argument parser as the
  # playback actions.
  def self.audio_call(text)
    m = text.to_s.strip.match(/\Arenpy\.(music|sound)\.(play|stop|queue|set_volume|register_channel)\((.*)\)\z/m)
    m.nil? ? nil : [m[1], m[2], m[3]]
  end

  # config.voice_filename_format ("{filename}" by default) applied to a
  # `voice` statement's name.
  def self.voice_file(store, name)
    fmt = store["config.voice_filename_format"]
    fmt.is_a?(String) ? fmt.gsub("{filename}", name) : name
  end

  VOICE_MUTE_KEY = "persistent._voice_mute".freeze

  # A speaker's voice_tag listed in persistent._voice_mute.
  def self.voice_muted?(store, tag)
    return false if tag.nil?
    mute = store[VOICE_MUTE_KEY]
    mute.is_a?(Array) && mute.include?(tag)
  end

  # persistent._character_volume[tag], 0..1 of the voice mixer.
  def self.character_volume(store, tag)
    vols = store["persistent._character_volume"]
    v = vols.is_a?(Hash) && !tag.nil? ? vols[tag] : nil
    v.is_a?(Numeric) ? v.to_f : 1.0
  end

  # Mutes or unmutes a voice_tag and writes the persistent file at once.
  def self.set_voice_mute(store, dir, tag, on)
    unless tag.is_a?(String)
      $stderr.puts "[RENPY-AUDIO] voice mute: #{Expr.repr(tag)} is not a voice_tag"
      return
    end
    mute = store[VOICE_MUTE_KEY]
    mute = mute.is_a?(Array) ? mute.dup : []
    if on
      mute.push(tag) unless mute.include?(tag)
    else
      mute.delete(tag)
    end
    store[VOICE_MUTE_KEY] = mute
    $stderr.puts "[RENPY-AUDIO] voice_tag #{tag} #{on ? 'muted' : 'unmuted'}"
    save_persistent(dir, store)
  # StandardError: this mruby build defines no SystemCallError (CI).
  rescue StandardError => e
    $stderr.puts "[RENPY-AUDIO] voice mute not saved: #{e.message}"
  end

  # A voice action's store part: SetVoiceMute / ToggleVoiceMute change
  # persistent._voice_mute here; VoiceReplay comes back as [:replay] and
  # PlayCharacterVoice as [:play, file, tag] for the caller to play.
  def self.voice_action(store, dir, name, args, scope)
    pos, kw = screen_arg_values(args.join(", "), scope)
    tag = pos[0] || kw["voice_tag"]
    case name
    when "SetVoiceMute"
      set_voice_mute(store, dir, tag, Expr.truthy?(pos.size > 1 ? pos[1] : kw["mute"]))
    when "ToggleVoiceMute"
      set_voice_mute(store, dir, tag, !voice_muted?(store, tag))
    when "VoiceReplay"
      return [:replay]
    when "PlayCharacterVoice"
      file = pos[1] || kw["sample"]
      return [:play, file, tag] if file.is_a?(String)
      $stderr.puts "[RENPY-AUDIO] PlayCharacterVoice: needs a sample file"
    end
    nil
  end

  # SetVoiceMute(tag, mute) is selected while the tag's state is mute;
  # ToggleVoiceMute(tag) while muted (unmuted with invert).
  def self.voice_action_selected?(store, name, args)
    return false if args.nil? || args.empty?
    pos, kw = screen_arg_values(args.join(", "), store)
    muted = voice_muted?(store, pos[0] || kw["voice_tag"])
    case name
    when "SetVoiceMute" then Expr.truthy?(pos.size > 1 ? pos[1] : kw["mute"]) == muted
    when "ToggleVoiceMute" then Expr.truthy?(pos.size > 1 ? pos[1] : kw["invert"]) ? !muted : muted
    else false
    end
  end

  # A voice action at the title: no voice has played yet, and a sample
  # plays on SE.
  def self.title_voice_action(project, store, name, args, scope)
    r = voice_action(store, project.dir, name, args, scope)
    return if r.nil?
    return $stderr.puts("[RENPY-AUDIO] VoiceReplay: no voice played yet") if r[0] == :replay
    return $stderr.puts("[RENPY-AUDIO] voice #{r[1]} muted (voice_tag #{r[2]})") if voice_muted?(store, r[2])
    vol = (mixer_gain(store, "voice") * character_volume(store, r[2]) * 100).round
    RGSS::Audio.se_play(project.audio_path(r[1]), vol)
    $stderr.puts "[RENPY-AUDIO] play voice -> #{r[1]} (title; on the SE channel)"
  end

  # Files over this are not scanned for a length.
  AUDIO_SCAN_MAX = 8 * 1024 * 1024

  # Play length in seconds of a WAV, Ogg Vorbis or Ogg Opus file, read
  # from its headers; nil for any other file, a missing one or a bad header.
  def self.audio_seconds(path)
    return nil unless File.exist?(path) && File.size(path) <= AUDIO_SCAN_MAX
    bytes_seconds(File.open(path, "rb") { |f| f.read })
  end

  def self.bytes_seconds(s)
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

  # The music channel as slot lines: music=track:loop:queue_loop:vol:rel:pos
  # (pos: ms into the track), then each playlist entry as mfile= and each
  # queued one as mqueue=.
  def self.save_music_lines(m)
    return [] if m.nil?
    out = ["music=#{m['track']}:#{m['loop'] ? 1 : 0}:#{m['queue_loop'] ? 1 : 0}:#{m['vol']}:#{m['rel']}:#{m['pos'] || 0}"]
    m["files"].each { |f| out.push("mfile=#{f}") }
    m["queue"].each { |f| out.push("mqueue=#{f}") }
    out
  end

  # save_music_lines read back (parse_save gathers each key's lines); nil
  # when the slot had no music or its line is malformed. Slots written
  # before pos was kept have five fields.
  def self.music_from_save(music, files, queue)
    return nil if music.nil? || music.empty? || files.nil? || files.empty?
    f = music[0].split(":")
    return nil unless (f.size == 5 || f.size == 6) && f[0].match?(/\A\d+\z/)
    { "files" => files, "track" => f[0].to_i, "loop" => f[1] == "1", "queue" => queue || [],
      "queue_loop" => f[2] == "1", "vol" => f[3].to_i, "rel" => f[4].to_f, "pos" => f.size == 6 ? f[5].to_i : 0 }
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
    if Renpy::PyLib.scene.nil? && Renpy::PyLib.sounds?
      Renpy::PyLib.run_audio("music", "play", [file], {})
    else
      RGSS::Audio.bgm_play(@project.audio_path(file), (Renpy.mixer_gain(prefs, "music") * 100).round)
    end
    $stderr.puts "[RENPY-AUDIO] title music -> #{file}"
  end

  class PlayScene
    private

    def init_audio
      init_channels
      Renpy::PyLib.bind_audio(self)
    end

    def init_channels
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
      # A set_volume with a delay under way: [from, to, frames, frames gone].
      @chan_ramps = {}
      @channels = {}
      @paused_music = false
      # Frames of the old track's fade left before the playlist starts, and
      # that start's fade in; frames of a "<silence>" entry.
      @music_wait = 0
      @music_fadein = 0
      @music_rest = 0
      @music_spec = nil
      # `voice` waits for the next line; sustain keeps it past one.
      @voice_next = nil
      @voice_sustain = false
      @voice_on = false
      # The last voice played with a line, for VoiceReplay: [file, tag].
      @voice_last = nil
    end

    # A play / stop / queue / voice statement; rest is its text after the
    # keyword, channel its first word.
    def run_audio(kind, rest, channel)
      return run_voice(rest.strip) if kind == :voice
      tail = rest.sub(/\A\S+\s*/, "")
      if kind == :stop
        opts, bad = Renpy.audio_opts(Renpy.split_words(tail), @store)
        log_bad_opts(bad)
        return audio_stop(channel, opts)
      end
      src, words = Renpy.lead_expr(tail)
      opts, bad = Renpy.audio_opts(Renpy.split_words(words), @store)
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

    # A file expression as file names, read with the audio namespace's names
    # over the store's; a name neither knows is a bare path.
    def audio_files(src)
      return [] if src.empty?
      v = src
      if src.match?(/\A[A-Za-z_][\w.]*\z/)
        v = audio_name(src)
      elsif !src.match?(%r{\A[\w./-]+\z})
        v = Renpy::Expr.value(src, Renpy::Scope.new(audio_names, @store))
      end
      return [] if v.nil?
      list = v.is_a?(Array) ? v : [v]
      files = list.select { |f| f.is_a?(String) }
      $stderr.puts "[RENPY-AUDIO] #{src}: #{list.size - files.size} non-file entries dropped" if files.size < list.size
      files
    end

    # What `audio.` holds: `define audio.x` over the scanned files.
    def audio_names
      out = {}
      @store.each { |k, v| out[k[6..]] = v if k.start_with?("audio.") }
      out
    end

    def audio_name(name)
      return @store["audio.#{name}"] if @store.key?("audio.#{name}")
      return @store[name] if @store.key?(name)
      found, v = Renpy::Expr.resolve(name, @store)
      found ? v : name
    end

    # Volume clause times the channel's set_volume and its mixer's
    # preferences, as an RGSS 0..100.
    def audio_volume(channel, rel)
      ((rel || 1.0) * channel_gain(channel) * 100).round
    end

    def channel_gain(channel)
      mix = Renpy.mixer_gain(@store, Renpy.mixer_of(channel))
      mix *= Renpy.emphasize_gain(@store) if @voice_on && channel != "voice"
      (@chan_volume[channel] || 1.0) * mix
    end

    # The channel called name, made at its first use; nil when the backend's
    # slots are spent. "audio" is as many channels as sounds play at once.
    def sound_channel(name)
      if name == "audio"
        n = 0
        n += 1 while @channels.key?("audio #{n}") && @channels["audio #{n}"].busy?
        name = "audio #{n}"
      end
      return @channels[name] if @channels.key?(name)
      if @channels.size >= SOUND_SLOTS
        $stderr.puts "[RENPY-AUDIO] #{name}: #{SOUND_SLOTS} channels in use; not played"
        return nil
      end
      base = name.split(" ")[0]
      $stderr.puts "[RENPY-AUDIO] channel #{name} was never registered" if Renpy.channel_info(base).nil?
      @channels[name] = SoundChannel.new(@project, name, @channels.size, lambda { |n| channel_gain(n.split(" ")[0]) })
    end
    SOUND_SLOTS = 16

    def loops_by_default?(channel)
      info = Renpy.channel_info(channel)
      !info.nil? && info[1]
    end

    # Seconds of the fade out of what plays, config.fadeout_audio's unless
    # given. Its own default of a frame is taken as none.
    def fadeout_secs(opts)
      v = opts["fadeout"] || @store["config.fadeout_audio"]
      v.is_a?(Numeric) && v > 0.02 ? v.to_f : 0.0
    end

    def audio_play(channel, files, opts)
      files.each { |f| Renpy::Seen.mark("audio", Renpy::Seen.audio_name(f)) }
      vol = audio_volume(channel, opts["volume"])
      fadein = opts["fadein"] || 0.0
      looped = opts["loop"] || (!opts["noloop"] && loops_by_default?(channel))
      if channel == "music"
        if opts["if_changed"] && !@playlist.nil? && @playlist == files
          $stderr.puts "[RENPY-AUDIO] play music: already playing (if_changed)"
          return
        end
        was = !@playlist.nil? && @music_wait.zero?
        @playlist = files
        @music_loop = looped
        @music_queue = []
        @music_rel = opts["volume"] || 1.0
        @music_vol = vol
        @music_fadein = (fadein * 1000).round
        fade = was && !@paused_music ? fadeout_secs(opts) : 0.0
        pause_music(false)
        if fade > 0
          RGSS::Audio.bgm_fade((fade * 1000).round)
          @music_wait = (fade * Renpy::TRANSITION_FPS).round
        elsif was || @music_wait.zero?
          start_track(0, @music_fadein)
        end
        list = files.size > 1 ? " (playlist of #{files.size}#{@music_loop ? ', looped' : ''})" : ""
        list += " after a fade of #{fade} s" if fade > 0
        return $stderr.puts("[RENPY-AUDIO] play music -> #{files.join(', ')}#{list}")
      end
      c = sound_channel(channel)
      return if c.nil?
      if opts["if_changed"] && files.include?(c.playing)
        $stderr.puts "[RENPY-AUDIO] play #{channel}: already playing (if_changed)"
        return
      end
      if c.paused
        c.pause(false)
        c.halt
      end
      @voice_on = true if channel == "voice"
      c.play(files, looped, opts["volume"] || 1.0, fadein, fadeout_secs(opts))
      $stderr.puts "[RENPY-AUDIO] play #{channel} -> #{files.join(', ')}#{looped ? ' (looped)' : ''}"
    end

    # `queue` plays after what plays now, at once when idle.
    def audio_queue(channel, files, opts)
      files.each { |f| Renpy::Seen.mark("audio", Renpy::Seen.audio_name(f)) }
      if channel != "music"
        looped = opts["loop"] || (!opts["noloop"] && loops_by_default?(channel))
        c = sound_channel(channel)
        return if c.nil?
        $stderr.puts "[RENPY-AUDIO] queue #{channel} -> #{files.join(', ')}#{c.idle? ? ' (idle; playing now)' : ''}"
        return c.queue(files, looped, opts["volume"] || 1.0, opts["fadein"] || 0.0)
      end
      if @playlist.nil?
        $stderr.puts "[RENPY-AUDIO] queue music: idle; playing now"
        return audio_play(channel, files, opts)
      end
      # clear_queue is on unless given: what was queued before goes.
      @music_queue = [] unless opts["keep_queue"]
      @music_queue.concat(files)
      @queue_loop = !opts["noloop"]
      $stderr.puts "[RENPY-AUDIO] queue music -> #{files.join(', ')} (after the current track)"
    end

    def audio_stop(channel, opts)
      secs = fadeout_secs(opts)
      ms = (secs * 1000).round
      if channel == "music"
        ms > 0 && !@paused_music ? RGSS::Audio.bgm_fade(ms) : RGSS::Audio.bgm_stop
        pause_music(false)
        @playlist = nil
        @music_queue = []
        @music_wait = 0
        @music_rest = 0
      elsif channel == "voice"
        stop_voice(secs)
        @voice_next = nil
      elsif channel == "audio"
        # get_channel answers one that is idle.
        return $stderr.puts("[RENPY-AUDIO] stop audio: its sounds play out")
      else
        @channels[channel].stop(secs) if @channels.key?(channel)
      end
      $stderr.puts "[RENPY-AUDIO] stop #{channel}#{ms > 0 ? " fadeout #{ms} ms" : ''}"
    end

    def pause_music(on)
      return if @paused_music == on
      @paused_music = on
      RGSS::Audio.chan_pause(-1, on)
    end

    # pos: ms into the file to resume at (bgm_pos's unit); again: a later
    # pass of the playlist, which starts at the file's loop point.
    def start_track(i, fadein = 0, pos = 0, again = false)
      @track = i
      spec = @music_spec = Renpy.track_spec(@playlist[i])
      if spec.file.nil?
        RGSS::Audio.bgm_stop
        @music_rest = (spec.to * Renpy::TRANSITION_FPS).round
        return
      end
      @music_rest = 0
      if pos.zero?
        pos = ((again && !spec.loop_from.nil? ? spec.loop_from : spec.from) * 1000).round
        at = spec.sync.nil? ? nil : audio_pos(spec.sync)
        pos = (at * 1000).round unless at.nil?
      end
      vol = (@music_vol * spec.volume).round
      RGSS::Audio.bgm_play(@project.audio_path(spec.file), vol, 100, pos, fadein)
      @music_pos = pos
    end

    def tick_audio
      tick_ramps
      @channels.each_value { |c| c.tick }
      voice_ended if @voice_on && !@channels["voice"].busy?
      tick_music unless @playlist.nil? || @paused_music
    end

    # RGSS BGM loops on its own; bgm_pos wrapping back marks the end of a
    # track, where the queue, the next playlist entry or noloop's stop
    # takes over. A backend with no position (0) never advances.
    def tick_music
      if @music_wait > 0
        @music_wait -= 1
        start_track(0, @music_fadein) if @music_wait.zero?
        return
      end
      if @music_spec.file.nil?
        @music_rest -= 1
        return if @music_rest > 0
      else
        pos = RGSS::Audio.bgm_pos
        last = @music_pos
        @music_pos = pos
        return unless pos < last || (@music_spec.to >= 0 && pos >= @music_spec.to * 1000)
      end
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
        start_track(0, 0, 0, true)
        $stderr.puts "[RENPY-AUDIO] music: playlist loops to #{@playlist[0]}"
      elsif !@music_spec.plain?
        start_track(0, 0, 0, true)
        $stderr.puts "[RENPY-AUDIO] music: #{@playlist[0]} loops at #{@music_pos} ms"
      end
    end

    # A set_volume's delay: the channel moves to its new volume over it.
    def tick_ramps
      return if @chan_ramps.empty?
      @chan_ramps.keys.each do |channel|
        r = @chan_ramps[channel]
        r[3] += 1
        @chan_volume[channel] = r[0] + (r[1] - r[0]) * r[3] / r[2]
        if r[3] >= r[2]
          @chan_volume[channel] = r[1]
          @chan_ramps.delete(channel)
        end
        follow_music_volume if channel == "music"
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

    # rel: the speaker's own volume.
    def play_voice(file, rel)
      c = sound_channel("voice")
      return if c.nil?
      @voice_on = true
      c.play([file], false, rel, 0.0, 0.0)
      $stderr.puts "[RENPY-AUDIO] play voice -> #{file}"
      emphasize_follow
    end

    # "emphasize audio": the playing track ducks while a voice plays and
    # comes back once it ends.
    def emphasize_follow
      return if @playlist.nil? || Renpy.emphasize_gain(@store) == 1.0
      follow_music_volume
      $stderr.puts "[RENPY-AUDIO] music at #{@music_vol}#{@voice_on ? ' under the voice' : ''} (emphasize audio)"
    end

    def stop_voice(fadeout = 0.0)
      return unless @voice_on
      @channels["voice"].stop(fadeout)
      return if @channels["voice"].busy?
      @voice_on = false
      emphasize_follow
    end

    def voice_ended
      @voice_on = false
      $stderr.puts "[RENPY-AUDIO] voice ended"
      emphasize_follow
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
        play_voice(@voice_next, Renpy.character_volume(@store, tag))
        @voice_last = [@voice_next, tag]
        @voice_next = nil
      elsif @voice_on && !@voice_sustain && Renpy::Expr.truthy?(Renpy.pref(@store, "voice_sustain", false))
        $stderr.puts "[RENPY-AUDIO] voice sustained into the next line (voice sustain preference)"
      elsif @voice_on && !@voice_sustain
        stop_voice
        $stderr.puts "[RENPY-AUDIO] voice stopped at the next line"
      end
      @voice_sustain = false
    end

    # A voice action from a screen (Renpy.voice_action); VoiceReplay and
    # PlayCharacterVoice play on the voice channel at the tag's volume.
    def run_voice_action(name, args, scope)
      r = Renpy.voice_action(@store, @project.dir, name, args, scope)
      return if r.nil?
      if r[0] == :replay
        return $stderr.puts("[RENPY-AUDIO] VoiceReplay: no voice played yet") if @voice_last.nil?
        r = [:play, @voice_last[0], @voice_last[1]]
        $stderr.puts "[RENPY-AUDIO] VoiceReplay #{r[1]}"
      end
      return $stderr.puts("[RENPY-AUDIO] voice #{r[1]} muted (voice_tag #{r[2]})") if Renpy.voice_muted?(@store, r[2])
      play_voice(r[1], Renpy.character_volume(@store, r[2]))
    end

    # A renpy.music.* or renpy.sound.* line: its arguments read in scope.
    def run_audio_call(call, scope = @store)
      mod, fn, args = call
      $stderr.puts "[RENPY-AUDIO] renpy.#{mod}.#{fn}(#{args})"
      pos, kw = Renpy.call_values(args, scope)
      audio_request(mod, fn, pos, kw)
    end

    # The places of renpy.music's parameters.
    AUDIO_PARAMS = {
      "play" => %w[filenames channel loop fadeout synchro_start fadein tight if_changed relative_volume],
      "queue" => %w[filenames channel loop clear_queue fadein tight relative_volume],
      "stop" => %w[channel fadeout], "set_volume" => %w[volume delay channel], "set_pause" => %w[value channel],
      "get_pause" => %w[channel], "get_playing" => %w[channel], "is_playing" => %w[channel], "is_music" => %w[channel],
      "get_pos" => %w[channel], "get_duration" => %w[channel], "get_loop" => %w[channel], "channel_defined" => %w[channel],
      "register_channel" => %w[name mixer loop stop_on_mute tight file_prefix file_suffix]
    }.freeze
    # renpy.sound's own order.
    SOUND_PARAMS = { "play" => %w[filename channel fadeout fadein tight loop relative_volume synchro_start],
                     "queue" => %w[filename channel clear_queue fadein tight loop relative_volume] }.freeze

    public

    # The channels 0 to 7 of old games that have a name.
    NUMBERED = { "0" => "sound", "2" => "voice", "7" => "music" }.freeze

    # What the call answers.
    def audio_request(mod, fn, pos, kw)
      names = (mod == "sound" ? SOUND_PARAMS[fn] : nil) || AUDIO_PARAMS[fn]
      a = kw.dup
      pos.each_with_index { |v, i| a[names[i]] = v unless names[i].nil? }
      channel = (a["channel"] || (mod == "sound" ? "sound" : "music")).to_s
      channel = NUMBERED[channel] || channel
      case fn
      when "play", "queue"
        v = a["filenames"] || a["filename"]
        files = (v.is_a?(Array) ? v : [v]).select { |f| f.is_a?(String) }
        if files.empty?
          $stderr.puts "[RENPY-AUDIO] renpy.#{mod}.#{fn}: no file" unless v.nil?
          return nil
        end
        opts = {}
        %w[fadein fadeout].each { |k| opts[k] = a[k].to_f if a[k].is_a?(Numeric) }
        opts["volume"] = a["relative_volume"].to_f if a["relative_volume"].is_a?(Numeric)
        opts["if_changed"] = true if Renpy::Expr.truthy?(a["if_changed"])
        opts["keep_queue"] = true if a.key?("clear_queue") && !Renpy::Expr.truthy?(a["clear_queue"])
        # loop=None: the channel's default; renpy.sound's is False.
        lp = a["loop"].nil? ? mod == "music" && loops_by_default?(channel) : Renpy::Expr.truthy?(a["loop"])
        opts[lp ? "loop" : "noloop"] = true
        fn == "play" ? audio_play(channel, files, opts) : audio_queue(channel, files, opts)
        nil
      when "stop"
        audio_stop(channel, a["fadeout"].is_a?(Numeric) ? { "fadeout" => a["fadeout"].to_f } : {})
        nil
      when "set_volume" then set_channel_volume(channel, a["volume"], a["delay"])
      when "set_pause" then pause_channel(channel, Renpy::Expr.truthy?(a["value"]))
      when "register_channel"
        Renpy.register_channel(a["name"], a["mixer"], a["loop"], a["file_prefix"], a["file_suffix"])
      else audio_answer(fn, channel)
      end
    end

    private

    def audio_answer(fn, channel)
      music = channel == "music"
      c = @channels[channel]
      case fn
      when "get_pause" then music ? @paused_music : !c.nil? && c.paused
      when "is_music" then loops_by_default?(channel)
      when "channel_defined" then !Renpy.channel_info(channel).nil?
      when "get_playing" then playing_file(channel)
      when "is_playing" then !playing_file(channel).nil?
      when "get_pos" then audio_pos(channel)
      when "get_loop"
        return @playlist.nil? || !@music_loop ? nil : @playlist if music
        c.nil? ? nil : c.loops
      when "get_duration"
        f = playing_file(channel)
        f.nil? ? 0.0 : Renpy.bytes_seconds(@project.audio_bytes(Renpy.track_spec(f).file)) || 0.0
      end
    end

    def playing_file(channel)
      return @playlist.nil? ? nil : @playlist[@track] if channel == "music"
      c = @channels[channel]
      c.nil? ? nil : c.playing
    end

    # Seconds into the file on channel, nil when there is none.
    def audio_pos(channel)
      return @playlist.nil? || @music_wait > 0 ? nil : RGSS::Audio.bgm_pos / 1000.0 if channel == "music"
      c = @channels[channel]
      c.nil? ? nil : c.pos
    end

    def pause_channel(channel, on)
      if channel == "music"
        pause_music(on)
      else
        @channels[channel].pause(on) if @channels.key?(channel)
      end
      $stderr.puts "[RENPY-AUDIO] #{channel} #{on ? 'paused' : 'resumed'}"
      nil
    end

    # delay: the seconds the change takes.
    def set_channel_volume(channel, v, delay)
      unless v.is_a?(Numeric)
        $stderr.puts "[RENPY-AUDIO] set_volume #{channel}: #{Renpy::Expr.repr(v)} is not a number"
        return nil
      end
      frames = delay.is_a?(Numeric) ? (delay * Renpy::TRANSITION_FPS).round : 0
      $stderr.puts "[RENPY-AUDIO] #{channel} volume #{v}#{frames > 0 ? " over #{frames} frames" : ''}"
      @chan_ramps.delete(channel)
      if frames > 0
        @chan_ramps[channel] = [@chan_volume[channel] || 1.0, v.to_f, frames, 0]
      else
        @chan_volume[channel] = v.to_f
        follow_music_volume if channel == "music"
      end
      nil
    end

    # The channels' volumes and looping sounds for rollback and saves:
    # [volumes, [[channel, files, relative volume], ...]].
    def channel_state
      vols = @chan_volume.dup
      @chan_ramps.each { |channel, r| vols[channel] = r[1] }
      [vols, @channels.values.reject { |c| c.loops.nil? }.map { |c| [c.name, c.loops, c.rel] }]
    end

    # A sound that does not loop stops, as on Ren'Py's rollback.
    def restore_channels(state)
      return if state.nil?
      vols, loops = state
      @chan_ramps = {}
      @chan_volume = vols.dup
      follow_music_volume
      @channels.each_value { |c| c.stop(0.0) unless loops.any? { |l| l[0] == c.name && l[1] == c.loops } || (c.name == "voice" && c.idle?) }
      @voice_on = false
      loops.each do |name, files, rel|
        c = sound_channel(name)
        next if c.nil? || c.loops == files
        c.play(files, true, rel, 0.0, 0.0)
        $stderr.puts "[RENPY-AUDIO] #{name}: #{files.join(', ')} loops again"
      end
    end

    # The music channel for rollback and saves: the playlist, the track
    # playing, the loop flag, the queue after it and the ms into the track
    # (RGSS::Audio.bgm_pos; 0 where the backend has no position); nil when
    # stopped.
    def music_state
      return nil if @playlist.nil?
      { "files" => @playlist.dup, "track" => @track, "loop" => @music_loop, "queue" => @music_queue.dup,
        "queue_loop" => @queue_loop, "vol" => @music_vol, "rel" => @music_rel, "pos" => RGSS::Audio.bgm_pos }
    end

    # The same music, wherever in the track: it plays on untouched.
    def same_music?(a, b)
      return a.nil? && b.nil? if a.nil? || b.nil?
      a = a.dup
      b = b.dup
      a.delete("pos")
      b.delete("pos")
      a == b
    end

    # Puts music_state back; the track resumes at its saved position
    # (bgm_play's pos). tag names the log (ROLLBACK, RESTORE).
    def restore_music(m, tag = "ROLLBACK")
      return if same_music?(m, music_state)
      if m.nil?
        RGSS::Audio.bgm_stop
        @playlist = nil
        @music_queue = []
        @music_wait = 0
        $stderr.puts "[RENPY-#{tag}] music stopped"
        return
      end
      pause_music(false)
      @music_wait = 0
      @playlist = m["files"].dup
      @music_loop = m["loop"]
      @music_queue = m["queue"].dup
      @queue_loop = m["queue_loop"]
      @music_vol = m["vol"]
      @music_rel = m["rel"]
      track = m["track"] < @playlist.size ? m["track"] : 0
      pos = m["pos"].is_a?(Integer) && m["pos"] > 0 && track == m["track"] ? m["pos"] : 0
      start_track(track, 0, pos)
      info = "track #{track + 1}/#{@playlist.size}#{@music_loop ? ', looped' : ''}"
      info += ", at #{pos} ms" if pos > 0
      info += ", #{@music_queue.size} queued" unless @music_queue.empty?
      $stderr.puts "[RENPY-#{tag}] music #{@playlist[track]} (#{info})"
    end

    # Audio back from a rollback snapshot or a slot (Renpy.save_music_lines).
    def restore_audio(state)
      chans = state["chans"]
      restore_channels(chans.is_a?(String) ? Renpy::Expr.value(chans, @store) : chans)
      return restore_music(state["music"]) if state["live"]
      restore_music(Renpy.music_from_save(state["music"], state["mfile"], state["mqueue"]), "RESTORE")
    end
  end
end
