@echo off
rem Link gdcef's build output into the demo project (directory junction: no admin needed).
set DEMO=%~dp0cef-demo
set ART=%~dp0..\..\mesta-godot-cef\gdcef\cef_artifacts
if exist "%DEMO%\cef_artifacts" rmdir "%DEMO%\cef_artifacts"
mklink /J "%DEMO%\cef_artifacts" "%ART%"
