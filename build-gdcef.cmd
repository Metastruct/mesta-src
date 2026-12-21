@echo off
rem Build the gdcef GDExtension (prebuilt Spotify CEF) with VS 2022.
rem Usage: mesta\build-gdcef.cmd [steps...]   (see build-gdcef.py)
setlocal
set ROOT=%~dp0..
set TOOLS=%ROOT%\..\mesta-godot-tools
set GDCEF=%ROOT%\..\mesta-godot-cef\gdcef
set TMP=%TOOLS%\tmp
set TEMP=%TOOLS%\tmp
if not exist "%TMP%" mkdir "%TMP%"
call "X:\a\vsbuild\vs2022\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1
rem cmake would otherwise pick VS 2026 (no C++ tools) as default generator.
set CMAKE_GENERATOR=Visual Studio 17 2022
set CMAKE_GENERATOR_INSTANCE=X:\a\vsbuild\vs2022
set CMAKE_BUILD_PARALLEL_LEVEL=3
rem API dump of our own editor build (see MESTA-NOTES.md); godot-cpp 10.0.0 knows only <= 4.7.
if not defined GDCEF_GDEXT_DIR set GDCEF_GDEXT_DIR=%TOOLS%\gdextension-api-4.8
"%TOOLS%\venv\Scripts\python.exe" -I "%~dp0build-gdcef.py" "%GDCEF%" %*
