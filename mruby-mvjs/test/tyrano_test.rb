# Tests for the pure Ruby logic of the Tyrano maker layer (skeleton, M0).
# These exercise project detection and the script inventory without needing
# the embedded JavaScript runtime, so they run in the host test harness like
# the other maker gems' specs.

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

assert 'Tyrano.js_available? tracks the embedded runtime' do
  # The full test binary compiles the gem's C++ (src/mvjs.cxx), so the
  # embedded engine is present; Tyrano reuses it.
  assert_equal MV.js_available?, Tyrano.js_available?
end

assert 'Tyrano.runtime_available? is false until M3/M4 lands' do
  # Skeleton only: no host globals, IO or Canvas2D bridge wired yet.
  assert_false Tyrano.runtime_available?
end
