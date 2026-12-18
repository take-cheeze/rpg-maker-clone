/* The nano app under qemu-arm: the SDK calls it makes, over Linux system calls,
 * and a driver that runs its frames and saves the framebuffer.
 *
 *   qemu-arm rpg2k_sim.elf ROOT FRAMES SHOT.ppm [FRAME:X:Y:FRAMES_HELD ...]
 *
 * ROOT stands for the iPod's volume. Touches are in panel coordinates. */
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "hb_heap.h"
#include "hb_sdk.h"
#include "hb_shared.h"
#include "hb_surface_input.h"
#include "nano7_engine.h"

#define PANEL_W 240
#define PANEL_H 432

static long sys(long n, long a, long b, long c, long d, long e, long f)
{
    register long r7 __asm__("r7") = n;
    register long r0 __asm__("r0") = a;
    register long r1 __asm__("r1") = b;
    register long r2 __asm__("r2") = c;
    register long r3 __asm__("r3") = d;
    register long r4 __asm__("r4") = e;
    register long r5 __asm__("r5") = f;
    __asm__ volatile("svc 0" : "+r"(r0)
                     : "r"(r7), "r"(r1), "r"(r2), "r"(r3), "r"(r4), "r"(r5)
                     : "memory");
    return r0;
}
#define SYS_exit 1
#define SYS_read 3
#define SYS_write 4
#define SYS_open 5
#define SYS_close 6
#define SYS_unlink 10
#define SYS_mkdir 39
#define SYS_mmap2 192
#define SYS_clock_gettime 263
#define SYS_statx 397

/* payload_entry zeroes .bss: what is set before it lives in .data. */
static const char *s_root __attribute__((section(".data"))) = 0;

static const char *host_path(const char *p)
{
    static char buf[512];
    strcpy(buf, s_root);
    strcat(buf, p);
    return buf;
}

struct statx_head {
    uint32_t mask, blksize;
    uint64_t attributes;
    uint32_t nlink, uid, gid;
    uint16_t mode, spare;
    uint64_t ino, size;
    uint8_t rest[208];
};

static int host_stat(const char *p, struct statx_head *st)
{
    return sys(SYS_statx, -100, (long)host_path(p), 0, 0x7ff, (long)st, 0) == 0;
}

bool hb_fs_exists(const char *p) { struct statx_head s; return host_stat(p, &s); }
bool hb_fs_is_dir(const char *p) { struct statx_head s; return host_stat(p, &s) && (s.mode & 0170000) == 0040000; }
uint32_t hb_fs_size(const char *p) { struct statx_head s; return host_stat(p, &s) && (s.mode & 0170000) == 0100000 ? (uint32_t)s.size : 0; }
bool hb_fs_remove(const char *p) { return sys(SYS_unlink, (long)host_path(p), 0, 0, 0, 0, 0) == 0; }
bool hb_fs_mkdir(const char *p) { return sys(SYS_mkdir, (long)host_path(p), 0755, 0, 0, 0, 0) == 0; }

uint32_t hb_fs_read(const char *p, void *buf, uint32_t max)
{
    long fd = sys(SYS_open, (long)host_path(p), 0, 0, 0, 0, 0), n;
    uint32_t got = 0;
    if (fd < 0)
        return 0;
    while (got < max && (n = sys(SYS_read, fd, (long)buf + got, max - got, 0, 0, 0)) > 0)
        got += (uint32_t)n;
    sys(SYS_close, fd, 0, 0, 0, 0, 0);
    return got;
}

static bool write_file(const char *path, const void *data, uint32_t size)
{
    long fd = sys(SYS_open, (long)path, 01101, 0644, 0, 0, 0); /* WRONLY|CREAT|TRUNC */
    if (fd < 0)
        return false;
    long n = sys(SYS_write, fd, (long)data, size, 0, 0, 0);
    sys(SYS_close, fd, 0, 0, 0, 0, 0);
    return n == (long)size;
}

bool hb_fs_write(const char *p, const void *data, uint32_t size)
{
    return write_file(host_path(p), data, size);
}

uint32_t hb_time_uptime_us(void)
{
    struct { long s, ns; } t;
    sys(SYS_clock_gettime, 1, (long)&t, 0, 0, 0, 0);
    return (uint32_t)(t.s * 1000000 + t.ns / 1000);
}
uint32_t hb_time_uptime_ms(void) { return hb_time_uptime_us() / 1000; }

/* The device's largest free block, as its Probe app reports it. */
uint32_t hb_os_heap_largest(void) { return 4u << 20; }
uint32_t hb_os_heap_free(void) { return 7u << 20; }
void *hb_os_alloc(uint32_t size)
{
    long p = sys(SYS_mmap2, 0, size, 3, 0x22, -1, 0);
    return (unsigned long)p > 0xfffff000ul ? 0 : (void *)p;
}
void hb_os_free(void *p) { (void)p; }

const uint8_t *hb_font8x8_glyph(char c)
{
    static const uint8_t box[8] = {0x7e, 0x42, 0x42, 0x42, 0x42, 0x42, 0x7e, 0};
    static const uint8_t none[8] = {0};
    return c == ' ' ? none : box;
}

static hb_spoint_t s_touch;
void hb_surface_touch_read(hb_spoint_t *p) { *p = s_touch; }

hb_shared_t *hb_shared;
void *payload_entry(int op, void *fb, int w, int h, hb_shared_t *sh);

static uint32_t s_fb[PANEL_W * PANEL_H];

static void shot(const char *path)
{
    static uint8_t ppm[32 + PANEL_W * PANEL_H * 3];
    static const char head[] = "P6\n240 432\n255\n";
    size_t n = sizeof head - 1;
    memcpy(ppm, head, n);
    for (int i = 0; i < PANEL_W * PANEL_H; i++) {
        ppm[n++] = s_fb[i] >> 16;
        ppm[n++] = s_fb[i] >> 8;
        ppm[n++] = s_fb[i];
    }
    write_file(path, ppm, n);
}

__attribute__((noreturn, used)) static void sim_main(long *sp)
{
    long argc = sp[0];
    char **argv = (char **)(sp + 1);
    static hb_shared_t sh;
    int rc = 2;
    if (argc >= 4) {
        s_root = argv[1];
        int frames = atoi(argv[2]);
        sh.magic = HB_SHARED_MAGIC;
        void (*frame)(void) = (void (*)(void))payload_entry(0, s_fb, PANEL_W, PANEL_H, &sh);
        sh.magic = HB_SHARED_MAGIC; /* payload_entry just zeroed .bss */
        for (int f = 0; f < frames; f++) {
            s_touch.down = 0;
            for (int a = 4; a < (int)argc; a++) {
                char *s = argv[a];
                int at = strtol(s, &s, 10), x = strtol(s + 1, &s, 10);
                int y = strtol(s + 1, &s, 10), held = strtol(s + 1, &s, 10);
                if (f >= at && f < at + held) {
                    s_touch.down = 1;
                    s_touch.x = x;
                    s_touch.y = y;
                }
            }
            frame();
        }
        /* .bss starts zeroed: the untouched bottom of the stack still is. */
        extern uint32_t nano7_stack[];
        uint32_t untouched = 0;
        while (!nano7_stack[untouched])
            untouched++;
        nano7_logf("[sim] stack untouched %u KB\n", (unsigned)(untouched * 4 >> 10));
        nano7_log_flush();
        shot(argv[3]);
        rc = 0;
    }
    for (;;)
        sys(SYS_exit, rc, 0, 0, 0, 0, 0);
}

__attribute__((naked, noreturn)) void _start(void)
{
    __asm__("mov r0, sp\n bl sim_main\n");
}
