
Set-StrictMode -Version Latest
$ErrorActionPreference = "SilentlyContinue"

# --------------------------------------------------------------------------------------------------
# BOOT
# --------------------------------------------------------------------------------------------------
function Test-IsAdmin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $p = [Security.Principal.WindowsPrincipal]::new($id)
        return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

if (-not (Test-IsAdmin)) {
    Write-Host "Este script precisa ser executado como Administrador." -ForegroundColor Red
    exit 1
}

try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

# --------------------------------------------------------------------------------------------------
# GLOBAL STATE
# --------------------------------------------------------------------------------------------------
$global:AppState = @{
    Name = "Summum Opus v5.1"
    RunId = (Get-Date -Format "yyyyMMdd_HHmmss")
    Root = Join-Path $env:SystemDrive "Temp\SummumOpus"
    LogDir = ""
    ExportDir = ""
    BackupDir = ""
    ConfigDir = ""
    LogFile = ""
    ContinueRunning = $true
    BaselineBefore = $null
    BaselineAfter = $null
    LastScore = 0
    DeviceProfile = "Desktop"
    SampleHistory = @()
    RebootRecommended = $false
    RollbackActions = @()
    OSInfo = $null
}

$global:AppState.LogDir = Join-Path $global:AppState.Root "Logs"
$global:AppState.ExportDir = Join-Path $global:AppState.Root "Exports"
$global:AppState.BackupDir = Join-Path $global:AppState.Root "Backups"
$global:AppState.ConfigDir = Join-Path $global:AppState.Root "Config"
$global:AppState.LogFile = Join-Path $global:AppState.LogDir ("run_" + $global:AppState.RunId + ".log")

foreach ($dir in @(
    $global:AppState.Root,
    $global:AppState.LogDir,
    $global:AppState.ExportDir,
    $global:AppState.BackupDir,
    $global:AppState.ConfigDir
)) {
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
}

$global:Config = [ordered]@{
    ProfileDesktop                  = $true
    ProfileNotebook                 = $false
    AuditOnly                       = $false

    HighPerformancePlan             = $true
    DisableHibernate                = $true
    TuneVisualEffects               = $true

    ClearUserTemp                   = $true
    ClearWindowsTemp                = $true
    ClearUpdateCache                = $true
    ClearDeliveryCache              = $true
    RunDiskCleanup                  = $true
    RunComponentCleanup             = $true

    RunDISMRestoreHealth            = $true
    RunSFC                          = $true

    TuneNetworkSafe                 = $true
    FlushDNS                        = $true
    ResetWinsock                    = $false
    ResetIPStack                    = $false

    DisableWindowsSearch            = $false
    DisableSysMain                  = $false

    UpdateDefenderSignatures        = $true
    RunDefenderQuickScan            = $true
    EnableFirewallProfiles          = $true
    EnableDefenderPUA               = $true
    EnableDefenderCloud             = $true
    EnableBlockAtFirstSeen          = $true
    EnableIOAV                      = $true
    EnableArchiveScan               = $true
    EnableEmailScan                 = $true
    EnableNetworkProtection         = $true
    EnableControlledFolderAccess    = $false

    AuditSecureBoot                 = $true
    AuditTPM                        = $true
    ExportReportsAutomatically      = $true

    SampleIntervalSeconds           = 2
    SampleWindowSize                = 20
}

$global:WhitelistPath = Join-Path $global:AppState.ConfigDir "whitelist.json"
$global:RollbackPath  = Join-Path $global:AppState.BackupDir ("rollback_" + $global:AppState.RunId + ".json")
$global:SummaryPath   = Join-Path $global:AppState.ExportDir ("summary_" + $global:AppState.RunId + ".txt")
$global:HtmlPath      = Join-Path $global:AppState.ExportDir ("report_" + $global:AppState.RunId + ".html")
$global:BeforeJson    = Join-Path $global:AppState.ExportDir ("baseline_before_" + $global:AppState.RunId + ".json")
$global:AfterJson     = Join-Path $global:AppState.ExportDir ("baseline_after_" + $global:AppState.RunId + ".json")
$global:ProcCsv       = Join-Path $global:AppState.ExportDir ("processes_" + $global:AppState.RunId + ".csv")
$global:EventCsv      = Join-Path $global:AppState.ExportDir ("events_" + $global:AppState.RunId + ".csv")
$global:StartupCsv    = Join-Path $global:AppState.ExportDir ("startup_" + $global:AppState.RunId + ".csv")
$global:ServicesCsv   = Join-Path $global:AppState.ExportDir ("services_" + $global:AppState.RunId + ".csv")
$global:TasksCsv      = Join-Path $global:AppState.ExportDir ("tasks_" + $global:AppState.RunId + ".csv")
$global:CompareCsv    = Join-Path $global:AppState.ExportDir ("compare_" + $global:AppState.RunId + ".csv")
$global:SamplesCsv    = Join-Path $global:AppState.ExportDir ("samples_" + $global:AppState.RunId + ".csv")

if (-not (Test-Path $global:WhitelistPath)) {
    @{
        Processes = @("explorer", "dwm", "svchost", "SearchHost", "StartMenuExperienceHost")
        StartupItems = @()
        Services = @("WinDefend", "mpssvc")
        ScheduledTasks = @()
        Paths = @()
    } | ConvertTo-Json -Depth 6 | Set-Content -Path $global:WhitelistPath -Encoding UTF8
}

# --------------------------------------------------------------------------------------------------
# HELPERS
# --------------------------------------------------------------------------------------------------
function Write-Log {
    param(
        [string]$Message,
        [ValidateSet("INFO","OK","WARN","ERROR")] [string]$Level = "INFO"
    )
    $stamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line = "[$stamp] [$Level] $Message"
    Add-Content -Path $global:AppState.LogFile -Value $line -Encoding UTF8
}

function Pause-Console {
    Write-Host ""
    Read-Host "Pressione ENTER para continuar"
}

function Format-Bar {
    param(
        [double]$Value,
        [double]$Max = 100,
        [int]$Width = 24
    )
    if ($Max -le 0) { $Max = 100 }
    $pct = [math]::Max(0, [math]::Min(100, ($Value / $Max) * 100))
    $filled = [math]::Round(($pct / 100) * $Width)
    $empty = $Width - $filled
    "[" + ("█" * $filled) + ("·" * $empty) + "] " + ([math]::Round($pct,1)).ToString("0.0") + "%"
}

function Get-ColorByScore {
    param([double]$Score)
    if ($Score -ge 85) { return "Green" }
    elseif ($Score -ge 60) { return "Yellow" }
    else { return "Red" }
}

function Load-Whitelist {
    try { Get-Content -Path $global:WhitelistPath -Raw | ConvertFrom-Json } catch { $null }
}

function Save-RollbackPlan {
    try {
        $global:AppState.RollbackActions | ConvertTo-Json -Depth 8 | Set-Content -Path $global:RollbackPath -Encoding UTF8
    } catch {}
}

function Add-RollbackAction {
    param([string]$Type, [hashtable]$Data)
    $global:AppState.RollbackActions += [PSCustomObject]@{
        Type = $Type
        Data = $Data
    }
    Save-RollbackPlan
}

function Invoke-OrAudit {
    param([string]$Name, [scriptblock]$Action)
    if ($global:Config.AuditOnly) {
        Write-Host ("[AUDITORIA] " + $Name) -ForegroundColor Yellow
        Write-Log "Auditoria, ação não aplicada: $Name" "INFO"
        return $true
    }
    try {
        & $Action
        Write-Host ("[OK] " + $Name) -ForegroundColor Green
        Write-Log "Ação executada: $Name" "OK"
        return $true
    } catch {
        Write-Host ("[WARN] " + $Name) -ForegroundColor Yellow
        Write-Log "Falha em '$Name': $($_.Exception.Message)" "WARN"
        return $false
    }
}

# --------------------------------------------------------------------------------------------------
# WINDOWS DETECTION AND VERSION-AWARE PROFILE
# --------------------------------------------------------------------------------------------------
function Get-WindowsIdentity {
    $ci = $null
    $os = $null
    try { $ci = Get-ComputerInfo } catch {}
    try { $os = Get-CimInstance Win32_OperatingSystem } catch {}

    $product = $null
    $displayVersion = $null
    $version = $null
    $build = $null
    $caption = $null

    try { $product = $ci.WindowsProductName } catch {}
    try { $displayVersion = $ci.OSDisplayVersion } catch {}
    try { $version = $ci.OsVersion } catch {}
    try { $build = [int]$ci.OsBuildNumber } catch {}
    try { $caption = $os.Caption } catch {}
    if (-not $build) {
        try { $build = [int]$os.BuildNumber } catch {}
    }

    $family = "Unknown"
    if (($product -match 'Windows 11') -or ($caption -match 'Windows 11') -or ($build -ge 22000)) {
        $family = "Windows 11"
    } elseif (($product -match 'Windows 10') -or ($caption -match 'Windows 10') -or ($build -ge 10240 -and $build -lt 22000)) {
        $family = "Windows 10"
    }

    [PSCustomObject]@{
        Family = $family
        ProductName = $product
        Caption = $caption
        DisplayVersion = $displayVersion
        Version = $version
        BuildNumber = $build
    }
}

function Apply-WindowsAwareDefaults {
    $global:AppState.OSInfo = Get-WindowsIdentity

    # Base device profile
    if ($global:Config.ProfileNotebook) {
        $global:AppState.DeviceProfile = "Notebook"
    } else {
        $global:AppState.DeviceProfile = "Desktop"
    }

    switch ($global:AppState.OSInfo.Family) {
        "Windows 11" {
            # Windows 11 tends to carry more shell effects. Keep visual tuning active.
            $global:Config.TuneVisualEffects = $true
            # Search remains optional by default to avoid breaking UX.
            $global:Config.DisableWindowsSearch = $false
            # SysMain remains optional.
            $global:Config.DisableSysMain = $false
        }
        "Windows 10" {
            # Similar defaults, but keep them conservative and reversible.
            $global:Config.TuneVisualEffects = $true
            $global:Config.DisableWindowsSearch = $false
            $global:Config.DisableSysMain = $false
        }
        default {
            # Unknown Windows family, keep only broadly safe actions.
            $global:Config.TuneVisualEffects = $true
        }
    }

    # Device-aware power defaults
    if ($global:AppState.DeviceProfile -eq "Desktop") {
        $global:Config.HighPerformancePlan = $true
        $global:Config.DisableHibernate = $true
    } else {
        $global:Config.HighPerformancePlan = $false
        $global:Config.DisableHibernate = $false
    }
}

function Get-OSSpecificRecommendations {
    $r = @()
    switch ($global:AppState.OSInfo.Family) {
        "Windows 11" {
            $r += "Windows 11 detectado. O script prioriza redução de efeitos visuais e otimizações conservadoras do shell."
            $r += "Widgets, Chat e tweaks específicos de taskbar não são alterados automaticamente, pois variam por build e edição."
        }
        "Windows 10" {
            $r += "Windows 10 detectado. O script aplica a mesma base segura, com foco em limpeza, reparo, desempenho e segurança."
            $r += "Toggles específicos da interface não são forçados automaticamente para evitar divergência entre builds."
        }
        default {
            $r += "Versão do Windows não classificada com precisão. O script mantém somente ações amplamente seguras."
        }
    }
    $r
}

# --------------------------------------------------------------------------------------------------
# METRICS
# --------------------------------------------------------------------------------------------------
function Get-CPUPercent {
    try { [math]::Round((Get-Counter '\Processor(_Total)\% Processor Time').CounterSamples[0].CookedValue,1) } catch { 0 }
}

function Get-DiskBusyPercent {
    try { [math]::Round((Get-Counter '\PhysicalDisk(_Total)\% Disk Time').CounterSamples[0].CookedValue,1) } catch { 0 }
}

function Get-DiskQueue {
    try { [math]::Round((Get-Counter '\PhysicalDisk(_Total)\Avg. Disk Queue Length').CounterSamples[0].CookedValue,2) } catch { 0 }
}

function Get-NetworkMbps {
    try {
        $samples = Get-Counter '\Network Interface(*)\Bytes Total/sec'
        $sum = ($samples.CounterSamples | Measure-Object -Property CookedValue -Sum).Sum
        [math]::Round((($sum * 8) / 1MB),2)
    } catch { 0 }
}

function Get-MemorySnapshot {
    try {
        $os = Get-CimInstance Win32_OperatingSystem
        $totalGB = [math]::Round(($os.TotalVisibleMemorySize / 1MB),2)
        $freeGB = [math]::Round(($os.FreePhysicalMemory / 1MB),2)
        $usedGB = [math]::Round(($totalGB - $freeGB),2)
        $usedPct = if ($totalGB -gt 0) { [math]::Round(($usedGB / $totalGB) * 100,1) } else { 0 }
        [PSCustomObject]@{
            TotalGB = $totalGB
            FreeGB  = $freeGB
            UsedGB  = $usedGB
            UsedPct = $usedPct
        }
    } catch {
        [PSCustomObject]@{ TotalGB = 0; FreeGB = 0; UsedGB = 0; UsedPct = 0 }
    }
}

function Get-DriveSnapshot {
    try {
        Get-CimInstance Win32_LogicalDisk | Where-Object {
            $_.DriveType -eq 3 -and $_.Size -gt 0
        } | ForEach-Object {
            $total = [math]::Round(($_.Size / 1GB),2)
            $free  = [math]::Round(($_.FreeSpace / 1GB),2)
            $used  = [math]::Round((($_.Size - $_.FreeSpace) / 1GB),2)
            $usedPct = if ($_.Size -gt 0) { [math]::Round(((($_.Size - $_.FreeSpace) / $_.Size) * 100),1) } else { 0 }
            [PSCustomObject]@{
                Drive   = $_.DeviceID
                Volume  = $_.VolumeName
                TotalGB = $total
                FreeGB  = $free
                UsedGB  = $used
                UsedPct = $usedPct
            }
        }
    } catch {
        @()
    }
}

function Get-StorageScore {
    $drives = Get-DriveSnapshot
    if (-not $drives -or $drives.Count -eq 0) {
        return [PSCustomObject]@{
            OverallUsedPct = 0
            Drives = @()
        }
    }

    $weightedTotal = 0.0
    $weightedUsed = 0.0
    foreach ($d in $drives) {
        $weightedTotal += [double]$d.TotalGB
        $weightedUsed  += [double]$d.UsedGB
    }

    $overall = if ($weightedTotal -gt 0) { [math]::Round(($weightedUsed / $weightedTotal) * 100,1) } else { 0 }

    [PSCustomObject]@{
        OverallUsedPct = $overall
        Drives = $drives
    }
}

function Get-TemperatureIndicators {
    $temps = @()
    try {
        $zones = Get-CimInstance -Namespace root/wmi -ClassName MSAcpi_ThermalZoneTemperature
        foreach ($z in $zones) {
            if ($null -ne $z.CurrentTemperature -and [int]$z.CurrentTemperature -gt 0) {
                $c = [math]::Round(($z.CurrentTemperature / 10) - 273.15, 1)
                $f = [math]::Round((($c * 9) / 5) + 32, 1)
                $temps += [PSCustomObject]@{
                    Sensor = $z.InstanceName
                    Celsius = $c
                    Fahrenheit = $f
                }
            }
        }
    } catch {}

    if ($temps.Count -eq 0) {
        return [PSCustomObject]@{
            Available = $false
            Sensors = @()
            Summary = "N/A"
        }
    }

    $summary = ($temps | ForEach-Object {
        "{0}: {1}°C / {2}°F" -f $_.Sensor, $_.Celsius, $_.Fahrenheit
    }) -join " | "

    [PSCustomObject]@{
        Available = $true
        Sensors = $temps
        Summary = $summary
    }
}

function Get-TopProcessesDetailed {
    param([int]$Top = 15)
    $rows = @()
    try {
        foreach ($p in Get-Process) {
            $read = 0
            $write = 0
            try {
                $read = [double]$p.PSObject.Properties['ReadTransferCount'].Value
                $write = [double]$p.PSObject.Properties['WriteTransferCount'].Value
            } catch {}
            $path = $null
            try { $path = $p.Path } catch {}
            $rows += [PSCustomObject]@{
                PID        = $p.Id
                Processo   = $p.ProcessName
                CPU_s      = [math]::Round(($p.CPU),2)
                RAM_MB     = [math]::Round(($p.WorkingSet64 / 1MB),1)
                IORead_MB  = [math]::Round(($read / 1MB),2)
                IOWrite_MB = [math]::Round(($write / 1MB),2)
                IOTotal_MB = [math]::Round((($read + $write) / 1MB),2)
                Handles    = $p.Handles
                Threads    = $p.Threads.Count
                Path       = $path
            }
        }
    } catch {}
    $rows | Sort-Object IOTotal_MB -Descending | Select-Object -First $Top
}

function Get-RecentEventsAnalysis {
    param([int]$Hours = 48, [int]$MaxEvents = 150)
    $start = (Get-Date).AddHours(-1 * $Hours)
    $events = @()

    foreach ($q in @(
        @{ LogName = 'System'; Level = 1,2,3; StartTime = $start },
        @{ LogName = 'Application'; Level = 1,2,3; StartTime = $start }
    )) {
        try {
            $events += Get-WinEvent -FilterHashtable $q -MaxEvents $MaxEvents | ForEach-Object {
                $msg = ($_.Message -replace '\s+', ' ')
                if ($msg.Length -gt 240) { $msg = $msg.Substring(0,240) }
                [PSCustomObject]@{
                    TimeCreated = $_.TimeCreated
                    LogName     = $_.LogName
                    Id          = $_.Id
                    Level       = $_.LevelDisplayName
                    Provider    = $_.ProviderName
                    Message     = $msg
                }
            }
        } catch {}
    }

    try {
        $events += Get-WinEvent -FilterHashtable @{
            LogName = 'Microsoft-Windows-Windows Defender/Operational'
            StartTime = $start
        } -MaxEvents 80 | ForEach-Object {
            $msg = ($_.Message -replace '\s+', ' ')
            if ($msg.Length -gt 240) { $msg = $msg.Substring(0,240) }
            [PSCustomObject]@{
                TimeCreated = $_.TimeCreated
                LogName     = $_.LogName
                Id          = $_.Id
                Level       = $_.LevelDisplayName
                Provider    = $_.ProviderName
                Message     = $msg
            }
        }
    } catch {}

    $events | Sort-Object TimeCreated -Descending
}

function Get-DefenderStatusSafe {
    try { Get-MpComputerStatus } catch { $null }
}

function Get-FirewallProfilesSafe {
    try { Get-NetFirewallProfile | Select-Object Name, Enabled, DefaultInboundAction, DefaultOutboundAction } catch { @() }
}

function Get-SecureBootStateSafe {
    try { [bool](Confirm-SecureBootUEFI) } catch { $null }
}

function Get-TPMStateSafe {
    try {
        $t = Get-Tpm
        [PSCustomObject]@{
            TpmPresent   = $t.TpmPresent
            TpmReady     = $t.TpmReady
            TpmEnabled   = $t.TpmEnabled
            TpmActivated = $t.TpmActivated
        }
    } catch {
        [PSCustomObject]@{
            TpmPresent   = $null
            TpmReady     = $null
            TpmEnabled   = $null
            TpmActivated = $null
        }
    }
}

function Get-StartupEntries {
    $list = @()
    try {
        $list += Get-CimInstance Win32_StartupCommand | ForEach-Object {
            [PSCustomObject]@{
                Name        = $_.Name
                Command     = $_.Command
                Location    = $_.Location
                User        = $_.User
                Type        = if ($_.Location -match 'Startup') { 'StartupFolder' } else { 'RegistryOrOther' }
                Supported   = $true
            }
        }
    } catch {}
    $list | Sort-Object Name, Command -Unique
}

function Get-ThirdPartyServices {
    $wl = Load-Whitelist
    $items = @()
    try {
        foreach ($svc in Get-CimInstance Win32_Service) {
            $path = $svc.PathName
            $isMicrosoft = $false
            if ($path -match 'Microsoft' -or $path -match 'Windows\\System32') {
                $isMicrosoft = $true
            }
            if ($wl -and $wl.Services -contains $svc.Name) { continue }

            $items += [PSCustomObject]@{
                Name       = $svc.Name
                Display    = $svc.DisplayName
                State      = $svc.State
                StartMode  = $svc.StartMode
                PathName   = $path
                ThirdParty = (-not $isMicrosoft)
            }
        }
    } catch {}
    $items | Where-Object { $_.ThirdParty } | Sort-Object StartMode, Name
}

function Get-SuspiciousScheduledTasks {
    $wl = Load-Whitelist
    $items = @()
    try {
        foreach ($task in Get-ScheduledTask) {
            if ($wl -and $wl.ScheduledTasks -contains $task.TaskName) { continue }
            $author = $null
            try { $author = $task.Author } catch {}
            $suspicious = $false
            if ($task.TaskPath -notmatch '^\\Microsoft\\') { $suspicious = $true }
            if ($author -and $author -notmatch 'Microsoft') { $suspicious = $true }

            $items += [PSCustomObject]@{
                TaskName   = $task.TaskName
                TaskPath   = $task.TaskPath
                State      = $task.State
                Author     = $author
                Suspicious = $suspicious
            }
        }
    } catch {}
    $items | Sort-Object Suspicious -Descending, TaskPath, TaskName
}

function Get-Baseline {
    $cpu = Get-CPUPercent
    $mem = Get-MemorySnapshot
    $storage = Get-StorageScore
    $diskBusy = Get-DiskBusyPercent
    $diskQueue = Get-DiskQueue
    $net = Get-NetworkMbps
    $temp = Get-TemperatureIndicators
    $def = Get-DefenderStatusSafe
    $fw  = Get-FirewallProfilesSafe
    $sb  = Get-SecureBootStateSafe
    $tpm = Get-TPMStateSafe
    $events = Get-RecentEventsAnalysis -Hours 24 -MaxEvents 100
    $top = Get-TopProcessesDetailed -Top 15
    $startup = Get-StartupEntries
    $services = Get-ThirdPartyServices
    $tasks = Get-SuspiciousScheduledTasks

    [PSCustomObject]@{
        Timestamp = Get-Date
        OSFamily = $global:AppState.OSInfo.Family
        OSProductName = $global:AppState.OSInfo.ProductName
        OSDisplayVersion = $global:AppState.OSInfo.DisplayVersion
        OSBuildNumber = $global:AppState.OSInfo.BuildNumber
        CPUPercent = $cpu
        RAMUsedGB = $mem.UsedGB
        RAMTotalGB = $mem.TotalGB
        RAMUsedPct = $mem.UsedPct
        StorageOverallUsedPct = $storage.OverallUsedPct
        Drives = $storage.Drives
        DiskBusyPct = $diskBusy
        DiskQueue   = $diskQueue
        NetworkMbps = $net
        TemperatureSummary = $temp.Summary
        DefenderRealtimeEnabled = $(if ($def) { $def.RealTimeProtectionEnabled } else { $null })
        DefenderAntivirusEnabled = $(if ($def) { $def.AntivirusEnabled } else { $null })
        DefenderIoavEnabled = $(if ($def) { $def.IoavProtectionEnabled } else { $null })
        DefenderBehaviorEnabled = $(if ($def) { $def.BehaviorMonitorEnabled } else { $null })
        FirewallEnabledProfiles = $(if ($fw) { (($fw | Where-Object Enabled).Count) } else { 0 })
        SecureBootEnabled = $sb
        TpmPresent = $tpm.TpmPresent
        TpmReady = $tpm.TpmReady
        CriticalErrorEventCount24h = (($events | Where-Object { $_.Level -in @('Critical','Error') }).Count)
        StartupCount = $startup.Count
        ThirdPartyServiceCount = (($services | Measure-Object).Count)
        SuspiciousTaskCount = (($tasks | Where-Object Suspicious).Count)
        TopProcesses = $top
        RecentEvents = $events
        StartupEntries = $startup
        ThirdPartyServices = $services
        ScheduledTasks = $tasks
    }
}

# --------------------------------------------------------------------------------------------------
# SCORES
# --------------------------------------------------------------------------------------------------
function Get-OptimizationChecklist {
    $def = Get-DefenderStatusSafe
    $fw = Get-FirewallProfilesSafe
    $sb = Get-SecureBootStateSafe
    $tpm = Get-TPMStateSafe
    $storage = Get-StorageScore
    $events = Get-RecentEventsAnalysis -Hours 24 -MaxEvents 80
    $crit = ($events | Where-Object { $_.Level -in @('Critical','Error') }).Count
    $tcp = (netsh interface tcp show global | Out-String)

    $items = @()

    $items += [PSCustomObject]@{ Item='Plano de energia adequado'; Weight=6; Optimized=([bool]((powercfg /getactivescheme) -match 'SCHEME_MIN|High performance|Alto desempenho' -or $global:AppState.DeviceProfile -eq 'Notebook')); Hint='Melhora resposta ou preserva bateria conforme perfil.' }
    $items += [PSCustomObject]@{ Item='Hibernação alinhada ao perfil'; Weight=4; Optimized=([bool](($global:AppState.DeviceProfile -eq 'Desktop' -and -not (Test-Path "$env:SystemDrive\hiberfil.sys")) -or ($global:AppState.DeviceProfile -eq 'Notebook'))); Hint='Desktop ganha espaço, notebook mantém mobilidade.' }
    $items += [PSCustomObject]@{ Item='Efeitos visuais reduzidos'; Weight=4; Optimized=$(try { (Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects").VisualFXSetting -eq 2 } catch { $false }); Hint='Reduz animações e melhora fluidez.' }
    $items += [PSCustomObject]@{ Item='Espaço livre saudável'; Weight=7; Optimized=([bool]($storage.OverallUsedPct -le 80)); Hint='Muito armazenamento ocupado afeta o sistema.' }
    $items += [PSCustomObject]@{ Item='TCP RSS habilitado'; Weight=4; Optimized=([bool]($tcp -match 'Receive-Side Scaling State\s*:\s*enabled|Estado de Receive-Side Scaling\s*:\s*habilitado')); Hint='Melhor uso de CPU em rede.' }
    $items += [PSCustomObject]@{ Item='TCP autotuning normal'; Weight=4; Optimized=([bool]($tcp -match 'Auto-Tuning.*normal|Nível.*normal')); Hint='Ajuste seguro para rede.' }
    $items += [PSCustomObject]@{ Item='Firewall ativo'; Weight=8; Optimized=$(if ($fw) { (($fw | Where-Object Enabled).Count -ge 3) } else { $false }); Hint='Proteção de rede em todos os perfis.' }
    $items += [PSCustomObject]@{ Item='Defender antivírus ativo'; Weight=9; Optimized=$(if ($def) { [bool]$def.AntivirusEnabled } else { $false }); Hint='Motor antimalware residente.' }
    $items += [PSCustomObject]@{ Item='Defender proteção em tempo real'; Weight=9; Optimized=$(if ($def) { [bool]$def.RealTimeProtectionEnabled } else { $false }); Hint='Bloqueio em execução.' }
    $items += [PSCustomObject]@{ Item='Defender IOAV'; Weight=5; Optimized=$(if ($def) { [bool]$def.IoavProtectionEnabled } else { $false }); Hint='Varredura de arquivos baixados.' }
    $items += [PSCustomObject]@{ Item='Defender monitor comportamental'; Weight=5; Optimized=$(if ($def) { [bool]$def.BehaviorMonitorEnabled } else { $false }); Hint='Ajuda a detectar comportamento malicioso.' }
    $items += [PSCustomObject]@{ Item='Secure Boot ativo'; Weight=6; Optimized=$(if ($null -ne $sb) { [bool]$sb } else { $false }); Hint='Protege a cadeia de boot.' }
    $items += [PSCustomObject]@{ Item='TPM pronto'; Weight=4; Optimized=$(if ($null -ne $tpm.TpmReady) { [bool]$tpm.TpmReady } else { $false }); Hint='Base para segurança do Windows.' }
    $items += [PSCustomObject]@{ Item='Baixa taxa de erros críticos 24h'; Weight=7; Optimized=([bool]($crit -lt 15)); Hint='Muitos erros indicam instabilidade.' }

    $items
}

function Get-OptimizationScore {
    $items = Get-OptimizationChecklist
    $total = ($items | Measure-Object Weight -Sum).Sum
    $done = ($items | Where-Object Optimized | Measure-Object Weight -Sum).Sum
    if ($total -le 0) { return 0 }
    [math]::Round(($done / $total) * 100,1)
}

# --------------------------------------------------------------------------------------------------
# GLOBAL HEADER
# --------------------------------------------------------------------------------------------------
function Show-GlobalHeader {
    param([string]$Title = "")

    $scoreOpt = Get-OptimizationScore
    $scoreOptColor = Get-ColorByScore $scoreOpt
    $mem = Get-MemorySnapshot
    $storage = Get-StorageScore
    $temp = Get-TemperatureIndicators
    $os = $global:AppState.OSInfo

    $ramPct = $mem.UsedPct
    $ramColor = Get-ColorByScore (100 - $ramPct)
    $storageColor = Get-ColorByScore (100 - $storage.OverallUsedPct)

    Clear-Host
    $width = 132
    try { $width = [Math]::Max(132, [Console]::WindowWidth - 2) } catch {}

    Write-Host ("╔" + ("═" * ($width - 2)) + "╗") -ForegroundColor DarkCyan
    Write-Host ("║ " + $global:AppState.Name.PadRight($width - 4) + " ║") -ForegroundColor Cyan
    if ($Title) {
        Write-Host ("║ " + $Title.PadRight($width - 4) + " ║") -ForegroundColor White
    }

    $mode = if ($global:Config.AuditOnly) { "AUDITORIA" } else { "EXECUÇÃO" }
    $osText = "{0} | {1} | build {2}" -f $os.Family, $os.DisplayVersion, $os.BuildNumber
    $meta = "RunId: $($global:AppState.RunId) | Modo: $mode | Perfil: $($global:AppState.DeviceProfile) | SO: $osText"
    Write-Host ("║ " + $meta.PadRight($width - 4) + " ║") -ForegroundColor DarkGray

    Write-Host ("╠" + ("═" * ($width - 2)) + "╣") -ForegroundColor DarkCyan

    $line1 = " Score Otimização: {0}/100  {1}" -f $scoreOpt, (Format-Bar -Value $scoreOpt -Max 100 -Width 20)
    Write-Host ("║ " + $line1.PadRight($width - 4) + " ║") -ForegroundColor $scoreOptColor

    $line2 = " Score Consumo Armazenamento: {0}/100 usado  {1}" -f $storage.OverallUsedPct, (Format-Bar -Value $storage.OverallUsedPct -Max 100 -Width 20)
    Write-Host ("║ " + $line2.PadRight($width - 4) + " ║") -ForegroundColor $storageColor

    $line3 = " Score Consumo RAM: {0}/100 usado  {1}  RAM: {2} GB usada de {3} GB" -f $ramPct, (Format-Bar -Value $ramPct -Max 100 -Width 20), $mem.UsedGB, $mem.TotalGB
    Write-Host ("║ " + $line3.PadRight($width - 4) + " ║") -ForegroundColor $ramColor

    $tempText = if ($temp.Available) { $temp.Summary } else { "N/A" }
    $line4 = " Temperaturas: $tempText"
    Write-Host ("║ " + $line4.PadRight($width - 4) + " ║") -ForegroundColor Magenta

    $driveParts = @()
    foreach ($d in $storage.Drives) {
        $driveParts += ("{0} {1}/100 usado, {2} GB livre de {3} GB" -f $d.Drive, $d.UsedPct, $d.FreeGB, $d.TotalGB)
    }
    $driveText = if ($driveParts.Count -gt 0) { ($driveParts -join " | ") } else { "Nenhuma unidade local detectada" }
    Write-Host ("║ " + (" Discos: " + $driveText).PadRight($width - 4) + " ║") -ForegroundColor Yellow

    Write-Host ("╚" + ("═" * ($width - 2)) + "╝") -ForegroundColor DarkCyan
    Write-Host ""
}

function Show-ActionIntro {
    param(
        [string]$Title,
        [string]$Description,
        [string]$Benefit
    )
    Show-GlobalHeader -Title $Title
    Write-Host "Descrição do recurso:" -ForegroundColor Cyan
    Write-Host $Description -ForegroundColor Gray
    Write-Host ""
    Write-Host "Benefício esperado:" -ForegroundColor Cyan
    Write-Host $Benefit -ForegroundColor Gray
    Write-Host ""
    $recs = Get-OSSpecificRecommendations
    if ($recs.Count -gt 0) {
        Write-Host "Observações da versão do Windows:" -ForegroundColor Cyan
        $recs | ForEach-Object { Write-Host (" - " + $_) -ForegroundColor Gray }
        Write-Host ""
    }
    $r = Read-Host "Deseja continuar? [S/N]"
    return ($r -match '^[sS]$')
}

# --------------------------------------------------------------------------------------------------
# SAMPLING AND DASHBOARD
# --------------------------------------------------------------------------------------------------
function Add-Sample {
    $mem = Get-MemorySnapshot
    $storage = Get-StorageScore
    $temp = Get-TemperatureIndicators

    $global:AppState.SampleHistory += [PSCustomObject]@{
        Timestamp = Get-Date
        CPUPercent = Get-CPUPercent
        RAMUsedPct = $mem.UsedPct
        RAMUsedGB = $mem.UsedGB
        RAMTotalGB = $mem.TotalGB
        StorageUsedPct = $storage.OverallUsedPct
        DiskBusyPct = Get-DiskBusyPercent
        DiskQueue = Get-DiskQueue
        NetworkMbps = Get-NetworkMbps
        Temperature = $temp.Summary
        Score = Get-OptimizationScore
    }

    if ($global:AppState.SampleHistory.Count -gt [int]$global:Config.SampleWindowSize) {
        $global:AppState.SampleHistory = $global:AppState.SampleHistory | Select-Object -Last ([int]$global:Config.SampleWindowSize)
    }
}

function Show-LiveDashboard {
    do {
        Add-Sample
        $mem = Get-MemorySnapshot
        $storage = Get-StorageScore
        $temp = Get-TemperatureIndicators
        $cpu = Get-CPUPercent
        $diskBusy = Get-DiskBusyPercent
        $diskQueue = Get-DiskQueue
        $net = Get-NetworkMbps

        Show-GlobalHeader -Title "DASHBOARD AO VIVO, pressione Q para voltar"

        Write-Host "Consumo atual" -ForegroundColor Cyan
        Write-Host (" CPU         : {0}" -f (Format-Bar -Value $cpu -Max 100 -Width 30))
        Write-Host (" RAM         : {0}  {1} GB / {2} GB" -f (Format-Bar -Value $mem.UsedPct -Max 100 -Width 30), $mem.UsedGB, $mem.TotalGB)
        Write-Host (" Armazenam.  : {0}" -f (Format-Bar -Value $storage.OverallUsedPct -Max 100 -Width 30))
        Write-Host (" Disco busy  : {0}" -f (Format-Bar -Value $diskBusy -Max 100 -Width 30))
        Write-Host (" Fila disco  : {0}" -f $diskQueue)
        Write-Host (" Rede Mbps   : {0}" -f $net)
        Write-Host (" Temperatura : {0}" -f $temp.Summary)
        Write-Host ""

        Write-Host "Status dos recursos" -ForegroundColor Cyan
        foreach ($item in Get-OptimizationChecklist) {
            $mark = if ($item.Optimized) { "✔" } else { "✖" }
            $c = if ($item.Optimized) { "Green" } else { "Yellow" }
            Write-Host (" {0} {1}" -f $mark, $item.Item) -ForegroundColor $c
        }

        Write-Host ""
        Write-Host "Top processos por I/O" -ForegroundColor Cyan
        Get-TopProcessesDetailed -Top 8 | Select-Object PID,Processo,CPU_s,RAM_MB,IOTotal_MB | Format-Table -AutoSize

        for ($i = 0; $i -lt ([int]$global:Config.SampleIntervalSeconds * 10); $i++) {
            Start-Sleep -Milliseconds 100
            if ([Console]::KeyAvailable) {
                $k = [Console]::ReadKey($true)
                if ($k.Key -eq 'Q') { return }
            }
        }
    } while ($true)
}

# --------------------------------------------------------------------------------------------------
# CLEANUP, REPAIR, PERFORMANCE, NETWORK
# --------------------------------------------------------------------------------------------------
function Stop-ServiceSafe {
    param([string]$Name)
    try {
        $svc = Get-Service -Name $Name
        if ($svc.Status -ne 'Stopped') {
            Stop-Service -Name $Name -Force
        }
    } catch {}
}

function Start-ServiceSafe {
    param([string]$Name)
    try {
        $svc = Get-Service -Name $Name
        if ($svc.Status -ne 'Running') {
            Start-Service -Name $Name
        }
    } catch {}
}

function Set-ServiceStartupSafe {
    param([string]$Name, [ValidateSet("Automatic","Manual","Disabled")] [string]$StartupType)
    try {
        $svc = Get-CimInstance Win32_Service -Filter "Name='$Name'"
        if ($svc) {
            Add-RollbackAction -Type "ServiceStartup" -Data @{ Name = $Name; StartMode = $svc.StartMode }
            Set-Service -Name $Name -StartupType $StartupType
        }
    } catch {}
}

function Set-VisualEffectsBestPerformance {
    Invoke-OrAudit -Name "Ajustar efeitos visuais" -Action {
        $oldValue = $null
        try { $oldValue = (Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects").VisualFXSetting } catch {}
        Add-RollbackAction -Type "Registry" -Data @{
            Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects"
            Name = "VisualFXSetting"
            Value = $oldValue
            Type = "DWord"
        }

        New-Item -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects" -Force | Out-Null
        Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects" -Name "VisualFXSetting" -Value 2 -Type DWord

        New-Item -Path "HKCU:\Control Panel\Desktop" -Force | Out-Null
        Set-ItemProperty -Path "HKCU:\Control Panel\Desktop" -Name "DragFullWindows" -Value "0" -Type String

        New-Item -Path "HKCU:\Control Panel\Desktop\WindowMetrics" -Force | Out-Null
        Set-ItemProperty -Path "HKCU:\Control Panel\Desktop\WindowMetrics" -Name "MinAnimate" -Value "0" -Type String

        # Safe for Windows 10 and 11
        New-Item -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize" -Force | Out-Null
        Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize" -Name "EnableTransparency" -Value 0 -Type DWord
    } | Out-Null
}

function Set-PowerProfile {
    if ($global:AppState.DeviceProfile -eq "Desktop" -and $global:Config.HighPerformancePlan) {
        Invoke-OrAudit -Name "Ativar Alto Desempenho" -Action {
            $current = (powercfg /getactivescheme | Out-String)
            Add-RollbackAction -Type "PowerSchemeRaw" -Data @{ Raw = $current }
            powercfg /setactive SCHEME_MIN | Out-Null
        } | Out-Null
    }

    if ($global:AppState.DeviceProfile -eq "Desktop" -and $global:Config.DisableHibernate) {
        Invoke-OrAudit -Name "Desativar hibernação" -Action {
            $hiberWasOn = (Test-Path "$env:SystemDrive\hiberfil.sys")
            Add-RollbackAction -Type "Hibernate" -Data @{ WasEnabled = $hiberWasOn }
            powercfg /hibernate off | Out-Null
            $global:AppState.RebootRecommended = $true
        } | Out-Null
    }
}

function Invoke-Cleanup {
    if ($global:Config.ClearUserTemp) {
        Invoke-OrAudit -Name "Limpar TEMP do usuário" -Action {
            if (Test-Path $env:TEMP) { Get-ChildItem $env:TEMP -Force | Remove-Item -Recurse -Force }
        } | Out-Null
    }

    if ($global:Config.ClearWindowsTemp) {
        Invoke-OrAudit -Name "Limpar TEMP do Windows" -Action {
            if (Test-Path "$env:windir\Temp") { Get-ChildItem "$env:windir\Temp" -Force | Remove-Item -Recurse -Force }
        } | Out-Null
    }

    if ($global:Config.ClearDeliveryCache) {
        Invoke-OrAudit -Name "Limpar cache de Delivery Optimization" -Action {
            $p = "$env:ProgramData\Microsoft\Windows\DeliveryOptimization\Cache"
            if (Test-Path $p) { Get-ChildItem $p -Force | Remove-Item -Recurse -Force }
        } | Out-Null
    }

    if ($global:Config.ClearUpdateCache) {
        Invoke-OrAudit -Name "Limpar cache do Windows Update" -Action {
            Stop-ServiceSafe -Name "wuauserv"
            Stop-ServiceSafe -Name "bits"
            Stop-ServiceSafe -Name "cryptsvc"
            $path = "$env:windir\SoftwareDistribution\Download"
            if (Test-Path $path) { Get-ChildItem $path -Force | Remove-Item -Recurse -Force }
            Start-ServiceSafe -Name "cryptsvc"
            Start-ServiceSafe -Name "bits"
            Start-ServiceSafe -Name "wuauserv"
        } | Out-Null
    }

    if ($global:Config.RunDiskCleanup) {
        Invoke-OrAudit -Name "Executar limpeza de disco" -Action {
            Start-Process -FilePath "cleanmgr.exe" -ArgumentList "/VERYLOWDISK" -Wait -NoNewWindow
        } | Out-Null
    }

    if ($global:Config.RunComponentCleanup) {
        Invoke-OrAudit -Name "Executar DISM StartComponentCleanup" -Action {
            Start-Process -FilePath "DISM.exe" -ArgumentList "/Online","/Cleanup-Image","/StartComponentCleanup" -Wait -NoNewWindow
        } | Out-Null
    }
}

function Invoke-Repair {
    if ($global:Config.RunDISMRestoreHealth) {
        Invoke-OrAudit -Name "Executar DISM RestoreHealth" -Action {
            Start-Process -FilePath "DISM.exe" -ArgumentList "/Online","/Cleanup-Image","/RestoreHealth" -Wait -NoNewWindow
            $global:AppState.RebootRecommended = $true
        } | Out-Null
    }

    if ($global:Config.RunSFC) {
        Invoke-OrAudit -Name "Executar SFC ScanNow" -Action {
            Start-Process -FilePath "sfc.exe" -ArgumentList "/scannow" -Wait -NoNewWindow
            $global:AppState.RebootRecommended = $true
        } | Out-Null
    }
}

function Invoke-PerformanceTuning {
    Set-PowerProfile
    if ($global:Config.TuneVisualEffects) { Set-VisualEffectsBestPerformance }

    if ($global:Config.DisableWindowsSearch) {
        Invoke-OrAudit -Name "Desativar Windows Search" -Action {
            Set-ServiceStartupSafe -Name "WSearch" -StartupType Disabled
            Stop-ServiceSafe -Name "WSearch"
        } | Out-Null
    }

    if ($global:Config.DisableSysMain) {
        Invoke-OrAudit -Name "Desativar SysMain" -Action {
            Set-ServiceStartupSafe -Name "SysMain" -StartupType Disabled
            Stop-ServiceSafe -Name "SysMain"
        } | Out-Null
    }
}

function Invoke-NetworkSafeTuning {
    if (-not $global:Config.TuneNetworkSafe) { return }

    Invoke-OrAudit -Name "Aplicar tuning TCP seguro" -Action {
        $tcpBefore = (netsh interface tcp show global | Out-String)
        Add-RollbackAction -Type "TcpGlobalRaw" -Data @{ Raw = $tcpBefore }

        netsh interface tcp set global rss=enabled | Out-Null
        netsh interface tcp set global autotuninglevel=normal | Out-Null
        netsh interface tcp set heuristics disabled | Out-Null
        netsh interface tcp set global timestamps=disabled | Out-Null
    } | Out-Null

    if ($global:Config.FlushDNS) {
        Invoke-OrAudit -Name "Limpar cache DNS" -Action { ipconfig /flushdns | Out-Null } | Out-Null
    }

    if ($global:Config.ResetWinsock) {
        Invoke-OrAudit -Name "Resetar Winsock" -Action {
            netsh winsock reset | Out-Null
            $global:AppState.RebootRecommended = $true
        } | Out-Null
    }

    if ($global:Config.ResetIPStack) {
        Invoke-OrAudit -Name "Resetar pilha IP" -Action {
            netsh int ip reset | Out-Null
            $global:AppState.RebootRecommended = $true
        } | Out-Null
    }
}

# --------------------------------------------------------------------------------------------------
# SECURITY
# --------------------------------------------------------------------------------------------------
function Invoke-FirewallHardening {
    if (-not $global:Config.EnableFirewallProfiles) { return }
    Invoke-OrAudit -Name "Habilitar Firewall em todos os perfis" -Action {
        $profilesBefore = Get-FirewallProfilesSafe
        Add-RollbackAction -Type "FirewallProfiles" -Data @{ Profiles = $profilesBefore }
        Set-NetFirewallProfile -Profile Domain,Private,Public -Enabled True
    } | Out-Null
}

function Invoke-DefenderHardening {
    $status = Get-DefenderStatusSafe
    if (-not $status) {
        Write-Host "Microsoft Defender não respondeu." -ForegroundColor Yellow
        return
    }

    if ($global:Config.UpdateDefenderSignatures) {
        Invoke-OrAudit -Name "Atualizar assinaturas do Defender" -Action { Update-MpSignature } | Out-Null
    }

    Invoke-OrAudit -Name "Aplicar hardening do Defender" -Action {
        Add-RollbackAction -Type "DefenderAuditOnly" -Data @{
            Note = "Rollback granular do Defender não é total. Reaplique políticas conforme necessidade."
        }

        if ($global:Config.EnableDefenderCloud)          { Set-MpPreference -MAPSReporting Advanced }
        if ($global:Config.EnableBlockAtFirstSeen)       { Set-MpPreference -DisableBlockAtFirstSeen 0 }
        if ($global:Config.EnableDefenderPUA)            { Set-MpPreference -PUAProtection Enabled }
        if ($global:Config.EnableIOAV)                   { Set-MpPreference -DisableIOAVProtection 0 }
        if ($global:Config.EnableArchiveScan)            { Set-MpPreference -DisableArchiveScanning 0 }
        if ($global:Config.EnableEmailScan)              { Set-MpPreference -DisableEmailScanning 0 }
        if ($global:Config.EnableNetworkProtection)      { Set-MpPreference -EnableNetworkProtection Enabled }
        if ($global:Config.EnableControlledFolderAccess) { Set-MpPreference -EnableControlledFolderAccess Enabled }
    } | Out-Null

    if ($global:Config.RunDefenderQuickScan) {
        Invoke-OrAudit -Name "Executar Quick Scan do Defender" -Action {
            Start-MpScan -ScanType QuickScan
        } | Out-Null
    }
}

function Get-ThreatSummarySafe {
    $detections = @()
    $threats = @()
    try { $detections = Get-MpThreatDetection } catch {}
    try { $threats = Get-MpThreat } catch {}
    [PSCustomObject]@{
        DetectionCount = $detections.Count
        ThreatCount = $threats.Count
        Detections = $detections
        Threats = $threats
    }
}

function Get-SuspicionSignals {
    $signals = @()
    $top = Get-TopProcessesDetailed -Top 25
    $events = Get-RecentEventsAnalysis -Hours 48 -MaxEvents 150
    $threat = Get-ThreatSummarySafe
    $tasks = Get-SuspiciousScheduledTasks | Where-Object Suspicious
    $services = Get-ThirdPartyServices

    if ($threat.DetectionCount -gt 0 -or $threat.ThreatCount -gt 0) {
        $signals += "O Microsoft Defender registrou detecções ou ameaças recentes."
    }

    $oddPaths = $top | Where-Object {
        $_.Path -and (
            $_.Path -match '\\AppData\\' -or
            $_.Path -match '\\Temp\\' -or
            $_.Path -match '\\Users\\Public\\' -or
            $_.Path -match '\\ProgramData\\'
        )
    }
    if ($oddPaths.Count -gt 0) { $signals += "Há processos ativos em caminhos que merecem revisão manual." }

    if (($events | Where-Object { $_.Level -in @('Critical','Error') }).Count -gt 20) {
        $signals += "Há muitos eventos críticos ou erro nas últimas 48 horas."
    }

    if ($tasks.Count -gt 0) { $signals += "Há tarefas agendadas não Microsoft que merecem auditoria." }

    $autoServices = $services | Where-Object { $_.StartMode -eq 'Auto' }
    if ($autoServices.Count -gt 10) {
        $signals += "Há quantidade elevada de serviços de terceiros em inicialização automática."
    }

    if ($signals.Count -eq 0) {
        $signals += "Nenhum sinal forte foi encontrado pelo método local atual. Isso não garante ausência de ameaça."
    }

    $signals | Select-Object -Unique
}

function Get-SecuritySuggestions {
    $s = @()
    $def = Get-DefenderStatusSafe
    $fw = Get-FirewallProfilesSafe
    $sb = Get-SecureBootStateSafe
    $tpm = Get-TPMStateSafe

    if ($def) {
        if (-not $def.RealTimeProtectionEnabled) { $s += "Ativar proteção em tempo real do Defender." }
        if (-not $def.AntivirusEnabled) { $s += "Verificar por que o antivírus nativo não está ativo." }
        if (-not $def.IoavProtectionEnabled) { $s += "Ativar proteção IOAV." }
        if (-not $def.BehaviorMonitorEnabled) { $s += "Ativar monitor comportamental." }
    } else {
        $s += "Verificar integridade do Windows Security."
    }

    if ($fw -and (($fw | Where-Object Enabled).Count -lt 3)) { $s += "Habilitar Firewall em todos os perfis." }
    if ($null -eq $sb -or -not $sb) { $s += "Verificar Secure Boot na UEFI." }
    if ($null -eq $tpm.TpmReady -or -not $tpm.TpmReady) { $s += "Verificar TPM e prontidão." }

    $s += "Avaliar Integridade de Memória manualmente, pois pode depender de drivers."
    $s += "Revisar inicialização automática de softwares desnecessários."
    $s += "Reiniciar a máquina após resets de rede ou reparos sistêmicos."
    $s | Select-Object -Unique
}

# --------------------------------------------------------------------------------------------------
# STARTUP MANAGER
# --------------------------------------------------------------------------------------------------
function Backup-StartupEntries {
    try {
        Get-StartupEntries | ConvertTo-Json -Depth 8 | Set-Content -Path (Join-Path $global:AppState.BackupDir ("startup_backup_" + $global:AppState.RunId + ".json")) -Encoding UTF8
    } catch {}
}

function Disable-StartupEntry {
    param([string]$EntryName)

    Backup-StartupEntries
    $done = $false

    foreach ($key in @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run',
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run'
    )) {
        try {
            $props = Get-ItemProperty -Path $key
            foreach ($p in $props.PSObject.Properties) {
                if ($p.Name -eq $EntryName) {
                    $backupKey = ($key -replace '\\Run$', '\Run_DisabledBySummumOpus')
                    New-Item -Path $backupKey -Force | Out-Null
                    New-ItemProperty -Path $backupKey -Name $p.Name -Value $p.Value -PropertyType String -Force | Out-Null
                    Remove-ItemProperty -Path $key -Name $p.Name -Force
                    Add-RollbackAction -Type "StartupRegistry" -Data @{
                        ActiveKey = $key
                        BackupKey = $backupKey
                        Name = $p.Name
                    }
                    $done = $true
                }
            }
        } catch {}
    }

    foreach ($folder in @(
        "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Startup",
        "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\StartUp"
    )) {
        try {
            if (Test-Path $folder) {
                Get-ChildItem -Path $folder -File | Where-Object { $_.BaseName -eq $EntryName } | ForEach-Object {
                    $disabledDir = Join-Path $global:AppState.BackupDir "DisabledStartupShortcuts"
                    New-Item -ItemType Directory -Path $disabledDir -Force | Out-Null
                    $dest = Join-Path $disabledDir $_.Name
                    Move-Item -Path $_.FullName -Destination $dest -Force
                    Add-RollbackAction -Type "StartupShortcut" -Data @{
                        Source = $_.FullName
                        Backup = $dest
                    }
                    $done = $true
                }
            }
        } catch {}
    }

    $done
}

function Restore-DisabledStartupEntries {
    try {
        foreach ($pair in @(
            @{Active='HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; Backup='HKCU:\Software\Microsoft\Windows\CurrentVersion\Run_DisabledBySummumOpus'},
            @{Active='HKLM:\Software\Microsoft\Windows\CurrentVersion\Run'; Backup='HKLM:\Software\Microsoft\Windows\CurrentVersion\Run_DisabledBySummumOpus'}
        )) {
            try {
                $props = Get-ItemProperty -Path $pair.Backup
                foreach ($p in $props.PSObject.Properties | Where-Object { $_.Name -notmatch '^PS' }) {
                    New-ItemProperty -Path $pair.Active -Name $p.Name -Value $p.Value -PropertyType String -Force | Out-Null
                    Remove-ItemProperty -Path $pair.Backup -Name $p.Name -Force
                }
            } catch {}
        }

        $disabledDir = Join-Path $global:AppState.BackupDir "DisabledStartupShortcuts"
        if (Test-Path $disabledDir) {
            Get-ChildItem -Path $disabledDir -File | ForEach-Object {
                Move-Item -Path $_.FullName -Destination "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Startup" -Force
            }
        }
    } catch {}
}

# --------------------------------------------------------------------------------------------------
# ROLLBACK
# --------------------------------------------------------------------------------------------------
function Invoke-Rollback {
    $run = Show-ActionIntro `
        -Title "ROLLBACK DE ALTERAÇÕES" `
        -Description "Tenta desfazer alterações suportadas aplicadas pelo script, como startup, serviços e algumas chaves de registro." `
        -Benefit "Ajuda a retornar a configuração anterior caso alguma otimização não seja desejada."

    if (-not $run) { return }

    if (-not (Test-Path $global:RollbackPath)) {
        Show-GlobalHeader -Title "ROLLBACK"
        Write-Host "Nenhum plano de rollback encontrado para esta execução." -ForegroundColor Yellow
        Pause-Console
        return
    }

    $actions = @()
    try { $actions = Get-Content -Path $global:RollbackPath -Raw | ConvertFrom-Json } catch {}

    Show-GlobalHeader -Title "EXECUTANDO ROLLBACK"
    foreach ($a in $actions) {
        switch ($a.Type) {
            "Registry" {
                try {
                    if ($null -eq $a.Data.Value) {
                        Remove-ItemProperty -Path $a.Data.Path -Name $a.Data.Name -Force
                    } else {
                        Set-ItemProperty -Path $a.Data.Path -Name $a.Data.Name -Value $a.Data.Value
                    }
                    Write-Host ("Rollback Registry: " + $a.Data.Name) -ForegroundColor Green
                } catch {
                    Write-Host ("Falha Rollback Registry: " + $a.Data.Name) -ForegroundColor Yellow
                }
            }
            "ServiceStartup" {
                try {
                    Set-Service -Name $a.Data.Name -StartupType $a.Data.StartMode
                    Write-Host ("Rollback Serviço: " + $a.Data.Name) -ForegroundColor Green
                } catch {
                    Write-Host ("Falha Rollback Serviço: " + $a.Data.Name) -ForegroundColor Yellow
                }
            }
            "Hibernate" {
                try {
                    if ($a.Data.WasEnabled) { powercfg /hibernate on | Out-Null }
                    Write-Host "Rollback Hibernação executado." -ForegroundColor Green
                } catch {
                    Write-Host "Falha no rollback de hibernação." -ForegroundColor Yellow
                }
            }
            "StartupRegistry" {
                try {
                    $backupProps = Get-ItemProperty -Path $a.Data.BackupKey
                    $v = $backupProps.($a.Data.Name)
                    if ($null -ne $v) {
                        New-ItemProperty -Path $a.Data.ActiveKey -Name $a.Data.Name -Value $v -PropertyType String -Force | Out-Null
                        Remove-ItemProperty -Path $a.Data.BackupKey -Name $a.Data.Name -Force
                    }
                    Write-Host ("Rollback Startup Registry: " + $a.Data.Name) -ForegroundColor Green
                } catch {
                    Write-Host ("Falha Rollback Startup Registry: " + $a.Data.Name) -ForegroundColor Yellow
                }
            }
            "StartupShortcut" {
                try {
                    if (Test-Path $a.Data.Backup) {
                        Move-Item -Path $a.Data.Backup -Destination $a.Data.Source -Force
                    }
                    Write-Host "Rollback Startup Shortcut executado." -ForegroundColor Green
                } catch {
                    Write-Host "Falha Rollback Startup Shortcut." -ForegroundColor Yellow
                }
            }
            default {
                Write-Host ("Rollback manual pode ser necessário para tipo: " + $a.Type) -ForegroundColor Yellow
            }
        }
    }

    Pause-Console
}

# --------------------------------------------------------------------------------------------------
# EXPORTS
# --------------------------------------------------------------------------------------------------
function Export-JsonFile {
    param([object]$Object, [string]$Path)
    $Object | ConvertTo-Json -Depth 10 | Set-Content -Path $Path -Encoding UTF8
}

function Export-BaselinesAndReports {
    param([object]$Before, [object]$After)

    if ($Before) { Export-JsonFile -Object $Before -Path $global:BeforeJson }
    if ($After)  { Export-JsonFile -Object $After -Path $global:AfterJson }

    if ($Before) {
        $Before.TopProcesses | Export-Csv -Path $global:ProcCsv -NoTypeInformation -Encoding UTF8
        $Before.RecentEvents | Export-Csv -Path $global:EventCsv -NoTypeInformation -Encoding UTF8
        $Before.StartupEntries | Export-Csv -Path $global:StartupCsv -NoTypeInformation -Encoding UTF8
        $Before.ThirdPartyServices | Export-Csv -Path $global:ServicesCsv -NoTypeInformation -Encoding UTF8
        $Before.ScheduledTasks | Export-Csv -Path $global:TasksCsv -NoTypeInformation -Encoding UTF8
    }

    if ($global:AppState.SampleHistory.Count -gt 0) {
        $global:AppState.SampleHistory | Export-Csv -Path $global:SamplesCsv -NoTypeInformation -Encoding UTF8
    }

    if ($Before -and $After) {
        @(
            [PSCustomObject]@{ Metric='CPUPercent'; Before=$Before.CPUPercent; After=$After.CPUPercent; Delta=([math]::Round(($After.CPUPercent - $Before.CPUPercent),2)) }
            [PSCustomObject]@{ Metric='RAMUsedGB'; Before=$Before.RAMUsedGB; After=$After.RAMUsedGB; Delta=([math]::Round(($After.RAMUsedGB - $Before.RAMUsedGB),2)) }
            [PSCustomObject]@{ Metric='StorageOverallUsedPct'; Before=$Before.StorageOverallUsedPct; After=$After.StorageOverallUsedPct; Delta=([math]::Round(($After.StorageOverallUsedPct - $Before.StorageOverallUsedPct),2)) }
            [PSCustomObject]@{ Metric='DiskBusyPct'; Before=$Before.DiskBusyPct; After=$After.DiskBusyPct; Delta=([math]::Round(($After.DiskBusyPct - $Before.DiskBusyPct),2)) }
            [PSCustomObject]@{ Metric='CriticalErrorEventCount24h'; Before=$Before.CriticalErrorEventCount24h; After=$After.CriticalErrorEventCount24h; Delta=($After.CriticalErrorEventCount24h - $Before.CriticalErrorEventCount24h) }
            [PSCustomObject]@{ Metric='Score'; Before='n/a'; After=(Get-OptimizationScore); Delta='n/a' }
        ) | Export-Csv -Path $global:CompareCsv -NoTypeInformation -Encoding UTF8
    }

    @(
        $global:AppState.Name
        "RunId: $($global:AppState.RunId)"
        "Modo: $(if ($global:Config.AuditOnly) { 'Auditoria' } else { 'Execução' })"
        "Perfil: $($global:AppState.DeviceProfile)"
        "SO: $($global:AppState.OSInfo.Family) | $($global:AppState.OSInfo.ProductName) | $($global:AppState.OSInfo.DisplayVersion) | build $($global:AppState.OSInfo.BuildNumber)"
        "Score atual: $(Get-OptimizationScore)/100"
        "Storage score atual: $((Get-StorageScore).OverallUsedPct)/100 usado"
        "RAM score atual: $((Get-MemorySnapshot).UsedPct)/100 usado"
        "Temperaturas: $((Get-TemperatureIndicators).Summary)"
        "Reboot recomendado: $($global:AppState.RebootRecommended)"
        "Log: $($global:AppState.LogFile)"
        "HTML: $global:HtmlPath"
        "Before JSON: $global:BeforeJson"
        "After JSON: $global:AfterJson"
        "Processes CSV: $global:ProcCsv"
        "Events CSV: $global:EventCsv"
        "Startup CSV: $global:StartupCsv"
        "Services CSV: $global:ServicesCsv"
        "Tasks CSV: $global:TasksCsv"
        "Samples CSV: $global:SamplesCsv"
    ) | Set-Content -Path $global:SummaryPath -Encoding UTF8

    New-HtmlReport -Before $Before -After $After
}

function New-HtmlReport {
    param([object]$Before, [object]$After)

    $score = Get-OptimizationScore
    $storage = Get-StorageScore
    $ram = Get-MemorySnapshot
    $temp = Get-TemperatureIndicators
    $signals = Get-SuspicionSignals
    $suggestions = Get-SecuritySuggestions

    $beforeCpu = if ($Before) { $Before.CPUPercent } else { "" }
    $afterCpu = if ($After) { $After.CPUPercent } else { "" }
    $beforeRam = if ($Before) { $Before.RAMUsedGB } else { "" }
    $afterRam = if ($After) { $After.RAMUsedGB } else { "" }
    $beforeStorage = if ($Before) { $Before.StorageOverallUsedPct } else { "" }
    $afterStorage = if ($After) { $After.StorageOverallUsedPct } else { "" }
    $beforeErr = if ($Before) { $Before.CriticalErrorEventCount24h } else { "" }
    $afterErr = if ($After) { $After.CriticalErrorEventCount24h } else { "" }

    $html = @"
<!DOCTYPE html>
<html lang="pt-br">
<head>
<meta charset="utf-8">
<title>$($global:AppState.Name)</title>
<style>
body { font-family: Segoe UI, Arial, sans-serif; background:#0e1117; color:#e6edf3; margin:0; padding:20px; }
.card { background:#161b22; border:1px solid #30363d; border-radius:14px; padding:16px; margin-bottom:16px; }
h1,h2,h3 { color:#58a6ff; }
.small { color:#8b949e; }
table { width:100%; border-collapse:collapse; margin-top:10px; }
th,td { border:1px solid #30363d; padding:8px; text-align:left; }
th { background:#21262d; }
.bar { width:100%; background:#21262d; border-radius:10px; overflow:hidden; height:18px; }
.fill { height:18px; background:#238636; }
ul { margin:0; padding-left:20px; }
</style>
</head>
<body>
<div class="card">
<h1>$($global:AppState.Name)</h1>
<div class="small">RunId: $($global:AppState.RunId)</div>
<div class="small">Modo: $(if ($global:Config.AuditOnly) { "Auditoria" } else { "Execução" })</div>
<div class="small">Perfil: $($global:AppState.DeviceProfile)</div>
<div class="small">SO: $($global:AppState.OSInfo.Family) | $($global:AppState.OSInfo.ProductName) | $($global:AppState.OSInfo.DisplayVersion) | build $($global:AppState.OSInfo.BuildNumber)</div>
<h2>Scores e Indicadores</h2>
<div>Otimização: $score / 100</div>
<div class="bar"><div class="fill" style="width:$score%;"></div></div>
<div>Armazenamento usado: $($storage.OverallUsedPct) / 100</div>
<div class="bar"><div class="fill" style="width:$($storage.OverallUsedPct)%;"></div></div>
<div>RAM usada: $($ram.UsedPct) / 100</div>
<div class="bar"><div class="fill" style="width:$($ram.UsedPct)%;"></div></div>
<div>RAM: $($ram.UsedGB) GB usada de $($ram.TotalGB) GB</div>
<div>Temperaturas: $($temp.Summary)</div>
</div>

<div class="card">
<h2>Sinais de Atenção</h2>
<ul>
$([string]::Join("", ($signals | ForEach-Object { "<li>$($_)</li>" })))
</ul>
</div>

<div class="card">
<h2>Sugestões de Melhoria</h2>
<ul>
$([string]::Join("", ($suggestions | ForEach-Object { "<li>$($_)</li>" })))
</ul>
</div>

<div class="card">
<h2>Resumo Before/After</h2>
<table>
<tr><th>Métrica</th><th>Before</th><th>After</th></tr>
<tr><td>CPU %</td><td>$beforeCpu</td><td>$afterCpu</td></tr>
<tr><td>RAM Usada GB</td><td>$beforeRam</td><td>$afterRam</td></tr>
<tr><td>Storage Used %</td><td>$beforeStorage</td><td>$afterStorage</td></tr>
<tr><td>Erros Críticos 24h</td><td>$beforeErr</td><td>$afterErr</td></tr>
</table>
</div>
</body>
</html>
"@
    $html | Set-Content -Path $global:HtmlPath -Encoding UTF8
}

# --------------------------------------------------------------------------------------------------
# UI SCREENS
# --------------------------------------------------------------------------------------------------
function Show-DiagnosticScreen {
    Show-GlobalHeader -Title "DIAGNÓSTICO COMPLETO"
    $base = Get-Baseline
    $score = Get-OptimizationScore
    $color = Get-ColorByScore $score

    Write-Host ("Score atual: {0}/100" -f $score) -ForegroundColor $color
    Write-Host (Format-Bar -Value $score -Max 100 -Width 40) -ForegroundColor $color
    Write-Host ""

    Write-Host "Resumo do sistema" -ForegroundColor Cyan
    Write-Host (" SO                 : {0} | {1} | build {2}" -f $base.OSFamily, $base.OSDisplayVersion, $base.OSBuildNumber)
    Write-Host (" CPU                : {0} %" -f $base.CPUPercent)
    Write-Host (" RAM                : {0} GB usada de {1} GB, {2} %" -f $base.RAMUsedGB, $base.RAMTotalGB, $base.RAMUsedPct)
    Write-Host (" Storage usado      : {0} %" -f $base.StorageOverallUsedPct)
    Write-Host (" Disco busy         : {0} %" -f $base.DiskBusyPct)
    Write-Host (" Fila de disco      : {0}" -f $base.DiskQueue)
    Write-Host (" Rede               : {0} Mbps" -f $base.NetworkMbps)
    Write-Host (" Temperaturas       : {0}" -f $base.TemperatureSummary)
    Write-Host (" Defender ativo     : {0}" -f $base.DefenderAntivirusEnabled)
    Write-Host (" Defender RT        : {0}" -f $base.DefenderRealtimeEnabled)
    Write-Host (" Firewall perfis    : {0}" -f $base.FirewallEnabledProfiles)
    Write-Host (" Secure Boot        : {0}" -f $base.SecureBootEnabled)
    Write-Host (" TPM pronto         : {0}" -f $base.TpmReady)
    Write-Host (" Erros críticos 24h : {0}" -f $base.CriticalErrorEventCount24h)
    Write-Host (" Startup            : {0}" -f $base.StartupCount)
    Write-Host (" Serviços terceiros : {0}" -f $base.ThirdPartyServiceCount)
    Write-Host (" Tasks suspeitas    : {0}" -f $base.SuspiciousTaskCount)
    Write-Host ""

    Write-Host "Discos detectados" -ForegroundColor Cyan
    $base.Drives | Select-Object Drive,Volume,UsedPct,FreeGB,TotalGB | Format-Table -AutoSize
    Write-Host ""

    Write-Host "Sinais de atenção" -ForegroundColor Cyan
    Get-SuspicionSignals | ForEach-Object { Write-Host (" - " + $_) -ForegroundColor Yellow }
    Write-Host ""

    Write-Host "Sugestões de melhoria" -ForegroundColor Cyan
    Get-SecuritySuggestions | ForEach-Object { Write-Host (" - " + $_) -ForegroundColor Gray }
    Pause-Console
}

function Show-EventsScreen {
    Show-GlobalHeader -Title "ANÁLISE DE EVENTOS"
    Get-RecentEventsAnalysis -Hours 48 -MaxEvents 120 | Select-Object -First 35 TimeCreated,LogName,Id,Level,Provider,Message | Format-Table -Wrap -AutoSize
    Pause-Console
}

function Show-ServicesScreen {
    Show-GlobalHeader -Title "SERVIÇOS DE TERCEIROS"
    Get-ThirdPartyServices | Select-Object Name,Display,State,StartMode,PathName | Format-Table -Wrap -AutoSize
    Pause-Console
}

function Show-TasksScreen {
    Show-GlobalHeader -Title "TAREFAS AGENDADAS"
    Get-SuspiciousScheduledTasks | Select-Object TaskName,TaskPath,State,Author,Suspicious | Format-Table -AutoSize
    Pause-Console
}

function Show-StartupManager {
    do {
        Show-GlobalHeader -Title "STARTUP MANAGER"
        Get-StartupEntries | Select-Object -First 30 Name,Location,User,Type,Supported | Format-Table -AutoSize
        Write-Host ""
        Write-Host "[1] Desativar item por nome"
        Write-Host "[2] Restaurar itens desativados"
        Write-Host "[0] Voltar"
        $c = Read-Host "Escolha"

        switch ($c) {
            "1" {
                $ok = Show-ActionIntro `
                    -Title "DESATIVAR ITEM DE STARTUP" `
                    -Description "Remove ou move de forma reversível entradas de inicialização suportadas." `
                    -Benefit "Pode reduzir tempo de logon, uso de RAM e carga de CPU no boot."
                if ($ok) {
                    $name = Read-Host "Digite exatamente o Name do item"
                    if ($name) {
                        if ($global:Config.AuditOnly) {
                            Write-Host "Modo auditoria, nenhuma alteração aplicada." -ForegroundColor Yellow
                        } else {
                            $done = Disable-StartupEntry -EntryName $name
                            if ($done) {
                                Write-Host "Item desativado com backup." -ForegroundColor Green
                            } else {
                                Write-Host "Não foi possível desativar automaticamente." -ForegroundColor Yellow
                            }
                        }
                        Pause-Console
                    }
                }
            }
            "2" {
                $ok = Show-ActionIntro `
                    -Title "RESTAURAR STARTUP" `
                    -Description "Tenta restaurar itens de startup desativados pelo script." `
                    -Benefit "Permite reverter mudanças se algum software deixar de iniciar automaticamente."
                if ($ok) {
                    if ($global:Config.AuditOnly) {
                        Write-Host "Modo auditoria, nenhuma alteração aplicada." -ForegroundColor Yellow
                    } else {
                        Restore-DisabledStartupEntries
                        Write-Host "Restauração concluída." -ForegroundColor Green
                    }
                    Pause-Console
                }
            }
            "0" { return }
            default {}
        }
    } while ($true)
}

function Show-ConfigScreen {
    do {
        Show-GlobalHeader -Title "CONFIGURAÇÕES AVANÇADAS"
        $i = 1
        foreach ($item in $global:Config.GetEnumerator()) {
            Write-Host ("[{0}] {1} = {2}" -f $i, $item.Key, $item.Value)
            $i++
        }
        Write-Host ""
        Write-Host "[T] Alternar chave"
        Write-Host "[P] Alterar perfil Desktop/Notebook"
        Write-Host "[M] Alternar modo Auditoria/Execução"
        Write-Host "[0] Voltar"
        $c = Read-Host "Escolha"

        switch ($c.ToUpper()) {
            "T" {
                $key = Read-Host "Digite exatamente o nome da chave"
                if ($global:Config.Contains($key)) {
                    if ($global:Config[$key] -is [bool]) {
                        $global:Config[$key] = -not [bool]$global:Config[$key]
                        Write-Host "Configuração alterada." -ForegroundColor Green
                    } else {
                        Write-Host "Esta chave não é booleana." -ForegroundColor Yellow
                    }
                } else {
                    Write-Host "Chave não encontrada." -ForegroundColor Yellow
                }
                Pause-Console
            }
            "P" {
                $p = Read-Host "Digite Desktop ou Notebook"
                if ($p -match '^(Desktop|desktop)$') {
                    $global:Config.ProfileDesktop = $true
                    $global:Config.ProfileNotebook = $false
                    Apply-WindowsAwareDefaults
                    Write-Host "Perfil Desktop aplicado." -ForegroundColor Green
                } elseif ($p -match '^(Notebook|notebook)$') {
                    $global:Config.ProfileDesktop = $false
                    $global:Config.ProfileNotebook = $true
                    Apply-WindowsAwareDefaults
                    Write-Host "Perfil Notebook aplicado." -ForegroundColor Green
                } else {
                    Write-Host "Perfil inválido." -ForegroundColor Yellow
                }
                Pause-Console
            }
            "M" {
                $global:Config.AuditOnly = -not [bool]$global:Config.AuditOnly
                Write-Host ("Modo atual: " + $(if ($global:Config.AuditOnly) { "Auditoria" } else { "Execução" })) -ForegroundColor Green
                Pause-Console
            }
            "0" { return }
            default {}
        }
    } while ($true)
}

# --------------------------------------------------------------------------------------------------
# MAIN ROUTINES
# --------------------------------------------------------------------------------------------------
function Invoke-FullOptimization {
    $ok = Show-ActionIntro `
        -Title "OTIMIZAÇÃO TOTAL 5.1" `
        -Description "Executa baseline, tuning de desempenho, limpeza, reparo, otimização de rede segura, hardening de segurança, quick scan e geração de relatórios before/after." `
        -Benefit "Eleva o score de otimização, melhora fluidez, reduz gargalos e fortalece a segurança do Windows com comportamento alinhado ao Windows detectado."

    if (-not $ok) { return }

    Show-GlobalHeader -Title "EXECUTANDO OTIMIZAÇÃO TOTAL 5.1"
    Write-Host "Coletando baseline inicial..." -ForegroundColor Cyan
    $global:AppState.BaselineBefore = Get-Baseline

    Invoke-PerformanceTuning
    Invoke-Cleanup
    Invoke-Repair
    Invoke-NetworkSafeTuning
    Invoke-FirewallHardening
    Invoke-DefenderHardening

    Write-Host ""
    Write-Host "Coletando baseline final..." -ForegroundColor Cyan
    $global:AppState.BaselineAfter = Get-Baseline

    if ($global:Config.ExportReportsAutomatically) {
        Export-BaselinesAndReports -Before $global:AppState.BaselineBefore -After $global:AppState.BaselineAfter
    }

    Show-GlobalHeader -Title "OTIMIZAÇÃO CONCLUÍDA"
    $score = Get-OptimizationScore
    $storage = Get-StorageScore
    $ram = Get-MemorySnapshot
    Write-Host ("Score otimização: {0}/100" -f $score) -ForegroundColor (Get-ColorByScore $score)
    Write-Host ("Score armazenamento usado: {0}/100" -f $storage.OverallUsedPct) -ForegroundColor Yellow
    Write-Host ("Score RAM usada: {0}/100" -f $ram.UsedPct) -ForegroundColor Yellow
    Write-Host ""

    if ($global:AppState.RebootRecommended) {
        Write-Host "Reinicialização recomendada para consolidar mudanças." -ForegroundColor Yellow
    } else {
        Write-Host "Nenhuma reinicialização crítica sinalizada." -ForegroundColor Green
    }

    Write-Host ""
    Write-Host "Arquivos gerados:" -ForegroundColor Cyan
    Write-Host (" Log       : " + $global:AppState.LogFile)
    Write-Host (" Summary   : " + $global:SummaryPath)
    Write-Host (" HTML      : " + $global:HtmlPath)
    Write-Host (" Before    : " + $global:BeforeJson)
    Write-Host (" After     : " + $global:AfterJson)
    Write-Host (" Compare   : " + $global:CompareCsv)
    Pause-Console
}

function Invoke-SecurityAuditAndHardening {
    $ok = Show-ActionIntro `
        -Title "AUDITORIA E HARDENING DE SEGURANÇA" `
        -Description "Audita Defender, Firewall, Secure Boot, TPM, ameaças, eventos e sinais operacionais de risco. Pode aplicar hardening suportado." `
        -Benefit "Fortalece a segurança nativa e reduz exposição a malware, PUA e ameaças comuns."

    if (-not $ok) { return }

    Show-GlobalHeader -Title "SEGURANÇA"
    Invoke-FirewallHardening
    Invoke-DefenderHardening

    Write-Host "Sinais de atenção" -ForegroundColor Cyan
    Get-SuspicionSignals | ForEach-Object { Write-Host (" - " + $_) -ForegroundColor Yellow }
    Write-Host ""

    Write-Host "Sugestões de melhoria" -ForegroundColor Cyan
    Get-SecuritySuggestions | ForEach-Object { Write-Host (" - " + $_) -ForegroundColor Gray }
    Pause-Console
}

function Invoke-ReportsOnly {
    $ok = Show-ActionIntro `
        -Title "EXPORTAR RELATÓRIOS" `
        -Description "Gera baseline atual, CSVs e relatório HTML sem aplicar otimizações." `
        -Benefit "Fornece material comparável e objetivo para auditoria, troubleshooting e documentação."

    if (-not $ok) { return }

    $b = Get-Baseline
    Export-BaselinesAndReports -Before $b -After $null

    Show-GlobalHeader -Title "RELATÓRIOS EXPORTADOS"
    Write-Host (" Summary TXT : " + $global:SummaryPath) -ForegroundColor Green
    Write-Host (" HTML        : " + $global:HtmlPath) -ForegroundColor Green
    Write-Host (" JSON Before : " + $global:BeforeJson) -ForegroundColor Green
    Write-Host (" Processes   : " + $global:ProcCsv) -ForegroundColor Green
    Write-Host (" Events      : " + $global:EventCsv) -ForegroundColor Green
    Write-Host (" Startup     : " + $global:StartupCsv) -ForegroundColor Green
    Write-Host (" Services    : " + $global:ServicesCsv) -ForegroundColor Green
    Write-Host (" Tasks       : " + $global:TasksCsv) -ForegroundColor Green
    Write-Host (" Samples     : " + $global:SamplesCsv) -ForegroundColor Green
    Pause-Console
}

function Show-WhitelistManager {
    do {
        $wl = Load-Whitelist
        Show-GlobalHeader -Title "WHITELIST"
        Write-Host "Conteúdo atual" -ForegroundColor Cyan
        $wl | ConvertTo-Json -Depth 6 | Write-Host
        Write-Host ""
        Write-Host "[1] Adicionar processo"
        Write-Host "[2] Adicionar serviço"
        Write-Host "[3] Adicionar tarefa"
        Write-Host "[0] Voltar"
        $c = Read-Host "Escolha"

        switch ($c) {
            "1" {
                $v = Read-Host "Nome do processo"
                if ($v) {
                    $arr = @($wl.Processes)
                    if ($arr -notcontains $v) { $arr += $v }
                    $wl.Processes = $arr
                    $wl | ConvertTo-Json -Depth 6 | Set-Content -Path $global:WhitelistPath -Encoding UTF8
                }
            }
            "2" {
                $v = Read-Host "Nome do serviço"
                if ($v) {
                    $arr = @($wl.Services)
                    if ($arr -notcontains $v) { $arr += $v }
                    $wl.Services = $arr
                    $wl | ConvertTo-Json -Depth 6 | Set-Content -Path $global:WhitelistPath -Encoding UTF8
                }
            }
            "3" {
                $v = Read-Host "Nome da tarefa"
                if ($v) {
                    $arr = @($wl.ScheduledTasks)
                    if ($arr -notcontains $v) { $arr += $v }
                    $wl.ScheduledTasks = $arr
                    $wl | ConvertTo-Json -Depth 6 | Set-Content -Path $global:WhitelistPath -Encoding UTF8
                }
            }
            "0" { return }
            default {}
        }
    } while ($true)
}

# --------------------------------------------------------------------------------------------------
# MAIN MENU
# --------------------------------------------------------------------------------------------------
function Show-MainMenu {
    do {
        Show-GlobalHeader -Title "MENU PRINCIPAL"
        Write-Host "[1] Dashboard ao vivo"
        Write-Host "[2] Diagnóstico completo"
        Write-Host "[3] Otimização total 5.1"
        Write-Host "[4] Auditoria e hardening de segurança"
        Write-Host "[5] Análise de eventos"
        Write-Host "[6] Serviços de terceiros"
        Write-Host "[7] Tarefas agendadas"
        Write-Host "[8] Startup manager"
        Write-Host "[9] Exportar relatórios"
        Write-Host "[10] Rollback"
        Write-Host "[11] Whitelist"
        Write-Host "[12] Configurações avançadas"
        Write-Host "[0] Sair"
        Write-Host ""
        $c = Read-Host "Escolha"

        switch ($c) {
            "1"  { Show-LiveDashboard }
            "2"  { Show-DiagnosticScreen }
            "3"  { Invoke-FullOptimization }
            "4"  { Invoke-SecurityAuditAndHardening }
            "5"  {
                $ok = Show-ActionIntro `
                    -Title "ANÁLISE DE EVENTOS" `
                    -Description "Lê logs recentes de System, Application e Defender." `
                    -Benefit "Ajuda a detectar falhas recorrentes, ruído operacional e sinais de segurança."
                if ($ok) { Show-EventsScreen }
            }
            "6"  {
                $ok = Show-ActionIntro `
                    -Title "SERVIÇOS DE TERCEIROS" `
                    -Description "Lista serviços não Microsoft e destaca carga operacional adicional." `
                    -Benefit "Ajuda a identificar softwares que aumentam consumo e superfície de risco."
                if ($ok) { Show-ServicesScreen }
            }
            "7"  {
                $ok = Show-ActionIntro `
                    -Title "TAREFAS AGENDADAS" `
                    -Description "Lista tarefas agendadas e sinaliza itens não Microsoft para revisão." `
                    -Benefit "Ajuda a identificar persistência desnecessária ou automações legadas."
                if ($ok) { Show-TasksScreen }
            }
            "8"  { Show-StartupManager }
            "9"  { Invoke-ReportsOnly }
            "10" { Invoke-Rollback }
            "11" { Show-WhitelistManager }
            "12" { Show-ConfigScreen }
            "0"  { $global:AppState.ContinueRunning = $false }
            default {}
        }
    } while ($global:AppState.ContinueRunning)
}

# --------------------------------------------------------------------------------------------------
# STARTUP
# --------------------------------------------------------------------------------------------------
Apply-WindowsAwareDefaults
Write-Log "Aplicação iniciada." "OK"
Show-MainMenu

Show-GlobalHeader -Title "ENCERRANDO"
Write-Host ("Log salvo em: " + $global:AppState.LogFile) -ForegroundColor Green
Write-Host ("Exportações em: " + $global:AppState.ExportDir) -ForegroundColor Green
