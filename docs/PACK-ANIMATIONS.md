# Animation overrides for model packs

Put an optional `animations` object in the same `pack.json` as your model. Reapply the pack in **Model packs** after changing the file. For ZIPs, replace the archive with the updated manifest inside it. Existing packs keep Zenith's built-in behaviour. To compare the same mesh against that behaviour, start the client with `-- --pack-animations=off`.

The pack supplying the selected model owns its motion. A per-building choice takes effect independently of nearby buildings. A profile has no access to scripts or arbitrary files. It changes what the client draws. Factorio still controls the entity state, item transfers, position, work updates and launch order.

## A first working example

In your assembler GLB, put the origin of a mesh called `Chuck` on its shaft. Put the press head under a separate node called `anim_press`. Add these fields to the pack manifest.

```json
{
  "name": "Press demonstration",
  "animations": {
    "assembling-machine-1": {
      "nodes": { "Chuck": "spin_chuck" },
      "parts": {
        "spin_chuck": { "mode": "spin", "axis": [0, 1, 0], "period": 1.6 },
        "press": { "mode": "cycle", "wave": "out", "slide": [0, -0.28, 0], "period": 1.6 }
      }
    }
  }
}
```

Both parts follow the working clock. Preview the model, then check it while the building starts and stops. Use the same period for a shared shaft. For two meshing external gears with 12 and 24 teeth, use speeds of `1` and `-0.5` on the same base period, with a tooth-to-gap phase offset. For a multi-link mechanism, key the constrained mechanism in the source DCC tool and export a looping clip. Independent strokes cannot guarantee constant rod length.

## How the client selects a profile

- Use lowercase model keys without the file extension. Exact model and asset basename matches take precedence over patterns such as `"assembling-machine-*"`. Patterns use the first match in file order. A copied belt tier can inherit the supplying base file's settings. One profile wins. Patterns do not merge.
- `nodes` maps a case-sensitive artist node name to a rigid part identifier. The optional `anim_` prefix is accepted on the target. Keep targets to identifiers such as `spin_chuck`. Reserve `baked` and `glow*` for actual baked and emissive exports. Bind separate sibling objects. An already selected parent owns its subtree.
- `parts` keys are case-sensitive. The `anim_` prefix is optional. A specific name such as `gear.001` wins over `gear`, followed by patterns such as `gear*`. Use unique names for parts with independent movement.
- Missing or invalid fields fall back individually. The client ignores unknown fields, non-finite numbers, invalid axes and out-of-range values. Use JSON numbers and booleans. Distances are tiles, +Y is up and north is −Z. Angles are radians, times are seconds.

## Part settings

| Field | Meaning |
|---|---|
| `mode` | `default` keeps the normal driver. `spin` turns a rigid part, `cycle` repeats a stroke, `hatch` follows open/close state, `baked` loops actual baked data, `still` holds the rest pose. `enabled: false` also selects still. |
| `axis`, `pivot`, `slide` | Three numbers per vector, each within ±256. The axis is local to the pivot and normalized on load. Pivot replaces its origin in model space. The slide vector sets the full translation. Use a zero slide for pure rotation. |
| `period`, `speed`, `phase` | Seconds per cycle (0.01–3600), signed rate multiplier (−64–64), offset in turns (−100–100). Negative speed reverses loops. A state-driven opening uses the magnitude of speed. |
| `wave`, `angle` | `out` for a stroke from rest and back, `swing` for either side of rest, `spin` for uniform travel. Angle sets rotation amplitude (±16 turns). Use whole turns for uninterrupted spinning cycles. |
| `always`, `scatter`, `upright`, `flicker` | Boolean options for the continuous clock, per-instance phase variation, orientation and lit material flicker. Keep scatter off for coupled parts. |
| `time`, `open` | Full opening time (0.01–3600) and open amount (0–8, normally 1). A gate, switch, roboport and silo keep their own state signals. |
| `types`, `reach` | For proximity hatches, a list of mover types such as `["cargo-pod"]` and a search radius (0.01–32). |

For baked models set `"clip": "Working"` or `"clips": ["Press", "Feed"]` in the model profile. Names must match exported actions exactly. The listed clips play together. Use one clip when actions are alternatives. If any name is missing the client retains the original set. Up to 64 distinct names are read. Use `"parts": {"baked": {"period": 2, "speed": 0.8}}` to adjust playback. Baked joint transforms keep the GLB's coordinate space.

## Rocket silo and orbital transport

See the [complete Foundry Orbital manifest](../model-packs/foundry-orbital/pack.json). Put `launch` on `rocket-silo`, the model that owns the pad. Supply `rocket-silo-rocket.glb` alongside it for a matched transport. This small override changes only the doors and smoke.

```json
{
  "animations": {
    "rocket-silo": {
      "launch": { "door_time": 3.85, "smoke_intensity": 0.2 }
    }
  }
}
```

| Launch fields | Units and limits |
|---|---|
| `door_time`, `rise_time`, `blink_time`, `elevator_return_time` | 0.1–30 seconds. Explicit part `time` takes precedence over `door_time`. |
| `sink`, `rise_depth`, `clearance` | Base depth when raised (0–64), additional descent when stowed (0.1–64), height required to clear the doors (0–10). The shaft depth is sink plus rise depth. |
| `ignite_after`, `engine_start`, `lift_after` | Delay from launch order to ignition (0–30), ignition ramp duration (0.05–30), delay from order to liftoff (0.1–45). |
| `climb_scale`, `climb_power` | Height gained in tiles is scale (0.01–10) times seconds since liftoff raised to power (1–4). A ridden flight uses the game's reported progress when available. |
| `clamp_count`, `clamp_angle`, `clamp_radius`, `clamp_height` | Number of equally spaced arms (integer 0–12), starting angle (±one turn), fraction of the shaft radius (0.1–1.5), vertical offset (−16–1). |
| `clamp_open_pitch`, `clamp_closed_pitch`, `clamp_open_scale`, `clamp_closed_scale` | End pose angles (±π) and reach multipliers (0.1–6). |
| `clamp_engage_time`, `clamp_release_time` | 0.05–15 seconds. |
| `smoke_intensity`, `plume_scale`, `shake_scale` | Visual multipliers from 0–3. Zero suppresses that effect. |

The enhanced renderer derives the shaft centre and radius from the door meshes. Keep the door bounds tight and the transport origin at its base. Check clearance with the radius of the moving parts included. The legacy `--rocket-vfx=old` renderer has no 3D shaft or arms. The new options do not lengthen simulation phases. If movement takes longer than the phase, the next state can arrive before it finishes. Keep the door stroke ahead of the lift, check the clamps before departure and verify the closing path.

## Other model controllers

| Profile | Fields and scope |
|---|---|
| `belt` | `speed` (−16–16) scales the visual slat scroll. `chevron_period` (0.01–64) sets stripe repetition. Check item alignment at normal speed. |
| `arm` | `close_scale` and `grip_scale` (0–2) scale the authored inserter pincer angles for empty and loaded poses. The simulation supplies the hand target. |
| `robot` | `bob` (0–1 tile) and `bob_rate` (0–16 cycles per second) apply to logistic and construction robots. `grip` (0–π) sets the batched logistic robot cargo closure when cargo grip is enabled. |
| `gait` | On supported walking rigs, `stride` (0.05–64 tiles per loop), `idle_rate` (0–16), and `swing` and `lift` multipliers (0–2). |
| `pod` | Cargo pods open above `open_height` (0–500 tiles) over `open_time` (0.01–60 seconds). Set `antenna_rise` (0–8 tiles), `antenna_fraction` (0.01–0.99 of that time), `panel_angle` (±π) and `thrust_speed` (0–64 tiles per second). |
| `walker` | Articulated walkers accept `bob_idle` and `bob_walk` (0–1 tile), `bob_rate` (0–16), `knee_at` (0.05–0.95 of the hip-to-foot span) and `step_size` (0.05–12 tiles). Reported feet keep their simulation targets. |
| `chassis` | Enhanced vehicle `pitch`, `roll` and `heave` multipliers (0–3). Use zero to suppress the corresponding sprung motion. |
| Vehicle `parts` | Wheels use distance, radius and signed `speed` with `phase` in turns. A wheel `period` calibrates radius at preview speed. Steering takes `angle` and `speed`. Enhanced tracks support rate and phase. Fans, rotors, propellers, impellers, flywheels, cranks, slides and pistons can use timed modes. Choose an explicit spin or cycle to drive a custom rigid attachment. Legacy vehicle animation retains its dedicated track behaviour. |
| Character `actions` | In the skinned `character` profile, map `Idle1` (or `Idle`), `Idle2`, `Idle3`, `Movement_Forwards` (or `Walk`) and `Mining` to entries like `{"clip":"CarryWalk","speed":0.85}`. Exact keys win. Playback multiplies the current rate by 0–16. A missing clip preserves the default action and rate. |

These controls use existing renderers and state signals. The special-purpose controllers for leg placement, legacy and mech character rigs, companions and other client effects still have built-in behaviour. This format does not load executable scripts or replace arbitrary state machines.

## Verification

Run `python tools/check.py --done --area models --downstream` with the project environment. The six `pack_*_test.gd` scripts exercise manifest selection, clip baking, rigid motion, launch, vehicle, character and gait controls. See [Foundry](FOUNDRY.md) for the staged launch capture and geometry checks. Repeat with the same assets and `--pack-animations=off` to isolate motion changes.
