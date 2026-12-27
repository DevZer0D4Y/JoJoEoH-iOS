# JoJo's Bizarre Adventure: Eyes of Heaven for iOS

*JoJo's Bizarre Adventure: Eyes of Heaven* (PS3, 2015) as a native iPhone app. The game's PowerPC and SPU code is
translated ahead of time and compiled for ARM64, and its graphics are drawn with Metal: no emulator, no JIT.
Built on the [ps3recomp](https://github.com/sp00nznet/ps3recomp) toolkit.

**Bring your own game.** This repository has no game files, no firmware files and no keys.

## Features

- **30 fps**, the speed of the PS3 game, with evenly spaced frames
- Story mode, versus fights, menus, cutscenes, music, voices and sound effects
- Resolution 50–100 % with MetalFX upscaling, SMAA and 4× anisotropic filtering
- **JoJo touch controls**: move any button, resize each one from 50 % to 200 %, set the opacity
- Bluetooth controllers
- Import from an extracted disc folder or an ISO, on the phone
- Shaders and pipelines are kept between runs

## You need

- An iPhone 16 or newer on iOS 17 or later. The app is compiled for the A18 chip; older phones may not start it.
- The **Japanese disc `BLJS10318`, version 1.00**: its `PS3_GAME` folder, or an ISO of it. The app is made from this
  disc's program, so other versions do not work. The game is in Japanese.
- That disc's `EBOOT.BIN` decrypted to `EBOOT.elf`. You do this once on a computer with [RPCS3](https://rpcs3.net) (below).
- About 9 GB free: 4.3 GB for the disc's files and 3.5 GB that the game installs the first time it starts.

## Install

1. Download the IPA from [Releases](../../releases) and sign it with ESign, AltStore, SideStore, Sideloadly or similar.
2. On a computer, open RPCS3 and choose **Utilities › Decrypt PS3 Binaries**. Pick `PS3_GAME/USRDIR/EBOOT.BIN` from
   your disc's files. RPCS3 saves `EBOOT.elf` next to it.
3. Open the app once, so its folders appear in the Files app. Then copy your files in:

   ```
   On My iPhone/JoJo Eyes of Heaven/jojo/vfs/PS3_GAME/     the disc's PS3_GAME folder
   On My iPhone/JoJo Eyes of Heaven/jojo/EBOOT.elf         the decrypted program
   ```

   With an ISO, tap **Choose ISO…** in the app instead of copying the folder. A decrypted ISO works as it is; an
   encrypted one needs its `.dkey` file. You can delete the ISO afterwards.
4. Tap **Check again**. The first start installs the game's data, as on a PS3, and takes a few minutes.

App name: **JoJo Eyes of Heaven**. Bundle ID: `com.devz.jojoeoh`. Installing a newer version over the old one with the
same ID keeps your game files and saves. Deleting the app removes them.

## Controls and settings

Tap the gear at the top of the screen:

- **Move & resize controls**: drag a button to move it, tap it to resize it.
- **Touch controls opacity**, and a reset for positions, sizes and opacity.
- **Display**: resolution, upscaling, frame rate and screen shape.
- **Cheats & settings**: engine switches and the FPS counter. The defaults are the ones that were tested.

## If something goes wrong

Logs are in `Documents/logs/` in the Files app (`latest.log` is the last run). If the app closes by itself, the log ends
with a `[crash]` block. Attach it when you open an issue.

## Building from source

On an Apple silicon Mac with Xcode, CMake, Ninja and Python 3. You need your own `EBOOT.elf` and the decrypted PS3
firmware modules; everything made from them stays in your work folder and never goes into this repository.
The steps are in [ios/README.md](ios/README.md).

| Folder | What it is |
| --- | --- |
| [`ios/`](ios/README.md) | The iOS app: window, touch controls, import, settings, logs, build scripts |
| `jojo-lle/` | The port: start-up, per-game hooks, CMake project and lifting tools |
| `ps3recomp/` | The toolkit it is built on, with this port's changes |

`scripts/install_hooks.sh` installs a commit check that refuses game files, keys and local paths.

## Credits

The port stands on [ps3recomp](https://github.com/sp00nznet/ps3recomp) by Ned Heller and contributors,
[NoahBPeterson's fork](https://github.com/NoahBPeterson/ps3recomp), and the inFAMOUS 2 ports by
[erikomis](https://github.com/erikomis/infamous2-recomp) and [SamiEnazi](https://github.com/SamiEnazi/infamous2-port).
The full list is in [CREDITS.md](CREDITS.md).

## License

MIT, see [LICENSE](LICENSE); third-party parts keep their own licenses. A fan project, not affiliated with or endorsed by
Sony, Bandai Namco, CyberConnect2 or the owners of JoJo's Bizarre Adventure.
