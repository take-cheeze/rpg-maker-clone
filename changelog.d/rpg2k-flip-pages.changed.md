- RPG Maker 2000/2003: maps whose events animate by flipping pages, or that show many still events, take far fewer
  instructions per frame: a page an event flips to is decoded once, still events are drawn from their packed record, and
  an event that has not moved is not recorded again.
