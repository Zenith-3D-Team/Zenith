extends SceneTree
## Compiles every shader on the graphics card, in a small window (tools/shader_compile.py starts it, never by itself: a
## run without a screen compiles none, and a shader that fails there ends Zenith at its start). Every file of
## res://shaders, those with a #define Zenith puts before them at run time (looks.gd, opaque_fade.gd), and the shaders
## written inside scripts. Each is drawn once, spatial ones with a sun, shadows and moving pictures' vectors on.
##
##   ... --path client -s res://tests/shader_compile.gd -- --report=<file> [--only=<file of names>] [--not=<file of names>]
##
## The report, written before anything can go wrong: "BEGIN <names>" before a batch, "FAIL <names>: <error>", "OK <names>",
## at the end "DONE <shaders> <failed batches>". A crash leaves a BEGIN without its OK.

const DEFINES := ["SHADER_LIGHT_ENV", "F3D_SHADER_TIME", "F3D_NO_DISCARD"]
const BATCH := 8
const QUIET_FRAMES := 8  # a batch is through when no pipeline was made for so many frames
const LONGEST_MSEC := 60000


class Catcher extends Logger:
	var lines: Array[String] = []
	var lock := Mutex.new()

	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String, _editor: bool, type: int,
			_traces: Array[ScriptBacktrace]) -> void:
		if type == ERROR_TYPE_WARNING:
			return
		lock.lock()
		lines.append((rationale if rationale != "" else code).strip_edges().left(400))
		lock.unlock()

	func take() -> Array[String]:
		lock.lock()
		var out := lines
		lines = []
		lock.unlock()
		return out


var _report: FileAccess
var _catcher := Catcher.new()
var _failed := 0
var _count := 0


func _initialize() -> void:
	_run.call_deferred()


func _say(line: String) -> void:
	print("SHADERS ", line)
	_report.store_line(line)
	_report.flush()


func _run() -> void:
	var only := PackedStringArray()
	var leave := PackedStringArray()
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--report="):
			_report = FileAccess.open(a.trim_prefix("--report="), FileAccess.WRITE)
		elif a.begins_with("--only="):
			only = FileAccess.get_file_as_string(a.trim_prefix("--only=")).split("\n", false)
		elif a.begins_with("--not="):
			leave = FileAccess.get_file_as_string(a.trim_prefix("--not=")).split("\n", false)
	if _report == null or DisplayServer.get_name() == "headless":
		print("SHADERS needs --report=<file> and a window")
		quit(2)
		return
	OS.add_logger(_catcher)
	_scene()
	for i in 3:
		await process_frame
	for line in _catcher.take():
		_say("BEFORE %s" % line)
	var all := _shaders()
	var names: Array = all.keys()
	names.sort()
	if not only.is_empty():
		names = names.filter(func(n: String) -> bool: return only.has(n))
	names = names.filter(func(n: String) -> bool: return not leave.has(n))
	_say("ON %s %s, %d shaders" % [RenderingServer.get_video_adapter_name(), RenderingServer.get_current_rendering_driver_name(), names.size()])
	var size := 1 if not only.is_empty() else BATCH
	for at in range(0, names.size(), size):
		var batch: Array = names.slice(at, at + size)
		_say("BEGIN %s" % ",".join(batch))
		await _compile(batch, all)
	_say("DONE %d %d" % [_count, _failed])
	OS.remove_logger(_catcher)
	quit(1 if _failed > 0 else 0)


func _scene() -> void:
	root.scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR2  # (as Zenith's upscalers: the variants that write motion)
	root.scaling_3d_scale = 0.67
	var cam := Camera3D.new()
	cam.position = Vector3(0, 6, 8)
	root.add_child(cam)
	cam.look_at(Vector3.ZERO)
	cam.make_current()
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, 30, 0)
	sun.shadow_enabled = true
	root.add_child(sun)
	var lamp := OmniLight3D.new()
	lamp.position = Vector3(0, 3, 0)
	lamp.shadow_enabled = true
	root.add_child(lamp)
	var world := WorldEnvironment.new()
	world.environment = Environment.new()
	world.environment.background_mode = Environment.BG_SKY
	world.environment.sky = Sky.new()
	world.environment.fog_enabled = true
	root.add_child(world)


## name -> Shader
func _shaders() -> Dictionary:
	var out := {}
	for f in DirAccess.get_files_at("res://shaders"):
		if not f.ends_with(".gdshader"):
			continue
		var path := "res://shaders/" + f
		out[f] = load(path)
		var whole := _whole(path, {})
		var used: Array = DEFINES.filter(func(d: String) -> bool: return whole.contains(d))
		for bits in range(1, 1 << used.size()):
			var put := ""
			var called := f
			for i in used.size():
				if bits & (1 << i):
					put += "#define %s\n" % used[i]
					called += "+" + str(used[i])
			out[called] = _with((out[f] as Shader).code, put)
	_in_scripts("res://scripts", out)
	return out


func _with(code: String, put: String) -> Shader:
	var s := Shader.new()
	var at := code.find("#include ")
	s.code = code.substr(0, at) + put + code.substr(at) if at >= 0 else put + code
	return s


func _whole(path: String, seen: Dictionary) -> String:
	if seen.has(path):
		return ""
	seen[path] = true
	var text := FileAccess.get_file_as_string(path)
	for m in RegEx.create_from_string("#include\\s+\"([^\"]+)\"").search_all(text):
		text += _whole(m.get_string(1), seen)
	return text


func _in_scripts(dir: String, out: Dictionary) -> void:
	for d in DirAccess.get_directories_at(dir):
		_in_scripts(dir.path_join(d), out)
	for f in DirAccess.get_files_at(dir):
		if not f.ends_with(".gd"):
			continue
		var text := FileAccess.get_file_as_string(dir.path_join(f))
		# (One in a single line has its functions in it: a mere "shader_type spatial;" is looked for, not compiled.)
		var told := RegEx.create_from_string("(?m)^[^#\\n]*\"\\s*shader_type \\w+[^\\n]*(void |\\\\n)|^[^#\\n]*\"\"\"\\s*shader_type").search_all(text).size()
		var found := RegEx.create_from_string("\"\"\"\\s*(shader_type [\\s\\S]*?)\"\"\"").search_all(text)
		for i in found.size():
			var s := Shader.new()
			s.code = found[i].get_string(1)
			out["%s:%d" % [f, i + 1]] = s
		if told > found.size():
			_say("NOT CHECKED %s: %d shaders written another way than between three quotes" % [f, told - found.size()])


func _compile(batch: Array, all: Dictionary) -> void:
	var made: Array[Node] = []
	for i in batch.size():
		var s: Shader = all[batch[i]]
		_count += 1
		if s == null:
			_catcher._log_error("", "", 0, "%s does not load" % batch[i], "", false, 0, [])
			continue
		made.append(_drawn(s, Vector3((i % 4) * 1.5 - 2.25, 0.0, (i / 4) * 1.5 - 0.75)))
	var began := Time.get_ticks_msec()
	var pipelines := -1
	var quiet := 0
	while quiet < QUIET_FRAMES and Time.get_ticks_msec() - began < LONGEST_MSEC:
		await process_frame
		var now := _pipelines()
		quiet = quiet + 1 if now == pipelines else 0
		pipelines = now
	for n in made:
		n.queue_free()
	await process_frame
	var said := _catcher.take()
	if said.is_empty():
		_say("OK %s" % ",".join(batch))
		return
	_failed += 1
	var once := {}
	for line in said:
		if not once.has(line) and once.size() < 6:
			once[line] = true
			_say("FAIL %s: %s" % [",".join(batch), line.replace("\n", " | ")])


func _pipelines() -> int:
	var sum := 0
	for m in [Performance.PIPELINE_COMPILATIONS_CANVAS, Performance.PIPELINE_COMPILATIONS_MESH, Performance.PIPELINE_COMPILATIONS_SURFACE,
			Performance.PIPELINE_COMPILATIONS_DRAW, Performance.PIPELINE_COMPILATIONS_SPECIALIZATION]:
		sum += int(Performance.get_monitor(m))
	return sum


func _drawn(s: Shader, at: Vector3) -> Node:
	var m := ShaderMaterial.new()
	m.shader = s
	match s.get_mode():
		Shader.MODE_SKY:
			var sky := WorldEnvironment.new()  # (the last one put in the tree counts)
			sky.environment = Environment.new()
			sky.environment.background_mode = Environment.BG_SKY
			sky.environment.sky = Sky.new()
			sky.environment.sky.sky_material = m
			var view := SubViewport.new()
			view.own_world_3d = true
			view.size = Vector2i(64, 64)
			view.render_target_update_mode = SubViewport.UPDATE_ALWAYS
			view.add_child(sky)
			var cam := Camera3D.new()
			view.add_child(cam)
			root.add_child(view)
			cam.make_current()
			return view
		Shader.MODE_CANVAS_ITEM:
			var r := ColorRect.new()
			r.size = Vector2(32, 32)
			r.material = m
			root.add_child(r)
			return r
		Shader.MODE_PARTICLES:
			var p := GPUParticles3D.new()
			p.process_material = m
			p.draw_pass_1 = BoxMesh.new()
			root.add_child(p)
			return p
		Shader.MODE_FOG:
			var fog := FogVolume.new()
			fog.material = m
			root.add_child(fog)
			return fog
	var mm := MultiMeshInstance3D.new()
	mm.multimesh = MultiMesh.new()
	mm.multimesh.transform_format = MultiMesh.TRANSFORM_3D
	mm.multimesh.use_colors = true
	mm.multimesh.use_custom_data = true
	mm.multimesh.mesh = BoxMesh.new()
	mm.multimesh.instance_count = 2
	mm.multimesh.set_instance_transform(0, Transform3D(Basis(), at))
	mm.multimesh.set_instance_transform(1, Transform3D(Basis(), at + Vector3(0, 1.2, 0)))
	mm.material_override = m
	root.add_child(mm)
	return mm
