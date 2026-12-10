#!/usr/bin/env ruby
# encoding: UTF-8
#
# Line-coverage report for the engine's Ruby sources (`mruby-*/mrblib/**.rb`).
#
# Almost all of the runtime is Ruby -- the LCF/RGSS data layers, the RPG2000
# game logic and its scenes, the MV/MZ core -- and it is exercised by the
# `scripts/**/*_check.rb` harnesses, which load those sources under CRuby. This runs every one of those harnesses with CRuby's `Coverage`
# stdlib switched on (scripts/coverage/hook.rb, injected through RUBYOPT),
# merges the per-process results and reports which lines the checks reached:
#
#   - a per-gem and per-file summary on stdout,
#   - `coverage/lcov.info`, the standard interchange format (feed it to
#     `genhtml` for an HTML report, or to a coverage service),
#   - `coverage/coverage.json`, the same numbers for scripting,
#   - a Markdown table in the job summary when $GITHUB_STEP_SUMMARY is set.
#
# What it does *not* measure: the mruby-side `rake test` suites and the native
# smoke tests both run inside the built binary, where the CRuby stdlib does not
# exist, so the lines only they reach count as uncovered here. The number is a
# floor on how much of the engine is tested, not a ceiling -- read it as "this
# much is covered by the host-side checks".
#
# Usage: ruby scripts/coverage/report.rb [options]
#
#   --jobs N            run N checks concurrently (default: processor count)
#   --output DIR        write the reports here (default: coverage/)
#   --only PATTERN      only run checks whose name matches PATTERN (substring)
#   --min-line-rate PCT exit non-zero when total line coverage is below PCT
#   --per-file          list every file, not just the least covered ones
#   --require-needs     a check whose test bed is missing fails instead of being skipped (CI)
#   --list              list the checks and exit
#   --help

require 'coverage'
require 'etc'
require 'fileutils'
require 'json'
require 'set'
require 'tmpdir'

ROOT = File.expand_path('../..', __dir__)
HOOK = File.join(__dir__, 'hook.rb')

require_relative 'test_bed'

# The sources the report is about: the pure-Ruby engine libraries. The
# harnesses under scripts/ are the tests, not the subject, so they are left
# out; `src/**.cxx` is a different language and a different tool.
SOURCE_GLOBS = ['mruby-*/mrblib/**/*.rb'].freeze

# The host-side checks. The `ruby-checks` job in .github/workflows/build.yml runs
# each of them exactly once, here, under Coverage (it has no separate plain run),
# plus the one CRuby check CTest owns (error_report_check, which covers
# mruby-rgss/mrblib/error_report.rb). A check that needs a downloaded test bed says
# so with `needs:`; without the data it is reported as skipped instead of failing
# the run, the same way the harnesses themselves skip, unless --require-needs is
# given (CI passes it, so a missing test bed still fails the job).
CHECKS = [
  { name: 'bc2cpp-class-arg-types', command: %w[scripts/bc2cpp/class_arg_types_check.rb] },
  { name: 'ci-check-registry', command: %w[scripts/ci/check_registry_check.rb] },
  { name: 'bc2cpp-native-api-lists', command: %w[scripts/bc2cpp/native_api_lists_parity_check.rb] },
  { name: 'bc2cpp-class-hierarchy', command: %w[scripts/bc2cpp/class_hierarchy_check.rb] },
  { name: 'bc2cpp-conversion-returns', command: %w[scripts/bc2cpp/conversion_returns_check.rb] },
  { name: 'bc2cpp-param-trace-return', command: %w[scripts/bc2cpp/param_trace_return_check.rb] },
  { name: 'bc2cpp-param-trace-elements', command: %w[scripts/bc2cpp/param_trace_elements_check.rb] },
  { name: 'bc2cpp-predicate-returns', command: %w[scripts/bc2cpp/predicate_returns_check.rb] },
  { name: 'bc2cpp-recv-trace', command: %w[scripts/bc2cpp/recv_trace_check.rb] },
  { name: 'bc2cpp-trace-types', command: %w[scripts/bc2cpp/trace_types_check.rb] },
  { name: 'bc2cpp-ir-trace-evidence', command: %w[scripts/bc2cpp/ir_trace_evidence_check.rb] },
  { name: 'bc2cpp-rbs-suggestion-trace', command: %w[scripts/bc2cpp/rbs_suggestion_trace_check.rb] },
  { name: 'bc2cpp-core-ruby-query', command: %w[scripts/bc2cpp/core_ruby_query_check.rb] },
  { name: 'bc2cpp-type-check-run', command: %w[scripts/bc2cpp-rpg/type_check_run_check.rb] },
  { name: 'bc2cpp-block-yield-types', command: %w[scripts/bc2cpp-rpg/block_yield_types_check.rb] },
  { name: 'bc2cpp-type-check-provenance', command: %w[scripts/bc2cpp/type_check_provenance_check.rb] },
  { name: 'bc2cpp-ir-context-results', command: %w[scripts/bc2cpp/ir_context_results_check.rb] },
  { name: 'bc2cpp-ir-blocks', command: %w[scripts/bc2cpp/ir_blocks_check.rb] },
  { name: 'bc2cpp-ir-facts', command: %w[scripts/bc2cpp/ir_facts_check.rb] },
  { name: 'bc2cpp-typed-argc', command: %w[scripts/bc2cpp/typed_argc_check.rb] },
  { name: 'bc2cpp-name-strings', command: %w[scripts/bc2cpp/name_strings_check.rb] },
  { name: 'bc2cpp-audit-pins', command: %w[scripts/bc2cpp/audit_pins_check.rb] },
  { name: 'bc2cpp-typed-immediates', command: %w[scripts/bc2cpp/typed_immediates_check.rb] },
  { name: 'bc2cpp-ir-binary-operands', command: %w[scripts/bc2cpp/ir_binary_operands_check.rb] },
  { name: 'bc2cpp-rbs-mixin-contracts', command: %w[scripts/bc2cpp-rpg/rbs_mixin_contracts_check.rb] },
  { name: 'bc2cpp-self-call-override-contracts', command: %w[scripts/bc2cpp-rpg/self_call_override_contracts_check.rb] },
  { name: 'bc2cpp-explicit-receiver-override-contracts', command: %w[scripts/bc2cpp/explicit_receiver_override_contracts_check.rb] },
  { name: 'bc2cpp-module-includer-bound', command: %w[scripts/bc2cpp/module_includer_bound_check.rb] },
  { name: 'bc2cpp-numeric-roots-reaching', command: %w[scripts/bc2cpp/numeric_roots_reaching_check.rb] },
  { name: 'bc2cpp-game-variables-receiver', command: %w[scripts/bc2cpp/game_variables_receiver_check.rb] },
  { name: 'bc2cpp-ir-block-protocols', command: %w[scripts/bc2cpp/ir_block_protocols_check.rb] },
  { name: 'bc2cpp-ir-arguments', command: %w[scripts/bc2cpp/ir_argument_types_check.rb] },
  { name: 'bc2cpp-ir-ivars', command: %w[scripts/bc2cpp/ir_ivar_types_check.rb] },
  { name: 'bc2cpp-ivar-candidates', command: %w[scripts/bc2cpp/ivar_candidates_check.rb] },
  # Needs MRBC (SKIPs without it, so it adds no lines here until the bc2cpp job sets it).
  { name: 'bc2cpp-immediate-ivars', command: %w[scripts/bc2cpp/immediate_ivars_check.rb] },
  # Needs MRBC (SKIPs without it, so it adds no lines here until the bc2cpp job sets it).
  { name: 'bc2cpp-array-literal-block', command: %w[scripts/bc2cpp/array_literal_block_check.rb] },
  # Needs MRBC (and a full-core libmruby for its behaviour half); SKIPs without them.
  { name: 'bc2cpp-send-arg-facts', command: %w[scripts/bc2cpp/send_arg_facts_check.rb] },
  # Needs MRBC and a full-core libmruby (SKIPs without them, so it adds no lines here until the bc2cpp job sets them).
  { name: 'bc2cpp-placement-harness', command: %w[scripts/bc2cpp/placement_harness_check.rb] },
  { name: 'bc2cpp-class-bodies', command: %w[scripts/bc2cpp/class_bodies_check.rb] },
  { name: 'bc2cpp-const-site-cache', command: %w[scripts/bc2cpp/const_site_cache_check.rb] },
  { name: 'bc2cpp-ir-soundness-classes', command: %w[scripts/bc2cpp/ir_soundness_classes_check.rb] },
  # Needs MRBC (SKIPs without it, so it adds no lines here until the bc2cpp job sets it).
  { name: 'bc2cpp-ir-join-soundness', command: %w[scripts/bc2cpp/ir_join_soundness_check.rb] },
  { name: 'bc2cpp-dispatch-ir-trace', command: %w[scripts/bc2cpp/dispatch_ir_trace_check.rb] },
  { name: 'lcf-testbed',        command: %w[scripts/lcf/testbed_check.rb] },
  { name: 'lcf-bracket-access', command: %w[scripts/lcf/bracket_access_check.rb] },
  { name: 'rpg2k-command-soak', command: %w[scripts/rpg2k/command_soak.rb],
    needs: :rpg2k_game },
  { name: 'rpgxp-testbed',      command: %w[scripts/rpgxp/testbed_check.rb] },
  { name: 'rpgxp-script-host',  command: %w[scripts/rpgxp/script_host_check.rb] },
  { name: 'rpgvx-testbed',      command: %w[scripts/rpgvx/testbed_check.rb] },
  { name: 'mv-testbed',         command: %w[scripts/mv/testbed_check.rb data/mv-sample] },
  { name: 'mz-testbed',         command: %w[scripts/mz/testbed_check.rb data/mz-sample] },
  { name: 'renpy-testbed',      command: %w[scripts/renpy/testbed_check.rb data/renpy-sample] },
  { name: 'rpg2k-logic',        command: %w[scripts/rpg2k/logic_check.rb] },
  { name: 'rpg2k-scene',        command: %w[scripts/rpg2k/scene_check.rb] },
  { name: 'rpg2k-render',       command: %w[scripts/rpg2k/render_check.rb] },
  { name: 'rpg2k-nofloat',      command: %w[scripts/rpg2k/nofloat_wiring_check.rb] },
  { name: 'rpg2k-nofloat-tint', command: %w[scripts/rpg2k/lsd_nofloat_tint_check.rb] },
  { name: 'rpg2k-double-lint',  command: %w[scripts/rpg2k/double_field_lint.rb] },
  # A tenth of the sweep: its Ruby loop runs about 7x slower under Coverage, and the RPG2k game-logic step runs it whole.
  { name: 'rpg2k-exp-curve',    command: %w[scripts/rpg2k/exp_curve_check.rb --basic-step 10] },
  { name: 'wio-strip-scripts',  command: %w[scripts/wio/strip_scripts_check.rb] },
  { name: 'wio-dropped-gems',   command: %w[scripts/wio/dropped_gems_check.rb] },
  { name: 'wio-debug-scenes',   command: %w[scripts/wio/debug_scenes_check.rb] },
  { name: 'wio-qspi-xip-hot',   command: %w[scripts/wio/qspi_xip_hot_check.rb] },
  { name: 'wio-mrbbc-names',    command: %w[scripts/wio/mrbbc_names_check.rb] },
  { name: 'rpg2k-testbed-logic', command: %w[scripts/rpg2k/testbed_logic_check.rb] },
  # Spawns the exporter as a child process; the coverage hook rides RUBYOPT
  # into it, so Game::ChipsetLayout/ChipSet and the LCF readers it drives are
  # measured here like any other check.
  { name: 'nano7-map-export',   command: %w[scripts/export_nano7_map_check.rb],
    needs: :rpg2k_game },
  { name: 'error-report',       command: %w[scripts/error_report_check.rb] },
  { name: 'impossible-as-error', command: %w[scripts/impossible_as_error_check.rb] },
  # bc2cpp's hand-built-irep half only (no mrbc under the reporter): it reaches
  # no mrblib line, listed so the CHECKS list keeps mirroring `ruby-checks`.
  { name: 'bc2cpp-fallback-bodies', command: %w[scripts/bc2cpp-rpg/fallback_bodies_check.rb] },
  # Its hand-built-irep half (the compiled half needs mrbc, bc2cpp-build in build.yml): no mrblib lines.
  { name: 'bc2cpp-loop-element-writes', command: %w[scripts/bc2cpp/loop_element_writes_check.rb] },
  { name: 'bc2cpp-struct-receiver', command: %w[scripts/bc2cpp/struct_receiver_check.rb] },
  # Its codegen and behaviour halves need mrbc and a full-core libmruby (the bc2cpp-build job); no mrblib lines.
  { name: 'bc2cpp-skipped-direct-call', command: %w[scripts/bc2cpp/skipped_direct_call_check.rb] },
  { name: 'bc2cpp-receiver-origin-join', command: %w[scripts/bc2cpp/receiver_origin_join_check.rb] },
  { name: 'bc2cpp-upvar-walks', command: %w[scripts/bc2cpp/upvar_walks_check.rb] },
  { name: 'bc2cpp-irep-tree', command: %w[scripts/bc2cpp/irep_tree_check.rb] },
  # CI helpers (compiler launcher, mutant pool, timing wrapper): no mrblib lines, listed to mirror `ruby-checks`.
  { name: 'ci-helpers', command: %w[scripts/ci/helpers_check.rb] },
  { name: 'ci-dynamic-names-report', command: %w[scripts/ci/dynamic_names_report_check.rb] },
  # The maix-smoke boot-marker matcher's self-test: no mrblib lines, listed to mirror `ruby-checks`.
  { name: 'maix-boot-marker', command: %w[scripts/maix/boot_marker_check.rb] },
  # The serial uploaders' framing, against fake boards on a pty: no mrblib lines, listed to mirror `ruby-checks`.
  { name: 'serial-upload-protocol', command: %w[scripts/serial/upload_protocol_check.rb] },
  # The generator's scan cache: no mrblib lines, listed to mirror `ruby-checks`.
  { name: 'bc2cpp-scan-cache', command: %w[scripts/bc2cpp/scan_cache_check.rb] },
  # The candidate-promotion step (tools/bc2cpp/promote_candidates.rb): no mrblib lines, listed to mirror `ruby-checks`.
  { name: 'bc2cpp-promote-candidates', command: %w[scripts/bc2cpp/promote_candidates_check.rb] },
  { name: 'bc2cpp-native-registration', command: %w[scripts/bc2cpp/native_registration_check.rb] },
  { name: 'bc2cpp-native-results', command: %w[scripts/bc2cpp/native_results_check.rb] },
  { name: 'bc2cpp-native-arity', command: %w[scripts/bc2cpp/native_arity_check.rb] },
  { name: 'bc2cpp-native-ast-returns', command: %w[scripts/bc2cpp/native_ast_returns_check.rb] },
  { name: 'bc2cpp-native-return-classes', command: %w[scripts/bc2cpp/native_return_classes_check.rb] },
  { name: 'bc2cpp-native-rom-owners', command: %w[scripts/bc2cpp/native_rom_owners_check.rb] },
  # The generator's Prism parse memo: no mrblib lines, listed to mirror `ruby-checks`.
  { name: 'bc2cpp-ruby-parse-cache', command: %w[scripts/bc2cpp-rpg/ruby_parse_cache_check.rb] },
  # No CRuby-side lines of mrblib, but every scripts/**/*_check.rb rides here.
  { name: 'native-binding-split', command: %w[scripts/native/binding_split_check.rb] },
  { name: 'native-presym-names', command: %w[scripts/native/presym_names_check.rb] },
  { name: 'mrbbc-presym-table', command: %w[scripts/mrbbc/presym_check.rb] },
  # The mruby-rgss mrbtest suite (mruby-rgss/test/test.rb) run under CRuby
  # through the RGSS compatibility layer (scripts/rgss/cruby_compat.rb), so the
  # RGSS mrblib lines its 87 assertions reach count here instead of reading 0%.
  { name: 'rgss-cruby-test',    command: %w[scripts/rgss/cruby_test_check.rb] },
  # The host-only sections of the bc2cpp soundness checks; the fixture
  # sections need mrbc and skip here.
  { name: 'bc2cpp-join-dominance', command: %w[scripts/bc2cpp/join_dominance_check.rb] },
  { name: 'bc2cpp-declared-return-guard', command: %w[scripts/bc2cpp/declared_return_guard_check.rb] },
  # The host-only hand-built shapes of the register flow pass.
  { name: 'bc2cpp-enum-target-flow', command: %w[scripts/bc2cpp/enum_target_flow_check.rb] },
  { name: 'bc2cpp-def-value-flow', command: %w[scripts/bc2cpp/def_value_flow_check.rb] },
  { name: 'bc2cpp-register-flow', command: %w[scripts/bc2cpp-rpg/register_flow_check.rb] },
  # The computed-name send expansion; its generated fixture needs the host mrbc and skips without it.
  { name: 'bc2cpp-computed-send', command: %w[scripts/bc2cpp/computed_send_check.rb] },
  { name: 'bc2cpp-core-mixins',  command: %w[scripts/bc2cpp/core_mixins_check.rb] },
  # LEXICAL_CONST: the fixtures need the host mrbc and skip without MRBC; no mrblib lines.
  { name: 'bc2cpp-lexical-const', command: %w[scripts/bc2cpp/lexical_const_check.rb] },
  { name: 'bc2cpp-name-argument-flow', command: %w[scripts/bc2cpp/name_argument_flow_check.rb] },
  { name: 'bc2cpp-constant-proofs', command: %w[scripts/bc2cpp/constant_proofs_check.rb] },
  { name: 'bc2cpp-typed-reflection', command: %w[scripts/bc2cpp/typed_reflection_check.rb] },
  # Reads every schema field through the real LCF reader.
  { name: 'bc2cpp-lcf-schema-oracle', command: %w[scripts/bc2cpp-rpg/lcf_schema_oracle_check.rb] },
  # The LCF row model against the real reader and the Array2D#[]= invariant; the compiled
  # fixtures skip here.
  { name: 'bc2cpp-lcf-row-flow', command: %w[scripts/bc2cpp-rpg/lcf_row_flow_check.rb] },
  # NumericFlow on hand-built bytecode; the fixture sections skip here.
  { name: 'bc2cpp-numeric-operand', command: %w[scripts/bc2cpp/numeric_operand_check.rb] },
  # The Integer bit-operator result class on hand-built bytecode; no mrblib lines.
  { name: 'bc2cpp-bitop-results', command: %w[scripts/bc2cpp/bitop_results_check.rb] },
  # The blockless Enumerable Enumerator result and the reserved bit that names no class (host only).
  { name: 'bc2cpp-enumerator-result', command: %w[scripts/bc2cpp/enumerator_result_check.rb] },
  # The Symbol class bit of frozen tables (the model half; the fixture half needs mrbc).
  { name: 'bc2cpp-symbol-class', command: %w[scripts/bc2cpp/symbol_class_check.rb] },
  # The Symbol bit of a LOADSYM register and the Symbol class chain (the model half; the fixture half needs mrbc).
  { name: 'bc2cpp-loadsym-class', command: %w[scripts/bc2cpp/loadsym_class_check.rb] },
  # The RGSS native result facts against the native sources, and the ClosedWorld questions;
  # the generated-code section skips here.
  { name: 'bc2cpp-native-result-facts', command: %w[scripts/bc2cpp-rpg/native_result_facts_check.rb] },
  # TouchScan's static-helper names and prototypes (pure host Ruby).
  { name: 'bc2cpp-touch-scan-native-helper', command: %w[scripts/bc2cpp/touch_scan_native_helper_check.rb] },
  # The owner map's exact-class arms and their kill switch; the generated-code section skips without MRBC.
  { name: 'bc2cpp-native-owner-map', command: %w[scripts/bc2cpp-rpg/native_owner_map_check.rb] },
  # The AREF transfer and the tuple shape on hand-built bytecode; the fixture sections skip here.
  { name: 'bc2cpp-tuple-return', command: %w[scripts/bc2cpp/tuple_return_check.rb] },
  # The class-object resolver on hand-built bytecode; the fixture section skips here.
  { name: 'bc2cpp-class-object-args', command: %w[scripts/bc2cpp/class_object_args_check.rb] },
  # The frozen-table slot class on hand-built bytecode; the compiled section needs mrbc and skips here.
  { name: 'bc2cpp-frozen-slot', command: %w[scripts/bc2cpp/frozen_slot_check.rb] },
  # The rpg2k_game predicate: the committed maix-hello fixture must not count as a test bed.
  { name: 'coverage-test-bed', command: %w[scripts/coverage/test_bed_check.rb] },
  { name: 'optcarrot-class-body-hoist', command: %w[scripts/optcarrot/class_body_hoist_check.rb] },
  { name: 'optcarrot-cruby-runs', command: %w[scripts/optcarrot/cruby_runs_check.rb] }
].freeze

# `needs:` predicates. A downloaded RPG2000/2003 game is the only prerequisite
# any check has that is not committed to the repository.
REQUIREMENTS = {
  rpg2k_game: {
    description: 'a downloaded RPG2000/2003 test bed under data/ ' \
                 '(scripts/download/nepheshel.bash)',
    met: -> { CoverageTestBed.rpg2k_game_present?(ROOT) }
  }
}.freeze

options = {
  jobs: Etc.nprocessors,
  output: File.join(ROOT, 'coverage'),
  only: nil,
  min_line_rate: nil,
  per_file: false,
  require_needs: false,
  list: false
}

args = ARGV.dup
until args.empty?
  arg = args.shift
  case arg
  when '--jobs' then options[:jobs] = Integer(args.shift)
  when /\A--jobs=(.+)\z/ then options[:jobs] = Integer(Regexp.last_match(1))
  when '--output' then options[:output] = File.expand_path(args.shift, Dir.pwd)
  when /\A--output=(.+)\z/ then options[:output] = File.expand_path(Regexp.last_match(1), Dir.pwd)
  when '--only' then options[:only] = args.shift
  when /\A--only=(.+)\z/ then options[:only] = Regexp.last_match(1)
  when '--min-line-rate' then options[:min_line_rate] = Float(args.shift)
  when /\A--min-line-rate=(.+)\z/ then options[:min_line_rate] = Float(Regexp.last_match(1))
  when '--per-file' then options[:per_file] = true
  when '--require-needs' then options[:require_needs] = true
  when '--list' then options[:list] = true
  when '-h', '--help'
    puts File.read(__FILE__)[/^# Usage:.*?(?=\n[^#])/m].gsub(/^# ?/, '')
    exit 0
  else
    warn "coverage report: unknown argument #{arg.inspect} (try --help)"
    exit 2
  end
end
options[:jobs] = 1 if options[:jobs] < 1

selected = CHECKS.select { |c| options[:only].nil? || c[:name].include?(options[:only]) }
if selected.empty?
  warn "coverage report: no check matches #{options[:only].inspect}"
  exit 2
end

if options[:list]
  selected.each do |check|
    need = check[:needs] ? "  (needs #{REQUIREMENTS.fetch(check[:needs])[:description]})" : ''
    puts format('%-22s ruby %s%s', check[:name], check[:command].join(' '), need)
  end
  exit 0
end

# --- run the checks, each with the coverage hook injected ------------------

Result = Struct.new(:check, :status, :seconds, :output, :skipped_because)

def run_check(check, coverage_dir, require_needs)
  requirement = check[:needs] && REQUIREMENTS.fetch(check[:needs])
  if requirement && !requirement[:met].call
    # CI has downloaded the test bed in an earlier step, so a missing one is a broken job, not a skip.
    return Result.new(check, 1, 0.0, "needs #{requirement[:description]}\n", nil) if require_needs

    return Result.new(check, nil, 0.0, '', requirement[:description])
  end

  env = {
    'RPG_COVERAGE_DIR' => coverage_dir,
    'RPG_COVERAGE_TAG' => check[:name],
    # Prepended, so a RUBYOPT the caller set (or the dev shell exports) survives.
    'RUBYOPT' => ["-r#{HOOK}", ENV['RUBYOPT']].compact.reject(&:empty?).join(' ')
  }
  command = ['ruby', *check[:command]]

  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  # The checks run concurrently, so their output is captured and printed in one
  # piece rather than interleaved on the terminal.
  output = IO.popen(env, command, chdir: ROOT, err: %i[child out], &:read)
  status = $?
  Result.new(check, status.exitstatus, Process.clock_gettime(Process::CLOCK_MONOTONIC) - started,
             output, nil)
end

coverage_dir = Dir.mktmpdir('rpg-coverage')
results = []
begin
  queue = Queue.new
  selected.each { |check| queue << check }
  mutex = Mutex.new

  workers = Array.new([options[:jobs], selected.size].min) do
    Thread.new do
      while (check = begin
        queue.pop(true)
      rescue ThreadError
        nil
      end)
        result = run_check(check, coverage_dir, options[:require_needs])
        mutex.synchronize do
          results << result
          if result.skipped_because
            puts format('  skip  %-22s %s', result.check[:name], "needs #{result.skipped_because}")
          else
            puts format('  %-5s %-22s %5.1fs', result.status.zero? ? 'ok' : 'FAIL',
                        result.check[:name], result.seconds)
          end
        end
      end
    end
  end
  puts "Running #{selected.size} host-side check(s) with coverage " \
       "(#{[options[:jobs], selected.size].min} at a time)"
  workers.each(&:join)

  failed = results.reject { |r| r.skipped_because || r.status.zero? }
  failed.each do |result|
    puts
    puts "--- #{result.check[:name]} failed (exit #{result.status}) ---"
    puts result.output
  end

  # --- merge every process's result -----------------------------------------

  merged = {}
  Dir.glob(File.join(coverage_dir, '*.json')).sort.each do |path|
    JSON.parse(File.read(path)).each do |file, counts|
      into = (merged[file] ||= Array.new(counts.size))
      counts.each_with_index do |count, i|
        next if count.nil?

        into[i] = (into[i] || 0) + count
      end
    end
  end
ensure
  FileUtils.remove_entry(coverage_dir)
end

# Files no check ever loaded are absent from the merged result, and dropping
# them would report the covered files' rate as the project's. Ask Coverage for
# their line layout instead, so they land in the report at 0%.
SOURCE_GLOBS.each do |glob|
  Dir.glob(File.join(ROOT, glob)).sort.each do |path|
    relative = path[(ROOT.length + 1)..-1]
    next if merged.key?(relative)

    merged[relative] = Coverage.line_stub(path)
  end
end

# Anything outside the measured sources (a harness under scripts/, say) rode
# along in the raw result; the report is about the engine libraries only.
source_files = SOURCE_GLOBS.flat_map { |g| Dir.glob(File.join(ROOT, g)) }
                           .map { |p| p[(ROOT.length + 1)..-1] }.to_set
merged.select! { |file, _| source_files.include?(file) }

if merged.empty?
  warn 'coverage report: no source file was measured -- nothing to report'
  exit 1
end

# --- shape the numbers ----------------------------------------------------

def stats_for(counts)
  relevant = counts.compact
  { lines: relevant.size, hit: relevant.count { |c| c > 0 } }
end

def rate(stat)
  stat[:lines].zero? ? 100.0 : (stat[:hit] * 100.0 / stat[:lines])
end

files = merged.keys.sort.map do |file|
  stat = stats_for(merged[file])
  { file: file, gem: file[%r{\A[^/]+}], **stat, rate: rate(stat) }
end

groups = files.group_by { |f| f[:gem] }.map do |gem, gem_files|
  stat = { lines: gem_files.sum { |f| f[:lines] }, hit: gem_files.sum { |f| f[:hit] } }
  { gem: gem, **stat, rate: rate(stat) }
end.sort_by { |g| g[:gem] }

total = { lines: files.sum { |f| f[:lines] }, hit: files.sum { |f| f[:hit] } }
total[:rate] = rate(total)

# --- write the reports ----------------------------------------------------

FileUtils.mkdir_p(options[:output])

lcov = +''
files.each do |entry|
  lcov << "TN:\n" << "SF:#{entry[:file]}\n"
  merged[entry[:file]].each_with_index do |count, index|
    lcov << "DA:#{index + 1},#{count}\n" unless count.nil?
  end
  lcov << "LF:#{entry[:lines]}\n" << "LH:#{entry[:hit]}\n" << "end_of_record\n"
end
lcov_path = File.join(options[:output], 'lcov.info')
File.write(lcov_path, lcov)

json_path = File.join(options[:output], 'coverage.json')
File.write(json_path, JSON.pretty_generate(
                        total: total,
                        gems: groups,
                        files: files,
                        checks: results.sort_by { |r| r.check[:name] }.map do |r|
                          { name: r.check[:name],
                            command: r.check[:command].join(' '),
                            status: r.skipped_because ? 'skipped' : (r.status.zero? ? 'ok' : 'failed'),
                            exit_status: r.status,
                            seconds: r.seconds.round(2),
                            skipped_because: r.skipped_because }
                        end
                      ))

# --- report ---------------------------------------------------------------

def bar(percent, width = 24)
  filled = (percent / 100.0 * width).round
  ('#' * filled) + ('.' * (width - filled))
end

# The tail is where the next test belongs, so it is what both the terminal and
# the CI summary lead with. Files with nothing to cover are not interesting
# either way.
lowest = files.reject { |f| f[:lines].zero? }.sort_by { |f| [f[:rate], -f[:lines]] }.first(10)

puts
puts 'Ruby line coverage'
puts
groups.each do |group|
  puts format('  %-14s %s %6.1f%%  %6d / %d', group[:gem], bar(group[:rate]),
              group[:rate], group[:hit], group[:lines])
end
puts format('  %-14s %s %6.1f%%  %6d / %d', 'total', bar(total[:rate]),
            total[:rate], total[:hit], total[:lines])
puts

if options[:per_file]
  puts '  Per file:'
  files.each do |entry|
    puts format('    %-46s %6.1f%%  %6d / %d', entry[:file], entry[:rate],
                entry[:hit], entry[:lines])
  end
else
  puts '  Least covered files (--per-file for all):'
  lowest.each do |entry|
    puts format('    %-46s %6.1f%%  %6d / %d', entry[:file], entry[:rate],
                entry[:hit], entry[:lines])
  end
end
puts
puts "  lcov: #{lcov_path.sub("#{ROOT}/", '')}"
puts "  json: #{json_path.sub("#{ROOT}/", '')}"

skipped = results.select(&:skipped_because)
failed = results.reject { |r| r.skipped_because || r.status.zero? }

# The CI job summary (the run's front page). The headline number and the
# per-gem split are laid out flat; the two lists a reader only sometimes wants
# — where the gaps are, and what was actually run — go in <details> blocks so
# the summary stays one screen. Appended, never truncated: other steps write
# their own sections to the same file.
if (summary_path = ENV['GITHUB_STEP_SUMMARY']) && !summary_path.empty?
  File.open(summary_path, 'a') do |io|
    io.puts '## Ruby line coverage'
    io.puts
    io.puts format('**%.1f%%** of %d lines in `mruby-*/mrblib` (%d covered), from %d host-side check(s).',
                   total[:rate], total[:lines], total[:hit], results.size - skipped.size)
    io.puts
    io.puts '| Gem | Coverage | Covered | Lines |'
    io.puts '| --- | ---: | ---: | ---: |'
    groups.each do |group|
      io.puts format('| `%s` | %.1f%% | %d | %d |', group[:gem], group[:rate], group[:hit],
                     group[:lines])
    end
    io.puts format('| **total** | **%.1f%%** | %d | %d |', total[:rate], total[:hit], total[:lines])

    unless lowest.empty?
      io.puts
      io.puts '<details><summary>Least covered files</summary>'
      io.puts
      io.puts '| File | Coverage | Covered | Lines |'
      io.puts '| --- | ---: | ---: | ---: |'
      lowest.each do |entry|
        io.puts format('| `%s` | %.1f%% | %d | %d |', entry[:file], entry[:rate], entry[:hit],
                       entry[:lines])
      end
      io.puts
      io.puts '</details>'
    end

    io.puts
    io.puts '<details><summary>Checks measured</summary>'
    io.puts
    io.puts '| Check | Result | Time |'
    io.puts '| --- | --- | ---: |'
    results.sort_by { |r| r.check[:name] }.each do |result|
      state = if result.skipped_because
                "skipped — needs #{result.skipped_because}"
              elsif result.status.zero?
                'ok'
              else
                "**failed** (exit #{result.status})"
              end
      io.puts format('| `%s` | %s | %.1fs |', result.check[:name], state, result.seconds)
    end
    io.puts
    io.puts '</details>'

    io.puts
    io.puts 'Covered by the CRuby harnesses only — `mruby_test` and the native smoke tests ' \
            'run inside mruby, where there is no `Coverage`, so this is a floor. ' \
            'Full report in the `ruby-coverage` artifact (`lcov.info`, `coverage.json`); ' \
            'see `docs/coverage.md`.'
  end
end

unless failed.empty?
  warn "coverage report: #{failed.size} check(s) failed: " \
       "#{failed.map { |r| r.check[:name] }.join(', ')}"
  exit 1
end

if options[:min_line_rate] && total[:rate] < options[:min_line_rate]
  warn format('coverage report: line coverage %.1f%% is below the required %.1f%%',
              total[:rate], options[:min_line_rate])
  exit 1
end

exit 0
