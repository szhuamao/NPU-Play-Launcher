@echo off
:: Upload code as szhuamao to github.com.
call "%~dp0_upload_to.bat" github.com szhuamao szhuamao/NPU-Play-Launcher github "https://szhuamao@github.com/szhuamao/NPU-Play-Launcher.git" %*
exit /b %ERRORLEVEL%
