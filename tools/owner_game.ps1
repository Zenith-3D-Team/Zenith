# tools/owner_game.py for PowerShell tools: dot-source it, then
#   Stop-IfOwnerPlaying          before a window opens and after it ended: exits 75 with "NOT RUN: ..." when the owner is in a game
#   Start-OwnerGuard $p.Id       right after it opened: that window is closed when the owner starts a game

$OwnerGamePy = Join-Path $PSScriptRoot "owner_game.py"
$OwnerGamePython = (Get-Command python, python3 -ErrorAction SilentlyContinue | Select-Object -First 1).Source

function Stop-IfOwnerPlaying {
	if (-not $OwnerGamePython) { Write-Warning "no python here: not checked whether the owner is in a game"; return }
	$said = & $OwnerGamePython -B $OwnerGamePy
	if ($LASTEXITCODE -eq 75) { Write-Host $said; exit 75 }
}

function Start-OwnerGuard([int]$WindowPid) {
	if (-not $OwnerGamePython) { return }
	$null = Start-Process $OwnerGamePython -ArgumentList @("-B", "`"$OwnerGamePy`"", "--watch", $WindowPid) -WindowStyle Hidden
}
