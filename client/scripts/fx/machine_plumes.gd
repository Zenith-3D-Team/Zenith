extends Node3D
## Base-game GPU-simulated machine smoke plumes, white steam, and ground-level mining drill dust.
## Uses a single MultiMeshInstance3D ring buffer so all upward climb, buoyancy, wind shear,
## swirling, ground-dust radial burst & settling, and fading run in the vertex/fragment shader.
## CPU work is proportional only to active + winding-down emitters (zero per-puff loop per frame).
##
## Features:
## - True upward particle motion from verified per-machine vents / stacks / cylinder caps / turbine fan.
## - Smooth ramp-up when machines start, and fizzle-out wind-down when smoke machines turn off
##   (existing puffs finish climbing and fade out cleanly rather than vanishing abruptly).
## - Drill ground dust emits where drills contact the ground (tinted by terrain tile) and stops
##   emitting promptly when drills stop.
## - Heat exchangers, steam turbines, and steam engines always emit clean white steam.
## - Boilers, burner inserters (across all packs), and burner mining drills emit dark coal smoke
##   (plus ground dust on burner drills).
## - Live customization via `api.fx.set_plumes(spec)` (`plume_style.gd`).
## - Where, how often, how big, how grey and how high comes from the machine's own prototype when the bridge
##   lists it (`smk`, world/smoke_store.gd): furnaces' high light trails, an engine's faint puff now and then by its
##   load, nothing where the prototype has no smoke. The table below then only says where a model's chimney is; it is
##   the whole answer with an older bridge, an add-on's plume style or `--smoke-data=old`.
## - By night it is as dark as the rest (scene_light.gd), but for lamps.
## - `--machine-plumes=old` restores the legacy `SpriteFx` machine smoke & `BurnerFx` wisps.

const PlumeStyle := preload("res://scripts/fx/plume_style.gd")
const WeatherState := preload("res://scripts/world/weather_state.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Switches := preload("res://scripts/switches.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const SmokeStore := preload("res://scripts/world/smoke_store.gd")
const SceneLight := preload("res://scripts/fx/scene_light.gd")
const Wire := preload("res://scripts/util/wire.gd")
const ModGraphics := preload("res://scripts/world/mod_graphics.gd")

const PLUME_SHADER := preload("res://shaders/machine_plumes.gdshader")

const STYLE_DARK_COAL := 0.0
const STYLE_TINTED := 0.25  # smoke in a recipe's colour: the shader takes the puff's own (0.2 to 0.3)
const STYLE_INDUSTRIAL_SMOKE := 0.33
const STYLE_SOURCE := 0.42  # a prototype's own smoke source (the shader and plume_sort_native.cpp know it by 0.39 to 0.46)
const STYLE_WHITE_STEAM := 0.66
const STYLE_DRILL_DUST := 1.0

## The grey of Factorio's smoke pictures, their opaque parts' mean: smoke.png, and the white smoke-fast.png others use.
const SMOKE_GREY := 95.0 / 255.0
const FAST_GREY := 174.0 / 255.0

## See-through area the puffs of all prototype sources may have together, in square tiles of their quads
## (PlumeSortNative.set_source_budget). Factorio's view at 1080p shows about 2,000 of them, so were every puff in it, a
## pixel would lie under eight; 120 steel furnaces would ask for 26, the old table's took 5, and 120 of its boilers 16.
const SOURCE_BUDGET := 16000.0

const INITIAL_CAP := 4096
const MAX_CAP := 16384
const SCAN_INTERVAL := 0.35
const CHUNK_SIZE := 32
const DEFAULT_WIND := Vector2(0.35, 0.12)
const DEFAULT_SUN := Vector3(-0.42, 0.48, -0.77)

## Exact per-prototype smoke/steam profiles.
## offsets: Array of Vector2(east_x, south_z) in north-facing model space (tiles).
## y_frac: height as fraction of model top, OR y_fixed (> 0) for exact height regardless of pack.
const SMOKE_PROFILES: Dictionary = {
	"boiler": {
		"cat": "realistic", "base": true, "prio": 2, "style": STYLE_DARK_COAL,
		"offsets": [Vector2(-1.09, -0.63)], "y_frac": 0.99, "y_fixed": -1.0,
		"r0": 0.32, "r1": 2.15, "life": 8.2, "vy": 0.52, "accel": 0.02, "wind": 0.95,
		"swirl": 0.48, "rate": 4.2, "ember": 0.55, "tint": Color(0.08, 0.075, 0.072, 0.94),
	},
	"burner-inserter": {
		"cat": "realistic", "base": true, "prio": 0, "style": STYLE_DARK_COAL, "arm": true,
		"offsets": [Vector2(0.0, 0.0)], "y_frac": 0.90, "y_fixed": 0.34,
		"r0": 0.12, "r1": 0.65, "life": 4.2, "vy": 0.26, "accel": 0.01, "wind": 0.65,
		"swirl": 0.24, "rate": 1.6, "ember": 0.25, "tint": Color(0.10, 0.095, 0.09, 0.72),
	},
	"burner-mining-drill": {
		"cat": "realistic", "base": true, "prio": 2, "style": STYLE_DARK_COAL,
		"offsets": [Vector2(0.45, 0.15)], "y_frac": 0.96, "y_fixed": -1.0,
		"r0": 0.26, "r1": 1.68, "life": 6.8, "vy": 0.44, "accel": 0.015, "wind": 0.85,
		"swirl": 0.40, "rate": 3.0, "ember": 0.40, "tint": Color(0.09, 0.085, 0.082, 0.90),
	},
	"heat-exchanger": {
		"cat": "steam", "base": true, "prio": 2, "style": STYLE_WHITE_STEAM,
		"offsets": [Vector2(0.0, -0.28)], "y_frac": 0.99, "y_fixed": -1.0,
		"r0": 0.28, "r1": 2.00, "life": 7.4, "vy": 0.48, "accel": 0.02, "wind": 0.95,
		"swirl": 0.45, "rate": 3.4, "ember": 0.0, "tint": Color(0.96, 0.97, 0.99, 0.74),
	},
	"steam-turbine": {
		"cat": "steam", "base": true, "prio": 2, "style": STYLE_WHITE_STEAM, "turbine_part": true,
		"offsets": [Vector2(0.0, 0.45)], "y_frac": 0.95, "y_fixed": -1.0,
		"r0": 0.32, "r1": 2.25, "life": 7.2, "vy": 0.46, "accel": 0.015, "wind": 0.95,
		"swirl": 0.50, "rate": 3.8, "ember": 0.0, "tint": Color(0.96, 0.97, 0.99, 0.74),
	},
	"steam-engine": {
		"cat": "steam", "base": true, "prio": 2, "style": STYLE_WHITE_STEAM,
		"offsets": [Vector2(0.12, -1.65), Vector2(0.12, 0.0), Vector2(0.12, 1.55)], "y_frac": 0.96, "y_fixed": -1.0,
		"r0": 0.24, "r1": 1.75, "life": 6.6, "vy": 0.44, "accel": 0.015, "wind": 0.90,
		"swirl": 0.40, "rate": 4.0, "ember": 0.0, "tint": Color(0.95, 0.97, 0.99, 0.70),
	},
	"stone-furnace": {
		"cat": "realistic", "base": true, "prio": 1, "style": STYLE_DARK_COAL,
		"offsets": [Vector2(0.0, -0.25)], "y_frac": 0.96, "y_fixed": -1.0,
		"r0": 0.22, "r1": 1.50, "life": 6.8, "vy": 0.42, "accel": 0.015, "wind": 0.85,
		"swirl": 0.38, "rate": 2.6, "ember": 0.55, "tint": Color(0.14, 0.135, 0.13, 0.78),
	},
	"steel-furnace": {
		"cat": "realistic", "base": true, "prio": 2, "style": STYLE_DARK_COAL, "auto_tip": true,
		"offsets": [Vector2(0.55, 0.50)], "y_frac": 0.99, "y_fixed": -1.0,
		"r0": 0.24, "r1": 1.65, "life": 7.0, "vy": 0.46, "accel": 0.015, "wind": 0.90,
		"swirl": 0.40, "rate": 2.8, "ember": 0.65, "tint": Color(0.13, 0.125, 0.12, 0.82),
	},
	"burner-generator": {
		"cat": "realistic", "base": true, "prio": 2, "style": STYLE_DARK_COAL,
		"offsets": [Vector2(0.0, -0.3)], "y_frac": 0.96, "y_fixed": -1.0,
		"r0": 0.26, "r1": 1.85, "life": 7.4, "vy": 0.46, "accel": 0.02, "wind": 0.90,
		"swirl": 0.42, "rate": 3.0, "ember": 0.50, "tint": Color(0.12, 0.115, 0.11, 0.84),
	},
	"heating-tower": {
		"cat": "realistic", "base": true, "prio": 3, "style": STYLE_DARK_COAL,
		"offsets": [Vector2(0.0, -0.4)], "y_frac": 0.96, "y_fixed": -1.0,
		"r0": 0.32, "r1": 2.30, "life": 8.4, "vy": 0.52, "accel": 0.02, "wind": 1.0,
		"swirl": 0.52, "rate": 3.4, "ember": 0.65, "tint": Color(0.13, 0.125, 0.12, 0.84),
	},
	"foundry": {
		"cat": "realistic", "base": true, "prio": 3, "style": STYLE_DARK_COAL,
		"offsets": [Vector2(0.0, -0.6)], "y_frac": 0.96, "y_fixed": -1.0,
		"r0": 0.36, "r1": 2.60, "life": 9.0, "vy": 0.56, "accel": 0.02, "wind": 1.05,
		"swirl": 0.58, "rate": 3.6, "ember": 0.75, "tint": Color(0.12, 0.115, 0.11, 0.86),
	},
	"oil-refinery": {
		"cat": "realistic", "base": true, "prio": 3, "style": STYLE_INDUSTRIAL_SMOKE, "auto_tip": true,
		"offsets": [Vector2(1.46, 1.48)], "y_frac": 0.99, "y_fixed": -1.0,
		"r0": 0.34, "r1": 2.70, "life": 9.4, "vy": 0.56, "accel": 0.02, "wind": 1.1,
		"swirl": 0.62, "rate": 4.0, "ember": 0.45, "tint": Color(0.24, 0.23, 0.22, 0.82),
	},
	"chemical-plant": {
		"cat": "realistic", "base": true, "prio": 2, "style": STYLE_INDUSTRIAL_SMOKE, "auto_tip": true,
		"offsets": [Vector2(0.06, 0.46)], "y_frac": 0.99, "y_fixed": -1.0,
		"r0": 0.24, "r1": 1.85, "life": 7.2, "vy": 0.44, "accel": 0.015, "wind": 0.9,
		"swirl": 0.42, "rate": 2.6, "ember": 0.20, "tint": Color(0.32, 0.31, 0.29, 0.72),
	},
	"nuclear-reactor": {
		"cat": "steam", "base": false, "prio": 3, "style": STYLE_WHITE_STEAM,
		"offsets": [Vector2(0.0, 0.0)], "y_frac": 0.96, "y_fixed": -1.0,
		"r0": 0.40, "r1": 2.60, "life": 8.6, "vy": 0.54, "accel": 0.02, "wind": 1.0,
		"swirl": 0.56, "rate": 3.4, "ember": 0.0, "tint": Color(0.92, 0.95, 0.98, 0.68),
	},
	"rocket-silo": {
		"cat": "realistic", "base": false, "prio": 3, "style": STYLE_INDUSTRIAL_SMOKE,
		"offsets": [Vector2(0.0, 0.0)], "y_frac": 0.95, "y_fixed": -1.0,
		"r0": 0.42, "r1": 2.75, "life": 8.8, "vy": 0.56, "accel": 0.02, "wind": 1.05,
		"swirl": 0.56, "rate": 3.2, "ember": 0.40, "tint": Color(0.28, 0.27, 0.25, 0.78),
	},
	"electric-furnace": {
		"cat": "electric_furnaces", "base": false, "prio": 2, "style": STYLE_INDUSTRIAL_SMOKE,
		"offsets": [Vector2(0.0, -0.3)], "y_frac": 0.95, "y_fixed": -1.0,
		"r0": 0.26, "r1": 1.85, "life": 7.2, "vy": 0.44, "accel": 0.015, "wind": 0.9,
		"swirl": 0.40, "rate": 2.4, "ember": 0.35, "tint": Color(0.26, 0.25, 0.24, 0.74),
	},
	"pumpjack": {
		"cat": "drills", "base": false, "prio": 1, "style": STYLE_INDUSTRIAL_SMOKE,
		"offsets": [Vector2(0.0, -0.2)], "y_frac": 0.92, "y_fixed": -1.0,
		"r0": 0.22, "r1": 1.50, "life": 6.4, "vy": 0.40, "accel": 0.015, "wind": 0.85,
		"swirl": 0.34, "rate": 2.0, "ember": 0.15, "tint": Color(0.24, 0.23, 0.22, 0.72),
	},
	"centrifuge": {
		"cat": "assemblers", "base": false, "prio": 1, "style": STYLE_INDUSTRIAL_SMOKE,
		"offsets": [Vector2(0.0, 0.0)], "y_frac": 0.95, "y_fixed": -1.0,
		"r0": 0.24, "r1": 1.60, "life": 6.6, "vy": 0.40, "accel": 0.015, "wind": 0.85,
		"swirl": 0.36, "rate": 2.0, "ember": 0.10, "tint": Color(0.32, 0.31, 0.29, 0.65),
	},
	"crusher": {
		"cat": "assemblers", "base": false, "prio": 1, "style": STYLE_INDUSTRIAL_SMOKE,
		"offsets": [Vector2(0.0, 0.0)], "y_frac": 0.95, "y_fixed": -1.0,
		"r0": 0.22, "r1": 1.50, "life": 6.0, "vy": 0.38, "accel": 0.015, "wind": 0.8,
		"swirl": 0.34, "rate": 2.0, "ember": 0.10, "tint": Color(0.34, 0.32, 0.29, 0.68),
	},
}

const DEFAULT_ASSEMBLER_SMOKE := {
	"cat": "assemblers", "base": false, "prio": 0, "style": STYLE_INDUSTRIAL_SMOKE,
	"offsets": [Vector2(0.0, -0.2)], "y_frac": 0.95, "y_fixed": -1.0,
	"r0": 0.22, "r1": 1.45, "life": 6.0, "vy": 0.36, "accel": 0.015, "wind": 0.8,
	"swirl": 0.32, "rate": 1.6, "ember": 0.12, "tint": Color(0.30, 0.29, 0.27, 0.62),
}

## Ground-level mining drill dust profiles (always active in base game whenever drills run).
const DRILL_DUST_PROFILES: Dictionary = {
	"burner-mining-drill": {
		"prio": 2, "spread": 0.68, "y": 0.08, "r0": 0.30, "r1": 1.35,
		"life": 1.65, "vy": 0.46, "radial": 0.78, "rate": 5.2, "alpha": 0.80,
	},
	"electric-mining-drill": {
		"prio": 2, "spread": 0.62, "y": 0.08, "r0": 0.30, "r1": 1.32,
		"life": 1.75, "vy": 0.50, "radial": 0.72, "rate": 5.4, "alpha": 0.76,
	},
	"big-mining-drill": {
		"prio": 3, "spread": 1.48, "y": 0.08, "r0": 0.52, "r1": 2.35,
		"life": 2.25, "vy": 0.74, "radial": 1.12, "rate": 8.5, "alpha": 0.84,
	},
}

## `--recipe-tint=off`: a machine whose smoke takes its recipe's colour in Factorio smokes grey, as before.
static var recipe_tint := Switches.value("--recipe-tint", "on") != "off"


## The colour Factorio gives this machine's smoke pictures while it makes the recipe of its record (`extra.ai`), by the
## game's own list (`looks`: vt the tinted pictures, rt and tl the recipe's tints); null when none of its smoke takes one.
static func recipe_smoke_tint(looks: Dictionary, proto_name: String, ai: Variant) -> Variant:
	if not (ai is Array) or ai.size() < 2 or str(ai[0]) != "recipe":
		return null
	var pictures: Variant = (looks.get("vt", {}) as Dictionary).get(proto_name)
	var number: Variant = (looks.get("rt", {}) as Dictionary).get(str(ai[1]))
	if not (pictures is Array) or number == null:
		return null
	var four: Variant = (looks.get("tl", {}) as Dictionary).get(str(int(number)))
	if not (four is Array):
		return null
	for p: Variant in pictures:
		if not (p is Array) or p.size() < 2 or not str(p[0]).get_file().contains("smoke"):
			continue
		var slot := int(p[1]) - 1
		if slot < 0 or slot >= four.size() or not (four[slot] is String) or not Color.html_is_valid(four[slot]):
			continue
		var c := Color.html(four[slot])
		var a := clampf(c.a, 0.001, 1.0)  # Factorio's tints are already multiplied by their alpha
		return Color(minf(c.r / a, 1.0), minf(c.g / a, 1.0), minf(c.b / a, 1.0))
	return null


## Whether the GPU plumes draw machine smoke, drill dust, muzzle smoke and exhaust (else the
## SpriteFx smoke and BurnerFx wisps as before). Off by default: Settings > Graphics "Machine smoke &
## drill dust" (`[graphics] smoke_plumes`) or an add-on's api.fx style turns it on;
## `--machine-plumes=gpu` forces it on, `--machine-plumes=old` (or `=off`) off. refresh_enabled() keeps it.
static var enabled: bool = _forced() == 1
static var _setting_on := false
static var _setting_read := false


## 1: `--machine-plumes=gpu|on`, 0: `=old|off`, -1: none (the setting decides).
static func _forced() -> int:
	var v := Switches.value("--machine-plumes", "").to_lower()
	if v in ["gpu", "on", "true", "1"]:
		return 1
	if v in ["old", "off", "false", "0"]:
		return 0
	return -1


## `--plumes-sort=native|old` (default native).
static func _sort_mode_of(v: String) -> int:
	match v.to_lower():
		"old", "off":
			return SORT_OLD
	return SORT_NATIVE


## Sets `enabled` from the switch, the setting and an add-on's plume style; true when it changed.
static func refresh_enabled() -> bool:
	if not _setting_read:
		_setting_read = true
		_setting_on = bool(Settings.get_value("graphics", "smoke_plumes"))
	var f := _forced()
	var want := f == 1 or (f == -1 and (_setting_on or PlumeStyle.active))
	if want == enabled:
		return false
	enabled = want
	return true


## The instance view of `enabled` (Object.get() does not read static vars).
func is_on() -> bool:
	return enabled

class EmitterState:
	var key := ""
	var unit := 0
	var proto_name := ""
	var kind := "smoke"  # "smoke" or "dust"
	var style_kind := STYLE_DARK_COAL
	var vents: Array[Vector3] = []
	var spread := 0.0
	var r0 := 0.25
	var r1 := 1.6
	var life := 4.5
	var vy := 1.4
	var radial_kick := 0.0
	var wind_scale := 0.9
	var rise_accel := 0.10
	var swirl_amp := 0.35
	var rate := 3.0
	var ember := 0.4
	var tint := Color(0.2, 0.2, 0.2, 0.8)
	var _nat: Object = null
	var _nat_id := -1
	var _activity := 0.15
	var activity: float:
		get:
			if _nat != null and _nat_id >= 0:
				return float(_nat.call("emitter_activity", _nat_id))
			return _activity
		set(v):
			_activity = v
			if _nat != null and _nat_id >= 0:
				_nat.call("emitter_set_activity", _nat_id, v)
	var working := true
	var idle_target := 0.0
	var due := 0.0
	var vent_idx := 0
	var seen_gen := 0
	var ramp_up := 1.4
	var wind_down := 2.0

var in_space := false
var night := 0.0

var _mm: MultiMesh
var _mm_inst: MultiMeshInstance3D
var _mat: ShaderMaterial
var _cap: int = INITIAL_CAP
var _write_cursor := 0
var _sim_time := 0.0
## A puff's birth is its custom data, which Compatibility keeps in half floats (too coarse for a clock of minutes): at
## CLOCK_WRAP s the clock and the births go back by whole CLOCK_BACKs, longer than any puff lasts.
const CLOCK_WRAP := 128.0
const CLOCK_BACK := 64.0
var _time_base := 0.0  # taken off the clock so far: the shader's swirl and noise run on unbroken
var _puffs_emitted := 0
var _slot_xf: Array[Transform3D] = []
var _slot_col: Array[Color] = []
var _slot_cus: Array[Color] = []
var _slot_expire := PackedFloat32Array()
var _sort_timer := 0.0
var _sort_dirty := false
var _has_sorted := false
## Depth sort and upload (--plumes-sort): SORT_NATIVE = PlumeSortNative over the packed slot buffer, one
## buffer upload; SORT_OLD = every slot, per-instance setters.
const SORT_OLD := 0
const SORT_NATIVE := 2
const SLOT_STRIDE := 20  # MultiMesh buffer floats a slot: 12 transform, 4 colour, 4 custom
const SORT_GAP_DIRTY := 0.04  # s between re-sorts when only a puff was emitted
const SORT_GAP_IDLE := 0.25  # s between re-sorts with a still camera and nothing emitted
static var sort_mode: int = _sort_mode_of(Switches.value("--plumes-sort", ""))
var _slot_buf := PackedFloat32Array()  # the slots as the MultiMesh's buffer lays them out (not in SORT_OLD)
var _live := PackedInt32Array()  # slots written and possibly still alive (not in SORT_OLD)
var _native_sort: Object = null
var _last_out := PackedFloat32Array()  # the buffer the last sort uploaded (for tests)
var _last_cam_pos := Vector3(1e9, 1e9, 1e9)
var _last_cam_fwd := Vector3.FORWARD
var _emitters := {}  # String key -> EmitterState
var _dust_emitters: Array[EmitterState] = []
var _scan_timer := SCAN_INTERVAL  # first step scans immediately
var _scan_gen := 0
## --plumes-scan (default new): the slow scan (range over 120 tiles, or every machine) walks short per-chunk lists
## of the smoke-capable buildings (kept up from the world's entities_changed) in slices of SCAN_BUDGET_USEC a
## frame, then top-N picks and upserts in slices too, instead of every entity of every chunk in one frame.
static var scan_new := Switches.value("--plumes-scan", "new") != "old"
const SCAN_BUDGET_USEC := 800
var _idx := {}  # Vector2i chunk -> Array of packed chunk data
var _idx_protos: Object = null
var _idx_wired: Object = null
var _sc_active := false
var _sc_phase := 0  # 0 gathering chunks, 1 upserting
var _sc_chunks: Array = []
var _sc_i := 0
var _sc_focus := Vector2.ZERO
var _sc_cands: Array = []
var _sc_cand_map := {}  # unit -> [r, proto, prof, w_on]
var _sc_seen := {}
var _sc_unlimited := false
var _sc_r_sq := 0.0
var _sc_max_b := 0
var _sc_working_dict: Dictionary = {}
var _sc_arm_working: Dictionary = {}
var _sc_protos: ProtoDB = null
var _style_rev := -1
var _base_rev := 0
var _seen_base_rev := 0  # the settings' change the _cfg_* values were last read at
var _settings_listening := false
var _animator: Variant = null
var _store: SmokeStore = null  # the prototypes' smoke, null while it isn't used (_follow_store)
var _store_version := -1
var _vanilla: SmokeStore = null  # Factorio's own machines, for a bridge or a recorded picture without the list
var _vanilla_for := -1  # protos.version it was made for
var _smog_due := 0.0
var _cfg_smog_particles := true
var _cfg_smog_level := 0.0
var _cfg_vehicle_exhaust := true
var _tops := {}  # proto_name -> float height top
var _tops_gen := -1
var _proto_cache := {}  # proto_id -> Dictionary profile info (cached per revision/pack)
var _proto_cache_rev := -1
var _turbine_mesh: Mesh = null
var _turbine_vent := Vector2(0.0, 0.45)

var _cfg_enabled := true
var _cfg_height_scale := 1.0
var _cfg_width_scale := 1.0
var _cfg_opacity_scale := 1.0
var _cfg_rate_scale := 1.0
var _cfg_rise_speed := 1.0
var _cfg_wind_bend := 1.0
var _cfg_has_wind_dir := false
var _cfg_wind_dir := DEFAULT_WIND
var _cfg_range := 90.0
var _cfg_max_buildings := 80
var _cfg_only_working := true
var _cfg_categories := {}
var _cfg_drill_dust_scale := 1.0
var _cfg_ramp_up := 1.4
var _cfg_wind_down := 2.0
var _cfg_ember_strength := 0.35
var _cfg_coal_dark := Color(0.08, 0.078, 0.075)
var _cfg_coal_lit := Color(0.28, 0.27, 0.25)
var _cfg_ind_dark := Color(0.22, 0.21, 0.20)
var _cfg_ind_lit := Color(0.50, 0.48, 0.45)
var _cfg_steam_tint := Color(0.95, 0.97, 0.99)
var _cfg_ember_color := Color(0.65, 0.20, 0.04)
var _cfg_pol_dynamic := false
var _cfg_pol_sens := 1.15
var _cfg_pol_floor := 0.0
var _cfg_pol_boost := 0.0


func _ensure_native() -> Object:
	if _native_sort == null and NativeLibrary.ensure() and ClassDB.class_exists(&"PlumeSortNative"):
		_native_sort = ClassDB.instantiate(&"PlumeSortNative")
	return _native_sort


func _ready() -> void:
	_ensure_native()
	_ensure_mesh()
	if not _settings_listening:
		_settings_listening = true
		Settings.listen(_on_setting)


func _exit_tree() -> void:
	if _settings_listening:
		_settings_listening = false
		Settings.unlisten(_on_setting)
	# Unheard from here on: the next game asks again.
	_setting_read = false


func _on_setting(section: String, key: String) -> void:
	if section == "graphics":
		_base_rev += 1
		if key == "smoke_plumes":
			_setting_on = bool(Settings.get_value("graphics", "smoke_plumes"))
			_setting_read = true


func _ensure_mesh() -> void:
	if _mm_inst != null and is_instance_valid(_mm_inst):
		return
	var quad := QuadMesh.new()
	quad.size = Vector2(2.0, 2.0)

	_mat = ShaderMaterial.new()
	_mat.shader = PLUME_SHADER

	_mm = MultiMesh.new()
	_mm.transform_format = MultiMesh.TRANSFORM_3D
	_mm.use_colors = true
	_mm.use_custom_data = true
	_mm.mesh = quad
	_mm.instance_count = _cap
	_mm.visible_instance_count = _cap
	_zero_slots(0, _cap)

	_mm_inst = MultiMeshInstance3D.new()
	_mm_inst.name = "PlumesRing"
	_mm_inst.top_level = true
	_mm_inst.transform = Transform3D.IDENTITY
	_mm_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_mm_inst.extra_cull_margin = 16384.0
	_mm_inst.material_override = _mat
	_mm_inst.multimesh = _mm
	add_child(_mm_inst)


func _zero_slots(from_idx: int, to_idx: int) -> void:
	if _slot_xf.size() != _cap:
		_slot_xf.resize(_cap)
		_slot_col.resize(_cap)
		_slot_cus.resize(_cap)
	if _slot_expire.size() != _cap:
		_slot_expire.resize(_cap)
	var dead_xform := Transform3D(Basis(Vector3.ZERO, Vector3.ZERO, Vector3.ZERO), Vector3.ZERO)
	var dead_col := Color(0.0, 0.0, 0.0, 0.0)
	var dead_custom := Color(-1000.0, 0.0, 0.0, 0.0)
	for i in range(from_idx, to_idx):
		_slot_xf[i] = dead_xform
		_slot_col[i] = dead_col
		_slot_cus[i] = dead_custom
		_slot_expire[i] = -1.0
		if _mm != null and sort_mode == SORT_OLD:
			_mm.set_instance_transform(i, dead_xform)
			_mm.set_instance_color(i, dead_col)
			_mm.set_instance_custom_data(i, dead_custom)
	if sort_mode != SORT_OLD:
		if _slot_buf.size() != _cap * SLOT_STRIDE:
			_slot_buf.resize(_cap * SLOT_STRIDE)  # new floats are 0: zero basis, colour alpha 0 = dead
		if from_idx == 0 and to_idx == _cap:
			_slot_buf.fill(0.0)
			_live.clear()


func _grow_capacity() -> void:
	if _mm == null or _cap >= MAX_CAP:
		return
	var old_cap := _cap
	var new_cap := mini(MAX_CAP, _cap * 2)
	_cap = new_cap
	_slot_xf.resize(_cap)
	_slot_col.resize(_cap)
	_slot_cus.resize(_cap)
	_slot_expire.resize(_cap)
	_mm.instance_count = _cap
	_mm.visible_instance_count = _cap
	if sort_mode == SORT_OLD:
		for i in old_cap:
			_mm.set_instance_transform(i, _slot_xf[i])
			_mm.set_instance_color(i, _slot_col[i])
			_mm.set_instance_custom_data(i, _slot_cus[i])
	# else the next sort uploads the whole buffer once
	_zero_slots(old_cap, _cap)
	_sort_dirty = true


func _write_slot_raw(puffs: PackedFloat32Array, o: int) -> void:
	var idx := _write_cursor
	_write_cursor = (_write_cursor + 1) % _cap
	_puffs_emitted += 1
	var bx_vec := Vector3(puffs[o], puffs[o + 4], puffs[o + 8])
	var vel := Vector3(puffs[o + 1], puffs[o + 5], puffs[o + 9])
	var bz_vec := Vector3(puffs[o + 2], puffs[o + 6], puffs[o + 10])
	var birth := Vector3(puffs[o + 3], puffs[o + 7], puffs[o + 11])
	var xf := Transform3D(bx_vec, vel, bz_vec, birth)
	var col := Color(puffs[o + 12], puffs[o + 13], puffs[o + 14], puffs[o + 15])
	var cus := Color(puffs[o + 16], puffs[o + 17], puffs[o + 18], puffs[o + 19])
	var life := puffs[o + 20]
	_slot_xf[idx] = xf
	_slot_col[idx] = col
	_slot_cus[idx] = cus
	_slot_expire[idx] = _sim_time + life * 2.65
	_sort_dirty = true
	if sort_mode != SORT_OLD:
		var dst := idx * SLOT_STRIDE
		for k in SLOT_STRIDE:
			_slot_buf[dst + k] = puffs[o + k]
		_live.append(idx)
		return
	if _mm != null and not _has_sorted:
		_mm.set_instance_transform(idx, xf)
		_mm.set_instance_color(idx, col)
		_mm.set_instance_custom_data(idx, cus)


func _write_slot(xf: Transform3D, col: Color, cus: Color, life: float) -> void:
	var idx := _write_cursor
	_write_cursor = (_write_cursor + 1) % _cap
	_puffs_emitted += 1
	_slot_xf[idx] = xf
	_slot_col[idx] = col
	_slot_cus[idx] = cus
	_slot_expire[idx] = _sim_time + life * 2.65
	_sort_dirty = true
	if sort_mode != SORT_OLD:
		var o := idx * SLOT_STRIDE
		var b := xf.basis
		_slot_buf[o] = b.x.x
		_slot_buf[o + 1] = b.y.x
		_slot_buf[o + 2] = b.z.x
		_slot_buf[o + 3] = xf.origin.x
		_slot_buf[o + 4] = b.x.y
		_slot_buf[o + 5] = b.y.y
		_slot_buf[o + 6] = b.z.y
		_slot_buf[o + 7] = xf.origin.y
		_slot_buf[o + 8] = b.x.z
		_slot_buf[o + 9] = b.y.z
		_slot_buf[o + 10] = b.z.z
		_slot_buf[o + 11] = xf.origin.z
		_slot_buf[o + 12] = col.r
		_slot_buf[o + 13] = col.g
		_slot_buf[o + 14] = col.b
		_slot_buf[o + 15] = col.a
		_slot_buf[o + 16] = cus.r
		_slot_buf[o + 17] = cus.g
		_slot_buf[o + 18] = cus.b
		_slot_buf[o + 19] = cus.a
		_live.append(idx)
		return
	if _mm != null and not _has_sorted:
		_mm.set_instance_transform(idx, xf)
		_mm.set_instance_color(idx, col)
		_mm.set_instance_custom_data(idx, cus)


func clear() -> void:
	if _native_sort != null:
		_native_sort.call("emitter_clear")
	_emitters.clear()
	_dust_emitters.clear()
	_tops.clear()
	_proto_cache.clear()
	_idx.clear()
	_sc_active = false
	_turbine_mesh = null
	_scan_timer = SCAN_INTERVAL
	_write_cursor = 0
	_sort_dirty = false
	_has_sorted = false
	_live.clear()
	if _mm != null:
		_zero_slots(0, _cap)
		_mm.visible_instance_count = 0 if sort_mode != SORT_OLD else _cap


func status_counts() -> Dictionary:
	var active := 0
	var winding := 0
	for k in _emitters:
		var e: EmitterState = _emitters[k]
		if e.working:
			active += 1
		else:
			winding += 1
	return {
		"emitters": _emitters.size(),
		"active": active,
		"winding_down": winding,
		"puffs_emitted": _puffs_emitted,
		"cap": _cap,
	}


## Pure profile lookup for a prototype given add-on category overrides.
## Returns {"smoke": Dictionary or {}, "dust": Dictionary or {}}.
static func profile_for(proto_name: String, proto_type: String, categories: Dictionary = {}) -> Dictionary:
	var smoke := {}
	if SMOKE_PROFILES.has(proto_name):
		var sp: Dictionary = SMOKE_PROFILES[proto_name]
		var cat: String = str(sp.get("cat", "realistic"))
		var base_on: bool = bool(sp.get("base", false))
		var allowed: bool = bool(categories[cat]) if categories.has(cat) else base_on
		if allowed:
			smoke = sp
	elif bool(categories.get("assemblers", false)) and proto_type == "assembling-machine":
		smoke = DEFAULT_ASSEMBLER_SMOKE

	var dust := {}
	if DRILL_DUST_PROFILES.has(proto_name):
		dust = DRILL_DUST_PROFILES[proto_name]
	return {"smoke": smoke, "dust": dust}


func _sync_style_if_needed() -> bool:
	var rev: int = PlumeStyle.revision
	var want_rev := rev if PlumeStyle.active and not in_space else -1000 - _base_rev
	# An add-on's style has its own revision; the smog and exhaust settings are read under it too.
	if _style_rev == want_rev and _seen_base_rev == _base_rev:
		return false
	_style_rev = want_rev
	_seen_base_rev = _base_rev
	_proto_cache.clear()
	_idx.clear()
	_sc_active = false
	_proto_cache_rev = want_rev

	if PlumeStyle.active and not in_space:
		var st: Dictionary = PlumeStyle.state
		_cfg_enabled = bool(st.get("enabled", true))
		_cfg_height_scale = float(st.get("height_scale", 1.0))
		_cfg_width_scale = float(st.get("width_scale", 1.0))
		_cfg_opacity_scale = float(st.get("opacity_scale", 1.0))
		_cfg_rate_scale = float(st.get("rate_scale", 1.0))
		_cfg_rise_speed = float(st.get("rise_speed_scale", 1.0))
		_cfg_wind_bend = float(st.get("wind_bend", 1.0))
		_cfg_has_wind_dir = bool(st.get("has_wind_dir", false))
		_cfg_wind_dir = st.get("wind_dir", DEFAULT_WIND) as Vector2
		_cfg_range = float(st.get("range", 90.0))
		_cfg_max_buildings = int(st.get("max_buildings", 80))
		_cfg_only_working = bool(st.get("only_working", true))
		var cats: Variant = st.get("categories", {})
		_cfg_categories = cats as Dictionary if cats is Dictionary else {}
		_cfg_drill_dust_scale = float(st.get("drill_dust_scale", 1.0))
		_cfg_ramp_up = float(st.get("ramp_up_sec", 1.4))
		_cfg_wind_down = float(st.get("wind_down_sec", 2.0))
		_cfg_ember_strength = float(st.get("ember_strength", 0.35))
		_cfg_coal_dark = st.get("coal_dark", Color(0.08, 0.078, 0.075)) as Color
		_cfg_coal_lit = st.get("coal_lit", Color(0.28, 0.27, 0.25)) as Color
		_cfg_ind_dark = st.get("industrial_dark", Color(0.22, 0.21, 0.20)) as Color
		_cfg_ind_lit = st.get("industrial_lit", Color(0.50, 0.48, 0.45)) as Color
		_cfg_steam_tint = st.get("steam_tint", Color(0.95, 0.97, 0.99)) as Color
		_cfg_ember_color = st.get("ember_color", Color(0.65, 0.20, 0.04)) as Color
		_cfg_pol_dynamic = bool(st.get("pollution_dynamic", false))
		_cfg_pol_sens = float(st.get("pollution_sensitivity", 1.15))
		_cfg_pol_floor = float(st.get("pollution_floor", 0.0))
		_cfg_pol_boost = float(st.get("pollution_boost", 0.0))
	else:
		var plumes_on := enabled
		var amt := float(Settings.get_value("graphics", "smoke_amount")) if Settings.has_value("graphics", "smoke_amount") else 1.0
		var rise := float(Settings.get_value("graphics", "smoke_rise_speed")) if Settings.has_value("graphics", "smoke_rise_speed") else 1.0
		var dist := float(Settings.get_value("graphics", "smoke_distance")) if Settings.has_value("graphics", "smoke_distance") else 180.0
		_cfg_smog_particles = bool(Settings.get_value("graphics", "smog_particles")) if Settings.has_value("graphics", "smog_particles") else true
		_cfg_smog_level = float(Settings.get_value("graphics", "smog")) if Settings.has_value("graphics", "smog") else 0.0
		_cfg_vehicle_exhaust = bool(Settings.get_value("graphics", "vehicle_exhaust")) if Settings.has_value("graphics", "vehicle_exhaust") else true
		_cfg_enabled = plumes_on
		_cfg_height_scale = 1.0
		_cfg_width_scale = 1.0
		_cfg_opacity_scale = clampf(amt, 0.0, 2.0)
		_cfg_rate_scale = clampf(amt, 0.0, 2.0)
		_cfg_rise_speed = clampf(rise, 0.3, 2.0)
		_cfg_wind_bend = 1.0
		_cfg_has_wind_dir = false
		_cfg_wind_dir = DEFAULT_WIND
		_cfg_range = clampf(dist, 40.0, 320.0)
		_cfg_max_buildings = 120
		_cfg_only_working = true
		_cfg_categories = {}
		_cfg_drill_dust_scale = clampf(amt, 0.0, 2.0)
		_cfg_ramp_up = 1.4
		_cfg_wind_down = 2.0
		_cfg_ember_strength = 0.35
		_cfg_coal_dark = Color(0.08, 0.078, 0.075)
		_cfg_coal_lit = Color(0.28, 0.27, 0.25)
		_cfg_ind_dark = Color(0.22, 0.21, 0.20)
		_cfg_ind_lit = Color(0.50, 0.48, 0.45)
		_cfg_steam_tint = Color(0.95, 0.97, 0.99)
		_cfg_ember_color = Color(0.65, 0.20, 0.04)
		_cfg_pol_dynamic = false
		_cfg_pol_sens = 1.15
		_cfg_pol_floor = 0.0
		_cfg_pol_boost = 0.0
	if PlumeStyle.active and not in_space:
		_cfg_smog_particles = bool(Settings.get_value("graphics", "smog_particles")) if Settings.has_value("graphics", "smog_particles") else true
		_cfg_smog_level = float(Settings.get_value("graphics", "smog")) if Settings.has_value("graphics", "smog") else 0.0
		_cfg_vehicle_exhaust = bool(Settings.get_value("graphics", "vehicle_exhaust")) if Settings.has_value("graphics", "vehicle_exhaust") else true
	return true


func _active_wind() -> Vector2:
	var game := SceneLight.wind_way()
	var wind := game if game != Vector2.ZERO and not _cfg_has_wind_dir else _cfg_wind_dir
	if SmokeStore.enabled:
		return wind
	if not _cfg_has_wind_dir and WeatherState.active and not in_space:
		var ww: Variant = WeatherState.state.get("wind", DEFAULT_WIND)
		if ww is Vector2:
			wind = ww as Vector2
	return wind


var _told := []  # what _sync_shader() last told the material, but for the clock


func _sync_shader() -> void:
	if _mat == null:
		return
	var wind := _active_wind()
	var fade_d := _cfg_range if _cfg_range < 320.0 else 420.0
	_mat.set_shader_parameter("sim_time", _sim_time)
	_mat.set_shader_parameter("anim_time", _time_base + _sim_time)
	var lit: Vector3 = SceneLight.left if SmokeStore.enabled else -Vector3.ONE
	# (The rest are settings, the wind and the light: told when one of them changed, not some twenty numbers a frame.)
	var told: Array = [_mat, _cfg_height_scale, _cfg_width_scale, _cfg_opacity_scale, _cfg_enabled, _cfg_rise_speed,
		_cfg_wind_bend, fade_d, wind, night, lit, _cfg_coal_dark, _cfg_coal_lit, _cfg_ind_dark, _cfg_ind_lit, _cfg_steam_tint,
		_cfg_ember_color, _cfg_ember_strength, _cfg_pol_dynamic, _cfg_pol_sens, _cfg_pol_floor, _cfg_pol_boost]
	if told == _told:
		return
	_told = told
	_mat.set_shader_parameter("height_scale", _cfg_height_scale)
	_mat.set_shader_parameter("width_scale", _cfg_width_scale)
	_mat.set_shader_parameter("opacity_scale", _cfg_opacity_scale if _cfg_enabled else 0.0)
	_mat.set_shader_parameter("rise_speed_scale", _cfg_rise_speed)
	_mat.set_shader_parameter("wind_bend", _cfg_wind_bend)
	_mat.set_shader_parameter("fade_dist", fade_d)
	_mat.set_shader_parameter("wind_dir", Vector3(wind.x, 0.0, wind.y))
	_mat.set_shader_parameter("sun_dir", DEFAULT_SUN)
	_mat.set_shader_parameter("night_factor", night)
	_mat.set_shader_parameter("scene_light", lit)
	_mat.set_shader_parameter("coal_dark", _cfg_coal_dark)
	_mat.set_shader_parameter("coal_lit", _cfg_coal_lit)
	_mat.set_shader_parameter("industrial_dark", _cfg_ind_dark)
	_mat.set_shader_parameter("industrial_lit", _cfg_ind_lit)
	_mat.set_shader_parameter("steam_tint", _cfg_steam_tint)
	_mat.set_shader_parameter("ember_color", _cfg_ember_color)
	_mat.set_shader_parameter("ember_strength", _cfg_ember_strength)
	_mat.set_shader_parameter("pollution_dynamic", 1.0 if _cfg_pol_dynamic else 0.0)
	_mat.set_shader_parameter("pollution_sensitivity", _cfg_pol_sens)
	_mat.set_shader_parameter("pollution_floor", _cfg_pol_floor)
	_mat.set_shader_parameter("pollution_boost", _cfg_pol_boost)


func step(world: Object, focus: Vector2, delta: float) -> void:
	_ensure_mesh()
	if in_space:
		return  # not shown on a platform: nothing to keep up
	if world == null:
		_sync_shader()
		return
	_animator = world.get("animator")
	var style_changed := _sync_style_if_needed()
	style_changed = _follow_store(world) or style_changed
	if MomentHold.on:
		_sync_shader()
		return

	_sim_time += maxf(delta, 0.0)
	if _sim_time >= CLOCK_WRAP:
		_turn_clock_back()
	_sync_shader()
	_step_ambient_smog(world, focus, delta)

	# At smoke amount 0 no machine or drill smokes: not looked for and not stepped.
	var smoking := _cfg_rate_scale > 0.0 or _cfg_drill_dust_scale > 0.0
	_scan_timer += delta
	var tp_sc := Time.get_ticks_usec() if Probing.on else 0
	if not smoking:
		pass
	elif scan_new:
		_scan_pump(world, focus, style_changed)
	elif style_changed or _scan_timer >= SCAN_INTERVAL:
		_scan_timer = 0.0
		_scan(world, focus)
	if tp_sc > 0:
		Probing.add("pl_scan", tp_sc)

	if smoking and not _emitters.is_empty():
		var tp_em := Time.get_ticks_usec() if Probing.on else 0
		var nat := _ensure_native()
		if nat != null:
			var plunge_handles := PackedInt64Array()
			var plunge_vals := PackedFloat32Array()
			if not _dust_emitters.is_empty() and _animator != null and _animator.has_method("drill_plunge_factor"):
				for de: EmitterState in _dust_emitters:
					if de._nat_id >= 0:
						plunge_handles.append(de._nat_id)
						plunge_vals.append(float(_animator.drill_plunge_factor(de.unit, de.proto_name)))
			if _store != null:
				nat.call("set_source_budget", focus.x, focus.y, SOURCE_BUDGET)
			var emitted_n := int(nat.call("step_emitters", delta, _sim_time, _cfg_enabled,
				_cfg_opacity_scale, _cfg_rate_scale, _cfg_drill_dust_scale, plunge_handles, plunge_vals))
			var erased: PackedStringArray = nat.call("get_erased_keys")
			for ek in erased:
				var de_old: Variant = _emitters.get(ek)
				if de_old != null and (de_old as EmitterState).kind == "dust":
					_dust_emitters.erase(de_old)
				_emitters.erase(ek)
			var cap_need := int(nat.call("get_cap_need"))
			if cap_need > int(_cap * 0.85) and _cap < MAX_CAP:
				_grow_capacity()
			if emitted_n > 0:
				var puffs: PackedFloat32Array = nat.call("get_emitted_puffs")
				var hills_on := GroundHeight.is_on()
				for pi in emitted_n:
					var po := pi * 21
					if hills_on and puffs[po + 17] >= 0.85:
						puffs[po + 7] = GroundHeight.at(puffs[po + 3], puffs[po + 11]) + 0.08
					_write_slot_raw(puffs, po)
		else:
			var cap_need := 0
			var to_erase: Array[String] = []
			for key in _emitters:
				var e: EmitterState = _emitters[key]
				var target := 1.0 if e.working else e.idle_target
				if e.activity < target:
					e.activity = minf(target, e.activity + delta / maxf(e.ramp_up, 0.05))
				elif e.activity > target:
					e.activity = maxf(target, e.activity - delta / maxf(e.wind_down, 0.05))

				if not e.working and e.activity <= 0.002:
					to_erase.append(str(key))
					continue

				if e.kind == "dust" and (not _cfg_enabled or _cfg_drill_dust_scale <= 0.01):
					to_erase.append(str(key))
					continue
				if e.kind == "smoke" and (not _cfg_enabled or _cfg_opacity_scale <= 0.01):
					continue

				var rate_mult := _cfg_drill_dust_scale if e.kind == "dust" else _cfg_rate_scale
				var plunge := 1.0
				if e.kind == "dust" and _animator != null and _animator.has_method("drill_plunge_factor"):
					plunge = float(_animator.drill_plunge_factor(e.unit, e.proto_name))
				var act_rate := ((0.30 + 0.70 * e.activity) if e.kind == "smoke" else e.activity) * plunge
				var eff_rate := e.rate * rate_mult * act_rate
				if eff_rate <= 0.01:
					continue

				cap_need += int(ceil(eff_rate * e.life))
				e.due -= delta * eff_rate
				while e.due <= 0.0:
					e.due += randf_range(0.82, 1.18)
					_emit_puff(e)

			for k in to_erase:
				_emitters.erase(k)

			if cap_need > int(_cap * 0.85) and _cap < MAX_CAP:
				_grow_capacity()

		if tp_em > 0:
			Probing.add("pl_emit", tp_em)

	var tp_so := Time.get_ticks_usec() if Probing.on else 0
	_depth_sort_puffs(delta)
	if tp_so > 0:
		Probing.add("pl_sort", tp_so)


func _turn_clock_back() -> void:
	var back := (floorf(_sim_time / CLOCK_BACK) - 1.0) * CLOCK_BACK
	_sim_time -= back
	_time_base += back
	for i in _cap:
		var cus := _slot_cus[i]
		cus.r = maxf(cus.r - back, -1000.0)
		_slot_cus[i] = cus
		_slot_expire[i] -= back
		if sort_mode != SORT_OLD:
			_slot_buf[i * SLOT_STRIDE + 16] = cus.r
		elif _mm != null and not _has_sorted:
			_mm.set_instance_custom_data(i, cus)
	# Sorted and uploaded this frame: the old births would show nothing under the new clock.
	_sort_dirty = true
	_last_cam_pos = Vector3(1e9, 1e9, 1e9)


## Takes up the prototypes' smoke when the bridge has listed it, or drops it (another game, an add-on's plume style);
## true when what machines smoke changed. Needs a native library that knows sources.
func _follow_store(world: Object) -> bool:
	var protos: ProtoDB = world.get("protos")
	var store: SmokeStore = protos.smoke if protos != null else null
	if store != null and not (SmokeStore.enabled and not PlumeStyle.active):
		store = null
	if store != null and not store.ready:
		if _vanilla == null or _vanilla_for != protos.version:
			_vanilla = SmokeStore.vanilla(protos.entities_by_name)
			_vanilla_for = protos.version
			_store_version = -1
		store = _vanilla
	if store != null:
		var nat := _ensure_native()
		if nat == null or not nat.has_method("has_sources"):
			store = null
	var version := store.version if store != null else -1
	if version == _store_version and store == _store:
		return false
	_store = store
	_store_version = version
	_proto_cache.clear()
	_idx.clear()
	_sc_active = false
	return true


func _depth_sort_puffs(delta: float) -> void:
	if _mm == null:
		return
	var vp := get_viewport()
	var cam := vp.get_camera_3d() if vp != null else null
	if cam == null:
		return
	var cam_pos := cam.global_position
	var cam_fwd := -cam.global_transform.basis.z
	_sort_timer += maxf(delta, 0.0)
	var moved := cam_pos.distance_squared_to(_last_cam_pos) > 0.25
	var turned := cam_fwd.dot(_last_cam_fwd) < 0.9995
	if sort_mode == SORT_OLD:
		if not _sort_dirty and not moved and not turned and _sort_timer < 0.03:
			return
	elif not moved and not turned:
		# Still camera: puffs only drift, so a re-sort for an emission waits a little, an idle one longer.
		if _sort_timer < (SORT_GAP_DIRTY if _sort_dirty else SORT_GAP_IDLE):
			return
		if not _sort_dirty and _live.is_empty() and _has_sorted:
			_sort_timer = 0.0
			return
	_sort_timer = 0.0
	_sort_dirty = false
	_last_cam_pos = cam_pos
	_last_cam_fwd = cam_fwd
	if sort_mode == SORT_OLD:
		_depth_sort_with_camera(cam_pos, cam_fwd)
	else:
		_depth_sort_fast(cam_pos, cam_fwd)


## The sort inputs the GDScript and native paths share (see PlumeSortNative.sort).
func _sort_params(cam_pos: Vector3, cam_fwd: Vector3) -> PackedFloat64Array:
	var wvec := _active_wind()
	var wxz := wvec.normalized() if wvec.length_squared() > 1e-6 else Vector2(0.92, 0.39)
	var ps := PackedFloat64Array()
	ps.resize(14)
	ps[0] = cam_pos.x
	ps[1] = cam_pos.y
	ps[2] = cam_pos.z
	ps[3] = cam_fwd.x
	ps[4] = cam_fwd.y
	ps[5] = cam_fwd.z
	ps[6] = wxz.x
	ps[7] = wxz.y
	ps[8] = maxf(_cfg_height_scale, 0.25)
	ps[9] = maxf(_cfg_rise_speed, 0.30)
	ps[10] = maxf(_cfg_wind_bend, 0.0)
	ps[11] = 1.45 if _cfg_pol_boost > 0.01 else 1.0
	ps[12] = _sim_time
	ps[13] = _cfg_wind_bend
	return ps


## Sorts the live puffs and uploads the MultiMesh buffer once (PlumeSortNative).
func _depth_sort_fast(cam_pos: Vector3, cam_fwd: Vector3) -> PackedInt32Array:
	_has_sorted = true
	var ps := _sort_params(cam_pos, cam_fwd)
	if _native_sort == null and NativeLibrary.ensure() and ClassDB.class_exists(&"PlumeSortNative"):
		_native_sort = ClassDB.instantiate(&"PlumeSortNative")
	if _native_sort == null:
		return PackedInt32Array()
	var n := int(_native_sort.call("sort", _slot_buf, _live, ps, _cap))
	_live = _native_sort.call("get_live")
	var sorted_idx: PackedInt32Array = _native_sort.call("get_sorted")
	var out: PackedFloat32Array = _native_sort.call("get_out")
	_last_out = out
	if n == 0:
		_mm.visible_instance_count = 0
		return PackedInt32Array()
	RenderingServer.multimesh_set_buffer(_mm.get_rid(), out)
	_mm.visible_instance_count = n
	return sorted_idx


func _puff_world_pos(xf: Transform3D, cus: Color, wxz: Vector2, h_s: float, spd_s: float, wind_b: float) -> Vector3:
	var life := xf.basis.x.z
	var age := maxf(_sim_time - cus.r, 0.0)
	var style_kind := cus.g
	var is_dust := style_kind >= 0.85
	var is_source := style_kind > 0.39 and style_kind < 0.46
	var eff_life := life if is_dust or is_source else ((life * clampf(h_s, 0.40, 2.50)) / spd_s)
	var t := clampf(age / maxf(eff_life, 0.001), 0.0, 1.0)
	var vel := xf.basis.y
	var wind_s := xf.basis.z.x
	var accel_y := xf.basis.z.y
	if is_dust:
		var drag_t := (1.0 - exp(-age * 1.8)) / 1.8
		var y_off := maxf(0.0, vel.y * drag_t - 0.14 * age * age)
		var wind_d := wind_s * 0.35 * age * maxf(_cfg_wind_bend, 0.25)
		return xf.origin + Vector3(vel.x * drag_t + wxz.x * wind_d, y_off, vel.z * drag_t + wxz.y * wind_d)
	if is_source:
		var k := clampf(accel_y, 0.0, 1.0)
		var rise := (1.0 - pow(k, age * 60.0)) / (60.0 * (1.0 - k)) if k < 0.99999 else age
		var w_d := wind_s * wind_b * age
		return xf.origin + Vector3(wxz.x * w_d + vel.x * age, vel.y * spd_s * rise, wxz.y * w_d + vel.z * age)
	var y_off := vel.y * spd_s * age + 0.5 * accel_y * spd_s * age * age
	var w_fac := wind_s * wind_b * pow(t, 1.45) * (1.8 + y_off * 0.42)
	return xf.origin + Vector3(wxz.x * w_fac + vel.x * age, y_off, wxz.y * w_fac + vel.z * age)


## O(N) 512-bucket back-to-front sort of live puffs by actual drifted world depth along cam_fwd,
## so adjacent dark smoke and light steam composite cleanly without popping through each other.
func _depth_sort_with_camera(cam_pos: Vector3, cam_fwd: Vector3) -> PackedInt32Array:
	if _mm == null:
		return PackedInt32Array()
	_has_sorted = true
	var wvec := _active_wind()
	var wxz := wvec.normalized() if wvec.length_squared() > 1e-6 else Vector2(0.92, 0.39)
	var h_s := maxf(_cfg_height_scale, 0.25)
	var spd_s := maxf(_cfg_rise_speed, 0.30)
	var wind_b := maxf(_cfg_wind_bend, 0.0)
	var pol_life_mult := 1.45 if _cfg_pol_boost > 0.01 else 1.0
	var live_idx := PackedInt32Array()
	var live_depth := PackedFloat32Array()
	var min_d := INF
	var max_d := -INF
	for i in _cap:
		var col := _slot_col[i]
		if col.a <= 0.001:
			continue
		var xf := _slot_xf[i]
		var life := xf.basis.x.z
		if life <= 0.001:
			continue
		var cus := _slot_cus[i]
		var age := _sim_time - cus.r
		var own_life := cus.g >= 0.85 or (cus.g > 0.39 and cus.g < 0.46)  # dust and a prototype's source
		var eff_life := life if own_life else ((life * clampf(h_s * pol_life_mult, 0.40, 2.50)) / spd_s)
		if age < -0.05 or age >= eff_life:
			continue
		var pos := _puff_world_pos(xf, cus, wxz, h_s, spd_s, wind_b)
		var d := (pos - cam_pos).dot(cam_fwd)
		if d < -3.0:
			continue
		live_idx.append(i)
		live_depth.append(d)
		if d < min_d:
			min_d = d
		if d > max_d:
			max_d = d
	var live_n := live_idx.size()
	if live_n == 0:
		_mm.visible_instance_count = 0
		return PackedInt32Array()
	const BUCKETS := 512
	var span := maxf(max_d - min_d, 0.001)
	var inv_span := float(BUCKETS - 1) / span
	var counts := PackedInt32Array()
	counts.resize(BUCKETS)
	for j in live_n:
		# Bucket 0 = farthest (largest depth), bucket BUCKETS - 1 = nearest (smallest depth)
		var b := clampi(int((max_d - live_depth[j]) * inv_span), 0, BUCKETS - 1)
		counts[b] += 1
	var offsets := PackedInt32Array()
	offsets.resize(BUCKETS)
	var acc := 0
	for b in BUCKETS:
		offsets[b] = acc
		acc += counts[b]
	var sorted_idx := PackedInt32Array()
	sorted_idx.resize(live_n)
	for j in live_n:
		var b := clampi(int((max_d - live_depth[j]) * inv_span), 0, BUCKETS - 1)
		var out_pos := offsets[b]
		offsets[b] = out_pos + 1
		sorted_idx[out_pos] = live_idx[j]
	for k in live_n:
		var src := sorted_idx[k]
		_mm.set_instance_transform(k, _slot_xf[src])
		_mm.set_instance_color(k, _slot_col[src])
		_mm.set_instance_custom_data(k, _slot_cus[src])
	_mm.visible_instance_count = live_n
	return sorted_idx


func _proto_profile(proto: ProtoDB.EntityProto) -> Dictionary:
	if _proto_cache.has(proto.id):
		return _proto_cache[proto.id]
	var prof := profile_for(proto.name, proto.type, _cfg_categories)
	if _store != null:
		prof["smoke"] = source_profile(_store, proto, prof["smoke"])
	_proto_cache[proto.id] = prof
	return prof


## What a machine smokes by its prototype: its sources, with the table's places of the model's chimneys; the table's
## whole entry for a machine whose smoke is a picture of its own (a chemical plant); {} for one that has none.
static func source_profile(store: SmokeStore, proto: ProtoDB.EntityProto, table: Dictionary) -> Dictionary:
	if not store.sources.has(proto.id):
		return table if store.pictures.has(proto.id) else {}
	var out := {"sources": store.sources[proto.id], "prio": 1, "arm": proto.type == "inserter"}
	if SMOKE_PROFILES.has(proto.name):
		var known: Dictionary = SMOKE_PROFILES[proto.name]
		out["prio"] = known["prio"]
		out["chimney"] = known
	return out


func _scan(world: Object, focus: Vector2) -> void:
	_scan_gen += 1
	var protos: ProtoDB = world.protos
	if protos == null or not _cfg_enabled:
		_mark_unseen_off({})
		return

	var scan_range := _cfg_range
	var unlimited_range := scan_range >= 320.0
	var unlimited_count := _cfg_max_buildings >= 200
	var max_b := 5000 if unlimited_count else _cfg_max_buildings
	var candidates: Array = []
	var working_dict: Dictionary = world.working
	var animator: Variant = world.get("animator")
	var arm_working: Dictionary = animator.arm_working if animator != null and animator.get("arm_working") is Dictionary else {}

	if _cfg_only_working and not unlimited_range and scan_range <= 120.0:
		# Fast path: only inspect working machines + moving inserters in range.
		var near_units: Array = world.working_near(focus, scan_range)
		var r_sq := scan_range * scan_range
		for unit in near_units:
			var r: Variant = world.entities.get(unit)
			if r == null:
				continue
			var d_sq: float = r.pos.distance_squared_to(focus)
			if d_sq > r_sq:
				continue
			var proto: ProtoDB.EntityProto = protos.entity(r.proto_id)
			if proto == null:
				continue
			var prof := _proto_profile(proto)
			var sp: Dictionary = prof["smoke"]
			var dp: Dictionary = prof["dust"]
			if sp.is_empty() and dp.is_empty():
				continue
			var w_on := int(working_dict.get(unit, 0)) == 1
			if not w_on:
				continue
			var prio := maxi(int(sp.get("prio", 0)), int(dp.get("prio", 0)))
			candidates.append([prio, d_sq, unit, r, proto, prof, true])
		# Moving burner inserters come from arm_working (checked by distance in near chunks).
		if _cfg_categories.get("realistic", true):
			for unit in arm_working:
				var r: Variant = world.entities.get(unit)
				if r == null:
					continue
				var d_sq: float = r.pos.distance_squared_to(focus)
				if d_sq > r_sq:
					continue
				var proto: ProtoDB.EntityProto = protos.entity(r.proto_id)
				if proto == null or proto.type != "inserter":
					continue
				var prof := _proto_profile(proto)
				if bool((prof["smoke"] as Dictionary).get("arm", false)):
					candidates.append([0, d_sq, unit, r, proto, prof, true])
	else:
		# Chunk walk (all loaded chunks up to scan_range, or all loaded when >= 320).
		var r_sq := scan_range * scan_range
		var min_cx := -1000000
		var max_cx := 1000000
		var min_cy := -1000000
		var max_cy := 1000000
		if not unlimited_range:
			var lo := _chunk_of(focus - Vector2(scan_range, scan_range))
			var hi := _chunk_of(focus + Vector2(scan_range, scan_range))
			min_cx = lo.x
			max_cx = hi.x
			min_cy = lo.y
			max_cy = hi.y
		for chunk_coord: Vector2i in world.chunks:
			if chunk_coord.x < min_cx or chunk_coord.x > max_cx or chunk_coord.y < min_cy or chunk_coord.y > max_cy:
				continue
			var cv: Variant = world.chunks[chunk_coord]
			if cv == null:
				continue
			var ents: Dictionary = cv.entities
			for rec_v in ents.values():
				var r: Variant = rec_v
				var d_sq: float = r.pos.distance_squared_to(focus)
				if not unlimited_range and d_sq > r_sq:
					continue
				var proto: ProtoDB.EntityProto = protos.entity(r.proto_id)
				if proto == null:
					continue
				var prof := _proto_profile(proto)
				var sp: Dictionary = prof["smoke"]
				var dp: Dictionary = prof["dust"]
				if sp.is_empty() and dp.is_empty():
					continue
				var u: int = r.unit
				var w_on := false
				if bool(sp.get("arm", false)):
					w_on = arm_working.has(u)
				else:
					w_on = int(working_dict.get(u, 0)) == 1
				if _cfg_only_working and not w_on:
					continue
				var prio := maxi(int(sp.get("prio", 0)), int(dp.get("prio", 0)))
				candidates.append([prio, d_sq, u, r, proto, prof, w_on])

	if max_b > 0 and candidates.size() > max_b:
		var nat := _ensure_native()
		if nat != null:
			var prios := PackedInt32Array()
			var d_sqs := PackedFloat32Array()
			prios.resize(candidates.size())
			d_sqs.resize(candidates.size())
			for i in candidates.size():
				var c: Array = candidates[i]
				prios[i] = int(c[0])
				d_sqs[i] = float(c[1])
			var picked_idx: PackedInt32Array = nat.call("scan_select_arrays", prios, d_sqs, max_b)
			var picked: Array = []
			picked.resize(picked_idx.size())
			for k in picked_idx.size():
				picked[k] = candidates[picked_idx[k]]
			candidates = picked
		else:
			candidates.sort_custom(func(a: Array, b: Array) -> bool:
				if int(a[0]) != int(b[0]):
					return int(a[0]) > int(b[0])
				return float(a[1]) < float(b[1])
			)
			candidates.resize(max_b)

	var seen_entities := {}
	for c: Array in candidates:
		_upsert_candidate(c, world, seen_entities)

	_mark_unseen_off(seen_entities)


func _upsert_candidate(c: Array, world: Object, seen_entities: Dictionary) -> void:
	var u: int = int(c[2])
	var r: Variant = c[3]
	var proto: ProtoDB.EntityProto = c[4]
	var prof: Dictionary = c[5]
	var w_on: bool = bool(c[6])
	var sp: Dictionary = prof["smoke"]
	var dp: Dictionary = prof["dust"]

	if sp.has("sources"):
		if w_on:
			_upsert_sources(u, r, proto, sp, seen_entities)
	elif not sp.is_empty():
		var sk := "s:%d" % u
		if bool(sp.get("arm", false)) and not w_on:
			pass  # idle burner inserters do not smolder
		else:
			seen_entities[sk] = true
			_upsert_smoke_emitter(sk, u, r, proto, sp, w_on)

	if not dp.is_empty() and w_on and _cfg_drill_dust_scale > 0.01:
		var dk := "d:%d" % u
		seen_entities[dk] = true
		_upsert_dust_emitter(dk, u, r, proto, dp, world)


## The chunk's smoke-capable records, read once and kept until the world says the chunk's entities changed.
func _chunk_index(protos: ProtoDB, coord: Vector2i, cv: Variant) -> Array:
	var got: Variant = _idx.get(coord)
	if got != null:
		return got
	var units := PackedInt32Array()
	var pos_xy := PackedFloat32Array()
	var prios := PackedInt32Array()
	var is_arm := PackedByteArray()
	var recs: Array = []
	for rec_v in (cv.entities as Dictionary).values():
		var r: Variant = rec_v
		var proto: ProtoDB.EntityProto = protos.entity(r.proto_id)
		if proto == null:
			continue
		var prof := _proto_profile(proto)
		var sp: Dictionary = prof["smoke"]
		var dp: Dictionary = prof["dust"]
		if sp.is_empty() and dp.is_empty():
			continue
		units.append(int(r.unit))
		pos_xy.append(float(r.pos.x))
		pos_xy.append(float(r.pos.y))
		prios.append(maxi(int(sp.get("prio", 0)), int(dp.get("prio", 0))))
		is_arm.append(1 if bool(sp.get("arm", false)) else 0)
		recs.append(r)
	var out: Array = [units, pos_xy, prios, is_arm, recs]
	_idx[coord] = out
	return out


func _idx_chunk_changed(chunk: Vector2i) -> void:
	_idx.erase(chunk)


func _idx_follow(world: Object, protos: ProtoDB) -> void:
	if world != _idx_wired:
		if is_instance_valid(_idx_wired) and _idx_wired.is_connected("entities_changed", _idx_chunk_changed):
			_idx_wired.disconnect("entities_changed", _idx_chunk_changed)
		_idx_wired = world
		_idx.clear()
		if world.has_signal("entities_changed") and not world.is_connected("entities_changed", _idx_chunk_changed):
			world.connect("entities_changed", _idx_chunk_changed)
	if protos != _idx_protos:
		_idx_protos = protos
		_idx.clear()


## --plumes-scan=new: starts a scan when due and works on it a slice a frame.
func _scan_pump(world: Object, focus: Vector2, restart: bool) -> void:
	if restart:
		_sc_active = false
	if not _sc_active and (restart or _scan_timer >= SCAN_INTERVAL):
		_scan_timer = 0.0
		_scan_begin(world, focus)
	if _sc_active:
		_scan_work(world)


func _scan_begin(world: Object, focus: Vector2) -> void:
	var protos: ProtoDB = world.protos
	var scan_range := _cfg_range
	var unlimited_range := scan_range >= 320.0
	var fast: bool = _cfg_only_working and not unlimited_range and scan_range <= 120.0 and (world.working as Dictionary).size() <= 256
	if protos == null or not _cfg_enabled or fast:
		_scan(world, focus)  # off, or the fast path (working machines only): already short
		return
	_idx_follow(world, protos)
	_scan_gen += 1
	_sc_protos = protos
	_sc_focus = focus
	_sc_unlimited = unlimited_range
	_sc_r_sq = scan_range * scan_range
	_sc_max_b = 5000 if _cfg_max_buildings >= 200 else _cfg_max_buildings
	_sc_working_dict = world.working
	var animator: Variant = world.get("animator")
	_sc_arm_working = animator.arm_working if animator != null and animator.get("arm_working") is Dictionary else {}
	_sc_chunks = []
	var chunks: Dictionary = world.chunks
	if unlimited_range:
		_sc_chunks = chunks.keys()
	else:
		var lo := _chunk_of(focus - Vector2(scan_range, scan_range))
		var hi := _chunk_of(focus + Vector2(scan_range, scan_range))
		for cy in range(lo.y, hi.y + 1):
			for cx in range(lo.x, hi.x + 1):
				var c := Vector2i(cx, cy)
				if chunks.has(c):
					_sc_chunks.append(c)
	_sc_i = 0
	_sc_cands = []
	_sc_seen = {}
	_sc_phase = 0
	_sc_active = true
	var nat := _ensure_native()
	if nat != null:
		nat.call("scan_begin", focus.x, focus.y, _sc_r_sq, unlimited_range, _cfg_only_working, _sc_max_b)


func _scan_work(world: Object) -> void:
	var t0 := Time.get_ticks_usec()
	var nat := _ensure_native()
	if _sc_phase == 0:
		var chunks: Dictionary = world.chunks
		var entities: Dictionary = world.entities
		var n := _sc_chunks.size()
		while _sc_i < n:
			var coord: Vector2i = _sc_chunks[_sc_i]
			_sc_i += 1
			var cv: Variant = chunks.get(coord)
			if cv == null:
				continue
			var idx_entry := _chunk_index(_sc_protos, coord, cv)
			var units: PackedInt32Array = idx_entry[0]
			var pos_xy: PackedFloat32Array = idx_entry[1]
			var prios: PackedInt32Array = idx_entry[2]
			var is_arm: PackedByteArray = idx_entry[3]
			var recs: Array = idx_entry[4]
			var m := units.size()
			if m == 0:
				continue
			if nat != null:
				var wflags := PackedByteArray()
				wflags.resize(m)
				for j in m:
					var u := units[j]
					if entities.get(u) != recs[j]:
						wflags[j] = 0
					elif is_arm[j] != 0:
						wflags[j] = 1 if _sc_arm_working.has(u) else 2
					else:
						wflags[j] = 1 if int(_sc_working_dict.get(u, 0)) == 1 else 2
				nat.call("scan_push_chunk", units, pos_xy, prios, wflags)
			else:
				for j in m:
					var u := units[j]
					var r: Variant = recs[j]
					if entities.get(u) != r:
						continue
					var d_sq: float = r.pos.distance_squared_to(_sc_focus)
					if not _sc_unlimited and d_sq > _sc_r_sq:
						continue
					var w_on: bool = _sc_arm_working.has(u) if is_arm[j] != 0 else (int(_sc_working_dict.get(u, 0)) == 1)
					if _cfg_only_working and not w_on:
						continue
					var proto: ProtoDB.EntityProto = _sc_protos.entity(r.proto_id)
					_sc_cands.append([prios[j], d_sq, u, r, proto, _proto_profile(proto), w_on])
			if Time.get_ticks_usec() - t0 > SCAN_BUDGET_USEC:
				return
		if nat != null:
			var picked_units: PackedInt32Array = nat.call("scan_select")
			_sc_cands = []
			for u in picked_units:
				_sc_cands.append(u)
		else:
			_scan_select()
		_sc_i = 0
		_sc_phase = 1
	var cands := _sc_cands
	if nat != null:
		var entities: Dictionary = world.entities
		while _sc_i < cands.size():
			var u := int(cands[_sc_i])
			_sc_i += 1
			var r: Variant = entities.get(u)
			if r != null:
				var proto: ProtoDB.EntityProto = _sc_protos.entity(r.proto_id)
				if proto != null:
					var prof := _proto_profile(proto)
					var sp: Dictionary = prof["smoke"]
					var w_on: bool = _sc_arm_working.has(u) if bool(sp.get("arm", false)) else (int(_sc_working_dict.get(u, 0)) == 1)
					_upsert_candidate([0, 0.0, u, r, proto, prof, w_on], world, _sc_seen)
			if Time.get_ticks_usec() - t0 > SCAN_BUDGET_USEC:
				return
	else:
		while _sc_i < cands.size():
			_upsert_candidate(cands[_sc_i], world, _sc_seen)
			_sc_i += 1
			if Time.get_ticks_usec() - t0 > SCAN_BUDGET_USEC:
				return
	_mark_unseen_off(_sc_seen)
	_sc_cands = []
	_sc_seen = {}
	_sc_active = false


## The best _sc_max_b candidates (priority first, then nearest), by one native int sort of packed keys
## (distance in 1/16 square tiles) instead of a lambda compare per pair.
func _scan_select() -> void:
	var cands := _sc_cands
	if _sc_max_b <= 0 or cands.size() <= _sc_max_b:
		return
	var keys := PackedInt64Array()
	keys.resize(cands.size())
	for i in cands.size():
		var c: Array = cands[i]
		var q := mini(int(float(c[1]) * 16.0), 0x7FFFFFFF)
		keys[i] = ((63 - clampi(int(c[0]), 0, 63)) << 52) | (q << 20) | i
	keys.sort()
	var picked: Array = []
	picked.resize(_sc_max_b)
	for k in _sc_max_b:
		picked[k] = cands[int(keys[k] & 0xFFFFF)]
	_sc_cands = picked


func _mark_unseen_off(active_keys: Dictionary) -> void:
	var nat := _ensure_native()
	for k in _emitters.keys():
		if active_keys.has(k):
			continue
		var e: EmitterState = _emitters[k]
		e.working = false
		e.idle_target = 0.0
		if e.kind == "dust":
			if e._nat_id >= 0 and nat != null:
				nat.call("emitter_remove", e._nat_id)
				e._nat_id = -1
			_dust_emitters.erase(e)
			# Drill dust stops emitting immediately when drill stops or leaves active list.
			_emitters.erase(k)
		elif e._nat_id >= 0 and nat != null:
			nat.call("emitter_set_off", e._nat_id, 0.0)


func _upsert_smoke_emitter(key: String, unit: int, r: Variant, proto: ProtoDB.EntityProto, sp: Dictionary, working: bool) -> void:
	var e: EmitterState = _emitters.get(key)
	var nat := _ensure_native()
	if e == null:
		e = EmitterState.new()
		e.key = key
		e.unit = unit
		e.proto_name = proto.name
		e.kind = "smoke"
		e.due = randf() * 0.5
		e._activity = 0.15 if working else 0.20
		e._nat = nat
		_emitters[key] = e

	e.style_kind = float(sp.get("style", STYLE_DARK_COAL))
	e.r0 = float(sp.get("r0", 0.25))
	e.r1 = float(sp.get("r1", 1.6))
	e.life = float(sp.get("life", 4.5))
	e.vy = float(sp.get("vy", 1.4))
	e.wind_scale = float(sp.get("wind", 0.9))
	e.rise_accel = float(sp.get("accel", 0.10))
	e.swirl_amp = float(sp.get("swirl", 0.35))
	e.rate = float(sp.get("rate", 3.0))
	e.ember = float(sp.get("ember", 0.4))
	e.tint = sp.get("tint", Color(0.2, 0.2, 0.2, 0.8)) as Color
	if recipe_tint and not (PlumeStyle.active and not in_space):  # (an add-on's plume style has its own colours)
		var made: Variant = recipe_smoke_tint(ModGraphics.looks, proto.name, r.extra.get("ai"))
		if made is Color:
			e.tint = Color(made.r, made.g, made.b, e.tint.a)
			e.style_kind = STYLE_TINTED
	e.ramp_up = _cfg_ramp_up
	e.wind_down = _cfg_wind_down
	e.working = working
	e.idle_target = 0.0 if (_cfg_only_working or bool(sp.get("arm", false))) else 0.22
	e.seen_gen = _scan_gen
	var vents_pv3 := _chimneys(e, r, proto, sp)
	if nat != null:
		e._nat = nat
		e._nat_id = int(nat.call("emitter_upsert", e._nat_id, key, unit, 0,
			e.style_kind, e.spread, e.r0, e.r1, e.life, e.vy, e.radial_kick,
			e.wind_scale, e.rise_accel, e.swirl_amp, e.rate, e.ember, e.tint,
			e.working, e.idle_target, e.ramp_up, e.wind_down, vents_pv3))


## Where the chimneys of the model are for a table entry, in the world (also put in e.vents).
func _chimneys(e: EmitterState, r: Variant, proto: ProtoDB.EntityProto, sp: Dictionary) -> PackedVector3Array:
	var gy := GroundHeight.at(r.pos.x, r.pos.y)
	var base_xf := ModelLibrary.placed(proto.name, proto.type, r.dir, r.extra, Vector3(r.pos.x, gy, r.pos.y))
	var y_fixed := float(sp.get("y_fixed", -1.0))
	var local_y := y_fixed if y_fixed > 0.0 else _top(proto, r) * float(sp.get("y_frac", 0.96))

	var raw_offsets: Array = sp.get("offsets", [Vector2.ZERO])
	if ModelLibrary.PICTURES.has(proto.name) and not bool(sp.get("auto_tip", false)) and not ModelLibrary.single_model(proto.name, ModelLibrary.entity_pack(r.extra)):
		# A model for each direction isn't turned, and the table says where the chimney is facing north.
		base_xf = Transform3D(Basis(Vector3.UP, Wire.direction_yaw(posmod(int(r.dir), 16) / 4 * 4)), base_xf.origin)
		if proto.type == "mining-drill":
			raw_offsets = [Vector2.ZERO]  # (its stand is the same every way round, and Factorio has the smoke at its middle)
	if bool(sp.get("turbine_part", false)):
		raw_offsets = [_steam_turbine_vent()]
	elif bool(sp.get("auto_tip", false)):
		var tip := ModelLibrary.stack_tip_for_entity(proto.name, proto.type, r.extra, r.dir)
		if tip.y > 0.0:
			local_y = tip.y
			raw_offsets = [Vector2(tip.x, tip.z)]
	elif ModelLibrary.MirroredModels.drawn(proto.name, r.extra):  # flipped: its chimney is on the other side
		raw_offsets = raw_offsets.map(func(o: Vector2) -> Vector2: return Vector2(-o.x, o.y))

	var vents: Array[Vector3] = []
	var vents_pv3 := PackedVector3Array()
	for off_v in raw_offsets:
		var off: Vector2 = off_v as Vector2
		var wp := base_xf * Vector3(off.x, local_y, off.y)
		vents.append(wp)
		vents_pv3.append(wp)
	e.vents = vents
	return vents_pv3


## A working machine's smoke sources, one emitter each.
func _upsert_sources(unit: int, r: Variant, proto: ProtoDB.EntityProto, sp: Dictionary, seen_entities: Dictionary) -> void:
	var nat := _ensure_native()
	var share := _store.load_of(unit, proto.type)
	if nat == null or share <= 0.0:
		return
	var list: Array = sp["sources"]
	for i in list.size():
		var src: SmokeStore.Source = list[i]
		var key := "s:%d:%d" % [unit, i]
		seen_entities[key] = true
		var e: EmitterState = _emitters.get(key)
		if e == null:
			e = EmitterState.new()
			e.key = key
			e.unit = unit
			e.proto_name = proto.name
			e.kind = "source"
			e._nat = nat
			_emitters[key] = e
		var smoke := src.smoke
		e.style_kind = STYLE_SOURCE
		e.spread = maxf(src.deviation.x, src.deviation.y)
		e.r0 = smoke.width * 0.5 * smoke.start_scale
		e.r1 = smoke.width * 0.5 * smoke.end_scale
		e.life = smoke.life
		e.vy = src.speed
		e.radial_kick = src.speed_deviation
		e.wind_scale = _store.wind_speed if smoke.wind and smoke.slowing > 0.0 else 0.0
		e.rise_accel = src.slowing
		e.swirl_amp = floorf(smoke.fade_in * 100.0) + minf(smoke.fade_away, 1.0) * 0.99
		e.ember = smoke.spread
		e.rate = SmokeStore.rate_of(src, proto.type, share)
		e.tint = source_tint(smoke)
		e.working = true
		e.idle_target = 0.0
		e.seen_gen = _scan_gen
		var at := _source_place(e, r, proto, sp, src)
		e.vents = [at]
		e._nat_id = int(nat.call("emitter_upsert", e._nat_id, key, unit, 2,
			e.style_kind, e.spread, e.r0, e.r1, e.life, e.vy, e.radial_kick,
			e.wind_scale, e.rise_accel, e.swirl_amp, e.rate, e.ember, e.tint,
			true, 0.0, 0.0, 0.0, PackedVector3Array([at])))


## A trivial-smoke's colour as it looks on the screen, times its picture's grey, and its opacity. Factorio's tints are
## already multiplied by their alpha: `smoke`'s 0.4 at 0.4 is its picture as it is, `light-smoke` is lighter than it.
static func source_tint(smoke: SmokeStore.Smoke) -> Color:
	var a := clampf(smoke.color.a, 0.001, 1.0)
	var grey := FAST_GREY if smoke.file.contains("smoke-fast") else SMOKE_GREY
	return Color(smoke.color.r / a * grey, smoke.color.g / a * grey, smoke.color.b / a * grey, a)


## Where a source's smoke comes out of the model: the chimney of the table nearest to where Factorio has it on the
## screen (there a tile up is a tile north), else on top of the machine under that place.
func _source_place(e: EmitterState, r: Variant, proto: ProtoDB.EntityProto, sp: Dictionary, src: SmokeStore.Source) -> Vector3:
	var on_screen: Vector2 = src.places[posmod(int(r.dir), 16) / 4]
	var middle := Vector2(r.pos)
	if sp.has("chimney"):
		var best := Vector3.ZERO
		var best_d := INF
		var gy := GroundHeight.at(middle.x, middle.y)
		for v: Vector3 in _chimneys(e, r, proto, sp["chimney"]):
			var d := (Vector2(v.x, v.z - (v.y - gy)) - middle).distance_squared_to(on_screen)
			if d < best_d:
				best_d = d
				best = v
		return best + Vector3(0.0, src.height, 0.0)
	var half := proto.size() * 0.5
	if posmod(int(r.dir), 8) == 4:
		half = Vector2(half.y, half.x)
	var up := _top(proto, r)
	var x := middle.x + clampf(on_screen.x, -half.x, half.x)
	var z := middle.y + clampf(on_screen.y + up, -half.y, half.y)
	return Vector3(x, GroundHeight.at(middle.x, middle.y) + up + src.height, z)


func _upsert_dust_emitter(key: String, unit: int, r: Variant, proto: ProtoDB.EntityProto, dp: Dictionary, world: Object) -> void:
	var e: EmitterState = _emitters.get(key)
	var is_new := e == null
	var nat := _ensure_native()
	if is_new:
		e = EmitterState.new()
		e.key = key
		e.unit = unit
		e.proto_name = proto.name
		e.kind = "dust"
		e.style_kind = STYLE_DRILL_DUST
		e.due = randf() * 0.25
		e._activity = 0.35
		e.tint = _ground_dust_color(world, r.pos, float(dp.get("alpha", 0.68)))
		e._nat = nat
		_emitters[key] = e
		_dust_emitters.append(e)

	e.spread = float(dp.get("spread", 0.55))
	e.r0 = float(dp.get("r0", 0.28))
	e.r1 = float(dp.get("r1", 1.2))
	e.life = float(dp.get("life", 1.75))
	e.vy = float(dp.get("vy", 0.48))
	e.radial_kick = float(dp.get("radial", 0.65))
	e.wind_scale = 0.45
	e.rise_accel = -0.14
	e.swirl_amp = 0.0
	e.rate = float(dp.get("rate", 5.0))
	e.ember = 0.0
	e.ramp_up = 0.35
	e.wind_down = 0.0
	e.working = true
	e.idle_target = 0.0
	e.seen_gen = _scan_gen

	var gy := GroundHeight.at(r.pos.x, r.pos.y)
	var vents: Array[Vector3] = []
	var wp := Vector3(r.pos.x, gy + float(dp.get("y", 0.08)), r.pos.y)
	vents.append(wp)
	e.vents = vents
	if nat != null:
		e._nat = nat
		var vents_pv3 := PackedVector3Array([wp])
		e._nat_id = int(nat.call("emitter_upsert", e._nat_id, key, unit, 1,
			e.style_kind, e.spread, e.r0, e.r1, e.life, e.vy, e.radial_kick,
			e.wind_scale, e.rise_accel, e.swirl_amp, e.rate, e.ember, e.tint,
			e.working, e.idle_target, e.ramp_up, e.wind_down, vents_pv3))


func _emit_puff(e: EmitterState) -> void:
	if _mm == null or e.vents.is_empty():
		return
	var act := clampf(e.activity, 0.0, 1.0)
	var vent := e.vents[e.vent_idx % e.vents.size()]
	e.vent_idx += 1

	var birth := vent
	var vel := Vector3.ZERO
	var scale_act := lerpf(0.45, 1.0, act)
	var speed_act := lerpf(0.45, 1.0, act)
	var alpha_act := pow(act, 0.80)

	if e.kind == "dust":
		var ang := randf() * TAU
		var dist := randf_range(e.spread * 0.25, e.spread)
		var bx := vent.x + cos(ang) * dist
		var bz := vent.z + sin(ang) * dist
		birth = Vector3(bx, GroundHeight.at(bx, bz) + 0.08, bz)
		var kick := e.radial_kick * randf_range(0.75, 1.25) * speed_act
		vel = Vector3(cos(ang) * kick, e.vy * randf_range(0.80, 1.20) * speed_act, sin(ang) * kick)
	else:
		var jx := randf_range(-0.04, 0.04)
		var jz := randf_range(-0.04, 0.04)
		birth = Vector3(vent.x + jx, vent.y, vent.z + jz)
		vel = Vector3(
			randf_range(-0.08, 0.08),
			e.vy * randf_range(0.86, 1.16) * speed_act,
			randf_range(-0.08, 0.08)
		)

	var r0 := e.r0 * scale_act * randf_range(0.90, 1.12)
	var r1 := e.r1 * scale_act * randf_range(0.88, 1.15)
	var life := e.life * randf_range(0.90, 1.12)
	var bx_vec := Vector3(r0, r1, life)
	var bz_vec := Vector3(e.wind_scale, e.rise_accel, e.swirl_amp)
	var xf := Transform3D(bx_vec, vel, bz_vec, birth)
	var col := Color(e.tint.r, e.tint.g, e.tint.b, clampf(e.tint.a * alpha_act, 0.0, 1.0))
	var cus := Color(_sim_time, e.style_kind, e.ember * act, randf())
	_write_slot(xf, col, cus, life)


## Subtle, quick-dissipating muzzle smoke puff for firearms, cannons, rockets, and turrets.
func emit_muzzle_smoke(pos: Vector3, dir: Vector3, strength: float = 1.0, count: int = 1) -> void:
	if not enabled or in_space or not visible or MomentHold.on:
		return
	_ensure_mesh()
	if _mm == null:
		return
	var s := clampf(strength, 0.35, 2.0)
	var fwd := Vector3(dir.x, 0.0, dir.z)
	fwd = fwd.normalized() if fwd.length_squared() > 0.0001 else Vector3.FORWARD
	var n := clampi(count, 1, 6)
	for _i in n:
		var r0 := randf_range(0.08, 0.13) * s
		var r1 := randf_range(0.32, 0.56) * s
		var life := randf_range(0.45, 0.80) * lerpf(0.85, 1.15, clampf(s * 0.5, 0.0, 1.0))
		var bx_vec := Vector3(r0, r1, life)
		var speed := randf_range(0.9, 1.6) * s
		var vel := fwd * speed + Vector3(
			randf_range(-0.18, 0.18) * s,
			randf_range(0.22, 0.48),
			randf_range(-0.18, 0.18) * s
		)
		var bz_vec := Vector3(0.45, 0.0, 0.0)
		var birth := pos + fwd * randf_range(0.05, 0.16) + Vector3(randf_range(-0.04, 0.04), randf_range(-0.02, 0.04), randf_range(-0.04, 0.04))
		var xf := Transform3D(bx_vec, vel, bz_vec, birth)
		var alpha := clampf(0.34 * lerpf(0.75, 1.25, s * 0.5), 0.18, 0.55)
		var col := Color(0.72, 0.71, 0.69, alpha)
		var cus := Color(_sim_time, STYLE_DRILL_DUST, 0.0, randf())
		_write_slot(xf, col, cus, life)


## Small, quick-settling dust burst emitted when the player's mining swing strikes.
func emit_mine_dust(pos: Vector3, tint: Color = Color(0.55, 0.50, 0.44, 0.46), count: int = 2) -> void:
	if not enabled or in_space or not visible or MomentHold.on:
		return
	_ensure_mesh()
	if _mm == null:
		return
	var n := clampi(count, 1, 4)
	for _i in n:
		var r0 := randf_range(0.12, 0.18)
		var r1 := randf_range(0.42, 0.62)
		var life := randf_range(0.55, 0.90)
		var ang := randf() * TAU
		var kick := randf_range(0.22, 0.52)
		var vel := Vector3(cos(ang) * kick, randf_range(0.25, 0.48), sin(ang) * kick)
		var birth := pos + Vector3(randf_range(-0.10, 0.10), randf_range(0.0, 0.08), randf_range(-0.10, 0.10))
		var xf := Transform3D(Vector3(r0, r1, life), vel, Vector3(0.35, -0.14, 0.0), birth)
		var col := Color(tint.r, tint.g, tint.b, clampf(tint.a, 0.20, 0.65))
		var cus := Color(_sim_time, STYLE_DRILL_DUST, 0.0, randf())
		_write_slot(xf, col, cus, life)


## Fuel-based vehicle & locomotive exhaust specification.
## Returns {"rate": float, "alpha": float, "style": float, "tint": Color}.
static func fuel_exhaust_spec(fuel_name: String) -> Dictionary:
	match fuel_name:
		"coal":
			return {"rate": 1.25, "alpha": 0.88, "style": STYLE_DARK_COAL, "tint": Color(0.08, 0.075, 0.072)}
		"wood":
			return {"rate": 1.00, "alpha": 0.72, "style": STYLE_DARK_COAL, "tint": Color(0.15, 0.135, 0.12)}
		"solid-fuel":
			return {"rate": 0.68, "alpha": 0.56, "style": STYLE_INDUSTRIAL_SMOKE, "tint": Color(0.24, 0.23, 0.22)}
		"rocket-fuel":
			return {"rate": 0.45, "alpha": 0.40, "style": STYLE_INDUSTRIAL_SMOKE, "tint": Color(0.38, 0.37, 0.36)}
		"nuclear-fuel":
			return {"rate": 0.18, "alpha": 0.22, "style": STYLE_WHITE_STEAM, "tint": Color(0.75, 0.84, 0.90)}
		_:
			return {"rate": 0.55, "alpha": 0.48, "style": STYLE_INDUSTRIAL_SMOKE, "tint": Color(0.26, 0.25, 0.24)}


## Emits one GPU exhaust puff for a car, tank, or locomotive based on its burned fuel & speed.
func emit_vehicle_exhaust(proto_name: String, base_pos: Vector3, yaw: float, speed: float, fuel_name: String) -> void:
	if not enabled or in_space or not visible or MomentHold.on or not _cfg_vehicle_exhaust or not _cfg_enabled:
		return
	_ensure_mesh()
	if _mm == null:
		return
	var spec := fuel_exhaust_spec(fuel_name)
	var rot := Basis(Vector3.UP, yaw)
	var local_ex := Vector3(0.28, 0.62, 1.05)
	var r0 := 0.20
	var r1 := 0.85
	var life := 2.4
	if proto_name == "locomotive":
		var tip := ModelLibrary.stack_tip_for("locomotive")
		local_ex = tip if tip.y > 0.0 else Vector3(0.0, 2.50, 1.80)
		r0 = 0.28
		r1 = 1.35
		life = 3.2
	elif proto_name == "tank":
		local_ex = Vector3(-0.22, 0.92, 1.38)
		r0 = 0.24
		r1 = 1.05
		life = 2.8
	var birth := base_pos + rot * local_ex + Vector3(randf_range(-0.04, 0.04), 0.02, randf_range(-0.04, 0.04))
	var spd_w := clampf(speed / 12.0, 0.0, 1.0)
	var vel := rot * Vector3(0.0, 0.0, 0.22 + 0.24 * spd_w) + Vector3(randf_range(-0.06, 0.06), randf_range(0.24, 0.42), randf_range(-0.06, 0.06))
	# Factorio's car-, tank- and train-smoke are blown along whole: 1.8 is what the shader makes of 1 by a puff's end.
	var blown := SceneLight.smoke_wind(Vector3.RIGHT).length() * life / 1.8 if SmokeStore.enabled else 0.85
	var xf := Transform3D(Vector3(r0, r1, life), vel, Vector3(blown, 0.015, 0.25), birth)
	var col_rgb: Color = spec["tint"] as Color
	var alpha := clampf(float(spec["alpha"]) * lerpf(0.65, 1.0, spd_w) * _cfg_opacity_scale, 0.04, 0.92)
	var col := Color(col_rgb.r, col_rgb.g, col_rgb.b, alpha)
	var cus := Color(_sim_time, float(spec["style"]), 0.0, randf())
	_write_slot(xf, col, cus, life)


## Subtle slow-drifting ambient smog motes floating in polluted air around the focus.
func _step_ambient_smog(world: Object, focus: Vector2, delta: float) -> void:
	if not _cfg_smog_particles or _cfg_smog_level <= 0.02 or _mm == null:
		return
	var pol: Variant = world.get("pollution")
	if pol == null or not pol.has_method("at"):
		return
	_smog_due -= delta * (4.0 + 6.0 * _cfg_smog_level)
	while _smog_due <= 0.0:
		_smog_due += randf_range(0.6, 1.4)
		var ang := randf() * TAU
		var dist := randf_range(10.0, 44.0)
		var sx := focus.x + cos(ang) * dist
		var sz := focus.y + sin(ang) * dist
		var p_val := float(pol.at(sx, sz))
		if p_val < 70.0:
			continue
		var p_norm := clampf((p_val - 70.0) / 1400.0, 0.0, 1.0)
		var gy := GroundHeight.at(sx, sz)
		var birth := Vector3(sx, gy + randf_range(1.2, 5.5), sz)
		var r0 := randf_range(1.4, 2.2)
		var r1 := randf_range(3.2, 4.8)
		var life := randf_range(5.5, 8.5)
		var xf := Transform3D(Vector3(r0, r1, life), Vector3(randf_range(-0.12, 0.12), randf_range(0.03, 0.10), randf_range(-0.12, 0.12)), Vector3(0.55, 0.0, 0.20), birth)
		var alpha := clampf((0.04 + 0.09 * p_norm) * _cfg_smog_level, 0.02, 0.14)
		var col := Color(0.42, 0.39, 0.32, alpha)
		var cus := Color(_sim_time, STYLE_DRILL_DUST, 0.0, randf())
		_write_slot(xf, col, cus, life)


static func _chunk_of(pos: Vector2) -> Vector2i:
	return Vector2i(floori(pos.x / float(CHUNK_SIZE)), floori(pos.y / float(CHUNK_SIZE)))


func _top(proto: ProtoDB.EntityProto, r: Variant) -> float:
	if _tops_gen != ModelLibrary.generation:
		_tops_gen = ModelLibrary.generation
		_tops.clear()
		_turbine_mesh = null
	if _tops.has(proto.name):
		return float(_tops[proto.name])
	var top := ModelLibrary.top_for_entity(proto.name, proto.type, r.extra, r.dir)
	if top > 0.0:
		_tops[proto.name] = top
		return top
	if not ModelLibrary.ready(proto.name):
		return Visuals.height_for(proto)
	var mesh := ModelLibrary.mesh_for(proto.name)
	top = mesh.get_aabb().end.y if mesh != null else Visuals.height_for(proto)
	_tops[proto.name] = top
	return top


func _steam_turbine_vent() -> Vector2:
	if not ModelLibrary.ready("steam-turbine"):
		return Vector2(0.0, 0.45)
	var mesh := ModelLibrary.mesh_for_entity("steam-turbine", "generator", {}, 0)
	if mesh == _turbine_mesh and mesh != null:
		return _turbine_vent
	_turbine_mesh = mesh
	_turbine_vent = Vector2(0.0, 0.45)
	for part in ModelLibrary.parts_for_entity("steam-turbine", "generator", {}, 0):
		if part != null and str(part.kind) == "spin_turbine_fan":
			if part.pivot != Transform3D.IDENTITY:
				var o: Vector3 = part.pivot.origin
				_turbine_vent = Vector2(o.x, o.z)
				break
			elif part.mesh != null:
				var c: Vector3 = part.mesh.get_aabb().get_center()
				_turbine_vent = Vector2(c.x, c.z)
				break
	return _turbine_vent


func _ground_dust_color(world: Object, pos: Vector2, alpha: float) -> Color:
	var base := Color(0.56, 0.50, 0.41)
	if world != null and world.has_method("tile_at") and world.get("protos") != null:
		var tid: int = int(world.tile_at(floori(pos.x), floori(pos.y)))
		var protos: ProtoDB = world.protos
		if tid >= 0 and tid < protos.tile_names.size():
			var tc: Color = protos.tile_color(tid)
			if tc != Color.MAGENTA:
				base = tc.lerp(Color(0.58, 0.52, 0.43), 0.42)
	return Color(clampf(base.r, 0.18, 0.90), clampf(base.g, 0.16, 0.85), clampf(base.b, 0.14, 0.80), alpha)
