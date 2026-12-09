# install_watch.ps1 - English edition of instalar_rotina.ps1.
# Installs the SSD "watch" in the Windows Task Scheduler.
# Run it in a PowerShell window OPENED AS ADMINISTRATOR:
#   powershell -ExecutionPolicy Bypass -File "<repository-folder>\scripts\install_watch.ps1"
# To remove it (also as administrator):
#   powershell -ExecutionPolicy Bypass -File "<repository-folder>\scripts\install_watch.ps1" -Remove
# Running it again while the watch is active (for example, after updating the scripts) stops the old watch
# gracefully and starts the new one.
#
# What gets installed: a task that starts ssd_refresh.ps1 -Mode Watch when you sign in to Windows and checks every
# hour that it is still running, with no window. The watch stays in the background and only works when the PC has
# been idle for 20 min, with no game, video or full screen, and with the disk quiet. Once a day it measures a sample;
# if it finds slow old files, it refreshes them in bursts of up to 1.5 GB with 13 min of rest, with no daily limit.
# It stops by itself on an SSD reset or an error. Current status in "watch_status.txt".
param([switch]$Remove)
$nome = 'SSD Refresh Watch'
$base = Split-Path -Parent $PSScriptRoot
$pararF = Join-Path $base 'STOP_REQUEST.txt'
$script = Join-Path $PSScriptRoot 'ssd_refresh.ps1'
$adm = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $adm) { 'Open PowerShell as administrator and run this again.'; exit 1 }
$pidF = Join-Path $base 'watch.pid'
$logF = Join-Path $base 'watch_log.txt'
# the watch is recognized in three ways, because the process command line is not always readable
# (with conhost --headless, for example): by the command line, by the watch.pid file and by the Task Scheduler
function IdsVigia {
  $ids = New-Object System.Collections.Generic.List[int]
  foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -match 'ssd_refresh\.ps1' -and $_.CommandLine -match '-Mode\s+Watch' })) { $ids.Add([int]$p.ProcessId) }
  if (Test-Path -LiteralPath $pidF) {
    try {
      $x = (Get-Content -LiteralPath $pidF -TotalCount 1).Split("`t"); $pr = Get-Process -Id ([int]$x[0]) -ErrorAction Stop
      if ($pr.ProcessName -eq 'powershell' -and [Math]::Abs($pr.StartTime.ToUniversalTime().Ticks - [int64]$x[1]) -lt 50000000 -and -not $ids.Contains($pr.Id)) { $ids.Add($pr.Id) }
    } catch { }
  }
  return $ids.ToArray()
}
function TarefaRodando { $t = Get-ScheduledTask -TaskName $nome -ErrorAction SilentlyContinue; return [bool]($t -and $t.State -eq 'Running') }
function VigiaAtiva { return ((@(IdsVigia).Count -gt 0) -or (TarefaRodando)) }
# asks the watch to stop between one burst and the next, without interrupting a swap halfway. Returns $true if it stopped.
function ParaVigia([int]$minutos, [switch]$ForcarNoFim) {
  if (VigiaAtiva) {
    Set-Content -LiteralPath $pararF -Value (Get-Date) -Encoding ASCII
    Write-Host 'Asking the running watch to stop (this may take a few minutes if it is in the middle of a burst)...'
    $limite = (Get-Date).AddMinutes($minutos)
    while ((VigiaAtiva) -and (Get-Date) -lt $limite) { Start-Sleep -Seconds 10 }
    if (VigiaAtiva) {
      if (-not $ForcarNoFim) { Remove-Item -LiteralPath $pararF -Force -ErrorAction SilentlyContinue; return $false }
      Write-Host "The watch did not stop within $minutos min; ending the process (the cleanup below checks whatever was left half-done)."
      foreach ($id in @(IdsVigia)) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue }
      Stop-ScheduledTask -TaskName $nome -ErrorAction SilentlyContinue
      Start-Sleep -Seconds 3
    }
    Start-Sleep -Seconds 3   # lets the conhost of the old instance finish
  }
  Remove-Item -LiteralPath $pararF -Force -ErrorAction SilentlyContinue   # a leftover request would make the next watch exit at once
  return $true
}
# confirms that the new watch started: process recognized, or task running with "Watch started" in the log after $desde
function VigiaComecou($desde) {
  if (@(IdsVigia).Count) { return $true }
  if (-not (TarefaRodando) -or -not (Test-Path -LiteralPath $logF)) { return $false }
  foreach ($l in @(Get-Content -LiteralPath $logF -Tail 40)) {
    if ($l -match '^(\d\d/\d\d \d\d:\d\d:\d\d) .*Watch started') {
      $quando = [datetime]::MinValue
      if ([datetime]::TryParseExact($Matches[1], 'dd/MM HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$quando) -and $quando -ge $desde.AddSeconds(-5)) { return $true }
    }
  }
  return $false
}

if ($Remove) {
  [void](ParaVigia 15 -ForcarNoFim)
  # finishes what the watch left pending (backup copies from the last swaps, an interrupted swap)
  if (Test-Path -LiteralPath $script) { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script -Mode Cleanup | Out-Null }
  try { Unregister-ScheduledTask -TaskName $nome -Confirm:$false -ErrorAction Stop; 'Task removed. None of your files were deleted.' }
  catch { if (Get-ScheduledTask -TaskName $nome -ErrorAction SilentlyContinue) { 'Failed to remove the task: ' + $_.Exception.Message; exit 1 } else { 'No task was installed.' } }
  exit 0
}

if (-not (Test-Path -LiteralPath $script)) { "Could not find $script"; exit 1 }
if (-not (ParaVigia 20)) { 'The watch that was already running did not stop within 20 min. NOTHING was changed. Try again later.'; exit 1 }
$usuario = "{0}\{1}" -f $env:USERDOMAIN, $env:USERNAME
# conhost --headless: runs with no window at all (-WindowStyle Hidden does not hide it when Windows Terminal is the default)
$acao = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" -Argument ('--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File "{0}" -Mode Watch' -f $script) -WorkingDirectory $PSScriptRoot
$gatilhos = @(
  (New-ScheduledTaskTrigger -AtLogOn -User $usuario),
  # every hour: if the watch stopped for any reason, it comes back (if it is already running, the Task Scheduler ignores this)
  (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Hours 1))
)
# Interactive = runs in your session (needed to know whether the PC is in use); Highest = covers Program Files
$quem = New-ScheduledTaskPrincipal -UserId $usuario -LogonType Interactive -RunLevel Highest
$conf = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
try {
  Register-ScheduledTask -TaskName $nome -Description 'Watch for the KLEVV C910G SSD: while the PC is idle, detects aged data and refreshes it by copying (scripts\ssd_refresh.ps1).' -Action $acao -Trigger $gatilhos -Principal $quem -Settings $conf -Force -ErrorAction Stop | Out-Null
} catch { 'Failed to register the task: ' + $_.Exception.Message; exit 1 }
if (-not (Get-ScheduledTask -TaskName $nome -ErrorAction SilentlyContinue)) { 'The task does not appear in the Task Scheduler after registration. Nothing was installed.'; exit 1 }
$desde = Get-Date
try { Start-ScheduledTask -TaskName $nome -ErrorAction Stop } catch { 'Task registered, but it did not start now (it will start within 1 hour or at the next sign-in): ' + $_.Exception.Message; exit 1 }
$ok = $false
for ($k = 0; $k -lt 12 -and -not $ok; $k++) { Start-Sleep -Seconds 5; $ok = VigiaComecou $desde }
if ($ok) { 'All set: the watch is installed and running.' } else { 'The task was registered, but I could not confirm that the watch started. See the end of watch_log.txt and watch_status.txt.' }
'Follow it in: ' + (Join-Path $base 'watch_status.txt')
