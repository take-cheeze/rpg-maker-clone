#!/usr/bin/env ruby
# frozen_string_literal: true

# Writes a second pair of synthetic Dante98 and Dante98 II games on top of
# dante98-sample.rb's, for scripts/dante98/tour_check.bash: events that go
# through the event commands, battles with every kind of action, and music.
# The events test what the commands did and turn one switch on for each test
# that holds; checks.txt lists what the switches stand for.
#
# Usage: ruby scripts/gen/dante98-tour.rb d1|d2 DIR

require_relative 'dante98-sample'
require_relative 'dante98-tour-music'
require_relative 'dante98-tour-d1'
require_relative 'dante98-tour-d2'

kind, dir = ARGV
files = { 'd1' => method(:d1_tour_files), 'd2' => method(:d2_tour_files) }[kind]
abort "usage: #{$PROGRAM_NAME} d1|d2 DIR" unless files && dir
write_files files.call, dir
