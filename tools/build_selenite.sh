#!/bin/sh
# Build the OPTIONAL selenite native module (async HTTP/WS/TCP runtime, Apache-2.0,
# https://github.com/blueshank-gh/selenite) and install it next to the other plugins as
# build/bin/selenite.so. The game runs fine without it (fastdl + photo fetches then use
# the blocking http-plugin threads); with it they go async (game/lib/selenite.lua).
#
# The source is a dependency, not vendored: clone it outside the repo (default ~/selenite-src,
# override with SELENITE_SRC), submodules included. Upstream is early development and promises
# breaking changes: pin a commit you tested (the pinned one is in docs/THIRD_PARTY.md).
#
# Environment: SELENITE_SRC (source tree), SELENITE_COMMIT (check this commit out; a fresh clone gets the tested
# pin below, an existing tree is left on whatever it has unless this is set), SELENITE_OUT (where the module goes,
# default build/bin/selenite.so; the dedicated server wants it next to its own lovr,
# engine/lovr/build-server/bin/selenite.so), LIBDATACHANNEL_ROOT (below).
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
src=${SELENITE_SRC:-$HOME/selenite-src}
pin=bf68ba1 # the tested commit (docs/THIRD_PARTY.md)
out=${SELENITE_OUT:-$root/build/bin/selenite.so}

if [ ! -d "$src/src" ]; then
  git clone -q https://github.com/blueshank-gh/selenite "$src"
  commit=${SELENITE_COMMIT:-$pin}
else
  commit=${SELENITE_COMMIT:-}
fi
if [ -n "$commit" ] && [ "$(git -C "$src" rev-parse HEAD)" != "$(git -C "$src" rev-parse "$commit^{commit}" 2>/dev/null)" ]; then
  git -C "$src" cat-file -e "$commit^{commit}" 2>/dev/null || git -C "$src" fetch -q origin
  git -C "$src" checkout -q --detach "$commit"
fi
git -C "$src" submodule update --init --depth 1

# selenite.rtc (WebRTC data channels) needs libdatachannel, which Debian doesn't package:
# tools/build_libdatachannel.sh builds it from source (static, position-independent) into ~/deps/libdatachannel.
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

# copy, then rename over the old one: a running game has the old file mapped, and overwriting it in place
# (plain cp truncates it) would crash that process
mkdir -p "$(dirname "$out")"
cp "$src/build/linux-x64/bin/Release/selenite_vjit_linux64.so" "$out.new"
mv -f "$out.new" "$out"
echo "installed $out ($(du -h "$out" | cut -f1))"