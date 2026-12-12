<#
Test-Iis2Bleed.ps1

Read-only check for CVE-2026-145705 ("iis2bleed"): out-of-bounds read in HTTP.sys,
reachable over HTTP/2 or HTTP/3 (multi-range requests with an invalid range). It leaks
kernel memory, which can include web.config content such as the ASP.NET machineKey
(forged ViewState -> RCE, forged auth cookies). Fixed by the Windows cumulative /
monthly rollup updates of 2026-12-08. HTTP/1.1 is not affected.

Affects every service that serves HTTPS through HTTP.sys, not only IIS: AD FS, Web
Application Proxy, SSRS / Power BI Report Server, Windows Admin Center, WinRM over
HTTPS, HttpListener based apps. That is why this script runs on all Windows assets,
unlike Test-NemesIIS.ps1 (IIS + ASP.NET only).

Not run directly in Syncro: syncro_wrapper_iis2bleed_check.ps1 is the thin wrapper to
paste into Scripting -> Scripts. Run as SYSTEM (reads HKLM\...\HTTP\Parameters).

What it checks:
  1. HTTP/2 / HTTP/3 support: OS build (HTTP/2 in HTTP.sys exists from build 10240,
     i.e. Windows 10 / Server 2016), global HTTP.sys switches EnableHttp2Tls,
     EnableHttp2Cleartext, EnableHttp3 (HKLM\SYSTEM\CurrentControlSet\Services\HTTP\Parameters).
  2. HTTPS endpoints in HTTP.sys: SSL bindings (IP:port, SNI hostname:port, CCS port)
     from the HTTP.sys registry store, with the owning application where the AppId is
     known (IIS), plus installed services that typically use HTTP.sys and WinRM HTTPS
     listeners. Bindings on loopback only count as local.
  3. Patch: successful monthly Windows updates ("YYYY-MM ..." titles, without .NET and
     servicing stack) since 2026-12-08 in the Windows Update history (includes WSUS),
     pending reboot, last boot time, OS build.

Per-binding "Disable HTTP/2" flags (IIS binding checkbox) are NOT evaluated: their bit
value is not documented in a source we verified. A binding with HTTP/2 disabled per
binding is therefore still counted as exposed (conservative).

Verdict (first line after the version):
  NOT EXPOSED  no HTTP/2 in HTTP.sys (old OS or switched off), or no HTTPS binding
               reachable from the network                                  -> exit 0
  PATCHED      exposed, December (or later) Windows update installed, no reboot
               pending                                                     -> exit 0
  VULNERABLE   exposed and no such update (or reboot still pending), with a
               high-impact service: IIS + ASP.NET (machineKey -> RCE), AD FS, Web
               Application Proxy, Windows Admin Center                     -> exit 1 + alert
  VULNERABLE (internal service)
               exposed and unpatched, but only other HTTP.sys services (agents,
               vendor tools, WinRM HTTPS, IIS without ASP.NET): memory leak without
               a known path to code execution; fixed by normal patching    -> exit 0

Alert lifecycle: every verdict except VULNERABLE closes an open IIS2Bleed alert on the
asset (Close-Rmm-Alert, the ticket stays open), so patched assets clear themselves.

Exploitation leaves no reliable trace in the IIS logs (the Range header is not logged
by default). If a machine was exposed from the internet before the patch, rotate the
secrets the leak could reach (ASP.NET machineKey, AD FS token-signing certificate) and
run Test-Persistence.ps1. The script prints a ROTATE hint for that case, without alert.

No local mock/test files: the script only reads, so the first real run is the test.
#>

param(
    # Hours between the patch release and the install from which the ROTATE hint is shown.
    [int]$RotateAfterHours = 24,
    # The Windows Update history query is abandoned after this time (agent busy).
    [int]$WuTimeoutSeconds = 240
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
Write-Host "Version: $scriptVersion"

# Progress lines with elapsed time, so a timeout in Syncro still shows how far it got.
$sw = [Diagnostics.Stopwatch]::StartNew()
function Write-Step([string]$text) { Write-Host ("[{0:mm\:ss}] {1}" -f $sw.Elapsed, $text) }

$PatchDate = [datetime]"2026-12-08"
$httpParams = 'HKLM:\SYSTEM\CurrentControlSet\Services\HTTP\Parameters'
$iisAppId = '4dc3e181-e14b-4a21-b022-59fc669b0914'

# ---------------------------------------------------------------- 1. HTTP/2 / HTTP/3 support
$os = Get-CimInstance Win32_OperatingSystem
$cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
$build = [int]$os.BuildNumber
$osText = "$($os.Caption) build $build.$($cv.UBR)"

$p = Get-ItemProperty $httpParams -ErrorAction SilentlyContinue
function Get-Switch($name) { if ($null -ne $p -and $null -ne $p.$name) { [int]$p.$name } else { $null } }
$h2Tls   = Get-Switch 'EnableHttp2Tls'
$h2Clear = Get-Switch 'EnableHttp2Cleartext'
$h3      = Get-Switch 'EnableHttp3'

# Defaults: HTTP/2 over TLS on from build 10240, cleartext HTTP/2 and HTTP/3 off.
$http2Supported = $build -ge 10240
$h2TlsOn   = $http2Supported -and ($h2Tls -ne 0)
$h2ClearOn = $http2Supported -and ($h2Clear -eq 1)
$h3On      = $http2Supported -and ($h3 -eq 1)
function Format-Switch($v) { if ($null -eq $v) { 'not set (default)' } else { $v } }

# ---------------------------------------------------------------- 2. HTTPS endpoints in HTTP.sys
function Get-AppIdText($raw) {
    try {
        if ($raw -is [byte[]] -and $raw.Length -eq 16) { return ([guid]::new($raw)).ToString() }
        if ($raw) { return ([string]$raw).Trim('{}').ToLower() }
    } catch { }
    return ''
}

$bindings = New-Object System.Collections.Generic.List[object]
foreach ($store in 'SslBindingInfo', 'SslSniBindingInfo', 'SslCcsBindingInfo') {
    $key = Join-Path $httpParams $store
    if (-not (Test-Path $key)) { continue }
    foreach ($b in Get-ChildItem $key -ErrorAction SilentlyContinue) {
        $endpoint = $b.PSChildName
        $props = Get-ItemProperty $b.PSPath -ErrorAction SilentlyContinue
        $appId = Get-AppIdText $props.AppId
        $local = $endpoint -match '^(127\.\d+\.\d+\.\d+|\[::1\]|localhost):\d+$'
        $bindings.Add([pscustomobject]@{
            Type     = @{ SslBindingInfo = 'IP'; SslSniBindingInfo = 'SNI'; SslCcsBindingInfo = 'CCS' }[$store]
            Endpoint = $endpoint
            App      = $(if ($appId -eq $iisAppId) { 'IIS' } elseif ($appId) { "AppId $appId" } else { 'unknown app' })
            Local    = $local
        })
    }
}

# Fallback when the registry store is not readable: netsh output (labels are localized,
# so only values that look like an endpoint are taken).
$netshFallback = $false
if ($bindings.Count -eq 0 -and -not (Test-Path (Join-Path $httpParams 'SslBindingInfo'))) {
    $netshFallback = $true
    $raw = & netsh http show sslcert 2>$null
    foreach ($line in $raw) {
        if ($line -match ':\s+(\S+:\d{1,5})\s*$' -and $line -notmatch '\\') {
            $endpoint = $Matches[1]
            $bindings.Add([pscustomobject]@{
                Type = 'netsh'; Endpoint = $endpoint; App = 'unknown app'
                Local = $endpoint -match '^(127\.\d+\.\d+\.\d+|\[::1\]|localhost):\d+$'
            })
        }
    }
}

$remoteBindings = @($bindings | Where-Object { -not $_.Local })

# Services that usually serve through HTTP.sys (for the reader, not for the verdict).
$knownServices = @{
    'adfssrv'                    = 'AD FS'
    'appproxysvc'                = 'Web Application Proxy'
    'SQLServerReportingServices' = 'SSRS'
    'PowerBIReportServer'        = 'Power BI Report Server'
    'ServerManagementGateway'    = 'Windows Admin Center'
    'W3SVC'                      = 'IIS'
}
$httpSysServices = @(foreach ($name in $knownServices.Keys) {
    $s = Get-Service -Name $name -ErrorAction SilentlyContinue
    if ($s) { "$($knownServices[$name]) ($name, $($s.Status))" }
})
$ssrsLegacy = @(Get-Service -Name 'ReportServer*' -ErrorAction SilentlyContinue | ForEach-Object { "SSRS ($($_.Name), $($_.Status))" })
$httpSysServices += $ssrsLegacy

# WinRM HTTPS listeners from the registry. The WSMan:\ drive is not used: with the WinRM
# service stopped it asks whether to start it, which hangs a non-interactive Syncro run.
$winrmHttps = @(Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WSMAN\Listener' -ErrorAction SilentlyContinue |
    Where-Object { $_.PSChildName -match 'HTTPS' } | ForEach-Object PSChildName)
Write-Step "bindings and services read"

$aspNetIis = $false
if (Get-Service -Name W3SVC -ErrorAction SilentlyContinue) {
    if (Get-Command Get-WindowsFeature -ErrorAction SilentlyContinue) {
        $aspNetIis = [bool](Get-WindowsFeature -Name Web-Asp-Net, Web-Asp-Net45 -ErrorAction SilentlyContinue | Where-Object InstallState -eq 'Installed')
    } else {
        $aspNetIis = [bool](Get-WindowsOptionalFeature -Online -ErrorAction SilentlyContinue |
            Where-Object { $_.FeatureName -in 'IIS-ASPNET', 'IIS-ASPNET45' -and $_.State -eq 'Enabled' })
    }
}

# ---------------------------------------------------------------- 3. Patch state
$monthly = @()
$wuError = $null
# The Windows Update agent can block for minutes while it is busy (installing, scanning),
# so the history query runs as a job with a timeout. History is newest first: the last
# 300 entries cover December on every machine.
$wuJob = Start-Job -ScriptBlock {
    param($since)
    $searcher = (New-Object -ComObject Microsoft.Update.Session).CreateUpdateSearcher()
    $count = [math]::Min($searcher.GetTotalHistoryCount(), 300)
    if ($count -gt 0) {
        # Monthly OS updates are titled "YYYY-MM ..." in every language; .NET and servicing
        # stack updates use the same prefix and are excluded.
        $searcher.QueryHistory(0, $count) |
            Where-Object { $_.Title -match '^\d{4}-\d{2} ' -and $_.Title -notmatch '\.NET|Servicing Stack|Wartungsstapel' -and
                           $_.Date -ge $since -and $_.ResultCode -in 2, 3 } |
            ForEach-Object { [pscustomobject]@{ Date = $_.Date.ToLocalTime(); Title = $_.Title } }
    }
} -ArgumentList $PatchDate
if (Wait-Job $wuJob -Timeout $WuTimeoutSeconds) {
    try {
        $monthly = @(Receive-Job $wuJob -ErrorAction Stop | ForEach-Object { [pscustomobject]@{ Date = [datetime]$_.Date; Title = [string]$_.Title } } | Sort-Object Date)
    } catch { $wuError = $_.Exception.Message }
} else {
    $wuError = "no answer from the Windows Update agent within $WuTimeoutSeconds s"
}
Remove-Job $wuJob -Force -ErrorAction SilentlyContinue
Write-Step "Windows Update history read"

$rebootPending = (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
                 (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')
$lastBoot = $os.LastBootUpTime
$firstFix = $monthly | Select-Object -First 1
$patched = ($monthly.Count -gt 0) -and -not $rebootPending -and ($lastBoot -gt $firstFix.Date)

# ---------------------------------------------------------------- Verdict
$protocolsOn = $h2TlsOn -or $h3On
$verdict = $null; $reason = $null; $exposedReason = $null
if (-not $http2Supported) {
    $verdict = 'NOT EXPOSED'; $reason = "OS build $build has no HTTP/2 in HTTP.sys"
} elseif ($h2ClearOn) {
    # Cleartext HTTP/2 makes every HTTP.sys listener reachable, not only HTTPS bindings.
    $exposedReason = 'EnableHttp2Cleartext=1: all HTTP.sys listeners speak HTTP/2'
} elseif (-not $protocolsOn) {
    $verdict = 'NOT EXPOSED'; $reason = 'HTTP/2 over TLS and HTTP/3 are switched off globally (EnableHttp2Tls=0)'
} elseif ($remoteBindings.Count -eq 0) {
    $verdict = 'NOT EXPOSED'; $reason = $(if ($bindings.Count -gt 0) { 'HTTPS bindings in HTTP.sys only on loopback' } else { 'no HTTPS binding in HTTP.sys' })
} else {
    $exposedReason = "$($remoteBindings.Count) HTTPS binding(s) in HTTP.sys with HTTP/2$(if ($h3On) { '/3' })"
}

# High-impact services: a leak there has a known path to code execution or token forgery.
# AD FS / WAP / WAC AppIds are not mapped, so their presence plus any non-IIS binding counts.
$highRiskServices = @(foreach ($name in 'adfssrv', 'appproxysvc', 'ServerManagementGateway') {
    if (Get-Service -Name $name -ErrorAction SilentlyContinue) { $knownServices[$name] }
})
$highRisk = @()
if ($aspNetIis -and ($h2ClearOn -or @($remoteBindings | Where-Object App -eq 'IIS').Count -gt 0)) { $highRisk += 'IIS + ASP.NET' }
if ($highRiskServices.Count -gt 0 -and ($h2ClearOn -or @($remoteBindings | Where-Object App -ne 'IIS').Count -gt 0)) { $highRisk += $highRiskServices }

if (-not $verdict) {
    if ($patched) {
        $verdict = 'PATCHED'; $reason = "$exposedReason; fixed by $($firstFix.Title) ($($firstFix.Date.ToString('yyyy-MM-dd HH:mm')))"
    } else {
        $verdict = if ($highRisk.Count -gt 0) { 'VULNERABLE' } else { 'VULNERABLE (internal service)' }
        if ($highRisk.Count -gt 0) { $exposedReason += " ($($highRisk -join ', '))" }
        else { $exposedReason += ' (no IIS + ASP.NET / AD FS / WAP / WAC: patch with the normal rollout)' }
        $reason = if ($monthly.Count -gt 0) { "$exposedReason; update installed but not active yet (reboot pending or no boot since)" }
                  elseif ($wuError) { "$exposedReason; Windows Update history not readable, patch state unknown" }
                  else { "$exposedReason; no monthly Windows update since 2026-12-08 in the Windows Update history" }
    }
}

Write-Host "IIS2BLEED STATE: $verdict - $reason"

# ROTATE hint: exposed machine that ran unpatched for a while. Only meaningful when the
# bindings are reachable from the internet, which the host cannot see.
$rotate = @()
if ($verdict -eq 'PATCHED') {
    $hoursOpen = [int](($firstFix.Date - $PatchDate).TotalHours)
    if ($hoursOpen -ge $RotateAfterHours) {
        if ($aspNetIis) { $rotate += 'ASP.NET machineKey (web.config / IIS machine keys)' }
        if (Get-Service -Name adfssrv -ErrorAction SilentlyContinue) { $rotate += 'AD FS token-signing / token-decrypting certificates' }
        if ($rotate.Count -gt 0) {
            Write-Host "ROTATE (if reachable from the internet): patch came $hoursOpen h after release; renew $($rotate -join ', ') and run Test-Persistence.ps1"
        }
    }
}
Write-Host ""

Write-Host "--- HTTP.sys protocols"
Write-Host "OS: $osText | last boot $($lastBoot.ToString('yyyy-MM-dd HH:mm'))"
Write-Host "EnableHttp2Tls: $(Format-Switch $h2Tls) | EnableHttp2Cleartext: $(Format-Switch $h2Clear) | EnableHttp3: $(Format-Switch $h3)"
Write-Host "HTTP/2 over TLS active: $h2TlsOn | cleartext HTTP/2: $h2ClearOn | HTTP/3: $h3On"
Write-Host ""
Write-Host "--- HTTPS bindings in HTTP.sys$(if ($netshFallback) { ' (from netsh, registry store not found)' })"
if ($bindings.Count -eq 0) { Write-Host "none" }
foreach ($b in $bindings) { Write-Host "$($b.Type) $($b.Endpoint) | $($b.App)$(if ($b.Local) { ' | loopback only' })" }
Write-Host "Per-binding 'Disable HTTP/2' flags are not evaluated; internet exposure is not visible from the host: check port forwards on the firewall."
Write-Host ""
Write-Host "--- Services that usually use HTTP.sys"
if ($httpSysServices.Count -eq 0 -and $winrmHttps.Count -eq 0) { Write-Host "none found" }
foreach ($s in $httpSysServices) { Write-Host $s }
foreach ($l in $winrmHttps) { Write-Host "WinRM listener: $l" }
Write-Host ""
Write-Host "--- Patch"
Write-Host "Reboot pending: $rebootPending"
if ($wuError) { Write-Host "WARN: Windows Update history not readable: $wuError" }
foreach ($u in $monthly) { Write-Host "WU $($u.Date.ToString('yyyy-MM-dd HH:mm')) $($u.Title)" }
if ($monthly.Count -eq 0 -and -not $wuError) { Write-Host "WU: no successful monthly Windows update since $($PatchDate.ToString('yyyy-MM-dd'))" }
if ($build -in 9200, 9600) { Write-Host "NOTE: Windows Server 2012 / 2012 R2 gets updates only with ESU." }

if ($verdict -eq 'VULNERABLE') {
    Rmm-Alert -Category 'IIS2Bleed' -Body "CVE-2026-145705 on ${env:COMPUTERNAME}: $verdict - $reason"
    exit 1
}
# Clear an alert from an earlier run (patched since, or downgraded to internal service).
# Only the alert is closed; a ticket created from it stays open for a human.
try {
    Close-Rmm-Alert -Category 'IIS2Bleed' -CloseAlertTicket "false"
    Write-Host "Open IIS2Bleed alert (if any) closed."
} catch {
    Write-Host "WARN: could not close IIS2Bleed alert: $($_.Exception.Message)"
}
exit 0
