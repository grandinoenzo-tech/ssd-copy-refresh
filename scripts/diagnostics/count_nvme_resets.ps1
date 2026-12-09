# Counts per day the NVMe resets (stornvme 129) and the I/Os taking over 30 s (NTFS 147) in the last N days (-Days = N)
param([int]$Days = 14)
$start = (Get-Date).AddDays(-$Days)
"=== stornvme 129 (SSD reset) per day ==="
Get-WinEvent -FilterHashtable @{LogName='System'; ProviderName='stornvme'; Id=129; StartTime=$start} -ErrorAction SilentlyContinue | Group-Object { $_.TimeCreated.ToString('yyyy-MM-dd') } | Sort-Object Name | ForEach-Object { "{0}  {1,4}" -f $_.Name, $_.Count }
"=== NTFS 147 (I/O taking over 30 s) per day ==="
Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-Ntfs/Operational'; Id=147; StartTime=$start} -ErrorAction SilentlyContinue | Group-Object { $_.TimeCreated.ToString('yyyy-MM-dd') } | Sort-Object Name | ForEach-Object { "{0}  {1,4}" -f $_.Name, $_.Count }
