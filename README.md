# Backup de Documentos (Windows)

Script PowerShell para copiar a pasta de documentos do usuário para um destino local e/ou para a nuvem com `robocopy` e `rclone`, com modo versionado, restauração de snapshots, perfis salvos, verificação pós-cópia, controle de espaço livre, log com rotação, notificação e agendamento diário, semanal ou por hora.

## Requisitos

- Windows com PowerShell 5.1 ou superior.
- `robocopy` disponível (nativo do Windows).
- *(Opcional)* `rclone` instalado e com o remote `gdrive` configurado via `rclone config` para backup no Google Drive.
- *(Opcional, apenas para os testes)* módulo `Pester` 3.4 ou superior.

## Padrões

- Origem: `%USERPROFILE%\Documents`
- Destino: `C:\Backup\Documents`
- Pastas excluídas: `Imagens`, `Pictures`, `Videos`, `Music`, `Músicas`
- Log: `%TEMP%\BackupDocuments.log` (acrescentado a cada execução)
- Rotação do log acima de `5 MB`, mantendo os `5` arquivos `.bak` mais recentes
- Espaço livre mínimo exigido no destino: `1 GB`

## Uso

### Windows

Duplo clique em `Run.bat` (execução direta) ou em `menu.bat` (menu interativo).

Ou execute pelo PowerShell:

```powershell
.\BackupDocuments.ps1
```

### Modos de operação

Cópia incremental (padrão), sem remover nada do destino:

```powershell
.\BackupDocuments.ps1
```

Somente listar o que seria copiado, sem copiar (aceita `-ListOnly` ou `-WhatIf`):

```powershell
.\BackupDocuments.ps1 -ListOnly
.\BackupDocuments.ps1 -WhatIf
```

Espelhar a origem no destino (remove arquivos extras do destino; use com cautela):

```powershell
.\BackupDocuments.ps1 -Mirror
```

Backup versionado: cada execução grava uma pasta datada (`yyyy-MM-dd_HHmmss`) e mantém apenas as mais recentes:

```powershell
.\BackupDocuments.ps1 -Snapshot -KeepSnapshots 5
```

Backup local **e** na nuvem (basta informar o destino remoto):

```powershell
.\BackupDocuments.ps1 -RcloneRemote "gdrive:Backup/Documents"
```

Somente nuvem, sem copiar localmente:

```powershell
.\BackupDocuments.ps1 -CloudOnly
```

Com versões também na nuvem, o script adiciona `--backup-dir
<remote>_versoes/aaaa-mm-dd` — um diretório **irmão** do destino, porque o rclone
recusa um `--backup-dir` dentro do próprio destino. As versões substituídas ficam
guardadas lá:

```powershell
.\BackupDocuments.ps1 -Snapshot -RcloneRemote "gdrive:Backup/Documents"
```

### Perfis

Caminhos e preferências podem ficar em `backup.profiles.json`, ao lado do
script (o arquivo é ignorado pelo Git). Comece pelo exemplo:

```powershell
Copy-Item .\backup.profiles.example.json .\backup.profiles.json
.\BackupDocuments.ps1 -ListProfiles
.\BackupDocuments.ps1 -Profile trabalho
.\BackupDocuments.ps1 -Profile trabalho -Source "D:\OutraPasta"   # a linha de comando vence
```

`-ConfigPath` aponta para outro arquivo. Chaves aceitas em cada perfil:
`source`, `destination`, `excludeDirs`, `excludeFiles`, `includeFiles`, `mirror`,
`snapshot`, `keepSnapshots`, `snapshotKeepDays`, `backupMode`, `notify`,
`verify`, `cloudOnly`, `rcloneRemote`, `minFreeSpaceGB`, `logPath`, `taskName`,
`taskTime`, `taskDays`, `taskEveryHours` e `description` (usada só na listagem).

### Verificação pós-cópia

```powershell
.\BackupDocuments.ps1 -Verify
.\BackupDocuments.ps1 -RcloneRemote "gdrive:Backup/Documents" -Verify
```

No destino local o script repete o `robocopy` em modo lista (`/L`): se ainda
houver algo a copiar, avisa e devolve o código `17`. Na nuvem executa
`rclone check --one-way` com os mesmos filtros.

### Restauração

```powershell
.\BackupDocuments.ps1 -ListSnapshots
.\BackupDocuments.ps1 -RestoreSnapshot latest
.\BackupDocuments.ps1 -RestoreSnapshot 2026-12-01_200000 -RestoreTarget "D:\Restaurado"
.\BackupDocuments.ps1 -RestoreSnapshot latest -Force -WhatIf
```

Sem `-RestoreTarget`, o conteúdo volta para `<origem>_restaurado` — uma cópia,
sem apagar nada. Se o destino for a própria origem, a restauração é exata
(`/MIR`): arquivos criados depois do snapshot são removidos e o script pede
confirmação (`-Force` pula a pergunta, `-WhatIf` apenas simula).

Antes de copiar, o destino da restauração é validado: ele não pode ser igual a
nem estar dentro do snapshot (cópia recursiva), o snapshot não pode estar
dentro do destino (o `/MIR` apagaria o próprio snapshot) e o destino não pode
ficar dentro da pasta de snapshots, para não misturar a restauração com o
backup.

### Execução elevada

`-BackupMode` (`/ZB`) exige o privilégio *Arquivos de Backup e Restauração*.
Com `-RunAsAdmin` o script pede elevação no UAC e devolve o código de saída do
processo elevado:

```powershell
.\BackupDocuments.ps1 -RunAsAdmin -BackupMode
```

Numa tarefa agendada a regra é a mesma, mas o `-RunAsAdmin` não é necessário:
com `-RegisterTask -BackupMode` o script pede elevação antes de criar a tarefa
e a registra com `/RL HIGHEST` (Executar com privilégios mais altos). Sem
`-BackupMode` a tarefa continua sendo criada como usuário comum, sem
`/RL HIGHEST` — assim o agendamento funciona mesmo em conta sem privilégios de
administrador.

### Filtros

```powershell
.\BackupDocuments.ps1 -ExcludeDirs "Temp", "Cache", "Node_Modules" -ExcludeFiles "*.tmp", "~$*"
.\BackupDocuments.ps1 -IncludeFiles "*.pdf", "*.docx"
```

`-IncludeFiles` vale nos dois destinos: usa `/IF` no `robocopy` e `--include` no `rclone`.

### Log

```powershell
.\BackupDocuments.ps1 -LogPath "E:\Backup\backup.log"
.\BackupDocuments.ps1 -LogPath ""                 # desativa o log
.\BackupDocuments.ps1 -MaxLogSizeMB 20 -KeepRotatedLogs 10
```

## Menu interativo

`menu.bat` apenas escolhe o modo e chama o script com `-File`; as perguntas do
modo personalizado são feitas pelo próprio PowerShell. Opções:

```text
[1] Backup padrao (local, incremental)
[2] Simular backup (-ListOnly)
[3] Backup personalizado (origem/destino/filtros)
[4] Espelhar pasta (-Mirror)
[5] Backup local + Google Drive
[6] Somente Google Drive (rclone - gdrive)
[7] Google Drive personalizado
[8] Backup versionado (-Snapshot)
[9] Backup com notificacao (-Notify)
[A] Abrir log padrao
[B] Agendar tarefa (pergunta origem, destino, horario e dias)
[P] Executar perfil salvo (backup.profiles.json)
[R] Restaurar snapshot
[0] Sair
```

## Agendamento

O script registra a tarefa diária sozinho. Com `-Custom` ele **pergunta origem,
destino e horário** (Enter aceita o valor exibido entre colchetes):

```powershell
.\BackupDocuments.ps1 -RegisterTask -Custom
.\BackupDocuments.ps1 -RegisterTask -Custom -Notify
.\BackupDocuments.ps1 -RegisterTask -CloudCustom     # origem, destino rclone e horário
```

Sem prompts, para uso em scripts ou no Agendador, informe os valores direto:

```powershell
.\BackupDocuments.ps1 -RegisterTask -Source "D:\Docs" -Destination "E:\Backup" -TaskTime "07:30"
.\BackupDocuments.ps1 -RegisterTask -TaskTime "07:30" -TaskName "Backup diário" -Notify
```

O horário aceita `7:30` e é gravado como `07:30`; valores inválidos são recusados
até você informar um horário no formato HH:mm.

Também dá para escolher dias da semana ou repetir por hora:

```powershell
.\BackupDocuments.ps1 -RegisterTask -TaskTime "07:30" -TaskDays seg,qua,sex
.\BackupDocuments.ps1 -RegisterTask -TaskEveryHours 4 -TaskTime "08:00"
```

Com `-Custom`, depois de origem/destino/horário o script pergunta os dias
(`seg,qua,sex`; Enter = todos os dias) e o intervalo em horas (Enter = nenhum).
`-TaskEveryHours` tem prioridade sobre `-TaskDays`. Os dias aceitam `seg`,
`ter`, `qua`, `qui`, `sex`, `sab`, `dom`, os nomes completos em português e as
abreviações em inglês (`mon`, `tue`, ...); o `schtasks` recebe `MON,WED,...`.
Use `-WhatIf` junto de `-RegisterTask` para ver o comando completo sem criar
a tarefa (nem pedir elevação).

O comando registrado é `powershell.exe -NoProfile -ExecutionPolicy Bypass -File
"<caminho>\BackupDocuments.ps1" <parâmetros>`. Use `-WhatIf` junto com
`-RegisterTask` para apenas ver o comando que seria registrado. Se o
`schtasks.exe` recusar a criação, registre manualmente no Agendador de Tarefas:

```text
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\caminho\para\BackupDocuments.ps1"
```

Para uso em tarefas agendadas com `Run.bat`, defina `BACKUP_NO_PAUSE=1` no
ambiente para o `pause` final não travar a execução.

## Parâmetros

| Parâmetro | Padrão | Descrição |
|---|---|---|
| `-Source` | `$HOME\Documents` | Pasta de origem (ou arquivo, com `-CloudOnly`). |
| `-Destination` | `C:\Backup\Documents` | Pasta de destino local. |
| `-ExcludeDirs` | `Imagens`, `Pictures`, `Videos`, `Music`, `Músicas` | Nomes de pastas ignoradas (`/XD` e `--exclude`). |
| `-ExcludeFiles` | vazio (`@()`) | Padrões de arquivos ignorados (`/XF` e `--exclude`). Nos dois motores também são excluídos, por padrão, `~$*`, `*.tmp`, `Thumbs.db` e `desktop.ini` (arquivos temporários do Office, do sistema e afins), somados aos padrões informados. |
| `-IncludeFiles` | vazio (`@()`) | Padrões de arquivos incluídos (`/IF` e `--include`). |
| `-LogPath` | `%TEMP%\BackupDocuments.log` | Arquivo de log. Use `""` para desativar. |
| `-MaxLogSizeMB` | `5` | Tamanho máximo do log antes de rotacionar. Use `0` para desativar. |
| `-KeepRotatedLogs` | `5` | Quantidade de logs `.bak` mantidos. Use `0` para nunca apagar. |
| `-KeepSnapshots` | `7` | Quantidade de pastas de snapshot mantidas em `-Snapshot`. |
| `-SnapshotKeepDays` | `0` | Remove snapshots mais antigos que N dias (`0` desativa). |
| `-MinFreeSpaceGB` | `1` | Espaço livre mínimo exigido no destino antes de copiar. |
| `-ListOnly` | desligado | Adiciona `/L` ao `robocopy` e `--dry-run` ao `rclone` (também aceita `-WhatIf`). |
| `-Mirror` | desligado | `/MIR` no `robocopy` e `sync` no `rclone`. Remove extras no destino. |
| `-Snapshot` | desligado | Grava uma pasta datada por execução; na nuvem usa `--backup-dir`. |
| `-BackupMode` | desligado | Troca `/Z` por `/ZB` para copiar arquivos abertos. Exige privilégio de backup (conta administrativa); sem ele o robocopy falha com código 16. Com `-RegisterTask`, a tarefa é criada elevada e com `/RL HIGHEST`. |
| `-Notify` | desligado | Notifica ao final (BurntToast, `msg.exe` ou console). |
| `-RcloneRemote` | vazio | Destino remoto do `rclone` (ex.: `gdrive:Backup/Documents`). Sem `-CloudOnly`, o backup local também é feito. |
| `-CloudOnly` | desligado | Executa apenas o `rclone` (padrão `gdrive:Backup/Documents`). |
| `-Custom` | desligado | Pergunta origem, destino e filtros antes de executar. |
| `-CloudCustom` | desligado | Pergunta origem, destino remoto e filtros e usa apenas `rclone`. |
| `-Verify` | desligado | Confere origem e destino ao final; diferenças devolvem `17`. |
| `-RunAsAdmin` | desligado | Reexecuta elevado via UAC e propaga o código de saída. Desnecessário com `-RegisterTask`. |
| `-Profile` | vazio | Carrega configuração do arquivo de perfis. |
| `-ConfigPath` | `backup.profiles.json` | Arquivo de perfis (ao lado do script). |
| `-ListProfiles` | desligado | Lista os perfis e encerra. |
| `-ListSnapshots` | desligado | Lista os snapshots do destino (nome e tamanho) e encerra. |
| `-RestoreSnapshot` | vazio | Restaura o snapshot informado (nome da pasta ou `latest`). |
| `-RestoreTarget` | `<origem>_restaurado` | Pasta de destino da restauração. |
| `-RestoreCustom` | desligado | Pergunta snapshot e destino antes de restaurar (usado pelo menu). |
| `-Force` | desligado | Não pede confirmação ao restaurar sobre a própria origem. |
| `-RegisterTask` | desligado | Registra a tarefa (diária, semanal ou por hora) e encerra sem copiar. Com `-Custom`/`-CloudCustom`, pergunta origem, destino, horário, dias e intervalo. |
| `-TaskName` | `Backup de Documentos` | Nome da tarefa no Agendador. |
| `-TaskTime` | `20:00` | Horário da tarefa, no formato `HH:mm` (`7:30` é normalizado para `07:30`). |
| `-TaskDays` | vazio | Dias da semana da tarefa (`seg,qua,sex`); vazio = todos os dias. |
| `-TaskEveryHours` | `0` | Repete a cada N horas (1 a 23); tem prioridade sobre `-TaskDays`. |

## Flags usadas

### robocopy

- `/E`: inclui subpastas, inclusive vazias (modo padrão).
- `/MIR`: espelha a árvore e remove arquivos extras no destino (`-Mirror`).
- `/Z`: permite retomar transferências interrompidas (padrão).
- `/ZB`: modo reiniciável com queda para o modo de backup, usado apenas com `-BackupMode`; copia arquivos abertos (Word, Outlook), mas exige o privilégio *Arquivos de Backup e Restauração* — sem ele o robocopy aborta com código 16.
- `/R:2` e `/W:5`: limitam tentativas e espera entre elas.
- `/XO`: não sobrescreve arquivos mais novos no destino (modo padrão).
- `/XJ`: ignora junções e pontos de junção.
- `/XD`, `/XF`: excluem pastas e arquivos (o `/XF` recebe também `~$*`, `*.tmp`, `Thumbs.db` e `desktop.ini`).
- `/IF`: inclui apenas os padrões informados em `-IncludeFiles`.
- `/L`: apenas lista, sem copiar.
- `/LOG+` e `/TEE`: gravam o log e também mostram a saída no console.

### rclone

- `copy` (padrão) ou `sync` (`-Mirror`).
- `--update` não sobrescreve arquivos mais novos no destino (modo `copy`).
- `--fast-list`, `--create-empty-src-dirs`, `--retries 3`, `--transfers 4`.
- `--exclude` / `--include` para os filtros.
- `--backup-dir` no modo `-Snapshot` (em `<remote>_versoes/aaaa-mm-dd`; não funciona quando `-RcloneRemote` é a raiz do remote, sem caminho).

## Notificações

Com `-Notify`, o script tenta, nesta ordem: módulo `BurntToast`, `msg.exe` e
saída no console. A mensagem informa quais destinos foram usados (local,
snapshot e/ou nuvem) e o título muda para "Backup com erros" quando alguma
etapa falha. Uma falha de notificação nunca derruba o backup.

## Concorrência

Uma trava nomeada (mutex) impede que duas execuções usem o mesmo destino ao
mesmo tempo — por exemplo, tarefa agendada e duplo clique simultâneos. A segunda
execução apenas avisa e termina sem copiar.

## Códigos de saída

| Código | Significado |
|---|---|
| `0` | Sucesso. |
| `1` | Falha do `rclone`, espaço livre insuficiente, elevação recusada ou erro interno (origem/destino inválidos, `rclone` ausente). |
| `8` a `15` | Código devolvido pelo `robocopy` (falhas na cópia). |
| `17` | Verificação pós-cópia (`-Verify`) encontrou diferenças. |

Quando as etapas local e nuvem rodam juntas, o script retorna o maior código
obtido, então uma falha parcial nunca é reportada como sucesso.

## Testes

Os testes de unidade usam Pester (sintaxe posicional, compatível com Pester
3.4/4.x):

```powershell
Invoke-Pester -Script .\tests\BackupDocuments.Tests.ps1
```

O script pode ser carregado com *dot-sourcing* (`. .\BackupDocuments.ps1`)
porque a execução só acontece quando ele é chamado diretamente — é assim que os
testes acessam as funções.

Os testes de integração executam o script de verdade em pastas temporárias
(cópia incremental, filtros, espelho, snapshots, retenção por dias, verificação,
restauração, perfis, nuvem com `:local:` e propagação do código de saída do
`robocopy`):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Integration.ps1
```

Nada é criado fora da pasta temporária e a tarefa agendada é exercitada apenas
com `-WhatIf`. Os cenários de nuvem são pulados quando o `rclone` não está
instalado.

## Segurança

- O script não contém caminhos pessoais, tokens ou senhas.
- O destino não pode ser igual a, estar dentro de, nem conter a origem; isso
  evita cópia recursiva e evita que `/MIR` apague a origem.
- Na restauração o destino também não pode coincidir com o snapshot nem
  conter o snapshot: a validação roda antes de qualquer cópia.
- Logs e arquivos temporários são ignorados pelo Git.
- Prefira um destino de backup fora do disco ou da pasta de origem.

## Observações

- O modo padrão copia arquivos novos ou alterados, mas não remove do destino
  arquivos que foram apagados da origem.
- O modo `-Mirror` (`/MIR`, e `sync` no `rclone`) exclui arquivos extras no
  destino e pede confirmação quando usado com `-Confirm`.
- Por padrão o backup é sincronização, não versionamento: um arquivo corrompido
  na origem sobrescreve a cópia boa. Use `-Snapshot` para manter versões.
- `-Snapshot` substitui a cópia incremental pelo snapshot datado (não faz as
  duas coisas na mesma execução).
- `-BackupMode` (`/ZB`) só funciona com o privilégio *Arquivos de Backup e
  Restauração*; em conta comum o robocopy retorna 16 sem copiar nada. Por isso o
  padrão continua sendo `/Z`; use `-RunAsAdmin` para elevar na execução direta ou
  `-RegisterTask -BackupMode` para agendar com `/RL HIGHEST`.
- Os padrões de lixo (`~$*`, `*.tmp`, `Thumbs.db`, `desktop.ini`) valem nos
  dois motores desde a mesma versão; se algum `.tmp` for importante, renomeie-o
  ou copie-o à parte.
- `-RestoreSnapshot` sobre a própria origem é destrutivo por definição (o destino
  fica igual ao snapshot). Rode com `-WhatIf` antes e prefira uma pasta separada
  quando quiser recuperar apenas alguns arquivos.
- Execute o script diretamente (`.\\BackupDocuments.ps1`) em vez de fazer
  *dot-sourcing* quando quiser que o código de saída seja propagado ao `Run.bat`
  e ao Agendador de Tarefas.

## Estrutura

```text
.
├── BackupDocuments.ps1             # script principal
├── backup.profiles.example.json    # exemplo de perfis (-Profile)
├── menu.bat                        # menu interativo no Windows
├── Run.bat                         # atalho para execução no Windows
├── tests/
│   ├── BackupDocuments.Tests.ps1   # testes de unidade (Pester)
│   └── Integration.ps1             # testes de integração
├── README.md
└── .gitignore
```
