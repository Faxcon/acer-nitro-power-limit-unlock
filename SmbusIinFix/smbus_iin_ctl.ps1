# smbus_iin_ctl.ps1
# Version: 0.2.0
# Master management CLI for SmbusIinFix (C:\ProgramData\SmbusIinFix)
#
# Actions:
#   Install          - Install to C:\ProgramData\SmbusIinFix, run diagnostics, register task, start loop
#   Uninstall        - Stop loop, remove scheduled task, delete C:\ProgramData\SmbusIinFix
#   Start            - Start the background loop
#   Stop             - Stop the background loop cleanly
#   DisableAutoStart - Disable the auto-start scheduled task (boot/logon/wake)
#   EnableAutoStart  - Re-enable the auto-start scheduled task
#   SetProfile       - Switch power profile: 160W (0x1000, default) or 180W (0x1100)
#   Status           - Show daemon, task, active profile, and live hardware telemetry
#   Diagnostic       - Run read-only hardware check without modifying anything

param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("Install", "Uninstall", "Start", "Stop", "DisableAutoStart", "EnableAutoStart", "SetProfile", "Status", "Diagnostic")]
    [string]$Action,

    [ValidateSet("160W", "180W")]
    [string]$Profile = "160W",

    [int]$PollIntervalMs = 75
)

$ErrorActionPreference = "Stop"
$ScriptVersion = "0.2.0"

$InstallDir   = "C:\ProgramData\SmbusIinFix"
$TaskName     = "SmbusIinFix_Watchdog"
$SourceDir    = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$ConfigPath   = Join-Path $InstallDir "config.json"
$DaemonScript = Join-Path $InstallDir "smbus_iin_daemon.ps1"
$TaskScript   = Join-Path $InstallDir "smbus_iin_task.ps1"
$PidFile      = Join-Path $InstallDir "smbus_iin_daemon.pid"
$StopFlagFile = Join-Path $InstallDir "stop.flag"
$LogFile      = Join-Path $InstallDir "smbus_iin_daemon.log"

$ProfileMap = @{
    "160W" = @{ WordHex = "0x1000"; WordDec = 4096; EffectiveMa = 8192; ApproxWatts = "~160-165 W" }
    "180W" = @{ WordHex = "0x1100"; WordDec = 4352; EffectiveMa = 8704; ApproxWatts = "~175-180 W" }
}

function Test-IsAdministrator {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $pr = New-Object Security.Principal.WindowsPrincipal($id)
    return $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-IsAdministrator)) {
    throw "Please run this command in an elevated PowerShell (Run as Administrator)."
}

function Write-ConfigFile {
    param([string]$Prof, [int]$PollMs)
    $p = $ProfileMap[$Prof]
    $obj = [ordered]@{
        Profile           = $Prof
        TargetWord        = $p.WordHex
        EffectiveCurrentMa = $p.EffectiveMa
        PollIntervalMs    = $PollMs
        StandbyIntervalMs = 1500
    }
    $obj | ConvertTo-Json -Depth 3 | Set-Content -Path $ConfigPath -Encoding UTF8 -Force
}

function Get-DaemonProcess {
    if (Test-Path $PidFile) {
        $rawPid = (Get-Content -Path $PidFile -ErrorAction SilentlyContinue | Select-Object -First 1)
        if ($rawPid -match '^\d+$') {
            $proc = Get-Process -Id ([int]$rawPid) -ErrorAction SilentlyContinue
            if ($proc) { return $proc }
        }
    }
    # Fallback search by command line
    $wmi = Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='pwsh.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like "*smbus_iin_daemon.ps1*" -and $_.CommandLine -notlike "*-DiagnosticOnly*" } |
        Select-Object -First 1
    if ($wmi) {
        return Get-Process -Id $wmi.ProcessId -ErrorAction SilentlyContinue
    }
    return $null
}

function Stop-DaemonCleanly {
    $proc = Get-DaemonProcess
    if (Test-Path $InstallDir) {
        Set-Content -Path $StopFlagFile -Value "stop" -Encoding ASCII -Force
    }

    if ($proc) {
        for ($i = 0; $i -lt 30; $i++) {
            if ($proc.HasExited) { break }
            Start-Sleep -Milliseconds 100
        }
        if (-not $proc.HasExited) {
            Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
        }
    }

    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($task -and $task.State -eq "Running") {
        Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    }

    if (Test-Path $PidFile)      { Remove-Item -Path $PidFile -Force -ErrorAction SilentlyContinue }
    if (Test-Path $StopFlagFile) { Remove-Item -Path $StopFlagFile -Force -ErrorAction SilentlyContinue }
}

switch ($Action) {
    "Install" {
        Write-Output "=== Installing SmbusIinFix v$ScriptVersion to $InstallDir ==="
        if (-not (Test-Path $InstallDir)) {
            New-Item -Path $InstallDir -ItemType Directory -Force | Out-Null
        }

        # Stop existing instance if updating
        Stop-DaemonCleanly

        # Copy scripts into C:\ProgramData\SmbusIinFix
        $filesToCopy = @("smbus_iin_daemon.ps1", "smbus_iin_task.ps1", "smbus_iin_ctl.ps1")
        foreach ($f in $filesToCopy) {
            $src = Join-Path $SourceDir $f
            $dst = Join-Path $InstallDir $f
            if (-not (Test-Path $src)) { throw "Required file missing in source folder: $src" }
            if ($src -ne $dst) { Copy-Item -Path $src -Destination $dst -Force }
        }
        $readmeSrc = Join-Path $SourceDir "README.md"
        if ((Test-Path $readmeSrc) -and ($SourceDir -ne $InstallDir)) {
            Copy-Item -Path $readmeSrc -Destination (Join-Path $InstallDir "README.md") -Force
        }

        # Copy LpcACPIEC.bin if already present in source folder
        $blobSrc = Join-Path $SourceDir "LpcACPIEC.bin"
        $blobDst = Join-Path $InstallDir "LpcACPIEC.bin"
        if ((Test-Path $blobSrc) -and ($blobSrc -ne $blobDst)) {
            Copy-Item -Path $blobSrc -Destination $blobDst -Force
        }

        # Write config.json
        Write-ConfigFile -Prof $Profile -PollMs $PollIntervalMs
        $pInfo = $ProfileMap[$Profile]
        Write-Output ("Configured profile: {0} ({1} -> {2} mA effective, {3}, poll={4} ms)" -f $Profile, $pInfo.WordHex, $pInfo.EffectiveMa, $pInfo.ApproxWatts, $PollIntervalMs)

        # Run mandatory hardware diagnostic BEFORE registering auto-start task
        Write-Output "Running pre-install hardware diagnostic..."
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $DaemonScript -DiagnosticOnly
        if ($LASTEXITCODE -ne 0) {
            throw "Hardware diagnostic FAILED (exit code $LASTEXITCODE). Auto-start task was NOT registered."
        }

        # Register Scheduled Task
        & $TaskScript -Action Install -InstallDir $InstallDir -TaskName $TaskName

        # Start loop now
        Start-ScheduledTask -TaskName $TaskName
        Start-Sleep -Seconds 2

        $proc = Get-DaemonProcess
        if ($proc) {
            Write-Output ("SmbusIinFix installed and RUNNING (PID={0})." -f $proc.Id)
        } else {
            Write-Output "WARNING: Task started, but daemon PID not detected yet. Check $LogFile."
        }
    }

    "Uninstall" {
        Write-Output "=== Uninstalling SmbusIinFix ==="
        Stop-DaemonCleanly

        if (Test-Path $TaskScript) {
            & $TaskScript -Action Uninstall -InstallDir $InstallDir -TaskName $TaskName
        } else {
            $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
            if ($t) { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false }
        }

        # Avoid folder-in-use lock if user ran from inside C:\ProgramData\SmbusIinFix
        if ((Get-Location).Path -like "$InstallDir*") {
            Set-Location "$env:SystemDrive\"
        }

        if (Test-Path $InstallDir) {
            Remove-Item -Path $InstallDir -Recurse -Force -ErrorAction SilentlyContinue
        }

        Write-Output "SmbusIinFix removed. EC automatically restores stock IIN_HOST (0x0CC0 / ~135 W) within ~5 seconds."
    }

    "Start" {
        if (-not (Test-Path $DaemonScript)) {
            throw "SmbusIinFix is not installed in $InstallDir. Run -Action Install first."
        }
        $proc = Get-DaemonProcess
        if ($proc) {
            Write-Output ("SmbusIinFix loop is already running (PID={0})." -f $proc.Id)
            break
        }
        if (Test-Path $StopFlagFile) { Remove-Item -Path $StopFlagFile -Force -ErrorAction SilentlyContinue }

        $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        if ($task -and $task.State -ne "Disabled") {
            Start-ScheduledTask -TaskName $TaskName
            Start-Sleep -Seconds 2
        } else {
            # Even if auto-start task is disabled, allow manual loop start
            Start-Process -FilePath "C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" `
                -ArgumentList "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$DaemonScript`"" `
                -WorkingDirectory $InstallDir -WindowStyle Hidden
            Start-Sleep -Seconds 2
        }

        $proc = Get-DaemonProcess
        if ($proc) {
            Write-Output ("SmbusIinFix loop STARTED (PID={0})." -f $proc.Id)
        } else {
            Write-Output "WARNING: Loop did not stay running (diagnostic may have failed). Check $LogFile."
        }
    }

    "Stop" {
        $proc = Get-DaemonProcess
        Stop-DaemonCleanly
        if ($proc) {
            Write-Output ("SmbusIinFix loop STOPPED (was PID={0}). EC will restore stock 135 W limit within ~5 seconds." -f $proc.Id)
        } else {
            Write-Output "SmbusIinFix loop was not running."
        }
    }

    "DisableAutoStart" {
        if (-not (Test-Path $TaskScript)) { throw "SmbusIinFix is not installed." }
        & $TaskScript -Action Disable -InstallDir $InstallDir -TaskName $TaskName
    }

    "EnableAutoStart" {
        if (-not (Test-Path $TaskScript)) { throw "SmbusIinFix is not installed." }
        & $TaskScript -Action Enable -InstallDir $InstallDir -TaskName $TaskName
    }

    "SetProfile" {
        if (-not (Test-Path $InstallDir)) { throw "SmbusIinFix is not installed in $InstallDir." }
        $currentPoll = $PollIntervalMs
        if ((Test-Path $ConfigPath) -and (-not $PSBoundParameters.ContainsKey("PollIntervalMs"))) {
            try {
                $existingCfg = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
                if ($existingCfg.PollIntervalMs) { $currentPoll = [int]$existingCfg.PollIntervalMs }
            } catch { }
        }
        Write-ConfigFile -Prof $Profile -PollMs $currentPoll
        $pInfo = $ProfileMap[$Profile]
        Write-Output ("Profile set to {0}: IIN_HOST={1} ({2} mA effective, {3})." -f $Profile, $pInfo.WordHex, $pInfo.EffectiveMa, $pInfo.ApproxWatts)
        $proc = Get-DaemonProcess
        if ($proc) {
            Write-Output "Running daemon (PID=$($proc.Id)) will hot-reload the new profile within ~2 seconds."
        } else {
            Write-Output "Daemon is currently stopped. Run -Action Start to apply."
        }
    }

    "Status" {
        Write-Output "=== SmbusIinFix v$ScriptVersion Status ==="
        Write-Output "Install Dir : $InstallDir (Exists=$(Test-Path $InstallDir))"
        if (Test-Path $TaskScript) {
            & $TaskScript -Action Status -InstallDir $InstallDir -TaskName $TaskName
        } else {
            Write-Output "Task        : NOT INSTALLED"
        }
        $proc = Get-DaemonProcess
        if ($proc) {
            Write-Output ("Daemon Loop : RUNNING (PID={0})" -f $proc.Id)
        } else {
            Write-Output "Daemon Loop : STOPPED"
        }
        if (Test-Path $ConfigPath) {
            $c = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
            Write-Output ("Config      : Profile={0}, Target={1} ({2} mA effective), Poll={3}ms" -f $c.Profile, $c.TargetWord, $c.EffectiveCurrentMa, $c.PollIntervalMs)
        }
        if (Test-Path $DaemonScript) {
            Write-Output "--- Live Hardware Read ---"
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $DaemonScript -DiagnosticOnly
        }
        if (Test-Path $LogFile) {
            Write-Output "--- Last 5 Log Entries ---"
            Get-Content -Path $LogFile -Tail 5
        }
    }

    "Diagnostic" {
        $scriptToRun = if (Test-Path $DaemonScript) { $DaemonScript } else { Join-Path $SourceDir "smbus_iin_daemon.ps1" }
        if (-not (Test-Path $scriptToRun)) { throw "smbus_iin_daemon.ps1 not found." }
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $scriptToRun -DiagnosticOnly
    }
}
