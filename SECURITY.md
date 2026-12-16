# Security

*Versão em português no fim desta página.*

## What wMonitor reads

To show your usage, wMonitor reads the logins that the AI tools already saved on your computer:

| Service | Where the login is read from |
|---|---|
| GitHub Copilot | Windows Credential Manager (Copilot app) or git; on Ubuntu the Copilot CLI (system keyring or `~/.copilot/config.json`), `gh` or git |
| GPT (Codex) | `~/.codex/auth.json` |
| Claude | Claude Code login |
| Antigravity | Antigravity CLI login (Credential Manager / system keyring) |
| OpenRouter | `OPENROUTER_API_KEY` environment variable |

## What it does with them

- Tokens are kept **in memory only** and sent **only to the service that issued them** (api.github.com, chatgpt.com, api.anthropic.com, cloudcode-pa.googleapis.com, openrouter.ai).
- Nothing is sent anywhere else. There is no telemetry.
- wMonitor never writes tokens to disk. Its own files (`config.json`, `status.json`) hold settings and the usage figures it displays, never credentials.
- It does not log in or store passwords. When a login expires, it asks the tool itself to refresh it (`claude auth status`, `agy models`).

## Reporting a problem

If you find a security issue, please **do not open a public issue**. Use GitHub's private report instead: on the repository page, open **Security > Report a vulnerability**.

---

## Segurança (português)

O wMonitor lê os logins que as ferramentas de IA já guardaram no seu computador (tabela acima), mantém os tokens **só em memória** e os envia **só ao serviço que os emitiu**. Não há telemetria e nenhum token é gravado em disco.

Encontrou um problema de segurança? Não abra uma issue pública: use **Security > Report a vulnerability** na página do repositório.
