#!/bin/sh
# Build a headless LÖVR for the dedicated server (Linux). No window, graphics, audio or headset.
# Needs: git, cmake, a C compiler (gcc/clang), make or ninja, and xcb headers even though no window opens:
#   apt install libxcb1-dev libxcb-xkb-dev libxcb-xinput-dev libxkbcommon-dev libxkbcommon-x11-dev
# usage: tools/build_server_linux.sh [jobs]
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
src="$root/engine/lovr"
git -C "$root" submodule update --init engine/lovr
git -C "$src" submodule update --init --recursive
# local fixes for the engine (engine/patches/*.patch), applied once
for patch in "$root"/engine/patches/*.patch; do
  [ -f "$patch" ] || continue
  if git -C "$src" apply --check "$patch" 2>/dev/null; then
    git -C "$src" apply "$patch" && echo "applied $(basename "$patch")"
  fi
done
mkdir -p "$src/build-server"
cd "$src/build-server"
cmake .. -DCMAKE_BUILD_TYPE=Release \
  -DLOVR_ENABLE_GRAPHICS=OFF -DLOVR_ENABLE_HEADSET=OFF -DLOVR_ENABLE_AUDIO=OFF \
  -DLOVR_USE_GLFW=OFF -DLOVR_USE_STEAM_AUDIO=OFF -DLOVR_USE_GLSLANG=OFF
cmake --build . --parallel "${1:-$(nproc)}"
echo "built: $src/build-server/bin/lovr (or ./lovr)"
