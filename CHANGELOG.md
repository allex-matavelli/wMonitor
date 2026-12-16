# Changelog

Formato baseado em [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/); versões seguem [SemVer](https://semver.org/lang/pt-BR/).

## [1.1.0] - 2026-12-16

### Adicionado
- Bateria, em notebooks (Windows e Ubuntu): linha `BAT` e anel `Bat.` com o percentual, em cores de farol invertido (vermelho até 15 %, amarelo até 30 %).
- Efeito de carga com o carregador ligado: brilho correndo na barra e, no modo compacto, o interior do anel enchendo até a altura da carga.
- Balão com o tempo estimado até carregar ou até acabar, a potência em watts, a carga em Wh e a saúde da bateria (quando o equipamento informa).
- "Mostrar > Bateria" no menu e o gancho de teste `MW_MOCK_BATTERY`.

### Melhorado
- Claude: quando o login do Claude Code atinge o prazo máximo e é encerrado, o widget diz "login venceu (prazo máximo) — rode: claude auth login" em vez de "sem login".

## [1.0.0] - 2026-12-02

Primeira versão pública.

### Windows (PowerShell + WPF)
- CPU, RAM, discos fixos e memória do WSL.
- Farol de uso de Copilot, GPT (Codex), Claude Code, Antigravity e OpenRouter, com limites e renovação.
- Antigravity com limites separados para modelos do Google e de terceiros.
- Menu `•••`: fonte e largura ajustáveis, escolha do que mostrar, sempre no topo, iniciar com o Windows.
- Modo compacto em anéis (horizontal ou vertical), com detalhes ao passar o mouse e duplo clique para alternar.
- Instalador por usuário, sem administrador, com entrada em Configurações > Aplicativos.
- Renovação automática de login vencido do Claude Code e do Antigravity pela própria ferramenta.
- Posição fora da tela (monitor desconectado) volta ao canto.

### Ubuntu (Python + GTK 3)
- Mesmas funções da versão Windows, exceto o WSL.
- Copilot lido do Copilot CLI, inclusive com o token no chaveiro do sistema.
- Modo compacto funciona sem `python3-gi-cairo`, com anéis inteiros na cor do farol.

[1.1.0]: https://github.com/allex-matavelli/wMonitor/releases/tag/v1.1.0
[1.0.0]: https://github.com/allex-matavelli/wMonitor/releases/tag/v1.0.0
