#!/usr/bin/env sh
# Builds lib/android/<abi>/stb_*.a for every Android ABI with the NDK's clang.
# Needs ODIN_ANDROID_NDK to point at an NDK.
set -e

if [ -z "$ODIN_ANDROID_NDK" ]; then
	echo "ODIN_ANDROID_NDK is not set" >&2
	exit 1
fi

ODIN_ROOT=${ODIN_ROOT:-$(cd "$(dirname "$0")/../../.." && pwd)}

# Odin's minimum Android API level.
API=29

case "$(uname -s)" in
	Linux*)               HOST=linux-x86_64 ;;
	Darwin*)              HOST=darwin-x86_64 ;;
	MINGW*|MSYS*|CYGWIN*) HOST=windows-x86_64 ;;
	*) echo "unsupported host $(uname -s)" >&2; exit 1 ;;
esac
BIN="$ODIN_ANDROID_NDK/toolchains/llvm/prebuilt/$HOST/bin"

cd "$ODIN_ROOT/vendor/stb/src" || exit 1

for pair in arm64-v8a:aarch64-linux-android x86_64:x86_64-linux-android armeabi-v7a:armv7a-linux-androideabi x86:i686-linux-android; do
	abi=${pair%%:*}
	triple=${pair#*:}

	mkdir -p "../lib/android/$abi"
	for name in stb_image stb_image_write stb_image_resize2 stb_truetype stb_rect_pack stb_vorbis stb_sprintf; do
		"$BIN/clang" --target="$triple$API" -c -O2 -fPIC "$name.c" -o "${name}_$abi.o"
		rm -f "../lib/android/$abi/$name.a"
		"$BIN/llvm-ar" rcs "../lib/android/$abi/$name.a" "${name}_$abi.o"
		rm "${name}_$abi.o"
	done
done
