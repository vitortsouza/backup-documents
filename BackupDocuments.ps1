#Requires -Version 5.1
<#
.SYNOPSIS
    Backup da pasta de documentos com robocopy e, opcionalmente, rclone.

.DESCRIPTION
    Modos de operação:

      * padrão            cópia incremental (/E /XO); nada é removido do destino
      * -Mirror           espelha a origem (robocopy /MIR e rclone sync)
      * -Snapshot         cada execução grava uma pasta datada em -Destination e
                          mantém as -KeepSnapshots mais recentes; com
                          -SnapshotKeepDays também descarta as mais antigas
      * -CloudOnly        não copia localmente; envia apenas via rclone
      * -RestoreSnapshot  copia um snapshot de volta para a origem ou para
                          -RestoreTarget
      * -RegisterTask     registra a tarefa (diária, semanal ou a cada N horas)

    Códigos de saída:

      0       sucesso
      1       falha do rclone, de espaço livre, elevação recusada ou erro interno
      8..15   código devolvido pelo robocopy (falhas na cópia)
      17      verificação pós-cópia (-Verify) encontrou diferenças

.PARAMETER Snapshot
    Cria <Destination>\yyyy-MM-dd_HHmmss por execução. Com -RcloneRemote,
    adiciona --backup-dir <remote>_versoes/yyyy-MM-dd (diretório irmão, porque o
    rclone recusa um --backup-dir dentro do próprio destino).

.PARAMETER SnapshotKeepDays
    Remove snapshots mais antigos que N dias, além do limite -KeepSnapshots.

.PARAMETER BackupMode
    Usa /ZB (modo de backup) para copiar arquivos abertos ou bloqueados.
    Exige o privilégio 'Arquivos de Backup e Restauração': sem ele o robocopy
    aborta com código 16, por isso não é o padrão. Combine com -RunAsAdmin.

.PARAMETER Profile
    Carrega origem, destino, filtros e preferências de um perfil no arquivo
    -ConfigPath (padrão: backup.profiles.json ao lado do script). Parâmetros
    informados na linha de comando têm prioridade sobre o perfil.

.PARAMETER RestoreSnapshot
    Restaura o snapshot informado (nome da pasta ou 'latest') para
    -RestoreTarget (padrão: <origem>_restaurado). Restaurar sobre a própria
    origem usa /MIR, remove o que foi criado depois do snapshot e pede
    confirmação (use -Force para pular). O destino não pode ser igual a, nem
    estar dentro do snapshot, e o snapshot não pode estar dentro do destino.

.PARAMETER Verify
    Depois da cópia, confere origem e destino: segunda passagem do robocopy em
    modo lista (local) e 'rclone check --one-way' (nuvem). Diferenças geram o
    código de saída 17.

.PARAMETER BackupMode
    Usa /ZB (modo de backup) para copiar arquivos abertos ou bloqueados.
    Exige o privilégio 'Arquivos de Backup e Restauração': sem ele o robocopy
    aborta com código 16, por isso não é o padrão. Combine com -RunAsAdmin
    (execução direta) ou com -RegisterTask (tarefa agendada com '/RL HIGHEST').

.PARAMETER Custom
    Pergunta origem, destino e filtros antes de executar (usado pelo menu.bat).

.EXAMPLE
    .\BackupDocuments.ps1 -ListOnly

.EXAMPLE
    .\BackupDocuments.ps1 -Snapshot -KeepSnapshots 5 -SnapshotKeepDays 30 -Notify

.EXAMPLE
    .\BackupDocuments.ps1 -RcloneRemote 'gdrive:Backup/Documents' -Verify

.EXAMPLE
    .\BackupDocuments.ps1 -RegisterTask -Custom -TaskDays seg,qua,sex -TaskTime 7:30

.EXAMPLE
    .\BackupDocuments.ps1 -Profile trabalho -RunAsAdmin -BackupMode

.EXAMPLE
    .\BackupDocuments.ps1 -ListSnapshots -RestoreSnapshot latest -WhatIf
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
    [ValidateRange(0, 3650)]
    [int]$SnapshotKeepDays = 0,
    [ValidateRange(1, 1024)]
    [int]$MinFreeSpaceGB = 1,
    [switch]$ListOnly,
    [switch]$Mirror,
    [switch]$BackupMode,
    [switch]$Notify,
    [switch]$Snapshot,
    [switch]$Verify,
    [switch]$RunAsAdmin,
    [string]$RcloneRemote = '',
    [switch]$CloudOnly,
    [switch]$Custom,
    [switch]$CloudCustom,
    [string]$Profile = '',
    [string]$ConfigPath = '',
    [switch]$ListProfiles,
    [switch]$ListSnapshots,
    [string]$RestoreSnapshot = '',
    [string]$RestoreTarget = '',
    [switch]$RestoreCustom,
    [switch]$Force,
    [string]$TaskName = 'Backup de Documentos',
    [ValidatePattern('^([01]\d|2[0-3]):[0-5]\d$')]
    [string]$TaskTime = '20:00',
    [string[]]$TaskDays = @(),
    [ValidateRange(0, 23)]
    [int]$TaskEveryHours = 0,
    [switch]$RegisterTask
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:DefaultRcloneRemote = 'gdrive:Backup/Documents'
$script:DefaultJunkPatterns = @('~$*', '*.tmp', 'Thumbs.db', 'desktop.ini')
$script:SnapshotNamePattern = '^\d{4}-\d{2}-\d{2}_\d{6}$'
$script:ExitCode = 0
$script:BoundParameters = $PSBoundParameters

function Set-BackupExitCode {
    param([Parameter(Mandatory)][int]$Code)
    if ($Code -gt $script:ExitCode) {
        $script:ExitCode = $Code
    }
}

function Test-ParameterBound {
    param([Parameter(Mandatory)][string]$Name)

    if ($null -eq $script:BoundParameters) { return $false }
    return $script:BoundParameters.ContainsKey($Name)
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

function Get-EffectiveExcludeFiles {
    param([string[]]$ExcludeFiles = @())

    return @(@($script:DefaultJunkPatterns) + @($ExcludeFiles) |
        Where-Object { $_ } | Select-Object -Unique)
}

function Assert-RestoreTarget {
    param(
        [Parameter(Mandatory)][string]$SnapshotPath,
        [Parameter(Mandatory)][string]$TargetPath,
        [string]$BackupDestination = ''
    )

    if (Test-PathInside -Parent $SnapshotPath -Child $TargetPath) {
        throw "O destino da restauração não pode ser igual a, nem estar dentro do snapshot: $TargetPath"
    }
    if (Test-PathInside -Parent $TargetPath -Child $SnapshotPath) {
        throw "O snapshot não pode estar dentro do destino da restauração: $SnapshotPath"
    }
    if ($BackupDestination -and (Test-PathInside -Parent $BackupDestination -Child $TargetPath)) {
        throw "O destino da restauração não pode ficar dentro da pasta de snapshots ($BackupDestination): $TargetPath"
    }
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

function ConvertTo-QuotedArgument {
    param([string]$Value)

    if ($null -eq $Value) { return '""' }
    if ($Value -match '[\s"]') {
        return '"' + ($Value -replace '"', '\"') + '"'
    }
    return $Value
}

function Test-IsElevated {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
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

function Get-RcloneCheckArgumentList {
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Remote,
        [string[]]$ExcludeDirs = @(),
        [string[]]$ExcludeFiles = @(),
        [string[]]$IncludeFiles = @()
    )

    $list = New-Object System.Collections.Generic.List[string]
    foreach ($item in @('check', $Source, $Remote, '--one-way', '--fast-list')) {
        $list.Add($item)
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

    return $list.ToArray()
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
        [int]$Keep = 7,
        [int]$KeepDays = 0
    )

    $snapshots = @(Get-SnapshotDirectories -Destination $Destination)
    if ($snapshots.Count -eq 0) { return }

    $names = New-Object 'System.Collections.Generic.HashSet[string]'

    if ($KeepDays -gt 0) {
        $cutoff = (Get-Date).Date.AddDays(-$KeepDays)
        foreach ($snapshot in $snapshots) {
            $date = [datetime]::MinValue
            $dateText = $snapshot.Name.Substring(0, 10)
            $parsed = [datetime]::TryParseExact(
                $dateText,
                'yyyy-MM-dd',
                [System.Globalization.CultureInfo]::InvariantCulture,
                [System.Globalization.DateTimeStyles]::None,
                [ref]$date)
            if ($parsed -and $date -lt $cutoff) {
                [void]$names.Add($snapshot.Name)
            }
        }
    }

    if ($Keep -ge 1 -and $snapshots.Count -gt $Keep) {
        foreach ($snapshot in @($snapshots | Select-Object -Skip $Keep)) {
            [void]$names.Add($snapshot.Name)
        }
    }

    foreach ($snapshot in $snapshots) {
        if (-not $names.Contains($snapshot.Name)) { continue }
        try {
            Remove-Item -LiteralPath $snapshot.FullName -Recurse -Force
            Write-Host "Snapshot antigo removido: $($snapshot.Name)"
        }
        catch {
            Write-Warning "Não foi possível remover o snapshot $($snapshot.Name): $($_.Exception.Message)"
        }
    }
}

function Get-RestoreSourcePath {
    param(
        [Parameter(Mandatory)][string]$Destination,
        [string]$Name = ''
    )

    $snapshots = @(Get-SnapshotDirectories -Destination $Destination)
    if ($snapshots.Count -eq 0) {
        throw "Nenhum snapshot encontrado em $Destination."
    }

    $key = ''
    if ($Name) { $key = $Name.Trim() }

    if ($key -and $key -notmatch '^(latest|ultimo|último|recente)$') {
        $match = $snapshots | Where-Object { $_.Name -eq $key } | Select-Object -First 1
        if (-not $match) {
            $available = @($snapshots | ForEach-Object { $_.Name }) -join ', '
            throw "Snapshot '$key' não encontrado em $Destination. Disponíveis: $available."
        }
        return $match.FullName
    }

    return $snapshots[0].FullName
}

function Invoke-BackupRestore {
    param(
        [Parameter(Mandatory)][string]$SnapshotPath,
        [Parameter(Mandatory)][string]$TargetPath,
        [switch]$MirrorTarget,
        [switch]$DryRun,
        [string]$LogPath = ''
    )

    $arguments = New-Object System.Collections.Generic.List[string]
    $arguments.Add($SnapshotPath)
    $arguments.Add($TargetPath)

    if ($MirrorTarget) {
        $arguments.Add('/MIR')
    }
    else {
        $arguments.Add('/E')
    }

    foreach ($flag in @('/R:2', '/W:5', '/XJ')) {
        $arguments.Add($flag)
    }

    if ($DryRun) {
        $arguments.Add('/L')
    }

    if ($LogPath) {
        $arguments.Add("/LOG+:$LogPath")
        $arguments.Add('/TEE')
    }

    & robocopy @($arguments.ToArray()) | Out-Host
    return $LASTEXITCODE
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

function Get-TaskScheduleArgumentList {
    param(
        [string]$Time = '20:00',
        [string[]]$Days = @(),
        [int]$EveryHours = 0
    )

    $list = New-Object System.Collections.Generic.List[string]

    if ($EveryHours -gt 0) {
        foreach ($item in @('/SC', 'HOURLY', '/MO', "$EveryHours")) { $list.Add($item) }
    }
    else {
        $mapped = @(ConvertTo-TaskDays -Days $Days)
        if ($mapped.Count -gt 0) {
            foreach ($item in @('/SC', 'WEEKLY', '/D', ($mapped -join ','))) { $list.Add($item) }
        }
        else {
            foreach ($item in @('/SC', 'DAILY')) { $list.Add($item) }
        }
    }

    $list.Add('/ST')
    $list.Add($Time)

    return $list.ToArray()
}

function Get-TaskScheduleDescription {
    param(
        [string]$Time = '20:00',
        [string[]]$Days = @(),
        [int]$EveryHours = 0
    )

    if ($EveryHours -gt 0) {
        return "a cada $EveryHours hora(s), começando às $Time"
    }

    $mapped = @(ConvertTo-TaskDays -Days $Days)
    if ($mapped.Count -gt 0) {
        return ("às {0} em {1}" -f $Time, ($mapped -join ', '))
    }

    return "todos os dias às $Time"
}

function ConvertTo-TaskDayName {
    param([string]$Text)

    if (-not $Text) { return '' }

    $map = @{
        'dom'         = 'SUN'
        'domingo'     = 'SUN'
        'sun'         = 'SUN'
        'sunday'      = 'SUN'
        'seg'         = 'MON'
        'segunda'     = 'MON'
        'segunda-feira' = 'MON'
        'mon'         = 'MON'
        'monday'      = 'MON'
        'ter'         = 'TUE'
        'terca'       = 'TUE'
        'terça'       = 'TUE'
        'terca-feira' = 'TUE'
        'terça-feira' = 'TUE'
        'tue'         = 'TUE'
        'tuesday'     = 'TUE'
        'qua'         = 'WED'
        'quarta'      = 'WED'
        'quarta-feira' = 'WED'
        'wed'         = 'WED'
        'wednesday'   = 'WED'
        'qui'         = 'THU'
        'quinta'      = 'THU'
        'quinta-feira' = 'THU'
        'thu'         = 'THU'
        'thursday'    = 'THU'
        'sex'         = 'FRI'
        'sexta'       = 'FRI'
        'sexta-feira' = 'FRI'
        'fri'         = 'FRI'
        'friday'      = 'FRI'
        'sab'         = 'SAT'
        'sáb'         = 'SAT'
        'sabado'      = 'SAT'
        'sábado'      = 'SAT'
        'sat'         = 'SAT'
        'saturday'    = 'SAT'
    }

    $key = $Text.Trim().ToLowerInvariant()
    if ($map.ContainsKey($key)) { return $map[$key] }
    return ''
}

function ConvertTo-TaskDays {
    param([string[]]$Days = @())

    $result = New-Object System.Collections.Generic.List[string]

    foreach ($day in @($Days | Where-Object { $_ })) {
        foreach ($part in @($day -split ',')) {
            $trimmed = $part.Trim()
            if (-not $trimmed) { continue }

            $name = ConvertTo-TaskDayName -Text $trimmed
            if (-not $name) {
                throw "Dia da semana inválido: '$trimmed'. Use seg, ter, qua, qui, sex, sab, dom (ou daily)."
            }
            if (-not $result.Contains($name)) { $result.Add($name) }
        }
    }

    return $result.ToArray()
}

function Get-BackupTaskCreateArguments {
    param(
        [Parameter(Mandatory)][string]$TaskName,
        [string[]]$ScheduleArguments = @(),
        [Parameter(Mandatory)][string]$ScriptPath,
        [string[]]$Arguments = @(),
        [switch]$HighestPrivileges
    )

    $commandLine = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "' + $ScriptPath + '"'
    if ($Arguments.Count -gt 0) {
        $quoted = foreach ($argument in $Arguments) {
            ConvertTo-QuotedArgument -Value $argument
        }
        $commandLine += ' ' + ($quoted -join ' ')
    }

    $list = New-Object System.Collections.Generic.List[string]
    foreach ($item in (@('/Create', '/TN', $TaskName) + @($ScheduleArguments))) { $list.Add($item) }
    if ($HighestPrivileges) {
        $list.Add('/RL')
        $list.Add('HIGHEST')
    }
    foreach ($item in @('/TR', $commandLine, '/F')) { $list.Add($item) }

    return ,$list.ToArray()
}

function Install-BackupTask {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)][string]$TaskName,
        [Parameter(Mandatory)][string]$Description,
        [string[]]$ScheduleArguments = @(),
        [Parameter(Mandatory)][string]$ScriptPath,
        [string[]]$Arguments = @(),
        [switch]$HighestPrivileges
    )

    $schtasksArguments = Get-BackupTaskCreateArguments -TaskName $TaskName -ScheduleArguments $ScheduleArguments `
        -ScriptPath $ScriptPath -Arguments $Arguments -HighestPrivileges:$HighestPrivileges
    $preview = 'schtasks ' + ($schtasksArguments -join ' ')

    if (-not $PSCmdlet.ShouldProcess($TaskName, "registrar tarefa ($Description): $preview")) {
        return
    }

    if (-not (Get-Command -Name schtasks.exe -ErrorAction SilentlyContinue)) {
        throw 'schtasks.exe não encontrado; registre a tarefa manualmente no Agendador.'
    }

    $output = & schtasks.exe @schtasksArguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "schtasks falhou (código $LASTEXITCODE): $($output -join ' ')"
    }

    Write-Host ($output -join [Environment]::NewLine)
    Write-Host "Tarefa '$TaskName' registrada: $Description."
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
        $answer = Read-Host -Prompt "Horário no formato HH:mm [$Default]"
        if ($null -eq $answer) { $answer = '' }
        $answer = $answer.Trim()

        if (-not $answer) { return $Default }

        $normalized = ConvertTo-TaskTime -Text $answer
        if ($normalized) { return $normalized }

        Write-Warning "Horário inválido: '$answer'. Use HH:mm, por exemplo 20:00."
    }
}

function Read-TaskDays {
    param([string[]]$Default = @())

    $defaultText = @($Default | Where-Object { $_ }) -join ','
    while ($true) {
        $prompt = 'Dias da semana (ex.: seg,qua,sex; vazio = todos os dias)'
        if ($defaultText) { $prompt += " [$defaultText]" }
        $answer = Read-Host -Prompt $prompt
        if ($null -eq $answer) { $answer = '' }
        $answer = $answer.Trim()

        if (-not $answer) { return @($Default | Where-Object { $_ }) }

        try {
            return @(ConvertTo-TaskDays -Days @($answer))
        }
        catch {
            Write-Warning $_.Exception.Message
        }
    }
}

function Read-TaskEveryHours {
    param([int]$Default = 0)

    $defaultText = 'nenhum'
    if ($Default -gt 0) { $defaultText = "$Default" }

    while ($true) {
        $answer = Read-Host -Prompt "Repetir a cada quantas horas (1-23; vazio = $defaultText)"
        if ($null -eq $answer) { $answer = '' }
        $answer = $answer.Trim()

        if (-not $answer) { return $Default }

        $number = 0
        if ([int]::TryParse($answer, [ref]$number) -and $number -ge 1 -and $number -le 23) {
            return $number
        }

        Write-Warning "Valor inválido: '$answer'. Informe um número de 1 a 23."
    }
}

function Read-ValueOrEmpty {
    param([Parameter(Mandatory)][string]$Prompt)

    $answer = Read-Host -Prompt $Prompt
    if ($null -eq $answer) { return '' }
    return $answer.Trim()
}

function Read-Confirmation {
    param([Parameter(Mandatory)][string]$Question)

    $answer = Read-Host -Prompt "$Question (s/N)"
    if ($null -eq $answer) { return $false }
    return ($answer.Trim() -match '^(s|sim|y|yes)$')
}

function ConvertTo-PatternList {
    param([string]$Text = '')

    if (-not $Text) { return @() }
    return @($Text -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

function Resolve-ProfilePath {
    param([string]$Path)

    if ($Path) { return $Path }
    if ($PSScriptRoot) { return (Join-Path $PSScriptRoot 'backup.profiles.json') }
    return (Join-Path (Get-Location).Path 'backup.profiles.json')
}

function Read-BackupProfileFile {
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Arquivo de perfis não encontrado: $Path. Copie backup.profiles.example.json para backup.profiles.json e edite os caminhos."
    }

    $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    if (-not $raw -or -not $raw.Trim()) {
        throw "Arquivo de perfis vazio: $Path"
    }

    try {
        return ($raw | ConvertFrom-Json)
    }
    catch {
        throw "Arquivo de perfis inválido ($Path): $($_.Exception.Message)"
    }
}

function Get-BackupProfileNames {
    param([Parameter(Mandatory)][string]$Path)

    $data = Read-BackupProfileFile -Path $Path
    return @($data.PSObject.Properties | ForEach-Object { $_.Name } | Sort-Object)
}

function Get-BackupProfile {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name
    )

    $data = Read-BackupProfileFile -Path $Path
    $property = $data.PSObject.Properties[$Name]
    if ($null -eq $property) {
        $available = @(Get-BackupProfileNames -Path $Path)
        $hint = 'O arquivo não tem perfis.'
        if ($available.Count -gt 0) { $hint = 'Perfis disponíveis: ' + ($available -join ', ') }
        throw "Perfil '$Name' não encontrado em $Path. $hint"
    }

    return $property.Value
}

function Get-ProfileValue {
    param(
        $Profile,
        [Parameter(Mandatory)][string]$Name,
        $Default
    )

    if ($null -eq $Profile) { return $Default }

    $property = $Profile.PSObject.Properties[$Name]
    if ($null -eq $property -or $null -eq $property.Value) { return $Default }

    return $property.Value
}

function Get-EffectiveValue {
    param(
        $Settings,
        [Parameter(Mandatory)][string]$Key,
        [bool]$Bound = $false,
        $Value
    )

    if (-not $Bound -and $null -ne $Settings) {
        return (Get-ProfileValue -Profile $Settings -Name $Key -Default $Value)
    }

    return $Value
}

function Invoke-ElevatedBackup {
    param([string[]]$Arguments = @())

    $scriptPath = $PSCommandPath
    if (-not $scriptPath) {
        throw 'Não foi possível determinar o caminho do script para elevar.'
    }

    $list = New-Object System.Collections.Generic.List[string]
    foreach ($item in @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $scriptPath)) {
        $list.Add((ConvertTo-QuotedArgument -Value $item))
    }
    foreach ($item in @($Arguments)) {
        $list.Add((ConvertTo-QuotedArgument -Value $item))
    }

    Write-Host 'Solicitando privilégios de administrador...'
    try {
        $process = Start-Process -FilePath 'powershell.exe' -ArgumentList ($list -join ' ') -Verb RunAs -Wait -PassThru
    }
    catch {
        throw "Elevação recusada ou indisponível: $($_.Exception.Message)"
    }

    return $process.ExitCode
}

function Invoke-BackupMain {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    $script:ExitCode = 0

    $profileSettings = $null
    if ($Profile) {
        $profileFile = Resolve-ProfilePath -Path $ConfigPath
        $profileSettings = Get-BackupProfile -Path $profileFile -Name $Profile
    }

    $sourcePath = [string](Get-EffectiveValue -Settings $profileSettings -Key 'source' `
            -Bound (Test-ParameterBound -Name 'Source') -Value $Source)
    $destinationPath = [string](Get-EffectiveValue -Settings $profileSettings -Key 'destination' `
            -Bound (Test-ParameterBound -Name 'Destination') -Value $Destination)
    $remote = [string](Get-EffectiveValue -Settings $profileSettings -Key 'rcloneRemote' `
            -Bound (Test-ParameterBound -Name 'RcloneRemote') -Value $RcloneRemote)
    $logValue = [string](Get-EffectiveValue -Settings $profileSettings -Key 'logPath' `
            -Bound (Test-ParameterBound -Name 'LogPath') -Value $LogPath)

    $excludeDirsList = @((Get-EffectiveValue -Settings $profileSettings -Key 'excludeDirs' `
                -Bound (Test-ParameterBound -Name 'ExcludeDirs') -Value @($ExcludeDirs)) | Where-Object { $_ })
    $excludeFilesList = @((Get-EffectiveValue -Settings $profileSettings -Key 'excludeFiles' `
                -Bound (Test-ParameterBound -Name 'ExcludeFiles') -Value @($ExcludeFiles)) | Where-Object { $_ })
    $includeFilesList = @((Get-EffectiveValue -Settings $profileSettings -Key 'includeFiles' `
                -Bound (Test-ParameterBound -Name 'IncludeFiles') -Value @($IncludeFiles)) | Where-Object { $_ })

    $cloudOnlyMode = [bool](Get-EffectiveValue -Settings $profileSettings -Key 'cloudOnly' `
            -Bound (Test-ParameterBound -Name 'CloudOnly') -Value $CloudOnly.IsPresent)
    $mirrorMode = [bool](Get-EffectiveValue -Settings $profileSettings -Key 'mirror' `
            -Bound (Test-ParameterBound -Name 'Mirror') -Value $Mirror.IsPresent)
    $snapshotMode = [bool](Get-EffectiveValue -Settings $profileSettings -Key 'snapshot' `
            -Bound (Test-ParameterBound -Name 'Snapshot') -Value $Snapshot.IsPresent)
    $backupModeOn = [bool](Get-EffectiveValue -Settings $profileSettings -Key 'backupMode' `
            -Bound (Test-ParameterBound -Name 'BackupMode') -Value $BackupMode.IsPresent)
    $notifyOn = [bool](Get-EffectiveValue -Settings $profileSettings -Key 'notify' `
            -Bound (Test-ParameterBound -Name 'Notify') -Value $Notify.IsPresent)
    $verifyOn = [bool](Get-EffectiveValue -Settings $profileSettings -Key 'verify' `
            -Bound (Test-ParameterBound -Name 'Verify') -Value $Verify.IsPresent)

    $keepSnapshotsValue = [int](Get-EffectiveValue -Settings $profileSettings -Key 'keepSnapshots' `
            -Bound (Test-ParameterBound -Name 'KeepSnapshots') -Value $KeepSnapshots)
    $snapshotKeepDaysValue = [int](Get-EffectiveValue -Settings $profileSettings -Key 'snapshotKeepDays' `
            -Bound (Test-ParameterBound -Name 'SnapshotKeepDays') -Value $SnapshotKeepDays)
    $minFreeSpaceValue = [int](Get-EffectiveValue -Settings $profileSettings -Key 'minFreeSpaceGB' `
            -Bound (Test-ParameterBound -Name 'MinFreeSpaceGB') -Value $MinFreeSpaceGB)

    $taskNameValue = [string](Get-EffectiveValue -Settings $profileSettings -Key 'taskName' `
            -Bound (Test-ParameterBound -Name 'TaskName') -Value $TaskName)
    $taskTime = [string](Get-EffectiveValue -Settings $profileSettings -Key 'taskTime' `
            -Bound (Test-ParameterBound -Name 'TaskTime') -Value $TaskTime)
    $taskDaysValue = @((Get-EffectiveValue -Settings $profileSettings -Key 'taskDays' `
                -Bound (Test-ParameterBound -Name 'TaskDays') -Value @($TaskDays)) | Where-Object { $_ })
    $taskEveryHoursValue = [int](Get-EffectiveValue -Settings $profileSettings -Key 'taskEveryHours' `
            -Bound (Test-ParameterBound -Name 'TaskEveryHours') -Value $TaskEveryHours)

    $isDryRun = $ListOnly.IsPresent -or $WhatIfPreference

    if ($ListProfiles) {
        $profileFile = Resolve-ProfilePath -Path $ConfigPath
        $names = @(Get-BackupProfileNames -Path $profileFile)
        Write-Host "Perfis em ${profileFile}:"
        if ($names.Count -eq 0) {
            Write-Host '  (nenhum perfil definido)'
        }
        foreach ($name in $names) {
            $description = [string](Get-ProfileValue -Profile (Get-BackupProfile -Path $profileFile -Name $name) -Name 'description' -Default '')
            if ($description) {
                Write-Host ("  {0,-15} {1}" -f $name, $description)
            }
            else {
                Write-Host "  $name"
            }
        }
        return
    }

    if ($ListSnapshots) {
        $destinationFull = ConvertTo-NormalizedPath -Path $destinationPath
        $snapshots = @(Get-SnapshotDirectories -Destination $destinationFull)
        Write-Host "Snapshots em ${destinationFull}:"
        if ($snapshots.Count -eq 0) {
            Write-Host '  (nenhum)'
        }
        foreach ($snapshot in $snapshots) {
            $size = Get-DirectorySizeBytes -Path $snapshot.FullName
            Write-Host ("  {0}  {1,8:N2} GB" -f $snapshot.Name, ($size / 1GB))
        }
        return
    }

    if ($Custom) {
        Write-Host 'Backup personalizado (Enter aceita o valor padrão)'
        $answer = Read-ValueOrEmpty "Origem [$sourcePath]: "
        if ($answer) { $sourcePath = $answer }

        $answer = Read-ValueOrEmpty "Destino [$destinationPath]: "
        if ($answer) { $destinationPath = $answer }

        if ($RegisterTask) {
            $taskTime = Read-TaskTime -Default $taskTime

            $taskDaysValue = @(Read-TaskDays -Default $taskDaysValue)
            $taskEveryHoursValue = Read-TaskEveryHours -Default $taskEveryHoursValue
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
            $taskTime = Read-TaskTime -Default $taskTime

            $taskDaysValue = @(Read-TaskDays -Default $taskDaysValue)
            $taskEveryHoursValue = Read-TaskEveryHours -Default $taskEveryHoursValue
        }
    }

    $sourceFull = ConvertTo-NormalizedPath -Path $sourcePath

    $destinationFull = ''
    if (-not $cloudOnlyMode) {
        $destinationFull = ConvertTo-NormalizedPath -Path $destinationPath
    }

    if ($RestoreCustom -and -not $RestoreSnapshot) {
        if ($cloudOnlyMode) {
            throw 'A restauração de snapshots exige um destino local (-Destination).'
        }

        Write-Host 'Restauração de snapshot'
        $snapshots = @(Get-SnapshotDirectories -Destination $destinationFull)
        if ($snapshots.Count -eq 0) {
            throw "Nenhum snapshot encontrado em $destinationFull."
        }

        Write-Host ("Snapshots disponíveis ({0}):" -f $snapshots.Count)
        foreach ($snapshot in $snapshots) { Write-Host "  $($snapshot.Name)" }

        $answer = Read-ValueOrEmpty "Snapshot (Enter = $($snapshots[0].Name)): "
        if ($answer) { $RestoreSnapshot = $answer } else { $RestoreSnapshot = $snapshots[0].Name }

        $defaultTarget = $sourceFull + '_restaurado'
        $answer = Read-ValueOrEmpty "Restaurar em [$defaultTarget]: "
        if ($answer) { $RestoreTarget = $answer } else { $RestoreTarget = $defaultTarget }
    }

    if ($RestoreSnapshot) {
        if ($cloudOnlyMode) {
            throw 'A restauração de snapshots exige um destino local (-Destination).'
        }

        $snapshotPath = Get-RestoreSourcePath -Destination $destinationFull -Name $RestoreSnapshot
        $snapshotName = Split-Path -Leaf $snapshotPath

        $targetPath = $RestoreTarget
        if (-not $targetPath) { $targetPath = $sourceFull + '_restaurado' }
        $targetFull = ConvertTo-NormalizedPath -Path $targetPath
        Assert-RestoreTarget -SnapshotPath $snapshotPath -TargetPath $targetFull -BackupDestination $destinationFull

        $restoreMirror = [string]::Equals($targetFull, $sourceFull, [System.StringComparison]::OrdinalIgnoreCase)
        if ($restoreMirror -and -not $Force -and -not $isDryRun) {
            $question = "Restaurar '$snapshotName' sobre a origem '$sourceFull'? Arquivos criados depois do snapshot serão removidos"
            if (-not (Read-Confirmation -Question $question)) {
                Write-Host 'Restauração cancelada.'
                return
            }
        }

        Write-Host "Snapshot : $snapshotPath"
        Write-Host "Destino  : $targetFull"
        if ($restoreMirror) {
            Write-Host 'Modo     : restauração exata (/MIR)'
        }
        else {
            Write-Host 'Modo     : cópia para pasta separada (/E)'
        }
        if ($isDryRun) { Write-Host 'Simulação: sim (nada será copiado)' }

        if (-not $isDryRun -and -not (Test-Path -LiteralPath $targetFull -PathType Container)) {
            New-Item -ItemType Directory -Path $targetFull -Force | Out-Null
        }

        $restoreLog = ''
        if ($logValue -and -not $isDryRun) {
            $logDirectory = Split-Path -Parent $logValue
            if ($logDirectory -and -not (Test-Path -LiteralPath $logDirectory -PathType Container)) {
                New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null
            }
            Rotate-BackupLog -LogPath $logValue -MaxSizeMB $MaxLogSizeMB -Keep $KeepRotatedLogs
            $restoreLog = $logValue
        }

        if (-not (Get-Command -Name robocopy -ErrorAction SilentlyContinue)) {
            throw 'robocopy não encontrado no PATH.'
        }

        $restoreExit = Invoke-BackupRestore -SnapshotPath $snapshotPath -TargetPath $targetFull `
            -MirrorTarget:$restoreMirror -DryRun:$isDryRun -LogPath $restoreLog

        if ($restoreExit -ge 8) {
            Write-Host ("ERRO: robocopy retornou o código {0} durante a restauração." -f $restoreExit) -ForegroundColor Red
            Set-BackupExitCode -Code $restoreExit
        }
        else {
            Write-Host ("Restauração concluída: {0} -> {1}" -f $snapshotName, $targetFull)
        }

        if ($notifyOn -and -not $isDryRun) {
            Send-BackupNotification -Title 'Restauração concluída' -Message "$snapshotName -> $targetFull" | Out-Null
        }

        return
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

    if (-not $cloudOnlyMode) {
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
        if ($backupModeOn) { $taskArguments += '-BackupMode' }
        if ($snapshotMode) { $taskArguments += @('-Snapshot', '-KeepSnapshots', "$keepSnapshotsValue") }
        if ($snapshotKeepDaysValue -gt 0) { $taskArguments += @('-SnapshotKeepDays', "$snapshotKeepDaysValue") }
        if ($notifyOn) { $taskArguments += '-Notify' }
        if ($verifyOn) { $taskArguments += '-Verify' }
        if ($minFreeSpaceValue -ne 1) { $taskArguments += @('-MinFreeSpaceGB', "$minFreeSpaceValue") }
        if ($logValue) { $taskArguments += @('-LogPath', $logValue) }
        if ($remote) {
            $taskArguments += @('-RcloneRemote', $remote)
            if ($cloudOnlyMode) { $taskArguments += '-CloudOnly' }
        }

        $scheduleArguments = @(Get-TaskScheduleArgumentList -Time $taskTime -Days $taskDaysValue -EveryHours $taskEveryHoursValue)
        $scheduleDescription = Get-TaskScheduleDescription -Time $taskTime -Days $taskDaysValue -EveryHours $taskEveryHoursValue

        $registerArguments = @('-RegisterTask') + $taskArguments
        if ($taskNameValue -ne 'Backup de Documentos') { $registerArguments += @('-TaskName', $taskNameValue) }
        $registerArguments += @('-TaskTime', $taskTime)
        if ($taskDaysValue.Count -gt 0) { $registerArguments += @('-TaskDays', ($taskDaysValue -join ',')) }
        if ($taskEveryHoursValue -gt 0) { $registerArguments += @('-TaskEveryHours', "$taskEveryHoursValue") }

        if ($backupModeOn -and -not $isDryRun -and -not (Test-IsElevated)) {
            Write-Host 'A tarefa usa -BackupMode (/ZB): registrando com elevação (UAC)...'
            try {
                $registerExit = Invoke-ElevatedBackup -Arguments $registerArguments
            }
            catch {
                Write-Host "ERRO: $($_.Exception.Message)" -ForegroundColor Red
                Set-BackupExitCode -Code 1
                return
            }

            Set-BackupExitCode -Code $registerExit
            return
        }

        Install-BackupTask -TaskName $taskNameValue -Description $scheduleDescription `
            -ScheduleArguments $scheduleArguments -ScriptPath $PSCommandPath -Arguments $taskArguments `
            -HighestPrivileges:$backupModeOn
        return
    }

    if ($RunAsAdmin) {
        if (Test-IsElevated) {
            Write-Host 'Executando já com privilégios elevados.'
        }
        else {
            $forwardArguments = @('-Source', $sourceFull)
            if (-not $cloudOnlyMode) { $forwardArguments += @('-Destination', $destinationFull) }
            if ($mirrorMode) { $forwardArguments += '-Mirror' }
            if ($backupModeOn) { $forwardArguments += '-BackupMode' }
            if ($snapshotMode) { $forwardArguments += @('-Snapshot', '-KeepSnapshots', "$keepSnapshotsValue") }
            if ($snapshotKeepDaysValue -gt 0) { $forwardArguments += @('-SnapshotKeepDays', "$snapshotKeepDaysValue") }
            if ($notifyOn) { $forwardArguments += '-Notify' }
            if ($verifyOn) { $forwardArguments += '-Verify' }
            if ($remote) { $forwardArguments += @('-RcloneRemote', $remote) }
            if ($cloudOnlyMode) { $forwardArguments += '-CloudOnly' }
            $forwardArguments += @('-MinFreeSpaceGB', "$minFreeSpaceValue")
            if ($logValue) { $forwardArguments += @('-LogPath', $logValue) }

            try {
                $childExit = Invoke-ElevatedBackup -Arguments $forwardArguments
            }
            catch {
                Write-Host "ERRO: $($_.Exception.Message)" -ForegroundColor Red
                Set-BackupExitCode -Code 1
                return
            }

            Set-BackupExitCode -Code $childExit
            return
        }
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
                $requiredBytes = [int64]$minFreeSpaceValue * 1GB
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
        if ($logValue) {
            $logDirectory = Split-Path -Parent $logValue
            if (-not $logDirectory) { $logDirectory = '.' }

            if ($isDryRun) {
                if (Test-Path -LiteralPath $logDirectory -PathType Container) {
                    $logForWrite = $logValue
                }
            }
            else {
                if (-not (Test-Path -LiteralPath $logDirectory -PathType Container)) {
                    New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null
                }
                Rotate-BackupLog -LogPath $logValue -MaxSizeMB $MaxLogSizeMB -Keep $KeepRotatedLogs
                $logForWrite = $logValue
            }
        }

        $excludeFilesEffective = @(Get-EffectiveExcludeFiles -ExcludeFiles $excludeFilesList)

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
        if ($verifyOn) { Write-Host 'Verificação: sim (conferência ao final)' }
        if ($logForWrite) { Write-Host "Log     : $logForWrite" }
        Write-Host ''

        if (-not $cloudOnlyMode) {
            if (-not (Get-Command -Name robocopy -ErrorAction SilentlyContinue)) {
                throw 'robocopy não encontrado no PATH. Este script exige Windows com robocopy disponível.'
            }

            $robocopyArguments = Get-RobocopyArgumentList -Source $sourceFull -Destination $copyTarget `
                -Mirror:$mirrorMode -DryRun:$isDryRun -BackupMode:$backupModeOn `
                -ExcludeDirs $excludeDirsList -ExcludeFiles $excludeFilesEffective -IncludeFiles $includeFilesList `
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

            if ($verifyOn -and -not $isDryRun -and $robocopyExit -lt 8) {
                $verifyArguments = Get-RobocopyArgumentList -Source $sourceFull -Destination $copyTarget `
                    -Mirror:$mirrorMode -DryRun -BackupMode:$backupModeOn `
                    -ExcludeDirs $excludeDirsList -ExcludeFiles $excludeFilesEffective -IncludeFiles $includeFilesList

                & robocopy @verifyArguments | Out-Null
                $verifyExit = $LASTEXITCODE

                if ($verifyExit -ne 0) {
                    Write-Host ("AVISO: verificação local encontrou pendências (robocopy código {0})." -f $verifyExit) -ForegroundColor Yellow
                    Set-BackupExitCode -Code 17
                }
                else {
                    Write-Host 'Verificação local: origem e destino em sincronia.'
                }
            }

            if ($snapshotDirectory -and -not $isDryRun -and $robocopyExit -lt 8) {
                Remove-OldBackupSnapshots -Destination $destinationFull -Keep $keepSnapshotsValue -KeepDays $snapshotKeepDaysValue
            }
        }

        if ($remote) {
            if (-not (Get-Command -Name rclone -ErrorAction SilentlyContinue)) {
                Write-Host 'ERRO: rclone não encontrado no PATH. Instale o rclone antes de usar backup na nuvem.' -ForegroundColor Red
                Set-BackupExitCode -Code 1
            }
            else {
                $backupDir = ''
                if ($snapshotMode) {
                    $backupDir = Get-RcloneBackupDir -Remote $remote
                    if (-not $backupDir) {
                        Write-Warning 'Versoes na nuvem ignoradas: -RcloneRemote aponta para a raiz do remote. Use um caminho, por exemplo gdrive:Backup/Documents.'
                    }
                }

                $rcloneArguments = Get-RcloneArgumentList -Source $sourceFull -Remote $remote `
                    -Mirror:$mirrorMode -DryRun:$isDryRun `
                    -ExcludeDirs $excludeDirsList -ExcludeFiles $excludeFilesEffective -IncludeFiles $includeFilesList `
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

                if ($verifyOn -and -not $isDryRun -and $rcloneExit -eq 0) {
                    $checkArguments = Get-RcloneCheckArgumentList -Source $sourceFull -Remote $remote `
                        -ExcludeDirs $excludeDirsList -ExcludeFiles $excludeFilesEffective -IncludeFiles $includeFilesList

                    & rclone @checkArguments
                    $checkExit = $LASTEXITCODE

                    if ($checkExit -ne 0) {
                        Write-Host ("AVISO: verificação na nuvem encontrou diferenças (rclone código {0})." -f $checkExit) -ForegroundColor Yellow
                        Set-BackupExitCode -Code 17
                    }
                    else {
                        Write-Host 'Verificação na nuvem: origem e remote em sincronia.'
                    }
                }
            }
        }

        if ($notifyOn -and -not $isDryRun) {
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
