<#
.SYNOPSIS
Builds NVIDIA Streamline (MIT source, pinned v2.14.16) without its updater, for Zenith's NVIDIA DLSS (tools/dlss/README.md).

.DESCRIPTION
Builds one file, sl.interposer.dll, from Streamline's MIT source. Streamline's other two parts (sl.common.dll and
sl.dlss.dll, which hold NVIDIA's closed NGX code) are not built here: the player takes NVIDIA's own signed ones.

Fetches Streamline at the pinned tag into a git-ignored folder (art-src/streamline-interposer-build/ of the main
checkout by default) without its Git LFS files (so NVIDIA's closed libraries aren't even there), checks its commit,
puts the source back to the tag, applies every patch in tools/dlss/patches/ in name order (0001: no OTA, the updater
nvngx_update.exe never started, no downloaded plugins; 0002: NVAPI not linked; 0003: paths with spaces), deletes any *.lib in
external/, fetches the two build tools it needs with Streamline's own packman (premake and the Vulkan headers, pinned
in its project.xml; packman's cache stays in the build folder and no user environment variable is set), generates the
Visual Studio solution with its premake.lua and builds sl.interposer in its Production configuration with MSVC.
Then it proves what was linked: the link command and the linker's map may name no library but Windows' and MSVC's
own, and the DLL may hold no NGX or NVAPI name. LINKED.txt lists every library and object the map names.
sl.interposer.dll, zenith-sl-manifest.txt (its SHA-256, read by Zenith), Streamline's license.txt,
THIRD-PARTY-NOTICES.txt, LINKED.txt and BUILD.txt go to <OutDir> (art-src/vendor-runtimes/streamline-interposer/ by default).

    powershell -ExecutionPolicy Bypass -File tools\dlss\build_streamline.ps1 [-Jobs 4] [-OutDir <dir>] [-SkipDeps]
#>
param(
	[string]$BuildDir = "",
	[string]$OutDir = "",
	[int]$Jobs = 0,
	[double]$MinFreeGB = 8,
	[double]$AbortFreeGB = 3,
	[double]$GBPerJob = 1,
	[string]$Toolset = "",  # MSVC platform toolset (v143 = VS 2022, v145 = VS 2026); default: the installed one
	[switch]$SkipDeps
)
$ErrorActionPreference = "Stop"

# Pinned Streamline: the tag and the commit it must point at (github.com/NVIDIA-RTX/Streamline, v2.14.16).
$Version = "2.14.16"
$Tag = "v$Version"
$Commit = "625db07d4bca5abc67d781c42af7e7fb0761f1b6"
$RepoUrl = "https://github.com/NVIDIA-RTX/Streamline.git"
# The one DLL Zenith ships (and the project that makes it).
$Dll = "sl.interposer.dll"
$Target = "core\sl_interposer"  # msbuild names it by solution folder
# The build tools from Streamline's own project.xml that it needs (packman, NVIDIA's package host).
$Packages = @("premake", "VulkanSDK")

$Repo = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$Main = Split-Path -Parent (git -C $Repo rev-parse --path-format=absolute --git-common-dir)
if (-not $BuildDir) { $BuildDir = Join-Path $Main "art-src\streamline-interposer-build" }
if (-not $OutDir) { $OutDir = Join-Path $Main "art-src\vendor-runtimes\streamline-interposer" }
$Src = Join-Path $BuildDir "src"
$PackmanRepo = Join-Path $BuildDir "packman-repo"
$Patches = Join-Path $PSScriptRoot "patches"
$Log = Join-Path $BuildDir "build-$Version.log"
New-Item -ItemType Directory -Force $BuildDir, $OutDir | Out-Null

function Free-GB {  # free + standby (reclaimable); the CIM figure if the counter's name is localised
	try { (Get-Counter '\Memory\Available MBytes' -ErrorAction Stop).CounterSamples[0].CookedValue / 1024 }
	catch { (Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1MB }
}

# 1. Source at the pinned tag, commit checked, its Git LFS files left as pointers (the closed libraries are there).
$env:GIT_LFS_SKIP_SMUDGE = "1"
if (-not (Test-Path (Join-Path $Src ".git"))) {
	Write-Host "Fetching Streamline $Tag ..."
	git -c advice.detachedHead=false -c core.autocrlf=true clone --depth 1 --branch $Tag $RepoUrl $Src
	if ($LASTEXITCODE) { throw "git clone failed" }
}
$head = (git -C $Src rev-parse "$Tag^{commit}").Trim()
if ($head -ne $Commit) { throw "Streamline tag $Tag is ${head}, expected ${Commit}: refusing to build" }

# 2. Back to the tag (tracked files only: packman's links and the build output stay), then our patches.
# Streamline keeps CRLF sources; our patches are LF (.gitattributes), so Git converts on both sides.
git -C $Src config core.autocrlf true
git -C $Src reset --quiet --hard $Commit
if ($LASTEXITCODE) { throw "git reset failed" }
Get-ChildItem (Join-Path $Src "external") -Directory | Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } |
	ForEach-Object { Get-ChildItem $_.FullName -Recurse -File -Filter *.lib } | Remove-Item -Force  # pointers or not: gone
$applied = @()
Get-ChildItem $Patches -Filter *.patch | Sort-Object Name | ForEach-Object {
	git -C $Src apply --check $_.FullName
	if ($LASTEXITCODE) { throw "patch $($_.Name) does not apply to $Tag" }
	git -C $Src apply $_.FullName
	if ($LASTEXITCODE) { throw "patch $($_.Name) failed" }
	$applied += "$($_.Name) sha256 $((Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower())"
	Write-Host "Applied $($_.Name)"
}
if ($applied.Count -lt 3) { throw "expected the three patches in $Patches" }
# The patch removes every call that starts the updater; check nothing that does is left.
$left = git -C $Src grep -n -e "checkForOTA(m_api" -e "readServerManifest();" -e "NVSDK_NGX_UpdateFeature(" -e "execThread(execThreadProc" -- source
if ($left) { throw "updater calls left after patching:`n$left" }

# 3. Build tools from Streamline's own project.xml, only the two needed (pinned versions), with its packman.
# PM_PACKAGES_ROOT set here keeps packman's cache in the build folder and stops it from setx-ing one for the user.
if (-not $SkipDeps) {
	[xml]$project = Get-Content (Join-Path $Src "project.xml")
	foreach ($d in @($project.project.dependency)) {
		if ($Packages -notcontains $d.name) { [void]$project.project.RemoveChild($d) }
	}
	$deps = Join-Path $Src "zenith-deps.xml"
	$project.Save($deps)
	$env:PM_PACKAGES_ROOT = $PackmanRepo
	Push-Location $Src
	try {
		cmd /d /c "call tools\packman\packman.cmd pull -p windows-x86_64 zenith-deps.xml"
		if ($LASTEXITCODE) { throw "packman pull failed" }
	} finally { Pop-Location }
}
foreach ($need in @("tools\premake5\premake5.exe", "external\vulkan\Include\vulkan\vk_layer_dispatch_table.h")) {
	if (-not (Test-Path (Join-Path $Src $need))) { throw "missing $need (run without -SkipDeps)" }
}

# 4. MSVC.
$vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
$vs = (& $vswhere -latest -products * -property installationPath | Select-Object -First 1)
$vcvars = Join-Path $vs "VC\Auxiliary\Build\vcvars64.bat"
if (-not (Test-Path $vcvars)) { throw "MSVC not found (vcvars64.bat)" }
if (-not $Toolset) {
	$major = [int]((& $vswhere -latest -products * -property installationVersion | Select-Object -First 1).Split(".")[0])
	$Toolset = if ($major -ge 18) { "v145" } elseif ($major -eq 17) { "v143" } else { "v142" }
}

# 5. Jobs: cores and RAM left free for whoever uses the PC.
$free = Free-GB
if ($Jobs -le 0) {
	$cores = [Environment]::ProcessorCount
	$Jobs = [Math]::Min([Math]::Max(1, $cores - 4), [Math]::Floor(($free - $MinFreeGB) / $GBPerJob))
}
if ($Jobs -lt 1 -or $free - $Jobs * $GBPerJob -lt $MinFreeGB) {
	throw ("{0:N1} GB RAM free: a build with {1} job(s) would leave less than {2} GB. Close something or wait." -f $free, [Math]::Max(1, $Jobs), $MinFreeGB)
}

# 6. Solution (its premake.lua; no NvLowLatencyVk, a Vulkan-only closed library) and build.
# _CL_ is appended to cl.exe's command line: /d1trimfile cuts the source folder off __FILE__ (a trailing \\ before
# the closing quote is one \). _LINK_ the same for link.exe: the DLLs name their PDB without its folder.
$env:_CL_ = '/d1trimfile:"' + $Src + '\\"'
$Map = Join-Path $BuildDir "sl.interposer.map"
Remove-Item -LiteralPath $Map -ErrorAction SilentlyContinue
$env:_LINK_ = '/PDBALTPATH:%_PDB% /MAP:"' + $Map + '"'
$bat = Join-Path $BuildDir "build-$Version.cmd"
@(
	"@echo off",
	"set `"PATH=$(Split-Path $vswhere);%PATH%`"",
	"call `"$vcvars`" >nul || exit /b 1",
	"cd /d `"$Src`" || exit /b 1",
	"tools\premake5\premake5.exe vs2022 --file=premake.lua --with-nvllvk=no || exit /b 1",
	("msbuild _project\vs2022\streamline.sln -nologo -v:m -m:1 -t:$Target -p:Configuration=Production -p:Platform=x64" +
		" -p:PlatformToolset=$Toolset -p:CL_MPCount=$Jobs")
) | Set-Content $bat -Encoding ascii
Write-Host ("Building with {0} job(s), toolset {1}, {2:N1} GB RAM free, log {3}" -f $Jobs, $Toolset, $free, $Log)
$started = Get-Date
$p = Start-Process cmd.exe -ArgumentList "/d", "/c", "`"$bat`"" -NoNewWindow -PassThru `
	-RedirectStandardOutput $Log -RedirectStandardError "$Log.err"
$null = $p.Handle  # keeps ExitCode readable after WaitForExit
try { $p.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::BelowNormal } catch {}
$aborted = $false
while (-not $p.WaitForExit(5000)) {
	if ((Free-GB) -lt $AbortFreeGB) {
		# Our own build only: the cmd.exe started above and everything under it.
		taskkill /T /F /PID $p.Id | Out-Null
		$aborted = $true
		break
	}
}
$minutes = ((Get-Date) - $started).TotalMinutes
Remove-Item Env:_CL_, Env:_LINK_
if ($aborted) { throw "Stopped the build: free RAM fell under $AbortFreeGB GB" }
if ($p.ExitCode) { Get-Content $Log -Tail 30; Get-Content "$Log.err" -Tail 20; throw "build failed (exit $($p.ExitCode)); log $Log" }

# 7. Proof: nothing of NVIDIA's closed code is linked in. The link command MSBuild recorded, every library the linker's
# map takes an object from, and the finished file's own text.
$built = Join-Path $Src "_artifacts\sl.interposer\Production_x64\$Dll"
if (-not (Test-Path $built)) { throw "not built: $built" }
$tlog = @(Get-ChildItem (Join-Path $Src "_artifacts\sl.interposer") -Recurse -Filter "link.command*.tlog")
if (-not $tlog) { throw "no record of the link command" }
$command = ($tlog | ForEach-Object { Get-Content $_.FullName -Raw }) -join "`n"
$inputs = $command -replace '(?i)/IMPLIB:("[^"]*"|\S+)', ''  # the import library it writes, not one it reads
$onLine = @([regex]::Matches($inputs, '(?i)[^\s"]+\.lib') | ForEach-Object { [IO.Path]::GetFileName($_.Value).ToLower() } | Sort-Object -Unique)
$objects = @([regex]::Matches($command, '(?i)[^\s"\\]+\.(obj|res)') | ForEach-Object { $_.Value.ToLower() } | Sort-Object -Unique)
if (-not (Test-Path $Map)) { throw "no linker map" }
# "0001:00000000  symbol  address  f i  Lib:object.obj": the library a symbol came from, or our own object alone.
$fromMap = @{}
foreach ($line in [IO.File]::ReadLines($Map)) {
	if ($line -match '^\s+[0-9a-f]{4}:[0-9a-f]{8}\s+.*\s(\S+):(\S+\.(obj|dll|o))\s*$') { $fromMap[$Matches[1].ToLower()] = $true }
}
$linked = @($fromMap.Keys | Sort-Object)
if ($linked.Count -eq 0) { throw "the linker's map names no library: can't prove what was linked" }
# Windows' import libraries and MSVC's runtime, by name; anything else stops the build.
$allowed = @("kernel32", "user32", "gdi32", "winspool", "comdlg32", "advapi32", "shell32", "ole32", "oleaut32", "uuid", "odbc32", "odbccp32",
	"dbghelp", "shlwapi", "version", "d3d11", "d3d12", "dxgi", "dxguid", "msvcrt", "msvcprt", "vcruntime", "ucrt", "oldnames", "libcpmt", "crypt32", "wintrust")
$strange = @(@($onLine + $linked) | ForEach-Object { $_ -replace '\.lib$', '' } | Sort-Object -Unique | Where-Object { $allowed -notcontains $_ })
if ($strange) { throw "linked libraries that aren't Windows' or MSVC's: $($strange -join ', ')" }
$bytes = [IO.File]::ReadAllBytes($built)
$text = [Text.Encoding]::GetEncoding(28591).GetString($bytes)
$wideText = [Text.Encoding]::Unicode.GetString($bytes)
foreach ($name in @("NVSDK_NGX", "nvapi_QueryInterface", "nvapi64", "NvAPI_", "NvLowLatencyVk")) {
	if ($text.Contains($name) -or $wideText.Contains($name)) { throw "$Dll holds '$name'" }
}

# 8. Result: the DLL, its SHA-256 manifest (Zenith reads it), Streamline's licence, LINKED.txt and BUILD.txt.
Copy-Item $built (Join-Path $OutDir $Dll) -Force
Copy-Item (Join-Path $Src "license.txt") (Join-Path $OutDir "license.txt") -Force
Copy-Item (Join-Path $PSScriptRoot "THIRD-PARTY-NOTICES.txt") $OutDir -Force
$manifest = @("# Zenith's self-built Streamline $Tag interposer ($Commit), patched: tools/dlss/patches. sha256  file",
	"$((Get-FileHash $built -Algorithm SHA256).Hash.ToLower())  $Dll")
$manifest | Set-Content (Join-Path $OutDir "zenith-sl-manifest.txt") -Encoding ascii
@("Libraries on the link command: $($onLine -join ' ')", "Libraries the linker's map takes code or imports from: $($linked -join ' ')",
	"Objects, all compiled from Streamline's MIT source: $($objects -join ' ')") | Set-Content (Join-Path $OutDir "LINKED.txt") -Encoding ascii
$msvc = (Get-ChildItem (Join-Path $vs "VC\Tools\MSVC") | Sort-Object Name | Select-Object -Last 1).Name
@(
	"Streamline $Tag ($Commit), sl.interposer only, configuration Production x64, premake --with-nvllvk=no",
	"MSVC $msvc (toolset $Toolset), $Jobs job(s), $([Math]::Round($minutes, 1)) min",
	"patches: $($applied -join '; ')",
	"packman packages: $($Packages -join ', ') (versions as in Streamline's project.xml)"
) + $manifest | Set-Content (Join-Path $OutDir "BUILD.txt") -Encoding utf8
Write-Host ("Built in {0:N1} min into {1}: $($manifest[1])" -f $minutes, $OutDir)
Write-Host "Linked: only Windows' and MSVC's libraries ($($linked -join ' '))"
