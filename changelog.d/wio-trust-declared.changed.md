- Wio: bc2cpp's declared-type guards are assumptions rather than checks in the firmware (BC2CPP_TRUST_DECLARED), about
  20 KB smaller; a wrong RBS declaration is undefined behaviour there instead of a raised violation.
  `WIO_TRUST_DECLARED=0` keeps the checks.
