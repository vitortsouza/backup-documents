#Requires -Version 5.1
<#
.SYNOPSIS
    Testes de integração do BackupDocuments.ps1.

.DESCRIPTION
    Executa o script de verdade em pastas temporárias e confere o resultado em
    disco e o código de saída. Nada é escrito fora da pasta temporária e nenhuma
    tarefa agendada é criada (o agendamento é testado com -WhatIf).

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Integration.ps1
#>
[CmdletBinding()]
param(
    [string]$ProjectRoot = ''
)

$ErrorActionPreference = 'Stop'

if (-not $ProjectRoot) {
    $ProjectRoot = Split-Path -Parent $PSScriptRoot
}

$scriptPath = Join-Path $ProjectRoot 'BackupDocuments.ps1'
if (-not (Test-Path -LiteralPath $scriptPath)) {
    throw "Script não encontrado: $scriptPath"
}

$script:Checks = 0
$script:Failures = 0

function Test-Check {
    param(
        [Parameter(Mandatory)][string]$Name,
        [bool]$Condition,
        [string]$Detail = ''
    )

    $script:Checks++
    if ($Condition) {
        Write-Host ("[OK]    {0}" -f $Name) -ForegroundColor Green
    }
    else {
        $script:Failures++
        $message = "[FALHA] $Name"
        if ($Detail) { $message += " -> $Detail" }
        Write-Host $message -ForegroundColor Red
    }
}

function Invoke-Backup {
    param([string[]]$Arguments = @())

    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $scriptPath @Arguments 2>&1
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previous
    }

    return [pscustomobject]@{
        Exit   = $exitCode
        Output = ($output -join [Environment]::NewLine)
    }
}

$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('BackupIntegracao_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$log = Join-Path $tempRoot 'teste.log'
$originalPath = $env:PATH

try {
    $null = New-Item -ItemType Directory -Path $tempRoot -Force

    foreach ($file in @($scriptPath, (Join-Path $ProjectRoot 'tests\BackupDocuments.Tests.ps1'))) {
        $tokens = $null
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$tokens, [ref]$errors)
        Test-Check ("sintaxe de " + (Split-Path -Leaf $file)) (@($errors).Count -eq 0) (($errors | ForEach-Object { $_.Message }) -join '; ')
    }

    # --- cópia incremental ---
    $src = Join-Path $tempRoot 'src'
    $dst = Join-Path $tempRoot 'dst'
    $null = New-Item -ItemType Directory -Path (Join-Path $src 'sub') -Force
    Set-Content -LiteralPath (Join-Path $src 'a.txt') -Value 'um'
    Set-Content -LiteralPath (Join-Path $src 'sub\b.txt') -Value 'dois'

    $result = Invoke-Backup @('-Source', $src, '-Destination', $dst, '-LogPath', $log)
    Test-Check 'cópia incremental copia arquivos e subpastas' `
        ($result.Exit -eq 0 -and (Test-Path -LiteralPath (Join-Path $dst 'a.txt')) -and (Test-Path -LiteralPath (Join-Path $dst 'sub\b.txt'))) $result.Output

    $result = Invoke-Backup @('-Source', $src, '-Destination', $dst, '-LogPath', $log)
    Test-Check 'segunda execução termina com código 0' ($result.Exit -eq 0) $result.Output

    Set-Content -LiteralPath (Join-Path $src 'novo.txt') -Value 'tres'
    $result = Invoke-Backup @('-Source', $src, '-Destination', $dst, '-LogPath', $log)
    Test-Check 'arquivo novo é copiado' (Test-Path -LiteralPath (Join-Path $dst 'novo.txt')) $result.Output

    # --- simulação ---
    $dstSim = Join-Path $tempRoot 'dst-sim'
    $result = Invoke-Backup @('-Source', $src, '-Destination', $dstSim, '-ListOnly', '-LogPath', $log)
    Test-Check '-ListOnly não cria o destino' (-not (Test-Path -LiteralPath $dstSim)) $result.Output

    # --- filtros ---
    $null = New-Item -ItemType Directory -Path (Join-Path $src 'Temp') -Force
    Set-Content -LiteralPath (Join-Path $src 'Temp\c.txt') -Value 'x'
    $dstFiltro = Join-Path $tempRoot 'dst-filtro'
    $result = Invoke-Backup @('-Source', $src, '-Destination', $dstFiltro, '-ExcludeDirs', 'Temp', '-LogPath', $log)
    Test-Check 'pasta excluída não é copiada' (-not (Test-Path -LiteralPath (Join-Path $dstFiltro 'Temp'))) $result.Output

    # --- padrões de lixo valem também no robocopy ---
    Set-Content -LiteralPath (Join-Path $src '~$rascunho.docx') -Value 'lock'
    Set-Content -LiteralPath (Join-Path $src 'Thumbs.db') -Value 'cache'
    Set-Content -LiteralPath (Join-Path $src 'desktop.ini') -Value 'ini'
    Set-Content -LiteralPath (Join-Path $src 'nota.tmp') -Value 'tmp'
    $dstLixo = Join-Path $tempRoot 'dst-lixo'
    $result = Invoke-Backup @('-Source', $src, '-Destination', $dstLixo, '-LogPath', $log)
    Test-Check 'lixo do Office/sistema não é copiado localmente' `
        ($result.Exit -eq 0 -and -not (Test-Path -LiteralPath (Join-Path $dstLixo '~$rascunho.docx')) -and
            -not (Test-Path -LiteralPath (Join-Path $dstLixo 'Thumbs.db')) -and
            -not (Test-Path -LiteralPath (Join-Path $dstLixo 'desktop.ini')) -and
            -not (Test-Path -LiteralPath (Join-Path $dstLixo 'nota.tmp')) -and
            (Test-Path -LiteralPath (Join-Path $dstLixo 'a.txt'))) $result.Output

    # --- espelho ---
    Set-Content -LiteralPath (Join-Path $dst 'extra.txt') -Value 'extra'
    $result = Invoke-Backup @('-Source', $src, '-Destination', $dst, '-Mirror', '-LogPath', $log)
    Test-Check '-Mirror remove arquivos extras do destino' (-not (Test-Path -LiteralPath (Join-Path $dst 'extra.txt'))) $result.Output

    # --- snapshots ---
    $dstSnap = Join-Path $tempRoot 'dst-snap'
    $result = Invoke-Backup @('-Source', $src, '-Destination', $dstSnap, '-Snapshot', '-KeepSnapshots', '1', '-LogPath', $log)
    $snapshots = @(Get-ChildItem -LiteralPath $dstSnap -Directory -ErrorAction SilentlyContinue)
    Test-Check 'snapshot datado é criado com o conteúdo' `
        ($result.Exit -eq 0 -and $snapshots.Count -eq 1 -and (Test-Path -LiteralPath (Join-Path $snapshots[0].FullName 'a.txt'))) $result.Output

    Start-Sleep -Milliseconds 1100
    $result = Invoke-Backup @('-Source', $src, '-Destination', $dstSnap, '-Snapshot', '-KeepSnapshots', '1', '-LogPath', $log)
    Test-Check '-KeepSnapshots 1 mantém só o mais recente' (@(Get-ChildItem -LiteralPath $dstSnap -Directory).Count -eq 1) $result.Output

    $oldSnapshot = Join-Path $dstSnap '2000-01-01_000000'
    $null = New-Item -ItemType Directory -Path $oldSnapshot -Force
    $result = Invoke-Backup @('-Source', $src, '-Destination', $dstSnap, '-Snapshot', '-KeepSnapshots', '5', '-SnapshotKeepDays', '1', '-LogPath', $log)
    Test-Check '-SnapshotKeepDays remove snapshot antigo' (-not (Test-Path -LiteralPath $oldSnapshot)) $result.Output

    # --- verificação ---
    $result = Invoke-Backup @('-Source', $src, '-Destination', $dst, '-Verify', '-LogPath', $log)
    Test-Check '-Verify em destino em sincronia retorna 0' ($result.Exit -eq 0 -and $result.Output -match 'sincronia') $result.Output

    # --- listar e restaurar ---
    $result = Invoke-Backup @('-Destination', $dstSnap, '-ListSnapshots', '-LogPath', $log)
    Test-Check '-ListSnapshots lista as pastas datadas' ($result.Output -match '\d{4}-\d{2}-\d{2}_\d{6}') $result.Output

    $restoreTarget = Join-Path $tempRoot 'restaurado'
    $result = Invoke-Backup @('-Source', $src, '-Destination', $dstSnap, '-RestoreSnapshot', 'latest', '-RestoreTarget', $restoreTarget, '-LogPath', $log)
    Test-Check 'restauração para pasta separada copia os arquivos' `
        ($result.Exit -eq 0 -and (Test-Path -LiteralPath (Join-Path $restoreTarget 'a.txt'))) $result.Output

    Set-Content -LiteralPath (Join-Path $src 'depois-do-snapshot.txt') -Value 'novo'
    $result = Invoke-Backup @('-Source', $src, '-Destination', $dstSnap, '-RestoreSnapshot', 'latest', '-RestoreTarget', $src, '-Force', '-LogPath', $log)
    Test-Check 'restauração exata sobre a origem remove o que veio depois' `
        (-not (Test-Path -LiteralPath (Join-Path $src 'depois-do-snapshot.txt'))) $result.Output

    $result = Invoke-Backup @('-Source', $src, '-Destination', $dstSnap, '-RestoreSnapshot', 'latest', '-RestoreTarget', (Join-Path $dstSnap 'restaurado'), '-Force', '-LogPath', $log)
    Test-Check 'restauração dentro do destino do backup é recusada' `
        ($result.Exit -ne 0 -and -not (Test-Path -LiteralPath (Join-Path $dstSnap 'restaurado'))) $result.Output

    # --- agendamento (sem criar tarefa) ---
    $result = Invoke-Backup @('-RegisterTask', '-Source', $src, '-Destination', $dst, '-TaskTime', '07:30', '-TaskDays', 'seg,qua', '-WhatIf', '-LogPath', $log)
    Test-Check 'tarefa semanal monta /SC WEEKLY /D MON,WED' `
        ($result.Output -match '/SC WEEKLY' -and $result.Output -match 'MON,WED') $result.Output

    $result = Invoke-Backup @('-RegisterTask', '-Source', $src, '-Destination', $dst, '-TaskEveryHours', '4', '-TaskTime', '08:00', '-WhatIf', '-LogPath', $log)
    Test-Check 'tarefa por hora monta /SC HOURLY /MO 4' `
        ($result.Output -match '/SC HOURLY' -and $result.Output -match '/MO 4') $result.Output

    $result = Invoke-Backup @('-RegisterTask', '-Source', $src, '-Destination', $dst, '-BackupMode', '-TaskTime', '07:30', '-WhatIf', '-LogPath', $log)
    Test-Check 'tarefa com -BackupMode pede /RL HIGHEST' `
        ($result.Output -match '/RL HIGHEST' -and $result.Output -notmatch 'Solicitando privil') $result.Output

    # --- perfis ---
    $profileSource = Join-Path $tempRoot 'perfil-src'
    $profileDest = Join-Path $tempRoot 'perfil-dst'
    $profilesFile = Join-Path $tempRoot 'perfis.json'
    $null = New-Item -ItemType Directory -Path $profileSource -Force
    Set-Content -LiteralPath (Join-Path $profileSource 'p.txt') -Value 'perfil'
    @{
        teste = @{
            source      = $profileSource
            destination = $profileDest
            notify      = $false
        }
    } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $profilesFile -Encoding UTF8

    $result = Invoke-Backup @('-ConfigPath', $profilesFile, '-ListProfiles')
    Test-Check '-ListProfiles mostra o perfil' ($result.Output -match 'teste') $result.Output

    $result = Invoke-Backup @('-ConfigPath', $profilesFile, '-Profile', 'teste', '-LogPath', $log)
    Test-Check '-Profile executa o backup configurado' (Test-Path -LiteralPath (Join-Path $profileDest 'p.txt')) $result.Output

    # --- nuvem (rclone com backend local) ---
    if (Get-Command -Name rclone -ErrorAction SilentlyContinue) {
        $remotePath = (Join-Path $tempRoot 'nuvem') -replace '\\', '/'
        $remote = ':local:' + $remotePath

        $result = Invoke-Backup @('-Source', $src, '-Destination', $dst, '-RcloneRemote', $remote, '-CloudOnly', '-LogPath', $log)
        Test-Check 'nuvem: envio com rclone' (Test-Path -LiteralPath (Join-Path $tempRoot 'nuvem\a.txt')) $result.Output

        $result = Invoke-Backup @('-Source', $src, '-Destination', $dst, '-RcloneRemote', $remote, '-CloudOnly', '-Verify', '-LogPath', $log)
        Test-Check 'nuvem: -Verify com rclone check' ($result.Exit -eq 0) $result.Output

        Set-Content -LiteralPath (Join-Path $tempRoot 'nuvem\extra.txt') -Value 'extra'
        $result = Invoke-Backup @('-Source', $src, '-Destination', $dst, '-RcloneRemote', $remote, '-CloudOnly', '-Mirror', '-LogPath', $log)
        Test-Check 'nuvem: -Mirror remove extra no remote' (-not (Test-Path -LiteralPath (Join-Path $tempRoot 'nuvem\extra.txt'))) $result.Output
    }
    else {
        Write-Host '[PULADO] rclone não encontrado; testes de nuvem ignorados.' -ForegroundColor Yellow
    }

    # --- propagação do código de saída do robocopy ---
    $stub = Join-Path $tempRoot 'stub'
    $null = New-Item -ItemType Directory -Path $stub -Force
    Set-Content -LiteralPath (Join-Path $stub 'robocopy.cmd') -Value "@echo off`r`nexit /b 8" -Encoding ASCII
    $env:PATH = $stub + ';' + $originalPath
    try {
        $result = Invoke-Backup @('-Source', $src, '-Destination', (Join-Path $tempRoot 'dst-erro'), '-LogPath', $log)
    }
    finally {
        $env:PATH = $originalPath
    }
    Test-Check 'código 8 do robocopy chega ao código de saída' ($result.Exit -eq 8) $result.Output
}
finally {
    $env:PATH = $originalPath
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
if ($script:Failures -gt 0) {
    Write-Host ("{0} de {1} verificações falharam." -f $script:Failures, $script:Checks) -ForegroundColor Red
    exit 1
}

Write-Host ("{0} verificações passaram." -f $script:Checks) -ForegroundColor Green
exit 0
