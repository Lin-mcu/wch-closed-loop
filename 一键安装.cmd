@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\install.ps1" -LinkAgents
set "rc=%ERRORLEVEL%"
if not defined WCH_LOOP_NO_PAUSE pause
exit /b %rc%
