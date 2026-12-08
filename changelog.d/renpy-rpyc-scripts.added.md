- **Ren'Py** games that ship only compiled `.rpyc` scripts (loose or inside
  `.rpa` archives) now load: the pickled AST is read as data and translated
  into the same statements as `.rpy` source. A `.rpy` still wins over its
  `.rpyc`, and a tree where nothing loads is still refused.
