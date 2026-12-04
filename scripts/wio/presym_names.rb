#!/usr/bin/env ruby
# frozen_string_literal: true

# PRESYM_NAMES: a Wio build has no symbol names (MRB_NO_PRESYM_NAMES, build_config.rb). A symbol it prints is its
# number N in the build's presym list, spelled in the shape of its kind (3rd/mruby src/symbol.c): S__N, s__N, @s__N,
# @@s__N, $s__N, s__N=, s__N?, s__N!, op__N. This puts the names back in a log or an error message.
#
# Usage: ruby scripts/wio/presym_names.rb PRESYM_LIST [FILE...]
#   PRESYM_LIST is the build's list, BUILD_DIR/wio/presym (scripts/wio/build.bash's BUILD_DIR, default build-wio).
#   FILE... (or standard input) is rewritten to standard output.

PLACEHOLDER = /(?:@@|@|\$)?(?:[sS]|op)__(\d+)[=?!]?/

list = ARGV.shift or abort 'usage: presym_names.rb PRESYM_LIST [FILE...]'
names = File.readlines(list, chomp: true)
ARGF.each_line do |line|
  $stdout.write(line.gsub(PLACEHOLDER) { |text| names[Regexp.last_match(1).to_i - 1] || text })
end
