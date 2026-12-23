#!/usr/bin/env ruby
# frozen_string_literal: true

# Checks the save scripts/dante98/tour_check.bash made in a
# scripts/gen/dante98-tour.rb game. Each check of its events that held has
# turned a switch on, in the order of the game's checks.txt; one that starts
# with "never" has to have left its switch off.
# Usage: ruby scripts/dante98/tour_check.rb d1|d2 GAME_DIR

FIRST_CHECK = 100

# The switches of a save, from 3rd/opendt/docs/cleanroom/spec/10 and 20.
SWITCHES = {
  'd1' => ->(dir) { File.binread(File.join(dir, 'SAVEDATA.1'))[0x84, 25].unpack1('B*').chars.map { |bit| bit == '1' } },
  'd2' => ->(dir) { File.binread(File.join(dir, 'SAVE1.DAT'))[0x870..].bytes.map { |byte| byte == 1 } }
}.freeze

kind, dir = ARGV
switches = SWITCHES.fetch(kind).call(dir)
checks = File.readlines(File.join(dir, 'checks.txt'), chomp: true)
failed = checks.each_with_index.reject { |label, i| switches.fetch(FIRST_CHECK + i) != label.start_with?('never') }
abort "#{failed.size} of #{checks.size} checks failed: #{failed.map(&:first).join(', ')}" if failed.any?
puts "#{checks.size} checks held"
