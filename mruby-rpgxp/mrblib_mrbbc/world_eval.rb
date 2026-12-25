# The mrbbc desktop's XP / VX engine: a script section is a module loaded into nfcast-rb's World
# (scripts/mrbbc/xp_world.cxx), since a compiled engine has no Kernel#eval. Loaded after script_host.rb, whose
# definition it replaces.
def rgss_eval_section(source, name)
  RPGXP::ScriptHost.define_missing
  RPGXP.__world_eval(source, name)
end

module RPGXP::ScriptHost
  # The runtime counts it as its own, so compiled Ruby cannot define it, but only compiled code can call that one.
  MISSING = "class Array\n  def collect!(&block) = map!(&block)\nend\n"
  @missing_defined = false

  def self.define_missing
    return if @missing_defined

    @missing_defined = true
    RPGXP.__world_eval(MISSING, 'array.rb')
  end
end

# ScriptHost.install_graphics_yield's wrapper, installed at load (the build has no singleton_class.class_eval); that
# method then finds _update_native and leaves it.
module RGSS
  module Graphics
    class << self
      alias_method :_update_native, :update

      def update
        # A script's thread that draws a frame of its own (thread.rb) gives up its turn; the main program draws.
        return Thread.pass unless Thread.current.equal?(Thread.main)

        _update_native
        Thread.run_all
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

# A script's eval (event script commands, move routes): World runs the source with the caller as self. The compiler
# hands the caller's local variables over as a Hash in place of a binding (mrbc_rb --eval-locals), and the source reads
# them: `eval("actor.armor#{i}_id")`. What the source assigns to one does not reach the caller.
module Kernel
  def eval(source, locals = nil, file = '(eval)', _line = 1)
    saved_locals = $__xp_eval_locals
    prelude = +''
    if locals.is_a?(Hash) && !locals.empty?
      $__xp_eval_locals = locals
      prelude << "__xp_locals = $__xp_eval_locals\n"
      locals.each_key { |name| prelude << "#{name} = __xp_locals[:#{name}]\n" }
    end
    # the top level's eval (self the main object, $__xp_main: scripts/mrbbc/xp_world.cxx) is a section of its own, so that
    # its class and module definitions stay top-level ones
    return RPGXP.__world_eval(prelude + source, file) if equal?($__xp_main)

    saved = $__xp_eval_self
    $__xp_eval_self = self
    begin
      RPGXP.__world_eval("$__xp_eval_self.instance_eval do\n#{prelude}#{source}\nend\n", file)
    ensure
      $__xp_eval_self = saved
    end
  ensure
    $__xp_eval_locals = saved_locals
  end
end
