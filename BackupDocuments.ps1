[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$Source = "$HOME\Documents",
    [string]$Destination = 'C:\Backup\Documents',
    [string[]]$ExcludeDirs = @('Imagens', 'Pictures', 'Videos', 'Music', 'Músicas'),
    [string[]]$ExcludeFiles = @(),
    [string[]]$IncludeFiles = @(),
    [string]$LogPath = (Join-Path ([System.IO.Path]::GetTempPath()) 'BackupDocuments.log'),
    [ValidateRange(0, 1024)]
    [int]$MaxLogSizeMB = 5,
    [switch]$ListOnly,
    [switch]$Mirror,
    [switch]$Notify,
    [string]$RcloneRemote = '',
    [switch]$CloudOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($CloudOnly) {
    if (-not (Test-Path -LiteralPath $Source)) {
        throw "Origem não encontrada: $Source"
    }
}
elseif (-not (Test-Path -LiteralPath $Source -PathType Container)) {
    throw "Origem não encontrada: $Source"
}

if ($CloudOnly -and -not $RcloneRemote) {
    $RcloneRemote = 'gdrive:Backup/Documents'
}

if (-not $CloudOnly) {
    $sourceFull = [System.IO.Path]::GetFullPath($Source).TrimEnd('\', '/')
    $destinationFull = [System.IO.Path]::GetFullPath($Destination).TrimEnd('\', '/')

    if (
        $destinationFull -eq $sourceFull -or
        $destinationFull.StartsWith($sourceFull + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)
    ) {
        throw "O destino não pode ser igual ou estar dentro da origem."
    }
}

$isDryRun = $ListOnly -or $WhatIfPreference

if ($Mirror -and -not $CloudOnly -and -not $isDryRun) {
    if (-not $PSCmdlet.ShouldProcess($Destination, "Espelhar '$Source' (arquivos extras no destino serão removidos)")) {
        exit 0
    }
}

if (-not $CloudOnly -and -not $isDryRun -and -not (Test-Path -LiteralPath $Destination -PathType Container)) {
    New-Item -ItemType Directory -Path $Destination -Force | Out-Null
}

$robocopyArgs = @(
    $Source,
    $Destination
)

if ($Mirror) {
    $robocopyArgs += '/MIR'
}
else {
    $robocopyArgs += '/E'
    $robocopyArgs += '/XO'
}

$robocopyArgs += @(
    '/Z',
    '/R:2',
    '/W:5',
    '/XJ'
)

if ($ExcludeDirs -and $ExcludeDirs.Count -gt 0) {
    $robocopyArgs += '/XD'
    $robocopyArgs += $ExcludeDirs
}

if ($ExcludeFiles -and $ExcludeFiles.Count -gt 0) {
    $robocopyArgs += '/XF'
    $robocopyArgs += $ExcludeFiles
}

if ($isDryRun) {
    $robocopyArgs += '/L'
}

if ($LogPath) {
    $logDirectory = Split-Path -Parent $LogPath
    if (-not $isDryRun -and $logDirectory -and -not (Test-Path -LiteralPath $logDirectory -PathType Container)) {
        New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null
    }

    if (-not $isDryRun -and $MaxLogSizeMB -gt 0 -and (Test-Path -LiteralPath $LogPath -PathType Leaf)) {
        $maxBytes = $MaxLogSizeMB * 1MB
        if ((Get-Item -LiteralPath $LogPath).Length -gt $maxBytes) {
            $timestamp = Get-Date -Format 'yyyyMMdd_HHmmss'
            $rotatedLog = "$LogPath.$timestamp.bak"
            Move-Item -LiteralPath $LogPath -Destination $rotatedLog -Force
        }
    }

    if (-not $isDryRun -or -not $logDirectory -or (Test-Path -LiteralPath $logDirectory -PathType Container)) {
        $robocopyArgs += "/LOG+:$LogPath"
        $robocopyArgs += '/TEE'
    }
}

Write-Host "Origem : $Source"
if (-not $CloudOnly) {
    Write-Host "Destino: $Destination"
}
if ($RcloneRemote) {
    Write-Host "Nuvem  : $RcloneRemote"
}
if ($Mirror -and -not $CloudOnly) {
    Write-Host "Modo   : Espelhamento (/MIR)"
}
if ($isDryRun) {
    Write-Host "Simulação: Sim"
}
if ($LogPath) {
    Write-Host "Log    : $LogPath"
}

$statusDetail = 'concluído'

if (-not $CloudOnly) {
    & robocopy @robocopyArgs
    $exitCode = $LASTEXITCODE

    if ($exitCode -ge 8) {
        Write-Error "Robocopy retornou o código $exitCode."
        exit $exitCode
    }

    $statusMessages = @()
    if ($exitCode -eq 0) {
        $statusMessages += 'sem alterações'
    }
    else {
        if ($exitCode -band 1) { $statusMessages += 'arquivos copiados' }
        if ($exitCode -band 2) { $statusMessages += 'arquivos extras no destino' }
        if ($exitCode -band 4) { $statusMessages += 'arquivos incompatíveis detectados' }
    }
    $statusDetail = $statusMessages -join ', '

    Write-Host "Backup local concluído: $Source -> $Destination (robocopy código $exitCode`: $statusDetail)"
}

if ($RcloneRemote) {
    if (-not (Get-Command -Name rclone -ErrorAction SilentlyContinue)) {
        throw "rclone não encontrado no PATH. Instale o rclone antes de usar -RcloneRemote."
    }

    $rcloneArgs = @(
        'copy',
        $Source,
        $RcloneRemote,
        '--update',
        '--verbose'
    )

    foreach ($dir in $ExcludeDirs) {
        if ($dir) {
            $rcloneArgs += '--exclude'
            $rcloneArgs += "$dir/**"
        }
    }

    foreach ($filePattern in $ExcludeFiles) {
        if ($filePattern) {
            $rcloneArgs += '--exclude'
            $rcloneArgs += $filePattern
        }
    }

    foreach ($includePattern in $IncludeFiles) {
        if ($includePattern) {
            $rcloneArgs += '--include'
            $rcloneArgs += $includePattern
        }
    }

    if ($isDryRun) {
        $rcloneArgs += '--dry-run'
    }

    if ($LogPath -and (-not $isDryRun -or -not $logDirectory -or (Test-Path -LiteralPath $logDirectory -PathType Container))) {
        $rcloneArgs += "--log-file=$LogPath"
    }

    & rclone @rcloneArgs
    $rcloneExit = $LASTEXITCODE

    if ($rcloneExit -ne 0) {
        Write-Error "rclone retornou o código $rcloneExit."
        exit $rcloneExit
    }

    Write-Host "Backup na nuvem concluído: $Source -> $RcloneRemote"
}

if ($Notify -and -not $isDryRun) {
    if (Get-Module -ListAvailable -Name BurntToast) {
        Import-Module BurntToast -ErrorAction SilentlyContinue
        New-BurntToastNotification -Text 'Backup concluído', "$Source -> $Destination ($statusDetail)"
    }
    else {
        Write-Warning "Módulo 'BurntToast' não encontrado; notificação ignorada."
    }
}

exit 0
