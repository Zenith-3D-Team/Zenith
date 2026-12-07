extends RefCounted
## Central client-side smoke, steam, and drill-dust overrides driven by an add-on
## through `api.fx.set_plumes(spec)` (add-on API 1.97).
## Off by default: while inactive, MachinePlumes uses Zenith's base Factorio defaults.
## Single-owner like weather_state.gd, cleared when the owning add-on stops,
## the game ends, or on a space platform.

const Switches := preload("res://scripts/switches.gd")

## --addon-fx=off disables api.fx plume overrides for a run.
static var disabled: bool = not Switches.on("--addon-fx")
static var owner := ""
static var active := false
static var revision := 0
static var state := {}


static func _finite(v: Variant, fallback: float, lo: float, hi: float) -> float:
	if not (v is int or v is float):
		return fallback
	var f := float(v)
	if is_nan(f) or is_inf(f):
		return fallback
	return clampf(f, lo, hi)


static func _int_val(v: Variant, fallback: int, lo: int, hi: int) -> int:
	if v is int or v is float:
		return clampi(int(v), lo, hi)
	return fallback


static func _color(v: Variant, fallback: Color) -> Color:
	if v is Color:
		var c: Color = v
		return Color(
			clampf(0.0 if is_nan(c.r) or is_inf(c.r) else c.r, 0.0, 2.0),
			clampf(0.0 if is_nan(c.g) or is_inf(c.g) else c.g, 0.0, 2.0),
			clampf(0.0 if is_nan(c.b) or is_inf(c.b) else c.b, 0.0, 2.0),
			clampf(0.0 if is_nan(c.a) or is_inf(c.a) else c.a, 0.0, 1.0)
		)
	return fallback


static func _vec2(v: Variant, fallback: Vector2, limit: float) -> Vector2:
	if v is Vector2:
		var p: Vector2 = v
		var x := 0.0 if is_nan(p.x) or is_inf(p.x) else clampf(p.x, -limit, limit)
		var y := 0.0 if is_nan(p.y) or is_inf(p.y) else clampf(p.y, -limit, limit)
		return Vector2(x, y)
	return fallback


static func _categories(v: Variant) -> Dictionary:
	var out := {}
	if v is Dictionary:
		var src: Dictionary = v
		for key: String in ["realistic", "steam", "drills", "electric_furnaces", "assemblers"]:
			if src.has(key):
				out[key] = bool(src[key])
	return out


static func _sanitize(spec: Dictionary) -> Dictionary:
	var out := {
		"enabled": bool(spec.get("enabled", true)),
		"height_scale": _finite(spec.get("height_scale", 1.0), 1.0, 0.25, 3.0),
		"width_scale": _finite(spec.get("width_scale", 1.0), 1.0, 0.30, 3.0),
		"opacity_scale": _finite(spec.get("opacity_scale", 1.0), 1.0, 0.0, 2.0),
		"rate_scale": _finite(spec.get("rate_scale", 1.0), 1.0, 0.1, 3.0),
		"rise_speed_scale": _finite(spec.get("rise_speed_scale", 1.0), 1.0, 0.30, 3.0),
		"wind_bend": _finite(spec.get("wind_bend", 1.0), 1.0, 0.0, 3.0),
		"has_wind_dir": spec.has("wind_dir") and spec.get("wind_dir") is Vector2,
		"wind_dir": _vec2(spec.get("wind_dir"), Vector2(0.35, 0.12), 30.0),
		"range": _finite(spec.get("range", 90.0), 90.0, 30.0, 500.0),
		"max_buildings": _int_val(spec.get("max_buildings", 80), 80, 0, 5000),
		"only_working": bool(spec.get("only_working", true)),
		"categories": _categories(spec.get("categories")),
		"drill_dust_scale": _finite(spec.get("drill_dust_scale", 1.0), 1.0, 0.0, 2.5),
		"ramp_up_sec": _finite(spec.get("ramp_up_sec", 1.4), 1.4, 0.1, 6.0),
		"wind_down_sec": _finite(spec.get("wind_down_sec", 2.0), 2.0, 0.1, 8.0),
		"ember_strength": _finite(spec.get("ember_strength", 0.35), 0.35, 0.0, 2.5),
		"coal_dark": _color(spec.get("coal_dark"), Color(0.08, 0.078, 0.075)),
		"coal_lit": _color(spec.get("coal_lit"), Color(0.28, 0.27, 0.25)),
		"industrial_dark": _color(spec.get("industrial_dark"), Color(0.22, 0.21, 0.20)),
		"industrial_lit": _color(spec.get("industrial_lit"), Color(0.50, 0.48, 0.45)),
		"steam_tint": _color(spec.get("steam_tint"), Color(0.95, 0.97, 0.99)),
		"ember_color": _color(spec.get("ember_color"), Color(0.65, 0.20, 0.04)),
		"pollution_dynamic": bool(spec.get("pollution_dynamic", false)),
		"pollution_sensitivity": _finite(spec.get("pollution_sensitivity", 1.15), 1.15, 0.2, 3.0),
		"pollution_floor": _finite(spec.get("pollution_floor", 0.0), 0.0, 0.0, 1.0),
		"pollution_boost": _finite(spec.get("pollution_boost", 0.0), 0.0, 0.0, 2.0),
	}
	return out


static func set_plumes(by: String, spec: Dictionary) -> bool:
	if disabled or by == "":
		return false
	owner = by
	active = true
	state = _sanitize(spec)
	revision += 1
	return true


static func clear(by := "") -> void:
	if by != "" and by != owner:
		return
	owner = ""
	active = false
	state = {}
	revision += 1


static func current() -> Dictionary:
	return state.duplicate(true)
