/*
 * ps3recomp - cellMusicUtility (libsysutil_music) HLE: the "custom soundtrack"
 * player, version-2 API.
 *
 * There is no XMB music library here, so this reports "nothing selected,
 * stopped" and the title keeps its own BGM. What matters is the async
 * contract: every call that has a *_RESULT event answers it through the
 * title's CellMusic2Callback(event, param, userData) on its next
 * cellSysutilCheckCallback, as firmware does. JoJo EoH (BLJS10318) calls
 * cellMusicInitialize2 at boot and stalls waiting for INITIALIZE_RESULT when
 * the import is unresolved.
 *
 * Constants follow RPCS3's cellMusic.h.
 */

#include "ps3emu/ps3types.h"
#include "ps3emu/error_codes.h"
#include "../system/cellSysutil.h"
#include "../../runtime/ppu/ppu_memory.h"

#include <stdio.h>

#define CELL_MUSIC2_OK                       0
#define CELL_MUSIC2_CANCELED                 1
#define CELL_MUSIC2_ERROR_PARAM              0x8002C101
#define CELL_MUSIC2_ERROR_BUSY               0x8002C102
#define CELL_MUSIC2_ERROR_NO_ACTIVE_CONTENT  0x8002C103
#define CELL_MUSIC2_ERROR_GENERIC            0x8002C1FF

#define CELL_MUSIC2_EVENT_INITIALIZE_RESULT          1
#define CELL_MUSIC2_EVENT_FINALIZE_RESULT            2
#define CELL_MUSIC2_EVENT_SELECT_CONTENTS_RESULT     3
#define CELL_MUSIC2_EVENT_SET_PLAYBACK_COMMAND_RESULT 4
#define CELL_MUSIC2_EVENT_SET_VOLUME_RESULT          5
#define CELL_MUSIC2_EVENT_SET_SELECTION_CONTEXT_RESULT 6

#define CELL_MUSIC2_PB_STATUS_STOP 0

static u32 s_cb_opd;     /* guest OPD of the title's CellMusic2Callback */
static u32 s_userdata;   /* guest pointer, passed back untouched */
static int s_initialized;

static void music_event(u32 event, u32 param)
{
    if (!s_cb_opd) return;
    const u64 args[8] = { event, param, s_userdata, 0, 0, 0, 0, 0 };
    cellSysutilQueueGuestCallbackArgs(s_cb_opd, args);
}

s32 cellMusicInitialize2(s32 mode, s32 spuPriority, void* func, void* userData)
{
    printf("[cellMusic] Initialize2(mode=%d, spuPrio=%d, cb=0x%X)\n", mode, spuPriority,
           (u32)(uintptr_t)func);
    if (!func)
        return (s32)CELL_MUSIC2_ERROR_PARAM;
    s_cb_opd = (u32)(uintptr_t)func;
    s_userdata = (u32)(uintptr_t)userData;
    s_initialized = 1;
    music_event(CELL_MUSIC2_EVENT_INITIALIZE_RESULT, CELL_MUSIC2_OK);
    return CELL_OK;
}

s32 cellMusicFinalize2(void)
{
    printf("[cellMusic] Finalize2()\n");
    if (!s_initialized)
        return (s32)CELL_MUSIC2_ERROR_GENERIC;
    music_event(CELL_MUSIC2_EVENT_FINALIZE_RESULT, CELL_MUSIC2_OK);
    s_initialized = 0;
    return CELL_OK;
}

/* The XMB picker: nothing to pick from, so the user "cancels". */
s32 cellMusicSelectContents2(void)
{
    printf("[cellMusic] SelectContents2() -> canceled\n");
    if (!s_initialized)
        return (s32)CELL_MUSIC2_ERROR_GENERIC;
    music_event(CELL_MUSIC2_EVENT_SELECT_CONTENTS_RESULT, CELL_MUSIC2_CANCELED);
    return CELL_OK;
}

s32 cellMusicGetSelectionContext2(void* context)
{
    (void)context;
    if (!s_initialized)
        return (s32)CELL_MUSIC2_ERROR_GENERIC;
    return (s32)CELL_MUSIC2_ERROR_NO_ACTIVE_CONTENT;
}

s32 cellMusicSetSelectionContext2(void* context)
{
    if (!s_initialized)
        return (s32)CELL_MUSIC2_ERROR_GENERIC;
    if (!context)
        return (s32)CELL_MUSIC2_ERROR_PARAM;
    music_event(CELL_MUSIC2_EVENT_SET_SELECTION_CONTEXT_RESULT, CELL_MUSIC2_OK);
    return CELL_OK;
}

s32 cellMusicSetPlaybackCommand2(s32 command, void* param)
{
    (void)param;
    printf("[cellMusic] SetPlaybackCommand2(%d)\n", command);
    if (!s_initialized)
        return (s32)CELL_MUSIC2_ERROR_GENERIC;
    music_event(CELL_MUSIC2_EVENT_SET_PLAYBACK_COMMAND_RESULT, CELL_MUSIC2_OK);
    return CELL_OK;
}

s32 cellMusicGetPlaybackStatus2(s32* status)
{
    u32 ea = (u32)(uintptr_t)status;
    if (!ea)
        return (s32)CELL_MUSIC2_ERROR_PARAM;
    vm_write32(ea, CELL_MUSIC2_PB_STATUS_STOP);
    return CELL_OK;
}

/* The level arrives in f1; nothing plays, so it is not kept. */
s32 cellMusicSetVolume2(void)
{
    if (!s_initialized)
        return (s32)CELL_MUSIC2_ERROR_GENERIC;
    music_event(CELL_MUSIC2_EVENT_SET_VOLUME_RESULT, CELL_MUSIC2_OK);
    return CELL_OK;
}

s32 cellMusicGetVolume2(float* level)
{
    u32 ea = (u32)(uintptr_t)level;
    if (!ea)
        return (s32)CELL_MUSIC2_ERROR_PARAM;
    vm_write32(ea, 0x3F800000u);   /* 1.0f */
    return CELL_OK;
}
