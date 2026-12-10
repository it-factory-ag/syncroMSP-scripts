<#
>>> THIS IS THE SCRIPT TO COPY INTO THE SYNCROMSP WEB INTERFACE <<<
Paste this whole file into Syncro under Scripting -> Scripts. No Required File
attachment needed.

Read-only hunt for attacker persistence (webshells, IIS modules, services, tasks,
autostart, WMI, remote tools, Defender exclusions, dropped files, connections, logging
gaps). Alerts with category "Persistence" if anything needs a look.

This is a thin wrapper: it pulls the current Test-Persistence.ps1 from this repo and
runs it, so future fixes in the repo take effect without editing this wrapper again.
Test-Persistence.ps1 is the source of truth for the logic.
#>

# No param() block on purpose: Syncro injects Script Variables as plain assignments at the
# top of the script, which would break param(). Optional Syncro variables with these exact
# names override the defaults below:
#   Since             (yyyy-MM-dd, start of the window; empty = 90 days back)
#   AllowedTools      (regex of expected remote tools, never a finding)
#   MaxRuntimeMinutes (slow file checks stop here; keep below Syncro's timeout)
#   AllowedUnsigned   (regex on full path of known unsigned binaries; empty = script default)
#   FixLogging        (dropdown yes/no, default no: "yes" enables process auditing, Security
#                      log 1 GB and IIS file logging before the checks; the only change it makes)
if (-not $Since) { $Since = "" }
if (-not $AllowedTools) { $AllowedTools = "Syncro|RepairTech|Kabuto|Splashtop|Bitdefender" }
if (-not $MaxRuntimeMinutes) { $MaxRuntimeMinutes = 8 }
if (-not $FixLogging) { $FixLogging = "no" }

Import-Module $env:SyncroModule -WarningAction SilentlyContinue

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$url       = "https://raw.githubusercontent.com/it-factory-ag/syncroMSP-scripts/main/security/persistence-check/Test-Persistence.ps1?nocache=$([Guid]::NewGuid())"
$localCopy = Join-Path $env:TEMP "Test-Persistence.ps1"

try {
    $webClient = New-Object Net.WebClient
    $webClient.Headers.Add("Cache-Control", "no-cache, no-store")
    $webClient.Headers.Add("Pragma", "no-cache")
    $webClient.DownloadFile($url, $localCopy)
    $scriptArgs = @{ Since = $Since; AllowedTools = $AllowedTools; MaxRuntimeMinutes = $MaxRuntimeMinutes; FixLogging = $FixLogging }
    if ($AllowedUnsigned) { $scriptArgs.AllowedUnsigned = $AllowedUnsigned }
    & $localCopy @scriptArgs
    exit $LASTEXITCODE
}
catch {
    Write-Host "ERROR: Wrapper failed to download/run Test-Persistence.ps1: $($_.Exception.Message)"
    exit 1
}
