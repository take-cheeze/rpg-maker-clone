// The [Wio] texts of wio_msg_table.inc and the line they make. This object is
// cold (qspi_xip.rb COLD_OBJECTS), so its texts are read from QSPI when a line
// is written.
#include "wio_msg.h"

#include <cstdarg>
#include <cstdio>

#include "wio_game.h"

namespace {

#define WIO_MSG_ENTRY(id, text) text,
const char* const kWioMsgTexts[] = {
#include "wio_msg_table.inc"
};
#undef WIO_MSG_ENTRY

}  // namespace

void wio_msg_logf(WioMsgId id, ...) {
  char buf[256];
  va_list ap;
  va_start(ap, id);
  const int n = std::vsnprintf(buf, sizeof(buf), kWioMsgTexts[id], ap);
  va_end(ap);
  if (n > 0)
    wio_log_write(buf, static_cast<size_t>(n) < sizeof(buf)
                           ? static_cast<size_t>(n)
                           : sizeof(buf) - 1);
}
