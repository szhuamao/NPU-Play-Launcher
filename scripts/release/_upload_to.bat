@echo off
setlocal EnableExtensions EnableDelayedExpansion
cd /d "%~dp0..\.."

set "GH_HOST=%~1"
set "GH_USER=%~2"
set "GH_REPO=%~3"
set "REMOTE_NAME=%~4"
set "REPO_URL=%~5"
set "MSG=%~6"

if /i "%GH_HOST%"=="--help" goto Usage
if /i "%GH_HOST%"=="-h" goto Usage
if "%GH_HOST%"=="" goto Usage
if "%REPO_URL%"=="" goto Usage

echo *********************************************
echo *  NPU Play Launcher - Upload               *
echo *  Account : %GH_USER%
echo *  Host    : %GH_HOST%
echo *  Repo    : %GH_REPO%
echo *********************************************
echo.

call :EnsureGit
if errorlevel 1 ( call :Pause & exit /b 1 )

git rev-parse --is-inside-work-tree >nul 2>&1
if errorlevel 1 (
    echo [ERROR] Not a git repository. Tip: git init ^& git branch -M main
    call :Pause & exit /b 1
)

for /f "delims=" %%b in ('git branch --show-current 2^>nul') do set "BRANCH=%%b"
if not defined BRANCH set "BRANCH=main"

echo Remote name : %REMOTE_NAME%
echo Remote URL  : %REPO_URL%
echo Branch      : !BRANCH!
echo.
echo --- git status ---
git status -sb
echo.

if "!MSG!"=="" if not defined NOPAUSE set /p "MSG=Commit message - empty to skip commit and only push: "

call :EnsureRemote
call :EnsureAuth
echo.

if "!MSG!"=="" goto PushOnly

echo Staging changes...
git add -A
git reset HEAD -- dist .edit_trash npu-play 2>nul
git reset HEAD -- "*.zip" "shot*.png" 2>nul

git diff --cached --quiet
if not errorlevel 1 (
    echo Nothing to commit. Will push existing commits.
    goto PushOnly
)

echo Committing...
git commit -m "!MSG!"
if errorlevel 1 (
    echo [ERROR] Commit failed.
    call :Pause & exit /b 1
)

:PushOnly
call :EnsureRemoteRepo
if errorlevel 1 ( call :Pause & exit /b 1 )

echo.
echo Pushing to %REMOTE_NAME%/!BRANCH! as %GH_USER% ...
git push -u "%REMOTE_NAME%" "!BRANCH!"
if errorlevel 1 (
    echo.
    echo [ERROR] Push failed.
    echo         Login:  gh auth login --hostname %GH_HOST% --web
    echo         Account must be %GH_USER%.
    call :Pause & exit /b 1
)

echo.
echo *************************************
echo * Upload completed successfully!    *
echo *************************************
echo Repo   : https://%GH_HOST%/%GH_REPO%
echo Remote : %REMOTE_NAME%   Branch : !BRANCH!   User : %GH_USER%
echo.
call :Pause
exit /b 0

:Pause
if not defined NOPAUSE pause
exit /b 0

:EnsureGit
where git >nul 2>&1
if not errorlevel 1 goto GitOk
if exist "%ProgramFiles%\Git\cmd\git.exe" (
    set "PATH=%ProgramFiles%\Git\cmd;%ProgramFiles%\Git\bin;%PATH%"
    goto GitOk
)
echo [ERROR] Git is not installed or not in PATH.
exit /b 1
:GitOk
for /f "delims=" %%v in ('git --version 2^>nul') do echo [Git] %%v
exit /b 0

:EnsureRemote
git remote get-url "%REMOTE_NAME%" >nul 2>&1
if errorlevel 1 (
    echo [INFO] Adding remote %REMOTE_NAME%
    git remote add "%REMOTE_NAME%" "%REPO_URL%"
) else (
    git remote set-url "%REMOTE_NAME%" "%REPO_URL%"
)
git remote -v
exit /b 0

:EnsureAuth
where gh >nul 2>&1
if errorlevel 1 (
    echo [Auth] gh not found. Git will use Credential Manager as %GH_USER%.
    exit /b 0
)
echo [Auth] Checking GitHub CLI for %GH_USER% on %GH_HOST% ...
set "ACTIVE="
for /f "delims=" %%u in ('gh api --hostname %GH_HOST% user -q .login 2^>nul') do set "ACTIVE=%%u"
if /i "!ACTIVE!"=="%GH_USER%" goto AuthOk
if not "!ACTIVE!"=="" echo [Auth] Active user is "!ACTIVE!". Switching to %GH_USER% ...
gh auth switch --hostname %GH_HOST% --user %GH_USER%
if errorlevel 1 (
    echo [Auth] Not logged in as %GH_USER%. Opening browser login...
    gh auth login --hostname %GH_HOST% --git-protocol https --web
    gh auth switch --hostname %GH_HOST% --user %GH_USER% >nul 2>&1
)
:AuthOk
gh auth setup-git --hostname %GH_HOST% >nul 2>&1
for /f "delims=" %%u in ('gh api --hostname %GH_HOST% user -q .login 2^>nul') do set "ACTIVE=%%u"
echo [Auth] Using %GH_HOST% as !ACTIVE!
exit /b 0

:EnsureRemoteRepo
:: gh repo view/create do not accept --hostname; GH_HOST env selects the site.
git ls-remote "%REPO_URL%" HEAD >nul 2>&1
if not errorlevel 1 (
    echo [INFO] Remote already exists: https://%GH_HOST%/%GH_REPO%
    exit /b 0
)
where gh >nul 2>&1
if errorlevel 1 (
    echo [WARN] Remote not reachable and gh is missing. Push may fail.
    exit /b 0
)
gh repo view "%GH_REPO%" >nul 2>&1
if not errorlevel 1 (
    echo [INFO] Remote already exists: https://%GH_HOST%/%GH_REPO%
    exit /b 0
)
echo [INFO] %GH_HOST%/%GH_REPO% does not exist. Creating private repo as %GH_USER% ...
gh repo create "%GH_REPO%" --private --description "NPU Play Launcher - GUI launcher, environment installer and updater for npu-play (Snapdragon X)"
if errorlevel 1 (
    echo [ERROR] Could not create %GH_HOST%/%GH_REPO%.
    exit /b 1
)
echo [INFO] Created https://%GH_HOST%/%GH_REPO%
exit /b 0

:Usage
echo Usage:
echo   upload_github.bat [commit message]     - szhuamao -^> github.com/szhuamao/NPU-Play-Launcher
echo   upload_qualcomm.bat [commit message]   - zzhuang  -^> github.qualcomm.com/zzhuang/NPU-Play-Launcher
echo Set NOPAUSE=1 to run without prompts/pauses.
exit /b 0
