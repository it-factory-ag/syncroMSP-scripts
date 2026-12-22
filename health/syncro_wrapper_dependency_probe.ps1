<#
>>> THIS IS THE SCRIPT TO COPY INTO THE SYNCROMSP WEB INTERFACE <<<
Paste this whole file into Syncro under Scripting -> Scripts. No Required File
attachment needed. Run as System.

Dependency probe: DNS, DC, file share and Microsoft 365 timed every 5 s (Start / Status / Report / Stop).
Thin wrapper: pulls the current health/dependency_probe.ps1 from this repo and runs
it, so fixes in the repo take effect without editing this wrapper again.
dependency_probe.ps1 is the source of truth for the logic and documents the variables.
#>

# No param() block on purpose: Syncro injects Script Variables as plain assignments at the
# top of the script. Optional Syncro variables with these exact names: Action (dropdown
# Start/Status/Report/Stop), Share (UNC, for Start), From, To ("yyyy-MM-dd HH:mm").
# dependency_probe.ps1 reads them from this scope and applies its defaults to empty ones.

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$url       = "https://raw.githubusercontent.com/it-factory-ag/syncroMSP-scripts/main/health/dependency_probe.ps1?nocache=$([Guid]::NewGuid())"
$localCopy = Join-Path $env:TEMP "dependency_probe.ps1"

try {
    $webClient = New-Object Net.WebClient
    $webClient.Headers.Add("Cache-Control", "no-cache, no-store")
    $webClient.Headers.Add("Pragma", "no-cache")
    $webClient.DownloadFile($url, $localCopy)
}
catch {
    Write-Host "ERROR: Wrapper failed to download dependency_probe.ps1: $($_.Exception.Message)"
    exit 1
}

# Called with & (child scope): it still sees $Action, $From, ... of this scope.
& $localCopy
exit $LASTEXITCODE
