/* tiny386's x87, built here so that translated blocks can share its state. */
#include "fpu.c"

#include "aot.h"

void aot_fpu_load(FPU* from, AotFpu* to) {
  to->top = from->top;
  to->sw = from->sw;
  to->cw = from->cw;
  to->written = 0;
  to->big = 0;
  for (unsigned int i = 0; i < 8; ++i) {
    to->st[i] = fpget(from, i - from->top);
    /* The core keeps what FILD loaded in 80 bits until it is set again. */
    if (!(from->rawtagw & 1 << i) && isfinite(to->st[i]) &&
        fabs(to->st[i]) >= AOT_EXACT)
      to->big = 1;
  }
}

void aot_fpu_store(FPU* to, const AotFpu* from) {
  to->top = from->top;
  to->sw = from->sw;
  to->cw = from->cw;
  for (unsigned int i = 0; i < 8; ++i)
    if (from->written & 1 << i)
      to->st[i] = from->st[i];
  to->rawtagw |= from->written;
}

_Static_assert(sizeof(FPU) <= AOT_FPU_STATE, "AOT_FPU_STATE is too small");

void aot_fpu_save(const FPU* fpu, void* state) {
  memcpy(state, fpu, sizeof(FPU));
}

void aot_fpu_restore(FPU* fpu, const void* state) {
  memcpy(fpu, state, sizeof(FPU));
}
