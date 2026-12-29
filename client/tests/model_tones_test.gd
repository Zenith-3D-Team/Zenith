extends SceneTree
## A pack's "tones" (model_tones.gd, pack.json): read from the file, given to a model's materials when it is made, taken up
## by far chunks, ghosts, wrecks and the infinity pipe; a turret that keeps its own paint; and Nauvis's thin cliffs (model_library.gd cliff_piece): drawn on flat
## ground and on hills, never in place of another pack's, one cross-section at every joint.
##   godot --headless --audio-driver Dummy --path client -s res://tests/model_tones_test.gd

const TestEnv := preload("res://tests/test_env.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelTones := preload("res://scripts/world/model_tones.gd")
const FarChunks := preload("res://scripts/world/far_chunks.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const FUE5 := "builtin:fue5"
const PIECES := {"sides": 4, "outer": 3, "inner": 3, "exit": 2, "entrance": 2}

var fails := 0
var Ghosts: GDScript = null  # needs the autoloads, which come after this script


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL ", what)


func _initialize() -> void:
	TestEnv.isolate("model-tones")
	Ghosts = load("res://scripts/world/ghosts.gd")
	ModelPacks.configure("", [], [])
	ModelPacks.wait()
	ModelPacks.set_choices({})
	ModelLibrary.choices_changed([])
	_read()
	_named()
	_given()
	_ghost()
	_wreck()
	_whole_tint()
	_old()
	_paint()
	_cliffs()
	ModelLibrary.wait_prune()
	print("MODEL TONES FAILS: %d" % fails)
	TestEnv.clean()
	quit(1 if fails else 0)


func _read() -> void:
	var info := ModelPacks._parse_info(JSON.stringify({"tones": {"Lab": [2, 1.5, 0.5], "rock*": 0.5, "far": [99, 0, 1], "short": [1, 2], "word": "red"},
		"own_paint": ["Big-Gun"]}))
	var tones: Dictionary = info.get("tones", {})
	check(tones.get("lab") == Vector3(2.0, 1.5, 0.5) and tones.get("rock*") == Vector3(0.5, 0.5, 0.5), "three numbers or one: %s" % tones)
	check(tones.get("far") == Vector3(ModelPacks.TONE_RANGE.y, ModelPacks.TONE_RANGE.x, 1.0), "kept in range: %s" % tones.get("far"))
	check(not tones.has("short") and not tones.has("word"), "anything else left out: %s" % tones)
	check(info.get("own_paint") == ["big-gun"], "own_paint read: %s" % [info.get("own_paint")])
	check(not ModelPacks._parse_info("{}").has("tones"), "a pack without tones has none")


## Every name in the built-in packs' tones is a model they have; a numbered variant has its plain model's tone, a pattern
## those it fits.
func _named() -> void:
	for id: String in [FUE5, ModelPacks.LAST_ID]:
		var p := ModelPacks.pack(id)
		var models: Dictionary = p["models"]
		var tones: Dictionary = p["info"].get("tones", {})
		check(tones.size() > 10, "%s brings tones (%d)" % [id, tones.size()])
		for name: String in tones:
			check(models.keys().any(func(m: String) -> bool: return m.match(name)), "%s: no model for the tone of %s" % [id, name])
	var thin := ModelPacks.find_in(ModelPacks.LAST_ID, "cliff-outer-thin-1")
	var bright := ModelPacks.tone(thin, "cliff-outer-thin-1")
	check(bright != Vector3.ONE and bright == ModelPacks.tone(thin, "cliff-outer-thin"), "a numbered variant has its plain model's tone")
	var wide := ModelPacks.tone(ModelPacks.find_in(ModelPacks.LAST_ID, "cliff-outer-1"), "cliff-outer-1")
	check(wide.x < 0.6 and wide != bright, "the wide cliffs, pale in their file, have one of their own: %s" % wide)
	check(ModelPacks.tone(thin, "cliff-outer-old") == Vector3.ONE, "the first ones none")
	var bay := ModelPacks.find_in(ModelPacks.LAST_ID, "cargo-bay-wall-n")
	check(ModelPacks.tone(bay, "cargo-bay-wall-n") != Vector3.ONE, "a pattern fits a cargo bay's pieces")
	check(ModelPacks.tone("", "lab") == Vector3.ONE, "no pack, no tone")


## The materials of a model and its moving parts, with what the shader makes of their tint.
func _tints(name: String) -> Array:
	var meshes: Array = [ModelLibrary.mesh_for(name)]
	for part: ModelLibrary.AnimPart in ModelLibrary.parts_for(name):
		meshes.append(part.mesh)
	var out: Array = []
	for mesh: Mesh in meshes:
		if mesh == null:
			continue
		for i in mesh.get_surface_count():
			var m := mesh.surface_get_material(i) as ShaderMaterial
			var colour: Variant = m.get_shader_parameter("model_tint") if m != null else null
			out.append((colour as Color).srgb_to_linear() if colour is Color else Color.WHITE)
	return out


func _given() -> void:
	for at: Array in [["electric-furnace", FUE5], ["radar", FUE5], ["assembling-machine-2", ModelPacks.LAST_ID], ["huge-rock", ModelPacks.LAST_ID]]:
		var gain := ModelPacks.tone(ModelPacks.find_in(at[1], at[0]), at[0])
		check(gain != Vector3.ONE, "%s has a tone" % at[0])
		var name := "%s@%s" % at
		var tints := _tints(name)
		check(not tints.is_empty() and tints.all(func(c: Color) -> bool: return Vector3(c.r, c.g, c.b).distance_to(gain) < 0.01),
			"%s: %d materials drawn %s, wanted %s" % [name, tints.size(), tints, gain])
		var mesh := ModelLibrary.mesh_for(name)
		if mesh != null:
			var far := FarChunks._surface_params(mesh.surface_get_material(0))
			var tint: Color = far.get("tint", Color.BLACK)
			check(Vector3(tint.r, tint.g, tint.b).distance_to(gain) < 0.01, "%s: the same from afar (%s)" % [name, tint])
	check(_tints("centrifuge@" + FUE5).all(func(c: Color) -> bool: return c.is_equal_approx(Color.WHITE)), "a model without a tone is as its file")


## A ghost is as bright as the sprite its model stands for (ghost.gdshader): from the model's picture times its tone.
func _ghost() -> void:
	var gain := ModelPacks.tone(ModelPacks.find_in(FUE5, "electric-furnace"), "electric-furnace")
	var mesh := ModelLibrary.mesh_for("electric-furnace@" + FUE5)
	var material: ShaderMaterial = null
	for i in mesh.get_surface_count():
		var m := mesh.surface_get_material(i) as ShaderMaterial
		if material == null or m.get_shader_parameter("use_albedo_tex") == true:  # (its heater has no picture)
			material = m
	var own: Variant = Ghosts._picture_of(material)
	check(own is Array and own[0] == material.get_shader_parameter("albedo_tex"), "a toned model's ghost has its picture")
	if own is Array:
		var paint: Color = material.get_shader_parameter("albedo")
		var got := (own[1] as Color).srgb_to_linear()
		var plain := paint.srgb_to_linear()
		check(Vector3(got.r, got.g, got.b).distance_to(Vector3(plain.r, plain.g, plain.b) * gain) < 0.02, "and its tone: %s of %s by %s" % [got, plain, gain])
	# Part colours have no picture: the tone alone, and nothing for a model without one.
	var part := ShaderMaterial.new()
	part.shader = ModelLibrary.FactorioShader
	check(Ghosts._picture_of(part) == null, "a plain model's ghosts share one material")
	part.set_shader_parameter("model_tint", ModelTones.tint(Vector3(2.0, 1.0, 0.5)))
	var toned: Variant = Ghosts._picture_of(part)
	check(toned is Array and toned[0] == null and (toned[1] as Color).srgb_to_linear().is_equal_approx(Color(2.0, 1.0, 0.5)), "a toned one's have its tone: %s" % [toned])


## A wreck is as dark as Factorio's whatever its model's tone: its soot is worked out from the toned colours
## (--wreck-tones; with =old, or before it, a wreck is a share of its model). Soot only darkens: a dark model stays below.
func _wreck() -> void:
	if (ModelLibrary as Script).get(&"wreck_tones") != true:
		print("no soot by the model's own colours here: wrecks not checked")
		return
	for name: String in ["electric-furnace@" + FUE5, "lab@" + ModelPacks.LAST_ID]:
		for as_file: bool in [false, true]:
			ModelTones.old = as_file
			ModelLibrary.choices_changed([], "*")
			var src := ModelLibrary.mesh_for(name) as ArrayMesh
			var tones: Dictionary = ModelLibrary._tones_of(src, name)
			var broken := {}
			ModelLibrary._broken_arrays(ModelLibrary._surfaces_of(src), src.get_aabb().end.y, 7, broken, tones)
			var share := _seen(broken, tones["rows"]) / float(tones["target"])
			check(share < 1.2 and share > (0.5 if as_file else 0.8), "%s's wreck %s its tone is %.2f as bright as Factorio's" % [name, "without" if as_file else "with", share])
	ModelTones.old = false
	ModelLibrary.choices_changed([], "*")


## How bright a wreck is from above, linear: its materials' colours and pictures (`rows`: ModelLibrary._tones_of), times
## the tone, the grime and the soot in its vertices.
static func _seen(broken: Dictionary, rows: Array) -> float:
	var sum := 0.0
	var area := 0.0
	for i: int in broken:
		var a: Array = broken[i]
		var index: PackedInt32Array = a[Mesh.ARRAY_INDEX]
		var at: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		var soot: PackedColorArray = a[Mesh.ARRAY_COLOR]
		var uv: Variant = a[Mesh.ARRAY_TEX_UV]
		var part: Variant = a[Mesh.ARRAY_CUSTOM1]
		var row_of: Variant = a[Mesh.ARRAY_CUSTOM2]
		var of: Array = rows[i]
		for t in range(0, index.size() - 2, 3):
			var v := index[t]
			var row: Array = of[clampi(int(row_of[v]), 0, of.size() - 1) if of.size() > 1 and row_of is PackedFloat32Array else 0]
			var c: Color = row[0]
			if int(row[2]) > 0 and uv is PackedVector2Array:
				var mid: Vector2 = (uv[v] + uv[index[t + 1]] + uv[index[t + 2]]) / 3.0
				var px := Vector2i(((mid - mid.floor()) * Vector2(row[2], row[3])).floor())
				var o: int = (mini(px.y, int(row[3]) - 1) * int(row[2]) + mini(px.x, int(row[2]) - 1)) * 4
				c *= Color8(row[1][o], row[1][o + 1], row[1][o + 2]).srgb_to_linear()
			elif float(row[4]) > 0.0 and part is PackedFloat32Array:
				var k := 4.0 if part[v * 4 + 3] <= 0.2501 else 1.0
				c = c.lerp(Color(part[v * 4] * k, part[v * 4 + 1] * k, part[v * 4 + 2] * k), clampf(part[v * 4 + 3] * k * float(row[4]), 0.0, 1.0))
			var side := at[index[t + 1]] - at[v]
			var other := at[index[t + 2]] - at[v]
			var size := absf(side.x * other.z - other.x * side.z)
			var dark := (soot[v].get_luminance() + soot[index[t + 1]].get_luminance() + soot[index[t + 2]].get_luminance()) / 3.0
			sum += (c * (row[6] as Color)).get_luminance() * float(row[5]) * dark * size
			area += size
	return sum / maxf(area, 1e-9)


## The infinity pipe is the pipe tinted blue: with a tone on the pipe it has both.
func _whole_tint() -> void:
	var blue: Color = ModelLibrary.WHOLE_TINTS["infinity-pipe"][1]
	var pipe := ModelLibrary.mesh_for("pipe").surface_get_material(0) as ShaderMaterial
	var was: Variant = pipe.get_shader_parameter("model_tint")
	pipe.set_shader_parameter("model_tint", ModelTones.tint(Vector3(0.5, 0.5, 0.5)))
	var both := (ModelLibrary._tier_variant("infinity-pipe") as ArrayMesh).surface_get_material(0) as ShaderMaterial
	var got := (both.get_shader_parameter("model_tint") as Color).srgb_to_linear()
	var want := blue.srgb_to_linear() * Color(0.5, 0.5, 0.5)
	check(got.is_equal_approx(want), "a toned pipe's infinity pipe is toned and blue: %s, wanted %s" % [got, want])
	pipe.set_shader_parameter("model_tint", was if was != null else Color.WHITE)


## --model-tones=old.
func _old() -> void:
	ModelTones.old = true
	ModelLibrary.choices_changed([], "*")
	check(_tints("electric-furnace@" + FUE5).all(func(c: Color) -> bool: return c.is_equal_approx(Color.WHITE)), "--model-tones=old draws the file's colours")
	_paint()  # (the artillery turret's yellow is its own with either)
	ModelTones.old = false
	ModelLibrary.choices_changed([], "*")


## Factorio lays the player's colour on its laser turrets, not on the artillery turret: that one's materials have the
## shader's mask on without a mask, which paints nothing.
func _paint() -> void:
	for name: String in ["artillery-turret", "laser-turret"]:
		var mesh := ModelLibrary.mesh_for(name + "@" + ModelPacks.LAST_ID)
		check(mesh != null, name + " is made")
		if mesh == null:
			continue
		var m := mesh.surface_get_material(0) as ShaderMaterial
		check((m.get_shader_parameter("use_turret_mask") == true) == (name == "artillery-turret") and m.get_shader_parameter("turret_mask") == null,
			"%s: the player's colour %s" % [name, "left off" if name == "artillery-turret" else "laid on"])


func _cliffs() -> void:
	var extra := {"co": "west-to-east"}
	check(ModelLibrary.model_name("cliff", "cliff", extra) == "cliff-sides-thin", "Nauvis has thin cliffs, on flat ground and on hills: %s" % ModelLibrary.model_name("cliff", "cliff", extra))
	check(ModelLibrary.model_name("cliff-vulcanus", "cliff", extra) == "cliff-vulcanus-sides", "other planets' cliffs as before")
	ModelLibrary.cliff_pieces_wide = true
	check(ModelLibrary.model_name("cliff", "cliff", extra) == "cliff-sides", "--cliff-pieces=wide")
	ModelLibrary.cliff_pieces_wide = false
	var models: Dictionary = ModelPacks.pack(ModelPacks.LAST_ID)["models"]
	var joint := {}
	for piece: String in PIECES:
		var name := "cliff-%s-thin" % piece
		var want: Array = [name]
		for i in range(1, int(PIECES[piece])):
			want.append("%s-%d" % [name, i])
		check(ModelPacks.variants_in(models, name) == want, "%s's variants: %s" % [name, ModelPacks.variants_in(models, name)])
		check(ModelPacks.family(name) == "cliff" and ModelPacks.family(want[-1]) == "cliff", name + " is the cliff's family")
		for v: String in want:
			_piece(v, piece, joint)


func _piece(name: String, piece: String, joint: Dictionary) -> void:
	var mesh := ModelLibrary.mesh_for(name) as ArrayMesh
	check(mesh != null and mesh.get_surface_count() == 1, name + " is one surface")
	if mesh == null:
		return
	var m := mesh.surface_get_material(0) as ShaderMaterial
	check(m.get_shader_parameter("ground_low") == true and m.get_shader_parameter("cliff_wall") == true, name + " is seated as a cliff")
	var points: PackedVector3Array = ModelLibrary.ModelLods.arrays_of(mesh, 0)[Mesh.ARRAY_VERTEX]
	var starts := {}
	var near := INF
	var far := -INF
	for p in points:
		check(p.x > -2.005, name + " stays in its cell")
		if piece != "entrance" and absf(p.x + 2.0) < 0.002:
			starts[Vector2i(roundi(p.z * 100.0), roundi(p.y * 100.0))] = true
		if p.y > GroundHeight.CLIFF_SHELF_FROM:  # (under it: the shelf only hills lift, cliff_fit_test.gd)
			near = minf(near, p.z)
			far = maxf(far, p.z)
	if piece == "sides":
		check(far - near <= 1.6, "%s is as thin as Factorio's (%.2f tiles)" % [name, far - near])
	if piece == "entrance":
		return
	if joint.is_empty():
		joint.merge(starts)
	check(starts.size() >= 10 and starts == joint, "%s joins any other (%d points)" % [name, starts.size()])
