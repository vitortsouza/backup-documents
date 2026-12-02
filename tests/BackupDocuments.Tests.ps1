<#
    Testes de unidade para BackupDocuments.ps1.

    Pester 3.4/4.x (sintaxe posicional "Should Be").
    Executar: Invoke-Pester -Script .\tests\BackupDocuments.Tests.ps1
#>

$scriptPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'BackupDocuments.ps1'
if (-not (Test-Path -LiteralPath $scriptPath)) {
    throw "Script não encontrado: $scriptPath"
}
. $scriptPath

Describe 'ConvertTo-NormalizedPath' {
    It 'remove a barra final de uma pasta comum' {
        ConvertTo-NormalizedPath -Path 'C:\Windows\' | Should Be 'C:\Windows'
    }

    It 'preserva a raiz da unidade' {
        ConvertTo-NormalizedPath -Path 'C:\' | Should Be 'C:\'
    }

    It 'aceita barra invertida duplicada' {
        ConvertTo-NormalizedPath -Path 'C:\Windows\\' | Should Be 'C:\Windows'
    }
}

Describe 'Test-PathInside' {
    It 'detecta subpasta' {
        Test-PathInside -Parent 'C:\a' -Child 'C:\a\b' | Should Be $true
    }

    It 'detecta caminho idêntico ignorando maiúsculas' {
        Test-PathInside -Parent 'C:\a' -Child 'c:\A' | Should Be $true
    }

    It 'nao confunde prefixo parcial' {
        Test-PathInside -Parent 'C:\a' -Child 'C:\ab' | Should Be $false
    }

    It 'detecta filho direto da raiz' {
        Test-PathInside -Parent 'C:\' -Child 'C:\Windows' | Should Be $true
    }
}

Describe 'Get-EffectiveExcludeFiles' {
    It 'inclui os padroes de lixo seguros por padrao' {
        $list = @(Get-EffectiveExcludeFiles)
        ($list -contains '~$*') | Should Be $true
        ($list -contains '*.tmp') | Should Be $true
        ($list -contains 'Thumbs.db') | Should Be $true
        ($list -contains 'desktop.ini') | Should Be $true
    }

    It 'soma os padroes informados sem duplicar' {
        $list = @(Get-EffectiveExcludeFiles -ExcludeFiles @('*.bak', 'Thumbs.db', '', $null))
        ($list -contains '*.bak') | Should Be $true
        @($list | Where-Object { $_ -eq 'Thumbs.db' }).Count | Should Be 1
        @($list | Where-Object { -not $_ }).Count | Should Be 0
    }

    It 'entrega os padroes ao robocopy via /XF' {
        $argumentList = Get-RobocopyArgumentList -Source 'C:\src' -Destination 'D:\dst' `
            -ExcludeFiles (Get-EffectiveExcludeFiles)
        $index = [array]::IndexOf($argumentList, '/XF')
        ($index -ge 0) | Should Be $true
        ($argumentList -contains 'Thumbs.db') | Should Be $true
        ($argumentList -contains 'desktop.ini') | Should Be $true
    }
}

Describe 'Get-RobocopyStatusDetail' {
    It 'descreve codigo zero' {
        Get-RobocopyStatusDetail -ExitCode 0 | Should Be 'sem alterações'
    }

    It 'descreve codigo um' {
        Get-RobocopyStatusDetail -ExitCode 1 | Should Be 'arquivos copiados'
    }

    It 'descreve falha de copia' {
        Get-RobocopyStatusDetail -ExitCode 10 | Should Match 'falhas na cópia'
    }

    It 'descreve erro fatal' {
        Get-RobocopyStatusDetail -ExitCode 16 | Should Match 'erro fatal'
    }
}

Describe 'Get-RobocopyArgumentList' {
    It 'usa /E /XO e /Z por padrao' {
        $argumentList = Get-RobocopyArgumentList -Source 'C:\src' -Destination 'D:\dst'
        ($argumentList -contains '/E') | Should Be $true
        ($argumentList -contains '/XO') | Should Be $true
        ($argumentList -contains '/Z') | Should Be $true
        ($argumentList -contains '/ZB') | Should Be $false
        ($argumentList -contains '/MIR') | Should Be $false
    }

    It 'usa /ZB apenas com -BackupMode' {
        $argumentList = Get-RobocopyArgumentList -Source 'C:\src' -Destination 'D:\dst' -BackupMode
        ($argumentList -contains '/ZB') | Should Be $true
        ($argumentList -contains '/Z') | Should Be $false
    }

    It 'usa /MIR quando espelhando' {
        $argumentList = Get-RobocopyArgumentList -Source 'C:\src' -Destination 'D:\dst' -Mirror
        ($argumentList -contains '/MIR') | Should Be $true
        ($argumentList -contains '/E') | Should Be $false
    }

    It 'adiciona /L na simulacao e /LOG+ no log' {
        $argumentList = Get-RobocopyArgumentList -Source 'C:\src' -Destination 'D:\dst' -DryRun -LogPath 'C:\tmp\b.log'
        ($argumentList -contains '/L') | Should Be $true
        ($argumentList -contains '/LOG+:C:\tmp\b.log') | Should Be $true
        ($argumentList -contains '/TEE') | Should Be $true
    }

    It 'passa filtros para /XD, /XF e /IF' {
        $argumentList = Get-RobocopyArgumentList -Source 'C:\src' -Destination 'D:\dst' `
            -ExcludeDirs 'Temp' -ExcludeFiles '*.tmp' -IncludeFiles '*.pdf'
        ($argumentList -contains '/XD') | Should Be $true
        ($argumentList -contains '/XF') | Should Be $true
        ($argumentList -contains '/IF') | Should Be $true
        ($argumentList -contains '*.pdf') | Should Be $true
        ($argumentList -contains 'Temp') | Should Be $true
    }

    It 'ignora filtros vazios' {
        $argumentList = Get-RobocopyArgumentList -Source 'C:\src' -Destination 'D:\dst' -ExcludeDirs @('', $null)
        ($argumentList -contains '/XD') | Should Be $false
    }
}

Describe 'Get-RcloneArgumentList' {
    It 'usa copy com --update por padrao' {
        $argumentList = Get-RcloneArgumentList -Source 'C:\src' -Remote 'gdrive:Backup'
        $argumentList[0] | Should Be 'copy'
        ($argumentList -contains '--update') | Should Be $true
        ($argumentList -contains '--fast-list') | Should Be $true
        ($argumentList -contains '--create-empty-src-dirs') | Should Be $true
    }

    It 'usa sync e remove --update no espelhamento' {
        $argumentList = Get-RcloneArgumentList -Source 'C:\src' -Remote 'gdrive:Backup' -Mirror
        $argumentList[0] | Should Be 'sync'
        ($argumentList -contains '--update') | Should Be $false
    }

    It 'traduz pastas excluidas para --exclude <pasta>/**' {
        $argumentList = Get-RcloneArgumentList -Source 'C:\src' -Remote 'gdrive:Backup' -ExcludeDirs 'Temp'
        ($argumentList -contains 'Temp/**') | Should Be $true
    }

    It 'inclui --backup-dir quando informado' {
        $argumentList = Get-RcloneArgumentList -Source 'C:\src' -Remote 'gdrive:Backup' -BackupDir 'gdrive:Backup/_versoes/2026-12-02'
        ($argumentList -contains '--backup-dir') | Should Be $true
        ($argumentList -contains 'gdrive:Backup/_versoes/2026-12-02') | Should Be $true
    }

    It 'inclui --dry-run na simulacao' {
        $argumentList = Get-RcloneArgumentList -Source 'C:\src' -Remote 'gdrive:Backup' -DryRun
        ($argumentList -contains '--dry-run') | Should Be $true
    }
}

Describe 'Get-RcloneBackupDir' {
    It 'usa um diretorio irmao do destino' {
        Get-RcloneBackupDir -Remote 'gdrive:Backup/Documents' -Date '2026-12-02' | Should Be 'gdrive:Backup/Documents_versoes/2026-12-02'
    }

    It 'ignora barra final' {
        Get-RcloneBackupDir -Remote 'gdrive:Backup/Documents/' -Date '2026-12-02' | Should Be 'gdrive:Backup/Documents_versoes/2026-12-02'
    }

    It 'funciona com backend local' {
        Get-RcloneBackupDir -Remote ':local:C:/backup/docs' -Date '2026-12-02' | Should Be ':local:C:/backup/docs_versoes/2026-12-02'
    }

    It 'devolve vazio para a raiz do remote' {
        Get-RcloneBackupDir -Remote 'gdrive:' -Date '2026-12-02' | Should Be ''
    }
}

Describe 'Get-SnapshotName' {
    It 'usa o formato aaaa-MM-dd_HHmmss' {
        Get-SnapshotName -Date (Get-Date '2026-12-02 08:15:30') | Should Be '2026-12-02_081530'
    }

    It 'nao casa com pastas comuns' {
        'MinhaPasta' | Should Not Match '^\d{4}-\d{2}-\d{2}_\d{6}$'
        (Get-SnapshotName) | Should Match '^\d{4}-\d{2}-\d{2}_\d{6}$'
    }
}

Describe 'Remove-OldBackupSnapshots' {
    It 'mantem os N mais recentes e preserva pastas que nao sao snapshot' {
        $dest = Join-Path $TestDrive 'dest-snapshots'
        New-Item -ItemType Directory -Path $dest -Force | Out-Null
        foreach ($name in @('2026-01-01_000000', '2026-01-02_000000', '2026-01-03_000000')) {
            New-Item -ItemType Directory -Path (Join-Path $dest $name) -Force | Out-Null
        }
        New-Item -ItemType Directory -Path (Join-Path $dest 'outra-pasta') -Force | Out-Null

        Remove-OldBackupSnapshots -Destination $dest -Keep 2

        (Test-Path -LiteralPath (Join-Path $dest '2026-01-01_000000')) | Should Be $false
        (Test-Path -LiteralPath (Join-Path $dest '2026-01-02_000000')) | Should Be $true
        (Test-Path -LiteralPath (Join-Path $dest '2026-01-03_000000')) | Should Be $true
        (Test-Path -LiteralPath (Join-Path $dest 'outra-pasta')) | Should Be $true
    }
}

Describe 'Rotate-BackupLog' {
    It 'rotaciona acima do limite e mantem apenas um .bak' {
        $log = Join-Path $TestDrive 'rotate.log'
        [System.IO.File]::WriteAllBytes($log, (New-Object byte[] 1200000))

        Rotate-BackupLog -LogPath $log -MaxSizeMB 1 -Keep 2

        (Test-Path -LiteralPath $log) | Should Be $false
        @(Get-ChildItem -LiteralPath $TestDrive -Filter 'rotate.log.*.bak').Count | Should Be 1
    }

    It 'nao toca em log abaixo do limite' {
        $log = Join-Path $TestDrive 'small.log'
        Set-Content -LiteralPath $log -Value 'linha'

        Rotate-BackupLog -LogPath $log -MaxSizeMB 1

        (Test-Path -LiteralPath $log) | Should Be $true
    }
}

Describe 'ConvertTo-PatternList' {
    It 'separa por virgula, remove espacos e itens vazios' {
        $list = @(ConvertTo-PatternList -Text ' *.tmp , ~$* ,, *.bak ')
        $list.Count | Should Be 3
        ($list -contains '*.tmp') | Should Be $true
        ($list -contains '*.bak') | Should Be $true
    }

    It 'devolve lista vazia para texto vazio' {
        @(ConvertTo-PatternList -Text '').Count | Should Be 0
    }
}

Describe 'ConvertTo-TaskTime' {
    It 'mantem horario valido' {
        ConvertTo-TaskTime -Text '20:00' | Should Be '20:00'
    }

    It 'normaliza hora sem zero a esquerda' {
        ConvertTo-TaskTime -Text '7:30' | Should Be '07:30'
    }

    It 'remove espacos' {
        ConvertTo-TaskTime -Text '  06:15  ' | Should Be '06:15'
    }

    It 'rejeita horario invalido' {
        ConvertTo-TaskTime -Text '25:00' | Should Be ''
        ConvertTo-TaskTime -Text '20:75' | Should Be ''
        ConvertTo-TaskTime -Text 'abc' | Should Be ''
        ConvertTo-TaskTime -Text '' | Should Be ''
    }
}

Describe 'ConvertTo-TaskDays' {
    It 'traduz nomes em portugues para o schtasks' {
        $days = @(ConvertTo-TaskDays -Days @('seg', 'qua', 'sex'))
        ($days -join ',') | Should Be 'MON,WED,FRI'
    }

    It 'aceita nomes completos e ingleses' {
        $days = @(ConvertTo-TaskDays -Days @('segunda-feira', 'sunday'))
        ($days -join ',') | Should Be 'MON,SUN'
    }

    It 'separa lista em uma string e remove duplicados' {
        $days = @(ConvertTo-TaskDays -Days @('seg,ter,seg'))
        ($days -join ',') | Should Be 'MON,TUE'
    }

    It 'devolve vazio sem dias' {
        @(ConvertTo-TaskDays -Days @()).Count | Should Be 0
    }

    It 'recusa dia invalido' {
        { ConvertTo-TaskDays -Days @('feriado') } | Should Throw
    }
}

Describe 'Get-TaskScheduleArgumentList' {
    It 'usa DAILY por padrao' {
        $argumentList = @(Get-TaskScheduleArgumentList -Time '20:00')
        ($argumentList -contains 'DAILY') | Should Be $true
        ($argumentList -contains '/ST') | Should Be $true
        ($argumentList -contains '20:00') | Should Be $true
    }

    It 'usa WEEKLY com os dias' {
        $argumentList = @(Get-TaskScheduleArgumentList -Time '07:30' -Days @('seg', 'qua'))
        ($argumentList -contains 'WEEKLY') | Should Be $true
        ($argumentList -contains 'MON,WED') | Should Be $true
    }

    It 'usa HOURLY com intervalo' {
        $argumentList = @(Get-TaskScheduleArgumentList -Time '08:00' -EveryHours 4)
        ($argumentList -contains 'HOURLY') | Should Be $true
        ($argumentList -contains '/MO') | Should Be $true
        ($argumentList -contains '4') | Should Be $true
    }
}

Describe 'Get-BackupTaskCreateArguments' {
    It 'nao eleva a tarefa por padrao' {
        $argumentList = Get-BackupTaskCreateArguments -TaskName 'Backup' `
            -ScheduleArguments @('/SC', 'DAILY') -ScriptPath 'C:\b\BackupDocuments.ps1'
        ($argumentList -contains '/RL') | Should Be $false
        ($argumentList -contains 'HIGHEST') | Should Be $false
        ($argumentList -contains '/F') | Should Be $true
    }

    It 'usa /RL HIGHEST quando pedido' {
        $argumentList = Get-BackupTaskCreateArguments -TaskName 'Backup' `
            -ScheduleArguments @('/SC', 'DAILY') -ScriptPath 'C:\b\BackupDocuments.ps1' `
            -Arguments @('-Source', 'C:\Docs', '-BackupMode') -HighestPrivileges
        $index = [array]::IndexOf($argumentList, '/RL')
        ($index -ge 0) | Should Be $true
        $argumentList[$index + 1] | Should Be 'HIGHEST'
        (($argumentList -join ' ') -match '-BackupMode') | Should Be $true
    }
}

Describe 'Get-TaskScheduleDescription' {
    It 'descreve tarefa diaria' {
        Get-TaskScheduleDescription -Time '20:00' | Should Match 'todos os dias'
    }

    It 'descreve tarefa semanal' {
        Get-TaskScheduleDescription -Time '07:30' -Days @('seg', 'qua') | Should Match 'MON, WED'
    }

    It 'descreve tarefa por hora' {
        Get-TaskScheduleDescription -Time '08:00' -EveryHours 4 | Should Match 'a cada 4 hora'
    }
}

Describe 'Perfis de backup' {
    It 'lista os nomes do arquivo' {
        $path = Join-Path $TestDrive 'profiles.json'
        Set-Content -LiteralPath $path -Encoding UTF8 -Value '{"trabalho": {"source": "C:\\a"}, "pessoal": {"source": "C:\\b"}}'

        $names = @(Get-BackupProfileNames -Path $path)

        $names.Count | Should Be 2
        ($names -contains 'trabalho') | Should Be $true
    }

    It 'devolve o valor do perfil com padrao de reserva' {
        $path = Join-Path $TestDrive 'profiles2.json'
        Set-Content -LiteralPath $path -Encoding UTF8 -Value '{"trabalho": {"source": "C:\\a", "keepSnapshots": 3}}'

        $profile = Get-BackupProfile -Path $path -Name 'trabalho'

        Get-ProfileValue -Profile $profile -Name 'source' -Default '' | Should Be 'C:\a'
        Get-ProfileValue -Profile $profile -Name 'keepSnapshots' -Default 0 | Should Be 3
        Get-ProfileValue -Profile $profile -Name 'naoExiste' -Default 'x' | Should Be 'x'
    }

    It 'falha com mensagem clara para perfil inexistente' {
        $path = Join-Path $TestDrive 'profiles3.json'
        Set-Content -LiteralPath $path -Encoding UTF8 -Value '{"trabalho": {"source": "C:\\a"}}'

        { Get-BackupProfile -Path $path -Name 'outro' } | Should Throw
    }

    It 'prioriza o parametro informado na linha de comando' {
        $profile = [pscustomobject]@{ source = 'do-perfil' }

        Get-EffectiveValue -Settings $profile -Key 'source' -Bound $true -Value 'da-linha' | Should Be 'da-linha'
        Get-EffectiveValue -Settings $profile -Key 'source' -Bound $false -Value 'da-linha' | Should Be 'do-perfil'
    }
}

Describe 'Get-RestoreSourcePath' {
    It 'usa o snapshot mais recente com latest' {
        $dest = Join-Path $TestDrive 'restore-dest'
        New-Item -ItemType Directory -Path (Join-Path $dest '2026-01-01_010101') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $dest '2026-02-02_020202') -Force | Out-Null

        (Split-Path -Leaf (Get-RestoreSourcePath -Destination $dest -Name 'latest')) | Should Be '2026-02-02_020202'
    }

    It 'aceita nome exato' {
        $dest = Join-Path $TestDrive 'restore-dest-2'
        New-Item -ItemType Directory -Path (Join-Path $dest '2026-01-01_010101') -Force | Out-Null

        (Split-Path -Leaf (Get-RestoreSourcePath -Destination $dest -Name '2026-01-01_010101')) | Should Be '2026-01-01_010101'
    }

    It 'falha quando o snapshot pedido nao existe' {
        $dest = Join-Path $TestDrive 'restore-dest-3'
        New-Item -ItemType Directory -Path (Join-Path $dest '2026-01-01_010101') -Force | Out-Null

        { Get-RestoreSourcePath -Destination $dest -Name '2026-05-05_050505' } | Should Throw
    }

    It 'falha quando nao ha snapshots' {
        $dest = Join-Path $TestDrive 'restore-vazio'
        New-Item -ItemType Directory -Path $dest -Force | Out-Null

        { Get-RestoreSourcePath -Destination $dest -Name 'latest' } | Should Throw
    }
}

Describe 'Remove-OldBackupSnapshots por idade' {
    It 'remove snapshots mais antigos que N dias' {
        $dest = Join-Path $TestDrive 'dias'
        New-Item -ItemType Directory -Path (Join-Path $dest '2000-01-01_000000') -Force | Out-Null
        $current = Get-SnapshotName
        New-Item -ItemType Directory -Path (Join-Path $dest $current) -Force | Out-Null

        Remove-OldBackupSnapshots -Destination $dest -Keep 10 -KeepDays 5

        (Test-Path -LiteralPath (Join-Path $dest '2000-01-01_000000')) | Should Be $false
        (Test-Path -LiteralPath (Join-Path $dest $current)) | Should Be $true
    }
}

Describe 'Assert-RestoreTarget' {
    It 'aceita destino separado do snapshot' {
        { Assert-RestoreTarget -SnapshotPath 'C:\Backup\Documents\2026-12-01_200000' -TargetPath 'D:\Restaurado' } | Should Not Throw
    }

    It 'recusa destino dentro do snapshot' {
        { Assert-RestoreTarget -SnapshotPath 'C:\Backup\Documents\2026-12-01_200000' -TargetPath 'C:\Backup\Documents\2026-12-01_200000\Restaurado' } | Should Throw
    }

    It 'recusa destino igual ao snapshot' {
        { Assert-RestoreTarget -SnapshotPath 'C:\Backup\s' -TargetPath 'c:\BACKUP\S' } | Should Throw
    }

    It 'recusa snapshot dentro do destino' {
        { Assert-RestoreTarget -SnapshotPath 'D:\Restaurado\2026-12-01_200000' -TargetPath 'D:\Restaurado' } | Should Throw
    }

    It 'recusa destino dentro da pasta de snapshots' {
        { Assert-RestoreTarget -SnapshotPath 'C:\Backup\Documents\2026-12-01_200000' `
                -TargetPath 'C:\Backup\Documents\restaurado' -BackupDestination 'C:\Backup\Documents' } | Should Throw
    }

    It 'aceita destino fora da pasta de snapshots' {
        { Assert-RestoreTarget -SnapshotPath 'C:\Backup\Documents\2026-12-01_200000' `
                -TargetPath 'C:\Backup2\restaurado' -BackupDestination 'C:\Backup\Documents' } | Should Not Throw
    }
}

Describe 'Get-RcloneCheckArgumentList' {
    It 'usa check com --one-way' {
        $argumentList = Get-RcloneCheckArgumentList -Source 'C:\src' -Remote 'gdrive:Backup'
        $argumentList[0] | Should Be 'check'
        ($argumentList -contains '--one-way') | Should Be $true
    }

    It 'aplica os mesmos filtros da copia' {
        $argumentList = Get-RcloneCheckArgumentList -Source 'C:\src' -Remote 'gdrive:Backup' -ExcludeDirs 'Temp' -IncludeFiles '*.pdf'
        ($argumentList -contains 'Temp/**') | Should Be $true
        ($argumentList -contains '*.pdf') | Should Be $true
    }
}

Describe 'ConvertTo-QuotedArgument' {
    It 'mantem argumento simples' {
        ConvertTo-QuotedArgument -Value '-Snapshot' | Should Be '-Snapshot'
    }

    It 'aspas quando ha espacos' {
        ConvertTo-QuotedArgument -Value 'C:\Minha Pasta\Docs' | Should Be '"C:\Minha Pasta\Docs"'
    }
}

Describe 'New-BackupMutexName' {
    It 'gera nome valido e sem caracteres especiais' {
        $name = New-BackupMutexName -Key 'C:\Backup\Documents'
        $name | Should Match '^Local\\BackupDocuments_'
        $name | Should Not Match ':'
    }

    It 'nao passa de 260 caracteres' {
        $name = New-BackupMutexName -Key ('x' * 400)
        $name.Length -lt 200 | Should Be $true
    }
}
