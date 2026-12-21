#!/bin/sh
# Copy the license texts of everything a mesta build ships into <dest> (used by the CI package steps).
# usage: tools/collect_licenses.sh <dest>
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
dest=${1:?usage: collect_licenses.sh <dest>}
lovr="$root/engine/lovr"
mkdir -p "$dest"
copy() { [ -f "$2" ] && cp "$2" "$dest/$1" || echo "warning: no license file $2" >&2; }
copy LOVR.txt "$lovr/LICENSE"
copy LuaJIT.txt "$lovr/deps/luajit/COPYRIGHT"
copy Jolt.txt "$lovr/deps/jolt/LICENSE"
copy joltc.txt "$lovr/deps/joltc/LICENSE"
copy GLFW.txt "$lovr/deps/glfw/LICENSE.md"
copy msdfgen.txt "$lovr/deps/msdfgen/LICENSE.txt"
copy OpenXR-loader.txt "$lovr/deps/openxr/LICENSE"
copy SteamAudio.txt "$lovr/deps/phonon/LICENSE.md"
copy glslang.txt "$lovr/deps/glslang/LICENSE.txt"
copy lovr-http.txt "$lovr/plugins/lovr-http/LICENSE"
copy jsmn.txt "$lovr/src/lib/jsmn/LICENSE"
copy luajitsocket.txt "$root/game/lib/thirdparty/ljsocket/LICENSE"
copy gurl.txt "$root/game/lib/thirdparty/gurl/LICENSE"
cp "$root/docs/THIRD_PARTY.md" "$dest/README.md"
