// The P20 Player's touch panel (sl6806_touch.c). Coordinates are the
// controller's, in the panel's portrait frame: x 0..239 across, y 0..~286 down.
#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
  int down;
  int16_t x, y;
} SL6806Touch;

// Resets the controller and finds it on the bus: 1 when it answered, with its
// chip id.
int sl6806_touch_begin(uint8_t* chip_id);
// The finger now: 1 when the read went through (t->down says whether a finger
// is on the panel).
int sl6806_touch_read(SL6806Touch* t);

#ifdef __cplusplus
}
#endif
