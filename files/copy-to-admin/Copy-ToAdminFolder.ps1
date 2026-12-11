<#
Downloads the content of a public Seafile folder share into C:\_admin.

How: takes a Seafile folder share link (https://<server>/d/<token>/), lists
it recursively via the public share-link API
(/api/v2.1/share-links/<token>/dirents/?path=<dir>) and downloads every file
(/d/<token>/files/?p=<path>&dl=1) into C:\_admin\<TargetSubfolder>, keeping
the folder structure. Existing files with the same name are overwritten;
files that exist only locally are left alone. Works only for shares without
password (no login, no cookies).

Default ShareUrl: the Hux migration share. Exit 0 if all files were
downloaded; exit 1 with an ERROR line if the share can't be listed or a
download fails (no Rmm-Alert: a failed run is visible in Syncro's script
result, which is enough here).

No local-test mock on purpose: the only side effect is writing files into
C:\_admin, which is obvious and trivial to undo by hand. Needs no Syncro
module, so it also runs by hand in a SYSTEM or admin PowerShell.

Called via syncro_wrapper_copy_to_admin.ps1; this file is never pasted into
Syncro, so it may use a param() block.
#>

param(
    [string]$ShareUrl = "https://cloud-storage.itfactory.ch/d/3370c7a0d3894baf90d0/",
    [string]$TargetSubfolder = ""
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
Write-Host "Version: $scriptVersion"

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$ProgressPreference = "SilentlyContinue"   # Invoke-WebRequest is very slow with the progress bar in PS 5.1

function Send-Error([string]$Body) { Write-Host "ERROR: $Body" }

# An empty ShareUrl (e.g. passed by an older wrapper or an empty Syncro variable) means the default.
if (-not $ShareUrl.Trim()) { $ShareUrl = "https://cloud-storage.itfactory.ch/d/3370c7a0d3894baf90d0/" }

if ($ShareUrl.Trim() -notmatch '^(https?://[^/]+)/d/([0-9a-fA-F]+)') {
    Send-Error "ShareUrl '$ShareUrl' is not a Seafile folder share link (https://<server>/d/<token>/)."
    exit 1
}
$baseUrl = $Matches[1]
$token   = $Matches[2]

$target = "C:\_admin"
if ($TargetSubfolder.Trim()) { $target = Join-Path $target $TargetSubfolder.Trim() }
Write-Host "Source: $baseUrl/d/$token/"
Write-Host "Target: $target"

# Recursively collect all files of the share as Seafile paths ("/dir/file.ext").
function Get-ShareFiles([string]$Dir) {
    $uri  = "$baseUrl/api/v2.1/share-links/$token/dirents/?path=$([Uri]::EscapeDataString($Dir))"
    $list = (Invoke-RestMethod -Uri $uri -UseBasicParsing -ErrorAction Stop).dirent_list
    foreach ($entry in $list) {
        if ($entry.is_dir) { Get-ShareFiles $entry.folder_path }
        else               { $entry.file_path }
    }
}

try {
    $files = @(Get-ShareFiles "/")
} catch {
    Send-Error "Could not list share $baseUrl/d/$token/ (deleted, expired or password-protected?): $($_.Exception.Message)"
    exit 1
}
if ($files.Count -eq 0) {
    Send-Error "Share $baseUrl/d/$token/ is empty, nothing to download."
    exit 1
}

$failed = @()
foreach ($path in $files) {
    # Guard against paths escaping the target folder.
    $relative = $path.TrimStart("/") -replace "/", "\"
    if ($relative -split "\\" -contains "..") { $failed += "$path (invalid path)"; continue }
    $dest = Join-Path $target $relative
    try {
        New-Item -ItemType Directory -Path (Split-Path $dest -Parent) -Force -ErrorAction Stop | Out-Null
        $uri = "$baseUrl/d/$token/files/?p=$([Uri]::EscapeDataString($path))&dl=1"
        Invoke-WebRequest -Uri $uri -OutFile $dest -UseBasicParsing -ErrorAction Stop
        Write-Host "OK: $path"
    } catch {
        $failed += "$path ($($_.Exception.Message))"
    }
}

if ($failed.Count -gt 0) {
    Send-Error ("Failed to download to ${target}: " + ($failed -join "; "))
    exit 1
}

Write-Host "Done: $($files.Count) file(s) in $target"
exit 0
