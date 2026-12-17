#!/usr/bin/env ruby
# encoding: UTF-8
#
# Host-side CRuby probe/check for the TyranoScript (tyrano.js web VN engine)
# stream: recognises the TyranoScript v5 SDK/game layout, discovers and parses
# `.ks` scenarios with the shared KAG lexer (scripts/kag, #3925), and drives a
# recording null host through the Tyrano::HostBridge adapter contract.
#
# This is a PROBE / ADAPTER / NULL HOST only. It does not vendor, load or execute
# tyrano.js, it runs no JavaScript and it never shells out to node (node is not
# a CI dependency; the real JS hosts are the mruby-mvjs quickjs-ng native/wasm
# extension and the scripts/wasm + serve.rb + cors-proxy browser host -- see
# tyrano_probe.rb's reuse map). It is the same probe-driven, error-collecting
# philosophy as scripts/kag/testbed_check.rb and scripts/mv/testbed_check.rb.
#
# Usage:
#   ruby scripts/tyrano/testbed_check.rb [BED_DIR ...]
#   TYRANO_BED=/path/to/game ruby scripts/tyrano/testbed_check.rb
# With no arguments it always checks the bundled synthetic fixture
# (scripts/tyrano/fixtures/sample-tyrano). Extra BED_DIR arguments (or one
# TYRANO_BED path) point the same lenient probe at a real TyranoScript game/SDK
# bed (e.g. a later /tmp/bonnet-games checkout); gaps are reported, not faked.
# Exits 0 when every assertion passes; prints each mismatch and exits non-zero.

require_relative 'tyrano_probe'
require_relative '../kag/kag_scenario'

FIXTURE = File.expand_path('fixtures/sample-tyrano', __dir__)

errors = []
check = lambda do |label, got, want|
  if got != want
    errors << label
    warn "  FAIL #{label}"
    warn "    got:  #{got.inspect}"
    warn "    want: #{want.inspect}"
  end
end

# --- 1. SDK/game layout recognition -----------------------------------------
check.call('fixture recognised as a TyranoScript bed', Tyrano.tyrano_project?(FIXTURE), true)
check.call('index.html at root', File.file?(File.join(FIXTURE, 'index.html')), true)
check.call('data/scenario directory', File.directory?(File.join(FIXTURE, 'data', 'scenario')), true)
check.call('plugins directory', File.directory?(File.join(FIXTURE, 'plugins')), true)

engine = Tyrano.engine_entry(FIXTURE)
check.call('engine index.html detected', engine[:index], true)
check.call('index script srcs', engine[:script_srcs], ['tyrano/tyrano.js'])
check.call('index references tyrano.js', engine[:references_tyrano_js], true)
check.call('engine dirs (tyrano/ and/or js/)', engine[:engine_dirs], ['tyrano'])
check.call('engine marker files', engine[:engine_marker_files], ['tyrano/tyrano.js'])
check.call('plugins/ marker', engine[:plugins_dir], true)

# --- 2. scenario discovery order --------------------------------------------
scenarios = Tyrano.discover_scenarios(FIXTURE)
check.call('discovered scenarios (sorted, game-relative)', scenarios,
           ['data/scenario/first.ks', 'data/scenario/scene2.ks'])

# --- 3. load + parse + dispatch through the null host -----------------------
host = Tyrano::NullHost.new(FIXTURE)
nodes_by_file = {}
begin
  scenarios.each do |rel|
    src = host.load_scenario(rel)
    nodes = KagScenario.parse(src)
    nodes_by_file[rel] = nodes
    Tyrano.dispatch(host, nodes)
  end
rescue StandardError => e
  warn "  FAIL fixture probe raised #{e.class}: #{e.message}"
  warn e.backtrace.first(8).map { |l| "    #{l}" }.join("\n")
  exit 1
end

# --- first.ks: KAG tag / label / comment parse ------------------------------
first_nodes = nodes_by_file['data/scenario/first.ks']
check.call('first.ks parsed to a node list', first_nodes.is_a?(Array), true)
if first_nodes
  f_tags = first_nodes.select { |n| n[0] == :tag }
  f_labels = first_nodes.select { |n| n[0] == :label }
  f_comments = first_nodes.select { |n| n[0] == :comment }

  check.call('first.ks tag names in source order',
             f_tags.map { |n| n[1] }, %w[bg chara_new r jump cm])
  # The two real line-anchored labels are *start and *next. The "*next" inside
  # [jump target="*next"] is a quoted attribute value, NOT a third label.
  check.call('first.ks label names (quoted jump target is not a label)',
             f_labels.map { |n| n[1] }, %w[start next])
  check.call('first.ks comment count', f_comments.size, 2)
  check.call('first.ks comment line numbers', f_comments.map(&:last), [1, 2])

  bg = f_tags.find { |n| n[1] == 'bg' }
  check.call('bg quoted storage attr', bg && bg[2], { 'storage' => 'room.jpg' })

  chara = f_tags.find { |n| n[1] == 'chara_new' }
  check.call('chara_new quoted + bare attrs', chara && chara[2],
             { 'name' => 'chara', 'storage' => 'c.png', 'x' => '100' })

  jump = f_tags.find { |n| n[1] == 'jump' }
  check.call('jump target attr keeps its quoted asterisk', jump && jump[2],
             { 'target' => '*next' })

  cm = f_tags.find { |n| n[1] == 'cm' }
  check.call('valueless [cm] tag has empty attrs', cm && cm[2], {})

  r_tag = f_tags.find { |n| n[1] == 'r' }
  check.call('valueless inline [r] tag has empty attrs', r_tag && r_tag[2], {})
  r_line = r_tag && r_tag.last
  r_text = first_nodes.select { |n| n[0] == :text && n.last == r_line }
                      .map { |n| n[1] }.join
  check.call('inline [r] mixed narration text', r_text,
             '"Hello there," she said, "welcome."')
end

# --- scene2.ks: second discovered scenario -----------------------------------
scene2_nodes = nodes_by_file['data/scenario/scene2.ks']
check.call('scene2.ks parsed to a node list', scene2_nodes.is_a?(Array), true)
if scene2_nodes
  s_tags = scene2_nodes.select { |n| n[0] == :tag }
  s_labels = scene2_nodes.select { |n| n[0] == :label }
  check.call('scene2.ks tag names in order', s_tags.map { |n| n[1] }, %w[bg cm])
  s_bg = s_tags.find { |n| n[1] == 'bg' }
  check.call('scene2.ks bg storage', s_bg && s_bg[2], { 'storage' => 'garden.jpg' })
  check.call('scene2.ks label', s_labels.map { |n| n[1] }, ['scene2'])
end

# --- 4. null HostBridge received load_scenario + tag_call + storage ----------
check.call('load_scenario received for each scenario in order',
           host.loaded_scenarios, scenarios)
check.call('load_scenario call count',
           host.calls.count { |c| c[0] == :load_scenario }, scenarios.size)

tag_names = host.tag_calls.map { |name, _attrs, _text| name }
check.call('tag_call names dispatched in source order', tag_names,
           %w[bg chara_new r jump cm bg cm])
check.call('tag_call log count', host.calls.count { |c| c[0] == :tag_call }, 7)

bg_call = host.tag_calls.find do |name, attrs, _text|
  name == 'bg' && attrs['storage'] == 'room.jpg'
end
check.call('null host received the bg tag_call', bg_call.is_a?(Array), true)
check.call('bg tag_call attrs', bg_call && bg_call[1], { 'storage' => 'room.jpg' })
check.call('standalone bg tag carries no mixed text', bg_call && bg_call[2], nil)

r_call = host.tag_calls.find { |name, _attrs, _text| name == 'r' }
check.call('inline r tag_call carries the narration text', r_call && r_call[2],
           '"Hello there," she said, "welcome."')

saved = { 'pc' => 'first.ks', 'vars' => { 'seen' => true } }
host.storage_set('save_1', saved)
check.call('storage_get round-trips the written value', host.storage_get('save_1'), saved)
check.call('storage hash written', host.storage['save_1'], saved)
check.call('storage_set call logged',
           host.calls.any? { |c| c[0] == :storage_set && c[1] == 'save_1' }, true)
check.call('storage_get call logged',
           host.calls.any? { |c| c[0] == :storage_get && c[1] == 'save_1' }, true)

url = host.asset_url('data/bg/room.jpg')
check.call('asset_url resolves a game-relative path', url,
           File.join(FIXTURE, 'data', 'bg', 'room.jpg'))
check.call('asset_urls recorded', host.asset_urls, ['data/bg/room.jpg'])
check.call('asset_url call logged',
           host.calls.any? { |c| c[0] == :asset_url && c[1] == 'data/bg/room.jpg' }, true)

# The contract module's default methods raise for a host that does not implement.
partial_host = Class.new { include Tyrano::HostBridge }
contract_raised = false
begin
  partial_host.new.load_scenario('x.ks')
rescue NotImplementedError
  contract_raised = true
end
check.call('HostBridge default contract raises NotImplementedError', contract_raised, true)

# --- 5. optional real TyranoScript beds (ARGV and/or TYRANO_BED env) ----------
# Lenient probe for later /tmp/bonnet-games use: report layout, discover/parse/
# dispatch every scenario, and record failures without aborting the sweep. The
# bundled fixture above is the strict, always-on CI guard; this path is opt-in.
def probe_real_bed(dir, errors)
  puts "== #{dir}"
  unless File.directory?(dir)
    errors << "bed path is not a directory: #{dir}"
    warn "  FAIL bed path is not a directory: #{dir}"
    return
  end

  analysis = Tyrano.analyze(dir)
  if !analysis[:index] && analysis[:scenarios].empty?
    errors << "#{dir}: not a TyranoScript layout (no index.html and no data/scenario/*.ks)"
    warn "  FAIL #{dir}: not a TyranoScript layout (no index.html and no data/scenario/*.ks)"
    return
  end

  eng = analysis[:engine]
  puts "  index=#{analysis[:index]} scenarios=#{analysis[:scenarios].size} " \
       "engine_dirs=#{eng[:engine_dirs].inspect} plugins=#{eng[:plugins_dir]}"

  host = Tyrano::NullHost.new(dir)
  tag_total = 0
  analysis[:scenarios].each do |rel|
    begin
      src = host.load_scenario(rel)
      nodes = KagScenario.parse(src)
      Tyrano.dispatch(host, nodes)
      tag_total += nodes.count { |n| n[0] == :tag }
    rescue StandardError => e
      errors << "#{rel}: #{e.class}: #{e.message}"
      warn "  FAIL #{rel}: #{e.class}: #{e.message}"
    end
  end
  host.storage_set('probe', true)
  host.storage_get('probe')

  puts "  ok: #{dir}: #{analysis[:scenarios].size} scenario(s), #{tag_total} " \
       "tag(s) dispatched to the null host (no JS executed)"
end

extra_beds = ARGV.dup
extra_beds << ENV['TYRANO_BED'] if ENV['TYRANO_BED'] && !ENV['TYRANO_BED'].to_s.empty?
extra_beds.each { |raw| probe_real_bed(File.expand_path(raw), errors) }

# --- result ------------------------------------------------------------------
if errors.empty?
  puts "ok: TyranoScript probe/layout/adapter (#{scenarios.size} fixture scenarios, " \
       "#{host.tag_calls.size} tag calls, null HostBridge; no tyrano.js/JS executed)"
  exit 0
else
  warn "#{errors.size} TyranoScript probe check(s) failed"
  exit 1
end
