- RPG2000: the first map reads each common event's trigger straight from the
  database, and decodes only the auto-start and parallel ones. On Nepheshel's
  500-event table, the first map no longer creates about 900 short-lived
  objects, and the Wio's peak heap on a map drops by 5 to 17 KB.
