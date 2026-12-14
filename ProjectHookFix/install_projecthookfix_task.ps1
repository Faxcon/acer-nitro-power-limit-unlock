# install_projecthookfix_task.ps1
# Version: 0.3.0
# Installs projecthookfix_pawnio.ps1 + projecthookfix_updater.ps1 into %ProgramData%\projecthookfix,
# verifies laptop variant compatibility (Compal ANV16-41), registers startup/logon/wake Scheduled Task,
# and sets up optional user-approved GitHub Release Toast notifications.
# Works with Windows PowerShell 5.1 AND PowerShell 7+.
#
# Run in an elevated shell:
#   powershell.exe -ExecutionPolicy Bypass -File .\install_projecthookfix_task.ps1
# Optional:
#   -TargetValue 0x0A          Custom EC[0x04] adapter code (default: 0x0A = 230W)
#   -DisableUpdateCheck        Install without background update notifications
#   -Force                     Override laptop variant compatibility check
#   -Uninstall                 Remove task, update notifier, and %ProgramData%\projecthookfix

param(
    [byte]$TargetValue = 0x0A,
    [switch]$Force,
    [switch]$DisableUpdateCheck,
    [switch]$Uninstall
)

$ErrorActionPreference = "Stop"
$ScriptVersion = "0.3.0"
$taskName = "ProjectHookFix (PawnIO)"
$installDir = Join-Path $env:ProgramData "projecthookfix"

function Test-IsAdministrator {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $pr = New-Object Security.Principal.WindowsPrincipal($id)
    return $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
if (-not (Test-IsAdministrator)) {
    throw "Please run this script in an elevated PowerShell (Run as Administrator)."
}

if ($Uninstall) {
    Write-Output "=== Uninstalling ProjectHookFix ==="
    foreach ($existingName in @($taskName, "EC Limit Fix (PawnIO)")) {
        if (Get-ScheduledTask -TaskName $existingName -ErrorAction SilentlyContinue) {
            Unregister-ScheduledTask -TaskName $existingName -Confirm:$false
        }
    }
    $upd = Join-Path $installDir "projecthookfix_updater.ps1"
    if (Test-Path $upd) {
        try { & $upd -Action Unregister } catch { }
    } else {
        if (Get-ScheduledTask -TaskName "ProjectHookFix_UpdateCheck" -ErrorAction SilentlyContinue) {
            Unregister-ScheduledTask -TaskName "ProjectHookFix_UpdateCheck" -Confirm:$false
        }
    }
    if ((Get-Location).Path -like "$installDir*") { Set-Location "$env:SystemDrive\" }
    if (Test-Path $installDir) { Remove-Item -Path $installDir -Recurse -Force -ErrorAction SilentlyContinue }
    try { if (Get-Command Remove-EventLog -ErrorAction SilentlyContinue) { Remove-EventLog -Source "ProjectHookFix" -ErrorAction SilentlyContinue } } catch { }
    Write-Output "ProjectHookFix completely uninstalled."
    exit 0
}

function Get-AcerNitroVariantInfo {
    $csModel   = ""
    $csSku     = ""
    $prodName  = ""
    $boardProd = ""
    $biosVer   = ""
    try {
        $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction SilentlyContinue
        if ($cs) { $csModel = [string]$cs.Model; $csSku = [string]$cs.SystemSKUNumber }
    } catch { }
    try {
        $csp = Get-CimInstance -ClassName Win32_ComputerSystemProduct -ErrorAction SilentlyContinue
        if ($csp) { $prodName = [string]$csp.Name }
    } catch { }
    try {
        $bb = Get-CimInstance -ClassName Win32_BaseBoard -ErrorAction SilentlyContinue
        if ($bb) { $boardProd = [string]$bb.Product }
    } catch { }
    try {
        $bios = Get-CimInstance -ClassName Win32_BIOS -ErrorAction SilentlyContinue
        if ($bios) { $biosVer = [string]$bios.SMBIOSBIOSVersion }
    } catch { }

    $combined = "$csModel $prodName $csSku $boardProd"
    $variant = ""
    if ($combined -match '(?i)\b(ANV\d{2}S?-[A-Z0-9]+)\b') {
        $variant = $Matches[1].ToUpperInvariant()
    }
    return @{
        Variant   = $variant
        Model     = $csModel.Trim()
        Product   = $prodName.Trim()
        BaseBoard = $boardProd.Trim()
        BiosVer   = $biosVer.Trim()
    }
}

Write-Output ("ProjectHookFix Installer v" + $ScriptVersion)

# Variant pre-check before installing
$vInfo = Get-AcerNitroVariantInfo
Write-Output ("Detected system: Model='{0}', BaseBoard='{1}', BIOS='{2}', Variant='{3}'" -f $vInfo.Model, $vInfo.BaseBoard, $vInfo.BiosVer, $(if ($vInfo.Variant) { $vInfo.Variant } else { "UNKNOWN" }))
$supported  = @("ANV16-41")
$useSmbus   = @("ANV16-42", "ANV16-61", "ANV17-41", "ANV17-61", "ANV16S-71", "ANV16-71")
$useActp    = @("ANV15-41", "ANV15-42", "ANV15-A31", "ANV16S-41", "ANV16S-61", "ANV15-51", "ANV15-52", "ANV16-72", "ANV17-I31")
$factory180 = @("ANV16-A31")

if ($vInfo.Variant -notin $supported) {
    $msg = if ($vInfo.Variant -in $useSmbus) {
        "Detected $($vInfo.Variant) (locked Compal EC Flash ROM 0xFF). Do NOT install ProjectHookFix (causes ~60W fallback) - use SmbusIinFix instead!"
    } elseif ($vInfo.Variant -in $useActp) {
        "Detected $($vInfo.Variant) (Quanta EC). Do NOT install ProjectHookFix - use ACTPFix instead!"
    } elseif ($vInfo.Variant -in $factory180) {
        "Detected $($vInfo.Variant) which ships with factory 180W (ACTP=0x07) - no fix needed."
    } else {
        "System variant '$($vInfo.Variant)' (Model='$($vInfo.Model)') is not in the verified ProjectHookFix list ($($supported -join ', '))."
    }
    if (-not $Force) {
        throw ("VARIANT SAFETY ABORT: " + $msg + " Pass -Force to override.")
    }
    Write-Warning ("Variant check overridden with -Force: " + $msg)
}

New-Item -ItemType Directory -Path $installDir -Force | Out-Null

# Migrate LpcACPIEC.bin from older install folders if present
foreach ($oldFolder in @("ECLimitFix", "EC Limit Fix")) {
    $oldDir = Join-Path $env:ProgramData $oldFolder
    if (Test-Path $oldDir) {
        $oldBlob = Join-Path $oldDir "LpcACPIEC.bin"
        $targetBlob = Join-Path $installDir "LpcACPIEC.bin"
        if ((Test-Path $oldBlob) -and -not (Test-Path $targetBlob)) {
            Copy-Item -Path $oldBlob -Destination $targetBlob -Force -ErrorAction SilentlyContinue
        }
    }
}

$baseDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }

$sourceScript = Join-Path $baseDir "projecthookfix_pawnio.ps1"
if (-not (Test-Path $sourceScript)) { $sourceScript = Join-Path (Get-Location).Path "projecthookfix_pawnio.ps1" }
if (-not (Test-Path $sourceScript)) {
    throw "projecthookfix_pawnio.ps1 not found next to installer or in current folder"
}
$script = Join-Path $installDir "projecthookfix_pawnio.ps1"
if ($sourceScript -ne $script) { Copy-Item -Path $sourceScript -Destination $script -Force }

$sourceInstaller = Join-Path $baseDir "install_projecthookfix_task.ps1"
if ((Test-Path $sourceInstaller) -and ($sourceInstaller -ne (Join-Path $installDir "install_projecthookfix_task.ps1"))) {
    Copy-Item -Path $sourceInstaller -Destination (Join-Path $installDir "install_projecthookfix_task.ps1") -Force
}

$sourceUpdater = Join-Path $baseDir "projecthookfix_updater.ps1"
if (-not (Test-Path $sourceUpdater)) { $sourceUpdater = Join-Path (Get-Location).Path "projecthookfix_updater.ps1" }
$installedUpdater = Join-Path $installDir "projecthookfix_updater.ps1"
if ((Test-Path $sourceUpdater) -and ($sourceUpdater -ne $installedUpdater)) {
    Copy-Item -Path $sourceUpdater -Destination $installedUpdater -Force
}

$sourceBlob = Join-Path $baseDir "LpcACPIEC.bin"
if (-not (Test-Path $sourceBlob)) { $sourceBlob = Join-Path (Get-Location).Path "LpcACPIEC.bin" }
if ((Test-Path $sourceBlob) -and ($sourceBlob -ne (Join-Path $installDir "LpcACPIEC.bin"))) {
    Copy-Item -Path $sourceBlob -Destination (Join-Path $installDir "LpcACPIEC.bin") -Force
} elseif (-not (Test-Path (Join-Path $installDir "LpcACPIEC.bin"))) {
    Write-Output "NOTE: LpcACPIEC.bin not found locally - script will download latest release on first run."
}

# Save config.json (preserved across future updates)
$targetHex = "0x" + ("{0:X2}" -f $TargetValue)
$cfgObj = [ordered]@{
    Version      = $ScriptVersion
    TargetValue  = $targetHex
    Force        = [bool]$Force
    CheckUpdates = (-not $DisableUpdateCheck)
}
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText((Join-Path $installDir "config.json"), ($cfgObj | ConvertTo-Json -Depth 3), $utf8NoBom)

$psExe = Join-Path $env:WINDIR "System32\WindowsPowerShell\v1.0\powershell.exe"
if (-not (Test-Path $psExe)) {
    $cmd = Get-Command powershell.exe -ErrorAction SilentlyContinue
    if ($cmd) { $psExe = $cmd.Source }
}
if (-not (Test-Path $psExe)) {
    $cmd = Get-Command pwsh -ErrorAction SilentlyContinue
    if ($cmd) { $psExe = $cmd.Source }
}
if (-not (Test-Path $psExe)) { throw "No PowerShell executable found" }

Write-Output ("PowerShell: " + $psExe)
Write-Output ("Script (permanent): " + $script)

try {
    if (Get-Command New-EventLog -ErrorAction SilentlyContinue) {
        New-EventLog -LogName Application -Source "ProjectHookFix" -ErrorAction Stop | Out-Null
    }
} catch { }

foreach ($existingName in @($taskName, "EC Limit Fix (PawnIO)")) {
    if (Get-ScheduledTask -TaskName $existingName -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $existingName -Confirm:$false
    }
}

$arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script`" -TargetValue $targetHex"
if ($Force) { $arguments += " -Force" }

$startup = New-ScheduledTaskTrigger -AtStartup
$logon   = New-ScheduledTaskTrigger -AtLogOn

$eventTriggerClass = Get-CimClass -ClassName MSFT_TaskEventTrigger -Namespace Root/Microsoft/Windows/TaskScheduler

$wakePower = New-CimInstance -CimClass $eventTriggerClass -ClientOnly
$wakePower.Subscription = @"
<QueryList>
  <Query Id="0" Path="System">
    <Select Path="System">*[System[Provider[@Name='Microsoft-Windows-Power-Troubleshooter'] and (EventID=1)]]</Select>
  </Query>
</QueryList>
"@
$wakePower.Enabled = $true

$wakeKernel = New-CimInstance -CimClass $eventTriggerClass -ClientOnly
$wakeKernel.Subscription = @"
<QueryList>
  <Query Id="0" Path="System">
    <Select Path="System">*[System[Provider[@Name='Microsoft-Windows-Kernel-Power'] and (EventID=107)]]</Select>
  </Query>
</QueryList>
"@
$wakeKernel.Enabled = $true

$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 2) `
    -MultipleInstances IgnoreNew `
    -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)

$principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" `
    -LogonType ServiceAccount -RunLevel Highest

$action = New-ScheduledTaskAction -Execute $psExe -Argument $arguments `
    -WorkingDirectory $installDir

Register-ScheduledTask -TaskName $taskName `
    -Action $action -Trigger @($startup, $logon, $wakePower, $wakeKernel) `
    -Settings $settings -Principal $principal -Force | Out-Null

# Register hybrid update detector (Toast + one-click acernitrofix:// protocol)
if (Test-Path $installedUpdater) {
    & $installedUpdater -Action Register
    if ($DisableUpdateCheck) {
        & $installedUpdater -Action DisableUpdateCheck
    }
}

Write-Output ""
Write-Output ("Registered: '" + $taskName + "' (TargetValue=" + $targetHex + ")")
Write-Output "  - At startup          (SYSTEM)"
Write-Output "  - At logon            (SYSTEM)"
Write-Output "  - On Sleep/Hibernate  (SYSTEM - Power-Troubleshooter ID 1 & Kernel-Power ID 107)"
Write-Output ("  - WorkingDirectory: " + $installDir)
Write-Output "You may delete the temporary package folder."
Write-Output ""
Write-Output ("Verify : Get-ScheduledTask -TaskName '" + $taskName + "' | Get-ScheduledTaskInfo")
Write-Output ("Run now: Start-ScheduledTask -TaskName '" + $taskName + "'")
Write-Output ("Log    : " + (Join-Path $installDir "projecthookfix.log"))
Write-Output ("Update : powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$installedUpdater`" -Action Update")
Write-Output ("Remove : powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $installDir 'install_projecthookfix_task.ps1')`" -Uninstall")
