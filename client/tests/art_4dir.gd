extends "res://tests/art_capture.gd"
## Render each entity from Factorio's 45-degree south-facing orthographic camera
## across all four directions (north, east, south, west) into <out>/<model>/dir-<d>.png.

const DIR_NAMES := ["north", "east", "south", "west"]
const DIR_SUFFIX := ["", "-east", "-south", "-west"]


func _run() -> void:
	out = arg("out")
	fps = int(arg("fps"))
	names = arg("models-set").split(",")
	var pack := arg("pack")
	var mp = ModelLibrary.ModelPacks
	mp.configure(OS.get_user_data_dir().path_join("no-packs"), [], [],
		pack if DirAccess.dir_exists_absolute(pack) else "", true)
	mp.wait()
	ModelLibrary.choices_changed([])
	pv = Preview.new()
	pv.size = Vector2(960, 960)
	pv.turning = false
	pv.viewport.scaling_3d_scale = 1.0
	root.add_child(pv)
	await process_frame
	for name: String in names:
		proto = name
		base = out.path_join(proto)
		DirAccess.make_dir_recursive_absolute(base)
		var directional := proto in ["chemical-plant", "boiler", "offshore-pump", "crusher"]
		var ext := float({"foundry": 8.6, "oil-refinery": 8.6, "electromagnetic-plant": 6.8,
			"steam-turbine": 8.2, "boiler": 5.2, "heat-exchanger": 5.2, "pump": 3.8, "radar": 5.8,
			"nuclear-reactor": 8.4, "accumulator": 4.6, "solar-panel": 6.0,
			"medium-electric-pole": 6.6, "big-electric-pole": 7.8,
			"substation": 6.2, "beacon": 5.0, "roboport": 7.6,
			"storage-tank": 5.4, "offshore-pump": 3.8,
			"arithmetic-combinator": 2.6, "decider-combinator": 2.8, "constant-combinator": 2.4,
			"small-lamp": 2.2, "programmable-speaker": 5.2,
			"crusher": 5.4, "recycler": 6.2, "big-mining-drill": 8.6,
			"cryogenic-plant": 8.6, "biochamber": 5.6,
			"asteroid-collector": 6.8, "thruster": 13.8, "agricultural-tower": 7.8,
			"biolab": 8.4, "train-stop": 7.8,
			"space-platform-hub": 12.8, "cargo-bay": 6.4,
			"rail-signal": 2.6, "rail-chain-signal": 2.4, "heat-pipe": 2.2,
			"wooden-chest": 2.2, "iron-chest": 2.2, "steel-chest": 2.2,
			"small-electric-pole": 5.6, "stone-furnace": 3.8,
			"active-provider-chest": 2.2, "passive-provider-chest": 2.2,
			"storage-chest": 2.2, "buffer-chest": 2.2, "requester-chest": 2.2,
			"steel-furnace": 4.4, "heating-tower": 6.4,
			"lightning-rod": 9.0, "lightning-collector": 10.6, "fusion-reactor": 10.2,
			"fusion-generator": 8.0, "cargo-landing-pad": 12.8,
			"selector-combinator": 2.8, "display-panel": 2.4, "power-switch": 3.6}.get(proto, 5.8))
		var tgt_y := float({"foundry": 1.45, "oil-refinery": 1.65, "electromagnetic-plant": 1.25,
			"steam-turbine": 1.20, "boiler": 0.95, "heat-exchanger": 0.95, "pump": 0.70, "radar": 1.35,
			"nuclear-reactor": 1.45, "accumulator": 0.85, "solar-panel": 0.72,
			"medium-electric-pole": 2.40, "big-electric-pole": 2.85,
			"substation": 2.15, "beacon": 1.15, "roboport": 1.25,
			"storage-tank": 0.85, "offshore-pump": 0.55,
			"arithmetic-combinator": 0.35, "decider-combinator": 0.42, "constant-combinator": 0.40,
			"small-lamp": 0.30, "programmable-speaker": 1.75,
			"crusher": 0.72, "recycler": 1.15, "big-mining-drill": 1.75,
			"cryogenic-plant": 1.65, "biochamber": 1.35,
			"asteroid-collector": 0.95, "thruster": -0.25, "agricultural-tower": 2.15,
			"biolab": 1.25, "train-stop": 2.20,
			"space-platform-hub": 2.20, "cargo-bay": 1.05,
			"rail-signal": 0.55, "rail-chain-signal": 0.35, "heat-pipe": 0.12,
			"wooden-chest": 0.30, "iron-chest": 0.32, "steel-chest": 0.38,
			"small-electric-pole": 2.00, "stone-furnace": 0.72,
			"active-provider-chest": 0.38, "passive-provider-chest": 0.38,
			"storage-chest": 0.38, "buffer-chest": 0.38, "requester-chest": 0.38,
			"steel-furnace": 1.15, "heating-tower": 1.65,
			"lightning-rod": 3.45, "lightning-collector": 4.00, "fusion-reactor": 2.15,
			"fusion-generator": 1.10, "cargo-landing-pad": 2.10,
			"selector-combinator": 0.38, "display-panel": 0.50, "power-switch": 0.65}.get(proto, 1.20))
		if not directional:
			if not await _load_model("@arg"):
				continue
			_apply_showcase_lighting(24.0, true)
			pv._sun.rotation_degrees = Vector3(-46.0, -40.0, 0.0)
			_working(true)
			for i in 4:
				target = Vector3(0.0, tgt_y, 0.0)
				_camera(0.0, 45.0, ext)
				pv._sun.directional_shadow_max_distance = 24.0
				pv._spin.rotation.y = -float(i) * TAU * 0.25
				pv._drive(0.0)
				for _f in 4:
					await RenderingServer.frame_post_draw
				await _snapshot("dir-" + DIR_NAMES[i])
		else:
			for i in 4:
				var variant: String = (proto + ("-east" if i % 2 == 1 else "")) if proto == "crusher" else (proto + DIR_SUFFIX[i])
				pv.show_model(variant + "@arg")
				for _k in 6000:
					if pv.settled():
						break
					await process_frame
				if pv.shown_mesh == null:
					printerr("Failed to load ", variant)
					failed = true
					continue
				pv._drive(0.0)
				pv.set_playing(true)
				pv.set_process(false)
				pv.viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
				_apply_showcase_lighting(24.0, true)
				pv._sun.rotation_degrees = Vector3(-46.0, -40.0, 0.0)
				_working(true)
				target = Vector3(0.0, tgt_y, 0.0)
				_camera(0.0, 45.0, ext)
				pv._sun.directional_shadow_max_distance = 24.0
				pv._spin.rotation.y = -float(i - (i % 2)) * TAU * 0.25 if proto == "crusher" else 0.0
				pv._drive(0.0)
				for _f in 4:
					await RenderingServer.frame_post_draw
				await _snapshot("dir-" + DIR_NAMES[i])
	pv.show_model("")
	pv.queue_free()
	await process_frame
	quit(1 if failed else 0)
