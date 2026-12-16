# The Wio Terminal's stand-in for mruby's core mruby-math gem: the Math
# module with only the members wio's own gems use. The wio build uses it
# in place of the core gem; src/math.c's header comment has why.
MRuby::Gem::Specification.new('mruby-math-wio') do |spec|
  spec.license = 'MIT'
  spec.author = 'take-cheeze'
  spec.summary = 'Minimal Math module for the Wio Terminal (PI, E, sin)'
end
