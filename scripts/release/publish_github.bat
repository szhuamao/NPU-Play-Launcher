@echo off
:: Publish release as szhuamao on github.com.
call "%~dp0_publish_to.bat" github.com szhuamao szhuamao/NPU-Play-Launcher github "https://szhuamao@github.com/szhuamao/NPU-Play-Launcher.git" %*
exit /b %ERRORLEVEL%
