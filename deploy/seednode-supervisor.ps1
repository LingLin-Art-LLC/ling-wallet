# seednode-supervisor.ps1 -- keeps the LNG seed node (ling/seednode.ling) running.
#
#   * starts the node and restarts it whenever it exits, with a growing delay if it keeps dying
#   * watchdog: if the process is alive but TCP <port> has stopped listening for 2 minutes, it is restarted
#   * logs: <data>\logs\seednode-YYYYMMDD.log and <data>\logs\crashes.log (one line per start/exit/restart)
#   * one supervisor at a time (a named mutex), so a second start is a no-op
#
# Normally started by the scheduled task from install-seednode-windows.ps1; it can also be run by hand.

param(
    [string]$RepoDir = (Split-Path -Parent $PSScriptRoot),
    [string]$Ling = "$env:USERPROFILE\.cargo\bin\ling.exe",
    [string]$DataDir = "C:\srv\lng",
    [int]$Port = 18780,
    [int]$Mine = 2,
    [int]$KeepDays = 14
)

$ErrorActionPreference = 'Stop'
$LogDir = Join-Path $DataDir 'logs'
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$CrashLog = Join-Path $LogDir 'crashes.log'

function Note([string]$msg) {
    Add-Content -Path $CrashLog -Value ("{0:yyyy-MM-dd HH:mm:ss} {1}" -f (Get-Date), $msg)
}

if (-not (Test-Path $Ling)) { Note "FATAL ling not found at $Ling"; exit 2 }
if (-not (Test-Path (Join-Path $RepoDir 'ling\seednode.ling'))) { Note "FATAL ling\seednode.ling not found under $RepoDir"; exit 2 }

$mutex = New-Object System.Threading.Mutex($false, 'Global\LingSeedNodeSupervisor')
if (-not $mutex.WaitOne(0)) { exit 0 }

function Listening { return [bool](Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue) }

Note "supervisor started (pid $PID), repo=$RepoDir data=$DataDir port=$Port mine=$Mine"

# a node left over from a hand start would hold the port: stop it so this supervisor owns the node
Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue | ForEach-Object {
    $old = Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue
    if ($old -and $old.ProcessName -eq 'ling') { Note "stopping leftover node pid $($old.Id)"; Stop-Process -Id $old.Id -Force }
}

$delay = 5
while ($true) {
    Get-ChildItem $LogDir -Filter 'seednode-*.log' -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-$KeepDays) } | Remove-Item -ErrorAction SilentlyContinue
    $day = Get-Date -Format 'yyyyMMdd'
    $out = Join-Path $LogDir "seednode-$day.log"
    $err = Join-Path $LogDir "seednode-$day.err.log"
    $nodeArgs = @('run', 'ling/seednode.ling', '--data-dir', $DataDir, '--listen', "0.0.0.0:$Port")
    if ($Mine -gt 0) {
        $nodeArgs += @('--mine', "$Mine")
        $payFile = Join-Path $DataDir 'pay-to.lngkey'
        if (Test-Path $payFile) { $nodeArgs += @('--pay-to', "@$payFile") }
    }
    $started = Get-Date
    $p = Start-Process -FilePath $Ling -ArgumentList $nodeArgs -WorkingDirectory $RepoDir `
        -RedirectStandardOutput $out -RedirectStandardError $err -WindowStyle Hidden -PassThru
    Note "node started pid $($p.Id)"
    $deaf = 0
    while (-not $p.HasExited) {
        Start-Sleep -Seconds 30
        if ((Get-Date) - $started -gt [TimeSpan]::FromMinutes(2)) {
            if (Listening) { $deaf = 0 } else { $deaf += 30 }
            if ($deaf -ge 120) {
                Note "node pid $($p.Id) alive but not listening on $Port for 2 min -- restarting"
                Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
                break
            }
        }
    }
    $ran = [int]((Get-Date) - $started).TotalSeconds
    $code = if ($p.HasExited) { $p.ExitCode } else { 'killed' }
    Note "node exited code=$code after ${ran}s"
    # back off if it keeps dying quickly, reset after a good run
    if ($ran -gt 600) { $delay = 5 } else { $delay = [Math]::Min($delay * 2, 300) }
    Start-Sleep -Seconds $delay
}
