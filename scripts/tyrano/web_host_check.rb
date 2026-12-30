#!/usr/bin/env ruby
# encoding: UTF-8
#
# Static host-adapter / boot-readiness check for the TyranoScript web/wasm
# path (continues #3930). It loads the merged probe (tyrano_probe.rb) and the
# new pure planner (web_host.rb), drives the MERGED synthetic fixture
# (scripts/tyrano/fixtures/sample-tyrano -- a layout marker, NOT a real SDK),
# and asserts:
#
#   * NullHost and Tyrano::WebHost both conform to the HostBridge contract
#     (include the module, respond to the five methods with matching arity,
#     and the planner returns descriptor plans rather than raising);
#   * scenario discovery maps first.ks / scene2.ks to the expected serve.rb
#     static fetch paths;
#   * asset_url mapping (relative and bed-root-absolute inputs);
#   * storage_get/set produce namespaced localStorage keys;
#   * the cors-proxy prefix is applied ONLY to a cross-origin, allow-listed
#     target when a proxy origin is configured -- never for same-origin, never
#     for a disallowed host, and never when no proxy is configured;
#   * the planner's COOP/COEP + .js/.wasm MIME assumptions match the real
#     scripts/serve.rb and scripts/cors-proxy/worker.js conventions (drift
#     guard, read-only);
#   * scripts/tyrano/boot_check.bash SKIPS with exit 0 and the required message
#     when no real bed/Chrome/SDK is present (hermetic: an absent bed and the
#     committed marker fixture), so the optional runner never breaks
#     ruby-checks/CI.
#
# It does NOT download or execute tyrano.js or any SDK/game, runs no JS/wasm,
# performs no network fetch and starts no server. House error-collecting style
# like scripts/tyrano/testbed_check.rb and scripts/wolf/interpreter_check.rb;
# standalone (no scripts/coverage/report.rb CHECKS wiring).
#
# Usage: ruby scripts/tyrano/web_host_check.rb
# Exits 0 when every assertion passes; prints each mismatch and exits 1.

require_relative 'tyrano_probe'
require_relative 'web_host'
require 'open3'

FIXTURE = File.expand_path('fixtures/sample-tyrano', __dir__)
REPO_ROOT = File.expand_path('../..', __dir__)
BOOT_CHECK = File.expand_path('boot_check.bash', __dir__)
SERVE_RB = File.expand_path('../serve.rb', __dir__)
WORKER_JS = File.expand_path('../cors-proxy/worker.js', __dir__)
CORS_README = File.expand_path('../cors-proxy/README.md', __dir__)
BROWSER_SMOKE = File.expand_path('../wasm/browser_smoke.mjs', __dir__)

STATIC_ORIGIN = 'http://localhost:8000'
PROXY_ORIGIN = 'https://rpg-maker-cors-proxy.example.workers.dev'
CROSS_ORIGIN_ZIP = 'https://codeload.github.com/o/r/zip/refs/heads/main'
ENCODED_ZIP = 'https%3A%2F%2Fcodeload.github.com%2Fo%2Fr%2Fzip%2Frefs%2Fheads%2Fmain'
SKIP_MESSAGE = 'skipped: no TyranoScript bed/Chrome/wasm host'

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

def truthy(v)
  v ? true : false
end

# --- hosts under test --------------------------------------------------------
null_host = Tyrano::NullHost.new(FIXTURE)
web = Tyrano::WebHost.new(bed_root: FIXTURE)
web_proxy = Tyrano::WebHost.new(
  bed_root: FIXTURE,
  proxy_origin: PROXY_ORIGIN,
  allowed_hosts: ['.github.com'],
  storage_namespace: 'tyrano'
)
web_ns = Tyrano::WebHost.new(bed_root: FIXTURE, storage_namespace: 'game42')

# --- 1. HostBridge contract conformance (NullHost + WebHost planner) ----------
bridge_methods = {
  load_scenario: 1,
  tag_call: 3,
  storage_get: 1,
  storage_set: 2,
  asset_url: 1
}.freeze

[['NullHost', null_host], ['WebHost', web]].each do |name, host|
  check.call("#{name} includes Tyrano::HostBridge",
             host.is_a?(Tyrano::HostBridge), true)
  bridge_methods.each do |meth, arity|
    check.call("#{name}##{meth} present", host.respond_to?(meth), true)
    check.call("#{name}##{meth} arity", host.method(meth).arity, arity)
  end
end

# The planner implements every contract method without raising and returns
# descriptor plans (NullHost performs and returns raw values; WebHost plans).
begin
  ls_plan = web.load_scenario('data/scenario/first.ks')
  check.call('WebHost#load_scenario returns a plan Hash', ls_plan.is_a?(Hash), true)
  check.call('load_scenario plan op', ls_plan[:op], :load_scenario)

  tag_plan = web.tag_call('bg', { 'storage' => 'room.jpg' }, nil)
  check.call('WebHost#tag_call returns a plan Hash', tag_plan.is_a?(Hash), true)
  check.call('tag_call plan op/dispatch', [tag_plan[:op], tag_plan[:dispatch]],
             [:tag_call, :tyrano_tag_component])
  check.call('tag_call echoes name/attrs', [tag_plan[:name], tag_plan[:attrs]],
             ['bg', { 'storage' => 'room.jpg' }])

  sg_plan = web.storage_get('save_1')
  check.call('WebHost#storage_get returns a plan Hash', sg_plan.is_a?(Hash), true)
  ss_plan = web.storage_set('save_1', { 'pc' => 'first.ks' })
  check.call('WebHost#storage_set returns a plan Hash', ss_plan.is_a?(Hash), true)

  au_plan = web.asset_url('data/bg/room.jpg')
  check.call('WebHost#asset_url returns a plan Hash', au_plan.is_a?(Hash), true)
rescue NotImplementedError => e
  errors << "WebHost raised NotImplementedError: #{e.message}"
  warn "  FAIL WebHost contract: #{e.message}"
rescue StandardError => e
  errors << "WebHost planner raised #{e.class}: #{e.message}"
  warn "  FAIL WebHost planner raised #{e.class}: #{e.message}"
  warn e.backtrace.first(8).map { |l| "    #{l}" }.join("\n")
end

# --- 2. fixture scenario discovery -> static fetch paths --------------------
scenarios = Tyrano.discover_scenarios(FIXTURE)
check.call('discovered fixture scenarios (sorted)', scenarios,
           ['data/scenario/first.ks', 'data/scenario/scene2.ks'])

scenarios.each do |rel|
  check.call("fixture scenario exists: #{rel}",
             File.file?(File.join(FIXTURE, rel)), true)
  plan = web.load_scenario(rel)
  check.call("load_scenario(#{rel}) static url",
             plan[:url], "#{STATIC_ORIGIN}/#{rel}")
  check.call("load_scenario(#{rel}) via static", plan[:via], :static)
  check.call("load_scenario(#{rel}) proxy not applied", plan[:proxy_applied], false)
  check.call("load_scenario(#{rel}) GET text fetch",
             [plan[:method], plan[:response]], ['GET', 'text'])
  # .ks has no serve.rb MIME entry -> octet-stream fallback, still fetchable text.
  check.call("load_scenario(#{rel}) .ks mime fallback",
             plan[:mime], 'application/octet-stream')
  check.call("load_scenario(#{rel}) carries COOP/COEP assumptions",
             plan[:coop_coep], Tyrano::WebHost::SERVE_ASSUMPTIONS[:headers])
end

# --- 3. asset_url mapping ----------------------------------------------------
asset_rel = 'data/bg/room.jpg'
asset_plan = web.asset_url(asset_rel)
check.call('asset_url relative -> static url',
           asset_plan[:url], "#{STATIC_ORIGIN}/#{asset_rel}")
check.call('asset_url relative via static', asset_plan[:via], :static)
check.call('asset_url relative proxy not applied', asset_plan[:proxy_applied], false)
check.call('asset_url jpg mime (serve.rb table)', asset_plan[:mime], 'image/jpeg')

# An absolute path under the bed root (what NullHost.asset_url expands to) maps
# to the same game-relative static URL.
abs_asset = File.join(FIXTURE, asset_rel)
abs_plan = web.asset_url(abs_asset)
check.call('asset_url absolute-under-root -> same static url',
           abs_plan[:url], "#{STATIC_ORIGIN}/#{asset_rel}")
check.call('asset_url strips bed root', abs_plan[:path], abs_asset)

# Optional static mount prefix joins into the URL path.
web_mounted = Tyrano::WebHost.new(bed_root: FIXTURE, mount_prefix: 'tyrano-bed')
check.call('mount prefix joins static url',
           web_mounted.asset_url(asset_rel)[:url],
           "#{STATIC_ORIGIN}/tyrano-bed/#{asset_rel}")

# --- 4. storage namespacing --------------------------------------------------
check.call('default storage namespace key', web.storage_key('save_1'), 'tyrano:save_1')
check.call('custom storage namespace key', web_ns.storage_key('save_1'), 'game42:save_1')

ss = web.storage_set('save_1', { 'pc' => 'first.ks', 'v' => 1 })
check.call('storage_set plan localStorage engine', ss[:storage], :localStorage)
check.call('storage_set plan action', ss[:action], 'setItem')
check.call('storage_set plan namespaced key', ss[:localStorage_key], 'tyrano:save_1')
check.call('storage_set plan raw key', ss[:key], 'save_1')
check.call('storage_set plan value carried', ss[:value],
           { 'pc' => 'first.ks', 'v' => 1 })
check.call('storage_set plan namespace', ss[:namespace], 'tyrano')

sg = web.storage_get('save_1')
check.call('storage_get plan action', sg[:action], 'getItem')
check.call('storage_get plan namespaced key', sg[:localStorage_key], 'tyrano:save_1')
check.call('storage_get plan storage engine', sg[:storage], :localStorage)

# The NullHost still round-trips storage in memory (performed contract).
null_host.storage_set('save_1', { 'pc' => 'first.ks' })
check.call('NullHost storage_get round-trip',
           null_host.storage_get('save_1'), { 'pc' => 'first.ks' })

# --- 5. cors-proxy prefix: only cross-origin + configured + allowed ----------
# 5a. same-origin relative path, even with proxy + allowlist configured.
same = web_proxy.load_scenario('data/scenario/first.ks')
check.call('same-origin scenario never proxied (url)',
           same[:url], "#{STATIC_ORIGIN}/data/scenario/first.ks")
check.call('same-origin scenario via static', same[:via], :static)
check.call('same-origin scenario proxy_applied false', same[:proxy_applied], false)

same_abs = web_proxy.asset_url("#{STATIC_ORIGIN}/data/bg/x.jpg")
check.call('absolute same-origin URL never proxied', same_abs[:proxy_applied], false)
check.call('absolute same-origin URL via static', same_abs[:via], :static)

# 5b. cross-origin + proxy configured + host allow-listed -> query prefix.
proxied = web_proxy.asset_url(CROSS_ORIGIN_ZIP)
check.call('cross-origin allowed target via cors_proxy', proxied[:via], :cors_proxy)
check.call('cross-origin allowed proxy_applied true', proxied[:proxy_applied], true)
check.call('cross-origin allowed host_allowed true', proxied[:host_allowed], true)
check.call('proxy query-style url',
           proxied[:url], "#{PROXY_ORIGIN}/?url=#{ENCODED_ZIP}")
check.call('proxy plan keeps original target', proxied[:target], CROSS_ORIGIN_ZIP)
check.call('proxy plan records worker origin', proxied[:proxy_origin], PROXY_ORIGIN)

# 5c. leading-dot ALLOWED_HOSTS semantics mirror worker.js hostAllowed.
check.call('leading-dot matches subdomain',
           web_proxy.host_allowed?('codeload.github.com'), true)
check.call('leading-dot matches apex',
           web_proxy.host_allowed?('github.com'), true)
check.call('leading-dot does NOT match lookalike suffix',
           web_proxy.host_allowed?('evilgithub.com'), false)
check.call('leading-dot does not match unrelated host',
           web_proxy.host_allowed?('example.com'), false)
exact = Tyrano::WebHost.new(bed_root: FIXTURE, allowed_hosts: ['example.com'])
check.call('exact entry matches only that host', exact.host_allowed?('example.com'), true)
check.call('exact entry rejects subdomain', exact.host_allowed?('sub.example.com'), false)
open_host = Tyrano::WebHost.new(bed_root: FIXTURE) # allowed_hosts nil => worker open default
check.call('nil allowlist mirrors worker open default', open_host.host_allowed?('anything.example'), true)

# 5d. cross-origin but host NOT in allowlist -> no prefix, direct URL.
disallowed = web_proxy.asset_url('https://evil.example.net/secret.zip')
check.call('disallowed host not proxied (via)', disallowed[:via], :direct_cross_origin)
check.call('disallowed host proxy_applied false', disallowed[:proxy_applied], false)
check.call('disallowed host host_allowed false', disallowed[:host_allowed], false)
check.call('disallowed host keeps direct url',
           disallowed[:url], 'https://evil.example.net/secret.zip')
check.call('disallowed url has no proxy prefix',
           disallowed[:url].include?(PROXY_ORIGIN), false)

# 5e. cross-origin + allowed host but NO proxy origin configured -> no prefix.
no_proxy = web.asset_url(CROSS_ORIGIN_ZIP)
check.call('no proxy origin: direct_cross_origin', no_proxy[:via], :direct_cross_origin)
check.call('no proxy origin: proxy_applied false', no_proxy[:proxy_applied], false)
check.call('no proxy origin: host still allowed (open list)', no_proxy[:host_allowed], true)
check.call('no proxy origin: direct target url', no_proxy[:url], CROSS_ORIGIN_ZIP)
check.call('no proxy origin: url has no prefix',
           no_proxy[:url].include?('/?url='), false)

# --- 6. conventions derived from the REAL host files (read-only drift guard) -
serve_src = File.read(SERVE_RB, encoding: 'UTF-8')
check.call('serve.rb exists', File.file?(SERVE_RB), true)
check.call('serve.rb sends COOP same-origin',
           serve_src.include?('Cross-Origin-Opener-Policy: same-origin'), true)
check.call('serve.rb sends COEP require-corp',
           serve_src.include?('Cross-Origin-Embedder-Policy: require-corp'), true)
check.call('serve.rb maps .js to text/javascript',
           serve_src.include?("'.js' => 'text/javascript'"), true)
check.call('serve.rb maps .mjs to text/javascript',
           serve_src.include?("'.mjs' => 'text/javascript'"), true)
check.call('serve.rb maps .wasm to application/wasm',
           serve_src.include?("'.wasm' => 'application/wasm'"), true)
check.call('serve.rb default port 8000', serve_src.include?('port = 8000'), true)
check.call('serve.rb octet-stream fallback',
           serve_src.include?("'application/octet-stream'"), true)

a = Tyrano::WebHost::SERVE_ASSUMPTIONS
check.call('assumptions COOP header',
           a[:headers]['Cross-Origin-Opener-Policy'], 'same-origin')
check.call('assumptions COEP header',
           a[:headers]['Cross-Origin-Embedder-Policy'], 'require-corp')
check.call('assumptions .js mime', a[:mime]['.js'], 'text/javascript')
check.call('assumptions .mjs mime', a[:mime]['.mjs'], 'text/javascript')
check.call('assumptions .wasm mime', a[:mime]['.wasm'], 'application/wasm')
check.call('assumptions default port', a[:default_port], 8000)
check.call('assumptions default origin', a[:default_origin], STATIC_ORIGIN)
check.call('assumptions scenario mime', a[:scenario_mime], 'application/octet-stream')

worker_src = File.read(WORKER_JS, encoding: 'UTF-8')
check.call('cors-proxy worker exists', File.file?(WORKER_JS), true)
check.call('worker reads ?url= target',
           worker_src.include?("searchParams.get('url')"), true)
check.call('worker ALLOWED_HOSTS lock', worker_src.include?('ALLOWED_HOSTS'), true)
check.call('worker leading-dot subdomain match',
           worker_src.include?("entry.startsWith('.')"), true)
check.call('worker AUTH_KEY shared-secret lock', worker_src.include?('AUTH_KEY'), true)

cors_readme = File.read(CORS_README, encoding: 'UTF-8')
check.call('cors README documents /?url= prefix',
           cors_readme.include?('/?url='), true)

# browser_smoke.mjs is the mvjs/mrbbc zip-loader smoke, NOT a generic Tyrano
# static-site driver: it requires --page/--zip and navigates to
# /index.html?url=<game.zip>, asserting on #log + Module.rpgFrames. The boot
# runner encodes the future real invocation but skips in CI; this locks the
# observed contract so the difference is documented, not forced.
smoke_src = File.read(BROWSER_SMOKE, encoding: 'UTF-8')
check.call('browser_smoke.mjs exists', File.file?(BROWSER_SMOKE), true)
check.call('browser_smoke requires --zip (mvjs loader contract)',
           smoke_src.include?('--zip'), true)
check.call('browser_smoke navigates via ?url= loader',
           smoke_src.include?('?url='), true)
check.call('browser_smoke drives headless Chrome over CDP',
           smoke_src.include?('--headless=new'), true)
check.call('browser_smoke observes the mvjs frame counter',
           smoke_src.include?('rpgFrames'), true)

# --- 7. boot_check.bash SKIP path (no real bed/Chrome/SDK in CI) -------------
check.call('boot_check.bash exists', File.file?(BOOT_CHECK), true)
check.call('boot_check.bash executable', File.executable?(BOOT_CHECK), true)

run_boot = lambda do |*extra_args|
  # Unset TYRANO_BED so a host env cannot point the runner at a real bed; the
  # explicit absent/marker arguments make the skip hermetic regardless of
  # whether node/chrome happen to be installed.
  out, waiter = Open3.capture2e(
    { 'TYRANO_BED' => nil },
    'bash', BOOT_CHECK, *extra_args,
    chdir: REPO_ROOT
  )
  # capture2e yields the wait thread on some Rubies and the Process::Status
  # directly on others; normalise to the status's exit code.
  status = waiter.respond_to?(:value) ? waiter.value : waiter
  [out, status.exitstatus]
end

# 7a. an explicitly absent bed (simulates no SDK/game checkout) -> skip 0.
absent_out, absent_status = run_boot.call('/nonexistent/tyrano-web-skip-bed')
check.call('absent bed boot_check exits 0', absent_status, 0)
check.call('absent bed prints skip message',
           absent_out.include?(SKIP_MESSAGE), true)

# 7b. the committed synthetic marker fixture is NOT a runnable SDK -> skip 0,
#     even if node/chrome are present (the marker sentinel is detected).
fixture_out, fixture_status = run_boot.call(FIXTURE)
check.call('marker fixture boot_check exits 0 (never runs the stub)',
           fixture_status, 0)
check.call('marker fixture prints skip message',
           fixture_out.include?(SKIP_MESSAGE), true)

# --- 8. optional real TyranoScript beds (ARGV and/or TYRANO_BED env) --------
# Lenient static probe: map every discovered .ks to a serve.rb static fetch URL
# and plan a namespaced storage key for the bed. No JS, no network, no server.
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

  eng = analysis[:engine]
  bed_web = Tyrano::WebHost.new(bed_root: dir)
  mapped = 0
  analysis[:scenarios].each do |rel|
    begin
      plan = bed_web.load_scenario(rel)
      expected = "#{Tyrano::WebHost::DEFAULT_STATIC_ORIGIN}/#{rel}"
      check.call("#{File.basename(dir)}/#{rel} static url", plan[:url], expected)
      check.call("#{File.basename(dir)}/#{rel} via static", plan[:via], :static)
      check.call("#{File.basename(dir)}/#{rel} no proxy", plan[:proxy_applied], false)
      mapped += 1
    rescue StandardError => e
      errors << "#{rel}: #{e.class}: #{e.message}"
      warn "  FAIL #{rel}: #{e.class}: #{e.message}"
    end
  end

  # A representative asset path plans to the same static origin (no proxy).
  sample_asset = bed_web.asset_url('data/bgimage/dummy.png')
  check.call("#{File.basename(dir)} asset static origin",
             sample_asset[:url].start_with?(Tyrano::WebHost::DEFAULT_STATIC_ORIGIN + '/'), true)
  check.call("#{File.basename(dir)} asset no proxy", sample_asset[:proxy_applied], false)

  sg = bed_web.storage_get('probe_slot')
  check.call("#{File.basename(dir)} storage key namespaced",
             sg[:localStorage_key], "#{Tyrano::WebHost::DEFAULT_NAMESPACE}:probe_slot")

  puts "  index=#{analysis[:index]} scenarios=#{analysis[:scenarios].size} " \
       "engine_dirs=#{eng[:engine_dirs].inspect} plugins=#{eng[:plugins_dir]}"
  puts "  ok: #{dir}: #{mapped} scenario(s) mapped to static serve.rb URLs (no JS/network)"
end

extra_beds = ARGV.dup
extra_beds << ENV['TYRANO_BED'] if ENV['TYRANO_BED'] && !ENV['TYRANO_BED'].to_s.empty?
extra_beds.each { |raw| probe_real_bed.call(File.expand_path(raw)) }

# --- result ------------------------------------------------------------------
if errors.empty?
  puts "ok: TyranoScript web-host adapter + boot-probe readiness " \
       "(#{checks} checks; #{scenarios.size} fixture scenarios mapped to serve.rb " \
       "static URLs, namespaced localStorage + cors-proxy plans, boot skip exit 0; " \
       "no JS/wasm/SDK/network)"
  exit 0
else
  warn "#{errors.size} TyranoScript web-host check(s) failed"
  exit 1
end
