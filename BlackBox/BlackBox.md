# BlackBox v0.1

A small "flight recorder" for Windows PCs. It runs as a service (as SYSTEM), writes one line to a local log every 15 seconds, and sends the newest lines to the upload share, so that after an unexpected restart there is evidence of what the PC was doing in the minutes before it. Built for the GMKtec K15 "g" PCs, usable on any PC.

Not run before delivery. I could not compile or run Windows code where I wrote it. Expect to send back compiler errors from the first build.

## What is in the zip

| File | Purpose |
|---|---|
| BlackBox.cs | The program (one file). |
| Build-BlackBox.cmd | Compiles it to BlackBox.exe with the C# 5 compiler that ships with Windows. No SDK needed. |
| Deploy-BlackBox.cmd / .ps1 | Install, update, check and remove it on remote PCs. Also reads Smart App Control state. |
| Read-BlackBox.cmd / .ps1 | Shows what a PC was doing before each restart. |
| BlackBox_Computers.txt | The pilot list (PS04G, ACCT02G, BUSOFF03G, PS03G, PS06G, INS06G). Edit freely; updates will not replace it. |

## Steps

1. Run `Build-BlackBox.cmd` on MIS06. ThreatLocker may have to allow `csc.exe` for the build.
2. Approve the new `BlackBox.exe` in ThreatLocker by hash. Every rebuild is a new hash and needs approving again.
3. Make sure Smart App Control is off on the pilot PCs: `Deploy-BlackBox.cmd -Action Sac` (read-only).
4. `Deploy-BlackBox.cmd -Action Install` installs on the pilot list, checks that the service runs, and runs the share test as SYSTEM.
5. Next morning: `Deploy-BlackBox.cmd -Action Status`.
6. After a crash: `Read-BlackBox.cmd -Computer PS04G`.

## What it records

One sample line every 15 seconds (about 290 bytes): heartbeat number, uptime, CPU %, DPC and interrupt %, free memory, commit %, kernel non-paged and paged pool, process/thread/handle counts, page-ins, disk read/write latency (ms), disk queue, disk busy %, how long the last log flush to disk took, gateway ping and DNS time (a random name under the domain, so it is not cached), the three busiest process names, the two largest by memory, upload counters, and the signed-in user name.

Also copied into the same log as they happen: every Critical/Error/Warning event from the System log, all WHEA hardware events, sleep/resume (Kernel-Power) events, Critical/Error events from the Application log (provider and ID only), session changes (logon, logoff, lock), power events, NVMe health once an hour (temperature, wear, error counters, longest latencies).

Never recorded: window titles, command lines, URLs, file names, typed text. Process names (image names) and the signed-in user name are recorded. Windows event descriptions from the System log are kept (cut to 170 characters); they can contain a volume or device name.

Local logs: `C:\ProgramData\BlackBox\Logs\BlackBox_yyyyMMdd.log`, 30 days kept (about 50 MB per PC at 15 seconds). The folder inherits the normal ProgramData permissions, so any user on the PC can read the logs but not change them. Local logging pauses below 10 GB free on C:; uploads continue.

## How a restart is noticed

When the service stops properly (a restart, a shutdown, or `sc stop`), it writes `CLEAN-STOP`. When the service starts and the newest log has no CLEAN-STOP after its last START, it writes `UNCLEAN-RESTART` with the time of the last heartbeat (15-second precision). That is independent of Windows' own "alive" time stamp, which in the first scan was 0 to 25 minutes before the restart.

About 3 minutes after boot it asks Windows for Event 41, Event 6008, Event 1001 (bug check code) and Event 161 (dump failure) since the last heartbeat, lists new dump files, and writes `POSTBOOT ... CONFIRMED by Windows` or `NOT CONFIRMED`. NOT CONFIRMED usually means the PC was powered off, or the service was killed, rather than crashed. At about 10 minutes it looks again for dump files that appeared later.

Fast Startup note: a normal "Shut down" with Fast Startup should still stop services and write CLEAN-STOP. I have not verified that on these PCs. If a PC shows UNCLEAN-RESTART lines that are all NOT CONFIRMED, tell me.

## The off-box "last words" (why it exists)

The log lives on the PC's own disk, and the disk is one of the things we suspect. If it stalls before a crash, the local log stops early or never gets written, and nothing is left to read.

So the recorder keeps the newest log lines in memory and, every 15 seconds, overwrites ONE 8 KB file on the upload share (`Black-Box_<PC>_last.txt`) with them. It keeps one connection open and writes through, so the file on the server is current to within about 15 seconds. It does not depend on the PC's disk at all. Every 5 minutes it also replaces `Black-Box_<PC>.txt` with the last 2 hours of lines. After an unexpected restart it uploads one `Black-Box_<PC>_incident_<time>.txt` plus any dump file under 64 MB.

Cost: about 8 KB per PC every 15 seconds, so 6 PCs send under 0.2 GB a day; 50 PCs about 1.2 GB. Files are overwritten, not appended, so the share does not grow except for incident files and dumps.

Caveat: this assumes the service keeps running while the disk stalls. If its memory has to be paged back in from a stalled disk, it stops too. The pilot will show whether that happens (the `last` file stopping earlier than the local log would be the clue).

## The upload share

The service reaches `\\pcs-file-sv1\uploads` as the computer account (DOMAIN\PC$), because it runs as SYSTEM. The share must let computer accounts create files and overwrite their own. Authenticated Users normally includes computer accounts, but I could not read the share's permissions from where I work. `Deploy-BlackBox -Action ShareTest` (or `BlackBox.exe /selftest` run as SYSTEM) tests exactly what the recorder does: create, overwrite shorter and longer, keep one handle open and write through, create a unique file, and (information only) whether reading and listing are denied. If it fails, the log shows `UPLOAD-FAIL` lines with the Windows error, and the local logging carries on.

The program never checks whether a file exists (a blind share may deny that); it opens the file for writing and reports what happens. If the normal write request is refused it retries asking only for Write Data + Append Data. A file made by one computer account is owned by that account, so overwrites keep working; a rebuilt PC with a new computer account may need its old file deleted by an admin (the program tries `_last-2` and `_last-3` names).

## Smart App Control and ThreatLocker

- Smart App Control (SAC) blocks programs that are not signed by a trusted publisher or known to Microsoft. An unsigned BlackBox.exe is blocked wherever SAC is on, whatever ThreatLocker says. Registry value `HKLM\SYSTEM\CurrentControlSet\Control\CI\Policy\VerifiedAndReputablePolicyState`: 0 = off. Values: 0 = off, 1 = ON, 2 = EVALUATION (blocks nothing, but can switch itself on). The deploy script refuses to install at 1, and at 2 unless you add `-AllowEvaluation`.
- On Windows 11 24H2 build 26100.8116 and later, SAC can be switched on and off in Windows Security without reinstalling. Turn it off there; the deploy script does not change it for you.
- ThreatLocker: approve by hash. Each rebuild changes the hash. A certificate rule would survive rebuilds, but needs a signing certificate.
- Signing costs money: Microsoft's Artifact Signing is $9.99 a month (Basic). It is open to organizations in the US, Canada, EU and a few other countries, and I could not tell whether Guam qualifies. A self-signed certificate does not satisfy SAC. Not needed if SAC stays off.

## Reading the results

`Read-BlackBox.cmd -Computer PS04G` reads `\\PS04G\C$\ProgramData\BlackBox\Logs` and, for each UNCLEAN-RESTART, shows the last 24 samples before the last heartbeat with odd values marked `!`, a summary (minimum / median / maximum of CPU, memory, pool, handles, disk latency, queue, flush, gateway, DNS), the events logged in that window, and Windows' evidence after the restart. `-Path` reads the share files instead (`Black-Box_PC_last.txt`, `..._incident_*.txt`).

What to look for: disk latency or flush times climbing, or a DISKSTALL note, before the end; free memory falling or non-paged pool growing; the last log line being a minute or more before the restart (the PC went quiet) versus right up to the end (sudden failure); gateway or DNS failures; the same busiest process each time.

## Settings

`C:\Program Files\BlackBox\BlackBox.ini` (only administrators can edit it), read when the service starts. Created with the defaults on install. Keys: IntervalSeconds (15), RetentionDays (30), MinFreeGB (10), UploadEnabled, UploadPath, UploadPrefix (Black-Box_), LastWordsEnabled, LastWordsSeconds (15), TailMinutes (5), TailHours (2), UploadDumps, MaxDumpUploadMB (64), NetProbeSeconds (30), DnsProbeName (empty = the PC's domain), HealthMinutes (60). Change one, then `sc stop BlackBox` and `sc start BlackBox`.

## Limits and risks

- It observes; it cannot fix a crash. A kernel-level fault that freezes everything leaves the last 15 seconds unrecorded.
- It is user-mode only (no driver), so it cannot blue-screen a PC. It does read performance counters, enumerate processes every 15 seconds and query NVMe health hourly; that is light, but on a fragile PC watch the first day.
- A recorder that restarts after a power loss and one that restarts after a crash look the same until the post-boot check; read the CONFIRMED / NOT CONFIRMED line.
- Times are each PC's own clock.
- `BlackBox.exe /console` runs it in the foreground for testing (do not run it beside the service).
- To remove: `Deploy-BlackBox.cmd -Action Uninstall` (add `-RemoveData` to delete the local logs).

## Version

BlackBox.exe shows its version with `/version` and in the file properties. This is v0.1; the first build will be v0.1 until a pilot run shows no bugs, errors or warnings.
