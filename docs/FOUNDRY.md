# Foundry • industrial art review

Foundry Batches 001 + 003–015 (108 GLBs plus `steam-engine-east.glb`) are merged into Zenith's built-in GPL-3.0 `client/assets/models/packs/placeholders/` pack (with all 40 `"animations"` profiles merged into `placeholders/pack.json`). The 11 rebuilt chest, pole, and furnace models replace `wube3dp/` by default while staying below custom packs and `fue5/`; pass `--wube3dp-models=old` to restore Wube3DP priority. `model-packs/foundry/` remains the generator output folder, and `model-packs/foundry-orbital/` remains opt-in (`-- --models="<absolute path to model-packs/foundry-orbital>" --models-first`). Nothing replaces the artist archive or Factorio simulation.

## Art direction for review

- Start from the site's installed HR reference and the exact placeholder GLB. Check silhouette at gameplay distance and the intended footprint, front, pivot height and ports in all variants. Do not ship the local references.
- Give each support, line, guard and shaft a job. Expose the power path at one readable angle. A shared phase controls each mechanism. Use constant-length links, sampled mesh clearance and speed ratios derived from tooth counts. Check closure on the exported tracks as well as the formula.
- Preserve an oily, utilitarian finish. Limit accent colour to tier, service, motion and temperature cues. Paint and oxide are dielectric. Exposed steel uses metallic 0.94 and roughness 0.44, polished sliders 1.00 and 0.22, cast iron 0.86 and 0.68. Each page fits 16 swatches on a 512-square atlas with separate sRGB albedo, linear occlusion/roughness/metallic and OpenGL normals. Gated glow uses a separate surface. Check the imported bindings.
- Spend triangles on silhouette and motion first. Check totals across all children, repeated pieces and material splits. Compare actual view and shadow costs at distance. Medium machines target 2,000–6,000 near-view triangles. A candidate needs review if the mesh is cheaper up close but slower on the factory floor.
- Match the area and saturation of the installed sprite before adding accent paint. On steam equipment use grey jackets, localized scale at damp seams, blackened cast bases, unpainted gears and small warm-metal wear surfaces. Avoid large blue, bright brass or ivory panels.
- The first review requested a more restrained steam palette and full-size pipe joints. The revision awaits sign-off. Record keep/revise notes before expanding the pack. Use five at a time. Do not treat a score as approval.

## Pipe families

The default build matches the artist pipes. Select one Foundry pack to match the active pipes. Switching pipe families requires switching the Foundry build. No runtime settings or artist files change. `fittings.py` supplies the original reducer, flange, recessed bore and hardware. Leading dimensions are in tiles, measured at the actual joint.

| Build profile | Height | Outside diameter | Joint |
| --- | ---: | ---: | --- |
| zenith | 0.500 | 0.900 | 16 sides, 0.720 bore, 12 bolts on a 0.810 circle |
| fue5 | 0.378 | 0.73815 | Bevel expands to 0.756 |
| cozy | 0.380 | 0.540 | Horizontal facets rotate 18 degrees |
| placeholders | 0.420 | 0.800 N/S, 0.680 E/W | Overlapping sleeves, 0.520 seat inside north socket |

Use the straight pipe as the fastener reference. Some artist bends have a 7.5-degree facet offset and a different bolt orientation. Their axes, radii and joint planes agree. The legacy end profiles differ in radius by up to 0.010 and the measured flange rings overlap by up to 0.040. Their cut-back underground end seats on a separate 16-sided gasket. Preserve the existing cap renderer.

Keep the pumpjack walking beam fixed in plan. Its four outlet centres in Godot X/Z order are (1, -1.5), (1.5, 1), (-1, 1.5) and (-1.5, -1). Steam ports lie 2.5 tiles out along the long axis, one at each end. The Cozy and placeholder variants also export an east-facing engine with rotated motion tracks. Use a fresh output directory per profile.

## Sources and checks

The source of truth is under `tools/model_art/`. Use `press.py`, `pump.py`, `steam.py` and `thermal.py` for mechanisms, `forge.py` for primitives and rigid glTF clips, and `finish.py` for materials. Coordinates inside the kit are Z up and north +Y. Export maps to Godot Y up and north −Z. No per-entity scripts or armatures are required. Use Zenith's baked mode 8 through the existing pack loader and MultiMesh animator.

Run from the checkout root with Python and Pillow. Set GODOT to the custom editor executable. The current film harness uses Windows, Tk and FFmpeg with NVENC. The default report location is ignored. Use the same output path on every step if overriding it.

```powershell
$review = "art-src/model-review/batch-001"
python tools/model_art/audit.py --local . --out $review
python tools/model_art/build.py --report "$review/validation.json"
python tools/models/check.py (Get-ChildItem model-packs/foundry/*.glb).FullName
python tools/model_art/capture.py --out $review --shots before,original,after,clips,compare
python tools/model_art/capture.py --out $review --script res://tests/art_factory.gd --shots bench
python tools/model_art/capture.py --out $review --script res://tests/art_factory.gd --shots factory --pipe-library models --pipe-pack zip:Zenith.zip
python tools/model_art/capture.py --out $review --script res://tests/art_ports.gd --shots ports --pipe-library models --pipe-pack zip:Zenith.zip pumpjack steam-engine
python tools/model_art/capture.py --out "$review/ports" --script res://tests/art_ports.gd --shots covers --pipe-library models --pipe-pack zip:Zenith.zip pumpjack steam-engine
python tools/model_art/check_ports.py --local . --profile zenith --report "$review/ports/zenith.json"
python tools/model_art/capture.py --out $review --script res://tests/art_memory.gd --shots memory
python tools/model_art/capture_check.py --out $review --factory
python tools/model_art/gallery.py $review
```

For alternate meshes use `python tools/model_art/build.py --profile cozy --out art-src/model-review/pipe-kits/cozy`. Pass that folder to the checker and capture tool with `--pack`. Use `--profile cozy` on the checker and `--pipe-pack dir:Cozy` on the capture. FUE5 and legacy captures use `builtin:fue5` and `builtin:placeholders` with `--shots straight,elbow,elbow-reverse,tee,tee-left,tee-right,cross,end,ground` because those kits lack window variants. Use `--shots port-check` for a placement check without images. Put the alternate screenshots under `ports/<profile>/` and the numeric reports under `ports/<profile>.json` for gallery selection.

Run the audit against the checkout that has the installed packs and local snapshots. Keep a private first-frame reference named `local-reference.png` in each prototype's review folder. The optional independent binary checker adds `verification.txt`. Adjust camera targets in the capture test and the model notes in the gallery builder for later batches. The gallery keeps feedback in the browser and can export notes as JSON.

The working videos use one idle second followed by nine active seconds. The test factory uses real client chunks with synthetic entities. No live Factorio save or ports are involved. Recheck live speed changes, inputs and pause/resume before considering default integration. The steam engine's exposed 24-tooth wheel and pinion retain too much distant geometry. Revisit moving-part detail and the furnace body LOD after the art review.

## Space Age machine finishes

The built-in and optional Foundry packs share six machines. Each GLB contains a 512 × 512 base colour atlas, tangent-space normals and packed occlusion, roughness and metalness. The build bakes contact shading into the stationary casing. Moving parts and the collector's stowed links never cast permanent shadows on it. The Biochamber uses a glossy opaque culture vessel to avoid sorting transparent layers.

The Foundry uses paired ports on each side so the fixed casting can serve either recipe axis. The Cryogenic Plant has six ports and the Biochamber has four. Use the default `zenith` build for both current pipe sets. The `builtin` check compares the capped pipe ends in the client. The `placeholders` build profile targets the older overlapping sleeves.

```powershell
$machines = "foundry,recycler,cryogenic-plant,biochamber,biolab,asteroid-collector"
$ports = "foundry,cryogenic-plant,biochamber"
python tools/model_art/build.py --models $machines
python tools/model_art/check_ports.py --profile zenith --models $ports
python tools/model_art/check_ports.py --profile builtin --models $ports
```

The pack manifests control five working clips. The collector keeps its head, two jaws and 24 links under the control of `collectors.gd`. After importing the updated GLBs, run `model_load_test.gd` on the six built-in machines to check their material bindings and animation parts.

## Foundry Orbital

Use `-- --models="<absolute path to model-packs/foundry-orbital>" --models-first` to preview the opt-in pair. Omit both options to restore normal pack selection. The downloadable ZIP includes only the manifest and two original GLBs.

Factorio reports the silo phase and launch order. The [pack manifest](../model-packs/foundry-orbital/pack.json) supplies the visual timing, arm layout and effect settings through [animation profiles](MODEL-PACK-STANDARD.md#84-profiles-in-packjson). The doors take 3.85 seconds to open and the lift takes 6.5 seconds to rise. Smoke uses 0.2 times the default intensity and shake uses 0.7 times the default amplitude. The GLB defines the meshes and pivots for `anim_door_silo_e`, `anim_door_silo_w`, `anim_fan_silo` and `anim_lift_silo`. Keep the rocket as one rigid mesh with its base at zero. The launcher uses the door bounds to locate the shaft and reads the lower rocket geometry for the four side plumes. The pack's 15.5-tile sink leaves 6.78 tiles of the current model above ground when raised.

Use Python with Pillow and NumPy, the custom editor, FFmpeg and ffprobe. The review uses local, staged events. Retain reference images in ignored review folders only.

```powershell
$review = "art-src/model-review/batch-002"
$pack = "model-packs/foundry-orbital"
python tools/model_art/build_orbit.py --report "$review/validation.json"
python tools/model_art/check_orbit.py --report "$review/orbit-check.json"
python tools/model_art/capture.py --pack $pack --out $review --script res://tests/art_orbit.gd --shots before,after,clips,service rocket-silo rocket-silo-rocket
python tools/model_art/capture.py --pack $pack --out $review --script res://tests/art_orbit.gd --shots bench rocket-silo rocket-silo-rocket
python tools/model_art/capture.py --pack $pack --out $review --script res://tests/art_launch.gd --shots original
python tools/model_art/capture.py --pack $pack --out $review --script res://tests/art_launch.gd --shots clips
python tools/model_art/gallery_orbit.py $review --compare
```

Review the service arms, smoke density, full rocket proportions and mid-distance pad LOD before promotion. Smoke is hidden only in the inspection clip. The clearance proof excludes the concealed pit floor. Live and ridden launches still need verification.

### The thruster's jet

`thruster.parts` in the Foundry manifest gives `spin_fan` and `spin_rotor` opposite speeds and a 0.53 second period round their local Y axes. The reported working state drives both pumps and the glowing throat. The bridge sends only on or off, so the ignition and cooldown curves are Zenith's own: as the pumps spin up, the nozzle lights first and a pink plume with a blue-violet wake grows behind it.

The optional `anim_glow_orbital` node is an emissive glTF *Blend* surface for that jet. Its shader is written for the Foundry nozzle alone: the lip at (0, -0.25, 5.07) and a 12.4-tile tapered sleeve straight aft along local +Z, parallel to the deck. The sleeve counts towards the triangle budget, and stays out of the shadow mesh, the far terrain batches and the preview's framing. A thruster of another shape leaves the node out and gets the usual spark effect.

### Checking pack motion

`python tools/check.py --done --area models --downstream` runs the `pack_*_test.gd` scripts: choosing a profile, baking clips, rigid parts, the launch, vehicles, the character and gaits. Start the client with `-- --pack-animations=off` to see the same models with Zenith's own motion.

## Batch 003 (core production and fluid processing)

The blue and yellow-green assemblers use a diagonal shaft with upright gears, a guided press and a cooling fan. Tier 3 adds a second pinion and gear rim on the common shaft. The `working` clips retain five and six moving parts respectively. The pack sets their cycle times to 0.8 and 0.6 seconds. The client selects fluid covers per recipe. Keep both centre ports clear when changing the frame.

`tools/model_art/mechanisms.py` provides shared parametric gears (with tooth-clearance and exact `-N1/N2` speed-ratio validation), constant-length crank-slider linkages, motors, flanges, ladders and handrails used by `assemblers.py`, `chemical.py`, `refinery.py` and `lab.py` (`assembling-machine-2`, `assembling-machine-3`, `chemical-plant` in 4 directions, `oil-refinery` with 5 fluid ports, and `lab`).

```powershell
$review = "art-src/model-review/batch-003"
python tools/model_art/build.py --models assembling-machine-2,assembling-machine-3,chemical-plant,oil-refinery,lab --report "$review/validation.json"
python tools/model_art/check_ports.py --local . --profile zenith --models chemical-plant,oil-refinery --report "$review/ports/zenith.json"
python tools/model_art/gallery.py $review --hub
```

## Batch 004 (Factorio 4-direction fidelity rework)

`tools/model_art/foundry_machine.py` (`foundry`, `12,584` tris), `tools/model_art/em_plant.py` (`electromagnetic-plant`, `9,832` tris), and 4-direction Factorio HR geometry overhauls of `tools/model_art/chemical.py` (`chemical-plant` across all 4 directional GLBs, `7,312` tris) and `tools/model_art/refinery.py` (`oil-refinery`, `8,930` tris). Adds Factorio-calibrated dielectric/emissive swatches + two-tone rust/soot procedural weathering in `finish.py`, `curved_pipe`/`dome`/`corrugated_hose`/`truss_cage` helpers in `mechanisms.py`, and `client/tests/art_4dir.gd` + `tools/model_art/compare_4dir.py` for 45-degree orthographic 4-direction comparisons against local Factorio 2.1 HR sprites.

```powershell
$review = "art-src/model-review/batch-004"
python tools/model_art/build.py --models foundry,electromagnetic-plant,chemical-plant,oil-refinery --report "$review/validation.json"
python tools/model_art/check_ports.py --local . --profile zenith --models chemical-plant,oil-refinery --report "$review/ports/zenith.json"
python tools/model_art/capture.py --godot $env:GODOT --script res://tests/art_4dir.gd --shots 4dir --out $review foundry electromagnetic-plant chemical-plant oil-refinery
python tools/model_art/compare_4dir.py $review
python tools/model_art/gallery.py $review --batch 004 --hub
```

## Batch 005 (Power, thermal, fluid & radar wave)

`tools/model_art/boiler_power.py` (`boiler` across 4 directional GLBs, `5,638` tris and `heat-exchanger`, `6,342` tris with twin south copper heat pipes), `tools/model_art/turbine.py` (`steam-turbine`, `5,916` tris with 20-blade pitched rotor fan and corrugated copper manifolds), `tools/model_art/inline_pump.py` (`pump`, `3,132` tris 1x2 with opposing reciprocating slotted pistons and lower 12:24 side crank drive), and `tools/model_art/radar_dish.py` (`radar`, `4,068` tris with 12:36 azimuth drive and parabolic slatted dish). All four fluid machines validate against `Zenith.zip` via `check_ports.py` and `art_ports.gd`.

```powershell
$review = "art-src/model-review/batch-005"
python tools/model_art/build.py --models boiler,heat-exchanger,steam-turbine,pump,radar --report "$review/validation.json"
python tools/model_art/check_ports.py --local . --profile zenith --models boiler,heat-exchanger,steam-turbine,pump --report "$review/ports/zenith.json"
python tools/model_art/capture.py --godot $env:GODOT --script res://tests/art_4dir.gd --shots 4dir --out $review boiler heat-exchanger steam-turbine pump radar
python tools/model_art/compare_4dir.py $review boiler heat-exchanger steam-turbine pump radar
python tools/model_art/gallery.py $review --batch 005 --hub
```

## Batch 006 (Power grid: reactor, storage, solar & transmission)

`tools/model_art/power_grid.py` (`nuclear-reactor`, `7,972` tris; `accumulator`, `3,664` tris; `solar-panel`, `1,488` tris; `medium-electric-pole`, `2,052` tris; and `big-electric-pole`, `2,568` tris) paired with Factorio 2.1 HR multi-layer reference compositing in `tools/model_art/extract_refs.py`. Both electric poles preserve exact `client/scripts/world/wires.gd` `POLE_POINTS` insulator coordinates.

```powershell
$review = "art-src/model-review/batch-006"
python tools/model_art/extract_refs.py --out $review nuclear-reactor accumulator solar-panel medium-electric-pole big-electric-pole
python tools/model_art/build.py --models nuclear-reactor,accumulator,solar-panel,medium-electric-pole,big-electric-pole --report "$review/validation.json"
python tools/model_art/capture.py --godot $env:GODOT --script res://tests/art_4dir.gd --shots dir4 --out $review nuclear-reactor accumulator solar-panel medium-electric-pole big-electric-pole
python tools/model_art/compare_4dir.py $review nuclear-reactor accumulator solar-panel medium-electric-pole big-electric-pole
python tools/model_art/gallery.py $review --batch 006 --hub
```

## Batch 007 (Infrastructure & fluid logistics)

`tools/model_art/infra_logistics.py` (`substation`, `2,584` tris matching `wires.gd` `POLE_POINTS`; `beacon`, `4,744` tris octagonal hose-pit and rotating ribbed spire; `roboport`, `3,412` tris octagonal bay doors and four corner charging trusses; `storage-tank`, `4,272` tris with planar-mapped conical lid and 4 Zenith fluid ports; and `offshore-pump` across 4 directional GLBs, `2,406` tris each with exposed 10:14 drive gears, opposing slotted pistons, and Zenith outlet coupling).

```powershell
$review = "art-src/model-review/batch-007"
python tools/model_art/extract_refs.py --out $review substation beacon roboport storage-tank offshore-pump
python tools/model_art/build.py --models substation,beacon,roboport,storage-tank,offshore-pump --report "$review/validation.json"
python tools/model_art/check_ports.py --local . --profile zenith --models storage-tank,offshore-pump --report "$review/ports/zenith.json"
python tools/model_art/capture.py --godot $env:GODOT --script res://tests/art_4dir.gd --shots dir4 --out $review substation beacon roboport storage-tank offshore-pump
python tools/model_art/compare_4dir.py $review substation beacon roboport storage-tank offshore-pump
python tools/model_art/gallery.py $review --batch 007 --hub
```

## Batches 008–011 (20-model circuits, Space Age, orbital, rail & heat wave)

- **Batch 008 (`tools/model_art/circuits_signals.py`):** `arithmetic-combinator` (`1,402` tris), `decider-combinator` (`1,356` tris), `constant-combinator` (`816` tris), `small-lamp` (`412` tris matching `lamp_lights.gd` height `0.60`), and `programmable-speaker` (`1,016` tris). Uses slot 64 `'signal_red'` LED emissive swatch.
- **Batch 009 (`tools/model_art/space_industrial.py`):** `crusher` (`3,276` tris + `crusher-east` `2,974` tris), `recycler` (`8,170` tris), `big-mining-drill` (`7,308` tris, 4 Zenith ports), `cryogenic-plant` (`13,716` tris, 6 Zenith ports), and `biochamber` (`5,998` tris, 4 Zenith ports).
- **Batch 010 (`tools/model_art/space_orbital.py`):** `asteroid-collector` (`9,922` tris preserving `collectors.gd` reach pivots), `thruster` (`12,918` tris including the animated exhaust, 4 Zenith fuel/oxidizer ports), `agricultural-tower` (`5,012` tris), `biolab` (`10,954` tris), and `train-stop` (`2,920` tris).
- **Batch 011 (`tools/model_art/orbital_infra.py`):** `space-platform-hub` (`15,012` tris preserving cargo-pod hatch hooks), `cargo-bay` + 12 modular autotile variants (`5,572` base tris), `rail-signal` (`912` tris) and `rail-chain-signal` (`708` tris) preserving `anim_lit_*` nodes, and all 17 `heat-pipe` tile pieces (`184–440` tris preserving `'hot'` thermal glow).

## Batches 012–015 (11 Wube3DP replacements + 9 Space Age & grid entities)

Expanded `finish.py` / `forge.py` virtual swatch grid (`GRID = 16`, added `purple`, `plasma`, `wood`) while preserving all `Zenith.zip` artist models and skipping non-Wube3DP FUE5 models.

- **Batch 012 (`tools/model_art/wube_core.py`):** `wooden-chest` (`772` tris), `iron-chest` (`752` tris), `steel-chest` (`960` tris), `small-electric-pole` (`1,100` tris hitting exact `wires.gd` `POLE_POINTS`), and `stone-furnace` (`1,054` tris, open firebox matching `working_glow.gd`).
- **Batch 013 (`tools/model_art/logistic_chests.py`):** `active-provider-chest`, `passive-provider-chest`, `storage-chest`, `buffer-chest`, and `requester-chest` (`1,232` tris each, muted Factorio colors + `anim_hatch_w`/`anim_hatch_e` split iris hatches).
- **Batch 014 (`tools/model_art/fulgora_thermal.py`):** `steel-furnace` (`2,644` tris, `working_glow.gd` grate), `heating-tower` (`4,428` tris, 4 twin-copper `heat-pipe` junctions), `lightning-rod` (`2,056` tris) and `lightning-collector` (`3,136` tris) preserving `anim_lit_strike`, and `fusion-reactor` (`9,288` tris, 4 Zenith coolant ports + `CryoFan`).
- **Batch 015 (`tools/model_art/orbital_grid.py`):** `fusion-generator` (`5,926` tris, 2 Zenith north coolant ports + 12:8 meshing gear drive), `cargo-landing-pad` (`5,332` tris, `PadTurbine` & `RadarDish`), `selector-combinator` (`1,504` tris), `display-panel` (`852` tris), and `power-switch` (`1,368` tris, hinged `SwitchBlade`).
