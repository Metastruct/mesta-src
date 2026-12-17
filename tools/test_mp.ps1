# Local multiplayer smoke test: starts a server, a bot client and a viewer client, then
# captures the viewer window. usage: powershell -File tools\test_mp.ps1 [-Seconds 10] [-ViewerArgs "+thirdperson 1"]
param([int]$Seconds = 10, [string]$ViewerArgs = "", [string]$Out = "$PSScriptRoot\..\shot.png", [int]$Bots = 1, [int]$BotMode = 1, [string]$BotArgs = "", [string]$ServerArgs = "")
$root = Resolve-Path "$PSScriptRoot\.."
$lovr = if ($env:LOVR) { $env:LOVR } else { "$root\engine\lovr\build-win\Release\lovr.exe" }
if (-not (Test-Path $lovr)) { $lovr = "X:\do\GMod\lovr\build-win\Release\lovr.exe" }
$game = "$root\game"
$logs = "$root\logs"
New-Item -ItemType Directory -Force $logs | Out-Null
if (Get-NetUDPEndpoint -LocalPort 27016 -ErrorAction SilentlyContinue) { throw "UDP 27016 is already in use (old server still running?)" }
$server = Start-Process $lovr -ArgumentList "$game --server $ServerArgs" -PassThru -WindowStyle Hidden -RedirectStandardOutput "$logs\server.log" -RedirectStandardError "$logs\server.err"
Start-Sleep 2
$botProcs = @()
for ($i = 1; $i -le $Bots; $i++) {
  $botProcs += Start-Process $lovr -ArgumentList "$game +name bot$i +cl_bot $BotMode +cl_autoconnect 1 +cl_defaultserver localhost:27016 +cl_autoquit $($Seconds + 6) $BotArgs" -PassThru -RedirectStandardOutput "$logs\bot$i.log"
}
Start-Sleep 2
$viewer = Start-Process $lovr -ArgumentList "$game +name viewer +cl_defaultserver localhost:27016 +cl_autoquit $($Seconds + 3) $ViewerArgs" -PassThru -RedirectStandardOutput "$logs\viewer.log"
Start-Sleep $Seconds
& powershell -NoProfile -File "$PSScriptRoot\capture_window.ps1" -ProcessId $viewer.Id -Out $Out
Start-Sleep 4
foreach ($p in @($viewer) + $botProcs) { if (-not $p.HasExited) { Stop-Process -Id $p.Id } }
if (-not $server.HasExited) { Stop-Process -Id $server.Id }
"--- server ---"; Get-Content "$logs\server.log" -Tail 15
"--- viewer ---"; Get-Content "$logs\viewer.log" -Tail 15
