# Sound channels other than music, each on a slot of RGSS::Audio's own, and
# the audio files' names and "<from 1 to 2 loop 1.5>" specs.
module Renpy
  AUDIO_EXTS = %w[.wav .mp2 .mp3 .ogg .opus .flac].freeze
  # Ren'Py's own channels: name => [mixer, loops by default].
  CHANNELS = { "music" => ["music", true], "sound" => ["sfx", false], "voice" => ["voice", false],
               "audio" => ["sfx", false], "movie" => ["music", false] }.freeze

  # A file name's leading spec read: seconds, to -1 for the end; loop_from is
  # where later passes start (nil: at from); file nil is a silence.
  TrackSpec = Struct.new(:file, :from, :to, :loop_from, :volume, :sync) do
    # What a repeating backend channel plays unaided.
    def plain?
      !file.nil? && from == 0.0 && to < 0 && (loop_from.nil? || loop_from == 0.0)
    end
  end

  def self.track_spec(name)
    m = name.match(/\A<([^>]*)>(.*)\z/m)
    spec = TrackSpec.new(m.nil? ? name : m[2], 0.0, -1.0, nil, 1.0, nil)
    return spec if m.nil?
    words = m[1].split
    until words.empty?
      w = words.shift
      v = words.shift
      if v.nil? || (w != "sync" && !v.match?(/\A-?(\d+\.?\d*|\.\d+)\z/))
        $stderr.puts "[RENPY-AUDIO] #{name}: #{w} needs a #{w == 'sync' ? 'channel' : 'number'}"
        next
      end
      case w
      when "from" then spec.from = v.to_f
      when "to" then spec.to = v.to_f
      when "loop" then spec.loop_from = v.to_f
      when "volume" then spec.volume = v.to_f
      when "sync" then spec.sync = v
      when "silence"
        spec.file = nil
        spec.to = v.to_f
      else $stderr.puts "[RENPY-AUDIO] #{name}: unknown #{w}"
      end
    end
    spec
  end

  # renpy.music.register_channel's: [mixer, loop, file prefix, file suffix].
  def self.registered_channels
    @registered_channels ||= {}
  end

  def self.register_channel(name, mixer, loop, prefix, suffix)
    unless name.is_a?(String)
      $stderr.puts "[RENPY-AUDIO] register_channel: name #{Expr.repr(name)} is not a string; ignored"
      return
    end
    registered_channels[name] = [mixer.is_a?(String) ? mixer : "sfx", Expr.truthy?(loop), prefix.to_s, suffix.to_s]
    $stderr.puts "[RENPY-AUDIO] channel #{name} on mixer #{registered_channels[name][0]} registered"
  end

  # [mixer, loops by default, file prefix, file suffix] of a channel, nil
  # for one Ren'Py does not know.
  def self.channel_info(name)
    return registered_channels[name] if registered_channels.key?(name)
    # 0 to 7, for games from before channels had names.
    return ["sfx", false, "", ""] if name.match?(/\A[0-7]\z/)
    CHANNELS.key?(name) ? CHANNELS[name] + ["", ""] : nil
  end

  # The game's archives for RGSS::Audio, which looks a file up on disk.
  class ArchivedSounds
    def initialize(project)
      @project = project
    end

    def read(name)
      return nil unless name.start_with?("game/")
      @project.archives.each_value { |a| return a.read(name) if a.exist?(name) }
      nil
    end
  end

  # Ren'Py's audio namespace: game/audio's files by lower-case base name.
  def self.scan_audio(project)
    out = {}
    PyLib.game_files(project).each do |f|
      next unless f.start_with?("audio/")
      base = File.basename(f)
      ext = File.extname(base)
      next unless AUDIO_EXTS.include?(ext.downcase)
      name = base[0, base.size - ext.size].downcase
      out[name] = f unless out.key?(name)
    end
    out
  end
end

class RenpyVN
  # One sound at a time, with a queue and the files that loop once it is
  # empty. gain: the 0..1 the scene's mixers and preferences leave.
  class SoundChannel
    attr_reader :name, :playing, :loops, :rel, :paused

    def initialize(project, name, slot, gain)
      @project = project
      @name = name
      @slot = slot
      @gain = gain
      @queue = []
      @loops = nil
      @playing = nil
      @rel = 1.0
      @paused = false
      # The envelope of a fade, its change a frame, and what is sent now.
      @env = 1.0
      @env_step = 0.0
      @fadein = 0.0
      @level = nil
      @rest = 0
      @last_pos = 0
      @repeating = false
      @heard = false
    end

    def idle?
      @playing.nil?
    end

    def busy?
      !@playing.nil? || !@queue.empty?
    end

    def fading_out?
      @env_step < 0
    end

    # fadein, fadeout: seconds; fadeout is what is playing now's.
    def play(files, loop, rel, fadein, fadeout)
      enqueue(files, loop, rel, fadein)
      return if fade_out(fadeout)
      next_file
    end

    # After what plays now; that one no longer repeats.
    def enqueue(files, loop, rel, fadein = 0.0)
      @queue = files.map { |f| [f, false] }
      @loops = loop ? files : nil
      @rel_next = rel
      @fadein = fadein
    end

    def queue(files, loop, rel, fadein)
      enqueue(files, loop, rel, fadein)
      next_file if idle?
    end

    def stop(fadeout)
      @queue = []
      @loops = nil
      halt unless fade_out(fadeout)
    end

    def fade_out(secs)
      return false if idle? || secs <= 0 || @paused
      @env_step = -@env / [(secs * Renpy::TRANSITION_FPS).round, 1].max
      true
    end

    def halt
      RGSS::Audio.chan_stop(@slot) unless @playing.nil?
      @playing = nil
      @env = 1.0
      @env_step = 0.0
      @rest = 0
    end

    def pause(on)
      @paused = on
      RGSS::Audio.chan_pause(@slot, on)
    end

    # Seconds into the file, nil when idle.
    def pos
      return nil if @playing.nil? || @spec.nil? || @spec.file.nil?
      at = RGSS::Audio.chan_pos(@slot)
      at < 0 ? nil : @start + at / 1000.0
    end

    def next_file
      halt
      tried = 0
      while @playing.nil?
        if @queue.empty?
          return if @loops.nil? || tried > @loops.size
          @queue = @loops.map { |f| [f, true] }
        end
        tried += 1
        file, again = @queue.shift
        start(file, again)
      end
    end

    def start(file, again)
      @spec = Renpy.track_spec(file)
      @rel = @rel_next || 1.0
      @start = again && !@spec.loop_from.nil? ? @spec.loop_from : @spec.from
      if @spec.file.nil?
        @playing = file
        @rest = (@spec.to * Renpy::TRANSITION_FPS).round
        return
      end
      @env = @fadein > 0 ? 0.0 : 1.0
      @env_step = @fadein > 0 ? 1.0 / [(@fadein * Renpy::TRANSITION_FPS).round, 1].max : 0.0
      @fadein = 0.0
      @level = level
      # The same part over and over repeats without a gap in the backend.
      @repeating = @queue.empty? && @loops == [file] && (@spec.loop_from.nil? || @spec.loop_from == @start)
      @last_pos = 0
      @heard = false
      return unless RGSS::Audio.chan_play(@slot, @project.audio_path(@spec.file, @name), @level, @repeating,
                                          (@start * 1000).round, @spec.to < 0 ? 0 : (@spec.to * 1000).round)
      @playing = file
    end

    def level
      (@env * @rel * @spec.volume * @gain.call(@name) * 100).round
    end

    # Called once a frame.
    def tick
      return if @playing.nil? || @paused
      if @spec.file.nil?
        @rest -= 1
        next_file if @rest <= 0 || fading_out?
        return
      end
      if @env_step != 0
        @env += @env_step
        return next_file if @env_step < 0 && @env <= 0.0001
        if @env >= 1.0
          @env = 1.0
          @env_step = 0.0
        end
      end
      v = level
      if v != @level
        @level = v
        RGSS::Audio.chan_volume(@slot, v)
      end
      at = RGSS::Audio.chan_pos(@slot)
      # A file the backend cannot play would start again every frame.
      @loops = nil if at < 0 && !@heard
      @heard = true if at >= 0
      # A repeating file ends its pass when others were queued behind it.
      next_file if at < 0 || (@repeating && @loops != [@playing] && at < @last_pos)
      @last_pos = at
    end
  end
end
