@echo off
rem Open mesta/game in our Godot build with the godot-ai MCP plugin (telemetry off; server from our venv on X:).
set GODOT_AI_DISABLE_TELEMETRY=1
set DISABLE_TELEMETRY=1
set PATH=X:\do\GMod\mesta-godot-mcp\venv\Scripts;%PATH%
start "" "%~dp0..\bin\godot.windows.editor.x86_64.exe" --editor --path "%~dp0game" %*
