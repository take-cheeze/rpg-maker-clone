- The web page deploys again: its Asyncify build, for browsers without JSPI, had grown past Cloudflare Pages' 25 MiB
  per-file limit. Its natives and runtime are now compiled for the smallest size, with a lighter stack-overflow check.
