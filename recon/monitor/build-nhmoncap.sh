#!/bin/bash
# Збірка nhmoncap для годинника: armv7 (armeabi-v7a), статичний бінарник, Android NDK.
# Запуск із кореня репозиторію:  bash recon/monitor/build-nhmoncap.sh
# Нічого не надсилає на пристрій.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
NDK="${ANDROID_NDK_HOME:-$HOME/Library/Android/sdk/ndk/29.0.14206865}"
TC="$NDK/toolchains/llvm/prebuilt/darwin-x86_64/bin"
CC="$TC/armv7a-linux-androideabi33-clang"

[ -x "$CC" ] || { echo "немає компілятора NDK: $CC" >&2; exit 1; }

"$CC" -static -O2 -Wall -Wextra -Werror \
	-march=armv7-a -mthumb -mfpu=vfpv3-d16 -mfloat-abi=softfp \
	-fstack-protector-strong -D_FORTIFY_SOURCE=2 \
	-o "$HERE/nhmoncap" "$HERE/nhmoncap.c"
"$TC/llvm-strip" --strip-all "$HERE/nhmoncap"

file "$HERE/nhmoncap"
"$TC/llvm-readelf" -hd "$HERE/nhmoncap" | grep -E 'Class|Machine|Type:|Flags|NEEDED|no dynamic' || true
shasum -a 256 "$HERE/nhmoncap"
ls -l "$HERE/nhmoncap"
