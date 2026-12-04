#!/usr/bin/env ruby
# frozen_string_literal: true

# PRESYM_NAMES: a Wio build has no symbol names (MRB_NO_PRESYM_NAMES, build_config.rb). A symbol it prints is its
# number N in the build's presym list, spelled in the shape of its kind (3rd/mruby src/symbol.c): S__N, s__N, @s__N,
# @@s__N, $s__N, s__N=, s__N?, s__N!, op__N. This puts the names back in a log or an error message.
#
# Usage: ruby scripts/wio/presym_names.rb PRESYM_LIST [FILE...]
#   PRESYM_LIST is the build's list, BUILD_DIR/wio/presym (scripts/wio/build.bash's BUILD_DIR, default build-wio).
#   FILE... (or standard input) is rewritten to standard output.
#
#        ruby scripts/wio/presym_names.rb --encode PRESYM_LIST TEXT...
#   prints each TEXT with its class paths (RPG2k::Scene::Title) in the firmware's spelling (S__N::S__M), one a line:
#   what a check waiting for a class name in the serial log looks for.

PLACEHOLDER = /(?:@@|@|\$)?(?:[sS]|op)__(\d+)[=?!]?/
CLASS_PATH = /\b[A-Z]\w*(?:::[A-Z]\w*)+\b/

encode = ARGV.first == '--encode' && ARGV.shift
list = ARGV.shift or abort 'usage: presym_names.rb [--encode] PRESYM_LIST [FILE... | TEXT...]'
names = File.readlines(list, chomp: true)
if encode
  ids = names.each_with_index.to_h { |name, i| [name, i + 1] }
  ARGV.each do |text|
    puts(text.gsub(CLASS_PATH) { |path| path.split('::').map { |c| ids[c] ? "S__#{ids[c]}" : c }.join('::') })
  end
else
  ARGF.each_line do |line|
    $stdout.write(line.gsub(PLACEHOLDER) { |text| names[Regexp.last_match(1).to_i - 1] || text })
  end
end
