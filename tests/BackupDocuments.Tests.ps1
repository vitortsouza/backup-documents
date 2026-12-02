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
