# projecthookfix_pawnio.ps1 - EC RAM 0x04 <- 0x0A via PawnIO + signed LpcACPIEC module
# Works with Windows PowerShell 5.1 AND PowerShell 7+.
# Run in an elevated shell:
#   powershell.exe -ExecutionPolicy Bypass -File .\projecthookfix_pawnio.ps1
#   pwsh           -ExecutionPolicy Bypass -File .\projecthookfix_pawnio.ps1
#
# Requires: PawnIO (official signed edition) installed.
# PawnIOLib.dll is auto-detected from registry / Program Files / PATH.
# LpcACPIEC.bin is auto-downloaded from the latest release if missing,
# or can be placed manually next to this script.
#
# PawnIO's LpcACPIEC module only allows ports 0x62 and 0x66 and exposes:
#   ioctl_pio_write : in[0]=port, in[1]=value
#   ioctl_pio_read  : in[0]=port, out[0]=value
# It requires the "\BaseNamedObjects\Access_EC" mutant to be held.

$ErrorActionPreference = "Stop"

$dir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$blob = Join-Path $dir "LpcACPIEC.bin"
$logFile = Join-Path $dir "projecthookfix.log"

function Write-Log([string]$m) {
    $line = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss") + "  " + $m
    Add-Content -Path $logFile -Value $line -ErrorAction SilentlyContinue
}

# Delay so the PawnIO driver is ready at boot (0 for immediate testing)
$delay = 20
if ($env:PROJECTHOOKFIX_DELAY) { $delay = [int]$env:PROJECTHOOKFIX_DELAY }
elseif ($env:ECFIX_DELAY) { $delay = [int]$env:ECFIX_DELAY }

Write-Log ("START: user=" + $env:USERNAME + ", ps=" + $PSVersionTable.PSVersion + ", delay=" + $delay + "s")

$handle = [IntPtr]::Zero
$mutex  = $null
$owned  = $false

try {
    if ($delay -gt 0) { Start-Sleep -Seconds $delay }

    if (-not (Test-Path $blob)) {
        Write-Log "Downloading latest signed LpcACPIEC module..."
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            $downloadUrl = $null
            $isDirectBin = $false

            try {
                $release = Invoke-RestMethod -Uri "https://api.github.com/repos/namazso/PawnIO.Modules/releases/latest" `
                    -Headers @{ "User-Agent" = "PowerShell" } -UseBasicParsing
                $binAsset = $release.assets | Where-Object { $_.name -eq "LpcACPIEC.bin" } | Select-Object -First 1
                if ($binAsset) {
                    $downloadUrl = $binAsset.browser_download_url
                    $isDirectBin = $true
                } else {
                    $zipAsset = $release.assets | Where-Object { $_.name -like "*.zip" } | Select-Object -First 1
                    if ($zipAsset) { $downloadUrl = $zipAsset.browser_download_url }
                }
            } catch {
                Write-Log ("GitHub API lookup failed, using fallback release URL: " + $_.Exception.Message)
            }

            if (-not $downloadUrl) {
                $downloadUrl = "https://github.com/namazso/PawnIO.Modules/releases/download/0.2.12/release_0_2_12.zip"
            }

            if ($isDirectBin) {
                Invoke-WebRequest -Uri $downloadUrl -OutFile $blob -UseBasicParsing
            } else {
                $tmpZip = Join-Path $env:TEMP "pawnio_modules_latest.zip"
                Invoke-WebRequest -Uri $downloadUrl -OutFile $tmpZip -UseBasicParsing
                Add-Type -AssemblyName System.IO.Compression.FileSystem
                $zip = [System.IO.Compression.ZipFile]::OpenRead($tmpZip)
                try {
                    $entry = $zip.Entries | Where-Object { $_.Name -eq "LpcACPIEC.bin" } | Select-Object -First 1
                    if (-not $entry) { throw "LpcACPIEC.bin not found in release zip" }
                    [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $blob, $true)
                } finally { $zip.Dispose() }
                Remove-Item $tmpZip -Force -ErrorAction SilentlyContinue
            }
        } catch {
            throw ("Could not download official module (" + $_.Exception.Message + "). You can manually place LpcACPIEC.bin into: " + $dir)
        }
    }

    # --- Locate PawnIOLib.dll -------------------------------------------------
    $libPath = $null
    $reg = Get-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\PawnIO" `
            -Name InstallLocation -ErrorAction SilentlyContinue
    if ($reg -and $reg.InstallLocation -and (Test-Path (Join-Path $reg.InstallLocation "PawnIOLib.dll"))) {
        $libPath = Join-Path $reg.InstallLocation "PawnIOLib.dll"
    }
    if (-not $libPath) {
        $pf86 = ${env:ProgramFiles(x86)}
        foreach ($c in @(
            (Join-Path $dir "PawnIOLib.dll"),
            (Join-Path $env:ProgramFiles "PawnIO\PawnIOLib.dll"),
            (Join-Path $pf86 "PawnIO\PawnIOLib.dll"),
            "C:\Program Files\PawnIO\PawnIOLib.dll"
        )) {
            if ($c -and (Test-Path $c)) { $libPath = $c; break }
        }
    }
    if (-not $libPath) {
        foreach ($p in ($env:PATH -split ';')) {
            if (-not $p) { continue }
            $c = Join-Path $p "PawnIOLib.dll"
            if (Test-Path $c) { $libPath = $c; break }
        }
    }
    if (-not $libPath) {
        throw "PawnIOLib.dll not found. Install PawnIO (https://pawnio.eu)."
    }
    Write-Output ("Using PawnIOLib: " + $libPath)
    Write-Log ("Using PawnIOLib: " + $libPath)

    # Build P/Invoke wrapper with the exact DLL path (verbatim string, no double-escaping)
    if (-not ("Pawn" -as [type])) {
        $cs = @"
using System;
using System.Runtime.InteropServices;
public static class Pawn {
    [DllImport(@"$libPath", EntryPoint="pawnio_open_win32", CallingConvention=CallingConvention.StdCall)]
    public static extern int Open(out IntPtr handle);
    [DllImport(@"$libPath", EntryPoint="pawnio_load_win32", CallingConvention=CallingConvention.StdCall)]
    public static extern int Load(IntPtr handle, byte[] blob, UIntPtr size);
    [DllImport(@"$libPath", EntryPoint="pawnio_execute_win32", CallingConvention=CallingConvention.StdCall, CharSet=CharSet.Ansi)]
    public static extern int Execute(IntPtr handle, string name,
        ulong[] inBuf, UIntPtr inSize, ulong[] outBuf, UIntPtr outSize, out UIntPtr retSize);
    [DllImport(@"$libPath", EntryPoint="pawnio_close_win32", CallingConvention=CallingConvention.StdCall)]
    public static extern int Close(IntPtr handle);
}
"@
        Add-Type -TypeDefinition $cs
    }

    # PawnIO's LpcACPIEC module requires this named mutex
    $mutex = New-Object -TypeName System.Threading.Mutex -ArgumentList $false, "Global\Access_EC"
    try {
        $owned = $mutex.WaitOne(5000)
    } catch [System.Threading.AbandonedMutexException] {
        $owned = $true
    }
    if (-not $owned) { throw "Could not acquire Access_EC mutex (RWEverything open?)" }

    # Retry: at boot the PawnIO driver may not be ready yet
    $hr = -1
    for ($i = 1; $i -le 10; $i++) {
        $hr = [Pawn]::Open([ref]$handle)
        if ($hr -ge 0) {
            Write-Log ("pawnio_open OK on attempt " + $i)
            break
        }
        Write-Log ("pawnio_open attempt " + $i + " failed: 0x" + ("{0:X8}" -f $hr))
        Start-Sleep -Seconds 5
    }
    if ($hr -lt 0) {
        throw ("pawnio_open failed after 10 attempts: 0x" + ("{0:X8}" -f $hr))
    }

    $bytes = [System.IO.File]::ReadAllBytes($blob)
    $blobLen = New-Object System.UIntPtr([uint64]$bytes.Length)
    $hr = [Pawn]::Load($handle, $bytes, $blobLen)
    if ($hr -lt 0) { throw ("pawnio_load failed: 0x" + ("{0:X8}" -f $hr)) }

    function Write-Port([uint16]$p, [byte]$v) {
        $in  = [uint64[]]@([uint64]$p, [uint64]$v)
        $out = New-Object uint64[] 1
        $inSz  = New-Object System.UIntPtr([uint64]2)
        $outSz = [UIntPtr]::Zero
        $ret = [UIntPtr]::Zero
        $hr  = [Pawn]::Execute($handle, "ioctl_pio_write", $in, $inSz, $out, $outSz, [ref]$ret)
        if ($hr -lt 0) { throw ("ioctl_pio_write failed: 0x" + ("{0:X8}" -f $hr)) }
    }
    function Read-Port([uint16]$p) {
        $in  = [uint64[]]@([uint64]$p)
        $out = New-Object uint64[] 1
        $inSz  = New-Object System.UIntPtr([uint64]1)
        $outSz = New-Object System.UIntPtr([uint64]1)
        $ret = [UIntPtr]::Zero
        $hr  = [Pawn]::Execute($handle, "ioctl_pio_read", $in, $inSz, $out, $outSz, [ref]$ret)
        if ($hr -lt 0) { throw ("ioctl_pio_read failed: 0x" + ("{0:X8}" -f $hr)) }
        return [byte]$out[0]
    }
    function Wait-EcIbfClear {
        for ($t = 0; $t -lt 25; $t++) {
            if (((Read-Port 0x66) -band 0x02) -eq 0) { return }
            Start-Sleep -Milliseconds 2
        }
    }
    function Wait-EcObfSet {
        for ($t = 0; $t -lt 25; $t++) {
            if (((Read-Port 0x66) -band 0x01) -ne 0) { return }
            Start-Sleep -Milliseconds 2
        }
    }

    # Proven sequence: 0x66<-0x81 (write cmd), 0x62<-0x04 (addr), 0x62<-0x0A (value)
    Wait-EcIbfClear; Write-Port 0x66 0x81
    Wait-EcIbfClear; Write-Port 0x62 0x04
    Wait-EcIbfClear; Write-Port 0x62 0x0A
    Wait-EcIbfClear

    # Read back: 0x66<-0x80 (read cmd), 0x62<-0x04 (addr), read 0x62
    Wait-EcIbfClear; Write-Port 0x66 0x80
    Wait-EcIbfClear; Write-Port 0x62 0x04
    Wait-EcObfSet
    $v = Read-Port 0x62

    $msg = "EC RAM 0x04 = 0x" + ("{0:X2}" -f $v)
    Write-Output $msg
    Write-Log ("SUCCESS: " + $msg + " (user=" + $env:USERNAME + ")")
    try {
        if (Get-Command Write-EventLog -ErrorAction SilentlyContinue) {
            Write-EventLog -LogName Application -Source "ProjectHookFix" -EventId 200 `
                -EntryType Information -Message $msg -ErrorAction Stop
        }
    } catch { }
}
catch {
    Write-Error $_
    Write-Log ("ERROR: " + $_.Exception.Message)
    try {
        if (Get-Command Write-EventLog -ErrorAction SilentlyContinue) {
            Write-EventLog -LogName Application -Source "ProjectHookFix" -EventId 100 `
                -EntryType Error -Message $_.Exception.Message -ErrorAction SilentlyContinue
        }
    } catch { }
    throw
}
finally {
    if ($handle -ne [IntPtr]::Zero) { [void][Pawn]::Close($handle) }
    if ($mutex -ne $null) {
        if ($owned) { try { $mutex.ReleaseMutex() } catch { } }
        $mutex.Dispose()
    }
}
