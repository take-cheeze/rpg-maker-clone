#!/usr/bin/env ruby
# frozen_string_literal: true

# The CI workflow's structure (its cache keys, the flake job) and the Nix output filter.
#
# Usage: ruby scripts/ci/helpers_check.rb

require 'open3'
require 'yaml'

failures = []
check = lambda do |what, condition|
  puts "  #{condition ? 'ok  ' : 'FAIL'} #{what}"
  failures << what unless condition
end

# -- Native workflow cache ordering ---------------------------------------------------------------
puts '-- native workflow cache ordering'
workflow = YAML.load_file(File.expand_path('../../.github/workflows/build.yml', __dir__))
native_steps = workflow.fetch('jobs').fetch('build').fetch('steps')
checkout = native_steps.index { |step| step['uses']&.start_with?('actions/checkout@') }
hashed = native_steps.each_index.select do |index|
  native_steps[index].fetch('with', {}).values.any? { |value| value.to_s.include?('hashFiles(') }
end
check.call('file-hash cache keys are evaluated after checkout',
           checkout && !hashed.empty? && hashed.all? { |index| index > checkout })
check.call('JavaScript actions cannot race event-payload rewrites in the background',
           native_steps.none? { |step| step['uses'] && step['background'] })

# -- References inside the workflow ------------------------------------------------------------------
puts '-- workflow references'
jobs = workflow.fetch('jobs')
repo = File.expand_path('../..', __dir__)
needs = jobs.flat_map { |name, job| Array(job['needs']).map { |need| [name, need] } }
check.call('every `needs:` names a job', needs.all? { |_, need| jobs.key?(need) })
steps = jobs.values.flat_map { |job| job.fetch('steps', []) }
uploads = steps.select { |step| step['uses']&.start_with?('actions/upload-artifact@') }.map { |step| step.dig('with', 'name') }
downloads = steps.select { |step| step['uses']&.start_with?('actions/download-artifact@') }.map { |step| step.dig('with', 'name') }
check.call('every downloaded artifact is uploaded by some job', (downloads - uploads).empty?)
commands = steps.flat_map do |step|
  [step['run'], *Array(step['parallel']).map { |sub| sub['run'] }].compact
end
paths = commands.flat_map { |text| text.scan(%r{(?<![\w/.-])((?:scripts|app|tools|include)/[\w./-]+\.(?:rb|bash|py|mjs|sh|cxx))}) }.flatten.uniq
missing = paths.reject { |path| File.exist?(File.join(repo, path)) }
check.call('every repository script a step runs exists', missing.empty?)
puts "  missing: #{missing.join(', ')}" unless missing.empty?
grep_gone = commands.grep(/3rd\/mruby(?![-\w])|build_config\.rb|bc2cpp/)
check.call('no step names the removed mruby checkout, build_config.rb or bc2cpp', grep_gone.empty?)

# -- drop-git-fetch-noise.bash ---------------------------------------------------------------------
puts '-- nix output filter'
filter = File.expand_path('../drop-git-fetch-noise.bash', __dir__)
# Binary-looking bytes must not make grep print "binary file matches" and drop the lines around them.
binary_out, binary_status = Open3.capture2e({ 'LC_ALL' => 'C.UTF-8' }, filter,
                                            stdin_data: "fatal: boom\n\xff\nerror: after\n".b)
check.call('a fatal line is kept when the input has invalid UTF-8 bytes',
           binary_out.include?('fatal: boom') && binary_out.include?('error: after') && !binary_out.include?('binary file'))
check.call('the filter itself exits 0 for that input', binary_status.success?)

# The step's pipeline status must be the failing command's, under the pipefail the step sets itself.
pipe_out, pipe_status = Open3.capture2e('bash', '-eo', 'pipefail', '-c',
                                        "{ printf 'fatal: nix\\n'; exit 3; } 2>&1 | #{filter}")
check.call('a failing command in a pipefail pipeline fails the step with its own status',
           pipe_status.exitstatus == 3 && pipe_out.include?('fatal: nix'))
no_pipefail_out, no_pipefail_status = Open3.capture2e('bash', '-e', '-c',
                                                      "{ printf 'fatal: nix\\n'; exit 3; } 2>&1 | #{filter}")
check.call('without pipefail the same pipeline passes (why the workflow sets it)', no_pipefail_status.success?)

flake_steps = workflow.fetch('jobs').fetch('flake').fetch('steps')
build_flake = flake_steps.find { |step| step['name'] == 'Build flake' }
check.call('the flake build prints its complete output without the fetch-noise filter',
           build_flake && build_flake['run'].to_s.include?("nix build -L '.?submodules=1#build'") &&
             !build_flake['run'].to_s.include?('drop-git-fetch-noise.bash'))
flake_init = flake_steps.find { |step| step['name'] == 'Init submodules' }
check.call('the flake job initialises nested submodules too (the ?submodules=1 walk reads them)',
           flake_init && flake_init.dig('env', 'RECURSIVE').to_s == '1')

puts(failures.empty? ? 'ci helpers check OK' : "FAILED: #{failures.size}")
exit(failures.empty? ? 0 : 1)
