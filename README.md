# wMonitor

**English** | [Português](README.pt-BR.md)

A small always-on-top desktop widget for **Windows** and **Ubuntu** that shows your machine's load (and battery, on laptops) and how much is left of your AI tool quotas: **GitHub Copilot, ChatGPT/Codex, Claude Code, Antigravity and OpenRouter**. Each account gets a traffic light (green, yellow, red) and the time of its next reset.

<p align="center">
  <img src="docs/img/completo.png" alt="Full view of the widget" width="300">
</p>

Working on a single screen? **Compact mode** turns the window into a row of rings. Hover a ring to see its details:

<p align="center">
  <img src="docs/img/compacto.png" alt="Compact mode" width="420"><br>
  <img src="docs/img/balao.png" alt="Details on hover" width="230">
</p>

On a laptop the battery shows up too. While charging, a glow runs along the bar and the ring fills up behind the number; hover it for the time left to full (or, unplugged, until empty):

<p align="center">
  <img src="docs/img/bateria.png" alt="Battery details on hover" width="210">
</p>

> Screenshots use made-up data. The widget interface and the guides bundled in the downloads (`LEIAME.txt`) are in Portuguese.

## Contents

- [Quick start](#quick-start)
- [What it shows](#what-it-shows)
- [Troubleshooting](#troubleshooting)
- [Privacy and security](#privacy-and-security)
- [Advanced use](#advanced-use)
- [Development](#development)
- [License](#license)

## Quick start

### Windows 10 / 11

1. Download `MonitorWidget-Windows-<version>.zip` from [Releases](https://github.com/allex-matavelli/wMonitor/releases).
2. Extract the whole zip to any folder (do not run it from inside the zip).
3. Double-click `instalar.cmd` and answer whether it should start with Windows.

No admin rights and nothing else to install: it runs on the PowerShell that ships with Windows (or PowerShell 7, if present). It installs for your user only and shows up in *Settings > Apps*.

### Ubuntu (desktop)

1. Download `MonitorWidget-Ubuntu-<version>.zip` from [Releases](https://github.com/allex-matavelli/wMonitor/releases) and extract it.
2. In the extracted folder:

```bash
sudo apt install python3-gi python3-gi-cairo gir1.2-gtk-3.0
bash instalar.sh
```

For Antigravity, also install `libsecret-tools`.

### First steps

- The widget opens in the top-left corner. **Drag** it anywhere; the position is saved.
- **`•••`** at the bottom (or right-click anywhere) opens the menu: compact mode, font and width, **Mostrar** (what to show), always on top, start with the system, close.
- **Copilot is off by default**: turn it on at `•••` > *Mostrar* > *Copilot*.
- **Double-click** switches between compact and full view.
- Accounts you are not logged in to simply do not appear.

To update, install the new version over the old one. Your settings are kept.

## What it shows

| Item | Details | Login read from |
|---|---|---|
| CPU, RAM | current load, every 2 s | — |
| Battery | laptops only: charge, charging effect, estimated time to full or until empty, power in watts, energy in Wh, health when available. Colors are reversed: red up to 15 %, yellow up to 30 % | — |
| Disks | used space per fixed (Windows) or mounted (Ubuntu) disk | — |
| WSL | memory used by the WSL VM, only while it runs (Windows) | — |
| Copilot | monthly premium quota, chat and completions, reset date | Copilot app or git (Windows); Copilot CLI, `gh` or git (Ubuntu) |
| GPT (Codex) | 5-hour and weekly windows of your ChatGPT plan | Codex login |
| Claude | official 5-hour and weekly usage | Claude Code login |
| Antigravity | two separate limits: Google models, and third-party models (Claude/GPT) with 5-hour and weekly windows | Antigravity CLI (`agy`) login |
| OpenRouter | key spending limit, spend today / this week / this month, free-model daily quota | `OPENROUTER_API_KEY` variable |

Traffic light: green below 60 %, yellow from 60 %, red from 85 % (configurable).

Per-account details are in the bundled guides: [Windows](windows/LEIAME.txt) · [Ubuntu](ubuntu/LEIAME.txt) (Portuguese).

## Troubleshooting

| Problem | What to do |
|---|---|
| The widget does not appear | If its saved position is on a monitor that is no longer connected, it moves itself back to the top-left corner. If it was closed, open it again: Start menu > *Monitor Widget* (Windows) or `python3 ~/.local/share/monitor-widget/monitor_widget.py &` (Ubuntu). |
| An account does not appear | You are not logged in to that tool on this computer, or it is unchecked in *Mostrar*. Log in to the tool itself (Codex, Claude Code, `agy`, Copilot) and use *Atualizar contas agora* in the menu. |
| Copilot shows the wrong account | Windows: it uses the GitHub Copilot app login; set `"source": "git"` in `config.json` to use git's GitHub login instead. Ubuntu: log in to the Copilot CLI with the right account (`copilot`, then `/login`). |
| Ubuntu: "o token do chaveiro não pôde ser lido" | Install `gir1.2-secret-1` and check that the *Login* keyring is unlocked in *Passwords and Keys* (Seahorse). |
| Windows: install fails mentioning "execution policy" | The machine only accepts signed scripts (AllSigned policy). Talk to your IT team. |
| Antivirus warning | The Windows version is plain PowerShell on purpose, because unsigned executables are often blocked. If your antivirus still flags it, ask your IT team to review the scripts. |
| A row says "sem resposta" | The service did not answer; the widget retries in 30 seconds. |
| Battery says "calculando o tempo…" | The estimate needs a few readings right after plugging or unplugging; wait about a minute. |
| Battery says "Na tomada · sem carregar" below 100 % | The manufacturer's charge limit is on (e.g. Lenovo conservation mode). This is normal and protects the battery. |

The last query result is saved for diagnostics in `%APPDATA%\MonitorWidget\status.json` (Windows) or `~/.config/monitor-widget/status.json` (Ubuntu).

## Privacy and security

- Tokens are read **in memory only** and sent **only to the service that issued them**. Nothing goes to third parties and there is no telemetry.
- wMonitor never stores passwords or tokens. When a login expires, it asks the tool itself to refresh it (`claude auth status`, `agy models`).
- Copilot, Codex, Claude and Antigravity are read through **internal, undocumented endpoints** that can change without notice. OpenRouter uses its public API.
- This project is **not affiliated** with GitHub, OpenAI, Anthropic, Google or OpenRouter. Check each service's terms of use.
- On a company computer, check with your security team before using it.

More in [SECURITY.md](SECURITY.md).

## Advanced use

### Settings file

`%APPDATA%\MonitorWidget\config.json` (Windows) or `~/.config/monitor-widget/config.json` (Ubuntu). It is created on first run. Most options are also in the `•••` menu. After editing by hand, close and reopen the widget.

| Key | Default | Meaning |
|---|---|---|
| `left`, `top` | `8`, `8` | Position on screen |
| `topmost` | `true` | Always on top |
| `opacity` | `0.93` | Window opacity (Windows) |
| `yellowAt`, `redAt` | `60`, `85` | Traffic light thresholds, in % |
| `aiRefreshSeconds` | `120` | How often accounts are queried (minimum 30) |
| `fontScale` | `1.0` | Zoom for text and elements (0.8 to 2.0) |
| `width` | `236` | Content width in pixels (200 to 480) |
| `compact`, `compactVertical` | `false`, `false` | Compact mode, and rings in a column instead of a row |
| `show.<item>` | `true` | Show or hide `cpu`, `ram`, `battery`, `disk`, `wsl`, `copilot`, `gpt`, `claude`, `antigravity`, `openrouter`. Hidden accounts are not even queried |
| `copilot.enabled` | `false` | Turn Copilot on |
| `copilot.source` | `"app"` | Windows: `"app"` = GitHub Copilot app login, `"git"` = git's GitHub login |
| `antigravity.enabled` | `true` | Turn Antigravity off without unchecking it |
| `claude.blockTokenLimit` | `0` | Without the official usage, a token ceiling per 5-hour block, so local transcripts get a traffic light |

### OpenRouter

Set your API key in the `OPENROUTER_API_KEY` environment variable. Windows: *Settings > System > About > Advanced system settings > Environment Variables*. Ubuntu: export it in `~/.profile`; the widget also finds it in `~/.bashrc`, `~/.zshrc` and `~/.config/environment.d/*.conf`. Account credit balance only shows with a management key.

### Command line

| | Windows | Ubuntu |
|---|---|---|
| Print collected data and exit | `widget.ps1 -Once` | `monitor_widget.py --once` |
| Save a screenshot after 10 s and exit | `widget.ps1 -Snapshot out.png` | `monitor_widget.py --snapshot out.png` |
| Silent install | `instalar.cmd /S` | — |
| Uninstall | *Settings > Apps*, or `desinstalar.cmd` | menu: uncheck start with the system, close, then `rm -rf ~/.local/share/monitor-widget ~/.config/monitor-widget` |

## Development

```
windows/    widget (WPF in PowerShell), collectors, installer, bundled guide
ubuntu/     widget (Python + GTK 3), installer, bundled guide
scripts/    build of the release zips, made-up data for tests
docs/img/   README images
```

Run without installing:

```powershell
pwsh -NoProfile -File windows\widget.ps1
```

```bash
python3 ubuntu/monitor_widget.py
```

Test hooks (environment variables):

| Variable | Effect |
|---|---|
| `MW_CFGDIR` | (Windows) use another settings folder, leaving yours untouched |
| `XDG_CONFIG_HOME` | (Ubuntu) same |
| `MW_MOCK_AI` | read accounts from a JSON file instead of querying the services, e.g. `scripts/exemplo-contas.json` |
| `MW_MOCK_BATTERY` | read the battery from a JSON file, e.g. `scripts/exemplo-bateria.json` (charging); `{"present": false}` simulates a desktop |
| `MW_SNAP_TIP` | (Windows, with `-Snapshot`) also save one ring's hover card, e.g. `ai:Antigravity` or `battery` |
| `MW_SNAP_MENU` | (Ubuntu, with `--snapshot`) also save the open menu |

File conventions, enforced by `.gitattributes` and checked by the build:

- `windows/`: `.ps1` and `.txt` in UTF-8 **with BOM** and CRLF (Windows PowerShell 5.1 needs the BOM for accented characters); `.cmd` in ASCII with CRLF.
- `ubuntu/`: UTF-8 without BOM, LF.

### Releasing

1. Bump the version in `windows/instalar.ps1` (`$version`), `ubuntu/monitor_widget.py` (`VERSION`), the headers of both `LEIAME.txt` and of the two scripts, and [CHANGELOG.md](CHANGELOG.md).
2. Build the zips into `dist/` (ignored by git); the script checks that versions and encodings match:
   ```powershell
   pwsh -File scripts\build.ps1
   ```
3. Tag (`git tag v1.x.y`), push, and create a GitHub Release with both zips attached.

Contributions are welcome: open an issue to discuss a change, or send a pull request.

## License

[MIT](LICENSE) © Allex Matavelli
