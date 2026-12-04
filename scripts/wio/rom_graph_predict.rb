# frozen_string_literal: true

# ROM_GRAPH_PREDICT: how much of a dumped ROM class graph bc2cpp's static class model (ClassWorld, from the mrblib
# sources alone) already states: the named classes, their ancestor chains, and what only the boot (C code) adds.
# The dump stays the authority (rom_graph.bash probe); this measures the gap to building the graph without a boot.
#
#   ruby scripts/wio/rom_graph_predict.rb BUILD_DIR [GRAPH.c]    (BUILD_DIR as scripts/wio/build.bash leaves it)
#
# Needs Prism (the nix `bc2cpp` shell).
root = File.expand_path('../..', __dir__)
$LOAD_PATH.unshift File.join(root, 'tools/bc2cpp')
require 'prism'
require 'class_world'

build = ARGV[0] or abort 'usage: rom_graph_predict.rb BUILD_DIR [GRAPH.c]'
build = File.expand_path(build)
graph_file = ARGV[1] || File.join(build, 'rom_graph.c')
gem_list = File.join(build, 'wio/mrbgems/active_gems.txt')
[graph_file, gem_list].each { |f| File.file?(f) or abort "rom_graph_predict: no #{f}" }

# The mrblib sources the wio boot loads: the core's, then each active gem's, with the wio-stripped copy of a file
# where world_strip.rb wrote one.
groups = [Dir["#{root}/3rd/mruby/mrblib/*.rb"].sort]
File.readlines(gem_list, chomp: true).each do |gem|
  dir = ['', '3rd/mruby/mrbgems/', '3rd/', 'app/wio/', 'host-libs/'].map { |p| "#{root}/#{p}#{gem}" }
                                                                    .find { |d| File.directory?(d) }
  abort "rom_graph_predict: no source directory for gem #{gem}" unless dir
  stripped = "#{build}/wio/wio_world_strip/#{gem}"
  rel = Dir.glob('mrblib/**/*.rb', base: dir)
  rel |= Dir.glob('mrblib/**/*.rb', base: stripped) if File.directory?(stripped)
  files = rel.sort.map { |r| File.file?("#{stripped}/#{r}") ? "#{stripped}/#{r}" : "#{dir}/#{r}" }
  groups << files unless files.empty?
end
world = ClassWorld.build_files(groups)

# A dumped class: "  /* INDEX KEY mt:... */" then "  { c, tt, ..., super },".
graph = File.read(graph_file)
ROW = %r{^  /\* (\d+) (\S+) mt:[^\n]*\*/\n  \{ (R\(\d+\)|NULL), (MRB_TT_\w+), \d+, \d+, 0x\h+, .*, (R\(\d+\)|NULL) \},$}
rows = graph.scan(ROW).to_h do |index, key, klass, tt, sup|
  [index.to_i, { key: key, klass: klass[/\d+/]&.to_i, tt: tt, sup: sup[/\d+/]&.to_i }]
end
abort "rom_graph_predict: #{graph_file} has no class rows" if rows.empty?

# An include wrapper (iclass) stands for the module it wraps.
chain = lambda do |i|
  out = []
  while i
    row = rows.fetch(i)
    out << (row[:tt] == 'MRB_TT_ICLASS' ? rows.fetch(row[:klass])[:key] : row[:key])
    i = row[:sup]
  end
  out
end

iclasses, others = rows.partition { |_, r| r[:tt] == 'MRB_TT_ICLASS' }
sclasses, named = others.partition { |_, r| r[:key].start_with?('#<') }
named = named.to_h
known, unknown = named.partition { |_, r| world.classes.key?(r[:key]) }

memo = {}
same = 0
differ = []
known.each do |i, r|
  want = chain.call(i)
  got = ClassWorld.ancestors(r[:key], world.classes, memo)&.map(&:to_s)
  got == want ? same += 1 : differ << [r[:key], got, want]
end

kinds = Hash.new(0)
graph.scan(/^static const struct \{ mrb_value v\[\d+\]; mrb_sym k\[\d+\]; \} ivd_\d+ = \{\{\n(.*?)\n\}, \{\n(.*?)\n\}\};/m) do |values, keys|
  values.lines.zip(keys.lines).each do |value, key|
    next if key.match?(/__classname__|__outer__|__attached__/)

    kinds[value[/MRB_ROM_([A-Z]+)/, 1]] += 1
  end
end

puts "graph: #{rows.size} objects: #{named.size} named classes and modules, #{sclasses.size} singleton classes, " \
     "#{iclasses.size} include wrappers"
puts "named, stated by the mrblib sources: #{known.size} of #{named.size}"
puts "  ancestor chain identical: #{same} of #{known.size}"
differ.each { |name, got, want| puts "  differs: #{name}: model #{got ? got.join(' < ') : 'unknown'} | boot #{want.join(' < ')}" }
puts "named, only the boot defines (C code or generated): #{unknown.size}"
unknown.map { |_, r| r[:key] }.sort.each_slice(8) { |s| puts "  #{s.join(' ')}" }
missing = world.classes.keys.map(&:to_s) - named.values.map { |r| r[:key] }
puts "in the sources but not in the graph (the wio build leaves some mrblib files out): #{missing.size}#{" (#{missing.sort.join(' ')})" unless missing.empty?}"
puts "constant and instance variable entries in the graph (class names and outer links aside): " \
     "#{kinds.sort.map { |k, n| "#{k.downcase} #{n}" }.join(', ')}; left to the boot: #{graph.scan('boot sets ').size}"
