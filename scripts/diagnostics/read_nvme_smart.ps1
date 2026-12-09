$src = @'
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
public static class NvmeQ {
  [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)]
  static extern SafeFileHandle CreateFile(string lpFileName, uint dwDesiredAccess, uint dwShareMode, IntPtr lpSecurityAttributes, uint dwCreationDisposition, uint dwFlagsAndAttributes, IntPtr hTemplateFile);
  [DllImport("kernel32.dll", SetLastError=true)]
  static extern bool DeviceIoControl(SafeFileHandle hDevice, uint dwIoControlCode, byte[] lpInBuffer, uint nInBufferSize, byte[] lpOutBuffer, uint nOutBufferSize, out uint lpBytesReturned, IntPtr lpOverlapped);
  const uint IOCTL_STORAGE_QUERY_PROPERTY = 0x002D1400;
  public static uint LastFixed = 0;
  public static byte[] Query(string dev, int propertyId, int protocolType, int dataType, int reqValue, int subValue, int dataLen, int hdrSize, uint access) {
    using (var h = CreateFile(dev, access, 3, IntPtr.Zero, 3, 0, IntPtr.Zero)) {
      if (h.IsInvalid) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(), "CreateFile");
      int bufLen = 8 + hdrSize + dataLen;
      byte[] buf = new byte[bufLen];
      BitConverter.GetBytes(propertyId).CopyTo(buf, 0);
      BitConverter.GetBytes(0).CopyTo(buf, 4);
      int o = 8;
      BitConverter.GetBytes(protocolType).CopyTo(buf, o+0);
      BitConverter.GetBytes(dataType).CopyTo(buf, o+4);
      BitConverter.GetBytes(reqValue).CopyTo(buf, o+8);
      BitConverter.GetBytes(subValue).CopyTo(buf, o+12);
      BitConverter.GetBytes(hdrSize).CopyTo(buf, o+16);
      BitConverter.GetBytes(dataLen).CopyTo(buf, o+20);
      uint ret;
      if (!DeviceIoControl(h, IOCTL_STORAGE_QUERY_PROPERTY, buf, (uint)bufLen, buf, (uint)bufLen, out ret, IntPtr.Zero))
        throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(), "DeviceIoControl");
      LastFixed = BitConverter.ToUInt32(buf, o+24);
      int dOff = BitConverter.ToInt32(buf, o+16);
      byte[] data = new byte[dataLen];
      int avail = bufLen - 8 - dOff; if (avail < 0) avail = 0;
      Array.Copy(buf, 8 + dOff, data, 0, Math.Min(dataLen, avail));
      return data;
    }
  }
}
'@
Add-Type -TypeDefinition $src
$dev = '\\.\PhysicalDrive0'
$hdr = $null; $access = $null; $health = $null
foreach ($a in @([uint32]0, [uint32]2147483648)) {
  foreach ($h in 40,28) {
    try { $health = [NvmeQ]::Query($dev, 50, 3, 2, 2, 0, 512, $h, $a); $hdr=$h; $access=$a; break } catch { "attempt access=$a hdr=$h failed: $($_.Exception.Message)" }
  }
  if ($health) { break }
}
if (-not $health) { "COULD NOT READ NVMe SMART without admin"; exit 1 }
"OK: NVMe read via IOCTL (access=$access hdr=$hdr)"
function U64($b,$o){ [BitConverter]::ToUInt64($b,$o) }
function U32($b,$o){ [BitConverter]::ToUInt32($b,$o) }
function U16($b,$o){ [BitConverter]::ToUInt16($b,$o) }
$cw = $health[0]
"=== NVMe SMART / HEALTH LOG (page 2) ==="
"CriticalWarning           : 0x{0:X2}  (bit0 low spare, bit1 temperature, bit2 NAND degradation, bit3 read-only, bit4 volatile backup)" -f $cw
"Composite temperature     : {0} C" -f ((U16 $health 1) - 273)
"AvailableSpare            : {0}%  (threshold {1}%)" -f $health[3], $health[4]
"PercentageUsed (wear)     : {0}%" -f $health[5]
$dur = U64 $health 32; $duw = U64 $health 48
"Data Units Read           : {0}  = {1:N2} TB" -f $dur, ($dur*512000/1e12)
"Data Units Written        : {0}  = {1:N2} TB" -f $duw, ($duw*512000/1e12)
"Host Read Commands        : {0}" -f (U64 $health 64)
"Host Write Commands       : {0}" -f (U64 $health 80)
"Controller Busy Time      : {0} min" -f (U64 $health 96)
"Power Cycles              : {0}" -f (U64 $health 112)
"Power On Hours            : {0} h" -f (U64 $health 128)
"Unsafe Shutdowns          : {0}" -f (U64 $health 144)
"Media/Data Integrity Errs : {0}" -f (U64 $health 160)
"Error Info Log Entries    : {0}" -f (U64 $health 176)
"Warning Comp Temp Time    : {0} min" -f (U32 $health 192)
"Critical Comp Temp Time   : {0} min" -f (U32 $health 196)
$sens = @(); for($i=0;$i -lt 8;$i++){ $t = U16 $health (200+2*$i); if($t -gt 0){ $sens += ("S{0}={1}C" -f ($i+1), ($t-273)) } }
"Sensors                   : " + ($sens -join ' ')
"ThermalMgmt T1 transitions: {0}   time {1} s" -f (U32 $health 216), (U32 $health 224)
"ThermalMgmt T2 transitions: {0}   time {1} s" -f (U32 $health 220), (U32 $health 228)
""
"=== IDENTIFY CONTROLLER ==="
try {
  $idc = [NvmeQ]::Query($dev, 50, 3, 1, 1, 0, 4096, $hdr, $access)
  $sn = [Text.Encoding]::ASCII.GetString($idc,4,20).Trim(); $mn = [Text.Encoding]::ASCII.GetString($idc,24,40).Trim(); $fr=[Text.Encoding]::ASCII.GetString($idc,64,8).Trim()
  "VID 0x{0:X4}  SSVID 0x{1:X4}  SN='{2}'  MN='{3}'  FW='{4}'" -f (U16 $idc 0),(U16 $idc 2),$sn,$mn,$fr
  "NVMe version: {0}.{1}.{2}" -f (U16 $idc 82), $idc[81], $idc[80]
  "MDTS: $($idc[77])   NPSS (power states): $($idc[263]+1)   APSTA (APST supported): $($idc[265] -band 1)"
  "WCTEMP (warning): {0} C   CCTEMP (critical): {1} C" -f ((U16 $idc 266)-273), ((U16 $idc 268)-273)
  "HCTMA: {0}  MNTMT: {1} C  MXTMT: {2} C" -f (U16 $idc 322), ((U16 $idc 324)-273), ((U16 $idc 326)-273)
  "TNVMCAP: {0:N1} GB   UNVMCAP: {1:N1} GB" -f ((U64 $idc 280)/1e9), ((U64 $idc 296)/1e9)
  "OACS: 0x{0:X4}   FRMW: 0x{1:X2} (fw slots: {2})   LPA: 0x{3:X2}   NN(namespaces): {4}" -f (U16 $idc 256), $idc[260], (($idc[260] -shr 1) -band 7), $idc[261], (U32 $idc 516)
  "--- Power State Descriptors ---"
  for($p=0;$p -le $idc[263];$p++){ $b=2048+32*$p; $mp=U16 $idc $b; $fl=$idc[$b+3]; $mxps=$fl -band 1; $nops=($fl -shr 1) -band 1; $w = if($mxps){$mp*0.0001}else{$mp*0.01}; $op = if($nops){'NON-OP'}else{'OPER  '}; "PS{0}: {1,7:N3} W  {2} ENLAT={3} us  EXLAT={4} us  RRT={5} RRL={6} RWT={7} RWL={8}" -f $p,$w,$op,(U32 $idc ($b+4)),(U32 $idc ($b+8)),$idc[$b+12],$idc[$b+13],$idc[$b+14],$idc[$b+15] }
} catch { "Identify failed: $($_.Exception.Message)" }
""
"=== FEATURES (Get Features) ==="
foreach ($f in @(@{id=0x0C;n='APST (Autonomous Power State Transition)'},@{id=0x02;n='Power Management (current state)'},@{id=0x10;n='Host Controlled Thermal Mgmt'},@{id=0x06;n='Volatile Write Cache'},@{id=0x04;n='Temperature Threshold'},@{id=0x08;n='Interrupt Coalescing'},@{id=0x07;n='Number of Queues'})) {
  try { $d = [NvmeQ]::Query($dev, 50, 3, 3, $f.id, 0, 512, $hdr, $access); "Feature 0x{0:X2} {1,-42}: dword0=0x{2:X8}" -f $f.id, $f.n, [NvmeQ]::LastFixed } catch { "Feature 0x{0:X2} {1}: ERROR {2}" -f $f.id, $f.n, $_.Exception.Message }
}
""
"=== ERROR INFORMATION LOG (page 1, 8 entries) ==="
try {
  $el = [NvmeQ]::Query($dev, 50, 3, 2, 1, 0, 512, $hdr, $access)
  $n=0
  for($i=0;$i -lt 8;$i++){ $b=64*$i; $ec=U64 $el $b; if($ec -ne 0){ $n++; "#{0}: ErrorCount={1} SQID={2} CID={3} Status=0x{4:X4} ParmErrLoc=0x{5:X4} LBA={6} NSID={7} VS={8} TRType={9} CmdSpecific=0x{10:X16}" -f $i,$ec,(U16 $el ($b+8)),(U16 $el ($b+10)),(U16 $el ($b+12)),(U16 $el ($b+14)),(U64 $el ($b+16)),(U32 $el ($b+24)),$el[$b+28],$el[$b+29],(U64 $el ($b+32)) } }
  if($n -eq 0){ "(no error entries)" }
} catch { "Error log failed: $($_.Exception.Message)" }
""
"=== FIRMWARE SLOT INFO (page 3) ==="
try { $fw = [NvmeQ]::Query($dev, 50, 3, 2, 3, 0, 512, $hdr, $access); "AFI=0x{0:X2} (active slot {1})" -f $fw[0], ($fw[0] -band 7); for($i=1;$i -le 7;$i++){ $s=[Text.Encoding]::ASCII.GetString($fw,8*$i,8).Trim([char]0,' '); if($s){ "slot $i : '$s'" } } } catch { "FW slot log failed: $($_.Exception.Message)" }
""
"=== HMB (Host Memory Buffer) ==="
try {
  $idc2 = [NvmeQ]::Query($dev, 50, 3, 1, 1, 0, 4096, $hdr, $access)
  $hmpre = U32 $idc2 272; $hmmin = U32 $idc2 276
  "HMPRE (preferred): {0} x4KiB = {1:N1} MB   HMMIN (minimum): {2} x4KiB = {3:N1} MB" -f $hmpre, ($hmpre*4096/1MB), $hmmin, ($hmmin*4096/1MB)
  $d = [NvmeQ]::Query($dev, 50, 3, 3, 13, 0, 4096, $hdr, $access)
  $dw = [NvmeQ]::LastFixed
  "Feature 0x0D HMB: dword0=0x{0:X8}  EHM(enabled)={1}" -f $dw, ($dw -band 1)
  "HSIZE (allocated by host): {0} x4KiB = {1:N1} MB   HMDLEC: {2}" -f (U32 $d 0), ((U32 $d 0)*4096/1MB), (U32 $d 12)
} catch { "HMB failed: $($_.Exception.Message)" }

