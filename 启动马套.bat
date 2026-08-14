@echo off
set "TOOLS=%LOCALAPPDATA%\dsh-opencode-tools"
set "PATH=%TOOLS%\dsh;%APPDATA%\npm;%PATH%"
netstat -ano | findstr /r /c:":3080 " | findstr "LISTENING" >nul
if not errorlevel 1 (
    start "" http://127.0.0.1:3080
    exit /b 0
)
cd /d "%USERPROFILE%"
echo Starting DeepSeek Harness (dsh) web UI, please wait...
dsh web
echo.
echo Service stopped. Press any key to close...
pause >nul
