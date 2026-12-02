# SmbusIinFix — Acer Nitro ANV16-42 / ANV16-61 (`KH62H` V1.11 / V1.15)

**SmbusIinFix** eliminates Turbo Mode battery drain on Acer Nitro `ANV16-42` / `ANV16-61` (`KH62H` EC firmware) when using an **180 W or 230 W barrel adapter**, while keeping Windows **Core Isolation (Memory Integrity) ON**.

Unlike `ProjectHookFix` (which modifies `EC[0x04]` and triggers the ~60 W fallback on `KH62H`), **SmbusIinFix** leaves `EC[0x04]` untouched at stock `0x06` and raises the **TI BQ24780S** Charger IC input current limit (`IIN_HOST`, register `0x3F`) directly over the EC ACPI SMBus mailbox (`SMPR = 0x08 / 0x09`) via signed **PawnIO + `LpcACPIEC.bin`**.

---

## Technical Architecture

- **Install Directory:** `C:\ProgramData\SmbusIinFix`
- **Scheduled Task:** `SmbusIinFix_Watchdog` (runs as `SYSTEM`, `MultipleInstancesPolicy = IgnoreNew`)
  - **Triggers:** System Startup, Any User Logon, Sleep/Hibernation Resume (`Power-Troubleshooter` Event ID `1`), Modern Standby / Resume (`Kernel-Power` Event IDs `107` and `507`).
- **Startup Hardware Diagnostics (Fail-Safe):**
  - Verifies TI Manufacturer ID (`0xFE == 0x0040`) and BQ24780S Device ID (`0xFF == 0x0038`) on SMBus channel `0`, slave `0x12`.
  - Verifies `EC[0x04] == 0x06` (barrel AC) and `IIN_HOST (0x3F)` is within the expected `5 mOhm` sense-resistor range (`0x0800..0x1200`) before any write occurs. Aborts automatically on unexpected readings.
- **Optimal Loop Timing:**
  - **Active (Barrel AC connected):** `75 ms` polling interval. Because the EC timer refreshes `0x3F` every ~4–5 seconds, `75 ms` keeps the average recovery window under ~38 ms (eliminating battery drain) while reducing EC SMBus bus traffic by ~33% vs `50 ms` and releasing `Global\Access_EC` between ticks so HWiNFO64 and NitroSense run smoothly.
  - **Standby (Unplugged / Battery / USB-C PD):** `1500 ms` OS-only check (`GetSystemPowerStatus`) with **zero SMBus writes**. Automatically detects AC unplug, pauses cleanly, and resumes enforcement after barrel AC is plugged back in.
- **Power Profiles (`Rac = 5 mOhm`, effective current = `2 x register value`):**
  - **`160W` (Default):** `0x1000` (`8192 mA` effective, ~160–165 W) — recommended for daily use.
  - **`180W` (Optional):** `0x1100` (`8704 mA` effective, ~175–180 W) — requires a 180 W or 230 W barrel adapter.

---

## Prerequisites

1. **PawnIO** installed (`https://pawnio.eu`).
2. **180 W or 230 W Acer barrel charger** connected (do NOT use `160W` or `180W` profiles with the stock 135 W charger).
3. Run all commands below in **Windows PowerShell (Run as Administrator)**.

---

## Commands & Usage Guide

### 1. Pre-Install Diagnostic (Read-Only Check)
From the extracted `SmbusIinFix` folder:
```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\smbus_iin_ctl.ps1 -Action Diagnostic
```

### 2. Test Without Installing (Portable / No Scheduled Task)
If you want to test the loop live before installing to `C:\ProgramData\SmbusIinFix`, run `smbus_iin_daemon.ps1` directly from the extracted folder. It makes no permanent system changes, creates no Scheduled Task, and runs with the built-in **`160W` (`0x1000`, `75 ms`)** default:
```powershell
# Run default 160W loop directly (leave this window open while testing; press Ctrl+C to stop)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\smbus_iin_daemon.ps1
```
*(Optional — monitor live logs in a second PowerShell window from the same folder:)*
```powershell
Get-Content .\smbus_iin_daemon.log -Wait
```
*(Optional — test the `180W` / `0x1100` profile without installing:)*
```powershell
'{"Profile":"180W","TargetWord":"0x1100","PollIntervalMs":75,"StandbyIntervalMs":1500}' | Set-Content .\test_180w.json -Encoding UTF8
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\smbus_iin_daemon.ps1 -ConfigPath .\test_180w.json
```
Press **`Ctrl + C`** in the loop window to stop testing. The EC automatically restores the stock `135 W` (`0x0CC0`) limit within ~5 seconds.

### 3. Install (Default `160W` Profile + Auto-Start Task + Start Loop)
Copies all files to `C:\ProgramData\SmbusIinFix`, runs hardware diagnostics, registers the auto-start Scheduled Task, and starts the loop immediately:
```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\smbus_iin_ctl.ps1 -Action Install
```
*(Optional: install directly with the `180W` profile: add `-Profile 180W`)*

### 4. Switch Power Profile (`160W` <-> `180W`)
Takes effect automatically within ~2 seconds without rebooting:
```powershell
# Switch to 180W (0x1100 / 8704 mA)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\ProgramData\SmbusIinFix\smbus_iin_ctl.ps1" -Action SetProfile -Profile 180W

# Switch back to default 160W (0x1000 / 8192 mA)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\ProgramData\SmbusIinFix\smbus_iin_ctl.ps1" -Action SetProfile -Profile 160W
```

### 5. Start / Stop the Loop Manually
```powershell
# Stop the background loop (EC restores stock 135W limit within ~5 seconds)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\ProgramData\SmbusIinFix\smbus_iin_ctl.ps1" -Action Stop

# Start the background loop
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\ProgramData\SmbusIinFix\smbus_iin_ctl.ps1" -Action Start
```

### 6. Disable / Re-Enable Auto-Start Scheduled Task
Prevents automatic startup on boot, logon, sleep, or hibernation resume without uninstalling:
```powershell
# Disable auto-start task
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\ProgramData\SmbusIinFix\smbus_iin_ctl.ps1" -Action DisableAutoStart

# Re-enable auto-start task
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\ProgramData\SmbusIinFix\smbus_iin_ctl.ps1" -Action EnableAutoStart
```

### 7. Check Status & Live Telemetry
```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\ProgramData\SmbusIinFix\smbus_iin_ctl.ps1" -Action Status