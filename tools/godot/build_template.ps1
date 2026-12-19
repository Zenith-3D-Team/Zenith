<#
.SYNOPSIS
Builds Zenith's own Godot 4.8 Windows x86_64 release export template from Godot's source (tools/godot/README.md).

.DESCRIPTION
Fetches the pinned Godot tag into a git-ignored folder (art-src/godot-build/ of the main checkout by
default) and checks its commit, installs Godot's Windows build dependencies there (Direct3D 12: Mesa NIR,
Agility SDK, PIX; AccessKit; ANGLE) with Godot's own scripts, puts the source back to the tag, applies every
patch in tools/godot-patches/<version>/ in name order, and builds
`platform=windows target=template_release arch=x86_64 production=yes` with D3D12 and Vulkan on.
-Compiler clang (the default) builds with Visual Studio's clang-cl and lld-link (`use_llvm=yes lto=thin`):
GDScript's VM then uses computed-goto dispatch (gdscript_vm.cpp only does it for GCC/Clang) and the engine
gets ThinLTO (detect.py turns LTO off for MSVC); it needs Visual Studio's "C++ Clang Compiler for Windows".
-Compiler msvc builds with cl.exe as before. Source paths are trimmed from __FILE__ (MSVC /d1trimfile, as
client/native/belt_sim does; clang-cl -ffile-prefix-map) so the binary carries no user paths. Runs at below-normal priority with jobs limited so cores and >= -MinFreeGB of RAM stay free.
The result is copied to <BuildDir>\out\<version>-clang\ (clang) or <BuildDir>\out\<version>\ (msvc),
windows_release_x86_64.exe (+ _console.exe and BUILD.txt);
export with it through `tools/release/package.py --windows-template <that exe>`.
-Optional <name>[,<name>] also applies those patches from tools/godot-patches/<version>-optional/ (by number
or file name; none exist for 4.8 yet), after the default ones, into an out folder of its own (`4.8-clang-<number>\`),
so the default template is never overwritten; a run without it is unchanged. -DryRun prints the patch list and
out folder and stops before touching the source.

.EXAMPLE
powershell -ExecutionPolicy Bypass -File tools\godot\build_template.ps1
powershell -ExecutionPolicy Bypass -File tools\godot\build_template.ps1 -Compiler msvc
powershell -ExecutionPolicy Bypass -File tools\godot\build_template.ps1 -Jobs 4 -BuildDir D:\godot-build
#>
param(
	[ValidateSet("4.8")][string]$GodotVersion = "4.8",  # Zenith runs on Godot 4.8 only
	[ValidateSet("clang", "msvc")][string]$Compiler = "clang",
	[string]$BuildDir = "",
	[int]$Jobs = 0,
	[double]$MinFreeGB = 8,
	[double]$GBPerJob = 1,  # cl.exe measured at 0.1-0.7 GB a job
	[string]$Python = "",
	[switch]$SkipDeps,
	[switch]$Clean,
	[string[]]$Optional = @(),  # optional patches (tools/godot-patches/<version>-optional), by number or name
	[switch]$DryRun             # print the patch list and out folder, change nothing
)
$ErrorActionPreference = "Stop"

# Pinned Godot versions: tag and commit each must point at (github.com/godotengine/godot).
$PinnedVersions = @{
	"4.8"   = @{ Tag = "4.8-stable";   Commit = "6b1d9928daae3867beddb1110a99468b4b09cf34" }
}
$Version = $GodotVersion
$Tag = $PinnedVersions[$Version].Tag
$Commit = $PinnedVersions[$Version].Commit

$Repo = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
# The main checkout (worktrees share it): its art-src\ holds the source, dependencies and objects once.
$Main = Split-Path -Parent (git -C $Repo rev-parse --path-format=absolute --git-common-dir)
if (-not $BuildDir) { $BuildDir = Join-Path $Main "art-src\godot-build" }
if (-not $Python) {
	$Python = Join-Path $Main ".venv\Scripts\python.exe"
	if (-not (Test-Path $Python)) { $Python = "python" }
}
$Src = Join-Path $BuildDir "godot-$Version"
$Deps = Join-Path $BuildDir "deps"            # LOCALAPPDATA for Godot's install scripts
$DepsRoot = Join-Path $Deps "Godot\build_deps"
$Clang = $Compiler -eq "clang"
$Flavour = if ($Clang) { "$Version-clang" } else { $Version }  # out folder, log and batch names
$Patches = Join-Path $Repo "tools\godot-patches\$Version"
$OptionalDir = Join-Path $Repo "tools\godot-patches\$Version-optional"

# Patch list: every default patch in name order, then the optional ones asked for (in name order). Each
# optional patch adds its number to the flavour (e.g. 0005-name.patch: -0005), so its
# template, log and batch never replace the default build's.
$patchFiles = @(Get-ChildItem $Patches -Filter *.patch -ErrorAction SilentlyContinue | Sort-Object Name)
$optionalFiles = @()
foreach ($name in ($Optional | ForEach-Object { $_ -split "," } | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
	$base = [IO.Path]::GetFileNameWithoutExtension($name)
	$hit = @(Get-ChildItem $OptionalDir -Filter *.patch -ErrorAction SilentlyContinue |
		Where-Object { $_.BaseName -eq $base -or $_.BaseName.StartsWith("$base-") })
	if ($hit.Count -ne 1) { throw "optional patch '${name}': $($hit.Count) match(es) in $OptionalDir" }
	if (@($optionalFiles | ForEach-Object Name) -notcontains $hit[0].Name) { $optionalFiles += $hit[0] }
}
$optionalFiles = @($optionalFiles | Sort-Object Name)
foreach ($o in $optionalFiles) { $Flavour += "-" + ($o.BaseName -split "-")[0] }
$patchFiles += $optionalFiles
$Out = Join-Path $BuildDir "out\$Flavour"
$Log = Join-Path $BuildDir "build-$Flavour.log"
$optionalText = if ($optionalFiles) { ($optionalFiles | ForEach-Object Name) -join ", " } else { "none" }
$firstLine = "Godot $Tag ($Commit), BUILD_NAME zenith" + $(if ($optionalFiles) { ", optional $optionalText" } else { "" })
if ($DryRun) {
	Write-Host "flavour: $Flavour"
	Write-Host "out: out\$Flavour"
	Write-Host "patches: $(if ($patchFiles) { ($patchFiles | ForEach-Object Name) -join ', ' } else { 'none' })"
	Write-Host "optional: $optionalText"
	Write-Host "build.txt: $firstLine"
	exit 0
}
New-Item -ItemType Directory -Force $BuildDir, $Out | Out-Null

function Free-GB {  # free + standby (reclaimable); the CIM figure if the counter's name is localised
	try { (Get-Counter '\Memory\Available MBytes' -ErrorAction Stop).CounterSamples[0].CookedValue / 1024 }
	catch { (Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1MB }
}

# 1. Source at the pinned tag, commit checked.
if (-not (Test-Path (Join-Path $Src ".git"))) {
	Write-Host "Fetching Godot $Tag ..."
	git -c advice.detachedHead=false clone --depth 1 --branch $Tag https://github.com/godotengine/godot.git $Src
	if ($LASTEXITCODE) { throw "git clone failed" }
}
$head = (git -C $Src rev-parse "$Tag^{commit}").Trim()
if ($head -ne $Commit) { throw "Godot tag $Tag is ${head}, expected ${Commit}: refusing to build" }

# 2. Back to the tag (untracked files removed, git-ignored build objects kept), then our patches.
git -C $Src reset --quiet --hard $Commit
git -C $Src clean -q -fd
$applied = @()
$patchFiles | ForEach-Object {
	git -C $Src apply --check $_.FullName
	if ($LASTEXITCODE) { throw "patch $($_.Name) does not apply to $Tag" }
	git -C $Src apply $_.FullName
	$applied += "$($_.Name) sha256 $((Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower())"
	Write-Host "Applied $($_.Name)"
}
if (-not $applied) { Write-Host "No patches in $Patches (stock Godot)." }

# 3. Godot's Windows build dependencies, with its own scripts, into the build folder.
if (-not $SkipDeps) {
	$need = @{
		"install_d3d12_sdk_windows.py" = "mesa-x86_64-msvc"
		"install_accesskit.py" = "accesskit"
		"install_angle.py" = "angle-x86_64-msvc"
	}
	foreach ($script in $need.Keys) {
		if (Test-Path (Join-Path $DepsRoot $need[$script])) { continue }
		$saved = $env:LOCALAPPDATA
		try {
			$env:LOCALAPPDATA = $Deps
			Push-Location $Src
			& $Python (Join-Path "misc\scripts" $script)
			if ($LASTEXITCODE) { throw "$script failed" }
		} finally { Pop-Location; $env:LOCALAPPDATA = $saved }
	}
}

# 4. MSVC (its headers, libraries and Windows SDK serve clang-cl too), and Visual Studio's LLVM for clang.
$vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
$vs = (& $vswhere -latest -products * -property installationPath | Select-Object -First 1)
$vcvars = Join-Path $vs "VC\Auxiliary\Build\vcvars64.bat"
if (-not (Test-Path $vcvars)) { throw "MSVC not found (vcvars64.bat)" }
if ($Clang) {
	$llvmBin = Join-Path $vs "VC\Tools\Llvm\x64\bin"
	if (-not (Test-Path (Join-Path $llvmBin "clang-cl.exe"))) {
		throw "clang-cl not found in ${llvmBin}: install Visual Studio's `"C++ Clang Compiler for Windows`", or use -Compiler msvc"
	}
	# clang_rt.builtins-x86_64.lib, which detect.py links for use_llvm.
	$rt = Get-ChildItem (Join-Path $vs "VC\Tools\Llvm\x64\lib\clang\*\lib\windows\clang_rt.builtins-x86_64.lib") |
		Sort-Object FullName | Select-Object -Last 1
	if (-not $rt) { throw "clang_rt.builtins-x86_64.lib not found under $vs\VC\Tools\Llvm\x64\lib\clang" }
	$clangVersion = ((& (Join-Path $llvmBin "clang-cl.exe") --version) | Select-Object -First 1).Trim()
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

# 6. Build. The source and dependency folders are cut off __FILE__ through CL, which cl.exe and clang-cl
# both read (import_env_vars hands it to SCons' environment): MSVC /d1trimfile; clang-cl
# -ffile-prefix-map (= -fmacro-prefix-map + -fdebug-prefix-map), in both slash forms. A trailing \\ before
# the closing quote is one \.
if ($Clang) {
	$trim = @($Src, $DepsRoot) | ForEach-Object {
		'"/clang:-ffile-prefix-map=' + $_ + '\\="'
		'"/clang:-ffile-prefix-map=' + $_.Replace('\', '/') + '/="'
	}
} else {
	$trim = @($Src, $DepsRoot) | ForEach-Object { '/d1trimfile:"' + $_ + '\\"' }
}
$env:CL = ($trim -join " ")
$env:BUILD_NAME = "zenith"
$sconsArgs = @(
	"platform=windows", "target=template_release", "arch=x86_64", "production=yes",
	"d3d12=yes", "vulkan=yes",
	"mesa_libs=`"$DepsRoot\mesa`"", "agility_sdk_path=`"$DepsRoot\agility_sdk`"",
	"accesskit_sdk_path=`"$DepsRoot\accesskit`"", "angle_libs=`"$DepsRoot\angle`"",
	"pix_path=`"$DepsRoot\pix`""
)
if ($Clang) {
	# clang-cl/lld-link/llvm-lib from Visual Studio's LLVM; SCons' environment gets the vcvars PATH and LIB
	# with them added (its own MSVC set-up has neither).
	$sconsArgs += "use_llvm=yes", "lto=thin", "import_env_vars=CL,PATH,LIB"
} else {
	$sconsArgs += "import_env_vars=CL"
}
$sconsArgs += "-j$Jobs"
if ($Clean) { $sconsArgs += "--clean" }
$bat = Join-Path $BuildDir "build-$Flavour.cmd"
$lines = @(
	"@echo off",
	"set `"PATH=$(Split-Path $vswhere);%PATH%`"",  # vcvars looks for vswhere
	"call `"$vcvars`" >nul || exit /b 1"
)
if ($Clang) { $lines += "set `"PATH=$llvmBin;%PATH%`"", "set `"LIB=%LIB%;$($rt.DirectoryName)`"" }
$lines += "cd /d `"$Src`" || exit /b 1", ("`"$Python`" -m SCons " + ($sconsArgs -join " "))
$lines | Set-Content $bat -Encoding ascii
Write-Host ("Building with {0} job(s), {1:N1} GB RAM free, log {2}" -f $Jobs, $free, $Log)
$started = Get-Date
$p = Start-Process cmd.exe -ArgumentList "/d", "/c", "`"$bat`"" -NoNewWindow -PassThru `
	-RedirectStandardOutput $Log -RedirectStandardError "$Log.err"
$null = $p.Handle  # keeps ExitCode readable after WaitForExit
try { $p.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::BelowNormal } catch {}
$p.WaitForExit()
$minutes = ((Get-Date) - $started).TotalMinutes
Remove-Item Env:CL, Env:BUILD_NAME
if ($p.ExitCode) { Get-Content $Log -Tail 20; Get-Content "$Log.err" -Tail 20; throw "SCons failed (exit $($p.ExitCode)); log $Log" }
if ($Clean) { Write-Host "Cleaned."; exit 0 }

# 7. Result.
$suffix = if ($Clang) { ".llvm" } else { "" }  # detect.py's extra_suffix for use_llvm
$exe = Join-Path $Src "bin\godot.windows.template_release.x86_64$suffix.exe"
$console = Join-Path $Src "bin\godot.windows.template_release.x86_64$suffix.console.exe"
Copy-Item $exe (Join-Path $Out "windows_release_x86_64.exe") -Force
if (Test-Path $console) { Copy-Item $console (Join-Path $Out "windows_release_x86_64_console.exe") -Force }
$msvc = (Get-ChildItem (Join-Path $vs "VC\Tools\MSVC") | Sort-Object Name | Select-Object -Last 1).Name
@(
	$firstLine,  # package.py's template label
	("platform=windows target=template_release arch=x86_64 production=yes d3d12=yes vulkan=yes" + $(if ($Clang) { " use_llvm=yes lto=thin" } else { "" })),
	$(if ($Clang) { "compiler: clang-cl ($clangVersion), lld-link; MSVC $msvc headers/libraries" } else { "compiler: MSVC $msvc" }),
	"$Jobs job(s), $([Math]::Round($minutes, 1)) min",
	"patches: $(if ($applied) { $applied -join '; ' } else { 'none (stock)' })"
	$(if ($optionalFiles) { "optional (not in the default build): $optionalText" })
) | Set-Content (Join-Path $Out "BUILD.txt") -Encoding utf8
$size = (Get-Item (Join-Path $Out "windows_release_x86_64.exe")).Length / 1MB
Write-Host ("Built in {0:N1} min: {1}\windows_release_x86_64.exe ({2:N1} MB)" -f $minutes, $Out, $size)
