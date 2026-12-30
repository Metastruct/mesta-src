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
# engine/lovr is our LÖVR fork (branch mesta). Only check it out when it isn't there yet: on a dev machine it may be
# on a branch someone is working on, and this builds whatever is checked out. (install_server.sh moves the server's
# checkout to the pinned commit itself.)
[ -f "$src/CMakeLists.txt" ] || git -C "$root" submodule update --init engine/lovr
git -C "$src" submodule update --init --recursive
mkdir -p "$src/build-server"
cd "$src/build-server"
cmake .. -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_FLAGS=-DLUAJIT_USE_PERFTOOLS \
  -DLOVR_ENABLE_GRAPHICS=OFF -DLOVR_ENABLE_HEADSET=OFF -DLOVR_ENABLE_AUDIO=OFF \
  -DLOVR_USE_STEAM_AUDIO=OFF -DLOVR_USE_GLSLANG=OFF
cmake --build . --parallel "${1:-$(nproc)}"
# crash reports with the Lua stack (optional, game/lib/crash.lua); the server runs without them too
"$root/tools/build_crash.sh" "$src/build-server" || echo "no crash reports: tools/build_crash.sh failed"
# the version stamp the game prints at startup (gitignored; CI writes the same file for dist builds)
git -C "$root" rev-parse --short HEAD > "$root/game/BUILD" 2>/dev/null || true
echo "built: $src/build-server/bin/lovr (or ./lovr)"
