# Gera os zips de distribuicao em dist/:
#   MonitorWidget-Windows-<versao>.zip   (arquivos na raiz do zip)
#   MonitorWidget-Ubuntu-<versao>.zip    (pasta MonitorWidget-Ubuntu/, scripts com permissao de execucao)
# Confere antes se a versao e a mesma em todos os arquivos e se a codificacao de cada um esta certa.
# Uso: pwsh -File scripts\build.ps1      (funciona tambem no Windows PowerShell 5.1)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$win = Join-Path $repo 'windows'
$ubu = Join-Path $repo 'ubuntu'
$dist = Join-Path $repo 'dist'

function Read-Text($path) { [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8) }
function Get-Match($path, $pattern) {
    $m = [regex]::Match((Read-Text $path), $pattern)
    if (-not $m.Success) { throw "Versao nao encontrada em $path" }
    return $m.Groups[1].Value
}

# ---- versao: igual em todos os lugares
$ver = Get-Match (Join-Path $win 'instalar.ps1') "\`$version\s*=\s*'([0-9.]+)'"
$checks = @{
    'ubuntu/monitor_widget.py (VERSION)' = Get-Match (Join-Path $ubu 'monitor_widget.py') 'VERSION\s*=\s*"([0-9.]+)"'
    'windows/LEIAME.txt'                 = Get-Match (Join-Path $win 'LEIAME.txt') 'MONITOR WIDGET ([0-9.]+)'
    'ubuntu/LEIAME.txt'                  = Get-Match (Join-Path $ubu 'LEIAME.txt') 'MONITOR WIDGET ([0-9.]+)'
    'windows/widget.ps1 (cabecalho)'     = Get-Match (Join-Path $win 'widget.ps1') 'Monitor Widget ([0-9.]+)'
    'ubuntu/monitor_widget.py (cabecalho)' = Get-Match (Join-Path $ubu 'monitor_widget.py') 'Monitor Widget ([0-9.]+)'
}
$short = ($ver -split '\.')[0..1] -join '.'
$bad = $checks.GetEnumerator() | Where-Object { $_.Value -ne $ver -and $_.Value -ne $short }
if ($bad) { $bad | ForEach-Object { Write-Host "Versao diferente em $($_.Key): $($_.Value) (esperado $ver)" -ForegroundColor Red }; exit 1 }
if (-not (Select-String -Path (Join-Path $repo 'CHANGELOG.md') -Pattern "## \[$([regex]::Escape($ver))\]" -Quiet)) {
    Write-Host "Aviso: CHANGELOG.md nao tem a secao [$ver]" -ForegroundColor Yellow
}

# ---- codificacao: Windows com BOM e CRLF, Ubuntu sem BOM e com LF
$winFiles = 'instalar.cmd', 'desinstalar.cmd', 'instalar.ps1', 'widget.ps1', 'collectors.ps1', 'LEIAME.txt'
$ubuFiles = 'monitor_widget.py', 'instalar.sh', 'LEIAME.txt'
$errors = @()
foreach ($f in $winFiles) {
    $b = [IO.File]::ReadAllBytes((Join-Path $win $f)); $t = [Text.Encoding]::UTF8.GetString($b)
    $bom = $b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF
    if ($f -notlike '*.cmd' -and -not $bom) { $errors += "windows/$f sem BOM UTF-8" }
    if ($f -like '*.cmd' -and ($b | Where-Object { $_ -gt 127 })) { $errors += "windows/$f tem caracteres fora do ASCII" }
    if ([regex]::IsMatch($t, "(?<!`r)`n")) { $errors += "windows/$f tem quebras de linha LF (precisa CRLF)" }
}
foreach ($f in $ubuFiles) {
    $b = [IO.File]::ReadAllBytes((Join-Path $ubu $f))
    if ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB) { $errors += "ubuntu/$f com BOM (nao deve ter)" }
    if ([Array]::IndexOf($b, [byte]13) -ge 0) { $errors += "ubuntu/$f tem CRLF (precisa LF)" }
}
if ($errors) { $errors | ForEach-Object { Write-Host $_ -ForegroundColor Red }; exit 1 }

# ---- zips
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
if (-not (Test-Path $dist)) { [void](New-Item -ItemType Directory -Path $dist) }

function New-Zip($zipPath, $entries) {
    if (Test-Path $zipPath) { [IO.File]::Delete($zipPath) }
    $z = [IO.Compression.ZipFile]::Open($zipPath, 'Create')
    try {
        foreach ($e in $entries) {
            $entry = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($z, $e.src, $e.name, 'Optimal')
            if ($e.mode) { $entry.ExternalAttributes = (0x8000 -bor $e.mode) -shl 16 }   # permissao Unix (0x8000 = arquivo comum)
        }
    } finally { $z.Dispose() }
    Write-Host ("  {0}  ({1:N0} bytes)" -f (Split-Path $zipPath -Leaf), (Get-Item $zipPath).Length)
}

Write-Host "wMonitor $ver"
New-Zip (Join-Path $dist "MonitorWidget-Windows-$ver.zip") @($winFiles | ForEach-Object { @{ src = (Join-Path $win $_); name = $_ } })
New-Zip (Join-Path $dist "MonitorWidget-Ubuntu-$ver.zip") @(
    @{ src = (Join-Path $ubu 'monitor_widget.py'); name = 'MonitorWidget-Ubuntu/monitor_widget.py'; mode = 0x1ED },   # 0755
    @{ src = (Join-Path $ubu 'instalar.sh');       name = 'MonitorWidget-Ubuntu/instalar.sh';       mode = 0x1ED },
    @{ src = (Join-Path $ubu 'LEIAME.txt');        name = 'MonitorWidget-Ubuntu/LEIAME.txt';        mode = 0x1A4 })   # 0644
Write-Host "Zips em $dist"
