<#
Test-Persistence.ps1

Read-only hunt for attacker persistence on a Windows server or client: "has someone
settled in?". Built after NemesIIS (CVE-2026-142748), but not tied to one CVE: it looks
at the current state of the machine, not at exploit attempts.

Not run directly in Syncro: syncro_wrapper_persistence_check.ps1 is the thin wrapper to
paste into Scripting -> Scripts. Run as SYSTEM.

Checks (each prints its result as soon as it is done, with elapsed time):
   1. Logging health  - Security/System log cleared (1102/104), audit policy changes
                        (4719), process creation auditing (4688) stalled, IIS logging
                        stopped per site. Gaps here mean the other checks are all you have.
   2. Webshells       - script files (.aspx, .ashx, ...) in IIS webroots changed since
                        -Since: lone files (not part of a bulk update, i.e. a burst of
                        BulkMinFiles+ files without a gap over BurstGapMinutes) and files with
                        typical webshell code (Process.Start, Assembly.Load, ...).
   3. IIS modules     - native global modules outside inetsrv that are not validly signed.
   4. Services        - binary not validly signed, or interpreter with suspicious args;
                        services installed since -Since (System 7045).
   5. Scheduled tasks - non-Microsoft tasks running unsigned binaries or interpreters
                        with suspicious args.
   6. Autostart       - Run/RunOnce keys, Winlogon Shell/Userinit, IFEO debuggers,
                        accessibility binaries (sethc, utilman, ...) replaced.
   7. WMI             - event subscriptions other than the built-in SCM consumer.
   8. Accounts        - local administrators, local accounts with password set since
                        -Since (info only: LAPS rotates passwords too).
   9. Remote tools    - remote access / tunnel software installed since -Since and not
                        in -AllowedTools.
  10. Defender        - exclusions on staging folders, drive roots or executable types.
  11. Dropped files   - unsigned executables/scripts created since -Since in staging
                        folders (ProgramData, Users\Public, Windows\Temp, PerfLogs).
  12. Connections     - established connections to public IPs by interpreters, w3wp or
                        binaries from staging folders.

Verdict: CLEAN -> exit 0. REVIEW (findings) -> Rmm-Alert category "Persistence", exit 1.
Findings are leads, not proof: vendor software also installs unsigned tools now and then.
"CLEAN" means no traces found; fileless access through an unpatched web app leaves none.
The full report is written to C:\ProgramData\ITFactory\Persistence\ and uploaded to the
asset.

No local mock/test files: the script only reads, so the first real run is the test.
#>

param(
    # Start of the window: changes, installs and files from this date on are checked.
    # Empty = 90 days back. Format yyyy-MM-dd.
    [string]$Since = "",
    # Remote tools that are expected (regex on the product name), never a finding.
    [string]$AllowedTools = "Syncro|RepairTech|Kabuto|Splashtop|Bitdefender",
    # Known unsigned binaries (regex on the full path): never a finding for services/tasks/autostart.
    [string]$AllowedUnsigned = '\\Virtio-Win\\|\\Qemu-ga\\|\\Gladinet Cloud Enterprise\\monitor\\GladinetCloudMonitor\.exe$|\\_?hMailServer\\Bin\\hMailServer\.exe$|\\Npcap\\CheckStatus\.bat$',
    # The slow file checks stop at this total runtime, below Syncro's timeout.
    [int]$MaxRuntimeMinutes = 8,
    # "yes" = repair logging before the checks (the only part of this script that changes
    # anything): process creation auditing incl. command line (not on domain controllers:
    # a GPO would overwrite it), Security log at least 1 GB, IIS file logging per site.
    [string]$FixLogging = "no",
    # Webshell check: changed script files closer than this are one burst, and a burst
    # with at least BulkMinFiles files counts as a bulk update (info, no finding).
    [int]$BurstGapMinutes = 10,
    [int]$BulkMinFiles = 5
)

# Script version = git blob hash of this file (same as `git hash-object <file>`), no git needed.
# Matches the repo only when the file runs unmodified, i.e. as downloaded by the wrapper.
# Look it up in the repo with: git log --oneline --find-object=<hash>
$scriptVersion = & {
    try {
        $bytes  = [IO.File]::ReadAllBytes($PSCommandPath)
        $prefix = [Text.Encoding]::ASCII.GetBytes("blob $($bytes.Length)`0")
        $sha1   = [Security.Cryptography.SHA1]::Create()
        $sha1.TransformBlock($prefix, 0, $prefix.Length, $null, 0) | Out-Null
        $sha1.TransformFinalBlock($bytes, 0, $bytes.Length) | Out-Null
        (($sha1.Hash | ForEach-Object { $_.ToString("x2") }) -join "").Substring(0, 7)
    } catch { "unknown" }
}

Import-Module $env:SyncroModule -WarningAction SilentlyContinue

$sw = [Diagnostics.Stopwatch]::StartNew()
$budgetSec = $MaxRuntimeMinutes * 60
$sinceDate = if ($Since) { [datetime]::ParseExact($Since, 'yyyy-MM-dd', $null) } else { (Get-Date).Date.AddDays(-90) }
$findings  = New-Object System.Collections.Generic.List[string]
$report    = New-Object System.Collections.Generic.List[string]

function Out-Line([string]$text) { Write-Host $text; $report.Add($text) }
function Write-Step([string]$text) { Out-Line ("[{0:mm\:ss}] {1}" -f $sw.Elapsed, $text) }
function Add-Finding([string]$area, [string]$text) { $findings.Add("[$area] $text"); Out-Line "  FINDING [$area] $text" }
function Add-Info([string]$text) { $report.Add("  info: $text") }   # report file only, keeps Syncro output short
function Get-RemainingSec { [math]::Max(0, [int]($budgetSec - $sw.Elapsed.TotalSeconds)) }

# Paths an attacker can write to without admin rights or typically drops tools into.
$stagingPattern = '\\(Users\\Public|ProgramData|Windows\\Temp|PerfLogs|AppData|Temp)\\|^[A-Za-z]:\\[^\\]+\.(exe|dll|ps1|bat|vbs)$'
# Interpreters / LOLBins and arguments that hint at downloaded or obfuscated code.
$interpreterPattern = '\\(powershell|pwsh|cmd|mshta|wscript|cscript|rundll32|regsvr32|certutil|bitsadmin|msiexec)\.exe'
$suspiciousArgs = '-e(nc|ncodedcommand)?\s|FromBase64|\bIEX\b|Invoke-Expression|DownloadString|DownloadFile|Net\.WebClient|https?://|-w(indowstyle)?\s+h|javascript:|vbscript:|\\\\[0-9]{1,3}\.'

# Executable path from a command line: quoted, or unquoted up to the first .exe/.dll/...
function Get-ExePath([string]$cmd) {
    if (-not $cmd) { return $null }
    $cmd = [Environment]::ExpandEnvironmentVariables($cmd.Trim())
    $exe = if ($cmd -match '^"([^"]+)"') { $Matches[1] }
           elseif ($cmd -match '^([A-Za-z]:\\.*?\.(exe|dll|sys|bat|cmd|ps1|vbs|js|com|scr))(\s|,|$)') { $Matches[1] }
           else { ($cmd -split '\s')[0] }
    if ($exe -notmatch '\\') {
        # Bare name like "powershell.exe": resolve via PATH so signature and interpreter checks work.
        $resolved = Get-Command $exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($resolved) { return $resolved.Source }
    }
    return $exe
}

# Signature state of a file, cached: "Microsoft", "Signed:<CN>", "UNSIGNED", "MISSING".
$sigCache = @{}
function Get-SignState([string]$path) {
    if (-not $path) { return 'MISSING' }
    if ($sigCache.ContainsKey($path)) { return $sigCache[$path] }
    $state = if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { 'MISSING' } else {
        $sig = Get-AuthenticodeSignature -LiteralPath $path -ErrorAction SilentlyContinue
        if ($sig -and $sig.Status -eq 'Valid') {
            $cn = if ($sig.SignerCertificate.Subject -match 'CN="?([^,"]+)') { $Matches[1] } else { $sig.SignerCertificate.Subject }
            if ($cn -match '^Microsoft') { 'Microsoft' } else { "Signed:$cn" }
        } else { 'UNSIGNED' }
    }
    $sigCache[$path] = $state
    return $state
}

# Common rule for services, tasks and autostart entries.
function Test-Launch([string]$area, [string]$name, [string]$cmd) {
    $exe   = Get-ExePath $cmd
    $state = Get-SignState $exe
    if ($exe -match $interpreterPattern -and $cmd -match $suspiciousArgs) {
        Add-Finding $area "$name -> interpreter with suspicious arguments: $cmd"
    } elseif ($state -eq 'UNSIGNED' -and $exe -match $AllowedUnsigned) {
        Add-Info "$area $name [unsigned, allowed] $cmd"
    } elseif ($state -eq 'UNSIGNED' -and $exe -match '\.(bat|cmd)$' -and $exe -notmatch $stagingPattern) {
        # Batch files cannot carry a signature: only suspicious in staging folders.
        Add-Info "$area $name [batch, not signable] $cmd"
    } elseif ($state -eq 'UNSIGNED') {
        Add-Finding $area "$name -> unsigned binary$(if ($exe -match $stagingPattern) { ' in staging folder' }): $cmd"
    } elseif ($state -eq 'MISSING' -and $exe -match $stagingPattern) {
        Add-Finding $area "$name -> points to missing file in staging folder: $cmd"
    } else {
        Add-Info "$area $name [$state] $cmd"
    }
}

Out-Line "Version: $scriptVersion"
Out-Line "Host: $env:COMPUTERNAME | window since $($sinceDate.ToString('yyyy-MM-dd')) | budget $MaxRuntimeMinutes min"
Out-Line ""

# ---------------------------------------------------------------- 1. Logging health
Out-Line "--- 1. Logging health"
foreach ($q in @(
    @{ Log = 'Security'; Id = 1102; Text = 'Security log cleared' },
    @{ Log = 'System';   Id = 104;  Text = 'event log cleared' }
)) {
    $ev = @(Get-WinEvent -FilterHashtable @{ LogName = $q.Log; Id = $q.Id; StartTime = $sinceDate } -ErrorAction SilentlyContinue)
    foreach ($e in $ev) {
        # Which log and by whom: both events carry it in UserData.LogFileCleared.
        $lc = ([xml]$e.ToXml()).Event.UserData.LogFileCleared
        $chan = if ($lc.Channel) { $lc.Channel } else { $q.Log }
        Add-Finding 'Logging' "$($q.Text): '$chan' at $($e.TimeCreated.ToString('yyyy-MM-dd HH:mm')) by $($lc.SubjectDomainName)\$($lc.SubjectUserName)"
    }
}
$auditChanges = @(Get-WinEvent -FilterHashtable @{ LogName = 'Security'; Id = 4719; StartTime = $sinceDate } -ErrorAction SilentlyContinue)
if ($auditChanges.Count) { Out-Line "  audit policy changed $($auditChanges.Count)x since window start, last $($auditChanges[0].TimeCreated.ToString('yyyy-MM-dd HH:mm'))" }
# Process creation audit policy (GUID works on any UI language). /r = CSV, column 6 = setting;
# the setting text is localized, so "no auditing" is matched in English and German.
$procGuid = '{0CCE922B-69AE-11D9-BED3-505054503030}'
function Get-ProcAuditOn {
    $row = @(auditpol /get /subcategory:$procGuid /r 2>$null | Where-Object { $_ -match [regex]::Escape($procGuid) }) | Select-Object -First 1
    if (-not $row) { return $null }
    $setting = ($row -split ',')[5]
    return ($setting -notmatch 'No Auditing|Keine')
}
$isDC = (Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue).DomainRole -ge 4
$cmdLineOn = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System\Audit' -ErrorAction SilentlyContinue).ProcessCreationIncludeCmdLine_Enabled -eq 1
$procAuditOn = Get-ProcAuditOn
if ($FixLogging -eq 'yes') {
    if ($isDC) {
        Out-Line "  FIX skipped: domain controller, set 'Audit Process Creation' + 'Include command line' in the Default Domain Controllers Policy (GPO)"
    } else {
        if (-not $procAuditOn) { auditpol /set /subcategory:$procGuid /success:enable | Out-Null; $procAuditOn = Get-ProcAuditOn; Out-Line "  FIX process creation auditing enabled: $procAuditOn" }
        if (-not $cmdLineOn) {
            # Create the key only if missing: New-Item -Force on an existing key would wipe its values.
            $auditKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System\Audit'
            if (-not (Test-Path $auditKey)) { New-Item $auditKey -ErrorAction SilentlyContinue | Out-Null }
            New-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System\Audit' -Name ProcessCreationIncludeCmdLine_Enabled -Value 1 -PropertyType DWord -Force | Out-Null
            $cmdLineOn = $true; Out-Line "  FIX command line in 4688 enabled"
        }
    }
    try {
        $sl = Get-WinEvent -ListLog Security -ErrorAction Stop
        if ($sl.MaximumSizeInBytes -lt 1GB) { wevtutil sl Security /ms:1073741824 /rt:false | Out-Null; Out-Line "  FIX Security log max size $([math]::Round($sl.MaximumSizeInBytes/1MB)) MB -> 1024 MB, overwrite as needed" }
    } catch { Out-Line "  FIX Security log size failed: $($_.Exception.Message)" }
}
Out-Line "  process creation audit policy: $(if ($null -eq $procAuditOn) { 'unknown' } elseif ($procAuditOn) { 'on' } else { 'OFF' }) | command line: $(if ($cmdLineOn) { 'on' } else { 'off' })$(if ($isDC) { ' | domain controller: set via GPO' })"
if ($procAuditOn -eq $false) { Add-Finding 'Logging' "process creation auditing is off: no record of what a web server process started (fix: FixLogging=yes$(if ($isDC) { ', on a DC via GPO' }))" }
try {
    $last4688 = Get-WinEvent -FilterHashtable @{ LogName = 'Security'; Id = 4688 } -MaxEvents 1 -ErrorAction Stop
    $age = (Get-Date) - $last4688.TimeCreated
    if ($age.TotalHours -gt 6 -and $procAuditOn -ne $false) { Add-Finding 'Logging' "process creation auditing (4688) stalled although the policy is on: last event $($last4688.TimeCreated.ToString('yyyy-MM-dd HH:mm'))" }
    elseif ($age.TotalHours -gt 6) { Out-Line "  last 4688 event $($last4688.TimeCreated.ToString('yyyy-MM-dd HH:mm')) (policy off since then)" }
    else { Out-Line "  4688 process auditing active (last event $($last4688.TimeCreated.ToString('yyyy-MM-dd HH:mm')))" }
} catch { Out-Line "  4688 process auditing off (no events)" }
try {
    $secLog = Get-WinEvent -ListLog Security -ErrorAction Stop
    if ($secLog.IsLogFull) { Add-Finding 'Logging' "Security log is full (mode $($secLog.LogMode)): new events are dropped" }
} catch { }

# IIS logging per site: last log file. Stopped logging on a running site hides everything.
$sites = @(); $iisInstalled = [bool](Get-Service W3SVC -ErrorAction SilentlyContinue)
$appHost = Join-Path $env:windir 'System32\inetsrv\config\applicationHost.config'
if ($iisInstalled -and (Test-Path $appHost)) {
    try {
        [xml]$cfg = Get-Content $appHost -Raw
        $ah = $cfg.configuration.'system.applicationHost'
        $defLog = $ah.sites.siteDefaults.logFile.directory
        if (-not $defLog) { $defLog = '%SystemDrive%\inetpub\logs\LogFiles' }
        $central = $ah.log.centralLogFileMode -and $ah.log.centralLogFileMode -ne 'Site'
        $sites = @(foreach ($s in $ah.sites.site) {
            $dir = if ($s.logFile.directory) { $s.logFile.directory } else { $defLog }
            [pscustomobject]@{
                Name    = $s.name
                LogDir  = Join-Path ([Environment]::ExpandEnvironmentVariables($dir)) $(if ($central) { 'W3SVC' } else { "W3SVC$($s.id)" })
                Enabled = -not ($s.logFile.enabled -eq 'false' -or ($ah.sites.siteDefaults.logFile.enabled -eq 'false' -and -not $s.logFile.enabled))
                # IIS 8.5+: "ETW" alone writes no files. Format "Custom" needs a custom logging module.
                Target  = $(if ($s.logFile.logTargetW3C) { $s.logFile.logTargetW3C } elseif ($ah.sites.siteDefaults.logFile.logTargetW3C) { $ah.sites.siteDefaults.logFile.logTargetW3C } else { 'File' })
                Format  = $(if ($s.logFile.logFormat) { $s.logFile.logFormat } elseif ($ah.sites.siteDefaults.logFile.logFormat) { $ah.sites.siteDefaults.logFile.logFormat } else { 'W3C' })
                State   = $s.serverAutoStart
                Paths   = @($s.application | ForEach-Object { $_.virtualDirectory } |
                            ForEach-Object { [Environment]::ExpandEnvironmentVariables([string]$_.physicalPath) } |
                            Where-Object { $_ } | Select-Object -Unique)
            }
        })
        $globalModules = @($cfg.configuration.'system.webServer'.globalModules.add)
        # Without HttpLoggingModule (feature Web-Http-Logging) IIS writes no logs at all, whatever the site config says.
        $httpLogModule = [bool]($globalModules | Where-Object { $_.name -eq 'HttpLoggingModule' }) -and
                         [bool]($cfg.configuration.'system.webServer'.modules.add | Where-Object { $_.name -eq 'HttpLoggingModule' })
    } catch { Out-Line "  WARN: applicationHost.config not readable: $($_.Exception.Message)" }
    $appcmd = Join-Path $env:windir 'System32\inetsrv\appcmd.exe'
    if ($FixLogging -eq 'yes' -and -not $httpLogModule) {
        if (Get-Command Install-WindowsFeature -ErrorAction SilentlyContinue) {
            $r = Install-WindowsFeature Web-Http-Logging -ErrorAction SilentlyContinue
            Out-Line "  FIX feature Web-Http-Logging installed: $($r.Success)"
        } else {
            Enable-WindowsOptionalFeature -Online -FeatureName IIS-HttpLogging -NoRestart -ErrorAction SilentlyContinue | Out-Null
            Out-Line "  FIX feature IIS-HttpLogging enabled"
        }
        $httpLogModule = $true
    }
    if (-not $httpLogModule) { Add-Finding 'Logging' "IIS HttpLoggingModule not installed/enabled: IIS writes no logs at all (fix: FixLogging=yes or feature Web-Http-Logging)" }
    if ($central) { Out-Line "  IIS central logging ($($ah.log.centralLogFileMode)): per-site check skipped, check $($ah.log.centralW3CLogFile.directory) by hand" }
    foreach ($s in @($sites | Where-Object { -not $central -and $_.State -ne 'false' })) {
        if ($FixLogging -eq 'yes' -and (-not $s.Enabled -or $s.Target -notmatch 'File') -and (Test-Path $appcmd)) {
            & $appcmd set config -section:system.applicationHost/sites "/[name='$($s.Name)'].logFile.enabled:true" /commit:apphost | Out-Null
            if ($s.Target -notmatch 'File') { & $appcmd set config -section:system.applicationHost/sites "/[name='$($s.Name)'].logFile.logTargetW3C:File,ETW" /commit:apphost | Out-Null }
            Out-Line "  FIX IIS site '$($s.Name)': file logging enabled (was enabled=$($s.Enabled), target=$($s.Target))"
            $s.Enabled = $true; $s.Target = 'File,ETW'
        }
        if (-not $s.Enabled) { Add-Finding 'Logging' "IIS logging disabled for site '$($s.Name)' (fix: FixLogging=yes)"; continue }
        if ($s.Target -notmatch 'File') { Add-Finding 'Logging' "IIS site '$($s.Name)': logTargetW3C=$($s.Target), no log files written (fix: FixLogging=yes)"; continue }
        $last = Get-ChildItem $s.LogDir -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if (-not $last) { Add-Finding 'Logging' "IIS site '$($s.Name)': no log files in $($s.LogDir)" }
        elseif (((Get-Date) - $last.LastWriteTime).TotalDays -gt 7) { Add-Finding 'Logging' "IIS site '$($s.Name)': logging stopped (or no traffic), last file $($last.Name) from $($last.LastWriteTime.ToString('yyyy-MM-dd HH:mm')) | config: enabled=$($s.Enabled) target=$($s.Target) format=$($s.Format) dir=$($s.LogDir) module=$httpLogModule" }
        else { Out-Line "  IIS site '$($s.Name)': logging ok ($($last.Name))" }
    }
}
Write-Step "logging health done"

# ---------------------------------------------------------------- 2. Webshells
Out-Line ""
Out-Line "--- 2. Webshells in IIS webroots"
if (-not $iisInstalled) { Out-Line "  skipped: no IIS" } else {
    $shellCode = 'Process\.Start|ProcessStartInfo|Assembly\.Load\s*\(|WScript\.Shell|cmd\.exe\s*/c|eval\s*\(\s*Request|FromBase64String\s*\(\s*Request|\bExecuteGlobal\b|\bExecute\s*\(\s*Request\b|\bExecute\s+Request\b'
    # Unique case-insensitively (Exchange has both ...\owa and ...\Owa), and skip paths below another listed path.
    $webPaths = @($sites | ForEach-Object { $_.Paths } | Where-Object { Test-Path -LiteralPath $_ } | ForEach-Object { $_.TrimEnd('\') } | Sort-Object -Unique)
    $webPaths = @($webPaths | Where-Object { $p = $_; -not ($webPaths | Where-Object { $p -ne $_ -and $p.StartsWith("$_\", [StringComparison]::OrdinalIgnoreCase) }) })
    $changed = New-Object System.Collections.Generic.List[object]
    $scanned = 0
    foreach ($p in $webPaths) {
        if ((Get-RemainingSec) -le 0) { Add-Finding 'Webshell' "INCOMPLETE: webroot scan stopped before $p (time budget)"; break }
        foreach ($f in (Get-ChildItem -Path $p -Recurse -File -Force -ErrorAction SilentlyContinue -Include *.aspx, *.ashx, *.asmx, *.asax, *.ascx, *.cshtml, *.vbhtml, *.svc, *.soap, *.rem, *.asp, *.php)) {
            $scanned++
            if (($scanned % 200) -eq 0 -and (Get-RemainingSec) -le 0) { Add-Finding 'Webshell' "INCOMPLETE: webroot scan stopped inside $p (time budget)"; break }
            $isNew = $f.LastWriteTime -ge $sinceDate -or $f.CreationTime -ge $sinceDate
            if ($isNew) { $changed.Add($f) }
            # Content check on small files only: webshells are small, app pages can be huge.
            if ($f.Length -lt 200KB) {
                $hit = Select-String -LiteralPath $f.FullName -Pattern $shellCode -List -ErrorAction SilentlyContinue
                if ($hit) { Add-Finding 'Webshell' "code pattern '$($hit.Matches[0].Value.Trim())' in $($f.FullName) (changed $($f.LastWriteTime.ToString('yyyy-MM-dd HH:mm')))" }
            }
        }
    }
    # Bulk updates write many files in one burst; a webshell is usually alone. Only script
    # files are collected here, and an installer copies thousands of other files in between,
    # so its script files trickle in over several minutes (often 1-2 per minute). Files are
    # therefore clustered: sorted by the newer of write and creation time (an installer copy
    # keeps the old write time but sets a new creation time), a gap of more than
    # $BurstGapMinutes starts a new cluster. Clusters with $BulkMinFiles or more files are a
    # bulk change (info), smaller ones are reported file by file.
    $stamp = { param($f) if ($f.CreationTime -gt $f.LastWriteTime) { $f.CreationTime } else { $f.LastWriteTime } }
    $sorted = @($changed | Sort-Object { & $stamp $_ })
    $clusters = New-Object System.Collections.Generic.List[object]
    $current = New-Object System.Collections.Generic.List[object]
    $prev = $null
    foreach ($f in $sorted) {
        $t = & $stamp $f
        if ($prev -and ($t - $prev).TotalMinutes -gt $BurstGapMinutes) { $clusters.Add($current); $current = New-Object System.Collections.Generic.List[object] }
        $current.Add($f); $prev = $t
    }
    if ($current.Count -gt 0) { $clusters.Add($current) }
    foreach ($c in $clusters) {
        $from = (& $stamp $c[0]).ToString('yyyy-MM-dd HH:mm'); $to = (& $stamp $c[$c.Count - 1]).ToString('HH:mm')
        if ($c.Count -lt $BulkMinFiles) {
            foreach ($f in $c) { Add-Finding 'Webshell' "lone changed file $($f.FullName) ($($f.Length) bytes, written $($f.LastWriteTime.ToString('yyyy-MM-dd HH:mm')), created $($f.CreationTime.ToString('yyyy-MM-dd HH:mm')))" }
        } else {
            Add-Info "Webshell bulk change $from-${to}: $($c.Count) script files (update?)"
        }
    }
    Write-Step "webroots: $($webPaths.Count) path(s), $scanned script file(s), $($changed.Count) changed since window start"
}

# ---------------------------------------------------------------- 3. IIS modules
Out-Line ""
Out-Line "--- 3. IIS native modules"
if (-not $iisInstalled) { Out-Line "  skipped: no IIS" } else {
    foreach ($m in @($globalModules)) {
        $img = [Environment]::ExpandEnvironmentVariables([string]$m.image)
        $state = Get-SignState $img
        if ($state -eq 'Microsoft') { continue }
        if ($state -eq 'UNSIGNED' -or $state -eq 'MISSING') { Add-Finding 'IISModule' "$($m.name) -> $img [$state]" }
        else { Out-Line "  $($m.name) -> $img [$state]" }
    }
    Write-Step "IIS modules: $(@($globalModules).Count) checked"
}

# ---------------------------------------------------------------- 4. Services
Out-Line ""
Out-Line "--- 4. Services"
$services = @(Get-CimInstance Win32_Service -ErrorAction SilentlyContinue)
foreach ($svc in $services) { Test-Launch 'Service' $svc.Name $svc.PathName }
$newSvc = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 7045; StartTime = $sinceDate } -ErrorAction SilentlyContinue)
foreach ($e in $newSvc) {
    $d = @{}; ([xml]$e.ToXml()).Event.EventData.Data | ForEach-Object { $d[$_.Name] = $_.'#text' }
    Out-Line "  installed $($e.TimeCreated.ToString('yyyy-MM-dd HH:mm')): $($d.ServiceName) -> $($d.ImagePath) (account $($d.AccountName))"
}
Write-Step "services: $($services.Count) checked, $($newSvc.Count) installed since window start (listed above)"

# ---------------------------------------------------------------- 5. Scheduled tasks
Out-Line ""
Out-Line "--- 5. Scheduled tasks"
$tasks = @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskPath -notlike '\Microsoft\*' })
foreach ($t in $tasks) {
    foreach ($a in @($t.Actions | Where-Object { $_.Execute })) {
        Test-Launch 'Task' "$($t.TaskPath)$($t.TaskName) (as $($t.Principal.UserId))" "`"$([Environment]::ExpandEnvironmentVariables($a.Execute).Trim('"'))`" $($a.Arguments)"
    }
}
Write-Step "scheduled tasks: $($tasks.Count) non-Microsoft task(s) checked"

# ---------------------------------------------------------------- 6. Autostart
Out-Line ""
Out-Line "--- 6. Autostart"
$runKeys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce',
           'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\RunOnce',
           'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer\Run'
# Per-user Run keys of all loaded profiles (HKU) as well.
$runKeys += @(Get-ChildItem 'Registry::HKEY_USERS' -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'S-1-5-21-[\d-]+$' } |
              ForEach-Object { "Registry::$($_.Name)\Software\Microsoft\Windows\CurrentVersion\Run" })
$runCount = 0
foreach ($k in $runKeys) {
    $props = Get-ItemProperty $k -ErrorAction SilentlyContinue
    if (-not $props) { continue }
    foreach ($p in ($props.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' })) {
        $runCount++
        Test-Launch 'Autorun' "$k\$($p.Name)" ([string]$p.Value)
    }
}
$wl = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon' -ErrorAction SilentlyContinue
if ($wl.Shell -and $wl.Shell -notmatch '^\s*explorer\.exe\s*$') { Add-Finding 'Autorun' "Winlogon Shell = $($wl.Shell)" }
if ($wl.Userinit -and $wl.Userinit -notmatch '^\s*C:\\Windows\\system32\\userinit\.exe,?\s*$') { Add-Finding 'Autorun' "Winlogon Userinit = $($wl.Userinit)" }
foreach ($ifeo in (Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options' -ErrorAction SilentlyContinue)) {
    $dbg = (Get-ItemProperty $ifeo.PSPath -ErrorAction SilentlyContinue).Debugger
    if ($dbg -and $dbg -notmatch 'vsjitdebugger|WerFault|ntsd|windbg') { Add-Finding 'Autorun' "IFEO debugger on $($ifeo.PSChildName): $dbg" }
}
foreach ($acc in 'sethc.exe', 'utilman.exe', 'osk.exe', 'magnify.exe', 'narrator.exe', 'displayswitch.exe', 'atbroker.exe') {
    $p = Join-Path $env:windir "System32\$acc"
    if ((Test-Path $p) -and (Get-SignState $p) -ne 'Microsoft') { Add-Finding 'Autorun' "accessibility binary replaced: $p [$(Get-SignState $p)]" }
}
$startup = @(Get-ChildItem "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\StartUp" -File -ErrorAction SilentlyContinue | Where-Object Name -ne 'desktop.ini')
foreach ($s in $startup) { Out-Line "  startup folder: $($s.FullName) ($($s.LastWriteTime.ToString('yyyy-MM-dd')))" }
Write-Step "autostart: $runCount Run entries, Winlogon, IFEO, accessibility binaries, $($startup.Count) startup item(s)"

# ---------------------------------------------------------------- 7. WMI
Out-Line ""
Out-Line "--- 7. WMI event subscriptions"
$consumers = @(Get-CimInstance -Namespace root\subscription -ClassName __EventConsumer -ErrorAction SilentlyContinue |
               Where-Object { $_.Name -ne 'SCM Event Log Consumer' })
foreach ($c in $consumers) {
    $what = if ($c.CommandLineTemplate) { $c.CommandLineTemplate } elseif ($c.ScriptText) { "script: $($c.ScriptText.Substring(0, [math]::Min(200, $c.ScriptText.Length)))" } else { $c.CimClass.CimClassName }
    Add-Finding 'WMI' "consumer '$($c.Name)' ($($c.CimClass.CimClassName)): $what"
}
Write-Step "WMI: $($consumers.Count) non-default consumer(s)"

# ---------------------------------------------------------------- 8. Accounts
Out-Line ""
Out-Line "--- 8. Local accounts"
try {
    $adminGroup = (Get-LocalGroup -SID 'S-1-5-32-544' -ErrorAction Stop).Name
    $admins = @(Get-LocalGroupMember -Group $adminGroup -ErrorAction Stop)
    Out-Line "  local administrators: $(($admins | ForEach-Object { "$($_.Name) ($($_.PrincipalSource))" }) -join ', ')"
} catch {
    # Get-LocalGroupMember fails on orphaned SIDs; fall back to net.exe.
    Out-Line "  local administrators (net): $((net localgroup administrators 2>$null | Select-Object -Skip 6 | Where-Object { $_ -and $_ -notmatch 'erfolgreich|successfully' }) -join ', ')"
}
foreach ($u in @(Get-LocalUser -ErrorAction SilentlyContinue | Where-Object { $_.Enabled })) {
    $mark = if ($u.PasswordLastSet -and $u.PasswordLastSet -ge $sinceDate) { ' <- password set in window (new account, reset or LAPS)' } else { '' }
    Out-Line "  user $($u.Name): last logon $(if ($u.LastLogon) { $u.LastLogon.ToString('yyyy-MM-dd') } else { 'never' }), password set $(if ($u.PasswordLastSet) { $u.PasswordLastSet.ToString('yyyy-MM-dd') } else { '-' })$mark"
}
Write-Step "accounts listed (review by eye: unknown admins or users)"

# ---------------------------------------------------------------- 9. Remote tools
Out-Line ""
Out-Line "--- 9. Remote access / tunnel software"
$toolPattern = 'AnyDesk|ScreenConnect|ConnectWise|TeamViewer|Atera|NetSupport|Splashtop|RustDesk|MeshAgent|MeshCentral|ngrok|Tailscale|ZeroTier|cloudflared|Chisel|Remote Utilities|SimpleHelp|Action1|LogMeIn|GoTo|Supremo|DWService|Radmin|UltraVNC|TightVNC|RealVNC|Level\.io|Pulseway|NinjaRMM|N-able|Kaseya|ManageEngine'
$installed = @(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
               Where-Object { $_.DisplayName -match $toolPattern })
foreach ($i in $installed) {
    $date = if ($i.InstallDate -match '^\d{8}$') { [datetime]::ParseExact($i.InstallDate, 'yyyyMMdd', $null) } else { $null }
    $line = "$($i.DisplayName) $($i.DisplayVersion) installed $(if ($date) { $date.ToString('yyyy-MM-dd') } else { 'unknown' })"
    if ($i.DisplayName -match $AllowedTools) { Out-Line "  allowed: $line" }
    elseif (-not $date -or $date -ge $sinceDate) { Add-Finding 'RemoteTool' $line }
    else { Out-Line "  older: $line" }
}
# Portable tools have no uninstall entry: look at running processes too.
foreach ($pr in @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match $toolPattern -and $_.ProcessName -notmatch $AllowedTools })) {
    Add-Finding 'RemoteTool' "running process $($pr.ProcessName) ($($pr.Path))"
}
Write-Step "remote tools: $($installed.Count) installed match(es)"

# ---------------------------------------------------------------- 10. Defender
Out-Line ""
Out-Line "--- 10. Defender exclusions"
try {
    $mp = Get-MpPreference -ErrorAction Stop
    foreach ($x in @($mp.ExclusionPath)) {
        if (-not $x) { continue }
        if ($x -match $stagingPattern -or $x -match '^[A-Za-z]:\\?$' -or $x -match '\\Windows\\?$|\\System32\\?$') { Add-Finding 'Defender' "exclusion path $x" }
        else { Out-Line "  exclusion path $x" }
    }
    foreach ($x in @($mp.ExclusionExtension)) { if ($x -and $x -match '^\.?(exe|dll|ps1|bat|cmd|vbs|js|hta|scr)$') { Add-Finding 'Defender' "exclusion extension $x" } elseif ($x) { Out-Line "  exclusion extension $x" } }
    foreach ($x in @($mp.ExclusionProcess)) { if ($x) { Out-Line "  exclusion process $x" } }
    Write-Step "Defender: realtime $(if ($mp.DisableRealtimeMonitoring) { 'OFF' } else { 'on' }) (third-party AV turns it off legitimately)"
} catch { Write-Step "Defender: not available (third-party AV?), check exclusions in its console" }

# ---------------------------------------------------------------- 11. Dropped files
Out-Line ""
Out-Line "--- 11. Unsigned executables/scripts in staging folders since window start"
$dropExclude = '\\ProgramData\\(Syncro|RepairTech|Kabuto|ITFactory|Microsoft\\Windows Defender|Package Cache|chocolatey|regid\.)'
$dropTypes = '*.exe', '*.dll', '*.ps1', '*.bat', '*.cmd', '*.vbs', '*.js', '*.hta', '*.scr'
$dropCount = 0
foreach ($root in @("$env:ProgramData", "$env:SystemDrive\Users\Public", "$env:windir\Temp", "$env:SystemDrive\PerfLogs", "$env:windir\Tasks")) {
    if ((Get-RemainingSec) -le 0) { Add-Finding 'Dropped' "INCOMPLETE: stopped before $root (time budget)"; break }
    if (-not (Test-Path $root)) { continue }
    foreach ($f in (Get-ChildItem $root -Recurse -Depth 3 -File -Force -Include $dropTypes -ErrorAction SilentlyContinue |
                    Where-Object { $_.CreationTime -ge $sinceDate -and $_.FullName -ne $PSCommandPath -and $_.FullName -notmatch $dropExclude })) {
        if ((Get-RemainingSec) -le 0) { Add-Finding 'Dropped' "INCOMPLETE: stopped inside $root (time budget)"; break }
        if ((Get-SignState $f.FullName) -eq 'UNSIGNED') {
            # Scripts downloaded by our own Syncro wrappers land in Windows\Temp too.
            if ($f.Extension -eq '.ps1' -and (Select-String -LiteralPath $f.FullName -Pattern 'SyncroModule' -SimpleMatch -List -ErrorAction SilentlyContinue)) { continue }
            $dropCount++
            if ($dropCount -le 40) { Add-Finding 'Dropped' "$($f.FullName) (created $($f.CreationTime.ToString('yyyy-MM-dd HH:mm')), $($f.Length) bytes)" }
        }
    }
}
if ($dropCount -gt 40) { Add-Finding 'Dropped' "... and $($dropCount - 40) more unsigned file(s), see report" }
Write-Step "dropped files: $dropCount unsigned file(s)"

# ---------------------------------------------------------------- 12. Connections
Out-Line ""
Out-Line "--- 12. Established connections to public IPs"
$private = '^(127\.|0\.|10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|169\.254\.|::1$|::$|fe80|fd|::ffff:(127|10|192\.168)\.)'
$procs = @{}; Get-Process -ErrorAction SilentlyContinue | ForEach-Object { $procs[$_.Id] = $_ }
$conns = @(Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue | Where-Object { $_.RemoteAddress -notmatch $private })
foreach ($g in ($conns | Group-Object OwningProcess)) {
    if ([int]$g.Name -eq $PID) { continue }   # this script itself (wrapper download from GitHub)
    $pr = $procs[[int]$g.Name]
    $path = if ($pr) { $pr.Path } else { $null }
    $name = if ($pr) { $pr.ProcessName } else { "pid $($g.Name)" }
    $remotes = ($g.Group | ForEach-Object { "$($_.RemoteAddress):$($_.RemotePort)" } | Select-Object -Unique -First 5) -join ', '
    if ($name -match '^(powershell|pwsh|cmd|mshta|wscript|cscript|rundll32|regsvr32|certutil|bitsadmin)$' -or ($path -and $path -match $stagingPattern -and (Get-SignState $path) -eq 'UNSIGNED')) {
        Add-Finding 'Connection' "$name ($path) -> $remotes"
    } elseif ($name -eq 'w3wp') {
        # Exchange and Gladinet talk to cloud services from w3wp: shown, not alerted.
        Out-Line "  w3wp (pid $($g.Name)) -> $remotes"
    } else {
        Add-Info "Connection $name -> $remotes"
    }
}
Write-Step "connections: $($conns.Count) to public IPs (details in report)"

# ---------------------------------------------------------------- Verdict
$verdict = if ($findings.Count) { 'REVIEW' } else { 'CLEAN' }
Out-Line ""
Out-Line "VERDICT: $verdict - $($findings.Count) finding(s) since $($sinceDate.ToString('yyyy-MM-dd'))"
foreach ($area in ($findings | ForEach-Object { if ($_ -match '^\[(\w+)\]') { $Matches[1] } } | Group-Object | Sort-Object Name)) {
    Out-Line "  $($area.Name): $($area.Count)"
}

try {
    $outDir = 'C:\ProgramData\ITFactory\Persistence'
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
    $outFile = Join-Path $outDir "persistence-$(Get-Date -Format 'yyyyMMdd-HHmm').txt"
    $report | Set-Content -Path $outFile -Encoding UTF8
    Upload-File -FilePath $outFile
    Write-Host "Full report uploaded to the asset: $outFile"
} catch {
    Write-Host "WARN: could not write/upload report: $($_.Exception.Message)"
}
Write-Step "done"

if ($findings.Count) {
    $body = "Persistence check on ${env:COMPUTERNAME}: $($findings.Count) finding(s). " + (($findings | Select-Object -First 5) -join ' | ')
    if ($body.Length -gt 900) { $body = $body.Substring(0, 900) + '...' }
    Rmm-Alert -Category 'Persistence' -Body $body
    exit 1
}
exit 0
