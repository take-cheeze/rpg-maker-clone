// The card written over the USB cable (scripts/cardputer/sd_upload.py).
#pragma once

// Listens for the host's hello for a moment after boot; when it comes, serves
// the card until the host says to quit (which restarts the board).
void cardputer_upload_poll();
