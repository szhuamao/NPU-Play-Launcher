@echo off
rem npu-play quick launcher: opens the GUI (npu-play-launcher.ps1). Keep both files together.
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0npu-play-launcher.ps1"
