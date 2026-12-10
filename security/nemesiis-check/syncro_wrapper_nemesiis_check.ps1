<#
>>> THIS IS THE SCRIPT TO COPY INTO THE SYNCROMSP WEB INTERFACE <<<
Paste this whole file into Syncro under Scripting -> Scripts. No Required File
attachment needed.

Read-only check for CVE-2026-142748 ("NemesIIS", pre-auth RCE in IIS / ASP.NET on
.NET Framework): exposure (IIS + ASP.NET), patch state (December 2026 .NET update,
pending reboot) and hunting (w3wp child processes, changed webroot files, IIS logs).

This is a thin wrapper: it pulls the current Test-NemesIIS.ps1 from this repo and
runs it, so future fixes in the repo take effect without editing this wrapper again.
Test-NemesIIS.ps1 is the source of truth for the logic.
#>

# No param() block on purpose: Syncro injects Script Variables as plain assignments at the
# top of the script, which would break param(). Optional Syncro variable with this exact
# name overrides the default below:
#   LookbackDays      (hunting window for event logs, webroot files and IIS logs)
#   MaxRuntimeMinutes (hunting stops at this total runtime; keep below Syncro's timeout)
if (-not $LookbackDays) { $LookbackDays = 30 }
if (-not $MaxRuntimeMinutes) { $MaxRuntimeMinutes = 8 }

Import-Module $env:SyncroModule -WarningAction SilentlyContinue

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$url       = "https://raw.githubusercontent.com/it-factory-ag/syncroMSP-scripts/main/security/nemesiis-check/Test-NemesIIS.ps1?nocache=$([Guid]::NewGuid())"
$localCopy = Join-Path $env:TEMP "Test-NemesIIS.ps1"

try {
    $webClient = New-Object Net.WebClient
    $webClient.Headers.Add("Cache-Control", "no-cache, no-store")
    $webClient.Headers.Add("Pragma", "no-cache")
    $webClient.DownloadFile($url, $localCopy)
    & $localCopy -LookbackDays $LookbackDays -MaxRuntimeMinutes $MaxRuntimeMinutes
    exit $LASTEXITCODE
}
catch {
    Write-Host "ERROR: Wrapper failed to download/run Test-NemesIIS.ps1: $($_.Exception.Message)"
    exit 1
}
