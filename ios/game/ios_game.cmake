# JoJo's Bizarre Adventure: Eyes of Heaven (BLJS10318) on iOS: the app's
# built-in arguments and environment (Info.plist PS3Args / PS3Env;
# ps3ios_shell.m expands $DOCS and $LIBRARY, Documents/env.txt and args.txt
# override).
#
# Device layout (Documents, visible in the Files app):
#   jojo/vfs/PS3_GAME/...      the disc's PS3_GAME folder (EBOOT.BIN is decrypted
#                              on the phone the first time, to jojo/EBOOT.elf)
#   jojo/vfs/dev_hdd0/         the game's HDD data, saves' parent
#   jojo/dev_flash/            firmware files the runtime reads (fonts)
#   jojo/gamedata/             saves and settings
#   logs/                      one log per run
set(PS3IOS_ARGS_XML "<string>$DOCS/jojo/EBOOT.elf</string>")

set(_env
    PS3_VFS_ROOT        "$DOCS/jojo/vfs"
    PS3_HDD0_ROOT       "$DOCS/jojo/vfs/dev_hdd0"
    PS3_DEV_FLASH       "$DOCS/jojo/dev_flash"
    PS3_GAMEDATA_ROOT   "$DOCS/jojo/gamedata"
    PS3_OVERLAY_INI     "$DOCS/jojo/overlay.ini"
    PS3_MODS_DIR        "$DOCS/jojo/mods"
    PS3_GAME_MODS_DIR   "$DOCS/jojo/mods"
    PS3_GAME_MODS_STATE "$DOCS/jojo/mods.ini"
    PS3_HDTEX_DIR       "$DOCS/jojo/hdtex"
    PS3_NATIVE_JOBS_THREADS "4"
    PS3_NATIVE_JOBS_PRIO "1"
    PS3_DISCORD         "0"
    PS3_PC_RENDER       "0"
    SPU_FLOAT_RZ        "1"
    PS3_SHADER_CACHE    "$LIBRARY/Application Support/shader-cache"
    PS3_TITLE           "JoJo Eyes of Heaven"
    # The disc is Japanese only; the system language stays the device's.
    PS3_VERBOSE         "0"
    PS3_USLEEP_MIN_US   "100"
    PS3_IOS_PROF        "0"
    PS3_FRAMEGEN        "0"
    PS3_FLIP_DIV        "0"
    # The game targets 30 on the PS3; hold the screen to an even 30.
    PS3_FPS_LOCK        "30"
    PS3_DISPLAY_FPS     "30"
    # Each picture presented AT its 1/30 s slot (not "no sooner than"), with
    # the vblank ticks locked to the screen's refresh: no 33/42 ms judder.
    PS3_PRESENT_GRID    "1"
    # Log the game's own frame spacing every 10 s ([cadence]) next to [display].
    JOJO_CADENCE        "1"
    PS3_RES_SCALE       "0.75"
    PS3_UPSCALE         "metalfx"
    PS3_UPSCALE_MAX     "2"
    PS3_ANISO           "4"
    PS3_AA              "smaa"
    PS3_SPU_QOS         "initiated"
    PS3RECOMP_METAL_ENCODE_THREAD "0"   # JoJo: off (half-drawn frames shown on the phone with 1; Mac runs 0)
    PS3RECOMP_ENG_FPSLOG "1"
    PS3_IOS_FPS         "1"
    GCM_SEMA_ACQUIRE    "1"
    GCM_SEMA_ACQUIRE_MS "200"
    GCM_PARK_GRACE_MS   "1000"
    PS3_QOS             "1"
    PS3_HOT_QOS         "1"
    # Guest GCM handlers on their own thread: the game's VSync thread waits on a
    # semaphore its vblank handler posts while every other thread blocks.
    GCM_HANDLER_THREAD  "1"
    # inFAMOUS 2's native SPU-job replacements: not this title's jobs.
    PS3_NATIVE_JOBS     "0")
set(PS3IOS_ENV_XML "")
list(LENGTH _env _n)
math(EXPR _last "${_n} - 1")
foreach(_i RANGE 0 ${_last} 2)
    math(EXPR _j "${_i} + 1")
    list(GET _env ${_i} _k)
    list(GET _env ${_j} _v)
    string(APPEND PS3IOS_ENV_XML "<key>${_k}</key><string>${_v}</string>")
endforeach()

set(PS3IOS_BUNDLE_ID   "com.devz.jojoeoh"     CACHE STRING "iOS bundle identifier")
set(PS3IOS_BUNDLE_NAME "JoJo Eyes of Heaven"  CACHE STRING "iOS app name")
