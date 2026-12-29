@echo off
setlocal
chcp 65001 >nul
powershell -NoProfile -NoLogo -ExecutionPolicy Bypass -File "%~dp0run.ps1" %*
set "RC=%ERRORLEVEL%"
echo.
if not "%RC%"=="0" echo [FAILED] exit code: %RC%
pause
exit /b %RC%
