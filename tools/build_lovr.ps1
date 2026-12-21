# Build the vendored LÖVR (engine/lovr) on Windows with Visual Studio 2022, as mesta.exe with the mesta icon.
# usage: powershell -File tools\build_lovr.ps1 [-Jobs 16]
param([int]$Jobs = [Environment]::ProcessorCount)
$ErrorActionPreference = 'Stop'
$root = Resolve-Path "$PSScriptRoot\.."
$src = "$root\engine\lovr"
$cmake = if (Get-Command cmake -ErrorAction SilentlyContinue) { 'cmake' } elseif (Test-Path 'Y:\a\cmake\bin\cmake.exe') { 'Y:\a\cmake\bin\cmake.exe' } else { throw 'cmake not found' }
# engine/lovr is our LÖVR fork (branch mesta). Only check it out when it isn't there yet: a developer may be working
# on a branch in it, and building builds whatever is checked out.
if (-not (Test-Path "$src\CMakeLists.txt")) { git -C $root submodule update --init engine/lovr }
git -C $src submodule update --init --recursive
New-Item -ItemType Directory -Force "$src\build-win" | Out-Null
Push-Location "$src\build-win"
try {
  # system jsoncpp/msys include dirs break the OpenXR loader build; ignore them
  & $cmake .. -G "Visual Studio 17 2022" -A x64 -DBUILD_WITH_SYSTEM_JSONCPP=OFF -DLOVR_OUTPUT_NAME=mesta "-DLOVR_ICON=$root\engine\mesta.ico" "-DCMAKE_IGNORE_PREFIX_PATH=Y:/a/msys64/mingw64;Y:/a/msys64/ucrt64"
  & $cmake --build . --config Release --parallel $Jobs
  if ($LASTEXITCODE -ne 0) { throw "build failed (exit $LASTEXITCODE); is mesta.exe still running?" }
} finally { Pop-Location }
# the version stamp the game prints at startup (gitignored; CI writes the same file for dist builds)
# NOTE: no -NoNewline here: on this machine's Windows PowerShell 5.1, Set-Content -NoNewline silently
# writes nothing; the trailing newline is fine (readers match '%S+' / strip whitespace, like CI's file)
$sha = git -C $root rev-parse --short HEAD
if ($LASTEXITCODE -eq 0) { Set-Content -Encoding ascii "$root\game\BUILD" $sha; "game/BUILD: $sha" }
"built: $src\build-win\Release\mesta.exe"
