- RPG Maker 2000/2003: calls of built-in String and Array methods whose name another class also defines (`getbyte`, `size`)
  no longer look the receiver's class up each time (nfcxx bump): about 5% fewer instructions per frame while walking.
