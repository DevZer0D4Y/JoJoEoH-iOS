/*
 * ps3ios_game -- finds the player's copy of JoJo's Bizarre Adventure: Eyes of
 * Heaven (Japanese disc BLJS10318, version 1.00) before the program starts.
 *
 *   Documents/jojo/vfs/PS3_GAME          the disc's PS3_GAME folder, or a disc folder
 *                                        (holding PS3_GAME) put anywhere near the top
 *   Documents/jojo/EBOOT.elf             the decrypted executable, copied there by the
 *                                        player (RPCS3 makes it from the disc's EBOOT.BIN),
 *                                        or made on the phone by a build with its own keys
 *                                        (ps3ios_self.m)
 */
#import <Foundation/Foundation.h>
#import <CommonCrypto/CommonDigest.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define GAME_HASH "8e3331dcb6f08cd299ef4a8b36383ca23deff948"   /* BLJS10318 1.00 */

static uint64_t be64(const uint8_t* p) { uint64_t v = 0; for (int i = 0; i < 8; i++) v = v << 8 | p[i]; return v; }
static uint32_t be32(const uint8_t* p) { return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3]; }

/* The executable's PPU hash as RPCS3 computes it; nil: not a decrypted PPU ELF. */
static NSString* ppu_hash_of(NSString* path)
{
    NSData* d = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
    const uint8_t* b = d.bytes;
    const uint64_t n = d.length;
    if (n < 0x40 || memcmp(b, "\x7f" "ELF\x02\x02", 6)) return nil;
    const uint64_t off = be64(b + 0x20);
    const unsigned es = (unsigned)(b[0x36] << 8 | b[0x37]), cnt = (unsigned)(b[0x38] << 8 | b[0x39]);
    if (es < 56 || off > n || (uint64_t)es * cnt > n - off) return nil;
    CC_SHA1_CTX c;
    CC_SHA1_Init(&c);
    for (unsigned i = 0; i < cnt; i++) {
        const uint8_t* p = b + off + (uint64_t)i * es;
        CC_SHA1_Update(&c, p, 8);
        if (be32(p) == 1 && be64(p + 40)) {
            const uint64_t fo = be64(p + 8), fs = be64(p + 32);
            if (fo > n || fs > n - fo) return nil;
            CC_SHA1_Update(&c, p + 16, 8);
            CC_SHA1_Update(&c, p + 40, 8);
            CC_SHA1_Update(&c, b + fo, (CC_LONG)fs);
        }
    }
    uint8_t h[20];
    CC_SHA1_Final(h, &c);
    char s[41];
    for (int i = 0; i < 20; i++) snprintf(s + i * 2, 3, "%02x", h[i]);
    return @(s);
}

static NSString* sfo_value(NSString* path, const char* key)
{
    NSData* d = [NSData dataWithContentsOfFile:path];
    const uint8_t* b = d.bytes;
    const size_t n = d.length;
    if (n < 20 || memcmp(b, "\0PSF", 4)) return nil;
#define LE32(o) ((uint32_t)b[o] | (uint32_t)b[(o) + 1] << 8 | (uint32_t)b[(o) + 2] << 16 | (uint32_t)b[(o) + 3] << 24)
    const uint32_t keys = LE32(8), vals = LE32(12), cnt = LE32(16);
    for (uint32_t i = 0; i < cnt && 36 + (size_t)i * 16 <= n; i++) {
        const size_t e = 20 + (size_t)i * 16;
        const size_t k = keys + (size_t)(b[e] | b[e + 1] << 8), v = vals + (size_t)LE32(e + 12), len = LE32(e + 4);
        if (k >= n || v > n || len > n - v || strnlen((const char*)b + k, n - k) == n - k) continue;
        if (!strcmp((const char*)b + k, key))
            return [[NSString alloc] initWithBytes:b + v length:strnlen((const char*)b + v, len) encoding:NSUTF8StringEncoding];
    }
#undef LE32
    return nil;
}

static BOOL is_dir(NSString* p) { BOOL d = NO; return [NSFileManager.defaultManager fileExistsAtPath:p isDirectory:&d] && d; }
static BOOL exists(NSString* p) { return [NSFileManager.defaultManager fileExistsAtPath:p]; }
static NSString* J(NSString* a, NSString* b) { return [a stringByAppendingPathComponent:b]; }
static NSArray<NSString*>* dirs_in(NSString* p)
{
    NSMutableArray* o = [NSMutableArray array];
    for (NSString* n in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:p error:nil] sortedArrayUsingSelector:@selector(compare:)])
        if (![n hasPrefix:@"."] && is_dir(J(p, n))) [o addObject:J(p, n)];
    return o;
}
/* A link from `at` to `to` (inside Documents; relative, so it survives the container moving). */
static void link_to(NSString* at, NSString* to)
{
    NSFileManager* fm = NSFileManager.defaultManager;
    if (is_dir(at)) return;
    [fm createDirectoryAtPath:at.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    if ([fm destinationOfSymbolicLinkAtPath:at error:nil]) [fm removeItemAtPath:at error:nil];   /* a dead link of ours */
    NSArray *a = at.stringByDeletingLastPathComponent.pathComponents, *t = to.pathComponents;
    NSUInteger i = 0;
    while (i < a.count && i < t.count && [a[i] isEqual:t[i]]) i++;
    NSMutableArray* r = [NSMutableArray array];
    for (NSUInteger k = i; k < a.count; k++) [r addObject:@".."];
    [r addObjectsFromArray:[t subarrayWithRange:NSMakeRange(i, t.count - i)]];
    NSError* e = nil;
    const BOOL ok = [fm createSymbolicLinkAtPath:at withDestinationPath:[NSString pathWithComponents:r] error:&e];
    fprintf(stderr, "[game] %s -> %s%s\n", at.UTF8String, [NSString pathWithComponents:r].UTF8String, ok ? "" : " FAILED");
}

NSString* ps3_ios_decrypt_self(NSString* in_path, NSString* out_path);   /* ps3ios_self.m */
BOOL ps3_ios_can_decrypt(void);

/* nil = ready (*elf: the executable to start); else what is missing, for the player. */
NSString* ps3_ios_game_prepare(NSString* docs, NSString** elf)
{
    NSString *base = J(docs, @"jojo"), *vfs = J(base, @"vfs"), *hdd = J(vfs, @"dev_hdd0/game");
    NSFileManager* fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:hdd withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString* d in @[ @"dev_flash", @"gamedata", @"mods", @"hdtex" ])
        [fm createDirectoryAtPath:J(base, d) withIntermediateDirectories:YES attributes:nil error:nil];

    /* 1. the disc's files: vfs/PS3_GAME, else a PS3_GAME folder put anywhere near the top */
    NSString* game = J(vfs, @"PS3_GAME");
    if (!exists(J(game, @"PARAM.SFO"))) {
        NSMutableArray<NSString*>* places = [NSMutableArray array];
        for (NSString* top in @[ base, docs ])
            for (NSString* d in dirs_in(top)) {
                [places addObject:d];
                if (![d isEqual:vfs]) for (NSString* e in dirs_in(d)) { [places addObject:e]; [places addObjectsFromArray:dirs_in(e)]; }
            }
        for (NSString* d in places)
            if ([d.lastPathComponent.uppercaseString isEqual:@"PS3_GAME"] && ![d isEqual:game] && sfo_value(J(d, @"PARAM.SFO"), "TITLE_ID")) {
                link_to(game, d);
                break;
            }
    }
    NSString* title = sfo_value(J(game, @"PARAM.SFO"), "TITLE_ID");
    if (!title)
        return [@"The game's files are not here yet. You need JoJo's Bizarre Adventure: Eyes of Heaven, "
               @"Japanese disc BLJS10318. Add it one of two ways.\n\n"
               @"EXTRACTED FOLDER\nIn the Files app, copy the disc's PS3_GAME folder (the one that holds PARAM.SFO and USRDIR) into:\n"
               @"On My iPhone \u203A JoJo Eyes of Heaven \u203A jojo \u203A vfs\n"
               @"so that it ends up as jojo/vfs/PS3_GAME/PARAM.SFO. A whole disc folder (one holding PS3_GAME) "
               @"placed in jojo or jojo/vfs works too. Then tap Check again.\n\n"
               @"ISO\nTap Choose ISO\u2026 and pick the disc image: a decrypted ISO, or an encrypted redump ISO together with its .dkey file. "
               @"It is unpacked into jojo/vfs (about 4.3 GB, plus about 3.5 GB the game installs on first start); "
               @"the ISO can be deleted afterwards." stringByAppendingString:ps3_ios_can_decrypt() ? @"" :
               @"\n\nTHEN\nThe app also needs the game's decrypted executable, EBOOT.elf, made once on a computer with RPCS3. "
               @"It explains how when the files are here."];
    fprintf(stderr, "[game] title %s, version %s (%s)\n", title.UTF8String,
            (sfo_value(J(game, @"PARAM.SFO"), "APP_VER") ?: @"?").UTF8String, game.UTF8String);
    if (![title isEqual:@"BLJS10318"])
        return [NSString stringWithFormat:@"This copy is %@. This app is made from the Japanese disc of Eyes of Heaven "
                @"(BLJS10318) and needs that disc's PS3_GAME folder.", title];

    /* 2. the decrypted executable, by its hash; made from EBOOT.BIN when there is none */
    NSString* mine = J(base, @"EBOOT.elf");
    BOOL other = NO;   /* an EBOOT.elf is there, of another version or game */
    for (int pass = 0; pass < 2; pass++) {
        NSMutableArray<NSString*>* cand = [NSMutableArray array];
        for (NSString* d in @[ base, docs, vfs, J(game, @"USRDIR") ])
            for (NSString* n in [fm contentsOfDirectoryAtPath:d error:nil])
                if ([n.pathExtension.lowercaseString isEqual:@"elf"]) [cand addObject:J(d, n)];
        for (NSString* p in cand) {
            NSString* h = ppu_hash_of(p);
            fprintf(stderr, "[game] %s: PPU-%s\n", p.UTF8String, h ? h.UTF8String : "(not a decrypted executable)");
            if ([h isEqual:@GAME_HASH]) { *elf = p; return nil; }
            if (h) other = YES;
        }
        if (pass || (other && !ps3_ios_can_decrypt())) break;
        fprintf(stderr, "[game] decrypting EBOOT.BIN -> %s\n", mine.UTF8String);
        NSString* err = ps3_ios_decrypt_self(J(game, @"USRDIR/EBOOT.BIN"), mine);
        if (err) return err;
    }
    return ps3_ios_can_decrypt()
        ? @"The game's EBOOT.BIN is not version 1.00 of the Japanese disc. This app is made from that executable only."
        : @"The EBOOT.elf here is not version 1.00 of the Japanese disc. Make it from the EBOOT.BIN of that disc, not from an update, "
          @"and copy it over the one in the jojo folder.";
}
