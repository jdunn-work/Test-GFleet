# Test-GFleet v0.5

Checks every enabled computer in Active Directory whose name ends with "g" (the new GMKtec PCs, for example INS07g) for unexpected restarts, blue screens, fatal hardware errors, failed crash dumps and application crashes, and collects the hardware, firmware, memory, storage and configuration facts that can show what the PCs with restarts have in common. Read-only: it reads event logs, file lists, WMI/CIM data and the driver list over WinRM and changes nothing.

## Run

    Test-GFleet.cmd
    Test-GFleet.cmd -Computer PS04G             (test on one PC first)
    Test-GFleet.cmd -Days 30 -ScheduledTime 03:20

Allow three to six minutes for the whole fleet.

| Switch | What it does |
|---|---|
| -Computer | Check only these PCs (skips the AD search). |
| -NameFilter | AD name pattern. Default `*g`. |
| -Days | How far back to read. Default 14, 1 to 90. |
| -ScheduledTime | Time of the daily scheduled reboot. Default 03:20. |
| -ScheduledWindowMinutes | Events this close to that time count as "near the scheduled reboot". Default 10. |
| -PreMinutes / -PostMinutes | Window for the before-crash events, around the last "alive" time. Default 10 before, 30 after (never past the restart). |
| -MinCleanLogDays | A PC counts as "no restarts" only if its System log covers at least this many days. Default 3. |
| -NoPreCrash, -NoDrivers, -NoHardware | Skip that collection. |
| -NoHtml | Do not write the colored HTML copy of the log. |
| -ThrottleLimit, -TimeoutMs | PCs handled at the same time (32), TCP wait per PC (2000 ms). |
| -LogDir | Where the output files go. Default: Logs beside the script. |

## New in v0.5

- Disk problems are always flagged per PC: `disk-error` (Disk 7, 11, 51, 153; Ntfs 50, 55, 57), `drive-reset` (stornvme/storahci 129), `io-stall` (Storport 557, an I/O took 30 seconds or more).
- Fixed a flaw: the hourly Storport event 524 filled the 200-event limit of the Storport query, so on PCs with more than about 8 days of log the older Storport events were missing. 524 is now counted separately (inventory column Storport524).
- New flags: `wake-restart`, `long-gap-restart` (probably off, asleep or power lost, not a crash), `cpu-limited`, `build-differs`.
- Inventory CSV: thermal zone temperatures and CPU percent of maximum frequency (one reading, not a history), disk-error, reset, stall, wake-restart and power-loss counts.
- Section 13 and `_vendor.csv`: a short list of the issue types with PC and event counts.
- `-Days` goes up to 365.

## New in v0.4

- Smart App Control state per PC (0 = off; 1 or 2 = on or in evaluation) in section 9, the inventory CSV and a section 6 warning.
- BlackBox recorder service state (and version) per PC.
- The NVMe "max temperature" is no longer used (it is the drive's own limit and reads the same on every PC); the current temperature is checked against 75 C.
- Storage problem events: broken down by source and ID with rates per PC-day for PCs with and without restarts. Only an unusually high rate per day (more than twice the fleet median, at least 50 events) counts as a finding; every PC logs some.
- Storage events in the 10 minutes before each crash compared with chance, split by crashes that did and did not write a dump.
- Section 10, line G: how often the System log kept recording after the alive stamp stopped.

## New in v0.3

- **Memory inventory** per module: slot, maker, part number, serial, capacity, rated and configured speed, voltage, type; plus the memory array (slots, maximum capacity, ECC).
- **Board, chassis, BIOS and embedded controller** versions and serials, CPU name and raw microcode value.
- **NVMe** model, firmware, serial, wear, temperature, uncorrected errors, longest read/write/flush latency, and the **PCIe link** speed and width.
- **Configuration**: pagefile size and peak use, dump settings, Fast Startup, hibernate, modern standby, VBS and HVCI, the Reliability time-stamp interval, kernel file version, Windows install date, free space on C:.
- **Event 41 extra fields** (power button, sleep, checkpoint, WHEA boot errors), **application crashes** (app, module, exception code), kernel/LiveKernel/BlueScreen WER records, storage problem events from stornvme, storahci, storport, Disk, Ntfs, partmgr and the Storport logs, sleep and resume events, CPU speed limited by firmware.
- **Silence before each restart**: the last System log entry before the restart, and how many entries were logged in each 5-minute slice before it.
- **Colored HTML log**: open the `.html` file in Word and the colors stay.
- **Full WHEA records** in a separate `_whearaw.txt` file (the earlier version cut them off).
- Before-crash windows no longer include the first seconds of the next boot. `short-log` now means fewer than -MinCleanLogDays days of log. Blue screen names added for 0x13A, 0x9F, 0x7F, 0x77, 0x7B, 0xC4, 0x24.

## Sections of the output

| Section | Content |
|---|---|
| 1 to 3 | Finding the computers, which are on, reading them. |
| 4 | One row per computer. |
| 5 | Details per PC: each unexpected restart with its Event 41 fields, the log silence, and the events around it; hardware line; fatal WHEA events; dump files. |
| 6 | Fleet summary and findings. |
| 7 | Events that show up before crashes more often than chance. |
| 8 | Drivers and software compared between PCs with and without restarts; driver sets. |
| 9 | **Memory modules per PC and memory sets; every setting compared between PCs with and without restarts.** |
| 10 | **Timing: gap between the last alive stamp and the restart, log silence, uptime at the crash, hour of day, resume from sleep, Event 41 flags.** |
| 11 | **NVMe health and latency, PCIe link, storage events, dump-failure stage, application crashes, LiveKernel reports, CPU limited by firmware.** |
| 12 | **PCs with no issues**, PCs with only corrected WHEA events, PCs with too little log, and PCs that never booted at the scheduled time. |

## How to read sections 9 to 11

- A value "separates" when at least 3 PCs have it, at least 3 do not, and the share of PCs with restarts differs by 40 points or more. It is a correlation on small groups. A value that separates may only mark a group of PCs that were set up together (same image, same day).
- PCs without restarts count as the comparison group only if they have at least `MinCleanLogDays` of log.
- A blank NVMe value means the drive did not report it. The PCIe link values are raw numbers from Windows; a link "below max" is flagged when the current speed or width is lower than the maximum.
- Dump failures: volmgr Event 161 with BugCheckProgress. Microsoft does not document the value. The same value every time means the dump fails at the same stage.

## Output files (Logs folder)

| File | Content |
|---|---|
| Test-GFleet_<date>.log | The screen output. |
| Test-GFleet_<date>.html | The same output with colors (opens in Word). |
| Test-GFleet_<date>.csv | One row per computer. |
| Test-GFleet_<date>_events.csv | Every restart, bug check, WHEA, dump-failure, storage, boot, power, application-crash and kernel-report event. |
| Test-GFleet_<date>_precrash.csv | Critical/Error/Warning events around each unexpected restart. |
| Test-GFleet_<date>_drivers.csv | Every driver and vendor software item, per PC. |
| Test-GFleet_<date>_inventory.csv | One row per PC: board, BIOS, CPU, memory modules, NVMe, PCIe link, configuration, restart counts. Send this one to the vendor. |
| Test-GFleet_<date>_whearaw.txt | Raw WHEA records (all fatal ones, and up to 3 informational ones per PC). |

## Limits

- Event logs only keep what Windows retained; the Log column shows how many days that was. A PC with a short log has had little chance to show a restart.
- It cannot read inside a dump. Open the dump in WinDbg (`!analyze -v`). A "mini kernel dump" does not contain the memory that was corrupted.
- The inventory is best effort: each part is read separately, and a part that fails is left blank. If a whole group is blank on every PC (for example the PCIe link), tell me and I will change how it is read.
- Times are each PC's own clock. The 6008 "last alive" time is parsed from an English-format message.
- Exit code: 0 nothing found, 1 findings that need a look, 2 a PC had an unexpected restart or a fatal WHEA event, 3 could not run.
- v0.3 was not run before delivery. Send back the log if anything misbehaves.
