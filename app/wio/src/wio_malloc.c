/* HEAP_FRAGMENTATION: the firmware's malloc is app/nano7's best-fit one. newlib-nano's left tens of KB of the heap free
 * in pieces too small to reuse on large maps. */
#include <malloc.h>

/* wio_heapwalk.cxx has its own malloc, over the _r entry points below. */
#ifdef WIO_HEAPWALK_MALLOC
#define malloc wio_malloc
#define free wio_free
#define realloc wio_realloc
#define calloc wio_calloc
#endif

/* _sbrk is cheap here and the last KB matter, so the break moves only as far as asked. */
#define HEAP_STEP 8
#include "../../nano7/engine/nano7_malloc.c"

struct mallinfo mallinfo(void)
{
    struct mallinfo mi = {0};
    size_t free_bytes = (size_t)(s_end - s_top);
    for (unsigned i = 0; i < BINS; i++)
        for (block_t *b = s_bins[i]; b; b = b->next)
            free_bytes += size_of(b);
    mi.arena = (size_t)(s_end - s_start);
    mi.fordblks = free_bytes;
    mi.uordblks = mi.arena - free_bytes;
    return mi;
}
