/*
 * ps3ios_self -- decrypts a disc game's EBOOT.BIN (SELF) into a plain ELF on
 * the device, so the player only copies their disc folder: no computer step.
 *
 * Only disc executables: PSN (NPDRM) ones need the player's license and are
 * refused with a message.
 *
 *   SELF header -> APP key (by revision) -> AES-256-CBC metadata info ->
 *   AES-128-CTR section table + data keys -> each segment AES-128-CTR, zlib.
 */
#import <Foundation/Foundation.h>
#import <CommonCrypto/CommonCryptor.h>
#include <zlib.h>
#include <string.h>

/* The keys are not part of this source. A build with its own ps3ios_keys.h beside this file (PS3IOS_APP_KEYS:
 * rows of { revision, "erk", "riv" }) decrypts EBOOT.BIN on the phone; one without it takes the EBOOT.elf the
 * player made with RPCS3. */
#if !defined(PS3IOS_NO_KEYS) && __has_include("ps3ios_keys.h")
#include "ps3ios_keys.h"
#endif
static const struct { uint16_t rev; const char* erk; const char* riv; } k_app_keys[] = {
#ifdef PS3IOS_APP_KEYS
    PS3IOS_APP_KEYS
#endif
    { 0, NULL, NULL },
};

BOOL ps3_ios_can_decrypt(void) { return k_app_keys[0].erk != NULL; }

static uint64_t rd64(const uint8_t* p) { uint64_t v = 0; for (int i = 0; i < 8; i++) v = v << 8 | p[i]; return v; }
static uint32_t rd32(const uint8_t* p) { return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3]; }
static uint16_t rd16(const uint8_t* p) { return (uint16_t)(p[0] << 8 | p[1]); }

static void unhex(const char* s, uint8_t* out, size_t n)
{
    for (size_t i = 0; i < n; i++) { unsigned v; sscanf(s + 2 * i, "%2x", &v); out[i] = (uint8_t)v; }
}

static BOOL aes(CCOperation op, CCMode mode, const uint8_t* key, size_t klen, const uint8_t* iv,
                const uint8_t* in, uint8_t* out, size_t n)
{
    CCCryptorRef c = NULL;
    if (CCCryptorCreateWithMode(op, mode, kCCAlgorithmAES, ccNoPadding, iv, key, klen, NULL, 0, 0,
                                mode == kCCModeCTR ? kCCModeOptionCTR_BE : 0, &c) != kCCSuccess) return NO;
    size_t moved = 0;
    const BOOL ok = CCCryptorUpdate(c, in, n, out, n, &moved) == kCCSuccess;
    CCCryptorRelease(c);
    return ok;
}

/* nil on success; else why it failed (for the player). */
NSString* ps3_ios_decrypt_self(NSString* in_path, NSString* out_path)
{
    NSData* data = [NSData dataWithContentsOfFile:in_path options:NSDataReadingMappedIfSafe error:nil];
    const uint8_t* d = data.bytes;
    const size_t n = data.length;
    if (!d || n < 0x70) return @"EBOOT.BIN could not be read.";
    if (!memcmp(d, "\x7f" "ELF", 4)) {
        return [data writeToFile:out_path atomically:YES] ? nil : @"Could not write EBOOT.elf.";
    }
    if (memcmp(d, "SCE\0", 4) || rd16(d + 10) != 1) return @"EBOOT.BIN is not a PS3 executable.";
    const uint16_t rev = rd16(d + 8);
    const uint32_t meta_off = rd32(d + 12);
    const uint64_t header_len = rd64(d + 16);
    const uint64_t app_off = rd64(d + 0x28), elf_off = rd64(d + 0x30), phdr_off = rd64(d + 0x38);
    const uint64_t shdr_off = rd64(d + 0x40), ctrl_off = rd64(d + 0x58), ctrl_size = rd64(d + 0x60);
    if (app_off + 0x18 > n || elf_off + 0x40 > n || header_len > n) return @"EBOOT.BIN is truncated.";
    if (rd32(d + app_off + 12) != 4)   /* program type 4 = application */
        return @"EBOOT.BIN is not a game executable.";
    if (!ps3_ios_can_decrypt())
        return @"One step is left: the game's EBOOT.BIN is encrypted, and this app needs it decrypted.\n\n"
               @"1. On a computer, open RPCS3 (rpcs3.net) and choose Utilities \u203A Decrypt PS3 Binaries.\n"
               @"2. Pick EBOOT.BIN from your disc's PS3_GAME/USRDIR folder. RPCS3 saves EBOOT.elf next to it.\n"
               @"3. Copy EBOOT.elf to:\nOn My iPhone \u203A JoJo Eyes of Heaven \u203A jojo\n\n"
               @"Then tap Check again.";
    if (ctrl_off + ctrl_size <= n && memmem(d + ctrl_off, (size_t)ctrl_size, "NPD\0", 4))
        return @"This EBOOT.BIN is from the PSN version, which needs your license file. Copy a disc's PS3_GAME folder instead.";
    const uint8_t* eh = d + elf_off;
    const uint64_t e_shoff = rd64(eh + 0x28);
    const uint16_t phnum = rd16(eh + 0x38), shnum = rd16(eh + 0x3C);
    if (phdr_off + (uint64_t)phnum * 0x38 > n) return @"EBOOT.BIN is truncated.";

    uint8_t erk[32], riv[16];
    BOOL have = NO;
    for (size_t i = 0; k_app_keys[i].erk; i++)
        if (k_app_keys[i].rev == rev) { unhex(k_app_keys[i].erk, erk, 32); unhex(k_app_keys[i].riv, riv, 16); have = YES; }
    if (!have) return [NSString stringWithFormat:@"EBOOT.BIN uses key revision 0x%X, which this app does not know.", rev];

    const size_t mo = 0x20 + meta_off;
    if (mo + 0x40 > header_len) return @"EBOOT.BIN is damaged (metadata).";
    uint8_t info[0x40];
    aes(kCCDecrypt, kCCModeCBC, erk, 32, riv, d + mo, info, 0x40);
    static const uint8_t zero[16];
    if (memcmp(info + 16, zero, 16) || memcmp(info + 48, zero, 16)) return @"EBOOT.BIN did not decrypt (unknown key).";
    const size_t hl = (size_t)header_len - (mo + 0x40);
    NSMutableData* hdrsD = [NSMutableData dataWithLength:hl];
    uint8_t* h = hdrsD.mutableBytes;
    aes(kCCDecrypt, kCCModeCTR, info, 16, info + 32, d + mo + 0x40, h, hl);
    const uint32_t nsec = rd32(h + 12), nkeys = rd32(h + 16);
    if (!nsec || nsec >= 256 || !nkeys || nkeys >= 1024 || 0x20 + (size_t)nsec * 0x30 + (size_t)nkeys * 0x10 > hl)
        return @"EBOOT.BIN is damaged (sections).";
    const uint8_t* keys = h + 0x20 + (size_t)nsec * 0x30;

    NSMutableData* out = [NSMutableData data];
    void (^put)(uint64_t, const void*, size_t) = ^(uint64_t o, const void* p, size_t len) {
        if (o + len > out.length) out.length = (NSUInteger)(o + len);
        memcpy((uint8_t*)out.mutableBytes + o, p, len);
    };
    put(0, eh, 0x40);
    put(0x40, d + phdr_off, (size_t)phnum * 0x38);
    for (uint32_t i = 0; i < nsec; i++) {
        const uint8_t* s = h + 0x20 + (size_t)i * 0x30;
        const uint64_t doff = rd64(s), dsize = rd64(s + 8);
        const uint32_t type = rd32(s + 16), prog = rd32(s + 20), enc = rd32(s + 32);
        const uint32_t kidx = rd32(s + 36), ividx = rd32(s + 40), comp = rd32(s + 44);
        if (type != 2) continue;
        if (prog >= phnum || doff + dsize > n) return @"EBOOT.BIN is damaged (segment).";
        const uint8_t* ph = d + phdr_off + (size_t)prog * 0x38;
        const uint64_t p_offset = rd64(ph + 8), p_filesz = rd64(ph + 32);
        NSMutableData* blob = [NSMutableData dataWithBytes:d + doff length:(NSUInteger)dsize];
        if (enc == 3) {
            if (kidx >= nkeys || ividx >= nkeys) return @"EBOOT.BIN is damaged (keys).";
            aes(kCCDecrypt, kCCModeCTR, keys + kidx * 16, 16, keys + ividx * 16, d + doff, blob.mutableBytes, (size_t)dsize);
        }
        if (comp == 2) {
            NSMutableData* z = [NSMutableData dataWithLength:(NSUInteger)p_filesz];
            z_stream zs = { 0 };
            zs.next_in = blob.mutableBytes; zs.avail_in = (uInt)dsize;
            zs.next_out = z.mutableBytes; zs.avail_out = (uInt)p_filesz;
            if (inflateInit(&zs) != Z_OK) return @"zlib failed.";
            const int r = inflate(&zs, Z_FINISH);
            inflateEnd(&zs);
            if (r != Z_STREAM_END && r != Z_OK) return @"EBOOT.BIN did not decompress (wrong key?).";
            z.length = zs.total_out;
            blob = z;
        }
        put(p_offset, blob.bytes, blob.length);
    }
    if (shdr_off && shnum && shdr_off + (uint64_t)shnum * 0x40 <= n) put(e_shoff, d + shdr_off, (size_t)shnum * 0x40);
    return [out writeToFile:out_path atomically:YES] ? nil : @"Could not write EBOOT.elf (is the phone full?).";
}
