#!/usr/bin/env python3
# Monitor Widget 1.1 (Ubuntu): CPU, RAM, bateria, discos e farol de uso de Copilot / GPT / Claude / Antigravity / OpenRouter.
# Uso:  python3 monitor_widget.py                    abre o widget
#       python3 monitor_widget.py --once             imprime os dados coletados e sai
#       python3 monitor_widget.py --snapshot a.png   salva uma imagem do widget apos 10 s e sai
# Tokens de login sao lidos apenas em memoria e enviados somente ao servico que os emitiu.
import datetime as dt
import fcntl
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request

VERSION = "1.1.0"
HOME = os.path.expanduser("~")
CFG_DIR = os.path.join(os.environ.get("XDG_CONFIG_HOME") or os.path.join(HOME, ".config"), "monitor-widget")
CFG_PATH = os.path.join(CFG_DIR, "config.json")
STATUS_PATH = os.path.join(CFG_DIR, "status.json")
AUTOSTART = os.path.join(HOME, ".config", "autostart", "monitor-widget.desktop")
SHOW_KEYS = [("cpu", "CPU"), ("ram", "RAM"), ("battery", "Bateria (se houver)"), ("disk", "Disco"), ("copilot", "Copilot (login do GitHub)"),
             ("gpt", "GPT (Codex)"), ("claude", "Claude (Claude Code)"), ("antigravity", "Antigravity (agy)"),
             ("openrouter", "OpenRouter (OPENROUTER_API_KEY)")]
DEFAULTS = {
    "left": 8, "top": 8, "topmost": True,
    "yellowAt": 60, "redAt": 85, "aiRefreshSeconds": 120,
    "claude": {"blockTokenLimit": 0},      # 0 = sem farol na estimativa local
    "copilot": {"enabled": False},         # True = usa o login do Copilot / gh / git desta maquina
    "antigravity": {"enabled": True},      # so aparece se houver login do Antigravity CLI (agy)
    "fontScale": 1.0,                      # zoom de texto e elementos (0.8 a 2.0)
    "width": 236,                          # largura do conteudo em px (200 a 480)
    "compact": False,                      # modo compacto: aneis com percentual
    "compactVertical": False,              # aneis em coluna em vez de linha
    "show": {k: True for k, _ in SHOW_KEYS},
}
WEEKDAYS = ["seg.", "ter.", "qua.", "qui.", "sex.", "sáb.", "dom."]


def load_cfg():
    cfg = json.loads(json.dumps(DEFAULTS))
    try:
        with open(CFG_PATH, encoding="utf-8") as f:
            user = json.load(f)
        for k, v in user.items():
            if isinstance(v, dict) and isinstance(cfg.get(k), dict):
                cfg[k].update(v)
            else:
                cfg[k] = v
    except FileNotFoundError:
        save_cfg(cfg)
    except Exception:
        pass
    return cfg


def save_cfg(cfg):
    os.makedirs(CFG_DIR, exist_ok=True)
    with open(CFG_PATH, "w", encoding="utf-8") as f:
        json.dump(cfg, f, indent=2, ensure_ascii=False)


def shown(cfg, key):
    return (cfg.get("show") or {}).get(key, True) is not False


# ------------------------------------------------------------------ utilidades
def fmt_tok(n):
    if n >= 1e6:
        return "%.1fM" % (n / 1e6)
    if n >= 1e3:
        return "%dk" % round(n / 1e3)
    return str(int(n))


def fmt_reset(when):
    """when: datetime local (sem fuso)."""
    now = dt.datetime.now()
    txt = when.strftime("%H:%M") if when.date() == now.date() else "%s %s" % (WEEKDAYS[when.weekday()], when.strftime("%H:%M"))
    secs = (when - now).total_seconds()
    if secs > 0:
        if secs >= 86400:
            left = "%dd%dh" % (secs // 86400, (secs % 86400) // 3600)
        elif secs >= 3600:
            left = "%dh%02d" % (secs // 3600, (secs % 3600) // 60)
        else:
            left = "%dmin" % max(1, round(secs / 60))
        txt += " (em %s)" % left
    return txt


def parse_iso(s):
    """ISO 8601 -> datetime local sem fuso."""
    s = s.strip().replace("Z", "+00:00")
    s = re.sub(r"\.(\d{6})\d+", r".\1", s)
    s = re.sub(r"\.(\d{1,5})(?=[+-]|$)", lambda m: "." + m.group(1).ljust(6, "0"), s)
    d = dt.datetime.fromisoformat(s)
    if d.tzinfo is None:
        d = d.replace(tzinfo=dt.timezone.utc)
    return d.astimezone().replace(tzinfo=None)


def fmt_usd(v):
    return "$%.2f" % float(v or 0)


def http_json(url, headers, body=None, timeout=20):
    data = None
    if body is not None:
        data = json.dumps(body).encode("utf-8")
        headers = dict(headers, **{"Content-Type": "application/json"})
    req = urllib.request.Request(url, headers=headers, data=data, method="POST" if body is not None else "GET")
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read().decode("utf-8"))


def http_code(e):
    return e.code if isinstance(e, urllib.error.HTTPError) else 0


def new_row(name):
    # failed = o servico nao respondeu (a thread de fundo tenta de novo em 30 s)
    return {"name": name, "plan": "", "pct": None, "lines": [], "alert": False, "failed": False}


def run_quiet(cmd, timeout):
    try:
        subprocess.run(cmd, capture_output=True, timeout=timeout, stdin=subprocess.DEVNULL)
        return True
    except Exception:
        return False


# ------------------------------------------------------------------ sistema
_cpu_prev = [0, 0]


def cpu_percent():
    with open("/proc/stat") as f:
        parts = [int(x) for x in f.readline().split()[1:]]
    idle = parts[3] + (parts[4] if len(parts) > 4 else 0)
    total = sum(parts[:8])
    d_idle, d_total = idle - _cpu_prev[0], total - _cpu_prev[1]
    _cpu_prev[0], _cpu_prev[1] = idle, total
    return 0.0 if d_total <= 0 else 100.0 * (d_total - d_idle) / d_total


def mem_gb():
    info = {}
    with open("/proc/meminfo") as f:
        for line in f:
            k, v = line.split(":", 1)
            info[k] = int(v.split()[0])
    total = info["MemTotal"] / 1048576.0
    return total, total - info.get("MemAvailable", 0) / 1048576.0


# ---------------------------------------------------------------- bateria
PS_DIR = "/sys/class/power_supply"
_bat_rates = []     # (instante, carregando, watts) do ultimo minuto: a leitura instantanea oscila muito


def _rd(path, cast=str):
    try:
        with open(path) as f:
            return cast(f.read().strip())
    except (OSError, ValueError):
        return None


def battery_info():
    """Bateria do equipamento: present, pct, ac, charging, remainSec, toFullSec, watts, nowWh, fullWh, healthPct.
    Le /sys/class/power_supply; baterias de perifericos (ex.: mouse sem fio) ficam de fora.
    MW_MOCK_BATTERY=arquivo.json (testes): bateria lida do arquivo."""
    mock = os.environ.get("MW_MOCK_BATTERY")
    if mock:
        with open(mock, encoding="utf-8") as f:
            return json.load(f)
    bats, ac = [], None
    for d in sorted(glob.glob(os.path.join(PS_DIR, "*"))):
        typ = _rd(os.path.join(d, "type"))
        if _rd(os.path.join(d, "scope")) == "Device":
            continue
        if typ in ("Mains", "USB"):
            online = _rd(os.path.join(d, "online"), int)
            if online == 1:
                ac = True
            elif online == 0 and ac is None:
                ac = False
        elif typ == "Battery" and _rd(os.path.join(d, "present"), int) != 0:
            bats.append(d)
    if not bats:
        return {"present": False}
    now = full = design = watts = 0.0
    caps, statuses = [], []
    for d in bats:
        def g(n, d=d):
            return _rd(os.path.join(d, n), float)
        statuses.append(_rd(os.path.join(d, "status")) or "")
        if g("capacity") is not None:
            caps.append(g("capacity"))
        en, ef, efd, pw = g("energy_now"), g("energy_full"), g("energy_full_design"), g("power_now")
        if en is None:                          # alguns equipamentos informam carga (uAh) e tensao, nao energia
            v = (g("voltage_now") or g("voltage_min_design") or 0) / 1e6
            cn, cf, cfd, cur = g("charge_now"), g("charge_full"), g("charge_full_design"), g("current_now")
            en = cn * v if cn is not None else None
            ef = cf * v if cf is not None else None
            efd = cfd * v if cfd is not None else None
            pw = abs(cur) * v if cur is not None else None
        now += (en or 0) / 1e6
        full += (ef or 0) / 1e6
        design += (efd or 0) / 1e6
        watts += abs(pw or 0) / 1e6
    if len(bats) == 1 and caps:
        pct = caps[0]
    elif now and full:
        pct = 100.0 * now / full
    else:
        pct = sum(caps) / len(caps) if caps else None
    if pct is None:
        return {"present": False}
    charging = "Charging" in statuses
    if ac is None:
        ac = charging or all(s in ("Full", "Not charging") for s in statuses)
    t = time.time()
    _bat_rates[:] = [r for r in _bat_rates if t - r[0] <= 60 and r[1] == charging] + ([(t, charging, watts)] if watts > 0 else [])
    avg = sum(r[2] for r in _bat_rates) / len(_bat_rates) if _bat_rates else None
    b = {"present": True, "pct": min(100.0, pct), "ac": bool(ac), "charging": charging, "remainSec": None, "toFullSec": None,
         "watts": avg, "nowWh": now or None, "fullWh": full or None,
         "healthPct": min(100.0, 100.0 * full / design) if full and design else None}
    if avg:
        if charging and full > now:
            b["toFullSec"] = 3600.0 * (full - now) / avg
        elif not ac and now:
            b["remainSec"] = 3600.0 * now / avg
    return b


def fmt_dur(sec):
    m = int(round(sec / 60.0))
    return "%d min" % m if m < 60 else "%dh%02d" % (m // 60, m % 60)


def _w(v):
    return ("%.1f" % v).replace(".", ",")


def battery_short(b):
    """Texto da linha, ex.: "31% · 2h45", "⚡ 54% · 1h10"."""
    t = "%d%%" % round(b["pct"])
    if b.get("charging"):
        t = "⚡ " + t + (" · " + fmt_dur(b["toFullSec"]) if b.get("toFullSec") else "")
    elif b.get("ac"):
        t += " · na tomada" if b["pct"] < 99 else ""
    elif b.get("remainSec"):
        t += " · " + fmt_dur(b["remainSec"])
    return t


def battery_lines(b):
    """Texto do balao: tempo estimado, potencia, carga em Wh e saude."""
    out = []
    if b.get("charging"):
        out.append("Carregando · cheia em ~" + fmt_dur(b["toFullSec"]) if b.get("toFullSec") else "Carregando · calculando o tempo…")
        if b.get("toFullSec") and b["pct"] >= 80:
            out.append("perto do fim a carga fica mais lenta")
        if b.get("watts"):
            out.append("potência de carga: %s W" % _w(b["watts"]))
    elif b.get("ac"):
        if b["pct"] >= 99:
            out.append("Na tomada · carregada")
        else:
            out += ["Na tomada · sem carregar", "limite de carga do fabricante (ex.: modo conservação)"]
    else:
        out.append("Na bateria · restam ~" + fmt_dur(b["remainSec"]) if b.get("remainSec") else "Na bateria · calculando o tempo…")
        if b.get("watts"):
            out.append("consumo atual: %s W" % _w(b["watts"]))
    if b.get("nowWh") and b.get("fullWh"):
        out.append("%s de %s Wh" % (_w(b["nowWh"]), _w(b["fullWh"])))
    if b.get("healthPct"):
        out.append("saúde: %d%% da capacidade original" % round(b["healthPct"]))
    return out


def battery_color(pct):
    """Farol invertido: pouca carga e que e ruim."""
    return "#F87171" if pct <= 15 else "#FBBF24" if pct <= 30 else "#34D399"


_REAL_FS = {"ext2", "ext3", "ext4", "xfs", "btrfs", "zfs", "f2fs", "jfs", "reiserfs", "ntfs", "ntfs3", "fuseblk", "vfat", "exfat"}


def disks():
    """Discos fixos montados: [(ponto de montagem, total GB, usado GB, livre GB)], sem repetir dispositivo."""
    out, seen = [], set()
    try:
        with open("/proc/mounts") as f:
            mounts = [l.split()[:3] for l in f]
    except OSError:
        mounts = [["/", "/", "ext4"]]
    for dev, mnt, fs in mounts:
        mnt = mnt.replace("\\040", " ")
        if fs not in _REAL_FS or not dev.startswith("/dev/") or dev.startswith("/dev/loop"):
            continue
        if mnt.startswith(("/boot", "/snap", "/var/snap", "/run/", "/media/", "/mnt/wsl")) or dev in seen:
            continue
        try:
            u = shutil.disk_usage(mnt)
        except OSError:
            continue
        if u.total < 1e9:                # ignora montagens minusculas (ex.: as do proprio WSL)
            continue
        seen.add(dev)
        out.append((mnt, u.total / 1e9, (u.total - u.free) / 1e9, u.free / 1e9))
    return sorted(out, key=lambda d: (d[0] != "/", d[0]))


# ------------------------------------------------------------------ GPT (Codex / ChatGPT)
def codex_usage(cfg):
    row = new_row("GPT")
    path = os.path.join(HOME, ".codex", "auth.json")
    if not os.path.exists(path):
        row["lines"] = ["Codex sem login nesta máquina"]
        return row
    try:
        with open(path, encoding="utf-8") as f:
            a = json.load(f)
        tok = a["tokens"]
        r = http_json("https://chatgpt.com/backend-api/wham/usage", {
            "Authorization": "Bearer " + tok["access_token"],
            "chatgpt-account-id": tok.get("account_id") or "", "User-Agent": "codex-cli"})
    except Exception as e:
        if http_code(e) in (401, 403):
            row["lines"] = ["login expirado — abra o Codex"]
        else:
            row["lines"], row["failed"] = ["sem resposta do ChatGPT"], True
        return row
    row["plan"] = str(r.get("plan_type") or "")
    rl = r.get("rate_limit") or {}
    pcts = []
    for w in (rl.get("primary_window"), rl.get("secondary_window")):
        if not w:
            continue
        secs = w.get("limit_window_seconds") or 0
        label = "semana" if secs >= 6 * 86400 else ("%dd" % round(secs / 86400) if secs >= 86400 else "%dh" % round(secs / 3600))
        reset = dt.datetime.fromtimestamp(int(w["reset_at"]))
        row["lines"].append("%s: %d%% · renova %s" % (label, int(w.get("used_percent") or 0), fmt_reset(reset)))
        pcts.append(float(w.get("used_percent") or 0))
    if pcts:
        row["pct"] = max(pcts)
    if rl.get("limit_reached"):
        row["pct"], row["alert"] = 100, True
        row["lines"].append("LIMITE ATINGIDO")
    cr = r.get("credits") or {}
    if cr.get("has_credits"):
        row["lines"].append("créditos: %s" % cr.get("balance"))
    return row


# ------------------------------------------------------------------ Claude
_RE_TS = re.compile(r'"timestamp":"([^"]+)"')
_RE_ID = re.compile(r'"id":"(msg_[^"]+)"')
_RE_TOK = [re.compile('"%s":(\\d+)' % k) for k in ("input_tokens", "cache_creation_input_tokens", "output_tokens")]
_last_renew = {"claude": 0.0, "agy": 0.0}


def read_transcript(path):
    items = []
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            if '"output_tokens"' not in line:
                continue
            mt = _RE_TS.search(line)
            if not mt:
                continue
            tok = 0
            for rx in _RE_TOK:
                m = rx.search(line)
                if m:
                    tok += int(m.group(1))
            mi = _RE_ID.search(line)
            try:
                s = re.sub(r"\.(\d{6})\d+", r".\1", mt.group(1).replace("Z", "+00:00"))
                t = dt.datetime.fromisoformat(s)
                if t.tzinfo is None:
                    t = t.replace(tzinfo=dt.timezone.utc)
            except ValueError:
                continue
            items.append((mi.group(1) if mi else "%s|%d" % (path, len(items)), t, tok))
    return items


def _claude_oauth():
    with open(os.path.join(HOME, ".claude", ".credentials.json"), encoding="utf-8") as f:
        return (json.load(f) or {}).get("claudeAiOauth") or {}


def _claude_expired(o):
    exp = float(o.get("expiresAt") or 0)
    return exp > 0 and exp / 1000.0 < time.time() + 120


def renew_claude_login():
    """'claude auth status' faz o Claude Code renovar o proprio login (nao gasta uso); no maximo a cada 10 min."""
    if time.time() - _last_renew["claude"] < 600:
        return False
    _last_renew["claude"] = time.time()
    exe = os.path.join(HOME, ".local", "bin", "claude")
    if not os.path.exists(exe):
        exe = shutil.which("claude")
    return bool(exe) and run_quiet([exe, "auth", "status"], 30)


def claude_usage(cfg, cache):
    row = new_row("Claude")
    expired, o = False, {}
    # 1) Login do Claude Code: uso oficial da assinatura (5h / semana).
    try:
        o = _claude_oauth()
        if o.get("accessToken") and _claude_expired(o) and renew_claude_login():
            o = _claude_oauth()           # login vencido: pede ao proprio Claude Code para renovar e le de novo
        if o.get("accessToken"):
            r = http_json("https://api.anthropic.com/api/oauth/usage", {
                "Authorization": "Bearer " + o["accessToken"], "anthropic-beta": "oauth-2025-04-20",
                "User-Agent": "usage-widget"})
            pcts = []
            for label, key in (("5h", "five_hour"), ("semana", "seven_day")):
                w = r.get(key)
                if not w or w.get("utilization") is None:
                    continue
                line = "%s: %d%%" % (label, int(w["utilization"]))
                if w.get("resets_at"):
                    line += " · renova " + fmt_reset(parse_iso(w["resets_at"]))
                row["lines"].append(line)
                pcts.append(float(w["utilization"]))
            for lim in r.get("limits") or []:
                name = (((lim.get("scope") or {}).get("model") or {}).get("display_name"))
                if lim.get("kind") == "weekly_scoped" and name:
                    row["lines"].append("semana %s: %d%%" % (name, int(lim.get("percent") or 0)))
                    pcts.append(float(lim.get("percent") or 0))
            if pcts:
                row["pct"] = max(pcts)
                row["plan"] = str(o.get("subscriptionType") or "")
                return row
    except FileNotFoundError:
        pass
    except Exception as e:
        # com login vencido o servico responde 429 em vez de 401
        if http_code(e) in (401, 403) or (o and _claude_expired(o)):
            expired = True
        elif http_code(e) or isinstance(e, (urllib.error.URLError, TimeoutError, OSError)):
            row["failed"] = True

    # 2) Sem login legivel: estimativa pelas transcricoes locais do Claude Code (blocos de 5h).
    root = os.path.join(HOME, ".claude", "projects")
    if not os.path.isdir(root):
        row["lines"] = ["sem login do Claude Code nesta máquina"]
        return row
    now = dt.datetime.now(dt.timezone.utc)
    by_id = {}
    for d, _dirs, files in os.walk(root):
        for fn in files:
            if not fn.endswith(".jsonl"):
                continue
            p = os.path.join(d, fn)
            try:
                st = os.stat(p)
                if now.timestamp() - st.st_mtime > 8 * 86400:
                    continue
                c = cache.get(p)
                if not c or c[0] != st.st_size:
                    c = (st.st_size, read_transcript(p))
                    cache[p] = c
                for mid, t, tok in c[1]:
                    by_id[mid] = (t, tok)
            except OSError:
                continue
    entries = sorted((v for v in by_id.values() if (now - v[0]).total_seconds() < 8 * 86400), key=lambda v: v[0])
    blocks, cur, last = [], None, None
    for t, tok in entries:
        if cur is None or t >= cur["end"] or (t - last).total_seconds() >= 5 * 3600:
            start = t.replace(minute=0, second=0, microsecond=0)
            cur = {"end": start + dt.timedelta(hours=5), "tok": 0}
            blocks.append(cur)
        cur["tok"] += tok
        last = t
    week = sum(tok for t, tok in entries if (now - t).total_seconds() < 7 * 86400)
    active = next((b for b in reversed(blocks) if b["end"] > now), None)
    limit = float((cfg.get("claude") or {}).get("blockTokenLimit") or 0)
    row["plan"] = "local"
    if active:
        row["lines"].append("bloco 5h: %s tok · renova %s" % (fmt_tok(active["tok"]), fmt_reset(active["end"].astimezone().replace(tzinfo=None))))
        if limit > 0:
            row["pct"] = min(100.0, 100.0 * active["tok"] / limit)
    else:
        row["lines"].append("bloco 5h: livre (sem uso recente)")
        if limit > 0:
            row["pct"] = 0
    row["lines"].append("7 dias: %s tok" % fmt_tok(week))
    if row["failed"]:
        row["lines"].append("uso oficial sem resposta — tentando de novo")
    if expired:
        row["lines"].append("login expirado — abra o Claude Code (claude)")
    elif not o.get("accessToken"):
        # o Claude Code apaga os tokens e marca loginEnded quando o login acaba
        # (time_limit = prazo maximo do login atingido; nao da para renovar sozinho)
        ended = o.get("loginEnded")
        if ended == "time_limit":
            row["lines"].append("login venceu (prazo máximo) — rode: claude auth login")
        elif ended:
            row["lines"].append("login encerrado — rode: claude auth login")
        else:
            row["lines"].append("sem login — rode: claude auth login")
    return row


# ------------------------------------------------------------------ Copilot
def _copilot_cli_token():
    """Login do Copilot CLI (comando "copilot"): ~/.copilot/config.json, que comeca com linhas de comentario //."""
    path = os.path.join(os.environ.get("COPILOT_HOME") or os.path.join(HOME, ".copilot"), "config.json")
    try:
        with open(path, encoding="utf-8") as f:
            data = json.loads("\n".join(l for l in f.read().splitlines() if not l.lstrip().startswith("//")))
    except Exception:
        return None
    toks = data.get("authTokens") or {}
    last = data.get("lastLoggedInUser") or {}
    want = []
    if last.get("host") and last.get("login"):          # conta usada por ultimo no CLI vem primeiro
        want = ["%s:%s" % (last["host"], last["login"]), "%s:%s:github" % (last["host"], last["login"])]
    for key in want + sorted(toks):
        v = toks.get(key)
        tok = v.get("token") if isinstance(v, dict) else v
        if isinstance(tok, str) and tok and "github.com" in key:
            return tok
    # Com chaveiro do sistema disponivel (Ubuntu com area de trabalho), o CLI guarda o token la
    # e deixa no arquivo so a lista de contas.
    logins = [u.get("login") for u in [last] + list(data.get("loggedInUsers") or []) if isinstance(u, dict) and u.get("login")]
    if not logins:
        return None
    _copilot_hint[0] = logins[0]
    return _keyring_github_token(logins)


_copilot_hint = [None]      # conta do Copilot CLI cujo token esta no chaveiro (para a mensagem de erro)


_RE_GHTOK = re.compile(r"(gh[oupsr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})")


def _keyring_github_token(logins):
    """Varre o chaveiro do sistema (Secret Service) atras de um token do GitHub de uma das contas dadas.
    Nao pede para desbloquear o chaveiro: so le o que ja esta aberto (o chaveiro de login abre junto com a sessao)."""
    items = []
    try:
        import gi
        gi.require_version("Secret", "1")
        from gi.repository import Secret
        svc = Secret.Service.get_sync(Secret.ServiceFlags.LOAD_COLLECTIONS, None)
        for col in svc.get_collections() or []:
            if col.get_locked():
                continue
            try:
                col.load_items_sync(None)
            except Exception:
                pass
            for it in col.get_items() or []:
                items.append((it.get_label() or "", dict(it.get_attributes() or {}), it))
    except Exception:
        items = []

    def score(label, attrs):
        text = (label + " " + " ".join("%s=%s" % kv for kv in attrs.items())).lower()
        if "copilot" not in text and "github" not in text:
            return -1
        s = 1 if "copilot" in text else 0
        for i, lg in enumerate(logins):
            if lg.lower() in text:
                return 10 - i + s
        return s

    for _sc, label, attrs, it in sorted(((score(l, a), l, a, it) for l, a, it in items), key=lambda x: -x[0]):
        if _sc < 1:          # so itens do Copilot ou da conta do CLI; outros logins do GitHub ficam para o gh/git
            break
        try:
            if it.load_secret_sync(None) is False:
                continue
            sec = it.get_secret()
            val = sec.get_text() if sec is not None else None
        except Exception:
            val = None
        m = _RE_GHTOK.search(val or "")
        if m:
            return m.group(1)
    # sem libsecret para Python: tenta os nomes mais provaveis com o secret-tool
    for lg in logins:
        for attrs in (["service", "copilot-cli", "username", "https://github.com:" + lg],
                      ["service", "copilot-cli", "account", "https://github.com:" + lg]):
            try:
                out = subprocess.run(["secret-tool", "lookup"] + attrs, capture_output=True, text=True, timeout=10)
                m = _RE_GHTOK.search(out.stdout or "")
                if m:
                    return m.group(1)
            except Exception:
                pass
    return None


def _copilot_token():
    """Procura um login do GitHub: Copilot CLI, arquivos do Copilot (editores), depois gh, depois git."""
    tok = _copilot_cli_token()
    if tok:
        return tok
    cfgdir =os.path.join(os.environ.get("XDG_CONFIG_HOME") or os.path.join(HOME, ".config"), "github-copilot")
    for fn in ("apps.json", "hosts.json"):
        try:
            with open(os.path.join(cfgdir, fn), encoding="utf-8") as f:
                for key, val in (json.load(f) or {}).items():
                    if "github.com" in key and isinstance(val, dict) and val.get("oauth_token"):
                        return val["oauth_token"]
        except Exception:
            pass
    env = dict(os.environ, GIT_TERMINAL_PROMPT="0", GCM_INTERACTIVE="never")
    try:
        out = subprocess.run(["gh", "auth", "token"], capture_output=True, text=True, timeout=10, env=env)
        if out.returncode == 0 and out.stdout.strip():
            return out.stdout.strip()
    except Exception:
        pass
    try:
        out = subprocess.run(["git", "credential", "fill"], input="protocol=https\nhost=github.com\n\n",
                             capture_output=True, text=True, timeout=10, env=env)
        for line in out.stdout.splitlines():
            if line.startswith("password="):
                return line[len("password="):]
    except Exception:
        pass
    return None


def copilot_usage(cfg):
    if not (cfg.get("copilot") or {}).get("enabled"):
        return None                      # desligado (menu > Mostrar > Copilot)
    row = new_row("Copilot")
    _copilot_hint[0] = None
    tok = _copilot_token()
    if not tok:
        if _copilot_hint[0]:
            row["lines"] = ["Copilot CLI logado como %s, mas o token" % _copilot_hint[0],
                            "do chaveiro não pôde ser lido (veja o LEIAME)"]
        else:
            row["lines"] = ["sem login do GitHub (Copilot CLI, gh ou git)"]
        return row
    try:
        r = http_json("https://api.github.com/copilot_internal/user",
                      {"Authorization": "token " + tok, "User-Agent": "usage-widget"})
    except Exception as e:
        if http_code(e) in (401, 403, 404):
            row["lines"] = ["GitHub recusou a consulta de cota"]
        else:
            row["lines"], row["failed"] = ["sem resposta do GitHub"], True
        return row
    row["plan"] = "free" if str(r.get("access_type_sku") or "").startswith("free") else str(r.get("copilot_plan") or "")
    if r.get("login"):
        row["lines"].append("conta: %s" % r["login"])
    pcts, unlimited = [], []
    snaps = r.get("quota_snapshots") or {}
    for label, key in (("premium", "premium_interactions"), ("chat", "chat"), ("completions", "completions")):
        q = snaps.get(key)
        if not q:
            continue
        if q.get("unlimited"):
            unlimited.append(label)
            pcts.append(0.0)
            continue
        if float(q.get("entitlement") or 0) <= 0:
            continue                         # cota inexistente neste plano
        used = max(0.0, 100.0 - float(q.get("percent_remaining") or 0))
        row["lines"].append("%s: %d%% · restam %d/%d" % (label, int(used), int(q.get("remaining") or 0), int(q["entitlement"])))
        pcts.append(used)
    if unlimited:
        row["lines"].append("ilimitado: " + ", ".join(unlimited))
    if pcts:
        row["pct"] = max(pcts)
    try:
        if r.get("quota_reset_date_utc"):
            row["lines"].append("renova " + fmt_reset(parse_iso(r["quota_reset_date_utc"])))
        elif r.get("quota_reset_date"):
            row["lines"].append("renova " + fmt_reset(dt.datetime.fromisoformat(r["quota_reset_date"])))
    except ValueError:
        pass
    if not row["lines"]:
        row["lines"] = ["sem dados de cota"]
    return row


# ------------------------------------------------------------------ Antigravity (Google)
# Login do Antigravity CLI (agy). No Linux ele fica no chaveiro do sistema (Secret Service),
# servico "gemini", usuario "antigravity". Dois limites independentes: modelos do Google
# (cota por modelo) e modelos de terceiros (Claude / GPT-OSS), com limite de 5h e semanal.
def _agy_login():
    raw = None
    for attrs in (["service", "gemini", "username", "antigravity"], ["service", "gemini", "account", "antigravity"],
                  ["service", "gemini:antigravity"]):
        try:
            out = subprocess.run(["secret-tool", "lookup"] + attrs,
                                 capture_output=True, text=True, timeout=10, stdin=subprocess.DEVNULL)
            if out.returncode == 0 and out.stdout.strip().startswith("{"):
                raw = out.stdout.strip()
                break
        except Exception:
            break                         # secret-tool nao instalado
    if not raw:
        return None
    j = json.loads(raw)
    tok = (j.get("token") or {}).get("access_token")
    exp = None
    try:
        exp = parse_iso((j.get("token") or {}).get("expiry") or "")
    except Exception:
        pass
    return {"token": tok, "expiry": exp} if tok else None


def renew_agy_login():
    """Rodar 'agy models' faz o proprio CLI renovar o login (nao gasta cota); no maximo a cada 10 min."""
    if time.time() - _last_renew["agy"] < 600:
        return False
    _last_renew["agy"] = time.time()
    exe = shutil.which("agy")
    return bool(exe) and run_quiet([exe, "models"], 60)


def antigravity_usage(cfg):
    if (cfg.get("antigravity") or {}).get("enabled") is False:
        return None
    try:
        login = _agy_login()
    except Exception:
        login = None
    if not login:
        return None                      # sem Antigravity nesta maquina: nao mostra a linha
    if login["expiry"] and login["expiry"] < dt.datetime.now() + dt.timedelta(minutes=2) and renew_agy_login():
        login = _agy_login() or login
    row = new_row("Antigravity")
    base = "https://cloudcode-pa.googleapis.com/v1internal:"
    h = {"Authorization": "Bearer " + login["token"], "User-Agent": "antigravity"}
    try:
        acct = http_json(base + "loadCodeAssist", h, {"metadata": {"ideType": "ANTIGRAVITY", "pluginType": "GEMINI"}})
        proj = acct.get("cloudaicompanionProject")
        if isinstance(proj, dict):
            proj = proj.get("id")
        pb = {"project": proj} if proj else {}
        models = http_json(base + "fetchAvailableModels", h, pb)
        try:
            summary = http_json(base + "retrieveUserQuotaSummary", h, pb)
        except Exception:
            summary = {}
    except Exception as e:
        if http_code(e) in (401, 403):
            row["lines"] = ["login expirado — rode: agy"]
        else:
            row["lines"], row["failed"] = ["sem resposta do Google"], True
        return row
    paid = (acct.get("paidTier") or {}).get("name")
    row["plan"] = re.sub(r"^Google\s+", "", paid) if paid else str((acct.get("currentTier") or {}).get("name") or "")
    pcts = []

    # 1) modelos do Google: cota por modelo; mostra o mais consumido
    g = []
    for m in (models.get("models") or {}).values():
        q = m.get("quotaInfo") or {}
        if m.get("modelProvider") != "MODEL_PROVIDER_GOOGLE" or not m.get("displayName") or m.get("isInternal") or not q.get("resetTime"):
            continue
        f = float(q["remainingFraction"]) if q.get("remainingFraction") is not None else 1.0
        g.append((round(100 * (1 - f)), parse_iso(q["resetTime"]), m["displayName"]))
    if g:
        used, reset, name = max(g, key=lambda x: (x[0], x[1]))
        row["lines"] += ["Google (Gemini)", "  uso: %d%% · renova %s" % (used, fmt_reset(reset))]
        if used > 0:
            row["lines"].append("  mais usado: %s" % name)
        pcts.append(used)

    # 2) grupos com limite compartilhado (hoje: Claude e GPT-OSS), com janelas de 5h e semanal
    for grp in summary.get("groups") or []:
        label = re.sub(r"\s+and\s+", "/", re.sub(r"\s+models?$", "", str(grp.get("displayName") or "")))
        row["lines"].append("%s (terceiros)" % label)
        for b in sorted(grp.get("buckets") or [], key=lambda b: 0 if b.get("window") == "5h" else 1):
            f = float(b["remainingFraction"]) if b.get("remainingFraction") is not None else 1.0
            used = round(100 * (1 - f))
            win = {"weekly": "semana", "daily": "dia"}.get(b.get("window"), str(b.get("window") or ""))
            line = "  %s: %d%%" % (win, used)
            if b.get("resetTime"):
                line += " · renova " + fmt_reset(parse_iso(b["resetTime"]))
            row["lines"].append(line)
            pcts.append(used)
    if pcts:
        row["pct"] = max(pcts)
    row["alert"] = bool(row["pct"] is not None and row["pct"] >= 100)
    if not row["lines"]:
        row["lines"] = ["sem dados de cota"]
    return row


# ------------------------------------------------------------------ OpenRouter
# Chave de API em OPENROUTER_API_KEY. Programas abertos pelo menu do sistema nao leem o ~/.bashrc,
# entao, se a variavel nao estiver no ambiente, procura a linha "OPENROUTER_API_KEY=..." nos
# arquivos de perfil do usuario.
_RE_ORKEY = re.compile(r"""^\s*(?:export\s+)?OPENROUTER_API_KEY\s*=\s*["']?([^"'\s#]+)""", re.M)


def openrouter_key():
    k = os.environ.get("OPENROUTER_API_KEY")
    if k:
        return k
    files = [os.path.join(HOME, f) for f in (".profile", ".bash_profile", ".bashrc", ".zshrc", ".zprofile", ".pam_environment")]
    files += sorted(glob.glob(os.path.join(HOME, ".config", "environment.d", "*.conf")))
    for p in files:
        try:
            with open(p, encoding="utf-8", errors="replace") as f:
                m = _RE_ORKEY.findall(f.read())
            if m and not m[-1].startswith("$"):
                return m[-1]
        except OSError:
            continue
    return None


def openrouter_usage(cfg):
    key = openrouter_key()
    if not key:
        return None
    row = new_row("OpenRouter")
    h = {"Authorization": "Bearer " + key, "User-Agent": "usage-widget"}
    try:
        d = http_json("https://openrouter.ai/api/v1/key", h).get("data") or {}
    except Exception as e:
        if http_code(e) in (401, 403):
            row["lines"] = ["chave inválida (OPENROUTER_API_KEY)"]
        else:
            row["lines"], row["failed"] = ["sem resposta do OpenRouter"], True
        return row
    row["plan"] = "free" if d.get("is_free_tier") else "pago"
    pcts = []
    reset_pt = {"daily": "diário", "weekly": "semanal", "monthly": "mensal"}

    if d.get("limit") and float(d["limit"]) > 0:                 # limite de gasto da chave (USD)
        lim = float(d["limit"])
        rem = float(d["limit_remaining"]) if d.get("limit_remaining") is not None else lim - float(d.get("usage") or 0)
        used = max(0.0, lim - rem)
        line = "limite: %s de %s" % (fmt_usd(used), fmt_usd(lim))
        if d.get("limit_reset"):
            line += " · " + reset_pt.get(d["limit_reset"], str(d["limit_reset"]))
        row["lines"].append(line)
        pcts.append(100 * used / lim)
    elif (d.get("effective_budget") or {}).get("limit_usd"):    # orcamento da conta/organizacao
        b = d["effective_budget"]
        lim, used = float(b["limit_usd"]), float(b.get("spend_usd") or 0)
        line = "orçamento: %s de %s" % (fmt_usd(used), fmt_usd(lim))
        if b.get("resets_at"):
            line += " · renova " + fmt_reset(parse_iso(b["resets_at"]))
        row["lines"].append(line)
        pcts.append(100 * used / lim)

    # saldo de creditos: so responde para chave de gerenciamento; com chave comum e ignorado
    try:
        c = http_json("https://openrouter.ai/api/v1/credits", h, timeout=15).get("data") or {}
        if float(c.get("total_credits") or 0) > 0:
            row["lines"].append("saldo: %s de %s" % (fmt_usd(float(c["total_credits"]) - float(c.get("total_usage") or 0)), fmt_usd(c["total_credits"])))
            if not pcts:
                pcts.append(100 * float(c.get("total_usage") or 0) / float(c["total_credits"]))
    except Exception:
        pass

    row["lines"].append("gasto: hoje %s · semana %s · mês %s" % (fmt_usd(d.get("usage_daily")), fmt_usd(d.get("usage_weekly")), fmt_usd(d.get("usage_monthly"))))
    fr = d.get("free_model_daily_requests") or {}
    if float(fr.get("limit") or 0) > 0:                          # cota diaria de modelos ":free", renova 00:00 UTC
        midnight = (dt.datetime.now(dt.timezone.utc) + dt.timedelta(days=1)).replace(hour=0, minute=0, second=0, microsecond=0)
        row["lines"].append("grátis: %d/%d req · renova %s" % (int(fr.get("used") or 0), int(fr["limit"]), fmt_reset(midnight.astimezone().replace(tzinfo=None))))
        if not pcts:
            pcts.append(100 * float(fr.get("used") or 0) / float(fr["limit"]))
    if pcts:
        row["pct"] = min(100.0, max(pcts))
    row["alert"] = bool(row["pct"] is not None and row["pct"] >= 100)
    return row


def all_ai_usage(cfg, cache):
    rows = []
    for key, fn in (("copilot", lambda: copilot_usage(cfg)), ("gpt", lambda: codex_usage(cfg)),
                    ("claude", lambda: claude_usage(cfg, cache)), ("antigravity", lambda: antigravity_usage(cfg)),
                    ("openrouter", lambda: openrouter_usage(cfg))):
        if not shown(cfg, key):
            continue                     # escondido no menu: nem consulta
        try:
            r = fn()
            if r:
                rows.append(r)
        except Exception:
            pass
    return rows


# ------------------------------------------------------------------ janela
def make_css(s):
    def px(v):
        return "%.1fpx" % (v * s)
    return ("""
window { background-color: transparent; }
#box, #cbox { background-color: rgba(27,30,37,0.93); border: 1px solid rgba(255,255,255,0.2); border-radius: %(r)s; padding: %(p1)s %(p2)s %(p3)s %(p2)s; }
#cbox { padding: %(c1)s %(c1)s %(c2)s %(c1)s; }
#box label, #cbox label { color: #E6E9EF; font-size: %(f12)s; }
#cbox label.rnum { font-size: %(f115)s; font-weight: bold; }
#cbox label.rnone { color: #6B7280; font-size: %(f115)s; font-weight: bold; }
#cbox label.rlbl { color: #9AA3B2; font-size: %(f95)s; }
#cbox label.dots { color: #9AA3B2; font-size: %(f11)s; }
.ringcss { border: %(rt)s solid #2E333D; border-radius: 50%%; }
.ringcss.r-ok { border-color: #34D399; }
.ringcss.r-warn { border-color: #FBBF24; }
.ringcss.r-bad { border-color: #F87171; }
.ringcss.r-info { border-color: #60A5FA; }
tooltip, tooltip.background { background-color: #23262E; border: 1px solid rgba(255,255,255,0.15); border-radius: 6px; }
tooltip label { color: #E6E9EF; font-size: %(f12)s; }
#box label.dim { color: #9AA3B2; }
#box label.small { color: #9AA3B2; font-size: %(f105)s; }
#box label.head { color: #C9CED8; font-size: %(f105)s; }
#box label.foot { color: #6B7280; font-size: %(f95)s; }
#box label.dots { color: #9AA3B2; font-size: %(f11)s; }
#dots { border-radius: 4px; }
#dots:hover { background-color: #2E333D; }
progressbar trough { min-height: %(bar)s; min-width: 40px; background-color: #2E333D; background-image: none; border: none; border-radius: 0; box-shadow: none; }
progressbar progress { min-height: %(bar)s; background-image: none; background-color: #34D399; border: none; border-radius: 0; box-shadow: none; }
progressbar.warn progress { background-color: #FBBF24; }
progressbar.bad progress { background-color: #F87171; }
progressbar.info progress { background-color: #60A5FA; }
@keyframes mwglow { from { background-position: -45%% 0; } to { background-position: 145%% 0; } }
progressbar.charging progress { background-image: linear-gradient(to right, rgba(255,255,255,0), rgba(255,255,255,0.6), rgba(255,255,255,0));
  background-size: 30%% 100%%; background-repeat: no-repeat; animation: mwglow 1.8s linear infinite; }
separator.line { background-color: rgba(255,255,255,0.13); min-height: 1px; margin: %(sep)s 0 %(sep2)s 0; }
menu { background-color: #23262E; border: 1px solid rgba(255,255,255,0.15); padding: 4px 0; }
menuitem { padding: %(mi)s; }
menuitem label, menuitem arrow { color: #E6E9EF; font-size: %(f12)s; }
menuitem:hover { background-color: #3B4252; }
menuitem:hover label { color: #FFFFFF; }
menu separator { background-color: rgba(255,255,255,0.12); min-height: 1px; margin: 3px 0; }
menu check { color: #E6E9EF; }
""" % {"r": px(10), "p1": px(9), "p2": px(11), "p3": px(8), "f12": px(12), "f105": px(10.5), "f95": px(9.5), "f11": px(11),
       "f115": px(11.5), "c1": px(6), "c2": px(5), "rt": px(4),
       "bar": px(6), "sep": px(7), "sep2": px(3), "mi": "%s %s" % (px(4), px(12))}).encode("utf-8")


def run_gui(cfg, snapshot=None):
    # No GNOME/Wayland uma janela nao pode se posicionar nem ficar "sempre no topo";
    # rodando via XWayland (backend x11) as duas coisas funcionam.
    if os.environ.get("DISPLAY"):
        os.environ.setdefault("GDK_BACKEND", "x11")
    import gi
    gi.require_version("Gtk", "3.0")
    gi.require_version("Gdk", "3.0")
    from gi.repository import Gdk, GLib, Gtk, Pango
    try:                       # aneis proporcionais precisam do python3-gi-cairo; sem ele, anel inteiro na cor do farol
        gi.require_foreign("cairo")
        has_cairo = True
    except Exception:
        has_cairo = False

    os.makedirs(CFG_DIR, exist_ok=True)
    lock = open(os.path.join(CFG_DIR, "lock"), "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return 0                               # ja existe uma instancia

    state = {"ai": [], "ver": 0, "at": None, "refresh": True, "stop": False}

    def worker():
        cache = {}
        every = max(30, int(cfg.get("aiRefreshSeconds") or 120))
        next_at = 0.0       # proxima consulta pelo relogio, para atualizar logo apos a maquina voltar da suspensao
        while not state["stop"]:
            if state["refresh"] or time.time() >= next_at:
                state["refresh"] = False
                failed = True
                try:
                    if os.environ.get("MW_MOCK_AI"):          # teste: linhas de contas lidas de um arquivo
                        with open(os.environ["MW_MOCK_AI"], encoding="utf-8") as f:
                            rows = json.load(f)["rows"]
                    else:
                        rows = all_ai_usage(cfg, cache)
                    failed = any(r.get("failed") for r in rows)
                    state["ai"], state["at"] = rows, dt.datetime.now()
                    state["ver"] += 1
                    with open(STATUS_PATH, "w", encoding="utf-8") as f:   # estado da ultima consulta, para diagnostico
                        json.dump({"at": state["at"].strftime("%Y-%m-%d %H:%M:%S"), "rows": rows}, f, ensure_ascii=False, indent=2)
                except Exception:
                    pass
                next_at = time.time() + (30 if failed else every)          # se algo nao respondeu, tenta de novo em 30 s
            time.sleep(1)

    threading.Thread(target=worker, daemon=True).start()

    def level(p):
        if p is None:
            return "#6B7280", ""
        if p >= cfg["redAt"]:
            return "#F87171", "bad"
        if p >= cfg["yellowAt"]:
            return "#FBBF24", "warn"
        return "#34D399", ""

    screen = Gdk.Screen.get_default()
    prov = [None]

    win = Gtk.Window(title="Monitor")
    win.set_decorated(False)
    win.set_resizable(False)
    win.set_skip_taskbar_hint(True)
    win.set_skip_pager_hint(True)
    win.set_keep_above(bool(cfg.get("topmost", True)))
    win.stick()
    win.set_app_paintable(True)
    visual = screen.get_rgba_visual()
    if visual is not None:
        win.set_visual(visual)

    outer = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
    win.add(outer)
    box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
    box.set_name("box")
    outer.pack_start(box, False, False, 0)
    cbox = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=0)      # modo compacto: aneis
    cbox.set_name("cbox")
    cbox.set_no_show_all(True)
    outer.pack_start(cbox, False, False, 0)

    def lbl(text="", cls=None, xalign=0.0):
        l = Gtk.Label(label=text)
        l.set_xalign(xalign)
        if cls:
            l.get_style_context().add_class(cls)
        return l

    sized = []      # (widget, largura base) para reescalar

    def metric_row(name):
        h = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=6)
        n = lbl(name, "dim")
        n.set_ellipsize(Pango.EllipsizeMode.END)
        bar = Gtk.ProgressBar()
        bar.set_valign(Gtk.Align.CENTER)
        val = lbl("", None, 1.0)
        sized.extend([(n, 34), (val, 104)])
        h.pack_start(n, False, False, 0)
        h.pack_start(bar, True, True, 0)
        h.pack_start(val, False, False, 0)
        h.set_no_show_all(True)
        for w in (n, bar, val):
            w.show()
        return h, n, bar, val

    def set_bar(bar, pct, cls=None):
        ctx = bar.get_style_context()
        for c in ("warn", "bad", "info", "charging"):
            ctx.remove_class(c)
        c = cls if cls is not None else level(pct)[1]
        if c:
            ctx.add_class(c)
        bar.set_fraction(max(0.0, min(1.0, pct / 100.0)))

    cpu_row, _n, cpu_bar, cpu_val = metric_row("CPU")
    mem_row, _n, mem_bar, mem_val = metric_row("RAM")
    bat_row, _n, bat_bar, bat_val = metric_row("BAT")
    base_sized = len(sized)
    box.pack_start(cpu_row, False, False, 0)
    box.pack_start(mem_row, False, False, 0)
    box.pack_start(bat_row, False, False, 0)
    disk_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
    disk_box.set_no_show_all(True)
    box.pack_start(disk_box, False, False, 0)
    sep = Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL)
    sep.get_style_context().add_class("line")
    box.pack_start(sep, False, False, 0)
    ai_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
    box.pack_start(ai_box, False, False, 0)

    footer = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=6)
    footer.set_margin_top(4)
    dots = Gtk.EventBox()
    dots.set_name("dots")
    dots.set_tooltip_text("Opções: fonte, tamanho, o que mostrar, fechar")
    dots_lbl = lbl("•••", "dots")
    dots_lbl.set_margin_start(2)
    dots_lbl.set_margin_end(8)
    dots.add(dots_lbl)
    foot = lbl("", "foot", 1.0)
    footer.pack_start(dots, False, False, 0)
    footer.pack_start(foot, True, True, 0)
    box.pack_start(footer, False, False, 0)

    def esc(s):
        return GLib.markup_escape_text(str(s))

    # ---------------------------------------------------------- zoom e largura
    def apply_layout():
        s = round(min(2.0, max(0.8, float(cfg.get("fontScale") or 1.0))), 1)
        w = int(min(480, max(200, float(cfg.get("width") or 236))))
        cfg["fontScale"], cfg["width"] = s, w
        if prov[0] is not None:
            Gtk.StyleContext.remove_provider_for_screen(screen, prov[0])
        p = Gtk.CssProvider()
        p.load_from_data(make_css(s))
        Gtk.StyleContext.add_provider_for_screen(screen, p, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
        prov[0] = p
        box.set_size_request(int((w + 24) * s), -1)
        for wd, base in sized:
            wd.set_size_request(int(base * s), -1)
        for rg in rings.values():
            rg["area"].set_size_request(int(RING_D * s), int(RING_D * s))
            rg["sig"] = ""
        win.resize(1, 1)            # encolhe a janela ao diminuir

    def set_layout(ds=0.0, dw=0, reset_scale=False, reset_width=False):
        cfg["fontScale"] = 1.0 if reset_scale else float(cfg.get("fontScale") or 1.0) + ds
        cfg["width"] = 236 if reset_width else float(cfg.get("width") or 236) + dw
        apply_layout()
        save_cfg(cfg)

    # ---------------------------------------------------------- discos
    disk_rows = {}
    disk_info = []
    rings = {}
    RING_D, RING_T = 38, 4

    def update_disks():
        if not shown(cfg, "disk"):
            return
        now = disks()
        if [d[0] for d in now] != sorted(disk_rows, key=lambda m: (m != "/", m)):
            for ch in disk_box.get_children():
                disk_box.remove(ch)
            del sized[base_sized:]           # tira as larguras das linhas de disco antigas
            disk_rows.clear()
            for mnt, _t, _u, _f in now:
                h, n, bar, val = metric_row(mnt)
                h.show()
                disk_box.pack_start(h, False, False, 0)
                disk_rows[mnt] = (h, bar, val)
            apply_layout()
        disk_info[:] = []
        for mnt, tot, used, free in now:
            h, bar, val = disk_rows[mnt]
            p = 100.0 * used / tot
            set_bar(bar, p)
            val.set_text("%.0f/%.0f GB" % (used, tot))
            h.set_tooltip_text("%s: %.0f GB livres (%.0f%% usado)" % (mnt, free, p))
            disk_info.append((mnt, tot, used, free, p))

    def apply_visibility():
        cpu_row.set_visible(shown(cfg, "cpu"))
        mem_row.set_visible(shown(cfg, "ram"))
        disk_box.set_visible(shown(cfg, "disk"))
        win.resize(1, 1)

    # ---------------------------------------------------------- contas
    def update_ai():
        for ch in ai_box.get_children():
            ai_box.remove(ch)
        for r in state["ai"]:
            if not shown(cfg, str(r.get("name", "")).lower()):
                continue
            color = "#F87171" if r.get("alert") else level(r.get("pct"))[0]
            h = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=6)
            h.set_margin_top(4)
            name = Gtk.Label()
            name.set_xalign(0.0)
            name.set_ellipsize(Pango.EllipsizeMode.END)
            name.set_max_width_chars(1)
            plan = ' <span foreground="#6B7280" size="small"> %s</span>' % esc(r["plan"]) if r.get("plan") else ""
            name.set_markup('<span foreground="%s">●</span>  <b>%s</b>%s' % (color, esc(r["name"]), plan))
            pct = Gtk.Label()
            pct.set_markup('<span foreground="%s"><b>%s</b></span>' % (color, "%d%%" % round(r["pct"]) if r.get("pct") is not None else "—"))
            h.pack_start(name, True, True, 0)
            h.pack_end(pct, False, False, 0)
            ai_box.pack_start(h, False, False, 0)
            ls = list(r.get("lines") or [])
            for i, line in enumerate(ls):
                # linha com dois espacos no inicio = detalhe do grupo da linha anterior (ex.: limites do Antigravity)
                sub = line.startswith("  ")
                head = not sub and i + 1 < len(ls) and ls[i + 1].startswith("  ")
                l = lbl(line.strip(), "head" if head else "small")
                l.set_margin_start(29 if sub else 19)
                if head:
                    l.set_margin_top(2)
                l.set_ellipsize(Pango.EllipsizeMode.END)
                l.set_max_width_chars(1)        # ocupa a largura da janela e corta com "..."
                l.set_tooltip_text(line.strip())
                ai_box.pack_start(l, False, False, 0)
        ai_box.show_all()
        if state["at"]:
            foot.set_text("contas atualizadas às " + state["at"].strftime("%H:%M"))
        update_compact()
        win.resize(1, 1)

    # ---------------------------------------------------------- modo compacto: um anel por item
    sysv = {"cpu": 0.0, "used": 0.0, "total": 1.0, "mp": 0.0}
    order = [""]
    bat = [None]

    def update_battery():
        # bateria: so aparece em equipamento que tem uma; o brilho na barra e animacao CSS do GTK
        b = None
        if shown(cfg, "battery"):
            try:
                b = battery_info()
            except Exception:
                b = None
        if not b or not b.get("present"):
            bat[0] = None
            if bat_row.get_visible():
                bat_row.set_visible(False)
                win.resize(1, 1)
            return
        bat[0] = b
        cls = {"#F87171": "bad", "#FBBF24": "warn"}.get(battery_color(b["pct"]), "")
        set_bar(bat_bar, b["pct"], cls)
        if b.get("charging"):
            bat_bar.get_style_context().add_class("charging")
        bat_val.set_text(battery_short(b))
        bat_row.set_tooltip_text("\n".join(battery_lines(b)))
        if not bat_row.get_visible():
            bat_row.set_visible(True)
            win.resize(1, 1)
    short = {"Copilot": "Copilot", "GPT": "GPT", "Claude": "Claude", "Antigravity": "Antigr.", "OpenRouter": "OpenR."}

    def hex_rgb(h):
        return tuple(int(h[i:i + 2], 16) / 255.0 for i in (1, 3, 5))

    def draw_ring(area, cr, rg):
        import math
        s = float(cfg.get("fontScale") or 1.0)
        w, h = area.get_allocated_width(), area.get_allocated_height()
        d = min(w, h)
        t = RING_T * s
        r = (d - t) / 2.0
        cx, cy = w / 2.0, h / 2.0
        cr.set_line_width(t)
        cr.set_source_rgb(*hex_rgb("#2E333D"))
        cr.arc(cx, cy, r, 0, 2 * math.pi)
        cr.stroke()
        if rg.get("charging") and rg.get("pct") is not None:
            # bateria carregando: "liquido" enche o interior ate a altura da carga, com um brilho subindo em loop
            ri = r - t / 2.0 - 1 * s
            lv = 2 * ri * max(0.1, min(1.0, rg["pct"] / 100.0))
            bottom = cy + ri
            cr.save()
            cr.arc(cx, cy, ri, 0, 2 * math.pi)
            cr.clip()
            cr.rectangle(cx - ri, bottom - lv, 2 * ri, lv)
            cr.clip()
            cr.set_source_rgba(52 / 255.0, 211 / 255.0, 153 / 255.0, 0.30)
            cr.paint()
            try:
                import cairo
                bh = 9 * s
                ph = (time.time() % 1.8) / 1.8
                y0 = bottom - ph * (lv + bh)
                gr = cairo.LinearGradient(0, y0, 0, y0 + bh)
                gr.add_color_stop_rgba(0, 52 / 255.0, 211 / 255.0, 153 / 255.0, 0)
                gr.add_color_stop_rgba(0.5, 52 / 255.0, 211 / 255.0, 153 / 255.0, 0.6)
                gr.add_color_stop_rgba(1, 52 / 255.0, 211 / 255.0, 153 / 255.0, 0)
                cr.set_source(gr)
                cr.rectangle(cx - ri, y0, 2 * ri, bh)
                cr.fill()
            except Exception:
                pass
            cr.restore()
            cr.set_line_width(t)
        p = rg.get("pct")
        if p is not None and p > 0.5:
            p = min(100.0, p)
            cr.set_line_cap(1)          # cairo.LINE_CAP_ROUND
            cr.set_source_rgb(*hex_rgb(rg["color"]))
            a0 = -math.pi / 2
            cr.arc(cx, cy, r, a0, a0 + 2 * math.pi * min(p, 99.9) / 100.0)
            cr.stroke()
        return False

    def new_ring():
        rg = {"pct": None, "color": "#6B7280", "sig": ""}
        cell = Gtk.EventBox()
        cell.set_visible_window(False)
        v = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
        v.set_margin_start(3)
        v.set_margin_end(3)
        v.set_margin_top(1)
        v.set_margin_bottom(1)
        ov = Gtk.Overlay()
        area = Gtk.DrawingArea() if has_cairo else Gtk.Box()     # Box desenha a borda do CSS
        s = float(cfg.get("fontScale") or 1.0)
        area.set_size_request(int(RING_D * s), int(RING_D * s))
        if has_cairo:
            area.connect("draw", draw_ring, rg)
        else:
            area.get_style_context().add_class("ringcss")
        ov.add(area)
        num = lbl("", "rnum", 0.5)
        num.set_halign(Gtk.Align.CENTER)
        num.set_valign(Gtk.Align.CENTER)
        ov.add_overlay(num)
        name = lbl("", "rlbl", 0.5)
        v.pack_start(ov, False, False, 0)
        v.pack_start(name, False, False, 0)
        cell.add(v)
        cell.show_all()
        rg.update(cell=cell, area=area, num=num, name=name)
        return rg

    anim = [False]

    def animate():
        # redesenha o anel da bateria a cada 80 ms, so enquanto carrega e o modo compacto esta na tela
        rg = rings.get("battery")
        if rg and rg.get("charging") and cfg.get("compact") and has_cairo:
            rg["area"].queue_draw()
            return True
        anim[0] = False
        return False

    def set_ring(rg, it):
        rg["pct"], rg["color"] = it["pct"], it["color"]
        rg["charging"] = bool(it.get("charging"))
        if rg["charging"] and has_cairo and not anim[0]:
            anim[0] = True
            GLib.timeout_add(80, animate)
        rg["area"].queue_draw()
        if not has_cairo:
            actx = rg["area"].get_style_context()
            for c in ("r-ok", "r-warn", "r-bad", "r-info"):
                actx.remove_class(c)
            cls = {"#34D399": "r-ok", "#FBBF24": "r-warn", "#F87171": "r-bad", "#60A5FA": "r-info"}.get(it["color"])
            if cls and it["pct"] is not None and it["pct"] > 0.5:
                actx.add_class(cls)
        ctx = rg["num"].get_style_context()
        if it["pct"] is not None:
            ctx.remove_class("rnone")
            ctx.add_class("rnum")
            rg["num"].set_text("%d" % round(it["pct"]))
        else:
            ctx.remove_class("rnum")
            ctx.add_class("rnone")
            rg["num"].set_text("—")
        rg["name"].set_text(it["label"])
        sig = repr((it.get("title"), it.get("plan"), it["pct"], it["color"], it.get("lines"), it.get("foot")))
        if sig == rg["sig"]:
            return
        rg["sig"] = sig
        pct = "%d%%" % round(it["pct"]) if it["pct"] is not None else "—"
        plan = '  <span foreground="#9AA3B2" size="small">%s</span>' % esc(it["plan"]) if it.get("plan") else ""
        out = ['<b>%s</b>%s   <span foreground="%s"><b>%s</b></span>' % (esc(it["title"]), plan, it["color"], pct)]
        ls = list(it.get("lines") or [])
        for i, line in enumerate(ls):
            sub = line.startswith("  ")
            head = not sub and i + 1 < len(ls) and ls[i + 1].startswith("  ")
            colr = "#C9CED8" if head else "#9AA3B2"
            out.append('<span foreground="%s">%s%s</span>' % (colr, "    " if sub else "", esc(line.strip())))
        if it.get("foot"):
            out.append('<span foreground="#6B7280" size="small">%s</span>' % esc(it["foot"]))
        rg["cell"].set_tooltip_markup("\n".join(out))

    def compact_items():
        items = []
        if shown(cfg, "cpu"):
            items.append({"key": "cpu", "label": "CPU", "pct": sysv["cpu"], "color": level(sysv["cpu"])[0],
                          "title": "CPU", "lines": ["%d%% em uso" % round(sysv["cpu"])]})
        if shown(cfg, "ram"):
            items.append({"key": "ram", "label": "RAM", "pct": sysv["mp"], "color": level(sysv["mp"])[0], "title": "RAM",
                          "lines": [("%.1f de %.0f GB em uso" % (sysv["used"], sysv["total"])).replace(".", ",", 1)]})
        b = bat[0]
        if b:
            items.append({"key": "battery", "label": "⚡Bat." if b.get("charging") else "Bat.", "pct": float(b["pct"]),
                          "color": battery_color(b["pct"]), "title": "Bateria", "lines": battery_lines(b),
                          "charging": bool(b.get("charging"))})
        if shown(cfg, "disk"):
            for mnt, tot, used, free, p in disk_info:
                items.append({"key": "disk:" + mnt, "label": mnt if len(mnt) <= 7 else os.path.basename(mnt)[:7] or mnt[:7],
                              "pct": p, "color": level(p)[0], "title": "Disco " + mnt,
                              "lines": ["%.0f de %.0f GB usados" % (used, tot), "%.0f GB livres" % free]})
        foot = "contas atualizadas às " + state["at"].strftime("%H:%M") if state["at"] else ""
        for r in state["ai"]:
            n = str(r.get("name", ""))
            if not shown(cfg, n.lower()):
                continue
            items.append({"key": "ai:" + n, "label": short.get(n, n), "pct": r.get("pct"),
                          "color": "#F87171" if r.get("alert") else level(r.get("pct"))[0],
                          "title": n, "plan": r.get("plan"), "lines": list(r.get("lines") or []), "foot": foot})
        return items

    def update_compact():
        if not cfg.get("compact"):
            return
        items = compact_items()
        for it in items:
            if it["key"] not in rings:
                rings[it["key"]] = new_ring()
            set_ring(rings[it["key"]], it)
        keys = [it["key"] for it in items]
        if "|".join(keys) != order[0]:
            order[0] = "|".join(keys)
            for k in list(rings):
                if k not in keys:
                    del rings[k]
            for ch in cbox.get_children():
                cbox.remove(ch)
            for k in keys:
                cbox.pack_start(rings[k]["cell"], False, False, 0)
            cbox.pack_start(cdots, False, False, 0)
            win.resize(1, 1)

    def apply_mode():
        c = bool(cfg.get("compact"))
        cbox.set_orientation(Gtk.Orientation.VERTICAL if cfg.get("compactVertical") else Gtk.Orientation.HORIZONTAL)
        cdots.set_halign(Gtk.Align.CENTER)
        cdots.set_valign(Gtk.Align.CENTER)
        if c:
            box.hide()
            cbox.show()
            update_compact()
        else:
            cbox.hide()
            box.show()
        for it in width_items:
            it.set_sensitive(not c)
        if mi_compact.get_active() != c:
            mi_compact.set_active(c)
        mi_vertical.set_sensitive(c)
        win.resize(1, 1)

    def set_compact(on):
        if bool(cfg.get("compact")) == bool(on):
            return
        cfg["compact"] = bool(on)
        save_cfg(cfg)
        apply_mode()
        home["target"] = None
        place()

    def set_vertical(on):
        cfg["compactVertical"] = bool(on)
        save_cfg(cfg)
        apply_mode()

    # ---------------------------------------------------------- posicao
    # Posicao escolhida pelo usuario. Se ficar fora da tela (ex.: segundo monitor desconectado),
    # o widget vai para o canto superior esquerdo e volta sozinho quando o monitor reaparecer.
    home = {"x": int(cfg.get("left", 8)), "y": int(cfg.get("top", 8)), "dragging": False, "moved": 0.0}

    def on_configure(_w, ev):
        # durante o arrastar, a posicao nova vira a posicao escolhida
        if home["dragging"]:
            home["x"], home["y"], home["moved"] = int(ev.x), int(ev.y), time.time()
        return False

    def on_screen(x, y):
        disp = Gdk.Display.get_default()
        for i in range(disp.get_n_monitors()):
            g = disp.get_monitor(i).get_geometry()
            if g.x <= x <= g.x + g.width - 60 and g.y <= y <= g.y + g.height - 40:
                return True
        return False

    def place():
        # so move quando o destino muda (alguns gerenciadores de janela informam posicao diferente da pedida)
        x, y = (home["x"], home["y"]) if on_screen(home["x"], home["y"]) else (8, 8)
        if home.get("target") != (x, y):
            home["target"] = (x, y)
            win.move(x, y)

    def remember_pos():
        x, y = win.get_position()
        home["x"], home["y"] = int(x), int(y)
        cfg["left"], cfg["top"] = home["x"], home["y"]
        save_cfg(cfg)

    seen = [-1]
    ticks = [0]
    cpu_percent()

    def tick():
        try:
            if home["dragging"]:
                if time.time() - home["moved"] > 1.5:      # arrastar terminou
                    home["dragging"] = False
                    cfg["left"], cfg["top"] = home["x"], home["y"]
                    save_cfg(cfg)
            else:
                place()
            c = cpu_percent()
            set_bar(cpu_bar, c)
            cpu_val.set_text("%d%%" % round(c))
            total, used = mem_gb()
            set_bar(mem_bar, 100.0 * used / total)
            mem_val.set_text(("%.1f/%.0f GB" % (used, total)).replace(".", ","))
            sysv.update(cpu=c, used=used, total=total, mp=100.0 * used / total)
            update_battery()
            ticks[0] += 1
            if ticks[0] % 10 == 0:
                update_disks()
            if state["ver"] != seen[0]:
                seen[0] = state["ver"]
                update_ai()
            else:
                update_compact()
        except Exception:
            pass
        return True

    def quit_(*_a):
        state["stop"] = True
        try:
            save_cfg(cfg)
        except Exception:
            pass
        Gtk.main_quit()

    def set_autostart(on):
        if on:
            os.makedirs(os.path.dirname(AUTOSTART), exist_ok=True)
            with open(AUTOSTART, "w", encoding="utf-8") as f:
                f.write("[Desktop Entry]\nType=Application\nName=Monitor Widget\n"
                        "Exec=%s \"%s\"\nX-GNOME-Autostart-enabled=true\nX-GNOME-Autostart-Delay=5\n"
                        % (sys.executable or "python3", os.path.abspath(__file__)))
        elif os.path.exists(AUTOSTART):
            os.remove(AUTOSTART)

    # ---------------------------------------------------------- menu (botao direito ou "•••")
    menu = Gtk.Menu()

    def stay_open(item, action):
        # clique com o mouse executa a acao sem fechar o menu (para ajustar varias vezes seguidas)
        def on_release(w, _ev):
            if isinstance(w, Gtk.CheckMenuItem):
                w.set_active(not w.get_active())
            else:
                action()
            return True
        item.connect("button-release-event", on_release)

    def add_item(text, cb, check=None, keep=False, parent=None):
        it = Gtk.CheckMenuItem(label=text) if check is not None else Gtk.MenuItem(label=text)
        if check is not None:
            it.set_active(check)
            it.connect("toggled", lambda w: cb(w.get_active()))
        else:
            it.connect("activate", lambda w: cb())
        if keep:
            stay_open(it, cb)
        (parent or menu).append(it)
        return it

    def add_sep():
        menu.append(Gtk.SeparatorMenuItem())

    def toggle_top(on):
        cfg["topmost"] = on
        win.set_keep_above(on)
        save_cfg(cfg)

    def go_corner():
        home["x"], home["y"] = 8, 8
        cfg["left"], cfg["top"] = 8, 8
        save_cfg(cfg)
        place()

    def toggle_show(key, on):
        cfg.setdefault("show", {})[key] = on
        if key == "copilot":
            cfg.setdefault("copilot", {})["enabled"] = on
        if key == "antigravity":
            cfg.setdefault("antigravity", {})["enabled"] = on
        save_cfg(cfg)
        apply_visibility()
        if key in ("copilot", "gpt", "claude", "antigravity", "openrouter"):
            state["refresh"] = True
        else:
            update_disks()
        update_compact()

    mi_compact = add_item("Modo compacto (duplo clique)", set_compact, bool(cfg.get("compact")))
    mi_vertical = add_item("      Compacto na vertical", set_vertical, bool(cfg.get("compactVertical")), keep=True)
    add_sep()
    add_item("A+   Aumentar fonte", lambda: set_layout(ds=0.1), keep=True)
    add_item("A−   Diminuir fonte", lambda: set_layout(ds=-0.1), keep=True)
    add_item("      Fonte padrão", lambda: set_layout(reset_scale=True), keep=True)
    add_sep()
    width_items = [
        add_item("⇔   Janela mais larga", lambda: set_layout(dw=24), keep=True),
        add_item("⇆   Janela mais estreita", lambda: set_layout(dw=-24), keep=True),
        add_item("      Largura padrão", lambda: set_layout(reset_width=True), keep=True)]
    add_sep()
    show_item = Gtk.MenuItem(label="Mostrar")
    show_menu = Gtk.Menu()
    show_item.set_submenu(show_menu)
    for key, text in SHOW_KEYS:
        on = shown(cfg, key)
        if key == "copilot":
            on = on and bool((cfg.get("copilot") or {}).get("enabled"))
        if key == "antigravity":
            on = on and (cfg.get("antigravity") or {}).get("enabled") is not False
        add_item(text, (lambda k: lambda v: toggle_show(k, v))(key), on, keep=True, parent=show_menu)
    menu.append(show_item)
    add_sep()
    add_item("Sempre no topo", toggle_top, bool(cfg.get("topmost", True)))
    add_item("Iniciar com o sistema", set_autostart, os.path.exists(AUTOSTART))
    add_item("Atualizar contas agora", lambda: state.__setitem__("refresh", True))
    add_item("Voltar ao canto superior esquerdo", go_corner)
    add_item("Abrir config.json", lambda: subprocess.Popen(["xdg-open", CFG_PATH]))
    add_sep()
    add_item("✕   Fechar o widget", quit_)
    menu.show_all()

    def on_dots(w, ev):
        if ev.button in (1, 3):
            if cfg.get("compact"):     # no compacto o widget fica no alto da tela: menu abre para baixo
                menu.popup_at_widget(w, Gdk.Gravity.SOUTH_WEST, Gdk.Gravity.NORTH_WEST, ev)
            else:
                menu.popup_at_widget(w, Gdk.Gravity.NORTH_WEST, Gdk.Gravity.SOUTH_WEST, ev)
        return True                    # nao inicia o arrastar da janela

    cdots = Gtk.EventBox()
    cdots.set_name("dots")
    cdots.set_tooltip_text("Opções: modo completo, fonte, o que mostrar, fechar")
    cdots_lbl = lbl("•••", "dots", 0.5)
    cdots_lbl.set_margin_start(4)
    cdots_lbl.set_margin_end(4)
    cdots.add(cdots_lbl)
    cdots.show_all()
    cdots.connect("button-press-event", on_dots)
    cdots.connect("realize", lambda w: on_dots_realize(w))

    def on_dots_realize(w):
        try:
            w.get_window().set_cursor(Gdk.Cursor.new_from_name(w.get_display(), "pointer"))
        except Exception:
            pass

    dots.connect("button-press-event", on_dots)
    dots.connect("realize", on_dots_realize)

    last_click = [0.0]

    def on_press(_w, ev):
        if ev.button == 1:
            # duplo clique alterna compacto/completo (contado a mao: o arrastar do gerenciador de janelas engole o evento duplo)
            now = time.time()
            if now - last_click[0] < 0.4:
                last_click[0] = 0.0
                set_compact(not cfg.get("compact"))
                return True
            last_click[0] = now
            home["dragging"], home["moved"] = True, time.time()
            win.begin_move_drag(ev.button, int(ev.x_root), int(ev.y_root), ev.time)
        elif ev.button == 3:
            menu.popup_at_pointer(ev)
        return True

    win.add_events(Gdk.EventMask.BUTTON_PRESS_MASK)
    win.connect("button-press-event", on_press)
    win.connect("destroy", quit_)
    win.connect("configure-event", on_configure)
    apply_layout()
    win.show_all()
    apply_visibility()
    update_disks()
    apply_mode()
    place()
    GLib.timeout_add_seconds(2, tick)
    tick()

    if snapshot:
        def snap_menu():
            # teste: MW_SNAP_MENU=1 abre o menu pelo "•••" e salva tambem a imagem dele
            menu.popup_at_widget(dots, Gdk.Gravity.NORTH_WEST, Gdk.Gravity.SOUTH_WEST, None)
            show_item.select()
            return False

        def snap():
            w = win.get_window()
            pb = Gdk.pixbuf_get_from_window(w, 0, 0, w.get_width(), w.get_height())
            pb.savev(snapshot, "png", [], [])
            for name, m in (("menu", menu), ("submenu", show_menu)):
                mw_ = m.get_toplevel().get_window()
                if os.environ.get("MW_SNAP_MENU") and mw_ is not None and m.get_visible():
                    pm = Gdk.pixbuf_get_from_window(mw_, 0, 0, mw_.get_width(), mw_.get_height())
                    if pm is not None:
                        pm.savev(snapshot.replace(".png", "-%s.png" % name), "png", [], [])
            with open(snapshot + ".txt", "w") as f:
                f.write("pos=%s size=%dx%d\n" % (win.get_position(), w.get_width(), w.get_height()))
            quit_()
            return False
        if os.environ.get("MW_SNAP_MENU"):
            GLib.timeout_add_seconds(7, snap_menu)
        GLib.timeout_add_seconds(10, snap)

    Gtk.main()
    return 0


def main():
    cfg = load_cfg()
    if "--version" in sys.argv:
        print(VERSION)
        return 0
    if "--once" in sys.argv:
        cpu_percent()
        time.sleep(0.5)
        total, used = mem_gb()
        print(json.dumps({"cpu": round(cpu_percent()), "ram_gb": [round(used, 1), round(total, 1)],
                          "disks": [{"mount": m, "total_gb": round(t), "used_gb": round(u)} for m, t, u, _f in disks()],
                          "battery": battery_info(),
                          "ai": all_ai_usage(cfg, {})}, ensure_ascii=False, indent=2))
        return 0
    snap = sys.argv[sys.argv.index("--snapshot") + 1] if "--snapshot" in sys.argv else None
    return run_gui(cfg, snap)


if __name__ == "__main__":
    sys.exit(main())
