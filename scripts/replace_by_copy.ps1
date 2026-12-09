# replace_by_copy.ps1 - English edition of substituir_por_copia.ps1.
# Refreshes old files by writing them to a NEW location on the SSD: copies each one to "<name>.~refresh.tmp" in the
# same folder, checks the SHA-256 of the copy read straight from the disk (no cache) against the original, and only
# then swaps the original for the copy with Windows ReplaceFile, keeping the original as "<name>.~refresh.bak"
# (this keeps the name, permissions, attributes and alternate data streams). Timestamps are restored.
# Safety:
#  - nothing is swapped without a flush that guarantees the group's copies are written for good, nor if the SSD
#    had a reset during the group (the copies are discarded and the originals stay);
#  - the original is locked against writes during the check and the swap; if it changed after the copy
#    (size, file ID, NTFS change time, modification time), it is not swapped;
#  - after the swap, checks that the .bak really is the original that was copied; if another program saved the
#    file in the meantime, the swap is undone;
#  - if the swap fails halfway, the original (.bak) or the verified copy goes back in place and the run stops;
#  - a copy that differs from the original, a failed flush or an SSD reset write the -Lock file and stop everything;
#  - with -Leftovers, the .bak is NOT deleted right away: it is recorded so that the watch (ssd_refresh.ps1) deletes
#    it on its next cycle, after Windows has written everything (alternate data streams included). Without
#    -Leftovers, it is deleted at once.
# Pace: swaps in groups of 128 MB; pauses when the SSD gets slow and STOPS at the first block > -AbortMs.
# Requires free space of at least the file size + -FreeMarginGB (below the margin, it stops).
# Skips: read-only, system, compressed, sparse, encrypted, links/junctions, offline, files with more than one
# hard link, files with extended attributes (EA) and files in use. Resumes from the -Journal.
# The last output line before the "End" line is "RESULT;<replaced>;<bytes replaced>;<bytes written>;<reason>".
param(
  [string[]]$Folders = @(),
  [string[]]$Files = @(),
  [datetime]$Before = '2026-09-01',
  [double]$LimitGB = 1,
  [int]$MinKB = 64,
  [int]$SlowMs = 1500,
  [int]$PauseSec = 45,
  [int]$AbortMs = 10000,
  [int]$MaxResets = 1,
  [int]$FileLimit = 0,
  [double]$RestEveryGB = 999,
  [double]$FreeMarginGB = 30,
  [string]$Journal = '',
  [string]$Leftovers = '',
  [string]$Issues = '',
  [string]$Lock = '',
  [switch]$StopIfUsed,
  [int]$UseSec = 60,
  [string]$Log = ''
)
$ErrorActionPreference = 'Stop'
$inv = [Globalization.CultureInfo]::InvariantCulture
if (-not ('NatLinks3' -as [type])) {
Add-Type -TypeDefinition @'
using System; using System.IO; using System.Runtime.InteropServices; using Microsoft.Win32.SafeHandles;
public static class NatLinks3 {
  [StructLayout(LayoutKind.Sequential, Pack=4)] struct BHFI { public uint attr; public long c; public long a; public long w; public uint vol; public uint szHi; public uint szLo; public uint links; public uint idxHi; public uint idxLo; }
  [StructLayout(LayoutKind.Sequential)] struct FBI { public long c; public long a; public long w; public long ch; public uint attr; }
  [StructLayout(LayoutKind.Sequential)] struct IOSB { public IntPtr s; public IntPtr i; }
  [DllImport("kernel32.dll", SetLastError=true)] static extern bool GetFileInformationByHandle(SafeFileHandle h, out BHFI i);
  [DllImport("kernel32.dll", SetLastError=true)] static extern bool GetFileInformationByHandleEx(SafeFileHandle h, int cls, out FBI i, uint size);
  [DllImport("ntdll.dll")] static extern int NtQueryInformationFile(SafeFileHandle h, out IOSB io, out uint info, uint len, int cls);
  [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr tmpl);
  public static uint Count(string path) { using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete)) { BHFI i; if (!GetFileInformationByHandle(fs.SafeFileHandle, out i)) return 99; return i.links; } }
  public static ulong Id(SafeFileHandle h) { BHFI i; if (!GetFileInformationByHandle(h, out i)) throw new System.ComponentModel.Win32Exception(); return ((ulong)i.idxHi << 32) | i.idxLo; }
  public static ulong IdDe(string path) { using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete)) { return Id(fs.SafeFileHandle); } }
  // NTFS "ChangeTime": changes on any write, even if the program puts the old modification time back
  public static long Change(SafeFileHandle h) { FBI i; if (!GetFileInformationByHandleEx(h, 0, out i, (uint)Marshal.SizeOf(typeof(FBI)))) throw new System.ComponentModel.Win32Exception(); return i.ch; }
  // size of the extended attributes (EA); -1 if it cannot be determined (treated as "has EA": no swap)
  public static long EaSize(SafeFileHandle h) { IOSB io; uint sz; int st = NtQueryInformationFile(h, out io, out sz, 4, 7); return st == 0 ? (long)sz : -1; }
  // ReplaceFile has to rename the original: if another program opened it without allowing that, copying is pointless
  public static bool PodeTrocar(string path) {
    // DELETE | FILE_READ_ATTRIBUTES | GENERIC_WRITE: the same access that the swap and the timestamp restore will need
    using (SafeFileHandle h = CreateFileW(path, 0x00010000 | 0x0080 | 0x40000000, 0x7, IntPtr.Zero, 3, 0, IntPtr.Zero)) { return !h.IsInvalid; }
  }
}
'@
}
$SUF = '.~refresh.tmp'; $BAK = '.~refresh.bak'
function Diz($m) { $l = "{0:HH:mm:ss} {1}" -f (Get-Date), $m; $l; if ($Log) { try { Add-Content -LiteralPath $Log -Value $l -Encoding UTF8 } catch { } } }
# SSD resets (stornvme event 129); if the event log cannot be read, returns a high number (when in doubt, stop)
function Resets($desde) {
  try { return @(Get-WinEvent -FilterHashtable @{LogName='System'; ProviderName='stornvme'; Id=129; StartTime=$desde} -ErrorAction Stop).Count }
  catch { if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { return 0 }; return 999 }
}
function NossoNome($nome) { return ($nome.EndsWith($SUF) -or $nome.EndsWith($BAK) -or $nome -match '~RF[0-9a-f]+\.TMP$') }
function Anota($arq, $linha) { if ($arq) { try { [IO.File]::AppendAllText($arq, $linha + "`r`n") } catch { } } }
function Fim($ok, $feitoB, $gravB, $mot, $pul, $paus, $seg, $ini) {
  'RESULT;{0};{1};{2};{3}' -f $ok, $feitoB, $gravB, $mot
  Diz ([string]::Format($inv, "End ({0}). Rewritten: {1} files, {2:0.00} GB in {3:0} s ({4:0} MB/s). Total written: {5:0.00} GB. Skipped (in use, protected or special): {6}. Pauses for slowness: {7}. Resets: {8}.", $mot, $ok, ($feitoB / 1GB), $seg, (($feitoB / 1MB) / [Math]::Max(1, $seg)), ($gravB / 1GB), $pul, $paus, (Resets $ini)))
}
$inicio = Get-Date
if ($Lock -and (Test-Path -LiteralPath $Lock)) { Fim 0 0 0 "BLOCKED: lock file exists: $Lock" 0 0 0 $inicio; exit 0 }

$feitos = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
if ($Journal -and (Test-Path -LiteralPath $Journal)) { foreach ($l in [IO.File]::ReadAllLines($Journal)) { [void]$feitos.Add($l) } }
$skipAttr = [IO.FileAttributes]::ReadOnly -bor [IO.FileAttributes]::Compressed -bor [IO.FileAttributes]::SparseFile -bor [IO.FileAttributes]::Encrypted -bor [IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Offline -bor [IO.FileAttributes]::System
$lista = New-Object System.Collections.Generic.List[string]; $filaBytes = 0L
$vistas = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
$st = New-Object System.Collections.Generic.Stack[string]
foreach ($a in $Files) { try { $f = New-Object IO.FileInfo($a); if ($f.Exists -and -not ($f.Attributes -band $skipAttr) -and -not (NossoNome $f.Name) -and -not $feitos.Contains($f.FullName)) { $lista.Add($f.FullName); $filaBytes += $f.Length } } catch { } }
foreach ($p in $Folders) { $st.Push($p) }
while ($st.Count) {
  $d = $st.Pop()
  try {
    $di = New-Object IO.DirectoryInfo($d)
    if (-not $vistas.Add($di.FullName.TrimEnd('\'))) { continue }
    foreach ($s in $di.GetDirectories()) { if (-not ($s.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $st.Push($s.FullName) } }
    foreach ($f in $di.GetFiles()) {
      if ($f.Name.EndsWith($BAK)) {
        # .bak with no file in its place and the copy next to it: a swap interrupted halfway; the original goes back
        $base = $f.FullName.Substring(0, $f.FullName.Length - $BAK.Length)
        if (-not [IO.File]::Exists($base) -and -not [IO.Directory]::Exists($base)) {
          if ([IO.File]::Exists($base + $SUF)) {
            try { [IO.File]::Move($f.FullName, $base); try { [IO.File]::Delete($base + $SUF) } catch { }; Diz ("ATTENTION: interrupted swap undone, original returned to " + $base); Anota $Issues ("{0:yyyy-MM-dd HH:mm} interrupted swap undone: {1}" -f (Get-Date), $base) }
            catch { Diz ("ATTENTION: the original of {0} is at {1}" -f $base, $f.FullName); Anota $Issues ("{0:yyyy-MM-dd HH:mm} original at {1} (should be at {2})" -f (Get-Date), $f.FullName, $base) }
          } else { Diz ("ATTENTION: {0} exists without the file {1}; left untouched" -f $f.FullName, $base); Anota $Issues ("{0:yyyy-MM-dd HH:mm} {1} exists without the file {2}; check it" -f (Get-Date), $f.FullName, $base) }
        }
        continue
      }
      if ($f.Name.EndsWith($SUF)) {
        # temporary copy from an interrupted run: delete it only if the real file is in place and no swap is half-done
        $base = $f.FullName.Substring(0, $f.FullName.Length - $SUF.Length)
        if ([IO.File]::Exists($base) -and -not [IO.File]::Exists($base + $BAK)) { try { $f.Delete() } catch { } }
        continue
      }
      if (NossoNome $f.Name) { continue }
      if ($f.CreationTime -lt $Before -and $f.LastWriteTime -lt $Before -and $f.Length -ge ($MinKB * 1KB) -and -not ($f.Attributes -band $skipAttr) -and -not $feitos.Contains($f.FullName)) { $lista.Add($f.FullName); $filaBytes += $f.Length }
    }
  } catch { }
}
Diz ("Start: {0} files in the queue, {2:N1} GB ({1} already done in earlier runs)." -f $lista.Count, $feitos.Count, ($filaBytes/1GB))
$NB = [IO.FileOptions]0x20000000
$buf = New-Object byte[] (8MB); $buf2 = New-Object byte[] (8MB)
function HashSemCache($path) {
  $h = [System.Security.Cryptography.SHA256]::Create()
  $s = New-Object IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite, 4096, $NB)
  try { while (($n = $s.Read($buf2, 0, $buf2.Length)) -gt 0) { [void]$h.TransformBlock($buf2, 0, $n, $null, 0) } } finally { $s.Close() }
  [void]$h.TransformFinalBlock($buf2, 0, 0); return [BitConverter]::ToString($h.Hash)
}
$feito = 0L; $gravado = 0L; $ok = 0; $pulados = 0; $semEspaco = 0; $pausas = 0; $budget = [int64]($LimitGB * 1GB)
$proxCheque = 256MB; $resets = 0; $motivo = 'queue finished'; $abortar = $false
$pend = New-Object System.Collections.Generic.List[object]; $pendBytes = 0L
$swT = [Diagnostics.Stopwatch]::StartNew()
$ocioTipo = 'OcioPC' -as [type]

function Descarta {
  foreach ($e in $script:pend) { try { if ([IO.File]::Exists($e.t) -and [IO.File]::Exists($e.p)) { [IO.File]::Delete($e.t) } } catch { } }
  $script:pend.Clear(); $script:pendBytes = 0L
}
function Para($m, [switch]$Travar) {
  $script:abortar = $true; $script:motivo = $m
  if ($Travar -and $Lock) { try { [IO.File]::WriteAllText($Lock, ("{0:yyyy-MM-dd HH:mm:ss} {1}`r`nAutomatic refresh is stopped until someone checks. See watch_log.txt. To release it, delete this file.`r`n" -f (Get-Date), $m)) } catch { } }
}
# the swap failed: make sure the user's file is in place before deleting anything
function Recupera($e, $bakE, $trocando, $msg) {
  if ([IO.File]::Exists($e.p)) {
    if (-not $trocando -or (New-Object IO.FileInfo($e.p)).Length -eq $e.len) { try { if ([IO.File]::Exists($e.t)) { [IO.File]::Delete($e.t) } } catch { } }
    # harmless failure (e.g. "Unable to remove the file to be replaced": another program held the file at that moment):
    # the original is still in place, it is the same file as before, and there is no .bak. Just skip it, without stopping the watch.
    if ($trocando -and -not [IO.File]::Exists($bakE)) {
      $mesmo = $false; try { $mesmo = ([NatLinks3]::IdDe($e.p) -eq $e.id -and (New-Object IO.FileInfo($e.p)).Length -eq $e.len) } catch { }
      if ($mesmo -and -not [IO.File]::Exists($e.t)) { Diz ("   skipped: another program held the file during the swap; original intact: {0} ({1})" -f $e.p, $msg); return }
    }
    if ($trocando) { Diz ("   ATTENTION: swap failed with the file in place ({0}): {1}" -f $msg, $e.p); Anota $Issues ("{0:yyyy-MM-dd HH:mm} swap failed, file in place, check for leftovers: {1}" -f (Get-Date), $e.p); Para ("ERROR: swap failed on " + $e.p) -Travar }
    return
  }
  if ([IO.File]::Exists($bakE)) {
    try { [IO.File]::Move($bakE, $e.p); try { if ([IO.File]::Exists($e.t)) { [IO.File]::Delete($e.t) } } catch { }
      Diz ("   ATTENTION: swap failed ({0}); original restored: {1}" -f $msg, $e.p) }
    catch { Diz ("   ATTENTION: swap failed and I could not restore {0}; the original is at {1}" -f $e.p, $bakE); Anota $Issues ("{0:yyyy-MM-dd HH:mm} original at {1} (should be at {2})" -f (Get-Date), $bakE, $e.p) }
  } elseif ($trocando -and [IO.File]::Exists($e.t)) {
    try { [IO.File]::Move($e.t, $e.p); try { [IO.File]::SetCreationTimeUtc($e.p, $e.ct); [IO.File]::SetLastWriteTimeUtc($e.p, $e.wt) } catch { }
      Diz ("   ATTENTION: swap failed ({0}); verified copy put in place: {1}" -f $msg, $e.p) }
    catch { Diz ("   ATTENTION: swap failed and the verified copy is at {0}" -f $e.t); Anota $Issues ("{0:yyyy-MM-dd HH:mm} verified copy at {1} (should be at {2})" -f (Get-Date), $e.t, $e.p) }
  } elseif (-not $trocando) {
    try { if ([IO.File]::Exists($e.t)) { [IO.File]::Delete($e.t) } } catch { }   # the user deleted/moved the file before the swap
    return
  } else { Diz ("   ATTENTION: {0} is not in place after the swap ({1})" -f $e.p, $msg); Anota $Issues ("{0:yyyy-MM-dd HH:mm} vanished during the swap: {1}" -f (Get-Date), $e.p) }
  Para ("ERROR: swap failed on " + $e.p) -Travar
}
function Efetiva {
  if ($script:pend.Count -eq 0) { return }
  # one forced flush on the last file of the group: tells the SSD to write everything in its cache before the swaps.
  # Without that guarantee nothing is swapped: the copies are discarded and the originals stay as they are.
  $t = [Diagnostics.Stopwatch]::StartNew(); $erroFlush = $null
  try { $fl = New-Object IO.FileStream($script:pend[$script:pend.Count - 1].t, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)); try { $fl.Flush($true) } finally { $fl.Close() } } catch { $erroFlush = $_.Exception.Message }
  $t.Stop()
  if ($erroFlush) { Descarta; Para ("ERROR: group flush failed: " + $erroFlush) -Travar; return }
  if ($t.Elapsed.TotalMilliseconds -gt $AbortMs) { Descarta; Para ("STOPPED: group flush took {0:N0} ms" -f $t.Elapsed.TotalMilliseconds); return }
  # SSD reset while the group was being written: the check may have read the controller's cache; swap nothing
  $r = Resets $script:inicio
  if ($r -gt $script:resets) { $script:resets = $r; Descarta; Para "ERROR: SSD reset during the group; copies discarded, originals kept" -Travar; return }
  foreach ($e in $script:pend.ToArray()) {
    if ($script:abortar -and $script:motivo -like 'ERROR*') { try { if ([IO.File]::Exists($e.t) -and [IO.File]::Exists($e.p)) { [IO.File]::Delete($e.t) } } catch { }; continue }
    $bakE = $e.p + $BAK; $trocando = $false
    try {
      if ([IO.File]::Exists($bakE)) { throw "$bakE already exists from an earlier swap" }
      # lock the original against writes by other programs until the swap ends, and check that it is the same file that was copied
      $guard = New-Object IO.FileStream($e.p, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::Read -bor [IO.FileShare]::Delete))
      try {
        if ($guard.Length -ne $e.len -or [NatLinks3]::Id($guard.SafeFileHandle) -ne $e.id -or [NatLinks3]::Change($guard.SafeFileHandle) -ne $e.chg -or
            [NatLinks3]::EaSize($guard.SafeFileHandle) -ne 0 -or [IO.File]::GetLastWriteTimeUtc($e.p) -ne $e.wt) { throw "original changed during the refresh; copy discarded" }
        $trocando = $true
        [IO.File]::Replace($e.t, $e.p, $bakE)
        $trocando = $false
      } finally { $guard.Close() }
      # the .bak must be the file that was copied; if another program saved over it in the meantime, the .bak is the NEW version
      $idBak = [uint64]0; try { $idBak = [NatLinks3]::IdDe($bakE) } catch { }
      if ($idBak -ne $e.id) {
        $desfez = $false
        try { [IO.File]::Move($e.p, $e.t); [IO.File]::Move($bakE, $e.p); $desfez = $true; try { [IO.File]::Delete($e.t) } catch { } } catch { }
        if ($desfez) { Diz ("   ATTENTION: another program saved {0} during the swap; its version was kept" -f $e.p) }
        else { Diz ("   ATTENTION: another program saved {0} during the swap and I could not undo the swap; its version is at {1}" -f $e.p, $bakE); Anota $Issues ("{0:yyyy-MM-dd HH:mm} new version of {1} is at {2}; do NOT delete it" -f (Get-Date), $e.p, $bakE) }
        Para ("ERROR: file saved by another program during the swap: " + $e.p) -Travar
        continue
      }
      # restore the timestamps one by one and check them; if that failed, the .bak (with the original timestamp) stays for the watch to hand back
      $erroData = $null
      try { [IO.File]::SetCreationTimeUtc($e.p, $e.ct) } catch { $erroData = $_.Exception.Message }
      try { [IO.File]::SetLastWriteTimeUtc($e.p, $e.wt) } catch { $erroData = $_.Exception.Message }
      try { [IO.File]::SetLastAccessTimeUtc($e.p, $e.at) } catch { }
      $dataOk = $false; try { $dataOk = ([IO.File]::GetLastWriteTimeUtc($e.p) -eq $e.wt -and [IO.File]::GetCreationTimeUtc($e.p) -eq $e.ct) } catch { }
      if (-not $dataOk) { Diz ("   ATTENTION: could not restore the timestamp of {0} ({1}); the original timestamp is kept in {2}" -f $e.p, $erroData, $bakE) }
      if ($Leftovers) { if ($dataOk) { Anota $Leftovers ("{0}`t{1}" -f $bakE, $e.wt.Ticks) } else { Anota $Leftovers $bakE } }   # finished on the watch's next cycle
      elseif ($dataOk) { try { [IO.File]::SetAttributes($bakE, [IO.FileAttributes]::Normal); [IO.File]::Delete($bakE) } catch { } }
      else { Anota $Issues ("{0:yyyy-MM-dd HH:mm} timestamp of {1} not restored; original kept at {2}" -f (Get-Date), $e.p, $bakE) }
      $script:feito += $e.len; $script:ok++
      Anota $Journal $e.p
    } catch {
      $script:pulados++
      $msg = $_.Exception.Message; if ($_.Exception.InnerException) { $msg = $_.Exception.InnerException.Message }
      try { Recupera $e $bakE $trocando $msg } catch { Diz ("   ATTENTION: error while recovering {0}: {1}" -f $e.p, $_.Exception.Message); Para ("ERROR: recovery failed on " + $e.p) -Travar }
    }
  }
  $script:pend.Clear(); $script:pendBytes = 0L
  if ($t.Elapsed.TotalMilliseconds -gt $SlowMs -and -not $script:abortar) { $script:pausas++; Diz ("   SSD slow ({0:N0} ms in the group flush): pausing {1} s" -f $t.Elapsed.TotalMilliseconds, $PauseSec); Start-Sleep -Seconds $PauseSec }
}

foreach ($path in $lista) {
  if ($abortar) { break }
  if ($Lock -and (Test-Path -LiteralPath $Lock)) { $motivo = "BLOCKED: lock file exists: $Lock"; break }
  if (($feito + $pendBytes) -ge $budget) { $motivo = "limit of $LimitGB GB reached"; break }
  if ($FileLimit -gt 0 -and ($ok + $pend.Count) -ge $FileLimit) { $motivo = "limit of $FileLimit files reached"; break }
  if ($StopIfUsed -and $ocioTipo) { $sem = $ocioTipo::SegundosSemUso(); if ($sem -ge 0 -and $sem -lt $UseSec) { $motivo = 'the PC is in use again'; break } }
  if ($gravado -ge $proxCheque) {
    $proxCheque = $gravado + 256MB
    $r = Resets $inicio
    if ($r -gt $resets) { $resets = $r; Descarta; Para "ERROR: SSD reset during the run (pending group discarded)" -Travar; break }
    Diz ("Progress: {0} files, {1:N1} GB, {2:N0} MB/s average, {3} pauses, {4} skipped." -f $ok, ($feito/1GB), (($feito/1MB)/[Math]::Max(1,$swT.Elapsed.TotalSeconds)), $pausas, $pulados)
  }
  $tmp = $path + $SUF; $erroHash = $false; $criou = $false; $efetivar = $false
  try {
    $fi = New-Object IO.FileInfo($path)
    if (-not $fi.Exists -or ($fi.Attributes -band $skipAttr) -or (NossoNome $fi.Name)) { $pulados++; continue }
    if ([IO.File]::Exists($path + $BAK)) { $pulados++; continue }   # an earlier swap is still being finalized by the watch
    if ([NatLinks3]::Count($path) -ne 1) { $pulados++; continue }
    if (-not [NatLinks3]::PodeTrocar($path)) { $pulados++; continue }
    $drv = New-Object IO.DriveInfo([IO.Path]::GetPathRoot($path)); $livre = $drv.AvailableFreeSpace; $margem = [int64]($FreeMarginGB * 1GB)
    if ($livre -lt $margem) { Para ([string]::Format($inv, 'STOPPED: low free space ({0:0.0} GB free, minimum {1} GB)', ($livre / 1GB), $FreeMarginGB)); break }
    if ($livre -lt ($fi.Length + $margem)) { $pulados++; $semEspaco++; if ($semEspaco -le 3) { Diz ("   skipped for lack of space: {0} ({1:N1} GB; {2:N1} GB free)" -f $path, ($fi.Length/1GB), ($livre/1GB)) }; continue }
    $sh = [System.Security.Cryptography.SHA256]::Create()
    # opened denying writes to others: what gets copied is exactly what is in the file right now
    $src = New-Object IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read, 1MB)
    try {
      if ([NatLinks3]::EaSize($src.SafeFileHandle) -ne 0) { $pulados++; continue }   # extended attributes (e.g. WSL) do not survive the swap
      $fi.Refresh(); $ct = $fi.CreationTimeUtc; $wt = $fi.LastWriteTimeUtc; $at = $fi.LastAccessTimeUtc; $len = $src.Length
      $id = [NatLinks3]::Id($src.SafeFileHandle); $chg = [NatLinks3]::Change($src.SafeFileHandle)
      $dst = New-Object IO.FileStream($tmp, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None, 1MB)
      $criou = $true
      try {
        while (($n = $src.Read($buf, 0, $buf.Length)) -gt 0) {
          [void]$sh.TransformBlock($buf, 0, $n, $null, 0)
          $t = [Diagnostics.Stopwatch]::StartNew(); $dst.Write($buf, 0, $n); $t.Stop(); $gravado += $n
          if ($t.Elapsed.TotalMilliseconds -gt $AbortMs) { Para ("STOPPED: block took {0:N0} ms" -f $t.Elapsed.TotalMilliseconds); break }
          if ($t.Elapsed.TotalMilliseconds -gt $SlowMs) { $pausas++; Diz ("   SSD slow ({0:N0} ms on one block): pausing {1} s" -f $t.Elapsed.TotalMilliseconds, $PauseSec); Start-Sleep -Seconds $PauseSec }
        }
      } finally { $dst.Close() }
    } finally { $src.Close() }
    if ($abortar) { [IO.File]::Delete($tmp); break }
    [void]$sh.TransformFinalBlock($buf, 0, 0); $h1 = [BitConverter]::ToString($sh.Hash)
    $t = [Diagnostics.Stopwatch]::StartNew(); $h2 = HashSemCache $tmp; $t.Stop()
    if ((New-Object IO.FileInfo($tmp)).Length -ne $len -or $h1 -ne $h2) { [IO.File]::Delete($tmp); $erroHash = $true }
    else {
      $pend.Add([pscustomobject]@{ p = $path; t = $tmp; ct = $ct; wt = $wt; at = $at; len = $len; id = $id; chg = $chg }); $pendBytes += $len
      if ($t.Elapsed.TotalMilliseconds -gt $AbortMs -and $len -lt 256MB) { Para ("STOPPED: verification took {0:N0} ms" -f $t.Elapsed.TotalMilliseconds) }
      if ($pendBytes -ge 128MB -or $abortar) { $efetivar = $true }
      $criou = $false   # the copy now belongs to the pending group; only Efetiva/Descarta touch it
    }
  } catch {
    $pulados++; if ($pulados -le 3) { Diz ("   skipped: {0} -> {1}" -f $path, $_.Exception.Message) }
    # only delete the copy that this run created, and only with the original in place
    if ($criou) { try { if ([IO.File]::Exists($tmp) -and [IO.File]::Exists($path)) { [IO.File]::Delete($tmp) } } catch { } }
  }
  if ($erroHash) {
    # the SSD (or the memory) returned bytes different from what was written: trust no further swap
    Descarta
    Para ("ERROR: copy differs from the original (original kept): $path") -Travar
    break
  }
  if ($efetivar) {
    try { Efetiva } catch { Diz ("   ATTENTION: unexpected error in the swaps: " + $_.Exception.Message); Descarta; Para ("ERROR: unexpected error in the swaps: " + $_.Exception.Message) -Travar }
  }
}
if ($abortar -and $motivo -like 'ERROR*') { Descarta }
$guardaMotivo = $motivo
if (-not ($abortar -and $motivo -like 'ERROR*')) {
  $antes = $abortar; $abortar = $false
  try { Efetiva } catch { Diz ("   ATTENTION: unexpected error in the swaps: " + $_.Exception.Message); Descarta; Para ("ERROR: unexpected error in the swaps: " + $_.Exception.Message) -Travar }
  if ($abortar) { $guardaMotivo = $motivo }; $abortar = $abortar -or $antes
}
if ($semEspaco -gt 3) { Diz ("   ... and {0} more files skipped for lack of space" -f ($semEspaco - 3)) }
Fim $ok $feito $gravado $guardaMotivo $pulados $pausas $swT.Elapsed.TotalSeconds $inicio
