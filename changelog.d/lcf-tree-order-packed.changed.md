- **RPG2000/2003** The map tree's map order is kept as two bytes a map
  instead of an Array of Integers (about 1 KB less heap on the Wio Terminal
  for Nepheshel's 538 maps); `LCF::Tree#maps` still answers the Array.
