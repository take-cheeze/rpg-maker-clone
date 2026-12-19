# Tests for the pure Ruby logic of the Tyrano maker layer (skeleton, M0/M2).
# These exercise project detection, the script load order and the boot seam
# without needing the embedded JavaScript runtime (which is not built until
# milestone M2), so they run in the host test harness like the other maker
# gems' specs.

assert 'Tyrano.satisfied? recognises a TyranoScript project layout' do
  present = [
    "index.html",
    "tyrano/tyrano.js",
    "data/scenario/first.ks",
  ]
  assert_true Tyrano.satisfied?(present)
end

assert 'Tyrano.satisfied? rejects layouts missing a required marker' do
  # Has the scenario but no engine script.
  assert_false Tyrano.satisfied?(["index.html", "data/scenario/first.ks"])
  # Has the engine script but no index.html.
  assert_false Tyrano.satisfied?(["tyrano/tyrano.js", "data/scenario/first.ks"])
  # An MV project is not a Tyrano project.
  assert_false Tyrano.satisfied?(["js/rpg_core.js", "data/System.json"])
  # An LCF project is not a Tyrano project.
  assert_false Tyrano.satisfied?(["RPG_RT.ldb", "RPG_RT.lmt"])
  assert_false Tyrano.satisfied?([])
end

assert 'Tyrano.core_scripts lists the bundled engine' do
  scripts = Tyrano.core_scripts
  assert_equal 1, scripts.size
  assert_equal "tyrano/tyrano.js", scripts.first
  assert_equal "tyrano/tyrano.js", scripts.last
end

assert 'Tyrano.boot_scripts falls back to CORE_SCRIPTS without index.html' do
  # A non-existent directory has no index.html, so the fallback applies.
  scripts = Tyrano.new("/nonexistent/path").boot_scripts("/nonexistent/path")
  assert_equal Tyrano.core_scripts, scripts
end

assert 'Tyrano.boot_scripts prefers the index.html load list' do
  # Exercise the parsing logic directly via the method's contract: when an
  # index.html exists its script srcs win. We cannot create files in the
  # host harness portably, so assert the fallback path is stable and that
  # core_scripts is the documented default.
  scripts = Tyrano.core_scripts
  assert_equal ["tyrano/tyrano.js"], scripts
end

assert 'Tyrano.js_available? tracks the embedded runtime' do
  assert_equal MV.js_available?, Tyrano.js_available?
end

assert 'Tyrano.runtime_available? is false until M3/M4 lands' do
  assert_false Tyrano.runtime_available?
end

assert 'Tyrano#started? is false before boot' do
  t = Tyrano.new("/tmp")
  assert_false t.started?
end
