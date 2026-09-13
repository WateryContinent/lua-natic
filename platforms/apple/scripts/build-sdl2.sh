#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
if [[ "${PLATFORM_NAME:-}" != iphoneos ]]; then
  printf 'error: This SDL build is for physical iPhones and iPads only.\n' >&2
  exit 1
fi
command -v cmake >/dev/null || { printf 'error: Install CMake before building.\n' >&2; exit 1; }
CONFIG=Release
[[ "${CONFIGURATION:-}" == Debug ]] && CONFIG=Debug
OUT="$ROOT/build/sdl2-$CONFIG"
cmake -S "$ROOT/SDL" -B "$OUT" -G 'Unix Makefiles' \
  -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$SDKROOT" \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 \
  -DCMAKE_BUILD_TYPE="$CONFIG" -DSDL_SHARED=OFF -DSDL_STATIC=ON \
  -DSDL_TEST=OFF -DSDL_TESTS=OFF -DSDL_CMAKE_DEBUG_POSTFIX= \
  -DSDL_INSTALL=OFF -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGNING_ALLOWED=NO
cmake --build "$OUT" --target SDL2-static SDL2main --parallel 4
mkdir -p "$BUILT_PRODUCTS_DIR"
# CMake keeps the UIKit main entrypoint in a separate archive. Package both
# into the dependency that liblove links, matching the old prebuilt library.
xcrun libtool -static -o "$BUILT_PRODUCTS_DIR/libSDL2-luanatic.a" \
  "$OUT/libSDL2.a" "$OUT/libSDL2main.a"
