- **RPG Maker XP saves load again.** `File#mtime` answers for an open save
  file, and `Marshal.load` reads a file byte by byte: it took bytes that look
  like one UTF-8 character as a single byte and stopped at "Unsupported type".
