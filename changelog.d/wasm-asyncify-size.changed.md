- The browser page's fallback build (for browsers without JSPI) compiles and links the Ruby runtime for size, keeping
  `asyncify/index.wasm` below Cloudflare Pages' 25 MiB per-file limit.
