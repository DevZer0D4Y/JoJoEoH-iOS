# The iOS app

The translated game, the ps3recomp runtime and its Metal backend, inside a UIKit app.

| Path | What it is |
| --- | --- |
| `app/ps3ios_shell.m` | The app: window, Metal view, start of the game's thread, logs, `[perf]` lines, the optional sampling profiler (`PS3_IOS_PROF=<Hz>`) |
| `app/ps3ios_game.m` | Finds the player's files, checks the disc and the executable, says what is missing |
| `app/ps3ios_iso.c`, `ps3ios_iso_ui.m` | Unpacks an ISO on the phone |
| `app/ps3ios_self.m` | Reads `EBOOT.BIN`. The keys to decrypt it are not included, so players bring `EBOOT.elf` |
| `app/dmpad/`, `ps3ios_touch.m` | Touch controls, their editor, and the Display panel |
| `app/ps3ios_extras.m` | The "Cheats & settings" screen |
| `app/ps3ios_crash.m` | Writes a `[crash]` block to the log if the app crashes |
| `game/ios_game.cmake` | The game's settings and bundle ID |
| `sdl2shim/` | The few SDL2 calls of the toolkit, on SDL3 |
| `tools/` | Lifting, building and packing |

## Files on the phone

```
jojo/vfs/PS3_GAME/    the disc's files
jojo/EBOOT.elf        the decrypted executable
jojo/vfs/dev_hdd0/    what the game installs on first start
jojo/gamedata/        saves
logs/                 one log per run, latest.log is the last
env.txt               optional: NAME=value lines that override game/ios_game.cmake
```

## Building

1. Python:

   ```sh
   python3 -m venv .venv && .venv/bin/pip install -r ps3recomp/requirements.txt
   ```

2. Build these as static arm64 iOS 17 libraries, installed into one folder (`PREFIX`):
   - [glslang](https://github.com/KhronosGroup/glslang) 16.6.0, with `-DENABLE_HLSL=ON -DENABLE_OPT=OFF`
   - [SPIRV-Cross](https://github.com/KhronosGroup/SPIRV-Cross), with `-DSPIRV_CROSS_ENABLE_C_API=ON`
   - [SDL3](https://github.com/libsdl-org/SDL)

3. Decrypt your own `EBOOT.BIN` and firmware modules with RPCS3, put them in a work folder as listed at the top of
   [`tools/lift_and_build_ios.sh`](tools/lift_and_build_ios.sh), then:

   ```sh
   PREFIX=<ios libraries> ios/tools/lift_and_build_ios.sh <work>
   ios/tools/make_ipa.sh <work>/build-ios/JoJoEoHRecomp.app JoJoEoH-iOS.ipa <build number> [icon.png]
   ```

The translated code is about 500 MB of C++, so the build takes a while and needs several GB of free space. Set `CPU` to
compile for another chip than the A18.

The app you build contains code from your copy of the game. Keep it to yourself.
