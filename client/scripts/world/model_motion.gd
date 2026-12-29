extends RefCounted
## Data-only pack.json animation profiles. Parsed once at pack discovery. Resolved
## against the selected file before dispatching a load to the job pool.
## Only the fields below cross into the renderer. No script, resource or file loads.

const LAUNCH := {
	"door_time": [0.1, 30], "rise_time": [0.1, 30], "blink_time": [0.1, 30],
	"elevator_return_time": [0.1, 30], "clamp_engage_time": [0.05, 15],
	"clamp_release_time": [0.05, 15], "ignite_after": [0, 30], "engine_start": [0.05, 30],
	"lift_after": [0.1, 45], "climb_scale": [0.01, 10], "climb_power": [1, 4],
	"sink": [0, 64], "rise_depth": [0.1, 64], "clearance": [0, 10],
	"clamp_count": [0, 12], "clamp_angle": [-TAU, TAU], "clamp_radius": [0.1, 1.5],
	"clamp_height": [-16, 1], "clamp_open_pitch": [-PI, PI], "clamp_closed_pitch": [-PI, PI],
	"clamp_open_scale": [0.1, 6], "clamp_closed_scale": [0.1, 6],
	"smoke_intensity": [0, 3], "plume_scale": [0, 3], "shake_scale": [0, 3],
}
const PART := {
	"period": [0.01, 3600], "time": [0.01, 3600], "speed": [-64, 64],
	"phase": [-100, 100], "angle": [-TAU * 16, TAU * 16], "open": [0, 8],
	"reach": [0.01, 32],
}
const GAIT := {"idle_rate": [0, 16], "stride": [0.05, 64], "swing": [0, 2], "lift": [0, 2]}
const BELT := {"speed": [-16, 16], "chevron_period": [0.01, 64]}
const ROBOT := {"bob": [0, 1], "bob_rate": [0, 16], "grip": [0, PI]}
const POD := {"open_height": [0, 500], "open_time": [0.01, 60], "antenna_rise": [0, 8],
	"antenna_fraction": [0.01, 0.99], "panel_angle": [-PI, PI], "thrust_speed": [0, 64]}
const CHASSIS := {"pitch": [0, 3], "roll": [0, 3], "heave": [0, 3]}
const WALKER := {"bob_idle": [0, 1], "bob_walk": [0, 1], "bob_rate": [0, 16],
	"knee_at": [0.05, 0.95], "step_size": [0.05, 12]}
const ARM := {"close_scale": [0, 2], "grip_scale": [0, 2]}
const MODES := ["default", "still", "spin", "cycle", "hatch", "baked"]
const WAVES := ["out", "swing", "spin"]
## What runs a clip on a vehicle (vehicle_clips.gd).
const DRIVES := ["distance", "clock"]


static func _numbers(raw: Variant, ranges: Dictionary) -> Dictionary:
	var result := {}
	if not raw is Dictionary:
		return result
	for key: String in ranges:
		var v: Variant = raw.get(key)
		if v is float or v is int:
			var n := float(v)
			if is_finite(n) and n >= ranges[key][0] and n <= ranges[key][1]:
				result[key] = n
	return result


static func _name(v: Variant) -> bool:
	return v is String and not str(v).strip_edges().is_empty() and str(v).length() <= 256


static func _strings(raw: Variant) -> Array:
	var names := []
	if raw is Array:
		for item: Variant in raw:
			if _name(item) and not names.has(item):
				names.append(item)
			if names.size() >= 64:
				break
	return names


static func _part(raw: Dictionary) -> Dictionary:
	var spec := _numbers(raw, PART)
	if raw.get("mode") in MODES:
		spec["mode"] = raw["mode"]
	if raw.get("enabled") is bool and not raw["enabled"]:
		spec["mode"] = "still"
	if raw.get("wave") in WAVES:
		spec["wave"] = raw["wave"]
	if raw.get("drive") in DRIVES:
		spec["drive"] = raw["drive"]
	for key in ["scatter", "always", "flicker", "upright"]:
		if raw.get(key) is bool:
			spec[key] = raw[key]
	for key in ["axis", "slide", "pivot"]:
		var vec: Variant = raw.get(key)
		if not vec is Array or vec.size() != 3:
			continue
		var valid := true
		for x: Variant in vec:
			if not (x is float or x is int) or not is_finite(float(x)) or absf(float(x)) > 256:
				valid = false
				break
		if valid:
			var value := Vector3(float(vec[0]), float(vec[1]), float(vec[2]))
			if key != "axis":
				spec[key] = value
			elif value.length_squared() > 0.00000001:
				spec[key] = value.normalized()
	var types := _strings(raw.get("types"))
	if not types.is_empty():
		spec["types"] = types
	return spec


static func _entries(raw: Variant, group: String) -> Dictionary:
	var entries := {}
	if not raw is Dictionary:
		return entries
	for key: Variant in raw:
		if not _name(key) or not raw[key] is Dictionary:
			continue
		var name := str(key).strip_edges()
		var values: Dictionary = raw[key]
		var spec := {}
		if group == "actions":
			spec = _numbers(values, {"speed": [0, 16]})
			if _name(values.get("clip")):
				spec["clip"] = values["clip"]
		else:
			name = name.trim_prefix("anim_")
			spec = _part(values)
		if not name.is_empty() and not spec.is_empty():
			entries[name] = spec
	return entries


static func _profile(raw: Dictionary) -> Dictionary:
	var profile := {}
	for category in ["parts", "actions"]:
		var entries := _entries(raw.get(category), category)
		if not entries.is_empty():
			profile[category] = entries
	# Bind existing artist node names to the same rigid parts used by anim_* exports.
	# Never invent a baked part. The skin reader must supply joint data for it.
	var bindings: Variant = raw.get("nodes")
	if bindings is Dictionary:
		var nodes := {}
		for source: Variant in bindings:
			if not _name(source) or not _name(bindings[source]):
				continue
			var target := str(bindings[source]).strip_edges().trim_prefix("anim_")
			if target.is_valid_identifier() and not target.begins_with("baked") and not target.begins_with("glow"):
				nodes[source] = "anim_" + target
		if not nodes.is_empty():
			profile["nodes"] = nodes
	var groups := {"launch": LAUNCH, "belt": BELT, "gait": GAIT, "arm": ARM,
		"robot": ROBOT, "pod": POD, "chassis": CHASSIS, "walker": WALKER}
	for group: String in groups:
		var params := _numbers(raw.get(group), groups[group])
		if params.has("clamp_count"):
			var count := float(params["clamp_count"])
			if count == floorf(count):
				params["clamp_count"] = int(count)
			else:
				params.erase("clamp_count")
		if not params.is_empty():
			profile[group] = params
	var clips := _strings(raw.get("clips"))
	if _name(raw.get("clip")):
		clips = [raw["clip"]]
	if not clips.is_empty():
		profile["clips"] = clips
	return profile


static func parse(raw: Variant) -> Dictionary:
	var models := {}
	if raw is Dictionary:
		for key: Variant in raw:
			if _name(key) and raw[key] is Dictionary:
				var profile := _profile(raw[key])
				if not profile.is_empty():
					models[str(key).strip_edges().to_lower()] = profile
	return models


## Exact names win. Otherwise use the first matching wildcard, as with pack shading.
static func matching(entries: Dictionary, name: String) -> Dictionary:
	if entries.has(name):
		return entries[name]
	for pattern: String in entries:
		if pattern.contains("*") and name.match(pattern):
			return entries[pattern]
	return {}


## Exact node names (including e.g. ".001") can override one part of a kind.
## Reuse the read-only manifest unless inserting a per-door timing default.
static func part_for(profile: Dictionary, kind: String, node: String) -> Dictionary:
	if profile.is_empty():
		return {}
	var parts: Dictionary = profile.get("parts", {})
	var name := node.trim_prefix("anim_")
	var spec: Dictionary = parts.get(name, {})
	if spec.is_empty():
		spec = matching(parts, kind)
	if kind.begins_with("door_silo") or spec.get("mode") == "hatch":
		var launch: Dictionary = profile.get("launch", {})
		if launch.has("door_time") and not spec.has("time"):
			spec = spec.duplicate()
			spec["time"] = launch["door_time"]
	return spec
