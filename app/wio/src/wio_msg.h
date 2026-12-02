// Log formats of the [Wio] lines, kept in QSPI flash: a line names its id, and
// the text is in wio_msg_table.inc, read by wio_msg.cxx (its object is a
// COLD_OBJECTS entry in app/wio/qspi_xip.py).
#pragma once

#include <cstdint>

enum WioMsgId : uint16_t {
#define WIO_MSG_ENTRY(id, text) id,
#include "wio_msg_table.inc"
#undef WIO_MSG_ENTRY
  kWioMsgCount
};

// The line the id's text makes from the arguments, as wio_logf writes it (the
// serial port or Renode's log). The arguments must match the text's
// conversions; the compiler cannot check them.
void wio_msg_logf(WioMsgId id, ...);
