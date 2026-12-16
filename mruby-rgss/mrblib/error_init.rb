# NameError#initialize and NoMethodError#initialize, as mruby's own mrblib/10error.rb defines them.
#
# 10error.rb is not part of the engine's compiled core Ruby, so these two constructors, the only part of it the
# engine needs, are written here. The superclasses are the ones 10error.rb gives; the bodies are its own.
class NameError < StandardError
  def initialize(message = nil, name = nil)
    @name = name
    super(message)
  end
end

class NoMethodError < NameError
  def initialize(message = nil, name = nil, args = nil)
    @args = args
    super(message, name)
  end
end
