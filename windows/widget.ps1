# Monitor Widget 1.1 - CPU, RAM, bateria, disco, WSL e farol de uso de Copilot / GPT / Claude / Antigravity / OpenRouter.
# Roda no PowerShell 7 (pwsh) ou no Windows PowerShell 5.1 que ja vem no Windows.
# Uso:  powershell -WindowStyle Hidden -File widget.ps1      (-Once imprime os dados e sai)
param([switch]$Once, [string]$Snapshot)   # -Snapshot arquivo.png: salva imagem do widget apos 10s e sai

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
. (Join-Path $root 'collectors.ps1')

# ---------------------------------------------------------------- config
$cfgDir = if ($env:MW_CFGDIR) { $env:MW_CFGDIR } else { Join-Path $env:APPDATA 'MonitorWidget' }   # MW_CFGDIR: pasta alternativa (testes)
if (-not (Test-Path $cfgDir)) { [void](New-Item -ItemType Directory -Path $cfgDir -Force) }
$cfgPath = Join-Path $cfgDir 'config.json'
$defaults = [ordered]@{
    left = 8; top = 8; topmost = $true; opacity = 0.93
    yellowAt = 60; redAt = 85
    aiRefreshSeconds = 120
    claude  = [ordered]@{ blockTokenLimit = 0 }      # 0 = sem farol; informe seu teto de tokens por bloco de 5h
    copilot = [ordered]@{ enabled = $false; source = 'app' }   # source: 'app' = login do app GitHub Copilot; 'git' = conta guardada pelo git
    antigravity = [ordered]@{ enabled = $true }                 # so aparece se houver login do Antigravity CLI (agy)
    fontScale = 1.0                                             # zoom de texto e elementos (0.8 a 2.0)
    width = 236                                                 # largura do conteudo em px (200 a 480)
    compact = $false                                            # modo compacto: aneis com percentual
    compactVertical = $false                                    # aneis em coluna em vez de linha
    show = [ordered]@{ cpu = $true; ram = $true; battery = $true; disk = $true; wsl = $true; copilot = $true; gpt = $true; claude = $true; antigravity = $true; openrouter = $true }
}
if (-not (Test-Path $cfgPath)) { $defaults | ConvertTo-Json -Depth 4 | Set-Content $cfgPath -Encoding utf8 }
$cfg = Get-Content $cfgPath -Raw | ConvertFrom-Json
foreach ($k in $defaults.Keys) {
    $v = $defaults[$k]; if ($v -is [System.Collections.IDictionary]) { $v = [pscustomobject]$v }
    if ($null -eq $cfg.$k) { $cfg | Add-Member -NotePropertyName $k -NotePropertyValue $v -Force }
}
foreach ($k in $defaults.show.Keys) { if ($null -eq $cfg.show.$k) { $cfg.show | Add-Member -NotePropertyName $k -NotePropertyValue $true -Force } }

if ($Once) {
    @{ wsl = Get-WslInfo; battery = Get-BatteryInfo; ai = Get-AllAiUsage $cfg @{} } | ConvertTo-Json -Depth 6
    return
}

# instancia unica
$mutex = [System.Threading.Mutex]::new($false, 'Local\UsageWidget_p')
if (-not $Snapshot -and -not $mutex.WaitOne(0)) { return }

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class SysMon {
    [StructLayout(LayoutKind.Sequential)] struct FT { public uint lo; public uint hi; }
    [StructLayout(LayoutKind.Sequential)] struct MEMEX { public uint len; public uint load; public ulong totPhys; public ulong availPhys; public ulong a; public ulong b; public ulong c; public ulong d; public ulong e; }
    [DllImport("kernel32.dll")] static extern bool GetSystemTimes(out FT idle, out FT kernel, out FT user);
    [DllImport("kernel32.dll")] static extern bool GlobalMemoryStatusEx(ref MEMEX m);
    static ulong pIdle, pTotal;
    static ulong U(FT f) { return ((ulong)f.hi << 32) | f.lo; }
    public static double Cpu() {
        FT i, k, u; GetSystemTimes(out i, out k, out u);
        ulong idle = U(i), total = U(k) + U(u);
        ulong di = idle - pIdle, dt = total - pTotal; pIdle = idle; pTotal = total;
        return dt == 0 ? 0 : 100.0 * (dt - di) / dt;
    }
    public static double[] Mem() {
        MEMEX m = new MEMEX(); m.len = (uint)Marshal.SizeOf(typeof(MEMEX)); GlobalMemoryStatusEx(ref m);
        return new double[] { m.totPhys / 1073741824.0, (m.totPhys - m.availPhys) / 1073741824.0 };
    }
}
'@

# ---------------------------------------------------------------- thread de fundo (WSL + contas)
$state = [hashtable]::Synchronized(@{ stop = $false; refresh = $true; ver = 0; ai = @(); wsl = @{ running = $false }; aiAt = $null; battery = $null; batRefresh = $false })
$rs = [runspacefactory]::CreateRunspace(); $rs.Open()
$rs.SessionStateProxy.SetVariable('state', $state)
$rs.SessionStateProxy.SetVariable('cfg', $cfg)
$rs.SessionStateProxy.SetVariable('collectors', (Join-Path $root 'collectors.ps1'))
$rs.SessionStateProxy.SetVariable('statusPath', (Join-Path $cfgDir 'status.json'))
$worker = [powershell]::Create(); $worker.Runspace = $rs
[void]$worker.AddScript({
    . $collectors
    $cache = @{}; $tick = 0
    $every = [math]::Max(30, [int]$cfg.aiRefreshSeconds)
    # proxima consulta pelo relogio (e nao por contagem), para atualizar logo apos a maquina voltar da suspensao
    $nextAt = [datetime]::MinValue
    while (-not $state.stop) {
        if ($tick % 10 -eq 0) { try { $state.wsl = Get-WslInfo } catch {} }
        # bateria: potencia e capacidade para o balao; le na hora quando o carregador e ligado ou desligado
        if ($tick % 10 -eq 0 -or $state.batRefresh) { $state.batRefresh = $false; try { $state.battery = Get-BatteryInfo } catch {} }
        if ($state.refresh -or ([datetime]::UtcNow -ge $nextAt)) {
            $state.refresh = $false; $failed = $true
            try {
                # MW_MOCK_AI=arquivo.json (testes): contas lidas do arquivo, sem consultar os servicos
                $rows = if ($env:MW_MOCK_AI) { @((Get-Content $env:MW_MOCK_AI -Raw -Encoding UTF8 | ConvertFrom-Json).rows) } else { @(Get-AllAiUsage $cfg $cache) }
                $failed = [bool]($rows | Where-Object { $_.failed })
                $state.ai = $rows; $state.aiAt = Get-Date; $state.ver++
                # estado da ultima consulta, para diagnostico
                @{ at = $state.aiAt.ToString('yyyy-MM-dd HH:mm:ss'); rows = $rows } | ConvertTo-Json -Depth 5 | Set-Content $statusPath -Encoding utf8
            } catch {}
            $nextAt = [datetime]::UtcNow.AddSeconds($(if ($failed) { 30 } else { $every }))   # se algo nao respondeu, tenta de novo em 30 s
        }
        Start-Sleep -Seconds 1; $tick++
    }
})
$workerHandle = $worker.BeginInvoke()

# ---------------------------------------------------------------- janela
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent" ResizeMode="NoResize"
        ShowInTaskbar="False" SizeToContent="WidthAndHeight" Title="Monitor"
        FontFamily="Segoe UI Variable Text, Segoe UI" FontSize="12" Foreground="#E6E9EF">
  <Border x:Name="Root" Background="#1B1E25" BorderBrush="#33FFFFFF" BorderThickness="1" CornerRadius="10" Padding="11,9,11,8">
   <Grid>
    <StackPanel x:Name="Compact" Orientation="Horizontal" Visibility="Collapsed"/>
    <StackPanel x:Name="Body" Width="236">
      <Grid x:Name="CpuRow" Margin="0,1">
        <Grid.ColumnDefinitions><ColumnDefinition Width="34"/><ColumnDefinition/><ColumnDefinition Width="104"/></Grid.ColumnDefinitions>
        <TextBlock Text="CPU" Foreground="#9AA3B2"/>
        <ProgressBar x:Name="CpuBar" Grid.Column="1" Height="6" BorderThickness="0" Background="#2E333D" VerticalAlignment="Center"/>
        <TextBlock x:Name="CpuTxt" Grid.Column="2" TextAlignment="Right"/>
      </Grid>
      <Grid x:Name="MemRow" Margin="0,1">
        <Grid.ColumnDefinitions><ColumnDefinition Width="34"/><ColumnDefinition/><ColumnDefinition Width="104"/></Grid.ColumnDefinitions>
        <TextBlock Text="RAM" Foreground="#9AA3B2"/>
        <ProgressBar x:Name="MemBar" Grid.Column="1" Height="6" BorderThickness="0" Background="#2E333D" VerticalAlignment="Center"/>
        <TextBlock x:Name="MemTxt" Grid.Column="2" TextAlignment="Right"/>
      </Grid>
      <Grid x:Name="BatRow" Margin="0,1" Visibility="Collapsed">
        <Grid.ColumnDefinitions><ColumnDefinition Width="34"/><ColumnDefinition/><ColumnDefinition Width="104"/></Grid.ColumnDefinitions>
        <TextBlock Text="BAT" Foreground="#9AA3B2"/>
        <Grid Grid.Column="1" Height="6" VerticalAlignment="Center">
          <ProgressBar x:Name="BatBar" BorderThickness="0" Background="#2E333D"/>
          <Border x:Name="BatGlowBox" HorizontalAlignment="Left" ClipToBounds="True" Visibility="Collapsed">
            <Rectangle x:Name="BatGlow" Width="36" HorizontalAlignment="Left">
              <Rectangle.Fill>
                <LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
                  <GradientStop Color="#00FFFFFF" Offset="0"/><GradientStop Color="#B0FFFFFF" Offset="0.5"/><GradientStop Color="#00FFFFFF" Offset="1"/>
                </LinearGradientBrush>
              </Rectangle.Fill>
              <Rectangle.RenderTransform><TranslateTransform/></Rectangle.RenderTransform>
            </Rectangle>
          </Border>
        </Grid>
        <TextBlock x:Name="BatTxt" Grid.Column="2" TextAlignment="Right"/>
      </Grid>
      <StackPanel x:Name="DiskPanel"/>
      <Grid x:Name="WslRow" Margin="0,1" Visibility="Collapsed">
        <Grid.ColumnDefinitions><ColumnDefinition Width="34"/><ColumnDefinition/><ColumnDefinition Width="104"/></Grid.ColumnDefinitions>
        <TextBlock Text="WSL" Foreground="#9AA3B2"/>
        <ProgressBar x:Name="WslBar" Grid.Column="1" Height="6" BorderThickness="0" Background="#2E333D" Foreground="#60A5FA" VerticalAlignment="Center"/>
        <TextBlock x:Name="WslTxt" Grid.Column="2" TextAlignment="Right" TextTrimming="CharacterEllipsis"/>
      </Grid>
      <Border x:Name="Sep" Height="1" Background="#22FFFFFF" Margin="0,7,0,3"/>
      <StackPanel x:Name="AiPanel"/>
      <Grid Margin="0,4,0,0">
        <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition/></Grid.ColumnDefinitions>
        <Border x:Name="Dots" Background="Transparent" Cursor="Hand" ToolTip="Opções: fonte, tamanho, o que mostrar, fechar" Padding="2,0,8,0" CornerRadius="4">
          <TextBlock Text="•••" FontSize="11" Foreground="#9AA3B2" VerticalAlignment="Center"/>
        </Border>
        <TextBlock x:Name="Foot" Grid.Column="1" FontSize="9.5" Foreground="#6B7280" TextAlignment="Right" VerticalAlignment="Center"/>
      </Grid>
    </StackPanel>
   </Grid>
  </Border>
</Window>
'@
$win = [System.Windows.Markup.XamlReader]::Load([System.Xml.XmlNodeReader]::new($xaml))
$ui = @{}; foreach ($n in 'Root', 'Body', 'CpuRow', 'CpuBar', 'CpuTxt', 'MemRow', 'MemBar', 'MemTxt', 'BatRow', 'BatBar', 'BatGlowBox', 'BatGlow', 'BatTxt', 'DiskPanel', 'WslRow', 'WslBar', 'WslTxt', 'Sep', 'AiPanel', 'Dots', 'Foot', 'Compact') { $ui[$n] = $win.FindName($n) }

$bc = [System.Windows.Media.BrushConverter]::new()
function Brush($hex) { $bc.ConvertFromString($hex) }
function LevelColor($pct) {
    if ($null -eq $pct) { return '#6B7280' }
    if ($pct -ge $cfg.redAt) { return '#F87171' }
    if ($pct -ge $cfg.yellowAt) { return '#FBBF24' }
    return '#34D399'
}

# Posicao escolhida pelo usuario. Se ela ficar fora da tela (ex.: segundo monitor desconectado),
# o widget vai para o canto superior esquerdo e volta sozinho quando o monitor reaparecer.
$script:homeLeft = [double]$cfg.left; $script:homeTop = [double]$cfg.top
function Test-OnScreen($l, $t) {
    $sp = [System.Windows.SystemParameters]
    return ($l -ge $sp::VirtualScreenLeft -and $t -ge $sp::VirtualScreenTop -and
            ($l + 60) -le ($sp::VirtualScreenLeft + $sp::VirtualScreenWidth) -and ($t + 40) -le ($sp::VirtualScreenTop + $sp::VirtualScreenHeight))
}
function Set-Position {
    if (Test-OnScreen $script:homeLeft $script:homeTop) { $l = $script:homeLeft; $t = $script:homeTop } else { $l = 8; $t = 8 }
    if ($win.Left -ne $l -or $win.Top -ne $t) { $win.Left = $l; $win.Top = $t }
}
Set-Position
$win.Topmost = [bool]$cfg.topmost; $win.Opacity = [double]$cfg.opacity

function Save-Config {
    $cfg.left = [int]$script:homeLeft; $cfg.top = [int]$script:homeTop; $cfg.topmost = $win.Topmost
    $cfg | ConvertTo-Json -Depth 4 | Set-Content $cfgPath -Encoding utf8
}
$win.Add_MouseLeftButtonDown({
    param($s, $e)
    if ($e.ClickCount -eq 2) { Set-Compact (-not [bool]$cfg.compact); return }   # duplo clique alterna compacto/completo
    try { $win.DragMove(); $script:homeLeft = $win.Left; $script:homeTop = $win.Top; Save-Config } catch {}
})

# ---------------------------------------------------------------- acessibilidade: zoom e largura
$menu = [System.Windows.Controls.ContextMenu]::new()
function Apply-Layout {
    $s = [math]::Round([math]::Min(2.0, [math]::Max(0.8, [double]$cfg.fontScale)), 1); $cfg.fontScale = $s
    $w = [int][math]::Min(480, [math]::Max(200, [double]$cfg.width)); $cfg.width = $w
    $ui.Root.LayoutTransform = [System.Windows.Media.ScaleTransform]::new($s, $s)
    $ui.Body.Width = $w
    $menu.FontSize = 12 * $s
}
function Set-Layout($scaleDelta, $widthDelta, [switch]$ResetScale, [switch]$ResetWidth) {
    if ($ResetScale) { $cfg.fontScale = 1.0 } else { $cfg.fontScale = [double]$cfg.fontScale + $scaleDelta }
    if ($ResetWidth) { $cfg.width = 236 } else { $cfg.width = [double]$cfg.width + $widthDelta }
    Apply-Layout; Save-Config
}
Apply-Layout

# ---------------------------------------------------------------- o que mostrar
function Test-Show($key) { $cfg.show.$key -ne $false }
function Apply-Visibility {
    $ui.CpuRow.Visibility = $(if (Test-Show 'cpu') { 'Visible' } else { 'Collapsed' })
    $ui.MemRow.Visibility = $(if (Test-Show 'ram') { 'Visible' } else { 'Collapsed' })
    $ui.DiskPanel.Visibility = $(if (Test-Show 'disk') { 'Visible' } else { 'Collapsed' })
    if (-not (Test-Show 'wsl')) { $ui.WslRow.Visibility = 'Collapsed' }
}

# ---------------------------------------------------------------- menu (botao direito ou "•••")
$startupLnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'Monitor Widget.lnk'
function New-MenuItem($text, $checkable, $checked, $action, [switch]$StayOpen) {
    $mi = [System.Windows.Controls.MenuItem]::new(); $mi.Header = $text
    $mi.IsCheckable = $checkable; $mi.IsChecked = $checked; $mi.StaysOpenOnClick = [bool]$StayOpen; $mi.Add_Click($action); return $mi
}
function Add-MenuItem($text, $checkable, $checked, $action, [switch]$StayOpen) { [void]$menu.Items.Add((New-MenuItem $text $checkable $checked $action -StayOpen:$StayOpen)) }
function Add-Sep { [void]$menu.Items.Add([System.Windows.Controls.Separator]::new()) }

$miCompact = New-MenuItem 'Modo compacto (duplo clique)' $true ([bool]$cfg.compact) { Set-Compact ([bool]$this.IsChecked) }
$miVertical = New-MenuItem '      Compacto na vertical' $true ([bool]$cfg.compactVertical) { $cfg.compactVertical = [bool]$this.IsChecked; Apply-Mode; Save-Config } -StayOpen
[void]$menu.Items.Add($miCompact); [void]$menu.Items.Add($miVertical)
Add-Sep
Add-MenuItem 'A+   Aumentar fonte' $false $false { Set-Layout 0.1 0 } -StayOpen
Add-MenuItem 'A−   Diminuir fonte' $false $false { Set-Layout -0.1 0 } -StayOpen
Add-MenuItem '      Fonte padrão' $false $false { Set-Layout 0 0 -ResetScale } -StayOpen
Add-Sep
$widthItems = @(
    (New-MenuItem '⇔   Janela mais larga' $false $false { Set-Layout 0 24 } -StayOpen),
    (New-MenuItem '⇆   Janela mais estreita' $false $false { Set-Layout 0 -24 } -StayOpen),
    (New-MenuItem '      Largura padrão' $false $false { Set-Layout 0 0 -ResetWidth } -StayOpen))
foreach ($mi in $widthItems) { [void]$menu.Items.Add($mi) }
Add-Sep
$showMenu = [System.Windows.Controls.MenuItem]::new(); $showMenu.Header = 'Mostrar'
foreach ($o in @(@('cpu', 'CPU'), @('ram', 'RAM'), @('battery', 'Bateria (se houver)'), @('disk', 'Disco'), @('wsl', 'WSL'), @('copilot', 'Copilot (login do app GitHub Copilot)'),
                 @('gpt', 'GPT (Codex)'), @('claude', 'Claude (Claude Code)'), @('antigravity', 'Antigravity (agy)'), @('openrouter', 'OpenRouter (OPENROUTER_API_KEY)'))) {
    $key = $o[0]
    $checked = if ($key -eq 'copilot') { (Test-Show 'copilot') -and [bool]$cfg.copilot.enabled } elseif ($key -eq 'antigravity') { (Test-Show 'antigravity') -and $cfg.antigravity.enabled -ne $false } else { Test-Show $key }
    $mi = New-MenuItem $o[1] $true $checked {
        $k = [string]$this.Tag; $on = [bool]$this.IsChecked
        $cfg.show.$k = $on
        if ($k -eq 'copilot') { $cfg.copilot.enabled = $on }
        if ($k -eq 'antigravity') { $cfg.antigravity.enabled = $on }
        Apply-Visibility; Update-Disks; Update-Compact; Save-Config
        if ($k -in 'copilot', 'gpt', 'claude', 'antigravity', 'openrouter') { $state.refresh = $true }
    } -StayOpen
    $mi.Tag = $key; [void]$showMenu.Items.Add($mi)
}
[void]$menu.Items.Add($showMenu)
Add-Sep
Add-MenuItem 'Sempre no topo' $true $win.Topmost { $win.Topmost = $this.IsChecked; Save-Config }
Add-MenuItem 'Iniciar com o Windows' $true (Test-Path $startupLnk) {
    if ($this.IsChecked) {
        $s = (New-Object -ComObject WScript.Shell).CreateShortcut($startupLnk)
        $s.TargetPath = (Get-Process -Id $PID).Path
        $s.Arguments = "-NoProfile -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File `"$PSCommandPath`""
        $s.WorkingDirectory = $root; $s.WindowStyle = 7; $s.Save()
    } else { Remove-Item $startupLnk -ErrorAction SilentlyContinue }
}
Add-MenuItem 'Atualizar contas agora' $false $false { $state.refresh = $true }
Add-MenuItem 'Voltar ao canto superior esquerdo' $false $false { $script:homeLeft = 8; $script:homeTop = 8; Set-Position; Save-Config }
Add-MenuItem 'Abrir config.json' $false $false { Start-Process notepad.exe $cfgPath }
Add-Sep
Add-MenuItem '✕   Fechar o widget' $false $false { $win.Close() }
$win.ContextMenu = $menu

# botao "•••" no rodape abre o mesmo menu, acima do botao
function Connect-Dots($d) {
    $d.Add_MouseEnter({ $this.Background = Brush '#2E333D' })
    $d.Add_MouseLeave({ $this.Background = Brush 'Transparent' })
    $d.Add_MouseLeftButtonDown({
        param($s, $e)
        $e.Handled = $true      # nao inicia o arrastar da janela
        $menu.PlacementTarget = $s; $menu.Placement = $(if ($cfg.compact) { 'Bottom' } else { 'Top' }); $menu.IsOpen = $true
    })
}
Connect-Dots $ui.Dots
$menu.Add_Closed({ $menu.Placement = 'MousePoint' })

# ---------------------------------------------------------------- discos fixos (uma linha por unidade)
$script:disks = @{}
function Update-Disks {
    if (-not (Test-Show 'disk')) { return }
    $now = @([System.IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -eq 'Fixed' -and $_.IsReady -and $_.TotalSize -gt 0 })
    $names = @($now | ForEach-Object { $_.Name })
    if (($names -join '|') -ne (($script:disks.Keys | Sort-Object) -join '|')) {
        $ui.DiskPanel.Children.Clear(); $script:disks = @{}
        foreach ($d in $now | Sort-Object Name) {
            $g = [System.Windows.Controls.Grid]::new(); $g.Margin = '0,1'
            foreach ($cw in '34', '*', '104') { $c = [System.Windows.Controls.ColumnDefinition]::new(); $c.Width = [System.Windows.GridLengthConverter]::new().ConvertFromString($cw); $g.ColumnDefinitions.Add($c) }
            $lb = [System.Windows.Controls.TextBlock]::new(); $lb.Text = $d.Name.TrimEnd('\'); $lb.Foreground = Brush '#9AA3B2'
            $bar = [System.Windows.Controls.ProgressBar]::new(); $bar.Height = 6; $bar.BorderThickness = 0; $bar.Background = Brush '#2E333D'; $bar.VerticalAlignment = 'Center'
            $tx = [System.Windows.Controls.TextBlock]::new(); $tx.TextAlignment = 'Right'
            [System.Windows.Controls.Grid]::SetColumn($bar, 1); [System.Windows.Controls.Grid]::SetColumn($tx, 2)
            [void]$g.Children.Add($lb); [void]$g.Children.Add($bar); [void]$g.Children.Add($tx)
            [void]$ui.DiskPanel.Children.Add($g)
            $script:disks[$d.Name] = @{ row = $g; bar = $bar; txt = $tx }
        }
    }
    $info = @()
    foreach ($d in $now | Sort-Object Name) {
        $r = $script:disks[$d.Name]; if (-not $r) { continue }
        $tot = $d.TotalSize / 1GB; $used = ($d.TotalSize - $d.TotalFreeSpace) / 1GB; $p = 100 * $used / $tot
        $r.bar.Value = $p; $r.bar.Foreground = Brush (LevelColor $p)
        $r.txt.Text = '{0:0}/{1:0} GB' -f $used, $tot
        $lbl = try { $d.VolumeLabel } catch { '' }
        $r.row.ToolTip = ('{0} {1}: {2:0} GB livres ({3:0}% usado)' -f $d.Name.TrimEnd('\'), $lbl, ($d.TotalFreeSpace / 1GB), $p) -replace '\s+:', ':'
        $info += @{ name = $d.Name.TrimEnd('\'); label = $lbl; used = $used; tot = $tot; free = $d.TotalFreeSpace / 1GB; pct = $p }
    }
    $script:diskInfo = $info
}
$script:diskInfo = @()
Apply-Visibility
Update-Disks

# ---------------------------------------------------------------- bateria (so em equipamento com bateria)
# Estado rapido a cada 2 s; potencia, capacidade e tempo ate carregar vem da thread de fundo.
$script:bat = $null; $script:batGlowSig = ''; $script:batCharging = $null
function Update-Battery {
    $q = if (Test-Show 'battery') { Get-BatteryInfo -Quick } else { $null }
    if (-not $q -or -not $q.present) { $ui.BatRow.Visibility = 'Collapsed'; $script:bat = $null; return }
    $b = $q.Clone()
    if ($script:batCharging -ne $b.charging) { $script:batCharging = $b.charging; $state.batRefresh = $true }   # carregador ligado/desligado
    $d = $state.battery
    if ($d -and $d.present -and $d.charging -eq $b.charging) { foreach ($k in 'watts', 'nowWh', 'fullWh', 'healthPct', 'toFullSec') { $b[$k] = $d[$k] } }
    $script:bat = $b
    $ui.BatRow.Visibility = 'Visible'
    $ui.BatBar.Value = [double]$b.pct; $ui.BatBar.Foreground = Brush (Get-BatteryColor $b.pct)
    $ui.BatTxt.Text = Get-BatteryShort $b
    $ui.BatRow.ToolTip = (@(Get-BatteryLines $b) -join "`n")
    $fw = [math]::Max(0.0, $ui.BatBar.ActualWidth * [double]$b.pct / 100)
    $on = [bool]$b.charging -and -not $cfg.compact
    $sig = "$on|$([int]$fw)"
    if ($sig -ne $script:batGlowSig) {
        $script:batGlowSig = $sig; $ui.BatGlowBox.Width = $fw
        $ui.BatGlowBox.Visibility = $(if ($on) { 'Visible' } else { 'Collapsed' })
        Set-Glow $ui.BatGlow.RenderTransform ([System.Windows.Media.TranslateTransform]::XProperty) -36 $fw $on
    }
}

function Update-Ai {
    $ui.AiPanel.Children.Clear()
    foreach ($r in $state.ai) {
        if (-not (Test-Show ([string]$r.name).ToLower())) { continue }
        $color = if ($r.alert) { '#F87171' } else { LevelColor $r.pct }
        $g = [System.Windows.Controls.Grid]::new(); $g.Margin = '0,4,0,0'
        foreach ($w in 'Auto', '*', 'Auto') { $c = [System.Windows.Controls.ColumnDefinition]::new(); $c.Width = $w; $g.ColumnDefinitions.Add($c) }
        $dot = [System.Windows.Shapes.Ellipse]::new(); $dot.Width = 9; $dot.Height = 9; $dot.Fill = Brush $color; $dot.Margin = '1,1,7,0'; $dot.VerticalAlignment = 'Center'
        $name = [System.Windows.Controls.TextBlock]::new(); $name.FontWeight = 'SemiBold'; $name.Text = $r.name
        if ($r.plan) { $run = [System.Windows.Documents.Run]::new("  $($r.plan)"); $run.FontWeight = 'Normal'; $run.Foreground = Brush '#6B7280'; $run.FontSize = 10.5; $name.Inlines.Add($run) }
        $pct = [System.Windows.Controls.TextBlock]::new(); $pct.Foreground = Brush $color; $pct.FontWeight = 'SemiBold'
        $pct.Text = if ($null -ne $r.pct) { '{0:0}%' -f $r.pct } else { '—' }
        [System.Windows.Controls.Grid]::SetColumn($name, 1); [System.Windows.Controls.Grid]::SetColumn($pct, 2)
        [void]$g.Children.Add($dot); [void]$g.Children.Add($name); [void]$g.Children.Add($pct)
        [void]$ui.AiPanel.Children.Add($g)
        $ls = @($r.lines)
        for ($i = 0; $i -lt $ls.Count; $i++) {
            # linha com dois espacos no inicio = detalhe do grupo da linha anterior (ex.: limites do Antigravity)
            $l = [string]$ls[$i]; $sub = $l.StartsWith('  ')
            $head = -not $sub -and ($i + 1 -lt $ls.Count) -and ([string]$ls[$i + 1]).StartsWith('  ')
            $t = [System.Windows.Controls.TextBlock]::new(); $t.Text = $l.Trim(); $t.FontSize = 10.5; $t.TextTrimming = 'CharacterEllipsis'; $t.ToolTip = $l.Trim()
            $t.Foreground = Brush $(if ($head) { '#C9CED8' } else { '#9AA3B2' })
            $t.Margin = $(if ($sub) { '27,0,0,0' } elseif ($head) { '17,2,0,0' } else { '17,0,0,0' })
            [void]$ui.AiPanel.Children.Add($t)
        }
    }
    if ($state.aiAt) { $ui.Foot.Text = 'contas atualizadas às ' + $state.aiAt.ToString('HH:mm') }
    Update-Compact
}

# ---------------------------------------------------------------- modo compacto: um anel por item
$script:rings = @{}; $script:ringOrder = ''
$script:sys = @{ cpu = 0; memU = 0; memT = 1; mp = 0; wsl = $null }
$ringD = 38; $ringT = 4
function Set-Arc($path, $pct) {
    $p = [math]::Max(0.0, [math]::Min(100.0, [double]$pct))
    if ($p -le 0.5) { $path.Visibility = 'Collapsed'; return }
    $path.Visibility = 'Visible'
    $c = $ringD / 2; $r = ($ringD - $ringT) / 2
    $a = [math]::Min(359.9, $p * 3.6) * [math]::PI / 180
    $fig = [System.Windows.Media.PathFigure]::new(); $fig.StartPoint = [System.Windows.Point]::new($c, $c - $r)
    $end = [System.Windows.Point]::new($c + $r * [math]::Sin($a), $c - $r * [math]::Cos($a))
    [void]$fig.Segments.Add([System.Windows.Media.ArcSegment]::new($end, [System.Windows.Size]::new($r, $r), 0, ($p -gt 50), 'Clockwise', $true))
    $geo = [System.Windows.Media.PathGeometry]::new(); [void]$geo.Figures.Add($fig); $path.Data = $geo
}
# Efeito de carga: um brilho que corre pela barra ou sobe pelo anel, em loop, so enquanto carrega.
# A animacao e do proprio WPF e nao passa pelo timer do widget.
function Set-Glow($tt, $prop, [double]$from, [double]$to, [bool]$on) {
    if ($on) {
        $a = [System.Windows.Media.Animation.DoubleAnimation]::new($from, $to, [System.Windows.Duration]::new([timespan]::FromSeconds(1.8)))
        $a.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
        $tt.BeginAnimation($prop, $a)
    } else { $tt.BeginAnimation($prop, $null) }
}
$ringIn = $ringD - 2 * $ringT - 2       # diametro do interior do anel
function New-Ring {
    $cell = [System.Windows.Controls.StackPanel]::new(); $cell.Margin = '3,1,3,1'; $cell.Background = Brush 'Transparent'
    $g = [System.Windows.Controls.Grid]::new(); $g.Width = $ringD; $g.Height = $ringD; $g.HorizontalAlignment = 'Center'
    $track = [System.Windows.Shapes.Ellipse]::new(); $track.Stroke = Brush '#2E333D'; $track.StrokeThickness = $ringT
    # "liquido" da bateria carregando: enche o interior ate a altura da carga, com um brilho subindo
    $liq = [System.Windows.Controls.Grid]::new(); $liq.Width = $ringIn; $liq.Height = $ringIn; $liq.HorizontalAlignment = 'Center'; $liq.VerticalAlignment = 'Center'; $liq.Visibility = 'Collapsed'
    $liq.Clip = [System.Windows.Media.EllipseGeometry]::new([System.Windows.Point]::new($ringIn / 2, $ringIn / 2), $ringIn / 2, $ringIn / 2)
    $fill = [System.Windows.Controls.Grid]::new(); $fill.VerticalAlignment = 'Bottom'; $fill.ClipToBounds = $true; $fill.Background = Brush '#4D34D399'
    $shine = [System.Windows.Shapes.Rectangle]::new(); $shine.Height = 9; $shine.VerticalAlignment = 'Top'
    $sb = [System.Windows.Media.LinearGradientBrush]::new(); $sb.StartPoint = '0,0'; $sb.EndPoint = '0,1'
    foreach ($gs in @(@('#0034D399', 0), @('#9934D399', 0.5), @('#0034D399', 1))) { $sb.GradientStops.Add([System.Windows.Media.GradientStop]::new([System.Windows.Media.ColorConverter]::ConvertFromString($gs[0]), $gs[1])) }
    $shine.Fill = $sb; $shineT = [System.Windows.Media.TranslateTransform]::new(); $shine.RenderTransform = $shineT
    [void]$fill.Children.Add($shine); [void]$liq.Children.Add($fill)
    $arc = [System.Windows.Shapes.Path]::new(); $arc.StrokeThickness = $ringT; $arc.StrokeStartLineCap = 'Round'; $arc.StrokeEndLineCap = 'Round'
    $num = [System.Windows.Controls.TextBlock]::new(); $num.FontSize = 11.5; $num.FontWeight = 'SemiBold'; $num.HorizontalAlignment = 'Center'; $num.VerticalAlignment = 'Center'
    [void]$g.Children.Add($track); [void]$g.Children.Add($liq); [void]$g.Children.Add($arc); [void]$g.Children.Add($num)
    $lb = [System.Windows.Controls.TextBlock]::new(); $lb.FontSize = 9.5; $lb.Foreground = Brush '#9AA3B2'; $lb.HorizontalAlignment = 'Center'; $lb.Margin = '0,2,0,0'
    [void]$cell.Children.Add($g); [void]$cell.Children.Add($lb)
    $tip = [System.Windows.Controls.ToolTip]::new(); $tip.Background = Brush '#23262E'; $tip.BorderBrush = Brush '#33FFFFFF'; $tip.Foreground = Brush '#E6E9EF'; $tip.Padding = '9,6,9,6'
    $tipBox = [System.Windows.Controls.StackPanel]::new(); $tip.Content = $tipBox
    $cell.ToolTip = $tip
    [System.Windows.Controls.ToolTipService]::SetInitialShowDelay($cell, 150)
    [System.Windows.Controls.ToolTipService]::SetShowDuration($cell, 600000)
    return @{ cell = $cell; arc = $arc; num = $num; label = $lb; tipBox = $tipBox; sig = ''; liq = $liq; fill = $fill; shineT = $shineT; glow = '' }
}
# it: key, label, pct, color, title, plan, lines, foot
function Set-Ring($ring, $it) {
    Set-Arc $ring.arc $it.pct
    $ring.arc.Stroke = Brush $it.color
    $ring.num.Text = if ($null -ne $it.pct) { '{0:0}' -f $it.pct } else { '—' }
    $ring.num.Foreground = Brush $(if ($null -ne $it.pct) { '#E6E9EF' } else { '#6B7280' })
    $ring.label.Text = $it.label
    $on = [bool]$it.charging
    $lh = if ($on) { $ringIn * [math]::Max(0.1, [math]::Min(1.0, [double]$it.pct / 100)) } else { 0 }
    $gsig = "$on|$([int]$lh)"
    if ($gsig -ne $ring.glow) {
        $ring.glow = $gsig; $ring.liq.Visibility = $(if ($on) { 'Visible' } else { 'Collapsed' }); $ring.fill.Height = [math]::Max(1, $lh)
        Set-Glow $ring.shineT ([System.Windows.Media.TranslateTransform]::YProperty) $lh -9 $on
    }
    $sig ="$($it.title)|$($it.plan)|$($it.pct)|$($it.color)|$(@($it.lines) -join '|')|$($it.foot)|$($cfg.fontScale)"
    if ($sig -eq $ring.sig) { return }
    $ring.sig = $sig; $box = $ring.tipBox; $box.Children.Clear()
    $s = [double]$cfg.fontScale; $box.LayoutTransform = [System.Windows.Media.ScaleTransform]::new($s, $s)
    $h = [System.Windows.Controls.TextBlock]::new(); $h.FontWeight = 'SemiBold'; $h.Text = $it.title
    if ($it.plan) { $run = [System.Windows.Documents.Run]::new("  $($it.plan)"); $run.FontWeight = 'Normal'; $run.Foreground = Brush '#9AA3B2'; $run.FontSize = 10.5; $h.Inlines.Add($run) }
    $pr = [System.Windows.Documents.Run]::new($(if ($null -ne $it.pct) { '   {0:0}%' -f $it.pct } else { '   —' })); $pr.Foreground = Brush $it.color; $h.Inlines.Add($pr)
    [void]$box.Children.Add($h)
    $ls = @($it.lines)
    for ($i = 0; $i -lt $ls.Count; $i++) {
        $l = [string]$ls[$i]; $sub = $l.StartsWith('  ')
        $head = -not $sub -and ($i + 1 -lt $ls.Count) -and ([string]$ls[$i + 1]).StartsWith('  ')
        $t = [System.Windows.Controls.TextBlock]::new(); $t.Text = $l.Trim(); $t.FontSize = 11
        $t.Foreground = Brush $(if ($head) { '#C9CED8' } else { '#9AA3B2' })
        $t.Margin = $(if ($sub) { '10,0,0,0' } elseif ($head) { '0,3,0,0' } else { '0,1,0,0' })
        [void]$box.Children.Add($t)
    }
    if ($it.foot) { $f = [System.Windows.Controls.TextBlock]::new(); $f.Text = $it.foot; $f.FontSize = 9.5; $f.Foreground = Brush '#6B7280'; $f.Margin = '0,5,0,0'; [void]$box.Children.Add($f) }
}
$shortName = @{ Copilot = 'Copilot'; GPT = 'GPT'; Claude = 'Claude'; Antigravity = 'Antigr.'; OpenRouter = 'OpenR.' }
function Get-CompactItems {
    $sy = $script:sys; $items = @()
    if (Test-Show 'cpu') { $items += @{ key = 'cpu'; label = 'CPU'; pct = $sy.cpu; color = (LevelColor $sy.cpu); title = 'CPU'; lines = @('{0:0}% em uso' -f $sy.cpu) } }
    if (Test-Show 'ram') { $items += @{ key = 'ram'; label = 'RAM'; pct = $sy.mp; color = (LevelColor $sy.mp); title = 'RAM'; lines = @('{0:0.0} de {1:0} GB em uso' -f $sy.memU, $sy.memT) } }
    $b = $script:bat
    if ($b) {
        $items += @{ key = 'battery'; label = $(if ($b.charging) { '⚡Bat.' } else { 'Bat.' }); pct = [double]$b.pct; color = (Get-BatteryColor $b.pct)
                     title = 'Bateria'; lines = @(Get-BatteryLines $b); charging = [bool]$b.charging }
    }
    if (Test-Show 'disk') {
        foreach ($d in $script:diskInfo) {
            $t = if ($d.label) { "$($d.name) $($d.label)" } else { $d.name }
            $items += @{ key = "disk:$($d.name)"; label = $d.name; pct = $d.pct; color = (LevelColor $d.pct); title = "Disco $t"; lines = @(('{0:0} de {1:0} GB usados' -f $d.used, $d.tot), ('{0:0} GB livres' -f $d.free)) }
        }
    }
    if ($sy.wsl) {
        $items += @{ key = 'wsl'; label = 'WSL'; pct = $sy.wsl.pct; color = '#60A5FA'; title = 'WSL'
                     lines = @(('{0:0.0} GB de memória ({1:0}% da RAM)' -f $sy.wsl.gb, $sy.wsl.pct), $(if ($sy.wsl.distros) { 'em execução: ' + ($sy.wsl.distros -join ', ') } else { 'em execução' })) }
    }
    $foot = if ($state.aiAt) { 'contas atualizadas às ' + $state.aiAt.ToString('HH:mm') } else { '' }
    foreach ($r in $state.ai) {
        $n = [string]$r.name
        if (-not (Test-Show $n.ToLower())) { continue }
        $label = if ($shortName[$n]) { $shortName[$n] } else { $n }
        $items += @{ key = "ai:$n"; label = $label; pct = $r.pct; color = $(if ($r.alert) { '#F87171' } else { LevelColor $r.pct }); title = $n; plan = $r.plan; lines = @($r.lines); foot = $foot }
    }
    return $items
}
$script:cDots = $null
function Update-Compact {
    if (-not $cfg.compact) { return }
    $items = @(Get-CompactItems)
    foreach ($it in $items) { if (-not $script:rings.ContainsKey($it.key)) { $script:rings[$it.key] = New-Ring }; Set-Ring $script:rings[$it.key] $it }
    $order = ($items | ForEach-Object { $_.key }) -join '|'
    if ($order -ne $script:ringOrder) {
        $script:ringOrder = $order
        foreach ($k in @($script:rings.Keys)) { if ($k -notin @($items | ForEach-Object { $_.key })) { $script:rings.Remove($k) } }
        $ui.Compact.Children.Clear()
        foreach ($it in $items) { [void]$ui.Compact.Children.Add($script:rings[$it.key].cell) }
        if (-not $script:cDots) {
            $b = [System.Windows.Controls.Border]::new(); $b.Background = Brush 'Transparent'; $b.Cursor = 'Hand'; $b.CornerRadius = 4; $b.Padding = '4,2,4,2'
            $b.ToolTip = 'Opções: modo completo, fonte, o que mostrar, fechar'; $b.VerticalAlignment = 'Center'; $b.HorizontalAlignment = 'Center'; $b.Margin = '2,0,0,0'
            $t = [System.Windows.Controls.TextBlock]::new(); $t.Text = '•••'; $t.FontSize = 11; $t.Foreground = Brush '#9AA3B2'; $b.Child = $t
            Connect-Dots $b; $script:cDots = $b
        }
        [void]$ui.Compact.Children.Add($script:cDots)
    }
}
function Apply-Mode {
    $c = [bool]$cfg.compact
    $ui.Body.Visibility = $(if ($c) { 'Collapsed' } else { 'Visible' })
    $ui.Compact.Visibility = $(if ($c) { 'Visible' } else { 'Collapsed' })
    $ui.Compact.Orientation = $(if ($cfg.compactVertical) { 'Vertical' } else { 'Horizontal' })
    $ui.Root.Padding = $(if ($c) { '6,6,6,5' } else { '11,9,11,8' })
    foreach ($mi in $widthItems) { $mi.IsEnabled = -not $c }
    $miCompact.IsChecked = $c; $miVertical.IsEnabled = $c
    if ($c) { Update-Compact }
}
function Set-Compact($on) {
    $cfg.compact = [bool]$on; Apply-Mode; Save-Config; Set-Position
}

$script:seen = -1; $script:ticks = 0
[void][SysMon]::Cpu()
Apply-Mode
$timer = [System.Windows.Threading.DispatcherTimer]::new()
$timer.Interval = [timespan]::FromSeconds(2)
$timer.Add_Tick({
    try {
        if ([System.Windows.Input.Mouse]::LeftButton -ne 'Pressed') { Set-Position }
        $cpu = [SysMon]::Cpu(); $m = [SysMon]::Mem(); $mp = 100 * $m[1] / $m[0]
        $ui.CpuBar.Value = $cpu; $ui.CpuBar.Foreground = Brush (LevelColor $cpu); $ui.CpuTxt.Text = '{0:0}%' -f $cpu
        $ui.MemBar.Value = $mp; $ui.MemBar.Foreground = Brush (LevelColor $mp); $ui.MemTxt.Text = '{0:0.0}/{1:0} GB' -f $m[1], $m[0]

        $script:ticks++; if ($script:ticks % 10 -eq 0) { Update-Disks }
        $w = $state.wsl
        $vm = if ($w.running -and (Test-Show 'wsl')) { Get-Process -Name vmmemWSL, vmmem -ErrorAction SilentlyContinue } else { $null }
        if ($vm) {
            $gb = ($vm | Measure-Object WorkingSet64 -Sum).Sum / 1GB
            $ui.WslRow.Visibility = 'Visible'; $ui.WslBar.Value = 100 * $gb / $m[0]
            $ui.WslTxt.Text = '{0:0.0} GB' -f $gb
            $ui.WslRow.ToolTip = if ($w.distros) { 'Distros em execução: ' + ($w.distros -join ', ') } else { 'WSL em execução' }
        } else { $ui.WslRow.Visibility = 'Collapsed' }
        $script:sys = @{ cpu = $cpu; memU = $m[1]; memT = $m[0]; mp = $mp
                         wsl = $(if ($vm) { @{ gb = $gb; pct = 100 * $gb / $m[0]; distros = $w.distros } } else { $null }) }
        try { Update-Battery } catch {}

        if ($state.ver -ne $script:seen) { $script:seen = $state.ver; Update-Ai } else { Update-Compact }
    } catch {}
})
$timer.Start()

if ($Snapshot) {
    $snap = [System.Windows.Threading.DispatcherTimer]::new(); $snap.Interval = [timespan]::FromSeconds(10)
    $snap.Add_Tick({
        $snap.Stop()
        $w = [int]$win.ActualWidth; $h = [int]$win.ActualHeight
        $rtb = [System.Windows.Media.Imaging.RenderTargetBitmap]::new($w * 2, $h * 2, 192, 192, [System.Windows.Media.PixelFormats]::Pbgra32)
        $rtb.Render($win)
        $enc = [System.Windows.Media.Imaging.PngBitmapEncoder]::new(); $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
        $fs = [System.IO.File]::Create($Snapshot); $enc.Save($fs); $fs.Dispose()
        "pos=$($win.Left),$($win.Top) size=$w x $h" | Set-Content "$Snapshot.txt"
        # MW_SNAP_TIP=chave (ex.: ai:Antigravity): tambem salva o balao daquele anel
        $rg = if ($env:MW_SNAP_TIP) { $script:rings[$env:MW_SNAP_TIP] } else { $null }
        if ($rg) {
            $b = $rg.tipBox; $b.Measure([System.Windows.Size]::new(1000, 1000)); $b.Arrange([System.Windows.Rect]::new($b.DesiredSize))
            $bd = [System.Windows.Controls.Border]::new(); $bd.Background = Brush '#23262E'; $bd.Padding = '9,6,9,6'
            $rg.cell.ToolTip.Content = $null; $bd.Child = $b
            [System.Windows.Documents.TextElement]::SetForeground($bd, (Brush '#E6E9EF')); [System.Windows.Documents.TextElement]::SetFontFamily($bd, $win.FontFamily); [System.Windows.Documents.TextElement]::SetFontSize($bd, 12)
            $bd.Measure([System.Windows.Size]::new(1000, 1000)); $bd.Arrange([System.Windows.Rect]::new($bd.DesiredSize))
            $tw = [int]$bd.ActualWidth; $th = [int]$bd.ActualHeight
            $rt = [System.Windows.Media.Imaging.RenderTargetBitmap]::new($tw * 2, $th * 2, 192, 192, [System.Windows.Media.PixelFormats]::Pbgra32); $rt.Render($bd)
            $en = [System.Windows.Media.Imaging.PngBitmapEncoder]::new(); $en.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rt))
            $fs = [System.IO.File]::Create("$Snapshot.tip.png"); $en.Save($fs); $fs.Dispose()
        }
        $win.Close()
    })
    $snap.Start()
}

$win.Add_Closed({
    $timer.Stop(); $state.stop = $true
    try { Save-Config } catch {}
})
[void]$win.ShowDialog()
try { $worker.Stop(); $rs.Dispose() } catch {}
if (-not $Snapshot) { $mutex.ReleaseMutex() }
