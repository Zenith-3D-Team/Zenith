# Zenith Model Standard

Practical guide for 3D artists building models and packs for Zenith. Complete per-prototype lookup tables live in [client/assets/models/README.md](../client/assets/models/README.md) and [ASSET-INVENTORY.md](ASSET-INVENTORY.md).

**Art direction & copyright:** Models must read like Factorio from its 45° south-facing camera—match the proportions, silhouette, colours, and wear of Factorio's HR 2D sprites (`data/base/graphics/entity/`, `data/space-age/...`). Inspect Factorio's install for reference only: never copy or redistribute Wube's images, sounds, or data (Zenith blocks any pack at startup containing files `> 1 KB` that match the player's Factorio install). Code is **GPL-3.0**; packs can keep their own open or non-commercial licence via `pack.json` and [CREDITS.md](../CREDITS.md).

---

## 1. Geometry, Scale, Origin & Budgets

- **Format & naming:** Binary glTF 2.0 (`.glb`), `+Y` up (Blender default glTF export). Name files after Factorio's internal prototype (`assembling-machine-2.glb`, `burner-mining-drill.glb`).
- **Scale & origin:** `1 unit = 1 tile`. Place the origin at the ground-footprint centre (`y = 0`). Keep root nodes unrotated (apply transforms / bake facing into the mesh). Give buildings a slight inset so neighbours read separately; belts, pipes, and walls run edge-to-edge (`±0.5`) so lines join seamlessly.
- **Facing:** Face **north** (Blender `+Y`, Godot `-Z`). Non-rotating entities (`chest`, `furnace`, `lab`) keep their front facing **south** (toward the default camera).
- **Double-sided & hollow geometry:** Opaque and Alpha Blend faces are always backface-culled. Model real wall thickness or inward faces with outward normals on open pipes, caps, and belt frames. *(Zenith auto-caps flat upright belt-plate holes `≤ 0.25` tiles and auto-doubles single-sided windowed/open pipe shells exported `doubleSided: true`, but closed geometry is cleaner and cheaper.)*

| Category | Max Triangles (`tools/models/check.py`) | Notes |
|---|---|---|
| Belt / ground items (`items/`) | **≤ 500** (aim 50–250) | Thousands appear on buses; ~0.25–0.35 tiles wide, centred XZ on `y = 0` |
| Logistics (belts, pipes, walls, chests, inserters) | **≤ 1,500** | Skinned/rigged inserters ~1.8k–2.1k are fine |
| Machines & turrets | **≤ 10,000** | Drills and assemblers typically 4k–11k |
| Nature & rocks / Decoratives | **≤ 3,000** / **≤ 250** | Trees & rocks may sink `0.2` tiles (`-y`) for sloped terrain |
| Major landmarks (silo, refinery, nuclear) | **≤ 40,000** (aim 16–20k) | — |

---

## 2. Textures, Materials & Shading

- **Embedded images:** Pack PNG, JPEG, or WebP (`EXT_texture_webp`) inside the `.glb`. Identical images reused across multiple `.glb` files are automatically deduplicated in VRAM by hash.
- **Resolution & atlases:** Use **power-of-two square** textures (`128`, `256`, `512`, `1024`, up to `2048` for hero/character models—avoid `1080` or `1920` for clean mipmaps and GPU compression). One texture atlas per model is fastest.
- **PBR maps (UV0):**
  - **Base Color** (sRGB): Keep Base Color factor white (`#FFFFFF`) on textured materials.
  - **Metallic-Roughness** (linear): Standard glTF packing—**Green = Roughness**, **Blue = Metallic** (optional **Red = AO**).
  - **Occlusion** (linear, Red channel): Darkens crevices without adding procedural grime. Without an AO texture, optional per-vertex AO can be baked with `tools/models/bake_glb.py`.
  - **Normal Map** (linear, **OpenGL tangent space `+Y` up**): Never plug Base Color into the Normal socket.
  - **Emission** (sRGB): Active only when `emissiveFactor > 0` **and** the texture is not all black (see Section 4).
- **Filtering:** Set Blender Image Texture interpolation to **`Closest`** (`GL_NEAREST`) for crisp pixel/hand-painted art (preserved with mipmaps), or **`Linear`** for smooth textures (GPU-compressed to BC1/BC3/BC5).
- **Alpha / blend modes:**
  - **Opaque** (default): Use whenever possible. Fully opaque `Alpha Blend` materials are auto-converted to `Opaque`.
  - **Alpha Clip (`MASK`, cutoff `0.5`)**: Grilles, fences, notched belt slats, leaves, cutouts (draws double-sided + casts cutout shadows; single-sided clip respected under `"shading": "pbr"`). Any `Alpha Blend` material that is `≥ 95%` opaque (or any `belt_surface` with transparent pixels) is auto-converted to Alpha Clip.
  - **Alpha Blend (`BLEND`)**: Reserve strictly for true translucent glass (e.g. windowed pipes, alpha `~0.5–0.7`) or fading glow plumes.
- **Shading modes (`pack.json`):**
  - `"shading": "pbr"` — standard glTF PBR lighting (recommended for hand-textured packs; disables Zenith's procedural dirt/wear overlay).
  - `"shading": "factorio"` (default) — Zenith's darker-top Factorio lighting balance and attenuated bare metal.
  - Override specific prototypes via `"shading_models": {"transport-belt*": "factorio"}`. Under `"pbr"`, materials ending in `_ore` automatically use matte Lambert ore shading + rain wetness.
- **Special material names:**
  - Contains `belt_surface` (case-insensitive) → scrolls at tier speed and draws tier chevrons if untextured.
  - `tier_paint` → auto-tinted for `fast-` (red), `express-` (blue), and `turbo-` (green) tiers when only the yellow model is supplied (transport belt frames stay bare steel).
  - Contains `fire`, `flame`, or `molten` (emissive) → automatic fire flicker while working.

- **Code-driven `anim_*` nodes:** Keep rigid moving parts as separate child objects pivoted at their rotation/slide axis (`anim_spin_fan`, `anim_spin_drill`, `anim_spin_flywheel`, `anim_turret_head`, `anim_door_n/s`, `anim_hatch_e/w`, `anim_glow_*`, `anim_lit_green/yellow/red`). Use [animation profiles](PACK-ANIMATIONS.md) in `pack.json` for new spinners, presses, doors, names, loop rates and launch settings. Profiles can bind existing mesh names without changing the GLB.
- **Baked skeletal / clip animation:** Alternatively, bind one skinned mesh to an armature (up to 4 bones per vertex) or animate separate objects in a single looping glTF action:
  - By default the machine work state controls playback. Conveyor rollers and parts with `always` use a continuous clock. Select one action with `clip` or combine layers with `clips`.
  - Keep spinning parts under **~5 turns/s** at 24–30+ fps and close every loop on whole turns (`1.0`, `2.0`, …) so it never snaps or strobes.
  - For animated standalone objects (like splitter rollers), key the resting orientation in rotation keys so glTF playback doesn't flatten the object sideways.

---

## 3. Animations & Rigging

### A. Baked Skeletal & Object Clips (machines, drills, gates, turrets, splitters)
- Export one skinned mesh with an armature (**≤ 4 bone weights per vertex**) and/or animated child mesh objects in one `.glb`.
- Zenith bakes bone matrices into a GPU texture at **30–60 fps** (up to 4,096 frames). Static bones merge into the body; moving bones animate on GPU while the machine works (easing in/out on start/stop).
- **Loop rules:** Keep spinning parts **≤ 5 turns/s** and end every loop on **whole turns** (`1.0`, `2.0`, …). Any bone turning `> 30°` between adjacent frames snaps instead of blending (prevents matrix-blend shrinking).
- **Animated standalone objects** (e.g. belt/splitter `Roller` nodes): Always **key the resting orientation** in the rotation track so glTF playback does not flatten the object sideways. Belt and splitter rollers run continuously at belt speed.
- **State-driven clips:**
  - **Gates (`gate.glb`):** A 2+ bone clip plays linearly `0 → 1` on open and `1 → 0` on close.
  - **Gun Turret (`gun-turret.glb`):** Single clip + root glTF `extras`: `{"zenith_action_seconds": [ready_sec, fire_end_sec]}` (e.g. `[1.0, 1.1]`). `0 → ready_sec` raises from folded; `ready_sec → fire_end_sec` fires/recoils. Name the yawing turntable bone **`Rotation_Plate`** (its descendants yaw toward the target; bones outside it stay fixed) and the muzzle flash bone **`Muzzle_Flash`** (scaled to zero at `ready_sec`, visible during fire) to anchor tracers and muzzle lights. Place `Gun_Turret_Mask.webp` beside this GLB to tint the `Gun_Turret` material on the base and head. White takes player colour, grey blends and black keeps the original texture. Other materials retain their original colours.
  - **Mining drills:** Zenith auto-detects the lowest vertically plunging bone (e.g. `Drillbit`) to sync ground dust bursts with each plunge.

### B. Single-File IK Inserter Rigs
- One skinned `.glb` per inserter (`inserter.glb`, `fast-inserter.glb`, …)—**no animation clip needed**.
- Name joints (case/spaces/underscores ignored): `Base`, `Rotation` (optional turntable), `Lower Arm`, `Upper Arm`, `Pincer1`, `Pincer2`.
- Zenith splits the mesh by strongest bone weight on load, solves 2-bone IK to Factorio's live hand position, and closes pincers automatically (stopping `0.1` tiles apart on held items). *(Alternative: static base `.glb` + `inserter-arm-<family>-upper`, `-hand-open`, `-hand-closed`.)*

### C. Code-Driven `anim_*` Rigid Parts
Keep each moving rigid part as a separate child node named `anim_<kind>` with its **node origin on its pivot axis** (Blender `.001` / Godot `2` suffixes are stripped):

| Node name | Motion / Axis | When active |
|---|---|---|
| `anim_spin_drill`, `_fan`, `_rotor`, `_arms`, `_crane` | Spins about node **Y** | While working (`anim_spin_gear`: always on) |
| `anim_spin_flywheel` | Spins about node **X** | While working (`_ns` variant: node **Z**) |
| `anim_turret_head` | Yaws about node **Y** (barrels north) | Aims/raises/recoils (`turrets.gd`) |
| `anim_wheel_front`, `_rear`, `_rail`, `_track` | Rolls about node **X** | While driving (`anim_engine_fan`: **Z**) |
| `anim_gate_door`, `anim_door_n/s`, `anim_hatch_e/w`, `anim_switch`, `anim_bob_a/b` | Slides along preset axis | Gate/robot proximity, switch on, pump working |
| `anim_upright_still`, `_spin_crank`, `_rock_beam` | Stays north; **Z** spin/rock | Pumpjack upright layer |
| `anim_lit_green/yellow/red/blue`, `_charge`, `_discharge`, `_strike`, `anim_charge` | Hidden until lit | Rail signals, accumulator, lightning, roboport |
| `anim_glow_<style>` | Glows (`fire`, `lab`, `heatex`, `chem_lamp`, `biochamber`, `biolab`, `cryo_gauge`, `plasma`, `plume`, `cockpit`, `panel`) | While working |

### D. Live Skeleton Character Rig (`character/`)
- `character/character.glb` with `Skeleton3D` + `AnimationPlayer` (optional `character-pickaxe.glb` and `character-pistol.glb` with `Pistol_Arm` clip).
- **Key bones:** `Pelvis`, `Spine.001`–`Spine.004`, `Neck`, `Head`, `backpack`, `UpperArm`/`LowerArm`/`Hand` `.L`/`.R`, `UpperLeg`/`LowerLeg`/`Foot` `.L`/`.R`.
- **Attachment bones:** `Weapon` (held tool/gun), `Pickaxe_Attach` (holstered back), `Weapon_Attach` (holstered pistol).
- **Armor meshes inside `character.glb`:** Base body (`char-level-0`), `level_1_armour` (kept on under shells), `zenith_level_2_armour` (light armor), `zenith_level_3_armour` (heavy / modular / power armor).
- **Paint maps in `character/`** use `char_level_0_Mask.png` and `level_1_mask.png` for the original suit and equipment. Both wearable shells use `Armour_Mask.webp` (legacy fallback `armour_mask.png`). Optional tier overrides are `light_mask.png`, `power_mask.png`, `power_base.png`, `power_suit_mask.png` and `power_suit_base.png`.
- **Clips:** Looping `Idle1`, `Idle2`, `Idle3`, `Movement_Forwards`, `Pistol Movement`, `Mining`; one-shot `Pistol_Aim`, `Pistol_Fire`. Materials containing `Light` (or emissive) brighten automatically at night.

---

## 4. Smoke, Steam, Dust, Fire & Working Glow

Do **not** add particle emitters or smoke meshes inside `.glb` files—Zenith drives GPU plumes and fire effects automatically:

- **Auto-chimney machines (`steel-furnace`, `oil-refinery`, `chemical-plant`):** Zenith finds the **highest static vertex cluster** (within `0.14` tiles of the top, grouped within `0.65` tiles XZ) and emits plumes from that tip. Make sure the exhaust stack is the highest static part.
- **Fixed-vent machines (`boiler`, `stone-furnace`, `burner-mining-drill`, `steam-engine`, `steam-turbine`, `heat-exchanger`, `foundry`, `heating-tower`):** Plumes emit at Factorio's sprite vent offsets at `95%–99%` of model height—place chimneys near Factorio's sprite positions.
- **Drill ground dust:** Emits at `y ≈ 0.08`, tinted by the ground tile, and syncs to skeletal drill plunges automatically.
- **Burner inserters:** Giving `burner-inserter.glb` a real emissive grille/firebox triggers breathing coal-heat glow, rising smoke wisps while the arm moves, and a quiet fire crackle.
- **Working glow & fire:** Materials with `emissiveFactor > 0` (and a non-black emission texture) or `anim_glow_*` nodes light up **only while working** (modeller-pack emissive materials keep their painted base colour at rest). Materials named `fire`, `flame`, or `molten` flicker automatically. Leave `stone-furnace`, `steel-furnace`, and `boiler` firebox mouths open on the south/front face so Zenith's additive fire cards and flickering point lights show through.
- **Export trap:** Never leave a blank/black emission texture wired with a non-zero `emissiveFactor`. Zenith disables zero-factor and all-black emission slots, and non-zero black textures can still cause unintended behavior.

---

## 5. Multi-Part, Logistics & Variant Entities

| Entity family | Required files & conventions |
|---|---|
| **Transport belts** | `<tier>transport-belt.glb`, `-curve-left.glb` (W → N), `-curve-right.glb` (E → N), optional `-start.glb` / `-end.glb` (modelled running **east**: start on W edge, end on E edge). Apply `belt_surface` to moving slats; model the return run facing down at `y ≈ 0.006` with reversed UVs (or omit to let Zenith mirror the top); set `belt_item_height` & `belt_lane_offset` in `pack.json`. |
| **Underground belts** | `<tier>underground-belt-input.glb`, `-output.glb` (both modelled facing north with hood opening south; client flips exit). |
| **Splitters** | `<tier>splitter.glb` (2 tiles wide E–W). Uses `belt_surface` + skeletal clip, `Roller` animated nodes, or `anim_*` gears. |
| **Pipes & heat pipes** | 16 shapes (`pipe-<shape>.glb` / `heat-pipe-<shape>.glb`: `straight-vertical`, `straight-horizontal`, `straight-vertical-single`, `corner-up-right/down-right/down-left/up-left`, `t-up/right/down/left`, `cross`, `ending-up/right/down/left`; `up` = north) + optional `pipe-straight-vertical-window.glb` / `-horizontal-window.glb` (glass window) + `pipe-to-ground.glb` + `pipe-cover.glb`. |
| **Walls & gates** | `stone-wall.glb` / `-pylon.glb`, connection shapes (`n/e/s/w`, `ns/ew`, `ne/es/sw/nw`, `nes/esw/nsw/new`, `nesw`), fill blocks (`es-fill`, `nes-fill`, `esw-fill`, `nesw-fill`), gate-side walls (`stone-wall-gate-n/e/s/w`, `-ns`, `-ew`, `stone-wall-gate-single-n/e/s/w`), and `gate.glb`. |
| **Drill fluid overlay** | `<drill>-wet.glb` (e.g. `electric-mining-drill-wet.glb`), world-aligned over the dry drill. |
| **Directional buildings** | `boiler`, `steam-engine`, `offshore-pump`, `pipe-to-ground`, valves, inserters, `burner-mining-drill`, `pumpjack`, `chemical-plant`, `crusher`: provide **1 north-facing `.glb`** (client rotates) or **all 4** (`<name>.glb`, `-east`, `-south`, `-west`). |
| **Rails (ground & elevated)** | `straight-rail`, `half-diagonal-rail`, `curved-rail-a`, `curved-rail-b` (+ `elevated-*`) in `<name>.glb` (north) and `<name>-ne.glb`. |
| **Cargo bays, corpses, poles & vehicles** | `cargo-bay.glb` + edge walls/corners; `<biter/spitter>-corpse.glb` + `-1..3`; electric poles match Factorio's wire insulator coordinates ([wires.gd](../client/scripts/world/wires.gd)); vehicles use `anim_wheel_*`, `anim_turret_head`, `anim_engine_fan`. |
| **Variants & ores** | `<name>-1.glb`, `-2.glb`, `-3.glb` pick deterministically per placed tile (numbered prototypes like `assembling-machine-2` stay distinct). Ore rocks (`iron-ore-1..3`, `copper-ore-1..3`, `coal-1..3`, `stone-1..3`, `uranium-ore-1..3`) scatter 3–14 rocks per tile across Factorio's 8 richness levels (disable with `"ore_scatter": false`). |

---

## 6. Pack Layout, `pack.json` & Optional Assets

**Load priority (top wins):** `--models=<dir> --models-first` → User packs in `models/` (folders, `.zip`s, loose `.glb`s, top-to-bottom in Model packs UI) → `models/Zenith.zip` → Built-in (`FUE5` → `Wube3DP` → `Placeholders`) → `Factorio` 2D cutouts.

Place `pack.json` at the pack root (or one subfolder deep):

```json
{
  "name": "My Model Pack",
  "short_name": "MyPack",
  "version": "1.0.0",
  "author": "Your Name",
  "licence": "CC BY-NC 4.0",
  "credit": "© Your Name",
  "description": "Custom Factorio 3D models.",
  "icon": "transport-belt-curve-left",
  "icon_image": "pack.png",
  "shading": "pbr",
  "belt_lane_offset": 0.16,
  "belt_item_height": 0.25
}
```

| Key | Purpose |
|---|---|
| `name`, `short_name`, `version`, `author`, `licence`, `credit`, `description` | Metadata shown on the pack card and family buttons in **Model packs**. |
| `icon`, `icon_image` | Prototype thumbnail or image path (`pack.png`/`icon.png`, `"factorio:<path>"`). |
| `shading`, `shading_models` | `"pbr"` or `"factorio"`, plus per-prototype wildcards (`{"transport-belt*": "factorio"}`). |
| `belt_item_height`, `belt_lane_offset` | Belt surface elevation (tiles) and half-lane spacing (default `0.234`). |
| `aliases`, `ore_scatter` | Filename aliases (`{"coal-ore": "coal"}`); `"ore_scatter": false` disables ore scattering. |
| `tiles`, `decoratives` | Per-pack wildcard overrides for tile PBR/scale (`normal_flip_x`, `roughness`, `count`) and decoratives (`scale`, `grass_style`, `hide`). |

| Optional subfolder | Contents & rules |
|---|---|
| `items/` | Belt/ground/hand item `.glb`s (`items/iron-plate.glb`), `≤ 500` tris, `~0.25–0.35` tiles wide, centred XZ on `y = 0`. |
| `character/` | `character.glb`, `character-pickaxe.glb`, `character-pistol.glb`, and companion paint maps. |
| `icons/` | Square UI PNGs (`icons/<name>.png` or `icons/<kind>/<name>.png`). |
| `sounds/` | Ogg Vorbis files at Factorio paths (`sounds/base/sound/walking/grass-3.ogg`, `sounds/<mod>/...`). |
| `tiles/` | Seamless PNG/WebP/JPEG tile albedos + optional `-normal`, `-height`/`-bump`, `-roughness` maps. |
| `decoratives/` | Custom 3D `.glb`/`.gltf` or 2D sprite decoratives (numbered variants `-1`, `-2`, … supported). |

---

## 7. Pre-Export Checklist, Validation & Common Pitfalls

**Pre-export checklist:** (1) `1 unit = 1 tile`, north = Blender `+Y`, origin at footprint centre on `y = 0`, transforms applied; (2) PoT square textures, `Closest` or `Linear` set intentionally; (3) Opaque wherever solid, `MASK` for cutouts, `BLEND` only for true glass; (4) Emission off unless actively glowing; (5) Spinning loops end on whole turns `≤ 5 turns/s` with rest orientation keyed on standalone animated nodes; (6) Zero copied Factorio files.

Drop your folder or `.zip` into `models/` beside `Zenith.exe`, or run `-- --models=<dir> --models-first` and inspect in both the default 3D camera and `F6` Factorio view. Validation & cleanup tools (source checkout):

```bash
python tools/models/check.py <model-or-dir>        # footprint, origin, root rotation, triangle budget
python tools/models/review.py <name>               # windowed in-client comparison shots
python tools/models/fix_pack.py <in_dir> <out_dir> [--fixes tools/models/fixes/vasillo.json]
python tools/models/compress_pack.py               # optional WebP texture compression for pack zips
```

| Common pitfall | Symptom in Zenith | Fix |
|---|---|---|
| Exported off-origin (e.g. from a shared Blender grid) | Items float beside belts; ore rocks offset from tiles | Centre each item/ore at `(0, 0)` XZ on `y = 0` (or batch-fix via `fix_pack.py`) |
| `Alpha Blend` left on solid/notched surfaces | Belts sort behind items, lose SSAO, or show return run on top | Use `Opaque` for solids and `Alpha Clip` (`MASK`) for cutouts/notches |
| Unused/black emission slot wired in Blender | Machine disappears when idle or glows unintentionally | Unwire unused emission nodes or keep `emissiveFactor` `[0, 0, 0]` |
| Standalone animated `Roller` missing rest rotation key | Rollers snap sideways along the belt on frame 0 | Key the resting rotation on frame 0 before adding spin keys |
| Base Color image plugged into Normal socket | Faces go pitch black or blow out white at certain sun angles | Plug only OpenGL tangent-space (`+Y`) normal maps into Normal |

To normalize exports non-destructively using a repeatable rules file (renaming, centering origins, duplicating pipe pieces, cleaning opaque/emission/Glass blend flags, recolouring, keeping rest turns on animated parts, or double-siding open pipe ends):

```bash
python3 tools/models/fix_pack.py <export_dir> <out_dir> [--fixes tools/models/fixes/vasillo.json]
```

## Improving models over time & licence

Check [ASSET-INVENTORY.md](ASSET-INVENTORY.md) for families needing sprite-matching refinements, coordinate before replacing existing models, and test in-game under both default camera and `F6` Factorio view. Code is **GPL-3.0**; contributed or bundled model packs can retain their own open/non-commercial licence via `pack.json` and [CREDITS.md](../CREDITS.md) (such as **FUE5** `CC BY-NC-SA 3.0`, **Wube3DP** `CC BY-NC`, and Vasillo's `Zenith.zip`).

## Industrial machine review

See [Foundry](FOUNDRY.md) for the optional five-model pack, mechanical checks, PBR swatches, generation and capture workflow.
