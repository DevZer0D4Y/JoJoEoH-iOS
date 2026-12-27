# Credits

## Toolkit

- [ps3recomp](https://github.com/sp00nznet/ps3recomp) by Ned Heller (sp00nznet) and
  [contributors](ps3recomp/CONTRIBUTORS.md): the PPU and SPU lifters, the runtime and the project template. MIT.
- [NoahBPeterson/ps3recomp](https://github.com/NoahBPeterson/ps3recomp), branch `infamous/rebase-v0.13.0`: the fork the
  toolkit here starts from (commit `770660a`), with the firmware modules run as translated code. MIT.
- [SamiEnazi/infamous2-port](https://github.com/SamiEnazi/infamous2-port): the engine work merged on top, above all the
  renderer. MIT.
- [erikomis/infamous2-recomp](https://github.com/erikomis/infamous2-recomp) by Erik Martins: the macOS port that
  `jojo-lle/` starts from, and `lift_relocmods.py`. MIT.

What this copy of the toolkit leaves out: the top-level tests, CI and packaging, `tools/pkg_extract.py`, and every
decryption key (`libs/filesystem/edat.c`, `runtime/ppu/sdata_decrypt.h` and `tools/extract_jobmods.py` are zeroed).

## App

- Touch controls: the gamepad of [JoJoASBR-iOS](https://github.com/DevZer0D4Y/JoJoASBR-iOS), built on
  [nxnative](https://github.com/seedds/nxnative) by seedds. MIT
  ([license](ios/app/dmpad/LICENSE-JoJoASBR-iOS)).

## Libraries

- [SDL3](https://www.libsdl.org/) (zlib), [glslang](https://github.com/KhronosGroup/glslang) and
  [SPIRV-Cross](https://github.com/KhronosGroup/SPIRV-Cross) (Khronos)
- In `ps3recomp/third_party`, each with its own license: Dear ImGui, SMAA, FXAA, AMD FidelityFX (CAS, FSR 1, FSR 2),
  SDL_GameControllerDB, rcheevos, and the ATRAC3 decoder of FFmpeg as packaged by PPSSPP (LGPL-2.1 or later)

## Reference

- [RPCS3](https://github.com/RPCS3/rpcs3): the reference for how the console behaves, and the tool players use to decrypt
  their own executable
- [PS3 Developer Wiki](https://www.psdevwiki.com/ps3/)

## Game

JoJo's Bizarre Adventure: Eyes of Heaven was developed by CyberConnect2 and published by Bandai Namco. No game or firmware
data is included here; you need your own copy.
