/*
 * JoJo's Bizarre Adventure: Eyes of Heaven (BLJS10318) -- per-title hooks.
 *
 * main.cpp (shared with the other ps3recomp ports) calls these at fixed points
 * in the frame clock and at boot. Nothing title-specific is needed to boot, so
 * they start empty; renderer helpers (camera history for frame generation,
 * GPU offloads of SPU jobs) go here once the title's addresses are known.
 */


void jojo_heartbeat_frame(void) {}
void jojo_gpu_light_install(void) {}
void jojo_gpu_ssao_install(void) {}
void jojo_edge_watch_install(void) {}


/* JOJO_PEEK=<ea>:<len>[,<ea>:<len>...] + JOJO_PEEK_AT=<seconds>[,<seconds>...]:
 * hex-dump guest memory at those run times (own thread, timed from the first frame tick) (bring-up
 * diagnostics: SPURS job chain / event flag state at a stall). */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
extern uint8_t* vm_base;
static double jojo_now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec / 1e9; }
static void jojo_peek(void)
{
    static int init; static double t0; static const char *spec, *at;
    static double times[16]; static int nt, next;
    if (!init) {
        init = 1; t0 = jojo_now(); spec = getenv("JOJO_PEEK"); at = getenv("JOJO_PEEK_AT");
        if (spec && at) for (const char* p = at; *p && nt < 16; ) { times[nt++] = atof(p); while (*p && *p != ',') p++; if (*p) p++; }
    }
    if (!spec || next >= nt || jojo_now() - t0 < times[next] || !vm_base) return;
    fprintf(stderr, "[peek] t=%.1f s\n", times[next++]);
    for (const char* p = spec; *p; ) {
        /* "@<ea>[+<off>]": dump at (the big-endian u32 stored at ea) + off --
         * for heap objects that move between runs but are reachable from a
         * fixed one (SPURS workload args). */
        int ind = (*p == '@'); if (ind) p++;
        uint32_t ea = (uint32_t)strtoul(p, (char**)&p, 16), len = 0x40;
        if (ind) {
            const uint8_t* q = vm_base + ea;
            uint32_t off = (*p == '+') ? (uint32_t)strtoul(p + 1, (char**)&p, 16) : 0;
            ea = ((uint32_t)q[0] << 24 | (uint32_t)q[1] << 16 | (uint32_t)q[2] << 8 | q[3]) + off;
            fprintf(stderr, "[peek] -> 0x%08X\n", ea);
        }
        if (*p == ':') len = (uint32_t)strtoul(p + 1, (char**)&p, 0);
        for (uint32_t o = 0; o < len; o += 16) {
            fprintf(stderr, "[peek] %08X:", ea + o);
            for (int i = 0; i < 16; i += 4) {
                const uint8_t* b = vm_base + ea + o + i;
                fprintf(stderr, " %02X%02X%02X%02X", b[0], b[1], b[2], b[3]);
            }
            fputc('\n', stderr);
        }
        while (*p && *p != ',') p++;
        if (*p) p++;
    }
    fflush(stderr);
}

/* The dumps run on their own host thread: the frame clock stops ticking when
 * the guest stalls, which is exactly when a dump is wanted. */
#include <pthread.h>
#include <unistd.h>
/* JOJO_DUMP=<lo hex>-<hi hex>@<seconds>:<file>: write guest memory [lo,hi) raw to <file> once, at that run
 * time (same clock as JOJO_PEEK) -- offline search of live game state (nus3 group volumes). */
static void jojo_dump(void)
{
    /* JOJO_DUMP=<lo>-<hi>@<t1>[,<t2>...]:<file>: raw dump of [lo,hi) at each time, to <file>.<i> */
    static int init, nt, next; static double t0, ts[16]; static uint32_t lo, hi; static char file[512];
    if (!init) { init = 1; t0 = jojo_now(); const char* e = getenv("JOJO_DUMP"); if (!e) return;
        char* p; lo = (uint32_t)strtoul(e, &p, 16); if (*p == '-') hi = (uint32_t)strtoul(p + 1, &p, 16);
        if (*p == '@') { p++; while (nt < 16) { ts[nt++] = strtod(p, &p); if (*p == ',') p++; else break; } }
        if (*p == ':') snprintf(file, sizeof file, "%s", p + 1); }
    if (!vm_base || !file[0] || hi <= lo || next >= nt || jojo_now() - t0 < ts[next]) return;
    char fn[600]; snprintf(fn, sizeof fn, "%s.%d", file, next);
    FILE* f = fopen(fn, "wb");
    if (f) { fwrite(vm_base + lo, 1, hi - lo, f); fclose(f); }
    fprintf(stderr, "[dump] t=%.0f 0x%08X-0x%08X -> %s (%s)\n", ts[next], lo, hi, fn, f ? "ok" : "FAILED");
    next++;
}
static void jojo_poke(void)
{
    static int init, n; static double t0, at; static uint32_t ea[32], val[32];
    if (!init) { init = 1; t0 = jojo_now(); const char* e = getenv("JOJO_POKE"); char* p = (char*)e;
        while (p && *p && n < 32) { ea[n] = (uint32_t)strtoul(p, &p, 16); if (*p != '=') break;
            val[n++] = (uint32_t)strtoul(p + 1, &p, 16); if (*p == ',') p++; else break; }
        at = (p && *p == '@') ? atof(p + 1) : 0; if (n) fprintf(stderr, "[poke] %d word(s) from %.0f s\n", n, at); }
    if (!n || !vm_base || jojo_now() - t0 < at) return;
    for (int i = 0; i < n; i++) { uint8_t* b = vm_base + ea[i];
        b[0] = (uint8_t)(val[i] >> 24); b[1] = (uint8_t)(val[i] >> 16); b[2] = (uint8_t)(val[i] >> 8); b[3] = (uint8_t)val[i]; }
}
static void* jojo_peek_thread(void* a) { (void)a; for (;;) { jojo_peek(); jojo_dump(); jojo_poke(); usleep(100000); } return 0; }
/* JOJO_VSYNC_INTERVAL=1|2 (default: the game's own, 2 = 30 fps): vblanks per flip.
 * The game's frame limiter (NU::System::VSync, a static object at 0x026CDF18)
 * flips once the VSync thread's vblank count since the last flip exceeds the
 * u64 at +0x10, which init sets to interval - 1 = 1 (func_013E0E74); +0x18 then
 * holds the refresh rate as a float (59.94). Written once that init is seen, so
 * the game's own setter runs first. Whether the game's logic is per frame (and
 * so runs fast at 60) is what this switch exists to find out. */
#define JOJO_VSYNC_OBJ 0x026CDF18u
static void jojo_vsync_interval(void)
{
    static int want = -1, done;
    if (want < 0) { const char* e = getenv("JOJO_VSYNC_INTERVAL"); want = e ? atoi(e) : 0; if (want < 1 || want > 4) want = 0; }
    if (!want || !vm_base) return;
    const uint8_t* o = vm_base + JOJO_VSYNC_OBJ;
    const uint32_t rate = (uint32_t)o[0x18] << 24 | (uint32_t)o[0x19] << 16 | (uint32_t)o[0x1A] << 8 | o[0x1B];
    const uint32_t cur  = (uint32_t)o[0x14] << 24 | (uint32_t)o[0x15] << 16 | (uint32_t)o[0x16] << 8 | o[0x17];
    if (rate != 0x426FC28Fu || cur == 0xFFFFFFFFu) return;          /* not initialised yet */
    uint8_t* w = vm_base + JOJO_VSYNC_OBJ + 0x14;                    /* low word of the u64 */
    const uint32_t v = (uint32_t)(want - 1);
    if (cur == v) return;   /* the game re-sets it per scene: hold it every tick */
    w[0] = (uint8_t)(v >> 24); w[1] = (uint8_t)(v >> 16); w[2] = (uint8_t)(v >> 8); w[3] = (uint8_t)v;
    if (done++ < 8) fprintf(stderr, "[jojo] vsync interval %d (was %u): %s\n", want, cur + 1, want == 1 ? "60 fps pacing" : "game pacing");
}


/* JOJO_CADENCE=1: the game's own frame cadence. Watches the frame counter of
 * NU::System::VSync (u64 at +0 of 0x026CDF18) from the frame clock and every
 * 10 s prints how far apart new game frames were: what the player sees,
 * whatever the present count says. */
static void jojo_cadence(void)
{
    static int on = -1; static uint64_t last; static double tl, t0; static unsigned hist[201], n, over40, over50, over70; static double longest;
    if (on < 0) on = getenv("JOJO_CADENCE") ? 1 : 0;
    if (!on || !vm_base) return;
    const uint8_t* o = vm_base + JOJO_VSYNC_OBJ;
    uint64_t f = 0; for (int i = 0; i < 8; i++) f = f << 8 | o[i];
    if (f == last) return;
    const double t = jojo_now();
    if (tl > 0.0 && f > last && f - last < 1000) {
        const double ms = (t - tl) * 1e3;
        hist[ms < 200.0 ? (int)ms : 200]++; n++;
        if (ms > 40.0) over40++; if (ms > 50.0) over50++; if (ms > 70.0) over70++;
        if (ms > longest) longest = ms;
    }
    last = f; tl = t; if (t0 <= 0.0) t0 = t;
    if (t - t0 >= 10.0 && n) {
        unsigned acc = 0; int med = -1, p95 = -1;
        for (int i = 0; i <= 200; i++) { acc += hist[i]; if (med < 0 && acc * 2 >= n) med = i; if (p95 < 0 && acc * 20 >= n * 19u) p95 = i; }
        fprintf(stderr, "[cadence] %.1f game frames/s, gap median %d ms, p95 %d ms, longest %.0f ms, >40ms %u, >50ms %u, >70ms %u\n",
                n / (t - t0), med + 1, p95 + 1, longest, over40, over50, over70);
        memset(hist, 0, sizeof hist); n = over40 = over50 = over70 = 0; longest = 0.0; t0 = t;
    }
}

void jojo_gclock_frame(void) {}
void jojo_cam_poll(void)   /* called by main.cpp's frame clock every tick */
{
    jojo_vsync_interval();
    jojo_cadence();
    static int started;
    if (!started) { started = 1; jojo_peek(); if (getenv("JOJO_PEEK")) { pthread_t t; pthread_create(&t, 0, jojo_peek_thread, 0); pthread_detach(t); } }
}
