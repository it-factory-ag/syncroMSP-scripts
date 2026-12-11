<#
>>> THIS IS THE SCRIPT TO COPY INTO THE SYNCROMSP WEB INTERFACE <<<
Paste this whole file into Syncro under Scripting -> Scripts. No Required File
attachment needed.

Downloads the content of a public Seafile folder share (ShareUrl) into
C:\_admin (optionally a subfolder), keeping the folder structure. Default
share: the Hux migration share. Exits 1 if the share can't be listed or a
download fails.

This is a thin wrapper: it pulls the current Copy-ToAdminFolder.ps1 from this
repo and runs it, so future fixes in the repo take effect without editing
this wrapper again. Copy-ToAdminFolder.ps1 is the source of truth for the
logic.
#>

# No param() block on purpose: Syncro injects Script Variables as plain assignments at the
# top of the script, which would push param() off the first line and break it. Syncro
# variables with these exact names override the defaults below:
#   ShareUrl (Seafile folder share link https://<server>/d/<token>/, default https://cloud-storage.itfactory.ch/d/3370c7a0d3894baf90d0/),
#   TargetSubfolder (optional, e.g. "Hux" -> C:\_admin\Hux)
if (-not $ShareUrl)        { $ShareUrl        = "https://cloud-storage.itfactory.ch/d/3370c7a0d3894baf90d0/" }
if (-not $TargetSubfolder) { $TargetSubfolder = "" }

Import-Module $env:SyncroModule

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$url       = "https://raw.githubusercontent.com/it-factory-ag/syncroMSP-scripts/main/files/copy-to-admin/Copy-ToAdminFolder.ps1?nocache=$([Guid]::NewGuid())"
$localCopy = Join-Path $env:TEMP "Copy-ToAdminFolder.ps1"

try {
    $webClient = New-Object Net.WebClient
    $webClient.Headers.Add("Cache-Control", "no-cache, no-store")
    $webClient.Headers.Add("Pragma", "no-cache")
    $webClient.DownloadFile($url, $localCopy)
    & $localCopy -ShareUrl $ShareUrl -TargetSubfolder $TargetSubfolder
    exit $LASTEXITCODE
}
catch {
    Write-Host "ERROR: Wrapper failed to download/run Copy-ToAdminFolder.ps1: $($_.Exception.Message)"
    exit 1
}
