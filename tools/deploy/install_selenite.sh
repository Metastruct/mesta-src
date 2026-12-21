#!/bin/sh
# Optional part of the server install: build the selenite native module with selenite.rtc (WebRTC data channels)
# for the dedicated server. Run as root (install_server.sh calls it after the engine build):
#   sh install_selenite.sh <checkout dir> <user>
# Installs missing build packages with apt, then as <user> builds libdatachannel (tools/build_libdatachannel.sh,
# into ~user/deps/libdatachannel, only when missing) and selenite at its pinned commit (tools/build_selenite.sh, into
# engine/lovr/build-server/bin/selenite.so next to the server's lovr, only when the pin or libdatachannel changed).
# Never fails the install: a step that fails prints a WARNING and the server runs without selenite (or without
# its rtc), as before. MESTA_SKIP_SELENITE=1 skips all of it.
dir=${1:?usage: install_selenite.sh <checkout dir> <user>}
user=${2:?usage: install_selenite.sh <checkout dir> <user>}
home=$(getent passwd "$user" | cut -d: -f6)
as_user() { runuser -u "$user" -- "$@"; }

if [ -n "$MESTA_SKIP_SELENITE" ]; then echo "selenite: skipped (MESTA_SKIP_SELENITE)"; exit 0; fi

selenite_commit=bf68ba1 # keep in step with tools/build_selenite.sh and docs/THIRD_PARTY.md
ldc_version=v0.25.0     # keep in step with tools/build_libdatachannel.sh
ldc_prefix="$home/deps/libdatachannel"
out="$dir/engine/lovr/build-server/bin/selenite.so"
log="$home/deps/selenite-install.log"
stamp="selenite $selenite_commit libdatachannel $ldc_version"

if [ -f "$out" ] && [ "$(cat "$out.built" 2>/dev/null)" = "$stamp" ]; then
  echo "selenite: up to date ($stamp)"
  exit 0
fi

# build packages (the engine build already needs git, cmake, a compiler and the libcurl headers)
missing=""
for pkg in git cmake ninja-build g++ pkg-config libssl-dev libcurl4-openssl-dev libsodium-dev zlib1g-dev; do
  dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q 'install ok installed' || missing="$missing $pkg"
done
if [ -n "$missing" ]; then
  echo "selenite: installing$missing"
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $missing >/dev/null 2>&1 || {
    apt-get update -qq >/dev/null 2>&1
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $missing >/dev/null 2>&1
  } || echo "WARNING: selenite: could not install$missing; trying the build anyway"
fi

as_user mkdir -p "$home/deps"
: > "$log" && chown "$user" "$log"
if ! as_user sh "$dir/tools/build_libdatachannel.sh" "$ldc_prefix" >> "$log" 2>&1; then
  echo "WARNING: selenite: the libdatachannel build failed (see $log); building selenite without rtc"
fi
if ! as_user env SELENITE_SRC="$home/deps/selenite-src" SELENITE_COMMIT="$selenite_commit" SELENITE_OUT="$out" \
     LIBDATACHANNEL_ROOT="$ldc_prefix" sh "$dir/tools/build_selenite.sh" >> "$log" 2>&1; then
  echo "WARNING: selenite: the build failed (see $log); the server runs without selenite"
  exit 0
fi
if grep -q 'libdatachannel found for selenite.rtc' "$log"; then
  echo "$stamp" | as_user tee "$out.built" >/dev/null
  echo "selenite: installed $out with selenite.rtc"
else
  # no stamp: the next deploy tries the rtc build again
  rm -f "$out.built"
  echo "WARNING: selenite: installed $out without selenite.rtc (libdatachannel not found; see $log)"
fi
