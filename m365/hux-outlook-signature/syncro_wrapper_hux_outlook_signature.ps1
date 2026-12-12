<#
>>> THIS IS THE SCRIPT TO COPY INTO THE SYNCROMSP WEB INTERFACE <<<
Paste this whole file into Syncro under Scripting -> Scripts. No Required File
attachment needed. Run as: logged-in user (not SYSTEM).

Installs the Hux AG signature (classic Outlook) for the logged-in user: fetches
the signature package from the Seafile share and runs
Install-HuxSignatureClient.ps1 -Force. By default Outlook stays open and the
changes take effect at its next start (CloseOutlook = Yes: close and restart).

This is a thin wrapper: it pulls the current Install-HuxOutlookSignature.ps1
from this repo and runs it, so future fixes in the repo take effect without
editing this wrapper again. Install-HuxOutlookSignature.ps1 is the source of
truth for the logic.
#>

# No param() block on purpose: Syncro injects Script Variables as plain assignments at the
# top of the script, which would push param() off the first line and break it. Syncro
# variables with these exact names override the defaults below:
#   Location (dropdown Auto / Winterthur / Andelfingen, default Auto: derived from the
#     first name in the mail address, see WinterthurUsers),
#   CloseOutlook (dropdown No / Yes, default No: leave Outlook open, changes apply at the next
#     Outlook start; Yes: close Outlook gracefully, install, start it again),
#   SetFont (dropdown No / Yes, default No: set the Outlook compose font to Calibri 11;
#     optional, leave the variable out in Syncro unless wanted)
if (-not $Location)     { $Location     = "Auto" }
if (-not $CloseOutlook) { $CloseOutlook = "No" }
if (-not $SetFont)      { $SetFont      = "No" }

Import-Module $env:SyncroModule

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$url       = "https://raw.githubusercontent.com/it-factory-ag/syncroMSP-scripts/main/m365/hux-outlook-signature/Install-HuxOutlookSignature.ps1?nocache=$([Guid]::NewGuid())"
$localCopy = Join-Path $env:TEMP "Install-HuxOutlookSignature.ps1"

try {
    $webClient = New-Object Net.WebClient
    $webClient.Headers.Add("Cache-Control", "no-cache, no-store")
    $webClient.Headers.Add("Pragma", "no-cache")
    $webClient.DownloadFile($url, $localCopy)
    & $localCopy -Location $Location -CloseOutlook $CloseOutlook -SetFont $SetFont
    exit $LASTEXITCODE
}
catch {
    Write-Host "ERROR: Wrapper failed to download/run Install-HuxOutlookSignature.ps1: $($_.Exception.Message)"
    exit 1
}
