@echo off
rem Build the Godot Windows editor with MSVC from VS 2022 (not VS 2026 that vswhere -latest returns).
rem Usage: mesta\build-editor.cmd [extra scons args]   (run from anywhere)
setlocal
set ROOT=%~dp0..
set TOOLS=%ROOT%\..\mesta-godot-tools
if not exist "%TOOLS%\venv\Scripts\python.exe" (
  echo Missing scons venv. Create it with:
  echo   python -I -m venv "%TOOLS%\venv" ^&^& "%TOOLS%\venv\Scripts\python.exe" -I -m pip install scons
  exit /b 1
)
rem Keep SCons/MSVC temp files off C:
set TMP=%TOOLS%\tmp
set TEMP=%TOOLS%\tmp
if not exist "%TMP%" mkdir "%TMP%"
cd /d "%ROOT%"
rem msvc_version=14.3 pins VS 2022 (MSVC 14.4x toolset lives under the 14.3 "product" version in SCons).
rem accesskit/d3d12 need extra prebuilt deps (in %%LOCALAPPDATA%%, on C:); skipped -> Vulkan + OpenGL3 only.
"%TOOLS%\venv\Scripts\python.exe" -I -m SCons platform=windows target=editor arch=x86_64 ^
  msvc_version=14.3 accesskit=no d3d12=no ^
  cache_path="%TOOLS%\scons-cache" cache_limit=10 -j3 %*
