- The desktop and browser builds tell the compiler which classes C++ code can define methods on (`--native-owners`, from
  the natives' sources), so a method name a native also has (`size`, `x`) is bound directly on the other classes: about
  1,700 more calls bound at compile time in the RPG world. `RPGMAKER_MRBBC_NATIVE_OWNERS=0` turns it off.
