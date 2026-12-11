- The mrbbc Wio firmware (`WIO_MRBBC=1`) reads `LCF::Schema` from tables in flash,
  as the C++ firmware does, instead of building its Hashes: about 110 KB less heap
  at init.
