# SyncroMSP Scripts

PowerShell scripts deployed as SyncroMSP RMM scripts. All scripts use `Import-Module $env:SyncroModule` for the SyncroMSP API.

---

## Folder structure

New scripts go into a topic folder: `identity/` (Entra ID, Windows Hello, sign-in), `m365/` (Office, Teams, Outlook), `network/` (VPN, network, connectivity), `reboot/` (reboot dialogs and scheduling), `files/` (deploying files onto endpoints), plus the existing `drivers/`, `hardware/`, `health/`, `secure-boot/`. A script with a wrapper or helper files gets its own subfolder inside the topic folder.

`maintenance/` is frozen: no new scripts. Existing scripts stay there because SyncroMSP wrappers download several of them by their `raw.githubusercontent.com` path, so moving them would break those wrappers.

## Overview

| Script | What it does |
|---|---|
| `health/device_health.ps1` | Collects health information: BIOS, OS version/build, VM, TPM, Secure Boot, Sure Start, Windows Update, BitLocker, Antivirus |
| `health/rds-performance-diag/Debug-RdsPerformance.ps1` | Read-only performance diagnostic for terminal servers (RDS): sessions, memory/handle leaks, disk latency, printers, file server latency, event logs; stores a snapshot per run and prints the trend. Paste `syncro_wrapper_rds_performance_diag.ps1` into Syncro |
| `health/syncro-agent-restart/Restart-SyncroLiveAgent.ps1` | Restarts `SyncroLive.Agent.Runner` once its handle count passes a threshold (handle leak in SyncroLive 1.0.76), via a decoupled one-time scheduled task; alerts only on failure. Paste `syncro_wrapper_syncro_live_restart.ps1` into Syncro |
| `health/explorer-restart/Restart-ExplorerSessions.ps1` | Restarts `explorer.exe` in every user session of a terminal server without logging anyone off (resets shell extensions); alerts only if a session is left without Explorer. Paste `syncro_wrapper_explorer_restart.ps1` into Syncro |
| `health/explorer-jumplist-reset/Reset-ExplorerJumpList.ps1` | Resets the Explorer jump list (`5f7b5f1e01b83767.automaticDestinations-ms`) of every user whose list exceeds a size threshold; an oversized list made Quick access take 4-7 s on HBL-SRV02. Restarts Explorer only in affected sessions, logs sizes per user for the trend. Paste `syncro_wrapper_explorer_jumplist_reset.ps1` into Syncro |
| `health/set_explorer_quick_access.ps1` | Lets Explorer open "This PC" and hides recent files / frequent folders in Quick access for every user profile (incl. Default profile), so Explorer and Open/Save dialogs don't wait for file server entries; optional Syncro variable `Action` (`Apply`/`Remove`) |
| `health/perf_recorder.ps1` | Records Windows performance counters every second into a circular log (logman, no install) to catch short freezes that 1-5 min monitoring averages away; `Report` shows peak seconds with top processes and event log warnings for a time window. Syncro variable `Action` (`Start`/`Status`/`Report`/`Stop`). Paste `health/syncro_wrapper_perf_recorder.ps1` into Syncro |
| `health/dependency_probe.ps1` | Times what programs wait on every 5 s in the background (DNS per server, DC LDAP/Kerberos, SMB to NETLOGON and an optional share, TLS to Microsoft 365, ping gateway/internet) and reports slow or failed moments with their time; for stalls while CPU/disk are idle. Syncro variable `Action` (`Start`/`Status`/`Report`/`Stop`). Paste `health/syncro_wrapper_dependency_probe.ps1` into Syncro |
| `files/copy-to-admin/Copy-ToAdminFolder.ps1` | Downloads the content of a public Seafile folder share (recursively, keeps the folder structure) into `C:\_admin` or a subfolder; Syncro variables `ShareUrl` (default: the Hux migration share), `TargetSubfolder`; paste `syncro_wrapper_copy_to_admin.ps1` into Syncro |
| `secure-boot/patch_secure_boot.ps1` | Triggers Windows Secure Boot cert update via registry + scheduled task |
| `secure-boot/deactivate_sure_start.ps1` | Disables HP Sure Start via BCU (HP-only) |
| `hardware/get_bios_info.ps1` | Diagnostic: prints detailed system, BIOS, Secure Boot, TPM, and event log info |
| `drivers/HPIA_update.ps1` | Downloads and runs HP Image Assistant to install all updates |
| `maintenance/schedule_reboot.ps1` | Notifies the logged-in user and schedules a forced reboot in 6 hours |
| `maintenance/Debug-OutlookAuth.ps1` | Read-only diagnostic for Outlook not fetching mail without prompting for a password: device join state, cached token ages, Credential Manager entries, profile accounts, endpoint reachability, recent related event log errors (run as logged-in user); `maintenance/syncro_wrapper_debug_outlook_auth.ps1` is the thin wrapper to paste into SyncroMSP |
| `maintenance/office_licence_cache_cleanup.ps1` | Clears all Office/M365 identity and license caches (run as logged-in user; reboot required after); `maintenance/syncro_wrapper_office_licence_cache_cleanup.ps1` is the thin wrapper to paste into SyncroMSP |
| `maintenance/teams_cache_cleanup.ps1` | Clears classic + new Teams local cache (run as logged-in user; re-login required after) |
| `maintenance/vpn_first_logon_profile_fix.ps1` | Sets local policy to fix failed first domain login over VPN: always wait for network at logon + disable GPO slow-link detection, then gpupdate + reboots the device |
| `identity/set_windows_hello_for_business.ps1` | Disables (or re-enables) Windows Hello for Business via local policy, so Entra-joined devices stop forcing PIN + MFA registration after login; for tenants without Intune (Entra ID Free); optional Syncro variable `Action` (`Disable`/`Enable`) |
| `identity/set_local_admin.ps1` | Adds (or removes) an Entra user to the local Administrators group of one Entra-joined device (`AzureAD\<UPN>`); for tenants without Intune; Syncro variables `UserPrincipalName` (required) and `Action` (`Add`/`Remove`) |
| `identity/hybrid-join-repair/Repair-HybridJoin.ps1` | Checks Microsoft Entra hybrid join on a domain-joined device (prerequisite for Intune auto-enrollment); with `Action = Repair` removes the local `autoWorkplaceJoin = 0` blocker and starts the `Automatic-Device-Join` task, alerts if a GPO sets the blocker. Paste `syncro_wrapper_hybrid_join_repair.ps1` into Syncro |
| `m365/set_outlook_autodiscover_fix.ps1` | Sets (or removes) the Outlook Autodiscover fix for the logged-in user: `ExcludeExplicitO365Endpoint` = 1 and `AlwaysUseMSOAuthForAutoDiscover` = 0 (HKCU); run as logged-in user; optional Syncro variable `Action` (`Apply`/`Remove`) |
| `m365/hux-outlook-signature/Install-HuxOutlookSignature.ps1` | Hux AG only: installs the classic-Outlook signature for the logged-in user from the Seafile package (`Hux-Signatur-Client/`); by default Outlook stays open and the changes apply at its next start (`CloseOutlook = Yes`: close gracefully and restart); roaming signatures off, images embedded; Syncro variables `Location` (default `Auto`: Markus and Claudia -> Winterthur, others Andelfingen), `CloseOutlook`, optional `SetFont`; run as logged-in user; paste `syncro_wrapper_hux_outlook_signature.ps1` into Syncro |
| `maintenance/remove_apps/` | Removes unwanted Win32 and AppX apps based on a per-customer app list |
| `maintenance/file-access-audit/Setup-FileAccessAudit.ps1` | One-time setup on a file server: sets SACL, grows the Security log, deploys a daily collector + weekly report script, registers scheduled tasks — file-level access statistics, no per-user monitoring; optional weekly upload to a Seafile upload link |
| `maintenance/printers/Setup-Printer.ps1` | Generic HP Universal Print Driver (PCL6) network printer setup, parameterized by printer name/IP; per-customer `*_wrappers/` folders hold the thin wrapper scripts that call it (e.g. `vsgn_wrappers/syncro_wrapper_vsgn_d11_32.ps1` for VSGN's "D11-32 Container MFP M430f"; `hux_wrappers/` for HUX's "HP E78630z Andelfingen", incl. a second "Briefpapier" (letterhead) queue sharing the same port) |
| `maintenance/printers/Set-DefaultPrinter.ps1` | Generic engine, sets a printer as default for the logged-in user (`-PrinterName`); per-printer `syncro_wrapper_set_default_*.ps1` kept in Syncro only (not in this repo); must run as the logged-in user, not SYSTEM |
| `maintenance/Backup-UserData.ps1` | Backs up Desktop/Documents/Downloads/Pictures/Music/Videos for every real local user profile to an external drive ahead of a PC replacement; takes `-TargetDrive` (e.g. `E:`) |
| `maintenance/Debug-CalendarPermission.ps1` | Diagnostic (+ opt-in `-Remediate` ACE rewrite, `-CheckCorruption` mailbox repair scan) for "Owner on Get-MailboxFolderPermission but Outlook still blocks calendar item creation" (OWA works fine, Outlook crashes in EMSMDB32.DLL opening the mailbox) — not a permissions problem, points at store/folder corruption; `maintenance/syncro_wrapper_debug_calendar_permission.ps1` is the thin wrapper to paste into SyncroMSP, scoped to the Exchange server asset, Run As logged-in user |
| `maintenance/temp-ssh-access/Enable-TempSSHAccess.ps1` | Temporarily enables OpenSSH Server for a remote support session (installs the capability if missing, starts `sshd`, opens the firewall rule, optionally deploys an `-SshPublicKey`); auto-disables itself again after `-DurationMinutes` (default 60) via a one-time Scheduled Task; `maintenance/temp-ssh-access/syncro_wrapper_enable_temp_ssh_access.ps1` is the thin wrapper to paste into SyncroMSP |
| `maintenance/temp-ssh-access/Disable-TempSSHAccess.ps1` | Immediately reverts `Enable-TempSSHAccess.ps1` (stops `sshd`, restores its original startup type, closes the firewall rule, removes any deployed SSH key, removes the auto-disable task); safe to run even if no session is active; `maintenance/temp-ssh-access/syncro_wrapper_disable_temp_ssh_access.ps1` is the thin wrapper to paste into SyncroMSP |
| `maintenance/bitdefender-diag/Debug-BitdefenderPortLeak.ps1` | Diagnostic for TCP ephemeral port exhaustion caused by Bitdefender GravityZone (`EPSecurityService`): `-Mode Install` registers a one-time boot task that monitors the connection build-up from boot locally and packs a ZIP for Bitdefender support, `-Mode Upload` attaches the ZIP to the asset; `maintenance/bitdefender-diag/syncro_wrapper_bitdefender_diag.ps1` is the thin wrapper to paste into SyncroMSP |
| `security/nemesiis-check/Test-NemesIIS.ps1` | Read-only check for CVE-2026-142748 ("NemesIIS", pre-auth RCE in IIS / ASP.NET on .NET Framework): exposure (IIS + ASP.NET), patch state (December 2026 .NET update, pending reboot), hunting (w3wp child processes, changed webroot files, IIS log patterns); alerts if vulnerable or if hunting finds leads. Paste `syncro_wrapper_nemesiis_check.ps1` into Syncro |
| `security/iis2bleed-check/Test-Iis2Bleed.ps1` | Read-only check for CVE-2026-145705 ("iis2bleed", HTTP.sys memory leak over HTTP/2 / HTTP/3 that can expose the ASP.NET machineKey): HTTP/2 / HTTP/3 switches, HTTPS bindings in HTTP.sys (IIS, AD FS, WAP, SSRS, Windows Admin Center, WinRM HTTPS), patch state (December 2026 Windows update, pending reboot); alerts if exposed and unpatched. Runs on all Windows assets. Paste `syncro_wrapper_iis2bleed_check.ps1` into Syncro |
| `security/persistence-check/Test-Persistence.ps1` | Read-only hunt for attacker persistence ("has someone settled in?"): logging gaps, webshells in IIS webroots, unsigned IIS modules, services, scheduled tasks, autostart/IFEO/accessibility binaries, WMI subscriptions, local admins, remote access tools, Defender exclusions, unsigned dropped files, suspicious outbound connections; alerts on findings. Paste `syncro_wrapper_persistence_check.ps1` into Syncro |

---

## Scripts

### `files/copy-to-admin/Copy-ToAdminFolder.ps1`

Downloads the content of a public Seafile folder share (`https://<server>/d/<token>/`) into `C:\_admin`. Paste `syncro_wrapper_copy_to_admin.ps1` into Syncro; it downloads and runs the current script from this repo.

How: lists the share recursively via the public share-link API (`/api/v2.1/share-links/<token>/dirents/?path=<dir>`) and downloads every file (`/d/<token>/files/?p=<path>&dl=1`), keeping the folder structure. No login needed; password-protected shares are not supported.

Syncro variables: `ShareUrl` (optional, the folder share link; default `https://cloud-storage.itfactory.ch/d/3370c7a0d3894baf90d0/`, the Hux migration share), `TargetSubfolder` (optional, e.g. `Hux` -> `C:\_admin\Hux`).

Existing files with the same name are overwritten, files that exist only locally are left alone. Exit 0 if all files were downloaded; exit 1 with an `ERROR` line (no `Rmm-Alert`) if the share can't be listed, is empty or a download fails. Run as SYSTEM. No asset fields.

### `secure-boot/patch_secure_boot.ps1`

Applies a registry fix and triggers the built-in `Secure-Boot-Update` scheduled task to patch Secure Boot.

---

### `secure-boot/deactivate_sure_start.ps1`

Disables HP Sure Start (`SureStart Production Mode`) via HP BCU. Exits 0 with a message on non-HP hardware. Returns code 6 if Sure Start is hardware-locked — requires manual BIOS setup (F10 at boot) in that case.

---

### `hardware/get_bios_info.ps1`

Collects system, BIOS, CPU, RAM, disk, and network information and prints it to the script output.

---

### `health/rds-performance-diag/Debug-RdsPerformance.ps1`

Read-only performance diagnostic for a Remote Desktop Session Host that gets slower over the week (Office, Explorer, PDF reader, ERP sluggish; browser fine). Not run directly in Syncro: `syncro_wrapper_rds_performance_diag.ps1` is the thin wrapper to paste into **Scripting → Scripts** (download-from-GitHub pattern, no `param()` block). Optional Script Variables `SampleSeconds` (default 15) and `EventDays` (default 7). Run as SYSTEM.

What it collects:
- System: OS, uptime, vCPU/RAM, power plan, Office C2R version, RDS role.
- CPU %, processor queue, pages/sec and per-drive read/write latency, sampled over `SampleSeconds` (WMI perf classes, so it works on German Windows).
- Sessions via the WTS API (not `quser`, which is localized): state, idle time, disconnected since, processes/private memory/handles/GDI/USER objects per session.
- Top processes by CPU, private memory, handles and GDI + USER objects (`GetGuiResources`, which only sees the caller's own session, so the script starts a short hidden SYSTEM probe inside each user session, like `psexec -s -i`; quota 10'000 per process, 65'536 per session: a session that is slow until the user logs off and on again often runs out of these, which handle counts don't show), memory per process name, `explorer.exe` and `spoolsv.exe` size.
- Session-side suspects: non-Microsoft DLLs loaded in `explorer.exe` (shell extensions, overlay/preview handlers), icon overlay handlers, Office COM add-ins (Outlook/Word/Excel) machine-wide and per user with `LoadBehavior`.
- Printers (redirected `TS*` ports), printer drivers, profiles (temp, `.bak`), FSLogix/UPD.
- DNS servers per NIC, DNS and TCP connect latency to file servers (users' mapped drives from the loaded hives, SMB connections) and domain controllers.
- Third-party AV vs. Defender mode, Windows Search, event log counts (2004, 1530, disk 129/153/7/51 from storage drivers only, app hangs/crashes, service crashes, 6008, PrintService).
- A WARN/INFO findings list based on heuristic thresholds (incl. generic Proxmox/KVM CPU model, handle leaks, disconnected sessions).

The output starts with the findings and the snapshot history, followed by the details: Syncro truncates long script output, so the summary must come first. TCP latency is the median of 5 connects after one discarded warm-up connect.

Each run writes `C:\ProgramData\ITFactory\RdsPerfDiag\snapshot_<timestamp>.json` and `report_<COMPUTERNAME>_<timestamp>.txt` (last 60 kept), attaches the report to the Syncro asset via `Upload-File` (Syncro truncates the script output at roughly 10'000 characters) and prints the last 10 snapshots as a table (incl. total GDI/USER objects and the handles of `SyncroLive.Agent.Runner`, which leaks on agent 1.0.76) plus a per-session trend of the last 6 runs (handles / GDI / USER per user, `*` marks a new logon). The first output line shows the upload status, the second the script version (git blob hash of the file, compare with `git hash-object`). Schedule it daily for 1-2 weeks to see whether memory, handles, pool, sessions or printers climb with uptime. Never raises `Rmm-Alert`, always exits 0. No mock module needed: it calls no Syncro functions and can be run by hand (elevated).

---

### `health/syncro-agent-restart/Restart-SyncroLiveAgent.ps1`

Workaround for a handle leak in `SyncroLive.Agent.Runner` 1.0.76.16392 (about 1'600 handles per hour on HBL-SRV02, 150'000 after 3.5 days; updating the main Syncro agent does not update SyncroLive). Not run directly in Syncro: `syncro_wrapper_syncro_live_restart.ps1` is the thin wrapper to paste into **Scripting → Scripts**. Optional Script Variables `HandleThreshold` (default 50000) and `Force` (1 = restart regardless of the count, for testing). Run as SYSTEM, schedule daily (e.g. 03:00).

- Below the threshold it only logs the handle count and exits 0.
- Above it, it registers the one-time scheduled task `ITFactory-SyncroLiveRestart` (SYSTEM, starts after 1 minute) and exits, so the Syncro run always reports back. The task kills the process and waits up to 3 minutes for a new one; if none comes, it restarts the service whose binary is `SyncroLive.Service.Runner.exe` (looked up by path) and waits again. Then it writes `result.json` and unregisters itself.
- The next run reads `result.json` and raises `Rmm-Alert` (category "SyncroLive Restart", exit 1) if the restart failed. It also alerts if the task could not be registered or is still registered after 30 minutes.

Files under `C:\ProgramData\ITFactory\SyncroLiveRestart\`: `restart.log` (one line per run plus the task's lines, last 500 kept), `task.ps1`, `result.json` (deleted once reported). Local test: `Test-Local.ps1 -Force 1` with `Mock-SyncroModule.psm1` (only `Rmm-Alert` is mocked, the restart is real). Remove the script from the schedule once Syncro ships a fixed SyncroLive version.

### `health/set_explorer_quick_access.ps1`

Quick access lists the 20 most recent files and frequent folders, mostly on file server shares. Every time Explorer or an Open/Save dialog (Office, Foxit) shows it, Windows checks each entry and loads icons/thumbnails over the network, which made Explorer take seconds to open on HBL-SRV02. Pinned Quick access folders stay.

- `Action` = `Apply` (default): per user `Explorer\Advanced\LaunchTo` = 1 (open "This PC"), `Explorer\ShowRecent` = 0, `Explorer\ShowFrequent` = 0 (HKCU)
- `Action` = `Remove`: removes the three values, Windows default applies again

Written for every user profile on the device (logged-on users directly in `HKEY_USERS`, others by mounting `NTUSER.DAT`) and the Default profile, so new users get it too. With a domain, the same values can also be set via GPO (User Configuration › Preferences › Registry). New Explorer windows pick it up; an already open Explorer may only show it after an Explorer restart or the next logon. Runs as SYSTEM, paste directly into SyncroMSP (no wrapper), also runs from a SYSTEM remote shell. Raises `Rmm-Alert` (category "Explorer Quick Access") only if a profile fails.

### `health/dependency_probe.ps1`

For "all programs stall now and then, mouse keeps moving, server idle" (HBL-SRV02, 12/2026): the programs wait on something outside the VM. Paste `health/syncro_wrapper_dependency_probe.ps1` into Syncro, run as SYSTEM. Script Variables:

- `Action`: `Start` detects domain, DC, DNS servers and default gateway, writes `C:\ProgramData\ITFactory\DependencyProbe\probe-loop.ps1` and runs it as scheduled task `ITF_DependencyProbe` (SYSTEM, at startup and immediately). Every 5 s, 3 s timeout each: A record of the domain from every DNS server, `outlook.office365.com` via the first one, TCP 389/88 to the DC, listing `\\<DC>\NETLOGON` (and `Share` if set), TLS 1.2 handshake to `outlook.office365.com` and `login.microsoftonline.com`, ping gateway and `1.1.1.1`. One CSV per day (~2 MB), kept 14 days. `Status` shows task, config and last row. `Report` (`From`/`To`, default last 60 min, max 24 h): missing rounds, median/p95/max/failures per check and every round with a slow or failed check. `Stop` removes the task, keeps the CSVs.
- `Share` (optional, for `Start`): UNC path the users work on, e.g. `\\HBL-SRV01\Daten`.

### `health/perf_recorder.ps1`

For "the server freezes for a few seconds now and then": Zabbix and the Proxmox graphs average over 1-5 minutes and flatten such peaks. Paste `health/syncro_wrapper_perf_recorder.ps1` into Syncro (it downloads the current script from GitHub), run as SYSTEM. Script Variables:

- `Action`: `Start` creates the data collector `ITF_PerfRecorder` (CPU per process, processor queue, disk latency/queue, memory, paging, network) every `IntervalSeconds` (default 1) into `C:\ProgramData\ITFactory\PerfRecorder\perf*.blg`, circular with `MaxSizeMB` (default and max 4000; logman cannot start a circular log of 4096 MB or more, needs 3x free), plus a startup task so it survives reboots. `Status` shows state, log size and free space. `Report` analyses `From`..`To` (`yyyy-MM-dd HH:mm`, max 120 min, default the last 20 min; if the window reaches into the file being written, the collector is restarted once to close it, ~2 s without samples): gaps without samples (VM stalled), maxima per minute, seconds above thresholds merged into intervals with the top processes by CPU and I/O, and System/Application warnings and errors (e.g. 1002 Application Hang). `Stop` removes collector and task, keeps the logs. `Start` moves existing logs to `archive\<timestamp>` first (a recreated collector counts from `perf_000001` again); Report finds the file being written via `logman query`, not by its number.
- Counter names are translated via Perflib to the OS language, logman does not accept English names on a German Windows.
- Ask users for the exact time (to the minute) of a freeze and whether everybody or only they were affected; without that the log is hard to use. Freezes without peaks in the report point outside the VM (hypervisor, network, file server).
- The `.blg` also opens in Performance Monitor on any PC.

### `health/explorer-jumplist-reset/Reset-ExplorerJumpList.ps1`

Fix for Quick access taking seconds to open on terminal servers. `%APPDATA%\Microsoft\Windows\Recent\AutomaticDestinations\5f7b5f1e01b83767.automaticDestinations-ms` is Explorer's jump list: every opened folder ends up in it, Explorer builds "Frequent folders" and its taskbar jump list from it, and Windows never trims it. On HBL-SRV02 it was 1.4-2.7 MB per user; Process Monitor showed Explorer reading it ~20'000 times per Quick access load (4-7 s). Deleting it fixed it. Not run directly in Syncro: `syncro_wrapper_explorer_jumplist_reset.ps1` is the thin wrapper to paste into **Scripting → Scripts**. Optional Script Variables `ThresholdKB` (default 1024), `Users` (comma-separated, empty = all) and `WaitSeconds` (default 20). Run as SYSTEM, schedule nightly (e.g. 01:30).

- Logs the size of every user's jump list (trend in the log).
- Above the threshold: kills `explorer.exe` in that user's session(s) first (Explorer would write the list back from memory), copies the file to `.bak`, deletes it, then waits for Explorer to come back (Winlogon, or started as the user in disconnected sessions, never as SYSTEM). Users without a session are reset directly.
- Pinned Quick access folders stay (they are in `f01b4d95cf55d32a…`). "Frequent folders" and Explorer's taskbar jump list history start empty. Other sessions and programs are not touched.
- `Rmm-Alert` (category "Explorer Jump List", exit 1) only if a reset fails or a session is left without `explorer.exe`.

Log: `C:\ProgramData\ITFactory\ExplorerJumpList\reset.log` (last 1000 lines). Also runs from a SYSTEM remote shell without the Syncro module (then without `Rmm-Alert`).

### `health/explorer-restart/Restart-ExplorerSessions.ps1`

Nightly Explorer restart for terminal servers whose sessions get slower over the days (HBL-SRV02: a manual Explorer restart made Explorer, Office file dialogs and Foxit bearable again; users don't want to log off). Not run directly in Syncro: `syncro_wrapper_explorer_restart.ps1` is the thin wrapper to paste into **Scripting → Scripts**. Optional Script Variables `Users` (comma-separated user names without domain, empty = all sessions) and `WaitSeconds` (default 20). Run as SYSTEM, schedule nightly (e.g. 03:30, after the backup).

- Per session (session 0 skipped) it kills all `explorer.exe` processes. Open Explorer windows close; other programs keep running.
- Winlogon restarts the shell on its own in connected sessions, not in disconnected ones (seen on HBL-SRV02). If no new `explorer.exe` appears within `WaitSeconds`, the script starts it as the session's user (`WTSQueryUserToken` + `CreateProcessAsUser`, not with the SYSTEM token).
- A session left without `explorer.exe` (no taskbar) raises `Rmm-Alert` (category "Explorer Restart", exit 1); otherwise exit 0.

Log: `C:\ProgramData\ITFactory\ExplorerRestart\restart.log` (one line per session with memory/handles before the restart, last 500 kept). Local test as SYSTEM: `Test-Local.ps1 -Users <name>` with `Mock-SyncroModule.psm1` (only `Rmm-Alert` is mocked, the restart is real).

---

### `m365/hux-outlook-signature/Install-HuxOutlookSignature.ps1`

Hux AG only. Installs the Hux signature (classic Outlook) for the logged-in user without the user having to do anything. Paste `syncro_wrapper_hux_outlook_signature.ps1` into Syncro, **Run as: logged-in user** (the script refuses to run as SYSTEM, the signature lives in `%APPDATA%` and HKCU).

1. Downloads `/Hux-Signatur-Client/` from the public Seafile share (`https://cloud-storage.itfactory.ch/d/3370c7a0d3894baf90d0/`) into `%TEMP%`. The package itself is maintained in `ifa-helper-scripts` (`email_signature/hux/`) and uploaded to the share by hand.
2. If Outlook is open and `CloseOutlook = No` (default): Outlook is left alone, files and registry values are written anyway and take effect at the next Outlook start (roaming off and `Send Pictures With Document` are read at start). Until then roaming is still on in the running Outlook, which may upload the new signature to the mailbox. Name and mail come from the Office identity and are passed to the installer, so it does not query the running Outlook via COM. With `CloseOutlook = Yes`: closes Outlook gracefully (`CloseMainWindow`, up to 60 s), never kills it; if it doesn't close (open dialog, unsaved draft), the run stops with exit 1 and nothing is changed.
3. Runs `Install-HuxSignatureClient.ps1 -Force -Standort <Location>`: name and mail from the Office account / UPN, signature named after the initials (`franziska.hux@hux.ch` -> `FH`), set as default, roaming signatures off (`DisableRoamingSignatures` = 1, per user; `Set-OrganizationConfig -PostponeRoamingSignaturesUntilLater` does not affect classic Outlook), `Send Pictures With Document` = 1 so logo and banner are embedded instead of sent as `file:///` links.
4. Starts Outlook again if the script closed it, removes the temp folder.

Syncro variables (all dropdowns): `Location` (`Auto` / `Winterthur` / `Andelfingen`, default `Auto`: which address is printed first; `Auto` takes the first name from the mail address (Office identity `@hux.ch`, else the UPN) and picks Winterthur if it is in the script parameter `WinterthurUsers` (default `markus,claudia`), otherwise Andelfingen; stops with exit 1 if no mail address is found), `CloseOutlook` (`No` / `Yes`, default `No`: leave Outlook open, changes apply at the next Outlook start; `Yes`: close gracefully, install, restart), `SetFont` (`No` / `Yes`, default `No`: Outlook compose font Calibri 11 for new mails, replies and plain text; optional, normally not created in Syncro). Exit 0 on success, exit 1 with an `ERROR` line otherwise (no `Rmm-Alert`). No asset fields.

Signatures already uploaded to the mailbox by roaming (visible in Outlook on the web) are not removed by switching roaming off.

### `m365/set_outlook_autodiscover_fix.ps1`

Outlook Autodiscover fix per user (HKCU), replaces the former inline Syncro script "Fix Outlook Autodiscover ExcludeExplicitO365Endpoint & MSOAuth".

- `Action` = `Apply` (default, also when the variable is not set): sets `HKCU\Software\Microsoft\Office\16.0\Outlook\AutoDiscover\ExcludeExplicitO365Endpoint` = 1 (Outlook skips the direct Microsoft 365 endpoint lookup and uses the regular Autodiscover flow) and `HKCU\Software\Microsoft\Exchange\AlwaysUseMSOAuthForAutoDiscover` = 0
- `Action` = `Remove`: removes both values, Outlook default applies again

Paste directly into SyncroMSP (no wrapper), **Run As: Logged in User** — as SYSTEM it would only change SYSTEM's registry, so the script exits 1 in that case. Add a Script Variable `Action` (Dropdown: `Apply`, `Remove`) in Syncro; no `param()` block, because Syncro injects variables at the top of the script. Takes effect after an Outlook restart. Raises an `Rmm-Alert` (category "Outlook Autodiscover") only if setting/removing a value fails.

---

### `identity/set_windows_hello_for_business.ps1`

On Entra-joined devices Windows Hello for Business (WHfB) is on by default: after the first login Windows forces the user to set a PIN **and register an MFA method**, even when MFA is off in the tenant, and the dialog can't be skipped. Tenants without Intune (Entra ID Free) have no central policy for this, so it is set per device — see [wiki guide](https://wiki.prod.itfactory.ch/doc/anleitung-gerate-auf-entra-join-umstellen-mShrrN2FDn).

- `Action` = `Disable` (default, also when the variable is not set): sets `HKLM\SOFTWARE\Policies\Microsoft\PassportForWork\Enabled` = 0 (GPO "Use Windows Hello for Business" = Disabled)
- `Action` = `Enable`: removes the value, Windows default applies again (WHfB on for Entra-joined devices), e.g. when MFA gets rolled out later

Runs as SYSTEM, paste directly into SyncroMSP (no wrapper). To make `Enable` selectable, add a Script Variable `Action` (Dropdown: `Disable`, `Enable`) in Syncro; there is no `param()` block, because Syncro injects variables at the top of the script. Takes effect at the next sign-in; a user already stuck in the setup dialog has to sign out (Ctrl+Alt+Del › Sign out) and back in. Best run right after the Entra join, before the user's first login. Raises an `Rmm-Alert` (category "Windows Hello for Business") only if setting the value fails.

---

### `identity/set_local_admin.ps1`

Makes an Entra user local admin on **this one** Entra-joined device. Without Intune (Entra ID Free) the only central option is the tenant-wide role "Microsoft Entra Joined Device Local Administrator", which applies to all devices — fine for the IFA admin, too broad for a single user. See [wiki guide](https://wiki.prod.itfactory.ch/doc/anleitung-gerate-auf-entra-join-umstellen-mShrrN2FDn).

- `UserPrincipalName` (required, Syncro variable type `runtime`, entered when running the script): e.g. `firstname.lastname@customer.ch`
- `Action` = `Add` (default): `net localgroup <Administrators> AzureAD\<UPN> /add`
- `Action` = `Remove`: same with `/delete`

Runs as SYSTEM, paste directly into SyncroMSP (no wrapper), no `param()` block. Exits 1 if the device is not Entra-joined (`dsregcmd /status`). The group name is resolved from the well-known SID `S-1-5-32-544`, so it works on German (`Administratoren`) and English Windows. Uses `net localgroup` instead of `Add-LocalGroupMember`, because the LocalAccounts cmdlets fail on groups containing unresolvable Entra accounts. Idempotent: "already a member" (1378) and "not a member" (1377) count as success. Error 1332 (account not resolvable) usually means a typo in the UPN; if the UPN is right, let the user sign in once and rerun. Takes effect at the user's next sign-in. Raises an `Rmm-Alert` (category "Local Admin") only on failure.

### `identity/hybrid-join-repair/Repair-HybridJoin.ps1`

Checks whether a domain-joined device is Microsoft Entra hybrid joined and enrolled in Intune, and repairs the join if it is blocked. Paste `syncro_wrapper_hybrid_join_repair.ps1` into Syncro; it downloads the current script from this repo on every run.

Background: user sync via Entra Connect does not bring the devices along. Hybrid join needs the scheduled task `\Microsoft\Windows\Workplace Join\Automatic-Device-Join`; a local policy `HKLM\SOFTWARE\Policies\Microsoft\Windows\WorkplaceJoin` `autoWorkplaceJoin = 0` (left over from an image or an old script) blocks the join and keeps that task disabled. Intune auto-enrollment via GPO only follows once the device is hybrid joined. Guide (German): [Windows-PC nachträglich in Hybrid Join und Intune bringen](https://wiki.prod.itfactory.ch/doc/anleitung-windows-pc-nachtraglich-in-hybrid-join-und-intune-bringen-EdQhX8b8Ie).

Syncro variable `Action` (dropdown, default `Check`):

- `Check`: read-only. Prints DomainJoined, AzureAdJoined, Intune enrollment, `autoWorkplaceJoin` and the join task state. Exits 1 if the device is domain-joined but not hybrid joined, so affected devices stand out in a bulk run.
- `Repair`: only acts if the device is not hybrid joined. Removes `autoWorkplaceJoin`, runs `gpupdate /target:computer /force` and raises an `Rmm-Alert` (category `Hybrid Join`) if a GPO writes the value back, then enables and starts `Automatic-Device-Join` and checks the join again after 60 seconds. A join that is still pending usually completes after the next Entra Connect sync (about 30 min) or a restart plus user sign-in; run `Check` again later.

Runs as SYSTEM. No asset fields. Devices that are not domain-joined exit 0 with a note.

---

### `maintenance/vpn_first_logon_profile_fix.ps1`

Fixes a failed first-time domain login over VPN, where Windows leaves an empty profile folder and login fails with `ERROR_GROUP_NOT_IN_CORRECT_STATE` ("The group or resource is not in the correct state to perform the requested operation"). Root cause is a Group Policy slow-link-detection race condition during profile creation over a high-latency VPN link — see [wiki article](https://wiki.prod.itfactory.ch/doc/erstanmeldung-domanenaccount-via-vpn-schlagt-fehl-FymRUwXiLV). Sets the two policy values locally on the device (equivalent to the domain GPO fix, but scoped to this machine instead of an OU):

- `HKLM\SOFTWARE\Policies\Microsoft\Windows NT\CurrentVersion\Winlogon\SyncForegroundPolicy` = 1 ("Always wait for the network at computer startup and logon")
- `HKLM\SOFTWARE\Policies\Microsoft\Windows\System\GroupPolicyMinTransferRate` = 0 ("Configure Group Policy slow link detection")

Runs `gpupdate /force` and then reboots the device 60 seconds later — these settings only take effect at boot.

---

### `maintenance/file-access-audit/Setup-FileAccessAudit.ps1`

One-time setup logic and source of truth (run indirectly via the SyncroMSP wrapper below — do not upload this file itself to Syncro). Sets up a file-level access statistic for a shared folder: which file, how often, last accessed — no usernames in the export, no per-person monitoring.

Sets the `Object Access -> Audit File System` = Success audit policy itself, locally (`auditpol` + the `SCENoApplyLegacyAuditPolicy` registry value), so no manual GPO edit is required. Caveat: if a GPO already explicitly manages this subcategory on the target server's OU, the next Group Policy background refresh will silently overwrite it back — the script re-checks and prints the result right after setting it so that's immediately visible; if that happens, the durable fix is the GPO itself (`Object Access -> Audit File System` = Success + `Audit: Force audit policy subcategory settings...` = Enabled, applied to the **Domain Controllers OU** / `Default Domain Controllers Policy` if the target server is a DC).

```powershell
.\Setup-FileAccessAudit.ps1 -TargetPath "C:\_Daten\Daten\07 IT\AVOR-Exelprogramme"
```

This:
1. Sets the `File System` audit subcategory to Success (referenced by GUID, not name, since `auditpol` rejects the English name on non-English Windows), then prints the result for verification
2. Sets the SACL recursively on `-TargetPath` (`Get-Acl`/`Set-Acl` with a `FileSystemAuditRule` — `icacls /setaudit` has no documented flag syntax and consistently failed as "invalid parameter")
3. Grows the Security event log (default 1 GB) — daily collection avoids losing events to log rotation between weekly reports
4. Writes `Collect-FileAccess.ps1` (parses event ID 4663 daily, filters out computer/service accounts like `SRV$` or `SYSTEM` so AV/backup/indexer scans aren't counted as accesses, skips directory-level events so folder browsing / this setup script's own recursive SACL sweep isn't counted either, appends to a cumulative CSV) and `Report-FileAccess.ps1` (aggregates the last 7 days) to `-ScriptDir` (default `C:\_admin\FileAccessAudit\Scripts`)
5. Registers two scheduled tasks (SYSTEM): daily collection and a weekly report

Note: `raw.githubusercontent.com` sits behind a CDN and caches responses briefly (~5 min) — the wrapper below adds a cache-busting query string, but if you suspect you're seeing stale content, `curl` the raw URL yourself to check what's actually being served before relying on it.

**`maintenance/file-access-audit/syncro_wrapper_avor_exelprogramme.ps1` — this is the file to copy into the SyncroMSP web interface.** It's a thin wrapper: downloads the current `Setup-FileAccessAudit.ps1` from this repo and runs it with `-TargetPath` hardcoded to the AVOR-Exelprogramme share on `srv`. Follows the standard SyncroMSP script conventions (`Import-Module $env:SyncroModule`, `Rmm-Alert` on failure, `exit 0`/`exit 1`). Paste its contents into Syncro under **Scripting → Scripts** and run once against the `srv` asset — the daily/weekly scheduled tasks it creates then run independently of Syncro from that point on. Since it always fetches the current version at runtime, no manual sync with `Setup-FileAccessAudit.ps1` is needed.

Output: cumulative raw CSV and dated weekly report CSVs under `-ReportDir` (default `C:\_admin\FileAccessAudit\Reports`).

**Optional Seafile upload** (`-SeafileUploadLink https://cloud-storage.itfactory.ch/u/d/<token>/`): the weekly report task then also uploads each report as `<COMPUTERNAME>_WeeklyReport_yyyy-MM-dd.csv` to that Seafile upload link (anonymous upload-link API, no account needed; password-protected links are not supported). Result/errors per run are appended to `FileAccess_Upload.log` in `-ReportDir`; local reports are kept either way. In Syncro, set it via a script variable named `SeafileUploadLink` on the wrapper — **never commit the link, this repo is public**. Note that the link is stored in plain text in the generated `Report-FileAccess.ps1` on the server. To add/change the link on an existing setup, re-run the wrapper (re-applies the SACL sweep, otherwise idempotent).

---

### `maintenance/printers/Setup-Printer.ps1`

Generic engine that sets up a network printer using the HP Universal Print Driver (PCL6). Not a direct SyncroMSP endpoint script — run indirectly via a thin per-printer `syncro_wrapper_*.ps1` (see below), which is what actually gets pasted into Syncro. Takes `-PrinterName` and `-PrinterIP` (plus optional `-PortName`/`-DriverUrl`/`-ColorMode`), so the same driver-install logic is shared across printers/customers instead of duplicated per wrapper.

Downloads the driver directly from `ftp.hp.com` at runtime (`-DriverUrl`'s default — bump it when HP releases a newer UPD version). No SyncroMSP file attachment needed: `ftp.hp.com` is HP's stable static file host, unlike the JS-rendered `support.hp.com` driver pages which can't be scripted against.

Stages every `.inf` in the package via `pnputil`, first trusting the HP signing certificate (unattended `pnputil` otherwise rejects it with "the publisher of an Authenticode-signed catalog has not yet been established as trusted" — that trust is normally granted via an interactive click-through dialog that can't appear when running as SYSTEM). Windows republishes each staged `.inf` under `C:\Windows\INF\oemXX.inf`; `Add-PrinterDriver` has to be pointed at that published copy, not the original extracted file, or it fails with a generic "parameter is incorrect" (HRESULT `0x80070057`). Driver names are parsed out of the `.inf`'s model section (skipping the `[Manufacturer]` section, which has the same "name = target, arch" shape but isn't a model entry) since the exact name varies per driver package.

Removes any existing printer with the same `-PrinterName` first (idempotent) — matched by name only, not port, so a second queue sharing the same physical printer's port (e.g. a "letterhead" queue for a printer that already has a plain-paper queue set up) isn't torn down by this run. Creates the port and printer via `Add-PrinterPort`/`Add-Printer` (`Add-PrinterPort` skips creation if the port already exists, for the same shared-port case), sets the default color mode via `Set-PrintConfiguration -ColorMode` (default `Color`, pass `-ColorMode Monochrome` for B/W-only queues), then cleans up the extracted files and the zip afterward.

**Only installs while the printer is reachable:** the HP UPD reads the device configuration at install time, and a queue installed while the printer is offline ends up monochrome-only. The script therefore first checks TCP 9100 on `-PrinterIP`. If the printer doesn't answer, it installs nothing (an existing queue stays untouched), copies itself to `C:\ProgramData\ITFactory\PrinterSetup\` and registers the scheduled task `ITFactory-PrinterSetup-<queue>` (SYSTEM, every hour). The task re-runs the script with `-Deferred 1`: still unreachable → silent exit; reachable → install, then the task removes itself. After 3 failed installs on a reachable printer the task gives up. Log per queue: `C:\ProgramData\ITFactory\PrinterSetup\<queue>.log`. The Syncro run exits 0 while the setup is pending; installs from different queues/runs are serialized via a global mutex since they share the driver download paths. Queues that were already installed monochrome by an earlier offline run are fixed by re-running the wrapper while the printer is online.

**Two queues, one physical printer:** to set up e.g. a "letterhead" queue (first page from the letterhead tray, remaining pages from the normal tray) alongside a plain-paper queue on the same device, run the script twice with different `-PrinterName` values but the same `-PrinterIP`/`-PortName`. The per-tray "different first page" behavior itself is an HP-driver-specific setting not exposed by `Set-PrintConfiguration` — configure it once manually in the queue's printing preferences (Paper/Quality tab), then replicate via `rundll32 printui.dll,PrintUIEntry /Ss /n "<queue>" /a export.dat g d` (export) and `/Sr` (import) if it needs to be scripted onto other machines.

**Per-printer wrappers**, grouped in a `<customer>_wrappers/` folder each, are the files to copy into SyncroMSP:
- `vsgn_wrappers/syncro_wrapper_vsgn_d11_32.ps1` — "D11-32 Container MFP M430f" at customer VSGN, IP `192.168.0.32`.
- `hux_wrappers/wrapper_hux_E78630z_andelfingen.ps1` — "HP E78630z Andelfingen" at customer HUX, IP `192.168.40.32`, plain-paper queue.
- `hux_wrappers/wrapper_hux_E78630z_andelfingen_briefpapier.ps1` — same HUX printer/port, second "Briefpapier" queue (`-ColorMode Monochrome`); the letterhead-tray-for-first-page behavior itself still needs the one-time manual driver configuration described above.

Each wrapper is a few lines: it downloads and runs the current `Setup-Printer.ps1` from this repo with that printer's fixed `-PrinterName`/`-PrinterIP`, so fixes to the shared driver logic take effect everywhere without editing wrappers again. No Required File attachment is needed. To add another printer, copy an existing wrapper and change the name/IP; to add a second queue for an existing printer, copy the relevant wrapper into the same customer folder, change `-PrinterName` and add `-PortName` pointing at the existing queue's port.

---

### `maintenance/printers/Set-DefaultPrinter.ps1`

Generic engine that sets the given printer (`-PrinterName`) as the default for the logged-in user. Not a direct SyncroMSP endpoint script — run indirectly via a thin `syncro_wrapper_set_default_*.ps1` pasted directly into Syncro (not checked into this repo; kept in Syncro only, per printer/customer).

Sets the printer as default via `Win32_Printer`'s `SetDefaultPrinter()` CIM method rather than the `WScript.Network` COM object, which silently no-ops outside an interactive desktop session context. **Must run as the logged-in user** (Syncro: run as "Logged in user"), since the default printer is a per-user setting — running as SYSTEM sets it for the SYSTEM account's session, not the interactive user's.

---

### `maintenance/Backup-UserData.ps1`

Run directly against the old machine in SyncroMSP (not via the wrapper pattern - the drive letter is a runtime parameter, so there's nothing to hardcode). Plug in the external drive first, then run with `-TargetDrive` set to its drive letter, e.g. `E:`.

Finds real local user profiles via `Get-CimInstance Win32_UserProfile -Filter "Special = False"` rather than listing `C:\Users`, so system/service profiles (Default, Public, systemprofile, LocalService, etc.) are excluded automatically without a maintained exclude list. For each profile, copies `Desktop`, `Documents`, `Downloads`, `Pictures`, `Music`, `Videos` (whichever exist, configurable via `$FoldersToBackup` at the top of the script) via `robocopy /E /XJ` to `<TargetDrive>\UserDataBackup\<mirrored source path>`, logging to `robocopy.log` in that backup folder. The destination mirrors each source path relative to its drive root (e.g. `C:\Users\jdoe\Desktop` -> `...\UserDataBackup\Users\jdoe\Desktop`), so extra absolute paths outside `C:\Users` can be added via `$AdditionalPaths` at the top without colliding with the per-user folders. This is a one-off data transfer, not a recurring backup - no timestamp subfolder, re-running against the same drive merges into the same `UserDataBackup` folder. Assumes standard, non-redirected folder locations (English folder names) - a folder moved elsewhere or OneDrive-redirected won't be picked up.

---

### `maintenance/Debug-CalendarPermission.ps1`

Diagnostic (mostly read-only, two opt-in actions) for a specific mismatch on shared/room mailboxes: `Get-MailboxFolderPermission` already shows a user as `Owner` on the mailbox's calendar folder, but Outlook still throws "You don't have permission to create an entry in this folder" while OWA works fine for the same user. Ruled out in the field for the originating ticket, in order: an Outlook delegate assignment as the source of the "Owner" entry (no `SharingPermissionFlags=Delegate`), a stale client-side Outlook cache (reproduced on a brand new client/profile), a stale ACE fixable by remove+re-add (`-Remediate`, tried, no change), missing mailbox-level rights (granting `FullAccess` didn't fix it either), and it being user-specific (a second user with their own independent `Owner` ACE hit the identical error). Confirmed instead: adding the mailbox as a full additional account in Outlook reliably crashes Outlook with an access violation inside `EMSMDB32.DLL` (Outlook's on-prem Exchange MAPI provider) — not used by OWA/EWS, consistent with OWA working throughout, and pointing at store/folder-level corruption rather than a permissions problem. Remaining escalation: broader `New-MailboxRepairRequest` corruption types via `-CheckCorruption` (below), then a stale/duplicate raw MAPI ACL entry invisible to `Get-`/`Remove-MailboxFolderPermission` — a [documented Exchange pattern](https://blog.icewolf.ch/archive/2022/12/30/how-to-delete-mapi-permission-if-remove-mailboxfolderpermission-does-not/) needing MFCMAPI (`Other Tables` → `ACL Table` on the folder) to find and remove directly.

Not run directly in Syncro — `syncro_wrapper_debug_calendar_permission.ps1` is the thin wrapper to paste into **Scripting → Scripts** (same download-from-GitHub-at-runtime pattern as `syncro_wrapper_debug_outlook_auth.ps1`), scoped to the **Exchange server asset itself**, not a client endpoint. Takes `-MailboxIdentity` (e.g. `siziklein`), `-DelegateIdentity` (e.g. `christa.stocker`), `-FolderName` (default `Calendar`), `-AuditLogDays` (default 90), `-Remediate` (switch, default off), `-CheckCorruption` (switch, default off).

`-CheckCorruption` runs `New-MailboxRepairRequest -DetectOnly` across `ProvisionedFolder`/`SearchFolder`/`MissingSpecialFolders`/`ReplState`/`RestrictionFolder` (batched), then `FolderView` and `AggregateCounts` separately (Microsoft requires these to run alone), polling each job to completion before starting the next — always detect-only, never repairs automatically; it prints the exact repair command if `CorruptionsDetected` is nonzero for any type. Takes several minutes total, so leave it off for routine runs.

Must run with Syncro's **Run As** set to the logged-in user, not System — the `RemoteExchange.ps1` bootstrap (loads Exchange cmdlets into the plain PowerShell host Syncro launches, same bootstrap the EMS shortcut itself runs) opens a WinRM session to the server's own hostname, and as SYSTEM that's a same-machine NTLM authentication attempt, which Windows blocks by default (10-minute hang, then fails). An interactive logged-in account uses Kerberos instead and isn't subject to that block — it also needs to actually hold an Exchange RBAC role (e.g. Organization Management) for the connection and for `Search-AdminAuditLog` to succeed; SYSTEM's computer account normally holds neither.

Checks, in order: (1) unfiltered `Get-MailboxPermission` on the mailbox — confirms whether the user has mailbox-level Full Access at all; (2) `Get-MailboxFolderPermission` on the target folder, specifically the `SharingPermissionFlags` field — a value of `Delegate` there confirms the permission was set via Outlook's own delegate mechanism rather than an admin; identity matching against the delegate resolves through `Get-Recipient` first (DisplayName/Alias/Name/PrimarySmtpAddress), since the cmdlets report the resolved DisplayName, not whatever identity string was passed in; (3) `Search-AdminAuditLog` for `Add-/Set-/Remove-MailboxFolderPermission` calls against the mailbox in the lookback window, to show who/when set it. With `-Remediate`, and only if step (2) found a plain (non-Delegate), valid folder ACE for the delegate, it removes and re-adds that exact same permission to force Exchange to rewrite the ACE cleanly — the standard first attempt before escalating to MFCMAPI. No `Mock-SyncroModule`/`Test-Local.ps1` harness was built for it (see `syncro-new-script` skill guidance) — the remove/re-add is trivially reversible, so the first real Syncro run is the test.

---

### `maintenance/temp-ssh-access/Enable-TempSSHAccess.ps1` / `maintenance/temp-ssh-access/Disable-TempSSHAccess.ps1`

Opens a temporary OpenSSH remote-access window on a Windows endpoint (native `ssh`, no extra tooling), then closes it again on its own so access doesn't linger.

Not run directly in Syncro — `syncro_wrapper_enable_temp_ssh_access.ps1` / `syncro_wrapper_disable_temp_ssh_access.ps1` are the thin wrappers to paste into **Scripting → Scripts** (same download-from-GitHub-at-runtime pattern as `syncro_wrapper_debug_outlook_auth.ps1` etc.); they download the current `Enable-TempSSHAccess.ps1` / `Disable-TempSSHAccess.ps1` from this repo and run it, passing through `-DurationMinutes`/`-SshPublicKey` as Syncro script parameters. Fixes to the real logic then take effect immediately without re-pasting anything into Syncro.

`Enable-TempSSHAccess.ps1` (optionally with `-DurationMinutes 90` etc., default 60):
1. Installs the `OpenSSH.Server` Windows capability if missing (left installed afterwards — harmless, avoids re-downloading it every session).
2. Captures `sshd`'s current startup type into `C:\ProgramData\ITFactory\TempSSHAccess\state.json` **only on first enable of a session**, so `Disable-TempSSHAccess.ps1` can restore the exact original value instead of assuming a default. Re-running `Enable-TempSSHAccess.ps1` while a session is already active just extends the timer without touching that saved state.
3. Sets `sshd` to `Manual` startup and starts it, and makes sure the `OpenSSH-Server-In-TCP` firewall rule is enabled.
4. Deploys a local copy of the disable logic to `C:\ProgramData\ITFactory\TempSSHAccess\Disable-TempSSHAccess.ps1` and registers a one-time Scheduled Task (`ITFactory-TempSSHAccess-AutoDisable`, runs as SYSTEM) that calls it after `-DurationMinutes` — this runs entirely locally, so the auto-revert still fires even if the Syncro connection drops or the machine briefly sleeps (`-StartWhenAvailable`).
5. Optionally writes the expiry timestamp to the `Temp SSH Access Expires` custom asset field (create it first under **Admin → Custom Asset Fields**, type Text) so the current session's expiry is visible directly on the asset in Syncro.
6. Optional `-SshPublicKey "ssh-ed25519 AAAA... comment"` deploys that key for password-less login, in addition to the existing password login (untouched). Written to `C:\ProgramData\ssh\administrators_authorized_keys` — the special path Windows OpenSSH requires for logins by members of the local Administrators group (a regular user's `~\.ssh\authorized_keys` is ignored for admin accounts) — with its ACL locked down to SYSTEM + Administrators only (`icacls /inheritance:r`), since sshd otherwise refuses the file with "bad ownership or modes". Only the key(s) this script itself added are tracked in `state.json` and removed again on disable; any keys already present in that file beforehand are left alone.

Runs entirely invisible to the logged-in user: like all SyncroMSP scripts this executes as SYSTEM in session 0 (no window, no toast), and the scheduled auto-disable task runs `-WindowStyle Hidden` and is registered as a hidden task. `Rmm-Alert` (category `Temp SSH Access`) only fires on failure to enable/disable — routine success is intentionally silent, since a failed *disable* (access left open past its expiry) is the case worth being paged for, not a routine enable/disable.

The Windows-created `OpenSSH-Server-In-TCP` firewall rule is not scoped to a network profile (it applies on Domain/Private/Public alike) — switching the connection profile to "Private" is **not** required for SSH itself to work, so this script doesn't touch it. Power/sleep settings are likewise left untouched; disable sleep manually during a session if the device might go idle.

**`maintenance/temp-ssh-access/Disable-TempSSHAccess.ps1`** reverts everything immediately (stops `sshd`, restores its original startup type, disables the firewall rule again, removes any SSH key(s) it added, removes the scheduled task) — run it from Syncro to end a session early instead of waiting for the timer. Safe to run even with no session active. Its logic is duplicated as an embedded here-string inside `Enable-TempSSHAccess.ps1` (needed so the scheduled task can revert locally without depending on Syncro/network reachability at fire time) — keep both in sync if you change the revert logic.

**Local testing without Syncro** — `Enable-TempSSHAccess.ps1`/`Disable-TempSSHAccess.ps1` call `Import-Module $env:SyncroModule` and then `Rmm-Alert`/`Set-Asset-Field`, both of which only exist once that module (injected by the Syncro agent at runtime) is loaded; running the scripts directly on a machine without Syncro fails on those calls. Two dev-only helper files, not deployed to Syncro, work around that:
- **`maintenance/temp-ssh-access/Mock-SyncroModule.psm1`** — a stand-in module providing no-op `Rmm-Alert`/`Set-Asset-Field` implementations that just print to the console instead of talking to Syncro.
- **`maintenance/temp-ssh-access/Test-Local.ps1`** — sets `$env:SyncroModule` to that mock and runs `Enable-TempSSHAccess.ps1` or `Disable-TempSSHAccess.ps1`:
  ```powershell
  powershell.exe -ExecutionPolicy Bypass -File .\Test-Local.ps1 -Action Enable
  powershell.exe -ExecutionPolicy Bypass -File .\Test-Local.ps1 -Action Enable -DurationMinutes 15 -SshPublicKey "ssh-ed25519 AAAA... me@mac"
  powershell.exe -ExecutionPolicy Bypass -File .\Test-Local.ps1 -Action Disable
  ```
  Run elevated (as Administrator) since the underlying scripts manage services, firewall rules, and scheduled tasks.

---

### `maintenance/bitdefender-diag/Debug-BitdefenderPortLeak.ps1`

Diagnostic for a Bitdefender GravityZone agent (`EPSecurityService`) that fills the dynamic TCP port range within minutes after boot (System log `Tcpip` 4227/4231), after which new outbound connections of other programs fail. Not run directly in Syncro — `syncro_wrapper_bitdefender_diag.ps1` is the thin wrapper to paste into **Scripting → Scripts** (same download-from-GitHub pattern as the other wrappers). The wrapper deliberately has no `param()` block: Syncro injects Script Variables as assignments at the top of the script, which breaks a `param()` block. To choose the mode, add a **Dropdown** Script Variable `Mode` with the values `Install` / `Upload` in the script editor (without it, the wrapper runs `Install`); `MonitorMinutes`, `IntervalSeconds`, `Capture`, `Reboot`, `Targets` can be added the same way if needed.

Once the ports are exhausted, the Syncro agent itself can no longer open new connections — a Syncro script started "right after the reboot" may never arrive, and its result can't be reported back. The script therefore works in three modes:

1. **`-Mode Install`** (default, via Syncro): copies itself to `C:\ProgramData\BDDiag\` and registers a one-time Scheduled Task `ITFactory-BDDiag-Collect` (SYSTEM, at startup). `-Reboot 1` also reboots after 60 s; otherwise reboot manually. Exits 0 without changes if `EPSecurityService` isn't installed.
2. **`-Mode Collect`** (runs locally from the task at boot, no network/Syncro dependency):
   - Monitoring from boot (`-MonitorMinutes` 15, `-IntervalSeconds` 10): EPSecurityService connections per TCP state, free dynamic ports per IPv4/IPv6 (distinct local ports in the range, parsed from `netsh`, works on localized Windows), handles, non-paged pool. Full TCP snapshot once >90 % of the IPv4 range is in use.
   - Once a minute a TCP/443 test to the Bitdefender targets (`-Targets`, default `34.120.68.241,34.54.215.149`) and a control target (`-ControlTarget`, default `1.1.1.1`), logged together with the free-port count and whether the network is up. This separates "target blocked in the network" from "local ports exhausted".
   - `pktmon` capture filtered to the targets (`-Capture 0` disables it, max. 100 MB, converted to `.pcapng`).
   - Afterwards: TLS certificate of the targets, Bitdefender version/update status via `product.console.exe GetVersion`/`GetUpdateStatus`, services, files sorted by modification date, logs, drivers/WFP, network config/profile, event logs incl. MSI/Windows Update installs of the last `-EventDays` (14).
   - Writes `C:\ProgramData\BDDiag\<COMPUTERNAME>_<timestamp>.zip` (starts with `00_SUMMARY.txt`), logs to `C:\ProgramData\BDDiag\collect_task.log`, then removes its own task.
3. **`-Mode Upload`** (via Syncro, once the device is reachable again, e.g. after disabling the agent in GravityZone): attaches the newest ZIP to the asset via `Upload-File`.

TLS caveat: if Bitdefender's own encrypted traffic scan is active, the certificate issuer in `03_tls.csv` may be Bitdefender itself — that is not SSL inspection by the firewall. `Rmm-Alert` (category `Bitdefender Diag`) only fires when Install or Upload fails. No mock module: Collect calls no Syncro functions and can be run by hand (`-Mode Collect -MonitorMinutes 5`, elevated).

---

### `security/nemesiis-check/Test-NemesIIS.ps1`

Read-only check for CVE-2026-142748 ("NemesIIS"): pre-authentication RCE in classic ASP.NET on .NET Framework (3.5, 4.6.2-4.8.1) through IIS, fixed by the .NET Framework security updates of 2026-12-08. ASP.NET Core / .NET 5+ are not affected. Not run directly in Syncro: `syncro_wrapper_nemesiis_check.ps1` is the thin wrapper to paste into **Scripting → Scripts**. Optional Script Variables `LookbackDays` (default 30) and `MaxRuntimeMinutes` (default 8, hunting stops there to stay below Syncro's 10 minute timeout; cut-short steps are reported as `INCOMPLETE` leads; unscanned IIS log files older than `LeadSince` are only info, since they could only add info-only hits). Output is written per phase with elapsed time; IIS logs are scanned newest first. Run as SYSTEM; can run against all Windows assets, machines without IIS finish as `NOT AFFECTED`.

Checks:
- Exposure: W3SVC installed/running, ASP.NET features (`Web-Asp-Net`, `Web-Asp-Net45` / `IIS-ASPNET*` on clients), sites, bindings, physical paths and app pool CLR versions from `applicationHost.config` (no WebAdministration module needed).
- Patch: successful ".NET Framework" updates since 2026-12-08 in the Windows Update history (includes WSUS), December `Get-HotFix` entries, pending reboot, .NET 4.x release and `System.Web.dll` versions for a manual comparison with Microsoft's fixed builds.
- Hunting within `LookbackDays`, only when IIS is installed: shell/recon processes started by `w3wp.exe` (Security 4688 and Sysmon 1, filtered by XPath on the w3wp parent path so only those events are read; reports when neither is logged), script/config/bin files changed in the webroots (leads only if changed alone, not in a bulk update of 5+ files with gaps under 10 minutes, and before the patch install, i.e. 30 minutes before the .NET update entry in the WU history, since the update itself rewrites web.config files; everything else is info), IIS log lines with cookieless session markers (`(S(...))` etc.) or path traversal. Cookieless markers are always collected; path traversal counts only in the URL path (`cs-uri-stem`, not the query string) and only if not answered with 400/404 or a redirect, everything else is counted as scanner noise. Hits answered with 4xx or a redirect are rejected attempts (the injected code did not run): listed in the hit file, no lead and no alert. Only hits answered otherwise (200, 500, ...) are leads. Only hits from `LeadSince` (2026-12-01) on are leads; older hits within `LookbackDays` are listed as info and do not alert. The log patterns are derived from the published attack chain, not official IoCs.

Verdict and exit code: `NOT AFFECTED` / `PATCHED` → exit 0; `VULNERABLE` (no December .NET update found, or reboot pending) → `Rmm-Alert` category `NemesIIS`, exit 1; `REVIEW (...)` (hunting leads) → `Rmm-Alert` category `NemesIIS-Review`, exit 1. A later run that finds the asset `NOT AFFECTED` or `PATCHED` closes the `NemesIIS` alert automatically (`Close-Rmm-Alert`, the ticket stays open); `NemesIIS-Review` alerts are only closed by a human. Full hit lists are written to `C:\ProgramData\ITFactory\NemesIIS\` and attached to the asset with `Upload-File`. Internet exposure is not visible from the host: check port forwards on the firewall.

---

### `security/iis2bleed-check/Test-Iis2Bleed.ps1`

Read-only check for CVE-2026-145705 ("iis2bleed"): out-of-bounds read in HTTP.sys, reachable over HTTP/2 or HTTP/3 only, that can leak memory including the ASP.NET `machineKey` (forged ViewState -> RCE, forged auth cookies). Fixed by the Windows monthly updates of 2026-12-08. Unlike NemesIIS it is not limited to IIS: every service serving HTTPS through HTTP.sys counts (AD FS, Web Application Proxy, SSRS / Power BI Report Server, Windows Admin Center, WinRM HTTPS, HttpListener apps), so run it against all Windows assets. Not run directly in Syncro: `syncro_wrapper_iis2bleed_check.ps1` is the thin wrapper to paste into **Scripting → Scripts**. Optional Script Variable `RotateAfterHours` (default 24). Run as SYSTEM; usually takes seconds. The Windows Update history is read in a job with a 240 s timeout (a busy update agent otherwise blocks until Syncro's 10 minute timeout); WinRM listeners are read from the registry, not from the `WSMan:` drive (which asks to start a stopped WinRM service and hangs). Progress lines carry the elapsed time.

Checks:
- HTTP/2 / HTTP/3: OS build (HTTP.sys has HTTP/2 from build 10240), `EnableHttp2Tls`, `EnableHttp2Cleartext`, `EnableHttp3` under `HKLM\SYSTEM\CurrentControlSet\Services\HTTP\Parameters`.
- HTTPS bindings from the HTTP.sys store (`SslBindingInfo`, `SslSniBindingInfo`, `SslCcsBindingInfo`, fallback `netsh http show sslcert`), IIS identified by its AppId, loopback-only bindings count as local. Installed services that typically use HTTP.sys and WinRM HTTPS listeners are listed for the reader. Per-binding "Disable HTTP/2" flags are not evaluated (bit value not verified), so such bindings still count as exposed.
- Patch: successful monthly Windows updates (`YYYY-MM ...` titles without .NET / servicing stack) since 2026-12-08 in the Windows Update history, pending reboot, last boot after the install.

Verdict and exit code: `NOT EXPOSED` / `PATCHED` → exit 0; `VULNERABLE` (exposed and no update, or update not active yet, with a high-impact service: IIS + ASP.NET, AD FS, Web Application Proxy, Windows Admin Center) → `Rmm-Alert` category `IIS2Bleed`, exit 1; `VULNERABLE (internal service)` (unpatched, but only other HTTP.sys services such as agents, vendor tools, WinRM HTTPS, IIS without ASP.NET: memory leak without a known path to code execution) → exit 0, no alert, fixed by the normal patch rollout. Every verdict except `VULNERABLE` closes an open `IIS2Bleed` alert (`Close-Rmm-Alert`, the ticket stays open), so patched assets clear themselves. When the patch came `RotateAfterHours` or more after release on a machine with IIS + ASP.NET or AD FS, a `ROTATE` line recommends renewing the machineKey / AD FS certificates if the machine is reachable from the internet (no alert). Exploitation leaves no reliable trace in the IIS logs; use `Test-Persistence.ps1` for the aftermath.

---

### `security/persistence-check/Test-Persistence.ps1`

Read-only hunt for attacker persistence on a Windows server or client. Looks at the current state of the machine, not at exploit attempts, so it works after any web/RCE vulnerability (written after NemesIIS). Not run directly in Syncro: `syncro_wrapper_persistence_check.ps1` is the thin wrapper to paste into **Scripting → Scripts**. Run as SYSTEM.

Optional Script Variables: `Since` (`yyyy-MM-dd`, start of the window; empty = 90 days back), `AllowedTools` (regex of expected remote tools, default `Syncro|RepairTech|Kabuto|Splashtop|Bitdefender`), `MaxRuntimeMinutes` (default 8, the file scans stop there and report `INCOMPLETE`), `AllowedUnsigned` (regex on the full path of known unsigned binaries that are never a finding; default covers Proxmox/QEMU guest tools, Gladinet monitor, hMailServer, Npcap), `FixLogging` (`yes`/`no`, default `no`; the only option that changes the machine: enables process creation auditing with command line (skipped on domain controllers, set it via GPO there), raises the Security log to 1 GB, installs/enables IIS HTTP logging and file logging per site).

Checks, printed per phase with elapsed time:
1. Logging health: Security/System log cleared (1102/104, with log name and user), audit policy changes (4719), process creation audit policy off or 4688 stalled, Security log full, IIS HttpLoggingModule missing, IIS logging disabled, ETW-only or stopped per site (> 7 days without a log file, with the site's logging config).
2. Webshells: script files in all IIS webroots; files with webshell code (`Process.Start`, `Assembly.Load(`, `WScript.Shell`, `eval(Request` ...), and files changed since `Since` that are not part of a bulk update. Changed script files are clustered by the newer of write and creation time (installers keep old write times); a gap of more than `BurstGapMinutes` (default 10) starts a new cluster, and clusters with `BulkMinFiles` (default 5) or more files are a bulk update (info only). Per-minute grouping was not enough: an installer copies thousands of other files in between, so its script files trickle in at 1-2 per minute.
3. IIS native global modules not validly signed.
4. Services, 5. non-Microsoft scheduled tasks, 6. Run/RunOnce keys (machine and loaded user hives): unsigned binary, or interpreter (`powershell`, `cmd`, `mshta`, `rundll32` ...) with suspicious arguments (`-enc`, `FromBase64`, `DownloadString`, URLs, hidden window). Services installed since `Since` (System 7045) are listed. Also Winlogon `Shell`/`Userinit`, IFEO debuggers, replaced accessibility binaries (`sethc`, `utilman` ...).
7. WMI event consumers other than the built-in SCM consumer.
8. Local administrators and enabled local users with password dates (info only: LAPS also rotates passwords).
9. Remote access / tunnel tools (AnyDesk, ScreenConnect, ngrok, cloudflared ...) installed since `Since` or running, unless in `AllowedTools`.
10. Defender exclusions on staging folders, drive roots or executable extensions.
11. Unsigned executables/scripts created since `Since` in ProgramData, Users\Public, Windows\Temp, PerfLogs, Windows\Tasks (Syncro/RMM folders and our own Syncro scripts are skipped).
12. Established connections to public IPs by interpreters or unsigned binaries from staging folders (`w3wp` connections are listed but not alerted: Exchange and Gladinet talk to cloud services).

Verdict: `CLEAN` → exit 0; `REVIEW` → `Rmm-Alert` category `Persistence` (first findings in the body), exit 1. Findings are leads: vendor software also ships unsigned binaries. `CLEAN` means no traces found, not proof: fileless access through an unpatched web app leaves none. The full report (including info lines not printed in Syncro) goes to `C:\ProgramData\ITFactory\Persistence\` and is attached to the asset with `Upload-File`.

---

### `maintenance/remove_apps/`

Removes unwanted Win32 and AppX/Store apps from Windows endpoints. Uses the GitHub wrapper pattern — only a thin wrapper script lives in SyncroMSP; the logic and app lists are maintained in this repo.

**Structure:**
```
maintenance/remove_apps/
  core.ps1                        ← removal engine (downloaded at runtime)
  syncro_wrapper_<name>.ps1       ← SyncroMSP wrapper per app list (upload this)
  applists/
    <name>.ps1                    ← app list: $AppxPackages and $Win32Apps arrays
```

**Adding a new app list:**
1. Create `maintenance/remove_apps/applists/<name>.ps1` with `$AppxPackages` and `$Win32Apps` arrays
2. Copy an existing wrapper (e.g. `syncro_wrapper_vsgn_image_cleanup.ps1`), rename it to `syncro_wrapper_<name>.ps1`, and set `$AppList = '<name>'`
3. Push to `main` — existing wrappers in SyncroMSP pick up list changes immediately, no re-upload needed
4. Upload the new wrapper to SyncroMSP under **Scripting → Scripts**

**App lists:**

| File | Customer / use case |
|---|---|
| `applists/vsgn_image_cleanup.ps1` | VSGN — removes apps from old image |

---

## Deployment

1. In SyncroMSP, go to **Admin → Custom Asset Fields** and create the fields listed above for each script you deploy.
2. Upload the script under **Scripting → Scripts**.
3. Assign to a policy or run manually against assets as needed.

### GitHub wrapper pattern

To avoid re-uploading scripts to SyncroMSP on every change, keep a thin wrapper in SyncroMSP that pulls and executes the latest version from this repo at runtime:

```powershell
# To avoid re-uploading scripts to SyncroMSP on every change, keep a thin wrapper in SyncroMSP that pulls and executes the latest version of the script
# https://community.syncromsp.com/t/take-command-master-scripting-with-github/18746
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$url = "https://raw.githubusercontent.com/it-factory-ag/syncroMSP-scripts/main/hardware/get_bios_info.ps1"
Invoke-Expression (New-Object Net.WebClient).DownloadString($url)
```

See the [SyncroMSP community post](https://community.syncromsp.com/t/take-command-master-scripting-with-github/18746) for details.


# Todos
- Health Script
-- Health script: runs only once a day
- Script: set Firefox bookmark, change browser language
-- bookmarks must be placed in folders
-- Bookmark bar
--- Folder: Suchen, 1/2 Klasse, 3/4 Klasse, 5/6 Klasse
--- Link: Schabi 