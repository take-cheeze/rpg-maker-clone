- **`Win32API` DLLs follow pointers inside strings** (`[buffer].pack('p')`, `unpack('p')`), and take callbacks: another
  DLL's function from `GetProcAddress`, or machine code called through `CallWindowProc`. `RtlMoveMemory` copies between
  strings and addresses, also without a DLL host.
