<#
daili 核心开关脚本（纯 Windows PowerShell，无需 Python）

作用：
  1. 启动同目录下的 usque.exe（HTTP/2 + 伪装 SNI 模式），在本机 127.0.0.1:18080 开 HTTP 代理
  2. 把当前用户的 Windows 系统代理设为 127.0.0.1:18080（之后浏览器直接输任意网址即可）
  3. 退出时（Ctrl+C / 关闭窗口）自动结束 usque 并恢复原来的系统代理

用法：
  powershell -NoProfile -ExecutionPolicy Bypass -File daili_core.ps1               # 开启
  powershell -NoProfile -ExecutionPolicy Bypass -File daili_core.ps1 -RestoreOnly # 只恢复
#>
param(
    [switch]$RestoreOnly,
    [ValidateSet('all', 'http', 'socks')]
    [string]$Mode = 'all'   # all=HTTP+SOCKS5并设系统代理；http=只开HTTP并设系统代理；socks=只开SOCKS5，不碰系统代理
)

$ErrorActionPreference = 'Stop'
$Dir       = Split-Path -Parent $MyInvocation.MyCommand.Path
$UsqueExe  = Join-Path $Dir 'usque.exe'
$UsqueCfg  = Join-Path $Dir 'config.json'
$LogOut    = Join-Path $Dir 'usque_out.log'
$LogErr    = Join-Path $Dir 'usque_err.log'
$LogOutS   = Join-Path $Dir 'usque_socks_out.log'
$LogErrS   = Join-Path $Dir 'usque_socks_err.log'
$Backup    = Join-Path $Dir 'system_proxy_backup.json'

$RegSubKey = 'Software\Microsoft\Windows\CurrentVersion\Internet Settings'
$RegNames  = @('ProxyEnable', 'ProxyServer', 'ProxyOverride', 'AutoConfigURL')
$Bind      = '127.0.0.1'
$Port      = 18080   # HTTP 代理（系统代理用）
$SocksPort = 18081   # SOCKS5 代理（给 UU远程 等只认 SOCKS5 的软件用）
$SniSpoof  = 'www.cloudflare.com'

# ---------- WinINet 通知 ----------
try {
    Add-Type -Namespace WinInetNative -Name Api -MemberDefinition @'
[DllImport("wininet.dll", SetLastError = true)]
public static extern bool InternetSetOption(IntPtr hInternet, int dwOption, IntPtr lpBuffer, int dwBufferLength);
'@
} catch {}

function Notify-WinInet {
    try {
        [WinInetNative.Api]::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0) | Out-Null
        [WinInetNative.Api]::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0) | Out-Null
    } catch {}
}

# ---------- 注册表备份 / 设置 / 恢复 ----------
function Read-ProxySettings {
    $out = @{}
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($RegSubKey, $false)
    if ($null -eq $key) { return $out }
    foreach ($n in $RegNames) {
        if ($key.GetValueNames() -contains $n) {
            $out[$n] = @{
                value = $key.GetValue($n, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                kind  = $key.GetValueKind($n).ToString()
            }
        }
    }
    $key.Close()
    return $out
}

function Backup-Once {
    if (Test-Path $Backup) { return }
    $data = Read-ProxySettings
    ($data | ConvertTo-Json -Depth 5) | Set-Content -Path $Backup -Encoding UTF8
}

function Set-ProxyValue($key, $name, $value, $kind) {
    $rk = [Microsoft.Win32.RegistryValueKind]::$kind
    $key.SetValue($name, $value, $rk)
}

function Enable-SystemProxy {
    Backup-Once
    # 沿用原来的“跳过代理”列表（内网直连），没有则用默认
    $override = 'localhost;127.0.0.1;<local>'
    try {
        $old = Get-Content $Backup -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($old.ProxyOverride -and $old.ProxyOverride.value) {
            $override = [string]$old.ProxyOverride.value
            if ($override -notlike '*127.0.0.1*') { $override = $override + ';127.0.0.1' }
        }
    } catch {}
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($RegSubKey, $true)
    $key.SetValue('ProxyEnable', 1, [Microsoft.Win32.RegistryValueKind]::DWord)
    $key.SetValue('ProxyServer', "$Bind`:$Port", [Microsoft.Win32.RegistryValueKind]::String)
    $key.SetValue('ProxyOverride', $override, [Microsoft.Win32.RegistryValueKind]::String)
    if ($key.GetValueNames() -contains 'AutoConfigURL') { $key.DeleteValue('AutoConfigURL', $false) }
    $key.Close()
    Notify-WinInet
}

function Restore-SystemProxy {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($RegSubKey, $true)
    $restored = $false
    if (Test-Path $Backup) {
        try {
            $data = Get-Content $Backup -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($n in $RegNames) {
                $prop = $data.PSObject.Properties[$n]
                if ($null -ne $prop) {
                    Set-ProxyValue $key $n $prop.Value.value $prop.Value.kind
                } elseif ($key.GetValueNames() -contains $n) {
                    $key.DeleteValue($n, $false)
                }
            }
            $restored = $true
        } catch {}
    }
    if (-not $restored) {
        $key.SetValue('ProxyEnable', 0, [Microsoft.Win32.RegistryValueKind]::DWord)
    }
    $key.Close()
    if (Test-Path $Backup) { Remove-Item $Backup -Force -ErrorAction SilentlyContinue }
    Notify-WinInet
}

# ---------- usque 进程 ----------
# 两个 usque 实例互不干扰，按“模式 + 端口”精确定位：
#   http-proxy 实例（-p 18080）→ 「daili - 开启」浏览器/系统代理
#   socks      实例（-p 18081）→ 「daili - 仅UU远程」给 UU远程 等软件用
function Get-UsquePidsByMode([string]$usqueMode, [int]$port) {
    $ids = @()
    try {
        $procs = Get-CimInstance Win32_Process -Filter "Name='usque.exe'" -ErrorAction Stop
        foreach ($pr in $procs) {
            $cl = [string]$pr.CommandLine
            if ($cl -match '\busque\.exe\b' -and $cl -match ("\s" + [regex]::Escape($usqueMode) + "\s") -and $cl -match ("-p\s+" + $port + "(\s|$)")) {
                $ids += [int]$pr.ProcessId
            }
        }
    } catch {
        try {
            Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue | ForEach-Object { $ids += [int]$_.OwningProcess }
        } catch {}
    }
    return ($ids | Select-Object -Unique)
}

function Stop-UsqueByMode([string]$usqueMode, [int]$port) {
    foreach ($procId in (Get-UsquePidsByMode $usqueMode $port)) {
        Stop-Process -Id $procId -Force -ErrorAction SilentlyContinue
    }
}

function Test-Port([int]$p) {
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $ar = $c.BeginConnect('127.0.0.1', $p, $null, $null)
        if ($ar.AsyncWaitHandle.WaitOne(400, $false)) { $c.EndConnect($ar); return $true }
        return $false
    } catch { return $false } finally { $c.Close() }
}

function Start-One([string]$mode, [string]$listenPort, [string]$outLog, [string]$errLog) {
    $argList = @($mode, '-c', $UsqueCfg, '-b', $Bind, '-p', $listenPort, '--http2', '-s', $SniSpoof)
    if ($mode -eq 'socks') {
        # 启动即建立隧道并保持重连，避免 UU远程 先于隧道就绪连接而被报 -100
        $argList += '--always-reconnect'
    }
    $p = Start-Process -FilePath $UsqueExe -ArgumentList $argList -WorkingDirectory $Dir `
        -WindowStyle Hidden -PassThru -RedirectStandardOutput $outLog -RedirectStandardError $errLog
    for ($i = 0; $i -lt 40; $i++) {
        if (Test-Port ([int]$listenPort)) { return $p }
        if ($p.HasExited) { break }
        Start-Sleep -Milliseconds 250
    }
    Stop-UsqueByMode $mode ([int]$listenPort)
    Write-Host "usque ($mode) 启动失败，详见 $errLog"
    exit 1
}

function Start-Usque {
    if (-not (Test-Path $UsqueExe) -or -not (Test-Path $UsqueCfg)) {
        Write-Host '缺少 usque.exe 或 config.json（应和本脚本放在同一文件夹）'
        exit 1
    }
    $script:Procs = @()
    $script:OwnedModes = @()
    # 只重启本模式自己的实例，不动另一个模式正在跑的实例
    if ($Mode -eq 'http' -or $Mode -eq 'all') {
        Stop-UsqueByMode 'http-proxy' $Port
        Start-Sleep -Milliseconds 300
        $script:OwnedModes += ,@('http-proxy', $Port)
        $script:Procs += Start-One 'http-proxy' "$Port" $LogOut $LogErr
    }
    if ($Mode -eq 'socks' -or $Mode -eq 'all') {
        Stop-UsqueByMode 'socks' $SocksPort
        Start-Sleep -Milliseconds 300
        $script:OwnedModes += ,@('socks', $SocksPort)
        $script:Procs += Start-One 'socks' "$SocksPort" $LogOutS $LogErrS
    }
}

function Test-Tunnel {
    for ($i = 0; $i -lt 4; $i++) {
        try {
            $r = Invoke-WebRequest -Uri 'https://www.cloudflare.com/cdn-cgi/trace' `
                -Proxy "http://$Bind`:$Port" -TimeoutSec 15 -UseBasicParsing
            $info = @{}
            foreach ($line in ($r.Content -split "`n")) {
                if ($line -match '^([^=]+)=(.*)$') { $info[$Matches[1].Trim()] = $Matches[2].Trim() }
            }
            return $info
        } catch { Start-Sleep -Milliseconds 1500 }
    }
    return $null
}

function Test-TunnelSocks {
    $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
    if (-not (Test-Path $curl)) { return $null }
    for ($i = 0; $i -lt 4; $i++) {
        try {
            $out = & $curl -s --max-time 15 -x "socks5h://$Bind`:$SocksPort" 'https://www.cloudflare.com/cdn-cgi/trace' 2>$null
            if ($out) {
                $info = @{}
                foreach ($line in ($out -split "`n")) {
                    if ($line -match '^([^=]+)=(.*)$') { $info[$Matches[1].Trim()] = $Matches[2].Trim() }
                }
                if ($info.ContainsKey('ip')) { return $info }
            }
            Start-Sleep -Milliseconds 1500
        } catch {}
    }
    return $null
}

# ---------- 主流程 ----------
$script:Cleaned = $false
$script:ProxyTouched = $false
$script:OwnedModes = @()
function Cleanup {
    if ($script:Cleaned) { return }
    $script:Cleaned = $true
    foreach ($p in $script:Procs) {
        if ($null -ne $p) {
            try { if (-not $p.HasExited) { $p.Kill() } } catch {}
        }
    }
    # 只收尾本模式自己启动的实例，不碰另一个模式的 usque
    foreach ($m in $script:OwnedModes) { Stop-UsqueByMode $m[0] ([int]$m[1]) }
    if ($script:ProxyTouched) { Restore-SystemProxy }
}

if ($RestoreOnly) {
    Stop-UsqueByMode 'http-proxy' $Port
    if (Test-Path $Backup) {
        Restore-SystemProxy
        Write-Host '已关闭 daili 浏览器代理（HTTP 18080）并恢复原来的系统代理设置。'
    } else {
        Write-Host '已关闭 daili 浏览器代理（HTTP 18080）；当前没有由它修改过的系统代理需要恢复。'
    }
    Write-Host '（「daili - 仅UU远程」的 SOCKS5 18081 是独立开关，不受影响。）'
    exit 0
}

Start-Usque
if ($Mode -ne 'socks') {
    Enable-SystemProxy
    $script:ProxyTouched = $true
}

Write-Host '============================================================'
if ($Mode -eq 'socks') {
    Write-Host 'daili 已开启 —— 仅 UU远程 模式（只开 SOCKS5，不改系统代理）'
    Write-Host "本机 SOCKS5 代理： $Bind`:$SocksPort   —— UU远程 里填这个"
    Write-Host '系统代理未改动：浏览器仍直连，不受影响。'
    Write-Host '正在检测隧道……'
    $info = Test-TunnelSocks
} else {
    if ($Mode -eq 'http') {
        Write-Host 'daili 已开启（usque / Cloudflare WARP，免 Python）'
        Write-Host '—— 仅浏览器 / 系统代理模式（不开 UU远程 的 SOCKS5，UU远程 用「daili - 仅UU远程」单独开）'
    } else {
        Write-Host 'daili 已开启（usque / Cloudflare WARP，免 Python）'
    }
    Write-Host "本机 HTTP 代理：   http://$Bind`:$Port   （系统代理，浏览器自动使用）"
    if ($Mode -eq 'all') {
        Write-Host "本机 SOCKS5 代理： $Bind`:$SocksPort          （给 UU远程 等设置里选 SOCKS5 的软件用）"
    }
    Write-Host '系统代理已自动设为上面的 HTTP 地址 —— 浏览器里直接输入任何网址即可。'
    Write-Host '正在检测隧道……'
    $info = Test-Tunnel
}
if ($null -ne $info -and $info.ContainsKey('ip')) {
    Write-Host ("隧道连通 OK  出口 IP: {0}  位置: {1}" -f $info['ip'], $info['loc'])
} else {
    Write-Host '隧道暂未连通（稍等几秒，第一次打开网页时会自动建立连接）'
}
Write-Host '------------------------------------------------------------'
if ($Mode -eq 'socks') {
    Write-Host '保持本窗口开启；按 Ctrl+C 或直接关闭本窗口 = 关闭本代理。'
} else {
    Write-Host '保持本窗口开启；按 Ctrl+C 或直接关闭本窗口 = 关闭代理并自动恢复系统代理。'
}
Write-Host '============================================================'

try {
    while ($true) {
        $dead = $false
        foreach ($p in $script:Procs) { if ($null -ne $p -and $p.HasExited) { $dead = $true } }
        if ($dead) {
            if ($script:ProxyTouched) { Write-Host 'usque 进程已退出，正在恢复系统代理……' }
            else { Write-Host 'usque 进程已退出，正在关闭……' }
            break
        }
        Start-Sleep -Milliseconds 500
    }
} finally {
    Cleanup
    if ($script:ProxyTouched) { Write-Host '已关闭代理并恢复原来的系统代理设置。' }
    else { Write-Host '已关闭代理（系统代理未被改动）。' }
}