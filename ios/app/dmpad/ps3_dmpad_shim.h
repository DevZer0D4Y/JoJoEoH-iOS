/* ps3_dmpad_shim.h -- what the ASBR virtual gamepad (DmGamepad.m, DevZer0D4Y/JoJoASBR-iOS) needs from
 * its nxnative host, answered for the PS3 port: buttons and sticks go to the SDL virtual DualShock
 * (ps3ios_touch.m ps3_vpad_set), the in-game menu is the port's, and nothing reads a touch screen. */
#pragma once
#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>
#include "dm_input.h"
#define LOG(...) do { fprintf(stderr, "[ios] touch: "); fprintf(stderr, __VA_ARGS__); fputc('\n', stderr); } while (0)
#define DM_GAME_PAD_LAYOUT 0          /* ASBR's profile: no pad_layout, the 2D layout (with its manga "cluster") */
static inline int dm_opmode(void) { return 1; }   /* "docked": a PS3 game reads no touch screen, so the Tap layout is never offered */
static inline int front_web_touch(void) { return 0; }
typedef struct { uint32_t id; float x, y; } dm_touch;                       /* front.h */
static inline void dm_touch_set(const dm_touch *t, int n) { (void)t; (void)n; }
void ps3_vpad_set(uint64_t dm_buttons, int32_t lx, int32_t ly, int32_t rx, int32_t ry);   /* ps3ios_touch.m */
void *dm_game_menu(void);              /* below DmGamepad, ps3ios_dmpad.m */
bool dm_pad_opacity_editable(void);
void dm_pad_opacity_save(const char *value);
