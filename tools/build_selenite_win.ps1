# Build the OPTIONAL selenite native module on Windows (async HTTP/WS/TCP + WebRTC data channels, Apache-2.0,
# https://github.com/blueshank-gh/selenite) with Visual Studio 2022, and install it next to mesta.exe as selenite.dll.
# The game runs fine without it (game/lib/selenite.lua falls back to the blocking http plugin).
#
# Dependencies (libcurl, OpenSSL, libsodium, libdatachannel, zlib, Brotli, Zstandard, nghttp2) come from a vcpkg
# x64-windows-static install, linked in statically: the DLL needs only the Windows system libraries. Install once:
#   git clone https://github.com/microsoft/vcpkg X:\a\vcpkg; X:\a\vcpkg\bootstrap-vcpkg.bat -disableMetrics
#   X:\a\vcpkg\vcpkg install --triplet x64-windows-static --clean-after-build `
#     "curl[http2,ssl,brotli,zstd]" openssl libsodium libdatachannel zlib brotli zstd nghttp2
# (about half an hour on a 4-core PC). The module finds mesta's LuaJIT at runtime (dyn_sol scans the loaded modules).
# usage: powershell -File tools\build_selenite_win.ps1 [-Vcpkg X:\a\vcpkg] [-Jobs 4]
param([string]$Vcpkg = $(if ($env:VCPKG_ROOT) { $env:VCPKG_ROOT } else { 'X:\a\vcpkg' }), [int]$Jobs = [Environment]::ProcessorCount)
$ErrorActionPreference = 'Stop'
$root = Resolve-Path "$PSScriptRoot\.."
$work = "$root\build-natives"
$commit = 'bf68ba1' # pinned: upstream is early development and promises breaking changes (docs/THIRD_PARTY.md)
$cmake = if (Get-Command cmake -ErrorAction SilentlyContinue) { 'cmake' } elseif (Test-Path 'Y:\a\cmake\bin\cmake.exe') { 'Y:\a\cmake\bin\cmake.exe' } else { throw 'cmake not found' }
$prefix = "$Vcpkg\installed\x64-windows-static"
if (-not (Test-Path "$prefix\include\curl")) { throw "no vcpkg static libcurl in $prefix (see the install line at the top)" }
New-Item -ItemType Directory -Force $work | Out-Null

$src = "$work\selenite"
if (-not (Test-Path "$src\.git")) { git clone -q https://github.com/blueshank-gh/selenite $src; if ($LASTEXITCODE) { throw 'clone failed' } }
cmd /c "git -C `"$src`" fetch -q origin 2>nul"
git -C $src checkout -q $commit; if ($LASTEXITCODE) { throw "checkout $commit failed" }
git -C $src submodule update -q --init --depth 1; if ($LASTEXITCODE) { throw 'submodules failed' }

$env:VCPKG_ROOT = $Vcpkg # selenite's CMakeLists picks the static triplet prefix from it
$b = "$src\build\windows-x64"
& $cmake -S $src -B $b -G 'Visual Studio 17 2022' -A x64 -DSELENITE_BUILD_BENCHMARKS=OFF -DSELENITE_REQUIRE_TLS=ON -DSELENITE_REQUIRE_RTC=ON `
  "-DSELENITE_RTC_ROOT=$prefix" "-DCMAKE_PREFIX_PATH=$prefix"
if ($LASTEXITCODE) { throw 'configure failed' }
& $cmake --build $b --config Release --target selenite_vjit --parallel $Jobs
if ($LASTEXITCODE) { throw 'build failed' }

$dll = Get-ChildItem "$b\bin" -Recurse -Filter 'selenite_vjit_win64.dll' | Select-Object -First 1
if (-not $dll) { throw 'selenite_vjit_win64.dll not found' }
$exeDir = "$root\engine\lovr\build-win\Release"
Copy-Item -Force $dll.FullName "$exeDir\selenite.dll"
"selenite.dll -> $exeDir ($([math]::Round($dll.Length / 1MB, 1)) MB)"
