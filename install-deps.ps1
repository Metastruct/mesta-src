# Install the third-party Godot addons used by mesta/game from their downloaded releases (not kept in git).
#   lua-gdextension 0.8.2 (LuaJIT build, MIT, github.com/gilzoide/lua-gdextension): Windows x86_64 binaries only
#   godot-ai 4.6.2 (MCP bridge, MIT, github.com/hi-godot/godot-ai): editor plugin
# Downloads (official GitHub releases) live in their own folders next to this repo; see MESTA-NOTES.md.
$ErrorActionPreference = 'Stop'
$game = Join-Path $PSScriptRoot 'game\addons'
$gmod = Resolve-Path (Join-Path $PSScriptRoot '..\..')

$lua = Join-Path $gmod 'mesta-godot-lua\lua-gdextension-0.8.2\x\addons\lua-gdextension'
$dst = Join-Path $game 'lua-gdextension'
if (Test-Path $dst) { Remove-Item -Recurse -Force $dst }
New-Item -ItemType Directory -Force (Join-Path $dst 'build') | Out-Null
Get-ChildItem $lua -File | Copy-Item -Destination $dst
Copy-Item -Recurse (Join-Path $lua 'lua_api_definitions') $dst
Copy-Item -Recurse (Join-Path $lua 'build\jit') (Join-Path $dst 'build')
Copy-Item (Join-Path $lua 'build\.gdignore') (Join-Path $dst 'build') -ErrorAction SilentlyContinue
Get-ChildItem (Join-Path $lua 'build') -Filter 'libluagdextension.windows.template_*.x86_64.dll' | Copy-Item -Destination (Join-Path $dst 'build')

$ai = Join-Path $gmod 'mesta-godot-mcp\godot-ai-v4.6.2\x\addons\godot_ai'
$dst = Join-Path $game 'godot_ai'
if (Test-Path $dst) { Remove-Item -Recurse -Force $dst }
Copy-Item -Recurse $ai $dst
"installed into $game"
