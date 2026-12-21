#!/bin/sh
# Builds libcimgui.so (Dear ImGui via cimgui, from sonoro1234/LuaJIT-ImGui, MIT) for the
# imgui_world addon. The source tree is cloned next to this script's parent (build/imgui-src)
# and the shared library lands in lib/<os>/ so the addon can find it by default.
#
# Linux needs the freetype headers: sudo apt install libfreetype-dev
set -e
here=$(cd "$(dirname "$0")" && pwd)
src="$here/build/imgui-src"
# lib/linux-x86_64 or lib/linux-arm64: the names imgui_world.lua's loader probes
out="$here/lib/$(uname -s | tr 'A-Z' 'a-z')-$(uname -m | sed 's/aarch64/arm64/')"
mkdir -p "$out"
if [ ! -d "$src" ]; then
  git clone --depth 1 --recursive https://github.com/sonoro1234/LuaJIT-ImGui.git "$src"
fi
cd "$src"
git submodule update --init --recursive
b="$src/b"
mkdir -p "$b"
cd "$b"
flags=""
if [ "$(uname -s)" = "Linux" ]; then
  if [ -d /usr/include/freetype2 ]; then
    flags="-DCMAKE_C_FLAGS=-I/usr/include/freetype2 -DCMAKE_CXX_FLAGS=-I/usr/include/freetype2"
  fi
fi
cmake -G "Unix Makefiles" -DCMAKE_BUILD_TYPE=RelWithDebInfo -DIMPL_LOVE=ON -DIMGUI_FREETYPE=ON $flags ..
make cimgui -j"$(nproc 2>/dev/null || echo 4)"
# IMPL_LOVE names the plain shared target 'cimgui'; copy it where the addon looks
cp "$(find "$b" -maxdepth 1 -name 'libcimgui.so' -o -maxdepth 1 -name 'cimgui.dll' -o -maxdepth 1 -name 'imgui.dll' | head -1)" \
  "$out/$( [ "$(uname -s)" = "Linux" ] && echo libcimgui.so || echo cimgui.dll )" 2>/dev/null || true
echo "built into $out"