# Build assets/avatars/toastacuga.glb from the Tonguey Toastacuga unitypackage with headless Blender.
# usage: powershell -File tools\build.ps1 [-Package path\TongueyToastacuga-v5.5.1.unitypackage] [-Blender path\blender.exe]
param(
  [string]$Package = $(if ($env:TOAST_PKG) { $env:TOAST_PKG } else { 'Y:\dl\TongueyToastacuga-v5.5.1.unitypackage' }),
  [string]$Blender = $(if ($env:BLENDER) { $env:BLENDER } elseif (Test-Path 'X:\a\blender\blender.exe') { 'X:\a\blender\blender.exe' } else { 'blender' })
)
$ErrorActionPreference = 'Stop'
$addon = Resolve-Path "$PSScriptRoot\.."
if (-not (Test-Path $Package)) { throw "unitypackage not found: $Package (see README.md for where to get it)" }
New-Item -ItemType Directory -Force "$addon\build", "$addon\assets\avatars" | Out-Null
& $Blender -b --factory-startup -P "$PSScriptRoot\build_glb.py" -- $Package "$addon\build" "$addon\assets\avatars\toastacuga.glb" *> "$addon\build\blender.log"
if (-not (Select-String -Path "$addon\build\blender.log" -Pattern 'BUILD_GLB_OK' -Quiet)) {
  Get-Content "$addon\build\blender.log" -Tail 30
  throw 'Blender conversion failed (log: build\blender.log)'
}
Select-String -Path "$addon\build\blender.log" -Pattern 'shape keys:|bones:|wrote ' | ForEach-Object { $_.Line }
