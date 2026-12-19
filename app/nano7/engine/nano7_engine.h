/* Shared by the nano app's newlib layer (nano7_libc.c) and its main.cxx. */
#pragma once

#include <stddef.h>
#include <stdint.h>

#define NANO7_DATA_DIR "/Apps/Data/RPG2k"
#define NANO7_LOG_PATH NANO7_DATA_DIR "/rpg2k.log"

#ifdef __cplusplus
extern "C" {
#endif

/* Takes the heap from the OS; its size in bytes, 0 when there is none. */
uint32_t nano7_heap_init(void);
uint32_t nano7_heap_used(void);
void nano7_log_write(const char* s, size_t n);
void nano7_logf(const char* fmt, ...) __attribute__((format(printf, 1, 2)));
void nano7_log_flush(void);
/* Defined by main.cxx: shows the reason and does not return. */
__attribute__((noreturn)) void nano7_fatal(const char* what, int code);

#ifdef __cplusplus
}
#endif
