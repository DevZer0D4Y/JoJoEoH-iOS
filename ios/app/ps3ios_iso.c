/*
 * ps3ios_iso -- reads a PS3 disc image (.iso) and unpacks its game files.
 *
 * The app plays from an extracted disc (Documents/jojo/vfs/PS3_GAME); this
 * turns a picked ISO into that folder. Images handled:
 *   - decrypted ISOs (PS3Dec / 3k3y "Decrypted 3K BLD" / ISO tools): read as is
 *   - redump ISOs, encrypted, with their disc key (.dkey: 32 hex digits)
 *   - 3k3y encrypted ISOs ("Encrypted 3K BLD"): the key is in the image
 * File system: ISO 9660, Joliet names when the image has them, multi-extent
 * files (ISO 9660 extents stop at 4 GB).
 *
 * PS3 disc encryption (as PS3Dec reads it): sector 0 holds the number of plain
 * regions (big-endian u32 at byte 0) and, from byte 8, one (first, last) pair of
 * big-endian u32 sector numbers per plain region, last inclusive. Every other
 * sector is AES-128-CBC, IV = 12 zero bytes + the sector's index (big-endian
 * u32), 2048 bytes, no padding. The disc key is either the key itself (redump
 * "key") or data1, which becomes the key by one AES-128-CBC encryption with
 * PS3Dec's fixed key/IV; which one a given .dkey holds is tested by decoding
 * PARAM.SFO with each.
 */
#include "ps3ios_iso.h"
#include <CommonCrypto/CommonCryptor.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define SEC 2048u

typedef struct { uint32_t first, last; } region;
typedef struct { uint32_t lba; uint64_t size; } extent;
typedef struct {
    char* path;            /* relative, '/'-separated */
    int dir;
    extent* ext; int next; /* data extents, in order */
    uint64_t size;
} entry;

struct ps3iso {
    int fd;
    uint64_t sectors;
    region reg[64]; int nreg; /* plain regions; nreg 0 = the whole image is plain */
    int encrypted;            /* file data must be decrypted */
    int have_key;
    CCCryptorRef dec;
    entry* e; int ne, cap;
    int joliet;
    char title[16], version[8], name[128];
};

static uint32_t be32(const uint8_t* p) { return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3]; }
static uint32_t le32(const uint8_t* p) { return (uint32_t)p[3] << 24 | (uint32_t)p[2] << 16 | (uint32_t)p[1] << 8 | p[0]; }
static void seterr(char* err, size_t n, const char* fmt, const char* a)
{
    if (err && n) snprintf(err, n, fmt, a ? a : "");
}

static int is_plain(const ps3iso* s, uint64_t lba)
{
    if (!s->encrypted) return 1;
    for (int i = 0; i < s->nreg; i++)
        if (lba >= s->reg[i].first && lba <= s->reg[i].last) return 1;
    return 0;
}

/* n sectors from lba into buf, decrypted where the image is encrypted. */
static int read_sectors(ps3iso* s, uint64_t lba, uint32_t n, uint8_t* buf)
{
    const size_t want = (size_t)n * SEC;
    size_t got = 0;
    while (got < want) {
        const ssize_t r = pread(s->fd, buf + got, want - got, (off_t)(lba * SEC + got));
        if (r < 0) { if (errno == EINTR) continue; return -1; }
        if (r == 0) return -1;
        got += (size_t)r;
    }
    if (!s->encrypted) return 0;
    for (uint32_t k = 0; k < n; k++) {
        const uint64_t l = lba + k;
        if (is_plain(s, l)) continue;
        if (!s->have_key) return -2;
        uint8_t iv[16] = { 0 };
        iv[12] = (uint8_t)(l >> 24); iv[13] = (uint8_t)(l >> 16); iv[14] = (uint8_t)(l >> 8); iv[15] = (uint8_t)l;
        size_t moved = 0;
        if (CCCryptorReset(s->dec, iv) != kCCSuccess ||
            CCCryptorUpdate(s->dec, buf + (size_t)k * SEC, SEC, buf + (size_t)k * SEC, SEC, &moved) != kCCSuccess || moved != SEC)
            return -1;
    }
    return 0;
}

/* ---- directory tree ----------------------------------------------------------- */

static entry* add_entry(ps3iso* s)
{
    if (s->ne == s->cap) {
        s->cap = s->cap ? s->cap * 2 : 64;
        s->e = realloc(s->e, (size_t)s->cap * sizeof *s->e);
    }
    entry* e = &s->e[s->ne++];
    memset(e, 0, sizeof *e);
    return e;
}

/* A directory record's name as UTF-8: Joliet UCS-2 BE, or ISO 9660 without ";1". */
static void rec_name(const ps3iso* s, const uint8_t* id, int len, char* out, size_t cap)
{
    size_t o = 0;
    if (s->joliet) {
        for (int i = 0; i + 1 < len && o + 4 < cap; i += 2) {
            const unsigned c = (unsigned)id[i] << 8 | id[i + 1];
            if (c < 0x80) out[o++] = (char)c;
            else if (c < 0x800) { out[o++] = (char)(0xC0 | c >> 6); out[o++] = (char)(0x80 | (c & 0x3F)); }
            else { out[o++] = (char)(0xE0 | c >> 12); out[o++] = (char)(0x80 | (c >> 6 & 0x3F)); out[o++] = (char)(0x80 | (c & 0x3F)); }
        }
    } else
        for (int i = 0; i < len && o + 1 < cap; i++) out[o++] = (char)id[i];
    out[o] = 0;
    char* semi = strrchr(out, ';');
    if (semi) *semi = 0;
    const size_t l = strlen(out);
    if (!s->joliet && l > 1 && out[l - 1] == '.') out[l - 1] = 0;   /* "README." -> "README" */
}

static int walk(ps3iso* s, uint32_t lba, uint64_t size, const char* prefix, int depth)
{
    if (depth > 32) return -1;
    const uint32_t ns = (uint32_t)((size + SEC - 1) / SEC);
    if (!ns || ns > 65536) return -1;
    uint8_t* d = malloc((size_t)ns * SEC);
    if (!d) return -1;
    if (read_sectors(s, lba, ns, d)) { free(d); return -1; }
    entry* open_file = NULL;     /* a multi-extent file still collecting extents */
    for (uint64_t off = 0; off < size;) {
        const uint8_t* r = d + off;
        const unsigned len = r[0];
        if (len == 0) { off = (off / SEC + 1) * SEC; continue; }   /* records do not cross sectors */
        if (len < 34 || off + len > (uint64_t)ns * SEC) break;
        const int nl = r[32];
        const uint8_t flags = r[25];
        off += len;
        if (nl == 1 && (r[33] == 0 || r[33] == 1)) continue;      /* "." and ".." */
        char name[256];
        rec_name(s, r + 33, nl, name, sizeof name);
        if (!name[0] || strstr(name, "..") || strchr(name, '/')) continue;
        char path[1024];
        snprintf(path, sizeof path, "%s%s%s", prefix, *prefix ? "/" : "", name);
        const uint32_t elba = le32(r + 2);
        const uint32_t esz = le32(r + 10);
        if (flags & 2) {
            entry* e = add_entry(s);
            e->path = strdup(path); e->dir = 1;
            open_file = NULL;
            if (walk(s, elba, esz, path, depth + 1)) { free(d); return -1; }
            continue;
        }
        entry* e = (open_file && !strcmp(open_file->path, path)) ? open_file : NULL;
        if (!e) { e = add_entry(s); e->path = strdup(path); }
        e->ext = realloc(e->ext, (size_t)(e->next + 1) * sizeof *e->ext);
        e->ext[e->next].lba = elba; e->ext[e->next].size = esz;
        e->next++; e->size += esz;
        open_file = (flags & 0x80) ? e : NULL;                     /* more extents follow */
    }
    free(d);
    return 0;
}

static const entry* find(const ps3iso* s, const char* path)
{
    for (int i = 0; i < s->ne; i++) if (!strcasecmp(s->e[i].path, path)) return &s->e[i];
    return NULL;
}

/* The first bytes of a file (up to cap), decrypted. */
static int read_head(ps3iso* s, const entry* e, uint8_t* out, size_t cap)
{
    if (!e || !e->next) return -1;
    const uint32_t n = (uint32_t)((cap + SEC - 1) / SEC);
    uint8_t* b = malloc((size_t)n * SEC);
    const int r = read_sectors(s, e->ext[0].lba, n, b);
    if (!r) memcpy(out, b, cap);
    free(b);
    return r;
}

/* PARAM.SFO value (string) */
static int sfo_get(const uint8_t* b, size_t n, const char* key, char* out, size_t cap)
{
    if (n < 20 || memcmp(b, "\0PSF", 4)) return -1;
    const uint32_t keys = le32(b + 8), data = le32(b + 12), cnt = le32(b + 16);
    for (uint32_t i = 0; i < cnt && 20 + i * 16 + 16 <= n; i++) {
        const uint8_t* t = b + 20 + i * 16;
        const uint32_t ko = keys + (t[0] | t[1] << 8), dl = le32(t + 4), dofs = data + le32(t + 12);
        if (ko >= n || dofs >= n || strncmp((const char*)b + ko, key, n - ko)) continue;
        size_t l = dl < cap - 1 ? dl : cap - 1;
        if (dofs + l > n) l = n - dofs;
        memcpy(out, b + dofs, l); out[l] = 0;
        return 0;
    }
    return -1;
}

/* 1: PARAM.SFO reads as a PARAM.SFO (title filled in) */
static int check_sfo(ps3iso* s)
{
    uint8_t b[8192];
    const entry* e = find(s, "PS3_GAME/PARAM.SFO");
    if (!e) return 0;
    const size_t n = e->size < sizeof b ? (size_t)e->size : sizeof b;
    if (read_head(s, e, b, n)) return 0;
    if (memcmp(b, "\0PSF", 4)) return 0;
    sfo_get(b, n, "TITLE_ID", s->title, sizeof s->title);
    sfo_get(b, n, "APP_VER", s->version, sizeof s->version);
    sfo_get(b, n, "TITLE", s->name, sizeof s->name);
    return 1;
}

static void key_install(ps3iso* s, const uint8_t key[16])
{
    if (s->dec) CCCryptorRelease(s->dec);
    s->dec = NULL;
    CCCryptorCreate(kCCDecrypt, kCCAlgorithmAES128, 0 /* CBC, no padding */, key, 16, NULL, &s->dec);
    s->have_key = s->dec != NULL;
}

/* data1 -> key needs PS3Dec's fixed key, which is not part of this source (ps3ios_keys.h, see ps3ios_self.m). */
#if !defined(PS3IOS_NO_KEYS) && __has_include("ps3ios_keys.h")
#include "ps3ios_keys.h"
#endif

static int d1_to_key(const uint8_t d1[16], uint8_t key[16])
{
#ifdef PS3IOS_D1_KEY
    static const uint8_t k[16] = PS3IOS_D1_KEY;
    static const uint8_t iv[16] = PS3IOS_D1_IV;
    size_t moved = 0;
    CCCrypt(kCCEncrypt, kCCAlgorithmAES128, 0, k, 16, iv, d1, 16, key, 16, &moved);
    return 1;
#else
    (void)d1; (void)key;
    return 0;
#endif
}

/* ---- public ------------------------------------------------------------------------ */

ps3iso* ps3iso_open(const char* path, char* err, size_t errlen)
{
    const int fd = open(path, O_RDONLY);
    if (fd < 0) { seterr(err, errlen, "The image cannot be opened (%s).", strerror(errno)); return NULL; }
    struct stat st;
    fstat(fd, &st);
    ps3iso* s = calloc(1, sizeof *s);
    s->fd = fd;
    s->sectors = (uint64_t)st.st_size / SEC;
    uint8_t h[SEC * 2];
    if (s->sectors < 32 || pread(fd, h, sizeof h, 0) != (ssize_t)sizeof h) {
        seterr(err, errlen, "This file is too small to be a disc image.%s", NULL);
        ps3iso_close(s); return NULL;
    }
    /* the plain-region table (PS3 discs; zeros on other ISOs) */
    const uint32_t nplain = be32(h);
    if (nplain >= 1 && nplain <= 64) {
        int ok = 1;
        for (uint32_t i = 0; i < nplain; i++) {
            const uint32_t a = be32(h + 8 + i * 8), b = be32(h + 12 + i * 8);
            if (b < a || b >= s->sectors + 16 || (i && a <= s->reg[i - 1].last)) { ok = 0; break; }
            s->reg[i].first = a; s->reg[i].last = b;
        }
        if (ok) s->nreg = (int)nplain;
    }
    s->encrypted = s->nreg > 1;      /* one plain region = nothing encrypted */
    /* volume descriptors: Joliet's names over ISO 9660's */
    uint8_t vd[SEC], root[34];
    int have_root = 0;
    for (uint32_t l = 16; l < 64; l++) {
        if (pread(fd, vd, SEC, (off_t)l * SEC) != SEC || memcmp(vd + 1, "CD001", 5)) break;
        if (vd[0] == 255) break;
        if (vd[0] == 1 && !have_root) { memcpy(root, vd + 156, 34); have_root = 1; }
        if (vd[0] == 2 && vd[88] == '%' && vd[89] == '/' && (vd[90] == '@' || vd[90] == 'C' || vd[90] == 'E')) {
            memcpy(root, vd + 156, 34); have_root = 1; s->joliet = 1; break;
        }
    }
    if (!have_root) {
        seterr(err, errlen, "This is not a disc image (no ISO 9660 file system).%s", NULL);
        ps3iso_close(s); return NULL;
    }
    const int saved = s->encrypted;
    s->encrypted = 0;                /* the file system itself is in the first plain region */
    if (walk(s, le32(root + 2), le32(root + 10), "", 0)) {
        seterr(err, errlen, "The image's file system cannot be read.%s", NULL);
        ps3iso_close(s); return NULL;
    }
    if (!find(s, "PS3_GAME/PARAM.SFO")) {
        seterr(err, errlen, "This image has no PS3_GAME folder: it is not a PS3 game disc.%s", NULL);
        ps3iso_close(s); return NULL;
    }
    s->encrypted = 0;
    if (check_sfo(s)) return s;      /* readable as it is: a decrypted image */
    s->encrypted = saved;
    if (!s->encrypted) {
        seterr(err, errlen, "The image's PARAM.SFO cannot be read.%s", NULL);
        ps3iso_close(s); return NULL;
    }
    /* 3k3y encrypted: the key is stored in the image (data1 form) */
    if (!memcmp(h + 0xF70, "Encrypted 3K BLD", 16)) ps3iso_set_key(s, h + 0xF80);
    return s;
}

int ps3iso_needs_key(const ps3iso* s) { return s->encrypted && !s->have_key; }

int ps3iso_set_key(ps3iso* s, const uint8_t key[16])
{
    if (!s->encrypted) return 1;
    uint8_t k2[16];
    key_install(s, key);
    if (check_sfo(s)) return 1;
    if (d1_to_key(key, k2)) {
        key_install(s, k2);
        if (check_sfo(s)) return 1;
    }
    if (s->dec) CCCryptorRelease(s->dec);
    s->dec = NULL; s->have_key = 0;
    return 0;
}

int ps3iso_parse_key(const char* text, size_t n, uint8_t key[16])
{
    if (n == 16) {                   /* raw 16 bytes */
        int printable = 1;
        for (size_t i = 0; i < 16; i++) if (!strchr("0123456789abcdefABCDEF", text[i])) printable = 0;
        if (!printable) { memcpy(key, text, 16); return 0; }
    }
    int got = 0, hi = -1;
    for (size_t i = 0; i < n && got < 16; i++) {
        char c = text[i];
        if (c == '0' && i + 1 < n && (text[i + 1] == 'x' || text[i + 1] == 'X') && got == 0 && hi < 0) { i++; continue; }
        int v = c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1;
        if (v < 0) { if (c == ' ' || c == '\n' || c == '\r' || c == '\t' || c == '-' || c == ':') continue; return -1; }
        if (hi < 0) hi = v; else { key[got++] = (uint8_t)(hi << 4 | v); hi = -1; }
    }
    return got == 16 ? 0 : -1;
}

const char* ps3iso_title_id(const ps3iso* s) { return s->title; }
const char* ps3iso_version(const ps3iso* s) { return s->version; }
const char* ps3iso_name(const ps3iso* s) { return s->name; }
int ps3iso_is_encrypted(const ps3iso* s) { return s->encrypted; }

static int wanted(const char* p)
{
    return !strncasecmp(p, "PS3_GAME", 8) && (p[8] == 0 || p[8] == '/');
}

uint64_t ps3iso_game_bytes(const ps3iso* s)
{
    uint64_t t = 0;
    for (int i = 0; i < s->ne; i++) if (!s->e[i].dir && (wanted(s->e[i].path) || !strcasecmp(s->e[i].path, "PS3_DISC.SFB"))) t += s->e[i].size;
    return t;
}

static int mkdirs(const char* path)
{
    char b[2048];
    snprintf(b, sizeof b, "%s", path);
    for (char* p = b + 1; *p; p++)
        if (*p == '/') { *p = 0; if (mkdir(b, 0755) && errno != EEXIST) return -1; *p = '/'; }
    return mkdir(b, 0755) && errno != EEXIST ? -1 : 0;
}

int ps3iso_extract(ps3iso* s, const char* dest, ps3iso_progress cb, void* ctx, char* err, size_t errlen)
{
    if (ps3iso_needs_key(s)) { seterr(err, errlen, "The image is encrypted and needs its disc key.%s", NULL); return -1; }
    const uint64_t total = ps3iso_game_bytes(s);
    uint64_t done = 0;
    const uint32_t chunk = 512;      /* 1 MiB */
    uint8_t* buf = malloc((size_t)chunk * SEC);
    char out[2048];
    if (mkdirs(dest)) { seterr(err, errlen, "Cannot make the folder %s.", dest); free(buf); return -1; }
    for (int i = 0; i < s->ne; i++) {
        const entry* e = &s->e[i];
        if (!(wanted(e->path) || !strcasecmp(e->path, "PS3_DISC.SFB"))) continue;
        snprintf(out, sizeof out, "%s/%s", dest, e->path);
        if (e->dir) { if (mkdirs(out)) { seterr(err, errlen, "Cannot make the folder %s.", out); free(buf); return -1; } continue; }
        const int fd = open(out, O_WRONLY | O_CREAT | O_TRUNC, 0644);
        if (fd < 0) { seterr(err, errlen, "Cannot write %s (is the storage full?).", out); free(buf); return -1; }
        for (int x = 0; x < e->next; x++) {
            uint64_t left = e->ext[x].size, lba = e->ext[x].lba;
            while (left) {
                const uint32_t n = (uint32_t)((left + SEC - 1) / SEC < chunk ? (left + SEC - 1) / SEC : chunk);
                if (lba + n > s->sectors) { close(fd); seterr(err, errlen, "The image is cut short (%s ends early).", e->path); free(buf); return -1; }
                if (read_sectors(s, lba, n, buf)) { close(fd); seterr(err, errlen, "Reading %s from the image failed.", e->path); free(buf); return -1; }
                const size_t w = left < (uint64_t)n * SEC ? (size_t)left : (size_t)n * SEC;
                for (size_t o = 0; o < w;) {
                    const ssize_t r = write(fd, buf + o, w - o);
                    if (r <= 0) {
                        if (r < 0 && errno == EINTR) continue;
                        close(fd); seterr(err, errlen, "Writing failed: %s (is the storage full?).", strerror(errno)); free(buf); return -1;
                    }
                    o += (size_t)r;
                }
                left -= w; lba += n; done += w;
                if (cb && cb(ctx, done, total)) { close(fd); seterr(err, errlen, "Stopped.%s", NULL); free(buf); return 1; }
            }
        }
        close(fd);
    }
    free(buf);
    return 0;
}

void ps3iso_close(ps3iso* s)
{
    if (!s) return;
    if (s->fd >= 0) close(s->fd);
    if (s->dec) CCCryptorRelease(s->dec);
    for (int i = 0; i < s->ne; i++) { free(s->e[i].path); free(s->e[i].ext); }
    free(s->e);
    free(s);
}
