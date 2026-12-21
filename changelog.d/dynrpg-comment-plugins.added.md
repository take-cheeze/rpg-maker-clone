- **DynRPG event-comment protocol** (RPG Maker 2003): a Comment starting with `@command p1, p2, ...` now calls a
  plugin handler registered with `Game::DynRPG.register`, with the parameters parsed as DynRPG specifies (numbers,
  `"strings"`, tokens, `V`/`N` variable and actor-name references). Native DynRPG DLLs cannot run here, so
  plugins have to be ported to Ruby; an `@command` nobody registered is logged once.
