# Build the optional native libraries the game loads over LuaJIT FFI on Windows, from source with Visual Studio 2022:
#   opus.dll   voice chat codec (game/lib/opus.lua; without it voice falls back to mu-law), next to mesta.exe
#   cimgui.dll Dear ImGui for the imgui addon (with FreeType linked in statically), in game/addons/imgui/lib/win-x64
# Sources are cloned at pinned versions into build-natives/ (gitignored). The cimgui commit must match the Lua
# bindings vendored in game/addons/imgui/lua/imgui/ (cdefs.lua, base.lua): bump both together.
# usage: powershell -File tools\build_natives_win.ps1 [-Jobs 4]
param([int]$Jobs = [Environment]::ProcessorCount)
$ErrorActionPreference = 'Stop'
$root = Resolve-Path "$PSScriptRoot\.."
$work = "$root\build-natives"
$cmake = if (Get-Command cmake -ErrorAction SilentlyContinue) { 'cmake' } elseif (Test-Path 'Y:\a\cmake\bin\cmake.exe') { 'Y:\a\cmake\bin\cmake.exe' } else { throw 'cmake not found' }
$gen = @('-G', 'Visual Studio 17 2022', '-A', 'x64')
New-Item -ItemType Directory -Force $work | Out-Null

function Get-Source($name, $url, $commit, [switch]$Recursive) {
  $dir = "$work\$name"
  if (-not (Test-Path "$dir\.git")) { git clone -q $url $dir; if ($LASTEXITCODE) { throw "clone $url failed" } }
  cmd /c "git -C `"$dir`" fetch -q origin $commit 2>nul" # (cmd: stderr would stop this script; a tag fetch may warn)
  git -C $dir checkout -q $commit; if ($LASTEXITCODE) { throw "checkout $name $commit failed" }
  if ($Recursive) { git -C $dir submodule update -q --init --recursive; if ($LASTEXITCODE) { throw "$name submodules failed" } }
  $dir
}
function Invoke-CMake { & $cmake @args; if ($LASTEXITCODE) { throw "cmake $($args -join ' ') failed" } }

# Opus 1.5.2 (BSD-3-Clause)
$opus = Get-Source opus https://github.com/xiph/opus.git v1.5.2
Invoke-CMake -S $opus -B "$opus\b" @gen -DBUILD_SHARED_LIBS=ON -DOPUS_BUILD_PROGRAMS=OFF -DOPUS_BUILD_TESTING=OFF
Invoke-CMake --build "$opus\b" --config Release --parallel $Jobs
$exeDir = "$root\engine\lovr\build-win\Release"
New-Item -ItemType Directory -Force $exeDir | Out-Null
Copy-Item -Force "$opus\b\Release\opus.dll" "$exeDir\opus.dll"
"opus.dll -> $exeDir"

# FreeType 2.13.3 (FTL), static, without its optional zlib/png/bzip2/harfbuzz/brotli dependencies
$ft = Get-Source freetype https://github.com/freetype/freetype.git 42608f77f20749dd6ddc9e0536788eaad70ea4b5
Invoke-CMake -S $ft -B "$ft\b" @gen -DBUILD_SHARED_LIBS=OFF -DFT_DISABLE_ZLIB=ON -DFT_DISABLE_BZIP2=ON -DFT_DISABLE_PNG=ON `
  -DFT_DISABLE_HARFBUZZ=ON -DFT_DISABLE_BROTLI=ON -DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreadedDLL "-DCMAKE_INSTALL_PREFIX=$ft\install"
Invoke-CMake --build "$ft\b" --config Release --target install --parallel $Jobs

# cimgui through sonoro1234/LuaJIT-ImGui (MIT), the same commit the vendored bindings come from
$ig = Get-Source LuaJIT-ImGui https://github.com/sonoro1234/LuaJIT-ImGui.git 58f11f32318bbe040f52db320ee2302c5c842d7f -Recursive
$ftCfg = "$ft\install\lib\cmake\freetype"
Invoke-CMake -S $ig -B "$ig\b" @gen -DIMPL_LOVE=ON -DIMGUI_FREETYPE=ON "-DFREETYPE_PATH=$ftCfg" "-Dfreetype_DIR=$ftCfg"
Invoke-CMake --build "$ig\b" --config Release --target cimgui --parallel $Jobs
$igOut = "$root\game\addons\imgui\lib\win-x64"
New-Item -ItemType Directory -Force $igOut | Out-Null
Copy-Item -Force "$ig\b\Release\cimgui.dll" "$igOut\cimgui.dll"
"cimgui.dll -> $igOut"
