#!/bin/sh
# Build assets/avatars/toastacuga.glb from the Tonguey Toastacuga unitypackage with headless Blender.
# usage: tools/build.sh [path/TongueyToastacuga-v5.5.1.unitypackage]   (BLENDER=/path/to/blender)
set -e
addon=$(cd "$(dirname "$0")/.." && pwd)
pkg=${1:-${TOAST_PKG:-TongueyToastacuga-v5.5.1.unitypackage}}
blender=${BLENDER:-blender}
[ -f "$pkg" ] || { echo "unitypackage not found: $pkg (see README.md)"; exit 1; }
mkdir -p "$addon/build" "$addon/assets/avatars"
"$blender" -b --factory-startup -P "$addon/tools/build_glb.py" -- "$pkg" "$addon/build" "$addon/assets/avatars/toastacuga.glb" > "$addon/build/blender.log" 2>&1 || true
grep -q BUILD_GLB_OK "$addon/build/blender.log" || { tail -30 "$addon/build/blender.log"; echo "conversion failed"; exit 1; }
grep -E "shape keys:|bones:|wrote " "$addon/build/blender.log"
