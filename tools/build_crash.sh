#!/bin/sh
# Build mesta_crash.so (Linux x86_64), which writes a report when the game crashes (tools/crash, game/lib/crash.lua), and
# put it next to the engine. The game runs fine without it.
# It reads LuaJIT's internals, so it is compiled with the headers and flags of the LuaJIT in that engine's build folder:
# build the engine first, and run this again after LuaJIT or its flags changed.
# usage: tools/build_crash.sh [build folder of the engine]   (default: build, engine/lovr/build-server; those that exist)
# Environment: CRASH_OUT (where the module goes, default bin/mesta_crash.so in that folder), CC
#   tools/build_crash.sh --test [build folder] [case]: build and run the tests of crash.c alone (tools/crash/crash-test.c)
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
src="$root/tools/crash"
if [ "$(uname -sm)" != "Linux x86_64" ]; then echo "crash reports: only for Linux on x86_64"; exit 0; fi
test=; if [ "$1" = --test ]; then test=1; shift; fi

compile() { # <build folder> <arguments for the compiler>...; lj_bc.c: a table that LuaJIT keeps to itself
  build=$1; shift
  [ -f "$build/CMakeCache.txt" ] && [ -f "$build/luajit/src/lj_bcdef.h" ] || { echo "$build: no built engine there" >&2; return 1; }
  engine=$(sed -n 's/^CMAKE_HOME_DIRECTORY:INTERNAL=//p' "$build/CMakeCache.txt")
  # LuaJIT's options: what its own build uses, and what was given for the whole engine
  flags="$(tr ';' ' ' < "$build/luajit/src/buildvm_flags.config" | grep -o -e '-DLUAJIT_[A-Z0-9_]*\(=[A-Za-z0-9_]*\)\{0,1\}' | tr '\n' ' ')"
  flags="$flags $(sed -n 's/^CMAKE_C_FLAGS:STRING=//p' "$build/CMakeCache.txt" | grep -o -e '-DLUAJIT_[A-Z0-9_]*\(=[A-Za-z0-9_]*\)\{0,1\}' | tr '\n' ' ')"
  ${CC:-cc} -std=gnu11 -O2 -g -Wall -Wextra $flags -I"$build/luajit/src" -I"$engine/deps/luajit/src" "$engine/deps/luajit/src/lj_bc.c" "$@"
}

if [ -n "$test" ]; then
  build=$(cd "${1:-$root/build}" && pwd)
  mkdir -p "$root/build/crash"
  compile "$build" -o "$root/build/crash/crash-test" "$src/crash-test.c" "$src/crash.c" \
    -L"$build/bin" -lluajit -Wl,-rpath,"$build/bin" -Wl,-E -lm -ldl -lpthread
  exec "$root/build/crash/crash-test" "$root/build/crash/reports" ${2:+"$2"}
fi

if [ $# = 0 ]; then
  for b in "$root/build" "$root/engine/lovr/build-server"; do [ -f "$b/CMakeCache.txt" ] && set -- "$@" "$b"; done
  [ $# != 0 ] || { echo "no built engine found: tools/build_crash.sh <build folder>" >&2; exit 1; }
fi
for b in "$@"; do
  out=${CRASH_OUT:-$b/bin/mesta_crash.so}
  mkdir -p "$(dirname "$out")"
  # -z nodelete: Lua unloads its modules when a state ends, but the signal handlers stay
  compile "$(cd "$b" && pwd)" -shared -fPIC -Wl,-z,nodelete -Wl,-z,now -Wl,-Bsymbolic -o "$out.new" \
    "$src/mesta_crash.c" "$src/crash.c" -ldl -lpthread
  mv -f "$out.new" "$out" # a running game has the old file mapped
  echo "installed $out"
done
