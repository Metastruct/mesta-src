# Run the dedicated server on Windows. Extra args pass through: tools\run_server.ps1 +hostname "my server"
$root = Resolve-Path "$PSScriptRoot\.."
$lovr = if ($env:LOVR) { $env:LOVR } elseif (Test-Path "$root\engine\lovr\build-win\Release\mesta.exe") { "$root\engine\lovr\build-win\Release\mesta.exe" } else { "X:\do\GMod\lovr\build-win\Release\lovr.exe" }
& $lovr "$root\game" --server @args
