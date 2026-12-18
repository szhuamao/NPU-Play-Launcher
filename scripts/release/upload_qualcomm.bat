@echo off
:: Upload code as zzhuang to github.qualcomm.com.
call "%~dp0_upload_to.bat" github.qualcomm.com zzhuang zzhuang/NPU-Play-Launcher qualcomm "https://zzhuang@github.qualcomm.com/zzhuang/NPU-Play-Launcher.git" %*
exit /b %ERRORLEVEL%
