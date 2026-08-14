@echo off
chcp 65001 >nul
rem 若服务已运行就直接打开浏览器
set "TOOLS=%LOCALAPPDATA%\dsh-opencode-tools"
set "PATH=%TOOLS%\dsh;%APPDATA%\npm;%PATH%"
powershell -NoProfile -ExecutionPolicy Bypass -Command "try { $r = Invoke-WebRequest -Uri 'http://127.0.0.1:3080' -TimeoutSec 3 -UseBasicParsing; if ($r.StatusCode -eq 200) { Start-Process 'http://127.0.0.1:3080'; exit 0 } } catch { }"
cd /d "%USERPROFILE%"
echo 正在启动 DeepSeek Harness（dsh）Web 界面，首次启动请耐心等待...
dsh web
echo.
echo 服务已停止，按任意键关闭窗口...
pause >nul
