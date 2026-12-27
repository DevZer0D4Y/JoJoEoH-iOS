/*
 * ppu_fs_dedupe.h -- a disc title's HDD install without a second copy of its data.
 *
 * A disc game copies some of its files from /dev_bdvd to an install folder on
 * the HDD at first boot (inFAMOUS 2: install1/infamous1.psarc_s,
 * install2/infamous2.psarc_s, the TV movies, ~2.4 GB, into
 * /dev_hdd0/game/<id>_INSTALL/USRDIR). Here both sides are files on the same
 * device, so the copy only costs space and time -- on a phone, gigabytes.
 *
 * When the guest opens a file for writing (create/truncate) at
 * <hdd0>/game/<x>_INSTALL/USRDIR/<rel> and the disc has PS3_GAME/USRDIR/<rel>,
 * its writes are compared with the disc file at the same offset instead of
 * being written. While everything matches nothing is stored; at close, if the
 * whole file matched, the install file becomes an APFS clone of the disc file
 * (no space; a symlink where cloning is not possible). The first write that
 * differs -- or a seek, read, stat or sync on the descriptor -- writes the
 * matched part out for real and the file goes on as a plain one, so the guest
 * always sees exactly what it wrote.
 *
 * PS3_INSTALL_DEDUPE=0 turns it off. Included by ppu_fs.cpp, which owns g_files.
 */
#pragma once
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#if defined(__APPLE__)
#  include <sys/clonefile.h>
#endif

/* ppu_vfs_root, FS_MAX and g_files come from ppu_fs.cpp, which includes this. */

struct FsDedupe {
    FILE*    src;          /* the disc file, NULL = not deduplicating */
    uint64_t pos;          /* bytes the guest has written (all matching) */
    uint64_t src_size;
    char     dst[1100];    /* the install file */
    char     srcp[1100];
};
static FsDedupe g_dd[FS_MAX];
static uint64_t g_dd_saved, g_dd_files;

static int dd_enabled(void)
{
    static int on = -1;
    if (on < 0) { const char* e = getenv("PS3_INSTALL_DEDUPE"); on = !(e && e[0] == '0'); }
    return on;
}

static void dd_on_open(int fd, const char* hpath, int oflags)
{
    if (fd < 0 || fd >= FS_MAX) return;
    g_dd[fd].src = nullptr;
    if (!dd_enabled() || !ppu_vfs_root) return;
    if ((oflags & O_ACCMODE) == O_RDONLY || (oflags & O_APPEND) || !(oflags & (O_CREAT | O_TRUNC))) return;
    const char* m = strstr(hpath, "_INSTALL/USRDIR/");
    if (!m || !strstr(hpath, "/game/")) return;
    const char* rel = m + strlen("_INSTALL/USRDIR/");
    char src[1100];
    snprintf(src, sizeof src, "%s/PS3_GAME/USRDIR/%s", ppu_vfs_root, rel);
    struct stat st;
    if (stat(src, &st) != 0 || (st.st_mode & S_IFMT) != S_IFREG || st.st_size <= 0) return;
    FILE* f = fopen(src, "rb");
    if (!f) return;
    g_dd[fd].src = f;
    g_dd[fd].pos = 0;
    g_dd[fd].src_size = (uint64_t)st.st_size;
    snprintf(g_dd[fd].dst, sizeof g_dd[fd].dst, "%s", hpath);
    snprintf(g_dd[fd].srcp, sizeof g_dd[fd].srcp, "%s", src);
}

/* Write what has matched so far into the real file and stop deduplicating. */
static void dd_materialize(int fd)
{
    if (fd < 0 || fd >= FS_MAX || !g_dd[fd].src) return;
    FsDedupe* d = &g_dd[fd];
    FILE* out = g_files[fd];
    fseek(d->src, 0, SEEK_SET);
    fseek(out, 0, SEEK_SET);
    static char buf[1 << 20];
    uint64_t left = d->pos;
    while (left) {
        const size_t want = left < sizeof buf ? (size_t)left : sizeof buf;
        const size_t got = fread(buf, 1, want, d->src);
        if (!got) break;
        fwrite(buf, 1, got, out);
        left -= got;
    }
    fclose(d->src);
    d->src = nullptr;
    if (d->pos) fprintf(stderr, "[fs] install copy %s differs from the disc after %llu bytes: written normally\n",
                        d->dst, (unsigned long long)d->pos);
}

/* A write on a deduplicating descriptor: 1 = it matched the disc and is
 * accounted for, 0 = the caller writes it (the descriptor is a plain file now). */
static int dd_write(int fd, const uint8_t* p, size_t n)
{
    if (fd < 0 || fd >= FS_MAX || !g_dd[fd].src) return 0;
    FsDedupe* d = &g_dd[fd];
    if (d->pos + n > d->src_size) { dd_materialize(fd); return 0; }
    static uint8_t buf[1 << 20];
    size_t done = 0;
    fseek(d->src, (long)d->pos, SEEK_SET);
    while (done < n) {
        const size_t want = (n - done) < sizeof buf ? (n - done) : sizeof buf;
        if (fread(buf, 1, want, d->src) != want || memcmp(buf, p + done, want) != 0) {
            dd_materialize(fd);
            return 0;
        }
        done += want;
    }
    d->pos += n;
    return 1;
}

/* At close, before the descriptor's FILE is closed: 1 = the whole file matched
 * (dd_close_finish replaces it once it is closed), 0 = nothing more to do. */
static int dd_close_begin(int fd)
{
    if (fd < 0 || fd >= FS_MAX || !g_dd[fd].src) return 0;
    FsDedupe* d = &g_dd[fd];
    if (d->pos != d->src_size) { dd_materialize(fd); return 0; }
    fclose(d->src);
    d->src = nullptr;
    return 1;
}

/* After the close: the install file becomes a clone (or link) of the disc file. */
static void dd_close_finish(int fd)
{
    FsDedupe* d = &g_dd[fd];
    unlink(d->dst);
    int ok = 0;
#if defined(__APPLE__)
    ok = clonefile(d->srcp, d->dst, 0) == 0;
#endif
    const char* how = "a clone";
    if (!ok) { ok = symlink(d->srcp, d->dst) == 0; how = "a link"; }
    if (!ok) {   /* neither: copy it after all */
        FILE* in = fopen(d->srcp, "rb"); FILE* out = fopen(d->dst, "wb");
        static char buf[1 << 20]; size_t got;
        while (in && out && (got = fread(buf, 1, sizeof buf, in)) > 0) fwrite(buf, 1, got, out);
        if (in) fclose(in);
        if (out) fclose(out);
        how = "a copy";
    }
    g_dd_saved += d->src_size; g_dd_files++;
    fprintf(stderr, "[fs] install %s: %s of the disc file (%llu bytes; %llu files, %.1f MB not duplicated so far)\n",
            d->dst, how, (unsigned long long)d->src_size, (unsigned long long)g_dd_files, g_dd_saved / 1048576.0);
}
