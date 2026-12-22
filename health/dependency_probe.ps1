# No param() block on purpose: Syncro injects Script Variables as plain assignments at the
# top of the script, which would push param() off the first line and break it.
# Optional Syncro variables:
#   Action  Start | Status | Report | Stop   (default Status)
#   Share   extra UNC path to time a directory listing on, e.g. \\HBL-SRV01\Daten (Start)
#   From, To  time window for Report, "yyyy-MM-dd HH:mm" (default: last 60 minutes, max 24 h)
if (-not $Action) { $Action = "Status" }
if (-not $Share)  { $Share = "" }
if (-not $From)   { $From = "" }
if (-not $To)     { $To = "" }

# Why: on HBL-SRV02 all users see every program stall now and then (Outlook switching
# accounts, Word opening) while the mouse keeps moving and CPU, disk and memory are idle
# (Zabbix and a per-second perf log agree). Then the programs are waiting on something
# outside the VM: name resolution, the domain controller, the file server or Microsoft 365.
# A single test only shows "works right now"; this times those dependencies every 5 s in
# the background and keeps the slow moments with their time.
#
# Start  : detects DC, DNS servers and default gateway, writes the probe loop to
#          C:\ProgramData\ITFactory\DependencyProbe\ and runs it as scheduled task
#          "ITF_DependencyProbe" (SYSTEM, at startup and right now). One CSV per day
#          (~2 MB), kept 14 days.
# Status : task state, last sample, files.
# Report : From..To: missing rounds (probe itself hung), median/p95/max/failures per check,
#          and every round in which a check was slow or failed, with the slow checks.
# Stop   : removes the task, keeps the CSVs.
#
# Checks per round (each with a 3 s timeout, -1 = failed/timed out):
#   dns_<server>_int  A record of the AD domain from every configured DNS server
#   dns_ext           outlook.office365.com via the first DNS server
#   ldap / kerberos   TCP connect to the DC on 389 / 88
#   smb_netlogon      directory listing of \\<DC>\NETLOGON (plus smb_share if Share is set)
#   tls_outlook / tls_login  TCP + TLS 1.2 handshake to outlook.office365.com /
#                     login.microsoftonline.com (Outlook, Office licensing and sign-in)
#   ping_gw / ping_inet  ICMP to the default gateway / 1.1.1.1
# Runs as SYSTEM. Diagnostic tool: exit 1 only on errors, no Rmm-Alert.

if ($env:SyncroModule) { Import-Module $env:SyncroModule -DisableNameChecking }

$name    = "ITF_DependencyProbe"
$dataDir = Join-Path $env:ProgramData "ITFactory\DependencyProbe"
$loop    = Join-Path $dataDir "probe-loop.ps1"
$cfgPath = Join-Path $dataDir "config.json"

if ($Action -notin @("Start", "Status", "Report", "Stop")) {
    Write-Host "ERROR: invalid Action '$Action' (allowed: Start, Status, Report, Stop)"
    exit 1
}

# Slow above (ms). Failures (-1) always count.
$thresholds = @{ dns = 300; ldap = 300; kerberos = 300; smb = 500; tls = 1500; ping_gw = 50; ping_inet = 200 }
function Get-Threshold([string]$Column) {
    foreach ($k in @('ping_gw', 'ping_inet', 'kerberos', 'ldap', 'dns', 'smb', 'tls')) { if ($Column -like "$k*") { return $thresholds[$k] } }
    500
}

# The loop that runs in the scheduled task. Kept free of Syncro dependencies.
$loopCode = @'
$dir = Split-Path -Parent $MyInvocation.MyCommand.Path
$cfg = Get-Content (Join-Path $dir "config.json") -Raw | ConvertFrom-Json

function Time-It([scriptblock]$Block) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try { & $Block | Out-Null; [int]$sw.ElapsedMilliseconds } catch { -1 }
}
function Connect-Tcp([string]$HostName, [int]$Port) {
    $c = New-Object Net.Sockets.TcpClient
    $c.ReceiveTimeout = 3000; $c.SendTimeout = 3000
    $ar = $c.BeginConnect($HostName, $Port, $null, $null)
    if (-not $ar.AsyncWaitHandle.WaitOne(3000)) { $c.Close(); throw "timeout" }
    $c.EndConnect($ar)
    $c
}
function Test-Tls([string]$HostName) {
    $c = Connect-Tcp $HostName 443
    try {
        $ssl = New-Object Net.Security.SslStream($c.GetStream(), $false)
        $ssl.AuthenticateAsClient($HostName, $null, [Security.Authentication.SslProtocols]::Tls12, $false)
        $ssl.Dispose()
    } finally { $c.Close() }
}
function Ping-Ms([string]$Ip) {
    $r = (New-Object Net.NetworkInformation.Ping).Send($Ip, 1000)
    if ($r.Status -eq 'Success') { [int]$r.RoundtripTime } else { -1 }
}
function Resolve-Ms([string]$Name, [string]$Server) {
    Time-It { Resolve-DnsName $Name -Server $Server -Type A -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop }
}

$columns = @('time')
foreach ($s in $cfg.DnsServers) { $columns += "dns_$($s)_int" }
$columns += @('dns_ext', 'ldap', 'kerberos', 'smb_netlogon')
if ($cfg.Share) { $columns += 'smb_share' }
$columns += @('tls_outlook', 'tls_login', 'ping_gw', 'ping_inet')

while ($true) {
    $now = Get-Date
    $row = @($now.ToString('yyyy-MM-dd HH:mm:ss'))
    foreach ($s in $cfg.DnsServers) { $row += Resolve-Ms $cfg.Domain $s }
    $row += Resolve-Ms 'outlook.office365.com' $cfg.DnsServers[0]
    $row += Time-It { (Connect-Tcp $cfg.DC 389).Close() }
    $row += Time-It { (Connect-Tcp $cfg.DC 88).Close() }
    $row += Time-It { [IO.Directory]::EnumerateFileSystemEntries("\\$($cfg.DC)\NETLOGON") | Select-Object -First 1 }
    if ($cfg.Share) { $row += Time-It { [IO.Directory]::EnumerateFileSystemEntries($cfg.Share) | Select-Object -First 1 } }
    $row += Time-It { Test-Tls 'outlook.office365.com' }
    $row += Time-It { Test-Tls 'login.microsoftonline.com' }
    $gwMs = -1
    if ($cfg.Gateway) { $gwMs = Ping-Ms $cfg.Gateway }
    $row += $gwMs
    $row += Ping-Ms '1.1.1.1'

    $file = Join-Path $dir ("probe_{0}.csv" -f $now.ToString('yyyy-MM-dd'))
    if (-not (Test-Path $file)) {
        Set-Content -Path $file -Value ($columns -join ';') -Encoding ASCII
        Get-ChildItem $dir -Filter 'probe_*.csv' | Where-Object LastWriteTime -lt (Get-Date).AddDays(-14) | Remove-Item -Force -ErrorAction SilentlyContinue
    }
    Add-Content -Path $file -Value ($row -join ';') -Encoding ASCII

    # Next round on the next 5 s mark; a hung round just shows up as a missing row.
    $wait = 5000 - ([int]((Get-Date) - $now).TotalMilliseconds)
    if ($wait -gt 0) { Start-Sleep -Milliseconds $wait }
}
'@

function Show-Status {
    Write-Host "=== $name on $env:COMPUTERNAME ==="
    $task = Get-ScheduledTask -TaskName $name -TaskPath "\" -ErrorAction SilentlyContinue
    Write-Host "  Task: $(if ($task) { $task.State } else { 'missing' })"
    if (Test-Path $cfgPath) { Write-Host "  Config: $((Get-Content $cfgPath -Raw) -replace '\s+', ' ')" }
    $files = @(Get-ChildItem $dataDir -Filter 'probe_*.csv' -ErrorAction SilentlyContinue | Sort-Object Name)
    foreach ($f in $files) { Write-Host ("  {0}  {1:N0} KB" -f $f.Name, ($f.Length / 1KB)) }
    if ($files) {
        $last = Get-Content $files[-1].FullName -Tail 1
        Write-Host "  Last row: $last"
    }
}

switch ($Action) {

"Start" {
    New-Item -ItemType Directory -Path $dataDir -Force | Out-Null
    $domain = (Get-CimInstance Win32_ComputerSystem).Domain
    $dc = try { [DirectoryServices.ActiveDirectory.Domain]::GetComputerDomain().FindDomainController().Name } catch { $null }
    if (-not $dc) {
        $line = (& nltest.exe /dsgetdc:$domain 2>&1 | Select-String '\\\\') | Select-Object -First 1
        if ($line -match '\\\\([^\s]+)') { $dc = $Matches[1] }
    }
    if (-not $dc) { Write-Host "ERROR: no domain controller found for '$domain'"; exit 1 }
    $dns = @((Get-DnsClientServerAddress -AddressFamily IPv4).ServerAddresses | Where-Object { $_ } | Select-Object -Unique)
    if (-not $dns) { Write-Host "ERROR: no DNS servers configured"; exit 1 }
    $gw = (Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Sort-Object RouteMetric | Select-Object -First 1).NextHop

    [pscustomobject]@{ Domain = $domain; DC = $dc; DnsServers = $dns; Gateway = $gw; Share = $Share } |
        ConvertTo-Json | Set-Content -Path $cfgPath -Encoding ASCII
    Set-Content -Path $loop -Value $loopCode -Encoding ASCII

    Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
    $taskAction = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$loop`""
    $settings   = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -StartWhenAvailable `
                      -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    $principal  = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
    Register-ScheduledTask -TaskName $name -Action $taskAction -Trigger (New-ScheduledTaskTrigger -AtStartup) -Settings $settings `
        -Principal $principal -Description "IT Factory: dependency probe every 5 s (health/dependency_probe.ps1)" -Force | Out-Null
    Start-ScheduledTask -TaskName $name

    Write-Host "Started. Domain $domain, DC $dc, DNS $($dns -join ', '), gateway $gw$(if ($Share) { ", share $Share" })"
    Start-Sleep -Seconds 12
    Show-Status
    exit 0
}

"Status" { Show-Status; exit 0 }

"Stop" {
    Stop-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
    Write-Host "Task removed. CSVs kept in $dataDir."
    Show-Status
    exit 0
}

"Report" {
    $fmt = 'yyyy-MM-dd HH:mm'; $culture = [Globalization.CultureInfo]::InvariantCulture
    try {
        $end   = if ($To)   { [datetime]::ParseExact($To,   $fmt, $culture) } else { Get-Date }
        $start = if ($From) { [datetime]::ParseExact($From, $fmt, $culture) } else { $end.AddMinutes(-60) }
    } catch { Write-Host "ERROR: From/To must look like 2026-12-22 09:45"; exit 1 }
    if (($end - $start).TotalHours -gt 24) { Write-Host "ERROR: window longer than 24 h"; exit 1 }

    $rows = @()
    for ($d = $start.Date; $d -le $end.Date; $d = $d.AddDays(1)) {
        $f = Join-Path $dataDir ("probe_{0}.csv" -f $d.ToString('yyyy-MM-dd'))
        if (Test-Path $f) { $rows += @(Import-Csv $f -Delimiter ';') }
    }
    $rows = @($rows | Where-Object { $t = [datetime]::ParseExact($_.time, 'yyyy-MM-dd HH:mm:ss', $culture); $t -ge $start -and $t -le $end })
    Write-Host "=== Dependency probe $env:COMPUTERNAME  $($start.ToString('yyyy-MM-dd HH:mm')) .. $($end.ToString('yyyy-MM-dd HH:mm')) ==="
    if (-not $rows) { Write-Host "No rows in this window (probe not running then?)."; exit 1 }

    # Expected rounds between the first and the last row, so a window reaching past the
    # recording (before Start, into the future) does not count as missing.
    $first = [datetime]::ParseExact($rows[0].time, 'yyyy-MM-dd HH:mm:ss', $culture)
    $last  = [datetime]::ParseExact($rows[-1].time, 'yyyy-MM-dd HH:mm:ss', $culture)
    $expected = [int](($last - $first).TotalSeconds / 5) + 1
    Write-Host "Rounds: $($rows.Count) of ~$expected expected$(if ($rows.Count -lt $expected * 0.95) { '  <- missing rounds: the probe itself hung or was not running' })"

    $cols = @($rows[0].PSObject.Properties.Name | Where-Object { $_ -ne 'time' })
    Write-Host ""
    Write-Host "--- Per check (ms; -1 = failed/timeout) ---"
    $cols | ForEach-Object {
        $c = $_
        $vals = @($rows | ForEach-Object { [int]$_.$c })
        $ok = @($vals | Where-Object { $_ -ge 0 } | Sort-Object)
        $thr = Get-Threshold $c
        [pscustomobject]@{
            Check    = $c
            Median   = if ($ok) { $ok[[int][math]::Floor(($ok.Count - 1) * 0.5)] } else { '-' }
            P95      = if ($ok) { $ok[[int][math]::Floor(($ok.Count - 1) * 0.95)] } else { '-' }
            Max      = if ($ok) { $ok[-1] } else { '-' }
            Failed   = @($vals | Where-Object { $_ -lt 0 }).Count
            Limit    = $thr
            Slower   = @($vals | Where-Object { $_ -gt $thr }).Count
        }
    } | Format-Table -AutoSize | Out-String -Width 200 | Write-Host

    Write-Host "--- Rounds with a slow or failed check ---"
    $bad = foreach ($r in $rows) {
        $hits = foreach ($c in $cols) {
            $v = [int]$r.$c
            if ($v -lt 0) { "$c FAIL" } elseif ($v -gt (Get-Threshold $c)) { "$c ${v}ms" }
        }
        if ($hits) { "{0}  {1}" -f $r.time.Substring(11), ($hits -join ', ') }
    }
    $bad = @($bad)
    if (-not $bad.Count) { Write-Host "None." }
    else {
        $bad | Select-Object -First 80 | ForEach-Object { Write-Host $_ }
        if ($bad.Count -gt 80) { Write-Host "... $($bad.Count - 80) more, narrow the window." }
    }
    exit 0
}
}
