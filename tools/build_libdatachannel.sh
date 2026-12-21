#!/bin/sh
# Build libdatachannel (WebRTC data channels, MPL-2.0, https://github.com/paullouisageneau/libdatachannel) from
# source for selenite.rtc: Debian doesn't package it. Static, position-independent libraries (they are linked into
# selenite.so), no media transport (selenite.rtc is data channels only), against the system OpenSSL.
#   usage: tools/build_libdatachannel.sh [prefix]     (default ~/deps/libdatachannel)
# Skipped when the prefix already holds this version. Needs git, cmake, ninja, a C++ compiler and libssl-dev.
# tools/build_selenite.sh finds the default prefix by itself; for another one set LIBDATACHANNEL_ROOT.
set -e
version=${LIBDATACHANNEL_VERSION:-v0.25.0}
prefix=${1:-$HOME/deps/libdatachannel}
src=${LIBDATACHANNEL_SRC:-$HOME/deps/src/libdatachannel-$version}

if [ -f "$prefix/lib/cmake/LibDataChannel/LibDataChannelConfig.cmake" ] && \
   [ "$(cat "$prefix/.version" 2>/dev/null)" = "$version" ]; then
  echo "libdatachannel $version already in $prefix"
  exit 0
fi

if [ ! -f "$src/CMakeLists.txt" ]; then
  mkdir -p "$(dirname "$src")"
  git clone -q --depth 1 --branch "$version" --recurse-submodules --shallow-submodules \
    https://github.com/paullouisageneau/libdatachannel "$src"
fi

cmake -S "$src" -B "$src/build" -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
  -DNO_MEDIA=ON -DNO_EXAMPLES=ON -DNO_TESTS=ON \
  -DCMAKE_INSTALL_PREFIX="$prefix"
cmake --build "$src/build"
cmake --install "$src/build"
echo "$version" > "$prefix/.version"
echo "installed libdatachannel $version into $prefix"
