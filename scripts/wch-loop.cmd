@echo off
rem Launcher for environments where the default PowerShell execution policy blocks .ps1 files.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0wch-loop.ps1" %*
exit /b %ERRORLEVEL%
