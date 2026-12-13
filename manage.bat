@echo off
rem ---------------------------------------------------------------------------
rem GemBridge Windows Kit - ASCII-only launcher.
rem All user-facing text lives in manage.ps1 (UTF-8 with BOM), so this file
rem stays pure ASCII on purpose: mixing non-ASCII bytes with "chcp 65001"
rem makes cmd.exe drop lines when multibyte chars straddle a read boundary.
rem ---------------------------------------------------------------------------
setlocal
set "PS=powershell.exe"
where pwsh.exe >nul 2>&1 && set "PS=pwsh.exe"
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0manage.ps1" %*
if errorlevel 1 pause
endlocal
