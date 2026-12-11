<#
>>> THIS IS THE SCRIPT TO COPY INTO THE SYNCROMSP WEB INTERFACE <<<
Paste this whole file into Syncro under Scripting -> Scripts. No Required File
attachment needed.

Read-only check for CVE-2026-145705 ("iis2bleed", HTTP.sys memory leak over HTTP/2 and
HTTP/3): HTTP/2 / HTTP/3 switches, HTTPS bindings in HTTP.sys (IIS, AD FS, WAP, SSRS,
Windows Admin Center, WinRM HTTPS, ...) and patch state (December 2026 Windows update,
pending reboot). Runs on all Windows assets, not only IIS servers.

This is a thin wrapper: it pulls the current Test-Iis2Bleed.ps1 from this repo and
runs it, so future fixes in the repo take effect without editing this wrapper again.
Test-Iis2Bleed.ps1 is the source of truth for the logic.
#>

# No param() block on purpose: Syncro injects Script Variables as plain assignments at the
# top of the script, which would break param(). Optional Syncro variable with this exact
# name overrides the default below:
#   RotateAfterHours (patch installed this many hours after release or later -> ROTATE hint)
if (-not $RotateAfterHours) { $RotateAfterHours = 24 }

Import-Module $env:SyncroModule -WarningAction SilentlyContinue

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$url       = "https://raw.githubusercontent.com/it-factory-ag/syncroMSP-scripts/main/security/iis2bleed-check/Test-Iis2Bleed.ps1?nocache=$([Guid]::NewGuid())"
$localCopy = Join-Path $env:TEMP "Test-Iis2Bleed.ps1"

try {
    $webClient = New-Object Net.WebClient
    $webClient.Headers.Add("Cache-Control", "no-cache, no-store")
    $webClient.Headers.Add("Pragma", "no-cache")
    $webClient.DownloadFile($url, $localCopy)
    & $localCopy -RotateAfterHours $RotateAfterHours
    exit $LASTEXITCODE
}
catch {
    Write-Host "ERROR: Wrapper failed to download/run Test-Iis2Bleed.ps1: $($_.Exception.Message)"
    exit 1
}
