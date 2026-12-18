/* The newlib system layer for the nano app: heap, files and the log.
 *
 * - The heap is one hb_os_alloc block (the resident's aux block, so it is freed
 *   when the app is unloaded) handed out through _sbrk to the app's malloc (nano7_malloc.c).
 * - The SDK can only read or write a whole file, so a file is read into memory
 *   on open and a written file goes to disk on close.
 * - stdout/stderr go to a log written to LOG_PATH. */
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/times.h>

#include "hb_heap.h"
#include "hb_sdk.h"
#include "nano7_engine.h"

#undef errno
extern int errno;

/* ---- heap ---- */

static uint8_t *s_heap, *s_heap_end, *s_brk;

/* Left to the OS. The largest free block is about 4 MB and a game uses over 3. */
#define OS_RESERVE (512u << 10)
#define HEAP_MAX (48u << 20)

uint32_t nano7_heap_init(void)
{
    uint32_t want = hb_os_heap_largest();
    if (HB_APP_AUX_BLOCK) {
        hb_os_free(HB_APP_AUX_BLOCK);
        HB_APP_AUX_BLOCK = NULL;
        want = hb_os_heap_largest();
    }
    want = want > OS_RESERVE ? want - OS_RESERVE : 0;
    if (want > HEAP_MAX)
        want = HEAP_MAX;
    want &= ~0xffffu;
    s_heap = want ? (uint8_t *)hb_os_alloc(want) : NULL;
    if (!s_heap)
        return 0;
    HB_APP_AUX_BLOCK = s_heap;
    s_brk = s_heap;
    s_heap_end = s_heap + want;
    return want;
}

uint32_t nano7_heap_used(void) { return (uint32_t)(s_brk - s_heap); }

void *_sbrk(ptrdiff_t incr)
{
    uint8_t *old = s_brk;
    if (!s_heap || s_brk + incr > s_heap_end || s_brk + incr < s_heap) {
        errno = ENOMEM;
        return (void *)-1;
    }
    s_brk += incr;
    return old;
}

/* ---- log ---- */

#define LOG_CAP (64u * 1024u)
static char s_log[LOG_CAP];
static uint32_t s_log_len;
static int s_log_dirty;

void nano7_log_write(const char *s, size_t n)
{
    if (n > LOG_CAP / 2)
        n = LOG_CAP / 2;
    if (s_log_len + n > LOG_CAP) {
        /* Keep the newer half: the start of the boot is in the first flush. */
        memmove(s_log, s_log + LOG_CAP / 2, s_log_len - LOG_CAP / 2);
        s_log_len -= LOG_CAP / 2;
    }
    memcpy(s_log + s_log_len, s, n);
    s_log_len += n;
    s_log_dirty = 1;
}

void nano7_logf(const char *fmt, ...)
{
    char buf[256];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, sizeof buf, fmt, ap);
    va_end(ap);
    if (n > (int)sizeof buf - 1)
        n = sizeof buf - 1;
    if (n > 0)
        nano7_log_write(buf, (size_t)n);
}

void nano7_log_flush(void)
{
    if (s_log_dirty && hb_fs_write(NANO7_LOG_PATH, s_log, s_log_len))
        s_log_dirty = 0;
}

/* ---- files ---- */

#define MAX_FILES 16
#define FD_BASE 3

typedef struct {
    int used, writable;
    char path[192];
    uint8_t *data;
    uint32_t size, cap, pos;
} nfile_t;

static nfile_t s_files[MAX_FILES];

static nfile_t *get_file(int fd)
{
    if (fd < FD_BASE || fd >= FD_BASE + MAX_FILES || !s_files[fd - FD_BASE].used) {
        errno = EBADF;
        return NULL;
    }
    return &s_files[fd - FD_BASE];
}

/* "a/./b" and "a//b" as the OS wants them: it does no normalisation. The game
 * driver (app/wio/src/wio_game.cxx) names its files under /rom. */
static int norm_path(const char *in, char *out, size_t cap)
{
    size_t o = 0;
    if (!strncmp(in, "/rom", 4) && (in[4] == '/' || !in[4])) {
        o = sizeof(NANO7_DATA_DIR) - 1;
        if (o >= cap)
            return -1;
        memcpy(out, NANO7_DATA_DIR, o);
        in += 4;
    }
    for (const char *p = in; *p;) {
        if (p[0] == '/' && (p[1] == '/' || (p[1] == '.' && (p[2] == '/' || !p[2])))) {
            p += p[1] == '/' ? 1 : 2;
            continue;
        }
        if (o + 1 >= cap)
            return -1;
        out[o++] = *p++;
    }
    if (o > 1 && out[o - 1] == '/')
        --o;
    out[o] = 0;
    return 0;
}

static int load_file(nfile_t *f)
{
    uint32_t size = hb_fs_size(f->path);
    if (size == 0)
        return hb_fs_exists(f->path) && !hb_fs_is_dir(f->path) ? 0 : -1;
    f->data = malloc(size);
    if (!f->data)
        return -1;
    f->cap = size;
    f->size = hb_fs_read(f->path, f->data, size);
    return f->size == size ? 0 : -1;
}

int _open(const char *path, int flags, ...)
{
    int i;
    for (i = 0; i < MAX_FILES && s_files[i].used; i++)
        ;
    if (i == MAX_FILES) {
        errno = EMFILE;
        return -1;
    }
    nfile_t *f = &s_files[i];
    memset(f, 0, sizeof *f);
    if (norm_path(path, f->path, sizeof f->path) < 0) {
        errno = ENAMETOOLONG;
        return -1;
    }
    int acc = flags & O_ACCMODE;
    f->writable = acc != O_RDONLY;
    if (!(flags & O_TRUNC) || acc == O_RDONLY) {
        if (load_file(f) < 0) {
            free(f->data);
            if (acc == O_RDONLY || !(flags & O_CREAT) || hb_fs_is_dir(f->path)) {
                errno = hb_fs_is_dir(f->path) ? EISDIR : ENOENT;
                return -1;
            }
            f->data = NULL;
            f->size = f->cap = 0;
        }
    }
    if (flags & O_APPEND)
        f->pos = f->size;
    f->used = 1;
    return FD_BASE + i;
}

int _close(int fd)
{
    if (fd < FD_BASE)
        return 0;
    nfile_t *f = get_file(fd);
    if (!f)
        return -1;
    int rc = 0;
    if (f->writable && !hb_fs_write(f->path, f->data ? f->data : (uint8_t *)"", f->size)) {
        nano7_logf("[nano7] write failed: %s\n", f->path);
        errno = EIO;
        rc = -1;
    }
    free(f->data);
    f->used = 0;
    return rc;
}

int _read(int fd, char *buf, int len)
{
    nfile_t *f = get_file(fd);
    if (!f)
        return -1;
    if (f->pos >= f->size || len <= 0)
        return 0;
    uint32_t n = f->size - f->pos;
    if (n > (uint32_t)len)
        n = (uint32_t)len;
    memcpy(buf, f->data + f->pos, n);
    f->pos += n;
    return (int)n;
}

int _write(int fd, const char *buf, int len)
{
    if (fd == 1 || fd == 2) {
        nano7_log_write(buf, (size_t)len);
        return len;
    }
    nfile_t *f = get_file(fd);
    if (!f)
        return -1;
    if (!f->writable) {
        errno = EBADF;
        return -1;
    }
    uint32_t end = f->pos + (uint32_t)len;
    if (end > f->cap) {
        uint32_t cap = f->cap ? f->cap : 4096;
        while (cap < end)
            cap *= 2;
        uint8_t *p = realloc(f->data, cap);
        if (!p) {
            errno = ENOSPC;
            return -1;
        }
        f->data = p;
        f->cap = cap;
    }
    if (f->pos > f->size)
        memset(f->data + f->size, 0, f->pos - f->size);
    memcpy(f->data + f->pos, buf, (size_t)len);
    f->pos = end;
    if (end > f->size)
        f->size = end;
    return len;
}

int _lseek(int fd, int off, int whence)
{
    nfile_t *f = get_file(fd);
    if (!f)
        return -1;
    long base = whence == SEEK_SET ? 0 : whence == SEEK_CUR ? (long)f->pos : (long)f->size;
    if (base + off < 0) {
        errno = EINVAL;
        return -1;
    }
    f->pos = (uint32_t)(base + off);
    return (int)f->pos;
}

int _fstat(int fd, struct stat *st)
{
    memset(st, 0, sizeof *st);
    if (fd < FD_BASE) {
        st->st_mode = S_IFCHR;
        return 0;
    }
    nfile_t *f = get_file(fd);
    if (!f)
        return -1;
    st->st_mode = S_IFREG | 0644;
    st->st_size = f->size;
    return 0;
}

int _stat(const char *path, struct stat *st)
{
    char p[192];
    memset(st, 0, sizeof *st);
    if (norm_path(path, p, sizeof p) < 0) {
        errno = ENAMETOOLONG;
        return -1;
    }
    if (hb_fs_is_dir(p)) {
        st->st_mode = S_IFDIR | 0755;
        return 0;
    }
    if (!hb_fs_exists(p)) {
        errno = ENOENT;
        return -1;
    }
    st->st_mode = S_IFREG | 0644;
    st->st_size = hb_fs_size(p);
    return 0;
}

int stat(const char *path, struct stat *st) { return _stat(path, st); }
int lstat(const char *path, struct stat *st) { return _stat(path, st); }

int _unlink(const char *path)
{
    char p[192];
    if (norm_path(path, p, sizeof p) < 0 || !hb_fs_remove(p)) {
        errno = ENOENT;
        return -1;
    }
    return 0;
}

int _rename(const char *from, const char *to)
{
    /* No rename in the SDK: copy, then remove. */
    char a[192], b[192];
    if (norm_path(from, a, sizeof a) < 0 || norm_path(to, b, sizeof b) < 0) {
        errno = ENAMETOOLONG;
        return -1;
    }
    uint32_t size = hb_fs_size(a);
    uint8_t *buf = malloc(size ? size : 1);
    if (!buf || hb_fs_read(a, buf, size) != size || !hb_fs_write(b, buf, size)) {
        free(buf);
        errno = EIO;
        return -1;
    }
    free(buf);
    hb_fs_remove(a);
    return 0;
}

int rename(const char *from, const char *to) { return _rename(from, to); }

int mkdir(const char *path, mode_t mode)
{
    (void)mode;
    return hb_fs_mkdir(path) ? 0 : -1;
}

int _isatty(int fd) { return fd < FD_BASE; }
int _getpid(void) { return 1; }

int _kill(int pid, int sig)
{
    (void)pid;
    (void)sig;
    errno = EINVAL;
    return -1;
}

int _gettimeofday(struct timeval *tv, void *tz)
{
    (void)tz;
    uint32_t us = hb_time_uptime_us();
    tv->tv_sec = us / 1000000u;
    tv->tv_usec = us % 1000000u;
    return 0;
}

clock_t _times(struct tms *t)
{
    clock_t c = (clock_t)hb_time_uptime_ms();
    if (t) {
        t->tms_utime = c;
        t->tms_stime = t->tms_cutime = t->tms_cstime = 0;
    }
    return c;
}

void _exit(int code)
{
    nano7_fatal("exit", code);
}

/* ---- C++ runtime odds and ends ---- */

void *__dso_handle;
void _init(void) {}
void _fini(void) {}
