# Maintenance routine for the KLEVV C910G SSD (English edition of the tool). Defect: data written a few weeks ago
# starts to read slowly (the firmware does not refresh the cells); copying the file to a new place on the SSD makes it fast again.
# See the watch guide in docs/guide.md.
#
# Modes:
#   Check      READ ONLY. Measures a sample of "old" files and of recent files, counts SSD resets,
#              computes how much data is old and records it in ssd_health.csv.
#   Refresh    Replaces with a fresh copy (replace_by_copy.ps1) the files whose effective age is above
#              -AgeDays, oldest first, in bursts with rest periods, until -BudgetGB or -WindowHours.
#   Auto       Check and, if the sample shows degradation (>= -SlowLimitPct of the old files below
#              -SlowMBs), Refresh.
#   Watch      Keeps running in the background. Only works when the PC is idle (no keyboard/mouse for
#              -IdleMin minutes, no game/full screen/video keeping the display on, disk quiet). Checks every
#              -CheckEveryHours and, if there is degradation, refreshes one burst at a time with rest periods, up to
#              -DailyLimitGB written per day (0 = no limit, the default). Must run in the user's session.
#   Cleanup    Only finishes what was left pending (temporary copies, .bak files of replacements, interrupted replacements).
# Effective age = most recent date among creation, modification and last refresh (refresh_history.tsv),
# because the replacement keeps the file's original dates.
# Without administrator rights it covers only the user profile; as administrator it also includes Program Files and ProgramData.
# Safety stops: if STOP_LOCK.txt exists in the base folder, nothing is refreshed until someone deletes it
# (created on a verification error, a failed replacement, an SSD reset during a burst, or 3 stops in a row).
param(
  [ValidateSet('Check', 'Refresh', 'Auto', 'Watch', 'Cleanup')][string]$Mode = 'Check',
  [string[]]$Roots = @(),
  [int]$AgeDays = 30,
  [double]$BudgetGB = 20,
  [double]$WindowHours = 5,
  [double]$BurstGB = 1.5,
  [int]$BurstFiles = 4000,
  [double]$MaxFileGB = 4,
  [double]$FreeMarginGB = 30,
  [int]$RestSec = 780,
  [int]$Sample = 40,
  [int]$ReadMB = 32,
  [int]$SlowMBs = 300,
  [double]$SlowLimitPct = 5,
  [int]$IdleMin = 20,
  [int]$StopIfUsedSec = 60,
  [double]$DailyLimitGB = 0,   # 0 = no daily limit (user's request on Nov 20); the safe pace comes from the bursts with rest periods
  [double]$CheckEveryHours = 24,
  [int]$WarnDays = 3,
  [int]$PollSec = 300,
  [int]$MaxCycles = 0,
  [string[]]$IgnoreDisplayRequests = @(),
  [switch]$Simulate,
  [string]$Base = ''   # control folder (logs, history, locks); default: the folder above scripts\
)
if (-not $Base) { $Base = Split-Path -Parent $PSScriptRoot }
$ErrorActionPreference = 'Stop'
$inicio = Get-Date
$hist = Join-Path $Base 'refresh_history.tsv'
$saude = Join-Path $Base 'ssd_health.csv'
$estado = Join-Path $Base 'state.txt'
$estadoVigia = Join-Path $Base 'watch_state.txt'
$log = Join-Path $Base 'watch_log.txt'
$statusF = Join-Path $Base 'watch_status.txt'
$andamento = Join-Path $Base 'burst_in_progress.txt'
$sobrasF = Join-Path $Base 'pending_leftovers.txt'
$pendF = Join-Path $Base 'issues.txt'
$paradaF = Join-Path $Base 'STOP_LOCK.txt'
$pararF = Join-Path $Base 'STOP_REQUEST.txt'
$atencaoF = Join-Path $Base 'ATTENTION.txt'
$grandesF = Join-Path $Base 'large_files.txt'
$pidF = Join-Path $Base 'watch.pid'   # identifies the watch process for the installer (the command line is not always readable)
if ($Simulate) { $estadoVigia = Join-Path $Base 'watch_state_SIMULATION.txt'; $statusF = Join-Path $Base 'watch_status_SIMULATION.txt' }
$inv = [Globalization.CultureInfo]::InvariantCulture
$utf8 = New-Object Text.UTF8Encoding($false)
$SUF = '.~refresh.tmp'; $BAK = '.~refresh.bak'

# the log goes to the screen and to the file, never to the output of the functions
function Diz($m) {
  $l = "{0:dd/MM HH:mm:ss} {1}" -f (Get-Date), $m
  Write-Host $l
  try {
    if ((Test-Path -LiteralPath $log) -and (Get-Item -LiteralPath $log).Length -gt 20MB) { Move-Item -LiteralPath $log -Destination ($log + '.previous') -Force }
    Add-Content -LiteralPath $log -Value $l -Encoding UTF8
  } catch { }
}
# SSD resets (stornvme 129); if the event log cannot be read, returns a high number (when in doubt, do not write)
function Resets($desde) {
  try { return @(Get-WinEvent -FilterHashtable @{LogName = 'System'; ProviderName = 'stornvme'; Id = 129; StartTime = $desde } -ErrorAction Stop).Count }
  catch { if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { return 0 }; return 999 }
}
# writes a small file without ever leaving it half-written
function GravaSeguro($arq, [string[]]$linhas) {
  $tmp = $arq + '.new'
  $fs = New-Object IO.FileStream($tmp, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None)
  try { $b = $utf8.GetBytes(($linhas -join "`r`n") + "`r`n"); $fs.Write($b, 0, $b.Length); $fs.Flush($true) } finally { $fs.Close() }
  if ([IO.File]::Exists($arq)) { [IO.File]::Replace($tmp, $arq, $arq + '.bak'); try { [IO.File]::Delete($arq + '.bak') } catch { } } else { [IO.File]::Move($tmp, $arq) }
}
function LeLinhas($arq) {
  # reads with full sharing: a file open in Excel or Notepad does not bring the routine down
  $fs = New-Object IO.FileStream($arq, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
  $sr = New-Object IO.StreamReader($fs, $utf8)
  $l = New-Object System.Collections.Generic.List[string]
  try { while ($null -ne ($x = $sr.ReadLine())) { $l.Add($x) } } finally { $sr.Close() }
  return $l.ToArray()   # NO comma: returns line by line (callers that need a list use @(LeLinhas ...))
}
function Pendencia($texto) {
  Diz ("ATTENTION: " + $texto)
  try {
    if ((Test-Path -LiteralPath $pendF) -and ((LeLinhas $pendF) -join "`n").Contains($texto)) { return }   # already recorded
    Add-Content -LiteralPath $pendF -Value ("{0:yyyy-MM-dd HH:mm} {1}" -f (Get-Date), $texto) -Encoding UTF8
  } catch { }
}
function Parada($motivo) {
  try { [IO.File]::WriteAllText($paradaF, ("{0:yyyy-MM-dd HH:mm:ss} {1}`r`nAutomatic refresh is stopped until someone checks. See watch_log.txt. To release it, delete this file.`r`n" -f (Get-Date), $motivo)) } catch { }
  Diz ("SAFETY STOP: " + $motivo)
}
function HashArq($p) {
  $fs = New-Object IO.FileStream($p, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
  try { return [BitConverter]::ToString([System.Security.Cryptography.SHA256]::Create().ComputeHash($fs)) } finally { $fs.Close() }
}

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($Roots.Count -eq 0) {
  $Roots = @($env:USERPROFILE)
  if ($admin) { $Roots += 'C:\ProgramData', 'C:\Program Files (x86)', 'C:\Program Files' }
}

# --- one run at a time (the watch and a manual run must not write at the same time)
$lock = $null; $tem = $false
if ($Mode -ne 'Check') {
  try { $lock = New-Object Threading.Mutex($false, 'Local\RotinaSSD_KLEVV'); try { $tem = $lock.WaitOne(0) } catch [Threading.AbandonedMutexException] { $tem = $true } } catch { $tem = $false }
  if (-not $tem) { Diz "Another run of this tool is already in progress; exiting without doing anything."; exit 0 }
}
try {

Diz ("===== SSD refresh, mode {0}{1}, {2}; roots: {3}" -f $Mode, $(if ($Simulate) { ' (SIMULATION, nothing will be written)' } else { '' }), $(if ($admin) { 'administrator' } else { 'standard user' }), ($Roots -join ', '))

# --- refresh history (path -> date of the last replacement); seeded with the replacements of Nov 11-12, 2026
$renov = New-Object 'System.Collections.Generic.Dictionary[string,datetime]' ([StringComparer]::OrdinalIgnoreCase)
function AnotaRenovados([string[]]$caminhos, [datetime]$quando) {
  if (-not $caminhos -or $caminhos.Count -eq 0) { return $true }
  foreach ($c in $caminhos) { $script:renov[$c] = $quando.Date }
  $d = $quando.ToString('yyyy-MM-dd')
  try { [IO.File]::AppendAllLines($hist, [string[]]($caminhos | ForEach-Object { "$d`t$_" }), $utf8); return $true }
  catch { Diz ("Could not write the refresh history ({0}); leaving it for later." -f $_.Exception.Message); return $false }
}
# -SoLeitura (read only: Check mode, without the lock): does not move, create or compact anything
function CarregaHistorico([switch]$SoLeitura) {
  $script:renov.Clear()
  $fonte = $hist; $linhas = $null
  if (-not [IO.File]::Exists($hist)) {
    $alt = @(($hist + '.new'), ($hist + '.bak')) | Where-Object { [IO.File]::Exists($_) } | Select-Object -First 1
    if ($alt) { if ($SoLeitura) { $fonte = $alt } else { [IO.File]::Move($alt, $hist); Diz ("Refresh history restored from " + $alt) } }
  }
  if (-not [IO.File]::Exists($fonte)) {
    $semente = Join-Path $Base 'regravacao_copias_feitas.txt'   # seed list from the original case study (manual rewrite of Nov 11-12, 2026); file name kept as is
    if (-not [IO.File]::Exists($semente)) { return }
    $linhas = @(LeLinhas $semente | Where-Object { $_ -and $_ -notmatch '~RF[0-9a-f]+\.TMP' } | ForEach-Object { "2026-11-12`t$_" })
    if (-not $SoLeitura) { GravaSeguro $hist $linhas; Diz ("Refresh history created from the replacements of Nov 11-12: {0} files." -f $linhas.Count) }
  } else { $linhas = @(LeLinhas $fonte) }
  $n = 0
  foreach ($l in $linhas) {
    $n++; $p = $l.Split("`t", 2); if ($p.Count -lt 2) { continue }
    $d = [datetime]::MinValue
    if (-not [datetime]::TryParseExact($p[0], 'yyyy-MM-dd', $inv, [Globalization.DateTimeStyles]::None, [ref]$d)) { continue }
    if (-not $script:renov.ContainsKey($p[1]) -or $script:renov[$p[1]] -lt $d) { $script:renov[$p[1]] = $d }
  }
  # compacts the file when it has many repeated lines (each refresh appends one line)
  if (-not $SoLeitura -and $n -gt (2 * $script:renov.Count + 10000)) {
    try { GravaSeguro $hist ([string[]]($script:renov.GetEnumerator() | ForEach-Object { $_.Value.ToString('yyyy-MM-dd') + "`t" + $_.Key })); Diz ("Refresh history compacted: {0} lines -> {1}." -f $n, $script:renov.Count) }
    catch { Diz ("Could not compact the refresh history: " + $_.Exception.Message) }
  }
}

# --- alternate data streams (ADS): opened through the Windows API, because the .NET Framework does not accept "file:stream"
if (-not ('FluxoADS' -as [type])) {
Add-Type -TypeDefinition @'
using System; using System.IO; using System.Runtime.InteropServices; using Microsoft.Win32.SafeHandles;
public static class FluxoADS {
  [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr tmpl);
  public static FileStream Abre(string pathComFluxo) {
    SafeFileHandle h = CreateFileW(pathComFluxo, 0x80000000 | 0x40000000, 0x7, IntPtr.Zero, 3, 0, IntPtr.Zero);
    if (h.IsInvalid) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
    return new FileStream(h, FileAccess.ReadWrite);
  }
}
'@
}
function HashFluxo($pathComFluxo, [switch]$Grava) {
  $fs = [FluxoADS]::Abre($pathComFluxo)
  try { $h = [BitConverter]::ToString([System.Security.Cryptography.SHA256]::Create().ComputeHash($fs)); if ($Grava) { $fs.Flush($true) }; return $h } finally { $fs.Close() }
}
function SemPermissao($err) { $x = $err.Exception; while ($x) { if ($x -is [UnauthorizedAccessException]) { return $true }; $x = $x.InnerException }; return $false }

# --- closes the .bak of a finished replacement: only deletes it if the file in place really is the copy of the original
# $wtTicks = original modification date (when known). Returns 'ok', 'espera' (wait: try again later) or 'problema' (problem).
function FechaBak($p, $b, $wtTicks) {
  if (-not [IO.File]::Exists($b)) { return 'ok' }
  if ([IO.File]::Exists($p + $SUF)) { Pendencia "$p exists, but $b and $p$SUF are both present (interrupted replacement and file recreated?); nothing was deleted"; return 'problema' }
  try {
    $fp = New-Object IO.FileInfo($p); $fb = New-Object IO.FileInfo($b)
    $conferirFluxos = $true
    if ($null -ne $wtTicks -and $fp.LastWriteTimeUtc.Ticks -eq $wtTicks -and $fp.Length -eq $fb.Length) { }   # replacement finished and intact
    elseif ($null -ne $wtTicks -and $fp.LastWriteTimeUtc.Ticks -gt $wtTicks -and $fp.LastWriteTimeUtc -gt $fb.LastWriteTimeUtc.AddSeconds(1)) { $conferirFluxos = $false }   # edited after the replacement: the .bak is just the old version
    else {
      # rare case (replacement interrupted before the date was restored, or date not restored): compares the content and restores the dates
      if ((HashArq $p) -ne (HashArq $b)) { Pendencia "content of $p differs from $b; the .bak was kept (check it and delete the .bak if everything is fine)"; return 'problema' }
      if ($fp.LastWriteTimeUtc -ne $fb.LastWriteTimeUtc) { [IO.File]::SetLastWriteTimeUtc($p, $fb.LastWriteTimeUtc) }
      if ($fp.CreationTimeUtc -ne $fb.CreationTimeUtc) { [IO.File]::SetCreationTimeUtc($p, $fb.CreationTimeUtc) }
    }
    if ($conferirFluxos) {
      # ReplaceFile copied the alternate data streams to the new file through the cache; before deleting the .bak (the only
      # guaranteed copy of them), checks that they are identical and forces them to be written to disk. -Force: the
      # .bak of a hidden file is hidden too, and without -Force Get-Item does not find it (the .bak used to wait forever)
      foreach ($nome in @(Get-Item -LiteralPath $b -Stream * -Force -ErrorAction Stop | Where-Object { $_.Stream -ne ':$DATA' } | ForEach-Object Stream)) {
        if ((HashFluxo ($b + ':' + $nome)) -ne (HashFluxo ($p + ':' + $nome) -Grava)) { Pendencia "stream $nome of $p differs from the one in $b (power loss right after the replacement?); the .bak was kept"; return 'problema' }
      }
    }
    if ($fb.Attributes -band ([IO.FileAttributes]::ReadOnly -bor [IO.FileAttributes]::Hidden -bor [IO.FileAttributes]::System)) { [IO.File]::SetAttributes($b, [IO.FileAttributes]::Normal) }
    [IO.File]::Delete($b)
    return 'ok'
  } catch {
    if (SemPermissao $_) { Pendencia "no permission to finish the replacement of $p (the .bak, with the original date, was kept at $b)"; return 'problema' }
    return 'espera'   # file in use right now: try again in the next cycle
  }
}

# --- cleanup of what an interrupted run (PC turned off, task ended) may have left behind
# With STOP_LOCK.txt present, only undoes interrupted replacements: does not delete .bak files (they are kept for review).
function LimpaInterrompido {
  foreach ($r in @(Get-ChildItem -LiteralPath $Base -Filter 'burst_2*.txt' -File -ErrorAction SilentlyContinue)) {
    $ok = @(LeLinhas $r.FullName | Where-Object { $_ })
    if (AnotaRenovados $ok $r.LastWriteTime) { if ($ok.Count) { Diz ("Recovered {0} replacements from an interrupted burst." -f $ok.Count) }; Remove-Item -LiteralPath $r.FullName -Force }
  }
  if (Test-Path -LiteralPath $andamento) {
    $segura = Test-Path -LiteralPath $paradaF
    $linhas = @(LeLinhas $andamento | Where-Object { $_ })
    $ruins = @($linhas | Where-Object { $_ -match "`0" -or $_ -notmatch '^[A-Za-z]:\\' })
    if ($ruins.Count) {
      Pendencia "burst_in_progress.txt is unreadable (probably a power loss in the middle of a burst): look for *.~refresh.bak files without the original file next to them"
      Parada 'list of the interrupted burst is unreadable'
      Move-Item -LiteralPath $andamento -Destination ($andamento + '.unreadable') -Force
    } else {
      $nTmp = 0; $nProb = 0
      foreach ($p in $linhas) {
        $t = $p + $SUF; $b = $p + $BAK
        if ([IO.File]::Exists($p)) {
          if ([IO.File]::Exists($b)) {
            if ($segura) { Add-Content -LiteralPath $sobrasF -Value $b -Encoding UTF8 }
            elseif ((FechaBak $p $b $null) -eq 'problema') { $nProb++ }
            elseif ([IO.File]::Exists($b)) { Add-Content -LiteralPath $sobrasF -Value $b -Encoding UTF8 }
          }
          elseif ([IO.File]::Exists($t)) { try { [IO.File]::Delete($t); $nTmp++ } catch { } }   # interrupted during the copy: the original never left its place
        } elseif ([IO.File]::Exists($b)) {
          # interrupted in the middle of the replacement: the original is in the .bak and goes back to its place
          try { [IO.File]::Move($b, $p); if ([IO.File]::Exists($t)) { [IO.File]::Delete($t) }; Diz ("Interrupted replacement undone: original restored to " + $p) }
          catch { Pendencia ("could not move $b back to $p : " + $_.Exception.Message); $nProb++ }
        } elseif ([IO.File]::Exists($t)) {
          Pendencia "$p does not exist; there is a copy at $t (it may be incomplete; it was not moved)"; $nProb++
        }
      }
      Remove-Item -LiteralPath $andamento -Force
      if ($nTmp) { Diz ("Deleted {0} temporary copies from an interrupted burst." -f $nTmp) }
      if ($nProb) { Parada ("interrupted burst left {0} case(s) to review in issues.txt" -f $nProb) }
    }
  }
  if (Test-Path -LiteralPath $sobrasF) {
    $segura = Test-Path -LiteralPath $paradaF
    $fica = New-Object System.Collections.Generic.List[string]; $n = 0
    # a power loss can join lines with null bytes: each piece becomes an entry
    $entradas = @(foreach ($l0 in @(LeLinhas $sobrasF | Where-Object { $_ })) { $l0.Split([char]0) | Where-Object { $_ } })
    $minTicks = ([datetime]'2000-01-01').Ticks; $maxTicks = [datetime]::UtcNow.AddDays(1).Ticks
    foreach ($linha in @($entradas | Select-Object -Unique)) {
      try {
        $c = $linha.Split("`t"); $s = $c[0]; $wt = $null; $x = 0L; $visto = $null
        if ($c.Count -ge 2 -and [int64]::TryParse($c[1], [Globalization.NumberStyles]::None, $inv, [ref]$x) -and $x -gt $minTicks -and $x -lt $maxTicks) { $wt = $x }
        if ($c.Count -ge 3) { $dv = [datetime]::MinValue; if ([datetime]::TryParseExact($c[2], 'yyyy-MM-dd', $inv, [Globalization.DateTimeStyles]::None, [ref]$dv)) { $visto = $dv } }
        if (-not [IO.File]::Exists($s)) { continue }   # already resolved
        if ($s.EndsWith($BAK)) {
          $basef = $s.Substring(0, $s.Length - $BAK.Length)
          if (-not [IO.File]::Exists($basef)) {
            if ([IO.File]::Exists($basef + $SUF)) { try { [IO.File]::Move($s, $basef); [IO.File]::Delete($basef + $SUF); Diz ("Interrupted replacement undone: original restored to " + $basef) } catch { $fica.Add($linha) } }
            elseif ($null -ne $wt -and -not $segura) {
              # replacement finished and verified; afterwards the program itself deleted or moved the file (common in caches).
              # The .bak is just a duplicate of what was deleted: wait 7 days, then delete it.
              if ($null -eq $visto) { $fica.Add(("{0}`t{1}`t{2:yyyy-MM-dd}" -f $s, $wt, (Get-Date))) }
              elseif (((Get-Date) - $visto).TotalDays -lt 7) { $fica.Add($linha) }
              else { try { [IO.File]::SetAttributes($s, [IO.FileAttributes]::Normal); [IO.File]::Delete($s); $n++ } catch { $fica.Add($linha) } }
            }
            elseif ($segura) { $fica.Add($linha) }
            else { Pendencia "$s exists, but $basef is gone (deleted or moved by the user?); the .bak was kept" }
            continue
          }
          if ($segura) { $fica.Add($linha); continue }
          switch (FechaBak $basef $s $wt) { 'ok' { $n++ } 'espera' { $fica.Add($linha) } default { } }
        } else {
          # old Windows leftover (~RF) from a finished replacement: delete it if the real file is next to it
          $basef = $s -replace '(~RF[0-9a-f]+\.TMP)+$', ''
          if ($segura -or $basef -eq $s -or -not [IO.File]::Exists($basef)) { $fica.Add($linha); continue }
          try { [IO.File]::SetAttributes($s, [IO.FileAttributes]::Normal); [IO.File]::Delete($s); $n++ } catch { $fica.Add($linha) }
        }
      } catch { $fica.Add($linha) }
    }
    try { if ($fica.Count) { GravaSeguro $sobrasF ([string[]]$fica) } else { Remove-Item -LiteralPath $sobrasF -Force } } catch { }
    if ($n) { Diz ("Finished {0} replacements (backup copies deleted); {1} waiting." -f $n, $fica.Count) }
  }
}
# .bak files found by the scan that no list knows about (from any source): records them for handling
function TrataBaksOrfaos($baks) {
  if (-not $baks -or $baks.Count -eq 0) { return }
  $conhecidos = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  if (Test-Path -LiteralPath $sobrasF) { foreach ($l in (LeLinhas $sobrasF)) { [void]$conhecidos.Add($l.Split("`t")[0]) } }
  $jaAvisados = ''; if (Test-Path -LiteralPath $pendF) { $jaAvisados = (LeLinhas $pendF) -join "`n" }
  foreach ($b in $baks) {
    if ($conhecidos.Contains($b)) { continue }
    if ($b.EndsWith($SUF)) {
      # forgotten temporary copy: with the original in place and no half-done replacement, it is just junk that would block the refresh
      $basef = $b.Substring(0, $b.Length - $SUF.Length)
      if ([IO.File]::Exists($basef) -and -not [IO.File]::Exists($basef + $BAK)) { try { [IO.File]::Delete($b); Diz ("Deleted forgotten temporary copy: " + $b) } catch { } }
      elseif (-not [IO.File]::Exists($basef) -and -not [IO.File]::Exists($basef + $BAK) -and -not $jaAvisados.Contains($b)) { Pendencia "$b exists without the file $basef (it may be an incomplete copy); check it" }
      continue
    }
    $basef = $b.Substring(0, $b.Length - $BAK.Length)
    if ([IO.File]::Exists($basef) -or [IO.File]::Exists($basef + $SUF)) { try { Add-Content -LiteralPath $sobrasF -Value $b -Encoding UTF8 } catch { } }
    elseif (-not $jaAvisados.Contains($b)) { Pendencia "$b exists without the file $basef; check it" }
  }
}

# --- scan: effective age of each file
$skipAttr = [IO.FileAttributes]::ReadOnly -bor [IO.FileAttributes]::Compressed -bor [IO.FileAttributes]::SparseFile -bor [IO.FileAttributes]::Encrypted -bor [IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Offline -bor [IO.FileAttributes]::System
function Varre {
  $agora = Get-Date; $corte = $agora.AddDays(-$AgeDays)
  $velhos = New-Object System.Collections.Generic.List[object]
  $recentes = New-Object System.Collections.Generic.List[string]
  $baks = New-Object System.Collections.Generic.List[string]
  $bytes = 0L
  $vis = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  $st = New-Object System.Collections.Generic.Stack[string]
  foreach ($r in $Roots) { $st.Push($r) }
  while ($st.Count) {
    $d = $st.Pop()
    try {
      $di = New-Object IO.DirectoryInfo($d)
      if (-not $vis.Add($di.FullName.TrimEnd('\'))) { continue }
      if ($di.FullName -match '\\AppData\\Local\\Temp(\\|$)|\\\$Recycle\.Bin(\\|$)') { continue }   # temporary files: not worth refreshing
      foreach ($s in $di.GetDirectories()) { if (-not ($s.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $st.Push($s.FullName) } }
      foreach ($f in $di.GetFiles()) {
        if ($f.Name.EndsWith($BAK) -or $f.Name.EndsWith($SUF)) { $baks.Add($f.FullName); continue }
        if ($f.Length -lt 4KB -or ($f.Attributes -band $skipAttr) -or $f.Name -match '~RF[0-9a-f]+\.TMP$' -or $f.Name.EndsWith($SUF)) { continue }
        $ef = if ($f.CreationTime -gt $f.LastWriteTime) { $f.CreationTime } else { $f.LastWriteTime }
        $rd = [datetime]::MinValue
        if ($script:renov.TryGetValue($f.FullName, [ref]$rd) -and $rd -gt $ef) { $ef = $rd }
        if ($ef -lt $corte) { $velhos.Add([pscustomobject]@{ p = $f.FullName; n = $f.Length; ef = $ef }); $bytes += $f.Length }
        elseif ($f.Length -ge 8MB -and $ef -lt $agora.AddDays(-2)) { $recentes.Add($f.FullName) }
      }
    } catch { }
  }
  Diz ("Data older than {0} days without refresh: {1:N1} GB in {2} files." -f $AgeDays, ($bytes / 1GB), $velhos.Count)
  return [pscustomobject]@{ velhos = $velhos; recentes = $recentes; bytes = $bytes; baks = $baks }
}

# --- measurement (read only, bypassing the Windows cache)
$NB = [IO.FileOptions]0x20000000
$bufM = New-Object byte[] (8MB)
function MedeMBs($path) {
  $s = New-Object IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete), 4096, $NB)
  try {
    $lim = [int64]$ReadMB * 1MB; $lido = 0L; $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($lido -lt $lim) { $n = $s.Read($script:bufM, 0, $script:bufM.Length); if ($n -le 0) { break }; $lido += $n }
    $sw.Stop(); if ($lido -lt 1MB) { return $null }
    return ($lido / 1MB) / [Math]::Max(0.001, $sw.Elapsed.TotalSeconds)
  } finally { $s.Close() }
}
function Mediana($l) { if ($l.Count -eq 0) { return 0 }; $o = @($l | Sort-Object); return $o[[int][Math]::Floor($o.Count / 2)] }
# write rate on drive C: in MB/s; -1 if it cannot be read (treated as "unknown" = do not work)
function GravacaoDiscoMBs {
  try {
    $am = (Get-Counter '\PhysicalDisk(*)\Disk Write Bytes/sec' -SampleInterval 3 -MaxSamples 1).CounterSamples
    $c = @($am | Where-Object { $_.InstanceName -match '(^|\s)c:(\s|$)' })
    if ($c.Count -eq 0) { $c = @($am | Where-Object { $_.InstanceName -eq '_total' }) }
    if ($c.Count -eq 0) { return -1 }
    return $c[0].CookedValue / 1MB
  } catch { return -1 }
}
function Mede($v) {
  $rnd = New-Object Random
  $w = GravacaoDiscoMBs; $ocupado = ($w -gt 50 -or $w -lt 0)
  # warm-up read: the first read after an idle period is slower and would skew the sample
  foreach ($p in @($v.recentes | Select-Object -First 2)) { try { [void](MedeMBs $p) } catch { } }
  $amV = @($v.velhos | Where-Object { $_.n -ge 8MB } | Sort-Object { $rnd.Next() } | Select-Object -First $Sample)
  $medV = New-Object System.Collections.Generic.List[double]; $lentos = New-Object System.Collections.Generic.List[string]
  foreach ($a in $amV) { try { $x = MedeMBs $a.p; if ($null -ne $x) { $medV.Add($x); if ($x -lt $SlowMBs) { $lentos.Add(("{0,6:N0} MB/s  {1:yyyy-MM-dd}  {2}" -f $x, $a.ef, $a.p)) } } } catch { } }
  $medR = New-Object System.Collections.Generic.List[double]
  foreach ($p in @($v.recentes | Sort-Object { $rnd.Next() } | Select-Object -First 10)) { try { $x = MedeMBs $p; if ($null -ne $x) { $medR.Add($x) } } catch { } }
  $pct = if ($medV.Count) { 100.0 * $lentos.Count / $medV.Count } else { 0 }
  Diz ("Sample of old files: {0} measured, {1} slow (< {2} MB/s) = {3:N1}%, median {4:N0} MB/s. Recent files reference: median {5:N0} MB/s ({6} files).{7}" -f $medV.Count, $lentos.Count, $SlowMBs, $pct, (Mediana $medV), (Mediana $medR), $medR.Count, $(if ($ocupado) { ' ATTENTION: disk busy during the measurement.' } else { '' }))
  foreach ($l in ($lentos | Select-Object -First 10)) { Diz ("   slow: " + $l) }
  return [pscustomobject]@{ medidos = $medV.Count; lentos = $lentos.Count; pct = $pct; medV = (Mediana $medV); medR = (Mediana $medR); ocupado = $ocupado
    degradado = ($medV.Count -ge 10 -and $pct -ge $SlowLimitPct) }
}
function RegistraSaude($mode, $resetsN, $v, $m, $renGB, $renArq, $resultado) {
  if ($Simulate) { return }
  try {
    if (-not (Test-Path -LiteralPath $saude)) { Add-Content -LiteralPath $saude -Encoding UTF8 -Value 'date;mode;admin;resets_since_last;old_GB;old_files;measured;slow;slow_pct;median_old_MBs;median_recent_MBs;disk_busy;refreshed_GB;refreshed_files;result' }
    Add-Content -LiteralPath $saude -Encoding UTF8 -Value ((@((Get-Date).ToString('yyyy-MM-dd HH:mm'), $mode, $admin, $resetsN, ($v.bytes / 1GB).ToString('0.0', $inv), $v.velhos.Count, $m.medidos, $m.lentos, ([double]$m.pct).ToString('0.0', $inv), [int]$m.medV, [int]$m.medR, $m.ocupado, ([double]$renGB).ToString('0.00', $inv), $renArq, $resultado)) -join ';')
  } catch { Diz ("Could not write ssd_health.csv ({0}); the line is only in the log." -f $_.Exception.Message) }
}

# --- one burst: replaces a batch of files by fresh copies
function Rajada([string[]]$lote, [switch]$StopIfUsed) {
  if ($Simulate) {
    $gb = 0.0; foreach ($p in $lote) { try { $gb += (New-Object IO.FileInfo($p)).Length / 1GB } catch { } }
    Diz ("SIMULATION: would replace {0} files, {1:N2} GB." -f $lote.Count, $gb)
    return [pscustomobject]@{ ok = $lote.Count; gb = $gb; gravGB = $gb; parado = $false; erro = $false; motivo = 'simulation' }
  }
  GravaSeguro $andamento $lote   # written to disk before any replacement: this is what allows an interrupted replacement to be undone
  $tmp = Join-Path $Base ("burst_{0:yyyyMMdd_HHmmss}.txt" -f (Get-Date))
  $out = @(& "$PSScriptRoot\replace_by_copy.ps1" -Files $lote -LimitGB 1000 -FreeMarginGB $FreeMarginGB -Journal $tmp -Log $log -Leftovers $sobrasF -Issues $pendF -Lock $paradaF -StopIfUsed:$StopIfUsed -UseSec $StopIfUsedSec)
  $res = @($out | Where-Object { "$_" -like 'RESULT;*' }) | Select-Object -Last 1
  $ok = @(); if (Test-Path -LiteralPath $tmp) { $ok = @(LeLinhas $tmp | Where-Object { $_ }) }
  if (AnotaRenovados $ok (Get-Date)) { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force } }   # if it was not written, the file stays for LimpaInterrompido to recover
  Remove-Item -LiteralPath $andamento -Force -ErrorAction SilentlyContinue
  if (-not $res) { return [pscustomobject]@{ ok = $ok.Count; gb = 0.0; gravGB = 0.0; parado = $true; erro = $true; motivo = 'ERROR: replace_by_copy returned no result' } }
  $c = "$res".Split(';', 5)
  $mot = $c[4]
  return [pscustomobject]@{ ok = [int]$c[1]; gb = ([double]$c[2] / 1GB); gravGB = ([double]$c[3] / 1GB); motivo = $mot
    parado = ($mot -like 'STOPPED*' -or $mot -like 'ERROR*' -or $mot -like 'BLOCKED*'); erro = ($mot -like 'ERROR*') }
}
$grandes = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
function MontaLote($fila, [ref]$i) {
  $lote = New-Object System.Collections.Generic.List[string]; $lb = 0L
  $teto = [int64]($BurstGB * 1GB); $tetoArq = [int64]($MaxFileGB * 1GB)
  while ($i.Value -lt $fila.Count -and $lote.Count -lt $BurstFiles) {
    $fi = New-Object IO.FileInfo($fila[$i.Value].p)
    if (-not $fi.Exists) { $i.Value++; continue }
    # already refreshed after the scan (previous burst interrupted and resumed): do not copy it again
    $rd = [datetime]::MinValue
    if ($script:renov.TryGetValue($fi.FullName, [ref]$rd) -and $rd -ge (Get-Date).Date.AddDays(-$AgeDays)) { $i.Value++; continue }
    $n = $fi.Length
    if ($n -gt $tetoArq) {
      # file too large for a safe burst: it stays on a list for a manual decision
      if ($script:grandes.Add($fi.FullName)) { try { Add-Content -LiteralPath $grandesF -Value ("{0:N1} GB`t{1}" -f ($n / 1GB), $fi.FullName) -Encoding UTF8 } catch { } }
      $i.Value++; continue
    }
    # a file between BurstGB and MaxFileGB goes alone in its own burst
    if ($lote.Count -gt 0 -and ($lb + $n) -gt $teto) { break }
    $lote.Add($fi.FullName); $lb += $n; $i.Value++
    if ($lb -ge $teto) { break }
  }
  return , $lote.ToArray()
}
# rest proportional to what the burst wrote: 13 min for a full burst (1.5 GB), at least 1 min, none up to 0.1 GB.
# Keeps the same average write pace that the SSD can handle, without waiting 13 min after small bursts.
# A burst with many files (2,000 or more replaced) or that took long (5 min or more) gets the full rest even if it
# wrote little: thousands of small files wear the controller out more than the volume suggests. 0 = no rest.
function DescansoPara([double]$gravGB, [int]$arquivos, [double]$minutos) {
  if ($arquivos -ge 2000 -or $minutos -ge 5) { return [int]$RestSec }
  if ($gravGB -le 0.1) { return 0 }
  return [int][Math]::Max(60, [Math]::Min($RestSec, $RestSec * $gravGB / $BurstGB))
}
function EspacoLivreGB { try { return (New-Object IO.DriveInfo('C')).AvailableFreeSpace / 1GB } catch { return 0 } }

if ($Mode -eq 'Watch') {
  # in the watch, a failure here breaks nothing: the loop tries again before any write
  try { CarregaHistorico; LimpaInterrompido } catch { Diz ("Watch: initial cleanup failed ({0}); will try again in the loop." -f $_.Exception.Message) }
} else {
  CarregaHistorico -SoLeitura:(-not $tem)
  if ($tem) { LimpaInterrompido }
}
if (Test-Path -LiteralPath $grandesF) { try { foreach ($l in (LeLinhas $grandesF)) { $x = $l.Split("`t", 2); if ($x.Count -eq 2) { [void]$grandes.Add($x[1]) } } } catch { } }
if ($Mode -eq 'Cleanup') { Diz "Cleanup finished."; exit 0 }

# =====================================================================================================
if ($Mode -ne 'Watch') {
  $v = Varre
  if ($tem) { TrataBaksOrfaos $v.baks }
  $ultima = $inicio.AddDays(-7)
  if (Test-Path -LiteralPath $estado) { try { $ultima = [datetime]::ParseExact((Get-Content -LiteralPath $estado -TotalCount 1), 'yyyy-MM-dd HH:mm:ss', $inv) } catch { } }
  $nResets = Resets $ultima
  Diz ("SSD resets since {0:dd/MM HH:mm}: {1}." -f $ultima, $(if ($nResets -ge 999) { 'could not read the event log' } else { $nResets }))
  $m = Mede $v
  $renovar = ($Mode -eq 'Refresh') -or ($Mode -eq 'Auto' -and $m.degradado)
  if ($Mode -eq 'Auto') { Diz $(if ($renovar) { "Degradation detected ({0:N1}% >= {1}%): refreshing." -f $m.pct, $SlowLimitPct } else { "No relevant degradation ({0:N1}% < {1}%): nothing to refresh." -f $m.pct, $SlowLimitPct }) }
  if ($renovar -and (Test-Path -LiteralPath $paradaF)) { Diz ("Refresh blocked: {0} exists. Check the reason and delete the file to release it." -f $paradaF); $renovar = $false }
  $renGB = 0.0; $renArq = 0; $resultado = $(if (Test-Path -LiteralPath $paradaF) { 'blocked by STOP_LOCK.txt' } else { 'check only' })
  if ($renovar) {
    $resultado = 'budget or queue finished'
    $fila = @($v.velhos | Sort-Object ef)
    $orc = [int64]($BudgetGB * 1GB); $prazo = $inicio.AddHours($WindowHours)
    $i = 0; $n = 0; $gravGB = 0.0
    while ($i -lt $fila.Count -and ($gravGB * 1GB) -lt $orc) {
      if ((Get-Date) -gt $prazo) { $resultado = "window of $WindowHours h ended"; break }
      $lote = MontaLote $fila ([ref]$i); if ($lote.Count -eq 0) { continue }
      $n++; $iniRaj = Get-Date
      $r = Rajada $lote
      $renGB += $r.gb; $renArq += $r.ok; $gravGB += $r.gravGB
      Diz ("Burst {0}: replaced {1} of {2} files, {3:N2} GB (written {4:N2} GB). Total: {5:N2} GB." -f $n, $r.ok, $lote.Count, $r.gb, $r.gravGB, $renGB)
      if (-not $Simulate -and (Resets $iniRaj) -gt 0) { Parada "SSD reset during burst $n"; $resultado = 'stopped: SSD reset'; break }
      if ($r.erro) { Parada $r.motivo; $resultado = $r.motivo; break }
      if ($r.parado) { $resultado = "stopped by the copy script protection: " + $r.motivo; break }
      # only rests if the burst wrote something or wore the SSD out; if the rest does not fit in the window, ends
      # (no back-to-back bursts)
      $desc = $(if ($Simulate) { 0 } else { DescansoPara $r.gravGB $r.ok ((Get-Date) - $iniRaj).TotalMinutes })
      if ($desc -gt 0 -and $i -lt $fila.Count -and ($gravGB * 1GB) -lt $orc) {
        if ((Get-Date).AddSeconds($desc) -ge $prazo) { $resultado = "window of $WindowHours h ended"; break }
        Start-Sleep -Seconds $desc
        LimpaInterrompido   # finishes the replacements of the previous burst (deletes the .bak files) before the next one
      }
    }
    if (-not $Simulate) { LimpaInterrompido }
    Diz ("Refresh: {0} files, {1:N2} GB ({2})." -f $renArq, $renGB, $resultado)
  }
  RegistraSaude $Mode $nResets $v $m $renGB $renArq $resultado
  if (-not $Simulate) { try { Set-Content -LiteralPath $estado -Value $inicio.ToString('yyyy-MM-dd HH:mm:ss', $inv) -Encoding ASCII } catch { } }
  Diz ("Run finished in {0:N0} min." -f ((Get-Date) - $inicio).TotalMinutes)
  exit 0
}

# =====================================================================================================
# WATCH MODE
if (-not ('OcioPC' -as [type])) {
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class OcioPC {
  [StructLayout(LayoutKind.Sequential)] struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
  [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO p);
  [DllImport("kernel32.dll")] static extern uint GetTickCount();
  [DllImport("shell32.dll")] static extern int SHQueryUserNotificationState(out int state);
  [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
  [DllImport("kernel32.dll")] static extern bool SetPriorityClass(IntPtr h, uint c);
  public static double SegundosSemUso() {
    LASTINPUTINFO l = new LASTINPUTINFO(); l.cbSize = (uint)Marshal.SizeOf(typeof(LASTINPUTINFO));
    if (!GetLastInputInfo(ref l)) return -1;
    return unchecked(GetTickCount() - l.dwTime) / 1000.0;
  }
  public static int Notificacao() { int s; return SHQueryUserNotificationState(out s) == 0 ? s : -1; }
  // BELOW_NORMAL: yields CPU to whoever is using the PC. Does not use "background mode" (0x00100000), which puts disk
  // reads at the end of the queue and makes the measurement see fast files as "slow" when another program reads the disk.
  public static bool ModoFundo() { return SetPriorityClass(GetCurrentProcess(), 0x00004000); }
}
'@
}
if ([Diagnostics.Process]::GetCurrentProcess().SessionId -eq 0) { Diz "The watch must run in the user session to know whether the PC is in use; exiting."; exit 1 }
$euProc = [Diagnostics.Process]::GetCurrentProcess()
if (-not $Simulate) { try { [IO.File]::WriteAllText($pidF, ("{0}`t{1}" -f $euProc.Id, $euProc.StartTime.ToUniversalTime().Ticks)) } catch { } }
[void][OcioPC]::ModoFundo()   # CPU below normal: if someone uses the PC, the watch yields

# programs asking to "keep the display on" (video playing, game): can only be read as administrator
function PedidosTela {
  if (-not $admin) { return }
  try {
    $l = @(& "$env:windir\System32\powercfg.exe" /requests 2>$null); if ($LASTEXITCODE -ne 0) { return }
    $sec = -1; $quem = New-Object System.Collections.Generic.List[string]
    foreach ($y in $l) { $x = "$y".Trim(); if ($x -cmatch '^\p{Lu}+:$') { $sec++; continue }
      if ($sec -eq 0 -and $x.StartsWith('[')) { $nome = ($x -replace '^.*\\', ''); if (-not ($IgnoreDisplayRequests | Where-Object { $nome -like $_ })) { $quem.Add($nome) } } }
    return $quem.ToArray()   # without the comma: with @() at the caller, an empty list has Count 0
  } catch { return }
}
function Ocioso {
  $seg = [OcioPC]::SegundosSemUso(); $ns = [OcioPC]::Notificacao()
  $motivo = $null
  if ($seg -lt 0) { $motivo = 'could not read the idle time' }
  elseif ($seg -lt $IdleMin * 60) { $motivo = ("PC in use (last input {0:N0} min ago)" -f ($seg / 60)) }
  elseif ($ns -eq 2 -or $ns -eq 3 -or $ns -eq 4 -or $ns -eq 7) { $motivo = 'game, full screen, presentation or app in the foreground' }
  else {
    $tela = @(PedidosTela)
    if ($tela.Count) { $motivo = ('video or game asking to keep the display on: ' + (($tela | Select-Object -Unique) -join ', ')) }
    else { $w = GravacaoDiscoMBs; if ($w -lt 0) { $motivo = 'could not read the disk activity' } elseif ($w -gt 30) { $motivo = ("disk busy ({0:N0} MB/s being written)" -f $w) } }
  }
  return [pscustomobject]@{ ok = ($null -eq $motivo); motivo = $motivo }
}
$inicioVigia = Get-Date
$sv = @{ verif = [datetime]::MinValue; pct = $null; degradado = $false; dia = (Get-Date).Date; gbHoje = 0.0; arqHoje = 0; pausaAte = [datetime]::MinValue
  fila = @(); i = 0; ultimoMotivo = ''; desdeVerifGB = 0.0; desdeVerifArq = 0; paradosSeguidos = 0; ultimaVerifOk = $inicioVigia; vivoEm = $inicioVigia }
# what must survive a restart: the day, how much was already written today, until when to rest, stops in a row and
# the date of the last check (to warn if the watch goes days without being able to check)
if (Test-Path -LiteralPath $estadoVigia) {
  try {
    foreach ($l in (LeLinhas $estadoVigia)) { $kv = $l.Split('=', 2); if ($kv.Count -ne 2) { continue }
      switch ($kv[0]) { 'dia' { $sv.dia = [datetime]::ParseExact($kv[1], 'yyyy-MM-dd', $inv) } 'gbHoje' { $sv.gbHoje = [double]::Parse($kv[1], $inv) } 'arqHoje' { $sv.arqHoje = [int]$kv[1] }
        'pausaAte' { $sv.pausaAte = [datetime]::ParseExact($kv[1], 'yyyy-MM-dd HH:mm:ss', $inv) } 'paradosSeguidos' { $sv.paradosSeguidos = [int]$kv[1] }
        'ultimaVerifOk' { $sv.ultimaVerifOk = [datetime]::ParseExact($kv[1], 'yyyy-MM-dd HH:mm:ss', $inv) }
        'vivoEm' { $sv.vivoEm = [datetime]::ParseExact($kv[1], 'yyyy-MM-dd HH:mm:ss', $inv) } } }
  } catch { $sv.pausaAte = (Get-Date).AddMinutes(60); Diz "Watch state unreadable; resting 60 min to be safe." }
}
function SalvaEstado {
  try { GravaSeguro $estadoVigia @(('dia=' + $sv.dia.ToString('yyyy-MM-dd')), ('gbHoje=' + $sv.gbHoje.ToString('0.000', $inv)), ('arqHoje=' + $sv.arqHoje),
      ('pausaAte=' + $sv.pausaAte.ToString('yyyy-MM-dd HH:mm:ss', $inv)), ('paradosSeguidos=' + $sv.paradosSeguidos), ('ultimaVerifOk=' + $sv.ultimaVerifOk.ToString('yyyy-MM-dd HH:mm:ss', $inv)), ('vivoEm=' + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss', $inv))) } catch { }
}
function Status($estadoTxt) {
  try {
    $restGB = 0.0; for ($k = $sv.i; $k -lt $sv.fila.Count; $k++) { $restGB += $sv.fila[$k].n / 1GB }
    $txt = New-Object System.Collections.Generic.List[string]
    $txt.Add(("SSD refresh (watch){0} - updated {1:dd/MM/yyyy HH:mm}" -f $(if ($Simulate) { ' SIMULATION' } else { '' }), (Get-Date)))
    if (Test-Path -LiteralPath $paradaF) { $txt.Add('*** SAFETY STOP: see STOP_LOCK.txt and watch_log.txt. Nothing will be refreshed until that file is deleted. ***') }
    if (Test-Path -LiteralPath $atencaoF) { $txt.Add('*** ATTENTION: ' + ((LeLinhas $atencaoF) -join ' ') + ' ***') }
    if (Test-Path -LiteralPath $pendF) { $txt.Add('*** There are cases to review in issues.txt ***') }
    $txt.Add("Current state: $estadoTxt")
    $txt.Add($(if ($sv.verif -gt [datetime]::MinValue) { "Last check: {0:dd/MM HH:mm} - {1:N0}% of the old files slow ({2})" -f $sv.verif, $sv.pct, $(if ($sv.degradado) { 'refreshing' } else { 'no refresh needed' }) } else { 'Last check: not done yet in this session (waiting for the PC to be idle)' }))
    $txt.Add(("Written today: {0:N1} GB{1} ({2} files replaced)" -f $sv.gbHoje, $(if ($DailyLimitGB -gt 0) { " of at most $DailyLimitGB GB" } else { ' (no daily limit)' }), $sv.arqHoje))
    $txt.Add(("Left in the current queue: {0:N1} GB" -f $restGB))
    $rv = Resets $inicioVigia
    $txt.Add(("SSD resets since the watch began ({0:dd/MM HH:mm}): {1}" -f $inicioVigia, $(if ($rv -ge 999) { 'could not read the event log' } else { $rv })))
    if ($script:grandes.Count) { $txt.Add(("Files too large for automatic refresh: {0} (listed in large_files.txt)" -f $script:grandes.Count)) }
    $txt.Add('Detailed history: watch_log.txt and ssd_health.csv')
    GravaSeguro $statusF $txt.ToArray()
  } catch { }
}
function Espera($estadoTxt) {
  if ($estadoTxt -ne $sv.ultimoMotivo) { Diz ("Watch: " + $estadoTxt); $sv.ultimoMotivo = $estadoTxt }
  # went days without being able to check (something always "occupying" the PC): leaves a visible warning
  if (((Get-Date) - $sv.ultimaVerifOk).TotalDays -ge $WarnDays -and -not (Test-Path -LiteralPath $atencaoF)) {
    try { GravaSeguro $atencaoF @(("For {0:N0} days the watch has not been able to check the SSD. Most recent reason: {1}" -f ((Get-Date) - $sv.ultimaVerifOk).TotalDays, $estadoTxt)) } catch { }
  }
  Status $estadoTxt
  Start-Sleep -Seconds $PollSec
}

Diz ("Watch started: works only when the PC has been idle for {0} min, {1}, checks every {2} h." -f $IdleMin, $(if ($DailyLimitGB -gt 0) { "up to $DailyLimitGB GB written per day" } else { 'no daily limit' }), $CheckEveryHours)
$ciclos = 0
while ($true) {
  $ciclos++; if ($MaxCycles -gt 0 -and $ciclos -gt $MaxCycles) { Diz "Watch: test cycle limit reached."; break }
  if (Test-Path -LiteralPath $pararF) { Remove-Item -LiteralPath $pararF -Force -ErrorAction SilentlyContinue; Diz "Watch: stop request received; shutting down."; Status 'stopped on request'; break }
  try {
    $agora = Get-Date
    # PC off or suspended (more than 1 h without the watch running) does not count as "days without being able to check"
    $folga = $agora - $sv.vivoEm
    if ($folga.TotalHours -gt 1) { $sv.ultimaVerifOk = $sv.ultimaVerifOk + $folga; if ($sv.ultimaVerifOk -gt $agora) { $sv.ultimaVerifOk = $agora } }
    $sv.vivoEm = $agora
    if ($agora.Date -ne $sv.dia) { $sv.dia = $agora.Date; $sv.gbHoje = 0.0; $sv.arqHoje = 0; SalvaEstado }
    if (Test-Path -LiteralPath $paradaF) { Espera 'SAFETY STOP (see STOP_LOCK.txt)'; continue }
    if ($agora -lt $sv.pausaAte) { Espera ("resting until {0:dd/MM HH:mm}" -f $sv.pausaAte); continue }
    $o = Ocioso
    if (-not $o.ok) { Espera ("waiting: " + $o.motivo); continue }
    LimpaInterrompido
    if (Test-Path -LiteralPath $paradaF) { continue }

    if (($agora - $sv.verif).TotalHours -ge $CheckEveryHours) {
      Status 'checking the SSD'
      if ($sv.verif -gt [datetime]::MinValue -and $script:ultimaV) { RegistraSaude 'Watch' (Resets $sv.verif) $script:ultimaV $script:ultimaM $sv.desdeVerifGB $sv.desdeVerifArq 'summary since the previous check' }
      CarregaHistorico
      $script:ultimaV = Varre; TrataBaksOrfaos $script:ultimaV.baks; $script:ultimaM = Mede $script:ultimaV
      $sv.verif = Get-Date; $sv.ultimaVerifOk = $sv.verif; $sv.pct = $script:ultimaM.pct; $sv.degradado = $script:ultimaM.degradado; $sv.desdeVerifGB = 0.0; $sv.desdeVerifArq = 0
      Remove-Item -LiteralPath $atencaoF -Force -ErrorAction SilentlyContinue
      if ($sv.degradado) { $sv.fila = @($script:ultimaV.velhos | Sort-Object ef); $sv.i = 0; Diz ("Watch: degradation detected ({0:N1}%); queue of {1} files." -f $sv.pct, $sv.fila.Count) }
      else { $sv.fila = @(); $sv.i = 0; Diz ("Watch: no relevant degradation ({0:N1}%); next check in {1} h." -f $sv.pct, $CheckEveryHours) }
      RegistraSaude 'Watch-check' (Resets $inicioVigia) $script:ultimaV $script:ultimaM 0 0 $(if ($sv.degradado) { 'will refresh' } else { 'nothing to refresh' })
      SalvaEstado
      continue   # the check takes a few minutes: confirm again that the PC is still idle before writing
    }
    if (-not $sv.degradado -or $sv.i -ge $sv.fila.Count) { Espera ("nothing to refresh until the next check ({0:dd/MM HH:mm})" -f $sv.verif.AddHours($CheckEveryHours)); continue }
    if ($DailyLimitGB -gt 0 -and $sv.gbHoje -ge $DailyLimitGB) { Espera ("daily limit reached ({0:N1} GB written); continuing tomorrow" -f $sv.gbHoje); continue }
    if ((Resets $agora.AddHours(-6)) -gt 0) { Espera 'the SSD had a reset in the last 6 h (or the event log could not be read); waiting without writing'; continue }
    if ((EspacoLivreGB) -lt ($FreeMarginGB + $MaxFileGB)) { Espera ("low free space on C: ({0:N0} GB); waiting for space to be freed" -f (EspacoLivreGB)); continue }

    $iAntes = $sv.i
    $i = $sv.i; $lote = MontaLote $sv.fila ([ref]$i); $sv.i = $i
    if ($lote.Count -eq 0) { continue }
    Status ("refreshing a burst of {0} files" -f $lote.Count)
    $iniRaj = Get-Date
    $r = Rajada $lote -StopIfUsed
    $sv.gbHoje += $r.gravGB; $sv.arqHoje += $r.ok; $sv.desdeVerifGB += $r.gb; $sv.desdeVerifArq += $r.ok
    Diz ("Watch: burst replaced {0} of {1} files, {2:N2} GB (written {3:N2} GB). Today: {4:N1} GB.{5}" -f $r.ok, $lote.Count, $r.gb, $r.gravGB, $sv.gbHoje, $(if ($r.motivo -and $r.motivo -ne 'queue finished') { ' End reason: ' + $r.motivo } else { '' }))
    # the user came back or the protection stopped without an error: the rest of the batch goes back to the queue (what was already replaced is skipped thanks to the history)
    if ($r.motivo -eq 'the PC is in use again' -or ($r.parado -and -not $r.erro)) { $sv.i = $iAntes }
    if (-not $Simulate -and (Resets $iniRaj) -gt 0) { Parada 'SSD reset during a burst' }
    elseif ($r.erro) { Parada $r.motivo }
    elseif ($r.motivo -like 'STOPPED*') {
      $sv.paradosSeguidos++
      if ($sv.paradosSeguidos -ge 3) { $sv.paradosSeguidos = 0; Parada ("the protection stopped 3 bursts in a row; last one: " + $r.motivo) }
      else { $sv.pausaAte = (Get-Date).AddMinutes(30); Diz ("Watch: the protection stopped the burst ({0}); pausing for 30 min." -f $r.motivo) }
    }
    else {
      if ($r.ok -gt 0) { $sv.paradosSeguidos = 0 }
      if (-not $Simulate) { $desc = DescansoPara $r.gravGB $r.ok ((Get-Date) - $iniRaj).TotalMinutes; if ($desc -gt 0) { $sv.pausaAte = (Get-Date).AddSeconds($desc) } }
    }
    SalvaEstado
  } catch {
    Diz ("Watch: unexpected error ({0}); trying again in {1} s." -f $_.Exception.Message, $PollSec)
    Start-Sleep -Seconds $PollSec
  }
}

} finally {
  if ($Mode -eq 'Watch' -and -not $Simulate) { try { if ([IO.File]::Exists($pidF) -and ([IO.File]::ReadAllText($pidF) -split "`t")[0] -eq "$PID") { [IO.File]::Delete($pidF) } } catch { } }
  if ($tem) { try { $lock.ReleaseMutex() } catch { } }
  if ($lock) { $lock.Dispose() }
}
