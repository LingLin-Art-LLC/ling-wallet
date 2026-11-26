# install-seednode-windows.ps1 -- registers the LNG seed-node supervisor as a scheduled task.
#
#   powershell -ExecutionPolicy Bypass -File deploy\install-seednode-windows.ps1            install / update
#   powershell -ExecutionPolicy Bypass -File deploy\install-seednode-windows.ps1 -Uninstall  remove
#
# From an ELEVATED prompt the task starts at BOOT as SYSTEM (no login needed). Un-elevated it falls back to a
# per-user task that starts when you log on. Task Scheduler restarts the supervisor if it dies; the supervisor
# restarts the node. The firewall rule "LNG node 18780" must exist (it already does on this PC).

param(
    [string]$RepoDir = (Split-Path -Parent $PSScriptRoot),
    [string]$Ling = "$env:USERPROFILE\.cargo\bin\ling.exe",
    [string]$DataDir = "C:\srv\lng",
    [int]$Port = 18780,
    [int]$Mine = 2,
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
$Name = 'LingSeedNode'
$admin = (New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if ($Uninstall) {
    Stop-ScheduledTask -TaskName $Name -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $Name -Confirm:$false -ErrorAction SilentlyContinue
    Write-Host "removed task $Name"
    exit 0
}

$script = Join-Path $RepoDir 'deploy\seednode-supervisor.ps1'
if (-not (Test-Path $script)) { throw "missing $script" }
if (-not (Test-Path $Ling)) { throw "ling not found at $Ling (pass -Ling <path>)" }

$arg = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`" -RepoDir `"$RepoDir`" -Ling `"$Ling`" -DataDir `"$DataDir`" -Port $Port -Mine $Mine"
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg -WorkingDirectory $RepoDir
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
    -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -MultipleInstances IgnoreNew

if ($admin) {
    $trigger = New-ScheduledTaskTrigger -AtStartup
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    Register-ScheduledTask -TaskName $Name -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null
    Write-Host "installed: starts at boot as SYSTEM"
} else {
    $me = "$env:USERDOMAIN\$env:USERNAME"
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $me
    $principal = New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive -RunLevel Limited
    Register-ScheduledTask -TaskName $Name -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null
    Write-Host "installed for ${me}: starts when you log on (NOT at boot). Re-run elevated for start-at-boot."
}
Start-ScheduledTask -TaskName $Name
Write-Host "task '$Name' started. Logs: $DataDir\logs  (crashes.log has one line per start/exit/restart)"
