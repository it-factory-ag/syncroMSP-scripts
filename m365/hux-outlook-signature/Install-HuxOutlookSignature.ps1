<#
Installs the Hux AG Outlook signature (classic Outlook) for the logged-in user.

How:
  1. Refuses to run as SYSTEM: the signature lives in the user's %APPDATA% and HKCU.
  2. Downloads the folder /Hux-Signatur-Client/ of the public Seafile share
     (ShareUrl) into a fresh folder under %TEMP%.
  3. CloseOutlook = No (default): Outlook is left alone. If it is open, the
     files and registry values are written anyway and take effect at the next
     Outlook start (roaming off and "Send Pictures With Document" are read at
     start only). Caveat: until that restart, roaming is still on in the
     running Outlook, which may upload the new signature to the mailbox (OWA).
     Name and mail are taken from the Office identity and passed to the
     installer, so it does not query the running Outlook via COM.
     CloseOutlook = Yes: closes Outlook gracefully (CloseMainWindow, waits up
     to 60 s), installs, starts it again. Never kills it: if it does not close
     (e.g. an unsaved draft dialog), the run stops with exit 1, nothing changed.
  4. Standort: with Standort = Auto (default) it is derived from the user: the
     first name (mail local part before the dot, e.g. markus.x@hux.ch -> markus)
     is looked up in WinterthurUsers (default: markus, claudia) -> Winterthur,
     everyone else -> Andelfingen. Mail comes from the Office identity
     (@hux.ch) or the Windows/Entra UPN. Winterthur / Andelfingen force it.
     Runs Install-HuxSignatureClient.ps1 -Force -Standort <Standort>: name and
     mail come from the Office account / UPN, the signature is named after the
     initials (franziska.hux@hux.ch -> FH), roaming signatures are switched off
     and "Send Pictures With Document" is set to 1 (images embedded, not linked).
  5. Starts Outlook again if this script closed it, removes the temp folder.

The signature package itself is maintained in ifa-helper-scripts
(email_signature/hux/) and uploaded to the Seafile share; this script only
fetches and runs it.

Exit 0 on success; exit 1 with an ERROR line on any failure (no Rmm-Alert).
No local-test mock: it needs a real Windows user session with Outlook anyway.

Called via syncro_wrapper_hux_outlook_signature.ps1; this file is never pasted
into Syncro, so it may use a param() block.
#>

param(
    [string]$Standort = "Auto",
    [string]$WinterthurUsers = "markus,claudia",
    [string]$CloseOutlook = "No",
    [string]$Schrift = "No",
    [string]$ShareUrl = "https://cloud-storage.itfactory.ch/d/3370c7a0d3894baf90d0/",
    [string]$ShareFolder = "/Hux-Signatur-Client/"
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

function Stop-WithError([string]$Message) {
    Write-Host "ERROR: $Message"
    exit 1
}

# --- Preconditions -------------------------------------------------------------
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
Write-Host "User: $($identity.Name)"
if ($identity.User.Value -eq "S-1-5-18") {
    Stop-WithError "Runs as SYSTEM. Set 'Run as' to the logged-in user in Syncro: the signature lives in the user's profile."
}
if (-not $Standort) { $Standort = "Auto" }
if ($Standort -notin @("Auto", "Winterthur", "Andelfingen")) {
    Stop-WithError "Standort must be Auto, Winterthur or Andelfingen (got '$Standort')."
}
# Name and mail of the user from the signed-in Office account (@hux.ch).
$identityName = $null
$identityMail = $null
try {
    $identity = Get-ChildItem "HKCU:\Software\Microsoft\Office\16.0\Common\Identity\Identities" -ErrorAction Stop |
        Get-ItemProperty | Where-Object { $_.EmailAddress -match '@hux\.ch$' } | Select-Object -First 1
    if ($identity) {
        $identityMail = ([string]$identity.EmailAddress).Trim().ToLower()
        if ($identity.FriendlyName -and $identity.FriendlyName -notmatch '@') { $identityName = [string]$identity.FriendlyName }
    }
} catch { }
Write-Host "Office account: $(if ($identityMail) { "$identityName <$identityMail>" } else { 'none found' })"

if ($Standort -eq "Auto") {
    # Mail of the user: Office identity (@hux.ch) first, then the Windows/Entra UPN.
    $userMail = $identityMail
    if (-not $userMail) {
        $upn = whoami /upn 2>$null | Select-Object -First 1
        if ($upn -match '^[^@\s]+@[^@\s]+$') { $userMail = $upn }
    }
    if (-not $userMail) {
        Stop-WithError "Standort = Auto, but the user's mail address could not be determined (no Office identity, no UPN). Run with Standort = Winterthur or Andelfingen."
    }
    $firstName = ($userMail.Trim().ToLower() -split '@')[0] -split '\.' | Select-Object -First 1
    $winterthur = @($WinterthurUsers -split '[,;\s]+' | Where-Object { $_ } | ForEach-Object { $_.Trim().ToLower() })
    $Standort = if ($firstName -in $winterthur) { "Winterthur" } else { "Andelfingen" }
    Write-Host "Standort (auto): $Standort (mail $userMail, first name '$firstName', Winterthur: $($winterthur -join ', '))"
} else {
    Write-Host "Standort (forced): $Standort"
}
if (-not $ShareUrl.Trim()) { $ShareUrl = "https://cloud-storage.itfactory.ch/d/3370c7a0d3894baf90d0/" }
if ($ShareUrl.Trim() -notmatch '^(https?://[^/]+)/d/([0-9a-fA-F]+)') {
    Stop-WithError "ShareUrl '$ShareUrl' is not a Seafile folder share link (https://<server>/d/<token>/)."
}
$baseUrl = $Matches[1]
$token   = $Matches[2]
$folder  = "/" + $ShareFolder.Trim("/") + "/"

# --- Download the signature package ----------------------------------------------
function Get-ShareFiles([string]$Dir) {
    $uri  = "$baseUrl/api/v2.1/share-links/$token/dirents/?path=$([Uri]::EscapeDataString($Dir))"
    $list = (Invoke-RestMethod -Uri $uri -UseBasicParsing -ErrorAction Stop).dirent_list
    foreach ($entry in $list) {
        if ($entry.is_dir) { Get-ShareFiles $entry.folder_path }
        else               { $entry.file_path }
    }
}

$work = Join-Path $env:TEMP ("HuxSignature-" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
try {
    $files = @(Get-ShareFiles $folder)
    if ($files.Count -eq 0) { throw "folder $folder is empty or missing" }
    foreach ($path in $files) {
        $relative = $path.Substring($folder.Length) -replace "/", "\"
        if ($relative -split "\\" -contains "..") { throw "invalid path $path" }
        $dest = Join-Path $work $relative
        New-Item -ItemType Directory -Path (Split-Path $dest -Parent) -Force -ErrorAction Stop | Out-Null
        $uri = "$baseUrl/d/$token/files/?p=$([Uri]::EscapeDataString($path))&dl=1"
        Invoke-WebRequest -Uri $uri -OutFile $dest -UseBasicParsing -ErrorAction Stop
    }
    Write-Host "Downloaded $($files.Count) file(s) from $baseUrl/d/$token$folder"
} catch {
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
    Stop-WithError "Download of the signature package failed: $($_.Exception.Message)"
}

$installer = Join-Path $work "Install-HuxSignatureClient.ps1"
if (-not (Test-Path $installer)) {
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
    Stop-WithError "Install-HuxSignatureClient.ps1 not found in the share folder $folder."
}

# --- Close Outlook (gracefully) --------------------------------------------------
$outlookWasOpen = $false
$outlook = @(Get-Process -Name OUTLOOK -ErrorAction SilentlyContinue)
if ($outlook -and $CloseOutlook -ne "Yes") {
    Write-Host "Outlook is open and stays open (CloseOutlook = No): the changes take effect at the next Outlook start."
} elseif ($outlook) {
    $outlookWasOpen = $true
    Write-Host "Closing Outlook..."
    $outlook | ForEach-Object { [void]$_.CloseMainWindow() }
    $outlook | Wait-Process -Timeout 60 -ErrorAction SilentlyContinue
    if (Get-Process -Name OUTLOOK -ErrorAction SilentlyContinue) {
        Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
        Stop-WithError "Outlook did not close within 60 s (open dialog or unsaved draft?). Nothing changed; Outlook was not killed."
    }
    Write-Host "Outlook closed."
}

# --- Install --------------------------------------------------------------------
$exitCode = 0
try {
    $installArgs = @{ Force = $true; Standort = $Standort; Schrift = ($Schrift -eq "Yes") }
    # Passing both skips the installer's COM query of a running Outlook (could hang or prompt).
    if ($identityName -and $identityMail) { $installArgs.DisplayName = $identityName; $installArgs.Mail = $identityMail }
    & $installer @installArgs
} catch {
    Write-Host "ERROR: Install-HuxSignatureClient.ps1 failed: $($_.Exception.Message)"
    $exitCode = 1
}

# --- Restore Outlook and clean up --------------------------------------------------
if ($outlookWasOpen) {
    try {
        Start-Process -FilePath "outlook.exe" -ErrorAction Stop
        Write-Host "Outlook started again."
    } catch {
        Write-Host "WARNING: Could not start Outlook again: $($_.Exception.Message)"
    }
}
Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue

if ($exitCode -eq 0) { Write-Host "Done." }
exit $exitCode
