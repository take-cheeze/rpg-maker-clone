- The mrbbc engine bridge preserves `StopIteration` results through re-raises
  and returns them from `Kernel#loop`, including iteration subclasses.
