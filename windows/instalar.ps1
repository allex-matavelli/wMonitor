# Instala ou remove o Monitor Widget para o usuario atual (sem administrador).
# Chamado por instalar.cmd e desinstalar.cmd. Funciona no Windows PowerShell 5.1 e no PowerShell 7.
param([switch]$Startup, [switch]$NoLaunch, [switch]$Uninstall)

$ErrorActionPreference = 'Stop'
$version = '1.1.0'
$src = $PSScriptRoot
$dir = Join-Path $env:LOCALAPPDATA 'Programs\MonitorWidget'
$startMenu = Join-Path ([Environment]::GetFolderPath('Programs')) 'Monitor Widget.lnk'
$startupLnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'Monitor Widget.lnk'
$uninstKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\MonitorWidget'
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'

function Stop-Widget {
    Get-CimInstance Win32_Process -Filter "Name='pwsh.exe' OR Name='powershell.exe'" |
        Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match '-File\s+"[^"]*\\widget\.ps1"' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Get-Process -Name MonitorWidget -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}

function New-Shortcut($lnk, $shell, $script) {
    $s = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
    $s.TargetPath = $shell
    $s.Arguments = "-NoProfile -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File `"$script`""
    $s.WorkingDirectory = (Split-Path $script); $s.WindowStyle = 7; $s.Description = 'Monitor Widget'
    $s.Save()
}

Stop-Widget

if ($Uninstall) {
    Remove-Item $startMenu, $startupLnk -Force -ErrorAction SilentlyContinue
    Remove-Item $uninstKey -Recurse -Force -ErrorAction SilentlyContinue
    Remove-ItemProperty $runKey -Name MonitorWidget -ErrorAction SilentlyContinue
    Set-Location $env:TEMP
    if ($dir -like '*\Programs\MonitorWidget' -and (Test-Path $dir)) { Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue }
    Write-Host 'Monitor Widget removido. A configuracao ficou em %APPDATA%\MonitorWidget (pode apagar).'
    return
}

# copia os arquivos para a pasta definitiva
if (-not (Test-Path $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
if ((Resolve-Path $src).Path.TrimEnd('\') -ne (Resolve-Path $dir).Path.TrimEnd('\')) {
    foreach ($f in 'widget.ps1', 'collectors.ps1', 'instalar.ps1', 'desinstalar.cmd', 'LEIAME.txt') {
        Copy-Item (Join-Path $src $f) $dir -Force
    }
}
Get-ChildItem $dir -File | Unblock-File

# PowerShell 7 se houver; senao o Windows PowerShell que ja vem no Windows
$shell = (Get-Command pwsh -ErrorAction SilentlyContinue | Select-Object -First 1).Source
if (-not $shell) { $shell = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe' }
$script = Join-Path $dir 'widget.ps1'

New-Shortcut $startMenu $shell $script
if ($Startup) { New-Shortcut $startupLnk $shell $script } else { Remove-Item $startupLnk -Force -ErrorAction SilentlyContinue }

# sobra da versao .exe: valor de inicio automatico no registro
Remove-ItemProperty $runKey -Name MonitorWidget -ErrorAction SilentlyContinue

# entrada em Configuracoes > Aplicativos
if (-not (Test-Path $uninstKey)) { [void](New-Item $uninstKey -Force) }
Set-ItemProperty $uninstKey DisplayName 'Monitor Widget'
Set-ItemProperty $uninstKey DisplayVersion $version
Set-ItemProperty $uninstKey Publisher 'wMonitor'
Set-ItemProperty $uninstKey URLInfoAbout 'https://github.com/allex-matavelli/wMonitor'
Set-ItemProperty $uninstKey InstallLocation $dir
Set-ItemProperty $uninstKey UninstallString ('"' + (Join-Path $dir 'desinstalar.cmd') + '"')
Remove-ItemProperty $uninstKey -Name DisplayIcon -ErrorAction SilentlyContinue
Set-ItemProperty $uninstKey NoModify 1 -Type DWord
Set-ItemProperty $uninstKey NoRepair 1 -Type DWord

if (-not $NoLaunch) {
    Start-Process $shell -ArgumentList "-NoProfile -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File `"$script`"" -WorkingDirectory $dir -WindowStyle Hidden
}
Write-Host "Monitor Widget $version instalado em $dir"
