extends RefCounted
## Finds the 3D model for a prototype and flattens it into one Mesh, so it can be drawn with
## MultiMesh instancing. Looked up by prototype name in the model packs (model_packs.gd), in their
## order: the built-in ones (res://assets/models/packs/<pack>/<name>.glb: FUE5, Wube3DP,
## Placeholders) and the models folder beside Zenith's (its loose models, folders and zips, Vasillo's
## Zenith.zip in a download), and --models=<dir>. A family can be taken from a chosen pack, and a
## building from a pack of its own (`<name>@<pack id>`: entity_models, PACK_KEY).
##
## Models follow docs/PLAN.md §4: 1 unit = 1 tile, origin at the footprint centre on the
## ground, facing north (-Z). Anything without a model is drawn as a placeholder.
##
## Some entities pick a variant model from their record (see model_name): curved belts and
## underground entrances/exits. Higher belt tiers reuse the yellow tier's model with its
## `tier_paint` material recoloured (TIER_TINTS; a belt's frame stays steel, its chevrons take the
## tier's colour), until they get models of their own.
##
## Every surface is drawn with the Factorio material (shaders/factorio_material.gdshader). By
## default ("Factorio colours", look "colours") each part wears its own colour, sampled from
## Factorio's sprite when the model was built (tools/models/part_colors.py, CUSTOM1), weathered
## procedurally like Factorio's art; "palette" (--model-look=palette) shows the models' own palette
## colours (for comparing). The sprite projected onto the model (the old "sprite" look) is gone. How a surface weathers depends on its material
## class, picked from the glTF material's name (MATERIAL_CLASSES).
##
## A model is drawn as one surface per glTF material; with Settings > Graphics > Merged materials
## (merge_materials) as one surface per shader (solid, see-through, leaf cards) instead: each draw of
## a MultiMesh is per surface, and per shadow split again. Its materials then become the rows of one
## material (material_rows.gd), each vertex carrying its row (Load.combined).
##
## Moving parts (assets/models/README.md) are nodes named `anim_<kind>`, pivot at the node's
## origin. They are left out of the static mesh and kept as AnimParts (parts_for), each its own
## mesh in model space at rest, which chunk_view.gd draws as one MultiMesh per part and anim.gd
## turns. `anim_glow_*` nodes stay in the static mesh but glow only while the machine works, as
## do emissive materials (furnace fire): the shader reads the activity from INSTANCE_CUSTOM.a.
## Belt surfaces (`belt_surface`) scroll at their tier's speed in the shader (_setup_belt).

const Workers := preload("res://scripts/world/workers.gd")
const Switches := preload("res://scripts/switches.gd")
const VehicleKinds := preload("res://scripts/world/vehicle_kinds.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Wire := preload("res://scripts/util/wire.gd")
const RenderReads := preload("res://scripts/world/render_reads.gd")
## `--rocket-vfx=old`: restores legacy sprite-card rocket launch VFX, legacy diagonal door slide,
## and disables the circular terrain cutout / 3D launch shaft.
static var rocket_vfx_enhanced: bool = Switches.on("--rocket-vfx") and not Switches.has("--rocket-vfx=old")

## Prototype name prefix -> [prototype whose model to use, colour for its tier_paint]. Each colour
## is the paint's median in that tier's own sprite sheet, picked the way the yellow tier's part
## colours are (the faster splitters are lighter and the faster undergrounds darker than their
## belts, as in Factorio). Factorio's loaders are one grey plate for every tier, the tier showing
## in the belt under it: theirs follow the belts. The belts' own colours aren't used: their frame
## stays steel (STEEL_FRAMES) and their chevrons take BELT_CHEVRONS'.
const TIER_TINTS := {
	"fast-transport-belt": ["transport-belt", Color("d41001")],
	"express-transport-belt": ["transport-belt", Color("009ccf")],
	"turbo-transport-belt": ["transport-belt", Color("86b52c")],
	"fast-underground-belt": ["underground-belt", Color("a5342a")],
	"express-underground-belt": ["underground-belt", Color("58a4ca")],
	"turbo-underground-belt": ["underground-belt", Color("8ba847")],
	"fast-splitter": ["splitter", Color("e14c44")],
	"express-splitter": ["splitter", Color("5db4d7")],
	"turbo-splitter": ["splitter", Color("a7be52")],
	"fast-loader": ["loader", Color("d41001")],
	"express-loader": ["loader", Color("009ccf")],
	"turbo-loader": ["loader", Color("86b52c")],
	# Factorio's linked belt is an underground belt's end in bare steel (linked-belt-structure.png).
	"linked-belt": ["underground-belt", Color("9ea3a6")],
}
## Prototype name prefix -> [prototype whose model to use, colour multiplying all of it]: Factorio
## draws the infinity pipe with the pipe's pictures tinted (0.5, 0.5, 1).
const WHOLE_TINTS := {"infinity-pipe": ["pipe", Color(0.5, 0.5, 1.0)]}
## Prototypes drawn with another's model as it is: Factorio draws them with its sprites.
const MODEL_ALIASES := {
	"burner-generator": "steam-engine",  # the steam engine's animation (entities.lua)
	"burner-generator-east": "steam-engine-east",
}
## Editor and internal prototypes that are never drawn (logos, proxies, invisible helpers), and
## names starting with "dummy-" (stand-ins the game uses internally).
const HIDDEN_PROTOS := {"proxy-container": true, "hidden-electric-energy-interface": true,
	"factorio-logo-11tiles": true, "factorio-logo-16tiles": true, "factorio-logo-22tiles": true,
	"wube-logo-space-platform": true}
## Editor test entities with no model of their own: a plain grey box rather than a coloured one.
const NEUTRAL_PROTOS := {"bottomless-chest": true, "electric-energy-interface": true, "heat-interface": true,
	"simple-entity-with-owner": true, "simple-entity-with-force": true}
const NEUTRAL_COLOR := Color(0.42, 0.42, 0.4)
const TIER_MATERIAL := "tier_paint"
const BELT_MATERIAL := "belt_surface"
## Belt speed in tiles per second by prototype name prefix (Factorio: 0.03125 tiles per tick for
## yellow, then x2, x3, x4); anything else with a belt surface runs at yellow speed.
const BELT_SPEEDS := {"fast-": 3.75, "express-": 5.625, "turbo-": 7.5}
const BELT_SPEED := 1.875
## The chevrons on every belt surface by tier: the median of each tier's belt sheet's paint.
const BELT_CHEVRONS := {"fast-": Color("e21400"), "express-": Color("00a4dd"), "turbo-": Color("91c42e")}
const BELT_CHEVRON := Color("edac04")
## Tiles from one chevron to the next by tier, as Factorio's belt sprites space their arrows (yellow
## every half tile, red and blue one a tile, turbo every other tile: FFF #393 spaced them out so fast
## belts don't strobe). The shader lines a 2-tile period up along a belt by the tile's position.
const BELT_CHEVRON_PERIODS := {"fast-": 1.0, "express-": 1.0, "turbo-": 2.0}
const BELT_CHEVRON_PERIOD := 0.5
## Models whose tier_paint is bare steel on every tier (Factorio's belts have no painted frame:
## their tier shows in the chevrons alone).
const STEEL_FRAMES := ["transport-belt"]
## Moving part kinds that turn about the node's X axis (east-west); the rest turn about Y. Wheels
## (`anim_wheel_*`: rolling stock's axles, a car's, a tank's road wheels) roll about their axle,
## across the vehicle (movers.gd rolls them in the world, anim.gd in the Model packs preview).
const X_AXIS_KINDS := {"spin_flywheel": true, "wheel_rail": true, "wheel_front": true, "wheel_rear": true, "wheel_track": true}
## ... and these about the node's Z axis (north-south): the pumpjack's crank and walking beam,
## the flywheel of a steam engine lying east-west.
const Z_AXIS_KINDS := {"spin_crank": true, "rock_beam": true, "spin_flywheel_ns": true, "engine_fan": true}
## Parts named `anim_upright_<kind>` keep facing north whatever way the entity faces, as
## Factorio draws them (the pumpjack's beam, post and gearbox are one layer for every
## direction; only its ground pipes turn).
const UPRIGHT_PREFIX := "upright_"
## Moving part kinds that slide instead of turning: the offset (model space) per unit of
## "angle" (anim.gd counts roboport doors in tiles and gates from 0 to 1 of the way).
const SLIDE_KINDS := {"door_n": Vector3(0.0, -0.45, -0.89), "door_s": Vector3(0.0, -0.45, 0.89),
	"gate_door": Vector3(0.0, -1.27, 0.0),
	# A power switch's contact drops east into the gap between its cabinets; a logistic chest's
	# hatch halves slide apart under its rim.
	"switch": Vector3(0.3, -0.3, 0.0), "hatch_e": Vector3(0.19, 0.0, 0.0), "hatch_w": Vector3(-0.19, 0.0, 0.0)}
## Moving part kinds that cycle while the machine works (set up by anim.gd setup_part, moved by
## the model shader), once per loop of Factorio's animation: `period` seconds (frame_count /
## animation_speed / 60). A part with
## `slide` moves that far (model space) and back; one with `angle` turns that many radians about
## `axis` (the node's frame). `wave` "out" goes there and back once a loop (0 -> 1 -> 0), "swing"
## either way of rest (-1 -> 1), "spin" round and round (`angle` a loop: TAU, negative for
## clockwise looking down `axis`). `phase` (0-1) puts parts of one machine out of step.
const CYCLES := {
	# Burner mining drill, 32 frames at 0.5 played forward then backward: the head's gears turn
	# one way and back (the small ones against the big), and the rod on top bobs.
	"gear_bmd_ns": {"axis": Vector3(0, 0, 1), "angle": TAU * 0.25, "period": 2.133, "wave": "swing"},
	"gear_bmd_ew": {"axis": Vector3(1, 0, 0), "angle": TAU * 0.25, "period": 2.133, "wave": "swing"},
	"gear_bmd_r_ns": {"axis": Vector3(0, 0, 1), "angle": -TAU * 0.25 * 0.17 / 0.13, "period": 2.133, "wave": "swing"},
	"gear_bmd_r_ew": {"axis": Vector3(1, 0, 0), "angle": -TAU * 0.25 * 0.17 / 0.13, "period": 2.133, "wave": "swing"},
	"slide_bmd_rod": {"slide": Vector3(0, 0.06, 0), "period": 1.067},
	# Assembling machine 1, 64 frames at 1: dual central gears, SW spoked gear, west fan, NW rocker, east stamper, NE sprocket, north crosshead (plus Wube3DP gears).
	"am1_gear_cw": {"axis": Vector3.UP, "angle": TAU, "period": 1.067, "wave": "spin"},
	"am1_gear_ce": {"axis": Vector3.UP, "angle": -TAU * 1.2, "period": 1.067, "wave": "spin"},
	"am1_gear_sw": {"axis": Vector3(0.819152, 0.0, 0.573576), "angle": TAU, "period": 1.067, "wave": "spin"},
	"am1_fan_w": {"axis": Vector3.UP, "angle": -TAU * 2.0, "period": 1.067, "wave": "spin"},
	"am1_arm_nw": {"axis": Vector3(0.411509, 0.0, -0.911405), "angle": 0.42, "period": 1.067, "wave": "swing"},
	"am1_press_e": {"slide": Vector3(0, -0.28, 0), "period": 1.067},
	"am1_gear_ne": {"axis": Vector3(0.965926, 0.0, 0.258819), "angle": -TAU * 2.0, "period": 1.067, "wave": "spin"},
	"am1_bar_n": {"slide": Vector3(0.26, 0, 0), "period": 1.067},
	"gear_am1_w": {"axis": Vector3.UP, "angle": -TAU, "period": 1.067, "wave": "spin"},
	"gear_am1_e": {"axis": Vector3.UP, "angle": TAU * 0.9, "period": 1.067, "wave": "spin"},
	# Assembling machine 2: meshing front gears, central horizontal gear, west impeller, NW rocker, blue vertical press, SE piston, NE sprocket, north drive bar.
	"am2_gear_swa": {"axis": Vector3(0.819152, 0.0, 0.573576), "angle": TAU, "period": 1.067, "wave": "spin"},
	"am2_gear_swb": {"axis": Vector3(0.819152, 0.0, 0.573576), "angle": -TAU * 0.29 / 0.24, "period": 1.067, "wave": "spin"},
	"am2_gear_c": {"axis": Vector3.UP, "angle": TAU, "period": 1.067, "wave": "spin"},
	"am2_fan_w": {"axis": Vector3.UP, "angle": -TAU * 2.0, "period": 1.067, "wave": "spin"},
	"am2_arm_nw": {"axis": Vector3(0.434873, 0.0, -0.900492), "angle": 0.42, "period": 1.067, "wave": "swing"},
	"am2_press_e": {"slide": Vector3(0, -0.30, 0), "period": 1.067},
	"am2_piston_se": {"axis": Vector3(-0.768221, 0.0, 0.640184), "angle": 0.38, "period": 1.067, "wave": "swing", "phase": 0.25},
	"am2_sprocket_ne": {"axis": Vector3(0.965926, 0.0, 0.258819), "angle": -TAU * 2.0, "period": 1.067, "wave": "spin"},
	"am2_bar_n": {"slide": Vector3(0.30, 0, 0), "period": 1.067},
	# Assembling machine 3: meshing front gears, front-center arch gear, central horizontal gear, west impeller, green press turret, SE stamp, NW/NE crank arms, NE sprocket.
	"am3_gear_swa": {"axis": Vector3(0.819152, 0.0, 0.573576), "angle": TAU, "period": 0.853, "wave": "spin"},
	"am3_gear_swb": {"axis": Vector3(0.819152, 0.0, 0.573576), "angle": -TAU * 0.28 / 0.25, "period": 0.853, "wave": "spin"},
	"am3_gear_sc": {"axis": Vector3(0, 0, 1), "angle": TAU, "period": 0.853, "wave": "spin"},
	"am3_gear_c": {"axis": Vector3.UP, "angle": -TAU, "period": 0.853, "wave": "spin"},
	"am3_fan_w": {"axis": Vector3.UP, "angle": -TAU * 2.0, "period": 0.853, "wave": "spin"},
	"am3_press_e": {"slide": Vector3(0, -0.32, 0), "period": 0.853},
	"am3_stamp_se": {"slide": Vector3(0, -0.34, 0), "period": 0.853, "phase": 0.5},
	"am3_arm_nw": {"axis": Vector3(0.371391, 0.0, -0.928477), "angle": 0.46, "period": 0.853, "wave": "swing"},
	"am3_arm_ne": {"axis": Vector3(0.175791, 0.0, 0.984428), "angle": 0.42, "period": 0.853, "wave": "swing", "phase": 0.5},
	"am3_sprocket_ne": {"axis": Vector3(0.965926, 0.0, 0.258819), "angle": -TAU * 2.0, "period": 0.853, "wave": "spin"},
	# Oil refinery, 40 and 20 frames at 0.75: three gears (speeds by radius) and the rocking yoke.
	"gear_refinery_a": {"axis": Vector3(0, 0, 1), "angle": TAU, "period": 0.889, "wave": "spin"},
	"gear_refinery_b": {"axis": Vector3(0, 0, 1), "angle": -TAU * 0.2 / 0.15, "period": 0.889, "wave": "spin"},
	"gear_refinery_c": {"axis": Vector3(0, 0, 1), "angle": -TAU * 0.2 / 0.13, "period": 0.889, "wave": "spin"},
	"yoke_refinery": {"axis": Vector3(0, 0, 1), "angle": 0.12, "period": 0.444, "wave": "swing"},
	# Gleba: biochamber 64 frames at 0.75; captive spawner 32 at 0.4; biolab 32 at 0.2.
	"fan_biochamber": {"axis": Vector3(0, 0, 1), "angle": TAU, "period": 0.356, "wave": "spin"},
	"bellows_captive": {"slide": Vector3(-0.184, -0.055, 0.055), "period": 1.333, "phase": 0.2},
	"pads_captive": {"slide": Vector3(0, 0.04, 0), "period": 1.333},
	"bellows_biolab": {"slide": Vector3(-0.177, -0.088, 0.032), "period": 2.667, "phase": 0.2},
	"vial_biolab_fw": {"axis": Vector3(-0.474, 0, -0.880), "angle": -0.7, "period": 2.667, "phase": 0.5},
	"vial_biolab_fe": {"axis": Vector3(-0.474, 0, 0.880), "angle": -0.7, "period": 2.667, "phase": 0.5},
	"vial_biolab_bw": {"axis": Vector3(0.673, 0, -0.740), "angle": -0.7, "period": 2.667, "phase": 0.5},
	"vial_biolab_be": {"axis": Vector3(0.673, 0, 0.740), "angle": -0.7, "period": 2.667, "phase": 0.5},
	# Foundry 128 frames at 0.16; cryogenic plant 192 at 0.5; fusion generator 6 at 1 (a tooth,
	# or a coil, a loop); recycler 64 at 4.
	"tilt_foundry_ladle": {"axis": Vector3(0, 0, 1), "angle": 0.45, "period": 13.333, "wave": "swing"},
	"slide_foundry_plate": {"slide": Vector3(0.55, 0, 0), "period": 6.667},
	"slide_cryo_drawers": {"slide": Vector3(0, 0, 0.3), "period": 6.4},
	"slide_cryo_hatch": {"slide": Vector3(0, 0, 0.5), "period": 3.2},
	"roll_fusion_gear": {"axis": Vector3(0, 0, 1), "angle": 0.2244, "period": 0.1, "wave": "spin"},
	"roll_fusion_coils": {"axis": Vector3(0, 0, 1), "angle": 0.2793, "period": 0.1, "wave": "spin"},
	"slide_recycler_drum": {"slide": Vector3(0, -0.35, 0), "period": 0.267},
	"slide_recycler_panel": {"slide": Vector3(0, 0.08, 0), "period": 0.267, "phase": 0.5},
	"roll_recycler": {"axis": Vector3(1, 0, 0), "angle": -TAU, "period": 1.067, "wave": "spin"},
	# Space: crusher 48 frames at 0.5 (a third of a turn a loop); silo crafting 64 frames at 0.65.
	# (The asteroid collector's arm, anim_reach_collector_*, is collectors.gd's.)
	"roll_crusher_n": {"axis": Vector3(1, 0, 0), "angle": TAU, "wave": "spin", "period": 4.8},
	"roll_crusher_s": {"axis": Vector3(1, 0, 0), "angle": -TAU, "wave": "spin", "period": 4.8},
	"roll_crusher_w": {"axis": Vector3(0, 0, 1), "angle": TAU, "wave": "spin", "period": 4.8},
	"roll_crusher_e": {"axis": Vector3(0, 0, 1), "angle": -TAU, "wave": "spin", "period": 4.8},
	"lift_silo": {"slide": Vector3(0, 0.9, 0), "period": 1.64},
	# Splitter: its structure's 32 frames at 0.7 a tick at yellow speed (speed x 32 x
	# structure_animation_speed_coefficient), 0.76 s. Each pair of oval cranks lifts its inner ends
	# about 55 degrees and lays them down once a loop, the west pair up at frame 0, the east pair
	# half a loop later; the rack housing slides 0.9 tiles west along the rod and back (frame 16).
	"crank_split_wa": {"axis": Vector3(0, 0, 1), "angle": 0.96, "period": 0.762, "phase": 0.5},
	"crank_split_wb": {"axis": Vector3(0, 0, 1), "angle": -0.96, "period": 0.762, "phase": 0.5},
	"crank_split_ea": {"axis": Vector3(0, 0, 1), "angle": 0.96, "period": 0.762},
	"crank_split_eb": {"axis": Vector3(0, 0, 1), "angle": -0.96, "period": 0.762},
	"slide_split_rack": {"slide": Vector3(-0.9, 0, 0), "period": 0.762},
	"fan_silo": {"axis": Vector3(1, 0, 0), "angle": TAU, "wave": "spin", "period": 1.33},
	# Fish: a slow sway of the tail fin, each fish at its own point of the loop (`scatter`).
	# Factorio's fish are still pictures; this is the client's own touch of life.
	"tail_fish": {"axis": Vector3.UP, "angle": 0.3, "period": 1.7, "wave": "swing", "scatter": true},
}
## Hatches and doors that slide open (`slide`, model space) or swing open (`angle` radians about
## `axis`) while a mover of one of `types` is within `reach` tiles of the entity, taking `time`
## seconds (anim.gd `_hatch`): the rocket silo's doors for its rocket (door_opening_speed 1/255),
## cargo hatches for pods. The hub's upper hatch is for pods arriving and its lower for pods
## leaving in Factorio; the client can't tell them apart, so both open.
const HATCHES := {
	"hatch_bay": {"slide": Vector3(1.2, 0, 0), "types": ["cargo-pod"], "reach": 3.0, "time": 0.7},
	"lid_hub_upper": {"axis": Vector3(-0.7071, 0, -0.7071), "angle": 1.6, "types": ["cargo-pod"], "reach": 5.0, "time": 0.35},
	"lid_hub_lower_ne": {"axis": Vector3(0.7071, 0, 0.7071), "angle": 1.2, "types": ["cargo-pod"], "reach": 5.0, "time": 0.35},
	"lid_hub_lower_sw": {"axis": Vector3(-0.7071, 0, -0.7071), "angle": 1.2, "types": ["cargo-pod"], "reach": 5.0, "time": 0.35},
	"lid_pad": {"axis": Vector3(-0.7071, 0, -0.7071), "angle": 1.6, "types": ["cargo-pod"], "reach": 5.0, "time": 0.35},
	"door_silo_e": {"slide": Vector3(2.75, -0.14, 0.0), "types": ["rocket-silo-rocket"], "reach": 2.0, "time": 4.25},
	"door_silo_w": {"slide": Vector3(-2.75, -0.14, 0.0), "types": ["rocket-silo-rocket"], "reach": 2.0, "time": 4.25},
}
## Glow styles (factorio_material's glow_* uniforms) by `anim_glow_<style>` node name. Emissive
## materials whose name says fire, flame or molten flicker as "fire".
const GLOW_STYLES := {
	"fire": {"glow_flicker": 0.45},
	"lab": {"glow_pulse": 0.5, "glow_rate": 0.606},
	"heatex": {"glow_pulse": 0.3, "glow_rate": 0.9375},
	"chem_lamp": {"glow_pulse": 0.8, "glow_rate": 2.5},
	"biochamber": {"glow_pulse": 0.12, "glow_rate": 0.703},
	"biolab": {"glow_pulse": 0.45, "glow_rate": 0.375, "glow_flicker": 0.15},
	"cryo_gauge": {"glow_pulse": 0.6, "glow_rate": 0.3125},
	"plasma": {"glow_pulse": 0.35, "glow_rate": 1.0},
	"plume": {"glow_flicker": 0.45, "glow_pulse": 0.25, "glow_rate": 1.9},
	"cockpit": {"glow_pulse": 0.7, "glow_rate": 0.4},
	"panel": {"glow_flicker": 0.7},
}
const FIRE_MATERIALS := ["fire", "flame", "molten"]
## Sliding parts whose travel differs by model: pump pistons run north along their windows (the
## pump's cylinders lean 16 degrees, tools/models/circuits.py).
const MODEL_SLIDES := {
	"pump": {"bob_a": Vector3(0.0, -0.055, -0.192), "bob_b": Vector3(0.0, -0.055, -0.192)},
	"offshore-pump": {"bob_a": Vector3(0.0, 0.0, -0.16), "bob_b": Vector3(0.0, 0.0, -0.16)},
	"offshore-pump-east": {"bob_a": Vector3(0.16, 0.0, 0.0), "bob_b": Vector3(0.16, 0.0, 0.0)},
	"offshore-pump-south": {"bob_a": Vector3(0.0, 0.0, 0.16), "bob_b": Vector3(0.0, 0.0, 0.16)},
	"offshore-pump-west": {"bob_a": Vector3(-0.16, 0.0, 0.0), "bob_b": Vector3(-0.16, 0.0, 0.0)},
}
## Parts named `anim_lit_<colour or state>` are hidden until their state lights them (anim.gd).
const LIT_PREFIX := "lit_"
## Where a hidden lit part goes: shrunk to nothing at the model's origin, inside the body.
const HIDDEN := Transform3D(Vector3(0.001, 0.0, 0.0), Vector3(0.0, 0.001, 0.0), Vector3(0.0, 0.0, 0.001), Vector3.ZERO)
const ANIM_PREFIX := "anim_"
const FactorioMotion := preload("res://scripts/world/factorio_motion.gd")
const GLOW_PREFIX := "anim_glow"
## A mining drill model's status lamp, by its material's name (the Zenith pack's "Light", Placeholders' "lamp"): its
## triangles are also kept as arrays on the model's mesh (lamp_of), for signal_lights.gd to light in the status colour.
const LAMP_MATERIALS := ["light", "lamp"]
const LAMP_META := &"f3d_lamp"


## A moving part of a model: everything under a node named anim_<kind>. The mesh is in model
## space at rest, so the weathering stays put on it; it is drawn turned
## about `pivot` (the node's transform in the model): pivot * rotation(axis, angle) * pivot^-1.
class AnimPart:
	var node_name := ""  # Original name before removing Blender suffixes.
	var silo_hole := Vector3.ZERO  # Door mask belongs to its own pack, including previews.
	var animation: Dictionary = {}  # Resolved once, shared by all instances of this GLB.
	var kind := ""  # "spin_drill", "spin_arms", "spin_flywheel", "turret_head", "baked", ...
	var roller := false  # a "baked" object named as a roller: on a splitter it runs all the time
	## A "baked" part's animation (model_skin.gd bake()): frames, duration, the bones' texture.
	var bake := {}
	var model := ""  # the model it belongs to (its name, without a pack: model_packs.gd)
	var source := ""  # that model's file (whose pack's version it is: turrets.gd)
	var mesh: Mesh
	var pivot := Transform3D.IDENTITY
	var axis := Vector3.UP  # in the pivot's frame
	var upright := false  # drawn facing north whatever way the entity faces
	var slide := Vector3.ZERO  # sliding parts (SLIDE_KINDS): the offset when fully open
	var lit := false  # `lit_*`: shown (angle 1) or hidden (0) by the entity's state
	## How the shader moves it (anim.gd setup_part: its MOTION_* codes, -1 until set up), loops of
	## its motion a second at full speed and where in the loop it starts.
	var motion := -1
	var rate := 0.0
	var phase := 0.0
	var top := -INF  # highest Y of this part in model space, before custom_aabb expansion
	var _radius := -1.0

	## A wheel's radius: half its mesh's height at rest, from its vertices (its bounds may have been
	## grown since for the whole turn: anim.gd setup_part).
	func wheel_radius() -> float:
		if _radius < 0.0:
			var lo := INF
			var hi := -INF
			if mesh is ArrayMesh:
				for i in mesh.get_surface_count():
					for v: Vector3 in RenderReads.vertices(mesh, i):  # the CPU copy: no renderer read
						lo = minf(lo, v.y)
						hi = maxf(hi, v.y)
			if lo > hi and mesh != null:
				lo = mesh.get_aabb().position.y
				hi = mesh.get_aabb().end.y
			_radius = maxf((hi - lo) * 0.5, 0.05) if lo <= hi else 0.36
		return _radius

	## The part's transform in the model, turned by `angle` radians (slid by `angle` of the way,
	## 0 to 1, for sliding parts; shown when not 0 for lit parts).
	func turned(angle: float) -> Transform3D:
		if lit:
			return Transform3D.IDENTITY if angle != 0.0 else HIDDEN
		if angle == 0.0:
			return Transform3D.IDENTITY
		if slide != Vector3.ZERO:
			return Transform3D(Basis.IDENTITY, slide * angle)
		return pivot * Transform3D(Basis(axis.normalized(), angle), Vector3.ZERO) * pivot.affine_inverse()

const ModelLods := preload("res://scripts/world/model_lods.gd")
const MaterialRows := preload("res://scripts/world/material_rows.gd")
const Looks := preload("res://scripts/world/looks.gd")
const OpaqueFade := preload("res://scripts/world/opaque_fade.gd")
const ModelTextures := preload("res://scripts/world/model_textures.gd")
const ModelFile := preload("res://scripts/world/model_file.gd")
const ModelSkin := preload("res://scripts/world/model_skin.gd")
const ModelRig := preload("res://scripts/world/model_rig.gd")
const ContactShade := preload("res://scripts/world/contact_shade.gd")
const BeltReturn := preload("res://scripts/world/belt_return.gd")
const BeltCaps := preload("res://scripts/world/belt_caps.gd")
const PipeInsides := preload("res://scripts/world/pipe_insides.gd")
const CreatureModels := preload("res://scripts/world/creature_models.gd")
const NatureLooks := preload("res://scripts/world/nature_looks.gd")
const ModelTones := preload("res://scripts/world/model_tones.gd")
const BurnerFx := preload("res://scripts/fx/burner_fx.gd")
const MirroredModels := preload("res://scripts/world/mirrored_models.gd")
const FactorioShader := preload("res://shaders/factorio_material.gdshader")
const FactorioAlphaShader := preload("res://shaders/factorio_material_alpha.gdshader")
const ThrusterPlumeShader := preload("res://shaders/thruster_plume.gdshader")
const ThrusterSmokeShader := preload("res://shaders/thruster_smoke.gdshader")
const THRUSTER_SMOKE_BOUNDS := AABB(Vector3(-2.6, -2.85, 10.07), Vector3(5.2, 5.2, 25.0))
const EXHAUST_META := &"f3d_orbital_exhaust"
## Cut-out materials (Blender's Alpha Clip, glTF MASK): see factorio_material_clip.gdshader.
const FactorioClipShader := preload("res://shaders/factorio_material_clip.gdshader")
const FactorioOreShader := preload("res://shaders/factorio_material_ore.gdshader")
## Trees' leaf cards (tools/models/nature/geo.py `card`): leaves cut out, both sides drawn.
const FactorioLeafShader := preload("res://shaders/factorio_material_leaf.gdshader")
const BeltReactiveShader := preload("res://shaders/belt_reactive.gdshader")

const BELT_REACTIVE_META := &"f3d_belt_reactive_pass"
static var _belt_reactive_mats: Array[WeakRef] = []
static var _belt_reactive_on := false
static var _belt_reactive_init := false


## Registers a belt material carrying a `f3d_belt_reactive_pass` next_pass for runtime FSR 2.2 toggling.
static func register_belt_reactive_mat(m: ShaderMaterial) -> void:
	if m == null or not m.has_meta(BELT_REACTIVE_META):
		return
	if not _belt_reactive_init:
		_belt_reactive_init = true
		var s: GDScript = load("res://scripts/menu/settings.gd")
		_belt_reactive_on = s != null and bool(s.belt_reactive_mask_active())
	_belt_reactive_mats.append(weakref(m))
	m.next_pass = (m.get_meta(BELT_REACTIVE_META) as Material) if _belt_reactive_on else null


## Toggles the belt reactive mask `next_pass` across all loaded belt materials and LOD copies.
static func sync_belt_reactive(on: bool) -> void:
	_belt_reactive_init = true
	_belt_reactive_on = on
	var keep: Array[WeakRef] = []
	for wr: WeakRef in _belt_reactive_mats:
		var obj: Object = wr.get_ref()
		if obj is ShaderMaterial:
			var m := obj as ShaderMaterial
			m.next_pass = (m.get_meta(BELT_REACTIVE_META) as Material) if on else null
			keep.append(wr)
	_belt_reactive_mats = keep


static func _attach_belt_reactive(mesh: ArrayMesh) -> void:
	if mesh == null:
		return
	for i in mesh.get_surface_count():
		var m := mesh.surface_get_material(i) as ShaderMaterial
		if m == null:
			continue
		var sp: Variant = m.get_shader_parameter("belt_speed")
		if sp == null or absf(float(sp)) <= 0.0:
			continue
		var mask := 0
		var rows_list := MaterialRows.rows(m)
		for ri in mini(rows_list.size(), 24):
			var row: ShaderMaterial = rows_list[ri]
			var rsp: Variant = row.get_shader_parameter("belt_speed")
			if rsp != null and absf(float(rsp)) > 0.0:
				mask |= (1 << ri)
		var rp := ShaderMaterial.new()
		rp.shader = BeltReactiveShader
		rp.render_priority = -95
		rp.set_shader_parameter("belt_speed", float(sp))
		rp.set_shader_parameter("belt_row_mask", mask)
		m.set_meta(BELT_REACTIVE_META, rp)
		register_belt_reactive_mat(m)

## Material name fragments -> class, first match wins (names from tools/models/kit.py's palette
## and tools/models/nature/). Anything else is painted metal.
const MATERIAL_CLASSES := [
	["fulgurite", "fulgurite"], ["scrap", "scrap"], ["wreck_yellow", "wreck_paint"],
	["glass", "glass"], ["leaf", "foliage"], ["flesh", "organic"], ["chitin", "organic"], ["_worm", "organic"],
	["ice", "ice"],  # Aquilo ice (m-space2)
	["rubber", "dark"], ["belt_surface", "dark"], ["hazard_black", "dark"], ["soot", "dark"],
	["steel_black", "dark"],
	["bark", "wood"], ["wood", "wood"],
	["rock_carbonic", "asteroid"], ["rock_metallic", "asteroid"], ["rock_oxide", "asteroid"],
	["rock_promethium", "asteroid"],
	["rock", "stone"], ["stone", "stone"], ["concrete", "stone"], ["ceramic", "stone"],
	["-chunk", "ore"], ["-dust", "stone"],
	["copper", "copper"], ["brass", "copper"], ["bronze", "copper"],
	["rust", "rusty"],
	["steel", "steel"], ["iron", "steel"],
]
## Weathering per class: shader uniforms over the defaults in factorio_material.gdshaderinc.
## Colours are sRGB.
const CLASS_PARAMS := {
	"paint": {"rust": 0.55, "streaks": 0.35, "edge_wear": 0.75, "grime": 0.75, "dust": 0.3,
		"desaturate": 0.18, "value": 0.86},
	# The crash site's yellow plates: Factorio paints them clean and bright between their dark
	# seams, the grime already in the part colours; less rust, grime and dust laid on top.
	"wreck_paint": {"rust": 0.15, "streaks": 0.1, "edge_wear": 0.5, "grime": 0.35, "dust": 0.05,
		"desaturate": 0.05, "value": 0.95, "grain": 0.04},
	"steel": {"rust": 0.8, "streaks": 0.45, "edge_wear": 0.6, "grime": 0.8, "dust": 0.25,
		"edge_color": Color("b9b6ad"), "desaturate": 0.1, "value": 0.85},
	"rusty": {"rust": 0.5, "streaks": 0.3, "edge_wear": 0.35, "grime": 0.85, "dust": 0.2,
		"rust_color": Color("4f2a15"), "edge_color": Color("8a7461"), "edge_metallic": 0.5,
		"desaturate": 0.08, "value": 0.85},
	"copper": {"rust": 0.0, "streaks": 0.0, "edge_wear": 0.7, "grime": 0.75, "dust": 0.2,
		"edge_color": Color("d79a68"), "edge_metallic": 0.95, "desaturate": 0.1, "value": 0.85},
	"dark": {"rust": 0.0, "streaks": 0.0, "edge_wear": 0.25, "grime": 0.4, "dust": 0.35,
		"edge_color": Color("5a5856"), "edge_metallic": 0.3, "desaturate": 0.0, "value": 1.0},
	"wood": {"rust": 0.0, "streaks": 0.0, "edge_wear": 0.45, "grime": 0.7, "dust": 0.2,
		"edge_color": Color("b08a5c"), "edge_metallic": 0.0, "desaturate": 0.12, "value": 0.88},
	"stone": {"rust": 0.0, "streaks": 0.0, "edge_wear": 0.4, "grime": 0.6, "dust": 0.25,
		"edge_color": Color("b7a993"), "edge_metallic": 0.0, "desaturate": 0.1, "value": 0.9},
	# Asteroids: Factorio's are speckled and pitted all over, dark in their craters, with pale
	# crystal edges; no dust or rust in space.
	"asteroid": {"rust": 0.0, "streaks": 0.0, "edge_wear": 0.6, "grime": 1.0, "dust": 0.0,
		"edge_color": Color("b8b2ab"), "edge_metallic": 0.0, "desaturate": 0.0, "value": 1.0,
		"grain": 0.3, "ground_grime_height": 0.01},
	# Ore chunks keep their colour: coal stays black, iron ore blue-grey.
	"ore": {"rust": 0.0, "streaks": 0.0, "edge_wear": 0.0, "grime": 0.3, "dust": 0.1,
		"desaturate": 0.0, "value": 0.95},
	"glass": {"rust": 0.0, "streaks": 0.0, "edge_wear": 0.0, "grime": 0.35, "dust": 0.4,
		"desaturate": 0.1, "value": 1.0, "grain": 0.03},
	"foliage": {"rust": 0.0, "streaks": 0.0, "edge_wear": 0.0, "grime": 0.25, "dust": 0.0,
		"ao_strength": 0.45, "desaturate": 0.06, "value": 0.95, "grain": 0.1},
	# Creatures (creature_models.gd): no rust or bare metal, a wet sheen kept, dirt from the ground.
	"organic": {"rust": 0.0, "streaks": 0.0, "edge_wear": 0.15, "grime": 0.5, "dust": 0.12,
		"edge_color": Color("c99a86"), "edge_metallic": 0.0, "desaturate": 0.05, "value": 0.95,
		"grain": 0.12},
	# Fulgora's scrap (space_nature.py scrap): Factorio's pieces are grimy, rust-streaked and
	# chipped, half under dithered dirt; not the clean paint the sun showed.
	"scrap": {"rust": 0.75, "streaks": 0.45, "edge_wear": 0.85, "grime": 1.0, "dust": 0.6,
		"rust_color": Color("4f2a15"), "edge_color": Color("8f8a80"), "edge_metallic": 0.6,
		"dust_color": Color("5c4c3e"), "desaturate": 0.2, "value": 0.85, "grain": 0.32,
		# Kept over the part colours (rust and streaks, worn edges, grime, dust), which are the
		# sprite's paint: the wear is what was missing.
		"part_weathering": Vector4(0.85, 0.8, 1.0, 0.75)},
	# Fulgurite: fused glass under a dusty crust, speckled pale (the sprite's), not smooth pink.
	"fulgurite": {"rust": 0.0, "streaks": 0.0, "edge_wear": 0.55, "grime": 0.85, "dust": 0.5,
		"edge_color": Color("cdb9be"), "edge_metallic": 0.0, "dust_color": Color("7d6d6a"),
		"desaturate": 0.08, "value": 0.92, "grain": 0.45, "part_weathering": Vector4(0.0, 0.8, 0.9, 0.8)},
	# Aquilo ice: clean, a little dust in the crevices, bright edges.
	"ice": {"rust": 0.0, "streaks": 0.0, "edge_wear": 0.35, "grime": 0.2, "dust": 0.15,
		"edge_color": Color("eef8ff"), "edge_metallic": 0.0, "desaturate": 0.0, "value": 1.0},
	"emissive": {"rust": 0.0, "streaks": 0.0, "edge_wear": 0.0, "grime": 0.0, "dust": 0.0,
		"ao_strength": 0.3, "desaturate": 0.0, "value": 1.0, "grain": 0.0},
}

## One material per model (Settings > Graphics > Merged materials, off by default; read when models
## load, so a change applies after a restart). --merged-materials / --no-merged-materials override it.
static var merge_materials := false
## --models-first: the --models=<dir> pack's models win over every pack's of that name (for a
## modeller trying a new version), instead of only filling in prototypes no pack has one for. The
## models folder's packs go by the order (model_packs.gd).
static var external_first := false
## The models' look: "colours" (part colours, always in a game) or "palette" (the models' own
## palette, --model-look=palette for comparing). Set before the first model is built.
const LOOKS := ["colours", "palette"]
static var look := "colours"
static var _cache := {}  # name -> Mesh, or null when there is no model
static var _parts := {}  # name -> Array of AnimPart (empty for models without moving parts)
static var _glowing := {}  # Mesh -> true when it has surfaces that glow while working
static var _rigs := {}  # name -> an inserter rig's parts and numbers (rig_for)
static var _tops := {}  # name -> highest drawn Y (tiles) over body, moving parts and arm rig
static var _stack_tips := {}  # name -> Vector3 tip of highest static chimney/exhaust in model space
static var _chunk_build_nat: Object = null
static var _chunk_build_nat_tried := false
static var silo_revision := 0  # Terrain jobs refresh even when only an @pack hole changed.
static var _silo_holes := {}  # rocket-silo model name -> Vector3(cx, cz, radius) in model space
static var _rocket_side_nozzles := {}  # rocket model name -> Array of {"pos": Vector3, "dir": Vector3, "radius": float}
static var _factorio_cache := {}  # [imported material, has COLOR, UV2, CUSTOM0] -> ShaderMaterial


## The modellers' folder: `models/` beside Zenith (beside Zenith.exe in a download, the checkout's
## root otherwise). Its loose models, folders and zips are model packs (model_packs.gd), new ones on
## top of Zenith's own built-in packs, so a modeller tries one by dropping it in; Zenith's own are
## used for everything else. --models=<dir> adds another folder as a pack on top, --no-custom-models
## leaves the folder's packs out. --models-dir=<dir> is the models folder itself for this run (tests
## from a worktree use the main checkout's, tools/test_profile.py); without it, the one above.
const CUSTOM_MODELS_DIR := "models"
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const ModGraphics := preload("res://scripts/world/mod_graphics.gd")
static var _packs_version := -1  # ModelPacks.version when generation last followed it
## Transient runtime pack overrides requested by add-ons (family -> pack_id, e.g.
## "big-biter" -> "builtin:placeholders"). Consulted in _source() only when the player has no
## explicit choice for that family and no pack of the look in use has it (Cozy's own biters with the
## Cozy look, as ModelPacks.choice() does for default choices); never persisted to settings.cfg.
static var addon_pack_overrides := {}


static func custom_models_dir() -> String:
	for arg: String in Switches.args():
		if arg.begins_with("--models-dir=") and arg.length() > "--models-dir=".length():
			return arg.trim_prefix("--models-dir=").replace("\\", "/").trim_suffix("/")
	# Loaded here, not preloaded: paths.gd preloads settings.gd, which preloads this script.
	return load("res://scripts/menu/paths.gd").repo_dir().path_join(CUSTOM_MODELS_DIR)


static func configure_from_command_line() -> void:
	var custom := true
	var extra := ""
	for arg in Switches.args():
		if arg.begins_with("--models="):
			extra = arg.get_slice("=", 1)
		elif arg == "--models-first":
			external_first = true
		elif arg == "--no-custom-models":
			custom = false
		elif arg == "--no-merged-materials":
			merge_materials = false
		elif arg == "--merged-materials":
			merge_materials = true
		elif arg.begins_with("--model-look="):
			set_look(arg.get_slice("=", 1))
	# Loaded, not preloaded: settings.gd preloads this script.
	_extra_pack = extra
	_use_folder = custom
	_configure_packs()
	if ModelPacks.is_ready():
		_packs_version = ModelPacks.version  # nothing to unpack: nothing to ask for again
	for line in ModelPacks.summary():
		print(line)
	var sw := load("res://scripts/world/shader_warmup.gd") as Script
	if sw == null or not bool(sw.get(&"handled_by_boot")):
		warm_up()


static var _extra_pack := ""  # --models=, as Zenith started
static var _use_folder := true  # false with --no-custom-models
static var _pending_apply_packs := false


## The packs found again and put in settings.cfg's order (as at start-up), with its choices.
static func _configure_packs() -> void:
	# Loaded, not preloaded: settings.gd preloads this script.
	var settings = load("res://scripts/menu/settings.gd")
	var order := _pack_ids(settings, "order")
	var off := _pack_ids(settings, "off")
	var chosen: Variant = settings.get_value("model_packs", "choices")
	ModelPacks.set_choices(chosen if chosen is Dictionary else {})
	var dis: Variant = settings.get_value("model_packs", "disabled")
	ModelPacks.set_disabled(dis if dis is Dictionary else {})
	_load_pbr_overrides(settings)
	# Again: the folder found at start-up (tests give another), its packs used as they were.
	var again := ModelPacks.folder != ""
	var dir := ModelPacks.folder if again else custom_models_dir()
	var use := ModelPacks.models_dir != "" if again else _use_folder
	ModelPacks.configure(dir, order, off, _extra_pack, external_first, use)
	# New packs went on top and packs gone left the list: kept so, so the next new one goes above them.
	var present := ModelPacks.saved_order()
	var new_order := ModelPacks.keep_absent_addons(present, order, present)
	var new_off := ModelPacks.keep_absent_addons(ModelPacks.saved_off(), off, present)
	if _use_folder and (new_order != order or new_off != off):
		settings.set_value("model_packs", "order", new_order)
		settings.set_value("model_packs", "off", new_off)


## The Model packs window changed the order or a pack's switch (settings.cfg saved): the packs are
## put in it now and every model is found and made again (a zip turned on is unpacked first, on a
## worker); whatever draws models (world.gd models_changed) draws them again.
static func apply_packs() -> void:
	_pending_apply_packs = false
	_configure_packs()
	_factorio_cache.clear()
	# Applying a pack can refresh its manifest at the same GLB path.
	choices_changed([], "*")
	if ResourceLoader.has_cached("res://scripts/addons/addon_creatures.gd"):
		var ac := load("res://scripts/addons/addon_creatures.gd") as Script
		if ac != null:
			ac.call(&"clear_leg_cache")
	print("[models] packs applied: ", ", ".join(ModelPacks.active().map(func(p: Dictionary) -> String: return str(p["title"]))))


## The Model packs window changed the packs chosen for families (settings.cfg saved): applied now,
## those families' models made again. True when some were made already.
static func apply_choices(families: Array) -> bool:
	var settings = load("res://scripts/menu/settings.gd")
	var chosen: Variant = settings.get_value("model_packs", "choices")
	ModelPacks.set_choices(chosen if chosen is Dictionary else {})
	var dis: Variant = settings.get_value("model_packs", "disabled")
	ModelPacks.set_disabled(dis if dis is Dictionary else {})
	return choices_changed(families)


static func _load_pbr_overrides(settings: Variant) -> void:
	var saved_packs: Variant = settings.get_value("model_packs", "pbr_packs")
	var saved_models: Variant = settings.get_value("model_packs", "pbr_models")
	ModelPacks.set_pbr_overrides(saved_packs if saved_packs is Dictionary else {},
		saved_models if saved_models is Dictionary else {})


## The Model packs window changed pack or per-model PBR toggles (settings.cfg saved): applied now,
## matching models (including pinned `name@pack` entries) invalidated so previews and world reload.
static func apply_pbr_overrides(families: Array = [], pack_id := "*") -> bool:
	var settings = load("res://scripts/menu/settings.gd")
	_load_pbr_overrides(settings)
	return choices_changed(families, pack_id)


## Of an add-on's pack and another of the same name among the look's (`wanted`: pid -> true), the older leaves it: a
## download unpacked over an older one still has models/Cozy.zip beside the Cozy add-on's own. A tie goes to the add-on.
static func _leave_older_copies(packs: Array, wanted: Dictionary) -> void:
	var loader := load("res://scripts/addons/addon_loader.gd") as GDScript
	var mine: Array = packs.filter(func(p: Dictionary) -> bool: return wanted.has(str(p["id"])) and str(p["kind"]) == "addon")
	for a: Dictionary in mine:
		for p: Dictionary in packs:
			var pid := str(p["id"])
			if str(p["kind"]) == "addon" or not wanted.has(pid) or not wanted.has(str(a["id"])) \
					or str(p.get("title", "")).nocasecmp_to(str(a.get("title", ""))) != 0:
				continue
			var newer: int = loader.compare_versions(str((p.get("info", {}) as Dictionary).get("version", "")),
					str((a.get("info", {}) as Dictionary).get("version", "")))
			wanted.erase(str(a["id"]) if newer > 0 else pid)


static func _match_look_pack(packs: Array, target: String) -> String:
	var needle := target.strip_edges().to_lower()
	if needle == "":
		return ""
	var explicit := needle.begins_with("dir:") or needle.begins_with("zip:") or needle.begins_with("builtin:")
	var best_zip := ""
	for raw_p in packs:
		var p: Dictionary = raw_p
		if ModelPacks.fixed(p) or str(p.get("kind", "")) == "arg":
			continue
		var pid := str(p.get("id", ""))
		var pid_l := pid.to_lower()
		if explicit:
			if pid_l == needle:
				return pid
			continue
		if ModelPacks.is_builtin(p):
			continue
		var title_l := str(p.get("title", "")).strip_edges().to_lower()
		var short_l := str(p.get("short", "")).strip_edges().to_lower()
		var dir_l := pid_l.trim_prefix("dir:") if pid_l.begins_with("dir:") else ""
		var zip_base := pid_l.trim_prefix("zip:").get_basename() if pid_l.begins_with("zip:") else ""
		if needle == title_l or needle == short_l or (dir_l != "" and needle == dir_l) or (zip_base != "" and needle == zip_base):
			if str(p.get("kind", "")) == "folder":
				return pid
			if best_zip == "":
				best_zip = pid
	return best_zip


## The packs' order or those off (`key`: "order", "off") as they are to be: as they are now, or, while a change
## waits for packs being unpacked or checked (_pending_apply_packs), as it was saved. A look asked for meanwhile is
## compared with that: compared with the packs as they are, going back to them looked like no change, and the
## waiting one was then applied (a game starting: "factorio" first, then its own look, whose pack ended up off).
static func wanted_packs(key: String) -> Array:
	var now := ModelPacks.saved_order() if key == "order" else ModelPacks.saved_off()
	if not _pending_apply_packs:
		return now
	var known := ModelPacks.saved_order()
	var saved: Array = _pack_ids(load("res://scripts/menu/settings.gd"), key).map(func(id: String) -> String: return ModelPacks.canonical_id(id))
	return saved.filter(func(id: String) -> bool: return known.has(id))


static func _sync_would_block_packs(new_off: Array) -> bool:
	var off_set := {}
	for pid_v: Variant in new_off:
		off_set[ModelPacks.canonical_id(str(pid_v))] = true
	var has_unpacking := false
	for raw_p: Variant in ModelPacks.packs:
		var p: Dictionary = raw_p
		var pid := str(p.get("id", ""))
		var now_on := not off_set.has(pid)
		var was_on := bool(p.get("on", false))
		if bool(p.get("unpacking", false)):
			has_unpacking = true
			if not now_on:
				return true
		elif bool(p.get("checking", false)) and not now_on:
			return true
		elif not was_on and now_on:
			if str(p.get("kind", "")) == "zip" and str(p.get("problem", "")) == "":
				return true
			if ModelPacks.PackCheck.checks(pid):
				return true
	return not has_unpacking


## The packs `look_id` brings (pack id -> true): those whose pack.json names it, and the one the look names.
static func _packs_of_look(look_id: String, pack_map: Dictionary) -> Dictionary:
	var out := {}
	var look_l := look_id.strip_edges().to_lower()
	for raw_p in ModelPacks.packs:
		var p: Dictionary = raw_p
		if ModelPacks.fixed(p) or str(p.get("kind", "")) == "arg":
			continue
		var info_v: Variant = p.get("info", {})
		var info: Dictionary = info_v if info_v is Dictionary else {}
		if look_l != "" and str(info.get("look", "")).strip_edges().to_lower() == look_l:
			out[str(p.get("id", ""))] = true
	var mapped_target := str(pack_map.get(look_id, "")).strip_edges()
	if mapped_target == "":
		for k in pack_map:
			if str(k).strip_edges().to_lower() == look_l:
				mapped_target = str(pack_map[k]).strip_edges()
				break
	if mapped_target != "":
		var pid := _match_look_pack(ModelPacks.packs, mapped_target)
		if pid != "":
			out[pid] = true
	return out


## "Model packs follow look" is off: no pack is switched, but a look whose own pack the player has on still brings
## its ground (ModelPacks.tiles_by_look).
static func _look_packs_unpaired(look_id: String, pack_map: Dictionary) -> bool:
	var own: Array[String] = []
	own.assign(_packs_of_look(look_id, pack_map).keys())
	if not ModelPacks.set_look_pack_ids([], own):
		return false
	_sources.clear()
	return true


## Enables and prioritizes model packs paired with `look_id`, disables other look-paired packs,
## and leaves all non-look packs (such as Zenith.zip and built-in packs) untouched.
static func sync_look_packs(look_id: String, pack_map: Dictionary, extra_known: Array = []) -> bool:
	if not Switches.on("--look-packs"):
		return _look_packs_unpaired(look_id, pack_map)
	var settings = load("res://scripts/menu/settings.gd")
	if not bool(settings.get_value("graphics", "look_packs")):
		return _look_packs_unpaired(look_id, pack_map)
	if ModelPacks.models_dir == "" and ModelPacks.addon_packs.is_empty():
		return false

	var packs := ModelPacks.packs
	var managed := {}  # pid -> true

	for raw_p in packs:
		var p: Dictionary = raw_p
		if ModelPacks.fixed(p) or str(p.get("kind", "")) == "arg":
			continue
		var info_v: Variant = p.get("info", {})
		var info: Dictionary = info_v if info_v is Dictionary else {}
		var decl_look := str(info.get("look", "")).strip_edges().to_lower()
		if decl_look != "":
			var pid := str(p.get("id", ""))
			managed[pid] = true

	for target_v in pack_map.values():
		var pid := _match_look_pack(packs, str(target_v))
		if pid != "":
			managed[pid] = true
	for target_v in extra_known:
		var pid := _match_look_pack(packs, str(target_v))
		if pid != "":
			managed[pid] = true

	if managed.is_empty():
		return false

	var wanted := _packs_of_look(look_id, pack_map)
	_leave_older_copies(packs, wanted)

	var cur_order := wanted_packs("order")
	var cur_off := wanted_packs("off")
	var new_order: Array = cur_order.duplicate()
	var off_set := {}
	for pid_v in cur_off:
		off_set[str(pid_v)] = true

	# Disable unselected look packs first, then insert wanted look packs at the top in order.
	var wanted_list: Array = []
	for pid_v in managed.keys():
		var pid := str(pid_v)
		if wanted.has(pid):
			off_set.erase(pid)
			wanted_list.append(pid)
		else:
			off_set[pid] = true
	for i in range(wanted_list.size() - 1, -1, -1):
		var pid := str(wanted_list[i])
		new_order.erase(pid)
		new_order.insert(0, pid)

	var new_off: Array = []
	for pid_v in new_order:
		var pid := str(pid_v)
		if off_set.has(pid):
			new_off.append(pid)
			off_set.erase(pid)
	for pid_v in off_set.keys():
		new_off.append(str(pid_v))

	var active_look_ids: Array[String] = []
	for pid_v in wanted_list:
		active_look_ids.append(str(pid_v))
	var look_ids_changed := ModelPacks.set_look_pack_ids(active_look_ids)

	if new_order == cur_order and new_off == cur_off:
		if look_ids_changed:
			_sources.clear()
			return true
		return false
	var present := ModelPacks.saved_order()
	settings.set_value("model_packs", "order", ModelPacks.keep_absent_addons(new_order, _pack_ids(settings, "order"), present))
	settings.set_value("model_packs", "off", ModelPacks.keep_absent_addons(new_off, _pack_ids(settings, "off"), present))
	if not ModelPacks.is_ready() and _sync_would_block_packs(new_off):
		_pending_apply_packs = true
		_sources.clear()
		return true
	_pending_apply_packs = false
	apply_packs()
	return true


## settings.cfg's [model_packs] `order` or `off`: pack ids.
static func _pack_ids(settings: Variant, key: String) -> Array:
	var value: Variant = settings.get_value("model_packs", key)
	var out: Array = []
	if value is Array:
		for id in value:
			out.append(str(id))
	return out


## The first material made with each Factorio shader costs about 50 ms on the main thread (Godot
## sets the shader up then), which was a hitch when the first model of each kind appeared: made
## here at start-up instead, one of each (solid, see-through, leaf cards).
static func warm_up() -> void:
	var solid := StandardMaterial3D.new()
	var clear := StandardMaterial3D.new()
	clear.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	var leaf := StandardMaterial3D.new()
	leaf.resource_name = "leafcard"
	for m in [solid, clear, leaf]:
		_factorio(m, true, true, true, "", true)


## Chooses the look (LOOKS); anything else, the old "sprite" among them, is "colours".
static func set_look(value: String) -> void:
	look = value if LOOKS.has(value) else "colours"


## Factorio's pipe pictures by connection mask (world.gd: extra.pc, bits north 1, east 2,
## south 4, west 8), each a model of its own (tools/models/fluids.py).
const PIPE_SHAPES := ["straight-vertical-single", "ending-up", "ending-right", "corner-up-right",
	"ending-down", "straight-vertical", "corner-down-right", "t-right",
	"ending-left", "corner-up-left", "straight-horizontal", "t-up",
	"corner-down-left", "t-left", "t-down", "cross"]

## Wall pieces by connection mask (world.gd: extra.wc, bits north 1, east 2, south 4, west 8),
## named by the sides each joins (Wube's walls set, tools/models/wube_recipes.py). Bit 16 adds
## the block that fills the middle of a 2x2 group of walls (`-fill`, on the south-east corner).
const WALL_SHAPES := ["pylon", "n", "e", "ne", "s", "ns", "es", "nes", "w", "nw", "ew", "new",
	"sw", "nsw", "esw", "nesw"]


## The cargo area of a hub, its bays and a landing pad is framed by Factorio's connection tileset,
## one piece per 2x2 cell: a wall on each side of a cell that faces no cargo area, an outer corner
## where two such sides meet, an inner corner where two joined sides leave the cell between them
## empty (base's cargo-hubs/connections/connections.lua; tools/models/space_platform.py). Bays
## draw theirs: extra.cb holds a neighbour mask per cell (world.gd), 8 bits each for the cells
## NW, N, NE, E, SE, S, SW, W round it (bit 0..7), for the bay's cells NW, NE, SW, SE in turn.
const CARGO_TYPES := {"cargo-bay": true, "space-platform-hub": true, "cargo-landing-pad": true}
## The bay's cells' middles, Factorio's axes (y south), in cb's order.
const CARGO_CELLS := [Vector2(-1, -1), Vector2(1, -1), Vector2(-1, 1), Vector2(1, 1)]


## The edge pieces (model names) for one cell's neighbour mask.
static func cargo_pieces(mask: int) -> Array:
	var n := mask & 2 != 0
	var e := mask & 8 != 0
	var s := mask & 32 != 0
	var w := mask & 128 != 0
	var out := []
	for side in [[n, w, e, "n"], [s, w, e, "s"]]:
		if side[0]:
			continue
		if not side[1]:
			out.append("cargo-bay-corner-%sw" % side[3])
		if not side[2]:
			out.append("cargo-bay-corner-%se" % side[3])
		if side[1] and side[2]:
			out.append("cargo-bay-wall-" + side[3])
	if not e and n and s:
		out.append("cargo-bay-wall-e")
	if not w and n and s:
		out.append("cargo-bay-wall-w")
	for corner in [[n, w, 1, "nw"], [n, e, 4, "ne"], [s, w, 64, "sw"], [s, e, 16, "se"]]:
		if corner[0] and corner[1] and mask & corner[2] == 0:
			out.append("cargo-bay-inner-" + corner[3])
	return out


## Where a bay's edge pieces go for its mask `cb` (extra.cb) round its middle `origin`: [model, place].
static func cargo_places(cb: int, origin: Vector3) -> Array:
	var out := []
	for k in 4:
		var cell: Vector2 = CARGO_CELLS[k]
		for piece in cargo_pieces((cb >> (8 * k)) & 255):
			out.append([piece, origin + Vector3(cell.x, 0.0, cell.y)])
	return out


## A belt line's end pieces are modelled with the belt running east (start to the west, end to the
## east), where every other model faces north: this turns them onto the belt.
static var BELT_END_FACING := Transform3D(Basis(Vector3.UP, PI / 2.0), Vector3.ZERO)


## Whether a modeller has made end pieces for belts (`transport-belt-start`, `transport-belt-end`).
static func has_belt_ends() -> bool:
	return _source("transport-belt-start") != "" or _source("transport-belt-end") != ""


## The models of one belt's ends (`belt` the belt's name, as fast-transport-belt): 1 in `mask` where
## the line begins, 2 where it ends. `pack`: only that pack's pieces (`<piece>@pack`), as the model
## preview shows a pack's; "" the ones in use.
static func belt_ends(belt: String, mask: int, pack := "") -> Array:
	var out: Array = []
	for end: Array in [[1, "-start"], [2, "-end"]]:
		if mask & int(end[0]) == 0:
			continue
		var base := "transport-belt" + str(end[1])
		if pack == "" and _source(base) != "":
			out.append(belt + str(end[1]))
		elif pack != "" and ModelPacks.find_in(pack, base) != "":
			out.append(belt + str(end[1]) + "@" + pack)
	return out


## The belt whose end pieces go on a belt-like entity: a belt its own, a splitter's or an underground's
## the belt of its tier (fast-splitter: fast-transport-belt), falling back as a belt's do (a tier without
## its own pieces wears the yellow ones recoloured; a mod's tier without a model, none).
static func belt_end_family(proto_name: String, proto_type: String) -> String:
	if proto_type == "transport-belt":
		return proto_name
	for kind in ["underground-belt", "lane-splitter", "splitter", "linked-belt"]:
		if proto_name.contains(kind):
			return proto_name.replace(kind, "transport-belt")
	return "transport-belt"


## The tiles a belt-like entity stands on from its centre: one, or two side by side for a splitter
## (centred on a tile's edge), in the order of their bits in a record's belt_ends.
static func belt_tiles(pos: Vector2) -> Array:
	var a := Vector2i(floori(pos.x - 0.25), floori(pos.y - 0.25))
	var b := Vector2i(floori(pos.x + 0.25), floori(pos.y + 0.25))
	return [a] if a == b else [a, b]


## Where a belt-like entity's end pieces go for its record's belt_ends (world.gd): [model, transform].
## Each of its tiles has two bits, 1 and 2 for the first, 4 and 8 for a splitter's second half; each
## piece sits on its tile's centre facing the way items travel, as on a belt. That is `dir` itself,
## also for an underground exit, whose model is turned round (turn_dir) but whose open end is ahead.
## The pieces need no shift on splitters and undergrounds: their belt surfaces end on the tile's edge
## as a belt's does (measured on Vasillo's and Zenith's models: +-0.5 along every one).
static func belt_end_places(proto_name: String, proto_type: String, dir: int, pos: Vector2, mask: int, height := 0.0, pack := "") -> Array:
	var out: Array = []
	var family := belt_end_family(proto_name, proto_type)
	var basis := Basis(Vector3.UP, Wire.direction_yaw(dir))
	var tiles := belt_tiles(pos)
	for i in tiles.size():
		var tile: Vector2i = tiles[i]
		var at := Transform3D(basis, Vector3(tile.x + 0.5, height, tile.y + 0.5)) * BELT_END_FACING
		for piece: String in belt_ends(family, (mask >> (2 * i)) & 3, pack):
			out.append([piece, at])
	return out


## Whether an end piece's moving part is already in the model it is put on: a modeller's splitter has
## rollers at both ends of each half, so the start piece's roller would turn inside it (two rollers in
## one place, out of step). `rel` is the piece's transform in the host model's space.
static func part_doubled(part: AnimPart, rel: Transform3D, host_parts: Array) -> bool:
	if part.mesh == null:
		return false
	var box := rel * part.mesh.get_aabb()
	for other: AnimPart in host_parts:
		if other.mesh == null or other.lit:
			continue
		var theirs := other.mesh.get_aabb()
		if box.get_center().distance_to(theirs.get_center()) < 0.05 and box.size.distance_to(theirs.size) < 0.1:
			return true
	return false


## The entity a belt-like model stands for, as a lone one (the model preview): [prototype name, type,
## the record's extra, centre, belt_ends] facing north, or [] for any other model. Its pieces are those
## world.gd gives a lone one: a straight belt both ends, an underground's entrance its back and an exit
## its front, a splitter's halves both ends. A curve none: Factorio has no lone curve (a belt is a curve
## only because another feeds it from the side, so its entry is always joined), and the world's end
## piece at a curve's free exit (belt_end_places, the same place: it wraps the curve's exit roller) next
## to the open entry the preview has to give it drew a line's end on half a line. The curve alone is
## how the world draws one inside a line.
static func _lone_belt(file: String) -> Array:
	var tile := Vector2(0.5, 0.5)
	for curve in ["-curve-left", "-curve-right"]:
		if file.ends_with(curve) and file.trim_suffix(curve).ends_with("transport-belt"):
			return [file.trim_suffix(curve), "transport-belt", {"s": curve.substr(7, 1)}, tile, 0]
	for end in ["-input", "-output"]:
		var proto := file.trim_suffix(end)
		if file.ends_with(end) and (proto.ends_with("underground-belt") or proto.ends_with("linked-belt")):
			var type := "underground-belt" if proto.ends_with("underground-belt") else "linked-belt"
			return [proto, type, {"u": end.substr(1, 1)}, tile, 1 if end == "-input" else 2]
	if file.ends_with("lane-splitter"):
		return [file, "lane-splitter", {}, tile, 3]
	if file.ends_with("splitter"):
		return [file, "splitter", {}, Vector2(0.0, 0.5), 15]  # two tiles across, centred on their edge
	if file.ends_with("transport-belt"):
		return [file, "transport-belt", {"s": "s"}, tile, 3]
	return []


## A lone belt, underground or splitter's end pieces (belt_end_places) in model `name`'s own space, as
## the world draws them on a lone one (the model preview, model_preview.gd): [mesh, transform] for each
## piece's body and [mesh, transform, part] for each moving part the model hasn't already (part_doubled). `name@pack` takes only
## that pack's pieces, none when it has none; a plain name the ones the world uses. [] for other models,
## null while a piece is still being read.
static func lone_belt_pieces(name: String) -> Variant:
	var lone := _lone_belt(file_of(name))
	if lone.is_empty():
		return []
	var at := name.find("@")
	var pack := "" if at < 0 else name.substr(at + 1)
	var extra: Dictionary = lone[2]
	var dir := 0
	var pos: Vector2 = lone[3]
	var host := Transform3D(Basis(Vector3.UP, Wire.direction_yaw(turn_dir(lone[1], dir, extra, lone[0]))),
		Vector3(pos.x, 0.0, pos.y))
	var inverse := host.affine_inverse()
	var host_parts := parts_for(name)
	var out: Array = []
	for place: Array in belt_end_places(lone[0], lone[1], dir, pos, lone[4], 0.0, pack):
		var piece: String = place[0]
		if not ready(piece):
			return null
		var mesh := mesh_for(piece)
		if mesh == null:
			continue
		var rel: Transform3D = inverse * place[1]
		out.append([mesh, rel])
		for part: AnimPart in parts_for(piece):
			if part.mesh != null and not part.lit and not part_doubled(part, rel, host_parts):
				out.append([part.mesh, rel, part])
	return out


## A pipe piece's neighbours for the preview (model_preview.gd), as a short line in the world draws
## them: shown alone, a straight, corner, T or cross has its connected ends open (a hollow tube end-on,
## FUE5's), where in the world the next pipe closes each. So each connected side gets the kit's ending
## piece that joins back to it, one tile over: [mesh, transform] in the piece's own space. The side's
## bit (PIPE_SHAPES' index) -> the tile it leads to and the ending that faces back.
const PIPE_STUBS := {1: [Vector3(0, 0, -1), "ending-down"], 2: [Vector3(1, 0, 0), "ending-left"],
	4: [Vector3(0, 0, 1), "ending-up"], 8: [Vector3(-1, 0, 0), "ending-right"]}

## The pipe kit's family and connection mask of model `name` ([] for anything else): a shape's from its
## name, the family's own model (no shape in its name) from the sides its mesh reaches (FUE5's pipe is
## a straight east-west one). `name@pack` takes only that pack's endings.
static func _pipe_kit(name: String) -> Array:
	var file := file_of(name)
	var at := name.find("@")
	var pack := "" if at < 0 else name.substr(at + 1)
	var proto := file
	var mask := -1
	for i in PIPE_SHAPES.size():
		var s: String = "-" + PIPE_SHAPES[i]
		if file.ends_with(s):
			proto = file.trim_suffix(s)
			mask = i
			break
	var probe := proto + "-ending-up"
	if pack != "" and ModelPacks.find_in(pack, probe) == "":
		return []
	if pack == "" and _source(probe) == "":
		return []
	return [proto, mask, pack]


static func lone_pipe_pieces(name: String) -> Variant:
	var kit := _pipe_kit(name)
	if kit.is_empty():
		return []
	var mask: int = kit[1]
	if mask < 0:
		var mesh := mesh_for(name)
		if mesh == null:
			return []
		var box := mesh.get_aabb()
		mask = (1 if box.position.z <= -0.45 else 0) | (2 if box.end.x >= 0.45 else 0) \
			| (4 if box.end.z >= 0.45 else 0) | (8 if box.position.x <= -0.45 else 0)
	var out: Array = []
	for bit: int in PIPE_STUBS:
		if mask & bit == 0:
			continue
		var piece: String = str(kit[0]) + "-" + str(PIPE_STUBS[bit][1])
		if str(kit[2]) != "":
			piece += "@" + str(kit[2])
		if not ready(piece):
			return null
		var mesh := mesh_for(piece)
		if mesh != null:
			out.append([mesh, Transform3D(Basis.IDENTITY, PIPE_STUBS[bit][0])])
	return out


## The model an entity record is drawn with. Belts carry their shape in extra.s ("s", "l",
## "r": straight, left or right curve) and undergrounds their end in extra.u ("i" entrance,
## "o" exit). Curves are modelled facing their output direction, like straight belts. Pipes
## pick a piece of the pipe kit from their connections (extra.pc, worked out in world.gd).
static func model_name(proto_name: String, proto_type: String, extra: Dictionary, dir := 0) -> String:
	if RAIL_TYPES.has(proto_type) and dir % 4 == 2:
		return proto_name + "-ne"
	if FACING_MODELS.has(proto_name) and dir % 4 == 0 and not single_model(proto_name, entity_pack(extra)):
		return proto_name + str(FACING_MODELS[proto_name][(dir >> 2) % 4])
	match proto_type:
		"transport-belt":
			var shape := str(extra.get("s", "s"))
			if shape == "l":
				return proto_name + "-curve-left"
			if shape == "r":
				return proto_name + "-curve-right"
		"underground-belt", "linked-belt":
			return proto_name + ("-output" if str(extra.get("u", "i")) == "o" else "-input")
		"pipe", "heat-pipe", "infinity-pipe":
			if extra.has("pc"):
				var shape := proto_name + "-" + str(PIPE_SHAPES[int(extra["pc"]) & 15])
				if extra.has("pw") and proto_type == "pipe" and (int(extra["pc"]) & 15) in [5, 10]:
					return pipe_window(shape, entity_pack(extra))
				return shape
		"wall":
			if extra.has("wc"):
				var wc := int(extra["wc"])
				var wg := int(extra.get("wg", 0))
				if wg != 0:
					return wall_gate_shape(proto_name, wc, wg, entity_pack(extra))
				return proto_name + "-" + WALL_SHAPES[wc & 15] + ("-fill" if wc & 16 else "")
		"gate":
			if gate_model_old and proto_name == "gate":
				return "gate-old"
		"cliff":
			if CLIFF_PIECES.has(str(extra.get("co", ""))):
				return cliff_piece(proto_name, str(CLIFF_PIECES[str(extra["co"])][0]))
		"resource":
			if staged_ores.has(proto_name) and extra.has("a"):
				var amount := int(extra["a"])
				var edges: Array = staged_ores[proto_name]
				if amount >= int(edges[ORE_RICH_AT]):
					return proto_name + "-rich"
				if amount < int(edges[ORE_SPARSE_AT]):
					return proto_name + "-sparse"
	return proto_name


## Factorio's eight richness stages of each Nauvis ore, richest first: its stage_counts (15000, 9500,
## 5500, 2900, 1300, 400, 150, 80 per tile; uranium's about a third lower: 10000, 6330, 3670, 1930, 870,
## 270, 100, 50). A tile is in the first stage whose count it reaches, the last one (the eighth) below
## the seventh's count. Scattered rocks follow all eight (ore_stage); the three modelled stages
## (tools/models/nature/rocks.py STAGES) "-rich" from the fourth stage up, "-sparse" under the sixth,
## the plain model in between.
const ORE_COUNTS := [15000, 9500, 5500, 2900, 1300, 400, 150, 80]
const ORE_STAGES := {
	"iron-ore": ORE_COUNTS, "copper-ore": ORE_COUNTS, "coal": ORE_COUNTS, "stone": ORE_COUNTS,
	"uranium-ore": [10000, 6330, 3670, 1930, 870, 270, 100, 50],
}
## The ores drawn by stages with their eight counts: ORE_STAGES' own, and with a game's graphics list what each
## resource's prototype says (mod_graphics.gd `looks` rs: Space Age's and mods' solid ores too).
## --ore-stages=fixed: ORE_STAGES alone, as before.
static var staged_ores: Dictionary = ORE_STAGES
static var ore_stages_listed := not Switches.has("--ore-stages=fixed")
static var _ores_list := 0  # ModGraphics.generation staged_ores was made from
const ORE_RICH_AT := 3  # "-rich" from this stage's count (2900; uranium 1930)
const ORE_SPARSE_AT := 5  # "-sparse" under this one's (400; uranium 270)


## Factorio draws a window in every second straight pipe (where the floored x plus the floored y of
## its position is even: world.gd sets extra.pw there), its pictures `straight_vertical_window` and
## `straight_horizontal_window`. A pack draws them with `pipe-straight-vertical-window.glb` and
## `pipe-straight-horizontal-window.glb`; a pack without them, its plain straight. `--pipe-windows=off`:
## no windows.
static var pipe_windows := Switches.on("--pipe-windows")
static var _windows := {}  # straight's name@pack -> its window's, or the straight's own when the pack has none
static var _windows_version := -1


## The window piece of straight pipe `shape` when the pack that draws the straight has it, else `shape`.
static func pipe_window(shape: String, pack := "") -> String:
	if not pipe_windows or not ModelPacks.is_ready():
		return shape
	if _windows_version != ModelPacks.version:
		_windows.clear()
		_windows_version = ModelPacks.version
	var key := shape + ("@" + pack if pack != "" else "")
	if _windows.has(key):
		return _windows[key]
	var out := shape
	var from := _drawing_pack_of(key)
	if not from.is_empty() and ModelPacks.find_in(str(from["id"]), shape + "-window") != "":
		out = shape + "-window"
	_windows[key] = out
	return out


static var _wall_gates := {}  # proto@pack -> bitmask of gate-wall capabilities (1: -gate-s, 2: -gate-single-s, 4: -gate-ns)
static var _wall_gates_version := -1
const _WALL_GATE_DIRS := {1: "n", 2: "e", 4: "s", 8: "w"}


## Gate-adjacent wall shape when the pack drawing this wall has capped `<proto>-gate-*` pieces:
## straight walls abutting one gate use `-gate-{n,e,s,w}`, lone walls abutting one gate use
## `-gate-single-{n,e,s,w}`, walls between two opposite gates use `-gate-{ns,ew}`, and other
## gate-touching shapes strip `wg` so no open end faces a gate. Packs without `<proto>-gate-s`
## keep their usual wall shapes.
static func wall_gate_shape(proto_name: String, wc: int, wg: int, pack := "") -> String:
	var shape := proto_name + "-" + str(WALL_SHAPES[wc & 15]) + ("-fill" if wc & 16 else "")
	if wg == 0 or not ModelPacks.is_ready():
		return shape
	if _wall_gates_version != ModelPacks.version:
		_wall_gates.clear()
		_wall_gates_version = ModelPacks.version
	var key := proto_name + ("@" + pack if pack != "" else "")
	var flags := 0
	if _wall_gates.has(key):
		flags = int(_wall_gates[key])
	else:
		var from := _drawing_pack_of(proto_name + "-ns" + ("@" + pack if pack != "" else ""))
		if not from.is_empty():
			var pid := str(from["id"])
			if ModelPacks.find_in(pid, proto_name + "-gate-s") != "":
				flags |= 1
			if ModelPacks.find_in(pid, proto_name + "-gate-single-s") != "":
				flags |= 2
			if ModelPacks.find_in(pid, proto_name + "-gate-ns") != "":
				flags |= 4
		_wall_gates[key] = flags
	if (flags & 1) == 0:
		return shape
	var conn := wc & 15
	if ((conn == 5 and (wg == 1 or wg == 4)) or (conn == 10 and (wg == 2 or wg == 8))) and _WALL_GATE_DIRS.has(wg):
		return proto_name + "-gate-" + str(_WALL_GATE_DIRS[wg])
	if conn == wg:
		if (flags & 2) != 0 and _WALL_GATE_DIRS.has(wg):
			return proto_name + "-gate-single-" + str(_WALL_GATE_DIRS[wg])
		if (flags & 4) != 0 and (wg == 5 or wg == 10):
			return proto_name + "-gate-" + ("ns" if wg == 5 else "ew")
	var clean := conn & ~wg
	var fill := (wc & 16) != 0 and (clean & 6) == 6
	return proto_name + "-" + str(WALL_SHAPES[clean]) + ("-fill" if fill else "")


## The pack in use whose file draws model `name` (`name@pack` too; a family's chosen pack), {} for none.
static func _drawing_pack_of(name: String) -> Dictionary:
	if draws_sprite(name):
		return {}
	var alias := _alias_of(name)
	return ModelPacks.pack_of(_source(alias if alias != "" else name))


## Ore scattered as rocks (Vasillo's single ore rocks): a pack with numbered models of an ore
## (`iron-ore-1.glb`, `-2`, ...: Factorio's variations) or a plain `<ore>.glb` under ORE_SMALL tiles on its
## larger side has each ore tile drawn as 3 to 14 of them, bigger on richer tiles (ORE_ROCKS and
## ORE_SIZES, by the ore's own eight stages in staged_ores: they hide about as much of the ground as
## Factorio's ore pictures, 22% to 96%), each its variant, place, turn and size from a hash of the tile
## and the rock (the same on every build and session), in the chunk's MultiMesh per model (chunk_view.gd).
## `--ore-density=classic` draws 0.2.2's 2, 4 or 6 at one size (ORE_ROCKS_CLASSIC: under the sixth stage,
## from it, from the fourth).
## `--ore-scatter=auto` (the default) does so; `on` also scatters a plain ore model of any size and a
## pack that asks not to; `off` draws one model per tile, as before. A pack's pack.json
## `"ore_scatter": false` keeps its numbered files out of it. A far chunk (far_chunks.gd) shows one rock
## a tile: the MultiMeshes are filled rank by rank, and ChunkView.thin_ore() cuts their visible count.
static var ore_scatter := _arg_value("--ore-scatter=", "auto")
const ORE_SMALL := 0.6
## Rocks a tile and their size factor (times the 0.8-1.2 jitter) per stage, poorest first.
const ORE_ROCKS := [3, 5, 6, 7, 8, 10, 12, 14]
const ORE_SIZES := [1.1, 1.2, 1.35, 1.5, 1.6, 1.7, 1.8, 1.9]
const ORE_ROCKS_CLASSIC := [2, 4, 6]
static var ore_density := _arg_value("--ore-density=", "factorio")
## `--ore-look=old`: a "pbr" pack's ore rocks drawn as any model (Burley diffuse, its occlusion picture on the ambient
## light) instead of as belt ore is (Lambert, no occlusion picture: factorio_material_ore.gdshader).
static var ore_look := _arg_value("--ore-look=", "item")
## How far a rock may sit from the tile's middle (tiles): a little over the edge, as Factorio's ore pictures reach.
const ORE_SPREAD := 0.55
static var _ore := {}  # ore -> Array of Mesh (none: drawn as one model a tile)
static var _ore_models := {}  # ore -> whether a pack in use has `-rich` or `-sparse` models of it
static var _ore_names := {}  # ore -> [pack, names]
static var _ore_packs := -1  # what the cached choices were made for (_ore_follow)
static var _ore_generation := -1
static var _ore_scatter := ""


static func _arg_value(prefix: String, fallback: String) -> String:
	for arg in Switches.args():
		if arg.begins_with(prefix):
			return arg.substr(prefix.length())
	return fallback


## Once a frame (world.gd): staged_ores follow the bridge's graphics list. The ores whose counts changed.
static func follow_ores() -> Array:
	if _ores_list == ModGraphics.generation:
		return []
	_ores_list = ModGraphics.generation
	var now := ORE_STAGES.duplicate()
	var listed: Variant = ModGraphics.looks.get("rs", {})
	if ore_stages_listed and listed is Dictionary:
		for name: String in listed:
			var counts := eight_stages(Wire.array(listed[name]))
			if not counts.is_empty():
				now[name] = counts
	var changed := []
	for name: String in now.merged(staged_ores):
		if now.get(name) != staged_ores.get(name):
			changed.append(name)
	if not changed.is_empty():
		staged_ores = now
		layout_generation += 1  # (chunk_view.gd's shapes of these ores)
		_ore_packs = -1
	return changed


## A resource's stage counts as the eight ORE_ROCKS, ORE_SIZES and the stage models go by: fewer stages each stand for
## several of them, of more than eight every so many is taken. [] when they aren't falling amounts.
static func eight_stages(counts: Array) -> Array:
	var n := counts.size()
	if n < 2:
		return []
	for i in n:
		if not (counts[i] is float or counts[i] is int) or i > 0 and counts[i] >= counts[i - 1]:
			return []
	var out := []
	for i in 8:
		var at := i * n / 8 if n < 8 else roundi(i * (n - 1) / 7.0)
		out.append(0 if n < 8 and at == n - 1 else int(counts[at]))
	return out


## Whether ore `proto_name`'s tiles look different by their amount: rocks scattered by it, or `-rich` / `-sparse`
## models. Main thread.
static func ore_staged(proto_name: String) -> bool:
	if ORE_STAGES.has(proto_name):
		return true
	if not staged_ores.has(proto_name):
		return false
	var rocks: Variant = ore_rocks(proto_name)
	if rocks == null or not (rocks as Array).is_empty():
		return true
	if not _ore_models.has(proto_name):
		_ore_models[proto_name] = ModelPacks.active().any(func(p: Dictionary) -> bool:
			return ModelPacks.provides(p, proto_name + "-rich") or ModelPacks.provides(p, proto_name + "-sparse"))
	return _ore_models[proto_name]


## The stage of a tile of ore `proto_name` with `amount` left, 0 (poorest) to 7 (richest), by that ore's
## own counts (iron's for an ore not in staged_ores).
static func ore_stage(amount: int, proto_name := "") -> int:
	var counts: Array = staged_ores.get(proto_name, ORE_COUNTS)
	for i in counts.size() - 1:
		if amount >= int(counts[i]):
			return counts.size() - 1 - i
	return 0


## How many rocks a tile of ore `proto_name` with `amount` left is drawn with (ORE_ROCKS; classic's
## 2/4/6 under `--ore-density=classic`).
static func ore_rock_count(amount: int, proto_name := "") -> int:
	if ore_density == "classic":
		var counts: Array = staged_ores.get(proto_name, ORE_COUNTS)
		if amount >= int(counts[ORE_RICH_AT]):
			return ORE_ROCKS_CLASSIC[2]
		return ORE_ROCKS_CLASSIC[1] if amount >= int(counts[ORE_SPARSE_AT]) else ORE_ROCKS_CLASSIC[0]
	return ORE_ROCKS[ore_stage(amount, proto_name)]


## The size factor of a tile's rocks (ORE_SIZES; 1 under `--ore-density=classic`).
static func ore_rock_size(amount: int, proto_name := "") -> float:
	return 1.0 if ore_density == "classic" else float(ORE_SIZES[ore_stage(amount, proto_name)])


## The pack that draws ore `proto_name` (its family's chosen one, else the first in the order with any
## of its models, numbered ones too) and the rock models scattered from it: [pack, names], names empty
## when it isn't scattered by its numbered models (a plain model may still be: ore_rocks).
static func ore_scatter_names(proto_name: String) -> Array:
	_ore_follow()
	if _ore_names.has(proto_name):
		return _ore_names[proto_name]
	var from := variant_pack(proto_name)
	var names: Array = []
	if not from.is_empty() and not ModelPacks.is_sprite_pack(from) and _pack_scatters(from):
		for v: String in ModelPacks.variants_in(from["models"], proto_name, true):
			if v != proto_name:
				names.append("%s@%s" % [v, from["id"]])
	var out := [from, names]
	_ore_names[proto_name] = out
	return out


## The pack that draws model `name`'s variants (ModelPacks.variants_in): its family's chosen one, else
## the first in the order that provides it (ModelPacks.provides: it or its numbered variants), {} for
## none. An ore's (ore_scatter_names) and every placed entity's (pick_variant).
static func variant_pack(name: String) -> Dictionary:
	var fam := ModelPacks.family(name)
	var chosen := ModelPacks.choice(name)
	if chosen != "":
		return ModelPacks.pack(chosen)
	var pref := ModelPacks.preferred_placeholder_pack(name)
	if not pref.is_empty():
		for p: Dictionary in ModelPacks.active():
			if bool(p["replaces"]) and not ModelPacks.is_builtin(p) \
					and not ModelPacks.is_item_disabled(str(p["id"]), fam) and ModelPacks.provides(p, name):
				return p
		if not ModelPacks.is_item_disabled(str(pref["id"]), fam):
			return pref
	for replacing in [true, false]:
		for p: Dictionary in ModelPacks.active():
			if bool(p["replaces"]) == replacing and not ModelPacks.is_item_disabled(str(p["id"]), fam) \
					and ModelPacks.provides(p, name):
				return p
	return {}


## False for a pack whose pack.json says `"ore_scatter": false` (unless --ore-scatter=on).
static func _pack_scatters(p: Dictionary) -> bool:
	if ore_scatter == "on":
		return true
	var info: Variant = p.get("info", {})
	var said: Variant = (info as Dictionary).get("ore_scatter", true) if info is Dictionary else true
	return not (said is bool and not said)


## The cached choices follow the packs (their order, switches and choices) and the models made again.
static func _ore_follow() -> void:
	if ModelPacks.version == _ore_packs and generation == _ore_generation and ore_scatter == _ore_scatter:
		return
	_ore.clear()
	_ore_names.clear()
	_ore_models.clear()
	_ore_packs = ModelPacks.version
	_ore_generation = generation
	_ore_scatter = ore_scatter


## The rock meshes ore `proto_name`'s tiles are scattered with: [] when each tile is one model
## (model_name's), null while they are being made.
static func ore_rocks(proto_name: String) -> Variant:
	if ore_scatter == "off" or not staged_ores.has(proto_name):
		return []
	if not ModelPacks.is_ready():
		return null
	_ore_follow()
	if _ore.has(proto_name):
		return _ore[proto_name]
	var found := ore_scatter_names(proto_name)
	var from: Dictionary = found[0]
	var names: Array = found[1]
	var plain := false
	if names.is_empty():
		# A plain model of the ore that is one small rock (not a whole tile's ore) is scattered too.
		if from.is_empty() or ModelPacks.is_sprite_pack(from) or not _pack_scatters(from) \
				or not (from["models"] as Dictionary).has(proto_name):
			_ore[proto_name] = []
			return []
		names = [proto_name + "@" + str(from["id"])]
		plain = true
	var meshes: Array = []
	for name: String in names:
		if not ready(name):
			return null
		var mesh := mesh_for(name)
		if mesh != null:
			meshes.append(mesh)
	if plain and ore_scatter != "on" and not meshes.is_empty():
		var box: AABB = (meshes[0] as Mesh).get_aabb()
		if maxf(box.size.x, box.size.z) >= ORE_SMALL:
			meshes = []
	_ore[proto_name] = meshes
	return meshes


## Where an ore tile's rocks go: [[rock index into `count` meshes, Transform3D], ...], rank by rank (the
## first rock, the second...), each from hash([fixed, k]).
static func ore_rock_places(fixed: Vector2i, at: Vector3, amount: int, count: int, proto_name := "") -> Array:
	var out: Array = []
	var grow := ore_rock_size(amount, proto_name)
	for k in ore_rock_count(amount, proto_name):
		var h := hash([fixed, k])
		var variant := (h & 0xff) % count
		var dx := (float((h >> 8) & 0x3ff) / 1023.0 * 2.0 - 1.0) * ORE_SPREAD
		var dz := (float((h >> 18) & 0x3ff) / 1023.0 * 2.0 - 1.0) * ORE_SPREAD
		var h2 := hash([fixed, k, 1])
		var yaw := float(h2 & 0xffff) / 65536.0 * TAU
		var size := (0.8 + 0.4 * float((h2 >> 16) & 0xff) / 255.0) * grow
		out.append([variant, Transform3D(Basis(Vector3.UP, yaw) * Basis.from_scale(Vector3.ONE * size), at + Vector3(dx, 0.0, dz))])
	return out


## Factorio's wet drill (`wet_mining_graphics_set`: the fluid input a drill shows over a resource
## that needs fluid to mine, uranium ore's sulfuric acid): `<drill>-wet.glb`, drawn over the drill
## at its own place while its record's extra.fa has bit 1 (the bridge's alt_mode.lua), if the pack
## that draws the drill has it. `--drill-wet=off`: never.
static var drill_wet := Switches.on("--drill-wet")


## The `-wet` model drawn over a mining drill's record (name@pack), "" for none.
static func wet_model(proto_name: String, proto_type: String, extra: Dictionary, dir := 0) -> String:
	if not drill_wet or proto_type != "mining-drill" or int(extra.get("fa", 0)) & 1 == 0:
		return ""
	var from := drawing_pack(proto_name, proto_type, extra, dir)
	var name := proto_name + "-wet"
	if from.is_empty() or ModelPacks.is_sprite_pack(from) or ModelPacks.find_in(str(from["id"]), name) == "":
		return ""
	return name + "@" + str(from["id"])


## The material of Placeholders' Nauvis cliff pieces (tools/models/nature/build_nauvis.py): their scree foot is seated as
## the generated wall's (_factorio).
const CLIFF_SCREE := "cliff-nauvis"


## A cliff's orientation (extra.co: it runs from the middle of one edge of its 4x4 cell to
## another, high ground on its left) -> [piece, direction the piece is turned to]. Each piece is
## modelled for its first orientation (tools/models/nature/cliffs.py); the rest are it turned
## clockwise in quarter turns. world.gd turns the record's direction to match.
const CLIFF_PIECES := {
	"west-to-east": ["sides", 0], "north-to-south": ["sides", 4], "east-to-west": ["sides", 8], "south-to-north": ["sides", 12],
	"west-to-north": ["outer", 0], "north-to-east": ["outer", 4], "east-to-south": ["outer", 8], "south-to-west": ["outer", 12],
	"west-to-south": ["inner", 0], "north-to-west": ["inner", 4], "east-to-north": ["inner", 8], "south-to-east": ["inner", 12],
	"west-to-none": ["exit", 0], "north-to-none": ["exit", 4], "east-to-none": ["exit", 8], "south-to-none": ["exit", 12],
	"none-to-east": ["entrance", 0], "none-to-south": ["entrance", 4], "none-to-west": ["entrance", 8], "none-to-north": ["entrance", 12],
}


## Nauvis's cliff pieces are one fused wall of blocks with variants (`cliff-sides-1`...);
## `--cliff-pieces=old` draws its first pieces (separate columns on a ridge, `cliff-<piece>-old`,
## never one of the variants: ModelPacks.variants_in takes only `-<number>`). Other planets' as before.
## Elevated rails' deck height (tools/models/rails.py ELEVATION) and their track's (the rails sit 0.05
## under the deck's top): rolling stock rides at ELEVATED_TRACK on them, and up a ramp as its model
## climbs (world.gd rail_height); signals on elevated rails (extra.el, the bridge's rail_layer) stand
## at it too. --elevated-trains=old: as before (3 tiles, a straight ramp, no pitch, signals on the ground).
const ELEVATION := 4.5
const ELEVATED_TRACK := 4.45
static var elevated_old := Switches.has("--elevated-trains=old")
static var cliff_pieces_old := Switches.has("--cliff-pieces=old")
## Placeholders' cliffs are as thin as Factorio's (`cliff-<piece>-thin`, tools/model_art/nauvis_cliffs_thin.py: 1.5
## tiles through), with a shelf that hills lift over the slope behind the face (ground_height.gdshaderinc cliff_shelf).
## Another pack's cliffs are its own. `--cliff-pieces=wide`: the wide ones, as before (their colour: --model-tones=old).
static var cliff_pieces_wide := Switches.has("--cliff-pieces=wide")
static var _thin_cliffs := {}  # a wide piece's name -> whether Placeholders draws it, in the packs of _thin_version
static var _thin_version := -1
## The Placeholders gate reads as a gate (dark plates in bold hazard stripes, a frame with warning
## lights that stays when the door is down, tools/models/railway.py); `--gate-model=old` draws the
## model it had before (`gate-old`: pale stripes the stone wall's colour).
static var gate_model_old := Switches.has("--gate-model=old")


## The model of cliff `proto_name`'s `piece` (CLIFF_PIECES).
static func cliff_piece(proto_name: String, piece: String) -> String:
	var name := proto_name + "-" + piece
	if proto_name != "cliff":
		return name
	if cliff_pieces_old:
		return name + "-old"
	if cliff_pieces_wide or not ModelPacks.is_ready():
		return name
	if _thin_version != ModelPacks.version:
		_thin_cliffs.clear()
		_thin_version = ModelPacks.version
	if not _thin_cliffs.has(name):
		_thin_cliffs[name] = str(_drawing_pack_of(name).get("id", "")) == ModelPacks.LAST_ID \
			and ModelPacks.find_in(ModelPacks.LAST_ID, name + "-thin") != ""
	return name + "-thin" if _thin_cliffs[name] else name


## Rail pieces (tools/models/rails.py) come in eight directions (0, 2, ... 14): each has a model
## for direction 0 and one for direction 2 (`-ne`), turned by the rest in quarter turns.
const RAIL_TYPES := {"straight-rail": true, "half-diagonal-rail": true, "curved-rail-a": true,
	"curved-rail-b": true, "elevated-straight-rail": true, "elevated-half-diagonal-rail": true,
	"elevated-curved-rail-a": true, "elevated-curved-rail-b": true,
	"legacy-straight-rail": true, "legacy-curved-rail": true}  # 1.1's pieces, in old saves


## The direction an entity's model is turned by (Visuals.direction_yaw): rail pieces turn only
## in quarter turns, their `-ne` models cover the directions between. An underground exit's
## direction is the way its items travel, like its entrance's (checked in 2.1.23), but its model
## (as Factorio's 1.x exit sprite) faces back at its entrance, so it turns half way round.
## Factorio draws these with fewer pictures than directions (tools/models/space_sprites.py
## `pictures`): the crusher one per axis (south looks like north, west like east: a model each,
## FACING_MODELS), the foundry one
## for all four. The model turns only as far as the pictures do.
const PICTURES := {"crusher": 1, "foundry": 1, "burner-mining-drill": 1,
	"boiler": 1, "steam-engine": 1, "burner-generator": 1, "offshore-pump": 1,
	"pipe-to-ground": 1, "one-way-valve": 1, "overflow-valve": 1, "top-up-valve": 1,
	"burner-inserter": 1, "inserter": 1, "long-handed-inserter": 1, "fast-inserter": 1, "bulk-inserter": 1,
	"stack-inserter": 1, "pumpjack": 1, "chemical-plant": 1}
## Models drawn with a model per direction instead of turned (model_name): Factorio draws the
## burner drill's stand the same every way round, only its duct and fuel box move. The boiler's,
## steam engine's and offshore pump's directions are separate renders that one turned model
## can't match (tools/models/facings.py); the steam engine has one per axis (V and H). The
## pipe-to-ground's four pictures were rendered apart and don't turn into each other; a valve's
## picture is a square plate whatever its pipe's direction (tools/models/fluids.py, circuits.py).
## The inserters' four platform renders sit and size a little differently each (wube_recipes.py
## INSERTER_FITS). The pumpjack's beam is the same every way round, its ground pipes and motor
## routed anew for each; the chemical plant's four renders put its tanks, chimney and pipes in
## different places (tools/models/oil.py).
const FACING_MODELS := {"burner-mining-drill": ["", "-east", "-south", "-west"],
	"boiler": ["", "-east", "-south", "-west"], "offshore-pump": ["", "-east", "-south", "-west"],
	"steam-engine": ["", "-east", "", "-east"], "burner-generator": ["", "-east", "", "-east"],
	"pipe-to-ground": ["", "-east", "-south", "-west"],
	"one-way-valve": ["", "-east", "-south", "-west"],
	"overflow-valve": ["", "-east", "-south", "-west"],
	"top-up-valve": ["", "-east", "-south", "-west"],
	"burner-inserter": ["", "-east", "-south", "-west"], "inserter": ["", "-east", "-south", "-west"],
	"long-handed-inserter": ["", "-east", "-south", "-west"], "fast-inserter": ["", "-east", "-south", "-west"],
	"bulk-inserter": ["", "-east", "-south", "-west"], "stack-inserter": ["", "-east", "-south", "-west"],
	"pumpjack": ["", "-east", "-south", "-west"], "chemical-plant": ["", "-east", "-south", "-west"],
	"crusher": ["", "-east", "", "-east"]}
## True for a material set to Alpha Clip in Blender (glTF alphaMode MASK, which Godot imports as
## alpha scissor) or alpha hash: drawn cut out (FactorioClipShader).
static func clipped(material: Material) -> bool:
	var base := material as BaseMaterial3D
	return base != null and (base.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
		or base.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_HASH)


## True when a FACING_MODELS entity is drawn with one model turned to each direction, as any other:
## its north model comes from a pack that has no direction models of it (a modeller's, FUE5's: one
## model turned, so no copies are kept). A modeller makes one model; one who makes all four
## (`<name>-east`, `-south`, `-west`) gets those drawn unturned, as Placeholders' are. `pack`: the
## building's own (entity_pack), whose model it is if that pack has one.
static func single_model(proto_name: String, pack := "") -> bool:
	if not FACING_MODELS.has(proto_name):
		return false
	var name: String = MODEL_ALIASES.get(proto_name, proto_name)
	var suffix := "@" + pack if pack != "" else ""
	var base := _source(name + suffix)
	if base == "" and suffix != "":
		suffix = ""  # that pack hasn't it: the usual model, with the usual rule
		base = _source(name)
	var from := ModelPacks.pack_of(base)
	if base == "" or from.is_empty():
		return false
	var east := ""
	for sfx: String in FACING_MODELS[proto_name]:
		if sfx != "":
			east = _source(name + sfx + suffix)
			break
	if east == "":
		return true
	# A pack's direction models may lie anywhere in it, but not in another pack.
	return str(ModelPacks.pack_of(east).get("id", "")) != str(from["id"])


## Factorio draws each of a rail signal's 16 pictures about its own point (2.0 sets a signal
## beside the rail it guards, and each picture's housings sit where that direction puts them), so
## one model turned about the entity's position misses most of them. Per direction, the model's
## offset in its own frame before it is turned (tiles, x east, z south), fitted to each picture
## (tools/models/fit_cells.py --offsets).
const PLACEMENT_OFFSETS := {
	"rail-signal": [[0.048, -0.100], [-0.180, -0.050], [0.293, 0.035], [-0.112, -0.075],
		[0.263, -0.008], [-0.145, 0.035], [0.188, -0.117], [-0.220, 0.200],
		[0.013, 0.062], [-0.082, 0.258], [0.168, 0.077], [-0.050, 0.087],
		[0.095, 0.010], [-0.022, -0.030], [0.150, -0.100], [-0.027, -0.112]],
	"rail-chain-signal": [[0.193, 0.030], [-0.135, -0.015], [0.125, 0.025], [-0.052, 0.035],
		[0.125, 0.025], [-0.100, 0.000], [0.087, 0.050], [-0.238, 0.100],
		[0.157, 0.112], [-0.062, 0.130], [0.210, 0.115], [-0.075, 0.142],
		[0.127, 0.052], [-0.062, -0.012], [0.163, -0.100], [-0.065, 0.038]],
}


## The model's transform for an entity at `at` facing `dir`: turned by turn_dir (as
## Visuals.direction_yaw) and moved by its PLACEMENT_OFFSETS, if it has any. `flip` mirrors the build preview.
static func placed(proto_name: String, proto_type: String, dir: int, extra: Dictionary, at: Vector3, flip := Basis.IDENTITY) -> Transform3D:
	var turned := turn_dir(proto_type, dir, extra, proto_name)
	if MirroredModels.drawn(proto_name, extra):
		turned = MirroredModels.turn(dir, turned)
	var basis := Basis(Vector3.UP, Wire.direction_yaw(turned))
	var table: Array = PLACEMENT_OFFSETS.get(proto_name, [])
	if not table.is_empty():
		var o: Array = table[posmod(dir, table.size())]
		at += basis * (flip * Vector3(float(o[0]), 0.0, float(o[1])))
	if extra.has("el") and not elevated_old:
		at.y += ELEVATED_TRACK  # a signal on elevated rails
	return Transform3D(basis * flip, at)


static func turn_dir(proto_type: String, dir: int, extra := {}, proto_name := "") -> int:
	if PICTURES.has(proto_name) and not single_model(proto_name, entity_pack(extra)):
		return dir % (4 * int(PICTURES[proto_name]))
	if RAIL_TYPES.has(proto_type):
		return dir - dir % 4
	if (proto_type == "underground-belt" or proto_type == "linked-belt") and str(extra.get("u", "i")) == "o":
		return (dir + 8) % 16
	return dir


## Demolishers come as a head, segments and a tail, each its own prototype at its own scale
## (`small-demolisher`, `small-demolisher-segment-x0_545`, `big-demolisher-tail-x0_64`). They
## share three models made at the big demolisher's scale: [model name, scale], or [] for others.
const DEMOLISHER_SCALES := {"small-demolisher": 0.5, "medium-demolisher": 0.75, "big-demolisher": 1.0}


static func mover_model(proto_name: String) -> Array:
	if DEMOLISHER_SCALES.has(proto_name):
		return ["demolisher-head", DEMOLISHER_SCALES[proto_name]]
	for part in ["-segment-x", "-tail-x"]:
		var at := proto_name.find("-demolisher" + part)
		if at >= 0:
			var scale := proto_name.substr(at + ("-demolisher" + part).length()).replace("_", ".").to_float()
			if scale > 0.0:
				return ["demolisher-" + part.substr(1, part.length() - 3), scale]
	return []


## True for a model that may be an inserter's rig (model_rig.gd): any inserter prototype's.
static func rig_name(name: String) -> bool:
	return name.ends_with("inserter")


## An inserter model's arm rig once its model is ready (ready()): model_rig.gd build()'s numbers and
## "meshes", per ModelRig.Part its mesh or null; {} for a model without one.
static func rig_for(name: String) -> Dictionary:
	return _rigs.get(MODEL_ALIASES.get(name, name), {})


## A Load's rig with its parts' meshes made here (on the main thread, as every model's are).
static func _commit_rig(rig: Dictionary, name: String, arm: Dictionary = {}) -> Dictionary:
	var out: Dictionary = (rig["data"] as Dictionary).duplicate()
	# The simulation still owns hand positions. Only pincer closure changes.
	for field in arm:
		var key := "grip_angles" if field == "grip_scale" else "angles"
		if out.has(key):
			var values: Array = out[key].duplicate()
			for i in values.size():
				if values[i] != null:
					values[i] = float(values[i]) * float(arm[field])
			out[key] = values
	var meshes: Array = []
	for groups: Array in rig["parts"]:
		meshes.append(_commit_groups(groups) if not groups.is_empty() else null)
	out["meshes"] = meshes
	if not Switches.pipe_warm_complete():
		var lengths: Array = out["lengths"]
		var closes: Array = []
		for a in out["angles"]:
			closes.append("-" if a == null else "%.0f" % rad_to_deg(float(a)))
		print("[models] %s: an arm rig, shoulder %s, elbow %s, grip %s, arm %.3f + %.3f, turned %d degrees, pincers close %s degrees" % [
			name, out["shoulder"], out["elbow"], out["grip"], lengths[0], lengths[1], roundi(rad_to_deg(float(out["turn"]))), ", ".join(closes)])
	return out


## Mesh for an entity record: its variant model if there is one, else the prototype's (entity_models).
static func mesh_for_entity(proto_name: String, proto_type: String, extra: Dictionary, dir := 0) -> Mesh:
	for name: String in entity_models(proto_name, proto_type, extra, dir):
		var mesh := mesh_for(name)
		if mesh != null:
			return mesh
	return null


## entity_ready, mesh_for_entity and parts_for_entity in one: [ready, Mesh or null, parts], from one
## entity_models() call instead of three, kept per `generation` by the record's model names
## (`--resolve-memo=off`: each asked as before; only a ready answer is kept, so a model made outside
## poll() is never missed). perf-rd-world task 4a.
static var resolve_memo := Switches.on("--resolve-memo")
static var _resolved := {}  # "|"-joined entity_models() -> [true, Mesh or null, parts]
static var _resolved_gen := -1
const _NOT_READY := [false, null, []]


static func resolve_entity(proto_name: String, proto_type: String, extra: Dictionary, dir := 0) -> Array:
	if not resolve_memo:
		if not entity_ready(proto_name, proto_type, extra, dir):
			return _NOT_READY
		return [true, mesh_for_entity(proto_name, proto_type, extra, dir), parts_for_entity(proto_name, proto_type, extra, dir)]
	var names := entity_models(proto_name, proto_type, extra, dir)
	if _resolved_gen != generation:
		_resolved.clear()
		_resolved_gen = generation
	var key: String = names[0] if names.size() == 1 else "|".join(names)
	var hit: Variant = _resolved.get(key)
	if hit != null:
		return hit
	var drawn := ""
	for name: String in names:
		if not ready(name):
			return _NOT_READY
		if _cache[name] != null:
			drawn = name
			break
	var gen := generation
	var out: Array = [true, null, []]
	if drawn != "":
		out[1] = mesh_for(drawn)
		out[2] = parts_for(drawn)
	else:
		out[2] = parts_for(names[-1])
	if gen == generation and _resolved_gen == gen:
		_resolved[key] = out
	return out


## The moving parts drawn with an entity record's mesh (mesh_for_entity).
static func parts_for_entity(proto_name: String, proto_type: String, extra: Dictionary, dir := 0) -> Array:
	var names := entity_models(proto_name, proto_type, extra, dir)
	for name: String in names:
		if mesh_for(name) != null:
			return parts_for(name)
	return parts_for(names[-1])


## The moving parts of a model (AnimPart), empty when it has none or there is no model.
static func parts_for(name: String) -> Array:
	mesh_for(name)
	return _parts.get(name, [])


## Highest drawn Y of a loaded model (tiles), including moving parts and arm rigs; -1 if not loaded.
static func top_for(name: String) -> float:
	return float(_tops.get(name, -1.0))


## Tip (x, y, z) of the highest static chimney/exhaust cluster on `name`'s body mesh in north-facing
## model space; Vector3(0, -1, 0) if no static mesh is loaded yet.
static func stack_tip_for(name: String) -> Vector3:
	if _stack_tips.has(name):
		return _stack_tips[name] as Vector3
	var mesh: Mesh = _cache.get(name)
	if mesh == null:
		return Vector3(0.0, -1.0, 0.0)
	if not _chunk_build_nat_tried:
		_chunk_build_nat_tried = true
		if NativeLibrary.ensure() and ClassDB.class_exists(&"ChunkBuildNative"):
			_chunk_build_nat = ClassDB.instantiate(&"ChunkBuildNative")
	if _chunk_build_nat != null:
		var surf_verts: Array = []
		var sc := mesh.get_surface_count()
		for s in sc:
			var verts: PackedVector3Array = RenderReads.vertices(mesh, s)
			if not verts.is_empty():
				surf_verts.append(verts)
		var tip_nat: Vector3 = _chunk_build_nat.call(&"stack_tip", surf_verts)
		_stack_tips[name] = tip_nat
		return tip_nat
	var max_y := -INF
	for s in mesh.get_surface_count():
		var arrays := RenderReads.arrays(mesh, s)  # the CPU copy: no renderer read
		if arrays.size() <= Mesh.ARRAY_VERTEX:
			continue
		var verts: Variant = arrays[Mesh.ARRAY_VERTEX]
		if not (verts is PackedVector3Array):
			continue
		for v: Vector3 in (verts as PackedVector3Array):
			max_y = maxf(max_y, v.y)
	if max_y <= -1e8:
		_stack_tips[name] = Vector3(0.0, -1.0, 0.0)
		return Vector3(0.0, -1.0, 0.0)
	var thresh := max_y - 0.14
	var sum := Vector3.ZERO
	var count := 0
	var seed_xz := Vector2.ZERO
	var has_seed := false
	for s in mesh.get_surface_count():
		var arrays := RenderReads.arrays(mesh, s)  # the CPU copy: no renderer read
		if arrays.size() <= Mesh.ARRAY_VERTEX:
			continue
		var verts: Variant = arrays[Mesh.ARRAY_VERTEX]
		if not (verts is PackedVector3Array):
			continue
		for v: Vector3 in (verts as PackedVector3Array):
			if v.y < thresh:
				continue
			var xz := Vector2(v.x, v.z)
			if not has_seed:
				seed_xz = xz
				has_seed = true
			# Keep vertices belonging to the highest stack cluster so twin stacks don't average into air.
			if xz.distance_to(seed_xz) <= 0.65:
				sum += v
				count += 1
	var tip := Vector3(sum.x / float(count), max_y, sum.z / float(count)) if count > 0 else Vector3(0.0, max_y, 0.0)
	_stack_tips[name] = tip
	return tip


## Highest drawn Y of an entity record's loaded model (tiles), or -1 when no model is loaded.
static func top_for_entity(proto_name: String, proto_type: String, extra: Dictionary, dir := 0) -> float:
	for name: String in entity_models(proto_name, proto_type, extra, dir):
		var h := float(_tops.get(name, -1.0))
		if h > 0.0:
			return h
	return -1.0


## Stack/chimney tip (x, y, z) for an entity record's active loaded variant model in its local frame;
## Vector3(0, -1, 0) when no static mesh is loaded.
static func stack_tip_for_entity(proto_name: String, proto_type: String, extra: Dictionary, dir := 0) -> Vector3:
	for name: String in entity_models(proto_name, proto_type, extra, dir):
		var tip := stack_tip_for(name)
		if tip.y > 0.0:
			return tip
	return Vector3(0.0, -1.0, 0.0)


## Keep the full exhaust in the renderer's culling box. Frame the pack preview
## and position the in-world HUD using only the machinery.
static func body_box(mesh: Mesh) -> AABB:
	return mesh.get_meta(EXHAUST_META) if mesh.has_meta(EXHAUST_META) else mesh.get_aabb()


static func _model_top(mesh: Mesh, parts: Array, rig: Dictionary) -> float:
	var hi := body_box(mesh).end.y if mesh != null else -INF
	for part: AnimPart in parts:
		if part.mesh == null:
			continue
		var pt := part.top if part.top > -1e8 else part.mesh.get_aabb().end.y
		if part.slide.y > 0.0:
			pt += part.slide.y
		hi = maxf(hi, pt)
	if not rig.is_empty():
		var shoulder: Vector3 = rig.get("shoulder", Vector3.ZERO)
		var lengths: Array = rig.get("lengths", [])
		if not lengths.is_empty():
			hi = maxf(hi, shoulder.y + float(lengths[0]) + 0.15)
	return hi if hi > -1e8 else -1.0


## True when some of the mesh's surfaces glow only while the machine works (INSTANCE_CUSTOM.a).
static func glows(mesh: Mesh) -> bool:
	return _glowing.has(mesh)


## FX scans must not start a synchronous model load. A replacement model
## with no engine exhaust keeps the original spark emitter.
static func has_thruster_plume(extra: Dictionary) -> bool:
	for name: String in entity_models("thruster", "thruster", extra):
		var mesh: Mesh = _cache.get(name)
		if mesh != null:
			return mesh.has_meta(EXHAUST_META)
	return false


## Main-thread time spent making models the first time they are asked for, and how many (for
## --stutter-probe and tests).
static var load_usec := 0
static var loads := 0
static var _load_depth := 0
## The slowest of those: [ms, name, caller, its caller, how], for --stutter-probe. A release export
## has no script stack, so `how` says it anyway: "worker" (poll() finishing a worker's parse),
## "direct" (asked for straight away, parsed on a worker before) or "parsed here" (its .glb read on
## the main thread: a caller that didn't wait for ready()).
static var slowest: Array = []
static var _polling := false
static var _parsed_here := false


static func mesh_for(name: String) -> Mesh:
	if _cache.has(name):
		return _cache[name]
	var t0 := Time.get_ticks_usec()
	if _load_depth == 0:
		_parsed_here = false
	_load_depth += 1
	var mesh := _make(name)
	_load_depth -= 1
	if _load_depth == 0:
		var spent := Time.get_ticks_usec() - t0
		load_usec += spent
		loads += 1
		if spent > 2000:
			var stack := get_stack()
			var how := "parsed here" if _parsed_here else ("worker" if _polling else "direct")
			slowest.append([spent / 1000.0, name, stack[1] if stack.size() > 1 else {}, stack[2] if stack.size() > 2 else {}, how])
	return mesh


static var _mirror_jobs := {}  # marked model name -> [task id, the job's result (MirroredModels.work)]


## What MirroredModels.work needs for a model that is made: [each mesh's surfaces' arrays, each part's clip], the body
## first, then its moving parts; [] when there is nothing to mirror. The arrays are the library's kept copies, not
## copied again: they are only read.
static func _mirror_input(of: String) -> Array:
	var body := mesh_for(of) as ArrayMesh
	if body == null:
		return []
	var surfaces: Array = []
	var images: Array = []
	for m: ArrayMesh in [body] + _mirrored_parts(of).map(func(p: AnimPart) -> Mesh: return p.mesh):
		var kept: Array = m.get_meta(ModelLods.ARRAYS_META, [])
		surfaces.append(kept if kept.size() == m.get_surface_count() else _surfaces_of(m))
	for p: AnimPart in _mirrored_parts(of):
		images.append(p.bake.get("image"))
	return [surfaces, images]


## A model's moving parts that a flipped building has mirrored; an upright one Factorio draws the same whatever way
## the building stands.
static func _mirrored_parts(of: String) -> Array:
	return (_parts.get(of, []) as Array).filter(func(p: AnimPart) -> bool: return not p.upright and p.mesh is ArrayMesh)


## Starts a marked model's arithmetic on a job thread, or false when there is none to do.
static func _mirror_job(name: String) -> bool:
	if _mirror_jobs.has(name):
		return true
	var input := _mirror_input(MirroredModels.plain(name))
	if input.is_empty():
		return false
	var result := {}
	_mirror_jobs[name] = [JobPool.submit(MirroredModels.work.bind(input[0], input[1], result), JobPool.NEAR, "mirrored " + name), result]
	return true


## Makes the mirrored models whose jobs are done (poll()), at least one and no more once `until` (a ticks_usec time)
## has passed: each uploads a whole model; how many.
static func _finish_mirrored(until: int) -> int:
	var made := 0
	for name: String in _mirror_jobs.keys():
		if made > 0 and Time.get_ticks_usec() >= until:
			break
		if JobPool.is_done(_mirror_jobs[name][0]):
			mesh_for(name)
			made += 1
	return made


## A flipped building's copy of its model (mirrored_models.gd): the same name with MARK in it. From its job's result,
## or all of it here for a caller that didn't wait for ready().
static func _make_mirrored(name: String) -> Mesh:
	var of := MirroredModels.plain(name)
	var src := mesh_for(of)
	var job: Array = _mirror_jobs.get(name, [])
	_mirror_jobs.erase(name)
	var result := {}
	if not job.is_empty():
		JobPool.finish(job[0])
		result = job[1]
	var movers := _mirrored_parts(of)
	if not result.has("meshes") or (result["meshes"] as Array).size() != movers.size() + 1:
		var input := _mirror_input(of)
		if input.is_empty():
			_cache[name] = src
			_parts[name] = _parts.get(of, [])
			return src
		MirroredModels.work(input[0], input[1], result)
	var meshes: Array = result["meshes"]
	var mesh := MirroredModels.mesh_of(src as ArrayMesh, meshes[0], ModelLods.ARRAYS_META)
	if mesh.has_meta(ContactShade.META):
		mesh.set_meta(ContactShade.META, MirroredModels.feet(mesh.get_meta(ContactShade.META)))
	if mesh.has_meta(ContactShade.MASK_META) and not (mesh.get_meta(ContactShade.MASK_META) as Array).is_empty():
		var mask: Array = (mesh.get_meta(ContactShade.MASK_META) as Array).duplicate()
		mask.append(true)  # (its atlas slot is the model's own, laid mirrored: contact_shade.gd)
		mesh.set_meta(ContactShade.MASK_META, mask)
	var parts: Array = []
	var copy := func(m: Material) -> Material: return ModelLods.copy_material(m as ShaderMaterial) if m is ShaderMaterial else m
	for p: AnimPart in _parts.get(of, []):
		var at := movers.find(p)
		if at < 0:
			parts.append(p)
			continue
		var q := AnimPart.new()
		q.node_name = p.node_name
		q.silo_hole = p.silo_hole
		q.animation = p.animation
		q.kind = p.kind
		q.roller = p.roller
		q.bake = p.bake
		q.model = p.model
		q.source = p.source
		q.pivot = p.pivot
		q.axis = p.axis
		q.upright = p.upright
		q.slide = p.slide
		q.lit = p.lit
		q.top = p.top
		q.mesh = MirroredModels.mesh_of(p.mesh as ArrayMesh, meshes[at + 1], ModelLods.ARRAYS_META, copy)
		if glows(p.mesh):
			_glowing[q.mesh] = true
		MirroredModels.move_part(q, result["images"][at])
		parts.append(q)
	if glows(src):
		_glowing[mesh] = true
	_cache[name] = mesh
	_parts[name] = parts
	if _tops.has(of):
		_tops[name] = _tops[of]
	return mesh


static func _make(name: String) -> Mesh:
	if MirroredModels.is_marked(name):
		return _make_mirrored(name)
	if draws_sprite(name):
		_cache[name] = null  # the Factorio pack comes first: its picture's card (chunk_view.gd), no model
		_parts[name] = []
		_tops.erase(name)
		return null
	var alias := _alias_of(name)
	if alias != "":
		# A family taken from a chosen pack, or a building's pack without this model: drawn as that.
		var drawn := mesh_for(alias)
		_cache[name] = drawn
		_parts[name] = _parts.get(alias, [])
		if _rigs.has(alias):
			_rigs[name] = _rigs[alias]
		if _tops.has(alias):
			_tops[name] = _tops[alias]
		if _silo_holes.has(alias):
			_silo_holes[name] = _silo_holes[alias]
			silo_revision += 1
		return drawn
	var mesh: Mesh = null
	var parts: Array = []
	var file := file_of(name)  # what every rule by model name reads ("@pack" off)
	var source := _source(name)
	var built: Load = _built(name) if source.begins_with(GLTF_SOURCE) else null
	if built != null and not built.ok:
		if _other_source(name, built.path):
			return _make(name)
		built = null
	var root: Node = _load_scene(source.substr(SCENE_SOURCE.length())) if source.begins_with(SCENE_SOURCE) else null
	if root == null and built == null and MODEL_ALIASES.has(file):
		var other := str(MODEL_ALIASES[file]) + name.substr(file.length())
		mesh = mesh_for(other)
		_cache[name] = mesh
		_parts[name] = _parts.get(other, [])
		if _tops.has(other):
			_tops[name] = _tops[other]
		return mesh
	var silo_done := false  # (its pit and masks done by _tail's steps)
	var scene_lamp: Array = []  # a res:// drill's lamp pieces (a read model keeps its own: Load.lamp)
	var own := built != null or root != null  # (not a higher tier's copy of the base, which has the base's tone)
	if built != null:
		_tail(name, built, 0)  # what steps haven't done yet, here (all of it with --model-make=whole)
		mesh = built.tail["mesh"]
		parts = built.tail["parts"]
		silo_done = int(built.tail["at"]) == TAIL_DONE and built.tail.has("hole")
	elif root != null:
		var scene_path := source.substr(SCENE_SOURCE.length())
		var overrides := ModelPacks.animation_profile(scene_path, file)
		if file.ends_with("mining-drill"):
			_scene_lamp(root, Transform3D.IDENTITY, scene_lamp)
		mesh = _flatten(root, parts, ModelPacks.pbr(scene_path), overrides.get("nodes", {}))
		root.free()
		mesh = _prepared(mesh, parts, file, source, null)
	if mesh == null:
		mesh = _tier_variant(name)
		var base := _tier_base(name)
		parts = _parts.get(base, [])
		if mesh != null:
			built = null
			source = _source(base)
	if mesh != null:
		if file == "rocket-silo":
			var hole_spec: Vector3 = built.tail["hole"] if silo_done else _compute_silo_hole_spec(parts)
			_silo_holes[name] = hole_spec
			silo_revision += 1
			for part: AnimPart in parts:
				part.silo_hole = hole_spec
			if rocket_vfx_enhanced and mesh is ArrayMesh and not silo_done:
				mesh = _strip_silo_pit_cap(mesh as ArrayMesh, hole_spec)
				var s_mask := ContactShade.silo_mask_of(mesh as ArrayMesh, hole_spec)
				if not s_mask.is_empty():
					mesh.set_meta(ContactShade.MASK_META, ContactShade.commit_mask(s_mask))
				var s_feet := ContactShade.silo_feet_of(mesh as ArrayMesh, hole_spec)
				if not s_feet.is_empty():
					mesh.set_meta(ContactShade.META, s_feet)
		var profile := built.profile if built != null else ModelPacks.animation_profile(source, file)
		if own:
			ModelTones.prepare(mesh, parts, _rigs.get(name, {}), source, file)
		_setup_belt(mesh as ArrayMesh, file, profile.get("belt", {}))
		NatureLooks.prepare(mesh, file, str(_drawing_pack_of(file).get("id", "")) == ModelPacks.LAST_ID)
		if is_wet_rock(file):
			_mark_wet_rock(mesh as ArrayMesh)
		BurnerFx.prepare(mesh, file)  # a modeller's glowing burner inserter: its coals' heat
		for i in mesh.get_surface_count():
			var material := mesh.surface_get_material(i) as ShaderMaterial
			if material == null:
				continue
			if material.shader == ThrusterPlumeShader:
				var bounds := AABB()
				var kept: Array = mesh.get_meta(ModelLods.ARRAYS_META, [])
				for j in mesh.get_surface_count():
					if mesh.surface_get_material(j) != material:
						var arrays: Array = kept[j] if j < kept.size() else ModelLods.arrays_of(mesh, j)
						var points: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
						for point: Vector3 in points:
							bounds = bounds.expand(point)
				mesh.set_meta(EXHAUST_META, bounds)
				# The smoke extends past the authored flame, including at chunk edges.
				mesh.custom_aabb = mesh.get_aabb().merge(THRUSTER_SMOKE_BOUNDS)
			var rig_mode: Variant = material.get_shader_parameter("rig_mode")
			if material.get_shader_parameter("activity_glow") or (rig_mode != null and int(rig_mode) == 2):
				_glowing[mesh] = true
	if mesh != null and (file in ModelLods.SEAM_MODELS or file in ModelLods.PART_MODELS) \
			and str(_drawing_pack_of(name).get("id", "")) == "builtin:placeholders":
		ModelLods.mark_own(file, mesh, parts)
	if mesh != null:
		var pieces := built.lamp if built != null else scene_lamp
		if not pieces.is_empty():
			mesh.set_meta(LAMP_META, _lamp_arrays(pieces))
	_cache[name] = mesh
	_parts[name] = parts
	var top := _model_top(mesh, parts, _rigs.get(name, {}))
	if top > 0.0:
		_tops[name] = top
	else:
		_tops.erase(name)
	return mesh


## Creatures' tiers made (CreatureModels.prepare: scaled and tinted, limbs moving in the shader) and the
## moving parts told whose they are, their materials given animated copies (_mark_animated) unless the
## steps did that already (`built`'s pre_marked).
static func _prepared(mesh: Mesh, parts: Array, file: String, source: String, built: Load) -> Mesh:
	var profile := built.profile if built != null else ModelPacks.animation_profile(source, file)
	mesh = CreatureModels.prepare(mesh as ArrayMesh, file, profile.get("gait", {}))
	if mesh != null:
		for part: AnimPart in parts:
			part.model = file
			part.source = source.substr(source.find(":") + 1)
			part.slide = MODEL_SLIDES.get(file, {}).get(part.kind, part.slide)
			if not profile.is_empty():
				_apply_motion(part, profile)
			if built == null or not built.pre_marked.has(part.mesh):
				_mark_animated(part.mesh as ArrayMesh)
	return mesh


static func _apply_motion(part: AnimPart, profile: Dictionary) -> void:
	var spec := ModelPacks.Motion.part_for(profile, part.kind, part.node_name)
	if spec.is_empty():
		return
	part.animation = spec
	if part.kind == "baked":
		return  # Joint matrices use the original model coordinates.
	if spec.has("pivot"):
		part.pivot.origin = spec["pivot"]
	part.axis = spec.get("axis", part.axis)
	part.slide = spec.get("slide", Vector3.ZERO if spec.get("mode") == "spin" else part.slide)
	part.upright = spec.get("upright", part.upright)
	if spec.get("mode", "default") in ["still", "cycle", "spin", "hatch"]:
		part.lit = false


## The steps of a read model's make after its surfaces and parts (Load.staged()), each its own step:
## TAIL_ASSEMBLE its mesh, parts and arm rig put together and prepared (_prepared); then, for the rocket
## silo with --rocket-vfx: TAIL_SILO its pit's cap cut (and the hole's size), TAIL_MASK its contact map
## worked out on the job pool (13-17 ms of arrays), TAIL_FEET the map and its feet put on the mesh.
## _make's own last part (belts, looks, the cache) is the last step (mesh_for). `deadline` as _stage's;
## 0 (from _make): everything left, but the silo's steps only if they had begun (else _make does them, as
## before). True when it is through.
const TAIL_ASSEMBLE := 0
const TAIL_SILO := 1
const TAIL_MASK := 2
const TAIL_FEET := 3
const TAIL_DONE := 9


static func _tail(name: String, load: Load, deadline: int, at_least_one := false) -> bool:
	if load.tail.is_empty():
		load.tail = {"at": TAIL_ASSEMBLE}
	var steps := 0
	while int(load.tail["at"]) != TAIL_DONE:
		var at := int(load.tail["at"])
		if deadline > 0 and (steps > 0 or not at_least_one) and Time.get_ticks_usec() >= deadline:
			return false
		if deadline == 0 and at == TAIL_SILO:
			return true  # (not begun: _make cuts the pit as before)
		var t0 := Time.get_ticks_usec()
		var file := file_of(name)
		if at == TAIL_ASSEMBLE:
			var parts: Array = []
			var mesh := _commit_load(load, parts)
			_note_step(name, "assemble commit", t0)
			var t_r := Time.get_ticks_usec()
			if not load.rig.is_empty():
				_rigs[name] = _commit_rig(load.rig, name, load.profile.get("arm", {}))
			_note_step(name, "assemble rig", t_r)
			t_r = Time.get_ticks_usec()
			var prepared := _prepared(mesh, parts, file, _source(name), load)
			_note_step(name, "assemble prepared", t_r)
			load.tail["mesh"] = prepared
			load.tail["parts"] = parts
			var silo := prepared is ArrayMesh and file == "rocket-silo" and rocket_vfx_enhanced and deadline > 0
			load.tail["at"] = TAIL_SILO if silo else TAIL_DONE
		elif at == TAIL_SILO:
			var hole := _compute_silo_hole_spec(load.tail["parts"])
			load.tail["hole"] = hole
			load.tail["mesh"] = _strip_silo_pit_cap(load.tail["mesh"] as ArrayMesh, hole)
			load.tail["at"] = TAIL_MASK
		elif at == TAIL_MASK:
			# Pure arrays work on a job thread: the stripped mesh is this make's own (nobody else has it
			# until the cache does), only read by the job; the job is released here once done.
			var cell: Array = []
			load.tail["mask"] = cell
			load.tail["mask_job"] = JobPool.submit(_silo_mask_job.bind(cell, load.tail["mesh"], load.tail["hole"]),
				JobPool.NEAR, "silo mask " + name)
			load.tail["at"] = TAIL_FEET
		elif at == TAIL_FEET:
			var job := int(load.tail["mask_job"])
			if deadline > 0 and not JobPool.is_done(job):
				return false  # (its job still runs: a later frame looks again)
			JobPool.finish(job)
			load.tail.erase("mask_job")
			var mesh: ArrayMesh = load.tail["mesh"]
			var cell: Array = load.tail["mask"]
			var s_mask: Array = cell[0] if not cell.is_empty() else []
			if not s_mask.is_empty():
				mesh.set_meta(ContactShade.MASK_META, ContactShade.commit_mask(s_mask))
			var hole: Vector3 = load.tail["hole"]
			var s_feet := ContactShade.silo_feet_of(mesh, hole)
			if not s_feet.is_empty():
				mesh.set_meta(ContactShade.META, s_feet)
			load.tail["at"] = TAIL_DONE
		steps += 1
		make_step_count += 1
		make_step_max_usec = maxi(make_step_max_usec, Time.get_ticks_usec() - t0)
		if at != TAIL_ASSEMBLE:
			_note_step(name, "tail %d" % at, t0)
	return true


static func _silo_mask_job(out: Array, mesh: ArrayMesh, hole: Vector3) -> void:
	out.append(ContactShade.silo_mask_of(mesh, hole))


## The base tier's model name for a higher tier without its own model, or "".
static func _tier_base(name: String) -> String:
	for table in [TIER_TINTS, WHOLE_TINTS]:
		for prefix in table:
			if name.begins_with(prefix):
				return str(table[prefix][0]) + name.substr(prefix.length())
	return ""


## Belt surfaces move the way items travel at the tier's speed: the shader scrolls Factorio's
## slats along the belt (belt_speed; belt_shape follows the curves' arcs).
static func _setup_belt(mesh: ArrayMesh, name: String, motion: Dictionary = {}) -> void:
	if mesh == null:
		return
	var speed := BELT_SPEED
	for prefix in BELT_SPEEDS:
		if name.begins_with(prefix):
			speed = BELT_SPEEDS[prefix]
	var chevron := BELT_CHEVRON
	for prefix in BELT_CHEVRONS:
		if name.begins_with(prefix):
			chevron = BELT_CHEVRONS[prefix]
	var chevron_period := BELT_CHEVRON_PERIOD
	for prefix in BELT_CHEVRON_PERIODS:
		if name.begins_with(prefix):
			chevron_period = BELT_CHEVRON_PERIODS[prefix]
	if not motion.is_empty():
		speed *= float(motion.get("speed", 1.0))
		chevron_period = float(motion.get("chevron_period", chevron_period))
	# An underground exit's model faces back at its entrance (turn_dir turns it round), so its
	# belt runs the other way, south in model space.
	if name.ends_with("-output"):
		speed = -speed
	var shape := 0
	if name.ends_with("-curve-left"):
		shape = 1
	elif name.ends_with("-curve-right"):
		shape = 2
	var pick := func(m: ShaderMaterial) -> bool: return m.resource_name.to_lower().contains(BELT_MATERIAL)
	var scroll := _belt_uv_scroll(mesh, shape, name.ends_with("-start") or name.ends_with("-end"))
	var change := func(m: ShaderMaterial) -> void:
		m.set_shader_parameter("belt_speed", speed)
		m.set_shader_parameter("belt_shape", shape)
		m.set_shader_parameter("belt_chevron", chevron)
		m.set_shader_parameter("belt_chevron_period", chevron_period)
		m.set_shader_parameter("belt_uv_scroll", scroll)
	edit_materials(mesh, pick, change)
	# The space under the top run (the return strip, the rollers) is a covered space: shaded in every
	# material of the model (belt_return.gd cover). A line's end pieces wrap the belt round the roller: none.
	if not (name.ends_with("-start") or name.ends_with("-end")):
		var all: Array = mesh.get_meta(ModelLods.ARRAYS_META, [])
		for i in mesh.get_surface_count():
			var m := mesh.surface_get_material(i) as ShaderMaterial
			if m == null or i >= all.size() or not m.resource_name.to_lower().contains(BELT_MATERIAL) \
					or m.get_shader_parameter("use_albedo_tex") != true:
				continue
			var cover := BeltReturn.cover(all[i], shape)
			if cover.w > 0.0:
				var set_cover := func(mm: ShaderMaterial) -> void:
					mm.set_shader_parameter("belt_cover", cover)
					mm.set_shader_parameter("belt_shape", shape)
				edit_materials(mesh, func(_mm: ShaderMaterial) -> bool: return true, set_cover)
			break
	_attach_belt_reactive(mesh)


## How a textured belt surface's UVs change per tile along the belt (a least-squares fit of U and V
## against the distance along it: -z, or a curve's arc, as the shader's belt_coords), so the shader
## scrolls the texture the way the modeller laid it out. Zero without a textured belt surface.
## Only the part facing up is fitted: a surface that wraps round under the belt runs back the other
## way underneath, and fitting both cancelled to nothing (the belt stood still).
## The fit is of the CPU arrays, which leave the return run drawn under the belt out (BeltReturn): its
## inner side looks up and runs the other way too.
static func _belt_uv_scroll(mesh: ArrayMesh, shape: int, runs_east := false) -> Vector2:
	var all: Array = mesh.get_meta(ModelLods.ARRAYS_META, [])
	for i in mesh.get_surface_count():
		var m := mesh.surface_get_material(i) as ShaderMaterial
		if m == null or not m.resource_name.to_lower().contains(BELT_MATERIAL) or m.get_shader_parameter("use_albedo_tex") != true:
			continue
		if i >= all.size():
			continue
		var fit := BeltReturn.uv_fit(all[i], shape, runs_east)
		if fit != Vector2.ZERO:
			return _clean_scroll(fit)
	return Vector2.ZERO


## A fit as the modeller laid the texture out: a texture runs along one axis, so a small share of the
## other is the fit's noise (a curve's uneven vertices gave V 0.003 a tile), which crept the rows
## sideways for good: within seconds the far edge of the texture wrapped in along a curve's inner
## edge, a fan of its small plates. Each axis is then a whole number of eighths of a repeat a tile,
## so a line's straights, curves and ends scroll at one speed (1.0, 0.9993 and 1.023 drifted apart).
static func _clean_scroll(fit: Vector2) -> Vector2:
	var noise := maxf(absf(fit.x), absf(fit.y)) * 0.1
	var out := Vector2.ZERO
	for axis in 2:
		if absf(fit[axis]) > noise:
			var snapped := snappedf(fit[axis], 0.125)
			out[axis] = snapped if snapped != 0.0 else fit[axis]
	return out


## A moving part's materials take the entity's position and direction from INSTANCE_CUSTOM,
## since the part's own transform turns.
static func _mark_animated(mesh: ArrayMesh) -> void:
	for i in mesh.get_surface_count():
		var material := mesh.surface_get_material(i) as ShaderMaterial
		if material != null:
			var copy := ModelLods.copy_material(material)
			copy.set_shader_parameter("animated", true)
			mesh.surface_set_material(i, copy)


## A higher tier without its own model: the base tier's mesh with the tier colour swapped in.
static func _tier_variant(name: String) -> Mesh:
	for prefix in TIER_TINTS:
		if name.begins_with(prefix):
			var entry: Array = TIER_TINTS[prefix]
			var base_name := str(entry[0]) + name.substr(prefix.length())
			var base := mesh_for(base_name)
			if base is ArrayMesh:
				if str(entry[0]) in STEEL_FRAMES:
					return _copy(base as ArrayMesh)
				return _tinted(base as ArrayMesh, entry[1])
	for prefix in WHOLE_TINTS:
		if name.begins_with(prefix):
			var whole: Array = WHOLE_TINTS[prefix]
			var model := mesh_for(str(whole[0]) + name.substr(prefix.length()))
			if model is ArrayMesh:
				var out := _copy(model as ArrayMesh)
				for i in out.get_surface_count():
					var material := out.surface_get_material(i) as ShaderMaterial
					if material != null:
						# The model's own uniform: on a merged material as on any other.
						var tinted := ModelLods.copy_material(material)
						var toned: Variant = material.get_shader_parameter("model_tint")  # (the pack's tone: model_tones.gd)
						tinted.set_shader_parameter("model_tint", ((toned as Color).srgb_to_linear() * (whole[1] as Color).srgb_to_linear()).linear_to_srgb()
							if toned is Color and toned != Color.WHITE else whole[1])
						out.surface_set_material(i, tinted)
				return out
	return null


static func _tinted(base: ArrayMesh, color: Color) -> ArrayMesh:
	var out := _copy(base)
	var pick := func(m: ShaderMaterial) -> bool: return m.resource_name == TIER_MATERIAL
	var change := func(m: ShaderMaterial) -> void:
		var alpha: Color = m.get_shader_parameter("albedo")
		m.set_shader_parameter("albedo", Color(color, alpha.a))
		m.set_shader_parameter("part_colors", false)  # the part colours show the base tier's colour
	edit_materials(out, pick, change)
	return out


## A copy of a model with the same surfaces and materials, made from its arrays on the CPU
## (ModelLods.arrays_of): Resource.duplicate() reads an ArrayMesh's surfaces back from the GPU. A belt's
## return run (BeltReturn), which the CPU arrays leave out, is drawn on the copy too.
static func _copy(base: ArrayMesh) -> ArrayMesh:
	var out := ArrayMesh.new()
	var kept: Array = []
	var returns: Array = base.get_meta(BeltReturn.META, [])
	for i in base.get_surface_count():
		var arrays := ModelLods.arrays_of(base, i)
		var ret: Variant = returns[i] if i < returns.size() else null
		out.add_surface_from_arrays(base.surface_get_primitive_type(i), BeltReturn.joined(arrays, ret) if ret != null else arrays, [], {},
			base.surface_get_format(i) & ModelLods.CUSTOM_FORMATS)
		out.surface_set_material(i, base.surface_get_material(i))
		out.surface_set_name(i, base.surface_get_name(i))
		kept.append(arrays)
	out.set_meta(ModelLods.ARRAYS_META, kept)
	if not returns.is_empty():
		out.set_meta(BeltReturn.META, returns)
	if base.has_meta(ContactShade.META):
		out.set_meta(ContactShade.META, base.get_meta(ContactShade.META))
	if base.has_meta(ContactShade.MASK_META):
		out.set_meta(ContactShade.MASK_META, base.get_meta(ContactShade.MASK_META))
	return out


# --- Loading on worker threads ------------------------------------------------------------------
## A model's first appearance cost 20-250 ms on the main thread (D6): loading the imported scene, then
## SurfaceTool reading every mesh back from the GPU to merge it. Now its .glb is parsed and merged on
## a worker thread (Load: CPU arrays only, nothing touches the GPU), and the main thread only makes
## the ArrayMesh and its materials (poll(), within its slice of the frame: frame_budget.gd, `models`). Chunks, ghosts and movers ask
## with ready() and draw nothing of a model until it is; mesh_for() still answers at once for
## everything else, finishing (or doing) the work there. An exported game ships the .glb files too
## (addons/zenith_export); only an imported scene without its .glb loads the old way (SCENE_SOURCE).
const GLTF_SOURCE := "gltf:"
const SCENE_SOURCE := "scene:"
## Models parsed at once (terrain meshing and LODs share the worker pool).
const LOAD_JOBS := 3
## Raised while the join's loading screen is up (world.gd set_joining): nothing else is drawn then.
static var load_jobs := LOAD_JOBS
## --model-load-mb=<MB>: models read at once hold at most this many MB of .glb files between them (one
## alone may be larger; a file is held in memory whole while read, with its pictures decoded); 0: no
## bound, only load_jobs, as before.
const LOAD_MB := 512
static var load_bytes := _load_mb() << 20
static var _pruned_at := 0  # ModelTextures.cache_writes when the disk cache was last pruned
static var _prune_task := -1  # the disk cache's trim on a worker (waited for once done)


## Quit: the disk cache's trim, if one is still on a worker, told to stop and waited for (files only: it never needs
## the main thread). One cut short is made again once models settle, in this start or the next that adds pictures.
static func wait_prune() -> void:
	ModelPacks.size_wait()
	if _prune_task >= 0:
		if not JobPool.is_done(_prune_task):
			_pruned_at = -1
		ModelTextures.prune_stop = true
		JobPool.finish(_prune_task)
		ModelTextures.prune_stop = false
		_prune_task = -1
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const JobCrumbs := preload("res://scripts/debug/job_crumbs.gd")
static var _sources := {}  # name -> GLTF_SOURCE + path, SCENE_SOURCE + path, or ""
static var _jobs := {}  # name -> [task id (-1 while queued), Load]
static var _job_order: Array[String] = []
## Goes up whenever models become ready, so whatever skipped them can be drawn again.
static var generation := 0
## Goes up only when a model's placement can change without ModelPacks.version (choices_changed, the packs' zips in):
## what reads only placed()/turn_dir() (inserter_arms.gd's _bind, --arm-bind-layout) needn't redo it as models finish.
static var layout_generation := 0
## The process frame poll() last ran in (model_preview.gd polls when no world does: the main menu).
static var polled_frame := -1


## A model's .glb read and merged on a worker thread: per surface [keys, arrays, custom formats],
## a key = [imported material, has COLOR, UV2, CUSTOM0, glow style, has CUSTOM1] as _factorio()
## takes them; and per moving part [node name, pivot, its surfaces]. Pure CPU work. A surface has
## more than one key when the materials of one shader were merged into it (combined()): CUSTOM2.r
## is then each vertex's key, its row of the merged material (material_rows.gd).
class Load:
	var path := ""
	var turret_mask: Image
	var profile: Dictionary = {}  # Snapshot on the main thread before the job starts.
	var ok := false
	var groups: Array = []
	var parts: Array = []
	var lamp: Array = []  # [[arrays, transform]]: a drill's status lamp (LAMP_MATERIALS)
	## On (Settings > Graphics > Merged materials): a surface per shader; off, a surface per material.
	var combine := true
	## From a modeller's folder (models/, --models=): its vertex colours are Blender's own unless it
	## has Zenith's baked layout (a second UV map beside them), so they aren't read as weathering.
	var modeller := false
	## From a pack whose pack.json says "shading": "pbr" (model_packs.gd shading()): its textured materials
	## are drawn as their files say (PACK_PBR_META).
	var pbr := false
	## A "pbr" pack's materials without a base colour picture take its path too: their factors as the file says, no
	## weathering, no part colours, never merged (pbr-standard step 2), while packs' own shading is on when the model
	## loads (Looks.packs_shade: a change in Settings reaches them when they next load). --pbr-untextured=off: only
	## pictured ones, as in 0.2.2 (Zenith's material classes by name for the rest).
	static var pbr_all := Switches.on("--pbr-untextured")
	## --model-read-once=off: Godot's reader, the pictures and a baked animation each read the .glb from
	## disk again, as before; on, it is read once and handed to all three (model_textures.gd read_glb).
	static var read_once := Switches.on("--model-read-once")
	## The format bits of CUSTOM0 and CUSTOM1 (the baked views and part colours).
	const CUSTOM_KEEP := (Mesh.ARRAY_FORMAT_CUSTOM_MASK << Mesh.ARRAY_FORMAT_CUSTOM_BASE) \
		| (Mesh.ARRAY_FORMAT_CUSTOM_MASK << (Mesh.ARRAY_FORMAT_CUSTOM_BASE + Mesh.ARRAY_FORMAT_CUSTOM_BITS)) \
		| (Mesh.ARRAY_FORMAT_CUSTOM_MASK << (Mesh.ARRAY_FORMAT_CUSTOM_BASE + 3 * Mesh.ARRAY_FORMAT_CUSTOM_BITS))
	## A baked part's CUSTOM3 (each vertex's bones and weights, model_skin.gd pack()).
	const CUSTOM3_FLAGS := Mesh.ARRAY_CUSTOM_RGBA_FLOAT << (Mesh.ARRAY_FORMAT_CUSTOM_BASE + 3 * Mesh.ARRAY_FORMAT_CUSTOM_BITS)
	var _driven := false  # _walk is inside a part the vehicle's driving moves (VehicleKinds.driven)
	## The model's baked animation, if it has one that moves (model_skin.gd).
	var bake := {}
	var baked_tops := {}  # part index -> ModelSkin.peak_y across the action's frames
	## An inserter's model: a skin rigged as an inserter arm is cut into parts for inserter_arms.gd
	## (model_rig.gd) instead of drawn whole.
	var rig_wanted := false
	## Then {"data": model_rig.gd build()'s numbers, "parts": per ModelRig.Part its groups or []}.
	var rig := {}
	var _rig_cut := []  # [split(), the skinned node's transform, its key]
	## Its feet on the ground (contact_shade.gd feet_of(), for the rim round them).
	var contact: Array = []
	## Its contact map (contact_shade.gd mask_of(): its own parts near the ground; [] floating or --contact-shape=box),
	## and the microseconds it took (the cost probe).
	var contact_mask: Array = []
	var mask_usec := 0
	## Whether it gets one (ContactShade.mask_wanted: not rails, trees...), and its joined variant (join_wanted).
	var contact_wanted := true
	var contact_joins := true
	## A belt model's shape for its return run (BeltReturn.shape_for; -1: none wanted), and per group the
	## return drawn after it (null: none; empty when no group has one).
	var belt_shape := -1
	var returns: Array = []
	## A belt-family model: its side plates' open ends are capped (BeltCaps), `caps` of them.
	var belt_caps := false
	var caps := 0
	## A windowed pipe model: hollow single-sided walls get inward faces (PipeInsides).
	var pipe_insides := false
	var insides := 0
	## Its make on the main thread in steps (--model-make, _stage()): the next of its groups and parts'
	## to commit, the mesh committed so far with its kept arrays, each part's mesh (null: none), and the
	## part meshes whose materials _mark_animated already copied.
	var staged_groups := 0
	var staged_parts := 0
	var staged_part_group := 0
	var pre_mesh: ArrayMesh = null
	var pre_kept: Array = []
	var pre_part_mesh: ArrayMesh = null
	var pre_part_kept: Array = []
	var pre_parts: Array = []
	var pre_marked := {}
	## Then the steps after them (_tail): {"at": the next, "mesh", "parts", the silo's "hole", "mask", "mask_job"}.
	var tail := {}

	## True once every group and part is committed (_stage()).
	func staged() -> bool:
		return staged_groups >= groups.size() and staged_parts >= parts.size()

	func run() -> void:
		var got := read_model(path, modeller)
		var state: GLTFState = got["state"]
		JobCrumbs.at("its shapes")
		if state != null and not Workers.quitting:  # (a closing program needs none of what follows)
			if not state.get_skins().is_empty() or not state.get_animations().is_empty():
				bake = ModelSkin.bake(path, got["read"] if read_once else {}, profile.get("clips", []))
			got.clear()
			if bake.has("action_clip"):
				var mask_path := path.get_base_dir().path_join("Gun_Turret_Mask.webp")
				if FileAccess.file_exists(mask_path):
					turret_mask = Image.load_from_file(mask_path)
					if turret_mask != null and not turret_mask.is_empty():
						turret_mask.convert(Image.FORMAT_L8)
						turret_mask.generate_mipmaps()
			var nodes := state.get_nodes()
			var meshes := state.get_meshes()
			var tools := {}
			var order: Array = []
			for r in state.root_nodes:
				_walk(nodes, meshes, r, Transform3D.IDENTITY, tools, order, true, "")
			# Each material is a surface of one rig. Advance its state only once per frame.
			if bake.has("action_clip") and parts.size() > 1:
				var surfaces: Array = []
				for p: Array in parts:
					if p[0] != BAKED_NODE:
						bake.erase("action_clip")
						break
					surfaces.append_array(p[2])
				if bake.has("action_clip"):
					parts.clear()
					parts.append([BAKED_NODE, Transform3D.IDENTITY, surfaces])
			var turn := _finish_rig(tools, order)
			groups = combined(merged(tools, order), combine)
			for p: Array in parts:
				p[2] = combined(p[2], combine)
			if turn != 0.0:
				# The rig faced another way than north: the whole model is turned with its arm.
				var yaw := Transform3D(Basis(Vector3.UP, turn), Vector3.ZERO)
				for g: Array in groups:
					_turn_arrays(g[1], yaw.basis)
				for p: Array in parts:
					p[1] = yaw * (p[1] as Transform3D)
					for g: Array in p[2]:
						_turn_arrays(g[1], yaw.basis)
			if belt_caps:
				for g: Array in groups:
					caps += BeltCaps.cap(g[1])
				for p: Array in parts:
					for g: Array in p[2]:
						caps += BeltCaps.cap(g[1])
			if bake.get("animated", false):
				for i in parts.size():
					var p: Array = parts[i]
					if str(p[0]) == BAKED_NODE:
						var py := ModelSkin.peak_y(bake, p[2])
						if py > -1e8:
							baked_tops[i] = py
						if path.contains("mining-drill") or path.contains("drill"):
							bake["drill_down"] = ModelSkin.drill_down_frames(bake, p[2])
			if pipe_insides:
				insides = PipeInsides.add_to_groups(groups)
			returns = BeltReturn.for_groups(groups, belt_shape)
			contact = ContactShade.feet_of(groups)
			if contact_wanted and not ContactShade.box_shape:
				var t_mask := Time.get_ticks_usec()
				contact_mask = ContactShade.mask_of(groups, parts, contact_joins)
				mask_usec = Time.get_ticks_usec() - t_mask
			ok = true

	## The rig's parts and numbers from the cut skinned surface (model_rig.gd), into `rig`; returns the
	## yaw it turned them by. When the rig can't be solved the arm's triangles join the static model.
	func _finish_rig(tools: Dictionary, order: Array) -> float:
		if _rig_cut.is_empty():
			return 0.0
		var cut: Dictionary = _rig_cut[0]
		var xform: Transform3D = _rig_cut[1]
		var at: Array = _rig_cut[2]
		var roles: PackedInt32Array = _rig_cut[3]
		var base_points := PackedVector3Array()
		if cut["base"] != null:
			base_points = xform * (cut["base"][Mesh.ARRAY_VERTEX] as PackedVector3Array)
		var cut_parts: Array = cut["parts"]
		var kept: Array = []
		for a in cut_parts:
			kept.append((a as Array).duplicate(true) if a != null else null)
		var data := ModelRig.build(cut_parts, base_points, xform, bake, roles)
		if data.is_empty():
			for a in kept:
				if a != null:
					if not tools.has(at):
						tools[at] = []
						order.append(at)
					(tools[at] as Array).append([a, Transform3D.IDENTITY])
			return 0.0
		var out: Array = []
		for a in cut_parts:
			out.append(combined(merged({at: [[a, Transform3D.IDENTITY]]}, [at]), combine) if a != null else [])
		rig = {"data": data, "parts": out}
		return float(data["turn"])

	static func _turn_arrays(arrays: Array, basis: Basis) -> void:
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		for v in verts.size():
			verts[v] = basis * verts[v]
		arrays[Mesh.ARRAY_VERTEX] = verts
		if arrays[Mesh.ARRAY_NORMAL] is PackedVector3Array:
			var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
			for v in normals.size():
				normals[v] = basis * normals[v]
			arrays[Mesh.ARRAY_NORMAL] = normals

	## A skinned surface split by its bones: [the triangles on bones that never move (the body), the
	## rest (the baked part, its bones and weights in CUSTOM3)], either null when empty. Neither keeps
	## the skin's arrays.
	func _split_baked(arrays: Array) -> Array:
		var bones: PackedInt32Array = arrays[Mesh.ARRAY_BONES]
		var weights: PackedFloat32Array = arrays[Mesh.ARRAY_WEIGHTS]
		var count := (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
		if bones.size() != count * 4:
			return [arrays, null]  # 8 bones a vertex: left still
		var moving := PackedByteArray()
		moving.resize(count)
		for v in count:
			moving[v] = 1 if ModelSkin.moves(bake, bones, weights, v) else 0
		var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
		var still := PackedInt32Array()
		var moved := PackedInt32Array()
		for t in range(0, idx.size(), 3):
			var m := moving[idx[t]] == 1 or moving[idx[t + 1]] == 1 or moving[idx[t + 2]] == 1
			if m:
				moved.append_array([idx[t], idx[t + 1], idx[t + 2]])
			else:
				still.append_array([idx[t], idx[t + 1], idx[t + 2]])
		var body: Variant = null
		var part: Variant = null
		if not still.is_empty():
			# A deep copy: posing changes the vertex arrays in place, and the moving part keeps the stored ones.
			body = arrays.duplicate(true)
			body[Mesh.ARRAY_INDEX] = still
			ModelSkin.pose(body, bake["rest"])
			body[Mesh.ARRAY_BONES] = null
			body[Mesh.ARRAY_WEIGHTS] = null
		if not moved.is_empty():
			part = arrays.duplicate()
			part[Mesh.ARRAY_INDEX] = moved
			part[Mesh.ARRAY_CUSTOM3] = ModelSkin.pack(bones, weights, count)
			part[Mesh.ARRAY_BONES] = null
			part[Mesh.ARRAY_WEIGHTS] = null
			if not keeps_color(part):
				part[Mesh.ARRAY_COLOR] = null
		return [body, part]

	## Whether a surface's COLOR is Zenith's shading data (the baked occlusion in its alpha): always in
	## Zenith's own models; in a modeller's only beside a second UV map (bake_glb.py writes both), else
	## it is Blender's vertex paint, which would tint the model. A baked moving part (a belt's base and
	## rollers, a splitter's body) keeps it too: it was the most of a belt left unshaded.
	func keeps_color(arrays: Array) -> bool:
		return arrays[Mesh.ARRAY_COLOR] != null and (not modeller or arrays[Mesh.ARRAY_TEX_UV2] != null)

	## As ModelLibrary._collect, over the glTF's nodes: `in_parts` false inside a moving part.
	var _size := -1

	## The size of the model's file (once; poll()'s load_bytes).
	func file_bytes() -> int:
		if _size < 0 and ModelPacks.size_cache_on and (ModelPacks.size_cache_res or not path.begins_with("res://")):
			var n := ModelPacks.cached_size(path)
			if n < 0:
				return ModelPacks.unmeasured_bytes  # not measured yet: a share of the bound (poll sets it), asked again next poll
			_size = n
		if _size < 0:
			var f := FileAccess.open(path, FileAccess.READ)
			_size = f.get_length() if f != null else 0
		return _size

	## A model's file read by Godot's glTF reader and its textures made ready (model_textures.gd prepare):
	## {"state": the GLTFState (null when unreadable), "read": the file as read_glb read it ({}: not read
	## once), "wired": its pictures left out of Godot's reader and put on by Zenith (own_pictures)}.
	static func read_model(path: String, modeller: bool) -> Dictionary:
		JobCrumbs.at("reading " + path.get_file())
		var read: Dictionary = ModelTextures.read_glb(path) if read_once or ModelTextures.own_pictures else {}
		if Workers.quitting:
			return {"state": null, "read": {}, "wired": false}
		JobCrumbs.at("Godot's glTF reader")
		if not ModelFile.whole(path, read):
			return {"state": null, "read": read, "wired": false}
		var wired := ModelTextures.own_pictures and ModelTextures.can_wire(read)
		var state := _parse(path, read, wired)
		JobCrumbs.at("its pictures")
		if state != null and wired and not ModelTextures.prepare(path, state, modeller, read, true):
			if Workers.quitting:
				return {"state": null, "read": read, "wired": false}
			wired = false  # a picture Zenith can't decode: Godot's reader tries it
			state = _parse(path, read, false)
		if state != null and not wired:
			ModelTextures.prepare(path, state, modeller, read if read_once else {})
		return {"state": state, "read": read, "wired": wired}

	## The file read by Godot's glTF reader (model_file.gd append): from `read` (read_glb) when it has it, its
	## pictures left out when `wired`; null when it can't be read.
	static func _parse(path: String, read: Dictionary, wired: bool) -> GLTFState:
		var state := GLTFState.new()
		var glb := read if wired or read_once else {}
		return state if ModelFile.append(GLTFDocument.new(), state, path, glb, not wired) == OK else null

	func _walk(nodes: Array, meshes: Array, i: int, parent: Transform3D, tools: Dictionary, order: Array, in_parts: bool, glow: String) -> void:
		var node: GLTFNode = nodes[i]
		var xform := parent * node.xform
		var node_name := str(node.resource_name) if str(node.resource_name) != "" else str(node.original_name)
		if ARMOUR_SHELLS.has(node_name):
			return
		if in_parts and profile.has("nodes"):
			var bindings: Dictionary = profile.nodes
			node_name = bindings.get(node_name, bindings.get(str(node.original_name), node_name))
		if node_name.begins_with(GLOW_PREFIX):
			glow = kind(node_name).trim_prefix("glow").trim_prefix("_")
			if glow == "":
				glow = "on"
		elif node_name.begins_with(ANIM_PREFIX) and in_parts:
			var part_tools := {}
			var part_order: Array = []
			_driven = VehicleKinds.driven(node_name)
			_walk(nodes, meshes, i, parent, part_tools, part_order, false, glow)
			_driven = false
			parts.append([node_name, xform, merged(part_tools, part_order)])
			return
		if node.mesh >= 0 and node.mesh < meshes.size():
			var gltf_mesh: GLTFMesh = meshes[node.mesh]
			var mesh: ImporterMesh = gltf_mesh.mesh
			var overrides: Array = gltf_mesh.instance_materials
			for k in mesh.get_surface_count():
				if mesh.get_surface_primitive_type(k) != Mesh.PRIMITIVE_TRIANGLES:
					continue
				var arrays := mesh.get_surface_arrays(k)
				var material: Material = mesh.get_surface_material(k)
				if k < overrides.size() and overrides[k] != null:
					material = overrides[k]
				# A modeller's or "pbr" pack's material keeps its own look (no weathering), marked before the roller, rig
				# and baked-split paths below can move every triangle of it into a part and skip the rest. A "pbr"
				# pack's every non-leaf material, a picture or not: its file is the whole look (pbr-standard step 2);
				# leaves too when they have a picture of their own (Placeholders' Nauvis trees).
				var has_part_colors := arrays[Mesh.ARRAY_CUSTOM1] != null
				if in_parts and material != null and path.contains("mining-drill") and LAMP_MATERIALS.has(material.resource_name.to_lower()):
					lamp.append([arrays.duplicate(), xform])
				if material is BaseMaterial3D and (modeller or (pbr and own_shading(material as BaseMaterial3D))) \
						and ((material as BaseMaterial3D).albedo_texture != null or (pbr and pbr_all and Looks.packs_shade and not has_part_colors)):
					material.set_meta(OWN_LOOK_META, true)
					if pbr:
						material.set_meta(PACK_PBR_META, true)
				if bake.get("animated", false) and not _driven and bake["node_joints"].has(i):
					# An object the actions move (a roller): all of it a bone of its own.
					var joint: int = bake["node_joints"][i]
					if (bake["moving"] as PackedByteArray)[joint] == 1:
						var whole: Array = arrays.duplicate()
						var n := (whole[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
						var c3 := PackedFloat32Array()
						c3.resize(n * 4)
						for v in n:
							c3[v * 4] = float(joint) + 0.999
						whole[Mesh.ARRAY_CUSTOM3] = c3
						if not keeps_color(whole):
							whole[Mesh.ARRAY_COLOR] = null
						var nkey := [material, whole[Mesh.ARRAY_COLOR] != null, whole[Mesh.ARRAY_TEX_UV2] != null,
							whole[Mesh.ARRAY_CUSTOM0] != null, glow, whole[Mesh.ARRAY_CUSTOM1] != null]
						var nat := nkey + [(mesh.get_surface_format(k) & (0xFFF << Mesh.ARRAY_FORMAT_CUSTOM_BASE)) | CUSTOM3_FLAGS]
						parts.append([BAKED_NODE, xform, merged({nat: [[whole, xform]]}, [nat]), node_name.to_lower().contains("roller")])
						continue
				if rig_wanted and _rig_cut.is_empty() and not bake.is_empty() and node.skin >= 0 \
						and arrays[Mesh.ARRAY_BONES] != null and arrays[Mesh.ARRAY_WEIGHTS] != null:
					var roles := ModelRig.roles(bake)
					if not roles.is_empty():
						# An inserter's arm rig: its parts go to inserter_arms.gd, the rest stays the model.
						var cut := ModelRig.split(arrays, xform, bake, roles)
						var strip: bool = modeller and arrays[Mesh.ARRAY_COLOR] != null and arrays[Mesh.ARRAY_TEX_UV2] == null
						for a in cut["parts"]:
							if a != null and strip:
								a[Mesh.ARRAY_COLOR] = null
						var rkey := [material, arrays[Mesh.ARRAY_COLOR] != null and not strip, arrays[Mesh.ARRAY_TEX_UV2] != null,
							arrays[Mesh.ARRAY_CUSTOM0] != null, glow, arrays[Mesh.ARRAY_CUSTOM1] != null]
						_rig_cut = [cut, xform, rkey + [mesh.get_surface_format(k) & (0xFFF << Mesh.ARRAY_FORMAT_CUSTOM_BASE)], roles]
						if cut["base"] == null:
							continue
						arrays = cut["base"]
				if not bake.is_empty() and node.skin >= 0 and arrays[Mesh.ARRAY_BONES] != null and arrays[Mesh.ARRAY_WEIGHTS] != null \
						and not bake.get("animated", false):
					# A still skinned mesh: drawn in its rest pose, as Blender shows it.
					arrays = arrays.duplicate(true)
					ModelSkin.pose(arrays, bake["rest"])
					arrays[Mesh.ARRAY_BONES] = null
					arrays[Mesh.ARRAY_WEIGHTS] = null
				if bake.get("animated", false) and node.skin >= 0 and arrays[Mesh.ARRAY_BONES] != null and arrays[Mesh.ARRAY_WEIGHTS] != null:
					var split := _split_baked(arrays)
					if split[1] != null:
						var part_arrays: Array = split[1]
						var pkey := [material, part_arrays[Mesh.ARRAY_COLOR] != null, part_arrays[Mesh.ARRAY_TEX_UV2] != null,
							part_arrays[Mesh.ARRAY_CUSTOM0] != null, glow, part_arrays[Mesh.ARRAY_CUSTOM1] != null]
						var pat := pkey + [(mesh.get_surface_format(k) & (0xFFF << Mesh.ARRAY_FORMAT_CUSTOM_BASE)) | CUSTOM3_FLAGS]
						parts.append([BAKED_NODE, xform, merged({pat: [[part_arrays, xform]]}, [pat])])
					if split[0] == null:
						continue
					arrays = split[0]
				if modeller and arrays[Mesh.ARRAY_COLOR] != null and arrays[Mesh.ARRAY_TEX_UV2] == null:
					arrays[Mesh.ARRAY_COLOR] = null
				var key := [material, arrays[Mesh.ARRAY_COLOR] != null, arrays[Mesh.ARRAY_TEX_UV2] != null,
					arrays[Mesh.ARRAY_CUSTOM0] != null, glow, arrays[Mesh.ARRAY_CUSTOM1] != null]
				var flags := mesh.get_surface_format(k) & (0xFFF << Mesh.ARRAY_FORMAT_CUSTOM_BASE)
				var at := key + [flags]
				if not tools.has(at):
					tools[at] = []
					order.append(at)
				(tools[at] as Array).append([arrays, xform])
		for c in node.children:
			_walk(nodes, meshes, c, xform, tools, order, in_parts, glow)

	## Each group's surfaces in one set of arrays, moved by their nodes' transforms (as
	## SurfaceTool.append_from): [[key, arrays, custom formats], ...].
	static func merged(tools: Dictionary, order: Array) -> Array:
		var out: Array = []
		for at: Array in order:
			var members: Array = tools[at]
			var present := {}  # array type -> [an array of it, values per vertex]
			for m: Array in members:
				var a: Array = m[0]
				for t in Mesh.ARRAY_MAX:
					if t != Mesh.ARRAY_INDEX and t != Mesh.ARRAY_TANGENT and a[t] != null:
						present[t] = [a[t], a[t].size() / maxi((a[Mesh.ARRAY_VERTEX] as PackedVector3Array).size(), 1)]
			var arrays := []
			arrays.resize(Mesh.ARRAY_MAX)
			var index := PackedInt32Array()
			for t in present:
				arrays[t] = present[t][0].duplicate()
				arrays[t].clear()
			for m: Array in members:
				var a: Array = m[0]
				var xform: Transform3D = m[1]
				var verts: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
				var n := verts.size()
				var base: int = (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
				var normal_basis := xform.basis.inverse().transposed()
				for t in present:
					var src = a[t]
					if t == Mesh.ARRAY_VERTEX:
						arrays[t].append_array(xform * verts)
					elif t == Mesh.ARRAY_NORMAL and src != null:
						# A copy: the glTF's arrays are shared with every node using the same mesh.
						var normals: PackedVector3Array = (src as PackedVector3Array).duplicate()
						for v in normals.size():
							normals[v] = (normal_basis * normals[v]).normalized()
						arrays[t].append_array(normals)
					elif src != null:
						arrays[t].append_array(src)
					else:
						# Missing in this member: zeros of the others' size per vertex.
						var fill = present[t][0].duplicate()
						fill.resize(0)
						fill.resize(n * maxi(int(present[t][1]), 1))
						arrays[t].append_array(fill)
				var idx = a[Mesh.ARRAY_INDEX]
				if idx is PackedInt32Array and not (idx as PackedInt32Array).is_empty():
					for k in (idx as PackedInt32Array):
						index.append(base + k)
				else:
					for k in n:
						index.append(base + k)
			arrays[Mesh.ARRAY_INDEX] = index
			out.append([at.slice(0, 6), arrays, int(at[6])])
		return out

	## merged()'s groups drawn with one shader (variant()) in one surface each, each vertex's group
	## (its row) in CUSTOM2.r, up to MaterialRows.MAX_ROWS groups a surface: [[keys], arrays, custom
	## formats], in the order of each shader's first group. A group alone keeps its arrays as they
	## are. When any group's custom channels differ in format from the rest, every group of that
	## shader stays apart; so does a textured material's (FUE5's models, model_textures.gd): its
	## textures are its own uniforms.
	static func combined(groups: Array, combine := true) -> Array:
		var by_shader := {}
		var order: Array = []
		for g: Array in groups:
			# Textured and cut-out materials keep their own uniforms (textures, cutoff): never merged.
			var merge: bool = combine and g[0][4] != "orbital" and not textured(g[0][0]) and variant(g[0][0]) != 3
			var v: Variant = variant(g[0][0]) if merge else "alone %d" % order.size()
			if not by_shader.has(v):
				by_shader[v] = []
				order.append(v)
			(by_shader[v] as Array).append(g)
		var out: Array = []
		for v in order:
			var members: Array = by_shader[v]
			var same := true
			for g: Array in members:
				var arrays: Array = g[1]
				same = same and arrays[Mesh.ARRAY_CUSTOM2] == null and arrays[Mesh.ARRAY_CUSTOM3] == null
				for c in [0, 1]:
					if arrays[Mesh.ARRAY_CUSTOM0 + c] != null and _custom_format(int(g[2]), c) != Mesh.ARRAY_CUSTOM_RGBA_FLOAT:
						same = false
			if members.size() == 1 or not same:
				for g: Array in members:
					out.append([[g[0]], g[1], g[2]])
				continue
			for k in range(0, members.size(), MaterialRows.MAX_ROWS):
				out.append(_joined(members.slice(k, k + MaterialRows.MAX_ROWS)))
		return out

	## Whether a material is drawn with the leaves' shader (_factorio()): leaf cards, a crown's dark
	## cores and solid leaves. Merged into one surface, each vertex's UV tells them apart.
	static func is_leaf_name(material_name: String) -> bool:
		return material_name.begins_with("leafcard") or material_name.begins_with("leaf-shadow") \
			or material_name.begins_with("leaf-0")

	## Whether a "pbr" pack's material may be drawn as its file says: every one but leaves without a picture, whose
	## colours are Zenith's own shading data.
	static func own_shading(base: BaseMaterial3D) -> bool:
		return base.albedo_texture != null or not is_leaf_name(base.resource_name)

	## The shader a key's material is drawn with, as _factorio() picks it: 0 solid, 1 see-through,
	## 2 the leaves' (cards, cores, solid leaves), 3 cut out (Alpha Clip).
	static func variant(material: Material) -> int:
		var base := material as BaseMaterial3D
		if base == null:
			return 0
		if is_leaf_name(base.resource_name):
			return 2
		if base.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR or base.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_HASH:
			return 3
		return 1 if base.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED else 0

	## True for a material with any texture (its own uniforms, which a merged row doesn't carry), or a
	## "pbr" pack's ore rock (which uses FactorioOreShader's Lambert diffuse instead of FactorioShader).
	## Other untextured "pbr" pack materials merge into MaterialRows via FLAG_MODELLER_TEX.
	static func textured(material: Material) -> bool:
		var base := material as BaseMaterial3D
		return base != null and (base.albedo_texture != null or base.roughness_texture != null
			or base.emission_texture != null or base.normal_texture != null
			or (base.ao_enabled and base.ao_texture != null)
			or (base.has_meta(PACK_PBR_META) and base.resource_name.to_lower().ends_with("_ore")))

	static func _custom_format(flags: int, c: int) -> int:
		return (flags >> (Mesh.ARRAY_FORMAT_CUSTOM_BASE + c * Mesh.ARRAY_FORMAT_CUSTOM_BITS)) & Mesh.ARRAY_FORMAT_CUSTOM_MASK

	## Groups (all RGBA_FLOAT custom channels or none) one after another in one set of arrays, a
	## missing array zeros (its key says so: _factorio's vertex_data and the rest), CUSTOM2 the rows.
	static func _joined(members: Array) -> Array:
		var present := {}  # array type -> an empty array of its kind, values per vertex
		for g: Array in members:
			var a: Array = g[1]
			for t in Mesh.ARRAY_MAX:
				if t != Mesh.ARRAY_INDEX and t != Mesh.ARRAY_TANGENT and a[t] != null and not present.has(t):
					var empty = a[t].duplicate()
					empty.clear()
					present[t] = [empty, a[t].size() / maxi((a[Mesh.ARRAY_VERTEX] as PackedVector3Array).size(), 1)]
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		for t in present:
			arrays[t] = present[t][0].duplicate()
		var rows := PackedFloat32Array()
		var index := PackedInt32Array()
		var keys: Array = []
		var flags := 0
		for row in members.size():
			var g: Array = members[row]
			var a: Array = g[1]
			keys.append(g[0])
			flags |= int(g[2])
			var n := (a[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
			var base := rows.size()
			for t in present:
				if a[t] != null:
					arrays[t].append_array(a[t])
				else:
					arrays[t].append_array(_none(t, present[t][0], n * maxi(int(present[t][1]), 1)))
			rows.resize(base + n)
			if row > 0:
				for k in range(base, base + n):
					rows[k] = float(row)
			var idx: PackedInt32Array = a[Mesh.ARRAY_INDEX]
			var from := index.size()
			index.append_array(idx)
			if base > 0:
				for k in range(from, index.size()):
					index[k] += base
		arrays[Mesh.ARRAY_INDEX] = index
		arrays[Mesh.ARRAY_CUSTOM2] = rows
		flags = (flags & CUSTOM_KEEP) | (Mesh.ARRAY_CUSTOM_R_FLOAT << (Mesh.ARRAY_FORMAT_CUSTOM_BASE + 2 * Mesh.ARRAY_FORMAT_CUSTOM_BITS))
		return [keys, arrays, flags]

	## `count` values of array type `t` that read as "none" in factorio_material (the shader drops
	## the data flags on merged surfaces): white COLOR (no tint, open), UV2 (0, 0.5) (no worn edge,
	## the middle random), CUSTOM0 1 (seen from Factorio's camera: the face's angle decides); zeros
	## for the rest (no part colour).
	static func _none(t: int, empty: Variant, count: int) -> Variant:
		var fill = empty.duplicate()
		fill.resize(count)
		match t:
			Mesh.ARRAY_COLOR:
				fill.fill(Color(1, 1, 1, 1))
			Mesh.ARRAY_TEX_UV2:
				fill.fill(Vector2(0.0, 0.5))
			Mesh.ARRAY_CUSTOM0:
				fill.fill(1.0)
		return fill

	## A moving part's kind from its node's name (anim_kind's, on the worker that reads the .glb).
	static func kind(node_name: String) -> String:
		var k := node_name.substr(ANIM_PREFIX.length()).get_slice(".", 0)
		while k.length() > 0 and k[k.length() - 1].is_valid_int():
			k = k.substr(0, k.length() - 1)
		return k.trim_suffix("_")


## Where a model comes from: GLTF_SOURCE + its .glb or .gltf (readable as a file: every pack's, the
## built-in ones too, also in an exported game), SCENE_SOURCE + an imported scene without its file,
## or "" (no model of that name). The packs in their order (model_packs.gd), one that only fills in
## (--models without --models-first) last. `name@pack` is that pack's model alone ("" if it has
## none: a tier drawn from its base, model_name's PACK_KEY); a family chosen from a pack (the Model
## packs window) is that pack's (_alias_of).
## The file a model is drawn from, "" for none (its pack: ModelPacks.pack_of).
static func source_of(name: String) -> String:
	return _source(name)


## Resolve from the winning pack, never the last model viewed in the pack menu.
## Consumers cache across frames by layout_generation and ModelPacks.version.
static func animation_profile(name: String) -> Dictionary:
	if not ModelPacks.pack_animations or not ModelPacks.is_ready():
		return {}
	if draws_sprite(name):
		return {}
	var source := _source(name)
	if source == "":
		var base := _tier_base(name)
		if base != "":
			source = _source(base)
	return ModelPacks.animation_profile(source, file_of(name))


static func _source(name: String) -> String:
	if MirroredModels.is_marked(name):
		return _source(MirroredModels.plain(name))
	if _sources.has(name):
		return _sources[name]
	ModelPacks.wait()  # asked for before the packs' zips are unpacked (ready() waits for them)
	var alias := _alias_of(name)
	if alias != "":
		var drawn := _source(alias)
		_sources[name] = drawn
		return drawn
	var file := file_of(name)
	var family := CreatureModels.base_model(file)
	if family != "":
		file = family
	var path := ""
	if name.contains("@"):
		path = ModelPacks.find_in(name.get_slice("@", 1), file)
	else:
		var fam := ModelPacks.family(file)
		var override_pack := str(addon_pack_overrides.get(fam, ""))
		if override_pack != "" and ModelPacks.choice(fam) == "" and ModelPacks.choice(file_of(name)) == "" \
				and not ModelPacks.is_item_disabled(override_pack, fam) and not ModelPacks.look_pack_draws(file):
			path = ModelPacks.find_in(override_pack, file)
		if path == "":
			path = ModelPacks.find(file, true)
		if path == "":
			path = ModelPacks.find(file, false)
	var found := ""
	# An exported game has the .glb itself (addons/zenith_export); without it, only its imported scene.
	if path != "":
		found = (SCENE_SOURCE if path.begins_with("res://") and not FileAccess.file_exists(path) else GLTF_SOURCE) + path
	_sources[name] = found
	return found


## The model file at `path` can't be read: its pack is left out for it (ModelPacks.leave_out). Main thread.
static func leave_out(path: String) -> void:
	if ModelPacks.leave_out(path):
		for name: String in _sources.keys():
			if str(_sources[name]) == GLTF_SOURCE + path:
				_sources.erase(name)


## Whether model `name`, whose file `path` can't be read, has another source now: the next pack's, or none.
static func _other_source(name: String, path: String) -> bool:
	leave_out(path)
	return _source(name) != GLTF_SOURCE + path


## A model's name without the pack it is asked of ("transport-belt" for "transport-belt@builtin:fue5").
static func file_of(name: String) -> String:
	var at := name.find("@")
	var file := name if at < 0 else name.substr(0, at)
	return file if not file.ends_with(MirroredModels.MARK) else file.trim_suffix(MirroredModels.MARK)


## The name a model is drawn as when it isn't its own, "" when it is: a family chosen from a pack
## (ModelPacks.choice) as `name@pack`, if the pack has the model or its tier's base; `name@pack`
## whose pack has neither as the plain name (the usual model, a chosen family's too).
static func _alias_of(name: String) -> String:
	if MirroredModels.is_marked(name):
		return ""  # made from its model, whatever that is drawn as
	var at := name.find("@")
	if at < 0:
		var chosen := ModelPacks.choice(name)
		return name + "@" + chosen if chosen != "" and _pack_draws(chosen, name) else ""
	return "" if _pack_draws(name.substr(at + 1), name.substr(0, at)) else name.substr(0, at)


## Whether model `name` (`name@pack` too) is drawn as the Factorio pack's picture, not a model
## (ModelPacks.sprite_wins: the Factorio pack in use comes first for its family, is chosen for it, or
## is its building's pack): mesh_for gives null, so whatever draws it puts the entity's own picture
## on a card (sprite_standins.gd), as for a building no pack has a model of.
static func draws_sprite(name: String) -> bool:
	var file := file_of(name)
	var at := name.find("@")
	return ModelPacks.sprite_wins(file, name.substr(at + 1) if at >= 0 else "", CreatureModels.base_model(file), _tier_base(file))


## Whether a pack in use has model `file` (a creature tier's family model) or its tier's base.
static func _pack_draws(pack: String, file: String) -> bool:
	var family := CreatureModels.base_model(file)
	if ModelPacks.find_in(pack, family if family != "" else file) != "":
		return true
	var base := _tier_base(file)
	return base != "" and ModelPacks.find_in(pack, base) != ""


## The extra key a record carries when its building is drawn with a pack's model of its own (the
## in-game model chooser, building_models.gd), whatever the order: that pack's id. Client only.
const PACK_KEY := "zmp"


## The pack a record's building is drawn from ("" for the usual).
static func entity_pack(extra: Dictionary) -> String:
	return str(extra[PACK_KEY]) if extra.has(PACK_KEY) else ""


## The pack in use that draws an entity record ({} for none), as mesh_for_entity picks its model: its
## building's own pack (PACK_KEY), the family's chosen one or the order's; a tier drawn from its base
## recoloured, the base's pack; Factorio's picture, the Factorio pack. With no model at all, the
## Factorio pack when it can give the entity's card (sprite_standins.gd), else {} (the box). {} too
## while the packs' zips are still unpacked and the model wasn't asked for yet (nothing waits on them).
## The entity info's pack symbol (N8).
static func drawing_pack(proto_name: String, proto_type: String, extra: Dictionary, dir := 0) -> Dictionary:
	if proto_type == "resource" and staged_ores.has(proto_name):
		var rocks: Variant = ore_rocks(proto_name)
		if rocks is Array and not (rocks as Array).is_empty():
			return ore_scatter_names(proto_name)[0]  # scattered rocks (ore_rocks)
	for name: String in entity_models(proto_name, proto_type, extra, dir):
		if draws_sprite(name):
			return ModelPacks.pack(ModelPacks.FACTORIO_ID)
		var alias := _alias_of(name)
		var drawn := alias if alias != "" else name
		if not ModelPacks.is_ready() and not _sources.has(drawn):
			return {}
		var src := _source(drawn)
		var base := _tier_base(drawn)
		if src == "" and base != "":
			src = _source(base)
		if src != "":
			return ModelPacks.pack_of(src)
	return ModelPacks.pack(ModelPacks.FACTORIO_ID) if ModelPacks.factorio_usable() else {}


## The models an entity record may be drawn with, first found first: the variant its seed picks of its
## model (pick_variant), its model (model_name), then the prototype's; each asked of its building's pack
## (PACK_KEY) when it has one.
static func entity_models(proto_name: String, proto_type: String, extra: Dictionary, dir := 0) -> Array:
	var variant := model_name(proto_name, proto_type, extra, dir)
	var pack := entity_pack(extra)
	var suffix := "@" + pack if pack != "" else ""
	var out: Array = []
	if not (proto_type == "resource" and staged_ores.has(proto_name)):  # ores: scattered rocks, stage models
		var picked := pick_variant(variant + suffix, extra)
		if picked != variant + suffix:
			out.append(picked)
	out.append(variant + suffix)
	if variant != proto_name:
		out.append(proto_name + suffix)
	if MirroredModels.drawn(proto_name, extra):
		for i in out.size():
			out[i] = MirroredModels.marked(str(out[i]))
	return out


## Every model's variants (ModelPacks.variants_in: `<name>-1.glb`, `-2`... beside `<name>.glb`) are
## drawn at random, the same for a placed entity every time: its record's VARIANT_KEY (world.gd, a hash
## of its position: ModelPacks.variant_seed) picks one of those the pack that draws it has (variant_pack;
## its building's own pack for `name@pack`). `--model-variants=off`: always the plain model, as before.
static var model_variants := Switches.on("--model-variants")
## The extra key of a record's variant seed. Client only (world.gd, predicted.gd set it).
const VARIANT_KEY := "zv"
static var _variants := {}  # name (name@pack) -> its variants as name@pack, [] for none or the plain alone
static var _variants_version := -1


## The variant model `name` (`name@pack`) is drawn as for a record's `extra`: `<variant>@<pack>`, or
## `name` itself when there is no seed, no variant or the pack draws Factorio's picture.
static func pick_variant(name: String, extra: Dictionary) -> String:
	if not model_variants or not extra.has(VARIANT_KEY) or not ModelPacks.is_ready():
		return name
	var list := variants_of(name)
	return name if list.is_empty() else str(list[ModelPacks.variant_pick(list.size(), int(extra[VARIANT_KEY]))])


## How many variants an entity record's model picks among (pick_variant on entity_models' name): 0 when none
## is picked (no seed, variants off, the packs not ready, or ores). chunk_view.gd's shape keys (--walk-shape).
static func variant_count(proto_name: String, proto_type: String, extra: Dictionary, dir := 0) -> int:
	if not model_variants or not extra.has(VARIANT_KEY) or not ModelPacks.is_ready():
		return 0
	if proto_type == "resource" and staged_ores.has(proto_name):
		return 0
	var pack := entity_pack(extra)
	return variants_of(model_name(proto_name, proto_type, extra, dir) + ("@" + pack if pack != "" else "")).size()


## Model `name`'s variants as `<variant>@<pack>` in the pack that draws them, [] when it has none but
## the plain model (that is drawn as before).
static func variants_of(name: String) -> Array:
	if _variants_version != ModelPacks.version:
		_variants.clear()
		_variants_version = ModelPacks.version
	if _variants.has(name):
		return _variants[name]
	var file := file_of(name)
	var from := ModelPacks.pack(name.get_slice("@", 1)) if name.contains("@") else variant_pack(file)
	var out: Array = []
	if not from.is_empty() and not ModelPacks.is_sprite_pack(from) and not draws_sprite(name):
		var found := ModelPacks.variants_in(from["models"], file)
		if not (found.size() == 1 and found[0] == file):
			for v: String in found:
				out.append("%s@%s" % [v, from["id"]])
	_variants[name] = out
	return out


## The packs' choices or PBR overrides changed (ModelPacks.set_choices / set_pbr_overrides): the
## models of the families in `families` (all with an empty list) are found and made again; true when
## any was made already, so whatever drew them must be drawn again. `pack_id` (when non-empty, or "*")
## also clears `name@pack` entries matching that pack (all `@pack` entries for "*"). Jobs reading them
## are waited for first (it is the player's click).
static func choices_changed(families: Array, pack_id := "") -> bool:
	layout_generation += 1  # (its sources found again: placed()'s single_model may answer otherwise)
	var all := families.is_empty()
	var target_pack := "" if pack_id == "" else ("*" if pack_id == "*" else ModelPacks.canonical_id(pack_id))
	var wanted := {}
	for f in families:
		wanted[str(f)] = true
	var touched := func(name: String) -> bool:
		if all:
			return true
		var file := file_of(name)
		for drawn in [file, CreatureModels.base_model(file), _tier_base(file), str(MODEL_ALIASES.get(file, ""))]:
			if drawn != "" and wanted.has(ModelPacks.family(drawn)):
				return true
		return false
	var names := {}
	for table in [_sources, _cache, _jobs]:
		for name: String in (table as Dictionary):
			names[name] = true
	var hit := false
	var forgotten_bodies := {}
	var forgotten_meshes := {}
	for name: String in names:
		if not touched.call(name):
			continue
		if name.contains("@") and _pack_draws(name.get_slice("@", 1), file_of(name)):
			if target_pack == "" or (target_pack != "*" and ModelPacks.canonical_id(name.get_slice("@", 1)) != target_pack):
				continue  # a pack's own model, asked of it by name: no choice changes it
		if _jobs.has(name):
			var entry: Array = _jobs[name]
			if int(entry[0]) >= 0:
				JobPool.finish(entry[0])
			var tail: Dictionary = (entry[1] as Load).tail
			if tail.has("mask_job"):
				JobPool.finish(int(tail["mask_job"]))
			_jobs.erase(name)
			_job_order.erase(name)
		if _cache.has(name):
			var old_mesh: Mesh = _cache[name] as Mesh
			if old_mesh != null:
				forgotten_bodies[old_mesh] = true
				forgotten_meshes[old_mesh] = true
			hit = true
		var old_parts_v: Variant = _parts.get(name)
		if old_parts_v is Array:
			for p_obj: Variant in (old_parts_v as Array):
				if p_obj is AnimPart and (p_obj as AnimPart).mesh != null:
					forgotten_meshes[(p_obj as AnimPart).mesh] = true
		_sources.erase(name)
		_cache.erase(name)
		_parts.erase(name)
		_rigs.erase(name)
		_tops.erase(name)
		_stack_tips.erase(name)
		if _silo_holes.erase(name):
			silo_revision += 1
		_rocket_side_nozzles.erase(name)
		_remnant_cache.erase(name)  # its wreck, broken from the model it was
	for name: String in _mirror_jobs.keys():
		if touched.call(name):
			JobPool.finish(_mirror_jobs[name][0])  # mirrored from a model that is let go: asked for again
			_mirror_jobs.erase(name)
	for name: String in _remnant_jobs.keys():
		if touched.call(name):
			JobPool.finish(_remnant_jobs[name][0])  # its arrays are the old model's: broken again when asked for
			_remnant_jobs.erase(name)
			_remnant_cache.erase(name)
	if not forgotten_meshes.is_empty() or all:
		var still_bodies := {}
		var still_meshes := {}
		for rem_v: Variant in _cache.values():
			if rem_v is Mesh:
				still_bodies[rem_v] = true
				still_meshes[rem_v] = true
		for rem_parts_v: Variant in _parts.values():
			if rem_parts_v is Array:
				for p_obj: Variant in (rem_parts_v as Array):
					if p_obj is AnimPart and (p_obj as AnimPart).mesh != null:
						still_meshes[(p_obj as AnimPart).mesh] = true
		for m_v: Variant in forgotten_bodies:
			if not still_bodies.has(m_v):
				_glowing.erase(m_v)
		var fc := load("res://scripts/world/far_chunks.gd") as Script
		var bl := load("res://scripts/world/belt_lods.gd") as Script
		var va := load("res://scripts/world/vehicle_anim.gd") as Script
		var ac: Script = load("res://scripts/addons/addon_creatures.gd") as Script if ResourceLoader.has_cached("res://scripts/addons/addon_creatures.gd") else null
		for m_v: Variant in forgotten_meshes:
			if still_meshes.has(m_v):
				continue
			var m := m_v as Mesh
			if m == null:
				continue
			ModelLods.forget_mesh(m)
			if fc != null:
				fc.call(&"forget_mesh", m)
			if bl != null:
				bl.call(&"forget_mesh", m)
			if va != null:
				va.call(&"forget_mesh", m)
			if ac != null and not all:
				ac.call(&"clear_leg_cache", m)
		if all and ac != null:
			ac.call(&"clear_leg_cache")
	if hit:
		generation += 1
	return hit


static func _load_mb() -> int:
	for a: String in Switches.args():
		if a.begins_with("--model-load-mb="):
			return maxi(0, a.trim_prefix("--model-load-mb=").to_int())
	return LOAD_MB


## True when the model of `name` (or the knowledge that there is none) is ready: mesh_for() then
## answers at once. Otherwise starts making it on a worker thread and returns false; `generation`
## goes up once it is ready.
static func ready(name: String) -> bool:
	if _cache.has(name):
		return true
	if MirroredModels.is_marked(name):
		if not ready(MirroredModels.plain(name)) or _mirror_job(name):
			return false  # (its arithmetic on a job thread; poll() makes it)
		mesh_for(name)
		return true
	if not ModelPacks.is_ready():
		return false  # zips still being unpacked: their models may be this one's
	if draws_sprite(name):
		mesh_for(name)  # none: Factorio's picture
		return true
	var alias := _alias_of(name)
	if alias != "":
		if not ready(alias):
			return false
		mesh_for(name)
		return true
	var source := _source(name)
	var file := file_of(name)
	if source.begins_with(GLTF_SOURCE):
		if not _jobs.has(name):
			var load := Load.new()
			load.path = source.substr(GLTF_SOURCE.length())
			load.profile = ModelPacks.animation_profile(load.path, file)
			load.combine = merge_materials
			load.modeller = ModelPacks.owns(load.path)
			load.pbr = ModelPacks.pbr(load.path)
			load.rig_wanted = rig_name(file)
			load.belt_shape = BeltReturn.shape_for(file)
			load.belt_caps = BeltCaps.wanted(file)
			load.pipe_insides = PipeInsides.wanted(file)
			load.contact_wanted = ContactShade.mask_wanted(file)
			load.contact_joins = ContactShade.join_wanted(file)
			_jobs[name] = [-1, load]
			_job_order.append(name)
		return false
	if source == "":
		if MODEL_ALIASES.has(file) and not ready(str(MODEL_ALIASES[file]) + name.substr(file.length())):
			return false
		var base := _tier_base(name)
		if base != "" and not ready(base):
			return false
	mesh_for(name)  # an exported game's scene, an alias or tier of a ready model, or nothing
	return true


## ready() for an entity record's model (mesh_for_entity: its variant, else the prototype's).
static func entity_ready(proto_name: String, proto_type: String, extra: Dictionary, dir := 0) -> bool:
	for name: String in entity_models(proto_name, proto_type, extra, dir):
		if not ready(name):
			return false
		if _cache[name] != null:
			return true
	return true


## How many models are being read or wait to be (the join's loading screen counts them); model
## packs' zips being unpacked count one.
static func pending_count() -> int:
	return _jobs.size() + (0 if ModelPacks.is_ready() else 1)


## Models still being read on worker threads or waiting to be made (full_detail.gd's settle check).
static func busy() -> bool:
	return not _jobs.is_empty() or not _remnant_jobs.is_empty() or not _mirror_jobs.is_empty() or not ModelPacks.is_ready()


## Starts waiting jobs and makes the models whose jobs are done, within its slice. True when
## some became ready (`generation` went up).
static func poll() -> bool:
	polled_frame = Engine.get_process_frames()
	var t_ml := Time.get_ticks_usec()
	JobPool.pump(JobPool.pump_budget)  # (the job pool's done-queue: cancelled jobs freed here, on the main thread)
	ModelPacks.unmeasured_bytes = load_bytes / LOAD_JOBS
	ModelPacks.size_poll()
	ModelPacks.left_poll()
	Probing.add("ml_pump", t_ml)
	t_ml = Time.get_ticks_usec()
	NatureLooks.poll()
	Probing.add("ml_nature", t_ml)
	t_ml = Time.get_ticks_usec()
	# Model packs' zips unpacked: what ready() turned down is asked for again.
	var packs_in := false
	if ModelPacks.is_ready():
		if _pending_apply_packs:
			_pending_apply_packs = false
			apply_packs()
			_packs_version = ModelPacks.version
			packs_in = true
		elif _packs_version != ModelPacks.version:
			_packs_version = ModelPacks.version
			generation += 1
			layout_generation += 1
			packs_in = true
	var running := 0
	for name in _job_order:
		var entry: Array = _jobs[name]
		if int(entry[0]) >= 0:
			running += 1
	var held := 0  # bytes of .glb files being read (load_bytes)
	if load_bytes > 0:
		for name in _job_order:
			var entry: Array = _jobs[name]
			if int(entry[0]) >= 0 and not JobPool.is_done(entry[0]):
				held += (entry[1] as Load).file_bytes()
	for name in _job_order:
		if running >= load_jobs:
			break
		var entry: Array = _jobs[name]
		if int(entry[0]) < 0:
			var size := (entry[1] as Load).file_bytes() if load_bytes > 0 else 0
			if held > 0 and held + size > load_bytes:
				break  # in order: a big model isn't passed by small ones for ever
			entry[0] = JobPool.submit((entry[1] as Load).run, JobPool.NEAR, "model " + name, entry[1])
			running += 1
			held += size
	Probing.add("ml_submit", t_ml)
	var start := Time.get_ticks_usec()
	var made := 0
	var done := 0  # jobs finished on their worker, waiting to be made here
	for name in _job_order:
		var entry: Array = _jobs[name]
		if int(entry[0]) >= 0 and JobPool.is_done(entry[0]):
			done += 1
	if done == 0 and _remnant_jobs.is_empty() and _mirror_jobs.is_empty():
		if _prune_task >= 0 and JobPool.is_done(_prune_task):
			JobPool.finish(_prune_task)
			_prune_task = -1
		if _job_order.is_empty() and ModelTextures.cache_writes != _pruned_at and _prune_task < 0:
			# Pictures were added to the disk cache: its oldest go past its size, off this thread.
			_pruned_at = ModelTextures.cache_writes
			_prune_task = JobPool.submit(ModelTextures.prune_cache.bind(ModelTextures.CACHE_BYTES), JobPool.FAR, "model picture cache")
		FrameBudget.waiting(&"models", 0)
		return packs_in
	var allow := FrameBudget.grant(&"models")
	var steps := 0
	for name in _job_order.duplicate():
		if allow <= 0 or ((made > 0 or steps > 0) and Time.get_ticks_usec() - start > allow):
			break
		var entry: Array = _jobs.get(name, [])
		if entry.is_empty() or int(entry[0]) < 0 or not JobPool.is_done(entry[0]):
			continue
		var bad: Load = entry[1]
		if not bad.ok and _other_source(name, bad.path):
			_built(name)  # lets its job go
			ready(name)  # the next pack's file, read on a worker too
			continue
		if make_steps:
			# Its surfaces and parts a step at a time; the rest of its make (_make) is a step of its own.
			var load: Load = entry[1]
			if not load.staged():
				steps += _stage(load, start + allow, true, made == 0 and steps == 0)
				if not load.staged() or Time.get_ticks_usec() - start > allow:
					break  # (in order: the next frame goes on with it)
			if load.ok and (load.tail.is_empty() or int(load.tail["at"]) != TAIL_DONE):
				var before := make_step_count
				var through := _tail(name, load, start + allow, made == 0 and steps == 0)
				steps += make_step_count - before
				if not through:
					if load.tail.has("mask_job") and not JobPool.is_done(int(load.tail["mask_job"])):
						continue  # its job still runs: the models after it may go on meanwhile
					break
				if Time.get_ticks_usec() - start > allow:
					break
		if strict_budget and (made > 0 or steps > 0) and Time.get_ticks_usec() - start >= allow:
			break
		if strict_budget and not _deps_ready(name, entry[1]):
			continue
		_polling = true
		mesh_for(name)
		_polling = false
		made += 1
		done -= 1
	Probing.add("ml_make", start)
	if allow > 0 and (not strict_budget or Time.get_ticks_usec() - start < allow):
		t_ml = Time.get_ticks_usec()
		made += _finish_mirrored(start + allow)
		made += _finish_remnants()
		Probing.add("ml_remnants", t_ml)
	FrameBudget.spent(&"models", Time.get_ticks_usec() - start, maxi(done, 0))
	if made > 0:
		generation += 1
	return made > 0 or packs_in


## True while models are being made on worker threads.
## The finished Load for a model: waits for its job, runs it here if it hasn't started, or (with
## no job) reads the file here.
static func _built(name: String) -> Load:
	var load: Load = null
	if _jobs.has(name):
		var entry: Array = _jobs[name]
		_jobs.erase(name)
		_job_order.erase(name)
		load = entry[1]
		if int(entry[0]) >= 0:
			JobPool.finish(entry[0])
		else:
			_parsed_here = true
			load.run()
	else:
		load = Load.new()
		load.path = _source(name).substr(GLTF_SOURCE.length())
		load.profile = ModelPacks.animation_profile(load.path, file_of(name))
		load.combine = merge_materials
		load.modeller = ModelPacks.owns(load.path)
		load.pbr = ModelPacks.pbr(load.path)
		load.rig_wanted = rig_name(file_of(name))
		load.belt_shape = BeltReturn.shape_for(file_of(name))
		load.belt_caps = BeltCaps.wanted(file_of(name))
		load.pipe_insides = PipeInsides.wanted(file_of(name))
		load.contact_wanted = ContactShade.mask_wanted(file_of(name))
		load.contact_joins = ContactShade.join_wanted(file_of(name))
		_parsed_here = true
		load.run()
	return load


## The model's mesh and moving parts (into `parts`) from its Load, on the main thread.
static func _commit_load(load: Load, parts: Array) -> Mesh:
	_stage(load, 0, false)  # what steps haven't committed yet, here (all of it with --model-make=whole)
	var mesh := load.pre_mesh
	if mesh != null:
		mesh.set_meta(ContactShade.META, load.contact)
		if not load.contact_mask.is_empty():
			mesh.set_meta(ContactShade.MASK_META, ContactShade.commit_mask(load.contact_mask))
		if load.caps > 0:
			mesh.set_meta(BeltCaps.META, load.caps)
		if load.insides > 0:
			mesh.set_meta(PipeInsides.META, load.insides)
	for i in load.parts.size():
		var p: Array = load.parts[i]
		var part := _new_part(str(p[0]), p[1])
		part.mesh = load.pre_parts[i]
		if part.mesh != null:
			part.top = part.mesh.get_aabb().end.y
		if part.kind == "baked":
			part.roller = p.size() > 3 and bool(p[3])
			part.bake = load.bake
			part.pivot = Transform3D.IDENTITY
			if load.baked_tops.has(i):
				part.top = maxf(part.top, float(load.baked_tops[i]))
			if part.mesh is ArrayMesh:
				(part.mesh as ArrayMesh).custom_aabb = ModelSkin.box_of(load.bake, part.mesh.get_aabb()).grow(0.05)
		if part.mesh != null:
			parts.append(part)
	if load.bake.has("action_clip"):
		var mask: ImageTexture = null
		if load.turret_mask != null and not load.turret_mask.is_empty():
			mask = ImageTexture.create_from_image(load.turret_mask)
		_turret_surfaces(mesh, mask)
		for part: AnimPart in parts:
			_turret_surfaces(part.mesh, mask)
	return mesh


## The pedestal and the moving rig share an origin and one paint atlas.
## The belt and flash have independent UVs and must bypass colour inference.
static func _turret_surfaces(mesh: Mesh, mask: Texture2D) -> void:
	if mesh == null:
		return
	for i in mesh.get_surface_count():
		var mat := mesh.surface_get_material(i) as ShaderMaterial
		if mat == null:
			continue
		mat.set_shader_parameter("ground_rigid", true)
		if mask != null:
			mat.set_shader_parameter("use_turret_mask", true)
			if mat.resource_name.to_lower() == "gun_turret":
				mat.set_shader_parameter("turret_mask", mask)


## An ArrayMesh of merged surfaces ([keys, arrays, custom formats]), keeping its arrays on the CPU
## (ModelLods.arrays_of) so nothing reads them back from the GPU later. A surface of several keys
## gets one material with a row for each (material_rows.gd). `returns`: per group a belt's return run
## (BeltReturn), drawn after the group's own triangles but left out of the CPU arrays.
static func _commit_groups(groups: Array, returns: Array = []) -> ArrayMesh:
	if groups.is_empty():
		return null
	var out := ArrayMesh.new()
	var kept: Array = []
	for i in groups.size():
		_commit_group(out, kept, groups, returns, i)
	_end_groups(out, kept, returns)
	return out


## Group `i` of `groups` added to `out` as a surface with its material (rows), its arrays to `kept`.
static func _commit_group(out: ArrayMesh, kept: Array, groups: Array, returns: Array, i: int) -> void:
	var g: Array = groups[i]
	var rows: Array = []
	for key: Array in g[0]:
		rows.append(_factorio(key[0], key[1], key[2], key[3], key[4], key[5]))
	var ret: Variant = returns[i] if i < returns.size() else null
	var arrays: Array = g[1]
	if rows.size() == 1 and (rows[0] as Material).resource_name.begins_with(ModelLods.CANOPY_PREFIX):
		arrays = ModelLods.separate_canopy(out, arrays)
	out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, BeltReturn.joined(arrays, ret) if ret != null else arrays, [], {}, int(g[2]))
	out.surface_set_material(out.get_surface_count() - 1, rows[0] if rows.size() == 1 else MaterialRows.make(rows))
	kept.append(arrays)


static func _end_groups(out: ArrayMesh, kept: Array, returns: Array) -> void:
	out.set_meta(ModelLods.ARRAYS_META, kept)
	if not returns.is_empty():
		out.set_meta(BeltReturn.META, returns)


## --model-make=whole: a model whose read is done is made in one go in the frame poll() reaches it, as
## before. Steps (default): its make is spread over frames within the `models` share of the frame budget:
## one step a surface of its mesh (its materials made, the arrays sent), one a moving part (its mesh and
## the animated copies of its materials), then the rest (_make: creatures, belts, rigs, ...) as the last.
static var make_steps := Switches.value("--model-make", "steps") != "whole"
## --model-make-strict-budget=off: allow multi-surface parts in one step, blocking alias/tier fallbacks,
## and running _finish_remnants even after the frame budget is spent.
static var strict_budget := Switches.on("--model-make-strict-budget")
## Steps taken (tests, the probe) and the slowest single step's microseconds.
static var make_step_count := 0
static var make_step_max_usec := 0


## True when alias/fallback dependencies that mesh_for(name) could synchronously resolve are already ready,
## so poll() never blocks the main thread inside _built() -> JobPool.finish().
static func _deps_ready(name: String, load: Load) -> bool:
	var alias := _alias_of(name)
	if alias != "" and alias != name and not ready(alias):
		return false
	if load != null and load.ok:
		return true
	var file := file_of(name)
	if MODEL_ALIASES.has(file):
		var other := str(MODEL_ALIASES[file]) + name.substr(file.length())
		if other != name and _source(other) != "" and not ready(other):
			return false
	var tier_base := _tier_base(name)
	if tier_base != "" and tier_base != name and not ready(tier_base):
		return false
	return true


## Commits `load`'s groups and parts' meshes until `deadline` (a Time.get_ticks_usec(); 0: all), at
## least one step when `at_least_one`. `mark`: part meshes get their animated copies of materials here
## (only when the model has a mesh of its own, as _make does). How many steps it took.
static func _stage(load: Load, deadline: int, mark: bool, at_least_one := false) -> int:
	var steps := 0
	while not load.staged():
		if deadline > 0 and (steps > 0 or not at_least_one) and Time.get_ticks_usec() >= deadline:
			break
		var t0 := Time.get_ticks_usec()
		if load.staged_groups < load.groups.size():
			if load.pre_mesh == null:
				load.pre_mesh = ArrayMesh.new()
			_commit_group(load.pre_mesh, load.pre_kept, load.groups, load.returns, load.staged_groups)
			load.staged_groups += 1
			if load.staged_groups == load.groups.size():
				_end_groups(load.pre_mesh, load.pre_kept, load.returns)
		else:
			var p: Array = load.parts[load.staged_parts]
			var part_groups: Array = p[2]
			if strict_budget and deadline > 0 and not part_groups.is_empty():
				if load.pre_part_mesh == null:
					load.pre_part_mesh = ArrayMesh.new()
					load.pre_part_kept = []
					load.staged_part_group = 0
				_commit_group(load.pre_part_mesh, load.pre_part_kept, part_groups, [], load.staged_part_group)
				load.staged_part_group += 1
				if load.staged_part_group >= part_groups.size():
					_end_groups(load.pre_part_mesh, load.pre_part_kept, [])
					var part_mesh := load.pre_part_mesh
					if mark and part_mesh != null and not load.groups.is_empty():
						_mark_animated(part_mesh)
						load.pre_marked[part_mesh] = true
					load.pre_parts.append(part_mesh)
					load.pre_part_mesh = null
					load.pre_part_kept = []
					load.staged_part_group = 0
					load.staged_parts += 1
			else:
				var part_mesh := _commit_groups(part_groups)
				load.pre_parts.append(part_mesh)
				if mark and part_mesh != null and not load.groups.is_empty():
					_mark_animated(part_mesh)
					load.pre_marked[part_mesh] = true
				load.staged_parts += 1
		steps += 1
		make_step_count += 1
		make_step_max_usec = maxi(make_step_max_usec, Time.get_ticks_usec() - t0)
		_note_step(load.path, "stage g%d p%d" % [load.staged_groups, load.staged_parts], t0)
	return steps


## A make step over 12 ms, printed while Probing.on (--stutter-probe names the model and step).
static func _note_step(what: String, kind: String, t0: int) -> void:
	if not Probing.on:
		return
	var us := Time.get_ticks_usec() - t0
	if us > 12000:
		Probing.stamp_count("ml_slow_make")
		Probing.stamp_add_usec("ml_slow_make", us)
		if not Switches.pipe_warm_complete():
			print("[models] slow make step %.1f ms: %s %s" % [us / 1000.0, what, kind])


## Every surface's material changed by MaterialRows.edit (the rows `pick` chooses, or the surface's
## own material if picked, each changed on a copy by `change`).
static func edit_materials(mesh: ArrayMesh, pick: Callable, change: Callable) -> void:
	if mesh == null:
		return
	for i in mesh.get_surface_count():
		var material := mesh.surface_get_material(i)
		var edited := MaterialRows.edit(material, pick, change)
		if edited != material:
			mesh.surface_set_material(i, edited)


## The materials (or rows) named `material_name` given `param` = `value` (inserter_arms.gd).
static func set_named(mesh: ArrayMesh, material_name: String, param: String, value: Variant) -> void:
	var pick := func(m: ShaderMaterial) -> bool: return m.resource_name == material_name
	var change := func(m: ShaderMaterial) -> void: m.set_shader_parameter(param, value)
	edit_materials(mesh, pick, change)


## A built-in model's imported scene, in an exported game without its .glb (SCENE_SOURCE).
static func _load_scene(res_path: String) -> Node:
	if not ResourceLoader.exists(res_path):
		return null
	var packed: PackedScene = load(res_path) as PackedScene
	return packed.instantiate() if packed != null else null


## Merges every MeshInstance3D under `root` into one ArrayMesh, one surface per material.
## Skeletons and animations are dropped: this is for static, instanced drawing. Moving parts
## (`anim_*` nodes other than `anim_glow_*`) are left out and flattened on their own into `parts`.
static func _flatten(root: Node, parts: Array, pbr := false, bindings: Dictionary = {}) -> Mesh:
	var tools := {}  # Material (or null) -> SurfaceTool
	var order: Array = []
	_collect(root, Transform3D.IDENTITY, tools, order, parts, "", pbr, bindings)
	var mesh := _commit(tools, order)
	return mesh


static func _commit(tools: Dictionary, order: Array) -> ArrayMesh:
	if order.is_empty():
		return null
	var out := ArrayMesh.new()
	for material in order:
		var st: SurfaceTool = tools[material]
		st.commit(out)
		out.surface_set_material(out.get_surface_count() - 1, material)
	return out


## The lamp pieces ([arrays, transform]) of a scene's model (_flatten merges them into the body).
static func _scene_lamp(node: Node, parent: Transform3D, out: Array) -> void:
	var node_name := str(node.name)
	if node_name.begins_with(ANIM_PREFIX) and not node_name.begins_with(GLOW_PREFIX):
		return  # (a moving part)
	var xform := parent * (node as Node3D).transform if node is Node3D else parent
	var mi := node as MeshInstance3D
	if mi != null and mi.mesh is ArrayMesh:
		for i in mi.mesh.get_surface_count():
			var material := mi.get_active_material(i)
			if material != null and LAMP_MATERIALS.has(material.resource_name.to_lower()):
				# A renderer read, once as the model is made (as _flatten's append_from of the same surface).
				out.append([(mi.mesh as ArrayMesh).surface_get_arrays(i), xform])
	for child in node.get_children():
		_scene_lamp(child, xform, out)


## The lamp's pieces as one bare surface's arrays (places, normals, indices) in the model's space.
static func _lamp_arrays(pieces: Array) -> Array:
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var index := PackedInt32Array()
	for piece: Array in pieces:
		var arrays: Array = piece[0]
		var xform: Transform3D = piece[1]
		var base := verts.size()
		var own: PackedVector3Array = xform * (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array)
		verts.append_array(own)
		for n: Vector3 in arrays[Mesh.ARRAY_NORMAL]:
			normals.append((xform.basis * n).normalized())
		if arrays[Mesh.ARRAY_INDEX] == null:
			for i in own.size():
				index.append(base + i)
		else:
			for i: int in arrays[Mesh.ARRAY_INDEX]:
				index.append(base + i)
	var out: Array = []
	out.resize(Mesh.ARRAY_MAX)
	out[Mesh.ARRAY_VERTEX] = verts
	out[Mesh.ARRAY_NORMAL] = normals
	out[Mesh.ARRAY_INDEX] = index
	return out


## A drill model's status lamp as a surface's arrays, in the model's space; [] for a model without one. Kept as arrays,
## not a mesh, so that nothing reads them back from the renderer.
static func lamp_of(mesh: Mesh) -> Array:
	return mesh.get_meta(LAMP_META) if mesh != null and mesh.has_meta(LAMP_META) else []


## A character's armours, worn one at a time (character_gltf.gd): left out of the one merged mesh other players
## are drawn with, which would wear them all at once.
const ARMOUR_SHELLS := {"zenith_level_2_armour": true, "zenith_level_3_armour": true}


## `parts` collects moving parts; null inside a moving part (nested ones turn with it). `glow`
## is the style of the `anim_glow_*` node it is under ("on" for a plain one), "" outside one.
static func _collect(node: Node, parent: Transform3D, tools: Dictionary, order: Array, parts, glow: String, pbr := false,
		bindings: Dictionary = {}) -> void:
	var xform := parent
	if node is Node3D:
		xform = parent * (node as Node3D).transform
	var node_name := str(node.name)
	if ARMOUR_SHELLS.has(node_name):
		return
	if parts != null and not bindings.is_empty():
		node_name = bindings.get(node_name, node_name)
	if node_name.begins_with(GLOW_PREFIX):
		glow = anim_kind(node_name).trim_prefix("glow").trim_prefix("_")
		if glow == "":
			glow = "on"
	elif node_name.begins_with(ANIM_PREFIX) and parts != null:
		var part := _new_part(node_name, xform)
		var part_tools := {}
		var part_order: Array = []
		_collect(node, parent, part_tools, part_order, null, glow, pbr)
		part.mesh = _commit(part_tools, part_order)
		if part.mesh != null:
			part.top = part.mesh.get_aabb().end.y
			parts.append(part)
		return
	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		if mi.mesh != null:
			for i in mi.mesh.get_surface_count():
				var format := int(mi.mesh.surface_get_format(i))
				var has_part_colors := (format & Mesh.ARRAY_FORMAT_CUSTOM1) != 0
				var base_mat := mi.get_active_material(i)
				if pbr and base_mat is BaseMaterial3D and Load.own_shading(base_mat as BaseMaterial3D) \
						and ((base_mat as BaseMaterial3D).albedo_texture != null or (Load.pbr_all and Looks.packs_shade and not has_part_colors)):
					if not base_mat.has_meta(PACK_PBR_META):
						base_mat = (base_mat as BaseMaterial3D).duplicate()  # (scene-side: no renderer read)
						base_mat.set_meta(OWN_LOOK_META, true)
						base_mat.set_meta(PACK_PBR_META, true)
				var material := _factorio(base_mat, (format & Mesh.ARRAY_FORMAT_COLOR) != 0,
					(format & Mesh.ARRAY_FORMAT_TEX_UV2) != 0, (format & Mesh.ARRAY_FORMAT_CUSTOM0) != 0, glow,
					has_part_colors)
				if not tools.has(material):
					var st := SurfaceTool.new()
					st.begin(Mesh.PRIMITIVE_TRIANGLES)
					tools[material] = st
					order.append(material)
				var tool: SurfaceTool = tools[material]
				tool.append_from(mi.mesh, i, xform)
	for child in node.get_children():
		_collect(child, xform, tools, order, parts, glow, pbr, bindings)


## The shader's occlusion_channel for BaseMaterial3D.TextureChannel (red, green, blue, alpha, grey).
const OCCLUSION_CHANNELS := [Vector4(1, 0, 0, 0), Vector4(0, 1, 0, 0), Vector4(0, 0, 1, 0), Vector4(0, 0, 0, 1),
	Vector4(0.299, 0.587, 0.114, 0)]


## --idle-dims-glow-paint=on: a modeller's glowing material's base colour dims to 30% at rest too, as
## before 0.2.2 (only one without an emission picture did).
static var glow_keeps_albedo := not (Switches.has("--idle-dims-glow-paint=on"))
## Marks a modeller's textured material (Load, from the models folder): drawn with its textures only.
const OWN_LOOK_META := "f3d_own_look"
## And one whose pack says "shading": "pbr": drawn as its file says (the shader's modeller_tex, while
## f3d_pack_shading is on), not with Factorio's top and side balance.
const PACK_PBR_META := "f3d_pack_pbr"
## A textured model's baked occlusion strength (the shader's ao_strength; above 1 a power): its
## per-vertex bake shows mostly as 0.6-0.9 near corners and feet, which at 1 left Vasillo's belts and
## inserters and FUE5's buildings looking unshaded beside Factorio's sprites.
const TEXTURED_AO := 2.0
## Zenith's procedural weathering off (CLASS_PARAMS' keys at rest).
const OWN_LOOK := {"rust": 0.0, "streaks": 0.0, "edge_wear": 0.0, "grime": 0.0, "dust": 0.0,
	"desaturate": 0.0, "value": 1.0, "grain": 0.0}


## The part a skinned mesh's moving triangles make (model_skin.gd): its kind is "baked".
const BAKED_NODE := "anim_baked"


## The moving part a node named `anim_<kind>` makes, its pivot at `xform`; its mesh comes after.
static func _new_part(node_name: String, xform: Transform3D) -> AnimPart:
	var part := AnimPart.new()
	part.node_name = node_name
	part.kind = anim_kind(node_name)
	if part.kind.begins_with(UPRIGHT_PREFIX):
		part.upright = true
		part.kind = part.kind.substr(UPRIGHT_PREFIX.length())
	part.pivot = xform
	part.axis = Vector3.UP
	if X_AXIS_KINDS.has(part.kind):
		part.axis = Vector3.RIGHT
	elif Z_AXIS_KINDS.has(part.kind):
		part.axis = Vector3.BACK
	part.slide = SLIDE_KINDS.get(part.kind, Vector3.ZERO)
	var moves: Dictionary = CYCLES.get(part.kind, HATCHES.get(part.kind, {}))
	if moves.has("slide"):
		part.slide = moves["slide"]
	if not rocket_vfx_enhanced:
		if part.kind == "door_silo_e":
			part.slide = Vector3(2.3, -0.1, -0.95)
		elif part.kind == "door_silo_w":
			part.slide = Vector3(-2.3, -0.1, 0.95)
	if moves.has("axis"):
		part.axis = moves["axis"]
	part.lit = part.kind.begins_with(LIT_PREFIX)
	return part


## A moving part's kind from its node name: "anim_spin_drill" -> "spin_drill". Godot names
## duplicates "anim_spin_drill2" and Blender "anim_spin_drill.001": both drop the number.
static func anim_kind(node_name: String) -> String:
	return Load.kind(node_name)


## Returns Vector3(hole_cx, hole_cz, hole_radius) in model space for a rocket silo's launch shaft,
## derived from its door parts (falls back to (0, 0, 2.60) before the silo loads).
static func silo_hole_spec(name := "rocket-silo") -> Vector3:
	if _silo_holes.has(name):
		return _silo_holes[name]
	if _silo_holes.has("rocket-silo"):
		return _silo_holes["rocket-silo"]
	return Vector3(0.0, 0.0, 2.60)


static func is_silo_door(part: AnimPart) -> bool:
	return part.kind.begins_with("door_silo") or (part.animation.get("mode") == "hatch" \
		and file_of(part.model) == "rocket-silo")


static func _compute_silo_hole_spec(parts: Array) -> Vector3:
	var lo := Vector3(INF, INF, INF)
	var hi := Vector3(-INF, -INF, -INF)
	var found := false
	for p_var: Variant in parts:
		var part: AnimPart = p_var as AnimPart
		if part == null or not is_silo_door(part) or not (part.mesh is ArrayMesh):
			continue
		var am := part.mesh as ArrayMesh
		for si in am.get_surface_count():
			var arrays: Array = ModelLods.arrays_of(am, si)
			if arrays.is_empty() or not (arrays[Mesh.ARRAY_VERTEX] is PackedVector3Array):
				continue
			var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			for v in verts:
				lo = lo.min(v)
				hi = hi.max(v)
				found = true
	if not found:
		return Vector3(0.0, 0.0, 2.60)
	var cx := (lo.x + hi.x) * 0.5
	var cz := (lo.z + hi.z) * 0.5
	var radius := clampf(maxf(hi.x - lo.x, hi.z - lo.z) * 0.5, 2.0, 3.2)
	return Vector3(cx, cz, radius)


## Returns Array of {"pos": Vector3, "dir": Vector3, "radius": float} in model space for a rocket's
## auxiliary/side engine bells (auto-detected from lower engine-skirt geometry once the mesh is ready).
static func rocket_side_nozzles(name := "rocket-silo-rocket") -> Array:
	if _rocket_side_nozzles.has(name):
		return _rocket_side_nozzles[name]
	var mesh := mesh_for(name)
	if mesh == null:
		return []
	var nozzles := _compute_rocket_side_nozzles(mesh)
	_rocket_side_nozzles[name] = nozzles
	return nozzles


static func _compute_rocket_side_nozzles(mesh: Mesh) -> Array:
	var am := mesh as ArrayMesh
	if am == null:
		return []
	var buckets: Array = [[], [], [], []]  # +X, -X, +Z, -Z
	for si in am.get_surface_count():
		var arrays: Array = ModelLods.arrays_of(am, si)
		if arrays.is_empty() or not (arrays[Mesh.ARRAY_VERTEX] is PackedVector3Array):
			continue
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		for v in verts:
			if v.y < 0.65 or v.y > 2.85:
				continue
			if Vector2(v.x, v.z).length() <= 1.02:
				continue
			var q := (0 if v.x >= 0.0 else 1) if absf(v.x) >= absf(v.z) else (2 if v.z >= 0.0 else 3)
			buckets[q].append(v)
	var out: Array = []
	for q in 4:
		var pts: Array = buckets[q]
		if pts.size() < 100:
			continue
		var min_y := INF
		for pv: Variant in pts:
			var v: Vector3 = pv
			min_y = minf(min_y, v.y)
		var lip_sum := Vector3.ZERO
		var lip_pts: Array[Vector3] = []
		for pv: Variant in pts:
			var v: Vector3 = pv
			if v.y <= min_y + 0.42:
				lip_sum += v
				lip_pts.append(v)
		if lip_pts.is_empty():
			continue
		var lip_center := lip_sum / float(lip_pts.size())
		# A straight bell has a complete horizontal rim at its lowest Y. Anchor
		# at that ring, not at the average of the inner and outer skirt rows.
		# Canted bells only touch this plane on one edge, so keep their tilt.
		var low := Vector2(INF, INF)
		var high := -low
		for lv in lip_pts:
			if lv.y <= min_y + 0.002:
				var xz := Vector2(lv.x, lv.z)
				low = low.min(xz)
				high = high.max(xz)
		var span := high - low
		var straight := minf(span.x, span.y) >= maxf(0.30, 0.92 * maxf(span.x, span.y))
		if straight:
			var center := (low + high) * 0.5
			lip_center = Vector3(center.x, min_y, center.y)
		var lip_horiz := Vector2(lip_center.x, lip_center.z)
		var max_r := 0.0
		for lv in lip_pts:
			if straight and lv.y > min_y + 0.002:
				continue
			max_r = maxf(max_r, Vector2(lv.x, lv.z).distance_to(lip_horiz))
		var nrad := clampf(max_r * 0.85, 0.24, 0.46)
		var rad := lip_horiz.normalized()
		var tilt := 0.0 if straight else (0.28 if lip_center.y > 1.45 else 0.20)
		var ndir := Vector3(rad.x * tilt, -sqrt(1.0 - tilt * tilt), rad.y * tilt).normalized()
		out.append({"pos": lip_center, "dir": ndir, "radius": nrad})
	return out


## Strips the flat blocking floor disc inside the silo's launch shaft so the deep 3D shaft and
## subterranean rocket are visible cleanly through the open hatch (keeps funnel walls intact).
static func _strip_silo_pit_cap(mesh: ArrayMesh, spec: Vector3) -> ArrayMesh:
	var hole_xz := Vector2(spec.x, spec.y)
	var r_cent := spec.z * 0.94
	var r_vert := spec.z + 0.18
	var any_dropped := false
	var new_surfaces: Array = []
	for si in mesh.get_surface_count():
		var arrays: Array = ModelLods.arrays_of(mesh, si)
		if arrays.is_empty() or not (arrays[Mesh.ARRAY_VERTEX] is PackedVector3Array):
			new_surfaces.append([arrays, si])
			continue
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var idx_var: Variant = arrays[Mesh.ARRAY_INDEX]
		var src_idx := PackedInt32Array()
		if idx_var is PackedInt32Array and not (idx_var as PackedInt32Array).is_empty():
			src_idx = idx_var
		else:
			src_idx.resize(verts.size())
			for vi in verts.size():
				src_idx[vi] = vi
		var kept_idx := PackedInt32Array()
		var n_idx := src_idx.size()
		var t := 0
		while t + 2 < n_idx:
			var i0 := src_idx[t]
			var i1 := src_idx[t + 1]
			var i2 := src_idx[t + 2]
			t += 3
			var v0: Vector3 = verts[i0]
			var v1: Vector3 = verts[i1]
			var v2: Vector3 = verts[i2]
			var ymax := maxf(v0.y, maxf(v1.y, v2.y))
			var ymin := minf(v0.y, minf(v1.y, v2.y))
			if ymax < 0.09 and ymin > -0.56:
				var n := (v1 - v0).cross(v2 - v0)
				if n.length_squared() > 1e-12 and absf(n.normalized().y) > 0.90:
					var c_xz := Vector2((v0.x + v1.x + v2.x) / 3.0, (v0.z + v1.z + v2.z) / 3.0)
					if c_xz.distance_to(hole_xz) < r_cent:
						var r0 := Vector2(v0.x, v0.z).distance_to(hole_xz)
						var r1 := Vector2(v1.x, v1.z).distance_to(hole_xz)
						var r2 := Vector2(v2.x, v2.z).distance_to(hole_xz)
						if maxf(r0, maxf(r1, r2)) < r_vert:
							any_dropped = true
							continue
			kept_idx.append(i0)
			kept_idx.append(i1)
			kept_idx.append(i2)
		if kept_idx.is_empty():
			any_dropped = true
			continue
		var copy_arrays := arrays.duplicate()
		copy_arrays[Mesh.ARRAY_INDEX] = kept_idx
		new_surfaces.append([copy_arrays, si])
	if not any_dropped:
		return mesh
	var out := ArrayMesh.new()
	var kept_meta: Array = []
	for entry_var: Variant in new_surfaces:
		var entry: Array = entry_var
		var copy_arrays: Array = entry[0]
		var si := int(entry[1])
		var out_idx := out.get_surface_count()
		out.add_surface_from_arrays(mesh.surface_get_primitive_type(si), copy_arrays, [], {},
			mesh.surface_get_format(si) & ModelLods.CUSTOM_FORMATS)
		out.surface_set_material(out_idx, mesh.surface_get_material(si))
		out.surface_set_name(out_idx, mesh.surface_get_name(si))
		kept_meta.append(copy_arrays)
	for meta_key: StringName in mesh.get_meta_list():
		if meta_key != ModelLods.ARRAYS_META:
			out.set_meta(meta_key, mesh.get_meta(meta_key))
	out.set_meta(ModelLods.ARRAYS_META, kept_meta)
	return out


## Models wet like rough stone in the rain (factorio_material.gdshaderinc wet_rock): cliffs, rocks
## (huge-rock, big-sand-rock, the volcanic ones...) and the ores' rocks, by model name ("@pack" off).
static func is_wet_rock(file: String) -> bool:
	if file.begins_with("cliff") or (file.contains("rock") and not file.contains("rocket")):
		return true
	var base := file
	for tail in ["-rich", "-sparse"]:
		if base.ends_with(tail):
			base = base.trim_suffix(tail)
	var dash := base.rfind("-")
	if dash > 0 and base.substr(dash + 1).is_valid_int():
		base = base.substr(0, dash)
	return staged_ores.has(base)


## Every material of a freshly made rock model marked wet_rock (once, as it loads).
static func _mark_wet_rock(mesh: ArrayMesh) -> void:
	if mesh == null:
		return
	var pick := func(m: ShaderMaterial) -> bool: return m.get_shader_parameter("wet_rock") != true
	var give := func(m: ShaderMaterial) -> void: m.set_shader_parameter("wet_rock", true)
	for i in mesh.get_surface_count():
		var material := mesh.surface_get_material(i)
		var edited := MaterialRows.edit(material, pick, give)
		if edited != material:
			mesh.surface_set_material(i, edited)


## The Factorio material for an imported one: same colour, roughness, metallic and emission,
## weathered by its material class. Shared by every surface with the same material and data.
## Emissive materials, and anything under an `anim_glow_*` node (`glow`), light up only while
## the machine works.
static func _factorio(material: Material, has_color: bool, has_uv2: bool, has_views: bool, glow := "",
		has_parts := false) -> Material:
	var key := [material, has_color, has_uv2, has_views, glow, has_parts]
	if _factorio_cache.has(key):
		return _factorio_cache[key]
	var base := material as BaseMaterial3D
	var out := ShaderMaterial.new()
	var name := base.resource_name if base != null else ""
	out.resource_name = name
	# Alpha Clip (glTF MASK, imported as alpha scissor) cuts pixels out; Alpha Blend (BLEND) is see-through.
	var clip := clipped(base)
	var see_through := base != null and not clip and base.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED
	if glow == "orbital" and see_through:
		out.shader = ThrusterPlumeShader
		out.set_shader_parameter("activity_glow", true)
		var smoke := ShaderMaterial.new()
		smoke.shader = ThrusterSmokeShader
		out.next_pass = smoke
		_factorio_cache[key] = out
		return out
	# A "pbr" pack's ore rocks: drawn as the same ore is on a belt (item.gdshader: Lambert diffuse, no occlusion picture).
	var ore_rock := ore_look != "old" and not clip and not see_through and base != null and base.has_meta(PACK_PBR_META) \
		and name.to_lower().ends_with("_ore")
	var shader: Shader = FactorioOreShader if ore_rock else (FactorioClipShader if clip else (FactorioAlphaShader if see_through else FactorioShader))
	# Solid and ore models start without the cross-fade's discard (early-Z, --opaque-early-z): opaque_fade.gd gives
	# the whole shader back to a material while its model fades. Cut-out and see-through ones keep theirs.
	out.shader = Looks.shader_for(OpaqueFade.opaque(shader) if (shader == FactorioShader or shader == FactorioOreShader) else shader)
	if clip:
		out.set_shader_parameter("alpha_clip", base.alpha_scissor_threshold)
		# A "pbr" pack's single-sided cut-out (glTF doubleSided false): back faces dropped, as Godot draws it.
		if base.has_meta(PACK_PBR_META) and base.cull_mode == BaseMaterial3D.CULL_BACK:
			out.set_shader_parameter("clip_one_side", true)
	if name.begins_with("leafcard"):
		out.shader = FactorioLeafShader
	elif name.begins_with("leaf-shadow"):
		# A crown's dark inside: with the leaves' shader so it goes as pollution takes them
		# (factorio_material.gdshaderinc `leaf_core`), not cut into leaves itself. Merged with the
		# cards (a model's one material), the core's own UV (-1) says so instead: leaf_core stays
		# this row's (material_rows.gd).
		out.shader = FactorioLeafShader
		out.set_shader_parameter("leaf_core", true)
	elif name.begins_with("leaf-0"):
		# Solid leaves (tree-06's hanging strands): with the leaves' shader so they fall with
		# pollution too (UV -2: tools/models/nature/plain_geo.py), not cut into leaves.
		out.shader = FactorioLeafShader
	# Cliffs' rock sits on the low ground when there are hills (ground_height.gd).
	if name.begins_with("cliff-"):
		out.set_shader_parameter("ground_low", true)
		# Nauvis's pieces have a low scree foot (nauvis_geology.py EDGE_PROFILE): it rides over a terrace's ramp in
		# front of the face, as the generated wall's does (ground_lift_cliff_wall), or the ground covers it on the
		# cliffs that face north.
		if name == CLIFF_SCREE:
			out.set_shader_parameter("cliff_wall", true)
	# Cliffs' and ore's rock: wet like rough stone in the rain (weather_surface.gdshaderinc, --wet-rock=old).
	if name.begins_with("cliff-") or ore_rock:
		out.set_shader_parameter("wet_rock", true)
	var org_kind := organic_surface_kind(name, base != null and base.emission_enabled)
	if org_kind > 0:
		out.set_shader_parameter("organic_surface", org_kind)
	if base != null:
		out.set_shader_parameter("albedo", base.albedo_color)
		out.set_shader_parameter("roughness", base.roughness)
		out.set_shader_parameter("metallic", base.metallic)
		# A model's own pictures (model_textures.gd): base colour, and glTF's metallic-roughness.
		if base.albedo_texture != null:
			out.set_shader_parameter("albedo_tex", base.albedo_texture)
			out.set_shader_parameter("use_albedo_tex", true)
			if base.albedo_texture.has_meta(ModelTextures.NEAREST_META):
				# (Its .glb asks for nearest filtering: drawn from the crisp sampler, model_textures.gd.)
				out.set_shader_parameter("albedo_tex_nearest", base.albedo_texture)
				out.set_shader_parameter("albedo_nearest", true)
		if base.roughness_texture != null:
			out.set_shader_parameter("orm_tex", base.roughness_texture)
			out.set_shader_parameter("use_orm_tex", true)
			if base.roughness_texture.has_meta(ModelTextures.NEAREST_META):
				out.set_shader_parameter("orm_tex_nearest", base.roughness_texture)
				out.set_shader_parameter("orm_nearest", true)
		# glTF's occlusionTexture: most files pack it as the red of the metallic-roughness picture.
		if base.ao_enabled and base.ao_texture != null and not ore_rock:
			var same := base.ao_texture == base.roughness_texture
			if not same:
				out.set_shader_parameter("occlusion_tex", base.ao_texture)
			out.set_shader_parameter("occlusion_mode", 1 if same else 2)
			out.set_shader_parameter("occlusion_channel", OCCLUSION_CHANNELS[clampi(base.ao_texture_channel, 0, 4)])
		# A normal map that is the base colour's own picture (a colour image wired to the Normal input in
		# Blender) isn't one: its dark greys read as normals pointing into the surface, so the same part
		# went dark or glared white depending on which way it faced the sun.
		if base.normal_enabled and base.normal_texture != null and base.normal_texture != base.albedo_texture:
			out.set_shader_parameter("normal_tex", base.normal_texture)
			out.set_shader_parameter("use_normal_tex", true)
			out.set_shader_parameter("normal_scale", base.normal_scale)
		if base.emission_enabled:
			out.set_shader_parameter("emission", base.emission)
			out.set_shader_parameter("emission_energy", base.emission_energy_multiplier)
			if base.emission_texture != null:
				out.set_shader_parameter("emission_tex", base.emission_texture)
				out.set_shader_parameter("use_emission_tex", true)
			out.set_shader_parameter("activity_glow", true)
			out.set_shader_parameter("glow_fades", see_through)
			# A modeller's glow (a lamp's colour with no picture, Vasillo's drill's Light) goes out at rest,
			# its paint stays: Zenith's idle dim of the base colour is for its own fire boxes and lamps.
			if glow_keeps_albedo and base.has_meta(ModelTextures.MODELLER_META):
				out.set_shader_parameter("glow_keeps_albedo", true)
		elif glow != "":
			out.set_shader_parameter("emission", base.albedo_color)
			out.set_shader_parameter("emission_energy", 1.5)
	if glow != "":
		out.set_shader_parameter("activity_glow", true)
	var style: Dictionary = GLOW_STYLES.get(glow, {})
	if style.is_empty() and base != null and base.emission_enabled:
		for word in FIRE_MATERIALS:
			if name.contains(word):
				style = GLOW_STYLES["fire"]
	if style.is_empty() and base != null and (base.emission_enabled or glow != ""):
		style = GLOW_STYLES.get(FactorioMotion.glow_style(glow, name), {})
	for param in style:
		out.set_shader_parameter(param, style[param])
	out.set_shader_parameter("vertex_data", 1.0 if has_color else 0.0)
	out.set_shader_parameter("edge_data", 1.0 if has_uv2 else 0.0)
	out.set_shader_parameter("view_data", 1.0 if has_views else 0.0)
	out.set_shader_parameter("part_data", 1.0 if has_parts else 0.0)
	out.set_shader_parameter("part_colors", look != "palette")
	var params: Dictionary = CLASS_PARAMS[material_class(name, base != null and base.emission_enabled)]
	for param in params:
		out.set_shader_parameter(param, params[param])
	var own_look := base != null and base.has_meta(OWN_LOOK_META) and (base.albedo_texture != null or not has_parts)
	if own_look:
		# A modeller's textured material: its own wear and dirt are in its textures. Zenith's laid on
		# top would sit still in model space while a belt's texture runs under it, and muddy the paint.
		for param in OWN_LOOK:
			out.set_shader_parameter(param, OWN_LOOK[param])
		if base.has_meta(PACK_PBR_META):
			out.set_shader_parameter("modeller_tex", true)
	if base != null and base.albedo_texture != null and has_color:
		# A textured model's baked occlusion (bake_glb.py), whatever its material's class: an inserter's
		# emissive material had 0.3 of it, which no one could see.
		out.set_shader_parameter("ao_strength", TEXTURED_AO)
	_factorio_cache[key] = out
	return out


## How a material weathers, from its name: a key of CLASS_PARAMS.
static func material_class(material_name: String, emissive := false) -> String:
	if emissive:
		return "emissive"
	var lower := material_name.to_lower()
	for entry in MATERIAL_CLASSES:
		if lower.contains(str(entry[0])):
			return str(entry[1])
	return "paint"


## Organic surface kind for procedural micro-bump and rain wetness: 0 none, 1 flesh/hide, 2 chitin/shell.
static func organic_surface_kind(material_name: String, emissive := false) -> int:
	if emissive:
		return 0
	var lower := material_name.to_lower()
	if lower.contains("eye") or lower.begins_with("cliff-"):
		return 0
	if lower.contains("chitin") or lower.contains("horn_"):
		return 2
	if material_class(material_name, false) == "organic":
		return 1
	return 0


## True for prototypes that are never drawn (HIDDEN_PROTOS, "dummy-...").
static func hidden(proto_name: String) -> bool:
	return HIDDEN_PROTOS.has(proto_name) or proto_name.begins_with("dummy-")


# --- Remnants ------------------------------------------------------------------------------------
## What a destroyed building leaves on the ground: corpse and rail-remnants records carry the
## prototype id of what died in extra.rm (world.lua). Factorio draws them as the building's own
## picture knocked down, broken and burnt; here its model, flattened (REMNANT_SQUASH), pieces of
## it pushed about and some dropped, darkened and grimed (remnant_mesh). Without a model, a low
## heap of rubble (rubble_mesh), sized to the entity by the caller. Made once per model.
const REMNANT_TYPES := {"corpse": true, "rail-remnants": true}
const REMNANT_SQUASH := 0.22
## Pieces are 0.6-tile cells of the model: each sinks, tilts and slides as one.
const REMNANT_CELL := 0.6
## Share of the upper pieces knocked away, and of all triangles.
const REMNANT_DROP_HIGH := 0.45
const REMNANT_DROP := 0.12
## A wreck is as dark as Factorio's own (data/remnant_tones.json, measured from its remnants' sprites): soot laid on the
## model's own colours, piece by piece and most on what is bright, so that no plate or panel stays pale (wreck_soot).
## `--wreck-tones=old`: every colour at 0.42 of itself, however bright it was.
static var wreck_tones := not Switches.has("--wreck-tones=old")
const REMNANT_TONES := "res://data/remnant_tones.json"
## How much of the model's own light and dark stays (1: all, 0: one grey), and how far the soot differs from piece to
## piece (e to the power of up to this, up and down). The sprites' brightness spreads about as widely.
const SOOT_KEEPS := 0.35
const SOOT_SPREAD := 0.9
const SOOT_CELL := 0.4
## The burnt material's grime, less than before now that the soot does the work, and what it takes on the ground
## (factorio_material.gdshaderinc: 0.8 of it by the ground, times 0.55 + 0.6 / 2), made up for beforehand.
const SOOT_GRIME := 0.35
const GRIME_TAKES := 0.68
## The sun lights tops harder than Factorio's view shows them: a colour that is to look as given there is drawn at this
## much of itself (factorio_material.gdshaderinc part_light's tops). A wreck lies flat, so all of it goes by that, and its
## material balances nothing itself.
const SOOT_TOP := 0.6
static var _remnant_tones := {}
static var _remnant_cache := {}  # model name -> Mesh or null
static var _remnant_jobs := {}  # model name -> [task id, the job's result]
static var _rubble: ArrayMesh


## `building`: the entity it is the wreck of, for how dark it is; the model's name when not given.
static func remnant_mesh(name: String, building := "") -> Mesh:
	if _remnant_cache.has(name):
		return _remnant_cache[name]
	var src := mesh_for(name) as ArrayMesh
	var t0 := Time.get_ticks_usec()
	var out: Mesh = null
	# A job is let go even with no model left, or _finish_remnants makes it again every frame.
	var job: Array = _remnant_jobs.get(name, [])
	_remnant_jobs.erase(name)
	var result := {}
	if not job.is_empty():
		JobPool.finish(job[0])
		result = job[1]
	if src != null:
		if job.is_empty():
			_broken_arrays(_surfaces_of(src), maxf(src.get_aabb().end.y, 0.1), hash(name), result, _tones_of(src, building if building != "" else name))
		out = _broken_mesh(src, result)
	load_usec += Time.get_ticks_usec() - t0
	_remnant_cache[name] = out
	return out


## ready() for a remnant: true once remnant_mesh(name) answers at once; otherwise its model and then
## its breaking up are done on worker threads (20-30 ms a big model on the main thread before).
static func remnant_ready(name: String, building := "") -> bool:
	if _remnant_cache.has(name):
		return true
	if not ready(name):
		return false
	var src := mesh_for(name) as ArrayMesh
	if src == null:
		_remnant_cache[name] = null
		return true
	if not _remnant_jobs.has(name):
		var result := {}
		var task := JobPool.submit(_broken_arrays.bind(_surfaces_of(src), maxf(src.get_aabb().end.y, 0.1), hash(name), result, _tones_of(src, building if building != "" else name)), JobPool.FAR, "remnant " + name)
		_remnant_jobs[name] = [task, result]
	return false


## Makes the remnants whose jobs are done (poll()); how many.
static func _finish_remnants() -> int:
	var made := 0
	for name in _remnant_jobs.keys():
		if JobPool.is_done(_remnant_jobs[name][0]):
			remnant_mesh(name)
			made += 1
	return made


static func _surfaces_of(src: ArrayMesh) -> Array:
	var out: Array = []
	for i in src.get_surface_count():
		out.append(ModelLods.arrays_of(src, i))
	return out


static func _cell_rand(cell: Vector2i, seed: int, k: int) -> float:
	return float(hash([cell.x, cell.y, seed, k]) & 0xffff) / 65535.0


## The model's surfaces broken up (pure arithmetic, run on a worker thread): `out` gets each
## surface's index -> its new arrays, for the surfaces with anything left. `tones` (_tones_of): with soot on them.
static func _broken_arrays(surfaces: Array, top: float, seed: int, out: Dictionary, tones := {}) -> void:
	for i in surfaces.size():
		var arrays: Array = surfaces[i]
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var index := PackedInt32Array()
		if arrays[Mesh.ARRAY_INDEX] != null:
			index = arrays[Mesh.ARRAY_INDEX]
		if index.is_empty():
			index.resize(verts.size())
			for v in verts.size():
				index[v] = v
		# Whole pieces of the upper part go, and odd triangles anywhere.
		var kept := PackedInt32Array()
		for t in range(0, index.size() - 2, 3):
			var c := (verts[index[t]] + verts[index[t + 1]] + verts[index[t + 2]]) / 3.0
			var cell := Vector2i(floori(c.x / REMNANT_CELL), floori(c.z / REMNANT_CELL))
			var r := float(hash([t, seed]) & 0xffff) / 65535.0
			if (c.y > top * 0.3 and _cell_rand(cell, seed, 9) < REMNANT_DROP_HIGH) or r < REMNANT_DROP:
				continue
			kept.append(index[t])
			kept.append(index[t + 1])
			kept.append(index[t + 2])
		if kept.is_empty():
			continue
		# The rest squashed flat, each piece sunk, tilted and slid (higher parts further).
		for v in verts.size():
			var p := verts[v]
			var cell := Vector2i(floori(p.x / REMNANT_CELL), floori(p.z / REMNANT_CELL))
			var sink := 0.5 + _cell_rand(cell, seed, 1)
			var slide := Vector2(_cell_rand(cell, seed, 2) - 0.5, _cell_rand(cell, seed, 3) - 0.5) * 0.35 * minf(p.y, 1.5)
			var tilt := Vector2(_cell_rand(cell, seed, 4) - 0.5, _cell_rand(cell, seed, 5) - 0.5) * 0.25
			var y := p.y * REMNANT_SQUASH * sink + tilt.x * (p.x - cell.x * REMNANT_CELL) + tilt.y * (p.z - cell.y * REMNANT_CELL)
			verts[v] = Vector3(p.x + slide.x, maxf(y, 0.0), p.z + slide.y)
		if arrays[Mesh.ARRAY_NORMAL] is PackedVector3Array:
			var n: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
			for v in n.size():
				n[v] = Vector3(n[v].x * REMNANT_SQUASH, n[v].y, n[v].z * REMNANT_SQUASH).normalized()
			arrays[Mesh.ARRAY_NORMAL] = n
		arrays[Mesh.ARRAY_VERTEX] = verts
		arrays[Mesh.ARRAY_INDEX] = kept
		arrays[Mesh.ARRAY_TANGENT] = null
		out[i] = arrays
	if not tones.is_empty():
		var soot: Dictionary = _soot_native.call(&"wreck_soot", out, tones["rows"], float(tones["target"]), SOOT_KEEPS, SOOT_SPREAD, SOOT_CELL, seed)
		for i: int in soot:
			out[i][Mesh.ARRAY_COLOR] = soot[i]


## How bright Factorio's wreck of a building is; the middle one of all for a mod's.
static func remnant_tone(building: String) -> float:
	if _remnant_tones.is_empty():
		var read: Variant = JSON.parse_string(FileAccess.get_file_as_string(REMNANT_TONES))
		_remnant_tones = read if read is Dictionary and (read as Dictionary).has("of") else {"of": {}, "other": 0.087}
	return float((_remnant_tones["of"] as Dictionary).get(building, _remnant_tones["other"]))


static var _soot_native: RefCounted = null


## Whether wrecks get soot: switched on, and the library has it.
static func _soots() -> bool:
	if wreck_tones and _soot_native == null and NativeLibrary.ensure() and ClassDB.class_exists(&"ModelAssetsNative"):
		_soot_native = ClassDB.instantiate(&"ModelAssetsNative")
	return wreck_tones and _soot_native != null and _soot_native.has_method(&"wreck_soot")


## What the soot must know of a model's materials (ModelAssetsNative.wreck_soot), read here on the main thread: {"target",
## "rows"}. Of a picture the small copy kept with it (model_textures.gd), never the one on the graphics card.
static func _tones_of(src: ArrayMesh, building: String) -> Dictionary:
	if not _soots():
		return {}
	var all: Array = []
	for i in src.get_surface_count():
		var material := src.surface_get_material(i)
		var merged := MaterialRows.rows(material)
		# (The shader reads the tint from the model's own material, not from a row: ModelTones, WHOLE_TINTS.)
		var tint: Variant = (material as ShaderMaterial).get_shader_parameter("model_tint") if material is ShaderMaterial else null
		var tint_linear := (tint as Color).srgb_to_linear() if tint is Color else Color.WHITE
		var out: Array = []
		for m: Material in (merged if not merged.is_empty() else [material]):
			var sm := m as ShaderMaterial
			if sm == null:
				out.append([Color.WHITE, PackedByteArray(), 0, 0, 0.0, 1.0, tint_linear])
				continue
			var albedo: Variant = sm.get_shader_parameter("albedo")
			var picture: Variant = sm.get_shader_parameter("albedo_tex") if sm.get_shader_parameter("use_albedo_tex") == true else null
			var small: Image = null
			if picture is Texture2D and (picture as Texture2D).has_meta(ModelTextures.SMALL_META):
				small = (picture as Texture2D).get_meta(ModelTextures.SMALL_META)
			var seen := small != null and small.get_format() == Image.FORMAT_RGBA8
			var part: Variant = sm.get_shader_parameter("part_data")
			var share := float(part) if part != null and sm.get_shader_parameter("part_colors") != false else 0.0
			var wear: Variant = sm.get_shader_parameter("part_weathering")
			var held := 1.0  # (grime's share of `part_weathering` counts on part colours and pictures only)
			if share > 0.0 or picture != null:
				held = (wear as Vector4).z if wear is Vector4 else 0.6
			out.append([(albedo as Color).srgb_to_linear() if albedo is Color else Color.WHITE,
				small.get_data() if seen else PackedByteArray(), small.get_width() if seen else 0, small.get_height() if seen else 0,
				share, 1.0 - SOOT_GRIME * GRIME_TAKES * held, tint_linear])
		all.append(out)
	return {"target": remnant_tone(building) * SOOT_TOP, "rows": all}


## The remnant mesh from _broken_arrays' surfaces, with burnt materials (main thread).
static func _broken_mesh(src: ArrayMesh, broken: Dictionary) -> ArrayMesh:
	var out := ArrayMesh.new()
	var kept: Array = []
	for i in src.get_surface_count():
		if not broken.has(i):
			continue
		var format := src.surface_get_format(i)
		var flags := 0
		for k in 4:
			var shift: int = Mesh.ARRAY_FORMAT_CUSTOM_BASE + k * Mesh.ARRAY_FORMAT_CUSTOM_BITS
			flags |= format & (Mesh.ARRAY_FORMAT_CUSTOM_MASK << shift)
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, broken[i], [], {}, flags)
		out.surface_set_material(out.get_surface_count() - 1, _burnt(src.surface_get_material(i)))
		kept.append(broken[i])
	out.set_meta(ModelLods.ARRAYS_META, kept)
	return out if out.get_surface_count() > 0 else null


## The model's material, burnt: darker, greyer, sooty and rusty, with no sprite and no glow.
static func _burnt(material: Material) -> Material:
	var m := material as ShaderMaterial
	if m == null:
		return material
	var key := [m, "burnt"]
	if _factorio_cache.has(key):
		return _factorio_cache[key]
	var burn := func(b: ShaderMaterial) -> void:
		b.set_shader_parameter("activity_glow", false)
		b.set_shader_parameter("animated", false)
		b.set_shader_parameter("emission_energy", 0.0)
		var sooted := _soots()
		b.set_shader_parameter("value", 1.0 if sooted else 0.45)
		b.set_shader_parameter("desaturate", 0.45)
		b.set_shader_parameter("part_light", Vector2.ONE if sooted else Vector2(0.95, 0.6) * 0.42)
		if sooted:  # (how dark it is lies in its vertices, wreck_soot; burnt metal shines no more, nor is a pack's its own)
			b.set_shader_parameter("modeller_tex", false)
			b.set_shader_parameter("vertex_data", 1.0)
			b.set_shader_parameter("roughness", 1.0)
			b.set_shader_parameter("metallic", float(b.get_shader_parameter("metallic") if b.get_shader_parameter("metallic") != null else 0.0) * 0.2)
		b.set_shader_parameter("grime", SOOT_GRIME if sooted else 1.0)
		b.set_shader_parameter("grime_color", Color(0.06, 0.05, 0.045))
		b.set_shader_parameter("ground_grime_height", 1.5)
		b.set_shader_parameter("rust", 0.45)
		b.set_shader_parameter("dust", 0.35)
		b.set_shader_parameter("dust_color", Color(0.3, 0.27, 0.23))
	# Every row of a merged material (each loses its sprite and glow), else the material itself.
	var burnt := MaterialRows.edit_all(m, burn)
	_factorio_cache[key] = burnt
	return burnt


## A heap of broken plates and blocks a tile across, for remnants without a model.
static func rubble_mesh() -> ArrayMesh:
	if _rubble != null:
		return _rubble
	# Nine boxes merged from BoxMesh's CPU arrays (SurfaceTool.append_from would read them back
	# from the RenderingServer, a wait for the render thread when it runs on its own).
	var box := BoxMesh.new()
	box.size = Vector3.ONE
	var src := box.get_mesh_arrays()
	var src_verts: PackedVector3Array = src[Mesh.ARRAY_VERTEX]
	var src_normals: PackedVector3Array = src[Mesh.ARRAY_NORMAL]
	var src_index: PackedInt32Array = src[Mesh.ARRAY_INDEX]
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var index := PackedInt32Array()
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	for k in 9:
		var size := Vector3(rng.randf_range(0.15, 0.4), rng.randf_range(0.04, 0.12), rng.randf_range(0.12, 0.35))
		var at := Vector3(rng.randf_range(-0.35, 0.35), size.y * 0.4, rng.randf_range(-0.35, 0.35))
		var basis := Basis(Vector3.UP, rng.randf() * TAU) * Basis(Vector3.RIGHT, rng.randf_range(-0.3, 0.3))
		var xform := Transform3D(basis * Basis.from_scale(size), at)
		var normal_basis := xform.basis.inverse().transposed()
		var base := verts.size()
		verts.append_array(xform * src_verts)
		for n in src_normals:
			normals.append((normal_basis * n).normalized())
		for i in src_index:
			index.append(base + i)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_INDEX] = index
	_rubble = ArrayMesh.new()
	_rubble.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	_rubble.set_meta(ModelLods.ARRAYS_META, [arrays])
	_rubble.surface_set_material(0, preload("res://scripts/world/plain_lit.gd").make(Color(0.16, 0.14, 0.12), 0.95))
	return _rubble
