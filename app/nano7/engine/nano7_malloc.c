/* The app's malloc: best fit with immediate merging. newlib's needed about
 * 500 KB more of the heap for the same game, which the device does not have.
 *
 * A block is a size word followed by the payload; a free block also holds its
 * list links and repeats its size in its last word, for the block after it to
 * merge with. The space above s_top is free and in no list. */
#include <errno.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

extern void *_sbrk(ptrdiff_t incr);

#define WORD sizeof(size_t)
#define ALIGN (2 * WORD)
#define MIN_BLOCK (4 * WORD)
#define PREV_USED ((size_t)1)
#define SMALL 64 /* lists of one size each, for blocks under SMALL * ALIGN */
#define BINS (SMALL + 4 * 24)
#ifndef HEAP_STEP
#define HEAP_STEP 4096 /* the break moves in steps of this, or exactly when a step does not fit */
#endif

typedef struct block {
    size_t head; /* size | PREV_USED */
    struct block *next, *prev;
} block_t;

static block_t *s_bins[BINS];
static uint32_t s_map[(BINS + 31) / 32];
static char *s_start, *s_top, *s_end;

static size_t size_of(const block_t *b) { return b->head & ~PREV_USED; }
static block_t *at(void *p, size_t off) { return (block_t *)((char *)p + off); }
static void *payload(block_t *b) { return (char *)b + WORD; }
static block_t *block_of(void *p) { return (block_t *)((char *)p - WORD); }

static unsigned bin_of(size_t size)
{
    size_t units = size / ALIGN;
    if (units < SMALL)
        return (unsigned)units;
    unsigned log = 31 - __builtin_clz((uint32_t)units); /* >= 6 */
    unsigned bin = SMALL + (log - 6) * 4 + ((units >> (log - 2)) & 3);
    return bin < BINS ? bin : BINS - 1;
}

static void unlink_free(block_t *b)
{
    unsigned i = bin_of(size_of(b));
    if (b->next)
        b->next->prev = b->prev;
    if (b->prev)
        b->prev->next = b->next;
    else if (!(s_bins[i] = b->next))
        s_map[i / 32] &= ~(1u << (i % 32));
}

/* b's neighbours are both in use. */
static void add_free(block_t *b, size_t size)
{
    unsigned i = bin_of(size);
    b->head = size | PREV_USED;
    *(size_t *)((char *)b + size - WORD) = size;
    at(b, size)->head &= ~PREV_USED;
    b->prev = NULL;
    b->next = s_bins[i];
    if (b->next)
        b->next->prev = b;
    s_bins[i] = b;
    s_map[i / 32] |= 1u << (i % 32);
}

/* Returns a block of `size` bytes to the free space, merging its neighbours. */
static void release(block_t *b, size_t size)
{
    if (!(b->head & PREV_USED)) {
        size_t before = ((size_t *)b)[-1];
        b = (block_t *)((char *)b - before);
        unlink_free(b);
        size += before;
    }
    if ((char *)b + size == s_top) {
        s_top = (char *)b;
        return;
    }
    block_t *after = at(b, size);
    size_t n = size_of(after);
    /* `after` is free when the block behind it says so; it is never last. */
    if ((char *)after + n != s_top && !(at(after, n)->head & PREV_USED)) {
        unlink_free(after);
        size += n;
    }
    add_free(b, size);
}

/* The smallest free block of at least `size` bytes, taken off its list. */
static block_t *take(size_t size)
{
    for (unsigned i = bin_of(size); i < BINS; i++) {
        if (!(s_map[i / 32] >> (i % 32))) {
            i |= 31;
            continue;
        }
        block_t *best = NULL;
        for (block_t *b = s_bins[i]; b; b = b->next)
            if (size_of(b) >= size && (!best || size_of(b) < size_of(best))) {
                best = b;
                if (size_of(b) == size)
                    break;
            }
        if (best) {
            unlink_free(best);
            return best;
        }
    }
    return NULL;
}

/* Makes room for `size` bytes above s_top. */
static int reserve(size_t size)
{
    if (!s_top) {
        char *start = _sbrk(0);
        if (start == (char *)-1)
            return 0;
        /* Payloads are ALIGNed, so size words sit one word below. */
        size_t pad = (ALIGN - WORD - (uintptr_t)start) & (ALIGN - 1);
        if (_sbrk((ptrdiff_t)pad) == (void *)-1)
            return 0;
        s_start = s_top = s_end = start + pad;
    }
    size_t have = (size_t)(s_end - s_top);
    if (size <= have)
        return 1;
    size_t more = size - have, rounded = (more + HEAP_STEP - 1) & ~(size_t)(HEAP_STEP - 1);
    if (_sbrk((ptrdiff_t)rounded) == (void *)-1) {
        if (_sbrk((ptrdiff_t)more) == (void *)-1)
            return 0;
        rounded = more;
    }
    s_end += rounded;
    return 1;
}

static size_t block_size(size_t n) /* 0: too large */
{
    if (n > PTRDIFF_MAX / 2)
        return 0;
    size_t size = (n + WORD + ALIGN - 1) & ~(ALIGN - 1);
    return size < MIN_BLOCK ? MIN_BLOCK : size;
}

/* Cuts used block b down to `size`, freeing the rest. */
static void trim(block_t *b, size_t size)
{
    size_t whole = size_of(b);
    if (whole - size < MIN_BLOCK)
        return;
    b->head = size | (b->head & PREV_USED);
    block_t *rest = at(b, size);
    rest->head = (whole - size) | PREV_USED;
    release(rest, whole - size);
}

void *malloc(size_t n)
{
    size_t size = block_size(n);
    block_t *b = size ? take(size) : NULL;
    if (b) {
        at(b, size_of(b))->head |= PREV_USED;
        trim(b, size);
        return payload(b);
    }
    if (!size || !reserve(size)) {
        errno = ENOMEM;
        return NULL;
    }
    b = (block_t *)s_top;
    s_top += size;
    b->head = size | PREV_USED; /* nothing free ever borders s_top */
    return payload(b);
}

void free(void *p)
{
    if (p)
        release(block_of(p), size_of(block_of(p)));
}

size_t malloc_usable_size(void *p) { return p ? size_of(block_of(p)) - WORD : 0; }

void *realloc(void *p, size_t n)
{
    if (!p)
        return malloc(n);
    if (!n) {
        free(p);
        return NULL;
    }
    size_t size = block_size(n);
    if (!size) {
        errno = ENOMEM;
        return NULL;
    }
    block_t *b = block_of(p);
    size_t old = size_of(b);
    if (size > old) {
        block_t *after = at(b, old);
        if ((char *)after == s_top) {
            if (reserve(size - old)) {
                s_top += size - old;
                b->head = size | (b->head & PREV_USED);
                return p;
            }
        } else {
            size_t next = size_of(after);
            if ((char *)after + next != s_top && !(at(after, next)->head & PREV_USED) &&
                old + next >= size) {
                unlink_free(after);
                b->head = (old + next) | (b->head & PREV_USED);
                at(b, old + next)->head |= PREV_USED;
                trim(b, size);
                return p;
            }
        }
        void *q = malloc(n);
        if (q) {
            memcpy(q, p, old - WORD);
            free(p);
        }
        return q;
    }
    trim(b, size);
    return p;
}

void *calloc(size_t count, size_t each)
{
    size_t n;
    if (__builtin_mul_overflow(count, each, &n)) {
        errno = ENOMEM;
        return NULL;
    }
    void *p = malloc(n);
    /* GCC folds malloc+memset into a calloc call, which is this function. */
    __asm__ volatile("" : : "r"(p) : "memory");
    if (p)
        memset(p, 0, n);
    return p;
}

void *memalign(size_t align, size_t n)
{
    if (align <= ALIGN)
        return malloc(n);
    if (!block_size(n) || align > PTRDIFF_MAX / 4) {
        errno = ENOMEM;
        return NULL;
    }
    char *p = malloc(n + align + MIN_BLOCK);
    if (!p)
        return NULL;
    block_t *b = block_of(p);
    char *q = p;
    if ((uintptr_t)p & (align - 1)) {
        q = (char *)(((uintptr_t)p + MIN_BLOCK + align - 1) & ~(uintptr_t)(align - 1));
        size_t lead = (size_t)(q - p);
        block_of(q)->head = (size_of(b) - lead) | PREV_USED;
        b->head = lead | (b->head & PREV_USED);
        release(b, lead);
    }
    trim(block_of(q), block_size(n));
    return q;
}

/* newlib's own calls (stdio, operator new through libstdc++). */
struct _reent;
void *_malloc_r(struct _reent *r, size_t n) { (void)r; return malloc(n); }
void _free_r(struct _reent *r, void *p) { (void)r; free(p); }
void *_calloc_r(struct _reent *r, size_t c, size_t e) { (void)r; return calloc(c, e); }
void *_realloc_r(struct _reent *r, void *p, size_t n) { (void)r; return realloc(p, n); }
void *_memalign_r(struct _reent *r, size_t a, size_t n) { (void)r; return memalign(a, n); }
