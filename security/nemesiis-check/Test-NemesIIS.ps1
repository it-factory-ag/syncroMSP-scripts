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

Hunting hits are leads, not proof: a deployment also changes webroot files, and the IIS
log patterns are derived from the published attack chain (path traversal, cookieless
rewrite, code injection into VB.NET compilation), not from official IoCs. Whether the
server is reachable from the internet cannot be seen from the host: check the firewall.

No local mock/test files: the script only reads, so the first real run is the test.
Run by hand outside Syncro: set $env:SyncroModule to any empty .psm1 and comment out
Rmm-Alert / Upload-File, or run it in Syncro against one asset.
#>

param(
    [int]$LookbackDays = 30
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

# ---------------------------------------------------------------- 3. Hunting
# Only on IIS machines: without IIS there is no w3wp.exe and no webroot, and reading
# 30 days of Security log would only cost time.
# Processes started by the IIS worker. The event log filters on the parent path itself
# (XPath), so only w3wp children are read instead of every 4688 event of the period.
# XPath needs an exact value: the known w3wp paths (64-bit and 32-bit app pools, both
# System32 spellings) are listed. Fields are read by name, so German Windows works too.
# 4688 only exists if process creation auditing is on.
$childHits = @()
$auditSources = @()
$shellPattern = '\\(cmd|powershell|pwsh|rundll32|regsvr32|certutil|mshta|wscript|cscript|bitsadmin|whoami|net1?|nltest|curl|wget)\.exe$'
if ($iisInstalled) {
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
    foreach ($src in $sources) {
        $timeXp = "*[System[(EventID=$($src.Id)) and TimeCreated[timediff(@SystemTime) <= $ms]]]"
        # Cheap presence check (newest event only): tells "auditing off" apart from "no hits".
        try {
            Get-WinEvent -LogName $src.Log -FilterXPath $timeXp -MaxEvents 1 -ErrorAction Stop | Out-Null
            $auditSources += $src.Log
        } catch { continue }
        $parentXp = ($w3wpPaths | ForEach-Object { "Data[@Name='$($src.Parent)']='$_'" }) -join ' or '
        try {
            $events = Get-WinEvent -LogName $src.Log -FilterXPath "$timeXp and *[EventData[$parentXp]]" -ErrorAction Stop
        } catch { $events = @() }   # NoMatchingEventsFound = no w3wp children
        foreach ($e in $events) {
            $data = @{}
            ([xml]$e.ToXml()).Event.EventData.Data | ForEach-Object { $data[$_.Name] = $_.'#text' }
            if ($data[$src.Child] -match $shellPattern) {
                $childHits += "$($e.TimeCreated.ToString('yyyy-MM-dd HH:mm')) $($data[$src.Child]) $($data[$src.Cmd])"
            }
        }
    }
}
if ($childHits.Count -gt 0) { $findings.Add("w3wp.exe started $($childHits.Count) shell/recon process(es)") }

# Files changed in the webroots.
$fileHits = @()
$webPaths = @($sites | ForEach-Object { $_.AllPaths } | Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique)
foreach ($p in $webPaths) {
    $fileHits += Get-ChildItem -Path $p -Recurse -File -Force -ErrorAction SilentlyContinue -Include *.aspx, *.ashx, *.asmx, *.asax, *.ascx, *.cshtml, *.vbhtml, *.config, *.dll, *.exe, *.ps1 |
        Where-Object { $_.LastWriteTime -ge $since -or $_.CreationTime -ge $since } |
        ForEach-Object { "$($_.LastWriteTime.ToString('yyyy-MM-dd HH:mm')) $($_.FullName)" }
}
if ($fileHits.Count -gt 0) { $findings.Add("$($fileHits.Count) script/config/bin file(s) changed in webroots (deployment or webshell?)") }

# IIS logs: cookieless session markers like (S(...)) / (A(...)) / (F(...)) and path traversal.
# Requests answered with 404/400 are skipped: that is generic internet scanner noise
# (.env, pearcmd, cgi-bin) that never reached ASP.NET code. The sc-status column is taken
# from the #Fields header of each log file, since its position depends on the log config.
$logPattern = '\([SAFX]\([^)]*\)\)|%2e%2e|%252e|\.\.[/\\]|%5c\.\.'
$logHits = @()
$logNoise = 0
foreach ($dir in @($sites | ForEach-Object LogDir | Select-Object -Unique)) {
    if (-not (Test-Path $dir)) { continue }
    $logs = Get-ChildItem $dir -Filter *.log -File -ErrorAction SilentlyContinue | Where-Object LastWriteTime -ge $since
    foreach ($log in $logs) {
        $statusIdx = -1
        $fileHitCount = 0
        foreach ($m in (Select-String -Path $log.FullName -Pattern "^#Fields:|$logPattern" -ErrorAction SilentlyContinue)) {
            if ($m.Line -like '#Fields:*') {
                $statusIdx = [array]::IndexOf(($m.Line -split ' ' | Select-Object -Skip 1), 'sc-status')
                continue
            }
            if ($m.Line -like '#*') { continue }
            if ($statusIdx -ge 0) {
                $status = ($m.Line -split ' ')[$statusIdx]
                if ($status -in '404', '400') { $logNoise++; continue }
            }
            if ($fileHitCount -lt 200) { $logHits += "$($log.Name): $($m.Line)"; $fileHitCount++ }
        }
    }
}
if ($logHits.Count -gt 0) { $findings.Add("$($logHits.Count) IIS log line(s) with cookieless markers or path traversal (not 404/400)") }

# ---------------------------------------------------------------- Verdict + output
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
if ($findings.Count -gt 0 -and $iisInstalled) { $verdict = "REVIEW ($verdict)" }

Write-Host "Version: $scriptVersion"
Write-Host "VERDICT: $verdict - $reason"
foreach ($f in $findings) { Write-Host "  LEAD: $f" }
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
Write-Host ""
Write-Host "--- Hunting (last $LookbackDays days)"
if (-not $iisInstalled) {
    Write-Host "Skipped: no IIS"
} else {
    Write-Host "Process audit sources with events: $(if ($auditSources) { $auditSources -join ', ' } else { 'none (4688 auditing off, no Sysmon): w3wp child processes NOT checked' })"
}
foreach ($h in ($childHits | Select-Object -First 15)) { Write-Host "CHILD $h" }
foreach ($h in ($fileHits  | Select-Object -First 15)) { Write-Host "FILE  $h" }
if ($logNoise -gt 0) { Write-Host "IIS log: $logNoise matching line(s) with status 404/400 ignored (scanner noise)" }
foreach ($h in ($logHits   | Select-Object -First 15)) { Write-Host "LOG   $(if ($h.Length -gt 300) { $h.Substring(0, 300) + '...' } else { $h })" }
foreach ($d in $details) { Write-Host $d }

# Full hit lists as a file on the asset (Syncro truncates output at ~10'000 chars).
if ($childHits.Count + $fileHits.Count + $logHits.Count -gt 0) {
    try {
        $outDir = 'C:\ProgramData\ITFactory\NemesIIS'
        New-Item -ItemType Directory -Path $outDir -Force | Out-Null
        $outFile = Join-Path $outDir "nemesiis-hunting-$(Get-Date -Format 'yyyyMMdd-HHmm').txt"
        @("VERDICT: $verdict - $reason", '', '## w3wp child processes') + $childHits +
            @('', '## Changed webroot files') + $fileHits + @('', '## IIS log hits') + $logHits |
            Set-Content -Path $outFile -Encoding UTF8
        Upload-File -FilePath $outFile
        Write-Host "Full hit lists uploaded to the asset: $outFile"
    } catch {
        Write-Host "WARN: could not write/upload hit list: $($_.Exception.Message)"
    }
}

if ($verdict -like 'REVIEW*' -or $verdict -eq 'VULNERABLE') {
    Rmm-Alert -Category 'NemesIIS' -Body "CVE-2026-142748 on ${env:COMPUTERNAME}: $verdict - $reason. $($findings -join '; ')"
    exit 1
}
exit 0
