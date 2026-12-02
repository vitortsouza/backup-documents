#Requires -Version 5.1
<#
.SYNOPSIS
    Backup da pasta de documentos com robocopy e, opcionalmente, rclone.

.DESCRIPTION
    Modos de operação:

      * padrão      cópia incremental (/E /XO); nada é removido do destino
      * -Mirror     espelha a origem (robocopy /MIR e rclone sync)
      * -Snapshot   cada execução grava uma pasta datada em -Destination e
                    mantém apenas as -KeepSnapshots mais recentes
      * -CloudOnly  não copia localmente; envia apenas via rclone

    Códigos de saída:

      0       sucesso
      1       falha do rclone, de espaço livre ou erro interno
      8..15   código devolvido pelo robocopy (falhas na cópia)

.PARAMETER Snapshot
    Cria <Destination>\yyyy-MM-dd_HHmmss por execução. Com -RcloneRemote,
    adiciona --backup-dir <remote>_versoes/yyyy-MM-dd (diretório irmão, porque o
    rclone recusa um --backup-dir dentro do próprio destino).

.PARAMETER BackupMode
    Usa /ZB (modo de backup) para copiar arquivos abertos ou bloqueados.
    Exige o privilégio 'Arquivos de Backup e Restauração': sem ele o robocopy
    aborta com código 16, por isso não é o padrão.

.PARAMETER RegisterTask
    Registra uma tarefa diária no Agendador de Tarefas com os parâmetros
    atuais e encerra sem copiar nada. Combine com -Custom (ou -CloudCustom)
    para informar origem, destino e horário na hora do registro.

.PARAMETER Custom
    Pergunta origem, destino e filtros antes de executar (usado pelo menu.bat).

.EXAMPLE
    .\BackupDocuments.ps1 -ListOnly

.EXAMPLE
    .\BackupDocuments.ps1 -Snapshot -KeepSnapshots 5 -Notify

.EXAMPLE
    .\BackupDocuments.ps1 -RcloneRemote 'gdrive:Backup/Documents'

.EXAMPLE
    .\BackupDocuments.ps1 -RegisterTask -Notify
#>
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
    [ValidateRange(0, 100)]
    [int]$KeepRotatedLogs = 5,
    [ValidateRange(1, 365)]
    [int]$KeepSnapshots = 7,
    [ValidateRange(1, 1024)]
    [int]$MinFreeSpaceGB = 1,
    [switch]$ListOnly,
    [switch]$Mirror,
    [switch]$BackupMode,
    [switch]$Notify,
    [switch]$Snapshot,
    [string]$RcloneRemote = '',
    [switch]$CloudOnly,
    [switch]$Custom,
    [switch]$CloudCustom,
    [string]$TaskName = 'Backup de Documentos',
    [ValidatePattern('^([01]\d|2[0-3]):[0-5]\d$')]
    [string]$TaskTime = '20:00',
    [switch]$RegisterTask
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:DefaultRcloneRemote = 'gdrive:Backup/Documents'
$script:DefaultJunkPatterns = @('~$*', '*.tmp', 'Thumbs.db', 'desktop.ini')
$script:SnapshotNamePattern = '^\d{4}-\d{2}-\d{2}_\d{6}$'
$script:ExitCode = 0

function Set-BackupExitCode {
    param([Parameter(Mandatory)][int]$Code)
    if ($Code -gt $script:ExitCode) {
        $script:ExitCode = $Code
    }
}

function ConvertTo-NormalizedPath {
    param([Parameter(Mandatory)][string]$Path)

    $full = [System.IO.Path]::GetFullPath($Path)
    $root = [System.IO.Path]::GetPathRoot($full)
    if ($root -and $full.Length -gt $root.Length) {
        $full = $full.TrimEnd([char]'\', [char]'/')
    }
    return $full
}

function Test-PathInside {
    param(
        [Parameter(Mandatory)][string]$Parent,
        [Parameter(Mandatory)][string]$Child
    )

    $comparison = [System.StringComparison]::OrdinalIgnoreCase
    if ([string]::Equals($Parent, $Child, $comparison)) {
        return $true
    }

    $prefix = $Parent
    if (-not $prefix.EndsWith([string][System.IO.Path]::DirectorySeparatorChar)) {
        $prefix += [System.IO.Path]::DirectorySeparatorChar
    }
    return $Child.StartsWith($prefix, $comparison)
}

function Get-RobocopyStatusDetail {
    param([Parameter(Mandatory)][int]$ExitCode)

    if ($ExitCode -eq 0) {
        return 'sem alterações'
    }

    $parts = New-Object System.Collections.Generic.List[string]
    if ($ExitCode -band 1) { $parts.Add('arquivos copiados') }
    if ($ExitCode -band 2) { $parts.Add('arquivos extras no destino') }
    if ($ExitCode -band 4) { $parts.Add('arquivos incompatíveis detectados') }
    if ($ExitCode -band 8) { $parts.Add('falhas na cópia') }
    if ($ExitCode -band 16) { $parts.Add('erro fatal') }

    if ($parts.Count -eq 0) {
        return "código $ExitCode"
    }
    return ($parts -join ', ')
}

function Get-RobocopyArgumentList {
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination,
        [switch]$Mirror,
        [switch]$DryRun,
        [switch]$BackupMode,
        [string[]]$ExcludeDirs = @(),
        [string[]]$ExcludeFiles = @(),
        [string[]]$IncludeFiles = @(),
        [string]$LogPath = ''
    )

    $list = New-Object System.Collections.Generic.List[string]
    $list.Add($Source)
    $list.Add($Destination)

    if ($Mirror) {
        $list.Add('/MIR')
    }
    else {
        $list.Add('/E')
        $list.Add('/XO')
    }

    if ($BackupMode) {
        $list.Add('/ZB')
    }
    else {
        $list.Add('/Z')
    }

    foreach ($flag in @('/R:2', '/W:5', '/XJ')) {
        $list.Add($flag)
    }

    $dirs = @($ExcludeDirs | Where-Object { $_ })
    if ($dirs.Count -gt 0) {
        $list.Add('/XD')
        foreach ($dir in $dirs) { $list.Add($dir) }
    }

    $files = @($ExcludeFiles | Where-Object { $_ })
    if ($files.Count -gt 0) {
        $list.Add('/XF')
        foreach ($file in $files) { $list.Add($file) }
    }

    $includes = @($IncludeFiles | Where-Object { $_ })
    if ($includes.Count -gt 0) {
        $list.Add('/IF')
        foreach ($include in $includes) { $list.Add($include) }
    }

    if ($DryRun) {
        $list.Add('/L')
    }

    if ($LogPath) {
        $list.Add("/LOG+:$LogPath")
        $list.Add('/TEE')
    }

    return ,$list.ToArray()
}

function Get-RcloneBackupDir {
    param(
        [Parameter(Mandatory)][string]$Remote,
        [string]$Date = (Get-Date -Format 'yyyy-MM-dd')
    )

    $trimmed = $Remote.TrimEnd('/')
    if (-not $trimmed -or $trimmed.EndsWith(':')) {
        return ''
    }

    return $trimmed + '_versoes/' + $Date
}

function Get-RcloneArgumentList {
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Remote,
        [switch]$Mirror,
        [switch]$DryRun,
        [string[]]$ExcludeDirs = @(),
        [string[]]$ExcludeFiles = @(),
        [string[]]$IncludeFiles = @(),
        [string]$LogPath = '',
        [string]$BackupDir = '',
        [int]$Transfers = 4
    )

    $verb = 'copy'
    if ($Mirror) { $verb = 'sync' }

    $list = New-Object System.Collections.Generic.List[string]
    foreach ($item in @($verb, $Source, $Remote, '--fast-list', '--create-empty-src-dirs', '--retries', '3', '--transfers', "$Transfers", '--verbose')) {
        $list.Add($item)
    }

    if (-not $Mirror) {
        $list.Add('--update')
    }

    foreach ($dir in @($ExcludeDirs | Where-Object { $_ })) {
        $list.Add('--exclude')
        $list.Add("$dir/**")
    }

    foreach ($file in @($ExcludeFiles | Where-Object { $_ })) {
        $list.Add('--exclude')
        $list.Add($file)
    }

    foreach ($include in @($IncludeFiles | Where-Object { $_ })) {
        $list.Add('--include')
        $list.Add($include)
    }

    if ($BackupDir) {
        $list.Add('--backup-dir')
        $list.Add($BackupDir)
    }

    if ($DryRun) {
        $list.Add('--dry-run')
    }

    if ($LogPath) {
        $list.Add("--log-file=$LogPath")
    }

    return ,$list.ToArray()
}

function Rotate-BackupLog {
    param(
        [string]$LogPath,
        [int]$MaxSizeMB,
        [int]$Keep = 5
    )

    if (-not $LogPath -or $MaxSizeMB -le 0) { return }
    if (-not (Test-Path -LiteralPath $LogPath -PathType Leaf)) { return }

    $currentSize = 0
    try {
        $currentSize = (Get-Item -LiteralPath $LogPath).Length
    }
    catch {
        Write-Warning "Não foi possível ler o log atual: $($_.Exception.Message)"
        return
    }

    if ($currentSize -gt ($MaxSizeMB * 1MB)) {
        $rotated = "$LogPath." + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.bak'
        try {
            Move-Item -LiteralPath $LogPath -Destination $rotated -Force
            Write-Host "Log rotacionado para $rotated"
        }
        catch {
            Write-Warning "Não foi possível rotacionar o log (o backup continua): $($_.Exception.Message)"
            return
        }
    }

    if ($Keep -le 0) { return }

    $logDirectory = Split-Path -Parent $LogPath
    if (-not $logDirectory) { $logDirectory = '.' }
    $pattern = (Split-Path -Leaf $LogPath) + '.*.bak'

    try {
        Get-ChildItem -LiteralPath $logDirectory -Filter $pattern -File -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending |
            Select-Object -Skip $Keep |
            ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue }
    }
    catch {
        Write-Warning "Não foi possível limpar logs antigos: $($_.Exception.Message)"
    }
}

function Get-SnapshotName {
    param([datetime]$Date = (Get-Date))
    return $Date.ToString('yyyy-MM-dd_HHmmss')
}

function Get-SnapshotDirectories {
    param([Parameter(Mandatory)][string]$Destination)

    if (-not (Test-Path -LiteralPath $Destination -PathType Container)) {
        return @()
    }

    return @(Get-ChildItem -LiteralPath $Destination -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match $script:SnapshotNamePattern } |
        Sort-Object Name -Descending)
}

function Remove-OldBackupSnapshots {
    param(
        [Parameter(Mandatory)][string]$Destination,
        [int]$Keep = 7
    )

    if ($Keep -lt 1) { return }

    $snapshots = @(Get-SnapshotDirectories -Destination $Destination)
    if ($snapshots.Count -le $Keep) { return }

    foreach ($snapshot in ($snapshots | Select-Object -Skip $Keep)) {
        try {
            Remove-Item -LiteralPath $snapshot.FullName -Recurse -Force
            Write-Host "Snapshot antigo removido: $($snapshot.Name)"
        }
        catch {
            Write-Warning "Não foi possível remover o snapshot $($snapshot.Name): $($_.Exception.Message)"
        }
    }
}

function Get-FreeSpaceBytes {
    param([Parameter(Mandatory)][string]$Path)

    try {
        $root = [System.IO.Path]::GetPathRoot([System.IO.Path]::GetFullPath($Path))
        if (-not $root -or $root.StartsWith('\\')) { return $null }
        return (New-Object System.IO.DriveInfo($root)).AvailableFreeSpace
    }
    catch {
        return $null
    }
}

function Get-DirectorySizeBytes {
    param([Parameter(Mandatory)][string]$Path)

    try {
        $sum = (Get-ChildItem -LiteralPath $Path -Recurse -File -Force -ErrorAction SilentlyContinue |
            Measure-Object -Property Length -Sum).Sum
        if ($null -eq $sum) { return [int64]0 }
        return [int64]$sum
    }
    catch {
        return [int64]0
    }
}

function Send-BackupNotification {
    param(
        [string]$Title = 'Backup concluído',
        [string]$Message = ''
    )

    try {
        if (Get-Command -Name New-BurntToastNotification -ErrorAction SilentlyContinue) {
            New-BurntToastNotification -Text $Title, $Message
            return 'toast'
        }
        if (Get-Command -Name msg.exe -ErrorAction SilentlyContinue) {
            & msg.exe * /time:15 "$Title`: $Message" | Out-Null
            return 'msg'
        }
    }
    catch {
        Write-Warning "Falha ao exibir notificação: $($_.Exception.Message)"
    }

    Write-Host "$Title - $Message"
    return 'console'
}

function Install-BackupTask {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)][string]$TaskName,
        [Parameter(Mandatory)][string]$Time,
        [Parameter(Mandatory)][string]$ScriptPath,
        [string[]]$Arguments = @()
    )

    $commandLine = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "' + $ScriptPath + '"'
    if ($Arguments.Count -gt 0) {
        $quoted = foreach ($argument in $Arguments) {
            if ($argument -match '[\s"]') {
                '"' + ($argument -replace '"', '\"') + '"'
            }
            else {
                $argument
            }
        }
        $commandLine += ' ' + ($quoted -join ' ')
    }

    if (-not $PSCmdlet.ShouldProcess($TaskName, "registrar tarefa diária às $Time com o comando: $commandLine")) {
        return
    }

    if (-not (Get-Command -Name schtasks.exe -ErrorAction SilentlyContinue)) {
        throw 'schtasks.exe não encontrado; registre a tarefa manualmente no Agendador.'
    }

    $output = & schtasks.exe /Create /TN $TaskName /SC DAILY /ST $Time /TR $commandLine /F 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "schtasks falhou (código $LASTEXITCODE): $($output -join ' ')"
    }

    Write-Host ($output -join [Environment]::NewLine)
    Write-Host "Tarefa '$TaskName' registrada para todos os dias às $Time."
}

function New-BackupMutexName {
    param([Parameter(Mandatory)][string]$Key)

    $safe = ($Key -replace '[^A-Za-z0-9]', '_').ToLowerInvariant()
    if ($safe.Length -gt 120) {
        $safe = $safe.Substring(0, 120)
    }
    return 'Local\BackupDocuments_' + $safe
}

function ConvertTo-TaskTime {
    param([string]$Text)

    if (-not $Text) { return '' }

    $trimmed = $Text.Trim()
    if ($trimmed -notmatch '^([01]?\d|2[0-3]):([0-5]\d)$') { return '' }

    return ('{0:D2}:{1:D2}' -f [int]$Matches[1], [int]$Matches[2])
}

function Read-TaskTime {
    param([string]$Default = '20:00')

    while ($true) {
        $answer = Read-Host -Prompt "Horário diário no formato HH:mm [$Default]"
        if ($null -eq $answer) { $answer = '' }
        $answer = $answer.Trim()

        if (-not $answer) { return $Default }

        $normalized = ConvertTo-TaskTime -Text $answer
        if ($normalized) { return $normalized }

        Write-Warning "Horário inválido: '$answer'. Use HH:mm, por exemplo 20:00."
    }
}

function Read-ValueOrEmpty {
    param([Parameter(Mandatory)][string]$Prompt)

    $answer = Read-Host -Prompt $Prompt
    if ($null -eq $answer) { return '' }
    return $answer.Trim()
}

function ConvertTo-PatternList {
    param([string]$Text = '')

    if (-not $Text) { return @() }
    return @($Text -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

function Invoke-BackupMain {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    $script:ExitCode = 0

    $sourcePath = $Source
    $destinationPath = $Destination
    $excludeDirsList = @($ExcludeDirs | Where-Object { $_ })
    $excludeFilesList = @($ExcludeFiles | Where-Object { $_ })
    $includeFilesList = @($IncludeFiles | Where-Object { $_ })
    $remote = $RcloneRemote
    $cloudOnlyMode = $CloudOnly.IsPresent
    $mirrorMode = $Mirror.IsPresent
    $snapshotMode = $Snapshot.IsPresent
    $isDryRun = $ListOnly.IsPresent -or $WhatIfPreference
    $taskTime = $TaskTime

    if ($Custom) {
        Write-Host 'Backup personalizado (Enter aceita o valor padrão)'
        $answer = Read-ValueOrEmpty "Origem [$sourcePath]: "
        if ($answer) { $sourcePath = $answer }

        $answer = Read-ValueOrEmpty "Destino [$destinationPath]: "
        if ($answer) { $destinationPath = $answer }

        if ($RegisterTask) {
            $taskTime = Read-TaskTime -Default $TaskTime
        }
        else {
            $answer = Read-ValueOrEmpty 'Pastas a excluir, separadas por vírgula (Enter mantém o padrão): '
            if ($answer) { $excludeDirsList = @(ConvertTo-PatternList $answer) }

            $answer = Read-ValueOrEmpty 'Arquivos a excluir, separados por vírgula (ex.: *.tmp, ~$*): '
            if ($answer) { $excludeFilesList = @(ConvertTo-PatternList $answer) }

            $answer = Read-ValueOrEmpty 'Arquivos a incluir, separados por vírgula (ex.: *.pdf, *.docx): '
            if ($answer) { $includeFilesList = @(ConvertTo-PatternList $answer) }
        }
    }
    elseif ($CloudCustom) {
        Write-Host 'Backup personalizado para a nuvem (Enter aceita o valor padrão)'
        $cloudOnlyMode = $true

        $answer = Read-ValueOrEmpty "Origem [$sourcePath]: "
        if ($answer) { $sourcePath = $answer }

        $answer = Read-ValueOrEmpty "Destino rclone [$($script:DefaultRcloneRemote)]: "
        if ($answer) { $remote = $answer }

        $answer = Read-ValueOrEmpty 'Arquivos a incluir, separados por vírgula (opcional): '
        if ($answer) { $includeFilesList = @(ConvertTo-PatternList $answer) }

        $answer = Read-ValueOrEmpty 'Arquivos a excluir, separados por vírgula (opcional): '
        if ($answer) { $excludeFilesList = @(ConvertTo-PatternList $answer) }

        if ($RegisterTask) {
            $taskTime = Read-TaskTime -Default $TaskTime
        }
    }

    if ($cloudOnlyMode) {
        if (-not (Test-Path -LiteralPath $sourcePath)) {
            throw "Origem não encontrada: $sourcePath"
        }
        if (-not $remote) {
            $remote = $script:DefaultRcloneRemote
        }
    }
    elseif (-not (Test-Path -LiteralPath $sourcePath -PathType Container)) {
        throw "Origem não encontrada: $sourcePath"
    }

    $sourceFull = ConvertTo-NormalizedPath -Path $sourcePath
    $destinationFull = ''

    if (-not $cloudOnlyMode) {
        $destinationFull = ConvertTo-NormalizedPath -Path $destinationPath

        if (Test-PathInside -Parent $sourceFull -Child $destinationFull) {
            throw "O destino não pode ser igual ou estar dentro da origem: $destinationFull"
        }
        if (Test-PathInside -Parent $destinationFull -Child $sourceFull) {
            throw "A origem não pode estar dentro do destino (o espelhamento poderia apagá-la): $sourceFull"
        }
    }

    if ($RegisterTask) {
        $taskArguments = @('-Source', $sourceFull)
        if (-not $cloudOnlyMode) {
            $taskArguments += @('-Destination', $destinationFull)
        }
        if ($mirrorMode) { $taskArguments += '-Mirror' }
        if ($BackupMode) { $taskArguments += '-BackupMode' }
        if ($snapshotMode) { $taskArguments += @('-Snapshot', '-KeepSnapshots', "$KeepSnapshots") }
        if ($Notify) { $taskArguments += '-Notify' }
        if ($remote) {
            $taskArguments += @('-RcloneRemote', $remote)
            if ($cloudOnlyMode) { $taskArguments += '-CloudOnly' }
        }

        Install-BackupTask -TaskName $TaskName -Time $taskTime -ScriptPath $PSCommandPath -Arguments $taskArguments
        return
    }

    $lockKey = $destinationFull
    if ($cloudOnlyMode) { $lockKey = $remote }

    $mutex = New-Object -TypeName System.Threading.Mutex -ArgumentList @($false, (New-BackupMutexName -Key $lockKey))
    $lockTaken = $false

    try {
        try {
            $lockTaken = $mutex.WaitOne(0)
        }
        catch [System.Threading.AbandonedMutexException] {
            $lockTaken = $true
        }

        if (-not $lockTaken) {
            Write-Warning 'Já existe um backup em execução para este destino; nada foi feito.'
            return
        }

        if ($mirrorMode -and -not $cloudOnlyMode -and -not $isDryRun) {
            if (-not $PSCmdlet.ShouldProcess($destinationFull, "Espelhar '$sourceFull' (arquivos extras no destino serão removidos)")) {
                return
            }
        }

        if (-not $cloudOnlyMode) {
            $freeBytes = Get-FreeSpaceBytes -Path $destinationFull
            if ($null -ne $freeBytes) {
                $requiredBytes = [int64]$MinFreeSpaceGB * 1GB
                if ($snapshotMode) {
                    $sourceBytes = Get-DirectorySizeBytes -Path $sourceFull
                    if ($sourceBytes -gt $requiredBytes) { $requiredBytes = $sourceBytes }
                }

                if ($freeBytes -lt $requiredBytes) {
                    throw ('Espaço livre insuficiente em {0}: {1:N1} GB livres, {2:N1} GB necessários.' -f `
                            $destinationFull, ($freeBytes / 1GB), ($requiredBytes / 1GB))
                }
            }
        }

        $copyTarget = $destinationFull
        $snapshotDirectory = ''
        if (-not $cloudOnlyMode -and $snapshotMode) {
            $snapshotDirectory = Join-Path $destinationFull (Get-SnapshotName)
            $copyTarget = $snapshotDirectory
        }

        if (-not $cloudOnlyMode -and -not $isDryRun -and -not (Test-Path -LiteralPath $copyTarget -PathType Container)) {
            New-Item -ItemType Directory -Path $copyTarget -Force | Out-Null
        }

        $logForWrite = ''
        if ($LogPath) {
            $logDirectory = Split-Path -Parent $LogPath
            if (-not $logDirectory) { $logDirectory = '.' }

            if ($isDryRun) {
                if (Test-Path -LiteralPath $logDirectory -PathType Container) {
                    $logForWrite = $LogPath
                }
            }
            else {
                if (-not (Test-Path -LiteralPath $logDirectory -PathType Container)) {
                    New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null
                }
                Rotate-BackupLog -LogPath $LogPath -MaxSizeMB $MaxLogSizeMB -Keep $KeepRotatedLogs
                $logForWrite = $LogPath
            }
        }

        $modeLabel = 'incremental (/E /XO)'
        if ($mirrorMode) { $modeLabel = 'espelhamento (/MIR)' }
        if ($snapshotMode) { $modeLabel = 'versionado (snapshots datados)' }

        Write-Host "Origem  : $sourceFull"
        if (-not $cloudOnlyMode) {
            Write-Host "Destino : $copyTarget"
            Write-Host "Modo    : $modeLabel"
        }
        if ($remote) { Write-Host "Nuvem   : $remote" }
        if ($isDryRun) { Write-Host 'Simulação: sim (nada será copiado)' }
        if ($logForWrite) { Write-Host "Log     : $logForWrite" }
        Write-Host ''

        if (-not $cloudOnlyMode) {
            if (-not (Get-Command -Name robocopy -ErrorAction SilentlyContinue)) {
                throw 'robocopy não encontrado no PATH. Este script exige Windows com robocopy disponível.'
            }

            $robocopyArguments = Get-RobocopyArgumentList -Source $sourceFull -Destination $copyTarget `
                -Mirror:$mirrorMode -DryRun:$isDryRun -BackupMode:$BackupMode `
                -ExcludeDirs $excludeDirsList -ExcludeFiles $excludeFilesList -IncludeFiles $includeFilesList `
                -LogPath $logForWrite

            & robocopy @robocopyArguments
            $robocopyExit = $LASTEXITCODE

            if ($robocopyExit -ge 8) {
                Write-Host ("ERRO: robocopy retornou o código {0} ({1})." -f $robocopyExit, (Get-RobocopyStatusDetail -ExitCode $robocopyExit)) -ForegroundColor Red
                Set-BackupExitCode -Code $robocopyExit
            }
            else {
                $detail = Get-RobocopyStatusDetail -ExitCode $robocopyExit
                Write-Host ("Backup local concluído: {0} -> {1} (robocopy código {2}: {3})" -f $sourceFull, $copyTarget, $robocopyExit, $detail)
            }

            if ($snapshotDirectory -and -not $isDryRun -and $robocopyExit -lt 8) {
                Remove-OldBackupSnapshots -Destination $destinationFull -Keep $KeepSnapshots
            }
        }

        if ($remote) {
            if (-not (Get-Command -Name rclone -ErrorAction SilentlyContinue)) {
                Write-Host "ERRO: rclone não encontrado no PATH. Instale o rclone antes de usar backup na nuvem." -ForegroundColor Red
                Set-BackupExitCode -Code 1
            }
            else {
                $cloudExcludeFiles = @(@($script:DefaultJunkPatterns) + @($excludeFilesList) |
                    Where-Object { $_ } | Select-Object -Unique)

                $backupDir = ''
                if ($snapshotMode) {
                    $backupDir = Get-RcloneBackupDir -Remote $remote
                    if (-not $backupDir) {
                        Write-Warning 'Versoes na nuvem ignoradas: -RcloneRemote aponta para a raiz do remote. Use um caminho, por exemplo gdrive:Backup/Documents.'
                    }
                }

                $rcloneArguments = Get-RcloneArgumentList -Source $sourceFull -Remote $remote `
                    -Mirror:$mirrorMode -DryRun:$isDryRun `
                    -ExcludeDirs $excludeDirsList -ExcludeFiles $cloudExcludeFiles -IncludeFiles $includeFilesList `
                    -LogPath $logForWrite -BackupDir $backupDir

                & rclone @rcloneArguments
                $rcloneExit = $LASTEXITCODE

                if ($rcloneExit -ne 0) {
                    Write-Host ("ERRO: rclone retornou o código {0}." -f $rcloneExit) -ForegroundColor Red
                    Set-BackupExitCode -Code 1
                }
                else {
                    Write-Host "Backup na nuvem concluído: $sourceFull -> $remote"
                }
            }
        }

        if ($Notify -and -not $isDryRun) {
            $targets = New-Object System.Collections.Generic.List[string]
            if (-not $cloudOnlyMode) {
                if ($snapshotMode) {
                    $targets.Add("snapshot -> $copyTarget")
                }
                else {
                    $targets.Add("local -> $copyTarget")
                }
            }
            if ($remote) {
                $targets.Add("nuvem -> $remote")
            }

            $title = 'Backup concluído'
            if ($script:ExitCode -gt 0) { $title = 'Backup com erros' }

            Send-BackupNotification -Title $title -Message ($targets -join '; ') | Out-Null
        }
    }
    finally {
        if ($lockTaken) {
            try { $mutex.ReleaseMutex() } catch { }
        }
        $mutex.Dispose()
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    Invoke-BackupMain | Out-Null
    exit $script:ExitCode
}
