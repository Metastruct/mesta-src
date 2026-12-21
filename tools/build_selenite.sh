#!/bin/sh
# Build the OPTIONAL selenite native module (async HTTP/WS/TCP runtime, Apache-2.0,
# https://github.com/blueshank-gh/selenite) and install it next to the other plugins as
# build/bin/selenite.so. The game runs fine without it (fastdl + photo fetches then use
# the blocking http-plugin threads); with it they go async (game/lib/selenite.lua).
#
# The source is a dependency, not vendored: clone it outside the repo (default ~/selenite-src,
# override with SELENITE_SRC), submodules included. Upstream is early development and promises
# breaking changes: pin a commit you tested (the pinned one is in docs/THIRD_PARTY.md).
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
src=${SELENITE_SRC:-$HOME/selenite-src}

if [ ! -d "$src/src" ]; then
  git clone https://github.com/blueshank-gh/selenite "$src"
fi
git -C "$src" submodule update --init --depth 1

# selenite.rtc (WebRTC data channels) needs libdatachannel, which Debian doesn't package: build it from
# source (https://github.com/paullouisageneau/libdatachannel, a release tag with submodules) as static,
# position-independent libraries into a prefix, e.g.
#   cmake -S libdatachannel -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
#     -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DNO_MEDIA=ON -DNO_EXAMPLES=ON -DNO_TESTS=ON \
#     -DCMAKE_INSTALL_PREFIX=$HOME/deps/libdatachannel && cmake --build build && cmake --install build
# LIBDATACHANNEL_ROOT names that prefix (default ~/deps/libdatachannel when it exists). Without it
# selenite builds with selenite.rtc off.
rtc_root=${LIBDATACHANNEL_ROOT:-}
if [ -z "$rtc_root" ] && [ -d "$HOME/deps/libdatachannel" ]; then rtc_root=$HOME/deps/libdatachannel; fi
rtc_flags=""
if [ -n "$rtc_root" ]; then rtc_flags="-DSELENITE_RTC_ROOT=$rtc_root -DCMAKE_PREFIX_PATH=$rtc_root"; fi

# benchmarks need sources the shallow clone may lack and we do not want them: off
cmake -S "$src" -B "$src/build/linux-x64" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release -DSELENITE_BUILD_BENCHMARKS=OFF $rtc_flags
cmake --build "$src/build/linux-x64" --target selenite_vjit

cp "$src/build/linux-x64/bin/Release/selenite_vjit_linux64.so" "$root/build/bin/selenite.so"
echo "installed $root/build/bin/selenite.so ($(du -h "$root/build/bin/selenite.so" | cut -f1))"