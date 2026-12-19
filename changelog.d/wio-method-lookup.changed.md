- **Wio Terminal:** map frames run about 20% fewer modelled cycles and battle frames about 10% fewer. Instance variables
  are read and written through their class's slot (`--ivar-slot-hints`), and the method cache now keeps lookups of methods
  the program does not define (natives sent to a class). Internal flash use grows by about 2 KB and the QSPI image by
  about 13 KB.
