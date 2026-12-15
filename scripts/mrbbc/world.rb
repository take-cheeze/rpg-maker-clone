# frozen_string_literal: true

# The Ruby sources of the RPG2000/2003 closed world, in the order the engine's build lowers them: sorted by path, as
# every consumer of the world must agree on one order (a reopening file follows the file it reopens).

# mruby-lcf's mrblib with LCF::Schema as the ROM handles (mrblib_rom/schema.rb; mruby-lcf/mrbgem.rake links the tables).
def lcf_mrblib_srcs(root)
  rom = "#{root}/mruby-lcf/mrblib_rom/schema.rb"
  Dir["#{root}/mruby-lcf/mrblib/*.rb"].map { |path| path.end_with?('/schema.rb') ? rom : path }
end

# map_tts.rb is replaced by its no-op stand-in: RGSS::Tts has no backend in a world lowered for the embedded targets,
# and the desktop's one is native.
def closed_world_mrblib_srcs(root)
  rpg2k = Dir["#{root}/mruby-rpg2k/mrblib/**/*.rb"].reject { |path| path.end_with?('/scene/map_tts.rb') }
  rpg2k << "#{root}/mruby-rpg2k/mrblib_limited/map_tts_off.rb"
  (rpg2k + lcf_mrblib_srcs(root) + Dir["#{root}/mruby-rgss/mrblib/*.rb"]).sort.map { |path| File.expand_path(path) }
end

# mruby-rgss's native sources of the closed world; tts_off.cxx stands in for the TTS backend (tts.cxx), which a build with
# one swaps back in.
def closed_world_rgss_native_srcs(root)
  Dir["#{root}/mruby-rgss/src/*.cxx"].reject { |path| path.end_with?('/tts.cxx') }.sort
end

# A C string literal's text, as the source spells it (a native method's name).
def unescape_c_string(s)
  s.gsub(/\\x([0-9a-fA-F]{2})/) { [Regexp.last_match(1)].pack('H2') }
   .gsub('\\\\', '\\').gsub('\\"', '"').gsub('\\n', "\n").gsub('\\t', "\t")
end
