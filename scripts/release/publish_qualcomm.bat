@echo off
:: Publish release as zzhuang on github.qualcomm.com.
call "%~dp0_publish_to.bat" github.qualcomm.com zzhuang zzhuang/NPU-Play-Launcher qualcomm "https://zzhuang@github.qualcomm.com/zzhuang/NPU-Play-Launcher.git" %*
exit /b %ERRORLEVEL%
