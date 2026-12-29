# Model pack entities

Every entity a model pack can replace, with the names its models have. Part of the [model pack standard](MODEL-PACK-STANDARD.md); new to packs? Start with the [quick start](MODELLERS.md).

This page is made by `python tools/models/pack_entities.py`. Don't edit it by hand.

## How to read the tables

- **Model**: the entity's Factorio name. Your file is `<name>.glb`.
- **Tiles**: its footprint facing north, east-west × north-south. One tile is one metre.
- **Pieces**: the other files a complete set has. A piece is the name plus the suffix, so `transport-belt` with `-curve-left` is `transport-belt-curve-left.glb`. *No plain model* means only the pieces are drawn.
- **Optional**: pieces the client can do without. The [standard](MODEL-PACK-STANDARD.md#9-tilesets-and-variants) says what it draws instead.
- **Triangles**: the most a model may have at the *Standard* level (section 5).
- **Moves in Zenith's model**: the moving parts of Zenith's own model of it, as a starting point. `clip` means one glTF animation. Your model may move other things, or nothing.
- **Drawn from**: the model Zenith uses for this entity, recoloured or scaled, when no pack has one of its own. A pack is complete without it.

There are **292 entities** in 31 groups.

| Set | Entities | What is in it |
|---|---:|---|
| **Base game** (`base`) | 109 | Everything a player builds, drives or fights with the base game alone |
| **Space Age and Elevated Rails** (`space-age`) | 51 | What those add to build, drive and fight |
| **Nature** (`nature`) | 102 | Ores, trees, rocks, cliffs, plants, ruins and asteroids |
| **Extras** (`extra`) | 30 | Editor entities, old saves, the crash site and other rare things |

## Base game

### Belts

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `transport-belt` | 1 × 1 | `-curve-left` `-curve-right` | `-start` `-end` | 1,500 |  | §9.1. The surface that moves is the material `belt_surface` |
| `fast-transport-belt` | 1 × 1 | `-curve-left` `-curve-right` | `-start` `-end` | 1,500 |  | Needs its own model: `transport-belt` is recoloured only when the player picks your pack for it (§9.1) |
| `express-transport-belt` | 1 × 1 | `-curve-left` `-curve-right` | `-start` `-end` | 1,500 |  | Needs its own model: `transport-belt` is recoloured only when the player picks your pack for it (§9.1) |
| `underground-belt` | 1 × 1 | `-input` `-output` *(no plain model)* |  | 1,500 |  | §9.1 |
| `fast-underground-belt` | 1 × 1 | `-input` `-output` *(no plain model)* |  | 1,500 |  | Needs its own model: `underground-belt` is recoloured only when the player picks your pack for it (§9.1) |
| `express-underground-belt` | 1 × 1 | `-input` `-output` *(no plain model)* |  | 1,500 |  | Needs its own model: `underground-belt` is recoloured only when the player picks your pack for it (§9.1) |
| `splitter` | 2 × 1 |  |  | 3,000 | `clip` | §9.1. Two tiles wide, centred on the line between them |
| `fast-splitter` | 2 × 1 |  |  | 3,000 | `clip` | Needs its own model: `splitter` is recoloured only when the player picks your pack for it (§9.1) |
| `express-splitter` | 2 × 1 |  |  | 3,000 | `clip` | Needs its own model: `splitter` is recoloured only when the player picks your pack for it (§9.1) |

### Inserters

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `burner-inserter` | 1 × 1 |  | `-east` `-south` `-west` | 1,500 |  |  |
| `inserter` | 1 × 1 |  | `-east` `-south` `-west` | 1,500 |  | §8.7. The arm is its own rig |
| `long-handed-inserter` | 1 × 1 |  | `-east` `-south` `-west` | 1,500 |  |  |
| `fast-inserter` | 1 × 1 |  | `-east` `-south` `-west` | 1,500 |  |  |
| `bulk-inserter` | 1 × 1 |  | `-east` `-south` `-west` | 1,500 |  |  |

### Chests

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `wooden-chest` | 1 × 1 |  |  | 1,500 |  |  |
| `iron-chest` | 1 × 1 |  |  | 1,500 |  |  |
| `steel-chest` | 1 × 1 |  |  | 1,500 |  |  |
| `active-provider-chest` | 1 × 1 |  |  | 1,500 | `anim_hatch_w` `anim_hatch_e` |  |
| `passive-provider-chest` | 1 × 1 |  |  | 1,500 | `anim_hatch_w` `anim_hatch_e` |  |
| `storage-chest` | 1 × 1 |  |  | 1,500 | `anim_hatch_w` `anim_hatch_e` |  |
| `buffer-chest` | 1 × 1 |  |  | 1,500 | `anim_hatch_w` `anim_hatch_e` |  |
| `requester-chest` | 1 × 1 |  |  | 1,500 | `anim_hatch_w` `anim_hatch_e` |  |

### Pipes and fluids

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `pipe` | 1 × 1 | 16 shapes (§9.2) | `-…-window` | 1,500 |  | §9.2 |
| `pipe-to-ground` | 1 × 1 |  | `-east` `-south` `-west` | 1,500 |  |  |
| `storage-tank` | 3 × 3 |  |  | 10,000 |  |  |
| `pump` | 1 × 2 |  | `-wagon-arm-mast` `-wagon-arm-boom` `-wagon-arm-clamp` | 10,000 | `clip` | `-wagon-arm-…` is its arm to a standing fluid wagon: post, a tile of hose, claw |
| `offshore-pump` | 1.2 × 2 |  | `-east` `-south` `-west` | 10,000 | `clip` | The origin is its land tile; the pump reaches north over the water |

### Power

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `boiler` | 3 × 2 |  | `-east` `-south` `-west` | 10,000 |  |  |
| `steam-engine` | 3 × 5 |  | `-east` | 14,000 | `clip` |  |
| `solar-panel` | 3 × 3 |  |  | 10,000 |  |  |
| `accumulator` | 2 × 2 |  |  | 10,000 | `anim_lit_charge` `anim_lit_discharge` |  |
| `nuclear-reactor` | 5 × 5 |  |  | 10,000 |  |  |
| `heat-pipe` | 1 × 1 | 16 shapes (§9.2) | `-…-window` | 1,500 |  | §9.2 |
| `heat-exchanger` | 3 × 2 |  |  | 10,000 |  |  |
| `steam-turbine` | 3 × 5 |  |  | 10,000 | `clip` |  |
| `small-electric-pole` | 1 × 1 |  |  | 1,500 |  |  |
| `medium-electric-pole` | 1 × 1 |  |  | 2,500 |  |  |
| `big-electric-pole` | 2 × 2 |  |  | 10,000 |  |  |
| `substation` | 2 × 2 |  |  | 10,000 |  |  |
| `power-switch` | 2 × 2 |  |  | 10,000 | `anim_switch` `clip` |  |

### Mining and smelting

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `burner-mining-drill` | 2 × 2 |  | `-east` `-south` `-west` | 10,000 | `clip` |  |
| `electric-mining-drill` | 3 × 3 |  | `-wet` | 20,000 |  | `-wet` is drawn over it while it mines with a fluid |
| `pumpjack` | 3 × 3 |  | `-east` `-south` `-west` | 10,000 | `clip` |  |
| `stone-furnace` | 2 × 2 |  |  | 10,000 |  |  |
| `steel-furnace` | 2 × 2 |  |  | 10,000 |  |  |
| `electric-furnace` | 3 × 3 |  |  | 10,000 | `clip` |  |

### Production

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `assembling-machine-1` | 3 × 3 |  |  | 16,000 | `clip` |  |
| `assembling-machine-2` | 3 × 3 |  |  | 10,000 | `clip` |  |
| `assembling-machine-3` | 3 × 3 |  |  | 10,000 | `clip` |  |
| `oil-refinery` | 5 × 5 |  |  | 10,000 | `clip` |  |
| `chemical-plant` | 3 × 3 |  | `-east` `-south` `-west` | 10,000 | `clip` |  |
| `centrifuge` | 3 × 3 |  |  | 10,000 | `clip` |  |
| `lab` | 3 × 3 |  |  | 10,000 | `clip` |  |
| `beacon` | 3 × 3 |  |  | 10,000 |  |  |
| `rocket-silo` | 9 × 9 |  |  | 10,000 | `anim_door_silo_e` `anim_door_silo_w` `anim_fan_silo` `anim_lift_silo` | §8.11 |
| `rocket-silo-rocket` | 4.2 × 4.2 |  |  | 10,000 |  | §8.11 |

### Circuits, lamps and radar

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `small-lamp` | 1 × 1 |  |  | 1,500 |  |  |
| `arithmetic-combinator` | 1 × 2 |  |  | 10,000 |  |  |
| `decider-combinator` | 1 × 2 |  |  | 10,000 |  |  |
| `selector-combinator` | 1 × 2 |  |  | 10,000 |  |  |
| `constant-combinator` | 1 × 1 |  |  | 10,000 |  |  |
| `programmable-speaker` | 1 × 1 |  |  | 10,000 |  |  |
| `display-panel` | 1 × 1 |  |  | 10,000 | `anim_upright_still` |  |
| `radar` | 3 × 3 |  |  | 10,000 | `clip` |  |

### Robots

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `roboport` | 4 × 4 |  |  | 10,000 | `anim_door_n` `anim_door_s` `anim_charge` `clip` |  |
| `logistic-robot` | 0.8 × 0.8 |  |  | 3,000 | `anim_lamp_cargo` `anim_lamp_empty` `anim_thrusters` | §8.10. Origin at the middle of the body |
| `construction-robot` | 0.6 × 0.6 |  |  | 3,000 | `anim_arms` `anim_lamp_nozzle` | §8.10. Origin at the middle of the body |
| `defender` | 0.8 × 0.8 |  |  | 1,500 |  |  |
| `distractor` | 0.8 × 0.8 |  |  | 1,500 |  |  |
| `destroyer` | 0.8 × 0.8 |  |  | 1,500 |  |  |

### Railway

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `straight-rail` | 2.4 × 2.1 | `-ne` |  | 6,000 |  | §9.4 |
| `half-diagonal-rail` | 4.1 × 5.1 | `-ne` |  | 6,000 |  |  |
| `curved-rail-a` | 3.2 × 5.6 | `-ne` |  | 6,000 |  |  |
| `curved-rail-b` | 4.9 × 5.4 | `-ne` |  | 6,000 |  |  |
| `rail-signal` | 0.9 × 1.3 |  |  | 3,000 | `anim_lit_green` `anim_lit_yellow` `anim_lit_red` | §9.4. The client nudges it beside the rail |
| `rail-chain-signal` | 1 × 1 |  |  | 3,000 | `anim_lit_blue` `anim_lit_green` `anim_lit_red` `anim_lit_yellow` | §9.4. The client nudges it beside the rail |
| `train-stop` | 1.8 × 1.8 |  |  | 10,000 |  |  |
| `locomotive` | 2 × 6 |  |  | 16,000 | `anim_wheel_rail` | §8.6 |
| `cargo-wagon` | 2 × 6 |  |  | 16,000 | `anim_wheel_rail` `anim_door_wagon_w` `anim_door_wagon_e` | §8.6 |
| `fluid-wagon` | 2 × 6 |  |  | 16,000 | `anim_wheel_rail` | §8.6 |
| `artillery-wagon` | 2 × 6 |  |  | 10,000 | `anim_wheel_rail` `anim_turret_head` `anim_turret_barrel` | §8.6 |

### Vehicles

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `car` | 1.4 × 2 |  |  | 10,000 | `anim_wheel_front` `anim_steer_front` `anim_wheel_rear` `anim_headlight` `anim_engine_fan` `anim_turret_head` `anim_turret_barrel` | §8.6 |
| `tank` | 1.8 × 2.6 |  |  | 10,000 | `anim_wheel_track` `anim_tread_l` `anim_tread_r` `anim_headlight` `anim_turret_head` `anim_turret_barrel` `anim_turret_coax` | §8.6 |
| `spidertron` | 2 × 2 |  |  | 10,000 | `anim_torso` `anim_leg_upper` `anim_leg_lower` | §8.8. The client places every leg |

### Defence

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `stone-wall` | 1 × 1 | 16 shapes (§9.3) | `-<shape>-fill` `-gate-…` | 1,500 |  | §9.3 |
| `gate` | 1 × 1 |  |  | 3,000 | `clip` | §9.3 |
| `gun-turret` | 2 × 2 |  |  | 10,000 | `clip` | §8.5 |
| `laser-turret` | 2 × 2 |  |  | 10,000 | `anim_turret_head` | §8.5 |
| `flamethrower-turret` | 2 × 3 |  |  | 10,000 | `anim_turret_head` | §8.5 |
| `artillery-turret` | 3 × 3 |  |  | 10,000 | `anim_turret_head` | §8.5 |
| `land-mine` | 1 × 1 |  |  | 1,500 |  |  |

### Character

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `character` | 0.8 × 0.8 |  | `-gun` `-corpse` `-armor-2` `-armor-3` `-mech-armor` | 9,000 |  | §8.9. Skeleton and clip names matter |

### Enemies of Nauvis

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `small-biter` | 0.7 × 0.9 |  |  | 9,000 |  | Drawn from `big-biter`, at 0.5×, recoloured |
| `medium-biter` | 0.98 × 1.26 |  |  | 9,000 |  | Drawn from `big-biter`, at 0.7×, recoloured |
| `big-biter` | 1.4 × 1.8 |  | `-attack` `-corpse` `-corpse-1` `-corpse-2` `-corpse-3` | 9,000 |  |  |
| `behemoth-biter` | 1.68 × 2.16 |  |  | 9,000 |  | Drawn from `big-biter`, at 1.2×, recoloured |
| `small-spitter` | 0.7 × 1 |  |  | 9,000 |  | Drawn from `big-spitter`, at 0.5×, recoloured |
| `medium-spitter` | 0.98 × 1.4 |  |  | 9,000 |  | Drawn from `big-spitter`, at 0.7×, recoloured |
| `big-spitter` | 1.4 × 2 |  | `-attack` `-corpse` `-corpse-1` `-corpse-2` `-corpse-3` | 9,000 |  |  |
| `behemoth-spitter` | 1.68 × 2.4 |  |  | 9,000 |  | Drawn from `big-spitter`, at 1.2×, recoloured |
| `small-worm-turret` | 1.82 × 1.82 |  |  | 9,000 |  | Drawn from `big-worm-turret`, at 0.65×, recoloured. §8.12 |
| `medium-worm-turret` | 2.32 × 2.32 |  |  | 9,000 |  | Drawn from `big-worm-turret`, at 0.83×, recoloured |
| `big-worm-turret` | 2.8 × 2.8 |  | `-corpse` | 9,000 |  |  |
| `behemoth-worm-turret` | 3.36 × 3.36 |  |  | 9,000 |  | Drawn from `big-worm-turret`, at 1.2×, recoloured |
| `biter-spawner` | 5 × 5 |  | `-corpse` | 12,000 |  |  |
| `spitter-spawner` | 5 × 5 |  |  | 12,000 |  | Drawn from `biter-spawner`, at 1×, recoloured |

### Landing pad and cargo pod

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `cargo-landing-pad` | 8 × 8 |  |  | 20,000 | `anim_lid_pad` `clip` |  |
| `cargo-pod` | 1.2 × 1.2 |  |  | 3,000 | `anim_antenna` `anim_flame` `anim_panel` |  |
| `cargo-pod-container` | 3.3 × 2.8 |  |  | 3,000 |  |  |

## Space Age and Elevated Rails

### Space Age logistics

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `turbo-transport-belt` | 1 × 1 | `-curve-left` `-curve-right` | `-start` `-end` | 1,500 |  | Needs its own model: `transport-belt` is recoloured only when the player picks your pack for it (§9.1) |
| `turbo-underground-belt` | 1 × 1 | `-input` `-output` *(no plain model)* |  | 1,500 |  | Needs its own model: `underground-belt` is recoloured only when the player picks your pack for it (§9.1) |
| `turbo-splitter` | 2 × 1 |  |  | 3,000 | `clip` | Needs its own model: `splitter` is recoloured only when the player picks your pack for it (§9.1) |
| `stack-inserter` | 1 × 1 |  | `-east` `-south` `-west` | 1,500 |  |  |

### Space Age machines

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `foundry` | 5 × 5 |  |  | 14,000 | `clip` | Always drawn facing north, whichever way it is built |
| `big-mining-drill` | 5 × 5 |  |  | 10,000 | `clip` |  |
| `electromagnetic-plant` | 4 × 4 |  |  | 15,000 | `clip` |  |
| `recycler` | 1.8 × 3.7 |  |  | 10,000 | `anim_glow_recycler_lamp` `clip` |  |
| `biochamber` | 3 × 3 |  |  | 14,000 | `anim_glow_biochamber` `clip` |  |
| `agricultural-tower` | 3 × 3 |  |  | 14,000 | `anim_glow_tower` `clip` |  |
| `biolab` | 5 × 5 |  |  | 14,000 | `anim_glow_biolab` `clip` |  |
| `captive-biter-spawner` | 5 × 5 |  |  | 14,000 | `anim_pads_captive` `anim_bellows_captive` |  |
| `cryogenic-plant` | 5 × 5 |  |  | 14,000 | `anim_glow_cryo_gauge` `clip` |  |
| `heating-tower` | 3 × 3 |  |  | 14,000 | `anim_glow_fire` `anim_glow_heat` |  |
| `fusion-reactor` | 6 × 6 |  |  | 14,000 | `anim_glow_plasma` `clip` |  |
| `fusion-generator` | 3 × 5 |  |  | 14,000 | `anim_glow_plasma` `clip` |  |
| `lightning-rod` | 1 × 1 |  |  | 3,000 | `anim_lit_strike` |  |
| `lightning-collector` | 2 × 2 |  |  | 10,000 | `anim_lit_strike` |  |
| `landing-pad-unloading-bay` | 4.3 × 5 |  |  | 10,000 |  |  |

### Space platforms

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `space-platform-hub` | 8 × 8 |  |  | 20,000 | `anim_glow_cockpit` `anim_glow_panel` |  |
| `cargo-bay` | 4 × 4 | 12 edge pieces (§9.5) |  | 10,000 |  | §9.5. The edge pieces are 2 x 2 each |
| `thruster` | 4 × 8 |  |  | 16,000 | `anim_spin_fan` `anim_spin_rotor` `anim_glow_flame` `anim_glow_orbital` | The bell hangs below the ground plane, off the platform's south edge |
| `asteroid-collector` | 3 × 3 |  |  | 10,000 | `anim_reach_collector_head` `anim_reach_collector_claw_l` `anim_reach_collector_claw_r` `anim_reach_collector_link_a` `anim_reach_collector_link_b` `anim_reach_collector_link_c` `anim_reach_collector_link_d` `anim_reach_collector_link_e` `anim_reach_collector_link_f` `anim_reach_collector_link_g` `anim_reach_collector_link_h` `anim_reach_collector_link_i` `anim_reach_collector_link_j` `anim_reach_collector_link_k` `anim_reach_collector_link_l` `anim_reach_collector_link_m` `anim_reach_collector_link_n` `anim_reach_collector_link_o` `anim_reach_collector_link_p` `anim_reach_collector_link_q` `anim_reach_collector_link_r` `anim_reach_collector_link_s` `anim_reach_collector_link_t` `anim_reach_collector_link_u` `anim_reach_collector_link_v` `anim_reach_collector_link_w` `anim_reach_collector_link_x` `clip` | The chute hangs below the ground plane |
| `crusher` | 2 × 3 |  | `-east` | 10,000 | `clip` | Drawn along its axis only: south as north, west as east |

### Space Age turrets and robots

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `rocket-turret` | 3 × 3 |  |  | 10,000 | `anim_turret_head` | §8.5 |
| `tesla-turret` | 4 × 4 |  |  | 10,000 | `anim_turret_head` | §8.5 |
| `railgun-turret` | 3 × 5 |  |  | 10,000 | `anim_turret_head` | §8.5 |
| `capture-robot` | 2 × 2 |  |  | 4,500 | `anim_cable` |  |

### Elevated rails

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `elevated-straight-rail` | 2.4 × 2.1 | `-ne` |  | 9,000 |  |  |
| `elevated-half-diagonal-rail` | 4.1 × 5.1 | `-ne` |  | 9,000 |  |  |
| `elevated-curved-rail-a` | 3.2 × 5.6 | `-ne` |  | 9,000 |  |  |
| `elevated-curved-rail-b` | 4.9 × 5.4 | `-ne` |  | 9,000 |  |  |
| `rail-ramp` | 3.6 × 16 |  |  | 40,000 |  |  |
| `rail-support` | 3 × 3 |  |  | 10,000 |  |  |

### Enemies of Vulcanus and Gleba

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `demolisher-head` | 6 × 6 |  |  | 10,000 |  | §8.12. Modelled at the big demolisher's size |
| `demolisher-segment` | 9.12 × 3.04 |  |  | 10,000 |  | §8.12. Modelled at the big demolisher's size |
| `demolisher-tail` | 6 × 6 |  |  | 10,000 |  | §8.12. Modelled at the big demolisher's size |
| `small-wriggler-pentapod` | 1.08 × 1.08 |  |  | 3,000 |  | Drawn from `big-wriggler-pentapod`, at 0.6×, recoloured |
| `medium-wriggler-pentapod` | 1.44 × 1.44 |  |  | 3,000 |  | Drawn from `big-wriggler-pentapod`, at 0.8×, recoloured |
| `big-wriggler-pentapod` | 1.8 × 1.8 |  | `-attack` `-corpse` | 3,000 |  |  |
| `small-strafer-pentapod` | 2.7 × 2.7 |  | `-corpse` | 10,000 | `anim_leg_lower` `anim_leg_upper` |  |
| `medium-strafer-pentapod` | 3.6 × 3.6 |  | `-corpse` | 10,000 | `anim_leg_lower` `anim_leg_upper` |  |
| `big-strafer-pentapod` | 4.8 × 4.8 |  | `-corpse` | 10,000 | `anim_leg_lower` `anim_leg_upper` |  |
| `small-stomper-pentapod` | 4.5 × 4.5 |  | `-corpse` | 10,000 | `anim_leg_lower` `anim_leg_upper` |  |
| `medium-stomper-pentapod` | 6 × 6 |  | `-corpse` | 10,000 | `anim_leg_lower` `anim_leg_upper` |  |
| `big-stomper-pentapod` | 8 × 8 |  | `-corpse` | 10,000 | `anim_leg_lower` `anim_leg_upper` |  |
| `small-stomper-shell` | 3.56 × 2.87 |  |  | 20,000 |  |  |
| `medium-stomper-shell` | 4.75 × 3.83 |  |  | 20,000 |  |  |
| `big-stomper-shell` | 6.34 × 5.1 |  |  | 20,000 |  |  |
| `gleba-spawner` | 5 × 5 |  | `-corpse` | 10,000 |  |  |
| `gleba-spawner-small` | 3 × 3 |  |  | 10,000 |  |  |

## Nature

### Ores and vents

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `iron-ore` | 1 × 1 |  | `-rich` `-sparse` | 3,000 |  | §9.7 |
| `copper-ore` | 1 × 1 |  | `-rich` `-sparse` | 3,000 |  | §9.7 |
| `coal` | 1 × 1 |  | `-rich` `-sparse` | 3,000 |  | §9.7 |
| `stone` | 1 × 1 |  | `-rich` `-sparse` | 3,000 |  | §9.7 |
| `uranium-ore` | 1 × 1 |  | `-rich` `-sparse` | 3,000 |  | §9.7 |
| `tungsten-ore` | 1 × 1 |  |  | 3,000 |  |  |
| `calcite` | 1 × 1 |  |  | 3,000 |  |  |
| `scrap` | 1 × 1 |  |  | 8,000 |  |  |
| `crude-oil` | 3 × 3 |  |  | 3,000 |  |  |
| `sulfuric-acid-geyser` | 2.8 × 2.8 |  |  | 8,000 |  |  |
| `lithium-brine` | 1 × 1 |  |  | 3,000 |  |  |
| `fluorine-vent` | 1 × 1 |  |  | 3,000 |  |  |

### Trees and plants of Nauvis

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `tree-01` | 1 × 1 |  |  | 3,000 |  |  |
| `tree-02` | 1 × 1 |  |  | 3,000 |  |  |
| `tree-02-red` | 1 × 1 |  |  | 3,000 |  |  |
| `tree-03` | 1 × 1 |  |  | 3,000 |  |  |
| `tree-04` | 1 × 1 |  |  | 3,000 |  |  |
| `tree-05` | 1 × 1 |  |  | 3,000 |  |  |
| `tree-06` | 1 × 1 |  |  | 3,000 |  |  |
| `tree-06-brown` | 1 × 1 |  |  | 3,000 |  |  |
| `tree-07` | 1 × 1 |  |  | 3,000 |  |  |
| `tree-08` | 1 × 1 |  |  | 3,000 |  |  |
| `tree-08-brown` | 1 × 1 |  |  | 3,000 |  |  |
| `tree-08-red` | 1 × 1 |  |  | 3,000 |  |  |
| `tree-09` | 1 × 1 |  |  | 3,000 |  |  |
| `tree-09-brown` | 1 × 1 |  |  | 3,000 |  |  |
| `tree-09-red` | 1 × 1 |  |  | 3,000 |  |  |
| `tree-plant` | 1.6 × 1.6 |  |  | 3,500 |  |  |
| `dead-dry-hairy-tree` | 1 × 1 |  |  | 3,000 |  |  |
| `dead-grey-trunk` | 1 × 1 |  |  | 3,000 |  |  |
| `dead-tree-desert` | 1 × 1 |  |  | 3,000 |  |  |
| `dry-hairy-tree` | 1 × 1 |  |  | 3,000 |  |  |
| `dry-tree` | 1 × 1 |  |  | 3,000 |  |  |
| `fish` | 1 × 1 |  |  | 1,500 | `anim_tail_fish` |  |

### Rocks and cliffs

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `big-rock` | 2 × 2 |  |  | 3,000 |  |  |
| `huge-rock` | 3 × 3 |  |  | 3,000 |  |  |
| `big-sand-rock` | 2 × 2 |  |  | 3,000 |  |  |
| `cliff` | 4 × 4 | `-sides` `-outer` `-inner` `-exit` `-entrance` *(no plain model)* | `-sides-1` `-sides-2` `-sides-3` `-outer-1` `-outer-2` `-inner-1` `-inner-2` `-exit-1` `-entrance-1` | 3,000 |  | §9.6 |
| `cliff-vulcanus` | 4 × 4 | `-sides` `-outer` `-inner` `-exit` `-entrance` *(no plain model)* |  | 3,000 |  |  |
| `cliff-gleba` | 4 × 4 | `-sides` `-outer` `-inner` `-exit` `-entrance` *(no plain model)* |  | 5,000 |  |  |
| `cliff-fulgora` | 4 × 4 | `-sides` `-outer` `-inner` `-exit` `-entrance` *(no plain model)* |  | 3,000 |  |  |
| `crater-cliff` | 9.4 × 4.4 | `-sides` `-sides-ne` `-sides-e` `-sides-nw` *(no plain model)* |  | 3,000 |  | §9.6. Four parts of a ring; turned half round they are the other four |

### Vulcanus

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `big-volcanic-rock` | 1.5 × 1.5 |  |  | 8,000 |  |  |
| `big-volcanic-rock-hot` | 1.5 × 1.5 |  |  | 8,000 |  |  |
| `huge-volcanic-rock` | 3 × 2.2 |  |  | 8,000 |  |  |
| `huge-volcanic-rock-hot` | 3 × 2.2 |  |  | 8,000 |  |  |
| `vulcanus-chimney` | 2.4 × 2.4 |  |  | 8,000 |  |  |
| `vulcanus-chimney-faded` | 2.4 × 2.4 |  |  | 8,000 |  |  |
| `vulcanus-chimney-cold` | 2.4 × 2.4 |  |  | 8,000 |  |  |
| `vulcanus-chimney-short` | 1.8 × 1.4 |  |  | 8,000 |  |  |
| `vulcanus-chimney-truncated` | 1.8 × 1.4 |  |  | 8,000 |  |  |
| `ashland-lichen-tree` | 1 × 1 |  |  | 8,000 |  |  |
| `ashland-lichen-tree-flaming` | 1 × 1 |  |  | 8,000 |  |  |

### Fulgora

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `fulgoran-ruin-small` | 1.54 × 1.36 |  |  | 8,000 |  |  |
| `fulgoran-ruin-medium` | 2.42 × 1.72 |  |  | 8,000 |  |  |
| `fulgoran-ruin-stonehenge` | 3.12 × 2.64 |  |  | 8,000 |  |  |
| `fulgoran-ruin-big` | 3.54 × 2.98 |  |  | 8,000 |  |  |
| `fulgoran-ruin-huge` | 5.56 × 4.66 |  |  | 8,000 |  |  |
| `fulgoran-ruin-colossal` | 6.94 × 5.32 |  |  | 8,000 |  |  |
| `fulgoran-ruin-vault` | 13.76 × 8 |  |  | 20,000 |  |  |
| `fulgoran-ruin-attractor` | 2.42 × 2.42 |  |  | 8,000 |  |  |
| `fulgora-sunk-ruin-big` | 5 × 3.44 |  |  | 8,000 |  |  |
| `fulgora-sunk-ruin-medium-tall` | 2 × 2 |  |  | 8,000 |  |  |
| `fulgurite` | 2 × 1.8 |  |  | 8,000 |  |  |
| `fulgurite-small` | 1 × 1 |  |  | 8,000 |  |  |
| `big-fulgora-rock` | 2 × 2 |  |  | 3,000 |  |  |

### Gleba

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `yumako-tree` | 1 × 1 |  |  | 5,000 |  |  |
| `jellystem` | 1 × 1 |  |  | 5,000 |  |  |
| `boompuff` | 1 × 1 |  |  | 5,000 |  |  |
| `cuttlepop` | 1 × 1 |  |  | 5,000 |  |  |
| `funneltrunk` | 1 × 1 |  |  | 5,000 |  |  |
| `hairyclubnub` | 1 × 1 |  |  | 5,000 |  |  |
| `lickmaw` | 1 × 1 |  |  | 5,000 |  |  |
| `slipstack` | 1 × 1 |  |  | 5,000 |  |  |
| `stingfrond` | 1 × 1 |  |  | 5,000 | `anim_glow_on` |  |
| `sunnycomb` | 1 × 1 |  |  | 5,000 |  |  |
| `teflilly` | 1 × 1 |  |  | 5,000 |  |  |
| `water-cane` | 1 × 1 |  |  | 5,000 |  |  |
| `copper-stromatolite` | 1.4 × 1.4 |  |  | 8,000 |  |  |
| `iron-stromatolite` | 1.4 × 1.4 |  |  | 8,000 |  |  |

### Aquilo

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `lithium-iceberg-big` | 2 × 1.5 |  |  | 3,000 |  |  |
| `lithium-iceberg-huge` | 3.7 × 2.5 |  |  | 3,000 |  |  |

### Asteroids

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `small-metallic-asteroid` | 1.6 × 1.6 |  |  | 6,000 |  |  |
| `medium-metallic-asteroid` | 3 × 3 |  |  | 6,000 |  |  |
| `big-metallic-asteroid` | 4.6 × 4.6 |  |  | 6,000 |  |  |
| `huge-metallic-asteroid` | 9.5 × 9.5 |  |  | 6,000 |  |  |
| `small-carbonic-asteroid` | 1.6 × 1.6 |  |  | 6,000 |  |  |
| `medium-carbonic-asteroid` | 3 × 3 |  |  | 6,000 |  |  |
| `big-carbonic-asteroid` | 4.6 × 4.6 |  |  | 6,000 |  |  |
| `huge-carbonic-asteroid` | 9.5 × 9.5 |  |  | 6,000 |  |  |
| `small-oxide-asteroid` | 1.6 × 1.6 |  |  | 6,000 |  |  |
| `medium-oxide-asteroid` | 3 × 3 |  |  | 6,000 |  |  |
| `big-oxide-asteroid` | 4.6 × 4.6 |  |  | 6,000 |  |  |
| `huge-oxide-asteroid` | 9.5 × 9.5 |  |  | 6,000 |  |  |
| `small-promethium-asteroid` | 1.6 × 1.6 |  |  | 6,000 |  |  |
| `medium-promethium-asteroid` | 3 × 3 |  |  | 6,000 |  |  |
| `big-promethium-asteroid` | 4.6 × 4.6 |  |  | 6,000 |  |  |
| `huge-promethium-asteroid` | 9.5 × 9.5 |  |  | 6,000 |  |  |
| `metallic-asteroid-chunk` | 1.6 × 1.6 |  |  | 1,000 |  |  |
| `carbonic-asteroid-chunk` | 1.6 × 1.6 |  |  | 1,000 |  |  |
| `oxide-asteroid-chunk` | 1.6 × 1.6 |  |  | 1,000 |  |  |
| `promethium-asteroid-chunk` | 1.6 × 1.6 |  |  | 1,000 |  |  |

## Extras

### Crash site

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `crash-site-spaceship` | 15.6 × 7.8 |  |  | 40,000 |  |  |
| `crash-site-spaceship-wreck-big-1` | 2.3 × 1.3 |  |  | 3,000 |  |  |
| `crash-site-spaceship-wreck-big-2` | 2.9 × 2.9 |  |  | 3,000 |  |  |
| `crash-site-spaceship-wreck-medium-1` | 2.4 × 1.7 |  |  | 3,000 |  |  |
| `crash-site-spaceship-wreck-medium-2` | 2.1 × 1.6 |  |  | 3,000 |  |  |
| `crash-site-spaceship-wreck-medium-3` | 1.5 × 2.8 |  |  | 3,000 |  |  |
| `crash-site-spaceship-wreck-small-1` | 1.8 × 1.8 |  |  | 3,000 |  |  |
| `crash-site-spaceship-wreck-small-2` | 1.4 × 0.8 |  |  | 3,000 |  |  |
| `crash-site-spaceship-wreck-small-3` | 1.9 × 1.4 |  |  | 3,000 |  |  |
| `crash-site-spaceship-wreck-small-4` | 2 × 1.4 |  |  | 3,000 |  |  |
| `crash-site-spaceship-wreck-small-5` | 1.7 × 0.8 |  |  | 3,000 |  |  |
| `crash-site-spaceship-wreck-small-6` | 1.9 × 1 |  |  | 3,000 |  |  |
| `crash-site-chest-1` | 1 × 1 |  |  | 3,000 |  |  |
| `crash-site-chest-2` | 1 × 1 |  |  | 3,000 |  |  |

### Editor, scenario and old-save entities

| Model | Tiles | Pieces | Optional | Triangles | Moves in Zenith's model | Notes |
|---|---|---|---|---:|---|---|
| `loader` | 1 × 2 |  |  | 1,500 |  |  |
| `fast-loader` | 1 × 2 |  |  | 1,500 |  | Drawn from `loader`, recoloured |
| `express-loader` | 1 × 2 |  |  | 1,500 |  | Drawn from `loader`, recoloured |
| `turbo-loader` | 1 × 2 |  |  | 1,500 |  | Drawn from `loader`, recoloured |
| `loader-1x1` | 1 × 1 |  |  | 1,500 |  |  |
| `lane-splitter` | 1 × 1 |  |  | 3,000 | `anim_crank_split_ea` `anim_crank_split_eb` `anim_crank_split_wa` `anim_crank_split_wb` `anim_slide_split_rack` `anim_spin_gear` |  |
| `linked-belt` | 1 × 1 | `-input` `-output` *(no plain model)* |  | 1,500 |  | Drawn from `underground-belt`, recoloured |
| `one-way-valve` | 1 × 1 |  | `-east` `-south` `-west` | 3,000 |  |  |
| `overflow-valve` | 1 × 1 |  | `-east` `-south` `-west` | 3,000 |  |  |
| `top-up-valve` | 1 × 1 |  | `-east` `-south` `-west` | 3,000 |  |  |
| `infinity-pipe` | 1 × 1 | `-straight-vertical-single` `-straight-vertical` `-straight-horizontal` `-corner-up-right` `-corner-up-left` `-corner-down-right` `-corner-down-left` `-t-up` `-t-down` `-t-left` `-t-right` `-cross` `-ending-up` `-ending-down` `-ending-left` `-ending-right` | `-straight-vertical-window` `-straight-horizontal-window` | 1,500 |  | Drawn from `pipe`, recoloured |
| `infinity-cargo-wagon` | 2 × 6 |  |  | 16,000 | `anim_wheel_rail` `anim_door_wagon_w` `anim_door_wagon_e` |  |
| `burner-generator` | 3 × 5 |  | `-east` | 14,000 | `clip` | Drawn from `steam-engine`, as it is |
| `market` | 3 × 3 |  |  | 10,000 |  |  |
| `legacy-straight-rail` | 2.4 × 2.1 | `-ne` |  | 9,000 |  |  |
| `legacy-curved-rail` | 4.8 × 7.8 | `-ne` |  | 9,000 |  |  |

## Items

A model in the `items/` folder is an item on a belt, on the ground or in an inserter's hand: `items/<item name>.glb`, at most 1 × 1 tile and 500 triangles (standard section 9.8). Any item name works. Zenith's own pack has these 209:

`accumulator`, `active-provider-chest`, `advanced-circuit`, `agricultural-science-pack`, `agricultural-tower`, `arithmetic-combinator`, `artificial-jellynut-soil`, `artificial-yumako-soil`, `artillery-shell`, `assembling-machine-1`, `assembling-machine-2`, `assembling-machine-3`, `automation-science-pack`, `battery`, `beacon`, `big-electric-pole`, `biochamber`, `bioflux`, `biolab`, `bioplastic`, `biosulfur`, `biter-egg`, `boiler`, `buffer-chest`, `bulk-inserter`, `burner-inserter`, `burner-mining-drill`, `calcite`, `cannon-shell`, `captive-biter-spawner`, `capture-robot-rocket`, `carbon`, `carbon-fiber`, `carbonic-asteroid-chunk`, `cargo-wagon`, `centrifuge`, `chemical-plant`, `chemical-science-pack`, `cluster-grenade`, `coal`, `concrete`, `constant-combinator`, `construction-robot`, `copper-bacteria`, `copper-cable`, `copper-ore`, `copper-plate`, `cryogenic-science-pack`, `decider-combinator`, `defender-capsule`, `depleted-uranium-fuel-cell`, `destroyer-capsule`, `distractor-capsule`, `efficiency-module`, `efficiency-module-2`, `efficiency-module-3`, `electric-engine-unit`, `electric-furnace`, `electric-mining-drill`, `electromagnetic-science-pack`, `electronic-circuit`, `engine-unit`, `explosive-cannon-shell`, `explosive-rocket`, `explosive-uranium-cannon-shell`, `explosives`, `express-splitter`, `express-transport-belt`, `express-underground-belt`, `fast-inserter`, `fast-splitter`, `fast-transport-belt`, `fast-underground-belt`, `firearm-magazine`, `flamethrower-ammo`, `flamethrower-turret`, `fluid-wagon`, `flying-robot-frame`, `foundation`, `fusion-power-cell`, `gate`, `grenade`, `gun-turret`, `hazard-concrete`, `heat-exchanger`, `heat-pipe`, `heating-tower`, `holmium-ore`, `holmium-plate`, `ice`, `ice-platform`, `inserter`, `iron-bacteria`, `iron-chest`, `iron-gear-wheel`, `iron-ore`, `iron-plate`, `iron-stick`, `jelly`, `jellynut`, `jellynut-seed`, `lab`, `landfill`, `laser-turret`, `lithium`, `lithium-plate`, `locomotive`, `logistic-robot`, `logistic-science-pack`, `long-handed-inserter`, `low-density-structure`, `medium-electric-pole`, `metallic-asteroid-chunk`, `metallurgic-science-pack`, `military-science-pack`, `nuclear-fuel`, `nuclear-reactor`, `nutrients`, `offshore-pump`, `oil-refinery`, `overgrowth-jellynut-soil`, `overgrowth-yumako-soil`, `oxide-asteroid-chunk`, `passive-provider-chest`, `pentapod-egg`, `piercing-rounds-magazine`, `piercing-shotgun-shell`, `pipe`, `pipe-to-ground`, `plastic-bar`, `poison-capsule`, `processing-unit`, `production-science-pack`, `productivity-module`, `productivity-module-2`, `productivity-module-3`, `promethium-asteroid-chunk`, `promethium-science-pack`, `pump`, `pumpjack`, `quantum-processor`, `radar`, `rail`, `rail-chain-signal`, `rail-signal`, `railgun-ammo`, `refined-concrete`, `refined-hazard-concrete`, `repair-pack`, `requester-chest`, `roboport`, `rocket`, `rocket-fuel`, `rocket-turret`, `satellite`, `scrap`, `selector-combinator`, `shotgun-shell`, `slowdown-capsule`, `small-electric-pole`, `small-lamp`, `solar-panel`, `solid-fuel`, `space-platform-foundation`, `space-science-pack`, `speed-module`, `speed-module-2`, `speed-module-3`, `splitter`, `spoilage`, `stack-inserter`, `steam-engine`, `steam-turbine`, `steel-chest`, `steel-furnace`, `steel-plate`, `stone`, `stone-brick`, `stone-furnace`, `stone-wall`, `storage-chest`, `storage-tank`, `substation`, `sulfur`, `supercapacitor`, `superconductor`, `tesla-ammo`, `train-stop`, `transport-belt`, `tree-seed`, `tungsten-carbide`, `tungsten-ore`, `tungsten-plate`, `turbo-splitter`, `turbo-transport-belt`, `turbo-underground-belt`, `underground-belt`, `uranium-235`, `uranium-238`, `uranium-cannon-shell`, `uranium-fuel-cell`, `uranium-ore`, `uranium-rounds-magazine`, `utility-science-pack`, `wood`, `wooden-chest`, `yumako`, `yumako-mash`, `yumako-seed`.

## Decoratives

`decoratives/<name>.glb` (or a picture) replaces ground plants, small stones and decals (standard section 9.10). The 164 names:

`aqulio-ice-decal-blue`, `aqulio-snowy-decal`, `barnacles-decal`, `black-sceptre`, `blood-grape`, `blood-grape-vibrant`, `brambles`, `brown-asterisk`, `brown-asterisk-mini`, `brown-carpet-grass`, `brown-cup`, `brown-fluff`, `brown-fluff-dry`, `brown-hairy-grass`, `calcite-stain`, `calcite-stain-small`, `coral-land`, `coral-stunted`, `coral-stunted-grey`, `coral-water`, `cracked-mud-decal`, `crater-large`, `crater-small`, `cream-nerve-roots-veins-dense`, `cream-nerve-roots-veins-sparse`, `curly-roots-grey`, `curly-roots-orange`, `dark-mud-decal`, `enemy-decal`, `enemy-decal-transparent`, `floating-iceberg-large`, `floating-iceberg-small`, `fuchsia-pita`, `fulgora-sunk-ruin-big-decal`, `fulgora-sunk-ruin-medium`, `fulgora-sunk-ruin-small`, `fulgoran-ruin-tiny`, `garballo`, `garballo-mini-dry`, `gleba-spawner-slime`, `green-asterisk`, `green-asterisk-mini`, `green-bush-mini`, `green-carpet-grass`, `green-croton`, `green-cup`, `green-desert-bush`, `green-hairy-grass`, `green-lettuce-lichen-1x1`, `green-lettuce-lichen-3x3`, `green-lettuce-lichen-6x6`, `green-lettuce-lichen-water-1x1`, `green-lettuce-lichen-water-3x3`, `green-lettuce-lichen-water-6x6`, `green-pita`, `green-pita-mini`, `green-small-grass`, `grey-cracked-mud-decal`, `honeycomb-fungus`, `honeycomb-fungus-1x1`, `honeycomb-fungus-decayed`, `knobbly-roots`, `knobbly-roots-orange`, `lichen-decal`, `light-mud-decal`, `lithium-iceberg-medium`, `lithium-iceberg-small`, `lithium-iceberg-tiny`, `matches-small`, `medium-fulgora-rock`, `medium-fulgoran-gravewort`, `medium-rock`, `medium-sand-rock`, `medium-volcanic-rock`, `muddy-stump`, `mycelium`, `nerve-roots-dense`, `nerve-roots-sparse`, `nuclear-ground-patch`, `pale-lettuce-lichen-1x1`, `pale-lettuce-lichen-3x3`, `pale-lettuce-lichen-6x6`, `pale-lettuce-lichen-cups-1x1`, `pale-lettuce-lichen-cups-3x3`, `pale-lettuce-lichen-cups-6x6`, `pale-lettuce-lichen-water-1x1`, `pale-lettuce-lichen-water-3x3`, `pale-lettuce-lichen-water-6x6`, `pink-lichen-decal`, `pink-phalanges`, `polycephalum-balloon`, `polycephalum-slime`, `pumice-relief-decal`, `purple-nerve-roots-veins-dense`, `purple-nerve-roots-veins-sparse`, `red-asterisk`, `red-croton`, `red-desert-bush`, `red-desert-decal`, `red-lichen-decal`, `red-nerve-roots-veins-dense`, `red-nerve-roots-veins-sparse`, `red-pita`, `sand-decal`, `sand-dune-decal`, `shroom-decal`, `small-fulgora-rock`, `small-fulgoran-gravewort`, `small-rock`, `small-sand-rock`, `small-sulfur-rock`, `small-volcanic-rock`, `snow-drift-decal`, `solo-barnacle`, `space-platform-decorative-1x1`, `space-platform-decorative-2x2`, `space-platform-decorative-4x4`, `space-platform-decorative-pipes-1x1`, `space-platform-decorative-pipes-1x2`, `space-platform-decorative-pipes-2x1`, `space-platform-decorative-tiny`, `split-gill-1x1`, `split-gill-2x2`, `split-gill-dying-1x1`, `split-gill-dying-2x2`, `split-gill-red-1x1`, `split-gill-red-2x2`, `sulfur-rock-cluster`, `sulfur-stain`, `sulfur-stain-small`, `sulfuric-acid-puddle`, `sulfuric-acid-puddle-small`, `tiny-fulgora-rock`, `tiny-rock`, `tiny-rock-cluster`, `tiny-sulfur-rock`, `tiny-volcanic-rock`, `urchin-cactus`, `v-brown-carpet-grass`, `v-brown-hairy-grass`, `v-green-hairy-grass`, `v-red-pita`, `veins`, `veins-small`, `vulcanus-crack-decal`, `vulcanus-crack-decal-huge-warm`, `vulcanus-crack-decal-large`, `vulcanus-crack-decal-warm`, `vulcanus-dune-decal`, `vulcanus-lava-fire`, `vulcanus-rock-decal-large`, `vulcanus-sand-decal`, `waves-decal`, `white-carpet-grass`, `white-desert-bush`, `wispy-lichen`, `worms-decal`, `yellow-coral`, `yellow-lettuce-lichen-1x1`, `yellow-lettuce-lichen-3x3`, `yellow-lettuce-lichen-6x6`, `yellow-lettuce-lichen-cups-1x1`, `yellow-lettuce-lichen-cups-3x3`, `yellow-lettuce-lichen-cups-6x6`.
