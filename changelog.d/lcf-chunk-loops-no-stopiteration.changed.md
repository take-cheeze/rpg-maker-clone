- LCF record and table-row reads no longer rescue `StopIteration` around their
  chunk loops, which nothing raises; this trims the Wio firmware.
