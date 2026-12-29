# Modding and Add-ons

Zenith renders whatever real Factorio runs underneath, while offering layered extension points for 3D models, client add-ons, and companion Factorio mods.

```mermaid
flowchart LR
    MP["Model Packs (.glb + pack.json)<br/>Asset-only packs in models/<br/>Custom meshes, tiles, decoratives, sounds"] --> CL["Zenith Client (Godot 4.8)"]
    AD["Client Add-ons (GDScript)<br/>Programs in addons/, off until you switch them on<br/>Camera, shaders, weather, audio, UI, terrain"] --> CL
    FM["Factorio Mods (standard Lua)<br/>Enabled in Mods menu or save<br/>Rendered via gfx sprites & icons automatically"] <--> MOD["Factorio 2.1 + Bridge"]
    AD <-- "Optional api.game channel (ext)" --> FM
    MOD <==> CL
```

- **Code changes to Zenith itself** require a fork under GPL-3.0 ([CONTRIBUTING.md](CONTRIBUTING.md); the main repo does not accept pull requests).
- **Client add-ons** use a versioned **API** ([docs/ADDONS.md](docs/ADDONS.md)). They run with your own permissions, not in a sandbox, so switch on only ones you trust. Companion Factorio mods can exchange messages with an add-on via `api.game`.

## What works today

| You want to… | How | Status |
|---|---|---|
| Add or override a 3D entity/item model | Place `<prototype>.glb` in a model pack (`models/` or `--models=<dir>`) | Works |
| Override ground tiles, decoratives, or sounds | Add `tiles/`, `decoratives/`, or `sounds/` inside a model pack | Works |
| Enable per-pack PBR materials & textures | Set `"shading": "pbr"` in `pack.json` and embed glTF textures | Works |
| Add moving parts to a model | Name child objects `anim_*` or export one glTF skeletal action | Works |
| Add custom camera, shaders, weather, audio, terrain, or UI | Write a client add-on (`addon.json` + GDScript, [docs/ADDONS.md](docs/ADDONS.md)) | Works |
| Play alongside Factorio content/overhaul mods | Enable in the menu's **Mods** window; `gfx` draws sprites, icons & tiles | Works *(custom mod GUIs stay in Factorio `Ctrl+F9` by default)* |

## Adding a 3D model

Start with the [quick start](docs/MODELLERS.md). The [model pack standard](docs/MODEL-PACK-STANDARD.md) has every rule, and the [entity list](docs/MODEL-PACK-ENTITIES.md) every name and size. [`model-packs/starter/`](model-packs/starter) is a small pack to copy from.

Entities are matched by Factorio internal **prototype name** (e.g. `assembling-machine-2`). Packs resolve top-to-bottom in the **Model packs** window:

- **User & downloaded packs (`models/` or `--models=<folder>`):** `.zip` packs, folders, or loose `.glb` files placed in `models/` load above built-in packs by default. Pass `--models=<folder> --models-first` on CLI to test an external folder above everything.
- **Built-in packs:** **Vasillo's Zenith pack** (`models/Zenith.zip`, in the downloads), **FUE5 (Adapted)** (`packs/fue5/`), **Wube3DP (Adapted)** (`packs/wube3dp/`), **Placeholders** (`packs/placeholders/`), and **Factorio** (runtime 2D sprite cutouts).

### Model requirements

In short: glTF 2.0 `.glb`, **1 unit = 1 tile**, the origin in the middle of the footprint on the ground, facing north (`+Y` in Blender). `python tools/models/validate_pack.py <folder or zip>` checks a pack and names the rule for everything it finds.

## Playing with other Factorio mods

Enable mods in the main menu's **Mods** window (or tick **Sync mods with save** when loading a save):

- **Simulation & prototype graphics (`gfx`):** Factorio runs every mod natively. The bridge's `data-final-fixes.lua` extracts mod item icons, entity sprites, terrain tiles, decoratives, and tile step sounds into `gfx` so modded items and buildings appear with their real art on camera-facing sprite cards (optionally animated via **Animate modded buildings**, falling back to map-coloured boxes only if no picture exists).
- **Mod GUIs:** Custom mod windows are disabled by default (`Settings → Interface → Show mods' windows`); press **`Ctrl+F9`** to use them directly in Factorio's window (`Informatron` buttons and hybrid-mode auto-clicking on Windows are also supported).
- **Player vs. script events:** On headless servers without a logged-in human player, the bridge builds by script (`script_raised_built`). In hybrid mode or when playing as a configured player with **Act as the player for other mods** enabled, Factorio raises normal player build/mine/rotate events and applies player reach bonuses.
- **Overhaul coverage:** Small/medium mods and asset packs like Space Exploration's graphics work; large UI-heavy overhauls need wider play-testing and bug reports.

## Where modding is going

1. **Mod-bundled 3D packs:** Metadata manifests allowing Factorio mods or companion packs to bind automatically to specific mod names and versions.
2. **Broader animation & reactive bindings:** Additional `anim_*` targets driven by active recipes, fluid levels, and circuit signals.
3. **Custom mod UI & particle hooks:** Richer in-client handling of mod GUIs plus particle/effect hooks for add-ons and modded machines.
4. **Overhaul mod validation:** Compatibility fixes driven by player testing on major overhauls.
