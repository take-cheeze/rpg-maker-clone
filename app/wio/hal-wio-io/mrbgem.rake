MRuby::Gem::Specification.new('hal-wio-io') do |spec|
  spec.license = 'MIT'
  spec.author = 'take-cheeze'
  spec.summary = 'Wio Terminal (bare-metal arm-none-eabi) HAL for mruby-io'

  # HAL gem depends on the feature gem, mirroring hal-posix-io/hal-win-io --
  # mruby-io's own mrbgem.rake auto-selects a HAL only when it sees no
  # `hal-*-io` gem already active, so the wio build adds this one explicitly
  # before mruby-io is pulled in.
  add_dependency 'mruby-io', core: 'mruby-io'
end
