- **Wio Terminal:** a stack that grows into the heap now stops with a fault (an MPU guard above the heap's top) instead
  of overwriting it, and the mrbbc firmware keeps a 4 KB stack reserve instead of 8 KB, which leaves that much more heap.
