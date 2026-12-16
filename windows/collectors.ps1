# Coletores de dados do widget. Carregado tanto pela janela quanto pela thread de fundo.
# Tokens de login sao lidos apenas em memoria e enviados somente ao proprio servico que os emitiu.

function Format-Tok([double]$n) {
    if ($n -ge 1e6) { return ('{0:0.0}M' -f ($n / 1e6)) }
    if ($n -ge 1e3) { return ('{0:0}k' -f ($n / 1e3)) }
    return [string][int]$n
}

function Format-Reset([datetime]$when) {
    # $when em hora local
    $now = Get-Date
    $pt = [cultureinfo]'pt-BR'
    $txt = if ($when.Date -eq $now.Date) { $when.ToString('HH:mm') } else { $when.ToString('ddd HH:mm', $pt) }
    $d = $when - $now
    if ($d.TotalMinutes -gt 0) {
        $in = if ($d.TotalHours -ge 24) { '{0}d{1}h' -f [int][math]::Floor($d.TotalDays), $d.Hours }
              elseif ($d.TotalHours -ge 1) { '{0}h{1:00}' -f [int][math]::Floor($d.TotalHours), $d.Minutes }
              else { '{0}min' -f [int][math]::Ceiling($d.TotalMinutes) }
        $txt = "$txt (em $in)"
    }
    return $txt
}

try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch {}

# failed = o servico nao respondeu (a thread de fundo tenta de novo em 30 s)
function New-Row($name) { @{ name = $name; plan = ''; pct = $null; lines = @(); alert = $false; failed = $false } }

function Get-HttpStatus($err) { try { [int]$err.Exception.Response.StatusCode } catch { 0 } }

# ---------------------------------------------------------------- WSL
function Get-WslInfo {
    $p = Get-Process -Name vmmemWSL, vmmem -ErrorAction SilentlyContinue
    if (-not $p) { return @{ running = $false } }
    $names = @()
    try {
        $env:WSL_UTF8 = '1'
        $names = @(& wsl.exe -l --running -q 2>$null | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    } catch {}
    return @{ running = $true; distros = $names }
}

# ---------------------------------------------------------------- Bateria
# Estado rapido (percentual, tomada, carregando e a estimativa de duracao do proprio Windows) vem de
# GetSystemPowerStatus. Potencia e capacidade, para o balao, vem da WMI root\wmi (sem administrador).
if (-not ('PowerApi' -as [type])) {
    Add-Type @'
using System; using System.Runtime.InteropServices;
public static class PowerApi {
  [StructLayout(LayoutKind.Sequential)] struct SPS { public byte AC; public byte Flag; public byte Pct; public byte Saver; public int Life; public int FullLife; }
  [DllImport("kernel32.dll")] static extern bool GetSystemPowerStatus(out SPS s);
  // ac (0 fora, 1 na tomada, 255 desconhecido), flag (8 carregando, 128 sem bateria, 255 desconhecido),
  // percentual (255 desconhecido), segundos restantes estimados pelo Windows (-1 desconhecido)
  public static int[] Get() { SPS s; if (!GetSystemPowerStatus(out s)) return null; return new int[] { s.AC, s.Flag, s.Pct, s.Life }; }
}
'@
}

function Format-Dur([double]$sec) {
    $m = [int][math]::Round($sec / 60)
    if ($m -lt 60) { return "$m min" }
    return '{0}h{1:00}' -f [int][math]::Floor($m / 60), ($m % 60)
}
function Format-Watt([double]$v) { $v.ToString('0.0', [cultureinfo]'pt-BR') }

# Devolve present, pct, ac, charging, remainSec, toFullSec, watts, nowWh, fullWh, healthPct.
# -Quick: so o estado rapido (a janela chama a cada 2 s). Sem -Quick tambem le potencia e capacidade,
# com a potencia em media do ultimo minuto (a leitura instantanea oscila muito).
# MW_MOCK_BATTERY=arquivo.json (testes): bateria lida do arquivo.
function Get-BatteryInfo([switch]$Quick) {
    if ($env:MW_MOCK_BATTERY) {
        $m = Get-Content $env:MW_MOCK_BATTERY -Raw -Encoding UTF8 | ConvertFrom-Json; $h = @{}
        foreach ($p in $m.PSObject.Properties) { $h[$p.Name] = $p.Value }
        return $h
    }
    $s = [PowerApi]::Get()
    if (-not $s -or ($s[1] -band 128) -or $s[1] -eq 255 -or $s[2] -gt 100) { return @{ present = $false } }
    $b = @{ present = $true; pct = [double]$s[2]; ac = ($s[0] -eq 1); charging = [bool]($s[1] -band 8)
            remainSec = $null; toFullSec = $null; watts = $null; nowWh = $null; fullWh = $null; healthPct = $null }
    if (-not $b.ac -and $s[3] -gt 0) { $b.remainSec = [double]$s[3] }
    if ($Quick) { return $b }

    try {
        $st = @(Get-CimInstance -Namespace root\wmi -ClassName BatteryStatus -ErrorAction Stop)
        $now = [double]($st | Measure-Object RemainingCapacity -Sum).Sum
        if ($now -gt 0) { $b.nowWh = $now / 1000 }
        $rate = [double]$(if ($b.charging) { ($st | Measure-Object ChargeRate -Sum).Sum } else { ($st | Measure-Object DischargeRate -Sum).Sum })
        $t = [datetime]::UtcNow
        # pscustomobject (e nao hashtable): o Measure-Object do Windows PowerShell 5.1 nao le chaves de hashtable
        $global:MwBatRates = @(@($global:MwBatRates) | Where-Object { $_ -and ($t - $_.t).TotalSeconds -le 60 -and $_.c -eq $b.charging }) + @([pscustomobject]@{ t = $t; c = $b.charging; r = $rate })
        $avg = (@($global:MwBatRates) | Where-Object { $_.r -gt 0 } | Measure-Object r -Average).Average
        if ($avg -gt 0) { $b.watts = $avg / 1000 }
    } catch {}
    try {
        $full = [double](@(Get-CimInstance -Namespace root\wmi -ClassName BatteryFullChargedCapacity -ErrorAction Stop) | Measure-Object FullChargedCapacity -Sum).Sum
        if ($full -gt 0) { $b.fullWh = $full / 1000 }
    } catch {}
    # capacidade de fabrica: nem todo equipamento informa; tenta uma vez so
    if ($null -eq $global:MwBatDesign) {
        $global:MwBatDesign = 0.0
        try { $global:MwBatDesign = [double](@(Get-CimInstance -Namespace root\wmi -ClassName BatteryStaticData -ErrorAction Stop) | Measure-Object DesignedCapacity -Sum).Sum } catch {}
    }
    if ($global:MwBatDesign -gt 0 -and $b.fullWh) { $b.healthPct = [math]::Min(100.0, 100 * $b.fullWh * 1000 / $global:MwBatDesign) }
    if ($b.charging -and $b.watts -and $b.fullWh -and $b.nowWh -and $b.fullWh -gt $b.nowWh) { $b.toFullSec = 3600 * ($b.fullWh - $b.nowWh) / $b.watts }
    return $b
}

# Texto curto da linha (ex.: "31% · 2h45", "⚡ 54% · 1h10") e texto do balao.
function Get-BatteryShort($b) {
    $t = '{0:0}%' -f [double]$b.pct
    if ($b.charging) { $t = '⚡ ' + $t; if ($b.toFullSec) { $t += ' · ' + (Format-Dur $b.toFullSec) } }
    elseif ($b.ac) { if ([double]$b.pct -lt 99) { $t += ' · na tomada' } }
    elseif ($b.remainSec) { $t += ' · ' + (Format-Dur $b.remainSec) }
    return $t
}
function Get-BatteryLines($b) {
    $lines = @()
    if ($b.charging) {
        $lines += $(if ($b.toFullSec) { 'Carregando · cheia em ~' + (Format-Dur $b.toFullSec) } else { 'Carregando · calculando o tempo…' })
        if ($b.toFullSec -and [double]$b.pct -ge 80) { $lines += 'perto do fim a carga fica mais lenta' }
        if ($b.watts) { $lines += 'potência de carga: ' + (Format-Watt $b.watts) + ' W' }
    } elseif ($b.ac) {
        if ([double]$b.pct -ge 99) { $lines += 'Na tomada · carregada' }
        else { $lines += 'Na tomada · sem carregar'; $lines += 'limite de carga do fabricante (ex.: modo conservação)' }
    } else {
        $lines += $(if ($b.remainSec) { 'Na bateria · restam ~' + (Format-Dur $b.remainSec) } else { 'Na bateria · calculando o tempo…' })
        if ($b.watts) { $lines += 'consumo atual: ' + (Format-Watt $b.watts) + ' W' }
    }
    if ($b.nowWh -and $b.fullWh) { $lines += (Format-Watt $b.nowWh) + ' de ' + (Format-Watt $b.fullWh) + ' Wh' }
    if ($b.healthPct) { $lines += 'saúde: {0:0}% da capacidade original' -f [double]$b.healthPct }
    return $lines
}
function Get-BatteryColor($pct) {
    if ([double]$pct -le 15) { return '#F87171' }
    if ([double]$pct -le 30) { return '#FBBF24' }
    return '#34D399'
}

# ---------------------------------------------------------------- GPT (Codex / ChatGPT)
function Get-CodexUsage($cfg) {
    $row = New-Row 'GPT'
    $path = Join-Path $HOME '.codex\auth.json'
    if (-not (Test-Path $path)) { $row.lines = @('Codex sem login nesta máquina'); return $row }
    try {
        $a = Get-Content $path -Raw | ConvertFrom-Json
        $h = @{ Authorization = "Bearer $($a.tokens.access_token)"; 'chatgpt-account-id' = $a.tokens.account_id }
        $r = Invoke-RestMethod -Uri 'https://chatgpt.com/backend-api/wham/usage' -Headers $h -UserAgent 'codex-cli' -TimeoutSec 20
    } catch {
        $code = Get-HttpStatus $_
        if ($code -in 401, 403) { $row.lines = @('login expirado — abra o Codex') } else { $row.lines = @('sem resposta do ChatGPT'); $row.failed = $true }
        return $row
    }
    $row.plan = [string]$r.plan_type
    $pcts = @()
    foreach ($w in @($r.rate_limit.primary_window, $r.rate_limit.secondary_window)) {
        if (-not $w) { continue }
        $label = if ($w.limit_window_seconds -ge 6 * 86400) { 'semana' } elseif ($w.limit_window_seconds -ge 86400) { '{0}d' -f [int]($w.limit_window_seconds / 86400) } else { '{0}h' -f [int]($w.limit_window_seconds / 3600) }
        $reset = [DateTimeOffset]::FromUnixTimeSeconds([long]$w.reset_at).LocalDateTime
        $row.lines += ('{0}: {1}% · renova {2}' -f $label, [int]$w.used_percent, (Format-Reset $reset))
        $pcts += [double]$w.used_percent
    }
    if ($pcts.Count) { $row.pct = ($pcts | Measure-Object -Maximum).Maximum }
    if ($r.rate_limit.limit_reached) { $row.pct = 100; $row.alert = $true; $row.lines += 'LIMITE ATINGIDO' }
    if ($r.credits -and $r.credits.has_credits) { $row.lines += "créditos: $($r.credits.balance)" }
    return $row
}

# ---------------------------------------------------------------- Claude
function Read-ClaudeTranscript($file) {
    $items = [System.Collections.Generic.List[object]]::new()
    $fs = [System.IO.FileStream]::new($file, 'Open', 'Read', 'ReadWrite, Delete')
    $sr = [System.IO.StreamReader]::new($fs)
    try {
        while ($null -ne ($line = $sr.ReadLine())) {
            if (-not $line.Contains('"output_tokens"')) { continue }
            $mt = [regex]::Match($line, '"timestamp":"([^"]+)"'); if (-not $mt.Success) { continue }
            $mi = [regex]::Match($line, '"id":"(msg_[^"]+)"')
            $tok = 0L
            foreach ($k in 'input_tokens', 'cache_creation_input_tokens', 'output_tokens') {
                $m = [regex]::Match($line, '"' + $k + '":(\d+)'); if ($m.Success) { $tok += [long]$m.Groups[1].Value }
            }
            $t = [datetime]::Parse($mt.Groups[1].Value, [cultureinfo]::InvariantCulture, 'AdjustToUniversal, AssumeUniversal')
            $id = if ($mi.Success) { $mi.Groups[1].Value } else { "$file|$($items.Count)" }
            $items.Add([pscustomobject]@{ id = $id; t = $t; tok = $tok })
        }
    } finally { $sr.Dispose(); $fs.Dispose() }
    return $items
}

function Test-ClaudeTokenExpired($oauth) {
    $exp = 0.0; try { $exp = [double]$oauth.expiresAt } catch {}
    return ($exp -gt 0 -and [DateTimeOffset]::FromUnixTimeMilliseconds([long]$exp) -lt [DateTimeOffset]::UtcNow.AddMinutes(2))
}

# "claude auth status" faz o Claude Code renovar o proprio login (nao gasta uso); no maximo uma tentativa a cada 10 min.
function Update-ClaudeLogin {
    if ($global:MwLastRenew -and ([datetime]::UtcNow - $global:MwLastRenew).TotalMinutes -lt 10) { return $false }
    $global:MwLastRenew = [datetime]::UtcNow
    try {
        $psi = [System.Diagnostics.ProcessStartInfo]::new()
        $exe = Join-Path $HOME '.local\bin\claude.exe'
        if (Test-Path $exe) { $psi.FileName = $exe; $psi.Arguments = 'auth status' }
        else { $psi.FileName = "$env:ComSpec"; $psi.Arguments = '/c claude auth status' }
        $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
        $p = [System.Diagnostics.Process]::Start($psi)
        if (-not $p.WaitForExit(30000)) { try { $p.Kill() } catch {}; return $false }
        return $true
    } catch { return $false }
}

function Get-ClaudeUsage($cfg, $cache) {
    $row = New-Row 'Claude'; $expired = $false; $o = $null

    # 1) Login do Claude Code CLI, se existir: uso oficial da assinatura (5h / 7 dias).
    try {
        $cp = Join-Path $HOME '.claude\.credentials.json'
        if (Test-Path $cp) {
            $o = (Get-Content $cp -Raw | ConvertFrom-Json).claudeAiOauth
            # login vencido: pede ao proprio Claude Code para renovar e le de novo
            if ($o -and $o.accessToken -and (Test-ClaudeTokenExpired $o) -and (Update-ClaudeLogin)) {
                $o = (Get-Content $cp -Raw | ConvertFrom-Json).claudeAiOauth
            }
            if ($o -and $o.accessToken) {
                $r = Invoke-RestMethod -Uri 'https://api.anthropic.com/api/oauth/usage' -TimeoutSec 20 -UserAgent 'usage-widget' -Headers @{ Authorization = "Bearer $($o.accessToken)"; 'anthropic-beta' = 'oauth-2025-04-20' }
                $pcts = @()
                foreach ($pair in @(@('5h', $r.five_hour), @('semana', $r.seven_day))) {
                    $w = $pair[1]; if (-not $w -or $null -eq $w.utilization) { continue }
                    $l = '{0}: {1}%' -f $pair[0], [int]$w.utilization
                    if ($w.resets_at) { $l += ' · renova ' + (Format-Reset ([datetime]$w.resets_at).ToLocalTime()) }
                    $row.lines += $l; $pcts += [double]$w.utilization
                }
                foreach ($lim in @($r.limits | Where-Object { $_.kind -eq 'weekly_scoped' -and $_.scope.model.display_name })) {
                    $row.lines += ('semana {0}: {1}%' -f $lim.scope.model.display_name, [int]$lim.percent); $pcts += [double]$lim.percent
                }
                if ($pcts.Count) {
                    $row.pct = ($pcts | Measure-Object -Maximum).Maximum
                    $row.plan = [string]$o.subscriptionType
                    return $row
                }
            }
        }
    } catch {
        # com login vencido o servico responde 429 em vez de 401
        $code = Get-HttpStatus $_
        if ($code -in 401, 403 -or ($o -and (Test-ClaudeTokenExpired $o))) { $expired = $true } else { $row.failed = $true }
    }

    # 2) Sem login legivel: estimativa pelas transcricoes locais do Claude Code (blocos de 5h).
    $dir = Join-Path $HOME '.claude\projects'
    if (-not (Test-Path $dir)) { $row.lines = @('sem login do Claude Code nesta máquina'); return $row }
    $nowU = [datetime]::UtcNow
    $byId = @{}
    foreach ($f in Get-ChildItem $dir -Recurse -Filter *.jsonl -ErrorAction SilentlyContinue) {
        if ($f.LastWriteTimeUtc -lt $nowU.AddDays(-8)) { continue }
        $c = $cache[$f.FullName]
        if (-not $c -or $c.len -ne $f.Length) {
            try { $c = @{ len = $f.Length; items = (Read-ClaudeTranscript $f.FullName) }; $cache[$f.FullName] = $c } catch { continue }
        }
        foreach ($i in $c.items) { $byId[$i.id] = $i }   # ultima ocorrencia de cada mensagem vence
    }
    $all = @($byId.Values | Where-Object { $_.t -gt $nowU.AddDays(-8) } | Sort-Object t)
    $blocks = @(); $cur = $null; $last = [datetime]::MinValue
    foreach ($e in $all) {
        if (-not $cur -or $e.t -ge $cur.end -or ($e.t - $last).TotalHours -ge 5) {
            $start = [datetime]::new($e.t.Year, $e.t.Month, $e.t.Day, $e.t.Hour, 0, 0, [DateTimeKind]::Utc)
            $cur = @{ start = $start; end = $start.AddHours(5); tok = 0L }; $blocks += $cur
        }
        $cur.tok += $e.tok; $last = $e.t
    }
    $week = ($all | Where-Object { $_.t -gt $nowU.AddDays(-7) } | Measure-Object tok -Sum).Sum
    $active = $blocks | Where-Object { $_.end -gt $nowU } | Select-Object -Last 1
    $limit = [double]$cfg.claude.blockTokenLimit
    $row.plan = 'local'
    if ($active) {
        $row.lines += ('bloco 5h: {0} tok · renova {1}' -f (Format-Tok $active.tok), (Format-Reset $active.end.ToLocalTime()))
        if ($limit -gt 0) { $row.pct = [math]::Min(100.0, 100 * $active.tok / $limit) }
    } else {
        $row.lines += 'bloco 5h: livre (sem uso recente)'
        if ($limit -gt 0) { $row.pct = 0 }
    }
    $row.lines += ('7 dias: {0} tok' -f (Format-Tok $week))
    if ($row.failed) { $row.lines += 'uso oficial sem resposta — tentando de novo' }
    if ($expired) { $row.lines += 'login expirado — abra o Claude Code (claude)' }
    elseif (-not ($o -and $o.accessToken)) {
        # o Claude Code apaga os tokens e marca loginEnded quando o login acaba
        # (time_limit = prazo maximo do login atingido; nao da para renovar sozinho)
        $ended = if ($o) { [string]$o.loginEnded } else { '' }
        if ($ended -eq 'time_limit') { $row.lines += 'login venceu (prazo máximo) — rode: claude auth login' }
        elseif ($ended) { $row.lines += 'login encerrado — rode: claude auth login' }
        else { $row.lines += 'sem login — rode: claude auth login' }
    }
    return $row
}

# ---------------------------------------------------------------- Copilot
if (-not ('CredStore' -as [type])) {
    Add-Type @'
using System; using System.Runtime.InteropServices; using System.Collections.Generic;
public static class CredStore {
  [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] struct CRED { public uint Flags; public uint Type; public string TargetName; public string Comment; public long LastWritten; public uint BlobSize; public IntPtr Blob; public uint Persist; public uint AttrCount; public IntPtr Attrs; public string Alias; public string UserName; }
  [DllImport("advapi32.dll", CharSet=CharSet.Unicode, SetLastError=true)] static extern bool CredEnumerate(string filter, uint flags, out uint count, out IntPtr creds);
  [DllImport("advapi32.dll")] static extern void CredFree(IntPtr p);
  // Credenciais do usuario atual cujo nome contem o texto dado (nome -> segredo em bytes).
  public static List<KeyValuePair<string,byte[]>> Find(string contains) {
    var o = new List<KeyValuePair<string,byte[]>>(); uint n; IntPtr p;
    if (!CredEnumerate(null, 0, out n, out p)) return o;
    try { for (int i = 0; i < n; i++) { var c = (CRED)Marshal.PtrToStructure(Marshal.ReadIntPtr(p, i * IntPtr.Size), typeof(CRED)); if (c.TargetName == null || c.TargetName.IndexOf(contains, StringComparison.OrdinalIgnoreCase) < 0) continue; var b = new byte[c.BlobSize]; if (c.BlobSize > 0) Marshal.Copy(c.Blob, b, 0, (int)c.BlobSize); o.Add(new KeyValuePair<string,byte[]>(c.TargetName, b)); } }
    finally { CredFree(p); }
    return o;
  }
}
'@
}
function Get-CopilotUsage($cfg) {
    if (-not $cfg.copilot.enabled) { return $null }   # desligado (menu > Mostrar > Copilot)
    $row = New-Row 'Copilot'
    $tok = $null
    if ("$($cfg.copilot.source)" -eq 'git') {
        # conta do GitHub guardada pelo git (Git Credential Manager)
        try {
            $env:GIT_TERMINAL_PROMPT = '0'; $env:GCM_INTERACTIVE = 'never'
            $out = "protocol=https`nhost=github.com`n`n" | & git credential fill 2>$null
            $tok = ($out | Where-Object { $_ -like 'password=*' } | Select-Object -First 1) -replace '^password=', ''
        } catch {}
        if (-not $tok) { $row.lines = @('sem credencial do GitHub no git'); return $row }
    } else {
        # conta logada no app GitHub Copilot (Gerenciador de Credenciais do Windows)
        try {
            $c = [CredStore]::Find('github-copilot-app') | Select-Object -First 1
            if ($c) {
                $b = $c.Value
                $isUtf16 = $b.Length -ge 2 -and $b[1] -eq 0
                $tok = if ($isUtf16) { [Text.Encoding]::Unicode.GetString($b) } else { [Text.Encoding]::UTF8.GetString($b) }
                $tok = $tok.Trim([char]0, ' ')
            }
        } catch {}
        if (-not $tok) { $row.lines = @('app GitHub Copilot sem login'); return $row }
    }
    try {
        $r = Invoke-RestMethod -Uri 'https://api.github.com/copilot_internal/user' -TimeoutSec 20 -UserAgent 'usage-widget' -Headers @{ Authorization = "token $tok" }
    } catch {
        if ((Get-HttpStatus $_) -in 401, 403, 404) { $row.lines = @('GitHub recusou a consulta de cota') } else { $row.lines = @('sem resposta do GitHub'); $row.failed = $true }
        return $row
    }
    $row.plan = if ("$($r.access_type_sku)" -like 'free*') { 'free' } else { [string]$r.copilot_plan }
    if ($r.login) { $row.lines += "conta: $($r.login)" }
    $pcts = @(); $unl = @()
    foreach ($pair in @(@('premium', 'premium_interactions'), @('chat', 'chat'), @('completions', 'completions'))) {
        $q = $r.quota_snapshots.($pair[1]); if (-not $q) { continue }
        if ($q.unlimited) { $unl += $pair[0]; $pcts += 0; continue }
        if ([double]$q.entitlement -le 0) { continue }   # cota inexistente neste plano
        $used = [math]::Max(0.0, 100 - [double]$q.percent_remaining)
        $row.lines += ('{0}: {1}% · restam {2}/{3}' -f $pair[0], [int]$used, [int]$q.remaining, [int]$q.entitlement)
        $pcts += $used
    }
    if ($unl.Count) { $row.lines += 'ilimitado: ' + ($unl -join ', ') }
    if ($pcts.Count) { $row.pct = ($pcts | Measure-Object -Maximum).Maximum }
    $rd =if ($r.quota_reset_date_utc) { ([datetime]$r.quota_reset_date_utc).ToLocalTime() } elseif ($r.quota_reset_date) { [datetime]$r.quota_reset_date } else { $null }
    if ($rd) { $row.lines += 'renova ' + (Format-Reset $rd) }
    if (-not $row.lines.Count) { $row.lines = @('sem dados de cota') }
    return $row
}

# ---------------------------------------------------------------- Antigravity (Google)
# Login do Antigravity CLI (agy), guardado no Gerenciador de Credenciais como "gemini:antigravity".
# Dois limites independentes: modelos do Google (cota por modelo) e modelos de terceiros
# (Claude / GPT-OSS), que dividem um limite de 5h e um semanal ligado ao plano.
function Read-AntigravityLogin {
    $c = [CredStore]::Find('gemini:antigravity') | Select-Object -First 1
    if (-not $c) { return $null }
    $t = [Text.Encoding]::UTF8.GetString($c.Value).Trim([char]0)
    $j = $t | ConvertFrom-Json
    $exp = $null
    $m = [regex]::Match($t, '"expiry"\s*:\s*"([^"]+)"')
    if ($m.Success) { try { $exp = [DateTimeOffset]::Parse($m.Groups[1].Value, [cultureinfo]::InvariantCulture).UtcDateTime } catch {} }
    return @{ token = [string]$j.token.access_token; expiry = $exp }
}

# Rodar "agy models" faz o proprio CLI renovar o login (nao gasta cota); no maximo uma tentativa a cada 10 min.
function Update-AntigravityLogin {
    if ($global:MwLastAgy -and ([datetime]::UtcNow - $global:MwLastAgy).TotalMinutes -lt 10) { return $false }
    $global:MwLastAgy = [datetime]::UtcNow
    try {
        $exe = (Get-Command agy -ErrorAction SilentlyContinue | Select-Object -First 1).Source
        if (-not $exe) { return $false }
        $psi = [System.Diagnostics.ProcessStartInfo]::new($exe, 'models')
        $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
        $p = [System.Diagnostics.Process]::Start($psi)
        [void]$p.StandardOutput.ReadToEndAsync(); [void]$p.StandardError.ReadToEndAsync()
        if (-not $p.WaitForExit(60000)) { try { $p.Kill() } catch {}; return $false }
        return $true
    } catch { return $false }
}

function Get-AntigravityUsage($cfg) {
    $row = New-Row 'Antigravity'
    if ($cfg.antigravity -and $cfg.antigravity.enabled -eq $false) { return $null }
    $login = $null; try { $login = Read-AntigravityLogin } catch {}
    if (-not $login -or -not $login.token) { return $null }    # sem Antigravity nesta maquina: nao mostra a linha
    if ($login.expiry -and $login.expiry -lt [datetime]::UtcNow.AddMinutes(2) -and (Update-AntigravityLogin)) {
        try { $login = Read-AntigravityLogin } catch {}
    }
    $base = 'https://cloudcode-pa.googleapis.com/v1internal:'
    $h = @{ Authorization = "Bearer $($login.token)" }
    function AgPost($method, $body) { Invoke-RestMethod -Method Post -Uri ($base + $method) -Headers $h -ContentType 'application/json' -Body $body -TimeoutSec 20 -UserAgent 'antigravity' }
    try {
        $acct = AgPost 'loadCodeAssist' '{"metadata":{"ideType":"ANTIGRAVITY","pluginType":"GEMINI"}}'
        $proj = $acct.cloudaicompanionProject; if ($proj -is [pscustomobject]) { $proj = $proj.id }
        $pb = if ($proj) { '{"project":"' + $proj + '"}' } else { '{}' }
        $models = AgPost 'fetchAvailableModels' $pb
        $summary = $null; try { $summary = AgPost 'retrieveUserQuotaSummary' $pb } catch {}
    } catch {
        if ((Get-HttpStatus $_) -in 401, 403) { $row.lines = @('login expirado — rode: agy') } else { $row.lines = @('sem resposta do Google'); $row.failed = $true }
        return $row
    }
    $row.plan = if ($acct.paidTier.name) { ([string]$acct.paidTier.name) -replace '^Google\s+', '' } else { [string]$acct.currentTier.name }
    $pcts = @()

    # 1) modelos do Google: cota por modelo; mostra o mais consumido
    $g = @(foreach ($p in $models.models.PSObject.Properties) {
        $m = $p.Value
        if ("$($m.modelProvider)" -ne 'MODEL_PROVIDER_GOOGLE' -or -not $m.displayName -or $m.isInternal -or -not $m.quotaInfo -or -not $m.quotaInfo.resetTime) { continue }
        $f = 1.0; if ($null -ne $m.quotaInfo.remainingFraction) { $f = [double]$m.quotaInfo.remainingFraction }
        [pscustomobject]@{ name = [string]$m.displayName; used = [math]::Round(100 * (1 - $f)); reset = ([datetime]$m.quotaInfo.resetTime).ToLocalTime() }
    })
    if ($g.Count) {
        $top = $g | Sort-Object used, @{ e = { $_.reset } } -Descending | Select-Object -First 1
        $row.lines += 'Google (Gemini)'
        $l = '  uso: {0}% · renova {1}' -f $top.used, (Format-Reset $top.reset)
        $row.lines += $l
        if ($top.used -gt 0) { $row.lines += ('  mais usado: {0}' -f $top.name) }
        $pcts += $top.used
    }

    # 2) grupos com limite compartilhado (hoje: Claude e GPT-OSS), com janelas de 5h e semanal
    foreach ($grp in @($summary.groups)) {
        if (-not $grp) { continue }
        $label = (([string]$grp.displayName) -replace '\s+models?$', '' -replace '\s+and\s+', '/')
        $row.lines += "$label (terceiros)"
        foreach ($b in @($grp.buckets | Sort-Object { if ($_.window -eq '5h') { 0 } else { 1 } })) {
            $f = 1.0; if ($null -ne $b.remainingFraction) { $f = [double]$b.remainingFraction }
            $used = [math]::Round(100 * (1 - $f))
            $win = switch ("$($b.window)") { 'weekly' { 'semana' } 'daily' { 'dia' } default { "$($b.window)" } }
            $l = '  {0}: {1}%' -f $win, $used
            if ($b.resetTime) { $l += ' · renova ' + (Format-Reset ([datetime]$b.resetTime).ToLocalTime()) }
            $row.lines += $l; $pcts += $used
        }
    }
    if ($pcts.Count) { $row.pct = ($pcts | Measure-Object -Maximum).Maximum }
    if ($row.pct -ge 100) { $row.alert = $true }
    if (-not $row.lines.Count) { $row.lines = @('sem dados de cota') }
    return $row
}

# ---------------------------------------------------------------- OpenRouter
# Chave de API na variavel OPENROUTER_API_KEY (do processo ou do usuario). Sem chave, a linha nao aparece.
function Format-Usd($v) { '$' + ([double]$v).ToString('0.00', [cultureinfo]::InvariantCulture) }

function Get-OpenRouterUsage($cfg) {
    $key = $env:OPENROUTER_API_KEY
    if (-not $key) { try { $key = [Environment]::GetEnvironmentVariable('OPENROUTER_API_KEY', 'User') } catch {} }
    if (-not $key) { return $null }
    $row = New-Row 'OpenRouter'
    $h = @{ Authorization = "Bearer $key" }
    try { $d = (Invoke-RestMethod -Uri 'https://openrouter.ai/api/v1/key' -Headers $h -TimeoutSec 20 -UserAgent 'usage-widget').data }
    catch {
        if ((Get-HttpStatus $_) -in 401, 403) { $row.lines = @('chave inválida (OPENROUTER_API_KEY)') } else { $row.lines = @('sem resposta do OpenRouter'); $row.failed = $true }
        return $row
    }
    $row.plan = if ($d.is_free_tier) { 'free' } else { 'pago' }
    $pcts = @()
    $resetPt = @{ daily = 'diário'; weekly = 'semanal'; monthly = 'mensal' }

    # limite de gasto da chave (USD), se definido
    if ($null -ne $d.limit -and [double]$d.limit -gt 0) {
        $lim = [double]$d.limit; $rem = if ($null -ne $d.limit_remaining) { [double]$d.limit_remaining } else { $lim - [double]$d.usage }
        $used = [math]::Max(0.0, $lim - $rem)
        $l = 'limite: {0} de {1}' -f (Format-Usd $used), (Format-Usd $lim)
        if ($d.limit_reset) { $r = [string]$d.limit_reset; $l += ' · ' + $(if ($resetPt[$r]) { $resetPt[$r] } else { $r }) }
        $row.lines += $l; $pcts += 100 * $used / $lim
    } elseif ($d.effective_budget -and [double]$d.effective_budget.limit_usd -gt 0) {
        # orcamento definido na conta/organizacao
        $b = $d.effective_budget; $lim = [double]$b.limit_usd; $used = [double]$b.spend_usd
        $l = 'orçamento: {0} de {1}' -f (Format-Usd $used), (Format-Usd $lim)
        if ($b.resets_at) { $l += ' · renova ' + (Format-Reset ([datetime]$b.resets_at).ToLocalTime()) }
        $row.lines += $l; $pcts += 100 * $used / $lim
    }

    # saldo de creditos: so responde para chave de gerenciamento; com chave comum e ignorado
    try {
        $c = (Invoke-RestMethod -Uri 'https://openrouter.ai/api/v1/credits' -Headers $h -TimeoutSec 15 -UserAgent 'usage-widget').data
        if ([double]$c.total_credits -gt 0) {
            $row.lines += ('saldo: {0} de {1}' -f (Format-Usd ([double]$c.total_credits - [double]$c.total_usage)), (Format-Usd $c.total_credits))
            if (-not $pcts.Count) { $pcts += 100 * [double]$c.total_usage / [double]$c.total_credits }
        }
    } catch {}

    # gasto recente (USD)
    $row.lines += ('gasto: hoje {0} · semana {1} · mês {2}' -f (Format-Usd $d.usage_daily), (Format-Usd $d.usage_weekly), (Format-Usd $d.usage_monthly))

    # cota diaria de modelos gratuitos (":free"), renova 00:00 UTC
    $f = $d.free_model_daily_requests
    if ($f -and [double]$f.limit -gt 0) {
        $midnight = [datetime]::SpecifyKind([datetime]::UtcNow.Date.AddDays(1), [DateTimeKind]::Utc).ToLocalTime()
        $row.lines += ('grátis: {0}/{1} req · renova {2}' -f [int]$f.used, [int]$f.limit, (Format-Reset $midnight))
        if (-not $pcts.Count) { $pcts += 100 * [double]$f.used / [double]$f.limit }
    }
    if ($pcts.Count) { $row.pct = [math]::Min(100.0, ($pcts | Measure-Object -Maximum).Maximum) }
    if ($row.pct -ge 100) { $row.alert = $true }
    return $row
}

function Get-AllAiUsage($cfg, $cache) {
    $rows = @()
    $all = @(
        @('copilot', { Get-CopilotUsage $cfg }), @('gpt', { Get-CodexUsage $cfg }), @('claude', { Get-ClaudeUsage $cfg $cache }),
        @('antigravity', { Get-AntigravityUsage $cfg }), @('openrouter', { Get-OpenRouterUsage $cfg })
    )
    foreach ($p in $all) {
        if ($cfg.show -and $cfg.show.($p[0]) -eq $false) { continue }   # escondido no menu: nem consulta
        try { $r = & $p[1]; if ($r) { $rows += $r } } catch { }
    }
    return $rows
}
