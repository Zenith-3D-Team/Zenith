# Runs your installed Factorio as a headless server with the Zenith bridge mod and Lua UDP enabled.
# The 3D client then connects to it over localhost. No game window opens.
#
#   powershell -ExecutionPolicy Bypass -File server\run-server.ps1
#   powershell -ExecutionPolicy Bypass -File server\run-server.ps1 -Save C:\path\my-base.zip
#
# Console commands (like /f3d-status) can be sent over RCON with tools/rcon.py.
param(
  [string]$Save = "",
  [string]$Factorio = "",
  [int]$UdpPort = 34200,
  [int]$GamePort = 34197,
  [int]$RconPort = 34198,
  # The map seed when a new map is created (0: Factorio picks one).
  [long]$Seed = 0,
  # Keep a copy of the bridge found in data\mods (one put there on purpose) instead of moving it aside.
  [switch]$KeepModCopy,
  # On a hybrid CPU (big and small cores), Factorio on the big cores (core_split.ps1); Off: wherever Windows puts it.
  [ValidateSet("Auto", "Off")] [string]$CoreSplit = "Auto",
  # Link the mod into data\mods and stop (tests: no Factorio needed).
  [switch]$LinkOnly
)
$ErrorActionPreference = "Stop"

$here = $PSScriptRoot
$repo = Split-Path $here -Parent
if ($Save -eq "") { $Save = Join-Path $here "saves\world.zip" }
$data = Join-Path $here "data"
$mods = Join-Path $data "mods"

# Link the mod from the repo (a junction needs no admin rights), so edits apply on restart.
# Made again each run, as run-headless.sh and the menu do: an old link may point to a checkout
# moved or deleted since (Test-Path is true even for a broken junction). rmdir without /s only
# removes a link or an empty folder. A real folder left there (a copy, as test tools made before)
# is the bridge this server would run from then on, whatever the checkout has (alt-broken: the
# owner's server ran an old bridge without eprops in parts, so Alt-mode lost its arrows and
# underground reaches): it is moved to data\mods-replaced (nothing deleted) and the link made,
# unless -KeepModCopy.
New-Item -ItemType Directory -Force -Path $mods | Out-Null
$link = Join-Path $mods "factorio-3d-bridge"
if (Test-Path $link) { cmd /c "rmdir `"$link`" 2>nul" | Out-Null }
if ((Test-Path $link) -and $KeepModCopy) {
  Write-Host "Keeping the bridge copy in $link (-KeepModCopy): this server runs it, not $repo\mod"
} elseif (Test-Path $link) {
  $aside = Join-Path $data "mods-replaced"
  New-Item -ItemType Directory -Force -Path $aside | Out-Null
  $n = 1
  while (Test-Path (Join-Path $aside "factorio-3d-bridge-$n")) { $n++ }
  $to = Join-Path $aside "factorio-3d-bridge-$n"
  Move-Item -LiteralPath $link -Destination $to
  Write-Host "The server's mods folder had a copy of the bridge, not a link to $repo\mod: moved it to $to (-KeepModCopy keeps one)"
}
if (-not (Test-Path $link)) {
  New-Item -ItemType Junction -Path $link -Target (Join-Path $repo "mod\factorio-3d-bridge") | Out-Null
}
if ($LinkOnly) { return }

# Look in every Steam library, then the standalone installer's default folder.
if ($Factorio -eq "") {
  $candidates = @()
  $steam = (Get-ItemProperty "HKCU:\Software\Valve\Steam" -ErrorAction SilentlyContinue).SteamPath
  if ($steam) {
    $vdf = Join-Path $steam "steamapps\libraryfolders.vdf"
    if (Test-Path $vdf) {
      foreach ($m in (Select-String -Path $vdf -Pattern '"path"\s+"([^"]+)"').Matches) {
        # Plain string joining: Join-Path throws for a library on a drive that is gone (a removed disk).
        $candidates += $m.Groups[1].Value.Replace('\\', '\').TrimEnd('\') + "\steamapps\common\Factorio\bin\x64\factorio.exe"
      }
    }
  }
  $candidates += "C:\Program Files\Factorio\bin\x64\factorio.exe"
  $Factorio = ($candidates | Where-Object { Test-Path $_ } | Select-Object -First 1)
  if (-not $Factorio) { $Factorio = $candidates[0] }
}

if (-not (Test-Path $Factorio)) {
  Write-Error "Factorio not found at $Factorio. Pass -Factorio 'C:\path\to\factorio.exe'."
}

# Keep the server's settings, logs and mods apart from your normal game, so both can run at once.
# data\saves too: /server-save writes there, and Factorio stops the game if it's missing.
New-Item -ItemType Directory -Force -Path $mods, (Join-Path $data "saves"), (Split-Path $Save -Parent) | Out-Null
$readData = (Resolve-Path (Join-Path (Split-Path $Factorio -Parent) "..\..\data")).Path
$config = @"
[path]
read-data=$readData
write-data=$data

"@
# UTF-8, for folders with letters ASCII doesn't have, and without the byte order mark that -Encoding UTF8 writes: Factorio can't read that.
[IO.File]::WriteAllText((Join-Path $data "config.ini"), $config, (New-Object System.Text.UTF8Encoding($false)))

# RCON lets tools/rcon.py send console commands; the password stays in the untracked data folder.
$passwordFile = Join-Path $data "rcon-password.txt"
if (-not (Test-Path $passwordFile)) {
  -join ((48..57) + (97..122) | Get-Random -Count 24 | ForEach-Object { [char]$_ }) | Set-Content -Encoding ASCII $passwordFile
}
$rconPassword = (Get-Content $passwordFile -Raw).Trim()

$common = @("--config", (Join-Path $data "config.ini"), "--mod-directory", $mods)

if (-not (Test-Path $Save)) {
  Write-Host "Creating a new map at $Save"
  # factorio.exe is a windowed program, so & wouldn't wait for it: the server would start
  # before the map exists.
  $create = @("--create", $Save)
  if ($Seed -ne 0) { $create += @("--map-gen-seed", "$Seed") }
  $quoted = ($common + $create) | ForEach-Object { '"' + $_ + '"' }
  Start-Process -FilePath $Factorio -ArgumentList $quoted -Wait -NoNewWindow
  if (-not (Test-Path $Save)) { Write-Error "Map creation failed; see $data\factorio-current.log" }
}

# Factorio inherits this script's CPUs: on a hybrid CPU the big cores, so its main thread isn't put on a small one
# beside Zenith's load (core_split.ps1). Zenith is started on its own and keeps every core.
if ($CoreSplit -ne "Off") {
  . (Join-Path $here "core_split.ps1")
  $split = Set-ZenithCoreSplit -ProcessId $PID -Mode $CoreSplit
  Write-Host "[core-split] $split (-CoreSplit Off: as before)"
  if ($split -like "error*") {
    Write-Warning "Couldn't put Factorio on the big cores, so it runs on every core as before ($split)."
  }
}
Write-Host "Starting headless Factorio ($Factorio): 3D client UDP on 127.0.0.1:$UdpPort, game port $GamePort, RCON $RconPort"
& $Factorio @common `
  --start-server $Save `
  --server-settings (Join-Path $here "server-settings.json") `
  --enable-lua-udp $UdpPort `
  --port $GamePort `
  --bind 127.0.0.1 `
  --rcon-bind "127.0.0.1:$RconPort" `
  --rcon-password $rconPassword
