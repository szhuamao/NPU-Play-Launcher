@echo off
setlocal EnableExtensions EnableDelayedExpansion
cd /d "%~dp0..\.."

set "GH_API_HOST=%~1"
set "GH_USER=%~2"
set "GH_REPO=%~3"
set "REMOTE_NAME=%~4"
set "REPO_URL=%~5"
set "TAG=%~6"
set "TITLE=%~7"

if /i "%GH_API_HOST%"=="--help" goto Usage
if /i "%GH_API_HOST%"=="-h" goto Usage
if "%GH_API_HOST%"=="" goto Usage
if "%REPO_URL%"=="" goto Usage

:: gh CLI uses GH_HOST for API calls
set "GH_HOST=%GH_API_HOST%"

echo *********************************************
echo *  NPU Play Launcher - Publish Release      *
echo *  Account : %GH_USER%
echo *  Host    : %GH_API_HOST%
echo *  Repo    : %GH_REPO%
echo *********************************************
echo.

git --version >nul 2>&1
if errorlevel 1 ( echo [ERROR] Git is not installed or not in PATH. & call :Pause & exit /b 1 )
where gh >nul 2>&1
if errorlevel 1 ( echo [ERROR] GitHub CLI ^(gh^) not found: https://cli.github.com/ & call :Pause & exit /b 1 )

call :EnsureRemote
call :EnsureAuth
if errorlevel 1 ( call :Pause & exit /b 1 )

:: default tag = v<VERSION>
set "VER="
for /f "usebackq delims=" %%v in ("VERSION") do if not defined VER set "VER=%%v"
if "!TAG!"=="" set "TAG=v!VER!"
set "FIRST=!TAG:~0,1!"
if /i not "!FIRST!"=="v" set "TAG=v!TAG!"
if "!TITLE!"=="" set "TITLE=NPU Play Launcher !TAG!"
if /i not "!TAG!"=="v!VER!" (
    echo [ERROR] Tag !TAG! does not match VERSION file ^(!VER!^). Edit VERSION first.
    call :Pause & exit /b 1
)

echo Building release package...
powershell -NoProfile -ExecutionPolicy Bypass -File "scripts\release\pack_release.ps1"
if errorlevel 1 ( echo [ERROR] pack_release failed. & call :Pause & exit /b 1 )
set "ASSET_ZIP=dist\NPU-Play-Launcher-!TAG!.zip"
if not exist "!ASSET_ZIP!" ( echo [ERROR] Missing !ASSET_ZIP! & call :Pause & exit /b 1 )
echo Asset: !ASSET_ZIP!

set "NOTES_FILE=%TEMP%\npu_play_launcher_notes_!TAG!.md"
if exist "RELEASE_NOTES.md" (
    copy /y "RELEASE_NOTES.md" "!NOTES_FILE!" >nul
) else (
    > "!NOTES_FILE!" echo ## NPU Play Launcher !TAG!
)
>> "!NOTES_FILE!" echo.
>> "!NOTES_FILE!" echo ### Install / Run
>> "!NOTES_FILE!" echo 1. Download **NPU-Play-Launcher-!TAG!.zip** and extract anywhere on a Windows 11 ARM64 ^(Snapdragon X^) PC
>> "!NOTES_FILE!" echo 2. Double-click `npu-play-launcher.bat`
>> "!NOTES_FILE!" echo 3. No npu-play yet? Click **Install npu-play** in the *Version / Upgrade* card; it downloads the latest upstream release.
>> "!NOTES_FILE!" echo.
>> "!NOTES_FILE!" echo Docs: https://%GH_API_HOST%/%GH_REPO%/blob/!TAG!/README.md

echo.
git status -sb
for /f "delims=" %%b in ('git branch --show-current 2^>nul') do set "BRANCH=%%b"
if not defined BRANCH set "BRANCH=main"
echo Pushing !BRANCH! to %REMOTE_NAME% as %GH_USER% ...
git push -u "%REMOTE_NAME%" "!BRANCH!"
if errorlevel 1 ( echo [ERROR] Push failed. Aborting release. & call :Pause & exit /b 1 )

git rev-parse "!TAG!" >nul 2>&1
if errorlevel 1 (
    echo Creating tag !TAG! on HEAD...
    git tag -a "!TAG!" -m "Release !TAG!"
    if errorlevel 1 ( echo [ERROR] Failed to create tag. & call :Pause & exit /b 1 )
) else (
    echo Tag !TAG! already exists locally - reusing.
)
echo Pushing tag !TAG! to %REMOTE_NAME% ...
git push "%REMOTE_NAME%" "!TAG!"
if errorlevel 1 echo [WARN] Tag push failed ^(may already exist on remote^). Continuing...

echo.
echo Creating release !TAG! on %GH_API_HOST%/%GH_REPO% ...
set "GH_RETRY_MAX=5"
set "GH_RETRY_WAIT=10"
call :GhEnsureRelease
if errorlevel 1 ( echo [ERROR] gh release create failed. & call :Pause & exit /b 1 )

echo Uploading !ASSET_ZIP! ...
call :GhUploadOne "!ASSET_ZIP!"
if errorlevel 1 (
    echo [ERROR] Asset upload failed. Retry later:
    echo   gh release upload "!TAG!" "!ASSET_ZIP!" --repo "%GH_REPO%" --clobber
    call :Pause & exit /b 1
)

for /f "delims=" %%d in ('gh release view "!TAG!" --repo "%GH_REPO%" --json isDraft -q .isDraft 2^>nul') do set "IS_DRAFT=%%d"
if /i "!IS_DRAFT!"=="true" (
    echo Publishing draft release !TAG! ...
    gh release edit "!TAG!" --repo "%GH_REPO%" --draft=false
)
del "!NOTES_FILE!" 2>nul

echo.
echo *************************************
echo * Release published successfully!   *
echo *************************************
for /f "delims=" %%u in ('gh release view "!TAG!" --repo "%GH_REPO%" --json url -q .url 2^>nul') do set "REL_URL=%%u"
if defined REL_URL ( echo URL: !REL_URL! ) else ( echo Open: https://%GH_API_HOST%/%GH_REPO%/releases/tag/!TAG! )
echo Account: %GH_USER%
call :Pause
exit /b 0

:Pause
if not defined NOPAUSE pause
exit /b 0

:GhEnsureRelease
gh release view "!TAG!" --repo "%GH_REPO%" >nul 2>&1
if not errorlevel 1 ( echo Release !TAG! already exists. & exit /b 0 )
set /a "_TRY=0"
:GhEnsureReleaseLoop
set /a "_TRY+=1"
echo [INFO] Create draft attempt !_TRY!/!GH_RETRY_MAX! ...
gh release create "!TAG!" --repo "%GH_REPO%" --title "!TITLE!" --notes-file "!NOTES_FILE!" --draft
if not errorlevel 1 exit /b 0
gh release view "!TAG!" --repo "%GH_REPO%" >nul 2>&1
if not errorlevel 1 ( echo [INFO] Release appeared after create error; continuing. & exit /b 0 )
if !_TRY! GEQ !GH_RETRY_MAX! exit /b 1
echo [WARN] Create failed ^(often TLS/network^). Retry in !GH_RETRY_WAIT!s...
timeout /t !GH_RETRY_WAIT! /nobreak >nul
goto GhEnsureReleaseLoop

:GhUploadOne
set "_UP=%~1"
set /a "_TRY=0"
:GhUploadLoop
set /a "_TRY+=1"
echo [INFO] Upload attempt !_TRY!/!GH_RETRY_MAX!: !_UP!
gh release upload "!TAG!" "!_UP!" --repo "%GH_REPO%" --clobber
if not errorlevel 1 ( echo [OK] Uploaded !_UP! & exit /b 0 )
if !_TRY! GEQ !GH_RETRY_MAX! exit /b 1
echo [WARN] Upload failed. Retry in !GH_RETRY_WAIT!s...
timeout /t !GH_RETRY_WAIT! /nobreak >nul
goto GhUploadLoop

:EnsureRemote
git remote get-url "%REMOTE_NAME%" >nul 2>&1
if errorlevel 1 (
    git remote add "%REMOTE_NAME%" "%REPO_URL%"
) else (
    git remote set-url "%REMOTE_NAME%" "%REPO_URL%"
)
exit /b 0

:EnsureAuth
echo [Auth] Checking %GH_USER% on %GH_API_HOST% ...
set "ACTIVE="
for /f "delims=" %%u in ('gh api --hostname %GH_API_HOST% user -q .login 2^>nul') do set "ACTIVE=%%u"
if /i "!ACTIVE!"=="%GH_USER%" goto AuthOk
if not "!ACTIVE!"=="" echo [Auth] Active user is "!ACTIVE!". Switching to %GH_USER% ...
gh auth switch --hostname %GH_API_HOST% --user %GH_USER%
if errorlevel 1 (
    echo [Auth] Not logged in as %GH_USER%. Opening browser login...
    gh auth login --hostname %GH_API_HOST% --git-protocol https --web
    if errorlevel 1 exit /b 1
    gh auth switch --hostname %GH_API_HOST% --user %GH_USER% >nul 2>&1
)
:AuthOk
gh auth setup-git --hostname %GH_API_HOST% >nul 2>&1
gh api --hostname %GH_API_HOST% user >nul 2>&1
if errorlevel 1 ( echo [ERROR] Cannot call %GH_API_HOST% API as %GH_USER%. & exit /b 1 )
for /f "delims=" %%u in ('gh api --hostname %GH_API_HOST% user -q .login 2^>nul') do set "ACTIVE=%%u"
echo [Auth] Using %GH_API_HOST% as !ACTIVE!
exit /b 0

:Usage
echo Usage:
echo   publish_github.bat   [tag] [title]   - szhuamao -^> github.com/szhuamao/NPU-Play-Launcher
echo   publish_qualcomm.bat [tag] [title]   - zzhuang  -^> github.qualcomm.com/zzhuang/NPU-Play-Launcher
echo Tag defaults to v^<VERSION^>. Set NOPAUSE=1 to run without pauses.
exit /b 0
