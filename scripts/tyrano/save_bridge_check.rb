#!/usr/bin/env ruby
# encoding: UTF-8
#
# Standalone host save/storage bridge check for the TyranoScript web family
# (continues the merged probe #3930 + web-host planner #3940). It loads the
# merged probe (tyrano_probe.rb), the merged planner (web_host.rb) and the new
# additive adapter (save_bridge.rb), and asserts, over SYNTHETIC data only:
#
#   * the five-method HostBridge contract exists on HostBridge, NullHost,
#     WebHost and the new Tyrano::SaveBridge (include + respond_to + arity);
#   * namespaced save-slot/config key planning ("<ns>:save_<slot>",
#     "<ns>:config") aligns with Tyrano::WebHost#storage_key and does not
#     collide across two slots or two namespaces/beds;
#   * the versioned host save envelope (tyrano-host-save v1) builds, dumps and
#     loads with vars + slot + version + saved_at preserved, through the pure
#     codec and through a performed NullHost;
#   * unknown/corrupt envelopes raise the narrow
#     Tyrano::SaveBridge::FormatError (a StandardError), never a raw
#     IndexError/ArgumentError/crash and never via eval/send/const_get;
#   * storage_get/set + save_slot/load_slot/list_slots round-trip through the
#     performing NullHost and return planned setItem/getItem/list descriptors
#     through the WebHost planner (which does not persist);
#   * WebHost URL/storage/cors planning still conforms (static same-origin,
#     cors-proxy only for an allowed cross-origin target);
#   * the committed synthetic envelope fixture loads, and the merged
#     boot_check.bash SKIPS with exit 0 and the required line when no real
#     bed/Chrome/SDK is present (hermetic: TYRANO_BED unset + an explicit
#     absent/marker bed, exactly like web_host_check.rb).
#
# It does NOT download or execute tyrano.js/SDK/game data, runs no JS/wasm,
# performs no network fetch and starts no server, and it does not implement or
# validate the real tyrano.js save format. House error-collecting style like
# scripts/tyrano/web_host_check.rb and scripts/wolf/interpreter_check.rb;
# standalone (no scripts/coverage/report.rb CHECKS wiring).
#
# Usage: ruby scripts/tyrano/save_bridge_check.rb
# Exits 0 when every assertion passes; prints each mismatch and exits 1.

require_relative 'tyrano_probe'
require_relative 'web_host'
require_relative 'save_bridge'
require 'open3'

FIXTURE = File.expand_path('fixtures/sample-tyrano', __dir__)
SAVE_FIXTURE = File.expand_path('fixtures/save/sample-save.tyranosave', __dir__)
REPO_ROOT = File.expand_path('../..', __dir__)
BOOT_CHECK = File.expand_path('boot_check.bash', __dir__)

STATIC_ORIGIN = 'http://localhost:8000'
PROXY_ORIGIN = 'https://rpg-maker-cors-proxy.example.workers.dev'
CROSS_ORIGIN_ZIP = 'https://codeload.github.com/o/r/zip/refs/heads/main'
SKIP_MESSAGE = 'skipped: no TyranoScript bed/Chrome/wasm host'

TS = '2024-01-02T03:04:05Z'
VARS = {
  'pc' => 'first.ks',
  'score' => 42,
  'ratio' => 0.5,
  'seen' => true,
  'ending' => nil,
  'party' => %w[hero mage],
  'flags' => { 'chapter' => 1, 'met_guide' => true }
}.freeze

errors = []
checks = 0
check = lambda do |label, got, want|
  checks += 1
  if got != want
    errors << label
    warn "  FAIL #{label}"
    warn "    got:  #{got.inspect}"
    warn "    want: #{want.inspect}"
  end
end

# Expect SaveBridge.load(input) to raise the narrow FormatError.
expect_format_error = lambda do |label, input|
  begin
    Tyrano::SaveBridge.load(input)
    check.call(label, :no_raise, Tyrano::SaveBridge::FormatError)
  rescue Tyrano::SaveBridge::FormatError => e
    check.call(label, e.class, Tyrano::SaveBridge::FormatError)
  rescue StandardError => e
    check.call("#{label} (raw #{e.class}: #{e.message})", e.class,
               Tyrano::SaveBridge::FormatError)
  end
end

# --- hosts under test ---------------------------------------------------------
null_host = Tyrano::NullHost.new(FIXTURE)
web = Tyrano::WebHost.new(bed_root: FIXTURE)
web_proxy = Tyrano::WebHost.new(
  bed_root: FIXTURE,
  proxy_origin: PROXY_ORIGIN,
  allowed_hosts: ['.github.com'],
  storage_namespace: 'tyrano'
)
web42 = Tyrano::WebHost.new(bed_root: FIXTURE, storage_namespace: 'game42')

null_bridge = Tyrano::SaveBridge.new(host: null_host)
web_bridge = Tyrano::SaveBridge.new(host: web)
web42_bridge = Tyrano::SaveBridge.new(host: web42)

# --- 1. HostBridge contract on HostBridge/NullHost/WebHost/SaveBridge --------
bridge_methods = {
  load_scenario: 1,
  tag_call: 3,
  storage_get: 1,
  storage_set: 2,
  asset_url: 1
}.freeze

bridge_methods.each do |meth, _arity|
  check.call("HostBridge##{meth} defined",
             Tyrano::HostBridge.method_defined?(meth), true)
end

[['NullHost', null_host], ['WebHost', web], ['SaveBridge', null_bridge]].each do |name, host|
  check.call("#{name} includes Tyrano::HostBridge",
             host.is_a?(Tyrano::HostBridge), true)
  bridge_methods.each do |meth, arity|
    check.call("#{name}##{meth} present", host.respond_to?(meth), true)
    check.call("#{name}##{meth} arity", host.method(meth).arity, arity)
  end
end

# SaveBridge's own save/key surface (instance + class).
%i[save_slot load_slot list_slots storage_key namespaced_key slot_storage_key
   config_storage_key slot_logical_key config_logical_key namespace host].each do |meth|
  check.call("SaveBridge##{meth} present", null_bridge.respond_to?(meth), true)
end
%i[dump load build_envelope slot_numbers_from_keys normalize_slot].each do |meth|
  check.call("SaveBridge.#{meth} present", Tyrano::SaveBridge.respond_to?(meth), true)
end
check.call('FormatError is a narrow StandardError',
           Tyrano::SaveBridge::FormatError < StandardError, true)
check.call('default namespace aligns with WebHost',
           Tyrano::SaveBridge::DEFAULT_NAMESPACE, Tyrano::WebHost::DEFAULT_NAMESPACE)

# --- 2. envelope build/dump/load round-trip (pure codec) ---------------------
env = Tyrano::SaveBridge.build_envelope(slot: 1, vars: VARS, saved_at: TS)
check.call('envelope format', env['format'], Tyrano::SaveBridge::FORMAT)
check.call('envelope version', env['version'], Tyrano::SaveBridge::VERSION)
check.call('envelope slot', env['slot'], 1)
check.call('envelope saved_at', env['saved_at'], TS)
check.call('envelope vars', env['vars'], VARS)

text = Tyrano::SaveBridge.dump(env)
check.call('dump is a String', text.is_a?(String), true)
check.call('dump starts with wire magic',
           text.start_with?(Tyrano::SaveBridge::MAGIC), true)

loaded = Tyrano::SaveBridge.load(text)
check.call('load returns an equal envelope', loaded, env)
check.call('loaded vars preserved', loaded['vars'], VARS)
check.call('loaded slot preserved', loaded['slot'], 1)
check.call('loaded version preserved', loaded['version'], 1)
check.call('loaded format preserved', loaded['format'], 'tyrano-host-save')
check.call('loaded saved_at preserved', loaded['saved_at'], TS)

# slot normalisation + pure key-list parsing.
check.call('normalize_slot integer', Tyrano::SaveBridge.normalize_slot(3), 3)
check.call('normalize_slot numeric string', Tyrano::SaveBridge.normalize_slot('12'), 12)
begin
  Tyrano::SaveBridge.normalize_slot(0)
  check.call('normalize_slot rejects 0', :no_raise, :argument_error)
rescue ArgumentError
  check.call('normalize_slot rejects 0', ArgumentError, ArgumentError)
end
begin
  Tyrano::SaveBridge.normalize_slot('nope')
  check.call('normalize_slot rejects non-numeric', :no_raise, :argument_error)
rescue ArgumentError
  check.call('normalize_slot rejects non-numeric', ArgumentError, ArgumentError)
end

mixed_keys = ['tyrano:save_1', 'tyrano:save_2', 'tyrano:config',
              'game42:save_9', 'tyrano:save_bad', 'tyrano:save_0']
check.call('slot_numbers_from_keys filters namespace + digits',
           Tyrano::SaveBridge.slot_numbers_from_keys(mixed_keys, namespace: 'tyrano'),
           [1, 2])

# --- 3. unknown / corrupt envelopes -> narrow FormatError --------------------
valid_text = text
bad_inputs = [
  ['nil input', nil],
  ['empty string', ''],
  ['plain text without an envelope', 'this is not a save envelope'],
  ['wrong magic', "TYRANO-OTHER-ENVELOPE\nH0\n"],
  ['truncated payload', Tyrano::SaveBridge::MAGIC + "H2\nS3\nab"],
  ['unknown value tag', Tyrano::SaveBridge::MAGIC + "ZZ\n"],
  ['trailing garbage', valid_text + "GARBAGE\n"]
]
bad_inputs.each { |label, input| expect_format_error.call(label, input) }

# A well-formed wire envelope whose in-Hash format is a foreign/real save id.
foreign = Tyrano::SaveBridge.dump(
  'format' => 'real-tyrano-js-save', 'version' => 1, 'slot' => 1,
  'saved_at' => TS, 'vars' => {}
)
expect_format_error.call('unknown envelope format field', foreign)

# A supported format with an unsupported schema version.
future_env = Tyrano::SaveBridge.build_envelope(slot: 1, vars: {}, saved_at: TS)
future_env['version'] = 99
expect_format_error.call('unsupported envelope version',
                         Tyrano::SaveBridge.dump(future_env))

# Corrupt bytes read back through a performing NullHost slot must surface the
# same narrow error, not a raw crash from the storage/read path.
corrupt_host = Tyrano::NullHost.new(FIXTURE)
corrupt_bridge = Tyrano::SaveBridge.new(host: corrupt_host)
corrupt_host.storage_set('tyrano:save_7', 'CORRUPT-ENVELOPE-DATA')
begin
  corrupt_bridge.load_slot(7)
  check.call('corrupt stored slot raises FormatError', :no_raise,
             Tyrano::SaveBridge::FormatError)
rescue Tyrano::SaveBridge::FormatError => e
  check.call('corrupt stored slot raises FormatError', e.class,
             Tyrano::SaveBridge::FormatError)
rescue StandardError => e
  check.call("corrupt stored slot raised raw #{e.class}", e.class,
             Tyrano::SaveBridge::FormatError)
end

# --- 4. performed NullHost: namespaced set/get + save/load/list --------------
mem_host = Tyrano::NullHost.new(FIXTURE)
mem = Tyrano::SaveBridge.new(host: mem_host)

check.call('bridge namespace defaults to tyrano', mem.namespace, 'tyrano')
check.call('slot logical key', mem.slot_logical_key(1), 'save_1')
check.call('slot namespaced key', mem.slot_storage_key(1), 'tyrano:save_1')
check.call('global config namespaced key', mem.config_storage_key, 'tyrano:config')
check.call('named config namespaced key',
           mem.config_storage_key('system'), 'tyrano:config_system')
check.call('bridge storage_key matches WebHost',
           mem.storage_key('save_1'), web.storage_key('save_1'))
check.call('namespaced_key alias matches storage_key',
           mem.namespaced_key('save_1'), 'tyrano:save_1')

save_res = mem.save_slot(1, VARS, saved_at: TS)
check.call('save_slot op', save_res[:op], :save_slot)
check.call('save_slot performed through NullHost', save_res[:performed], true)
check.call('save_slot action setItem', save_res[:action], 'setItem')
check.call('save_slot storage engine', save_res[:storage], :localStorage)
check.call('save_slot logical key', save_res[:key], 'save_1')
check.call('save_slot namespaced localStorage key',
           save_res[:localStorage_key], 'tyrano:save_1')
check.call('save_slot namespace', save_res[:namespace], 'tyrano')
check.call('save_slot data is envelope text',
           save_res[:data].is_a?(String) &&
           save_res[:data].start_with?(Tyrano::SaveBridge::MAGIC), true)
check.call('NullHost stored under the namespaced key',
           mem_host.storage.key?('tyrano:save_1'), true)
check.call('NullHost did NOT store a bare key',
           mem_host.storage.key?('save_1'), false)
check.call('NullHost stored value is the envelope text',
           mem_host.storage['tyrano:save_1'], save_res[:data])

load_res = mem.load_slot(1)
check.call('load_slot found', load_res[:found], true)
check.call('load_slot performed', load_res[:performed], true)
check.call('load_slot vars round-trip', load_res[:vars], VARS)
check.call('load_slot slot', load_res[:slot], 1)
check.call('load_slot version', load_res[:version], 1)
check.call('load_slot saved_at', load_res[:saved_at], TS)
check.call('load_slot localStorage key',
           load_res[:localStorage_key], 'tyrano:save_1')

missing = mem.load_slot(99)
check.call('missing slot found false', missing[:found], false)
check.call('missing slot performed', missing[:performed], true)

# Generic config storage round-trips through the same namespaced path.
mem.storage_set('config', { 'bgm' => 'on', 'volume' => 80 })
check.call('config storage_get round-trip',
           mem.storage_get('config'), { 'bgm' => 'on', 'volume' => 80 })
check.call('config stored under namespaced key',
           mem_host.storage.key?('tyrano:config'), true)
check.call('config did not store a bare key',
           mem_host.storage.key?('config'), false)

# A second slot + listing; config must not appear in the slot list.
mem.save_slot(2, { 'pc' => 'scene2.ks' }, saved_at: TS)
list = mem.list_slots
check.call('list_slots performed', list[:performed], true)
check.call('list_slots slots', list[:slots], [1, 2])
check.call('list_slots keys', list[:keys],
           ['tyrano:save_1', 'tyrano:save_2'])
check.call('list_slots prefix', list[:key_prefix], 'tyrano:save_')

# --- 5. two namespaces/beds on one host do not collide -----------------------
shared = Tyrano::NullHost.new(FIXTURE)
ty = Tyrano::SaveBridge.new(host: shared, namespace: 'tyrano')
g42 = Tyrano::SaveBridge.new(host: shared, namespace: 'game42')
check.call('explicit tyrano namespace', ty.namespace, 'tyrano')
check.call('explicit game42 namespace', g42.namespace, 'game42')

ty.save_slot(1, { 'bed' => 'tyrano-bed' }, saved_at: TS)
g42.save_slot(1, { 'bed' => 'game42-bed' }, saved_at: TS)

check.call('same slot, different namespaces -> distinct keys',
           [ty.slot_storage_key(1), g42.slot_storage_key(1)],
           ['tyrano:save_1', 'game42:save_1'])
check.call('shared host holds both namespaced keys',
           [shared.storage.key?('tyrano:save_1'),
            shared.storage.key?('game42:save_1')],
           [true, true])
check.call('namespaced slot values differ',
           shared.storage['tyrano:save_1'] == shared.storage['game42:save_1'],
           false)

ty_back = ty.load_slot(1)
g42_back = g42.load_slot(1)
check.call('tyrano bridge reads only its own vars',
           ty_back[:vars], { 'bed' => 'tyrano-bed' })
check.call('game42 bridge reads only its own vars',
           g42_back[:vars], { 'bed' => 'game42-bed' })
check.call('tyrano list is namespace-isolated', ty.list_slots[:slots], [1])
check.call('game42 list is namespace-isolated', g42.list_slots[:slots], [1])
check.call('tyrano list keys', ty.list_slots[:keys], ['tyrano:save_1'])
check.call('game42 list keys', g42.list_slots[:keys], ['game42:save_1'])

# --- 6. WebHost planner conformance through the bridge -----------------------
check.call('bridge derives default WebHost namespace',
           web_bridge.namespace, 'tyrano')
check.call('bridge derives custom WebHost namespace',
           web42_bridge.namespace, 'game42')
check.call('default planner key aligns with WebHost',
           web_bridge.storage_key('save_1'), web.storage_key('save_1'))
check.call('custom planner key aligns with WebHost',
           web42_bridge.storage_key('save_1'), web42.storage_key('save_1'))
check.call('custom planner namespaced key value',
           web42_bridge.slot_storage_key(1), 'game42:save_1')

plan_save = web_bridge.save_slot(3, { 'pc' => 'first.ks' }, saved_at: TS)
check.call('planner save performed false', plan_save[:performed], false)
check.call('planner save localStorage key',
           plan_save[:localStorage_key], 'tyrano:save_3')
check.call('planner save host_result is a WebHost plan',
           plan_save[:host_result].is_a?(Hash), true)
check.call('planner save host_result action',
           plan_save[:host_result][:action], 'setItem')
check.call('planner save host_result storage engine',
           plan_save[:host_result][:storage], :localStorage)
check.call('planner save host_result localStorage key',
           plan_save[:host_result][:localStorage_key], 'tyrano:save_3')
check.call('planner save carries envelope as the setItem value',
           plan_save[:host_result][:value], plan_save[:data])

plan_load = web_bridge.load_slot(3)
check.call('planner load performed false (no real localStorage read)',
           plan_load[:performed], false)
check.call('planner load found is nil (not performed)', plan_load[:found], nil)
check.call('planner load action getItem', plan_load[:action], 'getItem')
check.call('planner load localStorage key',
           plan_load[:localStorage_key], 'tyrano:save_3')
check.call('planner load host_result is a getItem plan',
           plan_load[:host_result][:action], 'getItem')
check.call('planner getItem plan has no read value',
           plan_load[:host_result][:value], nil)

plan_list = web_bridge.list_slots
check.call('planner list performed false', plan_list[:performed], false)
check.call('planner list key prefix', plan_list[:key_prefix], 'tyrano:save_')

# asset_url delegates to the WebHost static/cors planner.
asset = web_bridge.asset_url('data/bg/room.jpg')
check.call('bridge asset_url delegates to static plan',
           asset[:url], "#{STATIC_ORIGIN}/data/bg/room.jpg")
check.call('bridge asset_url via static', asset[:via], :static)

# cors-proxy: only a cross-origin, allow-listed, configured target is proxied.
allowed = web_proxy.asset_url(CROSS_ORIGIN_ZIP)
check.call('allowed cross-origin target via cors_proxy',
           allowed[:via], :cors_proxy)
check.call('allowed cross-origin proxy_applied true',
           allowed[:proxy_applied], true)
disallowed = web_proxy.asset_url('https://evil.example.net/secret.zip')
check.call('disallowed host goes direct_cross_origin',
           disallowed[:via], :direct_cross_origin)
check.call('disallowed host proxy_applied false',
           disallowed[:proxy_applied], false)
same_origin = web_proxy.asset_url("#{STATIC_ORIGIN}/data/scenario/first.ks")
check.call('same-origin URL is never proxied',
           same_origin[:proxy_applied], false)
check.call('same-origin URL via static', same_origin[:via], :static)

# --- 7. committed synthetic envelope fixture loads from disk ----------------
check.call('synthetic save fixture exists', File.file?(SAVE_FIXTURE), true)
if File.file?(SAVE_FIXTURE)
  fixture_text = File.read(SAVE_FIXTURE, encoding: 'UTF-8')
  fixture_env = Tyrano::SaveBridge.load(fixture_text)
  check.call('fixture envelope format',
             fixture_env['format'], Tyrano::SaveBridge::FORMAT)
  check.call('fixture envelope version', fixture_env['version'], 1)
  check.call('fixture envelope slot', fixture_env['slot'], 1)
  check.call('fixture envelope vars is a Hash',
             fixture_env['vars'].is_a?(Hash), true)

  fh = Tyrano::NullHost.new(FIXTURE)
  fb = Tyrano::SaveBridge.new(host: fh)
  fh.storage_set(fb.slot_storage_key(1), fixture_text)
  fr = fb.load_slot(1)
  check.call('fixture round-trips through a NullHost bridge', fr[:found], true)
  check.call('fixture bridge vars match the file', fr[:vars], fixture_env['vars'])
end

# --- 8. boot_check.bash SKIP path (hermetic; no real bed/Chrome/SDK) ----------
check.call('boot_check.bash exists', File.file?(BOOT_CHECK), true)
check.call('boot_check.bash executable', File.executable?(BOOT_CHECK), true)

run_boot = lambda do |*extra_args|
  # TYRANO_BED unset so a host env cannot point at a real bed; an explicit
  # absent/marker argument makes the skip hermetic regardless of node/chrome.
  out, waiter = Open3.capture2e(
    { 'TYRANO_BED' => nil },
    'bash', BOOT_CHECK, *extra_args,
    chdir: REPO_ROOT
  )
  status = waiter.respond_to?(:value) ? waiter.value : waiter
  [out, status.exitstatus]
end

begin
  absent_out, absent_rc = run_boot.call('/nonexistent/tyrano-save-bridge-skip-bed')
  check.call('absent bed boot_check exits 0', absent_rc, 0)
  check.call('absent bed prints skip message',
             absent_out.include?(SKIP_MESSAGE), true)

  marker_out, marker_rc = run_boot.call(FIXTURE)
  check.call('marker fixture boot_check exits 0 (never runs the stub)',
             marker_rc, 0)
  check.call('marker fixture prints skip message',
             marker_out.include?(SKIP_MESSAGE), true)
rescue StandardError => e
  errors << "boot skip shell failed: #{e.class}: #{e.message}"
  warn "  FAIL boot skip shell: #{e.class}: #{e.message}"
end

# --- 9. optional real TyranoScript beds (ARGV and/or TYRANO_BED env) --------
# Lenient: plan namespaced save/config keys for the bed and round-trip a
# synthetic envelope through an in-memory NullHost bridge (no JS/network/SDK).
probe_real_bed = lambda do |dir|
  puts "== #{dir}"
  unless File.directory?(dir)
    errors << "bed path is not a directory: #{dir}"
    warn "  FAIL bed path is not a directory: #{dir}"
    next
  end

  analysis = Tyrano.analyze(dir)
  if !analysis[:index] && analysis[:scenarios].empty?
    errors << "#{dir}: not a TyranoScript layout (no index.html and no data/scenario/*.ks)"
    warn "  FAIL #{dir}: not a TyranoScript layout (no index.html and no data/scenario/*.ks)"
    next
  end

  ns = 'tyrano'
  bed_web = Tyrano::WebHost.new(bed_root: dir, storage_namespace: ns)
  planner = Tyrano::SaveBridge.new(host: bed_web)
  slots = planner.list_slots
  check.call("#{File.basename(dir)} list planned", slots[:performed], false)
  check.call("#{File.basename(dir)} key prefix", slots[:key_prefix], "#{ns}:save_")
  plan = planner.save_slot(1, { 'pc' => analysis[:scenarios].first.to_s })
  check.call("#{File.basename(dir)} save planned", plan[:performed], false)
  check.call("#{File.basename(dir)} save key namespaced",
             plan[:localStorage_key], "#{ns}:save_1")

  # In-memory round-trip via a NullHost (no disk, no browser storage).
  nh = Tyrano::NullHost.new(dir)
  nb = Tyrano::SaveBridge.new(host: nh)
  env = Tyrano::SaveBridge.build_envelope(slot: 1, vars: { 'probe' => true }, saved_at: TS)
  loaded = Tyrano::SaveBridge.load(Tyrano::SaveBridge.dump(env))
  check.call("#{File.basename(dir)} envelope round-trips", loaded['vars'], { 'probe' => true })

  puts "  index=#{analysis[:index]} scenarios=#{analysis[:scenarios].size}"
  puts "  ok: #{dir}: save planner + in-memory envelope round-trip (no JS/network)"
end

extra_beds = ARGV.dup
extra_beds << ENV['TYRANO_BED'] if ENV['TYRANO_BED'] && !ENV['TYRANO_BED'].to_s.empty?
extra_beds.each { |raw| probe_real_bed.call(File.expand_path(raw)) }

# --- result ------------------------------------------------------------------
if errors.empty?
  puts "ok: TyranoScript save/storage host bridge (#{checks} checks; " \
       "namespaced save/config keys, v1 envelope dump/load + narrow FormatError, " \
       "NullHost performed + WebHost planned storage, slot/namespace isolation, " \
       "synthetic fixture + boot skip exit 0; no tyrano.js/JS/wasm/network)"
  exit 0
else
  warn "#{errors.size} TyranoScript save/storage bridge check(s) failed"
  exit 1
end
