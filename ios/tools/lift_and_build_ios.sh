#!/bin/sh
# lift_and_build_ios.sh <work> -- from your own decrypted files to the iOS app.
#
# <work> holds:  game/EBOOT.elf    the Japanese disc's EBOOT.BIN (BLJS10318 1.00), decrypted
#                fw/{liblv2,libsysmodule,libsre,libspurs_jq,libatrac3plus,libfiber}.prx
#                                  firmware modules (dev_flash/sys/external/*.sprx), decrypted
#   RPCS3 decrypts all of them: Utilities > Decrypt PS3 Binaries, or `rpcs3 --decrypt <file>`.
# and gets:      port/ (the project + the translated code), build-ios/JoJoEoHRecomp.app
#
# Environment: PREFIX = the iOS libraries (ios/README.md), PY = a Python with ps3recomp/requirements.txt,
#              JOBS (default 4), CPU (default apple-a18).
# Room: the first PPU pass writes about 5.5 GB, deleted before the second.
set -e
work=$(cd "${1:?usage: $0 <work>}" && pwd)
repo=$(cd "$(dirname "$0")/../.." && pwd)
PREFIX="${PREFIX:?set PREFIX to the iOS libraries (ios/README.md)}"
PY="${PY:-$repo/.venv/bin/python}"; JOBS="${JOBS:-4}"; CPU="${CPU:-apple-a18}"
export PS3RECOMP="$repo/ps3recomp"
T="$PS3RECOMP/tools"; E="$work/game/EBOOT.elf"; port="$work/port"
[ -f "$E" ] || { echo "missing $E" >&2; exit 1; }
mkdir -p "$port" "$work/out"
cp -R "$repo/jojo-lle/." "$port/"
cd "$port"

echo "== firmware"
rm -rf lle lle_spu
for m in liblv2:0x30000000 libsysmodule:0x30180000 libsre:0x30100000 libspurs_jq:0x301A0000 \
         libatrac3plus:0x301C0000 libfiber:0x301E0000; do
    "$PY" "$T/lift_firmware_module.py" "$work/fw/${m%%:*}.prx" --base "${m##*:}" --out "lle/${m%%:*}"
done
"$PY" "$T/lift_firmware_spu.py" --module-dir lle/libsre --base 0x30100000 --name libsre --first-image-id 100 \
    --body 0x21480:0x2200:0xA00:0xA00:0x2110 --body 0x23680:0x1E40:0xA00:0xA00:0x1C80 \
    --body 0x2A180:0x3DA0:0xA00:0xA00:0x3D00 --out lle_spu
"$PY" "$T/lift_firmware_spu.py" --module-dir lle/libspurs_jq --base 0x301A0000 --name libspurs_jq \
    --first-image-id 110 --body 0x7200:0x5B40:0xA00:0xA00 --out lle_spu

echo "== SPU"
rm -rf spu
"$PY" "$T/extract_spu_images.py" "$E" -o spu/images
"$PY" "$T/build_spu_workloads.py" --images spu/images --lifted spu --out spu/spu_workloads.c \
    --register-fn jojo_spu_register_all --constructor --title jojo --eboot "$E" \
    --lift-arg=--merge-chunks --lift-arg=--return-entries \
    --extra-funcs spu_0000_at_01F1F380=0x21798,0x233F4,0x21848
"$PY" tools/lift_nusc.py "$E" --spu spu
"$PY" tools/lift_relocmods.py "$E" --out spu --span 0x01F1EC80:0x106A0,0x01F9F400:0x890 \
    --extra 0x01F61400:0x1584,0x01F61400:0x1590,0x01F61400:0x405C,0x01F1EC80:0x3DC,0x01F1EC80:0x60C

echo "== PPU"
# Two passes: the first finds the functions the loader's list misses, split_containers.py cuts the
# list at them, and the second writes about a tenth of the code.
lift() { "$PY" "$T/ppu_lifter.py" "$E" --functions "$1" --hle-stubs "$work/out/EBOOT.imports.json" \
    --code-end 0x1DA8BB0 --max-chunk-lines 150000 --jobs "$JOBS" --output "$2"; }
rm -rf "$work/pass1" "$work/recompiled"
"$PY" "$T/ppu_loader.py" "$E" -o "$work/out/"
lift "$work/out/EBOOT.functions.json" "$work/pass1/"
"$PY" tools/split_containers.py "$work/out/EBOOT.functions.json" "$work/pass1/ppu_recomp.h" \
    "$work/out/EBOOT.functions.split.json"
rm -rf "$work/pass1"
lift "$work/out/EBOOT.functions.split.json" "$work/recompiled/"

echo "== iOS build"
PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig" cmake -S "$port" -B "$work/build-ios" -G Ninja \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_FLAGS="-mcpu=$CPU" -DCMAKE_CXX_FLAGS="-mcpu=$CPU" \
    -DCMAKE_PREFIX_PATH="$PREFIX" -DCMAKE_FIND_ROOT_PATH="$PREFIX" \
    -DPS3RECOMP_DIR="$PS3RECOMP" -DPS3RECOMP_IOS_SDL2_SHIM="$repo/ios/sdl2shim" \
    -DPS3IOS_DIR="$repo/ios" -DRECOMP_DIR="$work/recompiled" -DPython3_EXECUTABLE="$PY"
ninja -C "$work/build-ios" -j "$JOBS"
echo "built: $work/build-ios/JoJoEoHRecomp.app"
