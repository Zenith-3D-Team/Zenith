extends Node3D
## The mod Disco Science (disco_storm.gd): on only with `rs`'s `ds`, the mod's colours and patterns, its storm over the
## working labs it handles and their lights in its colour. The expected colours are the mod's own
## utils/colorMath.lua run on the same places and ticks.

const WorldMirror := preload("res://scripts/world/world.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")
const WorkingGlow := preload("res://scripts/world/working_glow.gd")
const DiscoStorm := preload("res://scripts/world/disco_storm.gd")
const FxSettings := preload("res://scripts/fx/fx_settings.gd")

const DS := {"c": [255.0, 0.0, 0.0, 0.0, 255.0, 0.0, 0.0, 0.0, 255.0], "q": 1.0, "l": [["lab", 1.0], ["ds-lab", 2.0]]}
## [pattern, tick, x, y, r, g, b], the player at (2, -3), packs red, green, blue.
const MOD := [
	[0, 30, 7.0, 1.0, 0.0000, 0.1744, 0.8256],
	[1, 42, -5.0, 9.0, 0.0000, 1.0000, 0.0000],
	[2, 18, 13.5, 4.0, 0.0000, 0.0000, 1.0000],
	[3, 66, 0.0, -15.0, 0.2000, 0.8000, 0.0000],
	[4, 6, 11.0, 7.0, 0.2000, 0.0000, 0.8000],
	[5, 54, 20.0, -19.0, 1.0000, 0.0000, 0.0000],
]

var fails := 0


func check(cond: bool, msg: String) -> void:
	if not cond:
		fails += 1
		print("FAIL: %s" % msg)


func near(a: Color, r: float, g: float, b: float) -> bool:
	return absf(a.r - r) < 0.003 and absf(a.g - g) < 0.003 and absf(a.b - b) < 0.003


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	var world := WorldMirror.new()
	add_child(world)
	world.protos.add_entities([
		[60, "lab", "lab", -1.5, -1.5, 1.5, 1.5, 150, 150, 150, 1, 1],
		[61, "biolab", "lab", -2.5, -2.5, 2.5, 2.5, 150, 150, 150, 1, 1],
		[62, "ds-lab", "lab", -3.0, -3.0, 3.0, 3.0, 150, 150, 150, 1, 1]])
	world.chunks[Vector2i.ZERO] = ChunkView.new()
	world._add([801, 60, 3 * 256 + 128, 3 * 256 + 128, 0])
	world._add([802, 61, 10 * 256 + 128, 3 * 256 + 128, 0])
	world._add([803, 62, 3 * 256 + 128, 12 * 256, 0])
	for unit in [801, 802, 803]:
		world.working[unit] = 1
	var glow := WorkingGlow.new()
	glow.world = world
	glow.protos = world.protos
	add_child(glow)
	glow.set_process(false)
	var disco: DiscoStorm = glow.disco
	var effects := FxSettings.effects_enabled
	FxSettings.effects_enabled = true

	# Without the mod: nothing.
	glow._process(0.3)
	check(not disco.active and disco.shown().is_empty(), "without the mod nothing is on")
	check(glow._wg_units.size() == 2 and not glow._wg_col.has(DiscoStorm.MARK), "without the mod: the two plain labs, blue")

	# The mod in the world, told by `rs`.
	Bridge.message_received.emit({"t": "rs", "cur": "x", "pr": 0.0, "q": [], "ds": DS})
	check(disco.active and disco.labs == {"lab": 1.0, "ds-lab": 2.0}, "on with `ds`: %s" % [disco.labs])
	check(disco.colors.size() == 3 and disco.colors[1] == Color(0, 1, 0), "the research's colours in order")

	# The mod's patterns.
	disco.centre = Vector2(2, -3)
	for row: Array in MOD:
		disco.pattern = row[0]
		disco.meander = row[1]
		var got: Color = disco.color_at(Vector2(row[2], row[3]))
		check(near(got, row[4], row[5], row[6]), "pattern %d as the mod's: %s" % [row[0], got])
	disco.high_quality = false
	disco.ticks = 140
	check(near(disco.color_at(Vector2(99, 99)), 0.25, 0.75, 0.0), "without high quality: the mod's simple blend")
	disco.high_quality = true

	# Its clock: a new pattern every 60 ticks, never the same one.
	var seen := {}
	for i in 40:
		var last := disco.pattern
		disco.advance(60)
		check(disco.pattern != last and disco.pattern >= 0 and disco.pattern < 6, "a new pattern each second")
		seen[disco.pattern] = true
	check(seen.size() == 6, "all six patterns come: %s" % [seen.keys()])

	# The working labs it handles get the storm, their lights its colour.
	glow._process(0.3)
	var shown := Array(disco.shown())
	shown.sort()
	check(shown == [801, 803], "the storm over the working labs the mod lights, not the biolab: %s" % [shown])
	check(disco.multimesh.visible_instance_count == 2, "one storm a lab")
	# It stays in the lab's own dome: a flat picture of the slanted view stood beside and behind it as a second dome.
	var rows := disco.multimesh.buffer
	for i in disco.shown().size():
		var scale := 2.0 if disco.shown()[i] == 803 else 1.0
		var n := i * 16
		var drawn := Transform3D(Vector3(rows[n], rows[n + 4], rows[n + 8]), Vector3(rows[n + 1], rows[n + 5], rows[n + 9]),
			Vector3(rows[n + 2], rows[n + 6], rows[n + 10]), Vector3(rows[n + 3], rows[n + 7], rows[n + 11])) * disco.multimesh.mesh.get_aabb()
		var spot := Vector3(3.5, 0, 3.5) if scale == 1.0 else Vector3(3.5, 0, 12.0)
		var dome := AABB(spot - Vector3(1.48, 0, 1.48) * scale, Vector3(2.96, 1.67, 2.96) * scale)
		check(dome.grow(0.12 * scale).encloses(drawn) and drawn.grow(0.01).encloses(dome),
			"the storm is as large as the lab's dome, %s for %s" % [drawn, dome])
	check(not disco.multimesh.mesh is QuadMesh, "a dome, not a flat picture turned to the eye")
	var disco_lights := 0
	var plain_lights := 0
	for light: OmniLight3D in glow._lights:
		if light.visible:
			var at := Vector2(light.position.x, light.position.z)
			if light.light_color.is_equal_approx(disco.color_at(at)):
				disco_lights += 1
			else:
				plain_lights += 1
	check(disco_lights == 2 and plain_lights == 1, "two lights in the mod's colour, the biolab's as before: %d %d" % [disco_lights, plain_lights])

	# A lab that stops is dark.
	world.working[801] = 0
	glow._process(0.2)
	check(Array(disco.shown()) == [803], "an idle lab has no storm: %s" % [disco.shown()])
	world.working[801] = 1

	# Effects off: as without the mod.
	FxSettings.effects_enabled = false
	glow._process(0.3)
	glow._process(0.3)
	check(not disco.active and disco.multimesh.visible_instance_count == 0, "Effects off: no storm")
	check(not glow._wg_col.has(DiscoStorm.MARK), "Effects off: the labs' own light")
	FxSettings.effects_enabled = true
	glow._process(0.3)
	check(disco.active, "Effects on again: the storm")

	# The mod gone (another game).
	Bridge.message_received.emit({"t": "rs", "cur": "x", "pr": 0.0, "q": []})
	glow._process(0.3)
	check(not disco.active and disco.labs.is_empty() and not disco.visible, "gone with the mod")

	# FSR 2 reads alpha as its reactive mask: as glow_layer.gdshader, next to none, the light as much stronger.
	var code: String = (load("res://shaders/disco_storm.gdshader") as Shader).code
	check(code.contains("ALPHA = FAINT;") and code.contains("through) / FAINT;"), "faint alpha for FSR 2")
	check(code.contains("const float OVER = %s;" % DiscoStorm.OVER), "the shader's dome is disco_storm.gd's")

	FxSettings.effects_enabled = effects
	glow.queue_free()
	world.queue_free()
	await get_tree().process_frame
	print("disco_storm_test: %d failed" % fails)
	get_tree().quit(1 if fails > 0 else 0)
