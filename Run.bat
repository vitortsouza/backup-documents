@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0BackupDocuments.ps1" %*
set "EXIT_CODE=%ERRORLEVEL%"
if not defined BACKUP_NO_PAUSE pause
exit /b %EXIT_CODE%
