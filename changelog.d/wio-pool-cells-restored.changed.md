- **Wio Terminal: 3 to 8 KB more free heap on every map.** The 8-byte pool cells and the 256-byte pooled-object limit
  (`MRBBC_POOL_GRAN`, `MRBBC_POOL_SMALL`) that an earlier merge dropped from the libmruby build are back, a class record
  no longer carries an unused 8-byte escape pool (`MRBBC_NO_ESC_POOL`), and the pool's chunk table grows by a quarter.
