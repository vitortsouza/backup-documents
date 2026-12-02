@echo off
setlocal EnableExtensions
chcp 65001 >nul

set "SCRIPT_PATH=%~dp0BackupDocuments.ps1"
set "DEFAULT_LOG=%TEMP%\BackupDocuments.log"

:MENU
cls
echo ==================================================
echo          BACKUP DE DOCUMENTOS - MENU
echo ==================================================
echo.
echo   [1] Backup padrao (local, incremental)
echo   [2] Simular backup (-ListOnly)
echo   [3] Backup personalizado (origem/destino/filtros)
echo   [4] Espelhar pasta (-Mirror) [remove extras no destino]
echo   [5] Backup local + Google Drive
echo   [6] Somente Google Drive (rclone - gdrive)
echo   [7] Google Drive personalizado
echo   [8] Backup versionado (-Snapshot)
echo   [9] Backup com notificacao (-Notify)
echo   [A] Abrir log padrao
echo   [B] Agendar tarefa (pergunta origem, destino, horario e dias)
echo   [P] Executar perfil salvo (backup.profiles.json)
echo   [R] Restaurar snapshot
echo   [0] Sair
echo.
choice /c 123456789ABPR0 /n /m "Escolha uma opcao: "

if errorlevel 14 goto FIM
if errorlevel 13 goto RESTAURAR
if errorlevel 12 goto PERFIL
if errorlevel 11 goto TAREFA
if errorlevel 10 goto ABRIR_LOG
if errorlevel 9 goto NOTIFICAR
if errorlevel 8 goto SNAPSHOT
if errorlevel 7 goto NUVEM_PERSONALIZADO
if errorlevel 6 goto NUVEM_GDRIVE
if errorlevel 5 goto LOCAL_E_NUVEM
if errorlevel 4 goto ESPELHO
if errorlevel 3 goto PERSONALIZADO
if errorlevel 2 goto SIMULACAO
if errorlevel 1 goto BACKUP_PADRAO
goto MENU

:BACKUP_PADRAO
call :RUN
goto MENU

:SIMULACAO
call :RUN -ListOnly
goto MENU

:PERSONALIZADO
call :RUN -Custom
goto MENU

:ESPELHO
echo.
echo ATENCAO: o modo -Mirror remove do destino arquivos que nao existem mais na origem.
choice /c SN /n /m "Deseja continuar? (S/N): "
if errorlevel 2 goto MENU
call :RUN -Mirror
goto MENU

:LOCAL_E_NUVEM
call :RUN -RcloneRemote "gdrive:Backup/Documents"
goto MENU

:NUVEM_GDRIVE
call :RUN -CloudOnly -RcloneRemote "gdrive:Backup/Documents"
goto MENU

:NUVEM_PERSONALIZADO
call :RUN -CloudCustom
goto MENU

:SNAPSHOT
call :RUN -Snapshot
goto MENU

:NOTIFICAR
call :RUN -Notify
goto MENU

:TAREFA
call :RUN -RegisterTask -Custom -Notify
goto MENU

:PERFIL
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_PATH%" -ListProfiles
echo.
set "PROFILE_NAME="
set /p "PROFILE_NAME=Nome do perfil (Enter cancela): "
if not defined PROFILE_NAME goto MENU
call :RUN -Profile "%PROFILE_NAME%"
goto MENU

:RESTAURAR
call :RUN -RestoreCustom -Notify
goto MENU

:ABRIR_LOG
echo.
if exist "%DEFAULT_LOG%" (
    start "" notepad.exe "%DEFAULT_LOG%"
) else (
    echo Log nao encontrado em: %DEFAULT_LOG%
    pause
)
goto MENU

:RUN
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_PATH%" %*
set "RC=%ERRORLEVEL%"
echo.
echo Codigo de saida: %RC%
pause
exit /b

:FIM
endlocal
exit /b 0
