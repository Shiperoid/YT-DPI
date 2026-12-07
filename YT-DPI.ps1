$script:OriginalFilePath = [System.Environment]::GetEnvironmentVariable("SCRIPT_PATH", "Process")
if (-not $script:OriginalFilePath) { $script:OriginalFilePath = $MyInvocation.MyCommand.Path }
if (-not $script:OriginalFilePath) { $script:OriginalFilePath = $MyInvocation.InvocationName }

# --- CLI (3.0): парсим до TUI, чтобы --batch работал без интерактива ---
$script:BatchMode = $false
$script:NoExtras = $false
$script:JsonReportPath = $null
$script:TxtReportPath = $null
$script:DAESceneScript = $null
$script:CliArgs = @($args)
for ($__i = 0; $__i -lt $script:CliArgs.Count; $__i++) {
    $a = [string]$script:CliArgs[$__i]
    switch -Regex ($a) {
        '^--batch$' { $script:BatchMode = $true; continue }
        '^--no-extras$' { $script:NoExtras = $true; continue }
        '^--json$' {
            if ($__i + 1 -lt $script:CliArgs.Count) { $script:JsonReportPath = [string]$script:CliArgs[++$__i] }
            else { $script:JsonReportPath = "" }
            continue
        }
        '^--json=(.+)$' { $script:JsonReportPath = $Matches[1]; continue }
        '^--report$' {
            if ($__i + 1 -lt $script:CliArgs.Count) { $script:TxtReportPath = [string]$script:CliArgs[++$__i] }
            else { $script:TxtReportPath = "" }
            continue
        }
        '^--report=(.+)$' { $script:TxtReportPath = $Matches[1]; continue }
        '^--scene$' {
            if ($__i + 1 -lt $script:CliArgs.Count) { $script:DAESceneScript = [string]$script:CliArgs[++$__i] }
            else { $script:DAESceneScript = "" }
            continue
        }
        '^--scene=(.+)$' { $script:DAESceneScript = $Matches[1]; continue }
        '^--help$|^-h$' {
            Write-Host "YT-DPI 3.3 — справка по запуску:"
            Write-Host "  YT-DPI.bat [--batch] [--no-extras] [--json путь] [--report путь] [--scene путь.psd1]"
            Write-Host "  --batch       пакетная проверка без интерфейса; сохраняет отчёты; код выхода 0/1/2"
            Write-Host "  --no-extras   только проверка доменов; без DNS/TCP16/IP-SNI и диагностики YouTube"
            Write-Host "  --json путь   путь к JSON-отчёту (по умолчанию YT-DPI_Report.json рядом со скриптом)"
            Write-Host "  --report путь TXT-отчёт (по умолчанию при --batch: YT-DPI_Report.txt)"
            Write-Host "  --scene путь  пользовательская PSD1-сцена загрузки"
            exit 0
        }
    }
}

$ErrorActionPreference = "SilentlyContinue"
$script:CurrentWindowWidth = 0
$script:CurrentWindowHeight = 0
$script:UiLayoutWidth = $null
$script:UiLayoutHeight = $null
$script:VpnUiCache = $null
$script:VpnUiCacheAt = 0

$script:UiHeaderLayoutCache = $null
$script:UiHeaderLayoutCacheKey = ''

$script:UiLayoutCache = $null
$script:UiLayoutCacheKey = ''

$script:UiShowLatBarsCache = $null
$script:UiGraphCharsetCache = $null
if (-not $script:BatchMode) {
    try { [Console]::BufferHeight = [Console]::WindowHeight } catch { }
    try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
    try { [Console]::InputEncoding = [System.Text.Encoding]::UTF8 } catch { }
    try { [Console]::CursorVisible = $false } catch { }
    try { [Console]::CursorSize = 1 } catch { }
    # Boot Sequence запускается после объявления функций и подготовки C#-ядра.
    # Здесь намеренно нет прежней строки [ BOOT ] Loading YT-DPI...
} else {
    try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
}
$ErrorActionPreference = "Continue"

$DebugPreference = "SilentlyContinue"

# Безопасно по умолчанию: не отключаем проверку TLS-сертификатов
$script:AllowInsecureTls = $false
if ($script:AllowInsecureTls) {
    [Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }
}
[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12 -bor [System.Net.SecurityProtocolType]::Tls13
[System.Net.ServicePointManager]::DefaultConnectionLimit = 100

$scriptVersion = "3.3"
# ===== ОТЛАДКА =====
$debugEnvRaw = [System.Environment]::GetEnvironmentVariable("YT_DPI_DEBUG", "Process")
if (-not $debugEnvRaw) { $debugEnvRaw = [System.Environment]::GetEnvironmentVariable("YT_DPI_DEBUG", "User") }
if (-not $debugEnvRaw) { $debugEnvRaw = [System.Environment]::GetEnvironmentVariable("YT_DPI_DEBUG", "Machine") }
$DEBUG_ENABLED = [string]$debugEnvRaw -match '^(?i:1|true|yes|on)$'
# В хвосте строки DEBUG в UI: добавить PID (по умолчанию выкл — безопаснее для скриншотов)
$script:DebugHudIncludePid = $false

$forceFreshEnvRaw = [System.Environment]::GetEnvironmentVariable("YT_DPI_FORCE_NET_REFRESH", "Process")
if (-not $forceFreshEnvRaw) { $forceFreshEnvRaw = [System.Environment]::GetEnvironmentVariable("YT_DPI_FORCE_NET_REFRESH", "User") }
if (-not $forceFreshEnvRaw) { $forceFreshEnvRaw = [System.Environment]::GetEnvironmentVariable("YT_DPI_FORCE_NET_REFRESH", "Machine") }
$script:ForceFreshNetInfo = [string]$forceFreshEnvRaw -match '^(?i:1|true|yes|on)$'
$DebugLogRoot = if ($script:ParentDirForReports) { $script:ParentDirForReports } elseif ($script:OriginalFilePath) { Split-Path -Parent $script:OriginalFilePath } else { (Get-Location).Path }
$DebugLogFile = Join-Path $DebugLogRoot "YT-DPI_Debug.log"

# Встроенное ядро C# (один исходный PS1; без внешних DLL/CS-файлов).
if (-not ('YtDpiCoreV4' -as [type])) {
    $ytDpiCoreSource = @'
using System;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;

public static class YtDpiCoreV4
{
    private static readonly object Sync = new object();
    private static string LastLine = null;
    private static DateTime LastUtc = DateTime.MinValue;
    private static int RepeatCount = 0;

    public static void Log(string path, string level, string message)
    {
        if (String.IsNullOrEmpty(path)) return;
        string clean = (message ?? String.Empty).Replace("\r", " ").Replace("\n", " ");
        string line = "[" + DateTime.Now.ToString("HH:mm:ss.fff") + "] [" + (level ?? "DEBUG") + "] " + clean;
        lock (Sync)
        {
            DateTime now = DateTime.UtcNow;
            if (String.Equals(clean, LastLine, StringComparison.Ordinal) && (now - LastUtc).TotalMilliseconds < 1500)
            {
                RepeatCount++;
                LastUtc = now;
                return;
            }
            if (RepeatCount > 0)
            {
                File.AppendAllText(path, "[" + DateTime.Now.ToString("HH:mm:ss.fff") + "] [INFO] previous message repeated " + RepeatCount + " times" + Environment.NewLine, new UTF8Encoding(false));
                RepeatCount = 0;
            }
            File.AppendAllText(path, line + Environment.NewLine, new UTF8Encoding(false));
            LastLine = clean;
            LastUtc = now;
        }
    }

    public static string Cell(string value, int width, bool rightAlign)
    {
        if (width <= 0) return String.Empty;
        string s = value ?? String.Empty;
        if (s.Length > width) s = s.Substring(0, width);
        return rightAlign ? s.PadLeft(width) : s.PadRight(width);
    }

    public static string CenterCell(string value, int width)
    {
        if (width <= 0) return String.Empty;
        string s = value ?? String.Empty;
        if (s.Length > width) s = s.Substring(0, width);
        int left = (width - s.Length) / 2;
        return s.PadLeft(s.Length + left).PadRight(width);
    }

    public static TcpClient ConnectTcp(IPAddress address, int port, int timeoutMs, out int elapsedMs, out string error)
    {
        elapsedMs = 0; error = String.Empty;
        var sw = System.Diagnostics.Stopwatch.StartNew();
        var client = new TcpClient(address.AddressFamily);
        IAsyncResult ar = null;
        try
        {
            ar = client.BeginConnect(address, port, null, null);
            if (!ar.AsyncWaitHandle.WaitOne(Math.Max(100, timeoutMs)))
            { error = "TIMEOUT"; client.Close(); return null; }
            client.EndConnect(ar);
            return client;
        }
        catch (SocketException ex)
        { error = ex.SocketErrorCode.ToString(); client.Close(); return null; }
        catch (Exception ex)
        { error = ex.GetType().Name; client.Close(); return null; }
        finally
        {
            sw.Stop(); elapsedMs = (int)Math.Min(Int32.MaxValue, sw.ElapsedMilliseconds);
            if (ar != null) try { ar.AsyncWaitHandle.Close(); } catch { }
        }
    }
}
'@
    try { Add-Type -TypeDefinition $ytDpiCoreSource -Language CSharp -ErrorAction Stop } catch { }
}

$SCRIPT:CONST = @{
    TimeoutMs    = 700
    ProxyTimeout = 1200
    HttpPort     = 80
    HttpsPort    = 443
    Tls13Proto   = 12288
    AnimFps      = 30
    ScanPoolMinWorkers    = 8
    ScanPoolDirectMax     = 24
    ScanPoolProxyMax      = 12
    ScanPoolCpuMultiplier = 3
    Mutex = @{ WaitMs = 7000 }
    Scan = @{
        HttpDirectCapMs       = 600
        TlsFastMsDirect       = 800
        TlsFastMsProxy        = 1200
        TlsRetryMsDirect      = 1300
        TlsRetryMsProxyFloor  = 1300
    }
    NetInfo = @{
        WebFastDefaultMs      = 1000
        RedirectorMs          = 700
        GeoPerRequestMs       = 500
        Ipv6ProbeWaitMs       = 350
        RedirectorRequestMs   = 700
    }
    ProxySelfTest = @{
        DetectTcpConnectMs = 700
        DetectStreamRwMs   = 800
        QuickTunnelMs      = 2000
        TcpToProxyMs       = 1500
        Tunnel443Ms        = 2000
        HttpGstaticMs      = 1300
        HttpSlowWarnMs     = 1500
        PauseAfterTcpMs    = 60
        PauseAfterTunnelMs = 60
        PauseAfterHttpMs   = 80
    }
    UiScan = @{
        StatusBarThrottleCollectMs = 90
        StatusBarThrottleRevealMs  = 110
        RevealAnimFps            = 48
        ResizeDebounceMs         = 600
    }
    HttpMisc = @{
        GitHubReleaseApiMs      = 1500
        RedirectorViaProxyMs    = 1200
        GeoProviderViaProxyMs   = 500
    }
    DnsProbe = @{
        TimeoutMs = 1500
        Hosts     = @("youtube.com", "googlevideo.com", "i.ytimg.com")
        DohUrls   = @(
            "https://cloudflare-dns.com/dns-query",
            "https://dns.google/resolve"
        )
    }
    Tcp16 = @{
        BytesTarget   = 32768
        DropMinBytes  = 12288
        DropMaxBytes  = 24576
        TimeoutMs     = 4000
        HostFallback  = "googlevideo.com"
    }
    IpVsSni = @{
        YoutubeSni = "www.youtube.com"
        ControlSni = "ya.ru"
        TimeoutMs  = 1500
    }
    Batch = @{
        DefaultJsonName = "YT-DPI_Report.json"
        DefaultTxtName  = "YT-DPI_Report.txt"
    }
    BypassProcessNames = @(
        "winws", "goodbyedpi", "GoodbyeDPI", "zapret", "zapret2",
        "byedpi", "ByeDPI", "ciadpi", "blockcheck", "WinDivert"
    )
    Graph = @{
        DefaultWidth   = 10
        LatBarWidth    = 6
        PathMaxHops    = 15
        PathSamples    = 3
        PathIntervalMs = 200
        PathTimeoutMs  = 1000
    }
    UI = @{
        Num = 1; Dom = 6; IP = 50; HTTP = 68; T12 = 76; T13 = 86; Lat = 96; Ver = 110
    }
    NavStr = "[ГОТОВО] [ENTER] СКАН | [S] НАСТР. | [P] ПРОКСИ | [D] DNS | [G] ПУТЬ | [E] ТЕСТЫ | [U] ОБН. | [R] ОТЧЁТ | [H] СПРАВКА | [Q] ВЫХОД"
}
$CONST = $SCRIPT:CONST

$script:ExtraDiag = [ordered]@{
    BypassTools = @{ Detected = $false; Names = @() }
    Dns = @()
    Tcp16 = $null
    IpVsSni = $null
    YoutubeDelivery = $null
    RstStats = @{ RstCh = 0; RstPost = 0 }
    Recommendations = @()
}
$script:ParentDirForReports = Split-Path -Parent $script:OriginalFilePath
if (-not $script:ParentDirForReports) { $script:ParentDirForReports = (Get-Location).Path }
if ($null -eq $script:JsonReportPath) { $script:JsonReportPath = $null }
elseif ($script:JsonReportPath -eq "") { $script:JsonReportPath = Join-Path $script:ParentDirForReports $CONST.Batch.DefaultJsonName }
if ($null -eq $script:TxtReportPath) { $script:TxtReportPath = $null }
elseif ($script:TxtReportPath -eq "") { $script:TxtReportPath = Join-Path $script:ParentDirForReports $CONST.Batch.DefaultTxtName }
if ($script:BatchMode -and -not $script:JsonReportPath) {
    $script:JsonReportPath = Join-Path $script:ParentDirForReports $CONST.Batch.DefaultJsonName
}
if ($script:BatchMode -and -not $script:TxtReportPath) {
    $script:TxtReportPath = Join-Path $script:ParentDirForReports $CONST.Batch.DefaultTxtName
}

# ===== ЛОГИРОВАНИЕ И РОТАЦИЯ =====
$maxLogSizeBytes = 5 * 1024 * 1024
if (Test-Path $DebugLogFile) {
    try {
        $fileInfo = Get-Item $DebugLogFile
        if ($fileInfo.Length -gt $maxLogSizeBytes) {
            $backupName = [System.IO.Path]::GetFileNameWithoutExtension($DebugLogFile) + "_" + (Get-Date -Format 'yyyyMMdd_HHmmss') + ".log"
            Move-Item $DebugLogFile (Join-Path (Split-Path $DebugLogFile -Parent) $backupName) -Force
        }
    } catch { }
}

function Test-DebugLogEnabled {
    if ($DEBUG_ENABLED) { return $true }
    try {
        if ($script:Config -and ($script:Config.DebugLogEnabled -eq $true)) { return $true }
    } catch { }
    return $false
}

# Полные ПК/пользователь/пути в заголовке лога — только при явном согласии (конфиг или YT_DPI_DEBUG_IDENTIFIERS).
function Test-DebugLogWriteFullIdentifiers {
    $raw = [System.Environment]::GetEnvironmentVariable("YT_DPI_DEBUG_IDENTIFIERS", "Process")
    if (-not $raw) { $raw = [System.Environment]::GetEnvironmentVariable("YT_DPI_DEBUG_IDENTIFIERS", "User") }
    if (-not $raw) { $raw = [System.Environment]::GetEnvironmentVariable("YT_DPI_DEBUG_IDENTIFIERS", "Machine") }
    if ([string]$raw -match '^(?i:1|true|yes|on)$') { return $true }
    try {
        if ($script:Config -and ($script:Config.DebugLogFullIdentifiers -eq $true)) { return $true }
    } catch { }
    return $false
}

function Get-DebugHudTail {
    param([int]$maxLen = 0)

    # Определяем редакцию (Core / Desktop) и версию PowerShell
    $edition = if ($PSVersionTable.PSEdition) { [string]$PSVersionTable.PSEdition } else { 'Desktop' }
    $version = $PSVersionTable.PSVersion.ToString()  # например "7.6.2" или "5.1.19041.1"
    $editionVersion = "$edition $version"

    # Проверка прав администратора
    try {
        $isAdm = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { $isAdm = $false }
    $au = if ($isAdm) { 'Адм' } else { 'Польз' }

    # IpPreference из конфига
    $ipPref = '?'
    try { if ($script:Config -and $script:Config.IpPreference) { $ipPref = [string]$script:Config.IpPreference } } catch { }

    # TlsMode из конфига
    $tls = 'Авто'
    try { if ($script:Config -and $script:Config.TlsMode) { $tls = [string]$script:Config.TlsMode } } catch { }

    # Прокси
    $px = if ($global:ProxyConfig -and $global:ProxyConfig.Enabled) { 'Прокси+' } else { 'Прокси-' }

    # Размер окна консоли
    try {
        $ww = [Console]::WindowWidth
        $wh = [Console]::WindowHeight
    } catch { $ww = 0; $wh = 0 }

    # Собираем базовую строку (теперь с редакцией и версией)
    $base = " ${editionVersion} ${au} ${ipPref} ${tls} ${px} ${ww}x${wh}"

    # Добавляем PID, если требуется
    if ($script:DebugHudIncludePid) { $base = "PID=$PID $base" }

    # Обрезаем до максимальной длины, если нужно
    if ($maxLen -gt 0 -and $base.Length -gt $maxLen) { return $base.Substring(0, $maxLen) }
    return $base
}

function Write-DebugLog {
    param(
        [Parameter(Mandatory=$true)][string]$msg,
        [string]$level = "DEBUG",
        [string]$Prefix = ""
    )
    $lvl = [string]$level
    
    # Умная проверка: работает и в главном скрипте (через $script:Config), 
    # и в воркере (через переданный аргумент $DEBUG_ENABLED)
    $isEnabled = $false
    try {
        if ($DEBUG_ENABLED) { $isEnabled = $true }
        elseif ($script:Config -and $script:Config.DebugLogEnabled -eq $true) { $isEnabled = $true }
    } catch {}

    # Если отладка выключена и это не критическая ошибка — молча выходим (файл не создается!)
    if (-not $isEnabled -and $lvl -notin @('WARN','ERROR','FATAL')) { return }
    
    $finalMsg = $msg
    if ($Prefix) { $finalMsg = "[$Prefix] $msg" }

    try {
        if ('YtDpiCoreV4' -as [type]) {
            [YtDpiCoreV4]::Log([string]$DebugLogFile, $lvl, [string]$finalMsg)
        } else {
            $line = "[$(Get-Date -Format 'HH:mm:ss.fff')] [$lvl] $([string]$finalMsg -replace '[\r\n]+',' ')`r`n"
            [System.IO.File]::AppendAllText($DebugLogFile, $line, (New-Object System.Text.UTF8Encoding($false)))
        }
    } catch { }
}

# Данные для заголовка лога: собираем всегда (раньше только при YT_DPI_DEBUG — в логе из конфига были «заглушки»)
try {
    $isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
} catch { $isAdmin = $false }
try { $osInfo = Get-CimInstance Win32_OperatingSystem } catch { $osInfo = @{ Caption = "Windows (Legacy)"; Version = "Unknown" } }

$script:DebugSessionHeaderWritten = $false

function Write-DebugLogSessionHeaderIfNeeded {
    if (-not (Test-DebugLogEnabled)) { return }
    if ($script:DebugSessionHeaderWritten) { return }
    $script:DebugSessionHeaderWritten = $true

    Write-DebugLog "==================== YT-DPI SESSION START ====================" "INFO"
    Write-DebugLog "Скрипт версия: $scriptVersion" "INFO"
    Write-DebugLog "ОС: $($osInfo.Caption) ($($osInfo.Version))" "INFO"
    Write-DebugLog "PowerShell: $($PSVersionTable.PSEdition) $($PSVersionTable.PSVersion) | PID: $PID" "INFO"
    Write-DebugLog "Права: $(if ($isAdmin) { 'Администратор' } else { 'Пользователь' })" "INFO"
    if (Test-DebugLogWriteFullIdentifiers) {
        Write-DebugLog "Компьютер: $env:COMPUTERNAME | Пользователь Windows: $env:USERNAME | Домен/рабочая группа: $env:USERDOMAIN" "INFO"
    } else {
        Write-DebugLog "Узел/пользователь Windows: [обезличено] (полные данные: п.5 в настройках или YT_DPI_DEBUG_IDENTIFIERS=1)" "INFO"
    }
    Write-DebugLog "Локаль: $([System.Globalization.CultureInfo]::CurrentCulture.Name)" "INFO"
    try {
        Write-DebugLog "Архитектура: OS 64-bit=$([System.Environment]::Is64BitOperatingSystem), процесс PowerShell 64-bit=$([System.Environment]::Is64BitProcess)" "INFO"
    } catch { }

    # ---------- статус загрузки целей ----------
    if (Get-Variable -Name BaseTargets -Scope Script -ErrorAction SilentlyContinue) {
        $targetsCount = $BaseTargets.Count
        if ($script:CustomTargetsLoaded) {
            Write-DebugLog "Список целей: загружен из кастомного файла ($targetsCount шт.)" "INFO"
        } else {
            Write-DebugLog "Список целей: используется встроенный список ($targetsCount шт.)" "INFO"
            if (Get-Variable -Name NetInfo -Scope Script -ErrorAction SilentlyContinue) {
                if ($NetInfo.CDN -and $NetInfo.CDN -notin $BaseTargets) {
                    Write-DebugLog "Примечание: встроенный список будет дополнен CDN-адресом: $($NetInfo.CDN)" "INFO"
                }
            }
        }
    } else {
        Write-DebugLog "Список целей: не определён (переменная BaseTargets не найдена)" "WARN"
    }
    # -------------------------------------------------------

    if (Test-DebugLogWriteFullIdentifiers) {
        Write-DebugLog "Путь к скрипту: $script:OriginalFilePath" "INFO"
        Write-DebugLog "Рабочая папка: $((Get-Location).Path)" "INFO"
        Write-DebugLog "Лог-файл: $DebugLogFile | YT_DPI_DEBUG (env): $DEBUG_ENABLED | DebugLogEnabled (config): $(if ($script:Config -and $script:Config.DebugLogEnabled) { $true } else { $false })" "INFO"
    } else {
        $scriptLeaf = if ($script:OriginalFilePath) { [System.IO.Path]::GetFileName($script:OriginalFilePath) } else { '?' }
        Write-DebugLog "Путь к скрипту: [обезличено] (только имя файла: $scriptLeaf)" "INFO"
        Write-DebugLog "Рабочая папка: [обезличено]" "INFO"
        Write-DebugLog "Лог-файл: YT-DPI_Debug.log (рядом со скриптом, полный путь скрыт) | YT_DPI_DEBUG (env): $DEBUG_ENABLED | DebugLogEnabled (config): $(if ($script:Config -and $script:Config.DebugLogEnabled) { $true } else { $false })" "INFO"
    }
    Write-DebugLog "============================================================" "INFO"
    if ($DEBUG_ENABLED) {
        Write-DebugLog "Лог при старте очищался/ротировался по правилам env YT_DPI_DEBUG." "INFO"
    } else {
        Write-DebugLog "Запись лога включена без очистки файла при старте (только конфиг или env без предочистки)." "INFO"
    }
}

# Заголовок сессии пишем после финального пути к логу и Load-Config (см. Initialize-AppState)
# --- ОТКЛЮЧЕНИЕ ВЫДЕЛЕНИЯ МЫШЬЮ ---
Write-DebugLog "Отключаем QuickEdit..."
$code = @"
using System;
using System.Runtime.InteropServices;
public class ConsoleHelper {
    const uint ENABLE_K_EDIT = 0x0040;
    const int STD_INPUT_HANDLE = -10;
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern IntPtr GetStdHandle(int nStdHandle);
    [DllImport("kernel32.dll")]
    static extern bool GetConsoleMode(IntPtr hConsoleHandle, out uint lpMode);
    [DllImport("kernel32.dll")]
    static extern bool SetConsoleMode(IntPtr hConsoleHandle, uint dwMode);
    public static void DisableQuickEdit() {
        IntPtr consoleHandle = GetStdHandle(STD_INPUT_HANDLE);
        uint consoleMode;
        if (GetConsoleMode(consoleHandle, out consoleMode)) {
            consoleMode &= ~ENABLE_K_EDIT;
            SetConsoleMode(consoleHandle, consoleMode);
        }
    }
}
"@
function Initialize-ConsoleHelper {
    if (-not ([System.Management.Automation.PSTypeName]'ConsoleHelper').Type) {
        Add-Type -TypeDefinition $code -ErrorAction SilentlyContinue -WarningAction SilentlyContinue
    }
    if (([System.Management.Automation.PSTypeName]'ConsoleHelper').Type) {
        [ConsoleHelper]::DisableQuickEdit()
        Write-DebugLog "QuickEdit отключён." "INFO"
    }
}
Initialize-ConsoleHelper

# --- ГЛОБАЛЬНЫЕ НАСТРОЙКИ ---
$global:ProxyConfig = @{ Enabled = $false; Type = "HTTP"; Host = ""; Port = 0; User = ""; Pass = "" }
$script:DnsCache = @{}
$script:DnsCacheLock = New-Object System.Threading.Mutex($false, "Global\YT-DPI-DNS-Cache")
$script:NetInfo = $null
$script:Targets = $null
$script:LastScanResults = @()
$script:DynamicColPos = $null
$script:TableColumnLayout = $null
$script:TableColumnOffset = 0
$script:IpColumnWidth = 16
$script:UserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

# --- ИНИЦИАЛИЗАЦИЯ ПЕРЕМЕННЫХ ОКРУЖЕНИЯ ---
$script:Config = $null
$script:NetInfo = $null
$script:DnsCache = [hashtable]::Synchronized(@{}) # Сразу делаем его потокобезопасным
$script:LastScanResults = @()
# Уже был хотя бы один завершённый скан (для частичного «водопада» и отключения idle-арта)
$script:HasCompletedScan = $false
# Idle | Running | Finishing — защита от повторного Enter и конфликтов перерисовки во время сканирования
$script:ScanPhase = "Idle"
# 0 = нет задачи / ожидание; интерактивный EXTRA использует ExtrasPending и асинхронный PowerShell (не этапы 1..N)
$script:ExtrasStep = 0
$script:ExtrasPending = $false
$script:YoutubeDiagProgress = [hashtable]::Synchronized(@{
    Percent = 0
    Stage = 0
    Status = 'ОЖИДАНИЕ'
    Message = 'Ожидание запуска'
    Done = $false
    FinalResult = $null
    CdnStatus = 'ОЖИДАНИЕ'
    CdnDetail = ''
    Details = [hashtable]::Synchronized(@{})
})
$script:ExtrasPs = $null
$script:ExtrasHandle = $null
$script:ExtrasRunspace = $null
# Общий пул Runspace для сканирования (повторно используется при каждом запуске сканирования)
$script:ScanRunspacePool = $null
$script:ScanRunspacePoolFunctions = ''
$script:ScanRunspacePoolMax = 0
$script:ScanRunspacePoolForceRecreate = $false
# Прокрутка видимой области таблицы (для больших targets.txt)
$script:TableScrollOffset = 0
$script:MouseWheelRemainder = 0
# Непрокручивающая клавиша сохраняется при объединении потока нажатий стрелок
$script:PendingMainKey = $null
$script:StatusFeedbackCacheKey = $null
$script:StatusControlsCacheKey = $null
$script:StatusBarLayoutW = $null
$script:ResizePendingSince = $null
$script:ResizePendingW = $null
$script:ResizePendingH = $null
$script:BypassWarnShownThisSession = $false

# Фоновая задача для предзагрузки NetInfo
$script:BackgroundNetInfo = $null
$script:NetInfoUpdating = $false

function Start-BackgroundNetInfoUpdate {
    if ($script:NetInfoUpdating) { return }
    $script:NetInfoUpdating = $true

    $existing = Get-Job -Name "NetInfoUpdater" -ErrorAction SilentlyContinue
    if ($existing) {
        try { Stop-Job $existing -ErrorAction SilentlyContinue } catch {}
        try { Remove-Job $existing -Force -ErrorAction SilentlyContinue } catch {}
    }

    $proxySnapshot = $global:ProxyConfig
	$contextKey = Get-GeoProxyCacheKey

	Start-Job -Name "NetInfoUpdater" -ArgumentList @(
		[bool]$proxySnapshot.Enabled,
		$contextKey,
		[string]$proxySnapshot.Type,
		[string]$proxySnapshot.Host,
		[int]$proxySnapshot.Port,
		[string]$proxySnapshot.User,
		[string]$proxySnapshot.Pass
	) -ScriptBlock {
		param($ProxyEnabled, $ContextKey, $ProxyType, $ProxyHost, $ProxyPort, $ProxyUser, $ProxyPass)
        $geoProxy = $null
        if ($ProxyEnabled -and $ProxyHost -and $ProxyPort -gt 0) {
            if ($ProxyType -eq "HTTP") {
                $geoProxy = New-Object System.Net.WebProxy("http://${ProxyHost}:$ProxyPort")
                if ($ProxyUser) { $geoProxy.Credentials = New-Object System.Net.NetworkCredential($ProxyUser, $ProxyPass) }
            } elseif ($ProxyType -eq "SOCKS5") {
                # WebRequest не поддерживает транспорт SOCKS5. Пропускаем GEO-запросы, чтобы не раскрывать
                # публичный IP пользователя незаметным переходом на прямое подключение.
                $geoProxy = "UNSUPPORTED_SOCKS"
            }
        }
        function Invoke-WebRequestFast($url, $timeout = 3000) {
            try {
                if ($geoProxy -eq "UNSUPPORTED_SOCKS") { return "" }
                $req = [System.Net.WebRequest]::Create($url)
                if ($geoProxy) {
					$req.Proxy = $geoProxy
				}
				else {
					if ($ProxyEnabled) { return "" }
					$req.Proxy = [System.Net.GlobalProxySelection]::GetEmptyWebProxy()
				}
                $req.Timeout = $timeout
                $req.UserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64)"
                $resp = $req.GetResponse()
                $reader = New-Object System.IO.StreamReader($resp.GetResponseStream())
                $content = $reader.ReadToEnd()
                $resp.Close()
                return $content
            } catch { return "" }
        }

        $result = @{
            DNS = "UNKNOWN"
            CDN = "manifest.googlevideo.com"
            ISP = "Loading..."
            LOC = "Unknown"
            HasIPv6 = $false
        }

        # DNS (сначала WMI, затем DnsClient)
        try {
            $wmi = Get-CimInstance Win32_NetworkAdapterConfiguration -Filter "IPEnabled=True" |
                   Where-Object { $_.DNSServerSearchOrder -ne $null -and @($_.DNSServerSearchOrder).Count -gt 0 } |
                   Select-Object -First 1
            if ($wmi) { $result.DNS = [string](@($wmi.DNSServerSearchOrder)[0]) }
        } catch {}
        if ($result.DNS -eq "UNKNOWN") {
            try {
                $row = Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction Stop |
                    Where-Object { $_.ServerAddresses -and @($_.ServerAddresses).Count -gt 0 } |
                    Select-Object -First 1
                if ($row) { $result.DNS = [string](@($row.ServerAddresses)[0]) }
            } catch {}
        }

        # CDN через redirector
        try {
            $rnd = [guid]::NewGuid().ToString().Substring(0,8)
            $raw = Invoke-WebRequestFast "http://redirector.googlevideo.com/report_mapping?di=no&nocache=$rnd" 2000
            $cdnShort = $null
            if ($raw -match '=>\s+([\w-]+)') {
                $cdnShort = $matches[1]
            }
            if ($cdnShort -and $cdnShort -ne 'r1') {
                $result.CDN = "r1.$cdnShort.googlevideo.com"
            } else {
                if ($raw -match '=>\s*([a-zA-Z0-9.\-]+\.googlevideo\.com)') {
                    $result.CDN = $matches[1]
                }
            }
        } catch {}

        # GEO — сначала проверяем работающие узлы (ip-api / ipapi.co часто возвращают 403)
        $geoProviders = @(
            @{ Url = "https://api.ip.sb/geoip"; Kind = "ip.sb" },
            @{ Url = "https://ipwhois.app/json/"; Kind = "ipwhois" },
            @{ Url = "https://ipinfo.io/json"; Kind = "ipinfo" },
            @{ Url = "https://ifconfig.co/json"; Kind = "ifconfig" },
            @{ Url = "https://ip-api.com/json/?fields=status,countryCode,city,isp"; Kind = "ip-api" },
            @{ Url = "https://ipapi.co/json/"; Kind = "ipapi" }
        )
        foreach ($gp in $geoProviders) {
            $raw = Invoke-WebRequestFast $gp.Url 2000
            if ($raw -notmatch '\{.*\}') { continue }
            try {
                $data = $raw | ConvertFrom-Json
                $ispVal = $null; $locVal = $null
                switch ($gp.Kind) {
                    "ip.sb" {
                        if ($data.isp -and $data.country_code) {
                            $ispVal = $data.isp
                            $locVal = "$($data.city), $($data.country_code)"
                        }
                    }
                    "ipwhois" {
                        if ($data.success -eq $true -and $data.isp) {
                            $ispVal = $data.isp
                            $locVal = "$($data.city), $($data.country_code)"
                        }
                    }
                    "ipinfo" {
                        if (-not $data.error -and $data.org -and $data.country) {
                            $ispVal = ($data.org -split '\s+', 3)[0..1] -join ' '
                            $locVal = "$($data.city), $($data.country)"
                        }
                    }
                    "ifconfig" {
                        $org = if ($data.asn_org) { $data.asn_org } else { $data.org }
                        $cc = if ($data.country_iso) { $data.country_iso } else { $data.country }
                        if ($org -and $cc) {
                            $ispVal = $org
                            $locVal = if ($data.city) { "$($data.city), $cc" } else { [string]$cc }
                        }
                    }
                    "ip-api" {
                        if ($data.status -eq "success" -and $data.isp) {
                            $ispVal = $data.isp
                            $locVal = "$($data.city), $($data.countryCode)"
                        }
                    }
                    "ipapi" {
                        if (-not $data.error -and $data.org -and $data.country_code) {
                            $ispVal = $data.org
                            $locVal = "$($data.city), $($data.country_code)"
                        }
                    }
                }
                if ($ispVal -and $locVal) {
                    $result.ISP = $ispVal -replace '(?i)\s*(LLC|Inc\.?|Ltd\.?|sp\. z o\.o\.|CJSC|OJSC|PJSC|PAO|ZAO|OOO|JSC|Private Enterprise|Group|Corporation)', ''
                    $result.LOC = $locVal
                    break
                }
            } catch {}
        }

        if ($result.ISP.Length -gt 25) { $result.ISP = $result.ISP.Substring(0, 22) + "..." }

        # IPv6 тест (быстрый)
        try {
            $t = New-Object System.Net.Sockets.TcpClient([System.Net.Sockets.AddressFamily]::InterNetworkV6)
            $a = $t.BeginConnect("ipv6.google.com", 80, $null, $null)
            if ($a.AsyncWaitHandle.WaitOne(1000)) {
                $t.EndConnect($a)
                $result.HasIPv6 = $true
            }
            $t.Close()
        } catch {}

        $result.TimestampTicks = (Get-Date).Ticks
		$result.NetworkContextKey = $ContextKey
        return $result
    } | Out-Null
}

# Функция проверки готовности фонового обновления
function Get-InitialNetworkInfo {
    $job = Get-Job -Name "NetInfoUpdater" -ErrorAction SilentlyContinue
    if ($job -and $job.State -eq "Completed") {
        $script:BackgroundNetInfo = Receive-Job $job
        Remove-Job $job
        $script:NetInfoUpdating = $false
        Write-DebugLog "Фоновое обновление NetInfo завершено" "INFO"
    }

    if (Test-NetInfoUsable $script:BackgroundNetInfo) {
        return $script:BackgroundNetInfo
    } elseif (Test-NetInfoUsable $script:Config.NetCache) {
        return $script:Config.NetCache
    } else {
        # Возвращаем заглушку, скан начнется мгновенно
        return @{
            DNS = "UNKNOWN"
            CDN = "manifest.googlevideo.com"
            ISP = "Detecting..."
            LOC = "Unknown"
            HasIPv6 = $false
            TimestampTicks = (Get-Date).Ticks
        }
    }
}


# --- НИЗКОУРОВНЕВЫЙ TLS ДВИЖОК (C#) ---
$tlsCode = @"
using System;
using System.Collections.Generic;
using System.Net.Sockets;
using System.Text;
using System.Linq;
using System.Security.Cryptography;
using System.IO;

public class TlsScanner {
    
	private static void FillRandomBytes(byte[] buffer) {
        using (var rng = RandomNumberGenerator.Create()) {
            rng.GetBytes(buffer);
        }
    }
	
	private static SocketException FindSocketException(Exception ex) {
        while (ex != null) {
            SocketException socketEx = ex as SocketException;
            if (socketEx != null) return socketEx;
            ex = ex.InnerException;
        }

        return null;
    }
	
	private static string ClassifyFailure(
        string stage,
        Exception ex,
        bool clientHelloSent,
        bool proxyMode,
        bool proxyTunnelEstablished
    ) {
        SocketException socketEx = FindSocketException(ex);

        if (proxyMode && !proxyTunnelEstablished) {
            if (socketEx != null) {
                return "PRX_ERR_" + stage +
                    "_SOCKET_" + ((int)socketEx.SocketErrorCode).ToString();
            }

            string proxyMessage = ex.Message.ToLowerInvariant();

            if (proxyMessage.Contains("proxy_eof")) {
                return "PRX_ERR_" + stage + "_EOF";
            }

            return "PRX_ERR_" + stage + "_" + ex.GetType().Name;
        }

        if (socketEx != null) {
            if (clientHelloSent &&
                (socketEx.SocketErrorCode == SocketError.ConnectionReset ||
                 socketEx.SocketErrorCode == SocketError.ConnectionAborted)) {
                return "RST";
            }

            if (socketEx.SocketErrorCode == SocketError.TimedOut) {
                return "TLS_TIMEOUT_" + stage;
            }

            return "TLS_ERROR_" + stage +
                "_SOCKET_" + ((int)socketEx.SocketErrorCode).ToString();
        }

        string message = ex.Message.ToLowerInvariant();

        if (message.Contains("timed out") ||
            message.Contains("timeout") ||
            message.Contains("истекло")) {
            return "TLS_TIMEOUT_" + stage;
        }

        if (ex is IOException && message.Contains("proxy_eof")) {
            return "TLS_EOF_" + stage;
        }

        if (clientHelloSent &&
            (message.Contains("connection reset") ||
             message.Contains("forcibly closed") ||
             message.Contains("сброс"))) {
            return "RST";
        }

        return "TLS_ERROR_" + stage + "_" + ex.GetType().Name;
    }
	
    public static string TestT13(string targetIp, string host, string proxyHost, int proxyPort, string user, string pass, string proxyType, int timeout) {
        bool proxyMode = !String.IsNullOrEmpty(proxyHost);
        bool proxyTunnelEstablished = !proxyMode;
        bool clientHelloSent = false;
        string stage = "TCP_CONNECT";
        try {
            using (TcpClient tcp = new TcpClient()) {
                string connectHost = string.IsNullOrEmpty(proxyHost) ? targetIp : proxyHost;
                int connectPort = string.IsNullOrEmpty(proxyHost) ? 443 : proxyPort;

                var ar = tcp.BeginConnect(connectHost, connectPort, null, null);
                if (!ar.AsyncWaitHandle.WaitOne(timeout)) return "TCP_TIMEOUT";
                tcp.EndConnect(ar);

                stage = "TCP_STREAM";

                NetworkStream stream = tcp.GetStream();
                stream.ReadTimeout = timeout;
                stream.WriteTimeout = timeout;
									
				stage = "PROXY_NEGOTIATION";					
									
                if (!string.IsNullOrEmpty(proxyHost)) {
                    if (String.Equals(proxyType, "SOCKS5", StringComparison.OrdinalIgnoreCase) ||
                        String.Equals(proxyType, "SOCKS", StringComparison.OrdinalIgnoreCase)) {
                        bool useAuth = !String.IsNullOrEmpty(user);
                        byte[] greeting = useAuth
                            ? new byte[] { 0x05, 0x02, 0x00, 0x02 }
                            : new byte[] { 0x05, 0x01, 0x00 };
                        stream.Write(greeting, 0, greeting.Length);
                        byte[] authResp = ReadExact(stream, 2);
                        if (authResp[0] != 0x05 || authResp[1] == 0xFF) return "PRX_ERR";
                        if (authResp[1] == 0x02) {
                            if (!useAuth) return "PRX_ERR";
                            byte[] ub = Encoding.UTF8.GetBytes(user);
                            byte[] pb = Encoding.UTF8.GetBytes(pass ?? "");
                            if (ub.Length > 255 || pb.Length > 255) return "PRX_ERR";
                            List<byte> auth = new List<byte> { 0x01, (byte)ub.Length };
                            auth.AddRange(ub); auth.Add((byte)pb.Length); auth.AddRange(pb);
                            byte[] authBytes = auth.ToArray();
                            stream.Write(authBytes, 0, authBytes.Length);
                            byte[] authResult = ReadExact(stream, 2);
                            if (authResult[0] != 0x01 || authResult[1] != 0x00) return "PRX_ERR";
                        } else if (authResp[1] != 0x00) return "PRX_ERR";
                        byte[] connectReq = BuildSocksConnect(host, 443);
                        stream.Write(connectReq, 0, connectReq.Length);
                        byte[] head = ReadExact(stream, 4);
                        if (head[0] != 0x05 || head[1] != 0x00) return "PRX_ERR";
                        int addrLen = head[3] == 0x01 ? 4 : (head[3] == 0x04 ? 16 : -1);
                        if (head[3] == 0x03) addrLen = ReadExact(stream, 1)[0];
                        if (addrLen < 0) return "PRX_ERR";
                        ReadExact(stream, addrLen + 2);
                        proxyTunnelEstablished = true;
                    } else {
                        string authority = host + ":443";
                        string connect = "CONNECT " + authority + " HTTP/1.1\r\nHost: " + authority + "\r\n";
                        if (!String.IsNullOrEmpty(user)) {
                            string token = Convert.ToBase64String(Encoding.UTF8.GetBytes(user + ":" + (pass ?? "")));
                            connect += "Proxy-Authorization: Basic " + token + "\r\n";
                        }
                        connect += "Proxy-Connection: Keep-Alive\r\n\r\n";
                        byte[] request = Encoding.ASCII.GetBytes(connect);
                        stream.Write(request, 0, request.Length);
                        string response = ReadHttpHeader(stream, timeout);
                        if (!(response.StartsWith("HTTP/1.1 200", StringComparison.OrdinalIgnoreCase) ||
                              response.StartsWith("HTTP/1.0 200", StringComparison.OrdinalIgnoreCase))) return "PRX_ERR";
                        proxyTunnelEstablished = true;
                    }
                }

                // Отправка ClientHello.
                stage = "CLIENTHELLO_WRITE";

                byte[] hello = BuildModernHello(host);
                stream.Write(hello, 0, hello.Length);

                clientHelloSent = true;

                // Ожидание первого ответа TLS-сервера.
                stage = "SERVER_RESPONSE_READ";

                byte[] header = ReadExact(stream, 5);
                int read = 5;

                if (read < 5) return "DRP";

                // 0x16 = Handshake (Server Hello) - Успех
                // 0x15 = TLS Alert. Если сервер прислал это, значит пакет валиден,
				// но серверу что-то не нравится. Для теста доступности это "OK" (сервер ответил).
				// 0x16 = Handshake (Server Hello) - Успех
				if (header[0] == 0x16) return "OK";

				// 0x15 = TLS Alert. Сервер отверг наш CH (или SNI не понравился).
				if (header[0] == 0x15) {
					byte[] desc = new byte[2];
					int r = 0; try { desc = ReadExact(stream, 2); r = 2; } catch { }
					if (r == 2) {
						switch (desc[1]) {
							case 0x28: return "ALERT_HANDSHAKE";     // 40 handshake_failure
							case 0x2f: return "ALERT_INAPPROPRIATE"; // 47 illegal_parameter
							case 0x46: return "ALERT_PROTOCOL";      // 70 protocol_version
							case 0x70: return "ALERT_NO_ALPN";       // 112 unrecognized_name
							case 0x78: return "ALERT_NO_APP_PROTO";  // 120 no_application_protocol
							default:   return "ALERT_" + desc[1].ToString("X2");
						}
					}
					return "ALERT";
				}

                return "DRP";
            }
        } catch (Exception ex) {
            return ClassifyFailure(
                stage,
                ex,
                clientHelloSent,
                proxyMode,
                proxyTunnelEstablished
            );
        }
    }

    private static byte[] ReadExact(NetworkStream stream, int count) {
        byte[] data = new byte[count];
        int offset = 0;
        while (offset < count) {
            int n = stream.Read(data, offset, count - offset);
            if (n <= 0) throw new IOException("proxy_eof");
            offset += n;
        }
        return data;
    }
    private static string ReadHttpHeader(NetworkStream stream, int timeout) {
        StringBuilder sb = new StringBuilder();
        byte[] one = new byte[1];
        while (sb.Length < 16384) {
            int n = stream.Read(one, 0, 1);
            if (n <= 0) throw new IOException("proxy_eof");
            sb.Append((char)one[0]);
            if (sb.ToString().EndsWith("\r\n\r\n", StringComparison.Ordinal)) return sb.ToString();
        }
        throw new IOException("proxy_header_too_large");
    }
    private static byte[] BuildSocksConnect(string host, int port) {
        List<byte> req = new List<byte> { 0x05, 0x01, 0x00, 0x03 };
        byte[] h = Encoding.ASCII.GetBytes(host);
        req.Add((byte)h.Length);
        req.AddRange(h);
        req.Add((byte)(port >> 8));
        req.Add((byte)(port & 0xFF));
        return req.ToArray();
    }

    private static byte[] BuildModernHello(string host) {
        List<byte> body = new List<byte>();
        body.AddRange(new byte[] { 0x03, 0x03 }); // legacy_version = TLS 1.2 (middlebox compat)

        byte[] random = new byte[32];
        FillRandomBytes(random);
        body.AddRange(random);

        // session_id (middlebox compat, 32 байта)
        body.Add(0x20);
        byte[] sessId = new byte[32]; FillRandomBytes(sessId);
        body.AddRange(sessId);

        // cipher_suites: TLS 1.3 + TLS 1.2 fallback
        body.AddRange(new byte[] { 0x00, 0x0a, 0x13, 0x01, 0x13, 0x02, 0x13, 0x03, 0xc0, 0x2f, 0xc0, 0x30 });

        // compression_methods = [null]
        body.Add(0x01);
        body.Add(0x00);

        List<byte> exts = new List<byte>();

        // 1. SNI
        byte[] h = Encoding.ASCII.GetBytes(host);
        exts.AddRange(new byte[] { 0x00, 0x00 });
        int sniLen = h.Length + 5;
        exts.Add((byte)(sniLen >> 8)); exts.Add((byte)(sniLen & 0xFF));
        exts.Add((byte)((h.Length + 3) >> 8)); exts.Add((byte)((h.Length + 3) & 0xFF));
        exts.Add(0x00);
        exts.Add((byte)(h.Length >> 8)); exts.Add((byte)(h.Length & 0xFF));
        exts.AddRange(h);

        // 2. extended_master_secret
        exts.AddRange(new byte[] { 0x00, 0x17, 0x00, 0x00 });

        // 3. supported_groups
        exts.AddRange(new byte[] { 0x00, 0x0a, 0x00, 0x06, 0x00, 0x04, 0x00, 0x1d, 0x00, 0x17 });

        // 4. signature_algorithms
        exts.AddRange(new byte[] {
            0x00, 0x0d, 0x00, 0x0e, 0x00, 0x0c,
            0x04, 0x03, 0x08, 0x04, 0x04, 0x01, 0x05, 0x03, 0x08, 0x05, 0x05, 0x01
        });

        // 4b. signature_algorithms_cert (0x0032) — Chrome шлёт всегда
        exts.AddRange(new byte[] {
            0x00, 0x32, 0x00, 0x0e, 0x00, 0x0c,
            0x04, 0x03, 0x08, 0x04, 0x04, 0x01, 0x05, 0x03, 0x08, 0x05, 0x05, 0x01
        });

        // 5. ALPN
        byte[] alpnH2 = Encoding.ASCII.GetBytes("h2");
        byte[] alpnH1 = Encoding.ASCII.GetBytes("http/1.1");
        int alpnListLen = 1 + alpnH2.Length + 1 + alpnH1.Length;
        exts.AddRange(new byte[] { 0x00, 0x10 });
        exts.Add((byte)((alpnListLen + 2) >> 8)); exts.Add((byte)((alpnListLen + 2) & 0xFF));
        exts.Add((byte)(alpnListLen >> 8));      exts.Add((byte)(alpnListLen & 0xFF));
        exts.Add((byte)alpnH2.Length); exts.AddRange(alpnH2);
        exts.Add((byte)alpnH1.Length); exts.AddRange(alpnH1);

        // 6. status_request
        exts.AddRange(new byte[] { 0x00, 0x05, 0x00, 0x05, 0x01, 0x00, 0x00, 0x00, 0x00 });

        // 7. supported_versions — TLS 1.3 + TLS 1.2 fallback (как Chrome)
        exts.AddRange(new byte[] { 0x00, 0x2b, 0x00, 0x05, 0x04, 0x03, 0x04, 0x03, 0x03 });

        // 8. key_share (без psk_key_exchange_modes — мы не используем PSK)
        exts.AddRange(new byte[] { 0x00, 0x33, 0x00, 0x26, 0x00, 0x24, 0x00, 0x1d, 0x00, 0x20 });
        byte[] key = new byte[32]; FillRandomBytes(key);
        exts.AddRange(key);

        body.Add((byte)(exts.Count >> 8)); body.Add((byte)(exts.Count & 0xFF));
        body.AddRange(exts);

        // Handshake header: ClientHello type + 3-byte length
        List<byte> hs = new List<byte> { 0x01 };   // 0x01 = ClientHello
        int hl = body.Count;
        hs.Add((byte)((hl >> 16) & 0xFF));
        hs.Add((byte)((hl >> 8) & 0xFF));
        hs.Add((byte)(hl & 0xFF));
        hs.AddRange(body);

        // Record header + handshake message
        List<byte> pkt = new List<byte> { 0x16, 0x03, 0x01 };
        int pktLen = hs.Count;
        pkt.Add((byte)((pktLen >> 8) & 0xFF));
        pkt.Add((byte)(pktLen & 0xFF));
        pkt.AddRange(hs);
        return pkt.ToArray();
    }
}
"@
$script:TlsScannerLoaded = $false
$script:TlsScannerLoadFailed = $false

function Test-TlsScannerReady {
    if ($script:TlsScannerLoaded -or ([System.Management.Automation.PSTypeName]'TlsScanner').Type) {
        $script:TlsScannerLoaded = $true
        return $true
    }
    return $false
}

function Ensure-TlsScannerLoaded {
    if (Test-TlsScannerReady) { return $true }
    if ($script:TlsScannerLoadFailed) { return $false }

    try {
        Add-Type -TypeDefinition $tlsCode -ErrorAction Stop
        $script:TlsScannerLoaded = $true
        Write-DebugLog "TLS C# компонент загружен" "INFO"
        return $true
    } catch {
        $script:TlsScannerLoadFailed = $true
        Write-DebugLog "Ошибка загрузки TLS C#: $_" "ERROR"
        return $false
    }
}

# --- ГЛОБАЛЬНЫЕ ПУТИ ---
# Лог кладем строго в папку, где лежит сам файл .bat
$script:ParentDir = Split-Path -Parent $script:OriginalFilePath
$DebugLogFile = Join-Path $script:ParentDir "YT-DPI_Debug.log"
# При отладке через env — заголовок сразу в финальный путь к логу (до Load-Config конфиг в логе ещё не виден)
if ($DEBUG_ENABLED) { Write-DebugLogSessionHeaderIfNeeded }

# Конфиг остается в профиле пользователя (AppData)
$script:ConfigDir = Join-Path $env:LOCALAPPDATA "YT-DPI"
$script:ConfigFile = Join-Path $script:ConfigDir "YT-DPI_config.json"

# Создаём папку в AppData, если её нет (для конфига)
if (-not (Test-Path $script:ConfigDir)) {
    try { New-Item -Path $script:ConfigDir -ItemType Directory -Force | Out-Null } catch {}
}


function ConvertTo-NormalizedVersion($v) {
    $clean = ($v -replace '[^0-9.]', '').Trim('.')
    if (-not $clean) { return [version]"0.0.0" }
    $parts = $clean -split '\.'
    while ($parts.Count -lt 3) { $parts += '0' }
    return [version]($parts[0..2] -join '.')
}

function New-ConfigObject {
    return [PSCustomObject]@{
        RunCount = 0
        LastPromptRun = 0
        LastCheckedVersion = ""
        IpPreference = "IPv6"
        TlsMode = "Auto"       # Новые значения: "Auto", "TLS12", "TLS13"
        Proxy = @{ Enabled = $false; Type = "HTTP"; Host = ""; Port = 0; User = ""; Pass = "" }
        ProxyHistory = @()
        NetCache = @{
            ISP = "Loading..."; LOC = "Unknown"; DNS = "8.8.8.8";
            CDN = "manifest.googlevideo.com";
            TimestampTicks = (Get-Date).AddDays(-1).Ticks;
            HasIPv6 = $false
        }
        DnsCache = @{}
        DebugLogEnabled = $false
        # true = в заголовке лога полные имя ПК, учётная запись и пути (осторожно при публикации лога)
        DebugLogFullIdentifiers = $false
        # Первый проход T13+T12 через ThreadPool Tasks в воркере нестабилен — по умолчанию выключено.
        ScanParallelTlsFirstPass = $false
        WarnBypassTools = $false
        UiShowLatBars = $true
        UiExtraStrip = $false
        PathMaxHops = 15
        PathSamples = 3
        PathIntervalMs = 200
        GraphWidth = 10
        GraphCharset = "Blocks"  # Blocks | Ascii (режимы отображения)
        YoutubeDiagnosticsEnabled = $true
        YoutubeCheckCdn = $true
        YoutubeCheckDns = $true
        YoutubeCheckTransport = $true
        YoutubeCheckVideo = $true
        YoutubeCheckStability = $true
        YoutubeCheckAnalysis = $true
        YoutubeRangeBytes = 262144
        YoutubeRangeTimeoutMs = 7000
        YoutubeRepeatCount = 2
        YoutubeRepeatPauseMs = 250
        YoutubeTcpTimeoutMs = 3500
        YoutubeWatchTimeoutMs = 7000
        YoutubeDohTimeoutMs = 4000
        YoutubeSlowThresholdMbps = 2.0
        YoutubeStallGapMs = 1200
    }
}

function Initialize-DisableBrokenParallelTlsTasks {
    if (-not $script:Config) { return }
    if ($null -ne $script:Config.ParallelTlsTasksDisabled032026) { return }
    $script:Config | Add-Member -MemberType NoteProperty -Name "ParallelTlsTasksDisabled032026" -Value $true -Force
    $script:Config | Add-Member -MemberType NoteProperty -Name "ScanParallelTlsFirstPass" -Value $false -Force
    Write-DebugLog "Миграция: параллельный первый проход TLS отключён по умолчанию (ParallelTlsTasksDisabled032026)" "INFO"
    Save-Config $script:Config
}

function Get-PaddedCenter {
    param($text, $width)
    $spaces = $width - $text.Length
    if ($spaces -le 0) { return $text }
    $left = [Math]::Floor($spaces / 2)
    return (" " * $left) + $text
}

function Format-CellCenter {
    param($text, [int]$width)
    $value = [string]$text
    if ($width -le 0) { return "" }
    if ('YtDpiCoreV4' -as [type]) { return [YtDpiCoreV4]::CenterCell($value, $width) }
    if ($value.Length -gt $width) { return $value.Substring(0, $width) }
    $left = [Math]::Floor(($width - $value.Length) / 2)
    return ((" " * $left) + $value).PadRight($width)
}

function Format-CellLeft {
    param($text, [int]$width)
    $value = [string]$text
    if ($width -le 0) { return "" }
    if ('YtDpiCoreV4' -as [type]) { return [YtDpiCoreV4]::Cell($value, $width, $false) }
    if ($value.Length -gt $width) { return $value.Substring(0, $width) }
    return $value.PadRight($width)
}

function New-PlaceholderResultRow {
    param([int]$Number, [string]$Target)
    return [PSCustomObject]@{
        Number = $Number; Target = $Target; IP = "---"; HTTP = "---"
        T12 = "---"; T13 = "---"; Lat = "---"
        Verdict = "ОЖИДАНИЕ"; Color = "DarkGray"
    }
}

function New-AbortedResultRow {
    param([int]$Number, [string]$Target)
    return [PSCustomObject]@{
        Number = $Number; Target = $Target; IP = "---"; HTTP = "---"
        T12 = "---"; T13 = "---"; Lat = "---"
        Verdict = "ПРЕРВАН"; Color = "Yellow"
    }
}

function New-PlaceholderResultRows {
    param([array]$Targets)
    $rows = New-Object 'object[]' $Targets.Count
    for ($i = 0; $i -lt $Targets.Count; $i++) {
        $rows[$i] = New-PlaceholderResultRow -Number ($i + 1) -Target $Targets[$i]
    }
    return $rows
}

# --- Структура конфига в AppData ---
function Protect-ConfigSecret {
    param([string]$PlainText)
    if ([string]::IsNullOrEmpty($PlainText)) { return "" }
    try {
        try { Add-Type -AssemblyName System.Security.Cryptography.ProtectedData -ErrorAction Stop }
        catch { Add-Type -AssemblyName System.Security -ErrorAction SilentlyContinue }
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($PlainText)
        $protected = [System.Security.Cryptography.ProtectedData]::Protect(
            $bytes, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser
        )
        return [Convert]::ToBase64String($protected)
    } catch {
        Write-DebugLog "DPAPI encryption failed; secret will not be written in plaintext." "ERROR"
        return $null
    }
}

function Unprotect-ConfigSecret {
    param([string]$CipherText)
    if ([string]::IsNullOrEmpty($CipherText)) { return "" }
    try {
        try { Add-Type -AssemblyName System.Security.Cryptography.ProtectedData -ErrorAction Stop }
        catch { Add-Type -AssemblyName System.Security -ErrorAction SilentlyContinue }
        $protected = [Convert]::FromBase64String($CipherText)
        $bytes = [System.Security.Cryptography.ProtectedData]::Unprotect(
            $protected, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser
        )
        return [System.Text.Encoding]::UTF8.GetString($bytes)
    } catch {
        Write-DebugLog "Could not decrypt saved proxy password for current Windows user." "WARN"
        return ""
    }
}

function Load-Config {
    Write-DebugLog "Загрузка конфигурации..."
    $default = New-ConfigObject

    if (Test-Path $script:ConfigFile) {
        try {
            $config = Get-Content $script:ConfigFile -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($null -eq $config) { return $default }
            if ($config.Proxy) {
                if ($config.Proxy.PassProtected) {
                    $config.Proxy.Pass = Unprotect-ConfigSecret ([string]$config.Proxy.PassProtected)
                } elseif ($config.Proxy.Pass) {
                    # Старое значение в открытом виде хранится только в памяти; Save-Config переносит его в DPAPI.
                    $config.Proxy.Pass = [string]$config.Proxy.Pass
                }
            }

            # --- МИГРАЦИЯ: Добавляем недостающие поля из дефолтного конфига ---
            foreach ($prop in $default.PSObject.Properties) {
                if ($null -eq $config.$($prop.Name)) {
                    $config | Add-Member -MemberType NoteProperty -Name $prop.Name -Value $prop.Value -Force
                    Write-DebugLog "Миграция: Добавлено отсутствующее поле $($prop.Name)" "INFO"
                }
            }

            # Санитария DNS-кэша
            if ($config.DnsCache -and $config.DnsCache.PSObject) {
                $cleanDns = @{}
                foreach ($p in $config.DnsCache.PSObject.Properties) {
                    if ($p.Value -match '\..*\.' -or $p.Value -match ':') { $cleanDns[$p.Name] = $p.Value }
                }
                $config.DnsCache = $cleanDns
            }

            $lastTicks = if ($config.NetCache.TimestampTicks) { $config.NetCache.TimestampTicks } else { 0 }
            $isStale = (Get-Date).Ticks - $lastTicks -gt ([TimeSpan]::FromHours(6).Ticks)
            $config | Add-Member -MemberType NoteProperty -Name "NetCacheStale" -Value $isStale -Force

            return $config
        } catch {
            Write-DebugLog "Ошибка загрузки: $_" "WARN"
        }
    }
    return $default
}

function Save-Config($config) {
    if ($null -eq $config) { return }
    try {
        # Обновляем DNS кэш перед сохранением
        $config.DnsCache = $script:DnsCache
        $proxyToSave = @{
            Enabled = [bool]$global:ProxyConfig.Enabled
            Type = [string]$global:ProxyConfig.Type
            Host = [string]$global:ProxyConfig.Host
            Port = [int]$global:ProxyConfig.Port
            User = [string]$global:ProxyConfig.User
            Pass = ""
            PassProtected = ""
        }
        if ($global:ProxyConfig.Pass) {
            $encryptedPass = Protect-ConfigSecret ([string]$global:ProxyConfig.Pass)
            if ($null -eq $encryptedPass) {
                # При ошибке действуем безопасно: никогда не сохраняем пароль прокси без шифрования.
                $proxyToSave.PassProtected = ""
                Write-DebugLog "Proxy password omitted because DPAPI protection failed." "ERROR"
            } else {
                $proxyToSave.PassProtected = $encryptedPass
            }
        }
        $config.Proxy = $proxyToSave

        # Удаляем временное поле
        if ($config.PSObject.Properties['NetCacheStale']) { $config.PSObject.Properties.Remove('NetCacheStale') }

        $json = $config | ConvertTo-Json -Depth 5 -Compress
        Set-Content -Path $script:ConfigFile -Value $json -Encoding UTF8 -Force
        Write-DebugLog "Конфиг сохранен успешно." "INFO"
    } catch {
        Write-DebugLog "Ошибка сохранения: $_" "ERROR"
    }
}

function Test-NetInfoUsable {
    param($NetInfo)
    if ($null -eq $NetInfo) { return $false }
    $isp = [string]$NetInfo.ISP
    $loc = [string]$NetInfo.LOC
    if ([string]::IsNullOrWhiteSpace($isp)) { return $false }
    if ($isp -in @("Loading...", "Detecting...", "Background update", "Unknown", "Geo unavailable")) { return $false }
    if ($loc -in @("Please wait", "Next scan", "Use --fast-mode", "Unknown")) { return $false }
    return $true
}

function Get-SystemDnsPrimary {
    # Предпочитаем WMI; при неудаче используем DnsClient (для WWAN/VPN Win32_NetworkAdapterConfiguration часто возвращает пустые данные).
    try {
        $wmi = Get-CimInstance Win32_NetworkAdapterConfiguration -Filter "IPEnabled=True" |
            Where-Object { $_.DNSServerSearchOrder -ne $null -and @($_.DNSServerSearchOrder).Count -gt 0 } |
            Select-Object -First 1
        if ($wmi) {
            $d = [string](@($wmi.DNSServerSearchOrder)[0])
            if (-not [string]::IsNullOrWhiteSpace($d)) { return $d.Trim() }
        }
    } catch { }
    try {
        $row = Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction Stop |
            Where-Object { $_.ServerAddresses -and @($_.ServerAddresses).Count -gt 0 } |
            Select-Object -First 1
        if ($row) {
            $d = [string](@($row.ServerAddresses)[0])
            if (-not [string]::IsNullOrWhiteSpace($d)) { return $d.Trim() }
        }
    } catch { }
    return "UNKNOWN"
}

function Get-GeoProviderDefinitions {
    # Порядок: сначала узлы, доступные сейчас. ip-api.com / ipapi.co часто возвращают 403 для IP дата-центров и VPN.
    @(
        [PSCustomObject]@{
            Name   = "api.ip.sb"
            Url    = "https://api.ip.sb/geoip"
            Check  = { param($j) $j.isp -and $j.country_code }
            GetISP = { param($j) $j.isp }
            GetLOC = { param($j) "$($j.city), $($j.country_code)" }
        }
        [PSCustomObject]@{
            Name   = "ipwhois.io"
            Url    = "https://ipwhois.app/json/"
            Check  = { param($j) $j.success -eq $true -and $j.isp }
            GetISP = { param($j) $j.isp }
            GetLOC = { param($j) "$($j.city), $($j.country_code)" }
        }
        [PSCustomObject]@{
            Name   = "ipinfo.io"
            Url    = "https://ipinfo.io/json"
            Check  = { param($j) -not $j.error -and $j.org -and $j.country }
            GetISP = { param($j) ($j.org -split '\s+', 3)[0..1] -join ' ' }
            GetLOC = { param($j) "$($j.city), $($j.country)" }
        }
        [PSCustomObject]@{
            Name   = "ifconfig.co"
            Url    = "https://ifconfig.co/json"
            Check  = { param($j) ($j.asn_org -or $j.org) -and ($j.country_iso -or $j.country) }
            GetISP = { param($j) if ($j.asn_org) { $j.asn_org } else { $j.org } }
            GetLOC = {
                param($j)
                $city = if ($j.city) { [string]$j.city } else { "" }
                $cc = if ($j.country_iso) { [string]$j.country_iso } elseif ($j.country) { [string]$j.country } else { "" }
                if ($city) { "$city, $cc" } else { $cc }
            }
        }
        [PSCustomObject]@{
            Name   = "ip-api.com"
            Url    = "https://ip-api.com/json/?fields=status,countryCode,city,isp"
            Check  = { param($j) $j.status -eq "success" -and $j.isp }
            GetISP = { param($j) $j.isp }
            GetLOC = { param($j) "$($j.city), $($j.countryCode)" }
        }
        [PSCustomObject]@{
            Name   = "ipapi.co"
            Url    = "https://ipapi.co/json/"
            Check  = { param($j) -not $j.error -and $j.org -and $j.country_code }
            GetISP = { param($j) $j.org }
            GetLOC = { param($j) "$($j.city), $($j.country_code)" }
        }
    )
}


function Set-NetInfoCacheIfUsable {
    param($NetInfo)

    if (Test-NetInfoUsable $NetInfo) {
        $contextKey = Get-GeoProxyCacheKey

        if ($NetInfo -is [System.Collections.IDictionary]) {
            $NetInfo['NetworkContextKey'] = $contextKey
        }
        else {
            $NetInfo | Add-Member -MemberType NoteProperty `
                -Name NetworkContextKey -Value $contextKey -Force
        }

        $script:Config.NetCache = $NetInfo

        Write-DebugLog "NetInfo cache saved for context: $contextKey" "INFO"
        return $true
    }

    Write-DebugLog "NetInfo cache not updated: unusable ISP/LOC ($($NetInfo.ISP) / $($NetInfo.LOC))" "WARN"
    return $false
}


function Start-Updater {
    param(
        [Parameter(Mandatory = $true)]
        [string]$currentFile,
        [Parameter(Mandatory = $true)]
        [string]$downloadUrl
    )

    # Проверка входных параметров
    if ([string]::IsNullOrWhiteSpace($currentFile) -or -not (Test-Path -LiteralPath $currentFile -PathType Leaf)) {
        Write-DebugLog "Start-Updater: currentFile='$currentFile' не существует или не указан."
        return
    }

    $parentPid = $pid
    $tempFile = Join-Path $env:TEMP ("YT-DPI_update_" + [Guid]::NewGuid().ToString("N") + ".tmp")
    $logFile = Join-Path $env:TEMP "yt_updater_debug.log"
    $updaterPath = Join-Path $env:TEMP "yt_run_updater.ps1"

    Write-DebugLog "Запуск апдейтера. Лог: $logFile"

    # Получаем родительскую директорию через .NET – надёжно и без «parameter set»
    $mainDir = [System.IO.Path]::GetDirectoryName($currentFile)
    if ([string]::IsNullOrEmpty($mainDir)) {
        Write-DebugLog "Не удалось определить директорию для файла $currentFile"
        return
    }

    $companionUrl = $null
    $companionDest = $null
    if ($currentFile -match '\.(?i)bat$') {
        $companionUrl = "https://raw.githubusercontent.com/Shiperoid/YT-DPI/master/YT-DPI.ps1"
        $companionDest = Join-Path $mainDir "YT-DPI.ps1"
    } elseif ($currentFile -match '\.(?i)ps1$') {
        $companionUrl = "https://raw.githubusercontent.com/Shiperoid/YT-DPI/master/YT-DPI.bat"
        $companionDest = Join-Path $mainDir "YT-DPI.bat"
    }

    # Условия целостности (выражения, которые будут вставлены в генерируемый скрипт)
    if ($currentFile -match '\.(?i)bat$') {
        $integrityExpr = '$size -gt 300 -and ($content -match "YT-DPI.ps1")'
        $compMin = "300"
        $compPat = "YT-DPI.ps1"
    } else {
        $integrityExpr = '$size -gt 8000 -and ($content -match "scriptVersion")'
        $compMin = "8000"
        $compPat = "scriptVersion"
    }

    # Безопасное получение имени файла компаньона
    $companionLeaf = if (-not [string]::IsNullOrEmpty($companionDest)) { [System.IO.Path]::GetFileName($companionDest) } else { "" }
    $compDestEsc = if (-not [string]::IsNullOrEmpty($companionDest)) { $companionDest -replace "'", "''" } else { "" }

    $companionTpl = @'
                try {
                    Write-Log "Downloading companion (REPLACE_COMP_LEAF)..."
                    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls13
                    $wc2 = New-Object System.Net.WebClient
                    $wc2.Headers.Add("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64)")
                    $bytes2 = $wc2.DownloadData('REPLACE_COMP_URL')
                    $t2 = [System.Text.Encoding]::UTF8.GetString($bytes2)
                    if ($t2.Length -gt 0 -and [int][char]$t2[0] -eq 0xFEFF) { $t2 = $t2.Substring(1) }
                    $t2 = $t2 -replace "`r`n", "`n" -replace "`n", "`r`n"
                    $utf8WithBom = New-Object System.Text.UTF8Encoding $true
                    $tf2 = Join-Path $env:TEMP ("yt_comp_" + [Guid]::NewGuid().ToString("N") + ".tmp")
                    [System.IO.File]::WriteAllText($tf2, $t2, $utf8WithBom)
                    $sz2 = (Get-Item $tf2).Length
                    $raw2 = Get-Content $tf2 -Raw -Encoding UTF8
                    if ($sz2 -gt REPLACE_COMP_MIN -and ($raw2 -match "REPLACE_COMP_PATTERN")) {
                        Copy-Item -LiteralPath $tf2 -Destination 'REPLACE_COMP_DEST' -Force -ErrorAction Stop
                        Write-Log "Companion installed ($sz2 bytes)."
                    } else { Write-Log "Companion integrity FAIL." }
                    Remove-Item $tf2 -Force -ErrorAction SilentlyContinue
                } catch { Write-Log "Companion error: $($_.Exception.Message)" }
'@

    $companionBlock = ""
    if ($companionUrl -and $companionDest) {
        $companionBlock = $companionTpl.
            Replace("REPLACE_COMP_LEAF", $companionLeaf).
            Replace("REPLACE_COMP_URL", $companionUrl).
            Replace("REPLACE_COMP_MIN", $compMin).
            Replace("REPLACE_COMP_PATTERN", $compPat).
            Replace("REPLACE_COMP_DEST", $compDestEsc)
    }

    # Шаблон апдейтера — все сохранения с BOM (UTF8Encoding $true)
    $updaterTemplate = @'
$parentPid = REPLACE_PID
$currentFile = 'REPLACE_FILE'
$downloadUrl = 'REPLACE_URL'
$tempFile = 'REPLACE_TEMP'
$logFile = 'REPLACE_LOG'

function Write-Log($m) {
    $line = "[$(Get-Date -Format 'HH:mm:ss')] $m`r`n"
    try { [System.IO.File]::AppendAllText($logFile, $line, [System.Text.Encoding]::UTF8) } catch { }
}

Write-Log "--- UPDATER SESSION START ---"

# 1. Принудительно убиваем старый процесс
Write-Log "Killing old process $parentPid..."
try {
    Stop-Process -Id $parentPid -Force -ErrorAction Stop
    Write-Log "Process killed successfully"
} catch {
    Write-Log "Could not kill process: $_"
}
Start-Sleep -Seconds 1

# 2. Дополнительная проверка, что процесс действительно завершён
$count = 0
while (Get-Process -Id $parentPid -ErrorAction SilentlyContinue) {
    if ($count -gt 30) {
        Write-Log "Force killing again"
        Stop-Process -Id $parentPid -Force -ErrorAction SilentlyContinue
        break
    }
    Start-Sleep -Milliseconds 100
    $count++
}
Start-Sleep -Seconds 1

# 3. Скачивание и замена файла (с конвертацией CRLF и сохранением с BOM)
try {
    Write-Log "Downloading from $downloadUrl..."
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls13
    $web = New-Object System.Net.WebClient
    $web.Headers.Add("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64)")
    $bytes = $web.DownloadData($downloadUrl)
    $text = [System.Text.Encoding]::UTF8.GetString($bytes)
    # Конвертируем LF -> CRLF
    $text = $text -replace "`r`n", "`n" -replace "`n", "`r`n"
    # Удаляем BOM, если он был (чтобы не дублировать)
    if ($text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }

    $utf8WithBom = New-Object System.Text.UTF8Encoding $true
    [System.IO.File]::WriteAllText($tempFile, $text, $utf8WithBom)

    Write-Log "Downloaded and fixed. Size: $($text.Length)"

    if (Test-Path $tempFile) {
        $size = (Get-Item $tempFile).Length
        $content = Get-Content $tempFile -Raw -Encoding UTF8
        if (REPLACE_INTEGRITY_EXPR) {
            Write-Log "Integrity check passed."
            $replaced = $false
            for ($i=1; $i -le 5; $i++) {
                try {
                    Copy-Item -Path $tempFile -Destination $currentFile -Force -ErrorAction Stop
                    $replaced = $true
                    Write-Log "File replaced on attempt $i."
                    break
                } catch {
                    Write-Log "Attempt $i failed: $($_.Exception.Message). Retrying..."
                    Start-Sleep -Seconds 1
                }
            }
            if ($replaced) {
REPLACE_COMPANION_BLOCK
                Write-Log "Update successful! Restarting..."
                $dir = [System.IO.Path]::GetDirectoryName($currentFile)
                $rb = [System.IO.Path]::Combine($dir, "YT-DPI.bat")
                if (Test-Path -LiteralPath $rb) { Start-Process -FilePath $rb } else { Start-Process -FilePath "powershell.exe" -ArgumentList "-NoProfile","-ExecutionPolicy","Bypass","-File","$currentFile" }
            } else {
                Write-Log "CRITICAL: Could not overwrite file."
                $dir = [System.IO.Path]::GetDirectoryName($currentFile)
                $rb = [System.IO.Path]::Combine($dir, "YT-DPI.bat")
                if (Test-Path -LiteralPath $rb) { Start-Process -FilePath $rb } else { Start-Process -FilePath "powershell.exe" -ArgumentList "-NoProfile","-ExecutionPolicy","Bypass","-File","$currentFile" }
            }
        } else {
            Write-Log "Integrity FAIL."
            $dir = [System.IO.Path]::GetDirectoryName($currentFile)
            $rb = [System.IO.Path]::Combine($dir, "YT-DPI.bat")
            if (Test-Path -LiteralPath $rb) { Start-Process -FilePath $rb } else { Start-Process -FilePath "powershell.exe" -ArgumentList "-NoProfile","-ExecutionPolicy","Bypass","-File","$currentFile" }
        }
    }
} catch {
    Write-Log "GENERAL ERROR: $($_.Exception.Message)"
    Start-Sleep -Seconds 3
    if (Test-Path $currentFile) {
        $dir = [System.IO.Path]::GetDirectoryName($currentFile)
        $rb = [System.IO.Path]::Combine($dir, "YT-DPI.bat")
        if (Test-Path -LiteralPath $rb) { Start-Process -FilePath $rb } else { Start-Process -FilePath "powershell.exe" -ArgumentList "-NoProfile","-ExecutionPolicy","Bypass","-File","$currentFile" }
    }
}

Remove-Item $tempFile -Force -ErrorAction SilentlyContinue
Write-Log "--- UPDATER SESSION END ---"
'@

    # Подстановка значений с экранированием для одинарных кавычек
    $updaterContent = $updaterTemplate.
        Replace("REPLACE_PID", $parentPid).
        Replace("REPLACE_FILE", ($currentFile -replace "'", "''")).
        Replace("REPLACE_URL", ($downloadUrl -replace "'", "''")).
        Replace("REPLACE_TEMP", ($tempFile -replace "'", "''")).
        Replace("REPLACE_LOG", ($logFile -replace "'", "''")).
        Replace("REPLACE_INTEGRITY_EXPR", $integrityExpr).
        Replace("REPLACE_COMPANION_BLOCK", $companionBlock)

    # Сохраняем сам апдейтер-скрипт тоже с BOM
    $utf8WithBom = New-Object System.Text.UTF8Encoding $true
    [System.IO.File]::WriteAllText($updaterPath, $updaterContent, $utf8WithBom)

    # Запускаем апдейтер в скрытом окне
    $pInfo = New-Object System.Diagnostics.ProcessStartInfo
    $pInfo.FileName = "powershell.exe"
    $pInfo.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$updaterPath`""
    $pInfo.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
    [System.Diagnostics.Process]::Start($pInfo) | Out-Null

    Start-Sleep -Milliseconds 500
    exit
}

# ====================================================================================
# Список целей для теста
# ====================================================================================

function Initialize-Targets {
    Write-DebugLog "=== Initialize-Targets: START ===" "DEBUG"
 
    $script:CustomTargetsLoaded = $false
    $script:BaseTargets = @()

    # Определяем директорию скрипта и полный путь к targets.txt
    $parentDir = Split-Path -Parent $script:OriginalFilePath
    $targetsFile = Join-Path $parentDir "targets.txt"
    Write-DebugLog "Определён путь к файлу целей: '$targetsFile' (ParentDir='$parentDir')" "DEBUG"

    $useCustom = $false
    if ($script:Config.UseCustomTargets -eq $true) { 
        $useCustom = $true 
        Write-DebugLog "Настройка UseCustomTargets = true (из конфига)" "DEBUG"
    } else {
        Write-DebugLog "Настройка UseCustomTargets = false или отсутствует, useCustom = false" "DEBUG"
    }

    $fileExists = Test-Path $targetsFile
    Write-DebugLog "Существование файла целей: $fileExists" "DEBUG"

    if ($useCustom -and $fileExists) {
        Write-DebugLog "Попытка загрузить кастомный список целей из файла..." "INFO"
        try {
            $raw = Get-Content -LiteralPath $targetsFile -Encoding UTF8 -ErrorAction Stop
            Write-DebugLog "Прочитано строк из файла: $($raw.Count)" "DEBUG"

            $list = $raw | Where-Object {
                $line = $_.Trim()
                if ([string]::IsNullOrWhiteSpace($line)) { 
                    Write-DebugLog "Пропущена пустая строка" "DEBUG"
                    return $false 
                }
                if ($line.StartsWith('#')) { 
                    Write-DebugLog "Пропущен комментарий: $line" "DEBUG"
                    return $false 
                }
                if ($line -notmatch '\.') { 
                    Write-DebugLog "Пропущена строка без точки: $line" "DEBUG"
                    return $false 
                }
                return $true
            } | ForEach-Object { $_.Trim() }

            Write-DebugLog "После фильтрации осталось целей: $($list.Count)" "DEBUG"
            if ($list.Count -gt 0) {
                $script:BaseTargets = $list
                $script:CustomTargetsLoaded = $true
                Write-DebugLog "Загружено $($list.Count) целей из кастомного файла ($targetsFile)" "INFO"
                Write-DebugLog "=== Initialize-Targets: END (кастомный файл успешно загружен) ===" "DEBUG"
                return
            } else {
                Write-DebugLog "Кастомный файл существует, но не содержит ни одной валидной цели (после фильтрации пусто)." "WARN"
            }
        } catch {
            Write-DebugLog "Ошибка чтения кастомного файла: $($_.Exception.Message)" "ERROR"
            Write-DebugLog "Стек вызова: $($_.ScriptStackTrace)" "DEBUG"
        }
    } else {
        if (-not $useCustom) {
            Write-DebugLog "Использование кастомного файла отключено в конфиге (UseCustomTargets != true)" "DEBUG"
        }
        if (-not $fileExists) {
            Write-DebugLog "Файл кастомных целей не найден по пути: $targetsFile" "DEBUG"
        }
    }

    # Дефолтный список
    Write-DebugLog "Переключение на встроенный (дефолтный) список целей." "INFO"
    $defaultTargets = @(
        "accounts.google.com", "clients6.google.com", "googlevideo.com",
        "googleapis.com", "i.ytimg.com", "m.youtube.com", "manifest.googlevideo.com",
        "music.youtube.com", "play.google.com", "redirector.googlevideo.com",
        "s.ytimg.com", "s.youtube.com", "signaler-pa.youtube.com", "studio.youtube.com",
        "tv.youtube.com", "video.google.com", "www.youtube-nocookie.com", "www.youtube.com",
        "yt3.ggpht.com", "yt4.ggpht.com", "youtu.be", "youtube.com",
        "youtubeembeddedplayer.googleapis.com", "youtubei.googleapis.com", "youtubekids.com"
    )
    $script:BaseTargets = $defaultTargets
    $script:CustomTargetsLoaded = $false
    Write-DebugLog "Используется встроенный список целей ($($defaultTargets.Count) шт.)" "INFO"
    Write-DebugLog "=== Initialize-Targets: END (дефолтный список) ===" "DEBUG"
}

# Функция для получения актуального списка целей
function Get-Targets {
    param($NetInfo)

    $targets = $BaseTargets

    # Добавляем CDN только если НЕ были загружены кастомные цели из файла
    if (-not $script:CustomTargetsLoaded) {
        if ($NetInfo.CDN -and $NetInfo.CDN -notin $targets) {
            $targets += $NetInfo.CDN
        }
    }

    # Сортировка по длине строки + уникальность
    return $targets | Sort-Object { $_.Length } | Select-Object -Unique
}

# ====================================================================================
# ВСПОМОГАТЕЛЬНЫЕ ФУНКЦИИ И UI
# ====================================================================================
function Write-ConsoleText($x, $y, $str, $color="White", $bg="Black") {
    try {
        if ($x -lt 0 -or $y -lt 0) { return }
        if ($script:UiResizeSuspended) { return }
        $ww = [Console]::WindowWidth
        $wh = [Console]::WindowHeight
        if ($y -ge $wh -or $x -ge ($ww - 1)) { return }
        $s = [string]$str
        # Не записываем в последний столбец терминала: многие консольные оболочки переносят строку,
        # из-за чего при быстром обновлении таблицы появляются прокрутка и артефакты.
        $maxLen = [Math]::Max(0, $ww - $x - 1)
        if ($maxLen -le 0) { return }
        if ($s.Length -gt $maxLen) { $s = $s.Substring(0, $maxLen) }
        if ($script:UiCursorHidden -ne $true) {
            [Console]::CursorVisible = $false
            $script:UiCursorHidden = $true
        }
        [Console]::SetCursorPosition($x, $y)
        [Console]::ForegroundColor = $color
        [Console]::BackgroundColor = $bg
        [Console]::Write($s)
        [Console]::BackgroundColor = "Black"
    } catch {}
}


# ====================================================================================
# ДВИЖОК ТЕКСТОВОГО ИНТЕРФЕЙСА YT-DPI 3.0
# ====================================================================================

$script:LatBarMaxMs = 1
$script:UiCursorHidden = $false
$script:UiResizeSuspended = $false
function Test-UiShowLatBarsEnabled {
    if ($null -ne $script:UiShowLatBarsCache) {
        return [bool]$script:UiShowLatBarsCache
    }

    try {
        if ($script:Config -and ($null -ne $script:Config.UiShowLatBars)) {
            return [bool]$script:Config.UiShowLatBars
        }
    } catch { }

    return $true
}
function Format-LatBar {
    param([string]$LatText, [int]$Width = 6)

    if (-not (Test-UiShowLatBarsEnabled)) { return $null }
    if ($Width -lt 1) { return $null }

    $ms = 0
    if ($LatText -match '^\d+') {
        $ms = [int]$Matches[0]
    }

    if ($ms -le 0) {
        return ("  " * $Width)
    }

    $max = [Math]::Max(1, [int]$script:LatBarMaxMs)

    $ratio = [double]$ms / [double]$max
    if ($ratio -gt 1) { $ratio = 1 }
    if ($ratio -lt 0) { $ratio = 0 }

    $filled = [int][Math]::Floor($ratio * $Width + 0.0001)

    if ($ms -gt 0 -and $filled -lt 1 -and $Width -ge 1) {
        $filled = 1
    }

    if ($filled -gt $Width) {
        $filled = $Width
    }

    $mode = if ($null -ne $script:UiGraphCharsetCache) {
        $script:UiGraphCharsetCache
    } else {
        'Blocks'
    }

    if ($mode -ne 'Ascii') {
        $fullCh = [string]([char]0x2588)
        $emptyCh = ' '
    } else {
        $fullCh = '#'
        $emptyCh = '.'
    }

    return (($fullCh * $filled) + ($emptyCh * ($Width - $filled)))
}

function Format-LatCell {
    param(
        [string]$LatText,
        [int]$TotalWidth = 12,
        [int]$NumWidth = 4,
        [int]$BarWidth = 6
    )
    $raw = if ($LatText) { [string]$LatText } else { "---" }
    $num = "---"
    if ($raw -match '^\d+') { $num = $Matches[0] }
    elseif ($raw -eq "---") { $num = "---" }
    if ($num.Length -gt $NumWidth) {
        $numPad = $num.Substring($num.Length - $NumWidth)
    } else {
        $numPad = $num.PadLeft($NumWidth)
    }
    $bar = (" " * $BarWidth)
    if ($num -match '^\d+') {
        $drawn = Format-LatBar -LatText $num -Width $BarWidth
        if ($drawn) {
            if ($drawn.Length -gt $BarWidth) { $drawn = $drawn.Substring(0, $BarWidth) }
            $bar = $drawn.PadRight($BarWidth).Substring(0, $BarWidth)
        }
    }
    $combo = $numPad + " " + $bar
    if ($combo.Length -gt $TotalWidth) { return $combo.Substring(0, $TotalWidth) }
    return $combo.PadRight($TotalWidth)
}

function Update-LatBarScale {
    param($Results)
    $max = 1
    if ($Results) {
        foreach ($r in @($Results)) {
            if (-not $r -or -not $r.Lat) { continue }
            $t = [string]$r.Lat
            if ($t -match '^\d+') {
                $v = [int]$Matches[0]
                if ($v -gt $max) { $max = $v }
            }
        }
    }
    # Оставляем запас, чтобы самый медленный узел не отображался полностью заполненной полосой.
    $script:LatBarMaxMs = [Math]::Max([int][Math]::Ceiling($max * 1.15), $max + 1)
}

# Единый источник геометрии шапки. Координаты не дублируются в Show-MainInterface.
function Get-UiHeaderLayout {
    param([int]$WindowWidth = 0)

    if ($WindowWidth -le 0) {
        try { $WindowWidth = [Console]::WindowWidth } catch { $WindowWidth = 122 }
    }

    $key = [string]$WindowWidth

    if ($script:UiHeaderLayoutCacheKey -eq $key -and $script:UiHeaderLayoutCache) {
        return $script:UiHeaderLayoutCache
    }

    $statusX = 1
    $statusWidth = [Math]::Max(0, $WindowWidth - $statusX - 1)
    $statusRows = 17

    $layout = [PSCustomObject]@{
        LogoLeft     = @()
        LogoRight    = @()
        LogoX        = 1
        LogoRightX   = 1
        LogoWidth    = 0
        StatusX      = $statusX
        StatusWidth  = $statusWidth
        HeaderHeight = $statusRows
        TableStart   = ($statusRows + 1)
        WindowWidth  = $WindowWidth
    }

    $script:UiHeaderLayoutCache = $layout
    $script:UiHeaderLayoutCacheKey = $key

    return $layout
}

function Draw-UiRule {
    param([int]$Row, [string]$Color = 'DarkCyan', [int]$WindowWidth = 0)
    if ($Row -lt 0) { return }
    if ($WindowWidth -le 0) { try { $WindowWidth = [Console]::WindowWidth } catch { return } }
    # Не трогаем последнюю физическую колонку: в некоторых host она вызывает перенос.
    $ruleWidth = [Math]::Max(0, $WindowWidth - 1)
    if ($ruleWidth -gt 0) { Write-ConsoleText 0 $Row ('=' * $ruleWidth) $Color }
}

function Get-UiLayout {
    param([int]$TargetCount = 0)

    if ($TargetCount -le 0 -and $script:Targets) {
        $TargetCount = @($script:Targets).Count
    }

    $wh = 30
    try { $wh = [Console]::WindowHeight } catch { }
    if ($wh -lt 8) { $wh = 8 }

    $key = "$wh|$TargetCount"

    if ($script:UiLayoutCacheKey -eq $key -and $script:UiLayoutCache) {
        return $script:UiLayoutCache
    }

    $headerLayout = Get-UiHeaderLayout

    $tableStart = [int]$headerLayout.TableStart
    $tableHeader = 3
    $tableBodyStart = $tableStart + $tableHeader

    $navRow = $wh - 2
    $feedbackRow = $wh - 1

    if ($navRow -le $tableBodyStart) {
        $navRow = [Math]::Max(1, $wh - 2)
        $feedbackRow = [Math]::Max($navRow + 1, $wh - 1)

        if ($feedbackRow -ge $wh) {
            $feedbackRow = $wh - 1
        }

        if ($navRow -ge $feedbackRow) {
            $navRow = [Math]::Max(0, $feedbackRow - 1)
        }
    }

    $maxBody = $navRow - $tableBodyStart - 1
    if ($maxBody -lt 1) { $maxBody = 1 }

    $visibleRows = [Math]::Min([Math]::Max(0, $TargetCount), $maxBody)
    $tableEnd = $tableBodyStart + [Math]::Max(0, $visibleRows) - 1
    $bottomRuleRow = $tableBodyStart + $visibleRows

    if ($bottomRuleRow -ge $navRow) {
        $visibleRows = [Math]::Max(1, $navRow - $tableBodyStart - 1)
        $tableEnd = $tableBodyStart + $visibleRows - 1
        $bottomRuleRow = $tableBodyStart + $visibleRows
    }

    $maxScroll = [Math]::Max(0, $TargetCount - $visibleRows)

    $layout = [PSCustomObject]@{
        TableStart     = $tableStart
        TableBodyStart = $tableBodyStart
        TableEnd       = $tableEnd
        VisibleRows    = $visibleRows
        BottomRuleRow  = $bottomRuleRow
        ExtraStart     = $navRow
        ExtraHeight    = 0
        NavRow         = $navRow
        FeedbackRow    = $feedbackRow
        WindowHeight   = $wh
        TargetCount    = $TargetCount
        MaxScroll      = $maxScroll
    }

    $script:UiLayoutCache = $layout
    $script:UiLayoutCacheKey = $key

    return $layout
}

function Clamp-TableScroll {
    param([int]$TargetCount = -1)
    if ($TargetCount -lt 0) {
        $TargetCount = if ($script:Targets) { @($script:Targets).Count } else { 0 }
    }
    if ($null -eq $script:TableScrollOffset) { $script:TableScrollOffset = 0 }
    $layout = Get-UiLayout -TargetCount $TargetCount
    $maxOff = [int]$layout.MaxScroll
    if ($script:TableScrollOffset -lt 0) { $script:TableScrollOffset = 0 }
    if ($script:TableScrollOffset -gt $maxOff) { $script:TableScrollOffset = $maxOff }
    return $layout
}

function Get-TableScreenRow {
    param(
        [int]$TargetIndex,
        [int]$TargetCount = -1
    )
    $layout = Clamp-TableScroll -TargetCount $TargetCount
    $off = [int]$script:TableScrollOffset
    $vis = [int]$layout.VisibleRows
    if ($vis -le 0) { return -1 }
    if ($TargetIndex -lt $off -or $TargetIndex -ge ($off + $vis)) { return -1 }
    return ([int]$layout.TableBodyStart + ($TargetIndex - $off))
}

function Get-TableViewportIndexRange {
    param([int]$TargetCount = -1)
    if ($TargetCount -lt 0) {
        $TargetCount = if ($script:Targets) { @($script:Targets).Count } else { 0 }
    }
    $layout = Clamp-TableScroll -TargetCount $TargetCount
    $off = [int]$script:TableScrollOffset
    $vis = [int]$layout.VisibleRows
    if ($vis -le 0 -or $TargetCount -le 0) {
        return [PSCustomObject]@{
            StartIdx = 0
            EndIdx   = -1
            Layout   = $layout
        }
    }
    $end = [Math]::Min($TargetCount, $off + $vis) - 1
    return [PSCustomObject]@{
        StartIdx = $off
        EndIdx   = $end
        Layout   = $layout
    }
}

# Mouse support: click hit-testing is shared by the main navigation, settings and proxy menus;
# table wheel scrolling remains independent and keyboard shortcuts are preserved.
function Initialize-ConsoleMouseInput {
    if ($script:BatchMode) { return }
    try {
        if (-not ('YtDpiConsoleMouse' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class YtDpiConsoleMouse {
    [StructLayout(LayoutKind.Sequential)] public struct COORD { public short X; public short Y; }
    [StructLayout(LayoutKind.Sequential)] public struct MOUSE_EVENT_RECORD {
        public COORD MousePosition; public uint ButtonState; public uint ControlKeyState; public uint EventFlags;
    }
    [StructLayout(LayoutKind.Explicit, Size=16)] public struct EVENT_UNION {
        [FieldOffset(0)] public MOUSE_EVENT_RECORD Mouse;
    }
    [StructLayout(LayoutKind.Explicit, Size=20)] public struct INPUT_RECORD {
        [FieldOffset(0)] public ushort EventType;
        [FieldOffset(4)] public EVENT_UNION Event;
    }
    [DllImport("kernel32.dll", SetLastError=true)] static extern IntPtr GetStdHandle(int nStdHandle);
    [DllImport("kernel32.dll", SetLastError=true)] static extern bool GetConsoleMode(IntPtr h, out uint mode);
    [DllImport("kernel32.dll", SetLastError=true)] static extern bool SetConsoleMode(IntPtr h, uint mode);
    [DllImport("kernel32.dll", SetLastError=true)] static extern bool PeekConsoleInputW(IntPtr h, [Out] INPUT_RECORD[] records, uint length, out uint read);
    [DllImport("kernel32.dll", SetLastError=true)] static extern bool ReadConsoleInputW(IntPtr h, [Out] INPUT_RECORD[] records, uint length, out uint read);
    static readonly IntPtr input = GetStdHandle(-10);
    static uint originalMode; static bool initialized;
    static int pendingClickX = -1, pendingClickY = -1;
    public static bool Enable() {
        if (initialized) return true;
        if (!GetConsoleMode(input, out originalMode)) return false;
        if (!SetConsoleMode(input, originalMode | 0x0010u)) return false; // ENABLE_MOUSE_INPUT
        initialized = true; return true;
    }
    public static void Restore() { if (initialized) { SetConsoleMode(input, originalMode); initialized=false; } }
    public static int ReadWheelDelta() {
        if (!initialized) return 0;
        int total=0;
        for (int i=0; i<32; i++) {
            INPUT_RECORD[] peek = new INPUT_RECORD[1]; uint count;
            if (!PeekConsoleInputW(input, peek, 1, out count) || count==0) break;
            if (peek[0].EventType != 0x0002) break; // leave keyboard records for Console.ReadKey
            INPUT_RECORD[] rec = new INPUT_RECORD[1];
            if (!ReadConsoleInputW(input, rec, 1, out count) || count==0) break;
            uint flags = rec[0].Event.Mouse.EventFlags;
            uint buttons = rec[0].Event.Mouse.ButtonState;
            if ((flags & 0x0004u) != 0) {
                total += unchecked((short)((buttons >> 16) & 0xffffu));
            } else if (flags == 0 && (buttons & 0x0001u) != 0) {
                pendingClickX = rec[0].Event.Mouse.MousePosition.X;
                pendingClickY = rec[0].Event.Mouse.MousePosition.Y;
            }
        }
        return total;
    }
    public static int ReadClick() {
        if (pendingClickX < 0 || pendingClickY < 0) return 0;
        int x = pendingClickX, y = pendingClickY;
        pendingClickX = pendingClickY = -1;
        return ((y + 1) << 16) | (x + 1);
    }
}
'@ -ErrorAction Stop | Out-Null
        }
        [void][YtDpiConsoleMouse]::Enable()
    } catch { Write-DebugLog "Недоступно колесо мыши: $_" "DEBUG" }
}

function Restore-ConsoleMouseInput {
    try { if ('YtDpiConsoleMouse' -as [type]) { [YtDpiConsoleMouse]::Restore() } } catch { }
}

function Read-ConsoleMouseClick {
    try {
        if ('YtDpiConsoleMouse' -as [type]) {
            $packed = [YtDpiConsoleMouse]::ReadClick()
            if ($packed -ne 0) {
                return [PSCustomObject]@{ X = (($packed -band 0xFFFF) - 1); Y = ((($packed -shr 16) -band 0xFFFF) - 1) }
            }
        }
    } catch { }
    return $null
}

function Invoke-TableScrollWheel {
    param([int]$WheelDelta, $Results = $null)

    if ($WheelDelta -eq 0) { return $false }
    if ($null -eq $script:MouseWheelRemainder) { $script:MouseWheelRemainder = 0 }

    $script:MouseWheelRemainder += $WheelDelta
    $notches = [int][Math]::Truncate($script:MouseWheelRemainder / 120.0)
    if ($notches -eq 0) { return $false }

    $script:MouseWheelRemainder -= ($notches * 120)

    $n = if ($script:Targets) { [int]$script:Targets.Count } else { 0 }
    if ($n -le 0) { return $false }

    $old = [int]$script:TableScrollOffset
    $script:TableScrollOffset -= ($notches * 3)
    $null = Clamp-TableScroll -TargetCount $n
    $new = [int]$script:TableScrollOffset

    if ($new -ne $old) {
		Update-TableViewportCells -Results $Results
		return $true
	}

    return $false
}

function Poll-TableMouseWheel {
    param($Results = $null)
    try {
        if ('YtDpiConsoleMouse' -as [type]) {
            $delta = [YtDpiConsoleMouse]::ReadWheelDelta()
            if ($delta -ne 0) { return (Invoke-TableScrollWheel -WheelDelta $delta -Results $Results) }
        }
    } catch { }
    return $false
}

function Invoke-TableScrollKey {
    param($Key)
    $n = if ($script:Targets) { $script:Targets.Count } else { 0 }
    if ($n -le 0) { return $false }
    $layout = Clamp-TableScroll -TargetCount $n
    $vis = [Math]::Max(1, [int]$layout.VisibleRows)
    $old = [int]$script:TableScrollOffset
    switch ([string]$Key) {
        "UpArrow" { $script:TableScrollOffset-- }
        "DownArrow" { $script:TableScrollOffset++ }
        "PageUp" { $script:TableScrollOffset -= $vis }
        "PageDown" { $script:TableScrollOffset += $vis }
        "Home" { $script:TableScrollOffset = 0 }
        "End" { $script:TableScrollOffset = [int]::MaxValue / 4 }
        default { return $false }
    }
    $null = Clamp-TableScroll -TargetCount $n
    return ([int]$script:TableScrollOffset -ne $old)
}

function Test-IsTableScrollKey {
    param($Key)
    # Предпочитаем сравнение со значениями перечисления ConsoleKey (аналог старого $k -eq "UpArrow").
    try {
        return (
            $Key -eq [ConsoleKey]::UpArrow -or
            $Key -eq [ConsoleKey]::DownArrow -or
            $Key -eq [ConsoleKey]::PageUp -or
            $Key -eq [ConsoleKey]::PageDown -or
            $Key -eq [ConsoleKey]::Home -or
            $Key -eq [ConsoleKey]::End
        )
    } catch {
        return ([string]$Key -in @("UpArrow", "DownArrow", "PageUp", "PageDown", "Home", "End"))
    }
}

# Обрабатываем FirstKey и очередь клавиш прокрутки, затем один раз перерисовываем область. Остальные клавиши сохраняем в PendingMainKey.
function Invoke-CoalescedTableScroll {
    param(
        $FirstKey,
        $Results = $null
    )
    $oldOff = [int]$script:TableScrollOffset
    $moved = [bool](Invoke-TableScrollKey $FirstKey)
    while ([Console]::KeyAvailable) {
        $nk = [Console]::ReadKey($true).Key
        if (Test-IsTableScrollKey $nk) {
            if (Invoke-TableScrollKey $nk) { $moved = $true }
        } else {
            $script:PendingMainKey = $nk
            break
        }
    }
    if ($moved) { Update-TableViewportCells -Results $Results }
	return $moved
}

function ConvertTo-UiConsoleColor {
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return [ConsoleColor]::Gray }
    try { return [System.Enum]::Parse([ConsoleColor], $Name, $true) } catch { return [ConsoleColor]::Gray }
}

function Set-BufferRowSpan {
    param(
        [System.Management.Automation.Host.BufferCell[,]]$Buf,
        [int]$Row,
        [int]$X,
        [string]$Text,
        [string]$Fg,
        [string]$Bg = "Black",
        [int]$BufWidth
    )

    if ($Row -lt 0 -or $X -lt 0 -or $X -ge $BufWidth) { return }

    $fgc = ConvertTo-UiConsoleColor $Fg
    $bgc = ConvertTo-UiConsoleColor $Bg

    $s = [string]$Text
    $max = $BufWidth - $X
    if ($max -le 0) { return }

    if ($s.Length -gt $max) {
        $s = $s.Substring(0, $max)
    }

    for ($i = 0; $i -lt $s.Length; $i++) {
        $Buf[$Row, ($X + $i)] = [System.Management.Automation.Host.BufferCell]::new(
            [char]$s[$i],
            $fgc,
            $bgc,
            [System.Management.Automation.Host.BufferCellType]::Complete
        )
    }
}

function Clear-BufferRowLine {
    param(
        [System.Management.Automation.Host.BufferCell[,]]$Buf,
        [int]$Row,
        [int]$BufWidth
    )

    $blank = [System.Management.Automation.Host.BufferCell]::new(
        [char]' ',
        [ConsoleColor]::Black,
        [ConsoleColor]::Black,
        [System.Management.Automation.Host.BufferCellType]::Complete
    )

    for ($x = 0; $x -lt $BufWidth; $x++) {
        $Buf[$Row, $x] = $blank
    }
}

function Get-TableRowPresentation {
    param(
        [int]$TargetIndex,
        $Result = $null,
        [string]$Target = $null
    )
    if (-not $Target -and $script:Targets -and $TargetIndex -ge 0 -and $TargetIndex -lt $script:Targets.Count) {
        $Target = [string]$script:Targets[$TargetIndex]
    }
    if ($null -eq $Result) {
        $Result = New-PlaceholderResultRow -Number ($TargetIndex + 1) -Target $Target
    }

    $pos = if ($script:DynamicColPos) { $script:DynamicColPos } else { $CONST.UI }
    $cols = $script:TableColumnLayout
    $ipWidth = if ($cols) { [int]$cols.IpWidth } elseif ($script:IpColumnWidth) { [int]$script:IpColumnWidth } else { 16 }
    $domWidth = if ($cols) { [int]$cols.DomWidth } else { 42 }
    $latWidth = if ($cols) { [int]$cols.LatWidth } else { 12 }
    $httpWidth = if ($cols) { [int]$cols.HttpWidth } else { 6 }
    $t12Width = if ($cols) { [int]$cols.T12Width } else { 8 }
    $t13Width = if ($cols) { [int]$cols.T13Width } else { 8 }
    $verWidth = if ($cols) { [int]$cols.VerWidth } else { 18 }

    $ip = if ($Result.IP) { [string]$Result.IP } else { '---' }
    if ($ip.Length -gt $ipWidth) { $ip = $ip.Substring(0, [Math]::Max(0, $ipWidth - 2)) + '..' }
    
    $http = if ($Result -and $Result.HTTP) { [string]$Result.HTTP } else { '---' }
    
    $t12 = Format-TlsCellDisplay -Cell $(if ($Result.T12) { [string]$Result.T12 } else { '---' }) -RstPhase $Result.RstPhase12
    $t13 = Format-TlsCellDisplay -Cell $(if ($Result.T13) { [string]$Result.T13 } else { '---' }) -RstPhase $Result.RstPhase13
    $lat = if ($Result.Lat) { [string]$Result.Lat } else { '---' }
    
    $verdictRaw = if ($Result.Verdict) { [string]$Result.Verdict } else { 'UNKNOWN' }
	$verdict = Get-VerdictShortName -Verdict $verdictRaw
    $verdictColor = if ($Result.Color) { [string]$Result.Color } else { 'Gray' }

    return @(
        [PSCustomObject]@{ Key='Num'; X=[int]$pos.Num; Text=(Format-CellCenter ([string]($TargetIndex + 1)) 4); Fg='Cyan' },
        [PSCustomObject]@{ Key='Dom'; X=[int]$pos.Dom; Text=(Format-CellLeft ([string]$Target) $domWidth); Fg='Gray' },
        [PSCustomObject]@{ Key='IP'; X=[int]$pos.IP; Text=$ip.PadRight($ipWidth).Substring(0,$ipWidth); Fg='DarkGray' },
        [PSCustomObject]@{ Key='HTTP'; X=[int]$pos.HTTP; Text=(Format-CellCenter $http $httpWidth); Fg=$(if ($http -eq 'OK') {'Green'} elseif ($http -eq '---') {'DarkGray'} else {'Red'}) },
        [PSCustomObject]@{ Key='T12'; X=[int]$pos.T12; Text=(Format-CellCenter $t12 $t12Width); Fg=$(if ($t12 -eq 'OK') {'Green'} elseif ($t12 -in @('N/A','---')) {'DarkGray'} else {'Red'}) },
        [PSCustomObject]@{ Key='T13'; X=[int]$pos.T13; Text=(Format-CellCenter $t13 $t13Width); Fg=$(if ($t13 -eq 'OK') {'Green'} elseif ($t13 -in @('N/A','---')) {'DarkGray'} else {'Red'}) },
        [PSCustomObject]@{ Key='Lat'; X=[int]$pos.Lat; Text=(Format-LatCell -LatText $lat -TotalWidth $latWidth -NumWidth 4 -BarWidth ([Math]::Max(3, $latWidth - 6))); Fg=$(if ($lat -eq '---') {'DarkGray'} else {'Cyan'}) },
        [PSCustomObject]@{ Key='Ver'; X=[int]$pos.Ver; Text=(Format-CellCenter $verdict $verWidth); Fg=$verdictColor }
    )
}

function Fill-TableBodyRowBuffer {
    param(
        [System.Management.Automation.Host.BufferCell[,]]$Buf,
        [int]$Row,
        [int]$BufWidth,
        [int]$TargetIndex,
        $Results = $null,
        [int]$ResultsCount = 0,
        $Pos = $null
    )
    Clear-BufferRowLine -Buf $Buf -Row $Row -BufWidth $BufWidth
    if (-not $script:Targets) { return }
    if ($TargetIndex -lt 0 -or $TargetIndex -ge $script:Targets.Count) { return }
    $target = [string]$script:Targets[$TargetIndex]
    $result = $null
    if ($TargetIndex -lt $ResultsCount) { $result = $Results[$TargetIndex] }
    $cells = Get-TableRowPresentation -TargetIndex $TargetIndex -Target $target -Result $result
    foreach ($cell in $cells) {
        Set-BufferRowSpan -Buf $Buf -Row $Row -X $cell.X -Text $cell.Text -Fg $cell.Fg -BufWidth $BufWidth
    }
}

function Write-TableBodyRowAt {
    param(
        [int]$TargetIndex,
        [int]$ScreenRow,
        $Results = $null,
        [int]$ResultsCount = -1,
        $Pos = $null
    )
    if (-not $script:Targets -or $ScreenRow -lt 0) { return }
    try { if ($ScreenRow -ge ([Console]::WindowHeight - 1)) { return } } catch { }
    if ($TargetIndex -lt 0 -or $TargetIndex -ge $script:Targets.Count) {
        Write-ConsoleText 0 $ScreenRow (" " * [Math]::Max(0, ([Console]::WindowWidth - 1))) 'Black' 'Black'
        return
    }
    if ($ResultsCount -lt 0) {
        $ResultsCount = 0
        if ($null -ne $Results) { try { $ResultsCount = [int]$Results.Count } catch { $ResultsCount = @($Results).Count } }
    }
    $result = $null
    if ($TargetIndex -lt $ResultsCount) { $result = $Results[$TargetIndex] }
    if ($null -eq $result) { $result = New-PlaceholderResultRow -Number ($TargetIndex + 1) -Target ([string]$script:Targets[$TargetIndex]) }
    Write-ResultLine -row $ScreenRow -result $result -IncludeStaticCells -TrustedBodyRow -TargetIndex $TargetIndex
}

function Update-TableViewportCells {
    param($Results = $null)

    if ($script:UiResizeSuspended -or -not $script:Targets) { return }

    if ($script:UiCursorHidden -ne $true) {
        [Console]::CursorVisible = $false
        $script:UiCursorHidden = $true
    }

    if (-not $script:DynamicColPos) { Sync-DynamicColPosFromLayout }

    $n = $script:Targets.Count
    $layout = Clamp-TableScroll -TargetCount $n

    $off = [int]$script:TableScrollOffset
    $vis = [int]$layout.VisibleRows
    $bodyStart = [int]$layout.TableBodyStart
    $navRow = [int]$layout.NavRow
    $pos = $script:DynamicColPos

    if (-not $pos) {
        Sync-DynamicColPosFromLayout
        $pos = $script:DynamicColPos
    }

    try {
        $wh = [Console]::WindowHeight
        if ($navRow -ge $wh) { $navRow = $wh - 2 }
        $maxVis = [Math]::Max(1, $navRow - $bodyStart - 1)
        if ($vis -gt $maxVis) { $vis = $maxVis }
    } catch { }

    if ($null -eq $Results) { $Results = Get-MainTableResults }

    $resCount = 0
    if ($null -ne $Results) {
        try { $resCount = [int]$Results.Count } catch { $resCount = @($Results).Count }
    }

    # === БЫСТРЫЙ ПУТЬ: один SetBufferContents вместо сотен Write-ConsoleText ===
    try {
        $raw = $Host.UI.RawUI
        $width = [Console]::WindowWidth
        $bw = [Math]::Min([Math]::Max(0, $width - 1), [int]$raw.BufferSize.Width)

        if ($bw -ge 8 -and $vis -ge 1) {
            $right = $bw - 1
            $bottom = $bodyStart + $vis - 1

            $rect = New-Object System.Management.Automation.Host.Rectangle 0, $bodyStart, $right, $bottom
            $buf = $raw.GetBufferContents($rect)

            $h = $buf.GetLength(0)
            $w = $buf.GetLength(1)
            if ($h -lt $vis) { $vis = $h }

            for ($slot = 0; $slot -lt $vis; $slot++) {
                $targetIndex = $off + $slot
                Fill-TableBodyRowBuffer -Buf $buf -Row $slot -BufWidth $w `
                    -TargetIndex $targetIndex -Results $Results `
                    -ResultsCount $resCount -Pos $pos
            }

            $origin = New-Object System.Management.Automation.Host.Coordinates 0, $bodyStart
            $raw.SetBufferContents($origin, $buf)

            Update-TableBottomScrollRule -Layout $layout
            return
        }
    } catch {
        # резервный путь ниже
    }

    # === РЕЗЕРВНЫЙ ПУТЬ: построчно (как раньше) ===
    for ($slot = 0; $slot -lt $vis; $slot++) {
        $i = $off + $slot
        $row = $bodyStart + $slot
        if ($row -ge $navRow) { break }
        Write-TableBodyRowAt -TargetIndex $i -ScreenRow $row `
            -Results $Results -ResultsCount $resCount -Pos $pos
    }
    Update-TableBottomScrollRule -Layout $layout
}

function Update-TableBottomScrollRule {
    param($Layout = $null, [int]$TargetCount = -1)
    if ($null -eq $Layout) {
        if ($TargetCount -lt 0) {
            $TargetCount = if ($script:Targets) { @($script:Targets).Count } else { 0 }
        }
        $Layout = Clamp-TableScroll -TargetCount $TargetCount
    }
    $width = [Math]::Max(0, [Console]::WindowWidth - 1)
    $bottomRule = [int]$Layout.BottomRuleRow
    $off = [int]$script:TableScrollOffset
    $vis = [int]$Layout.VisibleRows
    $n = [int]$Layout.TargetCount
    $rule = ("=" * $width)
    if ($Layout.MaxScroll -gt 0 -and $n -gt 0) {
        $from = $off + 1
        $to = [Math]::Min($n, $off + $vis)
        $hint = " $from-$to/$n  Up/Dn PgUp/PgDn "
        if ($hint.Length + 4 -lt $width) {
            $left = [Math]::Floor(($width - $hint.Length) / 2)
            if ($left -lt 2) { $left = 2 }
            $rule = ("=" * $left) + $hint + ("=" * [Math]::Max(0, $width - $left - $hint.Length))
            if ($rule.Length -gt $width) { $rule = $rule.Substring(0, $width) }
        }
    }
    Write-ConsoleText 0 $bottomRule $rule "DarkCyan"
}

function Format-TlsCellDisplay {
param([string]$Cell, [string]$RstPhase)
if ($Cell -eq "RST" -and $RstPhase -eq "RST_CH") { return "RST*" }
if ($Cell -match '^TCP_TIMEOUT') { return "TCP_TO" }
if ($Cell -match '^TLS_TIMEOUT') { return "TLS_TO" }
if ($Cell -match '^TLS_ERROR') { return "TLS_ERR" }
if ($Cell -match '^PRX_ERR') { return "PRX_ERR" }
# ==============================================================================

if ($Cell -match '^ALERT_') {
switch -Regex ($Cell) {
'ALERT_INAPPROPRIATE' { return "A-ILLEG" }
'ALERT_HANDSHAKE'     { return "A-HSFLR" }
'ALERT_PROTOCOL'      { return "A-PROTO" }
'ALERT_NO_ALPN'       { return "A-NOALP" }
'ALERT_NO_APP_PROTO'  { return "A-NOAPP" }
default               { return "A-XX" }
}
}
return $Cell
}

function Get-ProVerdict {
    param(
        [string]$IP,
        [string]$HTTP,
        [string]$T12,
        [string]$T13,
        [string]$RstPhase12,
        [string]$RstPhase13
    )

    # 1. Уровень DNS
    if ($IP -eq "DNS_ERR" -or $IP -eq "FAILED") {
        return @{ Verdict = "СБОЙ DNS"; Color = "Red" }
    }

    # 2. Уровень Сети (HTTP тоже не работает)
    if ($HTTP -eq "ERR") {
        if ($T12 -eq "RST" -or $T13 -eq "RST") {
            return @{ Verdict = "СБРОС СЕТИ (RST)"; Color = "Yellow" }
        }
        if ($T12 -in @("DRP", "TCP_TIMEOUT") -or $T13 -in @("DRP", "TCP_TIMEOUT")) {
            return @{ Verdict = "ТАЙМ-АУТ СЕТИ"; Color = "Yellow" }
        }
    }

    # 3. Уровень TLS (HTTP работает, но TLS падает) ← Главный индикатор DPI!
    if ($HTTP -eq "OK") {
        $t12Bad = $T12 -in @("DRP", "RST", "TCP_TIMEOUT", "TLS_TIMEOUT", "TLS_ERROR", "TLS_TIMEOUT_SERVER_RESPONSE_READ")
        $t13Bad = $T13 -in @("DRP", "RST", "TCP_TIMEOUT", "TLS_TIMEOUT", "TLS_ERROR", "TLS_TIMEOUT_SERVER_RESPONSE_READ")
        
        if ($t12Bad -or $t13Bad) {
            if ($RstPhase12 -eq "RST_CH" -or $RstPhase13 -eq "RST_CH") {
                return @{ Verdict = "СБРОС TLS (RST_CH)"; Color = "Red" } # Высокая вероятность DPI
            }
            return @{ Verdict = "СБРОС TLS"; Color = "Red" } # Подозрительно: HTTP ок, TLS нет
        }
    }

    # 4. Стандартная логика для остальных случаев
    $t12Ok = ($T12 -eq "OK")
    $t13Ok = ($T13 -eq "OK")
    
    if ($t12Ok -and $t13Ok) { return @{ Verdict = "ДОСТУПЕН"; Color = "Green" } }
    
    if ($t12Ok -or $t13Ok) {
        return @{ Verdict = "ЧАСТИЧНЫЙ TLS"; Color = "Yellow" }
    }

    # 5. Фоллбэк
    return @{ Verdict = "ОШИБКА TLS"; Color = "Yellow" }
}

function Get-VerdictShortName {
    param([string]$Verdict)
    if ([string]::IsNullOrWhiteSpace($Verdict)) { return 'НЕИЗВ.' }
    switch ([string]$Verdict) {
        'ДОСТУПЕН'              { return 'ДОСТУПЕН' }
        'СБОЙ DNS'              { return 'СБОЙ DNS' }
        'СБРОС СЕТИ (RST)'      { return 'СБРОС СЕТИ' }
        'СБРОС СЕТИ'            { return 'СБРОС СЕТИ' }
        'ТАЙМ-АУТ СЕТИ'         { return 'ТАЙМ-АУТ' }
        'СБРОС TLS'             { return 'СБРОС TLS' }
        'СБРОС TLS (RST_CH)'    { return 'СБРОС TLS*' }
        'ЧАСТИЧНЫЙ TLS'         { return 'TLS ЧАСТ.' }
        'ОШИБКА TLS'            { return 'ОШИБКА TLS' }
        'ОПОВЕЩЕНИЕ TLS'        { return 'ОПОВ. TLS' }
        'СБОЙ СЕТИ'             { return 'СБОЙ СЕТИ' }
        'ТАЙМ-АУТ'              { return 'ТАЙМ-АУТ' }
        'НЕИЗВЕСТНО'            { return 'НЕИЗВ.' }
        'ОЖИДАНИЕ'              { return 'ОЖИДАНИЕ' }
        'ПРЕРВАН'               { return 'ПРЕРВАН' }
        default {
            $v = [string]$Verdict
            if ($v.Length -gt 12) { return $v.Substring(0, 10) + ".." }
            return $v
        }
    }
}

function Get-DnsCompareDisplay {
    param([string]$Code)
    switch ([string]$Code) {
        'MATCH'                       { return 'СОВПАДЕНИЕ' }
        'DIFFERENT'                   { return 'РАЗЛИЧИЕ' }
        'DOH_EMPTY'                   { return 'DoH ПУСТ' }
        'SYSTEM_EMPTY'                { return 'СИСТЕМНЫЙ ПУСТ' }
        'LOCAL_DNS_SKIPPED_PROXY'     { return 'ПРОПУЩЕНО (ПРОКСИ)' }
        'DOH_UNAVAILABLE'             { return 'DoH НЕДОСТУПЕН' }
        'A_MATCH_FAMILY_VARIANCE'     { return 'A СОВПАДЕНИЕ / AAAA ВАРИАТИВНОСТЬ' }
        'FAMILY_DIFFERENCE'           { return 'РАЗЛИЧИЕ СЕМЕЙСТВ' }
        'SPOOF_SUSPECT'               { return 'ПОДОЗРЕНИЕ ПОДМЕНУ' }
        'NO_RECORD'                   { return 'НЕТ ЗАПИСИ' }
        'OK'                          { return 'OK' }
        'INCONCLUSIVE'                { return 'НЕОПРЕДЕЛЁННО' }
        'DIFFERENT_POOL'              { return 'РАЗНЫЙ ПУЛ' }
        'DOH_BLOCK'                   { return 'DoH ЗАБЛОКИРОВАН' }
        'SYSTEM_ERROR'                { return 'ОШИБКА СИСТЕМЫ' }
        'SKIPPED_TO_AVOID_PROXY_BYPASS' { return 'ПРОПУЩЕНО (ПРОКСИ)' }
        default                       { return $Code }
    }
}

function Invoke-IcmpTtlPathProbe {
    param(
        [Parameter(Mandatory)][string]$Target,
        [int]$MaxHops = 15,
        [int]$Samples = 3,
        [int]$IntervalMs = 200,
        [int]$TimeoutMs = 1000,
        [scriptblock]$OnProgress = $null
    )
    $ip = $null
    try {
        $ip = ([System.Net.Dns]::GetHostAddresses($Target) |
            Where-Object { $_.AddressFamily -eq "InterNetwork" } |
            Select-Object -First 1)
    } catch { }
    if (-not $ip) {
        return @([PSCustomObject]@{
                Hop = 0; Ip = $null; LossPct = 100; Last = $null; Avg = $null; Best = $null; Samples = @(); Status = "N/A"
            })
    }
    $dest = $ip.IPAddressToString
    $hops = @()
    for ($ttl = 1; $ttl -le $MaxHops; $ttl++) {
        if ([Console]::KeyAvailable) {
            $k = [Console]::ReadKey($true)
            if ($k.Key -eq "Escape") { break }
        }
        $rtts = New-Object System.Collections.Generic.List[double]
        $replyIp = $null
        $timeouts = 0
        for ($s = 0; $s -lt $Samples; $s++) {
            try {
                $ping = New-Object System.Net.NetworkInformation.Ping
                $opts = New-Object System.Net.NetworkInformation.PingOptions($ttl, $true)
                $buf = New-Object byte[] 32
                $reply = $ping.Send($dest, $TimeoutMs, $buf, $opts)
                if ($reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success -or
                    $reply.Status -eq [System.Net.NetworkInformation.IPStatus]::TtlExpired) {
                    [void]$rtts.Add([double]$reply.RoundtripTime)
                    if ($reply.Address) { $replyIp = $reply.Address.ToString() }
                } else {
                    $timeouts++
                }
                try { $ping.Dispose() } catch { }
            } catch {
                $timeouts++
            }
            if ($IntervalMs -gt 0 -and $s -lt $Samples -1) { Start-Sleep -Milliseconds $IntervalMs }
        }
        $loss = [int](100.0 * $timeouts / [Math]::Max(1, $Samples))
        $last = $null; $avg = $null; $best = $null
        if ($rtts.Count -gt 0) {
            $last = [int]$rtts[$rtts.Count - 1]
            $sum = 0.0
            $bestD = [double]::MaxValue
            foreach ($v in $rtts) {
                $sum += $v
                if ($v -lt $bestD) { $bestD = $v }
            }
            $avg = [int]($sum / $rtts.Count)
            $best = [int]$bestD
        }
        $status = if ($rtts.Count -eq 0) { "TIMEOUT" } elseif ($replyIp -eq $dest) { "DONE" } else { "HOP" }
        $hopObj = [PSCustomObject]@{
            Hop = $ttl; Ip = $replyIp; LossPct = $loss; Last = $last; Avg = $avg; Best = $best
            Samples = @($rtts); Status = $status
        }
        $hops += $hopObj
        if ($OnProgress) { & $OnProgress $hopObj $hops }
        if ($status -eq "DONE") { break }
    }
    # Необязательное итоговое измерение TCP RTT до порта 443 (один замер)
    try {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $tcp = New-Object System.Net.Sockets.TcpClient
        $ar = $tcp.BeginConnect($ip, 443, $null, $null)
        $ok = $ar.AsyncWaitHandle.WaitOne(1500)
        if ($ok) {
            try { $tcp.EndConnect($ar) } catch { $ok = $false }
        }
        $sw.Stop()
        try { $tcp.Close() } catch { }
        if ($ok) {
            $hops += [PSCustomObject]@{
                Hop = 0; Ip = $dest; LossPct = 0; Last = [int]$sw.ElapsedMilliseconds
                Avg = [int]$sw.ElapsedMilliseconds; Best = [int]$sw.ElapsedMilliseconds
                Samples = @([double]$sw.ElapsedMilliseconds); Status = "TCP443"
            }
        }
    } catch { }
    return $hops
}

function Test-ActiveVpnAdapterHint {
    # Эвристическая проверка распространённых VPN- и туннельных адаптеров. Ложное отрицание допустимо: прокси и схлопывание маршрута всё ещё помогают выявить большинство случаев.
    try {
        $up = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Up" })
        foreach ($a in $up) {
            $blob = ("{0} {1}" -f $a.Name, $a.InterfaceDescription)
            if ($blob -match '(?i)TAP|TUN|Wintun|WireGuard|OpenVPN|NordLynx|Cloudflare|WARP|ZeroTier|Hamachi|SoftEther|AnyConnect|GlobalProtect|Outline|Mullvad|Proton|VPN') {
                return [string]$a.Name
            }
        }
    } catch { }
    return $null
}

function Get-VpnUiStatus {
    $now = [Environment]::TickCount64

    if ($script:VpnUiCache -and ($now - $script:VpnUiCacheAt) -lt 3000) {
        return $script:VpnUiCache
    }

    try {
        $vpnName = Test-ActiveVpnAdapterHint

        if ($vpnName) {
            $script:VpnUiCache = [PSCustomObject]@{
                State = 'ACTIVE'
                Name  = [string]$vpnName
            }
            $script:VpnUiCacheAt = $now
            return $script:VpnUiCache
        }

        if (Get-Command Get-NetAdapter -ErrorAction SilentlyContinue) {
            $script:VpnUiCache = [PSCustomObject]@{
                State = 'OFF'
                Name  = ''
            }
            $script:VpnUiCacheAt = $now
            return $script:VpnUiCache
        }
    } catch { }

    $script:VpnUiCache = [PSCustomObject]@{
        State = 'UNKNOWN'
        Name  = ''
    }
    $script:VpnUiCacheAt = $now

    return $script:VpnUiCache
}

function Get-PathProbeBlockReason {
    # PATH использует обычный ICMP TTL: запросы не проходят через HTTP/SOCKS-прокси приложения и обычно бесполезны внутри VPN-туннелей.
    if ($global:ProxyConfig -and $global:ProxyConfig.Enabled) {
        $px = "{0} {1}:{2}" -f $global:ProxyConfig.Type, $global:ProxyConfig.Host, $global:ProxyConfig.Port
        return ("Включён прокси ($px). PATH не ходит через прокси (сырой ICMP) — отключите прокси в [P] или проверьте маршрут иначе.")
    }
    $vpn = Test-ActiveVpnAdapterHint
    if ($vpn) {
        return ("Похож активный VPN ($vpn). Часто сырой ICMP PATH схлопывается (1 hop / 0 ms) — отключите VPN или туннель.")
    }
    return $null
}

function Test-PathHopsCollapsedTunnel {
    param(
        $Hops,
        [string]$DestIp = $null
    )
    $real = @($Hops | Where-Object { $_ -and $_.Hop -gt 0 })
    if ($real.Count -eq 0) { return $true }
    if ($real.Count -gt 2) { return $false }
    $h1 = $real[0]
    $ip = if ($h1.Ip) { [string]$h1.Ip } else { "" }
    $avg = if ($null -ne $h1.Avg) { [double]$h1.Avg } else { -1 }
    $toDest = ($h1.Status -eq "DONE") -or ($DestIp -and $ip -eq $DestIp)
    # Типичная особенность VPN/прокси: адрес назначения выглядит как первый узел маршрута с почти нулевым RTT.
    if ($toDest -and $avg -ge 0 -and $avg -le 8) { return $true }
    if ($real.Count -eq 1 -and $toDest) { return $true }
    return $false
}

function Show-PathUnavailableScreen {
    param([string]$Reason, [string]$Target = $null)
    [Console]::Clear()
    [Console]::CursorVisible = $false
    Write-Host ""
    Write-Host " YT-DPI PATH — недоступно" -ForegroundColor Yellow
    Write-Host (" " + ("-" * 60)) -ForegroundColor DarkGray
    Write-Host ""
    if ($Target) {
        Write-Host (" Цель: {0}" -f $Target) -ForegroundColor Gray
        Write-Host ""
    }
    Write-Host (" {0}" -f $Reason) -ForegroundColor White
    Write-Host ""
    Write-Host " ICMP TTL не идёт через HTTP/SOCKS-прокси и часто врёт" -ForegroundColor DarkGray
    Write-Host " внутри туннеля VPN (ложный «прямой» маршрут)." -ForegroundColor DarkGray
    Write-Host " Для диагностики DPI используйте обычный Enter-скан таблицы." -ForegroundColor DarkGray
    Write-Host ""
    $extraBackRow = [Console]::CursorTop
    Write-Host " [Esc] НАЗАД К ТАБЛИЦЕ  ·  Enter — тоже назад" -ForegroundColor Green
    Initialize-ConsoleMouseInput
    while ($true) {
        $extraClick = Read-ConsoleMouseClick
        if (Test-ConsoleClickOnRow -Click $extraClick -Row $extraBackRow -StartX 1 -Length 42) { break }
        if ([Console]::KeyAvailable) {
            $k = [Console]::ReadKey($true).Key
            if ($k -in @("Enter", "Escape", "Spacebar", "G")) { break }
        }
        Start-Sleep -Milliseconds 40
    }
}

function Show-PathProbeScreen {
    param([string]$Target, $Hops, [string]$Note = $null)
    [Console]::Clear()
    [Console]::CursorVisible = $false
    $w = [Console]::WindowWidth
    if ($w -gt 100) { $w = 100 }
    $gw = 10
    try { if ($script:Config -and $script:Config.GraphWidth) { $gw = [int]$script:Config.GraphWidth } } catch { }
    if ($gw -lt 4) { $gw = 4 }
    if ($gw -gt 24) { $gw = 24 }
    Write-Host ""
    Write-Host (" YT-DPI PATH (ICMP TTL) -> {0}" -f $Target) -ForegroundColor Cyan
    Write-Host (" {0}" -f ("-" * [Math]::Min(78, $w - 2))) -ForegroundColor DarkGray
    if ($Note) {
        Write-Host (" ! {0}" -f $Note) -ForegroundColor Yellow
        Write-Host (" {0}" -f ("-" * [Math]::Min(78, $w - 2))) -ForegroundColor DarkGray
    }
    Write-Host (" {0,-4} {1,-16} {2,5} {3,5} {4,5} {5,5}  {6}" -f "Hop", "IP", "Loss", "Last", "Avg", "Best", "RTT") -ForegroundColor White
    $maxAvg = 1.0
    foreach ($h in @($Hops)) {
        if ($null -ne $h.Avg -and $h.Avg -gt $maxAvg) { $maxAvg = [double]$h.Avg }
    }
    # Заполнение рассчитывается относительно максимального среднего RTT узла (а не растягивается на всю ширину из 1–3 замеров).
    $fullCh = "#"
    $emptyCh = "."
    try {
        $mode = "Blocks"
        if ($script:Config -and $script:Config.GraphCharset) { $mode = [string]$script:Config.GraphCharset }
        if ($mode -ne "Ascii") {
            $fullCh = [string]([char]0x2588)
            $emptyCh = " "
        }
    } catch { }
    $scale = [Math]::Max($maxAvg * 1.15, $maxAvg + 1)
    foreach ($h in @($Hops)) {
        $ip = if ($h.Ip) { $h.Ip } else { "*" }
        $loss = ("{0}%" -f $h.LossPct)
        $last = if ($null -ne $h.Last) { $h.Last } else { "-" }
        $avg = if ($null -ne $h.Avg) { $h.Avg } else { "-" }
        $best = if ($null -ne $h.Best) { $h.Best } else { "-" }
        $spark = (" " * $gw)
        if ($null -ne $h.Avg -and [double]$h.Avg -gt 0) {
            $ratio = [double]$h.Avg / $scale
            if ($ratio -gt 1) { $ratio = 1 }
            $filled = [int][Math]::Floor($ratio * $gw + 0.0001)
            if ($filled -lt 1) { $filled = 1 }
            if ($filled -gt $gw) { $filled = $gw }
            $spark = ($fullCh * $filled) + ($emptyCh * ($gw - $filled))
        }
        $fg = "Gray"
        if ($h.Status -eq "DONE") { $fg = "Green" }
        elseif ($h.Status -eq "TCP443") { $fg = "Cyan" }
        elseif ($h.LossPct -ge 50) { $fg = "Yellow" }
        elseif ($h.Status -eq "TIMEOUT") { $fg = "DarkGray" }
        $hopLabel = if ($h.Hop -eq 0) { "TCP" } else { $h.Hop }
        Write-Host (" {0,-4} {1,-16} {2,5} {3,5} {4,5} {5,5}  {6}" -f $hopLabel, $ip, $loss, $last, $avg, $best, $spark) -ForegroundColor $fg
    }
    Write-Host ""
    $pathBackRow = [Console]::CursorTop
    Write-Host " [Esc] НАЗАД К ТАБЛИЦЕ  ·  Enter — тоже назад" -ForegroundColor Green
    Initialize-ConsoleMouseInput
    while ($true) {
        $pathClick = Read-ConsoleMouseClick
        if (Test-ConsoleClickOnRow -Click $pathClick -Row $pathBackRow -StartX 1 -Length 42) { break }
        if ([Console]::KeyAvailable) {
            $k = [Console]::ReadKey($true).Key
            if ($k -in @("Enter", "Escape", "Spacebar", "G")) { break }
        }
        Start-Sleep -Milliseconds 40
    }
}

function Invoke-PathScanAction {
    Write-DebugLog "PATH mtr-lite [G]"
    $row = Get-FeedbackRow -count $(if ($script:Targets) { $script:Targets.Count } else { 0 })
    Write-StatusLine -Row $row -Message "" -Fg "White" -Bg "Black"

    $block = Get-PathProbeBlockReason
    if ($block) {
        Write-DebugLog "PATH blocked: $block" "INFO"
        Show-PathUnavailableScreen -Reason $block
        Restore-MainUiConsole
        Update-ConsoleSize
        Show-MainInterface $script:NetInfo $script:Targets (Get-MainTableResults) $true
        Draw-StatusBar
        Clear-KeyBuffer
        return
    }

    if (-not $script:Targets -or $script:Targets.Count -eq 0) {
        Write-StatusLine -Row $row -Message "[ PATH ] Нет целей" -Fg "White" -Bg "DarkRed"
        Start-Sleep -Seconds 2
        Draw-StatusBar
        return
    }
    $promptMsg = "[ PATH ] № домена (1..$($script:Targets.Count), Enter=CDN): "
    $input = Read-StatusBarNumberInput -Row $row -Prompt $promptMsg
    $row = Get-FeedbackRow -count $script:Targets.Count
    [Console]::CursorVisible = $false
    $target = $null
    $idx = 0
    if ([string]::IsNullOrWhiteSpace($input)) {
        try {
            if ($script:NetInfo -and $script:NetInfo.CDN) { $target = [string]$script:NetInfo.CDN }
        } catch { }
        if (-not $target) { $target = [string]$script:Targets[0] }
    } elseif ([int]::TryParse($input, [ref]$idx) -and $idx -ge 1 -and $idx -le $script:Targets.Count) {
        $target = [string]$script:Targets[$idx - 1]
    } else {
        Write-StatusLine -Row $row -Message "[ PATH ] Неверный номер" -Fg "White" -Bg "DarkRed"
        Start-Sleep -Seconds 2
        Draw-StatusBar
        Clear-KeyBuffer
        return
    }

    $block2 = Get-PathProbeBlockReason
    if ($block2) {
        Show-PathUnavailableScreen -Reason $block2 -Target $target
        Restore-MainUiConsole
        Update-ConsoleSize
        Show-MainInterface $script:NetInfo $script:Targets (Get-MainTableResults) $true
        Draw-StatusBar
        Clear-KeyBuffer
        return
    }

    $maxHops = 15; $samples = 3; $interval = 200
    try { if ($script:Config.PathMaxHops) { $maxHops = [int]$script:Config.PathMaxHops } } catch { }
    try { if ($script:Config.PathSamples) { $samples = [int]$script:Config.PathSamples } } catch { }
    try { if ($script:Config.PathIntervalMs) { $interval = [int]$script:Config.PathIntervalMs } } catch { }
    Write-StatusLine -Row $row -Message "[ PATH ] Зонд $target (ICMP TTL, Esc — отмена)..." -Fg "White" -Bg "DarkCyan"
    $hops = @()
    try {
        $hops = @(Invoke-IcmpTtlPathProbe -Target $target -MaxHops $maxHops -Samples $samples -IntervalMs $interval -OnProgress {
                param($hop, $all)
                $rr = Get-FeedbackRow -count $script:Targets.Count
                $msg = "[ PATH ] hop $($hop.Hop)/$maxHops $($hop.Ip) loss=$($hop.LossPct)%"
                Write-StatusLine -Row $rr -Message $msg -Fg "White" -Bg "DarkCyan"
            })
    } catch {
        Write-DebugLog "PATH probe: $_" "ERROR"
        Write-StatusLine -Row $row -Message ("[ PATH ] Ошибка: {0}" -f $_.Exception.Message) -Fg "White" -Bg "DarkRed"
        Start-Sleep -Seconds 3
        Draw-StatusBar
        Clear-KeyBuffer
        return
    }

    $destIp = $null
    try {
        $destIp = ([System.Net.Dns]::GetHostAddresses($target) |
            Where-Object { $_.AddressFamily -eq "InterNetwork" } |
            Select-Object -First 1).IPAddressToString
    } catch { }

    if (Test-PathHopsCollapsedTunnel -Hops $hops -DestIp $destIp) {
        Write-DebugLog "PATH collapsed tunnel-like result for $target" "INFO"
        Show-PathUnavailableScreen -Target $target -Reason "Трасса схлопнулась (1 hop / ~0 ms до цели) — похоже на VPN или прозрачный туннель. ICMP PATH здесь неинформативен."
        Restore-MainUiConsole
        Update-ConsoleSize
        Show-MainInterface $script:NetInfo $script:Targets (Get-MainTableResults) $true
        Draw-StatusBar
        Clear-KeyBuffer
        return
    }

    Show-PathProbeScreen -Target $target -Hops $hops
    Restore-MainUiConsole
    Update-ConsoleSize
    Show-MainInterface $script:NetInfo $script:Targets (Get-MainTableResults) $true
    Draw-StatusBar
    Clear-KeyBuffer
}

function Invoke-ExtraViewAction {
    Write-DebugLog "Доп. диагностика: полный просмотр [E]"
    [Console]::Clear()
    [Console]::CursorVisible = $false
    Write-Host ""
    Write-Host " YT-DPI — дополнительная диагностика" -ForegroundColor Cyan
    Write-Host ("  " + ("-" * 60)) -ForegroundColor DarkGray
    if (Get-Command Format-ExtraDiagText -ErrorAction SilentlyContinue) {
        $txt = Format-ExtraDiagText
        $hasBody = $false
        foreach ($line in ($txt -split "`r?`n")) {
            if ([string]::IsNullOrWhiteSpace($line)) { Write-Host ""; continue }
            Write-Host ("  " + $line) -ForegroundColor Gray
            $hasBody = $true
        }
        if (-not $hasBody) {
            Write-Host "  (нет данных — сначала выполните сканирование)" -ForegroundColor DarkGray
        }
    } else {
        Write-Host "  (нет данных — сначала выполните сканирование)" -ForegroundColor DarkGray
    }
    Write-Host ""
    $extraBackRow = [Console]::CursorTop
    Write-Host " [Esc] НАЗАД К ТАБЛИЦЕ  ·  Enter — тоже назад" -ForegroundColor Green
    Initialize-ConsoleMouseInput
    while ($true) {
        $extraClick = Read-ConsoleMouseClick
        if (Test-ConsoleClickOnRow -Click $extraClick -Row $extraBackRow -StartX 1 -Length 42) { break }
        if ([Console]::KeyAvailable) {
            $k = [Console]::ReadKey($true).Key
            if ($k -in @("Enter","Escape","Spacebar","E")) { break }
        }
        Start-Sleep -Milliseconds 40
    }
    Restore-MainUiConsole
    Update-ConsoleSize
    Show-MainInterface $script:NetInfo $script:Targets (Get-MainTableResults) $true
    Draw-StatusBar
    Clear-KeyBuffer
}

function Clear-KeyBuffer {
    while ([Console]::KeyAvailable) {
        $null = [Console]::ReadKey($true)
    }
}

function Read-MenuKeyOrResize {
    while ($true) {
        [Console]::CursorVisible = $false
        if (Test-UiConsoleLayoutChanged) {
            return [PSCustomObject]@{ Resized = $true; Key = $null; KeyChar = [char]0 }
        }
        try {
            if ('YtDpiConsoleMouse' -as [type]) {
                $null = [YtDpiConsoleMouse]::ReadWheelDelta()
                $click = Read-ConsoleMouseClick
                if ($null -ne $click) {
                    return [PSCustomObject]@{ Resized = $false; Key = $null; KeyChar = [char]0; MouseX = $click.X; MouseY = $click.Y }
                }
            }
        } catch {}
        if ([Console]::KeyAvailable) {
            $k = [Console]::ReadKey($true)
            return [PSCustomObject]@{ Resized = $false; Key = $k.Key; KeyChar = $k.KeyChar; MouseX = -1; MouseY = -1 }
        }
        Start-Sleep -Milliseconds 50
    }
}

function Read-MenuLineOrResize {
    param([string]$Prompt = "")

    $value = ""
    [Console]::CursorVisible = $false
    while ($true) {
        if (Test-UiConsoleLayoutChanged) {
            return [PSCustomObject]@{ Resized = $true; Text = $value; Cancelled = $false }
        }
        if (-not [Console]::KeyAvailable) {
            Start-Sleep -Milliseconds 50
            continue
        }

        $key = [Console]::ReadKey($true)
        if ($key.Key -eq "Enter") {
            return [PSCustomObject]@{ Resized = $false; Text = $value; Cancelled = $false }
        }
        elseif ($key.Key -eq "Escape") {
            return [PSCustomObject]@{ Resized = $false; Text = ""; Cancelled = $true }
        }
        elseif ($key.Key -eq "Backspace") {
            if ($value.Length -gt 0) {
                $value = $value.Substring(0, $value.Length - 1)
                [Console]::Write("`b `b")
            }
        }
        elseif (-not [char]::IsControl($key.KeyChar)) {
            $value += [string]$key.KeyChar
            [Console]::Write($key.KeyChar)
        }
    }
}

function Update-ConsoleSize {
    try {
        [Console]::CursorVisible = $false
        try { [Console]::CursorSize = 1 } catch { }
        try { [Console]::SetCursorPosition(0, 0) } catch { }
        
        # Не увеличиваем окно под все цели: таблица использует прокручиваемую видимую область.
        $h = 30
        try { $h = [Console]::WindowHeight } catch { }
        if ($h -lt 8) { $h = 8 }
        $maxHeight = [Console]::LargestWindowHeight
        if ($h -gt $maxHeight) { $h = $maxHeight }
        
        $script:Truncated = $false
        try {
            $layout = Get-UiLayout -TargetCount $(if ($script:Targets) { $script:Targets.Count } else { 0 })
            if ($layout.MaxScroll -gt 0) { $script:Truncated = $true }
        } catch { }

        $w = if ($script:DesiredConsoleWidth) {
            [int]$script:DesiredConsoleWidth
        } else {
            135
        }

        $maxWidth = [Console]::LargestWindowWidth
        if ($w -gt $maxWidth) { $w = $maxWidth }

        try {
            $currentWidth = [Console]::WindowWidth
            if ($w -lt $currentWidth) {
                $w = [Math]::Max($currentWidth, 90)
            }
        } catch {}

        try {
            if ($script:CurrentWindowHeight -le 0 -or $script:CurrentWindowWidth -le 0) {
                [Console]::BufferWidth = $w
                [Console]::WindowWidth = $w
                [Console]::WindowHeight = $h
                [Console]::BufferWidth = $w
                [Console]::BufferHeight = $h
                $script:CurrentWindowWidth = $w
                $script:CurrentWindowHeight = $h
            }
            else {
                $cw = [Console]::WindowWidth
                $ch = [Console]::WindowHeight
                
                if ([Console]::BufferWidth -lt $cw) { [Console]::BufferWidth = $cw }
                if ([Console]::BufferHeight -lt $ch) { [Console]::BufferHeight = $ch }
                
                $script:CurrentWindowWidth = $cw
                $script:CurrentWindowHeight = $ch
                
                try { [Console]::SetWindowPosition(0, 0) } catch {}
            }
        } catch {
            Write-DebugLog "Не удалось изменить размер окна: $_"
        }
    } catch {}
}

function Sync-DynamicColPosFromLayout {
    $layout = $script:TableColumnLayout
    if (-not $layout) {
        $ipW = if ($script:IpColumnWidth) { [int]$script:IpColumnWidth } else { 16 }
        $layout = [PSCustomObject]@{ DomWidth=42; IpWidth=$ipW; HttpWidth=6; T12Width=8; T13Width=8; LatWidth=12; VerWidth=18; Offset=0 }
    }
    $script:DynamicColPos = @{
        Num = [int]$layout.NumX; Dom = [int]$layout.DomX; IP = [int]$layout.IpX; HTTP = [int]$layout.HttpX; 
        T12 = [int]$layout.T12X; T13 = [int]$layout.T13X; Lat = [int]$layout.LatX; Ver = [int]$layout.VerX
    }
}
function Get-ResponsiveTableColumns {
    param([int]$WindowWidth = 0, [int]$IpWidth = 16)
    if ($WindowWidth -le 0) { try { $WindowWidth = [Console]::WindowWidth } catch { $WindowWidth = 122 } }
    
    # === Увеличена ширина ИТОГ ($verW=20), уменьшены остальные для баланса ===
    $numW=4; $httpW=5; $t12W=7; $t13W=10; $latW=10; $verW=20
    $ipMin=10; $ipMax=[Math]::Max($ipMin,[Math]::Min(24,[Math]::Max($IpWidth,16)))
    $domMin=14
    
    $fixed=$numW+$httpW+$t12W+$t13W+$latW+$verW+14
    $available=[Math]::Max(0,$WindowWidth-2-$fixed)
    $ipW=[Math]::Min($ipMax,[Math]::Max($ipMin,[int][Math]::Floor($available*0.28)))
    $domW=[Math]::Max($domMin,$available-$ipW)
    
    if (($domW+$ipW) -gt $available) { $domW=[Math]::Max(6,$available-$ipW) }
    if ($available -lt ($domMin+$ipMin)) {
        $verW=16; $latW=8; $t12W=6; $t13W=9; $httpW=4
        $fixed=$numW+$httpW+$t12W+$t13W+$latW+$verW+14
        $available=[Math]::Max(0,$WindowWidth-2-$fixed)
        $ipW=[Math]::Max(6,[int][Math]::Floor($available*0.35))
        $domW=[Math]::Max(4,$available-$ipW)
    }
    
    $numX=1
    $domX=6
    $ipX=$domX+$domW+2
    $httpX=$ipX+$ipW+2
    $t12X=$httpX+$httpW+2
    $t13X=$t12X+$t12W+2
    $latX=$t13X+$t13W+2
    $verX=$latX+$latW+2
    
    return [PSCustomObject]@{
        NumX=$numX; DomX=$domX; IpX=$ipX; HttpX=$httpX; T12X=$t12X; T13X=$t13X; LatX=$latX; VerX=$verX
        DomWidth=$domW; IpWidth=$ipW; HttpWidth=$httpW; T12Width=$t12W; T13Width=$t13W; LatWidth=$latW; VerWidth=$verW
        Offset=0; ContentWidth=($verX+$verW); WindowWidth=$WindowWidth
    }
}

function Update-UiConsoleSnapshot {
    try {
        $script:UiLayoutWidth = [Console]::WindowWidth
        $script:UiLayoutHeight = [Console]::WindowHeight
    } catch {}

    $script:UiHeaderLayoutCache = $null
    $script:UiHeaderLayoutCacheKey = ''

    $script:UiLayoutCache = $null
    $script:UiLayoutCacheKey = ''
}

function Update-UiLatBarCache {
    try {
        if ($script:Config) {
            if ($null -eq $script:Config.UiShowLatBars) {
                $script:UiShowLatBarsCache = $true
            } else {
                $script:UiShowLatBarsCache = [bool]$script:Config.UiShowLatBars
            }

            if ($script:Config.GraphCharset) {
                $script:UiGraphCharsetCache = [string]$script:Config.GraphCharset
            } else {
                $script:UiGraphCharsetCache = 'Blocks'
            }

            return
        }
    } catch { }

    $script:UiShowLatBarsCache = $true
    $script:UiGraphCharsetCache = 'Blocks'
}

function Test-UiConsoleLayoutChanged {
    try {
        if ($null -eq $script:UiLayoutWidth) { return $false }
        return ([Console]::WindowWidth -ne $script:UiLayoutWidth -or
                [Console]::WindowHeight -ne $script:UiLayoutHeight)
    } catch { return $false }
}

function Get-UiResizeDebounceMs {
    if ($CONST.UiScan -and $null -ne $CONST.UiScan.ResizeDebounceMs) {
        return [int]$CONST.UiScan.ResizeDebounceMs
    }
    # При перетаскивании границы окна консольные оболочки сообщают множество промежуточных размеров.
    # Ждём, пока итоговый размер стабилизируется, и только после этого один раз перерисовываем экран.
    return 600
}

# Возвращает $true, когда после изменения размер оставался стабильным в течение ResizeDebounceMs.
function Test-UiConsoleResizeSettled {
    try {
        $cw = [Console]::WindowWidth
        $ch = [Console]::WindowHeight
        if ($null -eq $script:UiLayoutWidth -or $null -eq $script:UiLayoutHeight) {
            Update-UiConsoleSnapshot
            $script:ResizePendingSince = $null
            return $false
        }
        $changed = ($cw -ne $script:UiLayoutWidth -or $ch -ne $script:UiLayoutHeight)
        if ($changed) { $script:UiResizeSuspended = $true }
        if ($script:UiResizeSuspended -or $null -ne $script:ResizePendingSince) {
            Hide-StatusBarWhileResizing
        }
        if (-not $changed) {
            if ($null -eq $script:ResizePendingSince) { return $false }
            # Размер снова совпал со снимком во время задержки — всё равно ждём завершения изменения.
        }
        $now = [Environment]::TickCount64
        $debounce = Get-UiResizeDebounceMs
        if ($null -eq $script:ResizePendingSince -or
            $cw -ne $script:ResizePendingW -or $ch -ne $script:ResizePendingH) {
            $script:ResizePendingSince = $now
            $script:ResizePendingW = $cw
            $script:ResizePendingH = $ch
            return $false
        }
        if (($now - $script:ResizePendingSince) -lt $debounce) { return $false }
        if ($cw -eq $script:UiLayoutWidth -and $ch -eq $script:UiLayoutHeight) {
            # Сюда попадаем только если ресайз реально наблюдался (иначе ранний
            # return $false выше). Бар был погашен — его нужно вернуть.
            $script:ResizePendingSince = $null
            $script:UiResizeSuspended = $false
            return $true
        }
        return $true
    } catch { return $false }
}

# Во время скана сравниваем с локальным снимком и порогом >1 колонка/строка — иначе дребезг
# WindowWidth/Height даёт ложные «ресайзы» и полный Show-MainInterface на каждом тике статус-бара.
function Test-ScanPhaseConsoleLayoutChanged {
    try {
        if ($null -ne $script:ScanLayoutSnapW -and $null -ne $script:ScanLayoutSnapH) {
            $cw = [Console]::WindowWidth
            $ch = [Console]::WindowHeight
            $dw = [Math]::Abs($cw - $script:ScanLayoutSnapW)
            $dh = [Math]::Abs($ch - $script:ScanLayoutSnapH)
			# Допуск ±1 вреден: фон протягивается при ЛЮБОМ изменении ширины.
			# От шторма перерисовок защищает debounce.
			return (Test-UiConsoleResizeSettled)
        }
        return (Test-UiConsoleResizeSettled)
    } catch { return $false }
}

function Invoke-FullUiRedrawIfConsoleResized {
    param([switch]$Force)
    if (-not $Force) {
        if (-not (Test-UiConsoleResizeSettled)) { return $false }
    } else {
        if (-not (Test-UiConsoleLayoutChanged)) { return $false }
    }
    Write-DebugLog "Изменён размер консоли — единая перерисовка UI после debounce (Force=$Force)" "INFO"
    $script:ResizePendingSince = $null
    $script:UiResizeSuspended = $false
    Restore-MainUiConsole
    Update-ConsoleSize
    $null = Clamp-TableScroll
    $scanRows = $null
    if ($script:LastScanResults -and $script:Targets -and $script:LastScanResults.Count -eq $script:Targets.Count) {
        $scanRows = $script:LastScanResults
    }
    if ($scanRows) { Update-LatBarScale -Results $scanRows }
    Show-MainInterface $script:NetInfo $script:Targets $scanRows $true
    Sync-DynamicColPosFromLayout
    Clear-StatusBlock
    Draw-StatusBar
    Update-UiConsoleSnapshot
    return $true
}

function Invoke-ScanRedrawIfConsoleResized {
    param(
        [object[]]$LiveResults,
        [array]$Targets,
        [string]$StatusBarMessage = $null,
        [double]$Progress = -1
    )
    $resized = Test-ScanPhaseConsoleLayoutChanged
    if ($resized) {
        Write-DebugLog "Ресайз во время скана — единая перерисовка после debounce" "INFO"
        $script:ResizePendingSince = $null
        $script:UiResizeSuspended = $false
        Update-ConsoleSize
        $null = Clamp-TableScroll -TargetCount $(if ($Targets) { $Targets.Count } else { 0 })
        if ($LiveResults) { Update-LatBarScale -Results $LiveResults }
        Show-MainInterface $script:NetInfo $Targets $LiveResults $true
        Sync-DynamicColPosFromLayout
        Clear-StatusBlock
        try {
            $script:ScanLayoutSnapW = [Console]::WindowWidth
            $script:ScanLayoutSnapH = [Console]::WindowHeight
        } catch {}
        Update-UiConsoleSnapshot
    }
    if ($script:UiResizeSuspended) { return }
    if ($null -ne $Progress -and $Progress -ge 0) {
        $msg = if ($StatusBarMessage) { $StatusBarMessage } else { "[ СКАН ] " }
        Draw-StatusBar -Message $msg -Fg "Black" -Bg "Green" -Progress $Progress
        # Update-UiConsoleSnapshot здесь обновлял снимок до новой ширины,
        # и ресайз больше никогда не детектировался. Снимок обновляет
        # Show-MainInterface / Invoke-FullUiRedrawIfConsoleResized.
    }
    elseif ($resized) {
        if ($StatusBarMessage) {
            Draw-StatusBar -Message $StatusBarMessage -Fg "Black" -Bg "Green"
        } else {
            Draw-StatusBar
        }
        Update-UiConsoleSnapshot
    }
}

function Test-ConsoleClickOnRow {
    param($Click, [int]$Row, [int]$StartX = 0, [int]$Length = 0)
    if ($null -eq $Click -or $Row -lt 0) { return $false }
    if ([int]$Click.Y -ne $Row -or [int]$Click.X -lt $StartX) { return $false }
    if ($Length -gt 0 -and [int]$Click.X -ge ($StartX + $Length)) { return $false }
    return $true
}

function Convert-MainMouseClickToKey {
    param([int]$X, [int]$Y)
    $count = if ($script:Targets) { $script:Targets.Count } else { 0 }
    $navRow = Get-ControlsRow -count $count
    if ($Y -eq $navRow) {
        $geom = Get-StatusBarGeometry
        $navLine = $geom.NavLine
        $idx = $X - $geom.BarX
        if ($idx -ge 0 -and $idx -lt $navLine.Length) {
            $actions = @(
                @{ Token = 'СКАН'; Key = 'Enter' }, @{ Token = '[S] НАСТР.'; Key = 'S' },
                @{ Token = '[P] ПРОКСИ'; Key = 'P' }, @{ Token = '[D] DNS'; Key = 'D' },
                @{ Token = '[G] ПУТЬ'; Key = 'G' }, @{ Token = '[E] ТЕСТЫ'; Key = 'E' },
                @{ Token = '[U] ОБН.'; Key = 'U' }, @{ Token = '[R] ОТЧЁТ'; Key = 'R' },
                @{ Token = '[H] СПРАВКА'; Key = 'H' }, @{ Token = '[Q] ВЫХОД'; Key = 'Q' }
            )
            foreach ($action in $actions) {
                $start = $navLine.IndexOf([string]$action.Token, [StringComparison]::Ordinal)
                if ($start -ge 0 -and $idx -ge $start -and $idx -lt ($start + $action.Token.Length)) { return [string]$action.Key }
            }
        }
    }
    # Click on a table row selects it and opens its host details/status action (Enter scan remains separate).
    $layout = Clamp-TableScroll -TargetCount $count
    $bodyStart = [int]$layout.TableBodyStart
    $bodyEnd = $bodyStart + [int]$layout.VisibleRows - 1
    if ($Y -ge $bodyStart -and $Y -le $bodyEnd) {
        $targetIndex = [int]$script:TableScrollOffset + ($Y - $bodyStart)
        if ($targetIndex -ge 0 -and $targetIndex -lt $count) {
            $script:SelectedTargetIndex = $targetIndex
            return 'TABLECLICK'
        }
    }
    return $null
}

function Read-MainLoopKey {
    $pollMs = 20
    while ($true) {
        if ($null -ne $script:PendingMainKey) {
            $pk = $script:PendingMainKey
            $script:PendingMainKey = $null
            return $pk
        }
        if ($script:UiCursorHidden -ne $true) {
            [Console]::CursorVisible = $false
            $script:UiCursorHidden = $true
        }
        try { [Console]::CursorSize = 1 } catch { }
        if (Test-UiConsoleResizeSettled) {
            $null = Invoke-FullUiRedrawIfConsoleResized
        }
        elseif (Test-UiConsoleLayoutChanged) {
            $null = Test-UiConsoleResizeSettled
        }
        $scrolled = Poll-TableMouseWheel -Results (Get-MainTableResults)
        if ($scrolled) { continue }
        $mouseClick = Read-ConsoleMouseClick
        if ($null -ne $mouseClick) {
            $mouseKey = Convert-MainMouseClickToKey -X $mouseClick.X -Y $mouseClick.Y
            if ($null -ne $mouseKey) { return $mouseKey }
        }
        if ([Console]::KeyAvailable) {
            return [Console]::ReadKey($true).Key
        }
        if ($script:ExtrasPending -and $script:ScanPhase -eq "Idle") {
            if (Update-ExtrasFromCompletedAsync) { continue }
        }
        $nowNet = [Environment]::TickCount64
        if ($null -eq $script:_netInfoPollMs) { $script:_netInfoPollMs = $nowNet }
        if (($nowNet - $script:_netInfoPollMs) -ge 1000) {
            $script:_netInfoPollMs = $nowNet
            Update-NetInfoFromCompletedJob
        }
        $null = Update-DynamicHeaderStatus
        try { Update-YoutubeDiagnosticHeader } catch {}
        Start-Sleep -Milliseconds $pollMs
    }
}

function Get-ControlsRow {
    param([int]$count)
    try {
        $layout = Get-UiLayout -TargetCount $count
        return [int]$layout.NavRow
    } catch {
        return 10 + 3 + $count + 2
    }
}

function Get-FeedbackRow {
    param([int]$count)
    try {
        $layout = Get-UiLayout -TargetCount $count
        return [int]$layout.FeedbackRow
    } catch {
        return (Get-ControlsRow -count $count) + 1
    }
}
function Write-StatusLine {
    param(
        [int]$Row,
        [string]$Message,
        [string]$Fg = "White",
        [string]$Bg = "Black",
        [int]$X = 2
    )
    if ($script:UiResizeSuspended) { return }
    if ($Row -lt 0 -or $Row -ge [Console]::BufferHeight) { return }

    $width = [Console]::WindowWidth
    $text = [string]$Message

    if ($script:Targets) {
        $geom = Get-StatusBarGeometry -Width $width
        $barX = $geom.BarX
        $barWidth = $geom.BarWidth

        if ([string]::IsNullOrWhiteSpace($text)) {
            Write-ConsoleText $barX $Row (" " * $barWidth) "Black" "Black"
            Reset-StatusBarCache
            return
        }

        if ($text.Length -gt ($barWidth - 2)) {
            $text = $text.Substring(0, [Math]::Max(0, $barWidth - 5)) + "..."
        }
        $line = Format-CellCenter $text $barWidth
        $statusKey = "manual|$Row|$barX|$Fg|$Bg|$line"
		if ($script:StatusFeedbackCacheKey -ne $statusKey) {
			Write-ConsoleText $barX $Row $line $Fg $Bg
			$script:StatusFeedbackCacheKey = $statusKey
		}
        return
    }

    Write-ConsoleText 0 $Row (" " * $width) "Black" "Black"
    $maxTextWidth = [Math]::Max(0, $width - $X)
    if ($maxTextWidth -le 0) { return }
    if ($text.Length -gt $maxTextWidth) { $text = $text.Substring(0, [Math]::Max(0, $maxTextWidth - 3)) + "..." }
    Write-ConsoleText $X $Row ($text.PadRight($maxTextWidth)) $Fg $Bg
    Reset-StatusBarCache
}

function Read-StatusBarNumberInput {
    param(
        [int]$Row,
        [string]$Prompt
    )

    $inputText = ""
    $currentRow = $Row
    while ($true) {
        if (Test-UiConsoleResizeSettled) {
            $null = Invoke-FullUiRedrawIfConsoleResized
            $currentRow = Get-FeedbackRow -count $script:Targets.Count
        }
        elseif (Test-UiConsoleLayoutChanged) {
            $null = Test-UiConsoleResizeSettled
        }

        Write-StatusLine -Row $currentRow -Message ($Prompt + $inputText) -Fg "Black" -Bg "Green"
        [Console]::CursorVisible = $false

        if (-not [Console]::KeyAvailable) {
            Start-Sleep -Milliseconds 50
            continue
        }

        $key = [Console]::ReadKey($true)
        if ($key.Key -in @("Enter", "Escape")) {
            if ($key.Key -eq "Escape") { return "" }
            return $inputText
        }
        elseif ($key.Key -eq "Backspace") {
            if ($inputText.Length -gt 0) {
                $inputText = $inputText.Substring(0, $inputText.Length - 1)
            }
        }
        elseif ($key.KeyChar -ge '0' -and $key.KeyChar -le '9') {
            $inputText += [string]$key.KeyChar
        }
    }
}

function Reset-StatusBarCache {
    $script:StatusFeedbackCacheKey = $null
    $script:StatusControlsCacheKey = $null
    $script:StatusBarLayoutW = $null
}

function Restore-MainUiConsole {
    # После полноэкранных меню буфер может быть прокручен. Сбрасываем видимую область, не
    # уменьшая принудительно BufferHeight (это обрезало таблицу и ExtraStrip, а также ломало полосы).
    # Не обнуляем CurrentWindowWidth/Height: это повторно запустило бы изменение размера окна через Update-ConsoleSize.
    try {
        try {
            $raw = $Host.UI.RawUI
            $raw.WindowPosition = New-Object System.Management.Automation.Host.Coordinates 0, 0
            $raw.CursorPosition = New-Object System.Management.Automation.Host.Coordinates 0, 0
        } catch {
            try { [Console]::SetCursorPosition(0, 0) } catch { }
        }
        try {
            $script:CurrentWindowWidth = [Console]::WindowWidth
            $script:CurrentWindowHeight = [Console]::WindowHeight
        } catch { }
    } catch {
        Write-DebugLog "Restore-MainUiConsole: $_" "WARN"
    }
    Reset-StatusBarCache
    $script:StatusBarLayoutW = $null
    $script:ResizePendingSince = $null
    $script:UiResizeSuspended = $false
    $script:UiCursorHidden = $false
}

function Clear-StatusBlock {
    if (-not $script:Targets) { return }
    $width = [Console]::WindowWidth
    $feedbackRow = Get-FeedbackRow -count $script:Targets.Count
    $controlsRow = Get-ControlsRow -count $script:Targets.Count
    Write-ConsoleText 0 $feedbackRow (" " * $width) "Black" "Black"
    Write-ConsoleText 0 $controlsRow (" " * $width) "Black" "Black"
    Reset-StatusBarCache
}

function Get-IdleStatusMessage {
    if ($script:ExtrasPending) {
        return [PSCustomObject]@{ Text = "ДИАГНОСТИКА YOUTUBE: CDN / DNS / TCP-TLS / RANGE / СКОРОСТЬ"; Fg = "Black"; Bg = "Cyan" }
    }
    if (-not $script:HasCompletedScan -or -not $script:LastScanResults -or $script:LastScanResults.Count -lt 1) {
        return [PSCustomObject]@{ Text = "СОСТОЯНИЕ: ГОТОВО"; Fg = "Black"; Bg = "Green" }
    }
    $available = 0; $ipBlock = 0; $timeout = 0; $unknown = 0; $aborted = 0; $tlsUncertain = 0; $rows = 0
    foreach ($r in $script:LastScanResults) {
        if (-not $r) { continue }
        $rows++
        switch ([string]$r.Verdict) {
            "ДОСТУПЕН"              { $available++; break }
            "СБОЙ DNS"              { $tlsUncertain++; break }
            "СБРОС СЕТИ (RST)"      { $tlsUncertain++; break }
            "СБРОС СЕТИ"            { $tlsUncertain++; break }
            "ТАЙМ-АУТ СЕТИ"         { $tlsUncertain++; break }
            "СБРОС TLS"             { $tlsUncertain++; break }
            "СБРОС TLS (RST_CH)"    { $tlsUncertain++; break }
            "ЧАСТИЧНЫЙ TLS"         { $tlsUncertain++; break }
            "ОШИБКА TLS"            { $tlsUncertain++; break }
            "ОПОВЕЩЕНИЕ TLS"        { $tlsUncertain++; break }
            "СБОЙ СЕТИ"             { $ipBlock++; break }
            "ТАЙМ-АУТ"              { $timeout++; break }
            "НЕИЗВЕСТНО"            { $unknown++; break }
            "ПРЕРВАН"               { $aborted++; break }
        }
    }
    if ($rows -lt 1) { return [PSCustomObject]@{ Text = "СОСТОЯНИЕ: ГОТОВО"; Fg = "Black"; Bg = "Green" } }
    if ($aborted -eq $rows) { return [PSCustomObject]@{ Text = "СКАНИРОВАНИЕ ПРЕРВАНО"; Fg = "Black"; Bg = "Yellow" } }
    if ($available -eq $rows) { return [PSCustomObject]@{ Text = "ИТОГ: ОШИБОК НЕТ | ДОСТУПНО УЗЛОВ: $available"; Fg = "Black"; Bg = "Green" } }
    $parts = @()
    if ($ipBlock -gt 0)      { $parts += "$ipBlock СБОЙ СЕТИ" }
    if ($tlsUncertain -gt 0) { $parts += "$tlsUncertain СБОЙ/БЛОК" }
    if ($timeout -gt 0)      { $parts += "$timeout ТАЙМ-АУТ" }
    if ($unknown -gt 0)      { $parts += "$unknown НЕИЗВЕСТНО" }
    if ($aborted -gt 0)      { $parts += "$aborted ПРЕРВАНО" }
    if ($parts.Count -eq 0) { return [PSCustomObject]@{ Text = "СОСТОЯНИЕ: ГОТОВО"; Fg = "Black"; Bg = "Green" } }
    return [PSCustomObject]@{ Text = "ИТОГ СКАНА: ЕСТЬ АНОМАЛИИ | " + ($parts -join " | "); Fg = "Black"; Bg = "Yellow" }
}

function Clear-StatusConsoleRow {
    param([int]$Row, [int]$Width = 0)
    try {
        if ($Width -le 0) { $Width = [Console]::WindowWidth }
        # Write-ConsoleText намеренно не использует последний столбец терминала, чтобы избежать переноса строки.
        # RawUI может безопасно очистить эту ячейку без переноса строки и прокрутки.
        $raw = $Host.UI.RawUI
        $wp = $raw.WindowPosition
        $left = [int]$wp.X
        $top = [int]$wp.Y + $Row
        $right = $left + [Math]::Max(0, $Width - 1)
        $cell = New-Object System.Management.Automation.Host.BufferCell (
            [char]' ', [ConsoleColor]::Black, [ConsoleColor]::Black,
            [System.Management.Automation.Host.BufferCellType]::Complete
        )
        $rect = New-Object System.Management.Automation.Host.Rectangle ($left, $top, $right, $top)
        $raw.SetBufferContents($rect, $cell)
    } catch {
        # Резервный способ очищает все столбцы, кроме защищённого последнего.
        try { Write-ConsoleText 0 $Row (" " * [Math]::Max(0, $Width - 1)) 'Black' 'Black' } catch { }
    }
}

function Hide-StatusBarWhileResizing {
    # Пока размер меняется, держим строки статуса полностью чёрными.
    # Хост протягивает фон последнего значимого символа на новую ширину —
    # если цвета нет, протягивать нечего.
    try {
        $wh = [Console]::WindowHeight
        $ww = [Console]::WindowWidth
        if ($wh -lt 3 -or $ww -lt 2) { return }
        Clear-StatusConsoleRow -Row ($wh - 2) -Width $ww
        Clear-StatusConsoleRow -Row ($wh - 1) -Width $ww
        # Строки, где бар был до изменения высоты
        if ($script:UiLayoutHeight) {
            $oh = [int]$script:UiLayoutHeight
            if ($oh -ge 3 -and $oh -ne $wh) {
                Clear-StatusConsoleRow -Row ($oh - 2) -Width $ww
                Clear-StatusConsoleRow -Row ($oh - 1) -Width $ww
            }
        }
        Reset-StatusBarCache
    } catch {}
}

function Get-StatusBarGeometry {
    param([int]$Width = 0)
    if ($Width -le 0) {
        try { $Width = [Console]::WindowWidth } catch { $Width = 122 }
    }
    $key = [string]$Width
    if ($script:StatusBarGeomCacheKey -eq $key -and $script:StatusBarGeomCache) {
        return $script:StatusBarGeomCache
    }
    $navText = ([string]$CONST.NavStr) -replace '^\[ГОТОВО\]\s*', ''
    $navLine = " $navText "
    if ($navLine.Length -gt $Width) {
        $navLine = $navLine.Substring(0, [Math]::Max(0, $Width - 3)) + '...'
    }
    $geom = [PSCustomObject]@{
        Width    = $Width
        NavLine  = $navLine
        BarX     = [Math]::Max(0, [Math]::Floor(($Width - $navLine.Length) / 2))
        BarWidth = $navLine.Length
    }
    $script:StatusBarGeomCache = $geom
    $script:StatusBarGeomCacheKey = $key
    return $geom
}

function Draw-StatusBar {
    param(
        [string]$Message = $null,
        [string]$Fg = "Black",
        [string]$Bg = "Green",
        [double]$Progress = -1
    )
    if ($script:UiResizeSuspended -or -not $script:Targets) { return }
    [Console]::CursorVisible = $false
    $feedbackRow = Get-FeedbackRow -count $script:Targets.Count
    $controlsRow = Get-ControlsRow -count $script:Targets.Count
    $width = [Console]::WindowWidth

    # При изменении ширины окна очищаем всю строку — это убирает остатки зелёной полосы после изменения размера.
    if ($null -eq $script:StatusBarLayoutW -or $script:StatusBarLayoutW -ne $width) {
        Clear-StatusConsoleRow -Row $feedbackRow -Width $width
        Clear-StatusConsoleRow -Row $controlsRow -Width $width
        Reset-StatusBarCache
        $script:StatusBarLayoutW = $width
    }

    $geom = Get-StatusBarGeometry -Width $width
    $navLine = $geom.NavLine
    $navX = $geom.BarX
    $statusWidth = $geom.BarWidth

    $idleStatus = $null
    if ($Message) {
        $text = $Message
        # Сохраняем цвета Fg/Bg, заданные вызывающим кодом (прогресс сканирования, разовая подсказка, ошибки), и не принудительно включаем зелёный.
    } else {
        $idleStatus = Get-IdleStatusMessage
        $text = $idleStatus.Text
        $Fg = $idleStatus.Fg
        $Bg = $idleStatus.Bg
    }

    # Полоска прогресса 0..1 в правой части строки (во время скана)
    $tail = ""
    if ($null -ne $Progress -and $Progress -ge 0) {
        $p = [double]$Progress
        if ($p -gt 1) { $p = 1 }
        if ($p -lt 0) { $p = 0 }
        $barW = [Math]::Min(18, [Math]::Max(8, $width / 8))
        $filled = [int][Math]::Floor($p * $barW + 0.001)
        if ($filled -gt $barW) { $filled = $barW }
        $tail = " [" + ("=" * $filled) + ("-" * ($barW - $filled)) + "] " + ([int]($p * 100)).ToString() + "%"
        $reserve = $tail.Length + 2
        $maxMsg = [Math]::Max(12, $statusWidth - 2 - $reserve)
        if ($text.Length -gt $maxMsg) { $text = $text.Substring(0, $maxMsg - 3) + "..." }
    }
    else {
        if ($text.Length -gt ($statusWidth - 2)) { $text = $text.Substring(0, [Math]::Max(0, $statusWidth - 5)) + "..." }
    }

    if ($text -or $tail) {
        $line = " $text$tail "
        if ($line.Length -gt $statusWidth) { $line = $line.Substring(0, $statusWidth) }
        $line = Format-CellCenter $line.Trim() $statusWidth
        $feedbackKey = "$feedbackRow|$navX|$Fg|$Bg|$line"
        if ($script:StatusFeedbackCacheKey -ne $feedbackKey) {
            Write-ConsoleText $navX $feedbackRow $line $Fg $Bg
            $script:StatusFeedbackCacheKey = $feedbackKey
        }
    }

    $controlsKey = "$controlsRow|$navX|Black|Green|$navLine"
    if ($script:StatusControlsCacheKey -ne $controlsKey) {
        Write-ConsoleText $navX $controlsRow $navLine "Black" "Green"
        $script:StatusControlsCacheKey = $controlsKey
    }
}

function Get-UiProxyStatusSignature {
    $proxy = $global:ProxyConfig
    if (-not $proxy) { return 'proxy:none' }
    return ('{0}|{1}|{2}|{3}' -f [bool]$proxy.Enabled, [string]$proxy.Type, [string]$proxy.Host, [int]$proxy.Port)
}

function Get-UiVpnStatusSignature {
    param($VpnUi)
    if (-not $VpnUi) { return 'vpn:unknown' }
    return ('{0}|{1}' -f [string]$VpnUi.State, [string]$VpnUi.Name)
}

function Draw-UiProxyVpnStatus {
    param($Header = $null, $VpnUi = $null)
    if ($script:UiResizeSuspended) { return $null }
    if (-not $Header) { $Header = Get-UiHeaderLayout -WindowWidth ([Console]::WindowWidth) }
    if (-not $VpnUi) { $VpnUi = Get-VpnUiStatus }

    $statusX0 = [int]$Header.StatusX
    $rightW = [int]$Header.StatusWidth
    if ($rightW -le 0) { return $VpnUi }

    $proxyEnabled = [bool]($global:ProxyConfig -and $global:ProxyConfig.Enabled)
    $proxyCore = if ($proxyEnabled) { '> ПРОКСИ: [ ВКЛ ]' } else { '> ПРОКСИ: [ ВЫКЛ ]' }
    $proxyDetails = ''
    if ($proxyEnabled) {
        $proxyDetails = (' {0} {1}:{2}' -f [string]$global:ProxyConfig.Type, [string]$global:ProxyConfig.Host, [string]$global:ProxyConfig.Port)
    }
    $proxyStatus = $proxyCore + $proxyDetails

    $vpnCore = switch ([string]$VpnUi.State) {
        'ACTIVE' { '> VPN: [ ВКЛ ]' }
        'OFF' { '> VPN: [ ВЫКЛ ]' }
        default { '> VPN: [ НЕИЗВЕСТНО ]' }
    }
    $vpnDetails = if (($VpnUi.State -eq 'ACTIVE') -and $VpnUi.Name) { ' ' + [string]$VpnUi.Name } else { '' }
    $gap = 2
    $statusRow = 7

    # Сначала очищаем всю область статуса, иначе при сокращении или смене адаптера останется видимый хвост старой строки.
    Write-ConsoleText $statusX0 $statusRow (' ' * $rightW) 'White' 'Black'
    $minPairWidth = $proxyCore.Length + $gap + $vpnCore.Length

    if ($rightW -ge $minPairWidth) {
        $proxyLimit = [Math]::Min($proxyStatus.Length, $rightW - $gap - $vpnCore.Length)
        $proxyShown = $proxyCore
        $proxyDetailRoom = [Math]::Max(0, $proxyLimit - $proxyCore.Length)
        if ($proxyDetailRoom -gt 0 -and $proxyDetails.Length -gt 0) {
            $proxyDetailShown = $proxyDetails
            if ($proxyDetailShown.Length -gt $proxyDetailRoom) {
                if ($proxyDetailRoom -gt 1) { $proxyDetailShown = $proxyDetailShown.Substring(0, $proxyDetailRoom - 1) + '>' }
                else { $proxyDetailShown = '>' }
            }
            $proxyShown += $proxyDetailShown
        }

        $vpnRoom = [Math]::Max(0, $rightW - $proxyShown.Length - $gap)
        $vpnShown = $vpnCore
        $vpnDetailRoom = [Math]::Max(0, $vpnRoom - $vpnCore.Length)
        if ($vpnDetailRoom -gt 0 -and $vpnDetails.Length -gt 0) {
            $vpnDetailShown = $vpnDetails
            if ($vpnDetailShown.Length -gt $vpnDetailRoom) {
                if ($vpnDetailRoom -gt 1) { $vpnDetailShown = $vpnDetailShown.Substring(0, $vpnDetailRoom - 1) + '>' }
                else { $vpnDetailShown = '>' }
            }
            $vpnShown += $vpnDetailShown
        }

        Write-ConsoleText $statusX0 $statusRow $proxyShown 'DarkYellow'
        $vpnX = $statusX0 + $proxyShown.Length + $gap
        $vpnColor = if ($VpnUi.State -eq 'ACTIVE') { 'Green' } elseif ($VpnUi.State -eq 'OFF') { 'DarkGray' } else { 'Yellow' }
        if ($vpnX -lt ([Console]::WindowWidth - 1)) { Write-ConsoleText $vpnX $statusRow $vpnShown $vpnColor }
    }
    else {
        # Для узкого терминала используем резервное расположение: оба состояния остаются рядом и читаемыми.
        $proxyCompact = if ($proxyEnabled) { 'ПР:ВКЛ' } else { 'ПР:ВЫКЛ' }
        $vpnCompact = switch ([string]$VpnUi.State) {
            'ACTIVE' { 'VPN:ВКЛ' }
            'OFF' { 'VPN:ВЫКЛ' }
            default { 'VPN:?' }
        }
        $compactGap = 1
        if (($proxyCompact.Length + $compactGap + $vpnCompact.Length) -gt $rightW) {
            $proxyCompact = if ($proxyEnabled) { 'P:ON' } else { 'P:OFF' }
            $vpnCompact = switch ([string]$VpnUi.State) {
                'ACTIVE' { 'V:ON' }
                'OFF' { 'V:OFF' }
                default { 'V:?' }
            }
        }
        if (($proxyCompact.Length + $compactGap + $vpnCompact.Length) -gt $rightW) {
            $pBit = if ($proxyEnabled) { '1' } else { '0' }
            $vBit = if ($VpnUi.State -eq 'ACTIVE') { '1' } elseif ($VpnUi.State -eq 'OFF') { '0' } else { '?' }
            $proxyCompact = 'P' + $pBit
            $vpnCompact = 'V' + $vBit
            $compactGap = 0
        }
        $compactPair = $proxyCompact + (' ' * $compactGap) + $vpnCompact
        if ($compactPair.Length -gt $rightW) { $compactPair = $compactPair.Substring(0, $rightW) }
        Write-ConsoleText $statusX0 $statusRow $compactPair 'DarkYellow'
        $vpnColor = if ($VpnUi.State -eq 'ACTIVE') { 'Green' } elseif ($VpnUi.State -eq 'OFF') { 'DarkGray' } else { 'Yellow' }
        $compactVpnX = $statusX0 + $proxyCompact.Length + $compactGap
        if ($compactVpnX -lt ([Console]::WindowWidth - 1)) { Write-ConsoleText $compactVpnX $statusRow $vpnCompact $vpnColor }
    }

    $script:UiCachedVpnStatus = $VpnUi
    $script:UiLastVpnStatusSignature = Get-UiVpnStatusSignature $VpnUi
    $script:UiLastProxyStatusSignature = Get-UiProxyStatusSignature
    return $VpnUi
}



function Update-DynamicHeaderStatus {
    param([switch]$Force)

    if ($script:UiResizeSuspended) { return $false }

    try {
        $now = [Environment]::TickCount64

        $proxySig = Get-UiProxyStatusSignature
        $proxyChanged = ($script:UiLastProxyStatusSignature -ne $proxySig)

        $vpnPollMs = 1000
        $vpnPollDue = [bool]$Force -or
            ($null -eq $script:UiLastVpnPollMs) -or
            (($now - [int64]$script:UiLastVpnPollMs) -ge $vpnPollMs)

        $vpnChanged = $false

        if ($vpnPollDue) {
            $newVpn = Get-VpnUiStatus
            $newVpnSig = Get-UiVpnStatusSignature $newVpn

            # Force НЕ означает, что VPN изменился.
            $vpnChanged = ($script:UiLastVpnStatusSignature -ne $newVpnSig)

            $script:UiCachedVpnStatus = $newVpn
            $script:UiLastVpnPollMs = $now
        }

        # Реальное изменение VPN или прокси.
        if ($proxyChanged -or $vpnChanged) {
            $script:YoutubeDiagNeedsRefresh = $true
            $script:ExtraDiag.YoutubeDelivery = $null
            if ($script:YoutubeDiagProgress) {
                $script:YoutubeDiagProgress.FinalResult = $null
                $script:YoutubeDiagProgress.Done = $true
                $script:YoutubeDiagProgress.Status = 'УСТАРЕЛО'
                $script:YoutubeDiagProgress.Message = 'Сетевой контекст изменился'
            }
            try { Update-YoutubeDiagnosticHeader } catch { }
            $contextKey = Get-GeoProxyCacheKey
            Write-DebugLog "Смена сетевого контекста: $contextKey. Обновляем CDN / ISP / LOC." "INFO"

            $oldJob = Get-Job -Name "NetInfoUpdater" -ErrorAction SilentlyContinue
            if ($oldJob) {
                try { Stop-Job $oldJob -ErrorAction SilentlyContinue } catch {}
                try { Remove-Job $oldJob -Force -ErrorAction SilentlyContinue } catch {}
            }

            $script:NetInfoUpdating = $false

            if ($global:ProxyConfig.Enabled -and
                $global:ProxyConfig.Type -eq "SOCKS5") {

                Write-DebugLog "SOCKS5: синхронное определение CDN / ISP / LOC" "INFO"

                $newNetInfo = Get-NetworkInfo

                if (Test-NetInfoUsable $newNetInfo) {
                    $script:NetInfo = $newNetInfo
                    $null = Set-NetInfoCacheIfUsable $newNetInfo
                    $script:Targets = Get-Targets -NetInfo $newNetInfo
                    Save-Config $script:Config
                }
            }
            else {
                Start-BackgroundNetInfoUpdate
            }
        }

        $netSig = ''
        if ($script:NetInfo) {
            $netSig = '{0}|{1}|{2}|{3}' -f
                [string]$script:NetInfo.DNS,
                [string]$script:NetInfo.CDN,
                [string]$script:NetInfo.ISP,
                [string]$script:NetInfo.LOC
        }

        $netChanged = [bool]$Force -or
            ($script:UiLastNetInfoSignature -ne $netSig)

        if ($netChanged -and $script:NetInfo) {
            Update-NetInfoPanel $script:NetInfo
            $script:UiLastNetInfoSignature = $netSig
        }

        if ($proxyChanged -or $vpnChanged -or [bool]$Force) {
            $header = Get-UiHeaderLayout -WindowWidth ([Console]::WindowWidth)

            $vpnToDraw = if ($script:UiCachedVpnStatus) {
                $script:UiCachedVpnStatus
            } else {
                Get-VpnUiStatus
            }

            $null = Draw-UiProxyVpnStatus -Header $header -VpnUi $vpnToDraw
        }

        return ($proxyChanged -or $vpnChanged -or $netChanged)

    } catch {
        Write-DebugLog "Update-DynamicHeaderStatus: $_" "WARN"
        return $false
    }
}



function Update-NetInfoPanel {
    param($NetInfo)
    if ($null -eq $NetInfo) { return }

    # Частичные обновления используют ту же геометрию, что и полная отрисовка заголовка.
    $header = Get-UiHeaderLayout -WindowWidth ([Console]::WindowWidth)
    $x = [int]$header.StatusX
    $rightW = [int]$header.StatusWidth
    if ($rightW -le 0) { return }
    Write-ConsoleText $x 3 (Format-CellLeft ("> ЛОКАЛЬНЫЙ DNS: " + [string]$NetInfo.DNS) $rightW) 'Cyan'
    Write-ConsoleText $x 4 (Format-CellLeft ("> УЗЕЛ CDN: " + [string]$NetInfo.CDN) $rightW) 'Yellow'
    $isp = [string]$NetInfo.ISP
    $loc = [string]$NetInfo.LOC
    Write-ConsoleText $x 6 (Format-CellLeft ("> ПРОВАЙДЕР / МЕСТО: $isp ($loc)") $rightW) 'Magenta'
}

function Initialize-ScannerEngines {
    $needTls = (-not (Test-TlsScannerReady)) -and (-not $script:TlsScannerLoadFailed)
    if (-not $needTls) { return }

    Draw-StatusBar -Message "[ ДВИЖОК ] Загрузка модулей сканирования..." -Fg "Black" -Bg "Yellow"
    $null = Ensure-TlsScannerLoaded
    Draw-StatusBar
}

function Clear-UiFinalColumn {
    # Write-ConsoleText намеренно не использует последний столбец консоли, чтобы избежать автоматического переноса.
    # Явно очищаем защищённый столбец, чтобы после изменения размера в нём не оставались старые символы.
    try {
        $raw = $Host.UI.RawUI
        $ww = [int][Console]::WindowWidth
        $wh = [int][Console]::WindowHeight
        $wp = $raw.WindowPosition
        $x = [int]$wp.X + $ww - 1
        $y0 = [int]$wp.Y
        $y1 = $y0 + $wh - 1
        if ($x -lt 0 -or $x -ge [int]$raw.BufferSize.Width) { return }
        if ($y1 -ge [int]$raw.BufferSize.Height) { $y1 = [int]$raw.BufferSize.Height - 1 }
        if ($y1 -lt $y0) { return }
        $cell = New-Object System.Management.Automation.Host.BufferCell (
            [char]' ', [ConsoleColor]::Black, [ConsoleColor]::Black,
            [System.Management.Automation.Host.BufferCellType]::Complete
        )
        $rect = New-Object System.Management.Automation.Host.Rectangle ($x, $y0, $x, $y1)
        $raw.SetBufferContents($rect, $cell)
    } catch { }
}

function Show-MainInterface ($NetInfo, $Targets, $Results, $ClearScreen = $true) {
    if ($script:UiResizeSuspended) { return }
    # $Results - массив объектов с результатами сканирования (свойство .IP)
    # ClearScreen=$false: без [Console]::Clear — перерисовка поверх старых ячеек (меньше мигания).
    # Выборочная перерисовка (только одна строка/колонка) пока не вынесена в отдельные API — при изменении
    # данных таблицы без смены числа строк обычно достаточно Show-MainInterface ... $false.
    Write-DebugLog "Show-MainInterface: Targets count=$($Targets.Count), ClearScreen=$ClearScreen"

    [Console]::CursorVisible = $false

    # Исторически в третий параметр ошибочно передавали $true/$NeedClear (bool); у скаляра .Count=1 → ломалась только первая строка таблицы
    if ($null -ne $Results -and $Results -is [bool]) { $Results = $null }

        # --- Динамический расчёт ширины колонки IP ---
    $ipColumnWidth = 16

    # 1. Проверяем текущие результаты (если они есть)
    if ($Results) {
        $maxIpLen = ($Results | ForEach-Object { if ($_.IP) { $_.IP.ToString().Length } else { 0 } } | Measure-Object -Maximum).Maximum
        if ($maxIpLen -gt $ipColumnWidth) { $ipColumnWidth = $maxIpLen + 2 }
    }

    # 2. Проверяем DNS-кэш (чтобы заранее знать про длинные IPv6)
    if ($script:DnsCache) {
        $cacheIpMax = ($script:DnsCache.Values | ForEach-Object { $_.Length } | Measure-Object -Maximum).Maximum
        if ($cacheIpMax -gt $ipColumnWidth) { $ipColumnWidth = $cacheIpMax + 2 }
    }

    if ($ipColumnWidth -gt 45) { $ipColumnWidth = 45 }
    $script:IpColumnWidth = $ipColumnWidth

    # Адаптивная раскладка: протокольные колонки стабильны, свободная ширина
    # распределяется между Domain/IP; header and body share the same coordinates.
    $windowWidth = [Console]::WindowWidth
    $cols = Get-ResponsiveTableColumns -WindowWidth $windowWidth -IpWidth $ipColumnWidth
    $script:TableColumnLayout = $cols
    $domWidth  = [int]$cols.DomWidth
    $ipWidth   = [int]$cols.IpWidth
    $httpWidth = [int]$cols.HttpWidth
    $t12Width  = [int]$cols.T12Width
    $t13Width  = [int]$cols.T13Width
    $latWidth  = [int]$cols.LatWidth
    $verWidth  = [int]$cols.VerWidth
    $offset    = [int]$cols.Offset
    $domStart  = 6 + $offset
    $ipStart   = $domStart + $domWidth + 2
    $httpStart = $ipStart + $ipWidth + 2
    $t12Start  = $httpStart + $httpWidth + 2
    $t13Start  = $t12Start + $t12Width + 2
    $latStart  = $t13Start + $t13Width + 2
    $verStart  = $latStart + $latWidth + 2
    $script:DesiredConsoleWidth = [Math]::Max(122, $verStart + $verWidth + 1)

    Sync-DynamicColPosFromLayout
    Update-ConsoleSize
    if ($ClearScreen) {
        try {
            $raw = $Host.UI.RawUI
            $raw.WindowPosition = New-Object System.Management.Automation.Host.Coordinates 0, 0
        } catch { }
        try { [Console]::SetCursorPosition(0, 0) } catch { }
        [Console]::Clear()
        Clear-UiFinalColumn
        Reset-StatusBarCache
    }

    $header = Get-UiHeaderLayout -WindowWidth ([Console]::WindowWidth)
    $script:UiHeaderHeight = [int]$header.HeaderHeight
    $logoLeft = @($header.LogoLeft)
    $logoRight = @($header.LogoRight)
    for ($li = 0; $li -lt $logoLeft.Count; $li++) {
        Write-ConsoleText $header.LogoX ($li + 1) $logoLeft[$li] 'Green'
        Write-ConsoleText $header.LogoRightX ($li + 1) $logoRight[$li] 'Gray'
    }

    $statusX0 = [int]$header.StatusX
    $rightW = [int]$header.StatusWidth
    $statusY = 1
    if ($rightW -gt 0) {
        if (Test-DebugLogEnabled) {
            $px = $statusX0
            $rem = $rightW
            $prefix = '> СИСТЕМА: '
            $badge = '[DEBUG]'
            if ($rem -gt 0) {
                $pl = [Math]::Min($rem, $prefix.Length)
                $prefPart = if ($pl -eq $prefix.Length) { $prefix } else { $prefix.Substring(0, $pl) }
                Write-ConsoleText $px $statusY (Format-CellLeft $prefPart $pl) 'Green' 'Black'
                $px += $pl; $rem -= $pl
            }
            if ($rem -gt 0) {
                $bl = [Math]::Min($rem, $badge.Length)
                Write-ConsoleText $px $statusY ($badge.Substring(0, $bl)) 'White' 'Red'
                $px += $bl; $rem -= $bl
            }
            if ($rem -gt 0) { Write-ConsoleText $px $statusY (Format-CellLeft (Get-DebugHudTail -maxLen $rem) $rem) 'Green' 'Black' }
        } else {
            Write-ConsoleText $statusX0 $statusY (Format-CellLeft '> СИСТЕМА: [ В СЕТИ ]' $rightW) 'Green'
        }
        $headerRows = @(
            [PSCustomObject]@{ Row=2; Text='> ДВИЖОК: Barebuh Pro+ 3.4.1 / TUI v1.7.1 / DAE v2.2'; Color='Red' },
            [PSCustomObject]@{ Row=3; Text=('> ЛОКАЛЬНЫЙ DNS: ' + [string]$NetInfo.DNS); Color='Cyan' },
            [PSCustomObject]@{ Row=4; Text=('> УЗЕЛ CDN: ' + [string]$NetInfo.CDN); Color='Yellow' },
            [PSCustomObject]@{ Row=5; Text=("> АВТОР: github.com/Shiperoid | TG: t.me/YT_DPI"); Color='Green' }
        )
        foreach ($item in $headerRows) {
            Write-ConsoleText $statusX0 $item.Row (Format-CellLeft ([string]$item.Text) $rightW) $item.Color
        }

        $dispIsp = [string]$NetInfo.ISP
        $dispLoc = [string]$NetInfo.LOC
        $ispStr = '> ПРОВАЙДЕР / МЕСТО: ' + $dispIsp + ' (' + $dispLoc + ')'
        Write-ConsoleText $statusX0 6 (Format-CellLeft $ispStr $rightW) 'Magenta'

        # Статусы выводятся общей функцией, которая также вызывается, пока основной интерфейс простаивает.
        $vpnUi = Draw-UiProxyVpnStatus -Header $header -VpnUi (Get-VpnUiStatus)
        Write-ConsoleText $statusX0 8 (Format-CellLeft ("> ВЕРСИЯ: $scriptVersion") $rightW) 'Green'
        $script:UiLastVpnPollMs = [Environment]::TickCount64
        $script:UiLastNetInfoSignature = '{0}|{1}|{2}|{3}' -f [string]$NetInfo.DNS, [string]$NetInfo.CDN, [string]$NetInfo.ISP, [string]$NetInfo.LOC
        Update-YoutubeDiagnosticHeader -Force
    }

    # --- Таблица ---
    $y = [int]$header.TableStart
    $width = [Console]::WindowWidth

    # Разделитель рисуется только на границе секции и всегда по текущей ширине окна.
    Draw-UiRule -Row $y -Color 'DarkCyan' -WindowWidth $width

    # Заголовки
    Write-ConsoleText $script:DynamicColPos.Num ($y+1) (Format-CellCenter "#" 4) "White"
    Write-ConsoleText $domStart ($y+1) "ДОМЕН" "White"
    Write-ConsoleText $ipStart ($y+1) "IP-АДРЕС" "White"
    Write-ConsoleText $script:DynamicColPos.HTTP ($y+1) (Format-CellCenter "HTTP" $cols.HttpWidth) "White"
    Write-ConsoleText $t12Start ($y+1) (Format-CellCenter "TLS 1.2" $t12Width) "White"
    Write-ConsoleText $t13Start ($y+1) (Format-CellCenter "TLS 1.3" $t13Width) "White"
    Write-ConsoleText $latStart ($y+1) (Format-CellCenter "ЗАДЕРЖКА" $latWidth) "White"
    Write-ConsoleText $verStart ($y+1) (Format-CellCenter "ИТОГ" $verWidth) "White"

    Draw-UiRule -Row ($y + 2) -Color 'DarkCyan' -WindowWidth $width

    # Подготавливаем общий механизм отрисовки строк до вывода отдельных ячеек.
    Sync-DynamicColPosFromLayout
    # Сначала рассчитываем масштаб, затем рисуем строки: иначе LatBarMaxMs останется равным 1 и все полосы будут полностью заполнены.
    try { if ($Results) { Update-LatBarScale -Results $Results } } catch { }

    $layout = Clamp-TableScroll -TargetCount $Targets.Count
    $off = [int]$script:TableScrollOffset
    $vis = [int]$layout.VisibleRows
    $bodyStart = [int]$layout.TableBodyStart
    $bottomRule = [int]$layout.BottomRuleRow

    # Видимая область выводится тем же форматтером ячеек, что и частичные обновления
    # и прокрутка RawUI. Ячейки фиксированной ширины перезаписывают старое содержимое без остаточных символов.
    $endIdx = [Math]::Min($Targets.Count, $off + $vis) - 1
    for ($i = $off; $i -le $endIdx; $i++) {
        $currentRow = $bodyStart + ($i - $off)
        $res = $null
        if ($null -ne $Results -and $i -lt $Results.Count) { $res = $Results[$i] }
        if ($null -eq $res) { $res = New-PlaceholderResultRow -Number ($i + 1) -Target ([string]$Targets[$i]) }
        Write-ResultLine -row $currentRow -result $res -IncludeStaticCells -TrustedBodyRow -TargetIndex $i
    }

    # Нижняя линия и подсказка прокрутки (не должны заходить на NAV/STATUS).
    Update-TableBottomScrollRule -Layout $layout
    # Очищаем остаточные строки между нижней линией и NAV после уменьшения окна.
    for ($cy = $bottomRule + 1; $cy -lt [int]$layout.NavRow; $cy++) {
        Write-ConsoleText 0 $cy (" " * $width) "Black" "Black"
    }

    [Console]::CursorVisible = $false
    Sync-DynamicColPosFromLayout
    Update-UiConsoleSnapshot
}


function Write-ResultLine {
    param(
        [int]$row = -1,
        $result,
        [switch]$IncludeStaticCells,
        [int]$TargetIndex = -1,
        [switch]$TrustedBodyRow
    )
    if ($script:UiResizeSuspended) { return }
    if ($TargetIndex -ge 0 -and -not $TrustedBodyRow) { $row = Get-TableScreenRow -TargetIndex $TargetIndex }
    if ($row -lt 0) { return }
    try { if ($row -ge ([Console]::WindowHeight - 1)) { return } }
    catch { if ($row -ge [Console]::BufferHeight) { return } }
    if (-not $TrustedBodyRow) {
        try {
            $nav = Get-ControlsRow -count $(if ($script:Targets) { $script:Targets.Count } else { 0 })
            if ($row -ge $nav) { return }
        } catch { }
    }
    if ($script:UiCursorHidden -ne $true) {
        try { [Console]::CursorVisible = $false } catch { }
        $script:UiCursorHidden = $true
    }
    $index = if ($TargetIndex -ge 0) { $TargetIndex } elseif ($null -ne $result.Number) { [int]$result.Number - 1 } else { -1 }
    $target = if ($result.Target) { [string]$result.Target } elseif ($index -ge 0 -and $script:Targets -and $index -lt $script:Targets.Count) { [string]$script:Targets[$index] } else { '' }
    $cells = Get-TableRowPresentation -TargetIndex $index -Target $target -Result $result
    foreach ($cell in $cells) {
        if ($cell.Key -in @('Num','Dom') -and -not $IncludeStaticCells) { continue }
        Write-ConsoleText $cell.X $row $cell.Text $cell.Fg
    }
}

function Write-ResultLatency($row, $result, [int]$TargetIndex = -1) {
    if ($script:UiResizeSuspended) { return }
    if ($TargetIndex -ge 0) { $row = Get-TableScreenRow -TargetIndex $TargetIndex }
    if ($row -lt 0) { return }
    try {
        if ($row -ge ([Console]::WindowHeight - 1)) { return }
        $nav = Get-ControlsRow -count $(if ($script:Targets) { $script:Targets.Count } else { 0 })
        if ($row -ge $nav) { return }
    } catch { }
    $index = if ($TargetIndex -ge 0) { $TargetIndex } elseif ($result.Number) { [int]$result.Number - 1 } else { -1 }
    $target = if ($result.Target) { [string]$result.Target } else { '' }
    $cells = Get-TableRowPresentation -TargetIndex $index -Target $target -Result $result
    # Порядок ячеек в Get-TableRowPresentation постоянный; не создаём конвейер PowerShell при каждом обновлении задержки.
    $latCell = $cells[6]
    if ($latCell) { Write-ConsoleText $latCell.X $row $latCell.Text $latCell.Fg }
}

function Get-UpdateVersionStatus {
    param(
        [string]$Repo = "Shiperoid/YT-DPI",
        [string]$LastCheckedVersion = "",
        [switch]$IgnoreLastChecked = $false,
        [switch]$ManualMode = $false # Флаг ручного нажатия 'U'
    )
    $apiUrl = "https://api.github.com/repos/$Repo/releases/latest"
    try {
        Write-DebugLog "Проверка обновлений (API)..."
        $request = [System.Net.WebRequest]::Create($apiUrl)
        $request.UserAgent = $script:UserAgent
        $request.Timeout = 5000
        $response = $request.GetResponse()
        $reader = New-Object System.IO.StreamReader($response.GetResponseStream())
        $json = $reader.ReadToEnd()
        $release = $json | ConvertFrom-Json
        $latestVersion = $release.tag_name -replace '^v', ''

        $vLatest = ConvertTo-NormalizedVersion $latestVersion
        $vCurrent = ConvertTo-NormalizedVersion $scriptVersion

        Write-DebugLog "GitHub: $latestVersion ($vLatest) | Локально: $scriptVersion ($vCurrent)"

        # Если мы нажали кнопку 'U', нам важно знать результат, даже если обнов нет
        if ($ManualMode) {
            if ($vLatest -gt $vCurrent) { return $latestVersion } # Есть новее
            if ($vLatest -eq $vCurrent) { return "LATEST" }      # Уже последняя
            return "DEV_VERSION"                                 # У нас новее (бета/дев)
        }

        # Автоматическая проверка (тихая)
        if (-not $IgnoreLastChecked -and $latestVersion -eq $LastCheckedVersion) { return $null }
        if ($vLatest -gt $vCurrent) { return $latestVersion }

    } catch {
        Write-DebugLog "Ошибка API GitHub при проверке обновлений: $_" "DEBUG"
    }
    return $null
}

function Stop-Application {
    Write-DebugLog "Инициировано завершение работы..."
    Restore-ConsoleMouseInput
    [Console]::CursorVisible = $true
    [Console]::ResetColor()

    # 1. Сначала сохраняем
    Save-Config $script:Config

    # 2. Небольшая пауза, чтобы файловая система успела "переварить" запись
    Start-Sleep -Milliseconds 200

    Write-DebugLog "--- СЕССИЯ ЗАВЕРШЕНА ---" "INFO"

    try { Stop-DeferredPostScanExtras } catch { }
    try { Close-ScanRunspacePool } catch { }

    # 3. Убиваем процесс
    [System.Diagnostics.Process]::GetCurrentProcess().Kill()
}

# ====================================================================================
# МЕХАНИЗМ ОБНОВЛЕНИЯ СКРИПТА ЧЕРЕЗ GITHUB
# ====================================================================================
function Invoke-Update {
    param($Config)
    Draw-StatusBar -Message "[ ОБНОВЛЕНИЕ ] Проверка GitHub..." -Fg "Black" -Bg "Cyan"

    $res = Get-UpdateVersionStatus -ManualMode -IgnoreLastChecked

    if ($res -eq "LATEST") {
        Draw-StatusBar -Message "[ ОБНОВЛЕНИЕ ] Установлена последняя версия ($scriptVersion)" -Fg "Black" -Bg "DarkGreen"
        # Обновляем LastCheckedVersion
        $Config.LastCheckedVersion = $scriptVersion
        Save-Config $Config
        Start-Sleep -Seconds 2
    }
    elseif ($res -eq "DEV_VERSION") {
        Draw-StatusBar -Message "[ ОБНОВЛЕНИЕ ] Локальная версия ($scriptVersion) новее опубликованного релиза." -Fg "Black" -Bg "Magenta"
        # Обновляем LastCheckedVersion, чтобы не показывать снова
        $Config.LastCheckedVersion = $scriptVersion
        Save-Config $Config
        Start-Sleep -Seconds 3
    }
    elseif ($null -ne $res) {
        Draw-StatusBar -Message "[ ОБНОВЛЕНИЕ ] Доступна версия $res. Установить? (Y/N)" -Fg "Black" -Bg "Yellow"
        $menuKey = Read-MenuKeyOrResize
		if ($menuKey.Resized) { return }
        $key = $menuKey.KeyChar
        if ($key -eq 'y' -or $key -eq 'Y' -or $key -eq 'н' -or $key -eq 'Н') { #Добавил обработку кириллицы
            $currentFile = $script:OriginalFilePath
            $downloadUrl = if ($currentFile -match '\.(?i)bat$') {
                "https://raw.githubusercontent.com/Shiperoid/YT-DPI/master/YT-DPI.bat"
            } else {
                "https://raw.githubusercontent.com/Shiperoid/YT-DPI/master/YT-DPI.ps1"
            }
            Start-Updater $currentFile $downloadUrl
            exit
        } else {
            # Если отказались, запоминаем, что предложили эту версию
            $Config.LastCheckedVersion = $res
            Save-Config $Config
        }
    } else {
        Draw-StatusBar -Message "[ ОБНОВЛЕНИЕ ] Сервер недоступен или превышен лимит API." -Fg "Black" -Bg "Red"
        Start-Sleep -Seconds 2
    }
}

# --- Вспомогательные функции ---
# ====================================================================================
# ФУНКЦИЯ ПОДКЛЮЧЕНИЯ ЧЕРЕЗ ПРОКСИ
# ====================================================================================
function Connect-ThroughProxy {
	param(
		$TargetHost,
		$TargetPort,
		$ProxyConfig,
		[int]$Timeout = $CONST.ProxyTimeout
	)
	Write-DebugLog "Connect-ThroughProxy: $($ProxyConfig.Type) $($ProxyConfig.Host):$($ProxyConfig.Port) -> $($TargetHost):$($TargetPort)"

	# === ФИКС №1: Гарантированное чтение байт (защита от фрагментации b4/прокси) ===
	function Read-StreamExact {
		param($stream, $buffer, $offset, $count, $timeoutMs)
		$totalRead = 0
		$sw = [System.Diagnostics.Stopwatch]::StartNew()
		while ($totalRead -lt $count) {
			if ($sw.ElapsedMilliseconds -ge $timeoutMs) { throw "Read timeout (фрагментация TCP)" }
			$read = $stream.Read($buffer, $offset + $totalRead, $count - $totalRead)
			if ($read -le 0) { throw "Соединение разорвано (EOF)" }
			$totalRead += $read
		}
	}
	# ==============================================================================

	$maxAttempts = 3
	$delayMs = 500
	$lastError = $null

	for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
		$tcp = $null
		$stream = $null
		try {
			Write-DebugLog "Попытка $attempt подключения к $($ProxyConfig.Host):$($ProxyConfig.Port)"
			$tcp = New-Object System.Net.Sockets.TcpClient
			
			# === ФИКС №2: Отключаем алгоритм Нейгла для мгновенной отправки сплитов b4 ===
			$tcp.NoDelay = $true
			# ==============================================================================

			$asyn = $tcp.BeginConnect($ProxyConfig.Host, $ProxyConfig.Port, $null, $null)
			if (-not $asyn.AsyncWaitHandle.WaitOne($Timeout)) {
				throw "Proxy connection timeout"
			}
			$tcp.EndConnect($asyn)
			$stream = $tcp.GetStream()
			$stream.ReadTimeout = $Timeout
			$stream.WriteTimeout = $Timeout

			if ($ProxyConfig.Type -eq "SOCKS5") {
				Write-DebugLog "SOCKS5: начало рукопожатия"

				# === Определяем, какие методы аутентификации предложить ===
				$methods = @()
				if ($ProxyConfig.User -and $ProxyConfig.Pass) {
					$methods = @(0x02, 0x00)
				} else {
					$methods = @(0x00)
				}
				$greeting = [byte[]](@(0x05, $methods.Count) + $methods)
				$stream.Write($greeting, 0, $greeting.Length)

				# Читаем ответ сервера (2 байта: VER, METHOD) с гарантией
				$resp = New-Object byte[] 2
				Read-StreamExact -stream $stream -buffer $resp -offset 0 -count 2 -timeoutMs $Timeout
				
				if ($resp[0] -ne 0x05) {
					throw "SOCKS5: неверная версия ответа (ожидалась 0x05, получена 0x$('{0:X2}' -f $resp[0]))"
				}

				$method = $resp[1]
				Write-DebugLog "SOCKS5: сервер выбрал метод аутентификации 0x$('{0:X2}' -f $method)"

				# === Обработка выбранного метода ===
				if ($method -eq 0x00) {
					Write-DebugLog "SOCKS5: аутентификация не требуется"
				}
				elseif ($method -eq 0x02) {
					if (-not $ProxyConfig.User -or -not $ProxyConfig.Pass) {
						throw "SOCKS5: сервер требует логин/пароль, но они не указаны в настройках"
					}
					$u = [Text.Encoding]::UTF8.GetBytes($ProxyConfig.User)
					$p = [Text.Encoding]::UTF8.GetBytes($ProxyConfig.Pass)
					$authMsg = [byte[]](@(0x01, $u.Length) + $u + @($p.Length) + $p)
					$stream.Write($authMsg, 0, $authMsg.Length)

					$authResp = New-Object byte[] 2
					Read-StreamExact -stream $stream -buffer $authResp -offset 0 -count 2 -timeoutMs $Timeout
					
					if ($authResp[0] -ne 0x01 -or $authResp[1] -ne 0x00) {
						throw "SOCKS5: неверный логин/пароль (код $($authResp[1]))"
					}
					Write-DebugLog "SOCKS5: аутентификация успешна"
				}
				elseif ($method -eq 0xFF) {
					throw "SOCKS5: сервер отверг все предложенные методы аутентификации (0xFF). Проверьте, требуется ли аутентификация."
				}
				else {
					throw "SOCKS5: сервер выбрал неподдерживаемый метод аутентификации 0x$('{0:X2}' -f $method)"
				}

				# === Запрос на подключение к целевому хосту ===
				$addrType = 0x03   # доменное имя
				$hostBytes = [Text.Encoding]::UTF8.GetBytes($TargetHost)
				$req = [byte[]](@(0x05, 0x01, 0x00, $addrType, $hostBytes.Length) + $hostBytes + @([math]::Floor($TargetPort/256), ($TargetPort%256)))
				$stream.Write($req, 0, $req.Length)

				# Ответ CONNECT: VER REP RSV ATYP + BND.ADDR (переменная длина) + BND.PORT (2).
				# Фиксированные 10 байт верны только для ATYP=0x01 (IPv4); при домене/IPv6
				# поток рассинхронизировался. Логика совпадает с C#-ядром TlsScanner.
				$resp = New-Object byte[] 4
				Read-StreamExact -stream $stream -buffer $resp -offset 0 -count 4 -timeoutMs $Timeout
				if ($resp[0] -ne 0x05) { throw "SOCKS5: неверная версия в ответе на подключение" }
				if ($resp[1] -ne 0x00) {
					$repCode = $resp[1]
					$errorMap = @{
						0x01 = "general failure"
						0x02 = "connection not allowed"
						0x03 = "network unreachable"
						0x04 = "host unreachable"
						0x05 = "connection refused"
						0x06 = "TTL expired"
						0x07 = "command not supported"
						0x08 = "address type not supported"
					}
					$errText = if ($errorMap.ContainsKey($repCode)) { $errorMap[$repCode] } else { "unknown error 0x$('{0:X2}' -f $repCode)" }
					throw "SOCKS5: сервер вернул ошибку - $errText"
				}
				$addrLen = 0
				if ($resp[3] -eq 0x01) { $addrLen = 4 }
				elseif ($resp[3] -eq 0x04) { $addrLen = 16 }
				elseif ($resp[3] -eq 0x03) {
					$lenBuf = New-Object byte[] 1
					Read-StreamExact -stream $stream -buffer $lenBuf -offset 0 -count 1 -timeoutMs $Timeout
					$addrLen = [int]$lenBuf[0]
				}
				else { throw "SOCKS5: неподдерживаемый тип адреса в ответе 0x$('{0:X2}' -f $resp[3])" }
				$tailBuf = New-Object byte[] ($addrLen + 2)
				Read-StreamExact -stream $stream -buffer $tailBuf -offset 0 -count ($addrLen + 2) -timeoutMs $Timeout
				Write-DebugLog "SOCKS5: маршрут установлен успешно"
				return @{ Tcp = $tcp; Stream = $stream }
			}
			elseif ($ProxyConfig.Type -eq "HTTP") {
				$hdr = "CONNECT ${TargetHost}:$TargetPort HTTP/1.1`r`nHost: ${TargetHost}:$TargetPort`r`n"
				if ($ProxyConfig.User -and $ProxyConfig.Pass) {
					$authBytes = [Text.Encoding]::ASCII.GetBytes("$($ProxyConfig.User):$($ProxyConfig.Pass)")
					$hdr += "Proxy-Authorization: Basic $([Convert]::ToBase64String($authBytes))`r`n"
				}
				$hdr += "`r`n"
				$reqBytes = [Text.Encoding]::ASCII.GetBytes($hdr)
				$stream.Write($reqBytes, 0, $reqBytes.Length)
				$swRead = [System.Diagnostics.Stopwatch]::StartNew()
				$response = ""
				$buf = New-Object byte[] 1024
				
				# Для HTTP оставляем цикл, так как длина заголовка переменная и заканчивается на \r\n\r\n
				while ($swRead.ElapsedMilliseconds -lt $Timeout) {
					if ($stream.DataAvailable) {
						$r = $stream.Read($buf, 0, 1024)
						if ($r -le 0) { break }
						$response += [Text.Encoding]::ASCII.GetString($buf, 0, $r)
						if ($response -match "`r`n`r`n") { break }
					} else { Start-Sleep -Milliseconds 20 }
				}
				if ($response -match '(?m)HTTP/1\.\d\s+200') {
					Write-DebugLog "HTTP CONNECT tunnel OK -> ${TargetHost}:$TargetPort"
					return @{ Tcp = $tcp; Stream = $stream }
				}
				$snip = if ($response.Length -gt 160) { $response.Substring(0, 160) + "..." } else { $response }
				throw "HTTP CONNECT не 200: $snip"
			}
			else {
				throw "Неподдерживаемый тип прокси для туннеля: $($ProxyConfig.Type)"
			}
		} catch {
			$lastError = $_
			Write-DebugLog "Ошибка подключения к прокси (попытка $attempt): $lastError"
			if ($tcp) { try { $tcp.Close() } catch {} }
			if ($attempt -eq $maxAttempts) { throw $lastError }
			$sleep = $delayMs * [math]::Pow(2, $attempt - 1)
			Start-Sleep -Milliseconds $sleep
		}
	}
}

# ====================================================================================
# СЕТЕВЫЕ ФУНКЦИИ
# ====================================================================================
function Invoke-WebRequestViaProxy($Url, $Method = "GET", $Timeout = $CONST.TimeoutMs) {
    Write-DebugLog "Invoke-WebRequestViaProxy: $Method $Url"
    $script:LastWebRequestDiagnostic = [PSCustomObject]@{ Status='STARTED'; HttpStatus=0; Error=''; Url=[string]$Url; Context=$(if($global:ProxyConfig -and $global:ProxyConfig.Enabled){[string]$global:ProxyConfig.Type}else{'DIRECT'}) }
    $uri = [System.Uri]$Url

    # Режим прямого подключения или HTTP-прокси
    if (-not $global:ProxyConfig.Enabled -or $global:ProxyConfig.Type -eq "HTTP") {
        try {
            $req = [System.Net.WebRequest]::Create($uri)
            $req.Timeout = $Timeout
            try { $req.ReadWriteTimeout = $Timeout } catch {}
            $req.UserAgent = $script:UserAgent
            if ($global:ProxyConfig.Enabled) {
                $wp = New-Object System.Net.WebProxy($global:ProxyConfig.Host, $global:ProxyConfig.Port)
                if ($global:ProxyConfig.User) { $wp.Credentials = New-Object System.Net.NetworkCredential($global:ProxyConfig.User, $global:ProxyConfig.Pass) }
                $req.Proxy = $wp
            } else { $req.Proxy = [System.Net.GlobalProxySelection]::GetEmptyWebProxy() }

            $resp = $req.GetResponse()
            $script:LastWebRequestDiagnostic.Status = 'HTTP_OK'
            $script:LastWebRequestDiagnostic.HttpStatus = [int]$resp.StatusCode
            $reader = New-Object System.IO.StreamReader($resp.GetResponseStream())
            $content = $reader.ReadToEnd()
            $reader.Dispose(); $resp.Close()
            return $content
        } catch {
            $err=$_.Exception.GetBaseException().Message
            $script:LastWebRequestDiagnostic.Status='FAILED'
            $script:LastWebRequestDiagnostic.Error=$err
            try { if($_.Exception.Response){$script:LastWebRequestDiagnostic.HttpStatus=[int]$_.Exception.Response.StatusCode} } catch {}
            Write-DebugLog "WebRequest error ($Url): $err" 'DEBUG'
            return ""
        }
    }
    # Режим SOCKS5 (Исправлено для HTTPS)
    else {
        $conn = $null
        $stream = $null
        $sslStream = $null
        try {
            $conn = Connect-ThroughProxy $uri.Host $uri.Port $global:ProxyConfig $Timeout
            $stream = $conn.Stream

            # --- КРИТИЧЕСКОЕ ИСПРАВЛЕНИЕ: SSL-обертка для SOCKS ---
            if ($uri.Scheme -eq "https") {
                if ($script:AllowInsecureTls) {
                    $sslStream = New-Object System.Net.Security.SslStream($stream, $false, { $true })
                } else {
                    $sslStream = New-Object System.Net.Security.SslStream($stream, $false)
                }
                $sslStream.ReadTimeout = [Math]::Max(500,[int]$Timeout)
                $sslStream.WriteTimeout = [Math]::Max(500,[int]$Timeout)
                $sslStream.AuthenticateAsClient($uri.Host)
                $stream = $sslStream
            } else {
                try { $stream.ReadTimeout = [Math]::Max(500,[int]$Timeout); $stream.WriteTimeout = [Math]::Max(500,[int]$Timeout) } catch {}
            }

            $request = "$Method $($uri.PathAndQuery) HTTP/1.1`r`nHost: $($uri.Host)`r`nUser-Agent: $script:UserAgent`r`nAccept: */*`r`nAccept-Encoding: identity`r`nConnection: close`r`n`r`n"
            $reqBytes = [Text.Encoding]::ASCII.GetBytes($request)
            $stream.Write($reqBytes, 0, $reqBytes.Length)

            $buf = New-Object byte[] 8192
            $respBytes = New-Object System.Collections.Generic.List[byte]
            $sw = [System.Diagnostics.Stopwatch]::StartNew()

            while ($sw.ElapsedMilliseconds -lt $Timeout) {
                try {
                    $remainingMs=[Math]::Max(1,[int]($Timeout-$sw.ElapsedMilliseconds))
                    try { $stream.ReadTimeout=$remainingMs } catch {}
                    $read = $stream.Read($buf, 0, 8192)
                    if ($read -gt 0) {
                        for ($i=0; $i -lt $read; $i++) { $respBytes.Add($buf[$i]) }
                    } else { break }
                } catch [System.IO.IOException] {
                    # Ограниченный таймаут чтения означает, что истёк общий срок запроса.
                    break
                } catch { break }
            }

            # Разбираем HTTP-ответ по байтам: это важно для UTF-8 и chunked transfer.
            $responseBytes = $respBytes.ToArray()
            $headerEnd = -1
            for ($i = 0; $i -le ($responseBytes.Length - 4); $i++) {
                if ($responseBytes[$i] -eq 13 -and $responseBytes[$i+1] -eq 10 -and
                    $responseBytes[$i+2] -eq 13 -and $responseBytes[$i+3] -eq 10) {
                    $headerEnd = $i
                    break
                }
            }
            if ($headerEnd -lt 0) {
                $script:LastWebRequestDiagnostic.Status = 'INVALID_RESPONSE'
                $script:LastWebRequestDiagnostic.Error = 'HTTP header terminator not received'
                return ''
            }

            $headerText = [Text.Encoding]::ASCII.GetString($responseBytes, 0, $headerEnd)
            if ($headerText -match '^HTTP/\d(?:\.\d)?\s+(\d+)') {
                $script:LastWebRequestDiagnostic.HttpStatus = [int]$matches[1]
            }
            $bodyStart = $headerEnd + 4
            $bodyLength = $responseBytes.Length - $bodyStart
            $bodyBytes = New-Object byte[] $bodyLength
            if ($bodyLength -gt 0) { [Array]::Copy($responseBytes, $bodyStart, $bodyBytes, 0, $bodyLength) }

            if ($headerText -match '(?im)^Transfer-Encoding:\s*.*chunked') {
                $decodedBody = New-Object System.IO.MemoryStream
                $offset = 0
                $chunkError = $false
                while ($offset -lt $bodyBytes.Length) {
                    $lineEnd = -1
                    for ($j = $offset; $j -lt ($bodyBytes.Length - 1); $j++) {
                        if ($bodyBytes[$j] -eq 13 -and $bodyBytes[$j+1] -eq 10) { $lineEnd = $j; break }
                    }
                    if ($lineEnd -lt 0) { $chunkError = $true; break }
                    $sizeLine = [Text.Encoding]::ASCII.GetString($bodyBytes, $offset, $lineEnd - $offset)
                    $sizeToken = ($sizeLine -split ';', 2)[0].Trim()
                    try { $chunkSize = [Convert]::ToInt64($sizeToken, 16) }
                    catch { $chunkError = $true; break }
                    $offset = $lineEnd + 2
                    if ($chunkSize -eq 0) { break }
                    if ($chunkSize -gt ($bodyBytes.Length - $offset - 2)) { $chunkError = $true; break }
                    $decodedBody.Write($bodyBytes, $offset, [int]$chunkSize)
                    $offset += [int]$chunkSize
                    if ($offset + 1 -ge $bodyBytes.Length -or $bodyBytes[$offset] -ne 13 -or $bodyBytes[$offset+1] -ne 10) {
                        $chunkError = $true
                        break
                    }
                    $offset += 2
                }
                if ($chunkError) {
                    $decodedBody.Dispose()
                    $script:LastWebRequestDiagnostic.Status = 'TRUNCATED_RESPONSE'
                    $script:LastWebRequestDiagnostic.Error = 'Invalid or incomplete chunked HTTP body'
                    return ''
                }
                $bodyBytes = $decodedBody.ToArray()
                $decodedBody.Dispose()
            }
            elseif ($headerText -match '(?im)^Content-Length:\s*(\d+)\s*$') {
                $contentLength = [int64]$matches[1]
                if ($bodyBytes.LongLength -lt $contentLength) {
                    $script:LastWebRequestDiagnostic.Status = 'TRUNCATED_RESPONSE'
                    $script:LastWebRequestDiagnostic.Error = 'HTTP body shorter than Content-Length'
                    return ''
                }
                if ($bodyBytes.LongLength -gt $contentLength) {
                    $trimmed = New-Object byte[] ([int]$contentLength)
                    [Array]::Copy($bodyBytes, 0, $trimmed, 0, [int]$contentLength)
                    $bodyBytes = $trimmed
                }
            }

            $script:LastWebRequestDiagnostic.Status = 'HTTP_RESPONSE'
            return [Text.Encoding]::UTF8.GetString($bodyBytes)
        } catch {
            $err=$_.Exception.GetBaseException().Message
            $script:LastWebRequestDiagnostic.Status='FAILED'
            $script:LastWebRequestDiagnostic.Error=$err
            Write-DebugLog "SOCKS WebRequest Error: $err" 'WARN'
            return ""
        }
        finally {
            if ($sslStream) { try { $sslStream.Dispose() } catch {} }
            if ($conn -and $conn.Tcp) { try { $conn.Tcp.Close() } catch {} }
        }
    }
}

# ===== ГЕО-КЭШ С ПРОДЛЕННЫМ TTL =====
$script:GeoCacheFile = Join-Path $script:ConfigDir "geo_cache.json"
$script:LastGeoUpdate = $null


function Get-GeoProxyCacheKey {
    $proxyKey = "direct"

    if ($global:ProxyConfig -and $global:ProxyConfig.Enabled) {
        $t = [string]$global:ProxyConfig.Type
        $h = [string]$global:ProxyConfig.Host
        $p = [int]$global:ProxyConfig.Port
        $proxyKey = "${t}|${h}:${p}"
    }

    $vpn = Get-VpnUiStatus
    $vpnKey = if ($vpn) {
        "$($vpn.State)|$($vpn.Name)"
    } else {
        "UNKNOWN"
    }

    return "$proxyKey|VPN:$vpnKey"
}


function Get-GeoInfoFromCache {
    param([int]$MaxAgeHours = 24)

    $wantProxyKey = Get-GeoProxyCacheKey
    if (Test-Path $script:GeoCacheFile) {
        try {
            $cached = Get-Content $script:GeoCacheFile -Raw -Encoding UTF8 | ConvertFrom-Json
            $cacheAge = (Get-Date).Ticks - $cached.TimestampTicks
            $ageHours = [TimeSpan]::FromTicks($cacheAge).TotalHours
            $cachedKey = if ($cached.ProxyKey) { [string]$cached.ProxyKey } else { "" }
            if ($cachedKey -ne $wantProxyKey) {
                Write-DebugLog "GEO кэш отброшен: другой прокси/VPN контекст (кэш='$cachedKey', сейчас='$wantProxyKey')" "INFO"
                return $null
            }

            if ($ageHours -lt $MaxAgeHours) {
                Write-DebugLog "Используем GEO кэш (возраст: $([math]::Round($ageHours,1)) часов)" "INFO"
                return @{
                    ISP = $cached.ISP
                    LOC = $cached.LOC
                    IsCached = $true
                    AgeHours = $ageHours
                }
            } else {
                Write-DebugLog "GEO кэш устарел (возраст: $([math]::Round($ageHours,1)) часов)" "INFO"
            }
        } catch {
            Write-DebugLog "Ошибка чтения GEO кэша: $_" "DEBUG"
        }
    }
    return $null
}

function Save-GeoCache {
    param($isp, $loc)

    $cacheData = @{
        ISP = $isp
        LOC = $loc
        ProxyKey = (Get-GeoProxyCacheKey)
        TimestampTicks = (Get-Date).Ticks
        ScriptVersion = $scriptVersion
    }

    try {
        $cacheData | ConvertTo-Json | Set-Content $script:GeoCacheFile -Encoding UTF8 -Force
        Write-DebugLog "GEO кэш сохранен: $isp / $loc" "INFO"
    } catch {
        Write-DebugLog "Ошибка сохранения GEO кэша: $_" "DEBUG"
    }
}

function Get-NetworkInfo {
    Write-DebugLog "Get-NetworkInfo: начало"

    # 1. БЫСТРЫЙ DNS
    $dns = Get-SystemDnsPrimary

    # 2. CDN через redirector (через тот же путь, что и остальной HTTP: $global:ProxyConfig)
    $cdn = "manifest.googlevideo.com"
    try {
        $rnd = [guid]::NewGuid().ToString().Substring(0, 8)
        $redirectorUrl = "http://redirector.googlevideo.com/report_mapping?di=no&nocache=$rnd"
        $rawCdn = Invoke-WebRequestViaProxy $redirectorUrl "GET" 3000
        if ($rawCdn) {
            $cdnShort = $null
            if ($rawCdn -match '=>\s+([\w-]+)') { $cdnShort = $matches[1] }
            if ($cdnShort -and $cdnShort -ne 'r1') {
                $cdn = "r1.$cdnShort.googlevideo.com"
            }
            elseif ($rawCdn -match '=>\s*([a-zA-Z0-9.\-]+\.googlevideo\.com)') {
                $cdn = $matches[1]
            }
        }
    } catch { Write-DebugLog "Ошибка CDN redirector: $_" "DEBUG" }

    # 3. ГЕО-ИНФОРМАЦИЯ (синхронно; запросы идут через Invoke-WebRequestViaProxy = учёт HTTP/SOCKS5 прокси)
    $isp = "Detecting..."
    $loc = "Please wait"

    $cachedGeo = Get-GeoInfoFromCache -MaxAgeHours 24
    if ($cachedGeo) {
        $isp = $cachedGeo.ISP
        $loc = $cachedGeo.LOC
        Write-DebugLog "GEO из кэша: $isp / $loc"
    }
    else {
        $providers = @(Get-GeoProviderDefinitions)
        $geoTimeout = 2000
        if ($CONST.NetInfo -and $null -ne $CONST.NetInfo.GeoPerRequestMs) {
            $geoTimeout = [Math]::Max(1500, [int]$CONST.NetInfo.GeoPerRequestMs)
        }

        $geoResult = $null
        foreach ($provider in $providers) {
            try {
                Write-DebugLog "GEO: пробуем $($provider.Name)"
                $raw = Invoke-WebRequestViaProxy $provider.Url "GET" $geoTimeout
                if ($raw -match '\{.*\}') {
                    $json = $raw | ConvertFrom-Json
                    if (& $provider.Check $json) {
                        $ispRaw = & $provider.GetISP $json
                        $locRaw = & $provider.GetLOC $json
                        if ($ispRaw -and $locRaw) {
                            $geoResult = [PSCustomObject]@{
                                ISP = $ispRaw -replace '(?i)\s*(LLC|Inc\.?|Ltd\.?|sp\. z o\.o\.|CJSC|OJSC|PJSC|PAO|ZAO|OOO|JSC|Private Enterprise|Group|Corporation|Ltd|Limited)', ''
                                LOC = $locRaw
                            }
                            Write-DebugLog "GEO успех ($($provider.Name)): $($geoResult.ISP) / $($geoResult.LOC)"
                            break
                        }
                    }
                }
            }
            catch {
                Write-DebugLog "GEO $($provider.Name) ошибка: $_"
            }
        }

        if ($geoResult) {
            $isp = $geoResult.ISP
            $loc = $geoResult.LOC
            Save-GeoCache -isp $isp -loc $loc
        }
        else {
            Write-DebugLog "Все GEO-провайдеры недоступны"
            $isp = "Geo unavailable"
            $loc = "Use --fast-mode"
        }
    }

    if ($isp.Length -gt 30) { $isp = $isp.Substring(0, 27) + "..." }

    # 4. IPv6 тест
    $hasV6 = $false
    if ($script:Config.IpPreference -ne "IPv4") {
        try {
            $t = New-Object System.Net.Sockets.TcpClient([System.Net.Sockets.AddressFamily]::InterNetworkV6)
            $a = $t.BeginConnect("ipv6.google.com", 80, $null, $null)
            if ($a.AsyncWaitHandle.WaitOne(1000)) {
                $t.EndConnect($a)
                $hasV6 = $true
            }
            $t.Close()
        } catch { }
    }

    $result = @{
        DNS = $dns
        CDN = $cdn
        ISP = $isp
        LOC = $loc
        TimestampTicks = (Get-Date).Ticks
        HasIPv6 = $hasV6
    }

    return $result
}

function Get-SettingsMenuCategories {
    return @(
        [PSCustomObject]@{ Id = "Network"; Name = "Сеть и подключение"; Description = "IP-протокол и сетевой кэш" }
        [PSCustomObject]@{ Id = "Scan"; Name = "Параметры сканирования"; Description = "TLS и режимы проверки" }
        [PSCustomObject]@{ Id = "Youtube"; Name = "Диагностика YouTube"; Description = "Проверка видеодоставки в фоне" }
        [PSCustomObject]@{ Id = "YoutubeAdvanced"; Name = "YouTube — расширенные"; Description = "Размер теста, таймауты и повторы" }
        [PSCustomObject]@{ Id = "Logs"; Name = "Диагностика и журналы"; Description = "Отладка и конфиденциальность логов" }
        [PSCustomObject]@{ Id = "Targets"; Name = "Цели сканирования"; Description = "targets.txt и список доменов" }
        [PSCustomObject]@{ Id = "Interface"; Name = "Внешний вид"; Description = "Таблица и графические элементы" }
        [PSCustomObject]@{ Id = "Path"; Name = "Настройки PATH"; Description = "Параметры трассировки маршрута" }
    )
}

function Get-SettingsMenuItems {
    param([string]$CategoryId)

    switch ($CategoryId) {
        "Network" {
            return @(
                [PSCustomObject]@{ Name = "Приоритет IP-протокола"; Description = "IPv6 с переходом на IPv4 или принудительно только IPv4."; Action = "IpPreference" }
                [PSCustomObject]@{ Name = "Очистить сетевой кэш"; Description = "Удалить DNS-кэш и сохранённые сведения о провайдере и регионе."; Action = "ClearNetworkCache" }
            )
        }
        "Scan" {
            return @(
                [PSCustomObject]@{ Name = "Режим TLS"; Description = "Auto — обе версии; TLS 1.2 или TLS 1.3 — выбранная версия основная."; Action = "TlsMode" }
            )
        }
        "Youtube" {
            return @(
                [PSCustomObject]@{ Name = "Фоновая диагностика YouTube"; Description = "Главный переключатель всей подсистемы."; Action = "YoutubeDiagnosticsEnabled" }
                [PSCustomObject]@{ Name = "Поиск сервера CDN"; Description = "Поиск узла видеодоставки YouTube."; Action = "YoutubeCheckCdn" }
                [PSCustomObject]@{ Name = "Проверка DNS"; Description = "Системные IPv4/IPv6 и сравнение с DoH."; Action = "YoutubeCheckDns" }
                [PSCustomObject]@{ Name = "Проверка соединения"; Description = "TCP/443 и TLS handshake."; Action = "YoutubeCheckTransport" }
                [PSCustomObject]@{ Name = "Проверка видеопотока"; Description = "Получение страницы, видеоссылки и HTTP Range."; Action = "YoutubeCheckVideo" }
                [PSCustomObject]@{ Name = "Проверка стабильности"; Description = "Повторные замеры при медленной загрузке и паузах."; Action = "YoutubeCheckStability" }
                [PSCustomObject]@{ Name = "Анализ результатов"; Description = "Интерпретация аномалий без автоматического объявления DPI."; Action = "YoutubeCheckAnalysis" }
            )
        }
        "YoutubeAdvanced" {
            return @(
                [PSCustomObject]@{ Name = "Размер тестового фрагмента"; Description = "Объём данных HTTP Range для одного замера."; Action = "YoutubeRangeBytes" }
                [PSCustomObject]@{ Name = "Таймаут видеозапроса"; Description = "Максимальное ожидание тестового фрагмента."; Action = "YoutubeRangeTimeoutMs" }
                [PSCustomObject]@{ Name = "Повторы при аномалии"; Description = "Количество дополнительных замеров при медленной или нестабильной загрузке."; Action = "YoutubeRepeatCount" }
                [PSCustomObject]@{ Name = "Пауза между повторами"; Description = "Интервал между дополнительными замерами."; Action = "YoutubeRepeatPauseMs" }
                [PSCustomObject]@{ Name = "Таймаут TCP"; Description = "Максимальное ожидание TCP/443."; Action = "YoutubeTcpTimeoutMs" }
                [PSCustomObject]@{ Name = "Таймаут страницы YouTube"; Description = "Максимальное ожидание загрузки страницы с видеоплеером."; Action = "YoutubeWatchTimeoutMs" }
                [PSCustomObject]@{ Name = "Таймаут DNS DoH"; Description = "Максимальное ожидание ответа публичного DNS-over-HTTPS."; Action = "YoutubeDohTimeoutMs" }
                [PSCustomObject]@{ Name = "Порог низкой скорости"; Description = "Ниже этого значения включается повторный замер и предупреждение о медленной доставке."; Action = "YoutubeSlowThresholdMbps" }
                [PSCustomObject]@{ Name = "Порог паузы видеопотока"; Description = "Максимальный межблочный интервал до фиксации нестабильности."; Action = "YoutubeStallGapMs" }
            )
        }
        "Logs" {
            return @(
                [PSCustomObject]@{ Name = "Запись отладочного журнала"; Description = "Сохранять подробности в YT-DPI_Debug.log. Переменная YT_DPI_DEBUG=1 принудительно включает журнал."; Action = "DebugLogEnabled" }
                [PSCustomObject]@{ Name = "Полные идентификаторы в журнале"; Description = "Добавлять имя ПК, пользователя и пути. YT_DPI_DEBUG_IDENTIFIERS=1 может переопределить настройку."; Action = "DebugLogFullIdentifiers" }
            )
        }
        "Targets" {
            return @(
                [PSCustomObject]@{ Name = "Использовать targets.txt"; Description = "При включении сканируется пользовательский список, если файл существует и не пуст."; Action = "UseCustomTargets" }
                [PSCustomObject]@{ Name = "Экспортировать встроенные цели"; Description = "Создать или перезаписать targets.txt и включить его использование."; Action = "ExportTargets" }
            )
        }
        "Interface" {
            return @(
                [PSCustomObject]@{ Name = "Полосы задержки LAT"; Description = "Показывать графические полосы задержки в таблице."; Action = "UiShowLatBars" }
                [PSCustomObject]@{ Name = "Символы графиков"; Description = "Blocks — Unicode-блоки; Ascii — совместимые ASCII-символы."; Action = "GraphCharset" }
            )
        }
        "Path" {
            return @(
                [PSCustomObject]@{ Name = "Ширина графика"; Description = "Количество символов в графическом представлении PATH."; Action = "GraphWidth" }
                [PSCustomObject]@{ Name = "Максимум переходов"; Description = "Максимальное количество узлов маршрута для проверки."; Action = "PathMaxHops" }
                [PSCustomObject]@{ Name = "Количество измерений"; Description = "Число ICMP-проб для каждого перехода."; Action = "PathSamples" }
                [PSCustomObject]@{ Name = "Интервал измерений"; Description = "Пауза между ICMP-пробами в миллисекундах."; Action = "PathIntervalMs" }
            )
        }
        default { return @() }
    }
}

function Get-SettingsMenuItemValue {
    param([string]$Action)

    switch ($Action) {
        "IpPreference" {
            $value = [string]$script:Config.IpPreference
            if ([string]::IsNullOrWhiteSpace($value)) { $value = "IPv6" }
            if ($value -eq "IPv4") { return "Только IPv4" }
            return "IPv6 с резервным IPv4"
        }
        "ClearNetworkCache" { return "Действие" }
        "TlsMode" {
            $value = [string]$script:Config.TlsMode
            if ([string]::IsNullOrWhiteSpace($value)) { $value = "Auto" }
            switch ($value.ToUpperInvariant()) {
                "TLS12" { return "Только TLS 1.2" }
                "TLS13" { return "Только TLS 1.3" }
                default { return "Автоматически (TLS 1.2 + 1.3)" }
            }
        }
        { $_ -in @("YoutubeDiagnosticsEnabled","YoutubeCheckCdn","YoutubeCheckDns","YoutubeCheckTransport","YoutubeCheckVideo","YoutubeCheckStability","YoutubeCheckAnalysis") } { return $(if ($script:Config.$Action -ne $false) { "ВКЛ" } else { "ВЫКЛ" }) }
        "DebugLogEnabled" { return $(if (Test-DebugLogEnabled) { "ВКЛ" } else { "ВЫКЛ" }) }
        "DebugLogFullIdentifiers" { return $(if ($script:Config.DebugLogFullIdentifiers -eq $true) { "ВКЛ — личные данные в логе" } else { "ВЫКЛ — обезличено" }) }
        "UseCustomTargets" { return $(if ($script:Config.UseCustomTargets -eq $true) { "ВКЛ" } else { "ВЫКЛ" }) }
        "ExportTargets" { return "Действие" }
        "UiShowLatBars" {
            if ($null -eq $script:Config.UiShowLatBars) { return "ВКЛ" }
            return $(if ([bool]$script:Config.UiShowLatBars) { "ВКЛ" } else { "ВЫКЛ" })
        }
        "GraphCharset" {
            $value = [string]$script:Config.GraphCharset
            if ([string]::IsNullOrWhiteSpace($value)) { $value = "Blocks" }
            return $(if ($value -eq "Ascii") { "ASCII" } else { "Unicode-блоки" })
        }
        "GraphWidth" { return [string]$(if ($script:Config.GraphWidth) { $script:Config.GraphWidth } else { 10 }) }
        "PathMaxHops" { return [string]$(if ($script:Config.PathMaxHops) { $script:Config.PathMaxHops } else { 15 }) }
        "PathSamples" { return [string]$(if ($script:Config.PathSamples) { $script:Config.PathSamples } else { 3 }) }
        "PathIntervalMs" { return [string]$(if ($script:Config.PathIntervalMs) { $script:Config.PathIntervalMs } else { 200 }) }
        "YoutubeRangeBytes" { return ([string][int]$script:Config.YoutubeRangeBytes + " байт") }
        "YoutubeRangeTimeoutMs" { return ([string][int]$script:Config.YoutubeRangeTimeoutMs + " мс") }
        "YoutubeRepeatCount" { return ([string][int]$script:Config.YoutubeRepeatCount) }
        "YoutubeRepeatPauseMs" { return ([string][int]$script:Config.YoutubeRepeatPauseMs + " мс") }
        "YoutubeTcpTimeoutMs" { return ([string][Math]::Max(1000, [Math]::Min(15000, [int]$script:Config.YoutubeTcpTimeoutMs)) + " мс") }
        "YoutubeWatchTimeoutMs" { return ([string][int]$script:Config.YoutubeWatchTimeoutMs + " мс") }
        "YoutubeDohTimeoutMs" { return ([string][int]$script:Config.YoutubeDohTimeoutMs + " мс") }
        "YoutubeSlowThresholdMbps" { return ([string][double]$script:Config.YoutubeSlowThresholdMbps + " Мбит/с") }
        "YoutubeStallGapMs" { return ([string][int]$script:Config.YoutubeStallGapMs + " мс") }
        default { return "—" }
    }
}

function Invoke-SettingsMenuItem {
    param([string]$Action)

    switch ($Action) {
        { $_ -in @("YoutubeDiagnosticsEnabled","YoutubeCheckCdn","YoutubeCheckDns","YoutubeCheckTransport","YoutubeCheckVideo","YoutubeCheckStability","YoutubeCheckAnalysis") } {
            $next = -not ($script:Config.$Action -ne $false)
            $script:Config | Add-Member -MemberType NoteProperty -Name $Action -Value $next -Force
            Save-Config $script:Config
            return
        }
        "YoutubeSlowThresholdMbps" {
            $choices = @(0.5, 1.0, 2.0, 3.0, 5.0)
            $current = [double]$script:Config.YoutubeSlowThresholdMbps
            $at = -1
            for ($i = 0; $i -lt $choices.Count; $i++) {
                if ([Math]::Abs([double]$choices[$i] - $current) -lt 0.0001) { $at = $i; break }
            }
            $next = $choices[(($at + 1) % $choices.Count)]
            $script:Config | Add-Member -MemberType NoteProperty -Name $Action -Value ([double]$next) -Force
            Save-Config $script:Config
            return
        }
        { $_ -in @("YoutubeRangeBytes","YoutubeRangeTimeoutMs","YoutubeRepeatCount","YoutubeRepeatPauseMs","YoutubeTcpTimeoutMs","YoutubeWatchTimeoutMs","YoutubeDohTimeoutMs","YoutubeStallGapMs") } {
            $choices = switch ($Action) {
                "YoutubeRangeBytes" { @(65536,131072,262144,524288) }
                "YoutubeRangeTimeoutMs" { @(4000,7000,10000,15000) }
                "YoutubeRepeatCount" { @(0,1,2,3,5) }
                "YoutubeRepeatPauseMs" { @(100,250,500,1000) }
                "YoutubeTcpTimeoutMs" { @(1500,2500,3500,5000,7000) }
                "YoutubeWatchTimeoutMs" { @(4000,7000,10000,15000) }
                "YoutubeDohTimeoutMs" { @(2000,4000,6000,8000) }
                "YoutubeStallGapMs" { @(500,800,1200,1800,2500) }
            }
            $current = [int]$script:Config.$Action
            $at = [Array]::IndexOf($choices,$current)
            $next = $choices[($at + 1) % $choices.Count]
            $script:Config | Add-Member -MemberType NoteProperty -Name $Action -Value $next -Force
            Save-Config $script:Config
            return
        }
        "IpPreference" {
            $current = [string]$script:Config.IpPreference
            $next = if ($current -eq "IPv6") { "IPv4" } else { "IPv6" }
            $script:Config | Add-Member -MemberType NoteProperty -Name "IpPreference" -Value $next -Force
            $script:DnsCache = [hashtable]::Synchronized(@{})
            Save-Config $script:Config
            return
        }
        "ClearNetworkCache" {
            $script:DnsCache = [hashtable]::Synchronized(@{})
            if ($script:Config.NetCache) { $script:Config.NetCache.ISP = "Loading..." }
            if (Test-Path $script:GeoCacheFile) {
                try { Remove-Item $script:GeoCacheFile -Force -ErrorAction SilentlyContinue } catch {}
            }
            Save-Config $script:Config
            return
        }
        "TlsMode" {
            $current = [string]$script:Config.TlsMode
            if ([string]::IsNullOrWhiteSpace($current)) { $current = "Auto" }
            switch ($current.ToUpperInvariant()) {
                "AUTO" { $next = "TLS12" }
                "TLS12" { $next = "TLS13" }
                default { $next = "Auto" }
            }
            $script:Config | Add-Member -MemberType NoteProperty -Name "TlsMode" -Value $next -Force
            Save-Config $script:Config
            return
        }
        "DebugLogEnabled" {
            $next = -not ($script:Config.DebugLogEnabled -eq $true)
            $script:Config | Add-Member -MemberType NoteProperty -Name "DebugLogEnabled" -Value $next -Force
            Save-Config $script:Config
            if ($next) {
                $script:DebugSessionHeaderWritten = $false
                Write-DebugLogSessionHeaderIfNeeded
            }
            return
        }
        "DebugLogFullIdentifiers" {
            $next = -not ($script:Config.DebugLogFullIdentifiers -eq $true)
            $script:Config | Add-Member -MemberType NoteProperty -Name "DebugLogFullIdentifiers" -Value $next -Force
            Save-Config $script:Config
            if (Test-DebugLogEnabled) {
                $script:DebugSessionHeaderWritten = $false
                Write-DebugLogSessionHeaderIfNeeded
            }
            return
        }
        "UseCustomTargets" {
            $next = -not ($script:Config.UseCustomTargets -eq $true)
            $script:Config | Add-Member -MemberType NoteProperty -Name "UseCustomTargets" -Value $next -Force
            Save-Config $script:Config
            Initialize-Targets
            return
        }
        "UiShowLatBars" {
            $current = $true
            if ($null -ne $script:Config.UiShowLatBars) { $current = [bool]$script:Config.UiShowLatBars }
            $script:Config | Add-Member -MemberType NoteProperty -Name "UiShowLatBars" -Value (-not $current) -Force
            Save-Config $script:Config
			Update-UiLatBarCache
            return
        }
        "GraphCharset" {
            $current = [string]$script:Config.GraphCharset
            $next = if ($current -eq "Blocks") { "Ascii" } else { "Blocks" }
            $script:Config | Add-Member -MemberType NoteProperty -Name "GraphCharset" -Value $next -Force
            Save-Config $script:Config
			Update-UiLatBarCache
            return
        }
        "GraphWidth" {
            $current = 10
            if ($script:Config.GraphWidth) { $current = [int]$script:Config.GraphWidth }
            $values = @(8, 12, 16)
            $index = [Array]::IndexOf($values, $current)
            $next = $values[($index + 1) % $values.Count]
            $script:Config | Add-Member -MemberType NoteProperty -Name "GraphWidth" -Value $next -Force
            Save-Config $script:Config
            return
        }
        "PathMaxHops" {
            $current = 15
            if ($script:Config.PathMaxHops) { $current = [int]$script:Config.PathMaxHops }
            $values = @(10, 15, 20)
            $index = [Array]::IndexOf($values, $current)
            $next = $values[($index + 1) % $values.Count]
            $script:Config | Add-Member -MemberType NoteProperty -Name "PathMaxHops" -Value $next -Force
            Save-Config $script:Config
            return
        }
        "PathSamples" {
            $current = 3
            if ($script:Config.PathSamples) { $current = [int]$script:Config.PathSamples }
            $values = @(1, 3, 5)
            $index = [Array]::IndexOf($values, $current)
            $next = $values[($index + 1) % $values.Count]
            $script:Config | Add-Member -MemberType NoteProperty -Name "PathSamples" -Value $next -Force
            Save-Config $script:Config
            return
        }
        "PathIntervalMs" {
            $current = 200
            if ($script:Config.PathIntervalMs) { $current = [int]$script:Config.PathIntervalMs }
            $values = @(100, 200, 300, 500)
            $index = [Array]::IndexOf($values, $current)
            $next = $values[($index + 1) % $values.Count]
            $script:Config | Add-Member -MemberType NoteProperty -Name "PathIntervalMs" -Value $next -Force
            Save-Config $script:Config
            return
        }
    }
}

function Read-SettingsMenuInput {
    while ($true) {
        if (Test-UiConsoleLayoutChanged) {
            return [PSCustomObject]@{ Resized = $true; Key = $null; WheelDelta = 0 }
        }

        try {
            if ('YtDpiConsoleMouse' -as [type]) {
                $wheel = [YtDpiConsoleMouse]::ReadWheelDelta()
                $click = Read-ConsoleMouseClick
                if ($null -ne $click) {
                    return [PSCustomObject]@{ Resized = $false; Key = $null; WheelDelta = $wheel; MouseX = $click.X; MouseY = $click.Y }
                }
                if ($wheel -ne 0) {
                    return [PSCustomObject]@{ Resized = $false; Key = $null; WheelDelta = $wheel; MouseX = -1; MouseY = -1 }
                }
            }
        } catch {}

        if ([Console]::KeyAvailable) {
            $key = [Console]::ReadKey($true)
            return [PSCustomObject]@{ Resized = $false; Key = $key; WheelDelta = 0 }
        }
        Start-Sleep -Milliseconds 40
    }
}

function Write-SettingsMenuItemAt {
    param(
        [Parameter(Mandatory=$true)]$Item,
        [int]$Index,
        [int]$SelectedIndex,
        [int]$Y,
        [int]$Width,
        [switch]$SelectionOnly
    )

    if ($Y -lt 0 -or $Y -ge [Console]::WindowHeight) { return }
    $safeWidth = [Math]::Max(1, [Math]::Min($Width, [Console]::WindowWidth - 1))
    $value = Get-SettingsMenuItemValue -Action $Item.Action
    $prefix = if ($Index -eq $SelectedIndex) { '  > ' } else { '    ' }
    $name = [string]$Item.Name
    $valueText = '  [' + [string]$value + ']'
    $description = '      ' + [string]$Item.Description
    $maxName = [Math]::Max(8, $safeWidth - $prefix.Length - $valueText.Length - 2)
    if ($name.Length -gt $maxName) { $name = $name.Substring(0, $maxName - 1) + '…' }
    $maxDescription = [Math]::Max(1, $safeWidth - 1)
    if ($description.Length -gt $maxDescription) { $description = $description.Substring(0, $maxDescription - 1) + '…' }

    try {
        # Перезаписываем строку целиком за один проход. Не очищаем её пробелами
        # перед выводом: это и создавало заметную вспышку при каждом перемещении.
        [Console]::SetCursorPosition(0, $Y)
        [Console]::BackgroundColor = 'Black'
        [Console]::ForegroundColor = if ($Index -eq $SelectedIndex) { 'Yellow' } else { 'White' }
        [Console]::Write($prefix + $name)
        [Console]::ForegroundColor = if ($value -eq 'ВКЛ') { 'Green' } elseif ($value -like 'ВЫКЛ*') { 'DarkGray' } else { 'Cyan' }
        [Console]::Write($valueText)
        $lineLength = $prefix.Length + $name.Length + $valueText.Length
        if ($lineLength -lt $safeWidth) { [Console]::Write((' ' * ($safeWidth - $lineLength))) }

        if (-not $SelectionOnly) {
            if (($Y + 1) -lt [Console]::WindowHeight) {
                [Console]::SetCursorPosition(0, $Y + 1)
                [Console]::ForegroundColor = 'DarkGray'
                [Console]::Write($description.PadRight($safeWidth))
            }
            if (($Y + 2) -lt [Console]::WindowHeight) {
                [Console]::SetCursorPosition(0, $Y + 2)
                [Console]::ForegroundColor = 'Black'
                [Console]::Write((' ' * $safeWidth))
            }
        }
        [Console]::BackgroundColor = 'Black'
    } catch {}
}

function Write-SettingsCategoryAt {
    param($Category, [int]$Index, [int]$SelectedIndex, [int]$Y, [int]$Width)
    if ($Y -lt 0 -or $Y -ge [Console]::WindowHeight) { return }
    $safeWidth = [Math]::Max(1, [Math]::Min($Width, [Console]::WindowWidth - 1))
    $prefix = if ($Index -eq $SelectedIndex) { '  > ' } else { '    ' }
    $line = ($prefix + [string]$Category.Name)
    if ($line.Length -gt $safeWidth) { $line = $line.Substring(0, $safeWidth) }
    try {
        [Console]::SetCursorPosition(0, $Y)
        [Console]::BackgroundColor = 'Black'
        [Console]::ForegroundColor = if ($Index -eq $SelectedIndex) { 'Yellow' } else { 'White' }
        [Console]::Write($line.PadRight($safeWidth))
    } catch {}
}

function Show-SettingsMenu {
    $categories = @(Get-SettingsMenuCategories)
    $categoryIndex = 0
    $activeCategory = $null
    $selectedIndex = 0
    $scrollOffset = 0
    $notice = ''
    $noticeColor = 'Green'
    $oldBufferHeight = [Console]::BufferHeight
    $forceRedraw = $true
    $itemsStartY = 0
    $categoriesStartY = 0
    $footerY = 0
    $visibleRows = 1
    $items = @()
    $lastWidth = 0
    $lastHeight = 0

    try {
        try {
            $requiredBuffer = [Math]::Max(80, [Console]::WindowHeight + 20)
            if ([Console]::BufferHeight -lt $requiredBuffer) { [Console]::BufferHeight = $requiredBuffer }
        } catch {}
        Initialize-ConsoleMouseInput

        while ($true) {
            if (Test-UiConsoleLayoutChanged) { $forceRedraw = $true }
            $width = [Math]::Max(40, [Console]::WindowWidth)
            if ($width -gt 100) { $width = 100 }
            $height = [Console]::WindowHeight

            if ($forceRedraw) {
                [Console]::Clear()
                [Console]::CursorVisible = $false
                $rule = '═' * $width
                Write-Host "`n $rule" -ForegroundColor Cyan
                Write-Host (Get-PaddedCenter 'НАСТРОЙКИ YT-DPI' $width) -ForegroundColor Yellow
                if ($null -eq $activeCategory) {
                    Write-Host (Get-PaddedCenter 'Выберите раздел' $width) -ForegroundColor Gray
                } else {
                    $categoryName = ($categories | Where-Object { $_.Id -eq $activeCategory } | Select-Object -First 1).Name
                    Write-Host (Get-PaddedCenter "$categoryName  /  раздел $($categoryIndex + 1) из $($categories.Count)" $width) -ForegroundColor Gray
                }
                Write-Host " $rule" -ForegroundColor Cyan

                if ($null -eq $activeCategory) {
                    $categoriesStartY = [Console]::CursorTop
                    for ($i = 0; $i -lt $categories.Count; $i++) {
                        $category = $categories[$i]
                        $prefix = if ($i -eq $categoryIndex) { '  > ' } else { '    ' }
                        $color = if ($i -eq $categoryIndex) { 'Yellow' } else { 'White' }
                        Write-Host ($prefix + $category.Name) -ForegroundColor $color
                        Write-Host ('      ' + $category.Description) -ForegroundColor DarkGray
                    }
                    Write-Host "`n $rule" -ForegroundColor Cyan
                    $categoriesBackRow = [Console]::CursorTop
                    Write-Host ' ↑↓ Выбор раздела   Enter Открыть     [Esc] НАЗАД' -ForegroundColor Green
                } else {
                    $items = @(Get-SettingsMenuItems -CategoryId $activeCategory)
                    $visibleRows = [Math]::Max(1, [int][Math]::Floor(($height - 13) / 3.0))
                    if ($selectedIndex -lt 0) { $selectedIndex = 0 }
                    if ($selectedIndex -ge $items.Count) { $selectedIndex = [Math]::Max(0, $items.Count - 1) }
                    if ($selectedIndex -lt $scrollOffset) { $scrollOffset = $selectedIndex }
                    if ($selectedIndex -ge ($scrollOffset + $visibleRows)) { $scrollOffset = $selectedIndex - $visibleRows + 1 }
                    $maxOffset = [Math]::Max(0, $items.Count - $visibleRows)
                    $scrollOffset = [Math]::Max(0, [Math]::Min($scrollOffset, $maxOffset))
                    Write-Host "`n  ПАРАМЕТРЫ РАЗДЕЛА" -ForegroundColor White
                    $itemsStartY = [Console]::CursorTop
                    $lastIndex = [Math]::Min($items.Count - 1, $scrollOffset + $visibleRows - 1)
                    for ($i = $scrollOffset; $i -le $lastIndex; $i++) {
                        Write-SettingsMenuItemAt -Item $items[$i] -Index $i -SelectedIndex $selectedIndex -Y ($itemsStartY + (($i - $scrollOffset) * 3)) -Width $width
                    }
                    $footerY = $itemsStartY + ($visibleRows * 3)
                    $lastWidth = $width
                    $lastHeight = $height
                    Write-SettingsMenuFooter -Items $items -ScrollOffset $scrollOffset -VisibleRows $visibleRows -FooterY $footerY -Notice $notice -NoticeColor $noticeColor -Width $width
                }
                Update-UiConsoleSnapshot
                $forceRedraw = $false
            }

            $menuInput = Read-SettingsMenuInput
            if ($menuInput.Resized) { $forceRedraw = $true; continue }

            # Mouse hit-testing: category labels/descriptions and setting rows are clickable.
            if ($null -ne $menuInput.MouseY -and $menuInput.MouseY -ge 0 -and $menuInput.MouseX -ge 0) {
                if ($null -eq $activeCategory) {
                    for ($mi = 0; $mi -lt $categories.Count; $mi++) {
                        $rowTop = $categoriesStartY + ($mi * 2)
                        if ($menuInput.MouseY -ge $rowTop -and $menuInput.MouseY -le ($rowTop + 1)) {
                            $categoryIndex = $mi
                            $activeCategory = $categories[$mi].Id
                            $selectedIndex = 0; $scrollOffset = 0; $forceRedraw = $true
                            break
                        }
                    }
                    if ($forceRedraw) { continue }
                } else {
                    if ($menuInput.MouseY -eq ($footerY + 3)) {
                        $activeCategory = $null
                        $selectedIndex = 0; $scrollOffset = 0; $forceRedraw = $true
                        continue
                    }
                    $items = @(Get-SettingsMenuItems -CategoryId $activeCategory)
                    for ($mi = $scrollOffset; $mi -lt [Math]::Min($items.Count, $scrollOffset + $visibleRows); $mi++) {
                        $rowTop = $itemsStartY + (($mi - $scrollOffset) * 3)
                        if ($menuInput.MouseY -ge $rowTop -and $menuInput.MouseY -le ($rowTop + 1)) {
                            $selectedIndex = $mi
                            $selectedItem = $items[$mi]
                            if ($selectedItem.Action -eq 'ExportTargets') {
                                [Console]::SetCursorPosition(0, [Math]::Max(0, [Console]::WindowHeight - 2))
                                Write-Host 'Перезаписать targets.txt встроенным списком? [Y/N] ' -NoNewline -ForegroundColor Yellow
                                $confirm = Read-MenuKeyOrResize
                                if (-not $confirm.Resized -and $confirm.KeyChar -in @('y','Y','н','Н')) {
                                    try {
                                        $targetsFile = Join-Path (Split-Path -Parent $script:OriginalFilePath) 'targets.txt'
                                        $exportList = @($script:BaseTargets)
                                        if ($exportList.Count -eq 0) { throw 'Список целей пуст.' }
                                        [System.IO.File]::WriteAllLines($targetsFile, $exportList, [System.Text.UTF8Encoding]::new($false))
                                        $script:Config | Add-Member -MemberType NoteProperty -Name 'UseCustomTargets' -Value $true -Force
                                        Save-Config $script:Config; Initialize-Targets
                                        $notice = "Готово: экспортировано $($exportList.Count) целей."; $noticeColor = 'Green'
                                    } catch { $notice = "Ошибка экспорта: $($_.Exception.Message)"; $noticeColor = 'Red' }
                                }
                            } else {
                                try { Invoke-SettingsMenuItem -Action $selectedItem.Action; $notice = if ($selectedItem.Action -eq 'ClearNetworkCache') { 'Сетевой кэш очищен.' } else { 'Настройка сохранена.' }; $noticeColor = 'Green' }
                                catch { $notice = "Не удалось изменить настройку: $($_.Exception.Message)"; $noticeColor = 'Red' }
                            }
                            $forceRedraw = $true
                            break
                        }
                    }
                    if ($forceRedraw) { continue }
                }
            }

            if ($null -eq $activeCategory) {
                # Зелёная кнопка [Esc] НАЗАД возвращает из настроек на главный экран.
                if ($null -ne $menuInput.MouseY -and (Test-ConsoleClickOnRow -Click ([PSCustomObject]@{X=$menuInput.MouseX;Y=$menuInput.MouseY}) -Row $categoriesBackRow -StartX 2 -Length 64)) {
                    break
                }
                $oldCategoryIndex = $categoryIndex
                if ($menuInput.WheelDelta -ne 0) {
                    $direction = if ($menuInput.WheelDelta -gt 0) { -1 } else { 1 }
                    $categoryIndex = [Math]::Max(0, [Math]::Min($categories.Count - 1, $categoryIndex + $direction))
                } else {
                    $key = $menuInput.Key
                    if ($key.Key -eq [ConsoleKey]::UpArrow) { $categoryIndex = [Math]::Max(0, $categoryIndex - 1) }
                    elseif ($key.Key -eq [ConsoleKey]::DownArrow) { $categoryIndex = [Math]::Min($categories.Count - 1, $categoryIndex + 1) }
                    elseif ($key.Key -eq [ConsoleKey]::Home) { $categoryIndex = 0 }
                    elseif ($key.Key -eq [ConsoleKey]::End) { $categoryIndex = $categories.Count - 1 }
                    elseif ($key.Key -eq [ConsoleKey]::Enter) {
                        $activeCategory = $categories[$categoryIndex].Id
                        $selectedIndex = 0
                        $scrollOffset = 0
                        $forceRedraw = $true
                    }
                    elseif ($key.Key -eq [ConsoleKey]::Escape -or $key.KeyChar -eq '0') { break }
                }
                if ($oldCategoryIndex -ne $categoryIndex) {
                    Write-SettingsCategoryAt -Category $categories[$oldCategoryIndex] -Index $oldCategoryIndex -SelectedIndex $categoryIndex -Y ($categoriesStartY + ($oldCategoryIndex * 2)) -Width $width
                    Write-SettingsCategoryAt -Category $categories[$categoryIndex] -Index $categoryIndex -SelectedIndex $categoryIndex -Y ($categoriesStartY + ($categoryIndex * 2)) -Width $width
                }
                continue
            }

            $items = @(Get-SettingsMenuItems -CategoryId $activeCategory)
            $oldSelectedIndex = $selectedIndex
            $oldScrollOffset = $scrollOffset
            $actionTaken = $false
            if ($menuInput.WheelDelta -ne 0) {
                $notches = [int][Math]::Truncate($menuInput.WheelDelta / 120.0)
                if ($notches -eq 0) { $notches = if ($menuInput.WheelDelta -gt 0) { 1 } else { -1 } }
                $selectedIndex = [Math]::Max(0, [Math]::Min($items.Count - 1, $selectedIndex - ($notches * 3)))
            } else {
                $key = $menuInput.Key
                if ($key.Key -eq [ConsoleKey]::UpArrow) { $selectedIndex = [Math]::Max(0, $selectedIndex - 1) }
                elseif ($key.Key -eq [ConsoleKey]::DownArrow) { $selectedIndex = [Math]::Min($items.Count - 1, $selectedIndex + 1) }
                elseif ($key.Key -eq [ConsoleKey]::PageUp) {
                    $pageStep = [Math]::Max(1, [int][Math]::Floor(($height - 13) / 3.0))
                    $selectedIndex = [Math]::Max(0, $selectedIndex - $pageStep)
                }
                elseif ($key.Key -eq [ConsoleKey]::PageDown) {
                    $pageStep = [Math]::Max(1, [int][Math]::Floor(($height - 13) / 3.0))
                    $selectedIndex = [Math]::Min($items.Count - 1, $selectedIndex + $pageStep)
                }
                elseif ($key.Key -eq [ConsoleKey]::Home) { $selectedIndex = 0 }
                elseif ($key.Key -eq [ConsoleKey]::End) { $selectedIndex = [Math]::Max(0, $items.Count - 1) }
                elseif ($key.Key -eq [ConsoleKey]::Escape) {
                    $activeCategory = $null
                    $scrollOffset = 0
                    $forceRedraw = $true
                    continue
                }
                elseif ($key.Key -eq [ConsoleKey]::Enter -or $key.Key -eq [ConsoleKey]::Spacebar) {
                    $selectedItem = $items[$selectedIndex]
                    if ($selectedItem.Action -eq 'ExportTargets') {
                        [Console]::SetCursorPosition(0, [Math]::Max(0, [Console]::WindowHeight - 2))
                        Write-Host 'Перезаписать targets.txt встроенным списком? [Y/N] ' -NoNewline -ForegroundColor Yellow
                        $confirm = Read-MenuKeyOrResize
                        if ($confirm.Resized) { $forceRedraw = $true; continue }
                        if ($confirm.KeyChar -notin @('y', 'Y', 'н', 'Н')) { $forceRedraw = $true; continue }
                        try {
                            $parentDir = Split-Path -Parent $script:OriginalFilePath
                            $targetsFile = Join-Path $parentDir 'targets.txt'
                            $exportList = @($script:BaseTargets)
                            if ($exportList.Count -eq 0) { throw 'Список целей пуст.' }
                            [System.IO.File]::WriteAllLines($targetsFile, $exportList, [System.Text.UTF8Encoding]::new($false))
                            $script:Config | Add-Member -MemberType NoteProperty -Name 'UseCustomTargets' -Value $true -Force
                            Save-Config $script:Config
                            Initialize-Targets
                            $notice = "Готово: экспортировано $($exportList.Count) целей. targets.txt включён."
                            $noticeColor = 'Green'
                            Write-DebugLog "Экспортировано $($exportList.Count) целей в $targetsFile" 'INFO'
                        } catch {
                            $notice = "Ошибка экспорта: $($_.Exception.Message)"
                            $noticeColor = 'Red'
                            Write-DebugLog "Ошибка экспорта целей: $($_.Exception.Message)" 'ERROR'
                        }
                    } else {
                        try {
                            Invoke-SettingsMenuItem -Action $selectedItem.Action
                            if ($selectedItem.Action -eq 'ClearNetworkCache') { $notice = 'Сетевой кэш очищен.' }
                            else { $notice = 'Настройка сохранена.' }
                            $noticeColor = 'Green'
                        } catch {
                            $notice = "Не удалось изменить настройку: $($_.Exception.Message)"
                            $noticeColor = 'Red'
                            Write-DebugLog "Ошибка настройки '$($selectedItem.Action)': $($_.Exception.Message)" 'ERROR'
                        }
                    }
                    $actionTaken = $true
                    if ($selectedItem.Action -eq 'ExportTargets') {
                        $forceRedraw = $true
                        continue
                    }
                }
            }

            if ($selectedIndex -lt $scrollOffset) { $scrollOffset = $selectedIndex }
            if ($selectedIndex -ge ($scrollOffset + $visibleRows)) { $scrollOffset = $selectedIndex - $visibleRows + 1 }
            $maxOffset = [Math]::Max(0, $items.Count - $visibleRows)
            $scrollOffset = [Math]::Max(0, [Math]::Min($scrollOffset, $maxOffset))

            if ($scrollOffset -ne $oldScrollOffset) {
                $lastIndex = [Math]::Min($items.Count - 1, $scrollOffset + $visibleRows - 1)
                for ($i = $scrollOffset; $i -le $lastIndex; $i++) {
                    Write-SettingsMenuItemAt -Item $items[$i] -Index $i -SelectedIndex $selectedIndex -Y ($itemsStartY + (($i - $scrollOffset) * 3)) -Width $lastWidth
                }
                Write-SettingsMenuFooter -Items $items -ScrollOffset $scrollOffset -VisibleRows $visibleRows -FooterY $footerY -Notice $notice -NoticeColor $noticeColor -Width $lastWidth
            } elseif ($selectedIndex -ne $oldSelectedIndex -or $actionTaken) {
                if ($oldSelectedIndex -ge $scrollOffset -and $oldSelectedIndex -lt ($scrollOffset + $visibleRows)) {
                    Write-SettingsMenuItemAt -Item $items[$oldSelectedIndex] -Index $oldSelectedIndex -SelectedIndex $selectedIndex -Y ($itemsStartY + (($oldSelectedIndex - $scrollOffset) * 3)) -Width $lastWidth -SelectionOnly
                }
                if ($selectedIndex -ge $scrollOffset -and $selectedIndex -lt ($scrollOffset + $visibleRows)) {
                    if ($actionTaken) {
                        Write-SettingsMenuItemAt -Item $items[$selectedIndex] -Index $selectedIndex -SelectedIndex $selectedIndex -Y ($itemsStartY + (($selectedIndex - $scrollOffset) * 3)) -Width $lastWidth
                    } else {
                        Write-SettingsMenuItemAt -Item $items[$selectedIndex] -Index $selectedIndex -SelectedIndex $selectedIndex -Y ($itemsStartY + (($selectedIndex - $scrollOffset) * 3)) -Width $lastWidth -SelectionOnly
                    }
                }
                if ($actionTaken) {
                    Write-SettingsMenuFooter -Items $items -ScrollOffset $scrollOffset -VisibleRows $visibleRows -FooterY $footerY -Notice $notice -NoticeColor $noticeColor -Width $lastWidth
                }
            }
        }
    } finally {
        try { [Console]::BufferHeight = $oldBufferHeight } catch {}
        [Console]::ResetColor()
    }
}

function Write-SettingsMenuFooter {
    param($Items, [int]$ScrollOffset, [int]$VisibleRows, [int]$FooterY, [string]$Notice, [string]$NoticeColor, [int]$Width)
    $safeWidth = [Math]::Max(1, [Math]::Min($Width, [Console]::WindowWidth - 1))
    $totalRows = @($Items).Count
    $lastIndex = [Math]::Min($totalRows - 1, $ScrollOffset + $VisibleRows - 1)
    $lines = @()
    if ($totalRows -gt $VisibleRows) {
        $scrollPercent = [int][Math]::Round((($ScrollOffset + 1) / [double]$totalRows) * 100)
        $lines += @{ Text = "  Прокрутка: $($ScrollOffset + 1)–$($lastIndex + 1) из $totalRows  ($scrollPercent%)"; Color = 'DarkGray' }
    } else { $lines += @{ Text = ''; Color = 'DarkGray' } }
    if (-not [string]::IsNullOrWhiteSpace($Notice)) { $lines += @{ Text = '  ' + $Notice; Color = $NoticeColor } }
    else { $lines += @{ Text = ''; Color = 'DarkGray' } }
    $lines += @{ Text = ' ↑↓ Выбор   Enter/Space Изменить   Колесо / PgUp / PgDn Прокрутка'; Color = 'Gray' }
    $lines += @{ Text = ' [Esc] НАЗАД К РАЗДЕЛАМ'; Color = 'Green' }
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $y = $FooterY + $i
        if ($y -lt 0 -or $y -ge [Console]::WindowHeight) { continue }
        $line = [string]$lines[$i].Text
        if ($line.Length -gt $safeWidth) { $line = $line.Substring(0, $safeWidth) }
        try {
            [Console]::SetCursorPosition(0, $y)
            [Console]::BackgroundColor = 'Black'
            [Console]::ForegroundColor = [string]$lines[$i].Color
            [Console]::Write($line.PadRight($safeWidth))
        } catch {}
    }
    [Console]::BackgroundColor = 'Black'
}

function Copy-ProxyConfigSnapshot {
    return @{
        Enabled = [bool]$global:ProxyConfig.Enabled
        Type    = [string]$global:ProxyConfig.Type
        Host    = [string]$global:ProxyConfig.Host
        Port    = [int]$global:ProxyConfig.Port
        User    = [string]$global:ProxyConfig.User
        Pass    = [string]$global:ProxyConfig.Pass
    }
}

function Restore-ProxyConfigSnapshot($snap) {
    if (-not $snap) { return }
    $global:ProxyConfig.Enabled = $snap.Enabled
    $global:ProxyConfig.Type = $snap.Type
    $global:ProxyConfig.Host = $snap.Host
    $global:ProxyConfig.Port = $snap.Port
    $global:ProxyConfig.User = $snap.User
    $global:ProxyConfig.Pass = $snap.Pass
}

function Read-ProxyMenuDigitKey {
    param([int]$BackRow = -1)
    while ($true) {
        if (Test-UiConsoleLayoutChanged) { return [PSCustomObject]@{ Kind = "Resize" } }
        try {
            if ('YtDpiConsoleMouse' -as [type]) {
                $null = [YtDpiConsoleMouse]::ReadWheelDelta()
                $click = Read-ConsoleMouseClick
                if ($null -ne $click) {
                    if (Test-ConsoleClickOnRow -Click $click -Row $BackRow -StartX 2 -Length 38) {
                        return [PSCustomObject]@{ Kind = "Exit" }
                    }
                    $historyCount = @($script:Config.ProxyHistory).Count
                    $digit = 0
                    if ($click.Y -ge 9 -and $click.Y -le 12) { $digit = $click.Y - 8 }
                    elseif ($click.Y -ge 15 -and $click.Y -lt (15 + $historyCount)) { $digit = 5 + ($click.Y - 15) }
                    if ($digit -ge 0 -and $digit -le (4 + $historyCount)) {
                        return [PSCustomObject]@{ Kind = "Digit"; Digit = [int]$digit }
                    }
                }
            }
        } catch { }
        if ([Console]::KeyAvailable) {
            $mk = [Console]::ReadKey($true)
            if ($mk.Key -eq [ConsoleKey]::Escape) { return [PSCustomObject]@{ Kind = "Exit" } }
            $k = $mk.Key
            if ($k -ge [ConsoleKey]::D0 -and $k -le [ConsoleKey]::D9) { return [PSCustomObject]@{ Kind = "Digit"; Digit = [int]($k - [ConsoleKey]::D0) } }
            if ($k -ge [ConsoleKey]::NumPad0 -and $k -le [ConsoleKey]::NumPad9) { return [PSCustomObject]@{ Kind = "Digit"; Digit = [int]($k - [ConsoleKey]::NumPad0) } }
        }
        Start-Sleep -Milliseconds 40
    }
}

function Invoke-ProxyMenuActivateHistoryIndex {
    param([int]$Index, [array]$History)

    $historyEntry = $History[$Index]
    Write-DebugLog "Show-ProxyMenu: Выбран прокси из истории [#$($Index + 1)]"
    if ($historyEntry -match '^(?i)(http|socks5)://(?:([^:]+):\*\*\*\*\*@)?([^:]+):(\d+)$') {
        $proto = $matches[1].ToUpper()
        $user = if ($matches[2]) { $matches[2] } else { "" }
        $proxyHost = $matches[3]
        $port = [int]$matches[4]
        $pass = ""
        if ($user) {
            Write-Host "`n  [i] Прокси с аутентификацией. Введите пароль (Esc — отмена):" -ForegroundColor Yellow
            [Console]::CursorVisible = $false
            $passInput = Read-MenuLineOrResize
            if ($passInput.Resized) {
                Show-ProxyMenu
                return
            }
            if ($passInput.Cancelled) {
                Write-Host "  [i] Отмена." -ForegroundColor DarkGray
                Start-Sleep -Milliseconds 800
                Show-ProxyMenu
                return
            }
            $pass = $passInput.Text
            [Console]::CursorVisible = $false
        }
        $snapBefore = Copy-ProxyConfigSnapshot
        $global:ProxyConfig.Enabled = $true
        $global:ProxyConfig.Type = $proto
        $global:ProxyConfig.Host = $proxyHost
        $global:ProxyConfig.Port = $port
        $global:ProxyConfig.User = $user
        $global:ProxyConfig.Pass = $pass
        Write-Host "`n  [WAIT] Проверка работоспособности прокси..." -ForegroundColor Yellow
        $testResult = Test-ProxyQuickConnection $global:ProxyConfig
        if ($testResult.Success) {
            Write-Host "  [OK] Прокси работает! (задержка: $($testResult.Latency) мс)" -ForegroundColor Green
            Write-Host "  [OK] Тип: $($global:ProxyConfig.Type)" -ForegroundColor Green
            if ($user) {
                Write-Host "  [OK] Аутентификация настроена" -ForegroundColor Green
            }
            Add-ToProxyHistory $global:ProxyConfig
            Save-Config $script:Config
            Start-Sleep -Seconds 2
            return
        }
        Restore-ProxyConfigSnapshot $snapBefore
        Save-Config $script:Config
        Write-Host "  [FAIL] Прокси НЕ РАБОТАЕТ: $($testResult.Error)" -ForegroundColor Red
        Write-Host "  [i] Предыдущие настройки прокси восстановлены." -ForegroundColor Gray
        Start-Sleep -Seconds 2
        Show-ProxyMenu
        return
    }
    Write-Host "`n  [FAIL] Не удалось распарсить запись истории." -ForegroundColor Red
    Start-Sleep -Seconds 2
    Show-ProxyMenu
}

function Invoke-ProxyMenuManualString {
    param([string]$RawInput)

    $userInput = $RawInput.Trim()
    if ([string]::IsNullOrWhiteSpace($userInput)) {
        Write-Host "`n  [i] Пустой ввод — отмена." -ForegroundColor DarkGray
        Start-Sleep -Seconds 1
        Show-ProxyMenu
        return
    }

    Write-DebugLog "Show-ProxyMenu: Парсинг нового прокси '$userInput'"

    $proxyType = "AUTO"
    $user = ""
    $pass = ""
    $proxyHost = ""
    $port = 0

    if ($userInput -match '^(?i)(http|socks5)://') {
        $protocol = $matches[1].ToUpper()
        $proxyType = $protocol
        $userInput = $userInput -replace '^(?i)(http|socks5)://', ''
        Write-DebugLog "Show-ProxyMenu: Обнаружен протокол $proxyType, остаток = '$userInput'"
    }

    if ($userInput -match '^([^@]+)@') {
        $authPart = $matches[1]
        $userInput = $userInput -replace '^[^@]+@', ''
        Write-DebugLog "Show-ProxyMenu: Обнаружена аутентификация, authPart = '$authPart'"
        if ($authPart -match '^([^:]+):(.+)$') {
            $user = $matches[1]
            $pass = $matches[2]
            Write-DebugLog "Show-ProxyMenu: User = '$user', Pass = '***'"
        } else {
            Write-DebugLog "Show-ProxyMenu: Ошибка формата аутентификации"
            Write-Host "`n  [FAIL] Неверный формат аутентификации! Используйте user:pass@host:port" -ForegroundColor Red
            Start-Sleep -Seconds 3
            Show-ProxyMenu
            return
        }
    }

    $lastColon = $userInput.LastIndexOf(':')
    if ($lastColon -le 0) {
        Write-DebugLog "Show-ProxyMenu: Не найдено двоеточие в '$userInput'"
        Write-Host "`n  [FAIL] Неверный формат! Используйте host:port (например 127.0.0.1:1080)" -ForegroundColor Red
        Start-Sleep -Seconds 3
        Show-ProxyMenu
        return
    }

    $proxyHost = $userInput.Substring(0, $lastColon)
    $portStr = $userInput.Substring($lastColon + 1)

    Write-DebugLog "Show-ProxyMenu: Host = '$proxyHost', PortStr = '$portStr'"

    if (-not [int]::TryParse($portStr, [ref]$port)) {
        Write-DebugLog "Show-ProxyMenu: Не удалось распарсить порт"
        Write-Host "`n  [FAIL] Неверный формат порта! Порт должен быть числом (1-65535)" -ForegroundColor Red
        Start-Sleep -Seconds 3
        Show-ProxyMenu
        return
    }

    if ($port -lt 1 -or $port -gt 65535) {
        Write-DebugLog "Show-ProxyMenu: Порт вне диапазона: $port"
        Write-Host "`n  [FAIL] Порт должен быть в диапазоне 1-65535" -ForegroundColor Red
        Start-Sleep -Seconds 3
        Show-ProxyMenu
        return
    }

    if ([string]::IsNullOrEmpty($proxyHost)) {
        Write-DebugLog "Show-ProxyMenu: Пустой хост"
        Write-Host "`n  [FAIL] Хост не указан" -ForegroundColor Red
        Start-Sleep -Seconds 3
        Show-ProxyMenu
        return
    }

    Write-DebugLog "Show-ProxyMenu: Парсинг успешен! Host='$proxyHost', Port=$port, Type=$proxyType, User='$user'"

    Write-Host "`n  [WAIT] Проверка работоспособности прокси..." -ForegroundColor Yellow

    if ($proxyType -eq "AUTO") {
        Write-DebugLog "Show-ProxyMenu: Определяем тип прокси для $proxyHost`:$port"
        $detected = Detect-ProxyType $proxyHost $port
        if ($detected.Type -eq "UNKNOWN") {
            Write-Host "`n  [FAIL] Не удалось определить тип прокси. Укажите явно: http://$proxyHost`:$port или socks5://$proxyHost`:$port" -ForegroundColor Red
            Start-Sleep -Seconds 3
            Show-ProxyMenu
            return
        }
        $proxyType = $detected.Type
        Write-DebugLog "Show-ProxyMenu: Определен тип = $proxyType"
    }

    $snapBefore = Copy-ProxyConfigSnapshot

    $global:ProxyConfig.Enabled = $true
    $global:ProxyConfig.Type = $proxyType
    $global:ProxyConfig.Host = $proxyHost
    $global:ProxyConfig.Port = $port
    $global:ProxyConfig.User = $user
    $global:ProxyConfig.Pass = $pass

    $testResult = Test-ProxyQuickConnection $global:ProxyConfig

    if ($testResult.Success) {
        Write-Host "  [OK] Прокси работает! (задержка: $($testResult.Latency) мс)" -ForegroundColor Green
        Write-Host "  [OK] Тип: $($global:ProxyConfig.Type)" -ForegroundColor Green
        if ($global:ProxyConfig.User) {
            Write-Host "  [OK] Аутентификация настроена" -ForegroundColor Green
        }
        Add-ToProxyHistory $global:ProxyConfig
        Save-Config $script:Config
        Start-Sleep -Seconds 2
    } else {
        Restore-ProxyConfigSnapshot $snapBefore
        Save-Config $script:Config
        Write-Host "  [FAIL] Прокси НЕ РАБОТАЕТ: $($testResult.Error)" -ForegroundColor Red
        Write-Host "  [i] Предыдущие настройки восстановлены. Проверьте адрес, порт или укажите тип явно (socks5://…)." -ForegroundColor Gray
        Start-Sleep -Seconds 3
        Show-ProxyMenu
    }
}

function Show-ProxyMenu {
    [Console]::Clear()
    $w = [Console]::WindowWidth
    if ($w -gt 100) { $w = 100 }
    $line = "═" * $w
    $dash = "─" * $w

    $history = @($script:Config.ProxyHistory)
    $histBase = 5
    $maxChoice = 4 + $history.Count

    Write-Host "`n $line" -ForegroundColor Cyan
    Write-Host (Get-PaddedCenter "НАСТРОЙКА ПРОКСИ" $w) -ForegroundColor Yellow
    Write-Host " $line" -ForegroundColor Cyan

    if ($global:ProxyConfig.Enabled) {
        Write-Host "`n  ТЕКУЩИЙ ПРОКСИ: " -NoNewline -ForegroundColor White
        Write-Host "$($global:ProxyConfig.Type)://" -NoNewline -ForegroundColor Green
        if ($global:ProxyConfig.User) {
            Write-Host "$($global:ProxyConfig.User):*****@" -NoNewline -ForegroundColor DarkYellow
        }
        Write-Host "$($global:ProxyConfig.Host):$($global:ProxyConfig.Port)" -ForegroundColor Green
    } else {
        Write-Host "`n  ТЕКУЩИЙ ПРОКСИ: " -NoNewline -ForegroundColor White
        Write-Host "ОТКЛЮЧЕН" -ForegroundColor Red
    }

    Write-Host "`n $dash" -ForegroundColor Gray
    Write-Host "  ДЕЙСТВИЯ:" -ForegroundColor White
    Write-Host "    1 — Проверить текущий прокси (полный тест)" -ForegroundColor Gray
    Write-Host "    2 — Выключить прокси и сбросить адрес" -ForegroundColor Gray
    Write-Host "    3 — Очистить историю (подтверждение Y/N)" -ForegroundColor Gray
    Write-Host "    4 — Ввести новый адрес прокси" -ForegroundColor Gray

    if ($history.Count -gt 0) {
        Write-Host "`n  ИЗ ИСТОРИИ:" -ForegroundColor Cyan
        for ($i = 0; $i -lt $history.Count; $i++) {
            $mn = $histBase + $i
            $suffix = if ($i -eq 0) { "  (последний)" } else { "" }
            Write-Host "    $mn — $($history[$i])$suffix" -ForegroundColor Gray
        }
    }

    Write-Host "`n  П.4: host:port · http://host:port · socks5://host:port · user:pass@host:port" -ForegroundColor DarkGray
    Write-Host "  Пример: " -NoNewline -ForegroundColor DarkGray
    Write-Host "127.0.0.1:1080" -ForegroundColor Cyan -NoNewline
    Write-Host " (SOCKS), " -NoNewline -ForegroundColor DarkGray
    Write-Host ":8080" -ForegroundColor Cyan -NoNewline
    Write-Host " часто HTTP" -ForegroundColor DarkGray

    Write-Host "`n    0 или Esc — выход в главное меню" -ForegroundColor DarkGray
    $proxyBackRow = [Console]::CursorTop
    Write-Host "    [Esc] НАЗАД В ГЛАВНОЕ МЕНЮ" -ForegroundColor Green

    Write-Host "`n $dash" -ForegroundColor Gray

    Update-UiConsoleSnapshot
    [Console]::ForegroundColor = "White"
    [Console]::CursorVisible = $false
    Clear-KeyBuffer

    $rk = Read-ProxyMenuDigitKey -BackRow $proxyBackRow
    if ($rk.Kind -eq "Resize") {
        Show-ProxyMenu
        return
    }
    if ($rk.Kind -eq "Exit") {
        Write-DebugLog "Show-ProxyMenu: выход по Esc"
        return
    }

    $d = $rk.Digit
    if ($d -eq 0) {
        return
    }

    if ($d -lt 1 -or $d -gt $maxChoice) {
        Write-Host "`n  [i] Нажмите цифру от 0 до $maxChoice." -ForegroundColor Yellow
        Start-Sleep -Seconds 1
        Show-ProxyMenu
        return
    }

    if ($d -eq 1) {
        if (-not $global:ProxyConfig.Enabled) {
            Write-Host "`n  [i] Сначала задайте прокси: пункт 4 или $($histBase)…$maxChoice из истории." -ForegroundColor Yellow
            Start-Sleep -Seconds 2
            Show-ProxyMenu
            return
        }
        Test-ProxyConnection
        Show-ProxyMenu
        return
    }

    if ($d -eq 2) {
        $global:ProxyConfig.Enabled = $false
        $global:ProxyConfig.User = ""
        $global:ProxyConfig.Pass = ""
        $global:ProxyConfig.Host = ""
        $global:ProxyConfig.Port = 0
        $global:ProxyConfig.Type = "HTTP"
        Write-Host "`n  [OK] Прокси выключен, адрес сброшен." -ForegroundColor Green
        Save-Config $script:Config
        Start-Sleep -Seconds 1
        return
    }

    if ($d -eq 3) {
        if ($history.Count -eq 0) {
            Write-Host "`n  [i] История уже пуста." -ForegroundColor Yellow
            Start-Sleep -Seconds 1
            Show-ProxyMenu
            return
        }
        Write-Host "`n  Очистить всю историю ($($history.Count) записей)?  Y — да / N — нет " -ForegroundColor Yellow
        Clear-KeyBuffer
        Update-UiConsoleSnapshot
        $confirmed = $false
        while ($true) {
            $mk = Read-MenuKeyOrResize
            if ($mk.Resized) {
                Show-ProxyMenu
                return
            }
            $ch = [string]$mk.KeyChar
            if ($ch -eq "y" -or $ch -eq "Y") {
                $confirmed = $true
                break
            }
            if ($ch -eq "n" -or $ch -eq "N" -or $mk.Key -eq "Escape") {
                break
            }
        }
        if (-not $confirmed) {
            Write-Host "  [i] Очистка отменена." -ForegroundColor DarkGray
            Start-Sleep -Seconds 1
            Show-ProxyMenu
            return
        }
        $script:Config.ProxyHistory = @()
        Save-Config $script:Config
        Write-Host "  [OK] История прокси очищена." -ForegroundColor Green
        Start-Sleep -Seconds 1
        Show-ProxyMenu
        return
    }

    if ($d -eq 4) {
        Write-Host "`n $dash" -ForegroundColor Gray
        Write-Host "  Введите адрес прокси (Esc — отмена):" -ForegroundColor White
        Write-Host "  > " -NoNewline -ForegroundColor Yellow
        $lineInput = Read-MenuLineOrResize
        if ($lineInput.Resized) {
            Show-ProxyMenu
            return
        }
        if ($lineInput.Cancelled) {
            Write-Host "`n  [i] Отмена." -ForegroundColor DarkGray
            Start-Sleep -Milliseconds 600
            Show-ProxyMenu
            return
        }
        Invoke-ProxyMenuManualString $lineInput.Text
        return
    }

    $histIdx = $d - $histBase
    Invoke-ProxyMenuActivateHistoryIndex -Index $histIdx -History $history
}
function Detect-ProxyType {
    param([string]$targetHost, [int]$targetPort)

    $result = @{
        Type = "UNKNOWN"
        User = ""
        Pass = ""
    }

    $tcp = $null
    try {
        $tcp = New-Object System.Net.Sockets.TcpClient
        $async = $tcp.BeginConnect($targetHost, $targetPort, $null, $null)
        if (-not $async.AsyncWaitHandle.WaitOne(2000)) {
            return $result
        }
        $tcp.EndConnect($async)
        $stream = $tcp.GetStream()
        $stream.ReadTimeout = 2000
        $stream.WriteTimeout = 2000

        # Пробуем SOCKS5
        try {
            $stream.Write([byte[]]@(0x05, 0x01, 0x00), 0, 3)
            $buf = New-Object byte[] 2
            $read = $stream.Read($buf, 0, 2)
            if ($read -eq 2 -and $buf[0] -eq 0x05) {
                $result.Type = "SOCKS5"
                return $result
            }
        } catch {
            # Не SOCKS5, пробуем HTTP
        }

        # Пробуем HTTP CONNECT
        try {
            $req = [Text.Encoding]::ASCII.GetBytes("CONNECT google.com:80 HTTP/1.1`r`nHost: google.com:80`r`n`r`n")
            $stream.Write($req, 0, $req.Length)
            $buf = New-Object byte[] 128
            $read = $stream.Read($buf, 0, 128)
            $response = [Text.Encoding]::ASCII.GetString($buf, 0, $read)
            if ($response -match "HTTP/1.[01]\s+200") {
                $result.Type = "HTTP"
                return $result
            }
        } catch {
            # Не HTTP
        }

    } catch {
        # Ошибка подключения
    } finally {
        if ($tcp) { $tcp.Close() }
    }

    return $result
}

function Test-ProxyQuickConnection {
    param($ProxyConfig)

    $result = @{
        Success = $false
        Latency = $null
        Error = ""
    }

    if ([string]::IsNullOrEmpty($ProxyConfig.Host) -or $ProxyConfig.Port -le 0) {
        $result.Error = "Прокси не настроен (хост/порт пуст)"
        return $result
    }

    try {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $conn = Connect-ThroughProxy "google.com" 80 $ProxyConfig 5000
        if ($conn) {
            $result.Latency = $sw.ElapsedMilliseconds
            $result.Success = $true
            $conn.Tcp.Close()
        } else {
            $result.Error = "Не удалось установить туннель"
        }
    } catch {
        $errMsg = $_.Exception.Message
        Write-DebugLog "Test-ProxyQuickConnection error: $errMsg"
        if ($errMsg -match "таймаут|timeout") {
            $result.Error = "Таймаут подключения (возможно, порт закрыт или прокси не отвечает)"
        } elseif ($errMsg -match "отказано|refused") {
            $result.Error = "Соединение отклонено (проверьте порт, возможно, прокси не работает)"
        } elseif ($errMsg -match "аутентификация|authentication") {
            $result.Error = "Ошибка аутентификации (неверный логин/пароль)"
        } elseif ($errMsg -match "не удалось разрешить|unable to resolve") {
            $result.Error = "Не удалось разрешить имя хоста прокси"
        } else {
            $result.Error = $errMsg
        }
    }

    return $result
}

function Wait-TcpConnectionWithStatus([System.Net.Sockets.TcpClient]$Tcp, [System.IAsyncResult]$Ar, [int]$TimeoutMs, [string]$DetailLabel) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while (-not $Ar.IsCompleted) {
        if ($sw.ElapsedMilliseconds -ge $TimeoutMs) { return $false }
        $null = $Ar.AsyncWaitHandle.WaitOne(90)
    }
    return $true
}

function Test-ProxyConnection {
    Write-DebugLog "Test-ProxyConnection: расширенный тест прокси"
    [Console]::CursorVisible = $false
    if (-not $global:ProxyConfig.Enabled) {
        Write-Host "`n  [FAIL] Включите прокси в меню [P] или введите адрес." -ForegroundColor Red
        Start-Sleep -Seconds 2
        return
    }
    $pc = $global:ProxyConfig
    [Console]::Clear()
    $w = [Console]::WindowWidth
    if ($w -gt 100) { $w = 100 }
    $line = "─" * $w
    Write-Host "`n $line" -ForegroundColor Cyan
    Write-Host (Get-PaddedCenter "ПРОВЕРКА ПРОКСИ" $w) -ForegroundColor Yellow
    Write-Host " $line" -ForegroundColor Cyan
    Write-Host "`n  $($pc.Type) $($pc.Host):$($pc.Port)" -ForegroundColor Green

    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add("══ ПРОВЕРКА ПРОКСИ ══")
    $lines.Add("Тип: $($pc.Type)  Адрес: $($pc.Host):$($pc.Port)  Логин: $(if ($pc.User) { $pc.User } else { '(нет)' })")
    $lines.Add("")

    # 1) TCP до хоста прокси (с «живым» ожиданием)
    $swTcp = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        Write-Host "`n  [1/4] TCP до прокси..." -ForegroundColor Cyan
        $tcpP = New-Object System.Net.Sockets.TcpClient
        $arP = $tcpP.BeginConnect($pc.Host, $pc.Port, $null, $null)
        if (-not (Wait-TcpConnectionWithStatus $tcpP $arP 4000 "1/4 TCP до прокси")) {
            try { $tcpP.Close() } catch { }
            throw "Таймаут TCP до прокси (4 c)"
        }
        $tcpP.EndConnect($arP)
        $swTcp.Stop()
        $lines.Add("[OK] TCP до прокси: $($swTcp.ElapsedMilliseconds) мс")
        $tcpP.Close()
        Write-Host "       OK $($swTcp.ElapsedMilliseconds) ms" -ForegroundColor Green
        Start-Sleep -Milliseconds 120
    } catch {
        $lines.Add("[FAIL] TCP до прокси: $($_.Exception.Message)")
        Show-ProxyTestResultPanel $lines $false
        return
    }

    # 2) Туннель :80
    Write-Host "  [2/4] Туннель google.com:80..." -ForegroundColor Cyan
    $q80 = Test-ProxyQuickConnection $pc
    if ($q80.Success) {
        $lines.Add("[OK] Туннель google.com:80 — $($q80.Latency) мс")
        Write-Host "       OK $($q80.Latency) ms" -ForegroundColor Green
    } else {
        $lines.Add("[FAIL] Туннель google.com:80 — $($q80.Error)")
        Write-Host "       FAIL $($q80.Error)" -ForegroundColor Red
    }
    Start-Sleep -Milliseconds 150

    # 3) Туннель :443
    $ok443 = $false
    Write-Host "  [3/4] Туннель google.com:443..." -ForegroundColor Cyan
    $sw443 = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $c443 = Connect-ThroughProxy "google.com" 443 $pc 7000
        if ($c443 -and $c443.Tcp) {
            $sw443.Stop()
            $ok443 = $true
            $lines.Add("[OK] Туннель google.com:443 — $($sw443.ElapsedMilliseconds) мс")
            Write-Host "       OK $($sw443.ElapsedMilliseconds) ms" -ForegroundColor Green
            try { $c443.Tcp.Close() } catch { }
        } else {
            $lines.Add("[FAIL] Туннель google.com:443 — нет сокета после CONNECT")
            Write-Host "       FAIL нет сокета после CONNECT" -ForegroundColor Red
        }
    } catch {
        $lines.Add("[FAIL] Туннель google.com:443 — $($_.Exception.Message)")
        Write-Host "       FAIL $($_.Exception.Message)" -ForegroundColor Red
    }
    Start-Sleep -Milliseconds 150

    # 4) HTTP как у GEO
    Write-Host "  [4/4] HTTP через прокси..." -ForegroundColor Cyan
    try {
        $swHttp = [System.Diagnostics.Stopwatch]::StartNew()
        $null = Invoke-WebRequestViaProxy "http://www.gstatic.com/generate_204" "GET" 5000
        $swHttp.Stop()
        if ($swHttp.ElapsedMilliseconds -ge 4800) {
            $lines.Add("[WARN] HTTP через прокси: очень долго ($($swHttp.ElapsedMilliseconds) мс)")
            Write-Host "       WARN долго $($swHttp.ElapsedMilliseconds) ms" -ForegroundColor Yellow
        } else {
            $lines.Add("[OK] HTTP через прокси (gstatic 204) — $($swHttp.ElapsedMilliseconds) мс")
            Write-Host "       OK $($swHttp.ElapsedMilliseconds) ms" -ForegroundColor Green
        }
    } catch {
        $lines.Add("[FAIL] HTTP через прокси: $($_.Exception.Message)")
        Write-Host "       FAIL $($_.Exception.Message)" -ForegroundColor Red
    }
    Start-Sleep -Milliseconds 200

    $allCriticalOk = $q80.Success -and $ok443
    Show-ProxyTestResultPanel $lines $allCriticalOk
}

function Show-ProxyTestResultPanel {
    param([System.Collections.Generic.List[string]]$Lines, [bool]$OverallOk)
    $oldBufH = [Console]::BufferHeight
    try { if ([Console]::BufferHeight -lt 80) { [Console]::BufferHeight = 80 } } catch {}
    [Console]::Clear()
    [Console]::CursorVisible = $false
    $w = [Console]::WindowWidth
    if ($w -gt 100) { $w = 100 }
    $line = "─" * $w
    Write-Host "`n $line" -ForegroundColor Cyan
    Write-Host (Get-PaddedCenter "РЕЗУЛЬТАТ ТЕСТА ПРОКСИ" $w) -ForegroundColor $(if ($OverallOk) { "Green" } else { "Yellow" })
    Write-Host " $line" -ForegroundColor Cyan
    foreach ($ln in $Lines) {
        if ($ln -match '^\[OK\]') { Write-Host " $ln" -ForegroundColor Green }
        elseif ($ln -match '^\[FAIL\]') { Write-Host " $ln" -ForegroundColor Red }
        elseif ($ln -match '^\[WARN\]|^\[i\]') { Write-Host " $ln" -ForegroundColor DarkYellow }
        elseif ($ln -match '^═') { Write-Host "`n $ln" -ForegroundColor White }
        else { Write-Host " $ln" -ForegroundColor Gray }
    }
    Write-Host "`n $line" -ForegroundColor Gray
    Write-Host (Get-PaddedCenter "Любая клавиша — назад" $w) -ForegroundColor Gray
    Clear-KeyBuffer
    Update-UiConsoleSnapshot
    $panelKey = Read-MenuKeyOrResize
    if ($panelKey.Resized) {
        Show-ProxyTestResultPanel $Lines $OverallOk
        return
    }
    try { [Console]::BufferHeight = $oldBufH } catch {}
}

function Show-HelpMenu {
    param([int]$ResumePage = 0)
    Initialize-ConsoleMouseInput
    Write-DebugLog "Показ справки (возврат на стр. $ResumePage)"
    $oldBufH = [Console]::BufferHeight
    try {
        $needBuf = [Math]::Max(100, [Console]::WindowHeight + 60)
        if ([Console]::BufferHeight -lt $needBuf) { [Console]::BufferHeight = $needBuf }
    } catch {}
    $totalPages = 5
    $page = [Math]::Max(0, [Math]::Min($ResumePage, $totalPages - 1))
    while ($true) {
        [Console]::Clear()
        [Console]::CursorVisible = $false
        $w = [Console]::WindowWidth
        if ($w -gt 108) { $w = 108 }
        $line = "─" * $w
        Write-Host "`n $line" -ForegroundColor Gray
        Write-Host "   YT-DPI v$scriptVersion — справка  (страница $($page + 1) / $totalPages)" -ForegroundColor Cyan
        Write-Host " $line" -ForegroundColor Gray
        switch ($page) {
            0 {
                Write-Host "`n [ НАЗНАЧЕНИЕ ПРОГРАММЫ ]" -ForegroundColor White
                Write-Host "   Параллельная диагностика доменов: TCP/HTTP порт 80, TLS 1.2 и TLS 1.3" -ForegroundColor Gray
                Write-Host "   на порту 443 с реальным SNI. Это диагностика сети/DPI, не обход блокировок." -ForegroundColor Gray
                Write-Host "`n [ ГОРЯЧИЕ КЛАВИШИ ]" -ForegroundColor White
                Write-Host "   ENTER     " -ForegroundColor Yellow -NoNewline; Write-Host " — запуск полного сканирования таблицы." -ForegroundColor Gray
                Write-Host "   S         " -ForegroundColor Yellow -NoNewline; Write-Host " — настройки: сеть, TLS, YouTube, журналы, цели, интерфейс, маршрут." -ForegroundColor Gray
                Write-Host "   P         " -ForegroundColor Yellow -NoNewline; Write-Host " — меню прокси (цифры 1–4, история с 5; 0/Esc — выход)." -ForegroundColor Gray
                Write-Host "   D         " -ForegroundColor Yellow -NoNewline; Write-Host " — DNS: системное разрешение имён vs DoH (Cloudflare/Google)." -ForegroundColor Gray
                Write-Host "   G         " -ForegroundColor Yellow -NoNewline; Write-Host " — МАРШРУТ: ICMP mtr-lite (не идёт через прокси/VPN)." -ForegroundColor Gray
                Write-Host "   E         " -ForegroundColor Yellow -NoNewline; Write-Host " — ДОП. ТЕСТЫ: DNS/TCP16/IP-SNI, YouTube-доставка, рекомендации." -ForegroundColor Gray
                Write-Host "   U         " -ForegroundColor Yellow -NoNewline; Write-Host " — проверка и установка обновления с GitHub." -ForegroundColor Gray
                Write-Host "   R         " -ForegroundColor Yellow -NoNewline; Write-Host " — сохранить отчёт (TXT + JSON)." -ForegroundColor Gray
                Write-Host "   H         " -ForegroundColor Yellow -NoNewline; Write-Host " — открыть эту справку." -ForegroundColor Gray
                Write-Host "   Q / ESC   " -ForegroundColor Yellow -NoNewline; Write-Host " — выход (настройки сохраняются)." -ForegroundColor Gray
                Write-Host "`n   Во время сканирования: Q/Esc — остановка, стрелки — прокрутка таблицы." -ForegroundColor DarkGray
            }
            1 {
                Write-Host "`n [ КОЛОНКИ ТАБЛИЦЫ ]" -ForegroundColor White
                Write-Host "   № / ДОМЕН  — номер строки и проверяемое доменное имя." -ForegroundColor Gray
                Write-Host "   IP         — адрес IPv4/IPv6; [ PROXIED ] — через прокси; DNS_ERR — ошибка DNS." -ForegroundColor Gray
                Write-Host "   HTTP       — доступность TCP-порта 80 (не проверка содержимого страницы)." -ForegroundColor Gray
                Write-Host "   T12 / T13  — результат TLS-рукопожатия для версий 1.2 и 1.3." -ForegroundColor Gray
                Write-Host "   ЗАДЕРЖКА   — время HTTP-проверки в мс (приближённый RTT) + графическая полоса." -ForegroundColor Gray
                Write-Host "   ИТОГ       — оценка по сочетанию HTTP и TLS." -ForegroundColor Gray
                Write-Host "`n [ КОДЫ В ЯЧЕЙКАХ HTTP / TLS ]" -ForegroundColor White
                Write-Host "   OK      " -ForegroundColor Green  -NoNewline; Write-Host " — проверка прошла успешно." -ForegroundColor Gray
                Write-Host "   ERR     " -ForegroundColor Red    -NoNewline; Write-Host " — порт 80 недоступен; TLS-проверка пропускается (---)." -ForegroundColor Gray
                Write-Host "   RST     " -ForegroundColor Red    -NoNewline; Write-Host " — соединение сброшено (в отчёте: RST* = сброс на ClientHello)." -ForegroundColor Gray
                Write-Host "   DRP     " -ForegroundColor Red    -NoNewline; Write-Host " — обрыв или тайм-аут без ответа." -ForegroundColor Gray
                Write-Host "   PRX_ERR " -ForegroundColor Red    -NoNewline; Write-Host " — ошибка туннеля через прокси." -ForegroundColor Gray
                Write-Host "   A-XX    " -ForegroundColor Yellow -NoNewline; Write-Host " — TLS Alert (сервер отверг ClientHello)." -ForegroundColor Gray
                Write-Host "   TCP_TO  " -ForegroundColor Yellow -NoNewline; Write-Host " — тайм-аут TCP-подключения." -ForegroundColor Gray
                Write-Host "   TLS_TO  " -ForegroundColor Yellow -NoNewline; Write-Host " — тайм-аут TLS-рукопожатия." -ForegroundColor Gray
                Write-Host "   N/A     " -ForegroundColor DarkGray -NoNewline; Write-Host " — версия TLS неприменима (режим только другой версии)." -ForegroundColor Gray
                Write-Host "   ---     " -ForegroundColor DarkGray -NoNewline; Write-Host " — значение ещё не получено или проверка пропущена." -ForegroundColor Gray
            }
            2 {
                Write-Host "`n [ ВЕРДИКТЫ (колонка ИТОГ) ]" -ForegroundColor White
                Write-Host "   ДОСТУПЕН        " -ForegroundColor Green  -NoNewline; Write-Host " — TLS-проверка прошла успешно." -ForegroundColor Gray
                Write-Host "   ЧАСТИЧНЫЙ TLS   " -ForegroundColor Yellow -NoNewline; Write-Host " — один TLS работает, второй завершился ошибкой." -ForegroundColor Gray
                Write-Host "   СБРОС TLS*      " -ForegroundColor Yellow -NoNewline; Write-Host " — сброс после ClientHello (RST_CH); источник не установлен." -ForegroundColor Gray
                Write-Host "   СБРОС СЕТИ      " -ForegroundColor Yellow -NoNewline; Write-Host " — TCP-соединение сброшено; не доказывает DPI." -ForegroundColor Gray
                Write-Host "   ОПОВЕЩЕНИЕ TLS  " -ForegroundColor Yellow -NoNewline; Write-Host " — получено TLS Alert от сервера или посредника." -ForegroundColor Gray
                Write-Host "   ОШИБКА TLS      " -ForegroundColor Yellow -NoNewline; Write-Host " — тайм-аут/обрыв/ошибка TLS; данных недостаточно." -ForegroundColor Gray
                Write-Host "   СБОЙ СЕТИ       " -ForegroundColor Red    -NoNewline; Write-Host " — HTTP/TLS не дали результата; проверьте DNS, маршрут, узел." -ForegroundColor Gray
                Write-Host "   СБОЙ DNS        " -ForegroundColor Red    -NoNewline; Write-Host " — не удалось разрешить доменное имя." -ForegroundColor Gray
                Write-Host "   ТАЙМ-АУТ        " -ForegroundColor DarkGray -NoNewline; Write-Host " — проверка не завершилась вовремя." -ForegroundColor Gray
                Write-Host "   ОЖИДАНИЕ        " -ForegroundColor DarkGray -NoNewline; Write-Host " — строка ещё не проверялась." -ForegroundColor Gray
                Write-Host "   ПРЕРВАН         " -ForegroundColor DarkGray -NoNewline; Write-Host " — сканирование было остановлено пользователем." -ForegroundColor Gray
                Write-Host "`n   Важно: RST, DRP и тайм-аут сами по себе не подтверждают DPI/ТСПУ." -ForegroundColor DarkGray
                Write-Host "`n [ КАК ЧИТАТЬ РЕЗУЛЬТАТЫ ]" -ForegroundColor White
                Write-Host "   Сначала смотрите HTTP: ERR = проблема TCP/80, маршрута или IP — ещё до TLS." -ForegroundColor Gray
                Write-Host "   Если HTTP OK, сравните T12 и T13. Расхождение — повод для повторной проверки." -ForegroundColor Gray
                Write-Host "   Подробности — в отчёте (клавиша R) и в разделе [E] ДОП. ТЕСТЫ." -ForegroundColor Gray
            }
            3 {
                Write-Host "`n [ DNS (D) / МАРШРУТ (G) / ДОП. ТЕСТЫ (E) ]" -ForegroundColor White
                Write-Host "   D — сравнение системного DNS и DoH для youtube/googlevideo/ytimg и CDN." -ForegroundColor Gray
                Write-Host "   G — mtr-lite по ICMP TTL. Не идёт через прокси; внутри VPN может быть непоказателен." -ForegroundColor Gray
                Write-Host "   E — расширенная диагностика: DNS, TCP16, IP/SNI, YouTube-доставка, рекомендации." -ForegroundColor Gray
                Write-Host "`n [ ДИАГНОСТИКА YOUTUBE (в фоне после сканирования) ]" -ForegroundColor White
                Write-Host "   Проверяются: узел CDN, DNS A/AAAA vs DoH, TCP/443, TLS, страница YouTube," -ForegroundColor Gray
                Write-Host "   извлечение видеоссылки, HTTP Range (TTFB, скорость, паузы, повторы)." -ForegroundColor Gray
                Write-Host "`n   Статусы диагностики YouTube:" -ForegroundColor White
                Write-Host "   НОРМА                " -ForegroundColor Green  -NoNewline; Write-Host " — короткий тест прошёл без аномалий." -ForegroundColor Gray
                Write-Host "   ЗАМЕДЛЕНИЕ           " -ForegroundColor Yellow -NoNewline; Write-Host " — обнаружены признаки замедления/пауз." -ForegroundColor Gray
                Write-Host "   ОШИБКА ОБНАРУЖЕНИЯ   " -ForegroundColor Red    -NoNewline; Write-Host " — узел или страница недоступны." -ForegroundColor Gray
                Write-Host "   НЕДОСТАТОЧНО ДАННЫХ  " -ForegroundColor DarkGray -NoNewline; Write-Host " — данных для оценки недостаточно." -ForegroundColor Gray
                Write-Host "   КОНТЕКСТ ИЗМЕНИЛСЯ   " -ForegroundColor Yellow -NoNewline; Write-Host " — сеть/прокси сменились во время теста." -ForegroundColor Gray
                Write-Host "`n   Ни один статус сам по себе не доказывает DPI/ТСПУ." -ForegroundColor DarkGray
            }
            4 {
                Write-Host "`n [ МЕНЮ ПРОКСИ (P) ]" -ForegroundColor White
                Write-Host "   Формат: host:port, http://host:port, socks5://host:port, user:pass@host:port." -ForegroundColor Gray
                Write-Host "   1 — проверить, 2 — выключить, 3 — очистить историю, 4 — новый адрес." -ForegroundColor Gray
                Write-Host "   5+ — записи истории; 0/Esc — выход." -ForegroundColor Gray
                Write-Host "`n [ НАСТРОЙКИ (S) ]" -ForegroundColor White
                Write-Host "   Разделы: сеть, сканирование, YouTube, журналы, цели, интерфейс, маршрут." -ForegroundColor Gray
                Write-Host "   ↑/↓ — выбор; Enter — изменить; Esc — назад. Колесо мыши и PgUp/PgDn — прокрутка." -ForegroundColor Gray
                Write-Host "`n [ ОБНОВЛЕНИЕ (U) ]" -ForegroundColor White
                Write-Host "   Сравнение версии с релизом GitHub; замена файлов только после подтверждения (Y/N)." -ForegroundColor Gray
                Write-Host "`n [ ОТЧЁТЫ (R) ]" -ForegroundColor White
                Write-Host "   TXT — человекочитаемый отчёт (русский). JSON — машинный формат (английские поля)." -ForegroundColor Gray
                Write-Host "   Пакетный режим: YT-DPI.bat --batch [--json путь] [--report путь] [--no-extras]." -ForegroundColor Gray
                Write-Host "`n [ TLS И ЛОЖНЫЕ СРАБАТЫВАНИЯ ]" -ForegroundColor White
                Write-Host "   Браузеры могут использовать доп. расширения TLS 1.3 (Kyber)." -ForegroundColor Gray
                Write-Host "   Для проверки: chrome://flags/#enable-tls13-kyber — временно отключить." -ForegroundColor Gray
                Write-Host "   Сканер проверяет сетевой уровень, не воспроизводит видео в браузере." -ForegroundColor Gray
            }
        }
        Write-Host "`n $line" -ForegroundColor DarkGray
        $helpNavText = "[N / → / PgDn] СЛЕДУЮЩАЯ     [P / ← / PgUp] ПРЕДЫДУЩАЯ     [Enter / Esc] ЗАКРЫТЬ"
        $helpNavRow = [Console]::CursorTop
        $helpNavX = [Math]::Max(0, [int][Math]::Floor(($w - $helpNavText.Length) / 2))
        Write-Host (Get-PaddedCenter $helpNavText $w) -ForegroundColor Green
        Write-Host " $line" -ForegroundColor DarkGray
        Clear-KeyBuffer
        Update-UiConsoleSnapshot
        $helpKey = Read-MenuKeyOrResize
        if ($helpKey.Resized) {
            try { [Console]::BufferHeight = $oldBufH } catch {}
            Show-HelpMenu -ResumePage $page
            return
        }
        if ($null -ne $helpKey.MouseY -and $helpKey.MouseY -eq $helpNavRow) {
            $nextStart  = $helpNavX + $helpNavText.IndexOf('[N /')
            $prevStart  = $helpNavX + $helpNavText.IndexOf('[P /')
            $closeStart = $helpNavX + $helpNavText.IndexOf('[Enter /')
            if ($helpKey.MouseX -ge $nextStart -and $helpKey.MouseX -lt $prevStart)  { $page = ($page + 1) % $totalPages; continue }
            if ($helpKey.MouseX -ge $prevStart -and $helpKey.MouseX -lt $closeStart) { $page = ($page - 1 + $totalPages) % $totalPages; continue }
            if ($helpKey.MouseX -ge $closeStart) { break }
        }
        $hk = $helpKey.Key
        $navNext = @([ConsoleKey]::N, [ConsoleKey]::RightArrow, [ConsoleKey]::DownArrow, [ConsoleKey]::PageDown)
        $navPrev = @([ConsoleKey]::P, [ConsoleKey]::LeftArrow, [ConsoleKey]::UpArrow, [ConsoleKey]::PageUp)
        if ($hk -in @([ConsoleKey]::Enter, [ConsoleKey]::Escape)) { break }
        elseif ($hk -in $navNext) { $page = ($page + 1) % $totalPages }
        elseif ($hk -in $navPrev) { $page = ($page - 1 + $totalPages) % $totalPages }
        else { break }
    }
    try { [Console]::BufferHeight = $oldBufH } catch {}
}

function Add-ToProxyHistory {
    param($ProxyConfig)

    # Формируем строку для истории (без пароля)
    $entry = "$($ProxyConfig.Type)://"
    if ($ProxyConfig.User) {
        $entry += "$($ProxyConfig.User):*****@"
    }
    $entry += "$($ProxyConfig.Host):$($ProxyConfig.Port)"

    # Получаем текущую историю
    $history = @($script:Config.ProxyHistory)
    # Удаляем дубликат, если есть
    $history = $history | Where-Object { $_ -ne $entry }
    # Добавляем в начало
    $history = @($entry) + $history
    # Обрезаем до 5
    if ($history.Count -gt 5) { $history = $history[0..4] }
    $script:Config.ProxyHistory = $history
    Save-Config $script:Config
    Write-DebugLog "Proxy history updated: $entry"
}

# ====================================================================================
# РАБОЧИЙ ПОТОК
# ====================================================================================
$Worker = {
    param($Target, $ProxyConfig, $CONST, $DebugLogFile, $DEBUG_ENABLED, $DnsCache, $DnsCacheLock, $NetInfo, $IpPreference, $TlsMode, [bool]$ParallelTlsFirstPass)

    # --- ВНУТРЕННИЕ ФУНКЦИИ ---
    
    function Set-Verdict-DualTlsCells {
		param(
			[string]$Cell12,
			[string]$Cell13,
			[string]$RstPhase12 = $null,
			[string]$RstPhase13 = $null
		)
		$t12Ok = ($Cell12 -eq "OK")
		$t13Ok = ($Cell13 -eq "OK")
		$bothFailed = (-not $t12Ok) -and (-not $t13Ok)
		if ($bothFailed -and ($RstPhase12 -eq "RST_CH" -or $RstPhase13 -eq "RST_CH")) {
			return @{ Verdict = "СБРОС TLS (RST_CH)"; Color = "Yellow" }
		}
		$t12Failed = (
			$Cell12 -in @("RST","DRP","TCP_TIMEOUT","TLS_TIMEOUT","TLS_ALERT","TLS_ERROR","PRX_ERR") -or
			$Cell12 -like "TLS_*" -or $Cell12 -like "PRX_ERR_*" -or $Cell12 -like "ALERT*"
		)
		$t13Failed = (
			$Cell13 -in @("RST","DRP","TCP_TIMEOUT","TLS_TIMEOUT","TLS_ALERT","TLS_ERROR","PRX_ERR") -or
			$Cell13 -like "TLS_*" -or $Cell13 -like "PRX_ERR_*" -or $Cell13 -like "ALERT*"
		)
		if ($t12Ok -and $t13Ok) { return @{ Verdict = "ДОСТУПЕН"; Color = "Green" } }
		if ($t12Ok -or $t13Ok) {
			$other = if ($t12Ok) { $Cell13 } else { $Cell12 }
			if ($other -eq "---") { return @{ Verdict = "ЧАСТИЧНЫЙ TLS"; Color = "Yellow" } }
			if ($t12Failed -or $t13Failed) { return @{ Verdict = "ЧАСТИЧНЫЙ TLS"; Color = "Yellow" } }
			return @{ Verdict = "ДОСТУПЕН"; Color = "Green" }
		}
		if ($Cell12 -eq "RST" -or $Cell13 -eq "RST") { return @{ Verdict = "СБРОС СЕТИ"; Color = "Yellow" } }
		if ($Cell12 -like "ALERT*" -or $Cell13 -like "ALERT*") { return @{ Verdict = "ОПОВЕЩЕНИЕ TLS"; Color = "Yellow" } }
		if (
			$Cell12 -in @("DRP","TCP_TIMEOUT","PRX_ERR") -or
			$Cell13 -in @("DRP","TCP_TIMEOUT","PRX_ERR") -or
			$Cell12 -like "TLS_*" -or $Cell13 -like "TLS_*" -or
			$Cell12 -like "PRX_ERR_*" -or $Cell13 -like "PRX_ERR_*"
		) {
			return @{ Verdict = "ОШИБКА TLS"; Color = "Yellow" }
		}
		return @{ Verdict = "СБОЙ СЕТИ"; Color = "Red" }
	}

    function Invoke-Tls12HandshakeOnce {
        param([int]$TimeoutMs)
        $timedOut = $false
        $cell = "---"
        $rstPhase = $null
        $authStarted = $false
        $authCompleted = $false
        $conn = $null; $ssl = $null
        try {
            if ($ProxyConfig.Enabled) { $conn = Connect-ThroughProxy $Target 443 $ProxyConfig $TimeoutMs }
            else {
                $tcp = [System.Net.Sockets.TcpClient]::new()
                $ar = $tcp.BeginConnect($Result.IP, 443, $null, $null)
                if (-not $ar.AsyncWaitHandle.WaitOne($TimeoutMs)) { throw "TcpTimeout" }
                $tcp.EndConnect($ar); $conn = @{ Tcp = $tcp; Stream = $tcp.GetStream() }
            }
            $ssl = [System.Net.Security.SslStream]::new($conn.Stream, $false)
            $enabled = [System.Security.Authentication.SslProtocols]::Tls12
            $authStarted = $true
            $auth = $ssl.BeginAuthenticateAsClient($Target, $null, $enabled, $false, $null, $null)
            if (-not $auth.AsyncWaitHandle.WaitOne($TimeoutMs)) {
                $timedOut = $true
                try { $ssl.Close() } catch {}
                throw "TLS12_TIMEOUT"
            }
            $ssl.EndAuthenticateAsClient($auth)
            $authCompleted = $true
            $cell = if ($ssl.IsAuthenticated) { "OK" } else { "DRP" }
        } catch {
            if ($_.Exception.Message -eq "TLS12_TIMEOUT") {
                $cell = "DRP"
                $rstPhase = "DRP"
            } else {
                $m = $_.Exception.Message
                if ($_.Exception.InnerException) { $m += " | Inner: $($_.Exception.InnerException.Message)" }
                if ($m -match "reset|сброс|forcibly|closed|разорвано|failed") {
                    $cell = "RST"
                    if ($authCompleted) { $rstPhase = "RST_POST" } else { $rstPhase = "RST_CH" }
                }
                elseif ($m -match "certificate|сертификат|remote|success") { $cell = "OK" }
                else { $cell = "DRP"; $rstPhase = "DRP" }
            }
        } finally {
            if ($ssl) { try { $ssl.Close() } catch {} }
            if ($conn) { try { $conn.Tcp.Close() } catch {} }
        }
        return [PSCustomObject]@{ Cell = $cell; TimedOut = $timedOut; RstPhase = $rstPhase }
    }

    $Result = [PSCustomObject]@{ IP="FAILED"; HTTP="---"; T12="---"; T13="---"; Lat="---"; Verdict="UNKNOWN"; Color="White"; Target=$Target; Number=0; RstPhase12=$null; RstPhase13=$null }
    $TO = if ($ProxyConfig.Enabled) { $CONST.ProxyTimeout } else { $CONST.TimeoutMs }
    $httpCap = [int]$CONST.Scan.HttpDirectCapMs
    $HttpTimeoutFast = if ($ProxyConfig.Enabled) { $CONST.ProxyTimeout } else { [Math]::Min($TO, $httpCap) }
    $TlsTimeoutFast  = if ($ProxyConfig.Enabled) { [int]$CONST.Scan.TlsFastMsProxy } else { [int]$CONST.Scan.TlsFastMsDirect }
    $TlsTimeoutRetry = if ($ProxyConfig.Enabled) { [Math]::Max([int]$CONST.Scan.TlsRetryMsProxyFloor, $CONST.ProxyTimeout) } else { [int]$CONST.Scan.TlsRetryMsDirect }

    # === Все вызовы Write-DebugLog теперь используют именованные параметры и Prefix ===
    Write-DebugLog -msg "--- НАЧАЛО ПРОВЕРКИ ---" -Prefix "Worker $($Target)"

    function Invoke-TcpConnectWithFallback {
        param($TargetIp, $TargetPort, $TimeoutMs)
        $tcp = $null
        try {
            $ipAddress = [System.Net.IPAddress]::Parse($TargetIp)
            $tcp = New-Object System.Net.Sockets.TcpClient($ipAddress.AddressFamily)
            $async = $tcp.BeginConnect($ipAddress, $TargetPort, $null, $null)
            if (-not $async.AsyncWaitHandle.WaitOne($TimeoutMs)) { throw "Timeout" }
            $tcp.EndConnect($async)
            return $tcp
        } catch {
            if ($_.Exception.Message -match "address family|None of the discovered") {
                if ($TargetIp -match ':') {
                    Write-DebugLog -msg "Ошибка семейства адресов при использовании IPv6 ($TargetIp), пробуем получить IPv4 для $Target" -Prefix "Worker $($Target)"
                    $v4Address = $null
                    try {
                        $ips = [System.Net.Dns]::GetHostAddresses($Target)
                        $v4 = $ips | Where-Object { $_.AddressFamily -eq 'InterNetwork' } | Select-Object -First 1
                        if ($v4) {
                            $v4Address = $v4.IPAddressToString
                            Write-DebugLog -msg "Найден IPv4: $v4Address" -Prefix "Worker $($Target)"
                            if ($DnsCacheLock.WaitOne(1000)) {
                                $DnsCache[$Target] = $v4Address
                                [void]$DnsCacheLock.ReleaseMutex()
                            }
                            $ipAddressV4 = [System.Net.IPAddress]::Parse($v4Address)
                            $tcp = New-Object System.Net.Sockets.TcpClient($ipAddressV4.AddressFamily)
                            $async = $tcp.BeginConnect($ipAddressV4, $TargetPort, $null, $null)
                            if (-not $async.AsyncWaitHandle.WaitOne($TimeoutMs)) { throw "Timeout after fallback" }
                            $tcp.EndConnect($async)
                            $Result.IP = $v4Address
                            return $tcp
                        } else {
                            Write-DebugLog -msg "Не удалось найти IPv4 для $Target" -Prefix "Worker $($Target)"
                        }
                    } catch {
                        Write-DebugLog -msg "Ошибка резолвинга IPv4 для $Target : $_" -Prefix "Worker $($Target)"
                    }
                }
            }
            throw $_
        }
    }

    # 1. DNS
    $ipStr = $null
    if (-not $ProxyConfig.Enabled) {
        try {
            if ($DnsCacheLock.WaitOne(1000)) {
                if ($DnsCache.ContainsKey($Target)) { $ipStr = $DnsCache[$Target] }
                [void]$DnsCacheLock.ReleaseMutex()
            }
            if (-not $ipStr) {
                $ips = [System.Net.Dns]::GetHostAddresses($Target)
                $v4 = $ips | Where-Object { $_.AddressFamily -eq 'InterNetwork' } | Select-Object -First 1
                $v6 = $ips | Where-Object { $_.AddressFamily -eq 'InterNetworkV6' } | Select-Object -First 1

                if ($IpPreference -eq "IPv6" -and $v6 -and $NetInfo.HasIPv6) {
                    $ipStr = $v6.IPAddressToString
                } else {
                    $ipStr = if ($v4) { $v4.IPAddressToString } else { $v6.IPAddressToString }
                }

                if ($DnsCacheLock.WaitOne(1000)) {
                    $DnsCache[$Target] = $ipStr
                    [void]$DnsCacheLock.ReleaseMutex()
                }
            }
        } catch { $ipStr = "DNS_ERR" }
        $Result.IP = $ipStr
    } else { $Result.IP = "[ PROXIED ]" }

    # 2. HTTP Проверка
	Write-DebugLog -msg "TCP/HTTP 80: informational reachability check (not an IP-block verdict)..." -Prefix "Worker $($Target)"
	$conn = $null
	try {
		$sw = [System.Diagnostics.Stopwatch]::StartNew()
		if ($ProxyConfig.Enabled) {
			$conn = Connect-ThroughProxy $Target 80 $ProxyConfig $TO
		} else {
			# === ФИКС: Не пытаемся парсить "DNS_ERR" как IP-адрес ===
			if ($Result.IP -eq "DNS_ERR" -or $Result.IP -eq "FAILED" -or [string]::IsNullOrWhiteSpace($Result.IP)) {
				throw "DNS resolution failed or IP is invalid"
			}
			$tcp = Invoke-TcpConnectWithFallback -TargetIp $Result.IP -TargetPort 80 -TimeoutMs $HttpTimeoutFast
			$conn = @{ Tcp = $tcp; Stream = $tcp.GetStream() }
		}
		$Result.Lat = "$($sw.ElapsedMilliseconds)"
		$Result.HTTP = "OK"
		Write-DebugLog -msg "HTTP: OK (Ping: $($Result.Lat))" -Prefix "Worker $($Target)"
	} catch {
		$Result.HTTP = "ERR"
		Write-DebugLog -msg "HTTP: Ошибка -> $($_.Exception.Message)" -level "DEBUG" -Prefix "Worker $($Target)"
	} finally { if ($conn) { $conn.Tcp.Close() } }

    $tlsModeRaw = if ($TlsMode) { [string]$TlsMode } else { "Auto" }
    $consider13 = ($tlsModeRaw -notmatch '^(?i)TLS12$')
    $consider12 = ($tlsModeRaw -notmatch '^(?i)TLS13$')

    # 3. TLS Проверки
    $pHost = if ($ProxyConfig.Enabled) { $ProxyConfig.Host } else { "" }
    $pPort = if ($ProxyConfig.Enabled) { [int]$ProxyConfig.Port } else { 0 }

    $parallelTlsHandled = $false
    $t12TimedOut = $false

    if ($consider13 -and $consider12 -and $ParallelTlsFirstPass) {
        try {
            $t13task = [System.Threading.Tasks.Task]::Run({
                [TlsScanner]::TestT13($Result.IP, $Target, $pHost, $pPort, $ProxyConfig.User, $ProxyConfig.Pass, $ProxyConfig.Type, $TlsTimeoutFast)
            })
            $t12task = [System.Threading.Tasks.Task]::Run({
                Invoke-Tls12HandshakeOnce -TimeoutMs $TlsTimeoutFast
            })
            [System.Threading.Tasks.Task]::WaitAll(@($t13task, $t12task))
            $parallelOk = (-not $t13task.IsFaulted) -and (-not $t12task.IsFaulted)
            $tr = $null
            $hr = $null
            if ($parallelOk) {
                try { $tr = $t13task.Result } catch { $parallelOk = $false }
                try { $hr = $t12task.Result } catch { $parallelOk = $false }
            }
            if ($parallelOk -and ($null -ne $tr) -and ($null -ne $hr)) {
                $Result.T13 = [string]$tr
                if ($Result.T13 -eq "RST") { $Result.RstPhase13 = "RST_CH" }
                $Result.T12 = [string]$hr.Cell
                if ($hr.RstPhase) { $Result.RstPhase12 = $hr.RstPhase }
                elseif ($Result.T12 -eq "RST") { $Result.RstPhase12 = "RST_CH" }
                $t12TimedOut = [bool]$hr.TimedOut
                $parallelTlsHandled = $true
                Write-DebugLog -msg "TLS: параллельный первый проход T13/T12 завершён" -level "INFO" -Prefix "Worker $($Target)"
                if ($Result.T13 -eq "DRP") {
                    Write-DebugLog -msg "TLS T13: повтор с увеличенным таймаутом ($TlsTimeoutRetry ms)" -level "INFO" -Prefix "Worker $($Target)"
                    $retryT13 = [TlsScanner]::TestT13($Result.IP, $Target, $pHost, $pPort, $ProxyConfig.User, $ProxyConfig.Pass, $ProxyConfig.Type, $TlsTimeoutRetry)
                    if ($retryT13 -eq "OK" -or $retryT13 -eq "RST") {
                        $Result.T13 = $retryT13
                        if ($retryT13 -eq "RST") { $Result.RstPhase13 = "RST_CH" }
                    }
                }
            } else {
                Write-DebugLog -msg "TLS: параллельный первый проход не удался, переход на последовательный путь" -level "WARN" -Prefix "Worker $($Target)"
            }
        } catch {
            Write-DebugLog -msg "TLS: ошибка параллельного первого прохода: $($_.Exception.Message)" -level "WARN" -Prefix "Worker $($Target)"
        }
    }

    if (-not $parallelTlsHandled) {
        if ($consider13) {
            $Result.T13 = [TlsScanner]::TestT13($Result.IP, $Target, $pHost, $pPort, $ProxyConfig.User, $ProxyConfig.Pass, $ProxyConfig.Type, $TlsTimeoutFast)
            Write-DebugLog -msg "TLS T13 : [RAW] Host=$Target Result=$($Result.T13)" -Prefix "Worker $($Target)"
            if ($Result.T13 -eq "RST") { $Result.RstPhase13 = "RST_CH" }
            if ($Result.T13 -eq "DRP") {
                Write-DebugLog -msg "TLS T13: повтор с увеличенным таймаутом ($TlsTimeoutRetry ms)" -level "INFO" -Prefix "Worker $($Target)"
                $retryT13 = [TlsScanner]::TestT13($Result.IP, $Target, $pHost, $pPort, $ProxyConfig.User, $ProxyConfig.Pass, $ProxyConfig.Type, $TlsTimeoutRetry)
                if ($retryT13 -eq "OK" -or $retryT13 -eq "RST") {
                    $Result.T13 = $retryT13
                    if ($retryT13 -eq "RST") { $Result.RstPhase13 = "RST_CH" }
                }
            }
        } else {
            $Result.T13 = "N/A"
            Write-DebugLog -msg "TLS T13: пропущено (режим TLS12)" -Prefix "Worker $($Target)"
        }

        if ($consider12) {
            $hFirst = Invoke-Tls12HandshakeOnce -TimeoutMs $TlsTimeoutFast
            $Result.T12 = $hFirst.Cell
            if ($hFirst.RstPhase) { $Result.RstPhase12 = $hFirst.RstPhase }
            elseif ($Result.T12 -eq "RST") { $Result.RstPhase12 = "RST_CH" }
            $t12TimedOut = $hFirst.TimedOut
        } else {
            $Result.T12 = "N/A"
            Write-DebugLog -msg "TLS T12: пропущено (режим TLS13)" -Prefix "Worker $($Target)"
        }
    }

    # Retry при timeout T12
    $doT12Retry = $t12TimedOut -and $consider12 -and (($consider13 -and $Result.T13 -eq "OK") -or (-not $consider13))
    if ($doT12Retry) {
        Write-DebugLog -msg "TLS T12: retry после timeout ($TlsTimeoutRetry ms)" -level "INFO" -Prefix "Worker $($Target)"
        $hRetry = Invoke-Tls12HandshakeOnce -TimeoutMs $TlsTimeoutRetry
        $Result.T12 = $hRetry.Cell
        if ($hRetry.RstPhase) { $Result.RstPhase12 = $hRetry.RstPhase }
        elseif ($Result.T12 -eq "RST") { $Result.RstPhase12 = "RST_CH" }
    }

    $auxVerdictT13 = $null
    $auxVerdictT12 = $null
    if (-not $consider13) {
        if ($Result.T12 -eq "DRP" -or $Result.T12 -eq "RST") {
            $auxVerdictT13 = [TlsScanner]::TestT13($Result.IP, $Target, $pHost, $pPort, $ProxyConfig.User, $ProxyConfig.Pass, $ProxyConfig.Type, $TlsTimeoutFast)
            if ($auxVerdictT13 -eq "DRP") {
                $retryAux = [TlsScanner]::TestT13($Result.IP, $Target, $pHost, $pPort, $ProxyConfig.User, $ProxyConfig.Pass, $ProxyConfig.Type, $TlsTimeoutRetry)
                if ($retryAux -eq "OK" -or $retryAux -eq "RST") { $auxVerdictT13 = $retryAux }
            }
        }
    }
    if (-not $consider12) {
        if ($Result.T13 -eq "DRP" -or $Result.T13 -eq "RST") {
            $hx = Invoke-Tls12HandshakeOnce -TimeoutMs $TlsTimeoutFast
            $auxVerdictT12 = $hx.Cell
            if ($hx.TimedOut) {
                $hx2 = Invoke-Tls12HandshakeOnce -TimeoutMs $TlsTimeoutRetry
                $auxVerdictT12 = $hx2.Cell
            }
        }
    }

    # 4. Логика вердикта
    if (-not $consider13) {
		if ($null -ne $auxVerdictT13) {
			$auxPh13 = if ($auxVerdictT13 -eq "RST") { "RST_CH" } else { $null }
			$vd = Set-Verdict-DualTlsCells -Cell12 $Result.T12 -Cell13 $auxVerdictT13 -RstPhase12 $Result.RstPhase12 -RstPhase13 $auxPh13
			$Result.Verdict = $vd.Verdict; $Result.Color = $vd.Color
		} else {
			if ($Result.RstPhase12 -eq "RST_CH")       { $Result.Verdict = "СБРОС TLS (RST_CH)"; $Result.Color = "Yellow" }
			elseif ($Result.T12 -eq "OK")              { $Result.Verdict = "ДОСТУПЕН";          $Result.Color = "Green" }
			elseif ($Result.T12 -eq "DRP")             { $Result.Verdict = "ОШИБКА TLS";        $Result.Color = "Yellow" }
			elseif ($Result.T12 -eq "RST")             { $Result.Verdict = "СБРОС СЕТИ";        $Result.Color = "Yellow" }
			elseif ($Result.T12 -like "ALERT*")        { $Result.Verdict = "ОПОВЕЩЕНИЕ TLS";    $Result.Color = "Yellow" }
			elseif ($Result.T12 -like "TLS_*" -or $Result.T12 -in @("TCP_TIMEOUT","PRX_ERR")) {
				$Result.Verdict = "ОШИБКА TLS"; $Result.Color = "Yellow"
			}
			else { $Result.Verdict = "СБОЙ СЕТИ"; $Result.Color = "Red" }
		}
		return $Result
	}
    if (-not $consider12) {
		if ($null -ne $auxVerdictT12) {
			$auxPh12 = if ($auxVerdictT12 -eq "RST") { "RST_CH" } else { $null }
			$vd = Set-Verdict-DualTlsCells -Cell12 $auxVerdictT12 -Cell13 $Result.T13 -RstPhase12 $auxPh12 -RstPhase13 $Result.RstPhase13
			$Result.Verdict = $vd.Verdict; $Result.Color = $vd.Color
		} else {
			if ($Result.RstPhase13 -eq "RST_CH")       { $Result.Verdict = "СБРОС TLS (RST_CH)"; $Result.Color = "Yellow" }
			elseif ($Result.T13 -eq "OK")              { $Result.Verdict = "ДОСТУПЕН";          $Result.Color = "Green" }
			elseif ($Result.T13 -eq "DRP")             { $Result.Verdict = "ОШИБКА TLS";        $Result.Color = "Yellow" }
			elseif ($Result.T13 -eq "RST")             { $Result.Verdict = "СБРОС СЕТИ";        $Result.Color = "Yellow" }
			elseif ($Result.T13 -like "ALERT*")        { $Result.Verdict = "ОПОВЕЩЕНИЕ TLS";    $Result.Color = "Yellow" }
			elseif ($Result.T13 -like "TLS_*" -or $Result.T13 -like "PRX_ERR_*" -or $Result.T13 -in @("TCP_TIMEOUT","PRX_ERR")) {
				$Result.Verdict = "ОШИБКА TLS"; $Result.Color = "Yellow"
			}
			else { $Result.Verdict = "СБОЙ СЕТИ"; $Result.Color = "Red" }
		}
		return $Result
	}

    $vdAuto = Set-Verdict-DualTlsCells -Cell12 $Result.T12 -Cell13 $Result.T13 -RstPhase12 $Result.RstPhase12 -RstPhase13 $Result.RstPhase13
    $proVerdict = Get-ProVerdict -IP $Result.IP -HTTP $Result.HTTP -T12 $Result.T12 -T13 $Result.T13 -RstPhase12 $Result.RstPhase12 -RstPhase13 $Result.RstPhase13
	 $Result.Verdict = $proVerdict.Verdict
	 $Result.Color = $proVerdict.Color
	 return $Result
}

function Test-ScanRowVisualChanged {
    param($OldRow, $NewRow)
    if ($null -eq $OldRow -or $null -eq $NewRow) { return $true }
    # Задержка меняется почти при каждом запуске; сравниваем стабильные поля статуса, чтобы повторное сканирование перерисовывало только значимые изменения.
    $a = "$($OldRow.Number)|$($OldRow.Target)|$($OldRow.IP)|$($OldRow.HTTP)|$($OldRow.T12)|$($OldRow.T13)|$($OldRow.Verdict)|$($OldRow.Color)"
    $b = "$($NewRow.Number)|$($NewRow.Target)|$($NewRow.IP)|$($NewRow.HTTP)|$($NewRow.T12)|$($NewRow.T13)|$($NewRow.Verdict)|$($NewRow.Color)"
    return $a -ne $b
}

# ====================================================================================
# АСИНХРОННОЕ СКАНИРОВАНИЕ
# ====================================================================================
function Close-ScanRunspacePool {
    if ($null -eq $script:ScanRunspacePool) {
        $script:ScanRunspacePoolMax = 0
        return
    }
    try { $script:ScanRunspacePool.Close() } catch { }
    try { $script:ScanRunspacePool.Dispose() } catch { }
    $script:ScanRunspacePool = $null
    $script:ScanRunspacePoolMax = 0
}

function Ensure-ScanRunspacePool {
param(
    [Parameter(Mandatory)][int]$MaxThreads,
    [string[]]$FunctionsToExport = @()
)
if ($MaxThreads -lt 1) { $MaxThreads = 1 }

# Сигнатура набора экспортируемых функций — используется для инвалидации кэша пула.
# Если набор функций изменился (например, после рефакторинга Connect-ThroughProxy),
# пул будет пересоздан, чтобы воркеры получили актуальные определения.
$sig = ($FunctionsToExport | Sort-Object) -join '|'

$needNew = $script:ScanRunspacePoolForceRecreate -or
    ($null -eq $script:ScanRunspacePool) -or
    ($script:ScanRunspacePoolMax -ne $MaxThreads) -or
    ($script:ScanRunspacePoolFunctions -ne $sig)

if (-not $needNew) {
    try {
        if ($script:ScanRunspacePool.RunspacePoolStateInfo.State -ne [System.Management.Automation.Runspaces.RunspacePoolState]::Opened) {
            $needNew = $true
        }
    } catch {
        $needNew = $true
    }
}

if ($needNew) {
    Close-ScanRunspacePool
    $script:ScanRunspacePoolForceRecreate = $false

    # Создаём InitialSessionState и наполняем его функциями, которые должны быть
    # доступны во всех воркерах (Connect-ThroughProxy, Write-DebugLog и т.п.).
    # Это избавляет от необходимости дублировать функции внутри блока $Worker.
    $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault2()

    foreach ($fnName in $FunctionsToExport) {
        $cmd = Get-Command -Name $fnName -CommandType Function -ErrorAction SilentlyContinue
        if ($cmd) {
            try {
                $entry = New-Object System.Management.Automation.Runspaces.SessionStateFunctionEntry(
                    $fnName,
                    $cmd.Definition,
                    [System.Management.Automation.ScopedItemOptions]::AllScope,
                    $null
                )
                [void]$iss.Commands.Add($entry)
                Write-DebugLog "RunspacePool: экспортирована функция '$fnName' в воркеры" "DEBUG"
            } catch {
                Write-DebugLog "RunspacePool: не удалось экспортировать '$fnName': $_" "WARN"
            }
        } else {
            Write-DebugLog "RunspacePool: функция '$fnName' не найдена в текущей сессии — пропущена" "WARN"
        }
    }

    # Создаём пул с пробросом ISS и текущего хоста (важно для корректной работы Write-Host/Write-DebugLog).
    $pool = [runspacefactory]::CreateRunspacePool(1, $MaxThreads, $iss, $host)
    $pool.Open()

    $script:ScanRunspacePool = $pool
    $script:ScanRunspacePoolMax = $MaxThreads
    $script:ScanRunspacePoolFunctions = $sig
    Write-DebugLog "Scan RunspacePool created (max=$MaxThreads, functions=$($FunctionsToExport.Count))" "INFO"
} else {
    Write-DebugLog "Scan RunspacePool reused (max=$MaxThreads, sig=$sig)" "DEBUG"
}

return $script:ScanRunspacePool
}

function Complete-ScanCollectJob {
    param($Job, $Results)
    if ($Job.DoneInBg) { return $false }
    if (-not $Job.Handle.IsCompleted) { return $false }
    try {
        $raw = $Job.PowerShell.EndInvoke($Job.Handle)
        $res = if ($raw.PSObject -and $raw.Count -gt 1) { $raw[0] } else { $raw }
        $res | Add-Member -MemberType NoteProperty -Name "Number" -Value $Job.Number -Force
        $Job.Result = $res
        $Results[$Job.Index] = $res
        $Job.DoneInBg = $true
    } catch {
        $fail = [PSCustomObject]@{
            Target = $Job.Target; Number = $Job.Number; IP = "ERR"; HTTP = "---"
            T12 = "---"; T13 = "---"; Lat = "---"; Verdict = "TIMEOUT"; Color = "Red"
        }
        $Job.Result = $fail
        $Results[$Job.Index] = $fail
        $Job.DoneInBg = $true
    }
    return $true
}

function Start-ScanWithAnimation($Targets, $ProxyConfig, [bool]$PlaceholderRowsVisible = $false) {
    Write-DebugLog "Start-ScanWithAnimation: сбор результатов + водопад (полный / по изменившимся строкам)"
    # Снимок предыдущего скана до перезаписи LastScanResults в вызывающем коде
    $prevSnap = $null
    if ($script:LastScanResults -and $script:LastScanResults.Count -eq $Targets.Count) {
        $prevSnap = @($script:LastScanResults)
    }
    $useFullWaterfall = (-not $script:HasCompletedScan) -or ($null -eq $prevSnap)

    Sync-DynamicColPosFromLayout

    $cpuCount = [Environment]::ProcessorCount
    $poolMin = [int]$CONST.ScanPoolMinWorkers
    $poolDirectMax = [int]$CONST.ScanPoolDirectMax
    $poolProxyMax = [int]$CONST.ScanPoolProxyMax
    $poolCpuMul = [int]$CONST.ScanPoolCpuMultiplier
    $recommendedThreads = [Math]::Max($poolMin, [Math]::Min($poolDirectMax, $cpuCount * $poolCpuMul))
    if ($ProxyConfig.Enabled) {
        $recommendedThreads = [Math]::Min($recommendedThreads, $poolProxyMax)
    }
    $maxThreads = [Math]::Min($Targets.Count, $recommendedThreads)
    Write-DebugLog "Запуск пула потоков: $maxThreads воркеров (CPU=$cpuCount, proxy=$($ProxyConfig.Enabled))."

    $pool = Ensure-ScanRunspacePool -MaxThreads $maxThreads -FunctionsToExport @('Connect-ThroughProxy','Write-DebugLog','Get-ProVerdict','Get-VerdictShortName')
	$jobs = [System.Collections.Generic.List[object]]::new()
	$results = New-Object 'object[]' $Targets.Count
	$completedTasks = 0

    for ($i=0; $i -lt $Targets.Count; $i++) {
        $ps = [PowerShell]::Create().AddScript($Worker).
            AddArgument($Targets[$i]).            # 1. $Target
            AddArgument($ProxyConfig).           # 2. $ProxyConfig
            AddArgument($CONST).                 # 3. $CONST
            AddArgument($DebugLogFile).          # 4. $DebugLogFile
            AddArgument([bool](Test-DebugLogEnabled)). # 5. effective debug (env или конфиг)
            AddArgument($script:DnsCache).       # 6. $DnsCache
            AddArgument($script:DnsCacheLock).   # 7. $DnsCacheLock
            AddArgument($script:NetInfo).        # 8. $NetInfo
            AddArgument($script:Config.IpPreference). # 9. $IpPreference
            AddArgument([string]$script:Config.TlsMode). # 10. $TlsMode
            AddArgument([bool]($script:Config.ScanParallelTlsFirstPass -eq $true)) # параллельный первый проход TLS

        $ps.RunspacePool = $pool
        [void]$jobs.Add([PSCustomObject]@{
            PowerShell = $ps; Handle = $ps.BeginInvoke(); Index = $i; Number = $i + 1
            Target = $Targets[$i]; DoneInBg = $false; Result = $null; Revealed = $false
        })
    }

    # Первый скан рисует пустые строки только в видимом viewport. Повторный скан оставляет прошлые результаты.
    Sync-DynamicColPosFromLayout
    $vpInit = Get-TableViewportIndexRange -TargetCount $Targets.Count
    if ($useFullWaterfall -and -not $PlaceholderRowsVisible) {
        for ($pi = [int]$vpInit.StartIdx; $pi -le [int]$vpInit.EndIdx; $pi++) {
            $jb = $jobs[$pi]
            $ph = New-PlaceholderResultRow -Number $jb.Number -Target $jb.Target
            $screenRow = [int]$vpInit.Layout.TableBodyStart + ($pi - [int]$vpInit.StartIdx)
            Write-ResultLine -row $screenRow -result $ph
        }
        Update-TableBottomScrollRule -Layout $vpInit.Layout
    }
    try {
        $script:ScanLayoutSnapW = [Console]::WindowWidth
        $script:ScanLayoutSnapH = [Console]::WindowHeight
    } catch {
        $script:ScanLayoutSnapW = $null
        $script:ScanLayoutSnapH = $null
    }
    $script:ResizePendingSince = $null

    $aborted = $false
    $frameCounter = 0
    $animTargetMs = 1000.0 / [double]($CONST.AnimFps)
    $frameSw = [System.Diagnostics.Stopwatch]::StartNew()

    # Троттлинг статус-бара: полная строка не каждый кадр (~30 FPS), чтобы не «дребезжало»
    $scanBarLastMs = [Environment]::TickCount64
    $scanBarLastDone = -9999
    $scanBarLastBucket = -9999
    $uiThrottleCollect = if ($CONST.UiScan -and $null -ne $CONST.UiScan.StatusBarThrottleCollectMs) { [int]$CONST.UiScan.StatusBarThrottleCollectMs } else { 240 }
    $headerStatusLastMs = -9999

    # --- ЭТАП 1 ---
    while (-not $aborted) {
        $frameCounter++

        $tcScan = [Math]::Max(1, $Targets.Count)
        $pctScan = $completedTasks / [double]$tcScan
        $resizedScan = Test-ScanPhaseConsoleLayoutChanged
        $nowBar = [Environment]::TickCount64
        if (($nowBar - $headerStatusLastMs) -ge 250) {
            $headerStatusLastMs = $nowBar
            $null = Update-DynamicHeaderStatus
            try { Update-YoutubeDiagnosticHeader } catch {}
        }
        # Шаги прогресса по 10% (ранее *40, то есть около 2,5%) — меньше обновлений строки статуса
        $bucketScan = [int]($pctScan * 10)
        if ($resizedScan -or ($completedTasks -ne $scanBarLastDone) -or (($nowBar - $scanBarLastMs) -ge $uiThrottleCollect) -or ($bucketScan -ne $scanBarLastBucket)) {
            $scanBarLastMs = $nowBar
            $scanBarLastDone = $completedTasks
            $scanBarLastBucket = $bucketScan
            Invoke-ScanRedrawIfConsoleResized -LiveResults $results -Targets $Targets -StatusBarMessage "[ СКАН ] Проверено: $completedTasks / $tcScan" -Progress $pctScan
        }

        $null = Poll-TableMouseWheel -Results $results
        if ([Console]::KeyAvailable) {
            $sk = [Console]::ReadKey($true).Key
            if ($sk -in @("Q", "Escape")) {
                [Console]::CursorVisible = $false
                try { [Console]::CursorSize = 1 } catch { }
                $aborted = $true; break
            }
            elseif (Invoke-CoalescedTableScroll -FirstKey $sk -Results $results) {
                # видимая область уже была отрисована после объединения нажатий клавиш
            }
        }

        foreach ($j in $jobs) {
            if (Complete-ScanCollectJob -Job $j -Results $results) { $completedTasks++ }
        }

        if ($completedTasks -ge $Targets.Count) { break }

        $waitMs = [int][math]::Floor($animTargetMs - $frameSw.Elapsed.TotalMilliseconds)
        if ($waitMs -lt 0) { $waitMs = 0 }
        $pendingHandles = New-Object System.Collections.Generic.List[System.Threading.WaitHandle]
        foreach ($j in $jobs) {
            if (-not $j.DoneInBg -and $j.Handle) {
                try { [void]$pendingHandles.Add($j.Handle.AsyncWaitHandle) } catch { }
            }
        }
        if ($pendingHandles.Count -eq 1) {
            [void]$pendingHandles[0].WaitOne($waitMs)
        } elseif ($pendingHandles.Count -gt 1) {
            $arr = $pendingHandles.ToArray()
            if ($arr.Length -gt 63) {
                $chunk = New-Object System.Threading.WaitHandle[] 63
                [Array]::Copy($arr, $chunk, 63)
                [void][System.Threading.WaitHandle]::WaitAny($chunk, $waitMs)
            } else {
                [void][System.Threading.WaitHandle]::WaitAny($arr, $waitMs)
            }
        } elseif ($waitMs -gt 0) {
            [System.Threading.Thread]::Sleep($waitMs)
        }
        $frameSw.Restart()
    }

    # При отмене останавливаем незавершённые рабочие задачи, чтобы Runspace возвращались в общий пул.
    if ($aborted) {
        foreach ($j in $jobs) {
            if (-not $j.DoneInBg) {
                try { $j.PowerShell.Stop() } catch { $script:ScanRunspacePoolForceRecreate = $true }
                try {
                    if ($j.Handle) { $null = $j.PowerShell.EndInvoke($j.Handle) }
                } catch { }
                $j.DoneInBg = $true
            }
        }
    }
    foreach ($j in $jobs) { try { $j.PowerShell.Dispose() } catch {} }

    $commitResults = $true
    $returnResults = $results

    # --- Отмена: не заменяем хорошие результаты прошлого сканирования пустыми значениями или IDLE ---
    if ($aborted) {
        if ($script:HasCompletedScan -and $prevSnap) {
            Write-DebugLog "Scan aborted — keeping previous LastScanResults" "INFO"
            $commitResults = $false
            $returnResults = $prevSnap
            # Перерисовываем видимую область, чтобы экран соответствовал сохранённым результатам
            $vpAbort = Get-TableViewportIndexRange -TargetCount $prevSnap.Count
            for ($ai = [int]$vpAbort.StartIdx; $ai -le [int]$vpAbort.EndIdx; $ai++) {
                if ($prevSnap[$ai]) {
                    $screenRow = [int]$vpAbort.Layout.TableBodyStart + ($ai - [int]$vpAbort.StartIdx)
                    Write-ResultLine -row $screenRow -result $prevSnap[$ai]
                }
            }
            Update-TableBottomScrollRule -Layout $vpAbort.Layout
        } else {
            Write-DebugLog "Scan aborted — filling unfinished rows as SCAN ABORTED" "INFO"
            for ($ai = 0; $ai -lt $Targets.Count; $ai++) {
                if ($null -eq $results[$ai]) {
                    $results[$ai] = New-AbortedResultRow -Number ($ai + 1) -Target $Targets[$ai]
                }
            }
            $vpAbort = Get-TableViewportIndexRange -TargetCount $Targets.Count
            for ($ai = [int]$vpAbort.StartIdx; $ai -le [int]$vpAbort.EndIdx; $ai++) {
                $screenRow = [int]$vpAbort.Layout.TableBodyStart + ($ai - [int]$vpAbort.StartIdx)
                Write-ResultLine -row $screenRow -result $results[$ai]
            }
            Update-TableBottomScrollRule -Layout $vpAbort.Layout
            $returnResults = $results
            $commitResults = $true
        }
        Draw-StatusBar -Message "[ ОСТАНОВЛЕНО ] Сканирование прервано" -Fg "Black" -Bg "Red"
    }

    # --- ЭТАП 2: «водопад» — первый успешный проход полностью; дальше только задержка на изменившихся строках ---
    if (-not $aborted) {
        $totalCount = $Targets.Count
        $frameCounter = 0
        $revealFps = [double]$CONST.AnimFps
        if ($CONST.UiScan -and ($null -ne $CONST.UiScan.RevealAnimFps)) {
            try {
                $ri = [int]$CONST.UiScan.RevealAnimFps
                if ($ri -gt 0) { $revealFps = [double]$ri }
            } catch { }
        }
        $animTargetMs = 1000.0 / $revealFps
        $frameSw.Restart()
        $revealBarLastMs = [Environment]::TickCount64
        $revealBarLastBucket = -9999
        $uiThrottleReveal = if ($CONST.UiScan -and $null -ne $CONST.UiScan.StatusBarThrottleRevealMs) { [int]$CONST.UiScan.StatusBarThrottleRevealMs } else { 280 }
        # Рассчитываем масштаб полос LAT до первого Write-ResultLine (значение LatBarMaxMs=1 по умолчанию делало все полосы сплошными).
        try { Update-LatBarScale -Results $results } catch { }

        for ($i = 0; $i -lt $totalCount; $i++) {
            $frameCounter++

            $pctReveal = ($i + 1) / [double][Math]::Max(1, $totalCount)
            $resizedReveal = Test-ScanPhaseConsoleLayoutChanged
            $nowRv = [Environment]::TickCount64
            if (($nowRv - $headerStatusLastMs) -ge 250) {
                $headerStatusLastMs = $nowRv
                $null = Update-DynamicHeaderStatus
            }
            $bucketRv = [int]($pctReveal * 10)
            if ($resizedReveal -or (($nowRv - $revealBarLastMs) -ge $uiThrottleReveal) -or ($bucketRv -ne $revealBarLastBucket)) {
                $revealBarLastMs = $nowRv
                $revealBarLastBucket = $bucketRv
                Invoke-ScanRedrawIfConsoleResized -LiveResults $results -Targets $Targets -StatusBarMessage "[ СКАН ] Отображение: $($i+1) / $totalCount" -Progress $pctReveal
            }

            $j = $jobs[$i]
            $res = $results[$i]

            if ($null -eq $res) {
                $res = [PSCustomObject]@{
                    Target=$j.Target; Number=$j.Number; IP="ERR"; HTTP="---";
                    T12="---"; T13="---"; Lat="---"; Verdict="TIMEOUT"; Color="Red"
                }
                $results[$i] = $res
            }

            $rowChanged = $true
            if (-not $useFullWaterfall -and $prevSnap -and $i -lt $prevSnap.Count) {
                $rowChanged = Test-ScanRowVisualChanged -OldRow $prevSnap[$i] -NewRow $res
            }

            $screenRow = Get-TableScreenRow -TargetIndex $i -TargetCount $totalCount
            if ($screenRow -ge 0) {
                if ($useFullWaterfall -or $rowChanged) {
                    Write-ResultLine -row $screenRow -result $res
                    $sleepMs = $animTargetMs - $frameSw.Elapsed.TotalMilliseconds
                    if ($sleepMs -gt 0.5) { [System.Threading.Thread]::Sleep([int][math]::Floor($sleepMs)) }
                }
                else {
                    Write-ResultLatency -row $screenRow -result $res
                }
                $frameSw.Restart()
            }

            $null = Poll-TableMouseWheel -Results $results
            if ([Console]::KeyAvailable) {
                $rk = [Console]::ReadKey($true).Key
                if ($rk -in @("Q", "Escape")) { break }
                elseif (Invoke-CoalescedTableScroll -FirstKey $rk -Results $results) {
                    # видимая область уже была отрисована после объединения нажатий клавиш
                }
            }
        }

        $script:HasCompletedScan = $true
        $returnResults = $results
        $commitResults = $true
        Draw-StatusBar
    }

    # Обновляем NetInfo только при необходимости (skip on abort to return to Idle faster)
    if (-not $aborted) {
    $currentISP = $script:NetInfo.ISP
    $currentLOC = $script:NetInfo.LOC
    $cacheAge = (Get-Date).Ticks - $script:NetInfo.TimestampTicks
    $ageMinutes = [TimeSpan]::FromTicks($cacheAge).TotalMinutes

    $needUpdate = $false
    if ($ageMinutes -gt 30) {
        Write-DebugLog "NetInfo устарел (${ageMinutes} мин), обновляем"
        $needUpdate = $true
    }
    if ($currentISP -eq "Loading..." -or $currentISP -eq "Detecting..." -or $currentISP -eq "Unknown") {
        Write-DebugLog "ISP не определён, обновляем"
        $needUpdate = $true
    }
    if ($currentISP -eq "Background update" -or $currentLOC -eq "Next scan") {
        Write-DebugLog "ISP временный (фон), обновляем"
        $needUpdate = $true
    }

    if ($needUpdate) {
        Write-DebugLog "NetInfo needs refresh — starting background updater (non-blocking)" "INFO"
        Start-BackgroundNetInfoUpdate
    } else {
        Write-DebugLog "NetInfo актуален, пропускаем обновление (ISP=$currentISP, возраст=${ageMinutes} мин)"
    }

    # Ложный IPv6: только если скан завершён полностью и каждая строка — IP BLOCK или UNKNOWN
    $resolved = @($results | Where-Object { $_ })
    $nonIpBlock = @($resolved | Where-Object { $_.Verdict -ne "IP BLOCK" -and $_.Verdict -ne "UNKNOWN" })
    $allIpBlock = ($resolved.Count -gt 0) -and ($resolved.Count -eq $results.Count) -and ($nonIpBlock.Count -eq 0)
    if ($allIpBlock -and $script:NetInfo.HasIPv6 -eq $true) {
        Write-DebugLog "Все тесты дали IP BLOCK, но HasIPv6=true. Переключаем HasIPv6 в false." "WARN"
        $script:NetInfo.HasIPv6 = $false
        if ($script:Config.NetCache) { $script:Config.NetCache.HasIPv6 = $false }
        Save-Config $script:Config
        if ($script:DnsCacheLock.WaitOne(1000)) {
            $toRemove = @()
            foreach ($key in $script:DnsCache.Keys) {
                if ($script:DnsCache[$key] -match ':') { $toRemove += $key }
            }
            foreach ($key in $toRemove) { $script:DnsCache.Remove($key) }
            [void]$script:DnsCacheLock.ReleaseMutex()
        }
    }

    # Обновляем ширину IP колонки на основе реальных результатов
    if ($results) {
        $maxIp = ($results | ForEach-Object {
            if ($_ -and $_.IP -and $_.IP -ne "[ PROXIED ]") { $_.IP.Length } else { 16 }
        } | Measure-Object -Maximum).Maximum
        $script:IpColumnWidth = [Math]::Max($maxIp, 16)
    }
    } # конец блока NetInfo при условии -not $aborted

    Sync-DynamicColPosFromLayout
    $script:ScanLayoutSnapW = $null
    $script:ScanLayoutSnapH = $null
    $script:ResizePendingSince = $null
    Update-UiConsoleSnapshot
    return [PSCustomObject]@{
        Results = $returnResults
        Aborted = $aborted
        CommitResults = $commitResults
    }
}

function Sync-DnsCacheFromConfig {
    $script:DnsCache = [hashtable]::Synchronized(@{})
    if ($script:Config.DnsCache -and $script:Config.DnsCache.PSObject) {
        foreach ($prop in $script:Config.DnsCache.PSObject.Properties) {
            if ($prop.MemberType -eq "NoteProperty") { $script:DnsCache[$prop.Name] = $prop.Value }
        }
    }
}

function Test-InternetAvailable {
    $timeoutMs = 1800
    $targets = @(
        @{ Host = "www.microsoft.com"; Port = 443; Url = "https://www.microsoft.com/" },
        @{ Host = "www.cloudflare.com"; Port = 443; Url = "https://www.cloudflare.com/cdn-cgi/trace" },
        @{ Host = "www.google.com"; Port = 443; Url = "https://www.google.com/generate_204" },
        @{ Host = "connectivitycheck.gstatic.com"; Port = 443; Url = "https://connectivitycheck.gstatic.com/generate_204" },
        @{ Host = "www.apple.com"; Port = 443; Url = "https://www.apple.com/library/test/success.html" }
    )

    # При явном прокси проверяем маршрут именно через него; отказ одного узла
    # не отменяет успешное соединение с остальными узлами пула.
    if ($global:ProxyConfig -and $global:ProxyConfig.Enabled) {
        foreach ($target in $targets) {
            $tunnel = $null
            try {
                $tunnel = Connect-ThroughProxy -TargetHost $target.Host -TargetPort $target.Port `
                    -ProxyConfig $global:ProxyConfig -Timeout $timeoutMs
                if ($tunnel -and $tunnel.Tcp -and $tunnel.Tcp.Connected) {
                    return $true
                }
            } catch {
                Write-DebugLog "Connectivity probe via proxy failed for $($target.Host): $($_.Exception.Message)" "INFO"
            } finally {
                if ($tunnel -and $tunnel.Tcp) {
                    try { $tunnel.Tcp.Close() } catch { }
                }
            }
        }
        return $false
    }

    # Проверяем независимые HTTPS-узлы. Один успешный ответ достаточен;
    # таймаут, DNS-ошибка или отказ отдельного сервера не означают offline.
    foreach ($target in $targets) {
        $request = $null
        $response = $null
        try {
            $request = [System.Net.HttpWebRequest]::Create([string]$target.Url)
            $request.Method = "GET"
            $request.Timeout = $timeoutMs
            $request.ReadWriteTimeout = $timeoutMs
            $request.UserAgent = "YT-DPI connectivity-check"
            $request.AllowAutoRedirect = $false
            $request.KeepAlive = $false
            $request.Proxy = [System.Net.WebRequest]::DefaultWebProxy
            $request.AddRange(0, 0)

            try {
                $response = $request.GetResponse()
            } catch [System.Net.WebException] {
                # HTTP-ответ (например, 403/404/5xx) подтверждает доступность
                # удалённого узла; сетевые ошибки без HTTP-ответа — нет.
                if ($_.Exception.Response) {
                    $response = $_.Exception.Response
                } else {
                    throw
                }
            }

            if ($response) {
                $statusCode = [int]$response.StatusCode
                if (($statusCode -ge 200 -and $statusCode -lt 300) -or ($statusCode -ge 400 -and $statusCode -lt 600 -and $statusCode -ne 407)) {
                    return $true
                }
                Write-DebugLog "Connectivity probe returned HTTP $statusCode from $($target.Host)" "INFO"
            }
        } catch {
            Write-DebugLog "Connectivity probe failed for $($target.Host): $($_.Exception.Message)" "INFO"
        } finally {
            if ($response) {
                try { $response.Close() } catch { }
            }
            if ($request) {
                try { $request.Abort() } catch { }
            }
        }
    }

    return $false
}

function Update-TargetsBeforeScan {
    $contextChanged = $false
    $preparationFailed = $false
    $currentContext = Get-GeoProxyCacheKey
    $cachedContext = ''

    if ($script:Config.NetCache -and $script:Config.NetCache.NetworkContextKey) {
        $cachedContext = [string]$script:Config.NetCache.NetworkContextKey
    }

    $contextMatches = ($cachedContext -eq $currentContext)

    # Используем кэш только для текущего сетевого контекста.
    if ((Test-NetInfoUsable $script:Config.NetCache) -and $contextMatches) {
        $script:NetInfo = $script:Config.NetCache
    }

    $timestamp = 0L
    if ($script:NetInfo -and $script:NetInfo.TimestampTicks) {
        $timestamp = [long]$script:NetInfo.TimestampTicks
    }

    $ageMinutes = if ($timestamp -gt 0) {
        $ageTicks = [long]((Get-Date).Ticks - $timestamp)
        if ($ageTicks -lt 0) { $ageTicks = 0L }
        [TimeSpan]::FromTicks($ageTicks).TotalMinutes
    } else {
        999999
    }

    $netInfoContext = ''
    if ($script:NetInfo -and $script:NetInfo.NetworkContextKey) {
        $netInfoContext = [string]$script:NetInfo.NetworkContextKey
    }

    $needUpdate = (-not $contextMatches) -or
        ($netInfoContext -ne $currentContext) -or
        ($ageMinutes -gt 10) -or
        (-not (Test-NetInfoUsable $script:NetInfo))

    if ($needUpdate) {
        Write-DebugLog "NetInfo refresh required: contextMatch=$contextMatches, age=$([math]::Round($ageMinutes,1)) min" "INFO"

        Draw-StatusBar -Message "[ СЕТЬ ] Обнаружена смена сети — обновление CDN / провайдера / места..." -Fg "Black" -Bg "Yellow"

        # Не позволяем старой фоновой задаче перезаписать новые данные.
        $oldJob = Get-Job -Name "NetInfoUpdater" -ErrorAction SilentlyContinue
        if ($oldJob) {
            try { Stop-Job $oldJob -ErrorAction SilentlyContinue } catch {}
            try { Remove-Job $oldJob -Force -ErrorAction SilentlyContinue } catch {}
        }
        $script:NetInfoUpdating = $false

        try {
            # Синхронно обновляем данные через текущий прокси / VPN.
            $newNetInfo = Get-NetworkInfo
            $afterContext = Get-GeoProxyCacheKey

            if ($afterContext -ne $currentContext) {
                $contextChanged = $true
                Write-DebugLog "NetInfo refresh discarded: network context changed during update." "WARN"
                Draw-StatusBar -Message "[ СЕТЬ ] Сеть снова изменилась. Запустите сканирование ещё раз." -Fg "Black" -Bg "Red"
                throw "Сетевой контекст изменился во время обновления NetInfo."
            }

            if (Test-NetInfoUsable $newNetInfo) {
                $script:NetInfo = $newNetInfo
                $null = Set-NetInfoCacheIfUsable $newNetInfo
                Save-Config $script:Config

                Write-DebugLog "NetInfo синхронно обновлен перед сканированием: CDN=$($newNetInfo.CDN), ISP=$($newNetInfo.ISP), LOC=$($newNetInfo.LOC)" "INFO"

                Update-NetInfoPanel $script:NetInfo
                Draw-StatusBar -Message "[ СЕТЬ ] CDN и сведения о провайдере обновлены. Подготовка сканирования..." -Fg "Black" -Bg "Green"
            }
            else {
                # Если старые сведения всё ещё относятся к текущей сети, не блокируем скан:
                # обновление ISP/GEO могло временно не пройти. При смене контекста старые данные непригодны.
                $preparationFailed = ($netInfoContext -ne $currentContext) -or (-not (Test-NetInfoUsable $script:NetInfo))
                Write-DebugLog "NetInfo refresh returned unusable ISP/LOC; fallbackValid=$(-not $preparationFailed)." "WARN"
                Draw-StatusBar -Message "[ СЕТЬ ] Не удалось определить провайдера и место. Оставлены прежние данные." -Fg "Black" -Bg "Yellow"
            }
        }
        catch {
            if (-not $contextChanged) {
                $preparationFailed = ($netInfoContext -ne $currentContext) -or (-not (Test-NetInfoUsable $script:NetInfo))
            }
            Write-DebugLog "NetInfo synchronous refresh failed: $_" "ERROR"
            if ($_.Exception.Message -notlike "Сетевой контекст изменился*") {
                Draw-StatusBar -Message "[ СЕТЬ ] Ошибка обновления. Оставлены прежние данные." -Fg "Black" -Bg "Yellow"
            }
        }
    }
    else {
        Write-DebugLog "NetInfo актуален для текущего контекста (ISP=$($script:NetInfo.ISP), возраст=$([math]::Round($ageMinutes,1)) мин)"
    }

    $finalContext = ''
    try { $finalContext = [string](Get-GeoProxyCacheKey) } catch { }
    if ($finalContext -and $currentContext -and $finalContext -ne $currentContext) {
        $contextChanged = $true
        Write-DebugLog "Сетевой контекст изменился во время подготовки сканирования" 'WARN'
    }

    $NewTargets = Get-Targets -NetInfo $script:NetInfo
    $oldTargetsKey = if ($script:Targets) { (@($script:Targets) -join "`n") } else { "" }
    $newTargetsKey = if ($NewTargets) { (@($NewTargets) -join "`n") } else { "" }

    $NeedClear = ($NewTargets.Count -ne $script:Targets.Count)
    $NeedTableRefresh = $NeedClear -or ($oldTargetsKey -ne $newTargetsKey)

    $script:Targets = $NewTargets

    if ($NeedTableRefresh) {
        $script:TableScrollOffset = 0
        $null = Clamp-TableScroll -TargetCount $script:Targets.Count
    }

    $rowsBeforeScan = if (
        -not $NeedTableRefresh -and
        $script:LastScanResults -and
        $script:LastScanResults.Count -eq $script:Targets.Count
    ) {
        $script:LastScanResults
    } else {
        $null
    }

    return [PSCustomObject]@{
        NeedClear = $NeedClear
        NeedTableRefresh = $NeedTableRefresh
        RowsBeforeScan = $rowsBeforeScan
        ContextChanged = $contextChanged
        PreparationFailed = $preparationFailed
    }
}


function Update-NetInfoFromCompletedJob {
    $bgJob = Get-Job -Name "NetInfoUpdater" -ErrorAction SilentlyContinue
    if ($bgJob -and $bgJob.State -eq "Completed") {
        $newNetInfo = Receive-Job $bgJob
        Remove-Job $bgJob
        $script:NetInfoUpdating = $false
        if ($newNetInfo -and (Test-NetInfoUsable $newNetInfo)) {
            $jobContext = [string]$newNetInfo.NetworkContextKey
            $currentContext = ''
            try { $currentContext = [string](Get-GeoProxyCacheKey) } catch { }
            if ($jobContext -and $currentContext -and $jobContext -ne $currentContext) {
                Write-DebugLog "Фоновый NetInfo отброшен: сетевой контекст изменился" "WARN"
                return
            }
            Write-DebugLog "NetInfo обновлен в фоне, обновляем UI" "INFO"
            $null = Set-NetInfoCacheIfUsable $newNetInfo
            $oldTargetsKey = if ($script:Targets) { (@($script:Targets) -join "`n") } else { "" }
            $script:NetInfo = $newNetInfo
            $script:Targets = Get-Targets -NetInfo $script:NetInfo
            $newTargetsKey = if ($script:Targets) { (@($script:Targets) -join "`n") } else { "" }
            Save-Config $script:Config
            if (-not $script:HasCompletedScan) {
                if ($oldTargetsKey -ne $newTargetsKey) {
                    Show-MainInterface $script:NetInfo $script:Targets $null $false
                } else {
                    Update-NetInfoPanel $script:NetInfo
                }
                $null = Update-DynamicHeaderStatus -Force
                Draw-StatusBar
                return
            }
            Update-NetInfoPanel $script:NetInfo
            $null = Update-DynamicHeaderStatus -Force
        }
    }
}

function Save-ScanReport {
    Write-DebugLog "Сохранение отчёта"
    if (-not $script:BatchMode) {
        Draw-StatusBar -Message "[ ОЖИДАНИЕ ] Сохранение результатов..." -Fg "Black" -Bg "Cyan"
    }
    $logPath = if ($script:TxtReportPath) { $script:TxtReportPath } else { Join-Path -Path $script:ParentDirForReports -ChildPath $CONST.Batch.DefaultTxtName }
    if (Get-Command Save-ScanReportToPath -ErrorAction SilentlyContinue) {
        $null = Save-ScanReportToPath -Path $logPath
    } else {
        # минимальный резервный вариант
        Draw-StatusBar -Message "[ ОШИБКА ] Не найдена функция сохранения отчёта" -Fg "White" -Bg "Red"
        return
    }
    $jsonPath = $script:JsonReportPath
    if (-not $jsonPath) {
        $jsonPath = Join-Path (Split-Path -Parent $logPath) "YT-DPI_Report.json"
    }
    if (Get-Command Export-YtDpiJsonReport -ErrorAction SilentlyContinue) {
        Export-YtDpiJsonReport -Path $jsonPath
    }
    if (-not $script:BatchMode) {
        Start-Sleep -Seconds 2
        Draw-StatusBar
        Clear-KeyBuffer
    }
}

function Get-MainTableResults {
    if ($script:LastScanResults -and $script:Targets -and $script:LastScanResults.Count -eq $script:Targets.Count) {
        return $script:LastScanResults
    }
    return $null
}

function Invoke-DnsScanAction {
    Write-DebugLog "DNS scan mode [D]"
    $row = Get-FeedbackRow -count $script:Targets.Count
    Write-StatusLine -Row $row -Message "" -Fg "White" -Bg "Black"
    if (-not (Get-Command Invoke-DnsCompareProbe -ErrorAction SilentlyContinue)) {
        Write-StatusLine -Row $row -Message "[ DNS ] DNS probe unavailable" -Fg "White" -Bg "DarkRed"
        Start-Sleep -Seconds 2
        Draw-StatusBar
        Clear-KeyBuffer
        return
    }
    Write-StatusLine -Row $row -Message "[ DNS ] System resolve vs DoH (Cloudflare/Google)..." -Fg "White" -Bg "DarkCyan"
    $rows = $null
    try {
        $rows = @(Invoke-DnsCompareProbe)
    } catch {
        Write-DebugLog "Invoke-DnsScanAction: $_" "ERROR"
        Write-StatusLine -Row $row -Message ("[ DNS ] Error: {0}" -f $_.Exception.Message) -Fg "White" -Bg "DarkRed"
        Start-Sleep -Seconds 3
        Draw-StatusBar
        Clear-KeyBuffer
        return
    }
    $bad = @($rows | Where-Object { $_.Status -ne "OK" })
    $bg = if ($bad.Count -gt 0) { "DarkYellow" } else { "DarkGreen" }
    $summary = if ($bad.Count -gt 0) {
		($bad | ForEach-Object { "{0}={1}" -f $_.Host, (Get-DnsCompareDisplay $_.Status) }) -join '; '
	} else {
		("все OK ({0} узлов)" -f $rows.Count)
	}
    if ($summary.Length -gt 90) { $summary = $summary.Substring(0, 87) + "..." }
    $resultMsg = "[ DNS ] $summary  [ENTER/ESC]"
    Write-StatusLine -Row $row -Message $resultMsg -Fg "White" -Bg $bg
    Write-DebugLog ("DNS scan: {0}" -f (($rows | ForEach-Object { "{0}:{1}" -f $_.Host, $_.Status }) -join ", "))
    while ($true) {
        if (Test-UiConsoleLayoutChanged) {
            $null = Invoke-FullUiRedrawIfConsoleResized
            $row = Get-FeedbackRow -count $script:Targets.Count
            Write-StatusLine -Row $row -Message $resultMsg -Fg "White" -Bg $bg
        }
        $dnsClick = Read-ConsoleMouseClick
        if ($null -ne $dnsClick -and $dnsClick.Y -eq $row) { break }
        if ([Console]::KeyAvailable) {
            $dk = [Console]::ReadKey($true).Key
            if ($dk -in @("Enter", "Escape", "Spacebar", "D")) { break }
        }
        Start-Sleep -Milliseconds 50
    }
    Write-StatusLine -Row $row -Message "" -Fg "White" -Bg "Black"
    Draw-StatusBar
    Clear-KeyBuffer
}


# ====================================================================================
# ДОПОЛНИТЕЛЬНАЯ ДИАГНОСТИКА
# ====================================================================================
function Complete-PostScanExtrasFinalize {
    $rstCh = 0; $rstPost = 0
    if ($script:LastScanResults) {
        foreach ($r in @($script:LastScanResults)) {
            if (-not $r) { continue }
            foreach ($ph in @($r.RstPhase12, $r.RstPhase13)) {
                if ($ph -eq "RST_CH") { $rstCh++ }
                elseif ($ph -eq "RST_POST") { $rstPost++ }
            }
        }
    }
    $script:ExtraDiag.RstStats = @{ RstCh = $rstCh; RstPost = $rstPost }
    New-DiagnosticRecommendations -ScanRows $script:LastScanResults -Extra $script:ExtraDiag | Out-Null
    try { Update-LatBarScale -Results $script:LastScanResults } catch { }
}


# ====================================================================================
# YOUTUBE DELIVERY DIAGNOSTICS (YCD + YRM + YTI)
# Локальная диагностика выбранного YouTube CDN. Не является удалённой контрольной точкой.
# Все сетевые запросы соблюдают текущий HTTP proxy; SOCKS5 использует существующий
# Invoke-WebRequestViaProxy для discovery. Range-проверка через SOCKS5 явно пропускается,
# если транспортный адаптер не может гарантировать тот же путь.
# ====================================================================================
function Get-YoutubePlayerStreamUrl {
    param([string]$WatchHtml)
    $script:YoutubePlayerExtraction = [PSCustomObject]@{ Status='NOT_FOUND'; Detail=''; CipherCount=0 }
    if ([string]::IsNullOrEmpty($WatchHtml)) { $script:YoutubePlayerExtraction.Status='EMPTY_WATCH'; return $null }

    $decoded = $WatchHtml -replace '\\u0026','&' -replace '\\u003d','=' -replace '\\u0025','%' -replace '\\/','/'
    $patterns = @(
        '"url"\s*:\s*"(https?:[^"\r\n]*videoplayback[^"\r\n]*)"',
        '"url"\s*:\s*"(https?:[^"\r\n]*googlevideo[^"\r\n]*)"'
    )
    foreach ($pattern in $patterns) {
        $m=[regex]::Match($decoded,$pattern,[Text.RegularExpressions.RegexOptions]::IgnoreCase)
        if($m.Success){
            try {
                $u=[System.Text.RegularExpressions.Regex]::Unescape($m.Groups[1].Value)
                $uri=[Uri]$u
                if($uri.Host -match '(^|\.)googlevideo\.com$' -and $uri.AbsolutePath -match 'videoplayback'){
                    $script:YoutubePlayerExtraction.Status='URL_EXTRACTED'; $script:YoutubePlayerExtraction.Detail='plain_format_url'
                    return $uri.AbsoluteUri
                }
            } catch {}
        }
    }

    # Разбираем signatureCipher/cipher, но не считаем зашифрованное поле s готовой подписью.
    $cipherMatches=[regex]::Matches($decoded,'"(?:signatureCipher|cipher)"\s*:\s*"((?:\\.|[^"\\])*)"',[Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $script:YoutubePlayerExtraction.CipherCount=$cipherMatches.Count
    foreach($cm in $cipherMatches){
        try {
            $raw=[System.Text.RegularExpressions.Regex]::Unescape($cm.Groups[1].Value)
            $parts=@{}
            foreach($pair in ($raw -split '&')){
                $kv=$pair -split '=',2
                if($kv.Count -eq 2){$parts[[Uri]::UnescapeDataString($kv[0])]=[Uri]::UnescapeDataString($kv[1].Replace('+','%20'))}
            }
            if(-not $parts.ContainsKey('url')){continue}
            $u=[string]$parts['url']
            if($parts.ContainsKey('sig') -or $parts.ContainsKey('signature')){
                $sig=if($parts.ContainsKey('sig')){[string]$parts['sig']}else{[string]$parts['signature']}
                $sp=if($parts.ContainsKey('sp') -and $parts['sp']){[string]$parts['sp']}else{'signature'}
                $sep=if($u.Contains('?')){'&'}else{'?'}
                $u += $sep + [Uri]::EscapeDataString($sp) + '=' + [Uri]::EscapeDataString($sig)
                $uri=[Uri]$u
                if($uri.Host -match '(^|\.)googlevideo\.com$' -and $uri.AbsolutePath -match 'videoplayback'){
                    $script:YoutubePlayerExtraction.Status='URL_EXTRACTED'; $script:YoutubePlayerExtraction.Detail='cipher_contains_clear_signature'
                    return $uri.AbsoluteUri
                }
            } elseif($parts.ContainsKey('s')) {
                $script:YoutubePlayerExtraction.Status='CIPHER_REQUIRED'
                $script:YoutubePlayerExtraction.Detail='encrypted_signature_requires_player_js_decipher'
            }
        } catch {}
    }
    if($script:YoutubePlayerExtraction.Status -ne 'CIPHER_REQUIRED'){$script:YoutubePlayerExtraction.Status='URL_NOT_EXPOSED';$script:YoutubePlayerExtraction.Detail='no_plain_or_signed_format_url'}
    return $null
}

function Get-YoutubeDiagnosticContextLabel {
    # DIRECT означает отсутствие прикладного прокси. Наличие VPN-адаптера
    # показываем отдельно; это подсказка, а не доказательство маршрута конкретного сокета.
    if ($global:ProxyConfig -and $global:ProxyConfig.Enabled) {
        return [string]$global:ProxyConfig.Type
    }
    $vpn = Get-VpnUiStatus
    if ($vpn -and $vpn.State -eq 'ACTIVE') {
        return 'DIRECT VIA VPN (ADAPTER HINT)'
    }
    return 'DIRECT'
}

function Get-YoutubePlayerStreamUrlFromInnertube {
    param([string]$WatchHtml, [string]$VideoId)
    if ([string]::IsNullOrEmpty($WatchHtml) -or [string]::IsNullOrEmpty($VideoId)) { return $null }

    # Берём API key и clientVersion из полученной страницы, не зашиваем ключ в код.
    $apiMatch = [regex]::Match($WatchHtml, '"INNERTUBE_API_KEY"\s*:\s*"([^"]+)"')
    if (-not $apiMatch.Success) {
        if ($script:YoutubePlayerExtraction) {
            $script:YoutubePlayerExtraction.Detail += '; innertube_api_key_not_found'
        }
        return $null
    }
    $apiKey = $apiMatch.Groups[1].Value
    $versionMatch = [regex]::Match($WatchHtml, '"clientVersion"\s*:\s*"([^"]+)"')
    $webVersion = if ($versionMatch.Success) { $versionMatch.Groups[1].Value } else { '2.20261205.01.00' }

    # Сначала пробуем Android-клиент: иногда он возвращает готовый URL,
    # тогда как WEB отдаёт signatureCipher. Затем используем WEB как резервный вариант.
    $clients = @(
        @{ Name='ANDROID'; Version='20.10.38'; Id=3; UserAgent='com.google.android.youtube/20.10.38 (Linux; U; Android 14) gzip' },
        @{ Name='WEB'; Version=$webVersion; Id=1; UserAgent=$script:UserAgent }
    )
    $proxyEnabled = [bool]($global:ProxyConfig -and $global:ProxyConfig.Enabled)
    if ($proxyEnabled -and [string]$global:ProxyConfig.Type -eq 'SOCKS5') {
        if ($script:YoutubePlayerExtraction) { $script:YoutubePlayerExtraction.Detail += '; innertube_post_skipped_socks5_transport_not_implemented' }
        return $null
    }

    foreach ($client in $clients) {
        $req = $null; $resp = $null; $writer = $null
        try {
            $body = @{
                videoId = $VideoId
                context = @{ client = @{ clientName=$client.Name; clientVersion=$client.Version; hl='en'; gl='US' } }
                playbackContext = @{ contentPlaybackContext = @{ html5Preference='HTML5_PREF_WANTS' } }
            } | ConvertTo-Json -Depth 8 -Compress
            $bytes = [Text.Encoding]::UTF8.GetBytes($body)
            $url = 'https://www.youtube.com/youtubei/v1/player?key=' + [Uri]::EscapeDataString($apiKey)
            $req = [System.Net.HttpWebRequest]::Create([Uri]$url)
            $req.Method = 'POST'
            $req.ContentType = 'application/json; charset=UTF-8'
            $req.Accept = 'application/json'
            $req.UserAgent = [string]$client.UserAgent
            $req.Timeout = 7000
            $req.ReadWriteTimeout = 7000
            $req.ContentLength = $bytes.Length
            $req.AllowAutoRedirect = $false
            if ($proxyEnabled) {
                $wp = New-Object System.Net.WebProxy([string]$global:ProxyConfig.Host,[int]$global:ProxyConfig.Port)
                if ($global:ProxyConfig.User) { $wp.Credentials = New-Object System.Net.NetworkCredential([string]$global:ProxyConfig.User,[string]$global:ProxyConfig.Pass) }
                $req.Proxy = $wp
            } else {
                $req.Proxy = [System.Net.GlobalProxySelection]::GetEmptyWebProxy()
            }
            $writer = $req.GetRequestStream()
            $writer.Write($bytes,0,$bytes.Length)
            $writer.Close(); $writer=$null
            $resp = $req.GetResponse()
            $reader = New-Object System.IO.StreamReader($resp.GetResponseStream())
            $raw = $reader.ReadToEnd()
            $reader.Dispose()
            $obj = $raw | ConvertFrom-Json
            $formats = @()
            if ($obj.streamingData) {
                if ($obj.streamingData.formats) { $formats += @($obj.streamingData.formats) }
                if ($obj.streamingData.adaptiveFormats) { $formats += @($obj.streamingData.adaptiveFormats) }
            }
            foreach ($format in $formats) {
                if ($format.url) {
                    try {
                        $u = [Uri][string]$format.url
                        if ($u.Host -match '(^|\.)googlevideo\.com$' -and $u.AbsolutePath -match 'videoplayback') {
                            $script:YoutubePlayerExtraction.Status='URL_EXTRACTED'
                            $script:YoutubePlayerExtraction.Detail='innertube_'+$client.Name.ToLower()+'_direct_url'
                            return $u.AbsoluteUri
                        }
                    } catch {}
                }
            }
            $cipherFound = $false
            foreach ($format in $formats) { if ($format.signatureCipher -or $format.cipher) { $cipherFound=$true; break } }
            if ($cipherFound -and $script:YoutubePlayerExtraction) {
                $script:YoutubePlayerExtraction.Status='CIPHER_REQUIRED'
                $script:YoutubePlayerExtraction.Detail='innertube_'+$client.Name.ToLower()+'_also_requires_signature_decipher'
            }
            Write-DebugLog ('Innertube '+$client.Name+': formats='+$formats.Count+' direct_url='+[bool](@($formats | Where-Object {$_.url}).Count)) 'INFO'
        } catch {
            $msg=$_.Exception.GetBaseException().Message
            Write-DebugLog ('Innertube '+$client.Name+' failed: '+$msg) 'WARN'
        } finally {
            if ($writer) { try {$writer.Dispose()} catch {} }
            if ($resp) { try {$resp.Close()} catch {} }
        }
    }
    return $null
}

function Invoke-YoutubeRangeRequest {
    param([string]$Url, [int]$RangeBytes = 262144, [int]$TimeoutMs = 7000)
    $out = [ordered]@{
        Status='INCONCLUSIVE'
        HttpStatus=0
        Bytes=0
        TtfbMs=$null
        ElapsedMs=0
        TransferElapsedMs=0
        EndToEndMbps=0.0
        GoodputMbps=0.0
        ContentRange=''
        Detail='not_started'
        Context='UNKNOWN'
        ChunkIntervalsMs=@()
        MaxGapMs=0
        StallCount=0
        ChunkGoodputMbps=@()
    }
    if (-not $Url) { $out.Detail='no_stream_url'; return [PSCustomObject]$out }
    $RangeBytes = [Math]::Max(65536, [Math]::Min(524288, $RangeBytes))
    $TimeoutMs = [Math]::Max(1000, [Math]::Min(30000, $TimeoutMs))
    $proxyEnabled = [bool]($global:ProxyConfig -and $global:ProxyConfig.Enabled)
    $proxyType = if ($proxyEnabled) { [string]$global:ProxyConfig.Type } else { 'DIRECT' }
    $out.Context = Get-YoutubeDiagnosticContextLabel
    if ($proxyEnabled -and $proxyType -eq 'SOCKS5') {
        $out.Status='SKIPPED'; $out.Detail='range_transport_not_yet_supported_for_socks5_no_direct_fallback';
        return [PSCustomObject]$out
    }

    $req=$null; $resp=$null; $stream=$null
    $sw=[Diagnostics.Stopwatch]::StartNew(); $firstByte=$null
    try {
        $req=[System.Net.HttpWebRequest]::Create([Uri]$Url)
        $req.Method='GET'; $req.UserAgent=$script:UserAgent; $req.Referer='https://www.youtube.com/'
        $req.Timeout=$TimeoutMs; $req.ReadWriteTimeout=[Math]::Min(1500,$TimeoutMs)
        $req.AllowAutoRedirect=$true; $req.AutomaticDecompression=[System.Net.DecompressionMethods]::None
        $req.AddRange(0, [Math]::Max(0,$RangeBytes-1))
        if ($proxyEnabled) {
            $wp=New-Object System.Net.WebProxy([string]$global:ProxyConfig.Host,[int]$global:ProxyConfig.Port)
            if ($global:ProxyConfig.User) { $wp.Credentials=New-Object System.Net.NetworkCredential([string]$global:ProxyConfig.User,[string]$global:ProxyConfig.Pass) }
            $req.Proxy=$wp
        } else { $req.Proxy=[System.Net.GlobalProxySelection]::GetEmptyWebProxy() }
        $resp=$req.GetResponse()
        $out.HttpStatus=[int]$resp.StatusCode
        $out.ContentRange=[string]$resp.Headers['Content-Range']
        $stream=$resp.GetResponseStream()
        $buf=New-Object byte[] 65536
        $lastChunkAt=$null
        $maxBytes=[Math]::Min(524288,[Math]::Max(65536,$RangeBytes))
        while ($out.Bytes -lt $maxBytes -and $sw.ElapsedMilliseconds -lt $TimeoutMs) {
            $want=[Math]::Min($buf.Length,$maxBytes-$out.Bytes)
            $n=$stream.Read($buf,0,$want)
            if ($n -le 0) { break }
            $nowMs=[int]$sw.ElapsedMilliseconds
            if ($null -eq $firstByte) { $firstByte=$nowMs }
            if($null -ne $lastChunkAt){
                $gap=[int]($nowMs-$lastChunkAt)
                $out.ChunkIntervalsMs+= $gap
                if($gap -gt $out.MaxGapMs){$out.MaxGapMs=$gap}
                if($gap -ge 500){$out.StallCount++}
                if($gap -gt 0){$out.ChunkGoodputMbps += [Math]::Round(($n*8.0)/($gap*1000.0),3)}
            }
            $lastChunkAt=$nowMs
            $out.Bytes += $n
        }
        $sw.Stop()
		$out.ElapsedMs = [int]$sw.ElapsedMilliseconds
		$out.TtfbMs = if ($null -ne $firstByte) { [int]$firstByte } else { $null }
		
		# === Используем EndToEndMbps как основную метрику ===
		# Она считает от начала запроса, включая TTFB, что даёт более реалистичную картину
		if ($out.ElapsedMs -gt 0) {
			$out.EndToEndMbps = [Math]::Round(($out.Bytes * 8.0) / ($out.ElapsedMs * 1000.0), 3)
		}
		
		# GoodputMbps считаем только если время передачи достаточно большое
		if ($null -ne $firstByte) {
			$out.TransferElapsedMs = [Math]::Max(0, $out.ElapsedMs - [int]$firstByte)
		}
		
		# Минимальный порог 50 мс для TransferElapsedMs, чтобы избежать завышенных скоростей
		if ($out.TransferElapsedMs -ge 50 -and $out.Bytes -gt 0) {
			$out.GoodputMbps = [Math]::Round(
				($out.Bytes * 8.0) / ($out.TransferElapsedMs * 1000.0), 3
			)
		} else {
			$out.GoodputMbps = $out.EndToEndMbps
		}
        # Частичный ответ считается пригодным только если фактически получен
        # весь запрошенный фрагмент (или весь меньший диапазон, выданный сервером).
        if ($out.HttpStatus -eq 206 -and $out.ContentRange -match '^bytes\s+(\d+)-(\d+)/') {
            $rangeStart = [int64]$matches[1]
            $rangeEnd = [int64]$matches[2]
            $expectedBytes = [int][Math]::Min([int64]$RangeBytes, ($rangeEnd - $rangeStart + 1))
            if ($rangeStart -eq 0 -and $out.Bytes -ge $expectedBytes -and $expectedBytes -gt 0) {
                $out.Status = 'OK'
                $out.Detail = 'valid_complete_partial_content'
            } else {
                $out.Status = 'INCONCLUSIVE'
                $out.Detail = 'partial_body_truncated_or_invalid_range'
            }
        } elseif ($out.HttpStatus -eq 200) {
            $out.Status = 'INCONCLUSIVE'
            $out.Detail = 'server_ignored_range'
        } else {
            $out.Status = 'INCONCLUSIVE'
            $out.Detail = 'unexpected_http_or_empty_body'
        }
    } catch {
        $sw.Stop(); $out.ElapsedMs=[int]$sw.ElapsedMilliseconds
        $out.Detail=$_.Exception.GetBaseException().Message
        try {
            if ($_.Exception.Response) { $out.HttpStatus=[int]$_.Exception.Response.StatusCode }
        } catch { }
        $out.Status='INCONCLUSIVE'
    } finally {
        if ($stream) { try {$stream.Dispose()} catch {} }
        if ($resp) { try {$resp.Close()} catch {} }
    }
    return [PSCustomObject]$out
}

function Set-YoutubeDiagnosticProgress {
    param(
        [int]$Stage,
        [string]$Status = 'ВЫПОЛНЯЕТСЯ',
        [string]$Message = '',
        [string]$Detail = '',
        [string]$Error = '',
        [string]$CdnStatus = '',
        [string]$CdnDetail = ''
    )

    try {
        $p = $script:YoutubeDiagProgress
        if (-not $p) { return }

        # Прогресс хранит только состояние выполнения. Промежуточные этапы
        # не объявляются успешным итогом и не подменяют финальный объект.
        $Stage = [Math]::Max(0, [Math]::Min(7, $Stage))
        $p.Stage = $Stage
        $p.Status = $Status
        if ($Message) { $p.Message = $Message }
        if ($CdnStatus) { $p.CdnStatus = $CdnStatus }
        if ($CdnDetail) { $p.CdnDetail = $CdnDetail }

        # Процент отражает этап, а не количество заполненных промежуточных строк.
        $stagePercent = @(0, 8, 20, 35, 52, 70, 88, 96)
        $nextPercent = [int]$stagePercent[$Stage]
        if ($nextPercent -gt [int]$p.Percent) {
            $p.Percent = $nextPercent
        }

        # Done устанавливается только после записи полного FinalResult.
        if ($Status -ne 'ГОТОВО') { $p.Done = $false }
    }
    catch {
        Write-DebugLog "Set-YoutubeDiagnosticProgress: $_" 'WARN'
    }
}

function Invoke-YoutubeDeliveryDiagnostics {
    Write-DebugLog 'YCD/YRM/YTI: adaptive YouTube delivery diagnostics started' 'INFO'
    Set-YoutubeDiagnosticProgress -Stage 0 -Message 'Подготовка проверки'
    $result=[ordered]@{
        Status='INCONCLUSIVE'; Confidence='LOW'; Context='DIRECT'; ContextKey='';
        Discovery='NOT_RUN'; WatchStatus='NOT_RUN'; DiscoveryHost=''; StreamHost=''; VideoId='dQw4w9WgXcQ'; StreamUrlAvailable=$false;
        A=@(); AAAA=@(); DohA=@(); DohAAAA=@(); DnsCompare='NOT_RUN'; DnsACompare='NOT_RUN'; DnsAAAACompare='NOT_RUN'; DnsContext='LOCAL_SYSTEM_RESOLVER'; Tcp443='NOT_RUN'; TcpConnectMs=$null; Tls='NOT_RUN';
        Range=$null; RepeatRanges=@()
        MedianMbps=$null; MinMbps=$null; MaxMbps=$null
        MedianGoodputMbps=$null
        MaxInterChunkGapMs=0; TotalStalls=0; DeliverySamples=0;
        Anomaly=''; Evidence=@(); Alternatives=@(); Timestamp=(Get-Date).ToString('o')
    }
    try {
        $startContextKey = ''
        try { $startContextKey = [string](Get-GeoProxyCacheKey) } catch {}
    $proxyEnabled=[bool]($global:ProxyConfig -and $global:ProxyConfig.Enabled)
    $proxyType=if($proxyEnabled){[string]$global:ProxyConfig.Type}else{'DIRECT'}
    $result.Context=Get-YoutubeDiagnosticContextLabel
    $result.ContextNote=if((-not $proxyEnabled) -and $result.Context -like 'DIRECT VIA VPN*'){'VPN adapter detected; per-destination route is not independently verified.'}elseif($proxyEnabled){'Application proxy selected.'}else{'No application proxy or recognized VPN adapter detected.'}
    $result.ContextKey = $startContextKey

    Set-YoutubeDiagnosticProgress -Stage 1 -Message 'Поиск сервера видеодоставки'
    $node=''
    try {
        if ($script:Config.YoutubeCheckCdn -ne $false -and $script:NetInfo -and $script:NetInfo.CDN) { $node=[string]$script:NetInfo.CDN }
        if ($script:Config.YoutubeCheckCdn -ne $false -and (-not $node -or $node -eq 'manifest.googlevideo.com')) {
            $nonce=[guid]::NewGuid().ToString('N').Substring(0,10)
            $mapping=Invoke-WebRequestViaProxy ("http://redirector.googlevideo.com/report_mapping?di=no&nocache=$nonce") 'GET' 4500
            if ($mapping -match '=>\s*([a-zA-Z0-9.-]+\.googlevideo\.com)') { $node=$matches[1] }
            elseif ($mapping -match '=>\s*([\w-]+)') { $node="r1.$($matches[1]).googlevideo.com" }
        }
        if ($node) {
			$result.Discovery = 'REDIRECTOR'
			$result.DiscoveryHost = $node
			$result.Evidence += ('redirector=' + $node)
		}
		else {
			$result.Discovery = 'FAILED'
			$result.DiscoveryError = 'Не удалось получить узел от redirector и из сетевого контекста'
		}
    } catch {
		$result.Discovery = 'FAILED'
		$result.DiscoveryError = $_.Exception.GetBaseException().Message
		Write-DebugLog "YCD redirector: $($result.DiscoveryError)" 'WARN'
	}

    if ($result.Discovery -eq 'FAILED') {
        Set-YoutubeDiagnosticProgress -Stage 1 -Message 'Узел CDN не найден; продолжаем доступные проверки' -CdnStatus 'ОШИБКА' -CdnDetail ([string]$result.DiscoveryError)
    } else {
        Set-YoutubeDiagnosticProgress -Stage 1 -Message 'Узел CDN определён' -CdnStatus 'ГОТОВО' -CdnDetail ([string]$node)
    }

    if ($node -and $script:Config.YoutubeCheckDns -ne $false) {
        Set-YoutubeDiagnosticProgress -Stage 2 -Message 'Проверка DNS и адресов'
        $result.StreamHost=$node
        try {
            if (-not $proxyEnabled) {
                $ips=[System.Net.Dns]::GetHostAddresses($node)
                $result.A=@($ips | Where-Object {$_.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetwork} | ForEach-Object {$_.IPAddressToString})
                $result.AAAA=@($ips | Where-Object {$_.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetworkV6} | ForEach-Object {$_.IPAddressToString})
                if ($result.A.Count -gt 0 -or $result.AAAA.Count -gt 0) { $result.Evidence+=('local_dns A='+($result.A -join ',')+' AAAA='+($result.AAAA -join ',')) }
            } else {
                $result.DnsContext='SKIPPED_TO_AVOID_PROXY_BYPASS'
                $result.Evidence+='local_system_dns_skipped_proxy_enabled'
            }
            # Сравниваем ответы с независимым DoH-резолвером. Разные CDN-пулы нормальны
            # и по одному локальному замеру не считаются подменой DNS.
            try {
                foreach($qt in @(1,28)) {
                    $dohUrl='https://dns.google/resolve?name='+[Uri]::EscapeDataString($node)+'&type='+$qt
                    $dohRaw=Invoke-WebRequestViaProxy $dohUrl 'GET' ([Math]::Max(1000, [Math]::Min(15000, [int]$script:Config.YoutubeDohTimeoutMs)))
                    if($dohRaw) {
                        $dohObj=$dohRaw | ConvertFrom-Json
                        $vals=@($dohObj.Answer | Where-Object {$_.type -eq $qt} | ForEach-Object {[string]$_.data})
                        if($qt -eq 1){$result.DohA=$vals}else{$result.DohAAAA=$vals}
                    }
                }
                $aMatch=$false; $aaaaMatch=$false
                if(@($result.A).Count -gt 0 -and @($result.DohA).Count -gt 0){$aMatch=((Compare-Object @($result.A | Sort-Object -Unique) @($result.DohA | Sort-Object -Unique)).Count -eq 0)}
                if(@($result.AAAA).Count -gt 0 -and @($result.DohAAAA).Count -gt 0){$aaaaMatch=((Compare-Object @($result.AAAA | Sort-Object -Unique) @($result.DohAAAA | Sort-Object -Unique)).Count -eq 0)}
                $result.DnsACompare=if(@($result.DohA).Count -eq 0){'DOH_EMPTY'}elseif(@($result.A).Count -eq 0){'SYSTEM_EMPTY'}elseif($aMatch){'MATCH'}else{'DIFFERENT'}
                $result.DnsAAAACompare=if(@($result.DohAAAA).Count -eq 0){'DOH_EMPTY'}elseif(@($result.AAAA).Count -eq 0){'SYSTEM_EMPTY'}elseif($aaaaMatch){'MATCH'}else{'DIFFERENT'}
                if($proxyEnabled){$result.DnsCompare='LOCAL_DNS_SKIPPED_PROXY'}
                elseif(@($result.DohA).Count -eq 0 -and @($result.DohAAAA).Count -eq 0){$result.DnsCompare='DOH_UNAVAILABLE'}
                elseif($result.DnsACompare -eq 'MATCH' -and ($result.DnsAAAACompare -in @('MATCH','DOH_EMPTY','SYSTEM_EMPTY'))){$result.DnsCompare='A_MATCH_FAMILY_VARIANCE'}
                elseif($result.DnsACompare -eq 'DIFFERENT' -or $result.DnsAAAACompare -eq 'DIFFERENT'){$result.DnsCompare='FAMILY_DIFFERENCE';$result.Alternatives+=('A и AAAA сравниваются независимо; различия могут объясняться CDN-геобалансировкой или политикой резолвера.')}
                else{$result.DnsCompare='FAMILY_DIFFERENCE';$result.Alternatives+=('Доступность по семействам адресов различается; это не является доказательством подмены.')}
                $result.Evidence+=('doh_dns='+$result.DnsCompare+' A='+($result.DohA -join ',')+' AAAA='+($result.DohAAAA -join ','))
            } catch { $result.DnsCompare='DOH_UNAVAILABLE'; $result.Evidence+=('doh_error='+$_.Exception.GetBaseException().Message) }
        } catch { $result.Evidence+=('dns_error='+$_.Exception.GetBaseException().Message) }

        Set-YoutubeDiagnosticProgress -Stage 3 -Message 'Проверка TCP и TLS'
        # TCP измеряется только по прямому выбранному маршруту. При включённом прокси
        # прямой IP не проверяем, чтобы не смешивать разные сетевые контексты.
        if ($script:Config.YoutubeCheckTransport -ne $false -and -not $proxyEnabled -and ($result.A.Count -gt 0 -or $result.AAAA.Count -gt 0)) {
            $addr=$null
            if ($result.A.Count -gt 0) { $addr=[Net.IPAddress]::Parse([string]$result.A[0]) }
            elseif ($result.AAAA.Count -gt 0) { $addr=[Net.IPAddress]::Parse([string]$result.AAAA[0]) }
            $tcp=$null
            try {
                $tcpError=''
                if ('YtDpiCoreV4' -as [type]) {
                    $tcpMs=0
                    $tcp=[YtDpiCoreV4]::ConnectTcp($addr,443,[Math]::Max(1000, [Math]::Min(15000, [int]$script:Config.YoutubeTcpTimeoutMs)),[ref]$tcpMs,[ref]$tcpError)
                    $result.TcpConnectMs=$tcpMs
                } else {
                    $tcp=New-Object Net.Sockets.TcpClient($addr.AddressFamily)
                    $sw=[Diagnostics.Stopwatch]::StartNew()
                    $ar=$tcp.BeginConnect($addr,443,$null,$null)
                    if (-not $ar.AsyncWaitHandle.WaitOne([Math]::Max(1000, [Math]::Min(15000, [int]$script:Config.YoutubeTcpTimeoutMs)))) { throw 'tcp_connect_timeout' }
                    $tcp.EndConnect($ar); $sw.Stop(); $result.TcpConnectMs=[int]$sw.ElapsedMilliseconds
                }
                if (-not $tcp) { throw ('tcp_connect_'+$(if($tcpError){$tcpError}else{'failed'})) }
                $result.Tcp443='OK'
                $result.Evidence+=('tcp443='+$result.TcpConnectMs+'ms')
                $ssl=New-Object Net.Security.SslStream($tcp.GetStream(),$false)
                try { $ssl.ReadTimeout=3000; $ssl.WriteTimeout=3000; $ssl.AuthenticateAsClient($node); $result.Tls='OK' }
                catch {
                    $tlsError=$_.Exception.GetBaseException().Message
                    if ($tlsError -match '(?i)RemoteCertificateNameMismatch|name mismatch|имени субъекта|имя сертификата') { $result.Tls='CERT_NAME_MISMATCH' }
                    elseif ($tlsError -match '(?i)RemoteCertificateChainErrors|certificate chain|цепочк') { $result.Tls='CERT_CHAIN_ERROR' }
                    else { $result.Tls='FAILED' }
                    $result.Evidence+=('tls_'+$result.Tls.ToLower()+'='+$tlsError)
                }
                finally { try {$ssl.Dispose()} catch {} }
            } catch { $result.Tcp443='FAILED'; $result.Evidence+=('tcp443='+$_.Exception.GetBaseException().Message) }
            finally { if($tcp){try{$tcp.Close()}catch{}} }
        } elseif ($script:Config.YoutubeCheckTransport -eq $false) { $result.Tcp443='SKIPPED_BY_SETTING'; $result.Tls='SKIPPED_BY_SETTING' } elseif ($proxyEnabled) { $result.Tcp443='SKIPPED_PROXY_CONTEXT' }
    } elseif ($node -and $script:Config.YoutubeCheckDns -eq $false) {
        $result.Tcp443='SKIPPED_DNS_DISABLED'; $result.Tls='SKIPPED_DNS_DISABLED'
    }

    Set-YoutubeDiagnosticProgress -Stage 4 -Message 'Получение тестового видеопотока'
    # Извлекаем актуальный URL из открытой страницы видео. Подписи URL не генерируем.
    # Если YouTube отдаёт только signatureCipher, отмечаем ссылку как недоступную.
    try {
        if ($script:Config.YoutubeCheckVideo -eq $false) { $result.WatchStatus='SKIPPED_BY_SETTING'; $result.PlayerExtractionStatus='SKIPPED_BY_SETTING' } else {
        $watch=Invoke-WebRequestViaProxy ('https://www.youtube.com/watch?v='+[string]$result.VideoId) 'GET' ([Math]::Max(2000, [Math]::Min(30000, [int]$script:Config.YoutubeWatchTimeoutMs)))
        $watchDiag=$script:LastWebRequestDiagnostic
        if ($watch) {
            $result.WatchStatus='FETCHED_HTTP_'+[string]$watchDiag.HttpStatus
            $result.WatchHttpStatus=[int]$watchDiag.HttpStatus
            $streamUrl=Get-YoutubePlayerStreamUrl -WatchHtml $watch
            if (-not $streamUrl) {
                Write-DebugLog ('Player extraction '+[string]$script:YoutubePlayerExtraction.Status+'; trying Innertube fallback') 'INFO'
                $streamUrl=Get-YoutubePlayerStreamUrlFromInnertube -WatchHtml $watch -VideoId ([string]$result.VideoId)
            }
            $result.PlayerExtractionStatus=[string]$script:YoutubePlayerExtraction.Status
            $result.PlayerExtractionDetail=[string]$script:YoutubePlayerExtraction.Detail
            if ($streamUrl) {
                $result.StreamUrlAvailable=$true
                try { $result.StreamHost=([Uri]$streamUrl).Host } catch {}
                $result.Evidence+=('player_stream_url=extracted; video_id='+$result.VideoId+'; stream_host='+$result.StreamHost)
                Set-YoutubeDiagnosticProgress -Stage 5 -Message 'Измерение TTFB и скорости загрузки'
                $range=Invoke-YoutubeRangeRequest -Url $streamUrl -RangeBytes ([int]$script:Config.YoutubeRangeBytes) -TimeoutMs ([int]$script:Config.YoutubeRangeTimeoutMs)
                $result.Range=$range
                if ($range.Status -eq 'OK') {
                    $result.Evidence += (
                        'range=' + $range.Bytes +
                        'B/e2e=' + $range.EndToEndMbps +
                        'Mbps/goodput=' + $range.GoodputMbps +
                        'Mbps/TTFB=' + $range.TtfbMs +
                        'ms/max_gap=' + $range.MaxGapMs +
                        'ms/stalls=' + $range.StallCount
                    )
                    # Повторяем измерение при медленном ответе CDN,
					# низкой скорости передачи или нестабильности.
					$needRepeat = (
                        ($range.GoodputMbps -gt 0 -and $range.GoodputMbps -lt [double]$script:Config.YoutubeSlowThresholdMbps) -or
                        ($range.EndToEndMbps -gt 0 -and $range.EndToEndMbps -lt [double]$script:Config.YoutubeSlowThresholdMbps) -or
                        ($null -ne $range.TtfbMs -and $range.TtfbMs -ge 500) -or
                        ($range.StallCount -gt 0) -or
                        ($range.MaxGapMs -ge [int]$script:Config.YoutubeStallGapMs)
                    )

					if ($needRepeat -and $script:Config.YoutubeCheckStability -ne $false) {
						for ($ri = 0; $ri -lt [Math]::Max(0, [Math]::Min(5, [int]$script:Config.YoutubeRepeatCount)); $ri++) {
							Start-Sleep -Milliseconds ([Math]::Max(100, [Math]::Min(5000, [int]$script:Config.YoutubeRepeatPauseMs)))

							$rr = Invoke-YoutubeRangeRequest `
								-Url $streamUrl `
								-RangeBytes ([int]$script:Config.YoutubeRangeBytes) `
								-TimeoutMs ([int]$script:Config.YoutubeRangeTimeoutMs)

							$result.RepeatRanges += $rr
						}
					}
                } else { $result.Evidence+=('range='+$range.Status+':'+$range.Detail) }
            } else {
                $result.PlayerExtractionStatus=[string]$script:YoutubePlayerExtraction.Status
                $result.PlayerExtractionDetail=[string]$script:YoutubePlayerExtraction.Detail
                $result.Evidence+=('player_stream_url='+$result.PlayerExtractionStatus+':'+$result.PlayerExtractionDetail)
            }
        } else {
            $result.WatchStatus='FAILED'
            if($watchDiag){$result.WatchHttpStatus=[int]$watchDiag.HttpStatus;$result.WatchError=[string]$watchDiag.Error;$result.WatchTransportStatus=[string]$watchDiag.Status}
            $result.Evidence+=('watch_failed status='+[string]$result.WatchTransportStatus+' http='+[string]$result.WatchHttpStatus+' error='+[string]$result.WatchError)
        }
        }
    } catch { $result.WatchStatus='FAILED'; $result.WatchError=$_.Exception.GetBaseException().Message; $result.Evidence+=('watch='+$result.WatchError) }

    Set-YoutubeDiagnosticProgress -Stage 6 -Message 'Анализ пауз и стабильности'
    # End-to-End позволяет сравнивать все образцы на одной основе.
    # Goodput учитываем отдельно, только если его удалось надёжно измерить.
    $rates = @()
    $goodputRates = @()
    $allRangeSamples = @()

    if ($result.Range) {
        $allRangeSamples += $result.Range
    }

    foreach ($rr in @($result.RepeatRanges)) {
        if ($rr) {
            $allRangeSamples += $rr
        }
    }

    $result.DeliverySamples = $allRangeSamples.Count

    foreach ($sample in $allRangeSamples) {
        if ([int]$sample.MaxGapMs -gt [int]$result.MaxInterChunkGapMs) {
            $result.MaxInterChunkGapMs = [int]$sample.MaxGapMs
        }

        $result.TotalStalls += [int]$sample.StallCount

        if ($sample.Status -eq 'OK') {
            if ([double]$sample.EndToEndMbps -gt 0) {
                $rates += [double]$sample.EndToEndMbps
            }

            if ([double]$sample.GoodputMbps -gt 0) {
                $goodputRates += [double]$sample.GoodputMbps
            }
        }
    }

    if ($rates.Count -gt 0) {
        $sorted = @($rates | Sort-Object)

        $result.MinMbps = [Math]::Round([double]$sorted[0], 3)
        $result.MaxMbps = [Math]::Round([double]$sorted[$sorted.Count - 1], 3)
        $middle = [int][Math]::Floor($sorted.Count / 2)
        if (($sorted.Count % 2) -eq 0) {
            $medianValue = ([double]$sorted[$middle - 1] + [double]$sorted[$middle]) / 2.0
        } else {
            $medianValue = [double]$sorted[$middle]
        }
        $result.MedianMbps = [Math]::Round($medianValue, 3)
    }

    if ($goodputRates.Count -gt 0) {
        $sortedGoodput = @($goodputRates | Sort-Object)

        $middleGoodput = [int][Math]::Floor($sortedGoodput.Count / 2)
        if (($sortedGoodput.Count % 2) -eq 0) {
            $medianGoodput = ([double]$sortedGoodput[$middleGoodput - 1] + [double]$sortedGoodput[$middleGoodput]) / 2.0
        } else {
            $medianGoodput = [double]$sortedGoodput[$middleGoodput]
        }
        $result.MedianGoodputMbps = [Math]::Round($medianGoodput, 3)
    }

    if ($script:Config.YoutubeCheckAnalysis -eq $false) {
        $result.Status='INCONCLUSIVE'; $result.Confidence='LOW'; $result.Anomaly='analysis_disabled'
    } elseif ($result.Range -and $result.Range.Status -eq 'OK' -and (($result.MedianMbps -gt 0 -and $result.MedianMbps -lt [double]$script:Config.YoutubeSlowThresholdMbps -and $rates.Count -ge 2) -or $result.TotalStalls -ge 2 -or $result.MaxInterChunkGapMs -ge [int]$script:Config.YoutubeStallGapMs)) {
        $result.Status='DELIVERY_SLOW'; $result.Confidence='LOW'
        $result.Anomaly='repeated_low_goodput_single_local_vantage'
        $result.Evidence+='Repeated low goodput observed on the current video URL.'
        $result.Alternatives+=@('YouTube cache/server load','ISP congestion or route quality','Wi-Fi/local link','VPN/proxy throughput limit')
    } elseif ($result.Range -and $result.Range.Status -eq 'OK') {
        $result.Status='DELIVERY_OK'; $result.Confidence='LOW'
        $result.Alternatives+=@('Short sample cannot exclude intermittent stalls or later CDN changes')
    } elseif ($result.Discovery -eq 'FAILED' -and $result.WatchStatus -eq 'FAILED') {
        $result.Status='DISCOVERY_FAILED'; $result.Confidence='LOW'
        $result.Alternatives+=@('YouTube page/redirector unavailable','proxy authentication or transport issue','DNS or upstream outage')
    } else {
        $result.Status='INCONCLUSIVE'; $result.Confidence='LOW'
        $result.Alternatives+=@('No usable unsigned stream URL after watch-page and Innertube extraction','server ignored Range','proxy transport not supported by this probe','short test insufficient')
    }
    if ($result.Tls -eq 'CERT_NAME_MISMATCH') {
        $result.Alternatives+=('CDN certificate hostname mismatch is a certificate-validation result, not proof of DPI; compare the exact hostname, SNI and certificate SAN.')
    }
    # Проверяем, не изменился ли прокси/VPN/сетевой контекст в процессе измерений.
    $endContextKey = ''
    try { $endContextKey = [string](Get-GeoProxyCacheKey) } catch {}
    $contextStable = (-not [string]::IsNullOrWhiteSpace($startContextKey) -and
        -not [string]::IsNullOrWhiteSpace($endContextKey) -and
        $startContextKey -eq $endContextKey)
    $result.ContextStable = $contextStable
    if (-not $contextStable) {
        $result.Status = 'STALE_CONTEXT'
        $result.Confidence = 'LOW'
        $result.Anomaly = 'network_context_changed_during_test'
        $result.Evidence += 'Сетевой контекст изменился во время диагностики; результаты не следует сравнивать с предыдущими замерами.'
    }

    $finalResult = [PSCustomObject]$result
    $progress = $script:YoutubeDiagProgress
    if ($progress) {
        # Сначала публикуем весь объект, затем флаг Done: UI никогда не увидит
        # завершённое состояние без готовых итоговых данных.
        $progress.FinalResult = $finalResult
        $progress.Percent = 100
        $progress.Stage = 7
        $progress.Status = 'ГОТОВО'
        $progress.Message = 'Диагностика завершена'
        $progress.Done = $true
    }
        Write-DebugLog ("YCD/YRM/YTI result: {0}; host={1}; median={2} Mbps; context={3}; stable={4}" -f $result.Status,$result.StreamHost,$result.MedianMbps,$result.Context,$contextStable) 'INFO'
        return $finalResult
    }
    catch {
        # Любая непредвиденная ошибка всё равно завершает задачу понятным объектом.
        $fatalError = $_.Exception.GetBaseException().Message
        $result.Status = 'INCONCLUSIVE'
        $result.Confidence = 'LOW'
        $result.Anomaly = 'diagnostic_internal_error'
        $result.FatalError = $fatalError
        $result.Evidence += ('internal_error=' + $fatalError)
        $finalResult = [PSCustomObject]$result
        $progress = $script:YoutubeDiagProgress
        if ($progress) {
            $progress.FinalResult = $finalResult
            $progress.Percent = 100
            $progress.Stage = 7
            $progress.Status = 'ОШИБКА'
            $progress.Message = 'Диагностика завершилась с внутренней ошибкой'
            $progress.Done = $true
        }
        Write-DebugLog ("YouTube diagnostics internal error: {0}" -f $fatalError) 'ERROR'
        return $finalResult
    }
}

function Update-YoutubeDiagnosticHeader {
    param([switch]$Force)

    try {
        $now = [Environment]::TickCount64
        if (-not $Force -and $null -ne $script:YoutubeDiagLastRenderMs -and
            ($now - [int64]$script:YoutubeDiagLastRenderMs) -lt 100) { return }
        if ($script:UiFullRedrawInProgress -and -not $Force) { return }

        $header = Get-UiHeaderLayout -WindowWidth ([Console]::WindowWidth)
        $x = [int]$header.StatusX
        $w = [int]$header.StatusWidth
        if ($w -le 0) { return }

        $pr = $script:YoutubeDiagProgress
        $d = $null
        # Единственный источник окончательного результата — атомарно опубликованный объект.
        if ($pr -and $pr.FinalResult) { $d = $pr.FinalResult }
        elseif ($script:ExtraDiag -and $script:ExtraDiag.YoutubeDelivery) {
            $d = $script:ExtraDiag.YoutubeDelivery
        }

        $showProgress = [bool]($pr -and -not $d -and -not $pr.Done -and $script:ExtrasPending)
        $lines = @()

        if ($showProgress) {
            $stageNames = @(
                'Подготовка диагностики',
                'Поиск узла CDN',
                'DNS A/AAAA и сравнение DoH',
                'Соединение TCP/443 и TLS',
                'Получение страницы и видеоссылки',
                'HTTP Range, TTFB и скорость',
                'Стабильность и повторные замеры',
                'Формирование итоговой оценки'
            )
            $stage = [Math]::Max(0, [Math]::Min(7, [int]$pr.Stage))
            $stageText = [string]$stageNames[$stage]
            $pct = [Math]::Max(0, [Math]::Min(99, [int]$pr.Percent))
            $barW = [Math]::Max(10, [Math]::Min(28, $w - 24))
            $filled = [int][Math]::Floor($barW * $pct / 100.0)
            $bar = ('#' * $filled) + ('.' * ($barW - $filled))

            $lines += @{ Y=8; T='> YOUTUBE: выполняется единая диагностика'; C='Cyan' }
            $lines += @{ Y=9; T=('> ТЕКУЩИЙ ЭТАП: ' + $stageText); C='Cyan' }
            $lines += @{ Y=10; T=('> СОСТОЯНИЕ: ' + [string]$pr.Message); C='DarkGray' }
            # Не показываем промежуточные зелёные статусы: только один финальный набор.
            for ($row = 11; $row -le 15; $row++) {
                $lines += @{ Y=$row; T=''; C='DarkGray' }
            }
            $lines += @{ Y=16; T=('> ПРОГРЕСС: [' + $bar + '] ' + $pct + '%'); C='Green' }
        }
        elseif (-not $d) {
            $waitText = if ($pr -and $pr.Status -eq 'УСТАРЕЛО') {
                '> YOUTUBE: сетевой контекст изменился; запустите новый скан'
            } elseif ($script:Config -and $script:Config.YoutubeDiagnosticsEnabled -eq $false) {
                '> YOUTUBE: фоновая диагностика отключена в настройках'
            } else {
                '> YOUTUBE: ожидание запуска диагностики'
            }
            $lines = @(
                @{Y=8;T=$waitText;C='DarkGray'},
                @{Y=9;T='> CDN / DNS / TCP / TLS / ВИДЕО: ожидают запуска';C='DarkGray'},
                @{Y=10;T='> Итоговые показатели появятся после завершения всех этапов';C='DarkGray'},
                @{Y=11;T='';C='DarkGray'}, @{Y=12;T='';C='DarkGray'},
                @{Y=13;T='';C='DarkGray'}, @{Y=14;T='';C='DarkGray'},
                @{Y=15;T='';C='DarkGray'}, @{Y=16;T='';C='DarkGray'}
            )
        }
        else {
            $dnsA = 'A ' + (@($d.A) -join ',') + ' / DoH ' + (@($d.DohA) -join ',') + ' [' + (Get-DnsCompareDisplay $d.DnsACompare) + ']'
			$dnsAAAA = 'AAAA ' + (@($d.AAAA) -join ',') + ' / DoH ' + (@($d.DohAAAA) -join ',') + ' [' + (Get-DnsCompareDisplay $d.DnsAAAACompare) + ']'
            $range = if ($d.Range) { [string]$d.Range.Status + ' HTTP ' + [string]$d.Range.HttpStatus } else { 'НЕДОСТУПНО' }
            $speed = if ($null -ne $d.MedianMbps) { [string]$d.MedianMbps + ' Мбит/с' } else { 'НЕДОСТУПНО' }
            $ttfb = if ($d.Range -and $null -ne $d.Range.TtfbMs) { [string]$d.Range.TtfbMs + ' мс' } else { 'НЕДОСТУПНО' }
            $gap = if ([int]$d.DeliverySamples -gt 0) { [string]$d.MaxInterChunkGapMs + ' мс; пауз: ' + [string]$d.TotalStalls } else { 'НЕДОСТУПНО' }
            $samples = @($d.RepeatRanges).Count
            if ($d.Range) { $samples++ }

            $deliveryLabel = switch ([string]$d.Status) {
                'DELIVERY_OK' { 'НОРМА'; break }
                'DELIVERY_SLOW' { 'ЗАМЕДЛЕНИЕ'; break }
                'DISCOVERY_FAILED' { 'ОШИБКА ОБНАРУЖЕНИЯ'; break }
                'STALE_CONTEXT' { 'КОНТЕКСТ ИЗМЕНИЛСЯ'; break }
                default { if ($d.FatalError) { 'ВНУТРЕННЯЯ ОШИБКА' } else { 'НЕДОСТАТОЧНО ДАННЫХ' } }
            }
            $contextLabel = switch ([string]$d.Context) {
                'DIRECT' { 'НАПРЯМУЮ'; break }
                'DIRECT VIA VPN (ADAPTER HINT)' { 'ЧЕРЕЗ VPN*'; break }
                'HTTP' { 'HTTP-ПРОКСИ'; break }
                'SOCKS5' { 'SOCKS5-ПРОКСИ'; break }
                default { [string]$d.Context }
            }
            if ($d.Discovery -eq 'FAILED') {
                $cdnText = '> CDN: ОШИБКА — ' + [string]$d.DiscoveryError
                if (-not $d.DiscoveryError) { $cdnText += 'узел не найден' }
                $cdnColor = 'Yellow'
            } else {
                $cdnText = '> CDN: ' + [string]$d.DiscoveryHost + ' | маршрут ' + $contextLabel
                $cdnColor = 'Green'
            }

            $statusColor = if ($d.Status -eq 'DELIVERY_OK') { 'Green' } elseif ($d.Status -eq 'DELIVERY_SLOW' -or $d.FatalError) { 'Yellow' } else { 'DarkGray' }
            $speedColor = if ($d.Status -eq 'DELIVERY_SLOW') { 'Yellow' } elseif ($d.Status -eq 'DELIVERY_OK') { 'Green' } else { 'DarkGray' }
            $dnsColor = if ($d.DnsACompare -eq 'DIFFERENT' -or $d.DnsAAAACompare -eq 'DIFFERENT') { 'Yellow' } else { 'Cyan' }
            $videoColor = if ($d.StreamUrlAvailable) { 'Green' } else { 'Yellow' }

            $lines = @(
                @{Y=8;T=('> YOUTUBE: ' + $deliveryLabel + ' | достоверность ' + [string]$d.Confidence);C=$statusColor},
                @{Y=9;T=$cdnText;C=$cdnColor},
                @{Y=10;T=('> DNS: ' + $dnsA);C=$dnsColor},
                @{Y=11;T=('> DNS: ' + $dnsAAAA + ' | итог ' + (Get-DnsCompareDisplay $d.DnsCompare));C=$dnsColor},
                @{Y=12;T=('> СОЕДИНЕНИЕ: TCP/443 ' + [string]$d.Tcp443 + ' | TLS ' + [string]$d.Tls);C='Cyan'},
                @{Y=13;T=('> ВИДЕО: страница ' + [string]$d.WatchStatus + ' | ссылка ' + [string]$d.PlayerExtractionStatus + $(if($d.FatalError){' | '+[string]$d.FatalError}else{''}));C=$videoColor},
                @{Y=14;T=('> СКОРОСТЬ: ' + $range + ' | TTFB ' + $ttfb + ' | ' + $speed);C=$speedColor},
                @{Y=15;T=('> СТАБИЛЬНОСТЬ: макс. пауза ' + $gap + ' | замеров ' + [string]$samples);C=$(if([int]$d.TotalStalls -gt 0){'Yellow'}else{'Cyan'})},
                @{Y=16;T='';C='DarkGray'}
            )

            # При смене VPN/прокси не показываем измерения, сделанные в старом контексте.
            if ($d.Status -eq 'STALE_CONTEXT') {
                $lines = @(
                    @{Y=8;T='> YOUTUBE: РЕЗУЛЬТАТ ОТБРОШЕН';C='Yellow'},
                    @{Y=9;T='> Сетевой контекст изменился во время измерений';C='Yellow'},
                    @{Y=10;T='> Повторите сканирование после стабилизации подключения';C='DarkGray'},
                    @{Y=11;T='';C='DarkGray'}, @{Y=12;T='';C='DarkGray'},
                    @{Y=13;T='';C='DarkGray'}, @{Y=14;T='';C='DarkGray'},
                    @{Y=15;T='';C='DarkGray'}, @{Y=16;T='';C='DarkGray'}
                )
            }
        }

        if (-not $script:YoutubeDiagRenderCache) { $script:YoutubeDiagRenderCache = @{} }
        if ($script:YoutubeDiagRenderWidth -ne $w -or $script:YoutubeDiagRenderX -ne $x) {
            $script:YoutubeDiagRenderCache = @{}
            $script:YoutubeDiagRenderWidth = $w
            $script:YoutubeDiagRenderX = $x
        }

        foreach ($line in $lines) {
            $row = [int]$line.Y
            $text = [string]$line.T
            $color = [string]$line.C
            $cacheKey = [string]$row
            $renderKey = $color + '|' + $text
            if (-not $Force -and $script:YoutubeDiagRenderCache.ContainsKey($cacheKey) -and
                $script:YoutubeDiagRenderCache[$cacheKey] -eq $renderKey) { continue }
            Write-ConsoleText $x $row (Format-CellLeft $text $w) $color
            $script:YoutubeDiagRenderCache[$cacheKey] = $renderKey
        }
        $script:YoutubeDiagLastRenderMs = $now
    }
    catch {
        Write-DebugLog "Update-YoutubeDiagnosticHeader: $_" 'WARN'
    }
}

function Invoke-PostScanExtrasBody {
    # Выполняется в отдельном Runspace для EXTRA.
    # Фиксируем контекст на старте, чтобы не смешивать результаты разных сетей.
    $startContextKey = ''
    try {
        $startContextKey = [string](Get-GeoProxyCacheKey)
    } catch {}

    # Сначала выполняем именно YouTube Delivery: он должен стартовать сразу,
    # а дополнительные legacy-проверки не должны задерживать его начало.
    try { $script:ExtraDiag.YoutubeDelivery = Invoke-YoutubeDeliveryDiagnostics; $script:YoutubeDiagNeedsRefresh = $false } catch { Write-DebugLog "YouTube delivery probe: $_" "WARN" }

    if ($global:ProxyConfig -and $global:ProxyConfig.Enabled) {
        # These legacy probes use direct sockets/curl and cannot currently guarantee the
        # configured proxy route. Skip them rather than mixing DIRECT evidence with PROXY.
        $script:ExtraDiag.Dns = @([PSCustomObject]@{Host='YouTube CDN';Status='INCONCLUSIVE';System='';Doh='';Detail='skipped_to_preserve_proxy_context'})
        $script:ExtraDiag.Tcp16 = [PSCustomObject]@{Host='';Ip='';Status='SKIPPED_CONTEXT_MISMATCH';Bytes=0;Detail='legacy_probe_is_direct_only';Context='SKIPPED'}
        $script:ExtraDiag.IpVsSni = [PSCustomObject]@{Status='SKIPPED_CONTEXT_MISMATCH';Detail='legacy_probe_is_direct_only';Context='SKIPPED'}
        Write-DebugLog 'Legacy direct-only EXTRA probes skipped because proxy is enabled' 'INFO'
    } else {
        try { Invoke-DnsCompareProbe | Out-Null } catch { Write-DebugLog "DNS probe: $_" "WARN" }
        try { Invoke-Tcp16Probe | Out-Null } catch { Write-DebugLog "TCP16 probe: $_" "WARN" }
        try { Invoke-IpVsSniProbe | Out-Null } catch { Write-DebugLog "IpVsSni probe: $_" "WARN" }
    }
    $endContextKey = ''
    try {
        $endContextKey = [string](Get-GeoProxyCacheKey)
    } catch {}

    $contextStable = (
        -not [string]::IsNullOrWhiteSpace($startContextKey) -and
        -not [string]::IsNullOrWhiteSpace($endContextKey) -and
        $startContextKey -eq $endContextKey
    )

    if (-not $contextStable) {
        Write-DebugLog (
            "EXTRA: сетевой контекст изменился во время диагностики. " +
            "START='$startContextKey'; END='$endContextKey'. Результаты будут отброшены."
        ) "WARN"
    }
	return [PSCustomObject]@{
        ContextKey    = $startContextKey
        ContextStable = $contextStable
        Dns            = $script:ExtraDiag.Dns
        Tcp16  = $script:ExtraDiag.Tcp16
        IpVsSni = $script:ExtraDiag.IpVsSni
        YoutubeDelivery = $script:ExtraDiag.YoutubeDelivery
        Context = $(if($script:ExtraDiag.YoutubeDelivery){$script:ExtraDiag.YoutubeDelivery.Context}else{'DIRECT'})
        ProxyEnabled = [bool]($script:Config -and $script:Config.Proxy -and $script:Config.Proxy.Enabled)
        ContextNote = $(if ($script:Config -and $script:Config.Proxy -and $script:Config.Proxy.Enabled) {
            "Legacy direct-only DNS/TCP16/IP-vs-SNI probes were skipped to prevent context mixing; YouTube discovery uses configured proxy; Range uses HTTP proxy and is skipped for SOCKS5 to avoid bypassing it."
        } else { "YouTube delivery probes use the local direct/VPN path; no remote control vantage point is used." })
    }
}

function Stop-DeferredPostScanExtras {
    $ps = $script:ExtrasPs
    $handle = $script:ExtrasHandle
    $rs = $script:ExtrasRunspace
    $script:ExtrasPs = $null
    $script:ExtrasHandle = $null
    $script:ExtrasRunspace = $null
    $script:ExtrasPending = $false
    $script:ExtrasStep = 0
    if ($null -eq $ps) {
        if ($rs) { try { $rs.Close() } catch { }; try { $rs.Dispose() } catch { } }
        return
    }
    try {
        if ($handle -and -not $handle.IsCompleted) { $ps.Stop() }
    } catch { }
    try {
        if ($handle) { $null = $ps.EndInvoke($handle) }
    } catch { }
    try { $ps.Dispose() } catch { }
    if ($rs) {
        try { $rs.Close() } catch { }
        try { $rs.Dispose() } catch { }
    }
}

function Start-DeferredPostScanExtras {
    if ($script:NoExtras -or $script:BatchMode -or ($script:Config -and $script:Config.YoutubeDiagnosticsEnabled -eq $false)) {
        $script:ExtrasStep = 0
        $script:ExtrasPending = $false
        if ($script:YoutubeDiagProgress) {
            $script:YoutubeDiagProgress.FinalResult = $null
            $script:YoutubeDiagProgress.Done = $true
            $script:YoutubeDiagProgress.Status = 'ОТКЛЮЧЕНО'
            $script:YoutubeDiagProgress.Message = 'Дополнительная диагностика отключена'
        }
        return
    }
    Stop-DeferredPostScanExtras
    if ($script:YoutubeDiagProgress) {
        $script:YoutubeDiagProgress.Percent = 0
        $script:YoutubeDiagProgress.Stage = 0
        $script:YoutubeDiagProgress.Status = 'ВЫПОЛНЯЕТСЯ'
        $script:YoutubeDiagProgress.Message = 'Подготовка диагностики YouTube'
        $script:YoutubeDiagProgress.Done = $false
        $script:YoutubeDiagProgress.FinalResult = $null
        $script:YoutubeDiagProgress.CdnStatus = 'ОЖИДАНИЕ'
        $script:YoutubeDiagProgress.CdnDetail = ''
        if ($script:YoutubeDiagProgress.Details) { $script:YoutubeDiagProgress.Details.Clear() }
    }
    $null = Ensure-TlsScannerLoaded

    $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    $fnNames = @(
        'Write-DebugLog',
        'Test-DebugLogEnabled',
        'Invoke-DnsCompareProbe',
        'Invoke-Tcp16Probe',
        'Invoke-IpVsSniProbe',
        'Get-YoutubePlayerStreamUrl',
        'Get-YoutubeDiagnosticContextLabel',
        'Get-YoutubePlayerStreamUrlFromInnertube',
        'Invoke-YoutubeRangeRequest',
        'Invoke-YoutubeDeliveryDiagnostics',
        'Set-YoutubeDiagnosticProgress',
        'Get-GeoProxyCacheKey',
        'Get-VpnUiStatus',
        'Test-ActiveVpnAdapterHint',
        'Invoke-WebRequestViaProxy',
        'Connect-ThroughProxy',
        'Ensure-TlsScannerLoaded',
        'Test-TlsScannerReady',
        'Invoke-PostScanExtrasBody'
    )
    foreach ($n in $fnNames) {
        $cmd = Get-Command -Name $n -CommandType Function -ErrorAction SilentlyContinue
        if ($cmd) {
            [void]$iss.Commands.Add(
                (New-Object System.Management.Automation.Runspaces.SessionStateFunctionEntry($n, $cmd.Definition))
            )
        }
    }
    $varType = [System.Management.Automation.Runspaces.SessionStateVariableEntry]
    [void]$iss.Variables.Add((New-Object $varType('CONST', $CONST, $null)))
    [void]$iss.Variables.Add((New-Object $varType('DebugLogFile', $DebugLogFile, $null)))
    [void]$iss.Variables.Add((New-Object $varType('DEBUG_ENABLED', [bool]$DEBUG_ENABLED, $null)))
    [void]$iss.Variables.Add((New-Object $varType('UserAgent', $script:UserAgent, $null)))
    [void]$iss.Variables.Add((New-Object $varType('YoutubeDiagProgress', $script:YoutubeDiagProgress, $null)))
    [void]$iss.Variables.Add((New-Object $varType('AllowInsecureTls', [bool]$script:AllowInsecureTls, $null)))
    if (Get-Variable -Name tlsCode -Scope Script -ErrorAction SilentlyContinue) {
        [void]$iss.Variables.Add((New-Object $varType('tlsCode', $tlsCode, $null)))
    } elseif (Get-Variable -Name tlsCode -ErrorAction SilentlyContinue) {
        [void]$iss.Variables.Add((New-Object $varType('tlsCode', (Get-Variable tlsCode).Value, $null)))
    }

    $rs = [runspacefactory]::CreateRunspace($iss)
    $rs.Open()
    $ps = [PowerShell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript({
        param($NetInfoObj, $ConfigObj, $UserAgent)
        $script:NetInfo = $NetInfoObj
        $script:Config = $ConfigObj
        $global:ProxyConfig = $ConfigObj.Proxy
        $script:UserAgent = $UserAgent
        $script:AllowInsecureTls = $false
        $script:ExtraDiag = [ordered]@{
            BypassTools     = @{ Detected = $false; Names = @() }
            Dns             = @()
            Tcp16           = $null
            IpVsSni         = $null
            YoutubeDelivery = $null
            RstStats        = @{ RstCh = 0; RstPost = 0 }
            Recommendations = @()
        }
        $script:TlsScannerLoaded = $true
        $script:TlsScannerLoadFailed = $false
        Invoke-PostScanExtrasBody
    }).AddArgument($script:NetInfo).AddArgument($script:Config).AddArgument($script:UserAgent)

    $script:ExtrasRunspace = $rs
    $script:ExtrasPs = $ps
    $script:ExtrasHandle = $ps.BeginInvoke()
    $script:ExtrasPending = $true
    $script:ExtrasStep = 1
    Write-DebugLog "EXTRA started async (in-process runspace)" "INFO"
}

function Update-ExtrasFromCompletedAsync {
    if (-not $script:ExtrasPending) { return $false }
    $ps = $script:ExtrasPs
    $handle = $script:ExtrasHandle
    if ($null -eq $ps -or $null -eq $handle) {
        $script:ExtrasPending = $false
        $script:ExtrasStep = 0
        return $false
    }
    if (-not $handle.IsCompleted) { return $false }

    $snap = $null
    try {
        $raw = $ps.EndInvoke($handle)
        $snap = if ($raw -is [System.Array] -and $raw.Count -gt 0) { $raw[0] } else { $raw }
    } catch {
        Write-DebugLog "EXTRA async EndInvoke: $_" "WARN"
    }
    try { $ps.Dispose() } catch { }
    if ($script:ExtrasRunspace) {
        try { $script:ExtrasRunspace.Close() } catch { }
        try { $script:ExtrasRunspace.Dispose() } catch { }
    }
    $script:ExtrasPs = $null
    $script:ExtrasHandle = $null
    $script:ExtrasRunspace = $null
    $script:ExtrasPending = $false
    $script:ExtrasStep = 0

    if ($snap) {
        $currentContextKey = ''
        try {
            $currentContextKey = [string](Get-GeoProxyCacheKey)
        } catch {}

        $contextMatches = (
            [bool]$snap.ContextStable -and
            -not [string]::IsNullOrWhiteSpace([string]$snap.ContextKey) -and
            [string]$snap.ContextKey -eq $currentContextKey
        )

        if (-not $contextMatches) {
            Write-DebugLog (
                "EXTRA: устаревший снимок отброшен. " +
                "START='$($snap.ContextKey)'; CURRENT='$currentContextKey'; " +
                "STABLE='$($snap.ContextStable)'"
            ) "WARN"
			
			# Контекст изменился. Старые результаты больше нельзя показывать.
            $script:ExtraDiag.Dns = @()
            $script:ExtraDiag.Tcp16 = $null
            $script:ExtraDiag.IpVsSni = $null
            $script:ExtraDiag.YoutubeDelivery = $null
            if ($script:YoutubeDiagProgress) {
                $script:YoutubeDiagProgress.FinalResult = $null
                $script:YoutubeDiagProgress.Done = $true
                $script:YoutubeDiagProgress.Status = 'УСТАРЕЛО'
                $script:YoutubeDiagProgress.Message = 'Результат отброшен: сетевой контекст изменился'
            }

            $script:ExtraDiag.Context = 'UNKNOWN'
            $script:ExtraDiag.ContextNote = 'Сетевой контекст изменился. Ожидается повторная диагностика.'
            $script:ExtraDiag.Recommendations = @()

            $script:YoutubeDiagNeedsRefresh = $true
        }
        else {
            try {
                if ($null -ne $snap.Dns) { $script:ExtraDiag.Dns = $snap.Dns }
                if ($null -ne $snap.Tcp16) { $script:ExtraDiag.Tcp16 = $snap.Tcp16 }
                if ($null -ne $snap.IpVsSni) { $script:ExtraDiag.IpVsSni = $snap.IpVsSni }

                if ($null -ne $snap.YoutubeDelivery) {
                    # Снимок должен совпадать с уже опубликованным финальным объектом.
                    if ($script:YoutubeDiagProgress -and $script:YoutubeDiagProgress.FinalResult) {
                        $script:ExtraDiag.YoutubeDelivery = $script:YoutubeDiagProgress.FinalResult
                    } else {
                        $script:ExtraDiag.YoutubeDelivery = $snap.YoutubeDelivery
                    }
                    $script:YoutubeDiagNeedsRefresh = $false
                }

                $script:ExtraDiag.Context = $snap.Context
                $script:ExtraDiag.ProxyEnabled = $snap.ProxyEnabled
                $script:ExtraDiag.ContextNote = $snap.ContextNote
            }
            catch {
                Write-DebugLog "EXTRA merge: $_" "WARN"
            }
        }
    }
    try { Complete-PostScanExtrasFinalize } catch { Write-DebugLog "EXTRA finalize: $_" "WARN" }
    try { Update-YoutubeDiagnosticHeader } catch { }
    try { Draw-StatusBar } catch { }
    Write-DebugLog "EXTRA async completed" "INFO"
    return $true
}
function Invoke-DnsCompareProbe {
    Write-DebugLog "EXTRA: DNS system vs DoH (A/AAAA)" "INFO"

    $hosts = @($CONST.DnsProbe.Hosts)

    try {
        if ($script:NetInfo -and $script:NetInfo.CDN) {
            $hosts += [string]$script:NetInfo.CDN
        }
    } catch {}

    $hosts = @($hosts | Where-Object { $_ } | Select-Object -Unique)
    $rows = @()

    $resolveCommand = Get-Command Resolve-DnsName -ErrorAction SilentlyContinue

    foreach ($h in $hosts) {
        foreach ($typeInfo in @(
            @{ Name = 'A'; Code = 1 },
            @{ Name = 'AAAA'; Code = 28 }
        )) {
            $typeName = [string]$typeInfo.Name
            $typeCode = [int]$typeInfo.Code

            $sysIps = @()
            $sysStatus = 'OK'
            $sysDetail = ''

            # Системный DNS: отдельный запрос для каждого семейства.
            try {
                if ($resolveCommand) {
                    $records = @(
                        Resolve-DnsName `
                            -Name $h `
                            -Type $typeName `
                            -DnsOnly `
                            -ErrorAction Stop |
                        Where-Object {
                            $_.Type -eq $typeName -and $_.IPAddress
                        }
                    )

                    $sysIps = @(
                        $records |
                        ForEach-Object { [string]$_.IPAddress } |
                        Sort-Object -Unique
                    )

                    if ($sysIps.Count -eq 0) {
                        $sysStatus = 'NO_RECORD'
                    }
                }
                else {
                    # Fallback для систем без Resolve-DnsName.
                    # GetHostAddresses не позволяет отдельно запросить A/AAAA,
                    # поэтому отмечаем ограничение метода.
                    $allAddresses = [System.Net.Dns]::GetHostAddresses($h)

                    if ($typeCode -eq 1) {
                        $family = [System.Net.Sockets.AddressFamily]::InterNetwork
                    }
                    else {
                        $family = [System.Net.Sockets.AddressFamily]::InterNetworkV6
                    }

                    $sysIps = @(
                        $allAddresses |
                        Where-Object { $_.AddressFamily -eq $family } |
                        ForEach-Object { $_.IPAddressToString } |
                        Sort-Object -Unique
                    )

                    $sysDetail = 'system_family_fallback'

                    if ($sysIps.Count -eq 0) {
                        $sysStatus = 'NO_RECORD'
                    }
                }
            }
            catch {
                $errorText = [string]$_.Exception.GetBaseException().Message

                if ($errorText -match '(?i)NXDOMAIN|name does not exist|non-existent domain|no records') {
                    $sysStatus = 'NO_RECORD'
                }
                else {
                    $sysStatus = 'SYSTEM_ERROR'
                    $sysDetail = $errorText
                }
            }

            # DoH: отдельный запрос A или AAAA.
            $dohIps = @()
            $dohStatus = 'DOH_BLOCK'
            $dohQueryOk = $false

            foreach ($dohBase in $CONST.DnsProbe.DohUrls) {
                $resp = $null
                $sr = $null

                try {
                    $url = $dohBase +
                        '?name=' + [Uri]::EscapeDataString($h) +
                        '&type=' + $typeCode

                    $req = [System.Net.HttpWebRequest]::Create($url)
                    $req.Method = 'GET'
                    $req.Proxy = [System.Net.GlobalProxySelection]::GetEmptyWebProxy()
                    $req.Accept = 'application/dns-json'
                    $req.Timeout = [int]$CONST.DnsProbe.TimeoutMs
                    $req.UserAgent = if ($script:UserAgent) {
                        $script:UserAgent
                    } else {
                        'YT-DPI/3.0'
                    }

                    $resp = $req.GetResponse()
                    $sr = New-Object System.IO.StreamReader($resp.GetResponseStream())
                    $json = $sr.ReadToEnd()

                    $obj = $json | ConvertFrom-Json
                    $rcode = if ($null -ne $obj.Status) {
                        [int]$obj.Status
                    } else {
                        -1
                    }

                    if ($rcode -eq 0) {
                        $dohIps = @(
                            $obj.Answer |
                            Where-Object {
                                [int]$_.type -eq $typeCode -and $_.data
                            } |
                            ForEach-Object {
                                [string]$_.data
                            } |
                            Sort-Object -Unique
                        )

                        $dohQueryOk = $true
                        $dohStatus = if ($dohIps.Count -gt 0) {
                            'OK'
                        } else {
                            'NO_RECORD'
                        }

                        break
                    }
                    elseif ($rcode -eq 3) {
                        $dohQueryOk = $true
                        $dohStatus = 'NO_RECORD'
                        break
                    }
                    else {
                        $dohStatus = "DOH_RCODE_$rcode"
                    }
                }
                catch {
                    $dohStatus = 'DOH_BLOCK'
                }
                finally {
                    if ($sr) {
                        try { $sr.Dispose() } catch {}
                    }

                    if ($resp) {
                        try { $resp.Close() } catch {}
                    }
                }
            }

            if (-not $dohQueryOk) {
                $dohStatus = 'DOH_BLOCK'
            }

            # Приватный IPv4-пул оставляем отдельным подозрительным признаком.
            if ($typeName -eq 'A' -and $sysIps.Count -gt 0) {
                $privateIps = @(
                    $sysIps |
                    Where-Object {
                        $_ -match '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|127\.|0\.0\.0\.0)'
                    }
                )

                if ($privateIps.Count -eq $sysIps.Count -and $dohIps.Count -gt 0) {
                    $sysStatus = 'SPOOF_SUSPECT'
                }
            }

            # Различие DNS-пулов не считается доказательством подмены.
            $verdict = 'INCONCLUSIVE'

            if ($sysStatus -eq 'SPOOF_SUSPECT') {
                $verdict = 'SPOOF_SUSPECT'
            }
            elseif ($dohStatus -eq 'DOH_BLOCK') {
                $verdict = 'DOH_BLOCK'
            }
            elseif ($sysStatus -eq 'SYSTEM_ERROR') {
                $verdict = 'INCONCLUSIVE'
            }
            elseif ($sysStatus -eq 'NO_RECORD' -and $dohStatus -eq 'NO_RECORD') {
                $verdict = 'NO_RECORD'
            }
            elseif ($sysStatus -eq 'NO_RECORD' -or $dohStatus -eq 'NO_RECORD') {
                $verdict = 'DIFFERENT_POOL'
            }
            elseif ($sysStatus -eq 'OK' -and $dohStatus -eq 'OK') {
                $overlap = @(
                    $sysIps |
                    Where-Object { $dohIps -contains $_ }
                )

                if ($overlap.Count -gt 0) {
                    $verdict = 'OK'
                }
                else {
                    $verdict = 'DIFFERENT_POOL'
                }
            }

            $rows += [PSCustomObject]@{
                Host        = "$h [$typeName]"
                Type        = $typeName
                System      = ($sysIps -join ',')
                Doh         = ($dohIps -join ',')
                SystemStatus = $sysStatus
                DohStatus   = $dohStatus
                Status      = $verdict
                Detail      = $sysDetail
                Context     = 'DIRECT'
            }
        }
    }

    $script:ExtraDiag.Dns = $rows
    return $rows
}


function Invoke-Tcp16Probe {
    Write-DebugLog "EXTRA: TCP16 bulk-drop" "INFO"
    $hostName = [string]$CONST.Tcp16.HostFallback
    try {
        if ($script:NetInfo -and $script:NetInfo.CDN) { $hostName = [string]$script:NetInfo.CDN }
    } catch { }
    $ip = $null
    try {
        $ip = ([System.Net.Dns]::GetHostAddresses($hostName) |
            Where-Object { $_.AddressFamily -eq 'InterNetwork' } |
            Select-Object -First 1)
    } catch { }
    if (-not $ip) {
        $r = [PSCustomObject]@{ Host = $hostName; Status = "N/A"; Bytes = 0; Detail = "no_ipv4"; Context = "DIRECT" }
        $script:ExtraDiag.Tcp16 = $r
        return $r
    }

    $tcp = $null; $ssl = $null
    $read = 0
    $status = "TCP16_FAIL"
    $detail = ""
    try {
        $tcp = New-Object System.Net.Sockets.TcpClient($ip.AddressFamily)
        $ar = $tcp.BeginConnect($ip, 443, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne([int]$CONST.Tcp16.TimeoutMs)) { throw "connect_timeout" }
        $tcp.EndConnect($ar)
        $ssl = New-Object System.Net.Security.SslStream($tcp.GetStream(), $false, { $true })
        $ssl.ReadTimeout = [int]$CONST.Tcp16.TimeoutMs
        $ssl.WriteTimeout = [int]$CONST.Tcp16.TimeoutMs
        $ssl.AuthenticateAsClient($hostName)
        $req = "GET / HTTP/1.1`r`nHost: $hostName`r`nConnection: close`r`nUser-Agent: YT-DPI/3.0`r`n`r`n"
        $bytes = [Text.Encoding]::ASCII.GetBytes($req)
        $ssl.Write($bytes, 0, $bytes.Length)
        $buf = New-Object byte[] 4096
        $target = [int]$CONST.Tcp16.BytesTarget
        while ($read -lt $target) {
            $n = $ssl.Read($buf, 0, $buf.Length)
            if ($n -le 0) { break }
            $read += $n
        }
        $minB = [int]$CONST.Tcp16.DropMinBytes
        $maxB = [int]$CONST.Tcp16.DropMaxBytes
        if ($read -ge $target) {
            $status = "TCP16_OK"; $detail = "full_read"
        } elseif ($read -gt 0) {
            # Обычный TLS EOF или Connection: close не является доказательством ограничения трафика.
            $status = "TCP16_INCONCLUSIVE"; $detail = "graceful_or_http_limited_eof"
        } else {
            $status = "TCP16_FAIL"; $detail = "no_data"
        }
    } catch {
        $m = $_.Exception.Message
        if ($m -match "reset|forcibly|closed") {
            $minB = [int]$CONST.Tcp16.DropMinBytes
            $maxB = [int]$CONST.Tcp16.DropMaxBytes
            if ($read -ge $minB -and $read -le $maxB) { $status = "TCP16_DROP"; $detail = "rst_in_window" }
            else { $status = "TCP16_FAIL"; $detail = "rst" }
        } else {
            $status = "TCP16_FAIL"; $detail = $m
        }
    } finally {
        if ($ssl) { try { $ssl.Close() } catch { } }
        if ($tcp) { try { $tcp.Close() } catch { } }
    }
    $r = [PSCustomObject]@{ Host = $hostName; Ip = $ip.IPAddressToString; Status = $status; Bytes = $read; Detail = $detail; Context = "DIRECT" }
    $script:ExtraDiag.Tcp16 = $r
    return $r
}

function Invoke-IpVsSniProbe {
    Write-DebugLog "EXTRA: IP vs SNI" "INFO"
    if (-not (Ensure-TlsScannerLoaded)) {
        $r = [PSCustomObject]@{ Status = "N/A"; Detail = "tls_engine_unavailable"; Context = "DIRECT" }
        $script:ExtraDiag.IpVsSni = $r
        return $r
    }
    $hostName = "www.youtube.com"
    try { if ($script:NetInfo -and $script:NetInfo.CDN) { $hostName = [string]$script:NetInfo.CDN } } catch { }
    $ip = $null
    try {
        $ip = ([System.Net.Dns]::GetHostAddresses($hostName) |
            Where-Object { $_.AddressFamily -eq 'InterNetwork' } |
            Select-Object -First 1)
    } catch { }
    if (-not $ip) {
        $r = [PSCustomObject]@{ Status = "N/A"; Detail = "no_ipv4"; Context = "DIRECT" }
        $script:ExtraDiag.IpVsSni = $r
        return $r
    }
    $ipStr = $ip.IPAddressToString
    $ytSni = [string]$CONST.IpVsSni.YoutubeSni
    $ctrlSni = [string]$CONST.IpVsSni.ControlSni
    $to = [int]$CONST.IpVsSni.TimeoutMs

    function Invoke-SniProbe([string]$sni) {
		try {
			$cell = [TlsScanner]::TestT13($ipStr, $sni, "", 0, "", "", "", $to)
			if ($cell -match '^ALERT_') { return "OK" }   # эта строка была добавлена для обработки ALERT
			return [string]$cell
		} catch {
			$m = $_.Exception.Message
			if ($m -match "reset|forcibly") { return "RST" }
			return "DRP"
		}
	}

    $yt = Invoke-SniProbe $ytSni
    $ctrl = Invoke-SniProbe $ctrlSni
    # ya.ru is not a valid control SNI for an arbitrary Googlevideo CDN IP.
    # Keep raw observations, but do not infer IP_BLOCK/SNI_BLOCK from this comparison.
    $status = "INCONCLUSIVE_CONTROL_MISMATCH"

    $r = [PSCustomObject]@{
        Ip = $ipStr; YoutubeSni = $ytSni; ControlSni = $ctrlSni
        YoutubeCell = $yt; ControlCell = $ctrl; Status = $status; Context = "DIRECT"
    }
    $script:ExtraDiag.IpVsSni = $r
    return $r
}

function New-DiagnosticRecommendations {
    param($ScanRows, $Extra)
    $recs = New-Object System.Collections.Generic.List[string]
    $ipb = 0; $rstCh = 0
    if ($ScanRows) {
        foreach ($r in @($ScanRows)) {
            if (-not $r) { continue }
            if ($r.Verdict -eq "СБОЙ СЕТИ") { $ipb++ }
            if ($r.RstPhase12 -eq "RST_CH" -or $r.RstPhase13 -eq "RST_CH") { $rstCh++ }
        }
    }
    if ($Extra.RstStats) { $rstCh = [Math]::Max($rstCh, [int]$Extra.RstStats.RstCh) }

    if ($rstCh -gt 0) {
        [void]$recs.Add("Зафиксирован сброс после отправки ClientHello (RST_CH) на $rstCh проверках. Это свидетельство сброса TLS-соединения, совместимое с фильтрацией, но не доказывающее DPI: возможны сервер, маршрут, прокси или другое сетевое устройство.")
    }
    $tlsUncertain = @($ScanRows | Where-Object {
        $_ -and $_.Verdict -in @('ОШИБКА TLS','ЧАСТИЧНЫЙ TLS','СБРОС СЕТИ','ОПОВЕЩЕНИЕ TLS','СБРОС TLS (RST_CH)')
    })
    if ($tlsUncertain.Count -gt 0) {
        [void]$recs.Add("На $($tlsUncertain.Count) целях TLS не дал однозначного результата (тайм-аут/сброс/частичный handshake). Повторите тест и сопоставьте с HTTP/TCP и контрольными узлами.")
    }
    $totalRows = @($ScanRows | Where-Object { $_ }).Count
    if ($ipb -gt 0 -and $ipb -eq $totalRows) {
        [void]$recs.Add("Везде СБОЙ СЕТИ: сначала проверьте базовую связность и DNS, прежде чем списывать на DPI.")
    }
    if ($Extra.Dns) {
        $bad = @($Extra.Dns | Where-Object { $_.Status -notin @("OK","DIFFERENT_POOL","INCONCLUSIVE","NO_RECORD") })
        if ($bad.Count -gt 0) {
            [void]$recs.Add("Проблемы DNS ($(($bad | ForEach-Object { $_.Host + '=' + $_.Status }) -join '; ')): попробуйте DoH/доверенный резолвер или поправьте системный DNS.")
        }
    }
    if ($Extra.Tcp16 -and $Extra.Tcp16.Status -eq "TCP16_DROP") {
        [void]$recs.Add("Зафиксирован TCP-сброс во время массового зонда. Это сетевой симптом, но не доказательство ТСПУ: возможны сервер, маршрут, прокси или локальная сеть.")
    }
    if ($Extra.IpVsSni) {
        switch ($Extra.IpVsSni.Status) {
            "IP_BLOCK"  { [void]$recs.Add("IP-vs-SNI: оба теста завершились ошибкой на выбранном IP. Причина не установлена; проверьте доступность CDN другим путём.") }
            "SNI_BLOCK" { [void]$recs.Add("IP-vs-SNI дал различающиеся ответы, но контрольный SNI не является валидным контролем для этого CDN IP.") }
        }
    }
    if ($Extra.YoutubeDelivery) {
        if ($Extra.YoutubeDelivery.Status -eq 'DELIVERY_SLOW') {
            [void]$recs.Add("YouTube Range-проверка повторно показала низкую скорость. Это подтверждает деградацию доставки, но не позволяет отличить ТСПУ от перегрузки CDN/маршрута/локального канала.")
        } elseif ($Extra.YoutubeDelivery.Status -eq 'DISCOVERY_FAILED') {
            [void]$recs.Add("Не удалось получить YouTube CDN/video endpoint. Проблема может быть на этапе доступа к YouTube, DNS, прокси или redirector.")
        }
    }
    if ($recs.Count -eq 0) {
        [void]$recs.Add("Крупных аномалий в выполненных проверках не обнаружено. Это не исключает периодические сбои или деградацию, возникающую позже.")
    }
    $script:ExtraDiag.Recommendations = @($recs)
    return @($recs)
}

function Invoke-PostScanExtras {
    # Пакетный / синхронный режим: запускаем все проверки; подсказку STATUS не показываем (подсказки доступны только в разделе [E]).
    if ($script:NoExtras) {
        Write-DebugLog "EXTRA skipped (--no-extras)" "INFO"
        $script:ExtrasStep = 0
        $script:ExtrasPending = $false
        return
    }
    if (-not $script:BatchMode) {
        Draw-StatusBar -Message "[ ДОП. ТЕСТЫ ] DNS / TCP / CDN YouTube + Range..." -Fg "Black" -Bg "Cyan"
    } else {
        Write-Host "[ EXTRA ] Running DNS / TCP / YouTube CDN + Range + YTI..."
    }
    try { Invoke-PostScanExtrasBody | Out-Null } catch { Write-DebugLog "EXTRA body: $_" "WARN" }
    Complete-PostScanExtrasFinalize
    try { Update-YoutubeDiagnosticHeader } catch { }
    $script:ExtrasStep = 0
    $script:ExtrasPending = $false
    if (-not $script:BatchMode) {
        Draw-StatusBar
    }
}

function Get-BatchExitCode {
    if (-not (Test-InternetAvailable)) { return 2 }
    $sev = 0
    if ($script:LastScanResults) {
        foreach ($r in @($script:LastScanResults)) {
            if (-not $r) { continue }
            if ($r.Verdict -in @("СБОЙ СЕТИ","СБРОС TLS","СБРОС TLS (RST_CH)","СБРОС СЕТИ (RST)","СБРОС СЕТИ")) {
                $sev = 1
            }
        }
    }
    if ($script:ExtraDiag.Tcp16 -and $script:ExtraDiag.Tcp16.Status -eq "TCP16_DROP") { $sev = 1 }
    if ($script:ExtraDiag.Dns) {
        foreach ($d in @($script:ExtraDiag.Dns)) {
            if ($d.Status -notin @("OK","DIFFERENT_POOL","INCONCLUSIVE","NO_RECORD")) { $sev = 1 }
        }
    }
    if ($script:ExtraDiag.IpVsSni -and $script:ExtraDiag.IpVsSni.Status -in @("IP_BLOCK","SNI_BLOCK")) { $sev = 1 }
    if ($script:ExtraDiag.YoutubeDelivery -and $script:ExtraDiag.YoutubeDelivery.Status -eq "DELIVERY_SLOW") { $sev = 1 }
    return $sev
}

function Export-YtDpiJsonReport {
    param([string]$Path)
    if (-not $Path) { return }
    $targets = @()
    if ($script:Targets -and $script:LastScanResults) {
        for ($i = 0; $i -lt $script:Targets.Count; $i++) {
            $res = $script:LastScanResults[$i]
            $targets += [ordered]@{
                domain = $script:Targets[$i]
                ip = $(if ($res) { $res.IP } else { $null })
                http = $(if ($res) { $res.HTTP } else { $null })
                t12 = $(if ($res) { $res.T12 } else { $null })
                t13 = $(if ($res) { $res.T13 } else { $null })
                rstPhase12 = $(if ($res) { $res.RstPhase12 } else { $null })
                rstPhase13 = $(if ($res) { $res.RstPhase13 } else { $null })
                lat = $(if ($res) { $res.Lat } else { $null })
                verdict = $(if ($res) { $res.Verdict } else { $null })
            }
        }
    }
    $doc = [ordered]@{
        version = $scriptVersion
        timestamp = (Get-Date).ToString("o")
        net = @{
            isp = $(if ($script:NetInfo) { $script:NetInfo.ISP } else { $null })
            loc = $(if ($script:NetInfo) { $script:NetInfo.LOC } else { $null })
            dns = $(if ($script:NetInfo) { $script:NetInfo.DNS } else { $null })
            cdn = $(if ($script:NetInfo) { $script:NetInfo.CDN } else { $null })
        }
        bypassTools = $script:ExtraDiag.BypassTools
        targets = $targets
        extra = @{
            dns = $script:ExtraDiag.Dns
            tcp16 = $script:ExtraDiag.Tcp16
            ipVsSni = $script:ExtraDiag.IpVsSni
            youtubeDelivery = $script:ExtraDiag.YoutubeDelivery
            rstStats = $script:ExtraDiag.RstStats
            context = $(if ($script:ExtraDiag.Context) { $script:ExtraDiag.Context } else { "DIRECT" })
            proxyEnabledForMainScan = [bool]$global:ProxyConfig.Enabled
            contextNote = $(if ($script:ExtraDiag.ContextNote) { $script:ExtraDiag.ContextNote } else { "EXTRA probes use direct network context" })
        }
        recommendations = @($script:ExtraDiag.Recommendations)
    }
    ($doc | ConvertTo-Json -Depth 8) | Set-Content -LiteralPath $Path -Encoding UTF8
    Write-DebugLog "JSON report: $Path" "INFO"
}

function Format-ExtraDiagText {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("=== ДОПОЛНИТЕЛЬНАЯ ДИАГНОСТИКА ===")
    $ctxNote = if ($script:ExtraDiag.ContextNote) { [string]$script:ExtraDiag.ContextNote } else { "Доп. проверки используют прямое сетевое подключение" }
    [void]$sb.AppendLine("Сетевой контекст: $ctxNote")

    if ($script:ExtraDiag.Dns) {
        [void]$sb.AppendLine("DNS (система vs DoH):")
        foreach ($d in @($script:ExtraDiag.Dns)) {
            [void]$sb.AppendLine("  $($d.Host): $($d.Status)  сист=[$($d.System)] doh=[$($d.Doh)]")
        }
    } else {
        [void]$sb.AppendLine("DNS: (нет данных — выполните сканирование)")
    }

    if ($script:ExtraDiag.Tcp16) {
        $t = $script:ExtraDiag.Tcp16
        [void]$sb.AppendLine("TCP16: $($t.Host) → $($t.Status) ($($t.Bytes) байт, $($t.Detail))")
    }
    if ($script:ExtraDiag.IpVsSni) {
        $v = $script:ExtraDiag.IpVsSni
        [void]$sb.AppendLine("IP vs SNI: $($v.Status) (YT=$($v.YoutubeCell), CTRL=$($v.ControlCell))")
    }

    if ($script:ExtraDiag.YoutubeDelivery) {
        $yd = $script:ExtraDiag.YoutubeDelivery
        $statusRus = switch ([string]$yd.Status) {
            'DELIVERY_OK'      { 'НОРМА' }
            'DELIVERY_SLOW'    { 'ЗАМЕДЛЕНИЕ' }
            'DISCOVERY_FAILED' { 'ОШИБКА ОБНАРУЖЕНИЯ' }
            'STALE_CONTEXT'    { 'КОНТЕКСТ ИЗМЕНИЛСЯ' }
            default            { if ($yd.FatalError) { 'ВНУТРЕННЯЯ ОШИБКА' } else { 'НЕДОСТАТОЧНО ДАННЫХ' } }
        }
        [void]$sb.AppendLine("Доставка YouTube:")
        [void]$sb.AppendLine("  Статус=$statusRus; достоверность=$($yd.Confidence); контекст=$($yd.Context)")
        if ($yd.ContextNote) { [void]$sb.AppendLine("  Примечание: $($yd.ContextNote)") }
        [void]$sb.AppendLine("  CDN=$($yd.DiscoveryHost); видео=$($yd.VideoId); страница=$($yd.WatchStatus)")
        [void]$sb.AppendLine("  DNS: A=[$($yd.A -join ',')] / DoH A=[$($yd.DohA -join ',')] [$(Get-DnsCompareDisplay $yd.DnsACompare)]")
		[void]$sb.AppendLine("  DNS: AAAA=[$($yd.AAAA -join ',')] / DoH AAAA=[$($yd.DohAAAA -join ',')] [$(Get-DnsCompareDisplay $yd.DnsAAAACompare)]")
		[void]$sb.AppendLine("  DNS итог: $(Get-DnsCompareDisplay $yd.DnsCompare)")
        [void]$sb.AppendLine("  TCP443=$($yd.Tcp443) ($($yd.TcpConnectMs) мс); TLS=$($yd.Tls)")
        if ($yd.Range) {
            [void]$sb.AppendLine("  Range: HTTP $($yd.Range.HttpStatus), $($yd.Range.Bytes) байт, TTFB=$($yd.Range.TtfbMs) мс, скорость=$($yd.Range.GoodputMbps) Мбит/с")
        }
        [void]$sb.AppendLine("  Скорость: мин=$($yd.MinMbps) / медиана=$($yd.MedianMbps) / макс=$($yd.MaxMbps) Мбит/с")
        [void]$sb.AppendLine("  Замеров: $($yd.DeliverySamples); макс. пауза=$($yd.MaxInterChunkGapMs) мс; остановок=$($yd.TotalStalls)")
        foreach ($ev in @($yd.Evidence)) { [void]$sb.AppendLine("  Свидетельство: $ev") }
        foreach ($alt in @($yd.Alternatives)) { [void]$sb.AppendLine("  Альтернатива: $alt") }
    } else {
        [void]$sb.AppendLine("Доставка YouTube: (нет данных — выполните сканирование)")
    }

    if ($script:ExtraDiag.RstStats) {
        [void]$sb.AppendLine("Фазы RST: ClientHello=$($script:ExtraDiag.RstStats.RstCh), после handshake=$($script:ExtraDiag.RstStats.RstPost)")
    }
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("=== РЕКОМЕНДАЦИИ ===")
    $recs = @($script:ExtraDiag.Recommendations)
    if ($recs.Count -eq 0) {
        [void]$sb.AppendLine("* (пусто — выполните сканирование)")
    } else {
        foreach ($r in $recs) { [void]$sb.AppendLine("* $r") }
    }
    return $sb.ToString()
}

function Invoke-BatchSuite {
    Write-Host "[ BATCH ] YT-DPI $scriptVersion headless suite"
    if (-not (Test-InternetAvailable)) {
        Write-Host "[ ERROR ] No internet"
        if ($script:JsonReportPath) { Export-YtDpiJsonReport -Path $script:JsonReportPath }
        exit 2
    }
    $null = Ensure-TlsScannerLoaded
    $script:NetInfo = Get-NetworkInfo
    if (-not (Test-NetInfoUsable $script:NetInfo)) {
        $script:NetInfo = Get-InitialNetworkInfo
    }
    $null = Set-NetInfoCacheIfUsable $script:NetInfo
    Initialize-Targets
    $script:Targets = Get-Targets -NetInfo $script:NetInfo
    Write-Host ("[ СКАН ] Целей: {0}..." -f $script:Targets.Count)
    $scanResult = Start-ScanWithAnimation $script:Targets $global:ProxyConfig $false
    if ($scanResult.CommitResults -ne $false) {
        $script:LastScanResults = $scanResult.Results
    }
    $script:HasCompletedScan = (-not $scanResult.Aborted) -or $script:HasCompletedScan
    Invoke-PostScanExtras
    $txt = if ($script:TxtReportPath) { $script:TxtReportPath } else { Join-Path $script:ParentDirForReports $CONST.Batch.DefaultTxtName }
    Save-ScanReportToPath -Path $txt -Silent
    if ($script:JsonReportPath) { Export-YtDpiJsonReport -Path $script:JsonReportPath }
    $code = Get-BatchExitCode
    Write-Host ("[ BATCH ] done exit={0} json={1}" -f $code, $script:JsonReportPath)
    exit $code
}

function Save-ScanReportToPath {
    param([string]$Path, [switch]$Silent)
    $logPath = $Path
    if (-not $logPath) { $logPath = Join-Path $script:ParentDirForReports $CONST.Batch.DefaultTxtName }

    $logContent  = "=== ОТЧЁТ YT-DPI v$scriptVersion ===`r`n"
    $logContent += "ВРЕМЯ:    $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')`r`n"
    $logContent += "ПРОВАЙДЕР: $($script:NetInfo.ISP) ($($script:NetInfo.LOC))`r`n"
    $logContent += "DNS:      $($script:NetInfo.DNS)`r`n"
    $logContent += "CDN:      $($script:NetInfo.CDN)`r`n"
    $logContent += "ПРОКСИ:   $(if($global:ProxyConfig.Enabled) { "$($global:ProxyConfig.Type) $($global:ProxyConfig.Host):$($global:ProxyConfig.Port)" } else { 'ОТКЛЮЧЁН' })`r`n"
    $logContent += ("-" * 100) + "`r`n"
    $logContent += "{0,-38} {1,-16} {2,-6} {3,-8} {4,-8} {5,-8} {6}`r`n" -f "ДОМЕН","IP-АДРЕС","HTTP","TLS 1.2","TLS 1.3","ЗАДЕРЖКА","ИТОГ"
    $logContent += ("-" * 100) + "`r`n"

    if ($script:LastScanResults -and $script:LastScanResults.Count -gt 0) {
        $rowCount = [Math]::Min(@($script:Targets).Count, @($script:LastScanResults).Count)
        for ($i = 0; $i -lt $rowCount; $i++) {
            $res = $script:LastScanResults[$i]
            if ($res -and $res.Verdict -ne "ПРЕРВАН") {
                $ip = if($global:ProxyConfig.Enabled) { "[ ПРОКСИ ]" } else { $res.IP }
                if ($ip -and $ip.Length -gt 16) { $ip = $ip.Substring(0, 14) + ".." }
                $t12 = if ($res.T12) { [string]$res.T12 } else { "---" }
                if ($t12.Length -gt 8) { $t12 = $t12.Substring(0, 6) + ".." }
                $t13 = if ($res.T13) { [string]$res.T13 } else { "---" }
                if ($t13.Length -gt 8) { $t13 = $t13.Substring(0, 6) + ".." }
                $vRaw = if ($res.Verdict) { [string]$res.Verdict } else { 'НЕИЗВЕСТНО' }
                $shortVerdict = Get-VerdictShortName -Verdict $vRaw
                if ($shortVerdict.Length -gt 12) { $shortVerdict = $shortVerdict.Substring(0, 10) + ".." }
                $logContent += "{0,-38} {1,-16} {2,-6} {3,-8} {4,-8} {5,-8} {6}`r`n" -f $script:Targets[$i], $ip, $res.HTTP, $t12, $t13, $res.Lat, $shortVerdict
            } else {
                $logContent += "{0,-38} {1,-16} {2,-6} {3,-8} {4,-8} {5,-8} {6}`r`n" -f $script:Targets[$i], "НЕТ ДАННЫХ", "---", "---", "---", "---", "НЕ ПРОВЕРЕНО"
            }
        }
    } else {
        $logContent += "`r`n[!] Нет результатов сканирования. Сначала выполните скан (клавиша ENTER).`r`n"
    }
    $logContent += Format-ExtraDiagText
    [IO.File]::WriteAllText($logPath, $logContent, [System.Text.Encoding]::UTF8)
    if (-not $Silent) {
        if ($script:LastScanResults -and $script:LastScanResults.Count -gt 0) {
            Draw-StatusBar -Message "[ ГОТОВО ] Отчёт сохранён: $logPath" -Fg "Black" -Bg "Green"
        } else {
            Draw-StatusBar -Message "[ ВНИМАНИЕ ] Нет результатов сканирования. Сохранён пустой отчёт: $logPath" -Fg "Black" -Bg "Yellow"
        }
    }
    return $logPath
}

function Invoke-HelpAction {
    Write-DebugLog "Показ справки"
    Show-HelpMenu
    Restore-MainUiConsole
    Update-ConsoleSize
    Show-MainInterface $script:NetInfo $script:Targets (Get-MainTableResults) $true
    Draw-StatusBar
    Clear-KeyBuffer
}

function Invoke-UpdateAction {
    Write-DebugLog "Запуск обновления"
    Invoke-Update -Config $script:Config

    # Вместо полной перерисовки Show-MainInterface просто восстанавливаем статус-бар
    Draw-StatusBar
    Clear-KeyBuffer
}


function Invoke-ProxyMenuAction {
    Write-DebugLog "Открыто меню прокси"
    $proxyCtxBefore = Get-GeoProxyCacheKey

    Show-ProxyMenu

    if ((Get-GeoProxyCacheKey) -ne $proxyCtxBefore) {
        $oldJob = Get-Job -Name "NetInfoUpdater" -ErrorAction SilentlyContinue
        if ($oldJob) {
            try { Stop-Job $oldJob -ErrorAction SilentlyContinue } catch {}
            try { Remove-Job $oldJob -Force -ErrorAction SilentlyContinue } catch {}
        }

        $script:NetInfoUpdating = $false

        Write-DebugLog "Прокси изменён: повторно определяем CDN / ISP / LOC" "INFO"

        $newNetInfo = Get-NetworkInfo

        if (Test-NetInfoUsable $newNetInfo) {
            $script:NetInfo = $newNetInfo
            $null = Set-NetInfoCacheIfUsable $newNetInfo
        }

        Save-Config $script:Config
        $script:Targets = Get-Targets -NetInfo $script:NetInfo
    }

    Restore-MainUiConsole
    Update-ConsoleSize
    Show-MainInterface $script:NetInfo $script:Targets (Get-MainTableResults) $true
    Draw-StatusBar
    Clear-KeyBuffer
}


function Invoke-SettingsAction {
    Write-DebugLog "Открыты настройки"
    Show-SettingsMenu
    Restore-MainUiConsole
    Update-ConsoleSize
    Show-MainInterface $script:NetInfo $script:Targets (Get-MainTableResults) $true
    Draw-StatusBar
    Clear-KeyBuffer
}

function Invoke-ScanAction {
    Write-DebugLog "Запуск сканирования по Enter"

    if ($script:ScanPhase -ne "Idle") {
        Write-DebugLog "Scan already in phase=$($script:ScanPhase) — ignore Enter" "INFO"
        return
    }
    $script:ScanPhase = "Running"
    Stop-DeferredPostScanExtras
    $script:ExtrasStep = 0
    $script:ExtraDiag.YoutubeDelivery = $null
    $script:YoutubeDiagNeedsRefresh = $false
    if ($script:YoutubeDiagProgress) {
        $script:YoutubeDiagProgress.FinalResult = $null
        $script:YoutubeDiagProgress.Percent = 0
        $script:YoutubeDiagProgress.Stage = 0
        $script:YoutubeDiagProgress.Done = $true
        $script:YoutubeDiagProgress.Status = 'ОЖИДАНИЕ'
        $script:YoutubeDiagProgress.Message = 'Ожидание запуска диагностики'
        $script:YoutubeDiagProgress.CdnStatus = 'ОЖИДАНИЕ'
        $script:YoutubeDiagProgress.CdnDetail = ''
        if ($script:YoutubeDiagProgress.Details) { $script:YoutubeDiagProgress.Details.Clear() }
    }
    try { Update-YoutubeDiagnosticHeader } catch { }

    try {
    # === МГНОВЕННАЯ ПРОВЕРКА ИНТЕРНЕТА ===
    Draw-StatusBar -Message "[ ПРОВЕРКА ] Проверка подключения к интернету..." -Fg "Black" -Bg "Cyan"
    if (-not (Test-InternetAvailable)) {
        Draw-StatusBar -Message "[ ОШИБКА ] НЕТ ПОДКЛЮЧЕНИЯ К ИНТЕРНЕТУ. ПРОВЕРЬТЕ СЕТЬ." -Fg "Black" -Bg "Red"
        Start-Sleep -Seconds 2
        Draw-StatusBar
        Clear-KeyBuffer
        return
    }

    # === МГНОВЕННАЯ ЗАГРУЗКА NETINFO (ИЗ КЭША) ===
    Draw-StatusBar -Message "[ СЕТЬ ] Загрузка сетевых сведений..." -Fg "Black" -Bg "Cyan"
    $scanPrep = Update-TargetsBeforeScan
    if ($scanPrep -and ($scanPrep.ContextChanged -or $scanPrep.PreparationFailed)) {
        $reason = if ($scanPrep.ContextChanged) { 'СЕТЕВОЙ КОНТЕКСТ ИЗМЕНИЛСЯ' } else { 'НЕ УДАЛОСЬ ПОДГОТОВИТЬ СЕТЬ' }
        Write-DebugLog "Сканирование отменено: $reason" 'WARN'
        Draw-StatusBar -Message "[ ОТМЕНА ] $reason. ПОВТОРИТЕ ЗАПУСК." -Fg 'Black' -Bg 'Yellow'
        Start-Sleep -Milliseconds 900
        Draw-StatusBar
        return
    }

    # === ОБНОВЛЕНИЕ ТАБЛИЦЫ ТОЛЬКО ЕСЛИ ИЗМЕНИЛИСЬ ЦЕЛИ/РАЗМЕР ===
    $placeholderRowsVisible = $false
    if ($scanPrep.NeedTableRefresh) {
        $rowsForDraw = $scanPrep.RowsBeforeScan
        if ($null -eq $rowsForDraw -and -not $script:HasCompletedScan) {
            $rowsForDraw = New-PlaceholderResultRows -Targets $script:Targets
            $placeholderRowsVisible = $true
        }
        Show-MainInterface $script:NetInfo $script:Targets $rowsForDraw $scanPrep.NeedClear
    }
    elseif (-not $script:HasCompletedScan) {
        $placeholderRowsVisible = $true
    }

    # === ЛЕНИВАЯ ЗАГРУЗКА TLS ENGINE ===
    if (-not (Test-TlsScannerReady) -and -not $script:TlsScannerLoadFailed) {
        Draw-StatusBar -Message "[ ДВИЖОК ] Загрузка TLS-сканера..." -Fg "Black" -Bg "Yellow"
    }
    if (-not (Ensure-TlsScannerLoaded)) {
        Draw-StatusBar -Message "[ ОШИБКА ] Не удалось загрузить TLS-сканер. Сканирование отменено." -Fg "White" -Bg "Red"
        Start-Sleep -Seconds 2
        Draw-StatusBar
        return
    }

    # Фоновая диагностика видеодоставки стартует одновременно с основным сканированием.
    if (-not $script:BatchMode -and -not $script:NoExtras -and $script:Config.YoutubeDiagnosticsEnabled -ne $false) {
        $script:YoutubeDiagProgress.Percent = 0
        $script:YoutubeDiagProgress.Stage = 0
        $script:YoutubeDiagProgress.Status = 'ВЫПОЛНЯЕТСЯ'
        $script:YoutubeDiagProgress.Message = 'Запуск фоновой диагностики'
        $script:YoutubeDiagProgress.Done = $false
        $script:YoutubeDiagProgress.FinalResult = $null
		$script:YoutubeDiagProgress.CdnStatus = 'ОЖИДАНИЕ'
		$script:YoutubeDiagProgress.CdnDetail = ''
		$script:YoutubeDiagProgress.Details.Clear()
		$script:YoutubeDiagLastRenderMs = 0
		$script:YoutubeDiagRenderCache = @{}
        if ($script:ExtraDiag) { $script:ExtraDiag.YoutubeDelivery = $null }
        Start-DeferredPostScanExtras
    }

    # === МГНОВЕННЫЙ СТАРТ СКАНА ===
    Draw-StatusBar -Message "[ СКАН ] Запуск проверки..." -Fg "Black" -Bg "Green"

    $scanResult = Start-ScanWithAnimation $script:Targets $global:ProxyConfig $placeholderRowsVisible
    $script:ScanPhase = "Finishing"

    if ($scanResult.CommitResults -ne $false) {
        $script:LastScanResults = $scanResult.Results
    }
    Sync-DynamicColPosFromLayout
    Update-UiConsoleSnapshot

    if ($scanResult.Aborted) {
        Stop-DeferredPostScanExtras
        Draw-StatusBar -Message "[ ОСТАНОВЛЕНО ] Сканирование прервано." -Fg "Black" -Bg "Red"
        $script:ExtrasStep = 0
    } else {
        $script:HasCompletedScan = $true
        Update-NetInfoFromCompletedJob
        # Сразу показываем STATUS в режиме ожидания; EXTRA откладываем, чтобы клавиши работали сразу после появления таблицы.
        Draw-StatusBar
        if (($script:BatchMode -or $script:NoExtras) -and $script:Config.YoutubeDiagnosticsEnabled -ne $false) {
            Invoke-PostScanExtras
        }
    }

    Clear-KeyBuffer
    }
    finally {
        $script:ScanPhase = "Idle"
    }
}

# ====================================================================================
# ГЛАВНЫЙ ЦИКЛ ПРОГРАММЫ (ENGINE START)
# ====================================================================================

function Initialize-AppState {
    # 1. Загрузка конфигурации (Мгновенно)
    $script:Config = Load-Config
	Update-UiLatBarCache
    $global:ProxyConfig = $script:Config.Proxy
    # Сразу переносим старые пароли прокси из открытого вида в DPAPI текущего пользователя.
    if ($global:ProxyConfig -and $global:ProxyConfig.Pass -and -not $global:ProxyConfig.PassProtected) {
        Save-Config $script:Config
    }

    if ($null -eq $script:Config.WarnBypassTools -or [bool]$script:Config.WarnBypassTools) {
        $script:Config | Add-Member -MemberType NoteProperty -Name "WarnBypassTools" -Value $false -Force
        Save-Config $script:Config
    }
    foreach ($pair in @(
            @{ N = "UiShowLatBars"; V = $true },
            @{ N = "UiExtraStrip"; V = $false },
            @{ N = "PathMaxHops"; V = 15 },
            @{ N = "PathSamples"; V = 3 },
            @{ N = "PathIntervalMs"; V = 200 },
            @{ N = "GraphWidth"; V = 10 },
            @{ N = "GraphCharset"; V = "Blocks" },
            @{ N = "YoutubeDiagnosticsEnabled"; V = $true },
            @{ N = "YoutubeCheckCdn"; V = $true },
            @{ N = "YoutubeCheckDns"; V = $true },
            @{ N = "YoutubeCheckTransport"; V = $true },
            @{ N = "YoutubeCheckVideo"; V = $true },
            @{ N = "YoutubeCheckStability"; V = $true },
            @{ N = "YoutubeCheckAnalysis"; V = $true },
            @{ N = "YoutubeRangeBytes"; V = 262144 },
            @{ N = "YoutubeRangeTimeoutMs"; V = 7000 },
            @{ N = "YoutubeRepeatCount"; V = 2 },
            @{ N = "YoutubeRepeatPauseMs"; V = 250 },
            @{ N = "YoutubeTcpTimeoutMs"; V = 3500 },
            @{ N = "YoutubeWatchTimeoutMs"; V = 7000 },
            @{ N = "YoutubeDohTimeoutMs"; V = 4000 },
            @{ N = "YoutubeSlowThresholdMbps"; V = 2.0 },
            @{ N = "YoutubeStallGapMs"; V = 1200 }
        )) {
        if ($null -eq $script:Config.($pair.N)) {
            $script:Config | Add-Member -MemberType NoteProperty -Name $pair.N -Value $pair.V -Force
        }
    }
    # ExtraStrip удалён из текстового интерфейса; принудительно отключаем его, чтобы старые конфигурации не рисовали третий нижний блок.
    if ($script:Config.UiExtraStrip) {
        $script:Config | Add-Member -MemberType NoteProperty -Name "UiExtraStrip" -Value $false -Force
        Save-Config $script:Config
    }

    # 1b. Инициализация настройки UseCustomTargets, если отсутствует
    if ($null -eq $script:Config.UseCustomTargets) {
        $targetsFile = Join-Path (Split-Path -Parent $script:OriginalFilePath) "targets.txt"
        $script:Config | Add-Member -MemberType NoteProperty -Name "UseCustomTargets" -Value (Test-Path $targetsFile) -Force
        Save-Config $script:Config
    }

    # 2. Инициализация целей (это установит $script:BaseTargets и $script:CustomTargetsLoaded)
    Initialize-Targets

    Write-DebugLogSessionHeaderIfNeeded
    $script:Config.RunCount++

    # 3. Синхронизация DNS кэша
    Sync-DnsCacheFromConfig
    Initialize-DisableBrokenParallelTlsTasks

    if ($script:BatchMode) {
        Initialize-ScannerEngines
        Invoke-BatchSuite
        return
    }

    # 4. Подготавливаем данные приложения во время Boot Sequence.
    # Отрисовка главного интерфейса и фоновые UI-обновления откладываются до завершения сцены.
    $script:NetInfo = Get-InitialNetworkInfo
    $script:Targets = Get-Targets -NetInfo $script:NetInfo
    $script:BootNeedsNetRefresh = [bool](
        $script:Config.NetCacheStale -or
        $script:Config.RunCount -le 1 -or
        -not (Test-NetInfoUsable $script:NetInfo)
    )

    # TLS-компонент по-прежнему загружается лениво при первом сканировании.
    # Автоматическая проверка GitHub при старте отключена: обновление доступно вручную клавишей U.
    Clear-KeyBuffer
    $FirstRun = $false
}

function Start-MainLoop {
    $FirstRun = $false
    Initialize-ConsoleMouseInput
while ($true) {
    if ($FirstRun) {
        Write-DebugLog "Первый запуск: получение сетевой информации"
        $script:NetInfo = Get-NetworkInfo
        $script:Targets = Get-Targets -NetInfo $script:NetInfo
        Write-DebugLog "Целей: $($script:Targets.Count)"
        Show-MainInterface $script:NetInfo $script:Targets $null $true
        Draw-StatusBar
        $FirstRun = $false
    }


    $k = Read-MainLoopKey
    if ($script:UiCursorHidden -ne $true) {
        [Console]::CursorVisible = $false
        $script:UiCursorHidden = $true
    }
    try { [Console]::CursorSize = 1 } catch { }

        if ($k -eq 'TABLECLICK') {
            $row = Get-TableScreenRow -TargetIndex ([int]$script:SelectedTargetIndex)
            if ($row -ge 0) {
                $targetName = [string]$script:Targets[$script:SelectedTargetIndex]
                Draw-StatusBar -Message ("Выбрана цель: $targetName") -Fg 'Black' -Bg 'Cyan'
            }
            continue
        }

        # Сначала обрабатываем прокрутку, затем пропускаем принудительную проверку изменения размера (это сокращает задержку перед отрисовкой).
        if (Test-IsTableScrollKey $k) {
            $null = Invoke-CoalescedTableScroll -FirstKey $k
            continue
        }

    $null = Invoke-FullUiRedrawIfConsoleResized

        if ($k -eq "Q" -or $k -eq "Escape") {
            Stop-Application
        }
        elseif ($k -eq "H") {
            Invoke-HelpAction
            continue
        }
        elseif ($k -eq "D") {
            Invoke-DnsScanAction
            continue
        }
        elseif ($k -eq "G") {
            Invoke-PathScanAction
            continue
        }
        elseif ($k -eq "E") {
            Invoke-ExtraViewAction
            continue
        }
        elseif ($k -eq "U") {
            Invoke-UpdateAction
            continue
        }
        elseif ($k -eq "P") {
            Invoke-ProxyMenuAction
            continue
        }
        elseif ($k -eq "S") {
            Invoke-SettingsAction
            continue
        }

        elseif ($k -eq "R") {
            Save-ScanReport
            continue
        }

        # Обработка Enter
        if ($k -eq "Enter") {
            if ($script:ScanPhase -ne "Idle") {
                Write-DebugLog "Ignore Enter while ScanPhase=$($script:ScanPhase)" "INFO"
                continue
            }
            Invoke-ScanAction
            continue
        }
}
}

#region Dynamic ASCII Engine (DAE) :: BOOT MODULE
# Встроенный динамический ASCII-движок. Внешние PSD1-сцены остаются необязательными.
# Приоритет: --scene / YT_DPI_SCENE -> PSD1 рядом со скриптом -> встроенная сцена.
$script:DAEDefaultScene = @{
    DurationSeconds = 20
    FramesPerSecond = 24
    Detail = 3
	Layers = @(
		'DataField',
		'NetworkTopology',
		'PerspectiveGrid',
		'WireCube3D',
		'Orbitals3D',
		'ConvergingParticles',
		'YTDPILogo',
		'TelemetryHUD'
	)
}

$script:DAEngineSource = @'
using System;
using System.Text;
using System.Threading;
using System.Runtime.InteropServices;
using System.Diagnostics;

public static class YtDpiReconstructionEngineV1
{
    const int STD_OUTPUT_HANDLE = -11;
    const uint ENABLE_VIRTUAL_TERMINAL_PROCESSING = 0x0004;

    [DllImport("kernel32.dll", SetLastError=true)]
    static extern IntPtr GetStdHandle(int nStdHandle);

    [DllImport("kernel32.dll", SetLastError=true)]
    static extern bool GetConsoleMode(IntPtr h, out uint mode);

    [DllImport("kernel32.dll", SetLastError=true)]
    static extern bool SetConsoleMode(IntPtr h, uint mode);

    static readonly Random R = new Random();

    static System.Collections.Generic.HashSet<string> Layers =
        new System.Collections.Generic.HashSet<string>(StringComparer.OrdinalIgnoreCase);

    static bool Has(string name) { return Layers.Contains(name); }

    static char[,] C;
    static byte[,] K;

    static int W,H;
    static int cx,cy;
    static double t;

    // Переиспользуемые массивы геометрии.
    static readonly double[,] GeometryVertices = new double[8,3];
    static readonly int[,] GeometryProjected = new int[8,2];
	
	// Network Mesh: переиспользуемые координаты узлов и состояние соединений.
	static readonly int[,] NetworkEdges = {
		{0,1},{1,2},{2,3},{3,4},
		{5,6},{6,7},{7,8},
		{9,10},{10,11},{11,12},{12,13},
		{0,5},{5,9},
		{1,6},{6,10},
		{2,7},{7,11},
		{3,8},{8,12},
		{4,8},{8,13}
	};

	static readonly double[,] NetworkNodeLayout = {
		{.07,.17},{.28,.12},{.50,.19},{.72,.12},{.93,.17},
		{.09,.48},{.29,.43},{.71,.43},{.91,.48},
		{.07,.81},{.28,.86},{.50,.78},{.72,.86},{.93,.81}
	};

	static readonly int[] NetworkNodeX = new int[14];
	static readonly int[] NetworkNodeY = new int[14];
	static readonly bool[] NetworkLinkActive = new bool[21];

	static int NetworkWidth = -1;
	static int NetworkHeight = -1;
	static int NetworkNextUpdate;
	static bool NetworkInitialized;

    static readonly int[,] CubeEdges = {
        {0,1},{0,2},{0,4},{1,3},{1,5},{2,3},
        {2,6},{3,7},{4,5},{4,6},{5,7},{6,7}
    };

    // Общий буфер кодирования кадров.
    static readonly StringBuilder FrameBuffer = new StringBuilder();

    // Статические строки для часто используемых символов.
    static readonly string DataStreamSymbols = "01ABCDEF";
    static readonly string DataFieldSymbols = ".:+'`";
    static readonly string GlitchSymbols = "01ABCDEF#%";
    static readonly string ConvergenceSymbols = ".:+*x01ABC";
    static readonly string ConvergenceFinalSymbols = "+*#@";

    // Exact six-row YT-DPI mark copied from Get-UiHeaderLayout in the main project.
    static readonly string[] LogoRows = {
        " ██╗   ██╗████████╗    ██████╗ ██████╗ ██╗  ██████╗    ██████╗",
        " ╚██╗ ██╔╝╚══██╔══╝    ██╔══██╗██╔══██╗██║  ╚════██╗   ╚════██╗",
        "  ╚████╔╝    ██║ █████╗██║  ██║██████╔╝██║   █████╔╝    █████╔╝",
        "   ╚██╔╝     ██║ ╚════╝██║  ██║██╔═══╝ ██║   ╚═══██╗    ╚═══██╗",
        "    ██║      ██║       ██████║ ██║     ██║  ██████╔╝██╗██████╔╝",
        "    ╚═╝      ╚═╝       ╚═════╝ ╚═╝     ╚═╝  ╚═════╝ ╚═╝╚═════╝"
    };

    // Ширина логотипа определяется один раз при загрузке класса.
    static readonly int LogoWidth = GetLogoWidth();

    static int GetLogoWidth()
    {
        int width = 0;

        for (int i = 0; i < LogoRows.Length; i++)
            if (LogoRows[i].Length > width)
                width = LogoRows[i].Length;

        return width;
    }

    private static Thread BootThread;
    private static Exception BootError;

    public static void StartAsync(int seconds, int fps, int detail, string[] layers)
    {
        if (BootThread != null && BootThread.IsAlive)
            throw new InvalidOperationException("Сцена уже выполняется.");

        BootError = null;

        BootThread = new Thread(delegate()
        {
            try { Run(seconds, fps, detail, layers); }
            catch (Exception ex) { BootError = ex; }
        });

        BootThread.IsBackground = true;
        BootThread.Name = "YT-DPI Digital Reconstruction";
        BootThread.Start();
    }

    public static void WaitForCompletion()
    {
        Thread thread = BootThread;

        if (thread != null)
            thread.Join();

        if (BootError != null)
            throw new InvalidOperationException(
                "Ошибка визуальной сцены: " + BootError.Message,
                BootError
            );
    }

    public static void Run(int seconds, int fps, int detail, string[] layers)
    {
        Layers = new System.Collections.Generic.HashSet<string>(
            layers ?? new string[0],
            StringComparer.OrdinalIgnoreCase
        );

        IntPtr h = GetStdHandle(STD_OUTPUT_HANDLE);
        uint mode;

        bool vt = GetConsoleMode(h, out mode) &&
                  SetConsoleMode(h, mode | ENABLE_VIRTUAL_TERMINAL_PROCESSING);

        if (!vt)
            throw new InvalidOperationException(
                "Консоль Windows не поддерживает отрисовку с помощью VT-последовательностей. Используйте Windows Terminal или актуальную консоль Windows 10/11."
            );

        seconds = Math.Max(1, seconds);
        fps = Math.Max(1, Math.Min(120, fps));

        int oldW = Console.WindowWidth;
        int oldH = Console.WindowHeight;
        bool oldCursor = Console.CursorVisible;

        try
        {
            Console.CursorVisible = false;
            Console.OutputEncoding = Encoding.UTF8;
            Console.Write("\u001b[?25l\u001b[2J\u001b[H");

            int frames = (int)Math.Max(
                1L,
				//Быстрее в 5 раз быстрее
                Math.Min(100000L, ((long)seconds * fps) / 5L)
            );

            long targetFrameTicks = Math.Max(1L, Stopwatch.Frequency / fps);

            for (int f = 0; f <= frames; f++)
            {
                // Resize: ждём стабилизации окна.
                int currentW = Console.WindowWidth;
                int currentH = Console.WindowHeight;

                if (currentW != oldW || currentH != oldH)
                {
                    int stableW = currentW;
                    int stableH = currentH;
                    int stableSamples = 0;
                    int waitAttempts = 0;

                    while (stableSamples < 3 && waitAttempts < 40)
                    {
                        Thread.Sleep(80);
                        waitAttempts++;

                        int measuredW = Console.WindowWidth;
                        int measuredH = Console.WindowHeight;

                        if (measuredW == stableW && measuredH == stableH)
                        {
                            stableSamples++;
                        }
                        else
                        {
                            stableW = measuredW;
                            stableH = measuredH;
                            stableSamples = 0;
                        }
                    }

                    oldW = stableW;
                    oldH = stableH;

                    Console.Write("\u001b[0m\u001b[2J\u001b[H");
                }

                int newW = Math.Max(40, oldW - 1);
                int newH = Math.Max(16, oldH);

                if (newW != W || newH != H || C == null || K == null)
                {
                    W = newW;
                    H = newH;

                    C = new char[H, W];
                    K = new byte[H, W];
                }

                Array.Clear(K, 0, K.Length);

                for (int y = 0; y < H; y++)
                {
                    for (int x = 0; x < W; x++)
                        C[y, x] = ' ';
                }

                long frameStart = Stopwatch.GetTimestamp();

                t = (double)f / frames;
                cx = W / 2;
                cy = H / 2;

                if (Has("DataField") || Has("PerspectiveGrid"))
                    DrawBackground(f, detail);

				if (Has("NetworkTopology"))
					DrawNetworkTopology(f);

                if (Has("WireCube3D") || Has("Orbitals3D"))
                    DrawGeometry(f, detail);

                if (Has("ConvergingParticles"))
                    DrawConvergence(f, detail);

                if (Has("YTDPILogo"))
                    DrawLogo(f);

                if (Has("TelemetryHUD"))
                    DrawHud(f);

                string frame = Encode();
                Console.Write(frame);

                long elapsedTicks = Stopwatch.GetTimestamp() - frameStart;
                long remainingTicks = targetFrameTicks - elapsedTicks;

                if (remainingTicks > 0)
                {
                    int delay = (int)(remainingTicks * 1000L / Stopwatch.Frequency);

                    if (delay > 0)
                        Thread.Sleep(delay);
                }
            }

            Thread.Sleep(1800);
        }
        finally
        {
            try
            {
                Console.Write("\u001b[0m\u001b[?25h\u001b[H");
                Console.CursorVisible = oldCursor;
            }
            catch { }
        }
    }

    static void Put(int x,int y,char ch,byte color)
    {
        if(x<0||y<0||x>=W||y>=H) return;

        C[y,x]=ch;

        if(color>K[y,x])
            K[y,x]=color;
    }

    static void Text(int x,int y,string s,byte color)
    {
        for(int i=0;i<s.Length;i++)
            Put(x+i,y,s[i],color);
    }

    static void Line(int x0,int y0,int x1,int y1,char ch,byte color)
    {
        int dx=Math.Abs(x1-x0);
        int sx=x0<x1?1:-1;
        int dy=-Math.Abs(y1-y0);
        int sy=y0<y1?1:-1;
        int err=dx+dy;

        while(true)
        {
            Put(x0,y0,ch,color);

            if(x0==x1&&y0==y1)
                break;

            int e=2*err;

            if(e>=dy){err+=dy;x0+=sx;}
            if(e<=dx){err+=dx;y0+=sy;}
        }
    }

    static void DrawBackground(int f,int detail)
    {
        // Deep field: drifting hexadecimal dust, star points and a breathing grid.
        if(Has("DataField"))
        {
            int dataFieldCount = W*H/(detail==1?34:detail==2?22:15);

            for(int i=0;i<dataFieldCount;i++)
            {
                int x=R.Next(W);
                int y=R.Next(H);
                char c=DataFieldSymbols[R.Next(5)];

                Put(x,y,c,(byte)(R.Next(4)==0?1:0));
            }
        }

        double pulse=.5+.5*Math.Sin(t*Math.PI*8);
        int horizon=cy+(int)(Math.Sin(t*6)*2);

        for(int x=2;x<W-2;x+=4)
            Put(x,horizon,'.',(byte)(pulse>.7?1:0));

        // Perspective floor grid expands toward viewer.
        if(Has("PerspectiveGrid") && t>.12)
        {
            int startY=cy+3;

            for(int y=startY;y<H-2;y+=Math.Max(2,(y-startY)/4+2))
                Line(2,y,W-3,y,'-',(byte)(y%3==0?1:0));

            int diagonalStep=Math.Max(4,W/18);

            for(int x=-W;x<W*2;x+=diagonalStep)
                Line(cx+(x-cx)/5,startY,x,H-2,'/',0);
        }

        // Vertical data streams, gently falling into the assembly core.
        int streams=Has("DataField") ? Math.Max(8,W/17) : 0;

        for(int s=0;s<streams;s++)
        {
            int sx=(s*97+f*(1+s%3))%W;
            int sy=(f*2+s*13)%(H+12)-12;

            for(int j=0;j<7;j++)
            {
                int yy=sy-j;

                if(yy>=0&&yy<H)
                    Put(sx,yy,DataStreamSymbols[(s+j+f)%8],(byte)(j==0?2:0));
            }
        }
    }


	static void DrawNetworkTopology(int f)
	{
		// Перестраиваем координаты только при изменении размеров окна.
		if (!NetworkInitialized || NetworkWidth != W || NetworkHeight != H)
		{
			NetworkWidth = W;
			NetworkHeight = H;

			for (int i = 0; i < 14; i++)
			{
				NetworkNodeX[i] = (int)(NetworkNodeLayout[i,0] * (W - 1));
				NetworkNodeY[i] = (int)(NetworkNodeLayout[i,1] * (H - 1));
			}

			for (int i = 0; i < NetworkLinkActive.Length; i++)
				NetworkLinkActive[i] = R.NextDouble() > .18;

			NetworkNextUpdate = f + 12;
			NetworkInitialized = true;
		}

		// Периодически меняем состояние каналов.
		if (f >= NetworkNextUpdate)
		{
			for (int i = 0; i < NetworkLinkActive.Length; i++)
			{
				// Часть соединений сохраняется, часть обрывается или восстанавливается.
				if (R.NextDouble() < .24)
					NetworkLinkActive[i] = !NetworkLinkActive[i];
			}

			NetworkNextUpdate = f + 12;
		}

		// Отрисовка каналов и движущихся по ним пакетов.
		for (int i = 0; i < NetworkLinkActive.Length; i++)
		{
			int ax = NetworkNodeX[NetworkEdges[i,0]];
			int ay = NetworkNodeY[NetworkEdges[i,0]];
			int bx = NetworkNodeX[NetworkEdges[i,1]];
			int by = NetworkNodeY[NetworkEdges[i,1]];

			int mx = (ax + bx) / 2;
			int my = (ay + by) / 2;

			if (NetworkLinkActive[i])
			{
				int dx = Math.Abs(bx - ax);
				int dy = Math.Abs(by - ay);

				char lineChar;

				if (dy < dx / 3)
					lineChar = '-';
				else if (dx < dy / 3)
					lineChar = '|';
				else
					lineChar = ((bx - ax) * (by - ay) >= 0) ? '\\' : '/';

				Line(ax, ay, bx, by, lineChar, 0);

				// Пакет движется от одного узла к другому.
				int packetPhase = (f + i * 7) % 36;
				double progress = packetPhase / 35.0;

				int px = ax + (int)((bx - ax) * progress);
				int py = ay + (int)((by - ay) * progress);

				char packet = packetPhase < 18 ? '>' : '.';
				Put(px, py, packet, 1);
			}
			else
			{
				// Маркер разрыва канала.
				if ((f / 3 + i) % 3 != 0)
					Put(mx, my, 'x', 2);
			}
		}

		// Узлы рисуются поверх линий.
		for (int i = 0; i < 14; i++)
		{
			int x = NetworkNodeX[i];
			int y = NetworkNodeY[i];

			bool pulse = ((f / 4 + i * 3) % 7) < 2;

			Put(x, y, pulse ? 'O' : 'o', (byte)(pulse ? 2 : 1));
		}
	}

    static void DrawGeometry(int f,int detail)
    {
        // Тригонометрические значения постоянны для всех восьми вершин.
        double a=t*Math.PI*2.4;
        double b=t*Math.PI*1.6;

        double cosA=Math.Cos(a);
        double sinA=Math.Sin(a);
        double cosB=Math.Cos(b);
        double sinB=Math.Sin(b);

        double[,] v=GeometryVertices;
        int n=0;

        for(int x=-1;x<=1;x+=2)
            for(int y=-1;y<=1;y+=2)
                for(int z=-1;z<=1;z+=2)
                {
                    double xx=x*cosA-z*sinA;
                    double zz=x*sinA+z*cosA;

                    double yy=y*cosB-zz*sinB;
                    double z2=y*sinB+zz*cosB;

                    v[n,0]=xx;
                    v[n,1]=yy;
                    v[n,2]=z2;
                    n++;
                }

        int scale=Math.Min(W/5,H/3);
        int[,] p=GeometryProjected;

        for(int i=0;i<8;i++)
        {
            double z=v[i,2]+3.8;

            p[i,0]=cx+(int)(v[i,0]*scale/z);
            p[i,1]=cy+(int)(v[i,1]*scale*.62/z);
        }

        if(Has("WireCube3D"))
        {
            for(int i=0;i<12;i++)
            {
                Line(
                    p[CubeEdges[i,0],0],
                    p[CubeEdges[i,0],1],
                    p[CubeEdges[i,1],0],
                    p[CubeEdges[i,1],1],
                    i%3==0?'/':'.',
                    (byte)(t>.2&&t<.83?1:0)
                );
            }
        }

        // Orbital ellipses and radial ticks.
        double phase=t*12;

        if(Has("Orbitals3D"))
        {
            for(int ring=0;ring<3;ring++)
            {
                int rx=(int)(W/5*1.2)+ring*3;
				int ry=(int)(H/7*1.2)+ring;
                double direction=ring%2==0?1:-1;
                double ringPhase=phase*direction;

                for(int q=0;q<180;q++)
                {
                    double ang=q*Math.PI/90+ringPhase;
                    int x=cx+(int)(Math.Cos(ang)*rx);
                    int y=cy+(int)(Math.Sin(ang)*ry);

                    if((q+f+ring*17)%7<2)
                        Put(x,y,ring==1?'*':'.',(byte)(ring==1?2:1));
                }
            }

            for(int q=0;q<48;q++)
            {
                double ang=q*Math.PI/24+phase;
                int x=cx+(int)(Math.Cos(ang)*(W/5+7));
                int y=cy+(int)(Math.Sin(ang)*(H/7+4));

                Put(x,y,q%4==0?'+':'.',1);
            }
        }
    }

    static void DrawConvergence(int f,int detail)
    {
        // Thousands of short-lived trajectories converge from the screen edges to the logo.
        double amount=Math.Max(0,Math.Min(1,(t-.08)/.60));
        int count=(int)(W*H*(detail==1?.035:detail==2?.055:.08));

        double screenDiagonal=Math.Sqrt(W*W+H*H);

        // Общие для всех частиц значения.
        double inverseAmount=1-amount;
        double wigglePhase=t*32;
        bool finalParticles=amount>.72;
        bool secondaryParticles=amount>.3;
        byte particleColor=(byte)(amount>.5?2:1);

        for(int i=0;i<count;i++)
        {
            double seed=i*12.9898;
            double ang=(seed%6283)/1000.0;

            // Синус и косинус угла вычисляются один раз на частицу.
            double cosAng=Math.Cos(ang);
            double sinAng=Math.Sin(ang);

            double dist=screenDiagonal*(.18+.82*((i*37%101)/100.0));

            double startX=cx+cosAng*dist;
            double startY=cy+sinAng*dist*.55;

            double x=startX+(cx-startX)*amount;
            double y=startY+(cy-startY)*amount;

            double wiggle=inverseAmount*Math.Sin(wigglePhase+i)*3;

            // Перпендикулярное направление движения.
            double perpendicular=ang+1.57;
            double cosPerpendicular=Math.Cos(perpendicular);
            double sinPerpendicular=Math.Sin(perpendicular);

            x+=cosPerpendicular*wiggle;
            y+=sinPerpendicular*wiggle;

            char ch=finalParticles
                ? ConvergenceFinalSymbols[i%4]
                : ConvergenceSymbols[(i+f)%9];

            Put((int)x,(int)y,ch,particleColor);

            if(secondaryParticles && i%5==0)
                Put((int)x-1,(int)y,'.',1);
        }

        // A broad energy pulse radiates outward near completion.
        if(t>.66&&t<.96)
        {
            double r=(t-.66)/.30*Math.Max(W,H);

            for(int q=0;q<240;q++)
            {
                double a=q*Math.PI/120;

                Put(
                    cx+(int)(Math.Cos(a)*r),
                    cy+(int)(Math.Sin(a)*r*.48),
                    'o',
                    2
                );
            }
        }
    }

    static void DrawLogo(int f)
    {
        // Ширина логотипа заранее рассчитана при загрузке класса.
        string[] rows=LogoRows;
        int logoW=LogoWidth;

        int x0=(W-logoW)/2;
        int y0=cy-3;

        double reveal=Math.Max(0,Math.Min(1,(t-.24)/.48));
        bool glitchEnabled=t<.78;
        double glitchProbability=(1-reveal)*.20;

        for(int y=0;y<rows.Length;y++)
        {
            for(int x=0;x<rows[y].Length;x++)
            {
                char ch=rows[y][x];

                if(ch==' ')
                    continue;

                double local=reveal*rows[y].Length-x;

                if(local<=0)
                    continue;

                byte color=(byte)(local<3?2:3);

                if(glitchEnabled && R.NextDouble()<glitchProbability)
                {
                    ch=GlitchSymbols[R.Next(10)];
                    color=2;
                }

                Put(x0+x,y0+y,ch,color);
            }
        }

        // Сканирующий луч проходит по исходной шестистрочной области логотипа.
        if(t>.42&&t<.91)
        {
            int beam=x0+(int)(((t-.42)/.49)*logoW);

            for(int y=y0-1;y<y0+rows.Length+1;y++)
                Put(beam,y,'|',3);
        }

        if(t>.84)
        {
            string sub="СЕТЬ  /  ТРАФИК  /  АНАЛИЗ";
            Text((W-sub.Length)/2,y0+rows.Length+2,sub,2);
        }
    }

    static void DrawHud(int f)
    {
        byte col=(byte)(t>.9?2:1);

        string tr="t.me/YT_DPI";
        Text(Math.Max(2,W-tr.Length-4),1,tr,1);

        Line(2,2,W-3,2,'-',0);
        Line(2,H-3,W-3,H-3,'-',0);

        Put(2,2,'+',2);
        Put(W-3,2,'+',2);
        Put(2,H-3,'+',2);
        Put(W-3,H-3,'+',2);

        string status;

        if      (t<.125) status="01 / КОМПИЛЯЦИЯ ГРАФИЧЕСКОГО ЯДРА";
        else if (t<.250) status="02 / ИНИЦИАЛИЗАЦИЯ YT-DPI";
        else if (t<.375) status="03 / ЗАГРУЗКА КОНФИГУРАЦИИ";
        else if (t<.500) status="04 / ПОДГОТОВКА СПИСКА ЦЕЛЕЙ";
        else if (t<.625) status="05 / ПОДГОТОВКА DNS И TLS-ДИАГНОСТИКИ";
        else if (t<.750) status="06 / АНАЛИЗ СЕТЕВОГО ОКРУЖЕНИЯ";
        else if (t<.875) status="07 / СИНХРОНИЗАЦИЯ МОДУЛЕЙ";
        else             status="08 / ЗАПУСК ДИАГНОСТИЧЕСКОГО ЯДРА";

        Text(4,H-2,status,2);

        string pct=((int)(t*100)).ToString("000")+"%";
        Text(W-pct.Length-4,H-2,pct,2);

        int barW=Math.Min(22,W/5);
        int bx=(W-barW)/2;
        int by=H-2;
        int filled=(int)(barW*t);

        for(int i=0;i<barW;i++)
            Put(
                bx+i,
                by,
                i<filled?'#':'.',
                (byte)(i<filled?2:0)
            );

        if(t>.94)
        {
            string ready="[ ЗАГРУЗКА ЗАВЕРШЕНА ]";
            Text((W-ready.Length)/2,H-5,ready,3);
        }
    }

    static string Encode()
    {
        StringBuilder sb=FrameBuffer;

        sb.Length=0;

        int requiredCapacity=W*H*2+32;

        if(sb.Capacity<requiredCapacity)
            sb.EnsureCapacity(requiredCapacity);

        sb.Append("\u001b[H");

        byte active=255;

        for(int y=0;y<H;y++)
        {
            for(int x=0;x<W;x++)
            {
                byte c=K[y,x];

                if(c!=active)
                {
                    active=c;
                    sb.Append(Color(c));
                }

                sb.Append(C[y,x]);
            }

            if(y<H-1)
                sb.Append("\r\n");
        }

        sb.Append("\u001b[0m");

        return sb.ToString();
    }

    static string Color(byte c)
    {
        switch(c)
        {
            case 1:return "\u001b[38;5;22m";
            case 2:return "\u001b[38;5;46m";
            case 3:return "\u001b[1;38;5;82m";
            case 4:return "\u001b[38;5;250m";
            default:return "\u001b[38;5;234m";
        }
    }
}
'@

function Get-DAESceneConfig {
    $scene = $script:DAEDefaultScene
    $customPath = $script:DAESceneScript
    if (-not $customPath) {
        $envScene = [Environment]::GetEnvironmentVariable('YT_DPI_SCENE')
        if ($envScene) { $customPath = $envScene }
    }
    if (-not $customPath) {
        $candidate = Join-Path (Split-Path -Parent $script:OriginalFilePath) 'YT-DPI-Digital-Reconstruction-Scene.psd1'
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { $customPath = $candidate }
    }

    if ($customPath) {
        if (-not (Test-Path -LiteralPath $customPath -PathType Leaf)) {
            throw "Не найдена пользовательская PSD1-сцена: $customPath"
        }
        $scene = Import-PowerShellDataFile -LiteralPath $customPath -ErrorAction Stop
    }

    $allowed = @('DataField','NetworkTopology','PerspectiveGrid','WireCube3D','Orbitals3D','ConvergingParticles','YTDPILogo','TelemetryHUD')
    if (-not $scene.Layers -or @($scene.Layers).Count -eq 0) {
        throw 'В конфигурации сцены должен быть указан непустой массив Layers.'
    }
    foreach ($layer in $scene.Layers) {
        if ($layer -notin $allowed) {
            throw "Неизвестный слой сцены '$layer'. Допустимые значения: $($allowed -join ', ')"
        }
    }

    $duration = if ($null -ne $scene.DurationSeconds) { [int]$scene.DurationSeconds } else { 20 }
    $fps = if ($null -ne $scene.FramesPerSecond) { [int]$scene.FramesPerSecond } else { 24 }
    $detail = if ($null -ne $scene.Detail) { [int]$scene.Detail } else { 3 }
    if ($duration -lt 6 -or $duration -gt 30) { throw 'DurationSeconds должен быть в диапазоне 6..30.' }
    if ($fps -lt 12 -or $fps -gt 40) { throw 'FramesPerSecond должен быть в диапазоне 12..40.' }
    if ($detail -lt 1 -or $detail -gt 3) { throw 'Detail должен быть в диапазоне 1..3.' }

    $sourceName = if ($customPath) { $customPath } else { 'Встроенная сцена' }
    return @{
        DurationSeconds = $duration
        FramesPerSecond = $fps
        Detail = $detail
        Layers = [string[]]$scene.Layers
        Source = $sourceName
    }
}

function Start-DAEBootSequence {
    try {
        if (-not [Environment]::UserInteractive -or [Console]::IsOutputRedirected) {
            Write-DebugLog 'Интерактивная консоль недоступна: Boot Sequence пропущен.' 'INFO'
            return $false
        }

        $scene = Get-DAESceneConfig
        if (-not ('YtDpiReconstructionEngineV1' -as [type])) {
            Add-Type -TypeDefinition $script:DAEngineSource -Language CSharp -ErrorAction Stop
        }

        # C#-компиляция движка завершена. Сам рендер теперь идёт в отдельном потоке,
        # пока основной поток выполняет Initialize-AppState.
        [YtDpiReconstructionEngineV1]::StartAsync(
            [int]$scene.DurationSeconds,
            [int]$scene.FramesPerSecond,
            [int]$scene.Detail,
            [string[]]$scene.Layers
        )
        $script:DAEBootRunning = $true
        Write-DebugLog ("DAE Boot Sequence запущен. Сцена: {0}" -f $scene.Source) 'INFO'
        return $true
    }
    catch {
        $script:DAEBootRunning = $false
        Write-DebugLog ("DAE Boot Sequence недоступен, продолжение без анимации: {0}" -f $_.Exception.Message) 'DEBUG'
        try { [Console]::Write(([char]27).ToString() + '[0m' + ([char]27).ToString() + '[?25h') } catch {}
        return $false
    }
}

function Wait-DAEBootSequence {
    if (-not $script:DAEBootRunning) { return }
    try {
        [YtDpiReconstructionEngineV1]::WaitForCompletion()
        Write-DebugLog 'DAE Boot Sequence завершён.' 'INFO'
    }
    catch {
        Write-DebugLog ("Ошибка DAE Boot Sequence: {0}" -f $_.Exception.Message) 'WARN'
        try { [Console]::Write(([char]27).ToString() + '[0m' + ([char]27).ToString() + '[?25h') } catch {}
    }
    finally {
        $script:DAEBootRunning = $false
    }
}
#endregion Dynamic ASCII Engine

# BOOT: C#-поток владеет консолью и непрерывно рисует стартовую сцену.
# Основной PowerShell-поток параллельно загружает настройки, цели и сетевой контекст.
# Передача консоли главному интерфейсу выполняется только после завершения сцены.

if (-not $script:BatchMode) {
    $null = Start-DAEBootSequence
}

# Пока DAE рисует стартовую сцену в отдельном C#-потоке, основной поток
# параллельно загружает конфигурацию, цели и сетевой контекст. Случайный
# pipeline-вывод инициализаторов не должен вклиниваться в кадры анимации.
Initialize-AppState | Out-Null

if (-not $script:BatchMode) {
    Wait-DAEBootSequence

    # Только после завершения сцены передаём консоль главному интерфейсу.
    try { [Console]::Clear() } catch {}
    Show-MainInterface $script:NetInfo $script:Targets $null $false
    Draw-StatusBar

    if ($script:BootNeedsNetRefresh) {
        Start-BackgroundNetInfoUpdate
    }

    Draw-StatusBar
    Write-DebugLog "--- СИСТЕМА ГОТОВА ---" "INFO"
    Start-MainLoop
}
