# Builds the article's anonymized data from the watch's records.
# It only READS the watch's control files (the -Project folder) and only WRITES inside the output folder.
# No personal path, user name, serial number or document name leaves this tool:
# paths become category + extension.
# By default (NoTimeOfDay) every timestamp keeps only the DATE, with no clock time, so the published data
# does not show when the PC was idle. -KeepTimeOfDay turns this off and keeps the time.
#   powershell -ExecutionPolicy Bypass -File build_data.ps1 [-Project <folder with watch_log.txt and ssd_health.csv>] [-Output <folder>] [-KeepTimeOfDay]
# Without -Project, it walks up from this folder until it finds the watch's control folder (the one with ssd_health.csv).
# Without -Output, it writes to data\ next to tools\ (or to data\ inside this folder).
param([string]$Project = '', [string]$Output = '', [switch]$KeepTimeOfDay)
$ErrorActionPreference = 'Stop'
$NoTimeOfDay = -not $KeepTimeOfDay
$proj = $Project
if (-not $proj) {
  $d = $PSScriptRoot
  while ($d -and -not (Test-Path -LiteralPath (Join-Path $d 'ssd_health.csv'))) { $d = Split-Path -Parent $d }
  if (-not $d) { throw 'Could not find ssd_health.csv above this folder; pass -Project.' }
  $proj = $d
}
$out = if ($Output) { $Output } elseif ((Split-Path -Leaf $PSScriptRoot) -eq 'tools') { Join-Path (Split-Path -Parent $PSScriptRoot) 'data' } else { Join-Path $PSScriptRoot 'data' }
New-Item -ItemType Directory -Force -Path $out | Out-Null
$inv = [Globalization.CultureInfo]::InvariantCulture
$utf8 = New-Object Text.UTF8Encoding($false)
function Salva($nome, [string[]]$linhas) { [IO.File]::WriteAllLines((Join-Path $out $nome), $linhas, $utf8); "  $nome ($($linhas.Count - 1) lines)" }

# NoTimeOfDay: in a ';' line, a 'yyyy-MM-dd HH:mm[:ss]' field becomes just 'yyyy-MM-dd'
function DateOnly([string]$linha) {
  if (-not $NoTimeOfDay) { return $linha }
  return (@($linha -split ';') | ForEach-Object { $_ -replace '^(\d{4}-\d\d-\d\d)[ T]\d\d:\d\d(:\d\d)?$', '$1' }) -join ';'
}

# category of a path, with nothing that identifies the person
function Categoria([string]$p) {
  $q = $p.ToLowerInvariant()
  if ($q -like '*\program files\windowsapps\*') { return 'programs-windowsapps (protected)' }
  if ($q -like '*\uv\cache\*' -or $q -like '*\.venv\*' -or $q -like '*\site-packages\*') { return 'python-libraries (uv/venv)' }
  if ($q -like 'c:\program files*' -or $q -like 'c:\programdata\*') { return 'programs' }
  if ($q -like 'c:\windows\*') { return 'windows' }
  if ($q -like '*\appdata\*') { return 'application-data (appdata)' }
  if ($q -like '*\desktop\*' -or $q -like '*\documents\*' -or $q -like '*\downloads\*' -or $q -like '*\pictures\*' -or $q -like '*\videos\*') { return 'user-data' }
  return 'other'
}
function Ext([string]$p) { $e = [IO.Path]::GetExtension($p).ToLowerInvariant(); if (-not $e -or $e.Length -gt 8) { return '(none)' }; return $e }

"Writing to $out"

# 1) health measured by the watch (the original CSV has no paths); by default the date column loses the clock time
$s = @(Get-Content -LiteralPath (Join-Path $proj 'ssd_health.csv') -Encoding UTF8 | ForEach-Object { DateOnly $_ })
Salva 'watch_health.csv' $s

# 2) refreshes per day (count of replacements recorded in the history)
$c = @{}
foreach ($l in [IO.File]::ReadLines((Join-Path $proj 'refresh_history.tsv'))) { if ($l.Length -ge 10) { $d = $l.Substring(0, 10); if ($c.ContainsKey($d)) { $c[$d]++ } else { $c[$d] = 1 } } }
Salva 'refreshes_per_day_history.csv' (@('date;files_recorded') + @($c.GetEnumerator() | Sort-Object Name | ForEach-Object { '{0};{1}' -f $_.Name, $_.Value }))

# 3) watch bursts: date, files replaced, burst queue, GB, end reason (the time of day only with -KeepTimeOfDay)
$log = @(Get-Content -LiteralPath (Join-Path $proj 'watch_log.txt') -Encoding UTF8)
$raj = New-Object System.Collections.Generic.List[string]; $raj.Add('date;replaced;queued;gb_replaced;gb_written;end_reason')
$porDia = @{}
foreach ($l in $log) {
  if ($l -match '^(\d\d)/(\d\d) (\d\d:\d\d:\d\d) Watch: burst replaced (\d+) of (\d+) files, ([\d.]+) GB \(written ([\d.]+) GB\)\.(.*)$') {
    $g = @($Matches[0..8])   # copy before the next -match, which overwrites $Matches
    $data = '2026-{0}-{1}' -f $g[2], $g[1]
    $mot = if ($g[8] -match 'End reason: (.*)$') { $Matches[1] -replace ';', ',' } else { 'queue or batch finished' }
    if ($mot -match '([A-Za-z]:\\.+)$') { $cam = $Matches[1]; $mot = $mot.Replace($cam, ('<file in {0}, {1}>' -f (Categoria $cam), (Ext $cam))) }   # no personal path
    $quando = if ($NoTimeOfDay) { $data } else { '{0} {1}' -f $data, $g[3] }
    $raj.Add(('{0};{1};{2};{3};{4};{5}' -f $quando, $g[4], $g[5], $g[6], $g[7], $mot))
    if (-not $porDia[$data]) { $porDia[$data] = @(0, 0, 0.0) }
    $porDia[$data][0]++; $porDia[$data][1] += [int]$g[4]; $porDia[$data][2] += [double]::Parse($g[6], $inv)
  }
}
Salva 'watch_bursts.csv' $raj.ToArray()
Salva 'watch_refreshed_per_day.csv' (@('date;bursts;files_replaced;gb_replaced') + @($porDia.GetEnumerator() | Sort-Object Name | ForEach-Object { '{0};{1};{2};{3}' -f $_.Name, $_.Value[0], $_.Value[1], ([double]$_.Value[2]).ToString('0.00', $inv) }))

# 4) slow samples recorded by the watch: category + extension, no path (check time of day only with -KeepTimeOfDay)
$am = New-Object System.Collections.Generic.List[string]; $am.Add('check_date;mb_s;written_on;category;extension')
$ver = ''
foreach ($l in $log) {
  if ($l -match '^(\d\d)/(\d\d) (\d\d:\d\d):\d\d Sample of old files') { $ver = '2026-{0}-{1}' -f $Matches[2], $Matches[1]; if (-not $NoTimeOfDay) { $ver = '{0} {1}' -f $ver, $Matches[3] } }
  elseif ($l -match '^\d\d/\d\d \d\d:\d\d:\d\d\s+slow:\s+([\d,.]+) MB/s\s+(\d{4}-\d\d-\d\d)\s+(.+)$') {
    $g = @($Matches[0..3])
    $am.Add(('{0};{1};{2};{3};{4}' -f $ver, ($g[1] -replace ',', ''), $g[2], (Categoria $g[3]), (Ext $g[3])))
  }
}
Salva 'watch_slow_samples.csv' $am.ToArray()

# 5) skip events (type and category), for the discussion of limits
# ('being used by another process' is the .NET exception text, in English on any Windows)
$pu = @{}
foreach ($l in $log) {
  if ($l -match 'skipped: another program held the file during the swap; original intact: (.+?) \(') { $k = 'race-during-swap (ReplaceFile 1175);' + (Categoria $Matches[1]) }
  elseif ($l -match 'skipped: (.+?) -> .*being used by another process') { $k = 'in-use;' + (Categoria $Matches[1]) }
  elseif ($l -match 'skipped: (.+?) -> ') { $k = 'exception;' + (Categoria $Matches[1]) }
  else { continue }
  if ($pu.ContainsKey($k)) { $pu[$k]++ } else { $pu[$k] = 1 }
}
Salva 'watch_skips.csv' (@('type;category;occurrences') + @($pu.GetEnumerator() | Sort-Object Name | ForEach-Object { '{0};{1}' -f $_.Name, $_.Value }))

# 6) Windows events per day (NVMe resets and I/O > 30 s on the system volume), if available
try {
  $ev = @(Get-WinEvent -FilterHashtable @{LogName = 'System'; ProviderName = 'stornvme'; Id = 129} -ErrorAction Stop)
} catch { $ev = @() }
try {
  $nt = @(Get-WinEvent -FilterHashtable @{LogName = 'Microsoft-Windows-Ntfs/Operational'; Id = 147} -ErrorAction Stop | Where-Object { $_.Message -match 'Is boot volume: true' })
} catch { $nt = @() }
$dias = @{}
foreach ($e in $ev) { $k = $e.TimeCreated.ToString('yyyy-MM-dd'); if (-not $dias[$k]) { $dias[$k] = @(0, 0) }; $dias[$k][0]++ }
foreach ($e in $nt) { $k = $e.TimeCreated.ToString('yyyy-MM-dd'); if (-not $dias[$k]) { $dias[$k] = @(0, 0) }; $dias[$k][1]++ }
if ($dias.Count) {
  $ini = (Get-WinEvent -LogName System -MaxEvents 1 -Oldest).TimeCreated.ToString('yyyy-MM-dd')
  Salva 'events_per_day.csv' (@("# System log available since $ini; days without a row = zero events", 'date;resets_stornvme_129;io_over_30s_system_volume') + @($dias.GetEnumerator() | Sort-Object Name | ForEach-Object { '{0};{1};{2}' -f $_.Name, $_.Value[0], $_.Value[1] }))
}
'Done.'
