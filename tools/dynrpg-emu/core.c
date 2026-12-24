/* tiny386's CPU, built here so that translated blocks can share its state. */
#include "i386.c"

#include "aot.h"

uint32_t* aot_registers(CPUI386* cpu) {
  _Static_assert(sizeof(cpu->gprx[0]) == 4, "registers are not contiguous");
  return &cpu->gprx[0].r32;
}

uint32_t aot_flags(CPUI386* cpu) {
  refresh_flags(cpu);
  cpu->cc.mask = 0;
  return cpu->flags;
}

void aot_set_flags(CPUI386* cpu, uint32_t flags) {
  cpu->flags = flags;
  cpu->cc.mask = 0;
}

uint32_t aot_ip(CPUI386* cpu) {
  return cpu->next_ip;
}

void aot_set_ip(CPUI386* cpu, uint32_t ip) {
  cpu->ip = cpu->next_ip = ip;
}

uint32_t aot_fault_ip(CPUI386* cpu) {
  return cpu->ip;
}

struct FPU* aot_core_fpu(CPUI386* cpu) {
  return cpu->fpu;
}

void aot_log(Aot* a, uint8_t* at, uint32_t size) {
  AotWrite* w = &a->log[a->logged++];
  w->at = at;
  w->old = aot_load(at, size);
  w->size = size;
}
