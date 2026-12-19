# Splits the CPU cores between Factorio and Zenith on a hybrid CPU (cores of more than one efficiency class,
# such as big and small cores). Windows otherwise puts Factorio's main thread on a small core beside Zenith's
# load: on a Ryzen AI 9 HX 370 laptop the game's tick went from 12.6 to 16.6 ms with a client attached
# (51.2 UPS); Factorio on the big cores with Zenith anywhere held 59.1 UPS. Factorio gets the highest
# efficiency class's CPUs; Zenith is left alone. A CPU with one class (most desktops), one big core, or
# more than 64 logical CPUs: nothing changes.
#
# Dot-sourced by run-server.ps1 and factorio-with-zenith.ps1 (Set-ZenithCoreSplit), or run on its own:
#   powershell -File server\core_split.ps1 -ProcessId <pid> [-Mode Auto|Off|Restore]
#   powershell -File server\core_split.ps1 -Query
# One line back: "applied <mask> of <all>", "skipped <why>", "restored <all>" or "error <why>".
# -Classes "0:1,1:1,2:0" stands in for the PC's own CPU sets and -DryRun sets nothing (tests).
param(
  [int]$ProcessId = 0,
  [ValidateSet("Auto", "Off", "Restore")] [string]$Mode = "Auto",
  [string]$Classes = "",
  [switch]$Query,
  [switch]$DryRun
)

# "lp:class,..." for processor group 0 from GetSystemCpuSetInformation; "many" added when there are other
# groups (over 64 logical CPUs); "" when Windows doesn't say.
function Get-ZenithCpuClasses {
  if (-not ('ZenithCpuSets' -as [type])) {
    Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices; using System.Text;
public static class ZenithCpuSets {
  [DllImport("kernel32.dll", SetLastError = true)]
  static extern bool GetSystemCpuSetInformation(IntPtr info, uint len, out uint ret, IntPtr proc, uint flags);
  public static string Classes() {
    uint n;
    GetSystemCpuSetInformation(IntPtr.Zero, 0, out n, IntPtr.Zero, 0);
    if (n == 0) return "";
    IntPtr buf = Marshal.AllocHGlobal((int)n);
    try {
      if (!GetSystemCpuSetInformation(buf, n, out n, IntPtr.Zero, 0)) return "";
      StringBuilder sb = new StringBuilder();
      bool many = false;
      int off = 0;
      while (off + 19 <= n) {
        int size = Marshal.ReadInt32(buf, off);
        int group = Marshal.ReadInt16(buf, off + 12);
        int lp = Marshal.ReadByte(buf, off + 14);
        int eff = Marshal.ReadByte(buf, off + 18);
        if (group != 0) many = true;
        else { if (sb.Length > 0) sb.Append(','); sb.Append(lp).Append(':').Append(eff); }
        off += Math.Max(size, 1);
      }
      if (many) sb.Append(",many");
      return sb.ToString();
    } finally { Marshal.FreeHGlobal(buf); }
  }
}
'@
  }
  return [ZenithCpuSets]::Classes()
}

# The masks from "lp:class,..." text: @{ ok; big; all; why }. The highest class's CPUs for Factorio, at
# least two of them, on a CPU with more than one class (client/scripts/menu/core_split.gd split_mask is the same rule).
function Get-ZenithSplitMask([string]$Text) {
  $classes = @{}
  foreach ($part in ($Text -split ",")) {
    if ($part -eq "many") { return @{ ok = $false; why = "more than 64 logical CPUs" } }
    $kv = $part -split ":"
    if ($kv.Count -eq 2 -and [int]$kv[0] -lt 64) { $classes[[int]$kv[0]] = [int]$kv[1] }
  }
  if ($classes.Count -eq 0) { return @{ ok = $false; why = "no CPU information" } }
  $top = ($classes.Values | Measure-Object -Maximum).Maximum
  if (@($classes.Values | Select-Object -Unique).Count -lt 2) { return @{ ok = $false; why = "one core class (not a hybrid CPU)" } }
  [uint64]$big = 0
  [uint64]$all = 0
  $bigCount = 0
  foreach ($lp in $classes.Keys) {
    $all = $all -bor ([uint64]1 -shl $lp)
    if ($classes[$lp] -eq $top) { $big = $big -bor ([uint64]1 -shl $lp); $bigCount++ }
  }
  if ($bigCount -lt 2) { return @{ ok = $false; why = "only one big core" } }
  return @{ ok = $true; big = $big; all = $all; why = "" }
}

# Factorio's process (or this one, -ProcessId $PID, so what it starts inherits it) on the big cores. Mode Off
# does nothing; Restore puts every CPU back. A refusal (process gone, access denied) puts every CPU back too.
function Set-ZenithCoreSplit([int]$ProcessId, [string]$Mode = "Auto", [string]$Classes = "", [switch]$DryRun) {
  if ($Mode -eq "Off") { return "skipped off" }
  try { if ($Classes -eq "") { $Classes = Get-ZenithCpuClasses } } catch { return "skipped no CPU information: " + $_.Exception.Message }
  $m = Get-ZenithSplitMask $Classes
  if ($Mode -eq "Restore") {
    if (-not $m.all) { return "skipped " + $m.why }
    $mask = $m.all
  } elseif (-not $m.ok) {
    return "skipped " + $m.why
  } else {
    $mask = $m.big
  }
  if ($DryRun) { return "{0} 0x{1:x} of 0x{2:x}" -f $(if ($Mode -eq "Restore") { "restored" } else { "applied" }), $mask, $m.all }
  try {
    $p = Get-Process -Id $ProcessId -ErrorAction Stop
    $p.ProcessorAffinity = [IntPtr][int64]$mask
    $p.Refresh()
    $now = [uint64][int64]$p.ProcessorAffinity
    if ($now -ne $mask) { throw "Windows kept 0x{0:x}" -f $now }
    return "{0} 0x{1:x} of 0x{2:x}" -f $(if ($Mode -eq "Restore") { "restored" } else { "applied" }), $mask, $m.all
  } catch {
    $why = $_.Exception.Message
    if ($Mode -ne "Restore") {
      try { (Get-Process -Id $ProcessId -ErrorAction Stop).ProcessorAffinity = [IntPtr][int64]$m.all } catch { }
    }
    return "error " + $why
  }
}

if ($MyInvocation.InvocationName -ne ".") {
  if ($Query) { "classes " + (Get-ZenithCpuClasses) }
  elseif ($ProcessId -gt 0 -or $DryRun) { Set-ZenithCoreSplit -ProcessId $ProcessId -Mode $Mode -Classes $Classes -DryRun:$DryRun }
}
