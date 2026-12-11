- The mrbbc builds use less RAM on the Wio: the collector no longer keeps a hash
  of every object and the symbol table is smaller, about 48 KB less heap at init.
