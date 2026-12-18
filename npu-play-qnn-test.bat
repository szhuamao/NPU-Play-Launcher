@echo off
rem QNN EP test: runs npu-play-qnn-test.ps1 (onnxruntime-qnn 2.9.0 vs system QNN EP). Keep both files together.
rem   npu-play-qnn-test.bat            -> test only, system unchanged
rem   npu-play-qnn-test.bat -Persist   -> keep the new QNN EP if doctor passes
rem   npu-play-qnn-test.bat -Exe "C:\path\npu-play.exe"
setlocal
chcp 65001 >nul
echo === npu-play QNN EP test ===
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0npu-play-qnn-test.ps1" %*
set RC=%ERRORLEVEL%
echo.
echo Exit code: %RC%
echo Log folder: %LOCALAPPDATA%\npu-play-launcher  (qnn-test-*.log)
if /i not "%NOPAUSE%"=="1" pause
exit /b %RC%
