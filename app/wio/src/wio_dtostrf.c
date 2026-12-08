// NO_PRINTF_FLOAT: the core's dtostrf.c names _printf_float (an asm .global), and WString.o pulls that member in,
// so newlib's float printf and dtoa (about 6 KB of internal flash) link into every image even when nothing prints
// a float. A no-Float build formats none (scripts/wio/float_printf_check.rb fails the image if it would), so this
// dtostrf, linked before the core library, keeps that member out. It formats the way Arduino's Print::printFloat
// does: fixed point, "nan"/"inf", and "ovf" past what 64 bits of digits hold.
#ifdef MRB_NO_FLOAT

#include <stdint.h>
#include <string.h>

char* dtostrf(double val, signed char width, unsigned char prec, char* sout) {
  char buf[48];
  char* p = buf + sizeof buf;
  *--p = '\0';
  int neg = val < 0;
  double mag = neg ? -val : val;
  if (prec > 19)
    prec = 19;
  double scale = 1;
  for (unsigned i = 0; i < prec; i++)
    scale *= 10;
  if (val != val) {
    p -= 3;
    memcpy(p, "nan", 3);
    neg = 0;
  } else if (mag * scale + 0.5 >= 18446744073709551616.0) {
    // inf compares above every finite bound too.
    p -= 3;
    memcpy(p, mag > 1.8e308 ? "inf" : "ovf", 3);
  } else {
    uint64_t n = (uint64_t)(mag * scale + 0.5);
    for (unsigned i = 0; i < prec; i++, n /= 10)
      *--p = (char)('0' + n % 10);
    if (prec)
      *--p = '.';
    do {
      *--p = (char)('0' + n % 10);
      n /= 10;
    } while (n);
  }
  if (neg)
    *--p = '-';
  size_t len = (size_t)(buf + sizeof buf - 1 - p);
  int w = width < 0 ? -width : width;
  size_t pad = (size_t)w > len ? (size_t)w - len : 0;
  char* out = sout;
  if (width > 0) {
    memset(out, ' ', pad);
    out += pad;
  }
  memcpy(out, p, len);
  out += len;
  if (width < 0) {
    memset(out, ' ', pad);
    out += pad;
  }
  *out = '\0';
  return sout;
}

#endif
