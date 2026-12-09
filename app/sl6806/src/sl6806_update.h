// UPDATE: a new firmware over the USB serial port (sl6806_update.cxx).
#pragma once

// Serves scripts/sl6806/serial_upload.rb's requests on the port. Restarts into
// the new firmware when told to; true when the host sent it back to the game,
// false when the protocol broke off.
bool sl6806_update_run();

// While true (the upload protocol has the port), the [SL6806] log is dropped.
extern bool sl6806_log_muted;
