#!/usr/bin/env ruby
# frozen_string_literal: true

# Chooses app/wio/mrbbc_hot.txt: the compiled Ruby functions of the Wio mrbbc firmware that stay in internal flash
# (QSPI_XIP), the most profile samples per byte first until BUDGET bytes of the Wio world's code. The firmware cannot
# be profiled in Renode yet, so the samples are the desktop mrbbc build's (cmake -DRPGMAKER_MRBBC=ON); the two worlds
# number their functions differently, so they are matched by Ruby name (scripts/wio/mrbbc_names.rb).
#
#   perf record -o P.perf ./rpg_maker_clone --test_play --rpg2k_new_game --game_dir=GAME    # one or more runs
#   perf report -i P.perf --no-children --sort symbol --stdio > P.txt
#   NM=arm-none-eabi-nm ruby scripts/wio/mrbbc_hot.rb DESKTOP_WORLD.ir WIO_WORLD.ir WIO_WORLD.o BUDGET P.txt... \
#     > app/wio/mrbbc_hot.txt
# (the worlds' IR and objects: BUILD/mrbbc/work/world.ir for the desktop, BUILD/mrbbc/world.{ir,o} for scripts/wio/build.bash)
require_relative 'mrbbc_names'

abort 'usage: mrbbc_hot.rb DESKTOP_WORLD.ir WIO_WORLD.ir WIO_WORLD.o BUDGET PERF_REPORT...' if ARGV.size < 5
desk_ir, wio_ir, wio_o, budget, *reports = ARGV
desk = MrbbcNames.names(File.foreach(desk_ir))
wio = MrbbcNames.names(File.foreach(wio_ir)).invert
size = IO.popen([ENV.fetch('NM', 'arm-none-eabi-nm'), '-S', wio_o], &:readlines).filter_map do |l|
  _, sz, type, sym = l.split
  [sym, sz.to_i(16)] if sym && type.match?(/\A[tT]\z/)
end.to_h

share = Hash.new(0.0)
reports.each do |path|
  File.foreach(path) do |l|
    m = l.match(/\A\s*([\d.]+)%\s+(?:\S+\s+)?\[\.\]\s+(mrb_[mb]\d+)\b/)
    share[desk[m[2]]] += m[1].to_f / reports.size if m && desk[m[2]]
  end
end
rows = share.filter_map { |name, s| (f = wio[name]) && size[f] && [name, s, size[f]] }
rows.sort_by! { |name, s, sz| [-s / sz, name] }
total = share.values.sum
used = 0
kept = rows.take_while { |_, _, sz| (used += sz) <= budget.to_i }
covered = kept.sum { |_, s, _| s }
puts '# The compiled Ruby functions of the Wio mrbbc firmware that stay in internal flash (QSPI_XIP): the most desktop'
puts '# profile samples per byte first. Chosen by scripts/wio/mrbbc_hot.rb, which says how; one Ruby name a line.'
puts format('# %d functions, %d bytes, %.0f%% of the compiled Ruby\'s samples.', kept.size, kept.sum { |r| r[2] },
            total.positive? ? 100 * covered / total : 0)
kept.map(&:first).sort.each { |n| puts n }
