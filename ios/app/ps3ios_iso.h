/* ps3ios_iso -- PS3 disc images (.iso): read, decrypt, unpack PS3_GAME. See ps3ios_iso.c. */
#pragma once
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct ps3iso ps3iso;
/* nonzero: stop */
typedef int (*ps3iso_progress)(void* ctx, uint64_t done, uint64_t total);

ps3iso* ps3iso_open(const char* path, char* err, size_t errlen);   /* NULL: err says why */
int ps3iso_is_encrypted(const ps3iso* s);
int ps3iso_needs_key(const ps3iso* s);                              /* encrypted and no working key yet */
int ps3iso_set_key(ps3iso* s, const uint8_t key[16]);               /* 1: the key decrypts this image (key or data1 form) */
int ps3iso_parse_key(const char* text, size_t n, uint8_t key[16]);  /* .dkey text (32 hex digits) or 16 raw bytes; 0 = ok */
const char* ps3iso_title_id(const ps3iso* s);                       /* PARAM.SFO TITLE_ID, "" until readable */
const char* ps3iso_version(const ps3iso* s);
const char* ps3iso_name(const ps3iso* s);
uint64_t ps3iso_game_bytes(const ps3iso* s);                        /* what ps3iso_extract writes */
/* PS3_GAME/ and PS3_DISC.SFB into dest/; 0 ok, 1 stopped by cb, -1 error (err) */
int ps3iso_extract(ps3iso* s, const char* dest, ps3iso_progress cb, void* ctx, char* err, size_t errlen);
void ps3iso_close(ps3iso* s);

#ifdef __cplusplus
}
#endif
