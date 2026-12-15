# The mrbbc desktop's XP / VX engine: a script section is a module loaded into nfcast-rb's World
# (scripts/mrbbc/xp_world.cxx), since a compiled engine has no Kernel#eval. Loaded after script_host.rb, whose
# definition it replaces.
def rgss_eval_section(source, name)
  RPGXP.__world_eval(source, name)
end

# ScriptHost.install_graphics_yield's wrapper, installed at load (the build has no singleton_class.class_eval); that
# method then finds _update_native and leaves it.
module RGSS
  module Graphics
    class << self
      alias_method :_update_native, :update

      def update
        _update_native
        return unless ::RPGXP::ScriptHost.driving?

        ::RPGXP::ScriptHost.watch_frame
        Fiber.yield
      end
    end
  end
end

# The runtime has no SystemExit class (exit unwinds past every rescue), but the engine and games name it in rescue
# clauses, which looks the constant up.
class SystemExit < Exception
end

# mruby-io's FileTest, which nfcxx's runtime does not have
module FileTest
  def self.exist?(path) = File.exist?(path)
  def self.file?(path) = File.file?(path)
  def self.directory?(path) = File.directory?(path)
end

# A script's eval (event script commands, move routes): World runs the source with
# the caller as self. The caller's local variables are not visible to it.
module Kernel
  def eval(source, _binding = nil, file = '(eval)', _line = 1)
    # the top level's eval (self the main object, $__xp_main: scripts/mrbbc/xp_world.cxx) is a section of its own, so that
    # its class and module definitions stay top-level ones
    return RPGXP.__world_eval(source, file) if equal?($__xp_main)

    saved = $__xp_eval_self
    $__xp_eval_self = self
    begin
      RPGXP.__world_eval("$__xp_eval_self.instance_eval do\n#{source}\nend\n", file)
    ensure
      $__xp_eval_self = saved
    end
  end
end
