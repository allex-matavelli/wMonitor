# wMonitor

[English](README.md) | **Português**

Widget de mesa para **Windows** e **Ubuntu**, sempre no topo, que mostra o uso da máquina (e a bateria, em notebooks) e quanto ainda resta das cotas das ferramentas de IA: **GitHub Copilot, ChatGPT/Codex, Claude Code, Antigravity e OpenRouter**. Cada conta tem um farol (verde, amarelo, vermelho) e a hora da próxima renovação.

<p align="center">
  <img src="docs/img/completo.png" alt="Visão completa do widget" width="300">
</p>

Trabalha com uma tela só? O **modo compacto** troca a janela por uma fileira de anéis. Passe o mouse num anel para ver os detalhes:

<p align="center">
  <img src="docs/img/compacto.png" alt="Modo compacto" width="420"><br>
  <img src="docs/img/balao.png" alt="Detalhes ao passar o mouse" width="230">
</p>

Em notebook a bateria aparece também. Carregando, um brilho corre pela barra e o anel enche por trás do número; passe o mouse para ver quanto falta para carregar (ou, fora da tomada, quanto ainda dura):

<p align="center">
  <img src="docs/img/bateria.png" alt="Detalhes da bateria ao passar o mouse" width="210">
</p>

> As imagens usam dados fictícios.

## Conteúdo

- [Começar](#começar)
- [O que aparece](#o-que-aparece)
- [Problemas comuns](#problemas-comuns)
- [Privacidade e segurança](#privacidade-e-segurança)
- [Uso avançado](#uso-avançado)
- [Desenvolvimento](#desenvolvimento)
- [Licença](#licença)

## Começar

### Windows 10 / 11

1. Baixe `MonitorWidget-Windows-<versão>.zip` em [Releases](https://github.com/allex-matavelli/wMonitor/releases).
2. Extraia o zip inteiro para qualquer pasta (não rode de dentro do zip).
3. Dê dois cliques em `instalar.cmd` e responda se o widget deve iniciar com o Windows.

Não precisa de administrador nem de nada instalado: usa o PowerShell que já vem no Windows (ou o PowerShell 7, se houver). Instala só para o seu usuário e aparece em *Configurações > Aplicativos*.

### Ubuntu (com área de trabalho)

1. Baixe `MonitorWidget-Ubuntu-<versão>.zip` em [Releases](https://github.com/allex-matavelli/wMonitor/releases) e extraia.
2. Na pasta extraída:

```bash
sudo apt install python3-gi python3-gi-cairo gir1.2-gtk-3.0
bash instalar.sh
```

Para o Antigravity, instale também o `libsecret-tools`.

### Primeiros passos

- O widget abre no canto superior esquerdo. **Arraste** para onde quiser; a posição fica salva.
- **`•••`** no rodapé (ou botão direito em qualquer ponto) abre o menu: modo compacto, fonte e largura, **Mostrar** (o que aparece), sempre no topo, iniciar com o sistema, fechar.
- **O Copilot vem desligado**: ligue em `•••` > *Mostrar* > *Copilot*.
- **Duplo clique** alterna entre o modo compacto e a visão completa.
- Contas em que você não está logado simplesmente não aparecem.

Para atualizar, instale a versão nova por cima da antiga. As configurações são mantidas.

## O que aparece

| Item | Detalhe | Login lido de |
|---|---|---|
| CPU, RAM | uso atual, a cada 2 s | — |
| Bateria | só em notebook: carga, efeito de carregamento, tempo estimado até carregar ou até acabar, potência em watts, carga em Wh e saúde, quando informada. Cores invertidas: vermelho até 15 %, amarelo até 30 % | — |
| Discos | espaço usado em cada disco fixo (Windows) ou montado (Ubuntu) | — |
| WSL | memória da VM do WSL, só quando ele está rodando (Windows) | — |
| Copilot | cota premium do mês, chat e completions, data de renovação | app GitHub Copilot ou git (Windows); Copilot CLI, `gh` ou git (Ubuntu) |
| GPT (Codex) | janelas de 5 h e semanal do seu plano ChatGPT | login do Codex |
| Claude | uso oficial de 5 h e da semana | login do Claude Code |
| Antigravity | dois limites separados: modelos do Google, e modelos de terceiros (Claude/GPT) com janelas de 5 h e semanal | login do Antigravity CLI (`agy`) |
| OpenRouter | limite de gasto da chave, gasto de hoje / da semana / do mês, cota diária de modelos gratuitos | variável `OPENROUTER_API_KEY` |

Farol: verde abaixo de 60 %, amarelo a partir de 60 %, vermelho a partir de 85 % (ajustável).

Os detalhes de cada conta estão nos guias que vão no zip: [Windows](windows/LEIAME.txt) · [Ubuntu](ubuntu/LEIAME.txt).

## Problemas comuns

| Problema | O que fazer |
|---|---|
| O widget não aparece | Se a posição salva ficou num monitor desconectado, ele volta sozinho para o canto superior esquerdo. Se ele foi fechado, abra de novo: Menu Iniciar > *Monitor Widget* (Windows) ou `python3 ~/.local/share/monitor-widget/monitor_widget.py &` (Ubuntu). |
| Uma conta não aparece | Você não está logado nessa ferramenta neste computador, ou ela está desmarcada em *Mostrar*. Faça login na própria ferramenta (Codex, Claude Code, `agy`, Copilot) e use *Atualizar contas agora* no menu. |
| O Copilot mostra a conta errada | Windows: ele usa o login do app GitHub Copilot; troque para `"source": "git"` no `config.json` para usar o login do GitHub guardado pelo git. Ubuntu: faça login no Copilot CLI com a conta certa (`copilot`, depois `/login`). |
| Ubuntu: "o token do chaveiro não pôde ser lido" | Instale `gir1.2-secret-1` e confira se o chaveiro *Login* está desbloqueado no app *Senhas e Chaves* (Seahorse). |
| Windows: a instalação falha falando em "política de execução" | A máquina só aceita scripts assinados (política AllSigned). Fale com a sua TI. |
| Aviso do antivírus | A versão Windows é PowerShell puro de propósito, porque executáveis não assinados costumam ser bloqueados. Se mesmo assim o antivírus reclamar, peça à TI para revisar os scripts. |
| Uma linha diz "sem resposta" | O serviço não respondeu; o widget tenta de novo em 30 segundos. |
| A bateria diz "calculando o tempo…" | A estimativa precisa de algumas leituras logo depois de ligar ou tirar da tomada; espere cerca de um minuto. |
| A bateria diz "Na tomada · sem carregar" abaixo de 100 % | O limite de carga do fabricante está ligado (ex.: modo conservação da Lenovo). É normal e protege a bateria. |

A última consulta fica salva para diagnóstico em `%APPDATA%\MonitorWidget\status.json` (Windows) ou `~/.config/monitor-widget/status.json` (Ubuntu).

## Privacidade e segurança

- Os tokens são lidos **só em memória** e enviados **só ao serviço que os emitiu**. Nada vai para terceiros e não há telemetria.
- O wMonitor nunca guarda senhas nem tokens. Quando um login vence, ele pede à própria ferramenta para renová-lo (`claude auth status`, `agy models`).
- Copilot, Codex, Claude e Antigravity são consultados por **endpoints internos, não documentados**, que podem mudar sem aviso. O OpenRouter usa a API pública.
- Este projeto **não é afiliado** a GitHub, OpenAI, Anthropic, Google nem OpenRouter. Confira os termos de uso de cada serviço.
- Em computador da empresa, confirme com a área de segurança antes de usar.

Mais em [SECURITY.md](SECURITY.md).

## Uso avançado

### Arquivo de configuração

`%APPDATA%\MonitorWidget\config.json` (Windows) ou `~/.config/monitor-widget/config.json` (Ubuntu). Ele é criado na primeira execução. A maioria das opções também está no menu `•••`. Depois de editar à mão, feche e abra o widget de novo.

| Chave | Padrão | Significado |
|---|---|---|
| `left`, `top` | `8`, `8` | Posição na tela |
| `topmost` | `true` | Sempre no topo |
| `opacity` | `0.93` | Opacidade da janela (Windows) |
| `yellowAt`, `redAt` | `60`, `85` | Limites do farol, em % |
| `aiRefreshSeconds` | `120` | Intervalo de consulta das contas (mínimo 30) |
| `fontScale` | `1.0` | Zoom de texto e elementos (0,8 a 2,0) |
| `width` | `236` | Largura do conteúdo em pixels (200 a 480) |
| `compact`, `compactVertical` | `false`, `false` | Modo compacto, e anéis em coluna em vez de linha |
| `show.<item>` | `true` | Mostra ou esconde `cpu`, `ram`, `battery`, `disk`, `wsl`, `copilot`, `gpt`, `claude`, `antigravity`, `openrouter`. Conta escondida nem é consultada |
| `copilot.enabled` | `false` | Liga o Copilot |
| `copilot.source` | `"app"` | Windows: `"app"` = login do app GitHub Copilot, `"git"` = login do GitHub guardado pelo git |
| `antigravity.enabled` | `true` | Desliga o Antigravity sem desmarcá-lo |
| `claude.blockTokenLimit` | `0` | Sem o uso oficial, teto de tokens por bloco de 5 h, para as transcrições locais terem farol |

### OpenRouter

Coloque a chave de API na variável de ambiente `OPENROUTER_API_KEY`. Windows: *Configurações > Sistema > Sobre > Configurações avançadas do sistema > Variáveis de Ambiente*. Ubuntu: exporte no `~/.profile`; o widget também procura no `~/.bashrc`, `~/.zshrc` e `~/.config/environment.d/*.conf`. O saldo de créditos da conta só aparece com chave de gerenciamento.

### Linha de comando

| | Windows | Ubuntu |
|---|---|---|
| Imprimir os dados coletados e sair | `widget.ps1 -Once` | `monitor_widget.py --once` |
| Salvar uma imagem após 10 s e sair | `widget.ps1 -Snapshot saida.png` | `monitor_widget.py --snapshot saida.png` |
| Instalação silenciosa | `instalar.cmd /S` | — |
| Desinstalar | *Configurações > Aplicativos*, ou `desinstalar.cmd` | menu: desmarque iniciar com o sistema, feche, depois `rm -rf ~/.local/share/monitor-widget ~/.config/monitor-widget` |

## Desenvolvimento

```
windows/    widget (WPF em PowerShell), coletores, instalador, guia do zip
ubuntu/     widget (Python + GTK 3), instalador, guia do zip
scripts/    build dos zips de distribuição, dados fictícios para testes
docs/img/   imagens do README
```

Rodar sem instalar:

```powershell
pwsh -NoProfile -File windows\widget.ps1
```

```bash
python3 ubuntu/monitor_widget.py
```

Ganchos de teste (variáveis de ambiente):

| Variável | Efeito |
|---|---|
| `MW_CFGDIR` | (Windows) usa outra pasta de configuração, sem mexer na sua |
| `XDG_CONFIG_HOME` | (Ubuntu) idem |
| `MW_MOCK_AI` | lê as contas de um JSON em vez de consultar os serviços, ex.: `scripts/exemplo-contas.json` |
| `MW_MOCK_BATTERY` | lê a bateria de um JSON, ex.: `scripts/exemplo-bateria.json` (carregando); `{"present": false}` simula um desktop |
| `MW_SNAP_TIP` | (Windows, com `-Snapshot`) salva também o balão de um anel, ex.: `ai:Antigravity` ou `battery` |
| `MW_SNAP_MENU` | (Ubuntu, com `--snapshot`) salva também o menu aberto |

Convenções de arquivos, garantidas pelo `.gitattributes` e conferidas pelo build:

- `windows/`: `.ps1` e `.txt` em UTF-8 **com BOM** e CRLF (o Windows PowerShell 5.1 precisa do BOM para ler acentos); `.cmd` em ASCII com CRLF.
- `ubuntu/`: UTF-8 sem BOM, LF.

### Publicar uma versão

1. Atualize a versão em `windows/instalar.ps1` (`$version`), `ubuntu/monitor_widget.py` (`VERSION`), nos cabeçalhos dos dois `LEIAME.txt` e dos dois scripts, e no [CHANGELOG.md](CHANGELOG.md).
2. Gere os zips em `dist/` (fora do git); o script confere se versões e codificações batem:
   ```powershell
   pwsh -File scripts\build.ps1
   ```
3. Crie a tag (`git tag v1.x.y`), envie, e crie uma Release no GitHub com os dois zips anexados.

Contribuições são bem-vindas: abra uma issue para discutir uma mudança, ou envie um pull request.

## Licença

[MIT](LICENSE) © Allex Matavelli
