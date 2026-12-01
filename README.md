# Acer Nitro V15 / V16 / V16S — BIOS & EC Power Limit Unlock Guide

A comprehensive technical guide covering the root causes of the **~135 W input power limit** and **Hybrid Power battery drain** observed across Acer Nitro V15, V16, and V16S laptops, along with safe runtime unlock solutions, a full BIOS/model compatibility matrix, and setup instructions.

> [!IMPORTANT]
> The tools in this repository **do not modify or flash your BIOS**. They update a single Embedded Controller (EC) RAM register at runtime over standard ACPI EC I/O ports (`0x62` / `0x66`)—using the official signed **PawnIO** driver (`LpcACPIEC.bin`) on Windows *(Linux support is planned for the future)*. On Windows, a Scheduled Task re-applies the change automatically at boot, logon, and wake from Sleep/Hibernate, and can be completely uninstalled with a single command.

---

## Table of Contents

1. [What Problem Are We Solving? (Input Power Limit, Hybrid Power & Battery Drain)](#1-what-problem-are-we-solving-input-power-limit-hybrid-power--battery-drain)
2. [Technical Root Causes & How the Solutions Work](#2-technical-root-causes--how-the-solutions-work)
3. [Device & BIOS Variant Compatibility Matrix](#3-device--bios-variant-compatibility-matrix)
4. [Windows Installation & Management (PowerShell + PawnIO)](#4-windows-installation--management-powershell--pawnio)
5. [Important Warnings & Disclaimer](#5-important-warnings--disclaimer)
6. [License](#6-license)
7. [Donate](#donate)

---

## 1. What Problem Are We Solving? (Input Power Limit, Hybrid Power & Battery Drain)

On many Acer Nitro V15, V16, and V16S laptops, total wall/adapter power delivery is artificially capped at **~135 W** under heavy gaming, rendering, or combined CPU+GPU workloads—even when the hardware and power adapter are capable of more.

- **Input Power Limit:**  
  In wall-meter measurements on the reference `ANV16-41` unit (BIOS `1.04` → `1.05`), BIOS `1.04` could pull over 200 W from the wall with a 230 W adapter. After updating to BIOS `1.05`, the exact same hardware was restricted to ~138 W at the wall with the stock charger and ~143 W with a 230 W charger—corresponding to a fixed **~135 W** input limit inside the laptop.
- **Hybrid Power & Battery Drain:**  
  Under sustained full load, a modern CPU and dedicated NVIDIA RTX GPU can easily draw 150 W–200 W+ combined. When the laptop refuses to pull more than ~135 W from the DC barrel input, Acer's **Hybrid Power** mechanism makes up the deficit by **discharging the internal battery even while plugged in**. Over time, this causes **battery drain during gaming/heavy load** and sudden performance throttling once the battery drops below a protection threshold.
- **Why Simply Buying a Higher-Wattage Charger Fails:**  
  Because the cap is enforced in firmware (**UEFI DXE and/or Embedded Controller**) rather than purely by the external brick, plugging in a 180 W, 230 W, or 330 W power adapter does **not** raise the limit on affected models until the corresponding EC byte is updated.

---

## 2. Technical Root Causes & How the Solutions Work

Static reverse-engineering of UEFI DXE, SMM, ACPI, and EC firmware across 14 Acer Nitro BIOS builds revealed that Acer uses two different ODM platforms—**Compal** and **Quanta**—even within the same model series. Because each ODM implements the 135 W cap differently, there are two separate fix packages:

### Why Not Patch & Flash the BIOS?
Directly modifying UEFI DXE modules (`ProjectHookDxe` or `A01ODMDxeDriver`) and flashing a custom BIOS image triggers **AMD PSP** or **Intel Boot Guard** signature verification failures, which can prevent the laptop from booting (**brick risk**).  
Instead, our scripts use the signed kernel driver **[PawnIO](https://pawnio.eu)** and its official signed **`LpcACPIEC.bin`** module to safely access ACPI EC ports (`0x62` Data / `0x66` Command-Status) at runtime. No firmware is overwritten on the SPI flash chip.

### 2.1. `ProjectHookFix` (Compal Platforms — EC RAM `0x04`)
- **How the Limit Is Implemented:**  
  On AMD Compal models (`ANV16-41`, `ANV16-42`, `ANV16-61`), the UEFI DXE driver **`ProjectHookDxe`** writes a hardcoded **`0x06`** (~135 W limit) to `0xFC7E0804` (**EC RAM offset `0x04`**) on every boot (`mov dl, 6; mov cl, 4`). *(In `ANV16-41` BIOS `1.04`, it wrote `0x0A`.)*
- **How We Bypass It (and Where It Fails):**  
  `ProjectHookFix/projecthookfix_pawnio.ps1` acquires the `\BaseNamedObjects\Access_EC` mutex and executes the ACPI EC write sequence (`0x66 <- 0x81`, `0x62 <- 0x04`, `0x62 <- 0x0A`), then reads back `0x04` via command `0x80` to verify `0x0A`. On **`ANV16-41`**, the EC dynamically scales both `0xF668/0xF669` and the Charger IC input current limit, removing the 135 W cap until the next reboot/EC reset. On **`ANV16-42` / `ANV16-61` (`KH62H` / `KH62K`)**, however, EC Flash ROM locks prevent Windows software from unlocking >135 W wall power (see [Section 2.3](#23-exceptions--special-cases)).

### 2.2. `ACTPFix` (Quanta 8051 EC Platforms — `ACTP` / EC RAM `0x6D`)
- **How the Limit Is Implemented:**  
  On Quanta `ITE EC-V14.0` (8051 EC) models—spanning both AMD (`ANV15-41`, `ANV15-42`, `ANV15-A31`, `ANV16S-41`, `ANV16S-61`) and Intel (`ANV15-51`, `ANV15-52`, `ANV16-72`)—adapter wattage is controlled via the **`ACTP`** byte:
  - Internal EC XDATA **`0x056D`**, MMIO **`0xFE70856D`**, and ACPI port `0x62/0x66` offset **`0x6D`** all refer to the same byte (`MOV DPH, #0x05`).
  - During boot, **`A01ODMDxeDriver`** writes **`0x02` (`135 W`)** to `0xFE70856D` (and `out 0x6E, 0x98`). Even on `ANV16S-41 / ANV16S-61`, where the EC firmware (`ZPM $1.08`) initially boots with `0x08` (`230 W`), `A01ODMDxeDriver` **overwrites it back down to `0x02` (`135 W`)** during DXE boot!
  - The EC polling loop checks `EC[0x056D] != EC[0x0361]` and automatically updates the active adapter wattage table and charger input current limit whenever `0x6D` changes.
  - Quanta `ACTP` codes: `0x02 = 135 W`, **`0x07 = 180 W`**, **`0x08 = 230 W`**.
- **How We Bypass It:**  
  `ACTPFix/actpfix_pawnio.ps1` uses a zero-allocation, `ThreadPriority.Highest` C# helper (`PawnEcFast2`) with **ACPI Burst Mode (`0x82`/`0x83`)** to avoid Windows `acpi.sys` SCI interrupt race timeouts (`OBF` timeout):
  1. Reads `EC RAM 0x6D` first as a safety check (aborts unless `Before` is `0x02` or already at target, unless `-Force` is passed).
  2. Writes **`0x07` (`180 W`)** by default (or **`0x08` (`230 W`)** with `-TargetValue 0x08`) and reads back to confirm.

### 2.3. Exceptions & Special Cases
- **`ANV16-42` / `ANV16-61` (`KH62H` V1.11 & V1.15, `KH62K` V1.15) — Why Battery Drain Cannot Be Fixed via Software on Windows:**  
  Although `ProjectHookDxe` still writes `0x04 = 0x06` at boot and `EC[0xED35:0xED36]` scales the CPU PPT table for `0x08` (180 W) / `0x0A` (230 W), **changing `0x04` on Windows does not unlock >135 W wall power and actually worsens battery drain** for four verified reasons:
  1. **Charger IC `IIN_HOST` (`0x3F`) Table Is Locked to 135 W in EC Flash ROM:**  
     In `KH62H` (both `V1.11` and `V1.15`) and `KH62K` (`V1.15`), the 6-byte Charger IC `IIN_HOST` lookup table at EC `0x8682..0x8707` only enables `idx 4` (`tag = 0x26` = `0x20 + ADAP 0x06`, `0x1940 = 6464 mA` ≈ 135 W). The `180 W` (`0x21C0`), `230 W` (`0x2B40`), `280 W` (`0x3480`), and `330 W` (`0x3E00`) rows (`idx 5..8` and `13..16`) have their tag bytes patched to **`0xFF` (disabled)**. When `0x04` is set to `0x08`, `0x09`, or `0x0A`, the EC matcher (`0x146bd..0x146dd`) finds no valid tag and drops into its low-current fallback (`0x146e1`). On live hardware (`Ryzen 7 260 + RTX 5060`, 230 W charger), writing `0x08` raised CPU PPT but **cut AC wall draw in half (~55–60 W)**, dropped idle charging from ~38–40 W to 18–25 W, and spiked battery discharge to **-63.6 W (-4.43 A)** under ~95 W GPU load.
  2. **Hardcoded `0xF668 / 0xF669` Threshold:**  
     EC code (`KH62H` `0x195a1` / `KH62K` `0x182bb61`) reads `EC[0xF404]`, discards it, and unconditionally overwrites `EC[0xF668] = 0x35 (53)` and `EC[0xF669] = 0x2D (45)` on every loop iteration.
  3. **All Bypass Doors Are Hardware-Isolated from Windows (`PawnIO` & `RWEverything`):**  
     The `0x8682` table tags are read directly from read-only EC Flash ROM (`movc a, @a+dptr` at `0x1645b`). Live RWEverything & PawnIO probing confirmed that the `ERIB/ERBD` indirect bridge (`0x5D/0x5E/0x5F`) is closed (`EC[0xF6BC] = 0x00`), Super I/O ports (`0x2E/0x2F`, `0x4E/0x4F`) return `0x00`, and physical MMIO (`H2RAM`) only exposes `0xFC7E0800..0xFC7E09FF` (`EC[0xF400..0xF5FF]`) and `0xFC7E0C00..0xFC7E0DFF` — the `0xF6xx/0xF7xx` blocks (`0xF668`, `0xF79E:F79F`, `0xED35`) return `0xFF`. The Charger IC sits on the EC's internal I2C/SMBus and is continuously rewritten by the EC loop (`0x1466a..0x148c0`), while USB-C PD is capped at standard PD (65–100 W) and does not combine with barrel AC power.
  4. **No Safe Software BIOS Flash Bypass:**  
     Official BIOS capsules are PKCS#7 RSA-signed (`$_IFLASH_BIOSCR2`), and the EC firmware region (`SPI 0x01CCC000`, `0x28000` bytes) has its SHA-256 verified in Insyde's `HFDM` integrity manifest (`SPI 0x1f69ad8`), meaning software BIOS modification is blocked and SPI-level tampering carries brick risk.  
     *Practical recommendation:* Keep `0x04 = 0x06` (**135 W stock**) on `ANV16-42` / `ANV16-61` and manage CPU PPT (`UXTU` / Curve Optimizer) + GPU undervolt (`MSI Afterburner`) to stay within the 135 W wall budget without battery drain.
- **`ANV16-A31` (`ZKPf` / `ZKP2f`):** Uses `ITE51300` EC and `A01ODMDxeDriver` already writes **`ACTP = 0x07` (`180 W`)** out of the box—no 135 W lock exists.
- **`ANV16S-71` (`BALTIKA_L151`):** Intel Compal platform with no DXE lock; EC registers `0xEC07` and `0xF668/0xF669` scale dynamically from 65 W to 330 W based on adapter ID (`0xF404`), falling back to 135 W only for unrecognized adapters.
- **`ANV16-71` (`COMPAL_JH63T`):** Intel Compal platform with no DXE lock or `ACTP`; while EC `0xEC17` supports 65–330 W, `0xF668/0xF669` is hardcoded to `0x35/0x2D` (~135 W threshold) regardless of adapter ID. Existing `ProjectHookFix` / `ACTPFix` scripts do **not** apply to this model.

---

## 3. Device & BIOS Variant Compatibility Matrix

| Model / Variant | Platform & ODM | Analyzed BIOS File / Version | Power Limit Mechanism | Applicable Fix | Live Test Status |
|---|---|---|---|---|---|
| **ANV16-41** | AMD (Phoenix Zen4) / Compal | `anv16-41_1.05_bios.bin` (`V1.05 $JH6FH`) | `ProjectHookDxe`: EC `0x04 = 0x06` (**135 W**) | **`ProjectHookFix`** (`0x04 <- 0x0A`) | **✅ Live-tested (Working)** |
| **ANV16-42** | AMD (Zen4 / Zen5) / Compal | `KH62H.bin` (`V1.11`, `V1.15`), `KH62K.bin` (`V1.15`) | `ProjectHookDxe` `0x04 = 0x06` + EC `0x8682` Charger `IIN_HOST` `>135 W` tags disabled (`0xFF`) & `0xF668/69` hardcoded `53/45` | **Not supported** *(Cannot be changed in Windows software)* | **❌ Not fixable in Windows software** *(Live-tested: `0x08/0x0A` drops AC draw to ~60 W & triggers -63.6 W drain; `0xF6xx/F7xx` blocked in MMIO & EC Flash ROM locked)* |
| **ANV16-61** | AMD (Zen4 / Zen5) / Compal | `KH62H.bin`, `KH62K.bin` (`V1.15`, twin) | Same as `ANV16-42`: Charger `IIN_HOST` `>135 W` tags `0xFF` in EC Flash ROM & `0xF668/69` hardcoded `53/45` | **Not supported** *(Cannot be changed in Windows software)* | **❌ Not fixable in Windows software** *(Statically identical to `ANV16-42`)* |
| **ANV15-41** | AMD (Rembrandt Zen3+) / Quanta | `ZYT.fd` (`V1.52 $ZYT1`, EC `ZYT $1.11`) | `A01ODMDxe` + EC `0x056D = 0x02` (**135 W**) | **`ACTPFix`** (`0x6D <- 0x07`) | **✅ Live-tested (RWEverything + PawnIO, Working)** |
| **ANV15-42** | AMD (Phoenix Zen4) / Quanta | `ZYTA.fd` (`V1.26 $ZYTA`, EC `ZYTA $1.07`) | `A01ODMDxe` + EC `0x056D = 0x02` (**135 W**) | **`ACTPFix`** (`0x6D <- 0x07`) | ⏳ Not live-tested yet *(Statically compatible — expected to work)* |
| **ANV15-A31** | AMD (Rembrandt Zen3+) / Quanta | `ZKB.fd` (`V1.05 $ZKB`, EC `ZKB $1.05`) | `A01ODMDxe` + SMM + EC `0x056D = 0x02` (**135 W**) | **`ACTPFix`** (`0x6D <- 0x07`) | ⏳ Not live-tested yet *(Statically compatible — expected to work)* |
| **ANV16S-41** | AMD (Zen5 / Zen4 R5 240) / Quanta | `ZPQf.fd`, `ZPQ2f.fd` (`V1.14`, EC `ZPM $1.08`) | EC initializes `0x08`, but `A01ODMDxe` overwrites to `0x02` (**135 W**) at boot | **`ACTPFix`** (`0x6D <- 0x07` or `-TargetValue 0x08`) | ⏳ Not live-tested yet *(Statically compatible — awaiting live `Before: 0x02` confirmation)* |
| **ANV16S-61** | AMD (Zen5 / Zen4) / Quanta | `ZPQf.fd`, `ZPQ2f.fd` (`V1.14`, twin) | EC initializes `0x08`, but `A01ODMDxe` overwrites to `0x02` (**135 W**) at boot | **`ACTPFix`** (`0x6D <- 0x07` or `-TargetValue 0x08`) | ⏳ Not live-tested yet *(Statically compatible — awaiting live `Before: 0x02` confirmation)* |
| **ANV16-A31** | AMD (Zen5 / Zen4) / Quanta (`ITE51300`) | `ZKPf.fd`, `ZKP2f.fd` (`V1.05`) | `A01ODMDxe`: **`ACTP = 0x07` (180 W)** | **Not needed** *(No 135 W lock)* | ℹ️ Factory 180 W |
| **ANV15-51** | Intel (ADL / RPL-P) / Quanta | `ZYPf.fd`, `ZYQf.fd` (`V1.53`) | `A01ODMDxe` + SMM + EC `0x056D = 0x02` (**135 W**) | **`ACTPFix`** (`0x6D <- 0x07`) | **✅ Live-tested (Working)** |
| **ANV15-52** | Intel (ADL / RPL-P) / Quanta | `ZYPf.fd`, `ZYQf.fd` (`V1.53`) | `A01ODMDxe` + SMM + EC `0x056D = 0x02` (**135 W**) | **`ACTPFix`** (`0x6D <- 0x07`) | **✅ Live-tested (Working)** |
| **ANV16-72** | Intel (ADL / RPL-P) / Quanta | `ZPI_V1_50.fd` (`V1.50 $ZPI`, EC `ZPIA$1.03`) | `A01ODMDxe` + SMM + EC `0x056D = 0x02` (**135 W**) | **`ACTPFix`** (`0x6D <- 0x07`) | ⏳ Not live-tested yet *(Statically compatible — expected to work)* |
| **ANV16-71** | Intel (ADL-PX / RPL) / Compal | `abobios.bin` (`V1.11 $KH62T`, `COMPAL_JH63T`) | No DXE lock; EC `0xF668/0xF669` fixed at `53/45` (~135 W threshold) | **Current scripts do not apply** | ⏳ Not live-tested yet *(Different Compal EC mechanism)* |
| **ANV16S-71** | Intel (ADL / RPL-P) / Compal | `abobios.bin` (`V1.06 $KH63U`, `BALTIKA_L151`) | No DXE lock; **65–330 W dynamic** by adapter ID (135 W unknown fallback) | **Not needed** *(Scales dynamically)* | ⏳ Not live-tested yet *(Dynamic behavior)* |

---

## 4. Windows Installation & Management (PowerShell + PawnIO)

> [!NOTE]
> **Prerequisites:**
> 1. Open **PowerShell as Administrator** for all commands below.
> 2. Install the official signed **PawnIO** driver from [https://pawnio.eu](https://pawnio.eu) before running either fix.
> 3. **Option A (Recommended)** below downloads the latest scripts directly from [https://github.com/Faxcon/acer-nitro-power-limit-unlock](https://github.com/Faxcon/acer-nitro-power-limit-unlock) and installs the Scheduled Task automatically.
> 4. **Option B (Manual / Offline):** If you downloaded or extracted the repository ZIP manually, replace `<EXTRACTED_PATH>` with your actual folder path (for example, `C:\Users\YourName\Downloads\acer-nitro-power-limit-unlock-main`). *Tip:* In File Explorer, right-click the `ProjectHookFix` or `ACTPFix` folder, select **Copy as path**, and run `cd "<pasted-path>"` in PowerShell.
> 5. Internet access is used on first run to automatically download the signed `LpcACPIEC.bin` module from `namazso/PawnIO.Modules` (for offline setups, place `LpcACPIEC.bin` or the release `.zip` inside the same fix folder before installing).

---

### 4.1. ProjectHookFix (`ProjectHookFix/`)

Targets Compal models with the `ProjectHookDxe` lock (`EC RAM 0x04 <- 0x0A`).

- **Verified Working (Live-Tested):** `ANV16-41` (AMD)
- **Not Supported (Windows Software Unlock Impossible):** `ANV16-42` (AMD), `ANV16-61` (AMD) *(EC Flash ROM locks Charger `IIN_HOST` >135 W entries to `0xFF`; do **not** write `0x08`/`0x0A` as it drops AC input power to ~60 W — see [Section 2.3](#23-exceptions--special-cases))*

#### Install

**Option A — Download from GitHub & Install in One Step (Recommended):**
```powershell
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$zip  = "$env:TEMP\acer-nitro-unlock.zip"
$dest = "$env:TEMP\acer-nitro-unlock"
Invoke-WebRequest -Uri "https://github.com/Faxcon/acer-nitro-power-limit-unlock/archive/refs/heads/main.zip" -OutFile $zip -UseBasicParsing
Expand-Archive -Path $zip -DestinationPath $dest -Force
Push-Location "$dest\acer-nitro-power-limit-unlock-main\ProjectHookFix"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install_projecthookfix_task.ps1
Pop-Location
Remove-Item $zip, $dest -Recurse -Force -ErrorAction SilentlyContinue
```

**Option B — From a Manually Downloaded / Extracted Folder:**
Navigate to the `ProjectHookFix` folder inside wherever you extracted the files (replace `<EXTRACTED_PATH>` with your actual folder path):
```powershell
cd "<EXTRACTED_PATH>\ProjectHookFix"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install_projecthookfix_task.ps1
```
*(The installer permanently copies the script into `C:\ProgramData\projecthookfix` and registers the Scheduled Task; once installed, you can safely delete any manually extracted folder.)*

#### Verify Execution
Trigger the scheduled task manually (default boot delay is 20 seconds; wait ~25 seconds before checking the log):
```powershell
Start-ScheduledTask -TaskName "ProjectHookFix (PawnIO)"
```

Check task state and last run result (`LastTaskResult : 0` indicates success):
```powershell
Get-ScheduledTask -TaskName "ProjectHookFix (PawnIO)" | Select-Object TaskName, State
Get-ScheduledTask -TaskName "ProjectHookFix (PawnIO)" | Get-ScheduledTaskInfo
```

Read the log file (`SUCCESS: EC RAM 0x04 = 0x0A` should appear):
```powershell
Get-Content "$env:ProgramData\projecthookfix\projecthookfix.log" -Tail 20
```

Check Windows Application Event Log entries:
```powershell
Get-WinEvent -FilterHashtable @{LogName='Application'; ProviderName='ProjectHookFix'} -MaxEvents 10 | Format-List TimeCreated, Id, LevelDisplayName, Message
```

Run immediately without waiting (0s delay):
```powershell
$env:PROJECTHOOKFIX_DELAY = "0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:ProgramData\projecthookfix\projecthookfix_pawnio.ps1"
Remove-Item Env:PROJECTHOOKFIX_DELAY -ErrorAction SilentlyContinue
```

#### Disable / Enable Task
```powershell
# Disable (stops scheduled runs without deleting the task)
Disable-ScheduledTask -TaskName "ProjectHookFix (PawnIO)"

# Enable
Enable-ScheduledTask -TaskName "ProjectHookFix (PawnIO)"

# Check current state (Ready or Disabled)
(Get-ScheduledTask -TaskName "ProjectHookFix (PawnIO)").State
```

#### Uninstall (Remove Task & Installed Folder)
```powershell
Unregister-ScheduledTask -TaskName "ProjectHookFix (PawnIO)" -Confirm:$false
Remove-Item -Path "$env:ProgramData\projecthookfix" -Recurse -Force

# (Optional) Remove the Event Log source
powershell.exe -NoProfile -Command "Remove-EventLog -Source 'ProjectHookFix' -ErrorAction SilentlyContinue"
```

---

### 4.2. ACTPFix (`ACTPFix/`)

Targets Quanta 8051 EC models with the `ACTP` lock (`EC RAM 0x6D <- 0x07`).

- **Verified Working (Live-Tested):** `ANV15-41` (AMD), `ANV15-51` (Intel), `ANV15-52` (Intel)
- **Expected to Work (Statically Confirmed):** `ANV15-42` (AMD), `ANV15-A31` (AMD), `ANV16S-41` (AMD), `ANV16S-61` (AMD), `ANV16-72` (Intel)

#### Install

**Option A — Download from GitHub & Install in One Step (Recommended):**
```powershell
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$zip  = "$env:TEMP\acer-nitro-unlock.zip"
$dest = "$env:TEMP\acer-nitro-unlock"
Invoke-WebRequest -Uri "https://github.com/Faxcon/acer-nitro-power-limit-unlock/archive/refs/heads/main.zip" -OutFile $zip -UseBasicParsing
Expand-Archive -Path $zip -DestinationPath $dest -Force
Push-Location "$dest\acer-nitro-power-limit-unlock-main\ACTPFix"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install_actpfix_task.ps1
Pop-Location
Remove-Item $zip, $dest -Recurse -Force -ErrorAction SilentlyContinue
```

**Option B — From a Manually Downloaded / Extracted Folder:**
Navigate to the `ACTPFix` folder inside wherever you extracted the files (replace `<EXTRACTED_PATH>` with your actual folder path):
```powershell
cd "<EXTRACTED_PATH>\ACTPFix"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install_actpfix_task.ps1
```
*(Optional: On supported models with a 230 W+ charger, you may pass `-TargetValue 0x08` to request the 230 W profile instead of the default `0x07` / 180 W. The installer permanently copies the script into `C:\ProgramData\actpfix`, after which you can delete any manually extracted folder.)*

#### Verify Execution
Trigger the scheduled task manually (default task delay is 15 seconds; wait ~20 seconds before checking the log):
```powershell
Start-ScheduledTask -TaskName "ACTPFix (PawnIO)"
```

Check task state and last run result (`LastTaskResult : 0` indicates success):
```powershell
Get-ScheduledTask -TaskName "ACTPFix (PawnIO)" | Select-Object TaskName, State
Get-ScheduledTask -TaskName "ACTPFix (PawnIO)" | Get-ScheduledTaskInfo
```

Read the log file (`SUCCESS: EC RAM 0x6D (ACTP) = 0x07` or `ACTP already 0x07` should appear):
```powershell
Get-Content "$env:ProgramData\actpfix\actpfix.log" -Tail 20
```

Check Windows Application Event Log entries:
```powershell
Get-WinEvent -FilterHashtable @{LogName='Application'; ProviderName='ACTPFix'} -MaxEvents 10 | Format-List TimeCreated, Id, LevelDisplayName, Message
```

Run immediately without waiting (0s delay):
```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:ProgramData\actpfix\actpfix_pawnio.ps1"
```

#### Disable / Enable Task
```powershell
# Disable (stops scheduled runs without deleting the task)
Disable-ScheduledTask -TaskName "ACTPFix (PawnIO)"

# Enable
Enable-ScheduledTask -TaskName "ACTPFix (PawnIO)"

# Check current state (Ready or Disabled)
(Get-ScheduledTask -TaskName "ACTPFix (PawnIO)").State
```

#### Uninstall (Remove Task & Installed Folder)
```powershell
Unregister-ScheduledTask -TaskName "ACTPFix (PawnIO)" -Confirm:$false
Remove-Item -Path "$env:ProgramData\actpfix" -Recurse -Force

# (Optional) Remove the Event Log source
powershell.exe -NoProfile -Command "Remove-EventLog -Source 'ACTPFix' -ErrorAction SilentlyContinue"
```

---

## 5. Important Warnings & Disclaimer

> [!WARNING]
> Please read all safety requirements and liability terms carefully before using these scripts or modifying EC power limit registers.

1. **Disclaimer of Liability:**  
   All firmware analyses, documentation, and scripts in this repository are provided strictly for educational and research purposes **"AS IS"**, without warranty of any kind. Modifying Embedded Controller (EC) power-limit parameters bypasses manufacturer-configured limits and may subject internal hardware components to higher electrical and thermal loads. The authors and contributors assume **no responsibility or liability** for any hardware damage, VRM/charger failure, system instability, data loss, or warranty voidance resulting from the use of this information or software. You proceed entirely at your own risk.
2. **Minimum 180 W Power Adapter Required:**  
   Once the 135 W firmware limit is lifted, the laptop will draw well above 135 W under combined CPU and GPU loads. You **must use at least a 180 W power adapter** (or a compatible, genuine/certified 230 W+ adapter). Operating with the stock 135 W (or lower) adapter after unlocking the limit may cause adapter overheating, over-current/over-temperature protection shutdowns (OCP/OTP), or continued battery drain.
3. **Do Not Put the System Under Heavy Load While Charging the Battery:**  
   Running games, rendering tasks, or stress tests while the battery is actively charging forces the power adapter and motherboard input/charging circuitry to supply full system load **and** battery charging current simultaneously, resulting in abnormally high total input power draw and excessive heat. **Wait until the battery has finished charging (or reached full charge) before placing the system under heavy load.**
4. **Monitor Temperatures and Use Active Cooling:**  
   Higher sustained power budgets increase thermal output across the CPU, GPU, motherboard VRMs, and power brick. Regularly monitor your system temperatures (using tools such as HWiNFO) and, whenever possible, **use a cooling pad** (or elevate the rear of the laptop) to ensure adequate bottom intake airflow.

---

## 6. License

> **Note on Licensing:** Under the GNU Affero General Public License v3.0 (AGPL-3.0), all derivative works, redistributions, and network/hosted deployments must preserve copyright and attribution notices and be released under the same license.

```text
Acer Nitro Power Limit Unlock Guide & Scripts
Copyright (C) 2026 Contributors

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU Affero General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU Affero General Public License for more details.

You should have received a copy of the GNU Affero General Public License
along with this program.  If not, see <https://www.gnu.org/licenses/>.
```

---

## Donate

If you find this project useful, you can support its development via cryptocurrency:

<details>
<summary><b>Show Crypto Wallet Addresses</b></summary>
<br>

| Network | Supported Assets | Deposit Address |
| :--- | :--- | :--- |
| **BNB Smart Chain (`BEP20`)** | `USDT`, `USDC`, `ETH`, `SOL`, `BNB` | `0x0ec7f4908d373c389fa4159276611e9d34b7030f` |
| **Arbitrum One** | `ETH`, `USDC` *(Native)*, `USDT` | `0x0ec7f4908d373c389fa4159276611e9d34b7030f` |
| **Base** | `ETH`, `USDC` *(Native)* | `0x0ec7f4908d373c389fa4159276611e9d34b7030f` |
| **Polygon (`PoS`)** | `USDC` *(Native)*, `USDT` | `0x0ec7f4908d373c389fa4159276611e9d34b7030f` |
| **Ethereum (`ERC20`)** | `ETH`, `USDC`, `USDT` | `0x0ec7f4908d373c389fa4159276611e9d34b7030f` |
| **Solana (`SOL`)** | `SOL` | `FZRXHT9BM8Hn734xBqLQFFpd6uRutQRM8BYVYd9dnxA5` |
| **Tron (`TRC20`)** | `USDT`, `TRX` | `TE1fbXFgZBHFgf3xYSGThU2KpoPCyDjRxM` |

> **Important:** Please send **only** the listed assets over the exact networks specified above (e.g., native USDC rather than bridged USDC.e). Transfers sent via unsupported networks or unlisted contracts cannot be credited.

</details>
