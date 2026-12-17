#!/bin/sh
# Build a headless LÖVR for the dedicated server (Linux). No window, graphics, audio or headset.
# Needs: git, cmake, a C compiler (gcc/clang), make or ninja.
# usage: tools/build_server_linux.sh [jobs]
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
src="$root/engine/lovr"
git -C "$root" submodule update --init engine/lovr
git -C "$src" submodule update --init --recursive
mkdir -p "$src/build-server"
cd "$src/build-server"
cmake .. -DCMAKE_BUILD_TYPE=Release \
  -DLOVR_ENABLE_GRAPHICS=OFF -DLOVR_ENABLE_HEADSET=OFF -DLOVR_ENABLE_AUDIO=OFF \
  -DLOVR_USE_GLFW=OFF -DLOVR_USE_STEAM_AUDIO=OFF -DLOVR_USE_GLSLANG=OFF
cmake --build . --parallel "${1:-$(nproc)}"
echo "built: $src/build-server/bin/lovr (or ./lovr)"
