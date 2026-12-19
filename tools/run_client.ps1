# Run the client on Windows. Extra args pass through: tools\run_client.ps1 +name me +connect example.org:27016
$root = Resolve-Path "$PSScriptRoot\.."
$lovr = if ($env:LOVR) { $env:LOVR } elseif (Test-Path "$root\engine\lovr\build-win\Release\mesta.exe") { "$root\engine\lovr\build-win\Release\mesta.exe" } else { "X:\do\GMod\lovr\build-win\Release\lovr.exe" }
& $lovr "$root\game" @args
