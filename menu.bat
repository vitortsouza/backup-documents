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
echo   [1] Executar backup padrao
echo   [2] Simular backup (-ListOnly)
echo   [3] Backup personalizado (origem/destino/filtros)
echo   [4] Espelhar pasta (-Mirror) [remove extras no destino]
echo   [5] Executar backup com notificacao (-Notify)
echo   [6] Abrir log padrao
echo   [7] Backup para Google Drive (rclone - gdrive)
echo   [8] Backup personalizado para Google Drive (rclone)
echo   [0] Sair
echo.
choice /c 123456780 /n /m "Escolha uma opcao: "

if errorlevel 9 goto FIM
if errorlevel 8 goto NUVEM_PERSONALIZADO
if errorlevel 7 goto NUVEM_GDRIVE
if errorlevel 6 goto ABRIR_LOG
if errorlevel 5 goto NOTIFICAR
if errorlevel 4 goto ESPELHO
if errorlevel 3 goto PERSONALIZADO
if errorlevel 2 goto SIMULACAO
if errorlevel 1 goto BACKUP_PADRAO
goto MENU

:BACKUP_PADRAO
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_PATH%"
echo.
echo Codigo de saida: %ERRORLEVEL%
pause
goto MENU

:SIMULACAO
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_PATH%" -ListOnly
echo.
echo Codigo de saida: %ERRORLEVEL%
pause
goto MENU

:PERSONALIZADO
echo.
set "SRC="
set "DST="
set "EX_FILES="
set /p "SRC=Origem (Enter para padrao): "
set /p "DST=Destino (Enter para padrao): "
set /p "EX_FILES=Arquivos a excluir separados por virgula (opcional, ex: *.tmp,~$*): "

set "PS_CMD=& '%SCRIPT_PATH%'"
if not "%SRC%"=="" set "PS_CMD=%PS_CMD% -Source '%SRC%'"
if not "%DST%"=="" set "PS_CMD=%PS_CMD% -Destination '%DST%'"
if not "%EX_FILES%"=="" (
    set "EX_FILES_PS=%EX_FILES:,=','%"
    set "PS_CMD=%PS_CMD% -ExcludeFiles @('%EX_FILES_PS%')"
)

echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "%PS_CMD%"
echo.
echo Codigo de saida: %ERRORLEVEL%
pause
goto MENU

:ESPELHO
echo.
echo ATENCAO: O modo -Mirror remove do destino arquivos que nao existem mais na origem.
choice /c SN /n /m "Deseja continuar? (S/N): "
if errorlevel 2 goto MENU
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_PATH%" -Mirror
echo.
echo Codigo de saida: %ERRORLEVEL%
pause
goto MENU

:NOTIFICAR
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_PATH%" -Notify
echo.
echo Codigo de saida: %ERRORLEVEL%
pause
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

:NUVEM_GDRIVE
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_PATH%" -CloudOnly -RcloneRemote "gdrive:Backup/Documents"
echo.
echo Codigo de saida: %ERRORLEVEL%
pause
goto MENU

:NUVEM_PERSONALIZADO
echo.
set "SRC_CLOUD="
set "DST_CLOUD="
set "INC_CLOUD="
set "EXC_CLOUD="
set /p "SRC_CLOUD=Origem (pasta ou arquivo; Enter para Documents): "
set /p "DST_CLOUD=Destino no gdrive (ex: gdrive:Backup/Projetos; Enter para padrao): "
set /p "INC_CLOUD=Incluir apenas arquivos (opcional, ex: *.pdf,*.docx): "
set /p "EXC_CLOUD=Excluir arquivos (opcional, ex: *.tmp,~$*): "

set "PS_CLOUD=& '%SCRIPT_PATH%' -CloudOnly"
if not "%SRC_CLOUD%"=="" set "PS_CLOUD=%PS_CLOUD% -Source '%SRC_CLOUD%'"
if not "%DST_CLOUD%"=="" (
    set "PS_CLOUD=%PS_CLOUD% -RcloneRemote '%DST_CLOUD%'"
) else (
    set "PS_CLOUD=%PS_CLOUD% -RcloneRemote 'gdrive:Backup/Documents'"
)
if not "%INC_CLOUD%"=="" (
    set "INC_CLOUD_PS=%INC_CLOUD:,=','%"
    set "PS_CLOUD=%PS_CLOUD% -IncludeFiles @('%INC_CLOUD_PS%')"
)
if not "%EXC_CLOUD%"=="" (
    set "EXC_CLOUD_PS=%EXC_CLOUD:,=','%"
    set "PS_CLOUD=%PS_CLOUD% -ExcludeFiles @('%EXC_CLOUD_PS%')"
)

echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "%PS_CLOUD%"
echo.
echo Codigo de saida: %ERRORLEVEL%
pause
goto MENU

:FIM
endlocal
exit /b 0
