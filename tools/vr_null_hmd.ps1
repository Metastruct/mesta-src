# SteamVR's "null" driver as a dummy headset, to test the game's real OpenXR path (--vr) with nobody wearing a
# headset. The null HMD is a desktop window that shows what the compositor would send to the lenses; its pose never
# moves and there are no controllers (the null driver has none), so hands and buttons stay untracked.
#
#   powershell -File tools\vr_null_hmd.ps1 enable    back up steamvr.vrsettings, switch to the null HMD, start SteamVR
#   powershell -File tools\vr_null_hmd.ps1 disable   stop the SteamVR processes this script started, restore the backup
#   powershell -File tools\vr_null_hmd.ps1 status    what is set and running
#
# Options: -NoStart (enable: only change the settings), -Devices (enable: also load the other drivers, e.g. lighthouse,
# so real controllers and Vive/SlimeVR trackers that are switched on show up next to the null HMD), -Width/-Height
# (the null HMD's desktop window), -SteamDir (default: Steam's install folder from the registry).
#
# Then run the game in VR mode against it, e.g.
#   mesta.exe game --vr --noconfig +name vrt +cl_defaultserver localhost:27810 +cl_autoconnect 1
#
# The settings it changes (in <steam>\config\steamvr.vrsettings): driver_null.enable and its window size,
# steamvr.forcedDriver = "null" (the null HMD wins over a connected real headset), steamvr.activateMultipleDrivers
# (false unless -Devices, so lighthouse doesn't wake the base stations) and steamvr.requireHmd. "disable" copies the
# backup back byte for byte (SteamVR rewrites the file while it runs, so it is restored after SteamVR has exited).
# The backup is <steam>\config\steamvr.vrsettings.mesta-nullhmd.bak; it exists only while enabled, and "enable" refuses
# to run while it exists, so a second enable can't overwrite the real settings with the null ones.
param(
  [Parameter(Position = 0)][ValidateSet('enable', 'disable', 'status')][string]$Action = 'status',
  [switch]$NoStart,
  [switch]$Devices,
  [int]$Width = 1280,
  [int]$Height = 720,
  [string]$SteamDir
)
$ErrorActionPreference = 'Stop'

if (-not $SteamDir) {
  $SteamDir = (Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue).SteamPath
  if (-not $SteamDir) { throw 'Steam not found in the registry; pass -SteamDir' }
}
$SteamDir = $SteamDir -replace '/', '\'
# the runtime and config folders SteamVR really uses (openvrpaths.vrpath), else the defaults under Steam
$runtime = Join-Path $SteamDir 'steamapps\common\SteamVR'
$config = Join-Path $SteamDir 'config'
$vrpath = Join-Path $env:LOCALAPPDATA 'openvr\openvrpaths.vrpath'
if (Test-Path $vrpath) {
  $p = Get-Content $vrpath -Raw | ConvertFrom-Json
  if ($p.runtime) { $runtime = @($p.runtime)[0] }
  if ($p.config) { $config = @($p.config)[0] }
}
$settings = Join-Path $config 'steamvr.vrsettings'
$backup = "$settings.mesta-nullhmd.bak"
$stateFile = Join-Path $config 'steamvr.vrsettings.mesta-nullhmd.pids'
$vrstartup = Join-Path $runtime 'bin\win64\vrstartup.exe'

function Get-SteamVRProcesses {
  $root = [IO.Path]::GetFullPath($runtime).TrimEnd('\') + '\'
  Get-Process | Where-Object { $_.Path -and $_.Path.StartsWith($root, [StringComparison]::OrdinalIgnoreCase) }
}

function Write-Utf8NoBom([string]$path, [string]$text) {
  [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding $false))
}

function Set-Prop($obj, [string]$name, $value) {
  if ($obj.PSObject.Properties[$name]) { $obj.$name = $value }
  else { $obj | Add-Member -NotePropertyName $name -NotePropertyValue $value }
}

function Enable-NullHmd {
  if (Test-Path $backup) { throw "Already enabled ($backup exists). Run 'disable' first." }
  if (Get-SteamVRProcesses) { throw 'SteamVR is running. Close it first, so it does not overwrite the settings.' }
  if (-not (Test-Path (Join-Path $runtime 'drivers\null'))) { throw "No null driver in $runtime\drivers" }
  Copy-Item $settings $backup
  $j = Get-Content $settings -Raw -Encoding UTF8 | ConvertFrom-Json
  if (-not $j.PSObject.Properties['driver_null']) { Set-Prop $j 'driver_null' ([pscustomobject]@{}) }
  if (-not $j.PSObject.Properties['steamvr']) { Set-Prop $j 'steamvr' ([pscustomobject]@{}) }
  $n = $j.driver_null
  Set-Prop $n 'enable' $true
  Set-Prop $n 'windowX' 40
  Set-Prop $n 'windowY' 40
  Set-Prop $n 'windowWidth' $Width
  Set-Prop $n 'windowHeight' $Height
  Set-Prop $n 'renderWidth' 1280
  Set-Prop $n 'renderHeight' 1280
  Set-Prop $n 'displayFrequency' 90.0
  $s = $j.steamvr
  Set-Prop $s 'forcedDriver' 'null'
  Set-Prop $s 'activateMultipleDrivers' ([bool]$Devices)
  Set-Prop $s 'requireHmd' $true
  Set-Prop $s 'enableHomeApp' $false
  Write-Utf8NoBom $settings ($j | ConvertTo-Json -Depth 32)
  Write-Host "null HMD enabled in $settings (backup: $backup)"
  if ($NoStart) { return }
  $before = @(Get-SteamVRProcesses | ForEach-Object Id)
  $started = Get-Date
  Start-Process $vrstartup | Out-Null
  # vrstartup hands over to vrmonitor, vrserver, vrcompositor, ...: wait for the server and the compositor
  for ($i = 0; $i -lt 60; $i++) {
    Start-Sleep -Seconds 1
    $names = @(Get-SteamVRProcesses | ForEach-Object Name)
    if ($names -contains 'vrserver' -and $names -contains 'vrcompositor') { break }
  }
  Start-Sleep -Seconds 3
  $ours = @(Get-SteamVRProcesses | Where-Object { $before -notcontains $_.Id -and $_.StartTime -ge $started.AddSeconds(-1) })
  Write-Utf8NoBom $stateFile (($ours | ForEach-Object { "$($_.Id) $($_.Name)" }) -join "`n")
  Write-Host ("SteamVR started: " + (($ours | ForEach-Object { "$($_.Name)($($_.Id))" }) -join ' '))
}

function Disable-NullHmd {
  # stop the SteamVR processes this script started (plus their later children, which also live in the runtime folder
  # and started after them); a SteamVR the user started on their own is left alone
  if (Test-Path $stateFile) {
    $ids = @(Get-Content $stateFile | Where-Object { $_ } | ForEach-Object { [int]($_ -split ' ')[0] })
    $first = $null
    $live = @(Get-SteamVRProcesses | Where-Object { $ids -contains $_.Id })
    if ($live) { $first = ($live | Measure-Object -Property StartTime -Minimum).Minimum }
    $monitor = $live | Where-Object Name -eq 'vrmonitor'
    if ($monitor) { $monitor | ForEach-Object { [void]$_.CloseMainWindow() } } # asks SteamVR to quit cleanly
    for ($i = 0; $i -lt 20; $i++) {
      Start-Sleep -Seconds 1
      if (-not (Get-SteamVRProcesses | Where-Object { $ids -contains $_.Id })) { break }
    }
    # a few passes: helpers (vrwebhelper) can still be starting while the others are stopped
    for ($pass = 0; $pass -lt 3; $pass++) {
      $left = @(Get-SteamVRProcesses | Where-Object { $ids -contains $_.Id -or ($first -and $_.StartTime -ge $first) })
      if (-not $left) { break }
      Write-Host ("stopping " + (($left | ForEach-Object { "$($_.Name)($($_.Id))" }) -join ' '))
      $left | Stop-Process -Force -ErrorAction SilentlyContinue
      Start-Sleep -Seconds 2
    }
    Remove-Item $stateFile
  } elseif (Get-SteamVRProcesses) {
    throw 'SteamVR is running but was not started by this script: close it yourself, then run disable again.'
  }
  if (Test-Path $backup) {
    Copy-Item $backup $settings -Force
    Remove-Item $backup
    Write-Host "restored $settings"
  } else {
    Write-Host 'nothing to restore (not enabled)'
  }
}

switch ($Action) {
  'enable' { Enable-NullHmd }
  'disable' { Disable-NullHmd }
  'status' {
    $j = Get-Content $settings -Raw -Encoding UTF8 | ConvertFrom-Json
    Write-Host "settings: $settings"
    Write-Host ("  driver_null.enable = " + $j.driver_null.enable + ", steamvr.forcedDriver = " + $j.steamvr.forcedDriver +
      ", activateMultipleDrivers = " + $j.steamvr.activateMultipleDrivers + ", requireHmd = " + $j.steamvr.requireHmd)
    Write-Host ("  backup: " + $(if (Test-Path $backup) { $backup } else { 'none (not enabled)' }))
    Write-Host ("  SteamVR processes: " + ((Get-SteamVRProcesses | ForEach-Object { "$($_.Name)($($_.Id))" }) -join ' '))
  }
}
