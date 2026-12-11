- The mrbbc Wio firmware (`WIO_MRBBC=1`) runs the engine inside `mrbbc_run_status`,
  so the collector frees garbage; before, nothing was ever freed.
