# smbus_iin_daemon.ps1
# Version: 0.2.0
# SmbusIinFix - Acer Nitro ANV16-42 / ANV16-61 (KH62H V1.11 / V1.15)
# Keeps TI BQ24780S Charger IC IIN_HOST (reg 0x3F) raised via EC SMBus (SMPR 0x08/0x09)
# using PawnIO + signed LpcACPIEC.bin (Core Isolation / Memory Integrity compatible).
#
# Hardware facts verified on live ANV16-42 (KH62H):
#   - SMBus channel 0, Charger IC slave 0x12 (7-bit 0x09):
#       0xFE (Manufacturer ID) = 0x0040 (Texas Instruments)
#       0xFF (Device ID)       = 0x0038 (TI BQ24780S / BQ2478x)
#   - Sense resistor Rac = 5 mOhm -> Effective input current = 2 x IIN_HOST register value:
#       0x0CC0 (3264) x 2 = 6528 mA (~130-135 W stock)
#       0x1000 (4096) x 2 = 8192 mA (~160-165 W default profile)
#       0x1100 (4352) x 2 = 8704 mA (~175-180 W optional profile)
#   - EC[0x04] stays at stock 0x06 (barrel 135 W) so EC never drops to 60 W fallback.
#   - EC timer refreshes 0x3F back to 0x0CC0 every ~4-5 s; active 75 ms polling keeps it raised.

param(
    [string]$ConfigPath = "C:\ProgramData\SmbusIinFix\config.json",
    [switch]$DiagnosticOnly
)

$ErrorActionPreference = "Stop"
$ScriptVersion = "0.2.0"

$InstallDir     = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$BlobPath       = Join-Path $InstallDir "LpcACPIEC.bin"
$LogFile        = Join-Path $InstallDir "smbus_iin_daemon.log"
$PidFile        = Join-Path $InstallDir "smbus_iin_daemon.pid"
$StopFlagFile   = Join-Path $InstallDir "stop.flag"

# Hardware constants (KH62H / TI BQ24780S with 5 mOhm Rac)
[byte]$SmbusChannel    = 0x00
[byte]$ChargerSlave    = 0x12
[byte]$RegMfgId        = 0xFE
[byte]$RegDevId        = 0xFF
[byte]$RegIinHost      = 0x3F
[uint16]$ExpectedMfgId = 0x0040
[uint16]$ExpectedDevId = 0x0038
[byte]$ExpectedEc04    = 0x06

# Hard safety bounds for 5 mOhm shunt (0x0C00 = 6144 mA .. 0x1100 = 8704 mA / ~180 W)
[uint16]$MinSafeTarget = 0x0C00
[uint16]$MaxSafeTarget = 0x1100
[uint16]$MinStockRead  = 0x0800
[uint16]$MaxStockRead  = 0x1200

function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    $ts = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss.fff")
    $line = "$ts [$Level] $Message"
    try {
        if ((Test-Path $LogFile) -and ((Get-Item $LogFile).Length -gt 524288)) {
            $oldLog = Join-Path $InstallDir "smbus_iin_daemon.old.log"
            Move-Item -Path $LogFile -Destination $oldLog -Force -ErrorAction SilentlyContinue
        }
        Add-Content -Path $LogFile -Value $line -ErrorAction SilentlyContinue
    } catch { }
    if ($DiagnosticOnly) {
        Write-Output $line
    }
}

function Test-IsAdministrator {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $pr = New-Object Security.Principal.WindowsPrincipal($id)
    return $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function New-SharedMutex {
    param([string]$Name)
    $sec = New-Object System.Security.AccessControl.MutexSecurity
    $everyone = New-Object System.Security.Principal.SecurityIdentifier([System.Security.Principal.WellKnownSidType]::WorldSid, $null)
    $rule = New-Object System.Security.AccessControl.MutexAccessRule($everyone, [System.Security.AccessControl.MutexRights]::FullControl, [System.Security.AccessControl.AccessControlType]::Allow)
    $sec.AddAccessRule($rule)
    $createdNew = $false
    try {
        return New-Object System.Threading.Mutex($false, $Name, [ref]$createdNew, $sec)
    } catch {
        return New-Object System.Threading.Mutex($false, $Name)
    }
}

function Get-PawnIoDllPath {
    $reg = Get-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\PawnIO" -Name InstallLocation -ErrorAction SilentlyContinue
    if ($reg -and $reg.InstallLocation) {
        $p = Join-Path $reg.InstallLocation "PawnIOLib.dll"
        if (Test-Path $p) { return $p }
    }
    $pf86 = ${env:ProgramFiles(x86)}
    $candidates = @(
        (Join-Path $InstallDir "PawnIOLib.dll"),
        (Join-Path $env:ProgramFiles "PawnIO\PawnIOLib.dll"),
        (Join-Path $pf86 "PawnIO\PawnIOLib.dll"),
        "C:\Program Files\PawnIO\PawnIOLib.dll"
    )
    foreach ($c in $candidates) {
        if ($c -and (Test-Path $c)) { return $c }
    }
    return $null
}

function Ensure-LpcAcpiEcBlob {
    if (Test-Path $BlobPath) { return }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $subBin = Get-ChildItem -Path $InstallDir -Filter "LpcACPIEC.bin" -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($subBin) {
        Copy-Item -Path $subBin.FullName -Destination $BlobPath -Force
        return
    }
    Write-Log "LpcACPIEC.bin not found locally; downloading official signed module (0.2.12)..."
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $zipUrl = "https://github.com/namazso/PawnIO.Modules/releases/download/0.2.12/release_0_2_12.zip"
    $tmpZip = Join-Path $env:TEMP ("PawnIO_Modules_" + [Guid]::NewGuid().ToString("N") + ".zip")
    try {
        Invoke-WebRequest -Uri $zipUrl -OutFile $tmpZip -UseBasicParsing -TimeoutSec 30
        $zip = [System.IO.Compression.ZipFile]::OpenRead($tmpZip)
        try {
            $entry = $zip.Entries | Where-Object { $_.Name -eq "LpcACPIEC.bin" } | Select-Object -First 1
            if (-not $entry) { throw "LpcACPIEC.bin not found in downloaded archive." }
            [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $BlobPath, $true)
        } finally {
            $zip.Dispose()
        }
    } finally {
        Remove-Item -Path $tmpZip -Force -ErrorAction SilentlyContinue
    }
}

function Read-Config {
    param([string]$Path)
    $cfg = @{
        Profile           = "160W"
        TargetWord        = [uint16]0x1000
        PollIntervalMs    = 75
        StandbyIntervalMs = 1500
    }
    if (Test-Path $Path) {
        $raw = Get-Content -Path $Path -Raw | ConvertFrom-Json
        if ($raw.Profile) { $cfg.Profile = [string]$raw.Profile }
        if ($null -ne $raw.TargetWord) {
            if ($raw.TargetWord -is [string] -and $raw.TargetWord.StartsWith("0x", [System.StringComparison]::OrdinalIgnoreCase)) {
                $cfg.TargetWord = [uint16][Convert]::ToUInt16($raw.TargetWord, 16)
            } else {
                $cfg.TargetWord = [uint16]$raw.TargetWord
            }
        }
        if ($null -ne $raw.PollIntervalMs)    { $cfg.PollIntervalMs    = [int]$raw.PollIntervalMs }
        if ($null -ne $raw.StandbyIntervalMs) { $cfg.StandbyIntervalMs = [int]$raw.StandbyIntervalMs }
    }

    # Validate TargetWord alignment and safety ceiling
    if (([int]$cfg.TargetWord -band 0x003F) -ne 0) {
        throw ("Invalid TargetWord 0x{0:X4}: lower 6 bits must be 0." -f $cfg.TargetWord)
    }
    if ($cfg.TargetWord -lt $MinSafeTarget -or $cfg.TargetWord -gt $MaxSafeTarget) {
        throw ("TargetWord 0x{0:X4} is outside safe 5 mOhm shunt range (0x{1:X4}..0x{2:X4})." -f $cfg.TargetWord, $MinSafeTarget, $MaxSafeTarget)
    }
    if ($cfg.PollIntervalMs -lt 25 -or $cfg.PollIntervalMs -gt 2000) {
        $cfg.PollIntervalMs = 75
    }
    if ($cfg.StandbyIntervalMs -lt 500 -or $cfg.StandbyIntervalMs -gt 10000) {
        $cfg.StandbyIntervalMs = 1500
    }
    return $cfg
}

if (-not (Test-IsAdministrator)) {
    Write-Log "Administrator / SYSTEM privileges are required." "ERROR"
    exit 10
}

$libPath = Get-PawnIoDllPath
if (-not $libPath) {
    Write-Log "PawnIOLib.dll not found. Install PawnIO from https://pawnio.eu first." "ERROR"
    exit 11
}

Ensure-LpcAcpiEcBlob
$blobBytes = [System.IO.File]::ReadAllBytes($BlobPath)

if (-not ("SmbusIinEcBridge" -as [type])) {
    $cs = @"
using System;
using System.Runtime.InteropServices;
using System.Threading;

public sealed class SmbusIinEcBridge : IDisposable {
    [DllImport(@"$libPath", EntryPoint="pawnio_open_win32", CallingConvention=CallingConvention.StdCall)]
    private static extern int PawnOpen(out IntPtr handle);
    [DllImport(@"$libPath", EntryPoint="pawnio_load_win32", CallingConvention=CallingConvention.StdCall)]
    private static extern int PawnLoad(IntPtr handle, byte[] blob, UIntPtr size);
    [DllImport(@"$libPath", EntryPoint="pawnio_execute_win32", CallingConvention=CallingConvention.StdCall, CharSet=CharSet.Ansi)]
    private static extern int PawnExecute(IntPtr handle, string name,
        ulong[] inBuf, UIntPtr inSize, ulong[] outBuf, UIntPtr outSize, out UIntPtr retSize);
    [DllImport(@"$libPath", EntryPoint="pawnio_close_win32", CallingConvention=CallingConvention.StdCall)]
    private static extern int PawnClose(IntPtr handle);

    [StructLayout(LayoutKind.Sequential)]
    private struct SYSTEM_POWER_STATUS {
        public byte ACLineStatus;
        public byte BatteryFlag;
        public byte BatteryLifePercent;
        public byte SystemStatusFlag;
        public int BatteryLifeTime;
        public int BatteryFullLifeTime;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetSystemPowerStatus(out SYSTEM_POWER_STATUS status);

    private IntPtr _h = IntPtr.Zero;
    private readonly ulong[] _in1 = new ulong[1];
    private readonly ulong[] _in2 = new ulong[2];
    private readonly ulong[] _out1 = new ulong[1];
    private readonly UIntPtr _sz1 = new UIntPtr(1);
    private readonly UIntPtr _sz2 = new UIntPtr(2);
    public byte LastStatus { get; private set; }

    public static int GetAcLineStatus() {
        SYSTEM_POWER_STATUS s;
        if (!GetSystemPowerStatus(out s)) return -1;
        return (int)s.ACLineStatus; // 0 = Battery, 1 = AC Online, 255 = Unknown
    }

    public void OpenAndLoad(byte[] blob) {
        Dispose();
        IntPtr h;
        int hr = PawnOpen(out h);
        if (hr < 0 || h == IntPtr.Zero) {
            throw new Exception(string.Format("pawnio_open_win32 failed: 0x{0:X8}", hr));
        }
        _h = h;
        hr = PawnLoad(_h, blob, new UIntPtr((ulong)blob.Length));
        if (hr < 0) {
            Dispose();
            throw new Exception(string.Format("pawnio_load_win32 failed: 0x{0:X8}", hr));
        }
    }

    public void Dispose() {
        if (_h != IntPtr.Zero) {
            try { PawnClose(_h); } catch { }
            _h = IntPtr.Zero;
        }
    }

    private byte ReadPort(ushort port) {
        _in1[0] = port;
        UIntPtr ret;
        int hr = PawnExecute(_h, "ioctl_pio_read", _in1, _sz1, _out1, _sz1, out ret);
        if (hr < 0) throw new Exception(string.Format("ioctl_pio_read(0x{0:X2}) failed: 0x{1:X8}", port, hr));
        return (byte)_out1[0];
    }

    private void WritePort(ushort port, byte val) {
        _in2[0] = port; _in2[1] = val;
        UIntPtr ret;
        int hr = PawnExecute(_h, "ioctl_pio_write", _in2, _sz2, _out1, UIntPtr.Zero, out ret);
        if (hr < 0) throw new Exception(string.Format("ioctl_pio_write(0x{0:X2},0x{1:X2}) failed: 0x{2:X8}", port, val, hr));
    }

    private bool WaitIbfClear(int maxPolls) {
        for (int i = 0; i < maxPolls; i++) {
            byte s = ReadPort(0x66);
            LastStatus = s;
            if ((s & 0x02) == 0) return true;
        }
        return false;
    }

    private bool WaitObfSet(int maxPolls) {
        for (int i = 0; i < maxPolls; i++) {
            byte s = ReadPort(0x66);
            LastStatus = s;
            if ((s & 0x01) != 0) return true;
        }
        return false;
    }

    public int ReadEcRam(byte addr) {
        ThreadPriority prev = Thread.CurrentThread.Priority;
        try {
            Thread.CurrentThread.Priority = ThreadPriority.Highest;
            for (int attempt = 1; attempt <= 20; attempt++) {
                bool useBurst = (attempt % 2) == 1;
                if ((ReadPort(0x66) & 0x01) != 0) ReadPort(0x62);
                if (useBurst) {
                    if (!WaitIbfClear(800)) continue;
                    WritePort(0x66, 0x82);
                    if (WaitObfSet(80)) ReadPort(0x62);
                }
                if (!WaitIbfClear(800)) { if (useBurst) { WaitIbfClear(200); WritePort(0x66, 0x83); } continue; }
                WritePort(0x66, 0x80);
                if (!WaitIbfClear(800)) { if (useBurst) { WaitIbfClear(200); WritePort(0x66, 0x83); } continue; }
                WritePort(0x62, addr);
                if (WaitObfSet(1200)) {
                    byte val = ReadPort(0x62);
                    if (useBurst) { WaitIbfClear(400); WritePort(0x66, 0x83); }
                    return val;
                }
                if (useBurst) { WaitIbfClear(400); WritePort(0x66, 0x83); }
            }
            return -1;
        } finally { Thread.CurrentThread.Priority = prev; }
    }

    public void WriteEcRam(byte addr, byte val) {
        ThreadPriority prev = Thread.CurrentThread.Priority;
        try {
            Thread.CurrentThread.Priority = ThreadPriority.Highest;
            for (int attempt = 1; attempt <= 10; attempt++) {
                if ((ReadPort(0x66) & 0x01) != 0) ReadPort(0x62);
                if (!WaitIbfClear(800)) continue;
                WritePort(0x66, 0x82);
                if (WaitObfSet(80)) ReadPort(0x62);
                if (!WaitIbfClear(800)) { WaitIbfClear(200); WritePort(0x66, 0x83); continue; }
                WritePort(0x66, 0x81);
                if (!WaitIbfClear(800)) { WaitIbfClear(200); WritePort(0x66, 0x83); continue; }
                WritePort(0x62, addr);
                if (!WaitIbfClear(800)) { WaitIbfClear(200); WritePort(0x66, 0x83); continue; }
                WritePort(0x62, val);
                WaitIbfClear(800);
                WritePort(0x66, 0x83);
                WaitIbfClear(400);
                return;
            }
            throw new Exception(string.Format("WriteEcRam(0x{0:X2},0x{1:X2}) failed (lastStatus=0x{2:X2})", addr, val, LastStatus));
        } finally { Thread.CurrentThread.Priority = prev; }
    }

    private void WaitSmprIdle() {
        for (int i = 0; i < 50; i++) {
            int v = ReadEcRam(0x60);
            if (v == 0x00) return;
            Thread.Sleep(5);
        }
        throw new Exception(string.Format("EC SMBus SMPR (0x60) stayed busy: 0x{0:X2}", ReadEcRam(0x60)));
    }

    private byte WaitSmstDone() {
        for (int i = 0; i < 150; i++) {
            int st = ReadEcRam(0x61);
            if (st >= 0 && (st & 0xDF) != 0) return (byte)st;
            Thread.Sleep(2);
        }
        throw new Exception(string.Format("EC SMBus SMST (0x61) timed out: 0x{0:X2}", ReadEcRam(0x61)));
    }

    public ushort ReadSmbusWord(byte ch, byte slave, byte regCmd) {
        WaitSmprIdle();
        WriteEcRam(0x64, 0x00);
        WriteEcRam(0x65, 0x00);
        WriteEcRam(0x61, 0x00);
        WriteEcRam(0x62, slave);
        WriteEcRam(0x63, regCmd);
        WriteEcRam(0x88, ch);
        WriteEcRam(0x84, 0x02);
        WriteEcRam(0x60, 0x09); // Read Word
        byte st = WaitSmstDone();
        if (st != 0x80) {
            throw new Exception(string.Format("SMBus ReadWord failed: SMST=0x{0:X2} (ch={1}, slave=0x{2:X2}, reg=0x{3:X2})", st, ch, slave, regCmd));
        }
        int lo = ReadEcRam(0x64);
        int hi = ReadEcRam(0x65);
        if (lo < 0 || hi < 0) throw new Exception("Timeout reading SMD0 (0x64:0x65).");
        return (ushort)((hi << 8) | lo);
    }

    public void WriteSmbusWord(byte ch, byte slave, byte regCmd, ushort wordVal) {
        byte lo = (byte)(wordVal & 0xFF);
        byte hi = (byte)((wordVal >> 8) & 0xFF);
        WaitSmprIdle();
        WriteEcRam(0x61, 0x00);
        WriteEcRam(0x62, slave);
        WriteEcRam(0x63, regCmd);
        WriteEcRam(0x88, ch);
        WriteEcRam(0x84, 0x02);
        WriteEcRam(0x64, lo);
        WriteEcRam(0x65, hi);
        WriteEcRam(0x60, 0x08); // Write Word
        byte st = WaitSmstDone();
        if (st != 0x80) {
            throw new Exception(string.Format("SMBus WriteWord failed: SMST=0x{0:X2} (ch={1}, slave=0x{2:X2}, reg=0x{3:X2}, val=0x{4:X4})", st, ch, slave, regCmd, wordVal));
        }
    }
}
"@
    Add-Type -TypeDefinition $cs
}

# Single-instance guard for daemon mode (skipped for -DiagnosticOnly)
$daemonMutex = $null
$daemonOwned = $false
if (-not $DiagnosticOnly) {
    $daemonMutex = New-SharedMutex -Name "Global\SmbusIinFix_Daemon"
    try {
        $daemonOwned = $daemonMutex.WaitOne(0)
    } catch [System.Threading.AbandonedMutexException] {
        $daemonOwned = $true
    }
    if (-not $daemonOwned) {
        Write-Log "Another SmbusIinFix daemon instance is already running. Exiting duplicate." "INFO"
        $daemonMutex.Dispose()
        exit 0
    }
}

$ecMutex = New-SharedMutex -Name "Global\Access_EC"
$bridge  = New-Object SmbusIinEcBridge

function Invoke-WithEcLock {
    param([scriptblock]$Action, [int]$TimeoutMs = 1500)
    $acquired = $false
    try {
        try {
            $acquired = $ecMutex.WaitOne($TimeoutMs)
        } catch [System.Threading.AbandonedMutexException] {
            $acquired = $true
        }
        if (-not $acquired) {
            throw "Timed out waiting for Global\Access_EC mutex."
        }
        return & $Action
    } finally {
        if ($acquired) {
            try { $ecMutex.ReleaseMutex() } catch { }
        }
    }
}

function Invoke-HardwareDiagnostic {
    param([switch]$RequireAcCheck)
    $acLine = [SmbusIinEcBridge]::GetAcLineStatus()
    $res = Invoke-WithEcLock -TimeoutMs 3000 -Action {
        $mfg = $bridge.ReadSmbusWord($SmbusChannel, $ChargerSlave, $RegMfgId)
        $dev = $bridge.ReadSmbusWord($SmbusChannel, $ChargerSlave, $RegDevId)
        $ec04 = $bridge.ReadEcRam(0x04)
        $iin = $bridge.ReadSmbusWord($SmbusChannel, $ChargerSlave, $RegIinHost)
        return @{
            MfgId = [uint16]$mfg
            DevId = [uint16]$dev
            Ec04  = [int]$ec04
            Iin   = [uint16]$iin
        }
    }

    $effMa = ([int]$res.Iin) * 2
    Write-Log ("DIAG: ACLine={0}, EC[0x04]=0x{1:X2}, MfgID=0x{2:X4}, DevID=0x{3:X4}, IIN_HOST=0x{4:X4} ({5} mA @ 5mOhm)" -f $acLine, $res.Ec04, $res.MfgId, $res.DevId, $res.Iin, $effMa)

    if ($res.MfgId -ne $ExpectedMfgId) {
        throw ("DIAG FAILED: Unexpected Charger Manufacturer ID 0x{0:X4} (expected 0x{1:X4} TI)." -f $res.MfgId, $ExpectedMfgId)
    }
    if ($res.DevId -ne $ExpectedDevId) {
        throw ("DIAG FAILED: Unexpected Charger Device ID 0x{0:X4} (expected 0x{1:X4} BQ24780S)." -f $res.DevId, $ExpectedDevId)
    }
    if ($res.Ec04 -lt 0) {
        throw "DIAG FAILED: Could not read EC[0x04]."
    }

    $onBarrelAc = ($acLine -eq 1) -and ($res.Ec04 -eq $ExpectedEc04)
    if ($onBarrelAc) {
        if ($res.Iin -lt $MinStockRead -or $res.Iin -gt $MaxStockRead) {
            throw ("DIAG FAILED: IIN_HOST on barrel AC is 0x{0:X4} (outside expected 5 mOhm range 0x{1:X4}..0x{2:X4}). Aborting to protect hardware." -f $res.Iin, $MinStockRead, $MaxStockRead)
        }
    } elseif ($RequireAcCheck) {
        Write-Log ("DIAG NOTE: Not currently on stock barrel AC (ACLine={0}, EC[0x04]=0x{1:X2}). Hardware ID verified; loop will stay in Standby until barrel AC is plugged in." -f $acLine, $res.Ec04) "WARN"
    }

    return @{
        Passed     = $true
        AcLine     = $acLine
        OnBarrelAc = $onBarrelAc
        MfgId      = $res.MfgId
        DevId      = $res.DevId
        Ec04       = $res.Ec04
        Iin        = $res.Iin
    }
}

try {
    $cfg = Read-Config -Path $ConfigPath
    $cfgLastWrite = if (Test-Path $ConfigPath) { (Get-Item $ConfigPath).LastWriteTimeUtc } else { [DateTime]::MinValue }

    $bridge.OpenAndLoad($blobBytes)

    # Mandatory startup hardware diagnostic
    $diag = Invoke-HardwareDiagnostic -RequireAcCheck

    if ($DiagnosticOnly) {
        Write-Log ("DIAG PASSED (v{0}): Target profile={1} (0x{2:X4} = {3} mA effective @ 5mOhm), Poll={4}ms." -f $ScriptVersion, $cfg.Profile, $cfg.TargetWord, (([int]$cfg.TargetWord) * 2), $cfg.PollIntervalMs)
        exit 0
    }

    # Prepare PID and remove any stale stop flag
    if (Test-Path $StopFlagFile) { Remove-Item -Path $StopFlagFile -Force -ErrorAction SilentlyContinue }
    Set-Content -Path $PidFile -Value $PID -Encoding ASCII -Force

    Write-Log ("DAEMON STARTED (v{0}, PID={1}): Profile={2}, Target=0x{3:X4} ({4} mA @ 5mOhm), ActivePoll={5}ms, StandbyPoll={6}ms" -f $ScriptVersion, $PID, $cfg.Profile, $cfg.TargetWord, (([int]$cfg.TargetWord) * 2), $cfg.PollIntervalMs, $cfg.StandbyIntervalMs)

    $state             = if ($diag.OnBarrelAc) { "Active" } else { "Standby" }
    $lastTickUtc       = [DateTime]::UtcNow
    $lastConfigCheck   = [DateTime]::UtcNow
    $lastErrorLogUtc   = [DateTime]::MinValue
    $activeTickCount   = 0
    $consecutiveErrors = 0
    $reapplyCount      = 0

    if ($state -eq "Standby") {
        Write-Log "Initial state: STANDBY (waiting for barrel AC adapter, EC[0x04]=0x06)."
    }

    while ($true) {
        # Graceful stop check
        if (Test-Path $StopFlagFile) {
            Write-Log "Stop signal received. Shutting down daemon cleanly."
            break
        }

        $nowUtc = [DateTime]::UtcNow

        # Detect Sleep / Hibernation resume (wall-clock jump > 10s)
        if (($nowUtc - $lastTickUtc).TotalSeconds -gt 10.0) {
            Write-Log ("Power resume / clock jump detected ({0:N1}s). Re-initializing PawnIO and re-running diagnostics..." -f ($nowUtc - $lastTickUtc).TotalSeconds)
            Start-Sleep -Milliseconds 2000
            try {
                $bridge.OpenAndLoad($blobBytes)
                $resumeDiag = Invoke-HardwareDiagnostic -RequireAcCheck
                $state = if ($resumeDiag.OnBarrelAc) { "Active" } else { "Standby" }
                $consecutiveErrors = 0
                $activeTickCount = 0
            } catch {
                Write-Log ("Post-resume diagnostic failed: " + $_.Exception.Message) "ERROR"
                $state = "Standby"
                Start-Sleep -Milliseconds 1500
            }
        }
        $lastTickUtc = [DateTime]::UtcNow

        # Hot-reload config.json every 2 seconds
        if (($nowUtc - $lastConfigCheck).TotalSeconds -ge 2.0) {
            $lastConfigCheck = $nowUtc
            if (Test-Path $ConfigPath) {
                $wt = (Get-Item $ConfigPath).LastWriteTimeUtc
                if ($wt -ne $cfgLastWrite) {
                    try {
                        $newCfg = Read-Config -Path $ConfigPath
                        $cfg = $newCfg
                        $cfgLastWrite = $wt
                        Write-Log ("CONFIG RELOADED: Profile={0}, Target=0x{1:X4} ({2} mA @ 5mOhm), ActivePoll={3}ms" -f $cfg.Profile, $cfg.TargetWord, (([int]$cfg.TargetWord) * 2), $cfg.PollIntervalMs)
                    } catch {
                        Write-Log ("Config reload rejected (keeping previous config): " + $_.Exception.Message) "WARN"
                    }
                }
            }
        }

        # Check OS AC line status (zero EC/SMBus traffic)
        $acLine = [SmbusIinEcBridge]::GetAcLineStatus()

        if ($acLine -ne 1) {
            if ($state -ne "Standby") {
                Write-Log ("AC unplugged (ACLine={0}). Entering STANDBY (writes paused)." -f $acLine)
                $state = "Standby"
                $consecutiveErrors = 0
            }
            Start-Sleep -Milliseconds $cfg.StandbyIntervalMs
            continue
        }

        # AC is online
        if ($state -eq "Standby") {
            # Wait briefly for EC adapter-plug initialization (0x1466a) to settle
            Start-Sleep -Milliseconds 1500
            if (Test-Path $StopFlagFile) { break }
            if ([SmbusIinEcBridge]::GetAcLineStatus() -ne 1) { continue }

            try {
                $plugDiag = Invoke-HardwareDiagnostic
                if ($plugDiag.OnBarrelAc) {
                    Write-Log ("Barrel AC connected (EC[0x04]=0x06, IIN_HOST=0x{0:X4}). Resuming ACTIVE enforcement -> 0x{1:X4}." -f $plugDiag.Iin, $cfg.TargetWord)
                    $state = "Active"
                    $consecutiveErrors = 0
                    $activeTickCount = 0
                } else {
                    # Non-barrel adapter (e.g. USB-C PD) - stay safely in Standby
                    Start-Sleep -Milliseconds $cfg.StandbyIntervalMs
                    continue
                }
            } catch {
                $consecutiveErrors++
                if (($nowUtc - $lastErrorLogUtc).TotalSeconds -ge 10.0) {
                    Write-Log ("Plug-in verification error (#{0}): {1}" -f $consecutiveErrors, $_.Exception.Message) "WARN"
                    $lastErrorLogUtc = $nowUtc
                }
                if ($consecutiveErrors -ge 5) {
                    try { $bridge.OpenAndLoad($blobBytes) } catch { }
                    $consecutiveErrors = 0
                }
                Start-Sleep -Milliseconds $cfg.StandbyIntervalMs
                continue
            }
        }

        # ACTIVE STATE: enforce TargetWord on TI BQ24780S reg 0x3F
        try {
            $checkEc04Now = (($activeTickCount % 20) -eq 0)
            $tickResult = Invoke-WithEcLock -TimeoutMs 250 -Action {
                if ($checkEc04Now) {
                    $adpt = $bridge.ReadEcRam(0x04)
                    if ($adpt -ne $ExpectedEc04) {
                        return @{ Action = "NonBarrel"; Ec04 = $adpt }
                    }
                }
                $cur = $bridge.ReadSmbusWord($SmbusChannel, $ChargerSlave, $RegIinHost)
                if ($cur -ne $cfg.TargetWord) {
                    # Safety sanity check before writing: only override if current reading looks sane
                    if ($cur -lt $MinStockRead -or $cur -gt $MaxStockRead) {
                        return @{ Action = "InsaneRead"; Cur = $cur }
                    }
                    $bridge.WriteSmbusWord($SmbusChannel, $ChargerSlave, $RegIinHost, $cfg.TargetWord)
                    return @{ Action = "Reapplied"; Prev = $cur }
                }
                return @{ Action = "Held"; Cur = $cur }
            }

            $consecutiveErrors = 0
            $activeTickCount++

            if ($tickResult.Action -eq "NonBarrel") {
                Write-Log ("EC[0x04] changed to 0x{0:X2} (expected 0x06). Entering STANDBY." -f $tickResult.Ec04) "WARN"
                $state = "Standby"
                Start-Sleep -Milliseconds $cfg.StandbyIntervalMs
                continue
            } elseif ($tickResult.Action -eq "InsaneRead") {
                Write-Log ("Observed out-of-range IIN_HOST 0x{0:X4} (likely mid plug/unplug). Switching to STANDBY for re-verification." -f $tickResult.Cur) "WARN"
                $state = "Standby"
                Start-Sleep -Milliseconds 1000
                continue
            } elseif ($tickResult.Action -eq "Reapplied") {
                $reapplyCount++
                if ($reapplyCount -eq 1 -or ($reapplyCount % 200) -eq 0) {
                    Write-Log ("Enforced IIN_HOST: 0x{0:X4} -> 0x{1:X4} ({2} mA @ 5mOhm) [reapply #{3}]" -f $tickResult.Prev, $cfg.TargetWord, (([int]$cfg.TargetWord) * 2), $reapplyCount)
                }
            }

            Start-Sleep -Milliseconds $cfg.PollIntervalMs
        } catch {
            $consecutiveErrors++
            if (($nowUtc - $lastErrorLogUtc).TotalSeconds -ge 10.0) {
                Write-Log ("Transient SMBus/EC error (#{0}): {1}" -f $consecutiveErrors, $_.Exception.Message) "WARN"
                $lastErrorLogUtc = $nowUtc
            }
            if ($consecutiveErrors -eq 5 -or $consecutiveErrors -eq 12) {
                Write-Log "Re-opening PawnIO handle after repeated SMBus errors..." "WARN"
                try { $bridge.OpenAndLoad($blobBytes) } catch { }
            }
            if ($consecutiveErrors -ge 20) {
                Write-Log "20 consecutive SMBus/EC errors reached; switching to STANDBY and re-verifying hardware." "ERROR"
                $state = "Standby"
                $consecutiveErrors = 0
                Start-Sleep -Milliseconds 2000
                continue
            }
            Start-Sleep -Milliseconds 500
        }
    }
} catch {
    Write-Log ("FATAL: " + $_.Exception.Message) "ERROR"
    exit 1
} finally {
    if ($bridge -ne $null) { $bridge.Dispose() }
    if (-not $DiagnosticOnly) {
        if (Test-Path $PidFile)      { Remove-Item -Path $PidFile -Force -ErrorAction SilentlyContinue }
        if (Test-Path $StopFlagFile) { Remove-Item -Path $StopFlagFile -Force -ErrorAction SilentlyContinue }
    }
    if ($ecMutex -ne $null) { $ecMutex.Dispose() }
    if ($daemonMutex -ne $null) {
        if ($daemonOwned) { try { $daemonMutex.ReleaseMutex() } catch { } }
        $daemonMutex.Dispose()
    }
}
