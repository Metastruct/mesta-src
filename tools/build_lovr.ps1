# Build the vendored LÖVR (engine/lovr) on Windows with Visual Studio 2022.
# usage: powershell -File tools\build_lovr.ps1 [-Jobs 16]
param([int]$Jobs = [Environment]::ProcessorCount)
$ErrorActionPreference = 'Stop'
$root = Resolve-Path "$PSScriptRoot\.."
$src = "$root\engine\lovr"
$cmake = if (Get-Command cmake -ErrorAction SilentlyContinue) { 'cmake' } elseif (Test-Path 'Y:\a\cmake\bin\cmake.exe') { 'Y:\a\cmake\bin\cmake.exe' } else { throw 'cmake not found' }
git -C $root submodule update --init engine/lovr
git -C $src submodule update --init --recursive
New-Item -ItemType Directory -Force "$src\build-win" | Out-Null
Push-Location "$src\build-win"
try {
  # system jsoncpp/msys include dirs break the OpenXR loader build; ignore them
  & $cmake .. -G "Visual Studio 17 2022" -A x64 -DBUILD_WITH_SYSTEM_JSONCPP=OFF "-DCMAKE_IGNORE_PREFIX_PATH=Y:/a/msys64/mingw64;Y:/a/msys64/ucrt64"
  & $cmake --build . --config Release --parallel $Jobs
} finally { Pop-Location }
"built: $src\build-win\Release\lovr.exe"
