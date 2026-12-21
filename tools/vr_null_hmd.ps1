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
# to run while it exists, so a second enable can't overwrite the real settings with the null ones. What enable started
# is recorded in <steam>\config\steamvr.vrsettings.mesta-nullhmd.pids (written before SteamVR starts, completed after);
# disable stops those processes and their children only.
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

# the processes this script started: the recorded ids, and every process whose parent chain leads to one of them
# (vrwebhelper and other helpers SteamVR starts later), only those under the runtime folder and started since
# $since. SteamVR tools the user starts on their own (from Steam, a shortcut) have other parents and are left alone.
function Get-OurProcesses([int[]]$ids, [datetime]$since) {
  $set = @{}
  foreach ($i in $ids) { $set[$i] = $true }
  $all = @(Get-CimInstance Win32_Process | Where-Object { $_.CreationDate -ge $since })
  do {
    $added = $false
    foreach ($p in $all) {
      $id = [int]$p.ProcessId
      if (-not $set[$id] -and $set[[int]$p.ParentProcessId]) { $set[$id] = $true; $added = $true }
    }
  } while ($added)
  @(Get-SteamVRProcesses | Where-Object { $set[$_.Id] -and $_.StartTime -ge $since })
}

# the state file: "since <ticks>", "before <ids>" (SteamVR processes already running), then one "<id> <name>" line per
# process started, and "done" once that list is complete. It is written before SteamVR starts, so a failed or
# interrupted enable still leaves a record for disable.
function Write-State([datetime]$since, $before, $procs, [bool]$done) {
  $lines = @("since $($since.Ticks)", ("before " + ($before -join ',')))
  $lines += @($procs | ForEach-Object { "$($_.Id) $($_.Name)" })
  if ($done) { $lines += 'done' }
  Write-Utf8NoBom $stateFile (($lines -join "`n") + "`n")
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
  $started = (Get-Date).AddSeconds(-1)
  Write-State $started $before @() $false
  $ours = @()
  try {
    $startup = Start-Process $vrstartup -PassThru
    $ours = @([pscustomobject]@{ Id = $startup.Id; Name = 'vrstartup' }) # it may exit before we read its name
    # vrstartup hands over to vrmonitor, vrserver, vrcompositor, ...: wait for the server and the compositor
    for ($i = 0; $i -lt 60; $i++) {
      Start-Sleep -Seconds 1
      $names = @(Get-SteamVRProcesses | ForEach-Object Name)
      if ($names -contains 'vrserver' -and $names -contains 'vrcompositor') { break }
    }
    Start-Sleep -Seconds 3
  } finally {
    # also after an error or Ctrl+C: record what started, so disable can stop it and restore the settings
    $ours = @($ours | Where-Object { $_ }) + @(Get-SteamVRProcesses |
      Where-Object { $before -notcontains $_.Id -and $_.StartTime -ge $started -and ($ours.Id -notcontains $_.Id) })
    Write-State $started $before $ours $true
  }
  Write-Host ("SteamVR started: " + (($ours | ForEach-Object { "$($_.Name)($($_.Id))" }) -join ' '))
}

function Disable-NullHmd {
  # stop the SteamVR processes this script started (plus the helpers they started later); a SteamVR the user started
  # on their own is left alone
  if (Test-Path $stateFile) {
    $since = [datetime]::MinValue
    $before = @()
    $ids = @()
    $done = $false
    foreach ($line in @(Get-Content $stateFile)) {
      $w = $line -split ' '
      if ($w[0] -eq 'since') { $since = New-Object DateTime ([long]$w[1]) }
      elseif ($w[0] -eq 'before') { $before = @($w[1] -split ',' | Where-Object { $_ } | ForEach-Object { [int]$_ }) }
      elseif ($w[0] -eq 'done') { $done = $true }
      elseif ($w[0] -match '^\d+$') { $ids += [int]$w[0] }
    }
    if (-not $done -and $since -gt [datetime]::MinValue) {
      # enable was killed before it recorded what it started: take the SteamVR processes that started after it
      # began and were not running before
      Write-Host 'enable did not finish; taking the SteamVR processes started since then'
      $ids += @(Get-SteamVRProcesses | Where-Object { $before -notcontains $_.Id -and $_.StartTime -ge $since } |
        ForEach-Object Id)
    }
    $live = @(Get-OurProcesses $ids $since)
    $ids += @($live | ForEach-Object Id) # their helpers stay ours after they exit
    $monitor = $live | Where-Object Name -eq 'vrmonitor'
    if ($monitor) { $monitor | ForEach-Object { [void]$_.CloseMainWindow() } } # asks SteamVR to quit cleanly
    for ($i = 0; $i -lt 20; $i++) {
      Start-Sleep -Seconds 1
      if (-not (Get-OurProcesses $ids $since)) { break }
    }
    # a few passes: helpers (vrwebhelper) can still be starting while the others are stopped. Process ids of the
    # first pass stay in $ids, so the parent chains of helpers they started still lead to us after they exit.
    for ($pass = 0; $pass -lt 3; $pass++) {
      $left = @(Get-OurProcesses $ids $since)
      if (-not $left) { break }
      $ids += @($left | ForEach-Object Id)
      Write-Host ("stopping " + (($left | ForEach-Object { "$($_.Name)($($_.Id))" }) -join ' '))
      $left | Stop-Process -Force -ErrorAction SilentlyContinue
      Start-Sleep -Seconds 2
    }
    Remove-Item $stateFile
  } elseif (Get-SteamVRProcesses) {
    if (Test-Path $backup) {
      throw ("SteamVR is running and this script has no record of starting it, so it won't stop it. The null HMD " +
        "settings are still on: close SteamVR yourself, then run disable again to restore $settings from $backup.")
    }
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
