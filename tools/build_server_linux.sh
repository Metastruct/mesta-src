#!/bin/sh
# Build a headless LÖVR for the dedicated server (Linux). No window, graphics, audio or headset.
# Needs: git, cmake, a C compiler (gcc/clang), make or ninja, libcurl headers (the lovr-http plugin), and X11 headers even though no window opens
# (LÖVR's platform layer links them; GLFW is used because the native xcb backend doesn't compile on dev):
#   apt install libcurl4-openssl-dev libx11-dev libx11-xcb-dev libxrandr-dev libxinerama-dev libxcursor-dev libxi-dev \
#     libxcb1-dev libxcb-xkb-dev libxcb-xinput-dev libxkbcommon-dev libxkbcommon-x11-dev
# usage: tools/build_server_linux.sh [jobs]
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
src="$root/engine/lovr"
# undo our engine patches first, so a changed engine commit checks out cleanly (they are applied again below)
if [ -d "$src/.git" ] || [ -f "$src/.git" ]; then
  for patch in "$root"/engine/patches/*.patch; do
    [ -f "$patch" ] && git -C "$src" apply -R --check "$patch" 2>/dev/null && git -C "$src" apply -R "$patch"
  done
fi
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
  -DCMAKE_C_FLAGS=-DLUAJIT_USE_PERFTOOLS \
  -DLOVR_ENABLE_GRAPHICS=OFF -DLOVR_ENABLE_HEADSET=OFF -DLOVR_ENABLE_AUDIO=OFF \
  -DLOVR_USE_STEAM_AUDIO=OFF -DLOVR_USE_GLSLANG=OFF
cmake --build . --parallel "${1:-$(nproc)}"
# the version stamp the game prints at startup (gitignored; CI writes the same file for dist builds)
git -C "$root" rev-parse --short HEAD > "$root/game/BUILD" 2>/dev/null || true
echo "built: $src/build-server/bin/lovr (or ./lovr)"
