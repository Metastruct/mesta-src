# Run the gdcef demo windowed, sample memory of Godot + CEF subprocesses, print the demo's FPS log.
# Usage: powershell -File mesta\run-cef-demo.ps1 [-Url https://example.com/] [-Seconds 40] [-Shot X:\path\shot.png]
param([string]$Url = "https://example.com/", [int]$Seconds = 40, [string]$Shot = "")
$root = Split-Path -Parent $PSScriptRoot
$g = Join-Path $root "bin\godot.windows.editor.x86_64.console.exe"
$log = Join-Path $env:TEMP "mesta-cef-demo.log"
$gargs = @('--path', (Join-Path $PSScriptRoot 'cef-demo'), '--', "url=$Url", "quit_after=$Seconds")
if ($Shot) { $gargs += "shot=$Shot" }
$p = Start-Process -FilePath $g -ArgumentList $gargs -RedirectStandardOutput $log -RedirectStandardError "$log.err" -PassThru
Start-Sleep ([math]::Min(25, $Seconds - 5))
$procs = Get-Process | Where-Object { $_.Name -like 'godot*' -or $_.Name -eq 'gdCefRenderProcess' }
$procs | Select-Object Name, Id, @{n='WS_MB';e={[math]::Round($_.WorkingSet64/1MB,1)}},
    @{n='Private_MB';e={[math]::Round($_.PrivateMemorySize64/1MB,1)}}, @{n='CPU_s';e={[math]::Round($_.CPU,1)}} | Format-Table -AutoSize
"TOTAL WS MB: " + [math]::Round(($procs | Measure-Object WorkingSet64 -Sum).Sum/1MB,1) +
    "  Private MB: " + [math]::Round(($procs | Measure-Object PrivateMemorySize64 -Sum).Sum/1MB,1)
Wait-Process -Id $p.Id -Timeout ($Seconds + 30)
Get-Content $log | Select-Object -Last 22
Get-Content "$log.err" -ErrorAction SilentlyContinue | Select-Object -Last 10
