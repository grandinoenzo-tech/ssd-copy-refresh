# clean_leftovers.ps1 - English edition of limpar_sobras.ps1.
# Lists (default) or deletes (-Delete) the "name~RFxxxx.TMP" leftovers that are left behind when files that were in
# use get swapped. A file only counts as a leftover if its name ends in one or more "~RFxxxx.TMP" AND its base file
# (the name without those suffixes) exists in the same folder; any other file is ignored.
# Run it in a PowerShell window OPENED AS ADMINISTRATOR, preferably right after restarting the PC (leftovers that
# are still in use are skipped and left for next time).
# Usage:  powershell -ExecutionPolicy Bypass -File "...\clean_leftovers.ps1"            (list only)
#         powershell -ExecutionPolicy Bypass -File "...\clean_leftovers.ps1" -Delete    (delete)
param([switch]$Delete, [string[]]$Roots = @($env:USERPROFILE, 'C:\Program Files', 'C:\Program Files (x86)', 'C:\ProgramData'))
$achados = 0; $bytes = 0L; $apagados = 0; $presos = 0; $semBase = 0
foreach ($root in $Roots) {
  $vis = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  $st = New-Object System.Collections.Generic.Stack[string]; $st.Push($root)
  while ($st.Count) {
    $d = $st.Pop()
    try {
      $di = New-Object IO.DirectoryInfo($d)
      if (-not $vis.Add($di.FullName.TrimEnd('\'))) { continue }
      foreach ($s in $di.GetDirectories()) { if (-not ($s.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $st.Push($s.FullName) } }
      foreach ($f in $di.GetFiles()) {
        if ($f.Name -notmatch '(~RF[0-9a-f]+\.TMP)+$') { continue }
        $base = Join-Path $f.DirectoryName ($f.Name -replace '(~RF[0-9a-f]+\.TMP)+$', '')
        if (-not (Test-Path -LiteralPath $base -PathType Leaf)) { $semBase++; continue }
        $achados++; $bytes += $f.Length
        if ($Delete) { try { $f.Attributes = 'Normal'; $f.Delete(); $apagados++ } catch { $presos++ } }
      }
    } catch { }
  }
}
"Leftovers found: {0} files, {1:N2} GB. Ignored because they have no base file next to them: {2}." -f $achados, ($bytes / 1GB), $semBase
if ($Delete) { "Deleted: $apagados. Still in use or no permission (try again after restarting): $presos." } else { 'Nothing was deleted. To delete them, run this again with -Delete.' }
