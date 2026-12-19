-   The V99 engine keeps image-sized allocations in their own region when linked with `--wrap=malloc,free,realloc,calloc`,
  so small allocations no longer fragment the space they need.
