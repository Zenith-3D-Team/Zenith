# Running Zenith

Three pieces work together:

1. **Factorio 2.1** (usually headless with no window) runs the simulation.
2. **`factorio-3d-bridge`** (`mod/factorio-3d-bridge/`) streams state over localhost UDP and controls a character for the client.
3. **The Godot client** (`client/`) renders the 3D world and UI and sends input back.

Requires **Godot 4.7+** and **Factorio 2.1** (the mod declares `"factorio_version": "2.1"`). Python 3.9+ (`pip install -r requirements-dev.txt` in `.venv`) is only needed for the mock server, model tools, and automated tests.

On a fresh checkout, import assets once before opening or running headless tests:

```bash
godot --headless --audio-driver Dummy --path client --import
```

---

## Start here: the client's menu

Run `godot --path client` (or press **F5** in Godot). The main menu sits over a live 3D scene (`client/data/menu_world.json`, recorded from a vanilla Space Age factory; see `tools/make_menu_backdrop.py`).

### Main menu modes

- **Continue:** Loads the last played server save.
- **Single player → New game:** Full Factorio map generator (presets, resources, terrain, enemies, advanced, map preview via `--generate-map-preview`). Creates the map with `factorio --create` and connects automatically.
- **Single player → Load game:** Lists `server/saves/*.zip` plus your Factorio saves (`%APPDATA%\Factorio\saves` on Windows). Loading a Factorio save copies it first so the original is untouched.
- **Single player → Single-player (hybrid):** Connects to your own windowed Factorio launched with `--enable-lua-udp 34200`.
- **Multiplayer → Host new / Host saved game:** Starts Factorio bound to `34197` (or custom port) so friends can join with standard Factorio while Zenith drives the bridge's character. RCON and UDP bridge stay on `127.0.0.1`.
- **Multiplayer → Connect to address:** Joins a running bridge (`127.0.0.1:34200`) or a LAN relay (`<host>:34200`).
- **Mods / Model packs / Menu backdrop / Add-ons / Settings / About:** Toggle server mods, reorder model packs (`FUE5`, `Wube3DP`, `Placeholders`, `Factorio`, plus `models/` packs), manage saved menu backdrops in `user://backdrops/`, enable add-ons (`addons/`), and configure settings (`--look-packs=off` disables automatic look-linked pack switching, `--ui-skin=<auto|factorio|cozy|cell-shaded|midnight>` picks the UI skin, and `--pack-icons=on|off` toggles custom pack UI icons). New in 0.3.2's respin, all off by default so a new settings file plays as before: GPU machine smoke (Settings > Graphics "Machine smoke & drill dust", `[graphics] smoke_plumes`, `--machine-plumes=gpu|old`), Vasillo's engineer (above), the look add-ons (bundled off) and their packs `models/Cozy.zip` / `models/GrimIndustrial.zip` (off in `[model_packs] off` until their look is picked, "Model packs follow look" `[graphics] look_packs`, on). A look change that switches packs shows a loading window (Esc cancels); any other look applies at once as before.

> [!CAUTION]
> **Windows directory junctions:** `server/data/mods/factorio-3d-bridge` is a Windows junction pointing to `mod/factorio-3d-bridge`. Never run `Remove-Item -Recurse` or unguarded recursive deletes on `server/data`, or Windows will delete the repo's mod files. Unlink first with `cmd /c rmdir <link>` or delete via `tools/safe_delete.py`.

### Settings, persistence & in-game console

- **Settings tabs:** *Graphics* (presets, Recommended check, Renderer on Windows (Direct3D 12 by default, Vulkan as before 0.3.1; `--rendering-driver vulkan` for one start), AMD FSR 2.2 / FSR 1.0, Distant Horizon, view/belt/decorative distances, shadows, SSAO, contact shading, Factorio Look vs pack PBR), *Sound*, *Controls* (Factorio 2.1 keys by default, toggleable back to `Zenith 0.2.2's keys`), *Interface*, *Other* (server autosaves & window minimize on `Ctrl+F9`), *Mod settings* (bridge settings over RCON), *Camera*, *Factorio install*, and *Add-ons*. Every tab is laid out as category cards in up to 3 columns with a `More` button per card for the less used settings (`--graphics-layout=old` the old Graphics page, `--settings-layout=old` the old pages of the other tabs). See [USER-GUIDE.md](USER-GUIDE.md#settings-worth-knowing) for descriptions and [SWITCHES.md](SWITCHES.md) for CLI `--flag` overrides.
- **Persistence:** All client settings live in `user://settings.cfg` (`%APPDATA%\Godot\app_userdata\Zenith\settings.cfg`). On startup, defaults sync from Factorio's `config.ini` unless disabled in Settings → Factorio install (`--factorio-config` / `--settings-file` override this).
- **Menu launching:** Starting a server from the menu runs Factorio headless on dynamic ports starting at `34500` (configurable in Settings → Factorio install), keeping RCON on `127.0.0.1` (`server/data/rcon-password.txt`), and attaches a crash watchdog so the server stops cleanly if the client dies.
- **In-game console (`` ` `` or `/`):** Runs `/help` chat commands locally, `/cheat` and `/f3d-*` through the bridge (admin-restricted in multiplayer), RCON commands when hosted by the menu, or instructs you to press `Ctrl+F9` for commands that require a real Factorio window (`/editor`, `/screenshot`).

- **First start's shader warm-up:** every shader is asked for at once and compiled side by side on all worker threads (at lowered process priority under the default `--shader-compile=safe`), the boot screen counting shaders arrived, then "Building pipelines…"; `--warm-ahead=off` paces it as before 0.3.2 (1-2 shaders at a time).

For headless test/screenshot menu automation flags (`--no-menu`, `--menu=...`, `--menu-launch`, etc.), see [SWITCHES.md](SWITCHES.md#menu-backdrop-automation--channels).

### The download

Build distributable zips with `tools/release/package.py` (requires Godot export templates matching the project version):

```bash
python3 tools/release/package.py                    # dist/Zenith-<version>-windows.zip (public)
python3 tools/release/package.py --platform linux   # supported: windows, linux
python3 tools/release/package.py --channel dev      # the testing build (keeps debug menu & perf test)
python3 tools/release/build_mod_zip.py              # dist/factorio-3d-bridge_<version>.zip only
```

- **Packaging channels:** `--channel public` strips `Settings.dev_tools()` UI (Debug menu `Ctrl+F12`, Performance test) and `<!-- dev -->` doc blocks; `--channel dev` injects the `zenith_dev` export feature tag. Unsupported targets (`linux-arm64`, `windows-arm64`, `macos`) append `-unsupported.zip` with `UNSUPPORTED.txt`.
- **Remote train driving (R4):** enabled by default (`--remote-drive=off` restores the disabled `"Drive remotely"` button and no remote drive). Click `"Drive remotely"` in a locomotive window or press Enter over a locomotive in remote view to follow and drive it with WASD / J / K and exit with Enter or Esc. Detail: `docs/SWITCHES.md`.
- **Vehicle driving mode (R5):** Settings → Controls → *Vehicle driving mode* (`Steering` or `Heading`, synced from Factorio's `config.ini`, default `Steering`; `--vehicle-driving-mode=steering|heading` overrides for one run, `steering` restores steering-only; heading is for cars and tanks, locomotives and spidertrons keep steering). Detail: `docs/SWITCHES.md`.
- **Spatial 3D sound:** Settings > Sound "Spatial 3D sound" (on by default; off: Factorio's sound from the middle of the screen, as before); on, sounds are heard from the camera in 3D with real distance falloff, air absorption, a muffled back and Doppler on passing trains and vehicles; `--spatial-audio=on|off` for one run. Detail: `docs/SWITCHES.md`.
- **Inventory slots once a frame:** a `slots` message updates the inventory at once and leaves the craftable counts and the windows' redraws to one flush at the frame's end (holding F on a belt sends one every 6 ticks); `--slots-coalesce=off` = all of it in every message, as before. Detail: `docs/SWITCHES.md`.
- **Belt verification readout (dev tools):** `--belt-verify-hud` (or Ctrl+F12 > Simulation > Belt verification > Corrections readout) puts a corner panel on screen with "belt corrections /s" and the verification counters by group, updated four times a second; off by default and ignored in a public build. Definition and names: `docs/SWITCHES.md`.
- **Predicted machine chains (belt-predict P5):** `--belt-verify-mach` with `--belt-verify-predict` (or Ctrl+F12 > Simulation > Belt verification > Predicted machine chains) puts and takes the items of inserters at machines on the bridge's schedule (`/f3d-bs sched on`, `sched_send on`, `sched_mach on`; `sched_noread on` to leave their reads out); off by default, off = as before. Detail: `docs/SWITCHES.md`.
- **Splitter / packed-lane root fixes (opt-in):** `--belt-sim-split-pack-fix`, `--belt-sim-packed-stabilize`, and bridge `/f3d-bs sxp_fix` default off (off = previous behavior; live under Ctrl+F12 > Simulation > Belt verification). Detail: `docs/SWITCHES.md`.
- **Inserters by the hand (G4a):** `--belt-verify-hand` (or Ctrl+F12 > Simulation > Belt verification > Hand puts (hsw)) sets `hello.hp = 1` and drives both `BeltSim` and `BeltSimNative` from compact inserter `hsw` forecasts (`/f3d-bs hand_puts on`), keeping `off` as zero-overhead legacy behavior. Detail: `docs/SWITCHES.md`.
- **Bridge options from the launcher (`--bridge-bs=<key>=<value>,...`):** at every join (first, reconnect, new server), once the world is ready, the client sends `/f3d-bs <key> <value>` for each pair (e.g. `--bridge-bs=sched=on,sched_send=on,sched_loader=on,sched_noread=on`), so an older save needs no console typing (the options live in the save's storage and stay set). Default empty: nothing sent. Needs the testing tools (a Godot-editor run or `--dev-tools`; none in a public build) and an admin on a multiplayer server. The log has `[bridge-bs] sent ...` and one `[bridge-bs] reply key=value: ok ...` line per pair; a refused one says REFUSED.
- **Quiet settled splitters (belt/split-quiet):** `--belt-verify-split-quiet` (or Ctrl+F12 > Simulation > Belt verification > Quiet settled splitters) sends `sq` in hello so the bridge (`/f3d-bs split_quiet on`) stops reading splitter sides without output priority after 2 crossing hints except in verification windows, and checks window hints and splitter reads directly (`bre` fallback on mismatch); requires `--belt-sim-split-hints` (default on), off by default (`--belt-verify-split-quiet=off` = as before). Detail: `docs/SWITCHES.md`.
- **Standing packed lanes keep their pattern (`--belt-draw-lattice-tail=stand`):** by default a packed lane is drawn from the simulation's items as soon as the simulation says a line's tail has reached it, which draws a false gap when the simulation's own corrections dropped items the bridge's next read puts back. With `stand`, a lane moving at about belt speed (0.98 or more, averaged over ~30 ticks) still lets go at once, but a standing or slow lane stays a full pattern until its own bridge read after that moment shows it short of full, or for 120 ticks at most. `on` (default) and `off` are unchanged. Native lattice only; the GDScript lattice keeps the default rule. `--belt-draw-lattice-tail-log` prints a count of let-gos (flowing / read / fallback / held back) every 1800 ticks.
- **Certainty-scored belt verification (G5):** `--belt-verify-cert` sends `hello` `cr=1` (with `lg=1, gs=1, gr=1`) and tightens exact `gs` claims (`tol = 1` + cumulative summary id hash check), showing bridge `wb.cr` certainty telemetry in `BeltVerifyStats`. Bridge side is enabled via `/f3d-bs cert_reads on` (or Ctrl+F12 > Simulation > Belt verification > Bridge certainty reads); off by default (`cert_reads = false`, plain clients unchanged). Detail: `docs/SWITCHES.md`.
- **Alert bar right-click mute (QOL M7, off by default) & the Shift+wheel leak fix (H3):** `--alert-rmb-mute=on` (not in Factorio 2.1, so a Zenith extra, default off = none of it): right-clicking an alert button mutes/unmutes that kind's beep when Alerts configuration has a row for it (`settings.cfg [alerts] muted`), with a slash icon, tooltip lines and a HUD message. `Shift + Mouse wheel` over a sideways-scrolling UI pane no longer leaks at its ends to the world (camera zoom, blueprint book, clipboard) or gets eaten by interactive model previews, and is never swallowed where a vertical pane still has room (`--shift-wheel-hscroll=off` = before). Detail: `docs/SWITCHES.md`.
- **Bundled add-ons:** each download carries `package.py`'s `BUNDLED` add-ons, each fetched from its own Zenith-3D-Team repo's pinned release tag (Cinematic shaders, Immersive Enemies, Immersive Weather, Cinematic camera, Terrain Elevation, all on; [ADDONS.md](ADDONS.md#zeniths-own-add-ons)). `--addons-dry-run` prints that list (ids and versions from the local clones at the pinned tags; nothing downloaded or built); `--addon <folder>[:off]` bundles a local folder (a clone with unreleased changes) instead, the old way; `--no-addons` none. Immersive Weather's puddle impact sounds: once a puddle entered from dry ground (`--weather-impacts=every` = every wheel and track as 0.3.5, heard as footsteps while driving; [SWITCHES.md](SWITCHES.md)).
- **Modeller packs (`Zenith.zip`):** Pass `--models <dir>` to `package.py` (or `--zenith-zip <out.zip>`) to bundle a modeller's pack into `models/Zenith.zip` (loaded above built-in packs by default). `--pack-textures webp` (the default) writes each `.glb` with its pictures as WebP (`tools/models/compress_pack.py`: base colour and emission lossy at quality 90, normal and metallic-roughness maps lossless, `EXT_texture_webp` required; the pack about a quarter of its size, 1,663 -> 427 MB); `--pack-textures png` puts the modeller's files in as they are, as before. `python tools/models/compress_pack.py <in.zip> <out.zip>` does the same to an existing pack zip (`--max-size N` scales pictures over N px down in models up to 2 tiles wide and items, off by default). The client reads WebP pictures with its own picture reader (`--webp-wire=off`: Godot's glTF reader, as before).
- Exported zips store server saves and settings under the OS user-data directory rather than the install folder, migrating prior `server/saves` and `server/data/mods` on first launch.

---

## Quick start without Factorio (mock server)

Work on the client or preview content without a Factorio install:

```bash
python3 tools/mock_server.py
godot --path client -- --factorio-port=34200
```

Useful mock flags include `--day-length 1200` (20 s day cycle), `--start <x,y>`, `--belt-field 24x16`, `--item-showcase`, `--turrets`, `--planet vulcanus|fulgora|gleba|aquilo`, `--platform`, and `--auto-launch`. All mock and paired client preview flags are listed in [SWITCHES.md](SWITCHES.md#factorio-server-relay--mock-server). Note that Windows UDP socket buffers cap mock burst sizes (~64 KB / ~3,000 items).

---

## Headless Factorio (the main setup)

### Launching manually

**Linux** (downloads Factorio's free headless build once):

```bash
server/download-headless.sh
server/run-headless.sh                  # new save in server/saves/world.zip
server/run-headless.sh ~/my-base.zip    # existing save
```

**Windows** (uses your local Factorio install headlessly):

```powershell
powershell -ExecutionPolicy Bypass -File server\run-server.ps1
powershell -ExecutionPolicy Bypass -File server\run-server.ps1 -Save C:\path\to\my-base.zip
```

Pass `-Factorio <path>` if Steam/default discovery misses `factorio.exe`. Stop background servers cleanly with `python tools/rcon.py /quit`. Both launchers isolate data in `server/data/`, link `mod/factorio-3d-bridge`, bind UDP `34200`, bind game `34197` / RCON `34198` on `127.0.0.1`, and disable `auto_pause`.

**A copy of the bridge in the server's mods folder:** the launchers (and the menu's server start) link `mod/factorio-3d-bridge` into `server/data/mods` every start. A plain folder found there instead (a copy, as older test tools left: `walk_bench.py`'s copy froze the owner's server on an old bridge, which sent `eprops` over UDP's limit, so Alt-mode lost its inserter/splitter arrows and underground lengths) is moved to `server/data/mods-replaced/factorio-3d-bridge-<n>` (nothing deleted) and the link made. To run such a copy on purpose (as before): `run-server.ps1 -KeepModCopy`, `F3D_KEEP_MOD_COPY=1 server/run-headless.sh`, or start Zenith with `--server-mod-copy=keep` for the menu. The test tools (`belt_view_check.py` `sync_mod`, so `walk_bench.py`, `belt_walk_check.py`, `belt_sim_suite.py`) now link the checkout's mod instead of copying it. `python tools/live_check.py --only eprops` checks what a join gets for Alt-mode's arrows and underground lengths (eprops' parts, the inserters' vectors, the reaches, a splitter's `spr`).

### Characters, corpses & joining from Factorio

- **Save character takeover:** On a server with no human player online, `takeover.lua` spawns a stand-in character at your last player's location (or `/f3d-player <name>`, `f3d-player` map setting) with their inventory, armor, guns, logistics, crafting queue, and quickbar. When that player joins in normal Factorio, everything transfers back seamlessly.
- **Corpses:** Dead character items stay in a mineable `character-corpse` with a map/minimap skull marker (`f3d-character-corpses` toggles this).
- **Rigged glTF character (`Zenith.zip`, off by default):** When the active model pack provides a rigged glTF character (`character.glb` with `Skeleton3D` and animations, plus `character-pickaxe.glb`, `character-pistol.glb`, and color masks), the client uses it with player-color tinting, armor overlay, and holstered/held tools. The Zenith pack's `character` is disabled in a new settings file (`settings.gd` `DEFAULT_DISABLED`, `[model_packs] disabled`), so Wube's engineer is drawn as in 0.3.2; **Model packs > Zenith > character > Enable** turns Vasillo's engineer on, **Disable** off again (`--character-rig=old` forces the legacy 11-bone Wube rig whatever the setting; mech armor still uses `character-mech-armor`). The rigged engineer holds Factorio's one gun (the old engineer's, Factorio's `idle_gun` / `running_gun` sheets draw one gun for every hand weapon) in its hand only while it shoots (`--rig-gun=pistol` = the pack's pistol for every weapon, holstered on the back between shots, as before); shots leave that gun's muzzle with the hills added once (`--rig-muzzle=old` = before: the hills' height above the gun); in a vehicle the body's run cycle stops, so no footfalls are counted there (`--vehicle-run=on` = before). Vehicles sound as Factorio's working_sound layers (the tank's engine driving, tracks and idle engine together, pitch and volume by speed; `--vehicle-sound=old` = the single driving loop at one pitch; `--vehicle-sound=top` = the layers by speed over top speed seen, volume held at the file's; `--vehicle-sound-follow=off` = the vehicle's sound placed only at the 0.25 s scans, pulsing while it moves; [SWITCHES.md](SWITCHES.md)).
- **Chunk copies on disk:** Zenith keeps chunks it has drawn in `user://chunk-cache/` and asks the bridge whether each is still current by its change count. The bridge raises a chunk's count to the tick of the change (map setting `f3d-rev-ticks`, on), so reloading a save and playing it differently can't bring back another play's copy (a removed pole standing on as a stick by an inserter). Off: counted by one, as before. Caches from before this (format 1) are dropped once.
- **Zenith-made worlds & freeplay:** Worlds started in Zenith suppress Factorio's freeplay crash-site intro (`set_disable_crashsite`) so joining later with Factorio won't drop a burning ship on your spawn. Pressing `Ctrl+F9` sends your Factorio account username (`pn` from `player-data.json`, override with `--factorio-player`) so Factorio hands over Zenith's character to you.

### Your own dedicated server (`factorio --start-server <save>`)

Factorio's bridge processes packets inside `on_tick`, so a paused dedicated server ignores `hello` packets ("No answer from the bridge"):

1. Enable `factorio-3d-bridge` in the server's `mods/`.
2. Launch Factorio with `--enable-lua-udp 34200`.
3. In `server-settings.json`, set `"auto_pause": false` (and `"auto_pause_when_players_connect": false`).

Check state from RCON in the mod's own Lua context (plain `/c` runs in the level script, not the bridge):

```bash
python3 tools/rcon.py "/c __factorio-3d-bridge__ rcon.print(tostring(game.tick_paused))"
python3 tools/rcon.py /f3d-status
python3 tools/live_check.py    # close Godot client first; supports --only <section>
```

### Space platforms (Space Age)

Build a rocket silo, load a rocket, open the silo (or press `Enter`), and click **Ride** by an orbiting platform—Zenith tracks the full ascent, cargo pod landing, hub occupancy (WASD pans, ghost building works), and **Drop to a planet**. From the **Space map** (top of the remote view's Surfaces panel) you can inspect routes, hazards, and create new platforms.

RCON shortcuts for testing Space Age without building a silo:

```bash
python3 tools/rcon.py /f3d-platform new        # create orbiting starter platform
python3 tools/rcon.py /f3d-platform board 1    # teleport to platform 1
python3 tools/rcon.py /f3d-platform leave      # return to surface
python3 tools/rcon.py /f3d-platform            # list platforms
```

Mock testing flags (`--planet`, `--platform`, `--plat-board`, `--ride`, `--land`, `--auto-launch`) are in [SWITCHES.md](SWITCHES.md#factorio-server-relay--mock-server).

### Watching with the normal game

- **Join with Factorio:** Connect a standard Factorio client to `127.0.0.1:34197` (or the menu-assigned port ~`34501`).
- **`Ctrl+F9` handoff:** In Zenith, `Ctrl+F9` brings up (or launches via `--mp-connect`) your Factorio window attached to the same server. Inside Factorio, `Ctrl+F9` ("Show in Zenith") switches back and minimizes Factorio (Factorio keeps running at 60 UPS while minimized).
- **Starting Zenith from Steam/Factorio:** Set Factorio's Steam launch options to the line copied from **Settings → Other → Copy launch options**:
  ```
  powershell -ExecutionPolicy Bypass -WindowStyle Hidden -File "C:\ProgramData\Zenith\factorio-with-zenith.ps1" %command%
  ```
  Open Zenith once first so it installs the wrapper script into `C:\ProgramData\Zenith`.
- **Modded saves:** Loading a save from the menu links Factorio mods into `server/data/mods`, runs `factorio --sync-mods <save>`, and layers mods enabled in Zenith's Mods window on top (tick **Sync mods with save** or pass `--load-mods=save` to keep strictly the save's mods).

### Several 3D clients on one server

Launch another Zenith client on the same machine and connect to the same bridge port; it automatically binds the next free client port (`34202`–`34208`, up to 8 clients) and receives its own character. A crashed client's character is held for 10 s and reclaimed by a reconnecting client on a new port once the old port goes silent for `>= 4` s.

---

## Server on another PC

Factorio's `--enable-lua-udp` only listens on `127.0.0.1`, so `server/relay.py` (standard-library Python 3.8+) bridges LAN TCP (`34200`) to local UDP sockets on the server host—avoiding UDP fragmentation/drop issues on large `60 KB` bridge datagrams.

1. **On the server PC**, start headless Factorio (`server/run-headless.sh` or `server\run-server.ps1`).
2. **On the same PC**, start the relay:
   ```bash
   python3 server/relay.py                    # LAN/local subnets on TCP 34200
   python3 server/relay.py --rcon-port 34198  # optional: forward RCON for pause/save
   ```
3. **Allow TCP `34200` on your local subnet firewall only** (Windows: `New-NetFirewallRule -DisplayName "Zenith relay" -Direction Inbound -Protocol TCP -LocalPort 34200 -RemoteAddress LocalSubnet -Action Allow`; Linux ufw: `sudo ufw allow from 192.168.1.0/24 to any port 34200 proto tcp`).
4. **On your playing PC**, choose **Multiplayer → Connect to address → `<server-ip>:34200`**, or start Zenith with `-- --factorio-host=<server-ip>` (use `--relay` to test relay framing on `127.0.0.1`). Verify connectivity with `python3 tools/relay_check.py --relay <server-ip>:34200 --reconnect`.

> [!WARNING]
> **Security:** The relay accepts clients without a password (`--allow` restricts to private LAN subnets by default) and grants admin-tier `/cheat` and `/f3d-*` console commands over the relay. **Never** forward TCP `34200` to the public internet or pass `--allow any` on an exposed host.

Note: Your playing PC still needs a matching Factorio install for textures/sounds and local copies of any active mods (`%APPDATA%\Factorio\mods` or `--factorio-mods=<dir>`). On Linux relay hosts with busy bases, raise the UDP buffer cap if warned: `sudo sysctl -w net.core.rmem_max=8388608`. Relay CLI options (`--port`, `--host`, `--bridge-port`, `--allow`, `--rcon-port`, `--max-clients`, `--timeout`, `--keep`, `--max-buffer`, `--no-mux`, `--log`, `-v`) are detailed in [SWITCHES.md](SWITCHES.md#factorio-server-relay--mock-server).

---

## Single-player (hybrid mode)

Run Zenith directly alongside your normal Factorio window (played on Windows with Factorio 2.1.24; less battle-tested than headless server mode):

1. Copy or link `mod/factorio-3d-bridge` into `%APPDATA%\Factorio\mods` (Windows) or `~/.factorio/mods` (Linux).
2. Add `--enable-lua-udp 34200` to Factorio's launch options.
3. Load a save in Factorio, then start Zenith → **Single player → Single-player (hybrid) → Connect** (`127.0.0.1:34200`).

Factorio's own UI and Zenith's 3D screens/quickbar share your character. Run `/f3d-selftest` in Factorio's console (`~`) to verify permissions, aim, quickbar, and UDP replies.

---

### What the bridge costs

Moved to [SWITCHES.md](SWITCHES.md#what-the-bridge-costs) (includes `/f3d-perf` and `/f3d-bs` switch tables).

## Client controls

Moved to [SWITCHES.md](SWITCHES.md#client-controls).

## Add-ons

Moved to [SWITCHES.md](SWITCHES.md#add-ons).

## VR (experimental)

Moved to [SWITCHES.md](SWITCHES.md#vr-experimental).

## Sky and clouds

Moved to [SWITCHES.md](SWITCHES.md#sky-and-clouds).

## Looks

Moved to [SWITCHES.md](SWITCHES.md#looks).

## Decoratives

Moved to [SWITCHES.md](SWITCHES.md#decoratives).

## Trees and rocks

Moved to [SWITCHES.md](SWITCHES.md#trees-and-rocks).

## Creatures' skins

Moved to [SWITCHES.md](SWITCHES.md#creatures-skins).

## Chunk streaming: the view's direction, the area cache

Moved to [SWITCHES.md](SWITCHES.md#chunk-streaming-the-views-direction-the-area-cache).

## Mod settings

Moved to [SWITCHES.md](SWITCHES.md#mod-settings).

## Troubleshooting

Moved to [TROUBLESHOOTING.md](TROUBLESHOOTING.md#troubleshooting).

## Upscaling

Settings > Graphics > Upscaling (`graphics.upscaler`, `--upscaler=` for one run): Bilinear, FSR 1.0 and FSR 2.2
(Temporal, the default) as before, plus **AMD FSR 4.1** (`fsr4`, aliases `fsr4.x`, `amd`; Radeon RX 6000 or newer), **AMD FSR 3.1** (`fsr3`, alias
`fsr3.x`; any GPU), **NVIDIA DLSS** (`dlss`) and **Automatic** (`auto`: DLSS on an RTX card on Direct3D 12 once the
player has said yes to NVIDIA's updater, below, else FSR 4.1 on a supported Radeon, else FSR 3.1, else FSR 2.2).
The vendor entries need a Zenith build with the engine hook (Windows exported with our patched template,
below) and the vendors' runtime in `vendor/` beside
`Zenith.exe` (AMD: `vendor/amd/amd_fidelityfx_loader_dx12.dll`, `amd_fidelityfx_upscaler_dx12.dll`, AMD's `license.md`);
without them they are greyed out with the reason ("Not in this build", "Needs Direct3D
12 (Graphics > Renderer)", "Needs an NVIDIA RTX graphics card", "Needs an AMD Radeon RX 6000 or newer"), and a saved
`fsr4`/`fsr3`/`dlss` that can't run draws with FSR 2.2 for the run (a saved `fsr4` or `dlss` draws with FSR 3.1 when
that can run) without changing the saved choice (the log says so once; with `--upscaler=` the start's log also says
which upscaler draws). **Upscaling quality** (Native AA 100%, Quality 67%, Balanced 59%, Performance 50%, Ultra
Performance 33%, Custom) sets Game render scaling for the vendor entries; it saves nothing of its own.

**Resolution is the real size** (`alt/resolution-fix`): in full screen (borderless or exclusive) it is the monitor's
own, shown greyed ("Full screen uses the monitor's resolution", as Factorio has no resolution of its own there) and
saved as that size; the 3D picture's size comes from Game render scaling and the upscaler's quality alone (DLSS
Quality on a 4K monitor draws 2560 × 1440, not a 1080p Resolution's half of it). In a window it is the window's size:
picking one resizes the window (one as large as the screen's room maximises it), and a window resized or maximised
by hand updates the row and the saved value (a moment after the drag); coming back from full screen restores the
window as it was before (the default window stays the default, not maximised). Beside Game render scaling Settings shows the size really drawn, e.g. "Draws 2560 × 1440
(67%)", and DLSS's own size for its mode when it draws ("NVIDIA DLSS draws 1280 × 720 (33%)" at Ultra Performance on
4K). Once, a full-screen Resolution saved before is dropped (Game render scaling stays the player's).
`--fullscreen-resolution=old` keeps the old behaviour: in full screen a Resolution below the monitor's scales the 3D
picture down (multiplying Game render scaling and the upscaler's quality, so DLSS Quality at 1080p on 4K drew as
Ultra Performance), the full-screen list offers the common sizes below the monitor's, a window resized by hand
leaves the setting as it was, and the saved file isn't changed.

**AMD FSR 4.1 / 3.1** draw through the engine hook with AMD's own runtime (FSR SDK 2.4.0, `ZenithFsrUpscaler`,
`client/scripts/menu/fsr_host.gd`): the window goes to the hook's custom scaling mode, AMD's context is made on Godot's
Direct3D 12 device and its dispatch recorded into Godot's command list (colour, depth, motion vectors, jitter, reset,
camera, frame time; AMD's own exposure; Upscaler sharpness as AMD's sharpness). If AMD's context can't be made or
nothing is drawn in the first frames, the log says why and FSR 2.2 draws for the rest of the run. Switches:

| Switch | Effect |
| --- | --- |
| `--vendor-dir=<dir>` | the folder holding `amd/` (as a download's `vendor/`); `none`: no vendor upscalers. Default: `vendor/` beside the program, else (a project run, not an export) the main checkout's git-ignored `art-src/vendor-runtimes` (`tools/release/fetch_vendor_runtimes.py`) |
| `--fsr-driver-version=on` | let AMD's driver supply a newer FSR than `vendor/amd`'s; off (default): pinned to the shipped FSR 4.1.2 / 3.1.6 (the log says which version runs, once) |
| `--fsr-debug` | AMD's input checks on (its messages go to the log) |
| `--fsr-auto-exposure=off` | AMD FSR 3.1/4.1 with a fixed exposure as Godot's FSR 2.2 has (default: AMD's own exposure reduction; `off` only made the Second PC's picture brighter and did not cure the smearing at 0.5) |
| `--fsr-reactive=off` | AMD FSR 3.1/4.1 without Godot's reactive mask. Default: the colour buffer's alpha (what belt_reactive.gdshader and the looks write for FSR 2.2) is copied by `motion_fill.cpp` into a render-size R8 texture, clamped to 0.9 as Godot's FSR 2.2 does, and handed over as FSR's reactive mask; without it fast UV-scrolling belts and their items smear at render scales below 1 (alt/fsr31-q). The log line `Upscaling: AMD FSR settings: ...` lists every effective FSR switch |
| `--fsr-reactive-max=<0..1>` | The reactive mask's ceiling for AMD FSR 3.1/4.1 (default 0.5; Godot's FSR 2.2 uses 0.9 but FSR 3.1 reacts harder to the same mask: at 0.9 belt items and edges speckled on the real save, 0.3 and 0.5 are as smooth as FSR 2.2, 1.0 is blurrier). `0.9` = the first version |
| `--fsr-exp=<bits>` | Window A/B for AMD FSR (alt/fsr31-q): 1 = motionVectorScale of the output size, 2 = jitter negated, 4 = jitter y negated, 8 = motion vector scale negated, 16 = no RCAS sharpening, 128 = without the HDR flag, 256 = log the formats, jitter and camera values of the first 6 dispatches (`AMD FSR inputs:`) (add the bits; 16 and 128 changed little); on the desktop 2 and 4 made the picture much worse, 1 and the default alike |
| `--fsr-barriers=direct` | Direct3D 12 with enhanced barriers: hand Godot's texture layouts to AMD as states, instead of moving them through COMMON around AMD's dispatch (the default); a fallback for the window test |
| `--upscaler-mv=raw` | AMD FSR 3.1/4.1 and NVIDIA DLSS get Godot's velocity buffer as it is (before `alt/upscaler-fix`). Default: the pixels Godot's motion pass leaves at (-1, -1), everything that didn't move, are first derived from depth and the camera's reprojection in a small compute pass, as Godot's own FSR 2.2 does in its shaders (`client/native/upscalers/src/motion_fill.*`); without it most of the screen blurs and flickers |

The capability checks can come from an optional GDExtension, `client/native/upscalers/` (`ZenithUpscalerCaps`,
its own `upscalers.windows.template_release.x86_64.dll` in `client/native/bin/`, never part of belt_sim). Build it
with `client/native/upscalers/build.bat` (MSVC and godot-cpp as for belt_sim; `godot_cpp=<dir>` for a godot-cpp
elsewhere); no DLL is committed. `tools/release/package.py` puts `upscalers.gdextension` and the DLL beside
`Zenith.exe` in the Windows download when the DLL is in `client/native/bin/` (it prints "upscalers library: in the
download" or "not in it"), and stops with an error when `--windows-template` or `--vendor-runtimes` is given without
it; the download's `BUILD.json` records `template` (`official` or `our build: <BUILD.txt's first line>`) and `vendor`
(`none`, `amd`, `amd+nvidia`). AMD FSR needs AMD FSR SDK 2.4.0's API headers (MIT) at build time, as AMD lays
them out (`Kits/FidelityFX/api/include`, `Kits/FidelityFX/upscalers/include`): `ffx_sdk=<dir>`, by default
`art-src/vendor-runtimes/amd/fsr-sdk-2.4.0` in this checkout or a folder above it (git-ignored, never committed;
fetched from AMD's GitHub at tag `v2.4.0`). Without them the library still builds and `ZenithFsrUpscaler` says it was
built without AMD's SDK; AMD's DLLs are loaded at run time (`LoadLibrary`), never linked. Without it `client/scripts/menu/upscalers.gd` asks the same things itself and
Zenith runs the same. The engine hook is "yes" only on Godot built with Zenith's patches
([tools/godot-patches/4.7.2](../tools/godot-patches/4.7.2/README.md): `ViewportUpscaler`,
`RenderingDevice.native_callback_add`, `RenderData.get_upscale_inputs`), "no" on stock Godot; the library's
`ZenithHookUpscaler` is a do-nothing upscaler (a plain D3D12 copy) that proves the hook in
`tools/godot/hook_window_test.ps1` and isn't used by Zenith itself; `tools/godot/fsr_window_test.ps1` does the same for
AMD FSR (`-Version 3.1|4.1`, `-FsrDebug`, `-DirectBarriers`, `-HeadlessOnly`; a window under the D3D12 debug layer, run
only when nobody is at the PC). Test: `client/tests/upscalers_test.gd` (in `tools/check.py`).

### NVIDIA DLSS (step 7)

**NVIDIA DLSS** draws through the engine hook with Zenith's own build of NVIDIA Streamline (MIT source, v2.14.16,
patched so Streamline itself never starts NVIDIA's updater or loads downloaded plugins: [tools/dlss](../tools/dlss/README.md))
and NVIDIA's own `nvngx_dlss.dll`, which Zenith never downloads, ships or updates. **Not merged:** NVIDIA's driver NGX
runtime starts its own `nvngx_update.exe -api update ... -bootstrap` (seen connecting out on port 443) the moment
DLSS asks NGX anything, whatever Streamline does (`tools/dlss/sl_init_probe.ps1` shows it); the owner chose to
ask the player first (below). It runs when all of these hold: our
patched Godot on Direct3D 12, an NVIDIA RTX card, the upscalers DLL built with Streamline's headers (`build.bat`
finds the git-ignored `art-src/vendor-runtimes/streamline/v2.14.16`, or `sl_sdk=<dir>`), and in `vendor/nvidia/`
beside `Zenith.exe` (or `<dir>/nvidia` for `--vendor-dir=<dir>`; `--vendor-dir=none` turns vendor upscalers off; a
project run also looks in the main checkout's `art-src/vendor-runtimes/nvidia`):
`sl.interposer.dll`, `sl.common.dll`, `sl.dlss.dll` and `zenith-sl-manifest.txt` from
`tools/dlss/build_streamline.ps1`, and `nvngx_dlss.dll` from github.com/NVIDIA/DLSS (release v310.9.16,
`lib/Windows_x86_64/rel/`). Zenith loads our three DLLs only when their SHA-256s match the manifest and NVIDIA's
DLL only when NVIDIA signed it; otherwise the entry is greyed "NVIDIA's DLSS files aren't installed (vendor/nvidia/)"
(reasons in order: not in this build, needs an RTX card, files, needs Direct3D 12) and a saved `dlss` draws with
FSR 2.2. If DLSS fails at run time (Streamline can't start, nothing drawn in 120 frames) the run goes back to FSR 2.2
and the log says why. Upscaling quality picks the DLSS mode (Native AA = DLAA, Quality, Balanced, Performance, Ultra
Performance; Custom by the scale); Upscaler sharpness is greyed (DLSS has no sharpening). Switches for the window
test: `--dlss-jitter=flip|flip-y` (jitter sign), `--dlss-barriers=direct` (hand Godot's enhanced-barrier layouts over
as states instead of the COMMON bridge), `--upscaler-mv=raw` (above). DLSS draws at its mode's own render size:
Streamline makes DLSS's feature at the mode's optimal size and DLSS drew black while upscaling (perhaps for a larger
render size: unconfirmed until a window test), so a preset's scale is fitted to DLSS's optimal size on both axes as
Godot draws it (Quality's 0.67 becomes DLSS's 2/3), never above it; a Custom scale may go up to the maximum of DLSS's
range when DLSS reports one above its optimal, and Settings shows "NVIDIA DLSS draws W × H (n%)" beside Game render
scaling (the size it really draws). Frames above DLSS's range are skipped at most 60 in a row, then drawn anyway; below its
minimum they are only logged. The log says "NVIDIA DLSS: mode .., WxH -> WxH (DLSS's optimal .., range ..)" and
Streamline's own warnings as "NVIDIA DLSS (Streamline) warning: ..."; `--dlss-fit=off` draws at the scale as asked
(before `alt/upscaler-fix`). Native side: `ZenithDlssUpscaler` (`client/native/upscalers/src/dlss_*`);
GDScript: `client/scripts/menu/dlss_host.gd`. Window test (not run yet, RTX card): `tools/godot/dlss_window_test.ps1`.

**The player's OK first (`alt/dlss-s7c`, the owner's decision: no hidden traffic).** Because NVIDIA's driver starts its
updater whenever DLSS starts and Zenith can't turn it off, DLSS stays off until the player says yes. Picking NVIDIA
DLSS (or Automatic where it would pick DLSS) opens a prompt that says so in plain words ("Use DLSS" / "Cancel";
Cancel and Esc keep the previous choice). The answer is saved as `[graphics] dlss_consent` (default `false`); a row
"NVIDIA updater: allowed" with **Withdraw** under Upscaling clears it and turns DLSS off at once. Before the OK
nothing of Streamline or NVIDIA's is loaded or asked anything: the capability check only looks whether the files are
in `vendor/nvidia/` and at Godot's adapter name/vendor (`upscalers.gd`, `dlss_host.gd`; the log says "NVIDIA DLSS waits
for the player's OK ..."); a saved `dlss` or `--upscaler=dlss` draws with FSR 3.1 / 2.2, the entry's reason "Needs your
OK for NVIDIA's updater" (after the build, card, files and renderer reasons); Automatic skips DLSS.

| Switch | Effect |
| --- | --- |
| `--dlss-consent=yes` | the player's OK for this run only, nothing saved (tests, scripted runs; also needed with `--upscaler=dlss` on a settings file without the OK) |
| `--dlss-consent=no` | no OK for this run, whatever the settings file says |

Proof (headless, our build): `tools/dlss/consent_proof.ps1 -Godot <our godot.exe>` starts Zenith twice with
`--vendor-dir` and `--upscaler=dlss` on a settings file of its own, watching the process's modules and every
`nvngx_update.exe`: without the OK no `sl.*.dll` / `nvngx*.dll` and no updater; with `--dlss-consent=yes`
`sl.interposer.dll` loads (headless has no device, so no `slInit`). Tests: `upscalers_test.gd` (consent, Automatic,
fallbacks, withdraw, `ZenithDlssUpscaler.ngx_modules_loaded` empty before the OK), `ui_test --only=_antialiasing_look`
(the prompt, Cancel, Use DLSS, Withdraw).

## The native belt simulation (optional)

Moved to [COMMANDS-TESTS.md](COMMANDS-TESTS.md#the-native-belt-simulation-optional).

### Zenith's job threads (`--job-pool`, `--model-make`)

With the native library, model reads (buildings' and items' .glb), the model picture cache's trim and remnants run on Zenith's own job threads
(`JobPoolNative`, clamp(logical cores - 4, 1, 6) of them) instead of Godot's WorkerThreadPool, which the render
thread also takes tasks from while it waits; and a read model is made on the main thread a step a frame (surfaces,
moving parts, the rest) within the `models` share of the frame budget. `--job-pool=off` and `--model-make=whole`
put each back as before; `--job-pool=<n>` sets the threads. Far chunks' gather over their kept lists runs in C++
as a job there too, with their bakes and merges (`--far-gather=main`: GDScript on the main thread and
WorkerThreadPool as before, `=native`: the C++ on the main thread; with fewer than two job threads bakes and merges
stay on WorkerThreadPool). Far chunks' merged meshes are kept in memory (disk with `--far-merge-cache=disk`)
(`user://far-merge-cache/`) and shown again when an unchanged chunk goes far again (`--far-merge-cache=off` as
before, `=memory` memory only). Details in [SWITCHES.md](SWITCHES.md).

Item models read on the job pool too, the built-in items' imported scenes included (each item drawn as its card
until its model is in): `--item-scenes-later=off` reads those scenes on the main thread when first seen, as before;
`=old` also ignores the built-in items' .glb files that exports now ship beside the scenes.

### Resting inserter arms and the decoratives' cull while walking (`--rest-arms-job`, `--decor-cull`)

With the native library a chunk's resting inserter arms are worked out in one `InserterArmsNative` call (its index
walked in C++, its arms posed from rows kept per model), and the decoratives look again only at the chunks whose
distance band the character may have crossed, not every chunk each half tile. `--rest-arms-job=off` and
`--decor-cull=old` put each back as before (the same arms and decoratives shown). Details in [SWITCHES.md](SWITCHES.md).
A chunk's first build reads its records once on the main thread and makes their rows (shape templates moved into place,
record caches) on a job thread, then merges them into the build's lists; its packing job runs there too
(`--build-walk-worker=on`, off by default; it needs the native job threads). Off walks every record on the main thread and packs on
WorkerThreadPool, as before.

## Commands for models, releases and the UI reference

Moved to [COMMANDS-TESTS.md](COMMANDS-TESTS.md#commands-for-models-releases-and-the-ui-reference).

## Building Godot's Windows template (optional)

Zenith's Windows download can be exported with a Godot 4.7.2 release template built from Godot's source
(with Zenith's upscaler hook patches, the base for FSR 4 / DLSS) instead of the official one. Nothing changes
unless you ask for it:

```powershell
powershell -ExecutionPolicy Bypass -File tools\godot\build_template.ps1   # clang-cl + .venv scons, into art-src\godot-build\
powershell -ExecutionPolicy Bypass -File tools\godot\build_template.ps1 -Compiler msvc   # the MSVC build as before (out\4.7.2\)
powershell -ExecutionPolicy Bypass -File tools\godot\build_template.ps1 -Optional 0005   # + optional patch 0005 (render thread takes no low-priority pool tasks), into out\4.7.2-clang-0005\ (-DryRun: list only)
python tools\release\package.py --windows-template "art-src\godot-build\out\4.7.2-clang\windows_release_x86_64.exe"
```

The script checks the pinned tag's commit, applies `tools/godot-patches/4.7.2/*.patch`, builds with D3D12 and
Vulkan at below-normal priority leaving 8 GB RAM free, and trims source paths from the binary.
Optional patches (`tools/godot-patches/4.7.2-optional/`, off by default) only go in with `-Optional`, into an out
folder of their own, so the default template stays as it was.
`--windows-template` sets the Windows preset's `custom_template/release` for that export alone
(`export_presets.cfg` put back after, so no build path is committed); without it the official template is
used as before. Detail: [tools/godot/README.md](../tools/godot/README.md).

### Shader versions compiled

Zenith compiles only the versions of each 3D shader it uses: no VR (two-eye) versions (`--xr-mode on` turns them
on for a VR run) and, on Zenith's Godot (`tools/godot-patches/4.7.2/0004`, project setting
`rendering/shader_compiler/disabled_scene_variants=15`), no lightmap/VoxelGI/GI-bake/SDFGI versions: 14 of 50
(Godot's official engine ignores the setting and compiles 28). `-- --shader-variants=all` writes Godot's stock
values into `user://engine.cfg` for the next start (every version, as before 0.3.2), for add-ons using those
features. Detail: [SWITCHES.md](SWITCHES.md).

### Shaders baked at export (trial, default off)

`python tools\release\package.py --shader-baker` turns on Godot's export-time shader baker (Godot 4.5+, the preset
option `shader_baker/enabled`) for that export alone (`export_presets.cfg` and `project.godot` put back after).
Godot then compiles its own shaders and the exported materials' shaders for the platform's driver (D3D12 on
Windows, Vulkan on Linux) into the pck, so a player's first start skips that compile. Shaders of materials made
in code, add-ons' and mods' shaders, and Vulkan on Windows are still compiled on the player's PC; macOS (Metal)
can't be baked from Windows. The baker needs a real renderer, so this export runs Godot's editor in a window
(muted) instead of headless. `BUILD.json` says `"shaders": "baked"` or `"runtime"`. Without the flag: as before.

### Vendor runtimes (AMD FSR) in the Windows download

AMD's signed FSR runtime libraries are not in git. A release carries them in `vendor/amd/` only when you ask:

```powershell
python tools\release\fetch_vendor_runtimes.py     # AMD FSR SDK 2.4.0 from AMD's GitHub release (~250 MB), SHA-256 checked, into art-src\vendor-runtimes\amd\ (git-ignored); offline when already there; --check only reports
python tools\release\package.py --vendor-runtimes art-src\vendor-runtimes   # default none
```

The Windows x86_64 zip then gets `vendor/amd/` (`amd_fidelityfx_loader_dx12.dll`, `amd_fidelityfx_upscaler_dx12.dll` and AMD's
`license.md`); other platforms and source archives never do, and `leak_scan.py` fails any zip that breaks that, that holds AMD's
DLLs without `license.md` (or the reverse), or that holds `vendor/nvidia/` without `--ship-nvidia` (below).
Turning it on for a release is the owner's choice: add `--vendor-runtimes art-src\vendor-runtimes` to that release's `package.py` command.

`--ship-nvidia` (default off, needs `--vendor-runtimes <dir>`) also copies Zenith's own Streamline build from
`<dir>/streamline-built/` (`tools/dlss/build_streamline.ps1`: `sl.interposer.dll`, `sl.common.dll`, `sl.dlss.dll`,
`zenith-sl-manifest.txt`; each DLL's SHA-256 checked against the manifest) into the Windows x86_64 zip's
`vendor/nvidia/`, and its `BUILD.json` says `"vendor": "amd+nvidia"`. `leak_scan.py` lets `vendor/nvidia/` through only
in a Windows x86_64 zip whose top `BUILD.json` says so AND when the scan is run with `--allow-nvidia` (the yes at
scan time; `package.py`'s own check passes its `--ship-nvidia`), and then exactly those four files; NVIDIA's own `nvngx_dlss.dll`
is never shipped (the player downloads it) and fails the scan. Without the flag, no NVIDIA file, as before. Shipping
NVIDIA's is the owner's decision (licensing and NVIDIA's terms, not yet settled).

## Tests

### Belts in game (`tools/belt_truth.py`)

`python tools/belt_truth.py` is the in-game belt test: a scratch headless Factorio 2.1 (its own data folder, ports 36900 UDP / 36901 game / 36902 RCON, the client's UDP on 36902) builds a test track on a fresh flat map (packed straight rows of every tier with one kind, mixed kinds and stacks, two closed loops, a splitter, side-loads, an underground, a sparse lane, a stop-and-go lane), the checkout's client joins in a window (muted, 1920x1080 (`--window`; 1280x720 before, 1600x900 before that), the client and the server at normal priority (`--priority below` stuttered the game), the client capped at `--fps-cap 60` with V-Sync off (`--vsync on` = before; with both the frames came in pairs of about 5 and 28 ms); at 60 frames a game second backward steps, set-backs and spread are measured on yellow and red belts and shown unmeasured on blue and turbo (`--fps-cap 120` measures every tier), '-' where none are, a fresh settings file in the run folder, the camera 16 tiles high straight down over each station, the test's low look: Low preset graphics, no decoratives or grass, no add-ons, belts, items and the belt item distance as default; `--profile shipped` for the release's look; the client's `[profile]` line is printed), and for each station the game records every item on every lane every tick while the client logs what it draws every frame (`--belt-truth-log=<file>`: the instances as the shader places them from the uploaded pages, `--belt-truth-rect`, `--belt-truth-cmd` for screenshots, bursts and live switches; the simulation's lane rewrites from `BeltSimNative.take_rewrites`). It prints a table per region (drawn share, holes, phantoms, backward steps, set-backs, speed spread, lag, rewrites, bs KB/s, the game's UPS average/slowest second and the client's fps average/1% low) and PASS/FAIL (exit code), or INVALID (exit 2, no verdict) when the run lagged: the game under 59 UPS on average over the measured window, or more than 1% of the client's frames slower than 1.25x the cap's frame time (a lagging run desyncs the client and counts the harness's own holes; `--compare` with an invalid side is INVALID; `--recorder off` and `--client-log frames` measure a run without the game's recorder or the client's item log; `--affinity 4` runs server and client on 4 CPUs as a stand-in for the Second PC; `--truth-every n` is an experiment whose runs are INVALID). Each station waits until the client says its view has loaded (`--settle-mode loaded`: the bridge's belt load over, no chunk in view undrawn, a draw job applied; `--settle-min`, `--first-load-max`; `fixed` = the old fixed settle), and a worktree without `client/.godot` is imported first, with screenshots, bursts and the worst hole plotted under `art-src/alt/runs/belt-truth/`. `--compare "<switches A>" "<switches B>"` runs both; `--toggle "<t>:<bridge|client>:<name>=<value>"` turns a switch during one run and reports each segment; `--save <copy> --at x,y` runs a real base; `--keep-stream` keeps the datagrams (the client's `--belt-record=<file>`) and `--replay <stream.bin>` plays them into a windowed client with no server (no game truth: drawn gaps, backward steps and rewrites only); `--analyze <run>` reports a kept run. It takes `art-src/alt/runs/window.lock`. The process for belt work: skill `belt-work`, docs/leads/belts.md.

**Fixtures (record once, replay as often as wanted):** `python tools/belt_truth.py --record <name or folder> [--seconds 90] [--force]` is one live run (scratch ports 37600-37602, `--port-base`; lock id `belt-fixture`, `--lock-id`) that keeps everything under git-ignored `art-src/belt-fixtures/<name>/`: what the bridge sent (`stream.bin`), the frame each datagram was handed to the client on and every frame's delta (`stream.bin.frames`, the client's `--belt-record`), the belt draw job's start and apply frames and ticks (`stream.bin.jobs`), what the client sent (`stream.bin.sends.jsonl`, hello and bfar whole), the game's items on every lane in view every tick (`bt_<station>_truth.jsonl.gz`, the recorder's delta format: only the lines that changed, so the game stays near 60 UPS), the settings file, switches, profile line, the bridge's `/f3d-bs` and `/f3d-perf` states, the mod's and client's commits and a hash of the mod's files, the save's name and size, the UPS while recorded (marked slow under 55) and the live run's own table. Presets: `bus-stand` (the bus at -62,-26), `bus-walk` (walking x -100..-40 along it), `bus-splitters` (-90,-18), all 90 s on a copy of the standard save `server/saves/Zenith Test Nauvis.zip` (`--save standard`; `Zenith Test.zip` where it is missing), and `track` (the built track, 7 stations A,W,L,S,U,D,M x 12 s). `python tools/belt_truth.py --fixture <name> [--client-arg=<switch>] [--repeat 3] [--compare "A" "B"] [--toggle "<t>:client:<name>=<value>"]` replays it into a windowed client with no server (`--belt-replay=<stream.bin>`, Godot's `--fixed-fps 60`: every datagram on its recorded frame, every frame with its recorded delta, held to the recorded pace, the belt draw job applied on its recorded frame with its recorded ticks: the job lockstep, `--belt-replay-lockstep=off` = as live, with which replays of one fixture varied) and scores what is drawn against the recorded game with the same table and gates; toggles and screenshots go in on game ticks (`--belt-truth-cmd`'s `at <tick> <command>`), `--repeat` prints the spread, and the live table of the same recording is printed beside it. A fixture judges the client only (its simulation, corrections and drawing): it warns when the working tree's bridge mod differs from the recording's, refuses `--bridge` and bridge toggles, gives INVALID (exit 2) when the client asks the bridge for another stream than the recorded client (hello's capabilities, bfar's far square), and counts what the client sent by type against the live client, warning about belt re-reads past the recorded client's (a replay answers nothing). `--compare` on a fixture marks with `*` the numbers B moved past A's own spread. A replay is measured at the recorded frames (recorded deltas), not its own, so its window is capped at 30 fps (`--fps-cap`; raised only to keep a replay under 8 minutes) with every measure intact; fixtures are recorded at the live default (60), and only from a valid run (`--allow-invalid` keeps one marked; its replays are INVALID). `--fixtures` lists them. `--truth-format delta` gives a live run the cheaper recorder too (default `full`).

**The belt truth test's yardstick (coherent motion, clips, repeats, the owner's set):** `--gate new` (the default) judges full-lane regions (the track's packed rows and a `--save` region) by coherent motion on top of their drawn share and holes: any split-motion event, group vanish, backward step or rewrite of an untouched lane, or more than 0.5% of moving items drawn frozen (0 on packed rows) is a FAIL (`--gate old` = the gates before). Station Z (`--stations Z`, not in the default list) is the owner's video of items vanishing: a closed yellow loop with a splitter and two T junctions, the client Z-dropping 40 single circuits through its own Z path (`--belt-truth-cmd`'s `zdrop`), gated as a "lone" region: no lone item vanishing (nothing of its kind drawn within 1 tile for 10+ ticks after it was drawn) and none first drawn over 45 ticks after the game had it. Each station saves a `clip_<station>.mp4` of the client's window (`--clip-s 15`, 0 = none, `--clip-fps 30`; ffmpeg 8's gfxcapture of the window by its handle, so only that window is captured, also behind others; below-normal priority), and `--compare` writes `clip_<station>_AB.mp4` (A left, B right). `--repeat n` on a live run or a live `--compare` runs each side n times (alternating) and prints the median [min..max] of each metric, B marked "no change" inside A's range, else better / WORSE. `--preset owner-try` takes the owner's launcher (`art-src/launch/zenith-main-try.cmd`: its client switches, its `--bridge-bs` options as `--bridge`), at `--window 2560x1440` and `--profile shipped` unless given (also for `--record`, e.g. `--record bus-stand-owner --save standard --at -62,-26 --preset owner-try`).

### Other tests

Moved to [COMMANDS-TESTS.md](COMMANDS-TESTS.md#tests). The long stress soak (`tools/bench/soak/soak.py`, Windows: the real client
in a window, muted, against a copy of a save on headless Factorio, phase after phase for hours; every frame, the client's spike
log, both processes' memory and the server's UPS; stops at 3 GB free RAM) and its summary (`analyze.py`) are listed there too.

### Test runs as shipped (`tools/test_profile.py`)

A release ships the Zenith model pack and the release's add-ons, all on; a source run gets neither unless told (a
worktree has no `models/`, add-ons load only with `--addons=`). `python tools/test_profile.py --args` prints the client
arguments for a measured run "as shipped": `--models-dir=` (the checkout's `models/`, else `ZENITH_MODELS_DIR`, the
git-ignored `art-src/test-profile.json`'s `models_dir`, else the main checkout's; when a checkout's or main checkout's
`models/` is the main checkout's own and holds `Zenith.zip` plus extra packs or files such as `Cozy`, `GrimIndustrial`, or other zips,
(a worktree's own `models/` is used as it is, extras listed as `+N other file(s)`) `test_profile.py` isolates `Zenith.zip` via hard link, or copy on `OSError`, into
`<main checkout>/art-src/test-profile/models-zenith/` refreshed on size/mtime change and names the excluded entries in
the profile line (`excluded packs:` shows only when it isolated); set `ZENITH_TEST_EXTRA_PACKS=1` to keep the full `models/` folder with all packs, while explicit
`ZENITH_MODELS_DIR` and `config["models_dir"]` are always used unchanged), `--pack-cache=` (one unpacked copy of
the pack for every profile run, `<main checkout>/art-src/test-profile/model-packs` unless `ZENITH_PACK_CACHE` or the
config's `pack_cache` says otherwise, so a run with a fresh user folder unpacks nothing) and `--addons=` (package.py's
`BUNDLED` add-ons that are on, each from `ZENITH_ADDON_DIRS`, the config's `addons` `{id: folder}`, else its clone beside
the main checkout named after its Zenith-3D-Team repo (`<main checkout>/../Zenith-Cinematic-Shaders`), else the
checkout's own `addons-src/<id>`; an older checkout under test still gives its in-repo add-ons from its own
`IN_REPO_ADDONS`, as before). `--addon-dir <id>` prints one add-on's folder (what the tests use too:
`client/tests/addon_sources.gd`, which prints `SKIP: add-on <id> not found ...` and skips that part when none has it,
or fails it with `ZENITH_REQUIRE_ADDONS=1`; `ZENITH_ADDON_ONLY_ENV=1` looks in `ZENITH_ADDON_DIRS` alone).
`python tools/fetch_addons.py <dir>` fetches the pinned release zips into `<dir>/<id>/` for a run with no clones (CI). Give it a fresh settings file
(`--settings-file <path>`) for a new player's look and model choices. `--line` prints one line with versions and commits,
`--json` everything; a missing part says "incomplete: no ..." and never fails unless `--require-full`. `--profile bare`
(or `ZENITH_TEST_PROFILE=bare` as the default) gives the Zenith pack and `--no-addons` (owner: every test runs with the Zenith pack, always; before, bare was `--no-custom-models --no-addons` and dropped it); `--profile builtin` is that old bare and needs `--allow-no-zenith-pack` (packaging tests only). A tool stops before starting the client when the pack isn't found, and `walk_bench.py` and `belt_truth.py` fail a run whose client `[profile]` line doesn't list Zenith (`require_zenith_in_log`). The client prints what it ran with
as one `[profile]` line once its add-ons have started (packs with model counts, add-ons with versions, look), also the
stutter probe's JSON `setup`. check.py's Godot tests stay bare piece tests; `render_sync_check --run` starts the client as
shipped and fails on a script error or an add-on that did not start. CI has no pack or add-on clones: "incomplete"
(unless it fetched the add-ons with `tools/fetch_addons.py`).
A checkout's own `models/` keeps the user folder's unpacked copy (no shared `--pack-cache`), so a copied zip and the
main checkout's never remove each other's copy.

The client prints one line when it quits and why: `[quit] <reason>; uptime 12.3 s; game joined: yes|no` (`menu/quit_trace.gd`; a close request, menu Exit, in-game Quit, boot screen Cancel, perf test, shader-refresh restart; a quit nobody named, such as a test's own `get_tree().quit()`, prints `tree left with no recorded reason` from Bridge's `_exit_tree`). No line at all means a hard crash or a kill (the exit guard prints its own `[quit] shutdown still running`). `walk_bench.py` keeps the client's exit code and last 20 log lines in `summary.json` (`run.client_exit_code`, `run.client_last_lines`) when the client ends before the walk is done.

`tools/bench/walk_bench.py` measures the bus walk as a player has it (route `fast`, no capture, dump or screenshots,
`--profile`, `--render-thread separate|safe`, `--camera`, `--view window|4k-dlss`, `--exe <Zenith.exe>` for an
exported build): frame / main-thread / render-wait p50-p99, the render thread's lag, the 100-300 ms stalls and the
worst frames' parts, `summary.json` in its run folder (tools/bench/README.md). The stutter probe reads nothing of the
renderer's on the main thread with the render thread on its own (`--probe-render-reads=old` = as before), and
`render_sync_check.py --static` also lists material copies made with `duplicate()` on play-time scripts (`--strict`
fails on them).
Flying the camera (cam-spike F0): `walk_bench.py --route fly --mock --headless [--fly-speed 128]` flies the camera as the
Cinematic camera's free camera does (level, a climb to 300 tiles, a half-turn, a 1,500-tile blend, the glide back, a
400-tile cut, the hand-back) over `mock_server.py --busy` without a window or Factorio, and prints a table by leg
(scripts p50-p99, camera speed, cuts, level switches, cross-fades, surfaces and MultiMesh nodes a second); without
`--headless` it opens a window (renderer waits too). The spike log's lines end with the camera's part (`cam <mode>
<tiles/s> [cut]`, pipelines compiled, the main thread's `cpu` ms beside the wall ms; `--spike-cam=off`). Camera cuts:
`--cut-detect=old` (a cut at any 32-tile frame step), `--cut-settle=whole` (a cut settles every chunk at once),
`--lod-snap-motion=flat` (fades while climbing/zooming, no fade cap) give the behaviour before (docs/SWITCHES.md).

The measured tools run as shipped by default too, each with `--profile shipped|bare` / `--bare`, printing the profile
line and keeping it in its results: `tools/bench/compare_builds.py` (checkout builds; fresh settings each run for both
builds, `--settings owner` = the client's own as before), `hybrid_cost.py`, `mem_ab.py` (`--profile old` = its earlier
three add-ons, no pack), `soak/soak.py` (its driver beside the profile's add-ons; `--dry-run` shows the command),
`tools/quit_soak.py`, `belt_view_check.py`, `belt_walk_check.py` and `belt_sim_suite.py` (live and walk). `run_matrix.ps1`,
the in-client Performance test, model-independent benches and `look/factorio_reference.py` stay bare on purpose.
Table: [tools/bench/README.md](../tools/bench/README.md#python-benches-as-shipped-by-default).

`tools/bench/bridge_load.py` is the multiplayer bridge load test: a headless server of its own (a save copy, scratch
ports 36500-36502, a lock, `/quit`) or a running one (`--port`, `--rcon-port`), then simulated players joining one
by one up the `--players 1,2,4,8[,9]` ramp, each its own UDP socket speaking the protocol (JSON or `--binary`) after
a profile in `tools/bench/player_profiles/` (`average`, `idle`, `heavy`; rates from the client's code); per step UPS,
the bridge's ms a tick by module, its queues, each client's messages waiting and rate level (`/f3d-status` now gives
the other clients' too), request latencies, traffic and losses, and the knee, in `summary.json`/`summary.md`;
`--mock` runs it against `tools/mock_server.py`, `--dry-run` prints the plan. Commands for another PC:
[tools/bench/README.md](../tools/bench/README.md#multiplayer-bridge-load-bridge_loadpy-how-far-one-servers-bridge-holds).

The bridge's belt schedule (`/f3d-bs sched`, `sched_mach`, `sched_loader`) takes sources off the bridge's polls only for a
client whose hello says it predicts them (`sp`, `spm`, `spl`); for any other client it only looks on and the reads are
as with it off (`/f3d-bs sched_plain_reads`, on; `off` = before, every client's sources retired; docs/SWITCHES.md).
`python tools/belt_sched_live.py --station D --order off,all --putlog` measures it on real Factorio, headless: per put the
tick it was first read for the stand-in client (`/f3d-bs put_log`), by kind, with the schedule off and on.

## Not done yet

Moved to [COMMANDS-TESTS.md](COMMANDS-TESTS.md#not-done-yet).
