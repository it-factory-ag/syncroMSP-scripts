# No param() block on purpose: Syncro injects Script Variables as plain assignments at the
# top of the script, which would push param() off the first line and break it.
# Optional Syncro variables:
#   Action          Start | Status | Report | Stop   (default Status)
#   IntervalSeconds sample interval for Start (default 1)
#   MaxSizeMB       size of the circular log for Start (default 4000, max 4000: logman start
#                   fails with "log file could not be created" at 4096, seen on Server 2019)
#   From, To        time window for Report, "yyyy-MM-dd HH:mm" (default: last 20 minutes; a 20 min window takes a few minutes to analyse)
if (-not $Action)          { $Action = "Status" }
if (-not $IntervalSeconds) { $IntervalSeconds = 1 }
if (-not $MaxSizeMB)       { $MaxSizeMB = 4000 }
if ([int]$MaxSizeMB -gt 4000) { $MaxSizeMB = 4000 }
if (-not $From)            { $From = "" }
if (-not $To)              { $To = "" }

# Why: users report short freezes on a server (seconds to a minute) where "everything is
# slow". Monitoring with 1-5 minute averages (Zabbix, Proxmox graphs) flattens those out.
# This records the important Windows counters every second into a circular log, so after
# a reported freeze we can see what happened in exactly that second: CPU per process, disk
# latency, memory, network.
#
# Start  : creates the data collector "ITF_PerfRecorder" (logman, built into Windows, no
#          install) writing to C:\ProgramData\ITFactory\PerfRecorder\*.blg, circular with
#          MaxSizeMB (at 1 s roughly 1-2 GB per day on a terminal server, depends on the
#          number of processes), plus a scheduled task that restarts it after a reboot.
# Status : collector state, log size, oldest/newest sample, free disk space.
# Report : for From..To: peaks per second (CPU, queue, disk latency, memory, paging),
#          grouped into intervals with the top processes by CPU and I/O, plus warnings and
#          errors from the System/Application event logs (e.g. 1002 Application Hang).
# Stop   : removes the collector and the task. The .blg files stay for later analysis;
#          delete C:\ProgramData\ITFactory\PerfRecorder by hand when done.
#
# The .blg also opens in Performance Monitor (perfmon /sys -> open log file) on any PC.
# Counter names are translated to the OS language (a German Windows does not accept the
# English names in logman). Runs as SYSTEM. Exit 1 on errors, no Rmm-Alert (diagnostic tool).

if ($env:SyncroModule) { Import-Module $env:SyncroModule -DisableNameChecking }

$name    = "ITF_PerfRecorder"
$dataDir = Join-Path $env:ProgramData "ITFactory\PerfRecorder"
$cores   = [int]$env:NUMBER_OF_PROCESSORS

if ($Action -notin @("Start", "Status", "Report", "Stop")) {
    Write-Host "ERROR: invalid Action '$Action' (allowed: Start, Status, Report, Stop)"
    exit 1
}

# English counter paths. Key = short name used in the report.
$systemCounters = [ordered]@{
    CpuTotal    = '\Processor(_Total)\% Processor Time'
    CpuPriv     = '\Processor(_Total)\% Privileged Time'
    CpuIntr     = '\Processor(_Total)\% Interrupt Time'
    ProcQueue   = '\System\Processor Queue Length'
    CtxSwitch   = '\System\Context Switches/sec'
    MemAvailMB  = '\Memory\Available MBytes'
    Pages       = '\Memory\Pages/sec'
    Committed   = '\Memory\Committed Bytes'
    DiskRead    = '\PhysicalDisk(*)\Avg. Disk sec/Read'
    DiskWrite   = '\PhysicalDisk(*)\Avg. Disk sec/Write'
    DiskQueue   = '\PhysicalDisk(*)\Current Disk Queue Length'
    DiskIOPS    = '\PhysicalDisk(*)\Disk Transfers/sec'
    DiskBytes   = '\PhysicalDisk(*)\Disk Bytes/sec'
    NetBytes    = '\Network Interface(*)\Bytes Total/sec'
    NetOutQueue = '\Network Interface(*)\Output Queue Length'
}
$processCounters = [ordered]@{
    ProcCpu = '\Process(*)\% Processor Time'
    ProcIO  = '\Process(*)\IO Data Bytes/sec'
}

# --- English -> local counter names via Perflib (009 = English, CurrentLanguage = OS) ---
function Get-PerflibTable([string]$Lang) {
    $raw = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Perflib\$Lang" -Name Counter).Counter
    $byIndex = @{}
    for ($i = 0; $i + 1 -lt $raw.Count; $i += 2) { $byIndex[[int]$raw[$i]] = $raw[$i + 1] }
    $byIndex
}
$enByIndex    = Get-PerflibTable "009"
$localByIndex = try { Get-PerflibTable "CurrentLanguage" } catch { $enByIndex }
$enToIndex = @{}
foreach ($k in $enByIndex.Keys) {
    $n = $enByIndex[$k]
    if (-not $enToIndex.ContainsKey($n)) { $enToIndex[$n] = @() }
    $enToIndex[$n] += $k
}
function Get-LocalName([string]$English) {
    foreach ($idx in ($enToIndex[$English] | Sort-Object)) {
        if ($localByIndex.ContainsKey($idx)) { return $localByIndex[$idx] }
    }
    $English
}
function ConvertTo-LocalPath([string]$Path) {
    if ($Path -notmatch '^\\([^\\(]+)(\([^)]*\))?\\(.+)$') { throw "bad counter path $Path" }
    "\$(Get-LocalName $Matches[1])$($Matches[2])\$(Get-LocalName $Matches[3])"
}

$localSystem  = [ordered]@{}; foreach ($k in $systemCounters.Keys)  { $localSystem[$k]  = ConvertTo-LocalPath $systemCounters[$k] }
$localProcess = [ordered]@{}; foreach ($k in $processCounters.Keys) { $localProcess[$k] = ConvertTo-LocalPath $processCounters[$k] }

function Get-Blg { @(Get-ChildItem $dataDir -Filter *.blg -ErrorAction SilentlyContinue | Sort-Object LastWriteTime) }

function Show-Status {
    Write-Host "=== $name on $env:COMPUTERNAME ==="
    $q = & logman.exe query $name 2>&1
    if ($LASTEXITCODE -eq 0) {
        # Header part only (state, output file, interval, size); the counter list follows after.
        $q | Where-Object { $_ -match ':\s' } | Select-Object -First 12 | ForEach-Object { Write-Host "  $_" }
    } else {
        Write-Host "  Collector not configured."
    }
    # TaskPath "\": logman registers its own task under \Microsoft\Windows\PLA\ with the same name.
    $task = Get-ScheduledTask -TaskName $name -TaskPath "\" -ErrorAction SilentlyContinue
    Write-Host "  Startup task: $(if ($task) { $task.State } else { 'missing' })"
    foreach ($f in Get-Blg) {
        Write-Host ("  {0}  {1:N0} MB  last write {2:yyyy-MM-dd HH:mm:ss}" -f $f.Name, ($f.Length / 1MB), $f.LastWriteTime)
    }
    $drive = Get-PSDrive ($env:ProgramData.Substring(0, 1))
    Write-Host ("  Free on {0}: {1:N1} GB" -f $drive.Name, ($drive.Free / 1GB))
}

switch ($Action) {

"Start" {
    New-Item -ItemType Directory -Path $dataDir -Force | Out-Null
    $drive = Get-PSDrive ($env:ProgramData.Substring(0, 1))
    if ($drive.Free / 1MB -lt ([int]$MaxSizeMB * 3)) {
        Write-Host ("ERROR: only {0:N1} GB free on {1}:, need 3 x MaxSizeMB ({2} MB). Lower MaxSizeMB." -f ($drive.Free / 1GB), $drive.Name, $MaxSizeMB)
        exit 1
    }

    # Check every translated path once; a missing object would make logman log nothing for it.
    $all = @($localSystem.Values) + @($localProcess.Values)
    $ok = @()
    # Checked against the counter set definition, not by sampling: sampling \Process(*) on a
    # terminal server throws as soon as one process exits during the read (seen on HBL-SRV02).
    foreach ($p in $all) {
        $object = ($p -split '\\')[1] -replace '\(.*$', ''
        $set = Get-Counter -ListSet $object -ErrorAction SilentlyContinue | Select-Object -First 1
        # Instances normalised on both sides: (_Total), (*) -> (*).
        $norm  = $p -replace '\([^)]*\)', '(*)'
        $known = @($set.Paths) | Where-Object { $_ -and ($_ -replace '\([^)]*\)', '(*)') -eq $norm }
        if ($known) { $ok += $p } else { Write-Host "WARNING: counter not available, skipped: $p" }
    }
    if (-not $ok.Count) { Write-Host "ERROR: no counter available"; exit 1 }

    $cfg = Join-Path $dataDir "counters.txt"
    $ok | Set-Content -Path $cfg -Encoding Unicode

    & logman.exe stop $name 2>&1 | Out-Null
    & logman.exe delete $name 2>&1 | Out-Null
    # A recreated collector counts from perf_000001 again and would overwrite older logs:
    # move them to archive\<timestamp> first (Report reads only the top folder).
    $old = Get-Blg
    if ($old) {
        $arch = Join-Path $dataDir ("archive\" + (Get-Date -Format 'yyyyMMdd-HHmmss'))
        New-Item -ItemType Directory -Path $arch -Force | Out-Null
        $old | Move-Item -Destination $arch -Force -ErrorAction SilentlyContinue
        Write-Host "Previous logs moved to $arch"
    }
    $interval = [TimeSpan]::FromSeconds([int]$IntervalSeconds).ToString()
    $out = & logman.exe create counter $name -cf $cfg -si $interval -f bincirc -max ([int]$MaxSizeMB) -o (Join-Path $dataDir "perf") -ow 2>&1
    if ($LASTEXITCODE -ne 0) { Write-Host "ERROR: logman create failed: $out"; exit 1 }
    $out = & logman.exe start $name 2>&1
    if ($LASTEXITCODE -ne 0) { Write-Host "ERROR: logman start failed: $out"; exit 1 }

    # Data collectors do not start again after a reboot on their own.
    $taskAction  = New-ScheduledTaskAction -Execute "$env:WINDIR\System32\logman.exe" -Argument "start $name"
    $taskTrigger = New-ScheduledTaskTrigger -AtStartup
    $principal   = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
    Register-ScheduledTask -TaskName $name -Action $taskAction -Trigger $taskTrigger -Principal $principal `
        -Description "IT Factory: restart performance recorder after boot (health/perf_recorder.ps1)" -Force | Out-Null

    Write-Host "Started: $($ok.Count) counters every $IntervalSeconds s, circular max $MaxSizeMB MB."
    Show-Status
    exit 0
}

"Status" {
    Show-Status
    exit 0
}

"Stop" {
    & logman.exe stop $name 2>&1 | Out-Null
    & logman.exe delete $name 2>&1 | Out-Null
    Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
    Write-Host "Collector and startup task removed. Logs kept in $dataDir."
    Show-Status
    exit 0
}

"Report" {
    $fmt = 'yyyy-MM-dd HH:mm'
    $culture = [Globalization.CultureInfo]::InvariantCulture
    try {
        $end   = if ($To)   { [datetime]::ParseExact($To,   $fmt, $culture) } else { Get-Date }
        $start = if ($From) { [datetime]::ParseExact($From, $fmt, $culture) } else { $end.AddMinutes(-20) }
    } catch {
        Write-Host "ERROR: From/To must look like 2026-12-11 09:45"
        exit 1
    }
    if (($end - $start).TotalMinutes -gt 120) {
        Write-Host "ERROR: window longer than 120 minutes; narrow it around the reported freeze."
        exit 1
    }
    $files = Get-Blg
    if (-not $files) { Write-Host "ERROR: no .blg in $dataDir (Action=Start first)"; exit 1 }

    Write-Host "=== Report $env:COMPUTERNAME  $($start.ToString('yyyy-MM-dd HH:mm:ss')) .. $($end.ToString('HH:mm:ss'))  ($cores logical CPUs) ==="

    $wanted   = @($localSystem.Values) + @($localProcess.Values) | ForEach-Object { "\\$env:COMPUTERNAME$_" }
    $sysOnly  = @($localSystem.Values) | ForEach-Object { "\\$env:COMPUTERNAME$_" }

    # Every (re)start of the collector begins a new perf_NNNNNN.blg. A file covers the time
    # from its creation until the next file was created (the newest one until now). Only
    # files overlapping the window are read, one by one: Import-Counter over all files at
    # once failed with c0000bf7 (PDH_BINARY_LOG_CORRUPT) on HBL-SRV02. The file being written
    # The file being written cannot be read, not even as a copy (c0000bf7 on HBL-SRV02, a
    # circular log is only complete once closed). If the window reaches into it, the
    # collector is stopped for a moment, the closed file copied and the collector started
    # again; that starts the next perf_NNNNNN.blg and loses about two seconds of samples.
    $files = @($files | Sort-Object Name)
    $tmp = Join-Path $env:TEMP "ITF_PerfReport"
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    $precopied = @{}
    # The file being written, as logman reports it. Not derived from the numbers: Action=Start
    # recreates the collector, which then counts from perf_000001 again (seen on HBL-SRV02).
    $activePath = $null
    $q = & logman.exe query $name 2>&1 | Out-String
    if ($q -match '([A-Za-z]:\\[^\r\n]*?\.blg)') { $activePath = $Matches[1].Trim() }
    $active = if ($activePath) { $files | Where-Object { $_.FullName -eq $activePath } | Select-Object -First 1 }
    if ($active) {
        & logman.exe stop $name 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) {
            Start-Sleep -Seconds 2
            try {
                Copy-Item $active.FullName (Join-Path $tmp $active.Name) -Force -ErrorAction Stop
                $precopied[$active.Name] = $true
            } catch { Write-Host "WARNING: cannot copy $($active.Name): $($_.Exception.Message)" }
            $out = & logman.exe start $name 2>&1
            if ($LASTEXITCODE -ne 0) { Write-Host "WARNING: collector did not start again: $out  -> run Action=Start" }
            else { Write-Host "Collector restarted to close $($active.Name) for reading (about 2 s without samples)." }
        }
    } else {
        Write-Host "WARNING: collector not running or its output file not found (logman query: '$activePath')."
    }
    $sets = @()
    for ($i = 0; $i -lt $files.Count; $i++) {
        $f = $files[$i]
        $isActive = $active -and $f.FullName -eq $active.FullName
        # Closed files: creation .. last write (a reused file name keeps its old creation
        # time, which only widens the range; Import-Counter filters by time anyway).
        $coverFrom = $f.CreationTime
        $coverTo   = if ($isActive) { Get-Date } else { $f.LastWriteTime.AddMinutes(1) }
        if (-not $isActive -and ($coverFrom -gt $end -or $coverTo -lt $start)) { continue }
        $copy = Join-Path $tmp $f.Name
        if (-not $precopied.ContainsKey($f.Name)) {
            try { Copy-Item $f.FullName $copy -Force -ErrorAction Stop } catch { Write-Host "WARNING: cannot copy $($f.Name): $($_.Exception.Message)"; continue }
        }
        Write-Host ("Reading {0} ({1:N0} MB, {2:yyyy-MM-dd HH:mm} .. {3:yyyy-MM-dd HH:mm})" -f $f.Name, ((Get-Item $copy).Length / 1MB), $coverFrom, $coverTo)
        $got = $null
        try {
            $got = Import-Counter -Path $copy -Counter $wanted -StartTime $start -EndTime $end -ErrorAction Stop
        } catch {
            # Files recorded before the process counters were added: retry without them.
            try {
                $got = Import-Counter -Path $copy -Counter $sysOnly -StartTime $start -EndTime $end -ErrorAction Stop
                Write-Host "  (no process counters in this file)"
            } catch {
                Write-Host "WARNING: cannot read $($f.Name): $($_.Exception.Message)"
            }
        }
        if ($got) { $sets += @($got) }
    }
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    if (-not $sets.Count) { Write-Host "No samples in this window (recorder not running then, or file unreadable, see warnings)."; exit 1 }
    $sets = @($sets | Sort-Object Timestamp)
    Write-Host "Samples: $(@($sets).Count)  ($($sets[0].Timestamp.ToString('HH:mm:ss')) .. $($sets[-1].Timestamp.ToString('HH:mm:ss')))"

    # Map localized counter name (last path part, lower case) -> short key.
    $keyOf = @{}
    foreach ($k in $localSystem.Keys)  { $keyOf[($localSystem[$k]  -split '\\')[-1].ToLower() + '|' + ($localSystem[$k]  -split '\\')[1].Split('(')[0].ToLower()] = $k }
    foreach ($k in $localProcess.Keys) { $keyOf[($localProcess[$k] -split '\\')[-1].ToLower() + '|' + ($localProcess[$k] -split '\\')[1].Split('(')[0].ToLower()] = $k }

    $rows = foreach ($set in $sets) {
        $r = [ordered]@{ Time = $set.Timestamp; CpuTotal = 0; CpuPriv = 0; CpuIntr = 0; ProcQueue = 0; CtxSwitch = 0
                         MemAvailMB = 0; Pages = 0; Committed = 0; DiskLatMs = 0; DiskQueue = 0; DiskIOPS = 0; DiskMBs = 0
                         NetMBs = 0; NetOutQueue = 0; Procs = @() }
        $procCpu = @{}; $procIO = @{}
        foreach ($s in $set.CounterSamples) {
            $parts = $s.Path -split '\\'
            $obj = $parts[3].Split('(')[0].ToLower()
            $key = $keyOf[$parts[-1].ToLower() + '|' + $obj]
            $inst = $s.InstanceName
            switch ($key) {
                'DiskRead'  { if ($inst -ne '_total') { $r.DiskLatMs = [math]::Max($r.DiskLatMs, $s.CookedValue * 1000) } }
                'DiskWrite' { if ($inst -ne '_total') { $r.DiskLatMs = [math]::Max($r.DiskLatMs, $s.CookedValue * 1000) } }
                'DiskQueue' { if ($inst -eq '_total') { $r.DiskQueue = $s.CookedValue } }
                'DiskIOPS'  { if ($inst -eq '_total') { $r.DiskIOPS  = $s.CookedValue } }
                'DiskBytes' { if ($inst -eq '_total') { $r.DiskMBs   = $s.CookedValue / 1MB } }
                'NetBytes'    { $r.NetMBs += $s.CookedValue / 1MB }
                'NetOutQueue' { $r.NetOutQueue = [math]::Max($r.NetOutQueue, $s.CookedValue) }
                'ProcCpu' { if ($inst -notin @('_total', 'idle')) { $procCpu[$inst] = $s.CookedValue / $cores } }
                'ProcIO'  { if ($inst -notin @('_total', 'idle')) { $procIO[$inst]  = $s.CookedValue } }
                { $_ -in @('CpuTotal','CpuPriv','CpuIntr','ProcQueue','CtxSwitch','MemAvailMB','Pages','Committed') } { $r[$key] = $s.CookedValue }
            }
        }
        $r.TopCpu = ($procCpu.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 5 | Where-Object { $_.Value -ge 2 } |
            ForEach-Object { "{0} {1:N0}%" -f $_.Key, $_.Value }) -join ', '
        $r.TopIO  = ($procIO.GetEnumerator()  | Sort-Object Value -Descending | Select-Object -First 3 | Where-Object { $_.Value -ge 1MB } |
            ForEach-Object { "{0} {1:N1} MB/s" -f $_.Key, ($_.Value / 1MB) }) -join ', '
        [pscustomobject]$r
    }

    # Gaps between samples: the whole VM (or the collector) did not run. A paused/stalled VM
    # (hypervisor, backup snapshot) looks exactly like a freeze to users and leaves no peak.
    Write-Host ""
    Write-Host "--- Gaps in sampling (> $(3 * [int]$IntervalSeconds) s without a sample) ---"
    $gaps = 0
    for ($i = 1; $i -lt @($rows).Count; $i++) {
        $d = ($rows[$i].Time - $rows[$i - 1].Time).TotalSeconds
        if ($d -gt 3 * [int]$IntervalSeconds) {
            Write-Host ("{0:HH:mm:ss} -> {1:HH:mm:ss}: {2:N0} s without sample" -f $rows[$i - 1].Time, $rows[$i].Time, $d)
            $gaps++
        }
    }
    if (-not $gaps) { Write-Host "None." }

    # Overview per minute (max values).
    Write-Host ""
    Write-Host "--- Per minute (max) ---"
    $rows | Group-Object { $_.Time.ToString('HH:mm') } | ForEach-Object {
        $g = $_.Group
        [pscustomobject]@{
            Minute     = $_.Name
            'CPU%'     = [math]::Round(($g | Measure-Object CpuTotal -Maximum).Maximum)
            Queue      = [math]::Round(($g | Measure-Object ProcQueue -Maximum).Maximum)
            'DiskMs'   = [math]::Round(($g | Measure-Object DiskLatMs -Maximum).Maximum)
            DiskQ      = [math]::Round(($g | Measure-Object DiskQueue -Maximum).Maximum, 1)
            'DiskMB/s' = [math]::Round(($g | Measure-Object DiskMBs -Maximum).Maximum, 1)
            'Pages/s'  = [math]::Round(($g | Measure-Object Pages -Maximum).Maximum)
            'FreeMB'   = [math]::Round(($g | Measure-Object MemAvailMB -Minimum).Minimum)
            'NetMB/s'  = [math]::Round(($g | Measure-Object NetMBs -Maximum).Maximum, 1)
        }
    } | Format-Table -AutoSize | Out-String -Width 200 | Write-Host

    # Seconds that look like a freeze; consecutive ones merged into intervals.
    $bad = @($rows | Where-Object {
        $_.CpuTotal -ge 85 -or $_.ProcQueue -ge (2 * $cores) -or $_.DiskLatMs -ge 50 -or
        $_.DiskQueue -ge 10 -or $_.MemAvailMB -lt 1024 -or $_.Pages -ge 2000 -or $_.CpuIntr -ge 15
    })
    Write-Host "--- Peak seconds (CPU>=85%, queue>=$(2*$cores), disk latency>=50 ms, disk queue>=10, free RAM<1 GB, pages/s>=2000, interrupt>=15%) ---"
    if (-not $bad.Count) {
        Write-Host "None in this window. If users froze here, the cause is likely outside this VM (Proxmox host, network, file server) or in a single app."
    } else {
        $intervals = @(); $cur = $null
        foreach ($b in $bad) {
            if ($cur -and ($b.Time - $cur.Last).TotalSeconds -le (3 * [int]$IntervalSeconds)) { $cur.Last = $b.Time; $cur.Rows += $b }
            else { $cur = [pscustomobject]@{ First = $b.Time; Last = $b.Time; Rows = @($b) }; $intervals += $cur }
        }
        foreach ($iv in ($intervals | Select-Object -First 40)) {
            $g = $iv.Rows
            $peak = $g | Sort-Object CpuTotal -Descending | Select-Object -First 1
            $disk = $g | Sort-Object DiskLatMs -Descending | Select-Object -First 1
            Write-Host ("{0:HH:mm:ss}-{1:HH:mm:ss} ({2} s): CPU max {3:N0}% (priv {4:N0}%, intr {5:N0}%), queue {6:N0}, disk {7:N0} ms / q {8:N1} / {9:N1} MB/s, free {10:N0} MB, pages/s {11:N0}" -f `
                $iv.First, $iv.Last, $g.Count, $peak.CpuTotal, $peak.CpuPriv, $peak.CpuIntr, ($g | Measure-Object ProcQueue -Maximum).Maximum,
                $disk.DiskLatMs, ($g | Measure-Object DiskQueue -Maximum).Maximum, ($g | Measure-Object DiskMBs -Maximum).Maximum,
                ($g | Measure-Object MemAvailMB -Minimum).Minimum, ($g | Measure-Object Pages -Maximum).Maximum)
            if ($peak.TopCpu) { Write-Host "    top CPU @ $($peak.Time.ToString('HH:mm:ss')): $($peak.TopCpu)" }
            if ($disk.TopIO)  { Write-Host "    top I/O @ $($disk.Time.ToString('HH:mm:ss')): $($disk.TopIO)" }
        }
        if ($intervals.Count -gt 40) { Write-Host "... $($intervals.Count - 40) more intervals, narrow the window." }
    }

    # Event logs in the window.
    Write-Host ""
    Write-Host "--- Warnings/errors System + Application ---"
    $events = @(Get-WinEvent -FilterHashtable @{ LogName = 'System', 'Application'; Level = 1, 2, 3; StartTime = $start; EndTime = $end } -ErrorAction SilentlyContinue)
    if (-not $events.Count) { Write-Host "None." }
    else {
        $events | Sort-Object TimeCreated | Select-Object -First 40 | ForEach-Object {
            $msg = ($_.Message -split "`r?`n")[0]
            if ($msg.Length -gt 140) { $msg = $msg.Substring(0, 140) + '...' }
            Write-Host ("{0:HH:mm:ss} {1,-11} {2,5} {3}: {4}" -f $_.TimeCreated, $_.LogName, $_.Id, $_.ProviderName, $msg)
        }
        if ($events.Count -gt 40) { Write-Host "... $($events.Count - 40) more." }
    }
    exit 0
}
}
