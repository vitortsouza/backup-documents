# Backup de Documentos (Windows)

Script PowerShell para copiar a pasta de documentos do usuário para uma pasta de backup local usando `robocopy`.

## Requisitos

- Windows com PowerShell 5.1 ou superior.
- `robocopy` disponível (nativo do Windows).
- *(Opcional)* `rclone` instalado e com o remote `gdrive` configurado via `rclone config` para backup no Google Drive.

## Padrões

- Origem: `%USERPROFILE%\Documents`
- Destino: `C:\Backup\Documents`
- Pastas excluídas: `Imagens`, `Pictures`, `Videos`, `Music`, `Músicas`
- Log: `%TEMP%\BackupDocuments.log` (acrescentado a cada execução, com rotação automática acima de `5 MB`)

## Uso

### Windows

Duplo clique em `Run.bat` (execução direta) ou em `menu.bat` (menu interativo).

Ou execute pelo PowerShell:

```powershell
.\BackupDocuments.ps1
```

### Personalizando

```powershell
.\BackupDocuments.ps1 -Source "D:\Documentos" -Destination "E:\Backup\Documentos"
```

Somente listar o que seria copiado, sem copiar (aceita `-ListOnly` ou `-WhatIf`):

```powershell
.\BackupDocuments.ps1 -ListOnly
.\BackupDocuments.ps1 -WhatIf
```

Excluir outras pastas e arquivos:

```powershell
.\BackupDocuments.ps1 -ExcludeDirs "Temp", "Cache", "Node_Modules" -ExcludeFiles "*.tmp", "~$*"
```

Espelhar a origem no destino (remove arquivos extras do destino; use com cautela):

```powershell
.\BackupDocuments.ps1 -Mirror
```

Usar outro log:

```powershell
.\BackupDocuments.ps1 -LogPath "E:\Backup\backup.log"
```

Desativar o log:

```powershell
.\BackupDocuments.ps1 -LogPath ""
```

## Parâmetros

| Parâmetro | Padrão | Descrição |
|---|---|---|
| `-Source` | `$HOME\Documents` | Pasta de origem. |
| `-Destination` | `C:\Backup\Documents` | Pasta de destino. |
| `-ExcludeDirs` | `Imagens`, `Pictures`, `Videos`, `Music`, `Músicas` | Nomes de pastas ignoradas pelo `robocopy`. |
| `-ExcludeFiles` | vazio (`@()`) | Padrões ou nomes de arquivos ignorados pelo `robocopy` (`/XF`) e `rclone` (`--exclude`). |
| `-IncludeFiles` | vazio (`@()`) | Padrões de arquivos incluídos exclusivamente no `rclone` (`--include`). |
| `-LogPath` | `%TEMP%\BackupDocuments.log` | Arquivo de log. Use `""` para desativar. |
| `-MaxLogSizeMB` | `5` | Tamanho máximo do log em MB antes de rotacionar para `.bak`. Use `0` para desativar a rotação. |
| `-ListOnly` | desligado | Adiciona `/L` ao `robocopy` para apenas listar (também suporta `-WhatIf`). |
| `-Mirror` | desligado | Usa `/MIR` em vez de `/E /XO` para espelhar a origem e remover extras no destino. |
| `-Notify` | desligado | Exibe notificação toast ao concluir (requer o módulo `BurntToast`). |
| `-RcloneRemote` | vazio (`""`) | Destino remoto do `rclone` (ex.: `gdrive:Backup/Documents`). Envia apenas arquivos novos e alterados (`copy --update`). |
| `-CloudOnly` | desligado | Executa apenas o backup via `rclone`, pulando o `robocopy` local (padrão `gdrive:Backup/Documents`). |

## Flags do robocopy

- `/E`: inclui subpastas, inclusive vazias (modo padrão).
- `/MIR`: espelha a árvore de diretórios e remove arquivos extras no destino (quando `-Mirror` está ativo).
- `/Z`: permite retomar transferências interrompidas.
- `/R:2` e `/W:5`: limitam tentativas e espera entre elas.
- `/XO`: não sobrescreve arquivos mais novos no destino (modo padrão).
- `/XJ`: ignora junções e pontos de junção.
- `/XD`: exclui as pastas informadas.
- `/XF`: exclui os arquivos informados.
- `/L`: apenas lista, sem copiar.
- `/LOG+` e `/TEE`: gravam o log e também mostram a saída no console.

## Códigos de saída

O script considera sucesso os códigos `0` a `7` do `robocopy`. Códigos `8` ou maiores são tratados como erro e retornados ao chamador.

## Agendamento

No Agendador de Tarefas do Windows, use:

```text
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\caminho\para\BackupDocuments.ps1"
```

## Segurança

- O script não contém caminhos pessoais, tokens ou senhas.
- O destino não pode ser igual ou estar dentro da origem; isso evita cópia recursiva.
- Logs e arquivos temporários são ignorados pelo Git.
- Prefira um destino de backup fora do disco ou da pasta de origem.

## Observações

- O modo padrão copia arquivos novos ou alterados, mas não remove do destino arquivos que foram apagados da origem.
- O modo `-Mirror` (`/MIR`) exclui arquivos extras no destino e solicita confirmação quando usado com `-Confirm`.
- Execute o script diretamente (`.\BackupDocuments.ps1`) em vez de fazer *dot-sourcing* (`. .\BackupDocuments.ps1`), pois ele utiliza `exit` para retornar o código de saída ao `Run.bat` e ao Agendador de Tarefas.

## Estrutura

```text
.
├── BackupDocuments.ps1   # script principal
├── menu.bat              # menu interativo no Windows
├── Run.bat               # atalho para execução no Windows
├── README.md
└── .gitignore
```
