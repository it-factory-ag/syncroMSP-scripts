<#
Test-NemesIIS.ps1

Read-only check for CVE-2026-142748 ("NemesIIS"): pre-authentication remote code
execution in classic ASP.NET on .NET Framework (3.5, 4.6.2-4.8.1), reached through IIS.
Patched by the .NET Framework security updates of 2026-12-08. ASP.NET Core / .NET 5+
are not affected.

Not run directly in Syncro: syncro_wrapper_nemesiis_check.ps1 is the thin wrapper to
paste into Scripting -> Scripts. Run as SYSTEM.

What it checks, in this order:
  1. Exposure  - IIS (W3SVC) installed and running, ASP.NET (3.5 / 4.x) feature installed,
                 sites with bindings and physical paths, app pools with their CLR version
                 (read from applicationHost.config, no WebAdministration module needed).
  2. Patch     - successful ".NET Framework" updates since 2026-12-08 (Windows Update
                 history, which includes WSUS installs, plus Get-HotFix), pending reboot,
                 .NET 4.x release and System.Web.dll file versions for a manual comparison
                 with the fixed builds in Microsoft's Security Update Guide.
  3. Hunting   - processes started by w3wp.exe (Security 4688 and Sysmon 1, if logged),
                 script/config/bin files changed in the webroots, IIS log lines with
                 cookieless-session markers or path traversal, within LookbackDays.

Verdict (first output line after the version):
  NOT AFFECTED  no IIS, or IIS without ASP.NET on .NET Framework          -> exit 0
  PATCHED       IIS + ASP.NET, December .NET update installed, no reboot  -> exit 0
  VULNERABLE    IIS + ASP.NET, no December .NET update found, or reboot
                still pending                                             -> exit 1 + alert
  REVIEW        hunting found something (any patch state)                 -> exit 1 + alert

Alert categories: "NemesIIS" for the patch state (VULNERABLE), closed automatically by
any later run that finds the asset NOT AFFECTED or PATCHED (Close-Rmm-Alert, the ticket
stays open); "NemesIIS-Review" for hunting leads, never closed by the script.

Hunting hits are leads, not proof: a deployment also changes webroot files, and the IIS
log patterns are derived from the published attack chain (path traversal, cookieless
rewrite, code injection into VB.NET compilation), not from official IoCs. Whether the
server is reachable from the internet cannot be seen from the host: check the firewall.

No local mock/test files: the script only reads, so the first real run is the test.
Run by hand outside Syncro: set $env:SyncroModule to any empty .psm1 and comment out
Rmm-Alert / Upload-File, or run it in Syncro against one asset.
#>

param(
    [int]$LookbackDays = 30,
    # Hits from this date on are leads (alert). Older hits within LookbackDays are only
    # listed as info: exploitation was seen after the 2026-12-08 patch, the week before
    # covers a possible earlier zero-day use.
    [datetime]$LeadSince = '2026-12-01',
    # Hunting stops at this total runtime, below Syncro's 10 minute script timeout.
    # Steps cut short are reported as INCOMPLETE (and raise an alert).
    [int]$MaxRuntimeMinutes = 8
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

# Output is written per phase with elapsed time, so a timeout still shows how far it got.
$sw = [Diagnostics.Stopwatch]::StartNew()
$budgetSec = $MaxRuntimeMinutes * 60
function Write-Step([string]$text) { Write-Host ("[{0:mm\:ss}] {1}" -f $sw.Elapsed, $text) }
function Get-RemainingSec { [math]::Max(0, [int]($budgetSec - $sw.Elapsed.TotalSeconds)) }
Write-Host "Version: $scriptVersion"

$PatchDate  = [datetime]"2026-12-08"
$since      = (Get-Date).AddDays(-$LookbackDays)
$details    = New-Object System.Collections.Generic.List[string]
$findings   = New-Object System.Collections.Generic.List[string]   # hunting leads
function Add-Detail([string]$line) { $details.Add($line) }

# ---------------------------------------------------------------- 1. Exposure
$w3svc = Get-Service -Name W3SVC -ErrorAction SilentlyContinue
$iisInstalled = [bool]$w3svc

# ASP.NET features: Server SKUs via Get-WindowsFeature, clients via Get-WindowsOptionalFeature.
$aspNetFeatures = @()
if (Get-Command Get-WindowsFeature -ErrorAction SilentlyContinue) {
    $aspNetFeatures = @(Get-WindowsFeature -Name Web-Asp-Net, Web-Asp-Net45 -ErrorAction SilentlyContinue |
        Where-Object InstallState -eq 'Installed' | ForEach-Object Name)
} else {
    $aspNetFeatures = @(Get-WindowsOptionalFeature -Online -ErrorAction SilentlyContinue |
        Where-Object { $_.FeatureName -in 'IIS-ASPNET', 'IIS-ASPNET45' -and $_.State -eq 'Enabled' } |
        ForEach-Object FeatureName)
}

$sites = @(); $pools = @()
$appHost = Join-Path $env:windir 'System32\inetsrv\config\applicationHost.config'
if ($iisInstalled -and (Test-Path $appHost)) {
    try {
        [xml]$cfg = Get-Content $appHost -Raw
        $ah = $cfg.configuration.'system.applicationHost'
        $defaultClr = $ah.applicationPools.applicationPoolDefaults.managedRuntimeVersion
        if ($null -eq $defaultClr) { $defaultClr = 'v4.0' }
        $pools = @(foreach ($p in $ah.applicationPools.add) {
            $clr = if ($null -ne $p.managedRuntimeVersion) { $p.managedRuntimeVersion } else { $defaultClr }
            [pscustomobject]@{ Name = $p.name; Clr = $(if ($clr) { $clr } else { 'No Managed Code' }) }
        })
        $defaultLogDir = $ah.sites.siteDefaults.logFile.directory
        if (-not $defaultLogDir) { $defaultLogDir = '%SystemDrive%\inetpub\logs\LogFiles' }
        $sites = @(foreach ($s in $ah.sites.site) {
            $root = $s.application | Where-Object path -eq '/' | Select-Object -First 1
            $vdir = $root.virtualDirectory | Where-Object path -eq '/' | Select-Object -First 1
            $logDir = if ($s.logFile.directory) { $s.logFile.directory } else { $defaultLogDir }
            [pscustomobject]@{
                Id       = $s.id
                Name     = $s.name
                Bindings = (@($s.bindings.binding) | ForEach-Object { "$($_.protocol) $($_.bindingInformation)" }) -join ', '
                Path     = [Environment]::ExpandEnvironmentVariables([string]$vdir.physicalPath)
                Pool     = $(if ($root.applicationPool) { $root.applicationPool }
                             elseif ($s.applicationDefaults.applicationPool) { $s.applicationDefaults.applicationPool }
                             elseif ($ah.sites.applicationDefaults.applicationPool) { $ah.sites.applicationDefaults.applicationPool }
                             else { 'DefaultAppPool' })
                LogDir   = Join-Path ([Environment]::ExpandEnvironmentVariables($logDir)) "W3SVC$($s.id)"
                AllPaths = @($s.application | ForEach-Object { $_.virtualDirectory } |
                             ForEach-Object { [Environment]::ExpandEnvironmentVariables([string]$_.physicalPath) } |
                             Where-Object { $_ } | Select-Object -Unique)
            }
        })
    } catch {
        Add-Detail "WARN: could not parse applicationHost.config: $($_.Exception.Message)"
    }
}

$aspNetPresent = $aspNetFeatures.Count -gt 0
$exposed = $iisInstalled -and $aspNetPresent

# ---------------------------------------------------------------- 2. Patch state
$netUpdates = @()
try {
    $searcher = (New-Object -ComObject Microsoft.Update.Session).CreateUpdateSearcher()
    $count = $searcher.GetTotalHistoryCount()
    if ($count -gt 0) {
        $netUpdates = @($searcher.QueryHistory(0, $count) |
            Where-Object { $_.Title -match '\.NET Framework' -and $_.Date -ge $PatchDate -and $_.ResultCode -in 2, 3 } |
            ForEach-Object { [pscustomobject]@{ Date = $_.Date.ToLocalTime(); Title = $_.Title } })
    }
} catch {
    Add-Detail "WARN: Windows Update history not readable: $($_.Exception.Message)"
}
$hotfixes = @(Get-HotFix -ErrorAction SilentlyContinue | Where-Object { $_.InstalledOn -and $_.InstalledOn -ge $PatchDate })

$rebootPending = (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
                 (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')

$netRelease = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full' -ErrorAction SilentlyContinue).Release
$systemWeb = foreach ($fw in 'Framework', 'Framework64') {
    foreach ($ver in 'v4.0.30319', 'v2.0.50727') {
        $f = Join-Path $env:windir "Microsoft.NET\$fw\$ver\System.Web.dll"
        if (Test-Path $f) { "$fw\$ver : $((Get-Item $f).VersionInfo.FileVersion)" }
    }
}

# Only .NET entries from the WU history count as evidence; Get-HotFix has no titles,
# so its December KBs are listed for the reader but don't set "patched" on their own.
$patched = ($netUpdates.Count -gt 0) -and -not $rebootPending

# ---------------------------------------------------------------- Base verdict + output so far
if (-not $exposed) {
    $verdict = 'NOT AFFECTED'
    $reason  = if (-not $iisInstalled) { 'IIS (W3SVC) is not installed' } else { 'IIS is installed, but no ASP.NET (.NET Framework) feature' }
} elseif ($patched) {
    $verdict = 'PATCHED'
    $reason  = "December .NET Framework update installed: $(($netUpdates | Select-Object -First 1).Title)"
} else {
    $verdict = 'VULNERABLE'
    $reason  = if ($netUpdates.Count -gt 0 -and $rebootPending) { '.NET update installed, but reboot pending: fix not active yet' }
               else { 'IIS + ASP.NET installed and no .NET Framework update since 2026-12-08 in the Windows Update history' }
}

Write-Step "exposure and patch checks done"
Write-Host "PATCH STATE: $verdict - $reason"
Write-Host ""
Write-Host "--- Exposure"
Write-Host "IIS (W3SVC): $(if ($w3svc) { "installed, $($w3svc.Status), start $($w3svc.StartType)" } else { 'not installed' })"
Write-Host "ASP.NET features: $(if ($aspNetPresent) { $aspNetFeatures -join ', ' } else { 'none' })"
foreach ($s in $sites) { Write-Host "Site [$($s.Id)] $($s.Name) | $($s.Bindings) | pool $($s.Pool) | $($s.Path)" }
foreach ($p in $pools) { Write-Host "AppPool $($p.Name): $($p.Clr)" }
Write-Host "Internet exposure is not visible from the host: check port forwards on the firewall."
Write-Host ""
Write-Host "--- Patch"
Write-Host ".NET 4.x release: $netRelease | reboot pending: $rebootPending"
foreach ($u in $netUpdates) { Write-Host "WU $($u.Date.ToString('yyyy-MM-dd')) $($u.Title)" }
if ($netUpdates.Count -eq 0) { Write-Host "WU: no successful .NET Framework update since $($PatchDate.ToString('yyyy-MM-dd'))" }
foreach ($h in $hotfixes) { Write-Host "HotFix $($h.HotFixID) $($h.Description) $($h.InstalledOn.ToString('yyyy-MM-dd'))" }
foreach ($v in $systemWeb) { Write-Host "System.Web.dll $v" }
Write-Host "Compare System.Web.dll with the fixed builds for this OS in the Security Update Guide (CVE-2026-142748)."
foreach ($d in $details) { Write-Host $d }
Write-Host ""

# ---------------------------------------------------------------- 3. Hunting
# Only on IIS machines: without IIS there is no w3wp.exe and no webroot.
$childHits = @(); $fileHits = @(); $fileOld = @(); $fileBulk = @(); $fileAfterPatch = @(); $logHits = @()
$logRejected = New-Object System.Collections.Generic.List[string]
$leadKey = $LeadSince.ToString('yyyy-MM-dd')
$logNoise = 0
$incomplete = New-Object System.Collections.Generic.List[string]
Write-Host "--- Hunting (last $LookbackDays days, budget $MaxRuntimeMinutes min total)"
if (-not $iisInstalled) {
    Write-Host "Skipped: no IIS"
} else {
    Write-Step "start"

    # 3a. Processes started by the IIS worker. XPath filters on the w3wp parent path, so
    # only those events are returned. XPath needs exact values: the known w3wp paths
    # (64-bit and 32-bit app pools, both System32 spellings) are listed. Fields are read
    # by name, so German Windows works too. 4688 only exists with process creation
    # auditing on. Get-WinEvent cannot be interrupted, so it runs as a job with a timeout.
    $shellPattern = '\\(cmd|powershell|pwsh|rundll32|regsvr32|certutil|mshta|wscript|cscript|bitsadmin|whoami|net1?|nltest|curl|wget)\.exe$'
    $ms = [int64]$LookbackDays * 86400000
    $w3wpPaths = @(
        "$env:windir\System32\inetsrv\w3wp.exe",
        "$env:windir\system32\inetsrv\w3wp.exe",
        "$env:windir\SysWOW64\inetsrv\w3wp.exe"
    ) | Select-Object -Unique
    $sources = @(
        @{ Log = 'Security'; Id = 4688; Child = 'NewProcessName'; Parent = 'ParentProcessName'; Cmd = 'CommandLine' },
        @{ Log = 'Microsoft-Windows-Sysmon/Operational'; Id = 1; Child = 'Image'; Parent = 'ParentImage'; Cmd = 'CommandLine' }
    )
    $auditSources = @()
    foreach ($src in $sources) {
        $timeXp = "*[System[(EventID=$($src.Id)) and TimeCreated[timediff(@SystemTime) <= $ms]]]"
        # Cheap presence check (newest event only): tells "auditing off" apart from "no hits".
        try {
            Get-WinEvent -LogName $src.Log -FilterXPath $timeXp -MaxEvents 1 -ErrorAction Stop | Out-Null
            $auditSources += $src.Log
        } catch { continue }
        $parentXp = ($w3wpPaths | ForEach-Object { "Data[@Name='$($src.Parent)']='$_'" }) -join ' or '
        $job = Start-Job -ArgumentList $src.Log, "$timeXp and *[EventData[$parentXp]]" -ScriptBlock {
            param($log, $xp)
            try {
                Get-WinEvent -LogName $log -FilterXPath $xp -ErrorAction Stop |
                    ForEach-Object { [pscustomobject]@{ Time = $_.TimeCreated; Xml = $_.ToXml() } }
            } catch { }   # NoMatchingEventsFound = no w3wp children
        }
        $events = @()
        if (Wait-Job $job -Timeout ([math]::Max(1, [int]((Get-RemainingSec) * 0.4)))) {
            $events = @(Receive-Job $job -ErrorAction SilentlyContinue)
        } else {
            Stop-Job $job
            $incomplete.Add("$($src.Log) query timed out")
        }
        Remove-Job $job -Force
        foreach ($e in $events) {
            $data = @{}
            ([xml]$e.Xml).Event.EventData.Data | ForEach-Object { $data[$_.Name] = $_.'#text' }
            if ($data[$src.Child] -match $shellPattern) {
                $childHits += "$(([datetime]$e.Time).ToString('yyyy-MM-dd HH:mm')) $($data[$src.Child]) $($data[$src.Cmd])"
            }
        }
        Write-Step "$($src.Log): $($events.Count) w3wp child event(s), $($childHits.Count) shell/recon hit(s) so far"
    }
    Write-Step "process audit sources with events: $(if ($auditSources) { $auditSources -join ', ' } else { 'none (4688 auditing off, no Sysmon): w3wp child processes NOT checked' })"
    foreach ($h in ($childHits | Select-Object -First 15)) { Write-Host "CHILD $h" }

    # 3b. Files changed in the webroots. Time stamp = newer of write and creation time
    # (an installer copy keeps the old write time but sets a new creation time).
    $webPaths = @($sites | ForEach-Object { $_.AllPaths } | Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique)
    $changedFiles = New-Object System.Collections.Generic.List[object]
    foreach ($p in $webPaths) {
        if ((Get-RemainingSec) -le 0) { $incomplete.Add("webroot scan stopped before $p"); break }
        foreach ($f in (Get-ChildItem -Path $p -Recurse -File -Force -ErrorAction SilentlyContinue -Include *.aspx, *.ashx, *.asmx, *.asax, *.ascx, *.cshtml, *.vbhtml, *.config, *.dll, *.exe, *.ps1 |
                Where-Object { $_.LastWriteTime -ge $since -or $_.CreationTime -ge $since })) {
            $t = if ($f.CreationTime -gt $f.LastWriteTime) { $f.CreationTime } else { $f.LastWriteTime }
            $changedFiles.Add([pscustomobject]@{ Time = $t; Text = "$($t.ToString('yyyy-MM-dd HH:mm')) $($f.FullName)" })
        }
    }
    # Leads are only changes from LeadSince on, before the patch install (see cut-off below), and not part of a bulk change: sorted by
    # time, a gap over 10 minutes starts a new cluster, a cluster of 5+ files is an update.
    $leadKey = $LeadSince.ToString('yyyy-MM-dd')
    # Cut-off: 30 minutes before the .NET update entry in the WU history. The update itself
    # rewrites web.config files shortly before its entry (Exchange: 13:52 for an install
    # logged 13:55), so later changes count as update / post-patch work. Trade-off: the
    # gap between install and reboot (still vulnerable) is info only, not a lead.
    $patchActiveAt = $null
    if ($patched) {
        $installedAt = ($netUpdates | Sort-Object Date | Select-Object -First 1).Date
        $patchActiveAt = [datetime]$installedAt.AddMinutes(-30)
        Write-Step "webroot cut-off $($patchActiveAt.ToString('yyyy-MM-dd HH:mm')) (30 min before the .NET update entry): later changes are info only"
    }
    $fileOld = @($changedFiles | Where-Object { $_.Time -lt $LeadSince } | ForEach-Object Text)
    $fileAfterPatch = @($changedFiles | Where-Object { $patchActiveAt -and $_.Time -ge $patchActiveAt } | ForEach-Object Text)
    $window = @($changedFiles | Where-Object { $_.Time -ge $LeadSince -and -not ($patchActiveAt -and $_.Time -ge $patchActiveAt) } | Sort-Object Time)
    $fileHits = @(); $fileBulk = @()
    $cluster = New-Object System.Collections.Generic.List[object]; $prev = $null
    foreach ($c in @($window) + @($null)) {
        if ($null -eq $c -or ($prev -and ($c.Time - $prev).TotalMinutes -gt 10)) {
            if ($cluster.Count -ge 5) { $fileBulk += @($cluster | ForEach-Object Text) } else { $fileHits += @($cluster | ForEach-Object Text) }
            $cluster = New-Object System.Collections.Generic.List[object]
        }
        if ($null -ne $c) { $cluster.Add($c); $prev = $c.Time }
    }
    Write-Step "webroots: $($webPaths.Count) path(s), $($fileHits.Count) lone change(s) since $leadKey before the patch (lead), $($fileBulk.Count) in bulk changes, $($fileAfterPatch.Count) after the patch, $($fileOld.Count) older (info only)"
    foreach ($h in ($fileHits | Select-Object -First 15)) { Write-Host "FILE  $h" }
    foreach ($h in ($fileBulk | Select-Object -First 3))  { Write-Host "info: bulk change $h" }
    foreach ($h in ($fileAfterPatch | Select-Object -First 3)) { Write-Host "info: after patch $h" }
    foreach ($h in ($fileOld  | Select-Object -First 5))  { Write-Host "info: older change $h" }

    # 3c. IIS logs, newest first (the days after the 2026-12-08 patch matter most).
    # Cookieless session markers like (S(...)) / (A(...)) / (F(...)) are the NemesIIS
    # signal and are always reported, whatever the response. Path traversal counts only
    # in the URL path (cs-uri-stem) and only if the response was not 400/404 and not a
    # redirect: traversal in the query string (file=../../.env, OpenVAS, pearcmd) is LFI
    # probing aimed at PHP and irrelevant for ASP.NET. Column positions come from the
    # #Fields header of each file, since they depend on the log config.
    # Lines before LeadSince are only counted as info. Hits answered with 4xx or a redirect
    # are rejected attempts (the injected code did not run): listed in the hit file, but
    # no lead. Only hits answered otherwise (200, 500, ...) are leads.
    $cookielessPattern = '\([SAFX]\([^)]*\)\)'
    $traversalPattern = '%2e%2e|%252e|\.\.[/\\]|%5c\.\.'
    $logPattern = "$cookielessPattern|$traversalPattern"
    $noiseStatus = '400', '404', '301', '302', '307', '308'
    $logs = @(@(foreach ($dir in @($sites | ForEach-Object LogDir | Select-Object -Unique)) {
        if (Test-Path $dir) { Get-ChildItem $dir -Filter *.log -File -ErrorAction SilentlyContinue | Where-Object LastWriteTime -ge $since }
    }) | Sort-Object LastWriteTime -Descending)
    $logsDone = 0
    $logOld = 0
    foreach ($log in $logs) {
        if ((Get-RemainingSec) -le 0) {
            # Only unscanned files that reach into the lead window (LeadSince on) make the
            # result incomplete; older files could only add info-only hits.
            $rest = @($logs | Select-Object -Skip $logsDone)
            $restLead = @($rest | Where-Object LastWriteTime -ge $LeadSince)
            $oldest = if ($logsDone) { $logs[$logsDone - 1].Name } else { 'none' }
            if ($restLead.Count -gt 0) {
                $incomplete.Add("IIS logs: $($restLead.Count) file(s) from $leadKey on not scanned (oldest scanned: $oldest)")
            } else {
                Write-Host "info: $($rest.Count) IIS log file(s) older than $leadKey not scanned (time budget; oldest scanned: $oldest)"
            }
            break
        }
        $statusIdx = -1; $stemIdx = -1; $dateIdx = -1
        $fileHitCount = 0
        foreach ($m in (Select-String -Path $log.FullName -Pattern "^#Fields:|$logPattern" -ErrorAction SilentlyContinue)) {
            if ($m.Line -like '#Fields:*') {
                $cols = @($m.Line -split ' ' | Select-Object -Skip 1)
                $statusIdx = [array]::IndexOf($cols, 'sc-status')
                $stemIdx   = [array]::IndexOf($cols, 'cs-uri-stem')
                $dateIdx   = [array]::IndexOf($cols, 'date')
                continue
            }
            if ($m.Line -like '#*') { continue }
            $f = $m.Line -split ' '
            if ($m.Line -notmatch $cookielessPattern) {
                if ($stemIdx -ge 0 -and $f[$stemIdx] -notmatch $traversalPattern) { $logNoise++; continue }
                if ($statusIdx -ge 0 -and $f[$statusIdx] -in $noiseStatus) { $logNoise++; continue }
            }
            $lineDate = if ($dateIdx -ge 0) { $f[$dateIdx] } else { $log.LastWriteTime.ToString('yyyy-MM-dd') }
            if ($lineDate -lt $leadKey) { $logOld++; continue }
            if ($statusIdx -ge 0 -and $f[$statusIdx] -match '^(4\d\d|30[1278])$') {
                if ($logRejected.Count -lt 500) { $logRejected.Add("$($log.Name): $($m.Line)") }
                continue
            }
            if ($fileHitCount -lt 200) { $logHits += "$($log.Name): $($m.Line)"; $fileHitCount++ }
        }
        $logsDone++
    }
    Write-Step "IIS logs: $logsDone of $($logs.Count) file(s) scanned ($([math]::Round(($logs | Select-Object -First $logsDone | Measure-Object Length -Sum).Sum / 1MB)) MB), $($logHits.Count) hit(s) since $leadKey not rejected (lead), $($logRejected.Count) rejected attempt(s) with 4xx/redirect (info), $logOld older hit(s) (info only), $logNoise scanner-noise line(s) ignored (traversal only in query, or 400/404/redirect)"
    foreach ($h in ($logHits | Select-Object -First 15)) { Write-Host "LOG   $(if ($h.Length -gt 300) { $h.Substring(0, 300) + '...' } else { $h })" }
}

if ($childHits.Count -gt 0) { $findings.Add("w3wp.exe started $($childHits.Count) shell/recon process(es)") }
if ($fileHits.Count -gt 0)  { $findings.Add("$($fileHits.Count) script/config/bin file(s) changed alone (not in a bulk update) in webroots since $leadKey, before the patch was active (deployment or webshell?)") }
if ($logHits.Count -gt 0)   { $findings.Add("$($logHits.Count) IIS log line(s) since $leadKey with cookieless markers or path traversal, NOT rejected (status other than 4xx/redirect)") }
foreach ($i in $incomplete) { $findings.Add("INCOMPLETE: $i") }

# ---------------------------------------------------------------- Final verdict
if ($findings.Count -gt 0 -and $iisInstalled) { $verdict = "REVIEW ($verdict)" }
Write-Host ""
Write-Host "VERDICT: $verdict - $reason"
foreach ($f in $findings) { Write-Host "  LEAD: $f" }

# Full hit lists as a file on the asset (Syncro truncates output at ~10'000 chars).
if ($childHits.Count + $fileHits.Count + $fileBulk.Count + $fileAfterPatch.Count + $fileOld.Count + $logHits.Count + $logRejected.Count -gt 0) {
    try {
        $outDir = 'C:\ProgramData\ITFactory\NemesIIS'
        New-Item -ItemType Directory -Path $outDir -Force | Out-Null
        $outFile = Join-Path $outDir "nemesiis-hunting-$(Get-Date -Format 'yyyyMMdd-HHmm').txt"
        @("VERDICT: $verdict - $reason", '', '## w3wp child processes') + $childHits +
            @('', '## Lone webroot changes before the patch (leads)') + $fileHits + @('', '## Bulk webroot changes (5+ files within 10 min gaps, info only)') + $fileBulk + @('', '## Webroot changes after the patch was active (info only)') + $fileAfterPatch + @('', "## Older webroot changes (before $leadKey, info only)") + $fileOld + @('', '## IIS log hits, not rejected (leads)') + $logHits + @('', '## IIS log hits rejected with 4xx/redirect (attempts, info only)') + $logRejected |
            Set-Content -Path $outFile -Encoding UTF8
        Upload-File -FilePath $outFile
        Write-Host "Full hit lists uploaded to the asset: $outFile"
    } catch {
        Write-Host "WARN: could not write/upload hit list: $($_.Exception.Message)"
    }
}
Write-Step "done"

# Two categories: NemesIIS (patch state, closed automatically once patched) and
# NemesIIS-Review (hunting leads, only ever closed by a human).
if ($verdict -like 'REVIEW*') {
    Rmm-Alert -Category 'NemesIIS-Review' -Body "CVE-2026-142748 on ${env:COMPUTERNAME}: $verdict - $reason. $($findings -join '; ')"
}
if ($verdict -eq 'VULNERABLE' -or $verdict -eq 'REVIEW (VULNERABLE)') {
    Rmm-Alert -Category 'NemesIIS' -Body "CVE-2026-142748 on ${env:COMPUTERNAME}: VULNERABLE - $reason"
    exit 1
}
if ($verdict -like 'REVIEW*') {
    # Patched or not affected, but leads: the patch-state alert can go, the review alert stays.
    try { Close-Rmm-Alert -Category 'NemesIIS' -CloseAlertTicket "false" } catch { }
    exit 1
}
# Reached only for NOT AFFECTED or PATCHED without hunting leads: clear the patch-state
# alert from an earlier run. NemesIIS-Review alerts are never closed by the script.
# Only the alert is closed; a ticket created from it stays open for a human.
try {
    Close-Rmm-Alert -Category 'NemesIIS' -CloseAlertTicket "false"
    Write-Host "Open NemesIIS alert (if any) closed."
} catch {
    Write-Host "WARN: could not close NemesIIS alert: $($_.Exception.Message)"
}
exit 0
