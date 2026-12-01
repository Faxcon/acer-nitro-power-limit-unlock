# install_projecthookfix_task.ps1
# Version: 0.1.0
# Registers projecthookfix_pawnio.ps1 to run at startup, logon, and wake from Sleep/Hibernate.
# Works with Windows PowerShell 5.1 AND PowerShell 7+.
#
# Run in an elevated shell:
#   powershell.exe -ExecutionPolicy Bypass -File .\install_projecthookfix_task.ps1
#   pwsh           -ExecutionPolicy Bypass -File .\install_projecthookfix_task.ps1

$ErrorActionPreference = "Stop"
$ScriptVersion = "0.1.0"
$taskName = "ProjectHookFix (PawnIO)"
Write-Output ("ProjectHookFix Installer v" + $ScriptVersion)

# No spaces in the path - spaces break cd / Task Scheduler argument parsing.
$installDir = Join-Path $env:ProgramData "projecthookfix"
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

# Find source files: beside this script, or in the current directory
$baseDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }

$sourceScript = Join-Path $baseDir "projecthookfix_pawnio.ps1"
if (-not (Test-Path $sourceScript)) { $sourceScript = Join-Path (Get-Location).Path "projecthookfix_pawnio.ps1" }
if (-not (Test-Path $sourceScript)) {
    throw "projecthookfix_pawnio.ps1 not found next to installer or in current folder"
}
$script = Join-Path $installDir "projecthookfix_pawnio.ps1"
Copy-Item -Path $sourceScript -Destination $script -Force

$sourceBlob = Join-Path $baseDir "LpcACPIEC.bin"
if (-not (Test-Path $sourceBlob)) { $sourceBlob = Join-Path (Get-Location).Path "LpcACPIEC.bin" }
if (Test-Path $sourceBlob) {
    Copy-Item -Path $sourceBlob -Destination (Join-Path $installDir "LpcACPIEC.bin") -Force
} elseif (-not (Test-Path (Join-Path $installDir "LpcACPIEC.bin"))) {
    Write-Output "NOTE: LpcACPIEC.bin not found locally - script will download latest release on first run."
}

# Use the built-in Windows PowerShell 5.1 for the scheduled task:
# it is always present in System32 and therefore accessible to the SYSTEM
# account (whose PATH may not contain pwsh). Scripts support 5.1 and 7+.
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

# Event log source (ignore if already registered or running under PS 7+)
try {
    if (Get-Command New-EventLog -ErrorAction SilentlyContinue) {
        New-EventLog -LogName Application -Source "ProjectHookFix" -ErrorAction Stop | Out-Null
    }
} catch { }

# Remove existing (or legacy) tasks cleanly before registering the updated definition
foreach ($existingName in @($taskName, "EC Limit Fix (PawnIO)")) {
    if (Get-ScheduledTask -TaskName $existingName -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $existingName -Confirm:$false
    }
}

$arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script`""

$startup = New-ScheduledTaskTrigger -AtStartup
$logon   = New-ScheduledTaskTrigger -AtLogOn

# Wake from Sleep (S3 / Modern Standby) and Hibernate (S4) triggers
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

Write-Output ""
Write-Output ("Registered: '" + $taskName + "'")
Write-Output "  - At startup          (SYSTEM)"
Write-Output "  - At logon            (SYSTEM)"
Write-Output "  - On Sleep/Hibernate  (SYSTEM - Power-Troubleshooter ID 1 & Kernel-Power ID 107)"
Write-Output ("  - WorkingDirectory: " + $installDir)
Write-Output "You may delete the temporary package folder."
Write-Output ""
Write-Output ("Verify : Get-ScheduledTask -TaskName '" + $taskName + "' | Get-ScheduledTaskInfo")
Write-Output ("Run now: Start-ScheduledTask -TaskName '" + $taskName + "'")
Write-Output ("Log    : " + (Join-Path $installDir "projecthookfix.log"))
Write-Output ("Remove : Unregister-ScheduledTask -TaskName '" + $taskName + "' -Confirm:`$false")
