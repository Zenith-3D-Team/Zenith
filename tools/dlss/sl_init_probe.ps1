<#
.SYNOPSIS
Headless check of Zenith's Streamline interposer with NVIDIA's own signed sl.common.dll and sl.dlss.dll: slInit loads
them, an unsigned sl.dlss.dll is refused, and Streamline starts no updater.

.DESCRIPTION
Builds tools/dlss/sl_init_probe.cpp with MSVC (Streamline's MIT headers from -Headers, by default the main checkout's
git-ignored art-src/vendor-runtimes/streamline/v2.14.16/include) into -Out, then runs it under a watcher:
  1. our interposer (-Streamline, tools/dlss/build_streamline.ps1's output) + NVIDIA's files (-Nvidia): must load DLSS;
  2. the same with an unsigned file in sl.dlss.dll's place: must refuse it (DLSS not loaded);
  3. with -Before <folder of an earlier build, all its sl.* files>: that one, to compare.
The watcher looks every 0.25 s at the probe's TCP connections and UDP endpoints and at every process started on the
PC. Two different things start nvngx_update.exe with the probe as parent, and the command line tells them apart:
  - Streamline itself: "-feature sl_sdk_2 ... -type zip". Taken out of our interposer; one such start fails the check.
  - NVIDIA's driver, when anything first asks it about DLSS: "-feature dlss|dlssd|dlssg ... -bootstrap". No build of
    ours can stop that, so Zenith asks the player before it loads DLSS; counted and listed here, not failed.
Any other child process fails, and so does a connection the probe itself makes to another machine.
No window, no device: slInit only (NVIDIA's own interposer starts its updater right there, in slInit).

    powershell -ExecutionPolicy Bypass -File tools\dlss\sl_init_probe.ps1 -Nvidia <dir> [-Streamline <dir>] [-Before <dir>] [-Out <dir>]
#>
param(
	[Parameter(Mandatory = $true)][string]$Nvidia,
	[string]$Streamline = "",
	[string]$Before = "",
	[string]$Headers = "",
	[string]$Out = "",
	[int]$TimeoutSec = 60
)
$ErrorActionPreference = "Stop"

$Repo = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$Main = Split-Path -Parent (git -C $Repo rev-parse --path-format=absolute --git-common-dir)
if (-not $Streamline) { $Streamline = Join-Path $Main "art-src\vendor-runtimes\streamline-interposer" }
if (-not $Headers) { $Headers = Join-Path $Main "art-src\vendor-runtimes\streamline\v2.14.16\include" }
if (-not $Out) { $Out = Join-Path $Main "art-src\streamline-interposer-build\probe" }
$OurFiles = @("sl.interposer.dll", "zenith-sl-manifest.txt")
$NvidiaFiles = @("sl.common.dll", "sl.dlss.dll")
foreach ($f in $OurFiles) { if (-not (Test-Path (Join-Path $Streamline $f))) { throw "missing $Streamline\$f" } }
foreach ($f in $NvidiaFiles) {
	$sig = Get-AuthenticodeSignature -LiteralPath (Join-Path $Nvidia $f)
	if ($sig.Status -ne "Valid" -or $sig.SignerCertificate.Subject -notmatch 'O=NVIDIA Corporation') { throw "$Nvidia\$f isn't validly signed by NVIDIA" }
}
if (-not (Test-Path (Join-Path $Headers "sl.h"))) { throw "missing Streamline headers in $Headers" }
New-Item -ItemType Directory -Force $Out | Out-Null

# 1. Build the probe.
$vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
$vs = (& $vswhere -latest -products * -property installationPath | Select-Object -First 1)
$vcvars = Join-Path $vs "VC\Auxiliary\Build\vcvars64.bat"
$exe = Join-Path $Out "sl_init_probe.exe"
$src = Join-Path $PSScriptRoot "sl_init_probe.cpp"
$env:PATH = "$(Split-Path $vswhere);$env:PATH"  # vcvars looks for vswhere
cmd /d /c "call `"$vcvars`" >nul && cl /nologo /std:c++20 /EHsc /O2 /MD /I `"$Headers`" `"$src`" /Fo`"$Out\\`" /Fe`"$exe`" /link /nologo" | Out-Host
if ($LASTEXITCODE -or -not (Test-Path $exe)) { throw "probe build failed" }

function Test-Local([string]$addr) { return $addr -match '^(127\.|0\.0\.0\.0|::1?$|::$|::ffff:127\.)' -or $addr -eq "*" }

# 2. Run it on a folder under the watcher.
function Invoke-Probe([string]$dir, [string]$name) {
	$log = Join-Path $Out "$name.log"
	$sourceId = "ZenithSlProbe$name"
	Register-WmiEvent -Query "SELECT * FROM __InstanceCreationEvent WITHIN 0.5 WHERE TargetInstance ISA 'Win32_Process'" -SourceIdentifier $sourceId | Out-Null
	$connections = @{}; $children = @{}; $updaters = @{}
	try {
		$p = Start-Process $exe -ArgumentList "`"$dir`"" -PassThru -NoNewWindow -RedirectStandardOutput $log -RedirectStandardError "$log.err"
		$null = $p.Handle
		$tree = @{ [int]$p.Id = "sl_init_probe.exe" }
		$deadline = (Get-Date).AddSeconds($TimeoutSec)
		$last = $false
		while ($true) {
			$done = $p.HasExited
			foreach ($e in @(Get-Event -SourceIdentifier $sourceId -ErrorAction SilentlyContinue)) {
				$t = $e.SourceEventArgs.NewEvent.TargetInstance
				$parent = [int]$t.ParentProcessId
				# Windows gives a finished process's number to a new one: a parent of another name now isn't ours any more.
				$now = if ($tree.ContainsKey($parent)) { Get-Process -Id $parent -ErrorAction SilentlyContinue }
				if ($now -and $now.ProcessName -ne [IO.Path]::GetFileNameWithoutExtension($tree[$parent])) { $tree.Remove($parent) }
				if ($tree.ContainsKey($parent)) { $tree[[int]$t.ProcessId] = [string]$t.Name; $children["$($t.ProcessId)"] = "$($t.Name): $($t.CommandLine)" }
				if ([string]$t.Name -ieq "nvngx_update.exe") { $updaters["$($t.ProcessId)"] = "parent $parent$(if ($tree.ContainsKey($parent)) { ' (ours)' }): $($t.CommandLine)" }
				Remove-Event -EventIdentifier $e.EventIdentifier
			}
			# A process that has ended leaves the list: Windows gives its number to a program of somebody else's.
			foreach ($k in @($tree.Keys)) { if ($k -ne $p.Id -and -not (Get-Process -Id $k -ErrorAction SilentlyContinue)) { $tree.Remove($k) } }
			foreach ($procId in @($tree.Keys)) {
				foreach ($c in @(Get-NetTCPConnection -OwningProcess $procId -ErrorAction SilentlyContinue)) {
					if ($c.State -ne "Listen" -and $c.State -ne "Bound" -and -not (Test-Local $c.RemoteAddress)) { $connections["tcp $($tree[$procId]) ($procId) -> $($c.RemoteAddress):$($c.RemotePort)"] = [string]$c.State }
				}
				foreach ($u in @(Get-NetUDPEndpoint -OwningProcess $procId -ErrorAction SilentlyContinue)) {
					if (-not (Test-Local $u.LocalAddress)) { $connections["udp $($tree[$procId]) ($procId) on $($u.LocalAddress):$($u.LocalPort)"] = "bound" }
				}
			}
			if ($done) { if ($last) { break }; $last = $true; Start-Sleep -Milliseconds 1000; continue }  # one more look for late events
			if ((Get-Date) -gt $deadline) { Stop-Process -Id $p.Id -Force; throw "probe timed out" }  # only our probe
			Start-Sleep -Milliseconds 250
		}
	} finally {
		Unregister-Event -SourceIdentifier $sourceId -ErrorAction SilentlyContinue
		Remove-Event -SourceIdentifier $sourceId -ErrorAction SilentlyContinue
	}
	$text = Get-Content $log -Raw
	return [pscustomobject]@{
		name = $name; exit = $p.ExitCode; ok_line = ($text -match "probe: OK"); log = $log
		connections = @($connections.Keys); children = @($children.Values); updaters = @($updaters.Values)
		ota_never = ($text -match "OTA'd plugins are never loaded"); plugins = ([regex]::Matches($text, "Loaded plugin")).Count
	}
}

# 3. Ours with NVIDIA's files, the same with an unsigned sl.dlss.dll, and an earlier build to compare with.
function New-Dir([string]$name, [string[]]$from) {
	$d = Join-Path $Out $name
	if (Test-Path $d) { Get-ChildItem $d -File | Remove-Item -Force } else { New-Item -ItemType Directory $d | Out-Null }
	foreach ($f in $from) { Copy-Item -LiteralPath $f $d }
	return $d
}
$ours = @($OurFiles | ForEach-Object { Join-Path $Streamline $_ })
$theirs = @($NvidiaFiles | ForEach-Object { Join-Path $Nvidia $_ })
$good = New-Dir "good" ($ours + $theirs)
$bad = New-Dir "unsigned-dlss" ($ours + $theirs[0])
Copy-Item (Join-Path $Streamline "sl.interposer.dll") (Join-Path $bad "sl.dlss.dll")  # any unsigned DLL

$r1 = Invoke-Probe $good "good"
$r2 = Invoke-Probe $bad "unsigned-dlss"
$results = @($r1, $r2)
if ($Before) {
	$old = New-Dir "before" @(Get-ChildItem $Before -File | Where-Object { $_.Name -like "sl.*.dll" -or $_.Name -eq "zenith-sl-manifest.txt" } | ForEach-Object { $_.FullName })
	$results += Invoke-Probe $old "before"
}
$results | ConvertTo-Json -Depth 3 | Set-Content (Join-Path $Out "probe.json") -Encoding utf8
$StreamlineOwn = 'sl_sdk|-type\s+zip'
$ok = $r1.exit -eq 0 -and $r1.ok_line -and $r2.exit -ne 0 -and -not $r2.ok_line
foreach ($r in $results) {
	$mine = @($r.updaters | Where-Object { $_ -match '\(ours\)' })
	$own = @($mine | Where-Object { $_ -match $StreamlineOwn })
	$driver = @($mine | Where-Object { $_ -notmatch $StreamlineOwn })
	$other = @($r.children | Where-Object { $_ -notmatch '^(nvngx_update|conhost)\.exe' })
	$itself = @($r.connections | Where-Object { $_ -match ' sl_init_probe\.exe ' })
	Write-Host ("{0}: exit {1}, 'Loaded plugin' x{2}, nvngx_update.exe by Streamline {3}, by the driver {4}, other children {5}, own connections {6}, all connections {7}" -f `
		$r.name, $r.exit, $r.plugins, $own.Count, $driver.Count, $other.Count, $itself.Count, $r.connections.Count)
	$own + $other + $r.connections + @($driver | Select-Object -First 2) | Select-Object -Unique | ForEach-Object { Write-Host "  $_" }
	if ($r.name -ne "before") { $ok = $ok -and $own.Count -eq 0 -and $other.Count -eq 0 -and $itself.Count -eq 0 }
}
if ($ok) { Write-Host "PASS ($Out)"; exit 0 } else { Write-Host "FAIL ($Out)"; exit 1 }
