extends "res://tests/ui_test_base.gd"
## UI test sections: a backdrop of a space platform under way, and what else a game's picture has that a backdrop's lacked.

const AreaBackdrop := preload("res://tests/ui_area_backdrop.gd")
const BackdropLayersScript := preload("res://scripts/menu/backdrop_layers.gd")
const MenuSfxScript := preload("res://scripts/fx/sfx.gd")
const BackdropPictureScript := preload("res://scripts/menu/backdrop_picture.gd")
const LampLayerScript := preload("res://scripts/world/lamp_lights.gd")
const PassingScript := preload("res://scripts/world/passing_asteroids.gd")

## Its helpers (a stand-in bridge and belt engine), used from here.
var _helpers: AreaBackdrop


func _menu_backdrop_flight() -> void:
	await _flight_section(_flight_belt_clock)


## Shots, turrets, collectors, a platform's flight and what is built or lost: kept, cut to the square, and played.
func _menu_backdrop_picture() -> void:
	await _flight_section(_flight_picture)
	await _flight_section(_flight_looks)


func _flight_section(run: Callable) -> void:
	var cam_was := get_viewport().get_camera_3d()
	var file := "user://ui-test-backdrop-flight.json.gz"
	var path_was: String = MenuBackgroundScript.snapshot_path
	MenuBackgroundScript.snapshot_path = file
	Settings.hold("interface", {"backdrop": "snapshot"})
	_helpers = AreaBackdrop.new()
	add_child(_helpers)
	var parsed: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(MOCK_MENU_WORLD))
	await run.call(file, parsed["messages"])
	remove_child(_helpers)
	_helpers.queue_free()
	MenuBackgroundScript.snapshot_path = path_was
	DirAccess.remove_absolute(file)
	Settings.release("interface")
	TerrainTextures.forget_surfaces()
	if cam_was != null:
		cam_was.make_current()
	await get_tree().process_frame


## The menu with `data` as its backdrop, `seconds` into its first loop: [the background (to be freed), what of `line` moves].
func _flight_played(file: String, data: Dictionary, line: AreaBackdrop.EdgeLine, seconds: float) -> Array:
	BackdropRecorderScript.write(file, data)
	var bg: Node = MenuBackgroundScript.new()
	add_child(bg)
	while bg._maker != null or bg._clock < seconds - 1.0:
		await get_tree().process_frame
	var was: Dictionary = _helpers._backdrop_items(bg)
	while bg._clock < seconds:
		await get_tree().process_frame
	return [bg, _helpers._backdrop_edge_played(line, bg, was)]


## The bridges 0.3.0 and 0.3.1 told the splitters' inputs that stand (`sh`) without their ticks when an update came in
## near and far parts: a lane's number was read as a tick, the belts' clock ran millions of ticks ahead and every belt stood,
## in the game and in its recording. Such a list is passed over; a recording begun on such a clock is put right.
func _flight_belt_clock(file: String, source: Array) -> void:
	var line := AreaBackdrop.EdgeLine.new(73000, 16, -60, 110, 8, 5000)
	# A splitter facing north, its middle at 8, 24.5: the lines 1 to 4 lead in, 5 to 8 out; nothing on it.
	var splitter: Array = range(74500 * 8 + 1, 74500 * 8 + 9)
	var rows: Array = []
	var reads: Array = []
	for i in 8:
		var x: int = 2048 + [-188, -68, 68, 188][i % 4]
		rows.append_array([splitter[i], 5, 179, 8, x, 6221, x, 6310, x, 6399, 0, 0] if i < 4 else [splitter[i], 6, 128, 8, x, 6144, x, 6208, x, 6271, 0, 0])
		reads.append_array([splitter[i], 5018, 0])
	var more := {"more": splitter, "extras": [[3, {"t": "bs", "k": 5018, "p": 6, "part": 2, "parts": 2, "lm": rows, "sl": reads}]]}
	var made: Array = _helpers._backdrop_lead_recording(file, source, line, more)
	var good: Dictionary = made[0]
	var at: int = made[3]
	check(_flight_of(good, "mv", false).size() == 1, "backdrop flight: a start says so when nothing moves")
	var last := 0
	for m: Dictionary in good["messages"]:
		last = maxi(last, int(m.get("k", 0)))
	var wrong: int = splitter[0]  # (596001: a lane's number where a tick should be)

	# The list as those bridges told it, 0.6 s into the loop, in both forms a client hears (JSON's and the binary wire's).
	for packed: bool in [false, true]:
		var msg := {"t": "bs", "k": 5300, "part": 1, "parts": 1, "sh": splitter.slice(0, 4)}
		if packed:
			msg["sh"] = PackedInt64Array(splitter.slice(0, 4))
		BeltItemsScript.without_lone_holds(msg)
		check(not msg.has("sh"), "backdrop flight: held inputs told without their ticks are passed over (%s)" % ["packed" if packed else "plain"])
	var told := {"t": "bs", "k": 5300, "part": 1, "parts": 1, "sh": [wrong, 5294, wrong + 1, 5300]}
	BeltItemsScript.without_lone_holds(told)
	check(told.get("sh") == [wrong, 5294, wrong + 1, 5300], "backdrop flight: with their ticks they stay: %s" % [told.get("sh")])

	var bad: Dictionary = good.duplicate(true)
	for m: Dictionary in bad["messages"]:
		if m["t"] == "bs" and float(m["dt"]) > 0.6:
			m["sh"] = splitter.slice(0, 4)
			break
	var run: Array = await _flight_played(file, bad, line, 2.0)
	var v2: RefCounted = run[0]._belt_items.v2_adapter()
	if v2 == null:
		print("NOT RUN: the backdrop's belts on an old bridge's clock (no native belt library)")
	else:
		var tick := int(v2.eng.call("tick"))
		check(tick >= at and tick <= last, "backdrop flight: the belts' clock keeps to the recording (%d to %d): %d" % [at, last, tick])
		check(run[1][0] >= 140 and run[1][1] >= run[1][0] - 1, "backdrop flight: the belts run on after such a list: %s" % [run[1]])
	run[0].free()

	# A recording made while the game's belts stood on such a clock: the engine's tick is not one the bridge has told.
	var ahead: Array = _helpers._backdrop_lead_recording(file, source, line, more.merged({"clock": wrong + 1}))
	var live: Array = (ahead[0].get("messages", []) as Array).filter(func(m: Dictionary) -> bool: return BackdropRecorderScript.LIVE.has(m["t"]))
	check(ahead[2] == ["done"] and not live.is_empty() and int(live[0]["k"]) == at + 12 and live.all(func(m: Dictionary) -> bool: return int(m["k"]) <= last),
		"backdrop flight: a recording begins on a tick the bridge has told, whatever the belts' clock says: %s" % [live[0].get("k") if not live.is_empty() else ahead[2]])

	# One made so before (its start on the wrong tick) is put right as it is read.
	var old: Dictionary = good.duplicate(true)
	for m: Dictionary in old["messages"]:
		if int(m.get("k", 0)) == at:
			var places: Dictionary = MenuBackgroundScript._tick_places(m)
			for key: String in places:
				for i: int in places[key]:
					if int(m[key][i]) == at:
						m[key][i] = wrong + 1
			m["k"] = wrong + 1
	run = await _flight_played(file, old, line, 2.0)
	var bg: Node = run[0]
	var opening := int(bg._opening[0]["k"]) if not bg._opening.is_empty() else -1
	check(opening >= at and opening <= at + 12 and bg._tick_span > 400 and bg._tick_span < 600,
		"backdrop flight: the start of an old recording is put on its own tick (%d): %d, a loop %d ticks" % [at, opening, bg._tick_span])
	if bg._belt_items.v2_adapter() != null:
		var tick := int(bg._belt_items.v2_adapter().eng.call("tick"))
		check(tick >= at and tick <= last and run[1][0] >= 140 and run[1][1] >= run[1][0] - 1,
			"backdrop flight: and its belts run: at %d, %s" % [tick, run[1]])
	bg.free()


const TURRET := 990900
const COLLECTOR := 990901
const LAMP := 990902
const BUILT := 990903
const LOST := 990904
const COLD := 990905  # a machine whose state the bridge tells only after the start
const ROCK := 990950
const ROCK_SHOT := 990951
const ROCK_FAR := 990952
const ROCK_LATE := 990953  # comes in the seconds' last part


## A platform's flight as the bridge tells it, for _backdrop_lead_recording()'s "extras": the lead's 44 updates, then 80.
func _flight_told(k0: int) -> Array:
	var out: Array = []
	for made: Array in [[TURRET, 25, 2048, 2048], [COLLECTOR, 60, 3072, 1024], [LAMP, 17, 2560, 2560], [LOST, 10, 2816, 2816], [COLD, 25, 3328, 3328]]:
		out.append([1, {"t": "add", "e": [made[0], made[1], made[2], made[3], 0]}])
	out.append([1, {"t": "st", "l": [LAMP, 1]}])
	out.append([2, {"t": "mst", "k": k0 + 12, "l": [TURRET, 4096, 990999, 4096]}])
	out.append([3, {"t": "ptd", "k": k0 + 18, "si": 5, "l": [8, 8, 25, 400, 0, 30]}])
	out.append([3, {"t": "pej", "k": k0 + 18, "si": 5, "l": [[1, 2048, 2048, 300, 0, k0 + 10, k0 + 1510], [1, 100000, 0, 300, 0, k0 + 10, k0 + 1510]]}])
	out.append([2, {"t": "dprotos", "part": 1, "parts": 1, "l": [[1, "small-rock"]]}])
	out.append([2, {"t": "acol", "k": k0 + 12, "l": [[COLLECTOR, 2, 100, 1, []]]}])
	out.append([2, {"t": "ts", "k": k0 + 12, "l": [[TURRET, 250, 5, 0, 8192, 2048]]}])
	out.append([2, {"t": "acol", "k": k0 + 12, "g": [[COLLECTOR, "metallic-asteroid-chunk", 3072, 512]]}])
	for update in 200:
		var k := k0 + update * 6
		var rocks: Array = [[ROCK, 64, 30720, -10240 + update * 40, 100], [ROCK_FAR, 64, 76800, 0, 100]]
		if update < 60:
			rocks.append([ROCK_SHOT, 65, 5120, -2560 + update * 40, 0])
		if update >= 105:
			rocks.append([ROCK_LATE, 65, 5120, 5120, 0])
		out.append([update, {"t": "mv", "k": k, "p": 6, "part": 1, "parts": 1, "l": rocks}])
		if update % 10 == 0:
			out.append([update, {"t": "plat", "k": k, "on": 7, "here": "", "days": [["nauvis", 25200, 1000, 0]],
				"l": [{"i": 8, "name": "Another secret"}, {"i": 7, "name": "A secret name", "sp": 200, "from": "nauvis", "to": "solar-system-edge",
					"d": 40 + update / 10, "len": 15000, "pa": 0, "loc": "", "sched": [{"st": "A secret stop"}]}]}])
			out.append([update, {"t": "ach", "k": k, "l": [["metallic-asteroid-chunk", 2560, 1024, 0, 60], ["oxide-asteroid-chunk", 76800, 0, 0, 60]]}])
	# In the seconds (the update they start at is not quite fixed: these lie well inside).
	for update in range(65, 75):
		var k := k0 + update * 6
		out.append([update, {"t": "pj", "k": k, "p": [77, "rocket", 2048 + (update - 65) * 300, 2048, 78, "rocket", 76800, 0], "b": [79, "laser-beam", 2048, 2048, 8192, 2048], "x": [], "e": []}])
	out.append([70, {"t": "rb", "k": k0 + 420, "p": 60, "sm": 1000, "part": 1, "parts": 1, "u": [], "g": []}])  # (robots' news: its start comes first in the file)
	out.append([75, {"t": "pj", "k": k0 + 450, "p": [], "b": [], "x": ["rocket-explosion", 5048, 2048], "e": [77, 5048, 2048]}])
	out.append([75, {"t": "died", "u": ROCK_SHOT, "p": 65, "x": 5120, "y": 0, "dt": "explosion", "src": "rocket"}])
	out.append([75, {"t": "died", "u": ROCK_FAR, "p": 64, "x": 76800, "y": 0}])
	out.append([80, {"t": "ts", "k": k0 + 480, "l": [[TURRET, 500, 2, 0, 2048, 8192], [990999, 0, 1, 0]]}])
	out.append([80, {"t": "hp", "k": k0 + 480, "part": 1, "parts": 1, "l": [TURRET, 400, 990999, 300]}])
	out.append([82, {"t": "st", "l": [COLD, 1]}])
	out.append([84, {"t": "st", "l": [COLD, 0, 990999, 1]}])
	out.append([85, {"t": "add", "e": [BUILT, 10, 1536, 2816, 0]}])
	out.append([85, {"t": "del", "u": LOST, "p": 10, "x": 2816, "y": 2816}])
	out.append([85, {"t": "st", "l": [LAMP, 0]}])
	out.append([85, {"t": "mst", "k": k0 + 510, "l": [TURRET, 8192, 990999, 8192]}])
	return out


## The game's world as the recorder asks it for the states it shows.
class StatedWorld extends RefCounted:
	var working := {TURRET: 1, LAMP: 1, COLD: 1, 990999: 1}
	var lamp_colors := {LAMP: 255}
	var lamp_always := {LAMP: true}
	var vehicle_fuel := {COLD: 4, 990999: 4}
	var machine_state := {TURRET: 4096, COLD: 4108, 990999: 4096}
	var flushed := 0

	func flush_states() -> void:
		flushed += 1


## The machines' states at a recording's start are those the game shows, all of them: the bridge tells them in rounds of five seconds.
func _flight_states_stood(file: String, source: Array, line: AreaBackdrop.EdgeLine, info: Dictionary) -> void:
	var stated := StatedWorld.new()
	var asked: Array = []
	var standing := func() -> Dictionary:
		asked.append(1)
		return {"passing": {"at": 5.0}}
	var data: Dictionary = _helpers._backdrop_lead_recording(file, source, line, {"extras": _flight_told(5000), "info": info, "world": stated, "standing": standing})[0]
	var stood: Array = _flight_of(data, "st", false)
	var st: Dictionary = stood[-1] if not stood.is_empty() else {}
	var known := {}
	for key: String in ["l", "lc", "ao", "vf"]:
		known[key] = {}
		var pairs: Array = st.get(key, [])
		for i in range(0, pairs.size() - 1, 2):
			known[key][int(pairs[i])] = int(pairs[i + 1])
	check(stated.flushed == 1 and known["l"] == {TURRET: 1, LAMP: 1, COLD: 1} and known["lc"] == {LAMP: 255} and known["ao"] == {LAMP: 1} and known["vf"] == {COLD: 4},
		"backdrop picture: every machine of the square stands as the game showed it: %s" % [known])
	var doing := {}
	for m: Dictionary in _flight_of(data, "mst", false):
		for i in range(0, m["l"].size() - 1, 2):
			doing[int(m["l"][i])] = int(m["l"][i + 1])
	check(doing == {TURRET: 4096, COLD: 4108}, "backdrop picture: and does what the game said it did: %s" % [doing])
	check(asked.size() == 1 and data.get("passing") == {"at": 5.0}, "backdrop picture: what else stands is asked for once, when the seconds start: %s" % [data.get("passing")])


## A recording's messages of one kind: those of its start, or (`live`) those after it.
func _flight_of(data: Dictionary, t: String, live: bool) -> Array:
	return (data.get("messages", []) as Array).filter(func(m: Dictionary) -> bool: return m["t"] == t and (float(m["dt"]) > 0.0) == live)


func _flight_movers(data: Dictionary) -> Dictionary:
	var units := {}
	for m: Dictionary in _flight_of(data, "mv", true):
		for rec: Array in m["l"]:
			units[int(rec[0])] = true
	return units


## The backdrop's loop moved on to `clock` seconds: what came before it is played at once.
func _flight_to(bg: Node, clock: float) -> void:
	bg._clock = clock
	for i in 3:
		await get_tree().process_frame


func _flight_picture(file: String, source: Array) -> void:
	_flight_parts_and_lamps()
	var line := AreaBackdrop.EdgeLine.new(73000, 16, -60, 110, 8, 5000)
	var told := _flight_told(5000)
	var rocks: Array = PassingScript.COUNTS.map(func(n: int) -> Array:
		var out: Array = []
		for i in n:
			out.append_array([1000 + i, 30.0, -9.0, i, 1.0, 0.5, 1])
		return out)
	var info := {"space": true, "planet": "", "platform": 7, "passing": {"at": 90.5, "spin": 1.5, "length": 400, "middle": [0, 0], "sides": [-20, 20], "rocks": rocks}, "spin": {"k": 5000, "l": [["nauvis", 25200, 0.7, 1, 0.4], 5, ["x"]]}}
	var data: Dictionary = _helpers._backdrop_lead_recording(file, source, line, {"extras": told, "info": info})[0]
	_flight_states_stood(file, source, line, info)
	var stands: Array = _flight_of(data, "ts", false)
	check(stands.size() == 1 and stands[0]["l"] == [[float(TURRET), 250.0, 0.0, 0.0, 8192.0, 2048.0]],
		"backdrop picture: the turrets as they stood, their shots over: %s" % [stands])
	stands = _flight_of(data, "acol", false)
	check(stands.size() == 1 and int(stands[0]["l"][0][0]) == COLLECTOR and not stands[0].has("g"),
		"backdrop picture: the collectors as they stood: %s" % [stands])
	stands = _flight_of(data, "plat", false)
	check(stands.size() == 1 and _flight_of(data, "plat", true).size() >= 7 and stands[0]["l"].size() == 1 and int(stands[0]["l"][0]["i"]) == 7,
		"backdrop picture: the platform's flight, from the start on: %s" % [stands])
	check(not "secret" in JSON.stringify(data["messages"]), "backdrop picture: and no names or stops of any platform")
	var units := _flight_movers(data)
	check(units.has(ROCK) and units.has(ROCK_SHOT) and not units.has(ROCK_FAR),
		"backdrop picture: asteroids are kept past the square, not from far away: %s" % [units.keys()])
	var shots: Array = _flight_of(data, "pj", true)
	check(shots.size() == 11 and shots[0]["p"].size() == 4 and shots[0]["b"].size() == 6 and shots[10]["x"].size() == 3,
		"backdrop picture: shots, beams and explosions, only those in view: %s" % [shots[0] if not shots.is_empty() else []])
	check(_flight_of(data, "died", true).size() == 1 and _flight_of(data, "ts", true)[0]["l"].size() == 1 and _flight_of(data, "hp", true)[0]["l"].size() == 2,
		"backdrop picture: deaths, turrets and health of the square")
	var died: Dictionary = _flight_of(data, "died", true)[0]
	check(died["dt"] is float and BackdropPictureScript.from_file(died)["dt"] == "explosion", "backdrop picture: a death keeps what it was of beside its time: %s" % [died])
	stands = _flight_of(data, "ptd", false)
	check(stands.size() == 1 and stands[0]["l"] == [8.0, 8.0, 25.0] and not stands[0].has("si"), "backdrop picture: the deck's cracks in the square: %s" % [stands])
	stands = _flight_of(data, "pej", false)
	check(stands.size() == 1 and stands[0]["l"].size() == 1 and int(stands[0]["l"][0][1]) == 2048, "backdrop picture: what drifts away from it: %s" % [stands])
	check(_flight_of(data, "mst", true).size() == 1 and _flight_of(data, "mst", true)[0]["l"].size() == 2, "backdrop picture: what the square's machines do, when it changed")
	check(_flight_of(data, "add", true).size() == 1 and _flight_of(data, "del", true).size() == 1 and _flight_of(data, "st", true).size() == 3,
		"backdrop picture: what is built, lost and switched, when it was")

	BackdropRecorderScript.write(file, data)
	var sfx_was: Variant = MenuSfxScript.instance
	var bg: Node = MenuBackgroundScript.new()
	add_child(bg)
	while bg._maker != null:
		await get_tree().process_frame
	var layers: Node = bg._layers
	var ahead: float = fposmod(layers.space_sky.spin.cloud_turns("nauvis") - layers.space_sky.spin.turns("nauvis"), 1.0)
	check(absf(layers.space_sky.spin.turns("nauvis") - 0.71) < 0.005 and absf(ahead - 0.4) < 0.02,  # (the clouds go on while the backdrop loads)
		"backdrop picture: the planet and its clouds stand as they did in the game: %.3f, clouds %.3f ahead" % [layers.space_sky.spin.turns("nauvis"), ahead])
	var spin: RefCounted = PlanetSpinScript.new()
	spin.stand(layers.space_sky.spin.told())
	spin.stand([])
	check(spin.told()["l"].size() == layers.space_sky.spin.told()["l"].size(), "backdrop picture: what is told of the planets can be told again")
	check(bg._fill == null or not bg._fill.visible, "backdrop picture: no fill light in space, as in a game")
	check(layers.passing.stood == null and (layers.passing._native == null or not layers.passing.layers.is_empty() and layers.passing.told()["rocks"].all(func(of: Array) -> bool: return int(of[0]) >= 1000)),
		"backdrop picture: the rocks it passes are those of the game")
	var died_at := float(_flight_of(data, "died", true)[0]["dt"])
	for loop in 2:
		var where := "backdrop picture, loop %d: " % (loop + 1)
		await _flight_to(bg, 0.05)
		check(bg._loop == loop and layers.turrets.count() == 1 and layers.collectors._collectors.has(COLLECTOR), where + "the turret and the collector are drawn")
		check(layers.model.asteroid_chunks.size() == 1, where + "the loose chunks are there: %d" % layers.model.asteroid_chunks.size())
		check(bg.world.entities.has(LOST) and not bg.world.entities.has(BUILT) and int(bg.world.working[LAMP]) == 1,
			where + "the world stands as it did at the start")
		check(int(bg.world.machine_state.get(TURRET, -1)) == 4096 and not bg.world.machine_state.has(990999), where + "a machine does what it did at the start: %s" % [bg.world.machine_state])
		check(layers.edge.crack_count() == 1 and (layers.edge._nat == null or layers.edge.item_count() == 1),
			where + "the deck is cracked, a thrown item drifts: %d, %d" % [layers.edge.crack_count(), layers.edge.item_count()])
		check(int(bg.world.working.get(COLD, -1)) == 1, where + "a machine told of only later stands from the start as it was told first: %s" % [bg.world.working.get(COLD)])
		check(layers.space_sky.planet == "nauvis" and layers._flight.get("to") == "solar-system-edge", where + "the platform flies, its planet in the sky")
		check(layers.passing.shown == 1.0 or layers.passing.layers.is_empty(), where + "the rocks it passes don't fade in: %s" % layers.passing.shown)
		check(bg._movers._movers.has(ROCK) or bg._movers._pending.has(ROCK), where + "the asteroid outside the square is there")
		check(not bg._movers._movers.has(ROCK_LATE) and not bg._movers._pending.has(ROCK_LATE), where + "none that came later in the last loop")
		await _flight_to(bg, died_at - 0.35)
		check(layers.fx.weapons._flying.size() == 1 and layers.fx.weapons._beams.size() == 1,
			where + "a rocket and a beam fly: %d, %d" % [layers.fx.weapons._flying.size(), layers.fx.weapons._beams.size()])
		await _flight_to(bg, died_at + 0.05)
		check(layers.fx.weapons._flying.is_empty(), where + "the rocket is gone")
		check(not bg._movers._movers.has(ROCK_SHOT) and not bg._movers._pending.has(ROCK_SHOT), where + "the asteroid it hit is gone")
		await _flight_to(bg, died_at + 1.2)
		check(not bg.world.entities.has(LOST) and bg.world.entities.has(BUILT) and int(bg.world.working[LAMP]) == 0 and int(bg.world.machine_state.get(TURRET, -1)) == 8192,
			where + "what was built, lost and switched off since")
		await _flight_to(bg, bg._length - 0.15)
		check(bg._movers._movers.has(ROCK_LATE) or bg._movers._pending.has(ROCK_LATE), where + "an asteroid came")
		await _flight_to(bg, bg._length + 0.01)
	# A loop's first frame has what stood at the start, and nothing of the last loop's end.
	layers.handle({"t": "pw", "k": 1, "l": [TURRET, 0]})
	layers.turrets.handle_states({"t": "ts", "l": [[BUILT, 300, 1, 0]]})
	bg._clock = bg._length
	bg._process(0.01)
	check(bg._clock < 0.1 and layers.model.asteroid_chunks.size() == 1 and layers.turrets.count() == 1 and layers.collectors._collectors.has(COLLECTOR),
		"backdrop picture: nothing is gone for a frame at a loop's start: %d chunks, %d turrets" % [layers.model.asteroid_chunks.size(), layers.turrets.count()])
	check(layers.fluids_power.power_state(TURRET) == -1, "backdrop picture: power lost in the last loop is back")
	bg._to_the_start({"l": []})
	check(bg._movers._movers.is_empty(), "backdrop picture: where nothing moved at the start, nothing of the last loop stays: %s" % [bg._movers._movers.keys()])
	_flight_put_back(bg)
	check(MenuSfxScript.instance == sfx_was, "backdrop picture: the menu's own sounds stay the ones in use")
	bg.free()

	# Without the layers, as before: the belts and movers only, and the world still plays its changes.
	var wanted_was: bool = BackdropLayersScript.wanted
	BackdropLayersScript.wanted = false
	bg = MenuBackgroundScript.new()
	add_child(bg)
	while bg._maker != null:
		await get_tree().process_frame
	await _flight_to(bg, died_at)
	check(bg._layers == null and bg.space and not bg.world.entities.is_empty(), "backdrop picture: --menu-backdrop-layers=off: none of them")
	bg.free()
	BackdropLayersScript.wanted = wanted_was

	# On the ground nothing is kept past the square, where there is no ground to see it on.
	data = _helpers._backdrop_lead_recording(file, source, line, {"extras": told, "info": {"planet": "nauvis"}})[0]
	units = _flight_movers(data)
	check(units.has(ROCK_SHOT) and not units.has(ROCK) and _flight_of(data, "plat", true).is_empty() and _flight_of(data, "ts", false).size() == 1, "backdrop picture: on the ground only the square's own: %s" % [units.keys()])


const CAR := 990970
const CAR_FAR := 990971  # outside the square: nothing in the file may name it
const TREE := Vector2i(4096, 4352)


## Vehicles' colours, flames, stumps, trees that change: as they stood and as they came, and of all these, of marks,
## flashes, shields and engines' loads nothing from outside the square (a file may be given to others).
func _flight_looks(file: String, source: Array) -> void:
	var line := AreaBackdrop.EdgeLine.new(73000, 16, -60, 110, 8, 5000)
	var told: Array = [
		[1, {"t": "add", "e": [0, 26, TREE.x, TREE.y, 0, {"tv": 1}]}],
		[1, {"t": "crp", "cx": 0, "cy": 0, "l": [230, 26, 2048, 2048, 0, 1]}],
		[1, {"t": "crp", "cx": 9, "cy": 0, "l": [230, 26, 76800, 2048, 0, 1]}],
		[2, {"t": "vc", "l": [CAR, 0xff0000, 128, CAR_FAR, 0x0000ff, 128]}],
		[3, {"t": "smk", "k": 5018, "ld": [CAR, 50, CAR_FAR, 70], "w": [250, 2000]}],
		[65, {"t": "sk", "k": 5390, "l": [CAR, "acid-sticker-small", 600, CAR_FAR, "acid-sticker-small", 600]}],
		[68, {"t": "sk", "k": 5408, "l": [CAR_FAR, "acid-sticker-small", 580]}],
		[70, {"t": "sk", "k": 5420, "l": [CAR_FAR, "acid-sticker-small", 570]}],
		[70, {"t": "gf", "k": 5420, "l": [1, "fire-flame", 2048, 2048, -1, 2, "fire-flame", 76800, 0, -1],
			"m": [76800, 0, 1, 2048, 2048, 2], "mn": ["big-scorchmark", "medium-scorchmark"], "ma": [70000, 0, 12288]}],
		[71, {"t": "lt", "k": 5426, "l": [], "f": [76800, 0, 6000, 60, 1, 59, 0, 100, 800]}],
		[71, {"t": "lt", "k": 5426, "l": [[2048, 2048, 1], [76800, 0, 0]], "f": [76800, 0, 750, 10, 1, 9, 0, 50, 80]}],
		[72, {"t": "hp", "k": 5432, "part": 1, "parts": 1, "l": [], "s": [CAR, 500, CAR_FAR, 400]}],
		[74, {"t": "vc", "l": [CAR_FAR, 0x00ff00, 128]}],
		[75, {"t": "tv", "cx": 0, "cy": 0, "b": 255, "l": [TREE.x, TREE.y, 15]}],
		[75, {"t": "tv", "cx": 9, "cy": 0, "b": 255, "l": [2048, 2048, 15]}],
		[76, {"t": "crp", "cx": 1, "cy": 0, "l": [230, 26, 10240, 2048, 0, 1]}],
	]
	for update in 200:
		told.append([update, {"t": "mv", "k": 5000 + update * 6, "p": 6, "part": 1, "parts": 1, "l": [[CAR, 40, 3072, 3072, 0], [CAR_FAR, 40, 76800, 0, 0]]}])
	var data: Dictionary = _helpers._backdrop_lead_recording(file, source, line, {"extras": told, "info": {"planet": "nauvis"}})[0]
	var text := JSON.stringify(data["messages"])
	var kinds := ["crp", "vc", "smk", "sk", "gf", "lt", "hp", "tv"]
	var ours := JSON.stringify((data["messages"] as Array).filter(func(m: Dictionary) -> bool: return kinds.has(m["t"])))
	check(not text.contains(str(CAR_FAR)) and not ours.contains("76800") and not ours.contains("70000"),
		"backdrop looks: nothing from outside the square is in the file")
	var lay: Array = _flight_of(data, "crp", false)
	var fell: Array = _flight_of(data, "crp", true)
	check(lay.size() == 1 and int(lay[0]["cx"]) == 0 and lay[0]["l"].size() == 6 and fell.size() == 1 and int(fell[0]["cx"]) == 1,
		"backdrop looks: a stump as it stood, one that came later: %s %s" % [lay, fell])
	var paint: Array = _flight_of(data, "vc", false)
	check(paint.size() == 1 and _flight_of(data, "vc", true).is_empty() and paint[0]["l"] == [float(CAR), float(0xff0000), 128.0],
		"backdrop looks: the car's colour from the start: %s" % [paint])
	var loads: Array = (data["messages"] as Array).filter(func(m: Dictionary) -> bool: return m["t"] == "smk" and m.has("ld"))
	check(loads.size() == 1 and loads[0]["ld"] == [float(CAR), 50.0] and loads[0]["w"] == [250.0, 2000.0], "backdrop looks: only the square's engines' loads: %s" % [loads])
	var stuck: Array = _flight_of(data, "sk", true)
	check(stuck.size() == 2 and stuck[0]["l"].size() == 3 and stuck[1]["l"].is_empty(), "backdrop looks: the flames, then once that there are none: %s" % [stuck])
	var marks: Array = _flight_of(data, "gf", true)
	check(marks.size() == 1 and marks[0]["l"].size() == 5 and marks[0]["m"] == [2048.0, 2048.0, 1.0] and marks[0]["mn"] == ["medium-scorchmark"] and not marks[0].has("ma"),
		"backdrop looks: the square's marks with their names, not the square round the player: %s" % [marks])
	var bolts: Array = _flight_of(data, "lt", true)
	check(bolts.size() == 1 and bolts[0]["l"].size() == 1 and not bolts[0].has("f"), "backdrop looks: a bolt in the square, no flash from elsewhere: %s" % [bolts])
	var shields: Array = _flight_of(data, "hp", true)
	check(shields.size() == 1 and shields[0]["s"] == [float(CAR), 500.0], "backdrop looks: the square's shields: %s" % [shields])
	var greyed: Array = _flight_of(data, "tv", true)
	check(greyed.size() == 1 and int(greyed[0]["cx"]) == 0, "backdrop looks: the square's trees: %s" % [greyed])
	if greyed.is_empty() or fell.is_empty():
		return
	var later := maxf(float(greyed[0]["dt"]), float(fell[0]["dt"])) + 0.2

	BackdropRecorderScript.write(file, data)
	var bg: Node = MenuBackgroundScript.new()
	add_child(bg)
	while bg._maker != null:
		await get_tree().process_frame
	check(bg._layers.combat.stickers.weapons == bg._layers.fx.weapons, "backdrop looks: the flames have their pictures")
	var tree: Variant = bg.world.static_key(26, TREE.x, TREE.y)
	for loop in 2:
		var where := "backdrop looks, loop %d: " % (loop + 1)
		await _flight_to(bg, 0.05)
		var stands: Variant = bg.world.entities.get(tree)
		check(stands != null and int(stands.extra["tv"]) == 1, where + "the tree has its leaves: %s" % [stands.extra if stands != null else {}])
		check(bg._movers.creatures._told._chunks.keys() == [Vector2i.ZERO], where + "the stump lies there, the later one not: %s" % [bg._movers.creatures._told._chunks.keys()])
		var colour: Variant = bg._movers._vehicle_colors.get(CAR)
		check(colour is Color and (colour as Color).is_equal_approx(Color8(255, 0, 0, 128)), where + "the car is red: %s" % [colour])
		await _flight_to(bg, later)
		stands = bg.world.entities.get(tree)
		check(stands != null and (int(stands.extra["tv"]) >> 13) & 15 == 15, where + "the tree is bare: %s" % [stands.extra if stands != null else {}])
		check(bg._movers.creatures._told._chunks.size() == 2, where + "and a stump came")
		await _flight_to(bg, bg._length + 0.01)
	bg.free()

	# A still picture has its stumps too, and only its own.
	var still: RefCounted = BackdropPictureScript.new()
	still.note({"t": "crp", "cx": 0, "cy": 0, "l": [230, 26, 2048, 2048, 0, 1]})
	still.note({"t": "crp", "cx": 9, "cy": 0, "l": [230, 26, 76800, 2048, 0, 1]})
	var square := BackdropPictureScript.Square.new(Vector2i.ZERO, 2)
	check(still.remains(1, square).size() == 1, "backdrop looks: a still picture's stumps")
	still.note({"t": "crp", "cx": 0, "cy": 0, "l": []})
	check(still.remains(1, square).is_empty(), "backdrop looks: gone when the game says so")
	still.note({"t": "crp", "cx": 1, "cy": 0, "l": [230, 26, 10240, 2048, 0, 1]})
	still.left_surface()
	check(still.remains(1, square).is_empty(), "backdrop looks: another surface has its own")


## What goes with an entity when it is lost comes back with it; the file's own messages stay as they are.
func _flight_put_back(bg: Node) -> void:
	var world: Node = bg.world
	var changes: RefCounted = bg._changes
	changes.put_back()
	world.handle({"t": "st", "l": [LAMP, 1], "lc": [LAMP, 0xff2010], "ao": [LAMP, 1]})
	world.flush_states()
	var pipe: Variant = null
	for r: Variant in world.entities.values():
		if pipe == null and r.unit > 0 and r.extra.has("pc") and not r.extra.has("pc_mod"):
			pipe = r
	check(pipe != null, "backdrop put back: the square has a pipe")
	var lamp: Variant = world.entities[LAMP]
	for r: Variant in [lamp, pipe]:
		changes.play({"t": "del", "u": r.unit, "p": r.proto_id, "x": r.fixed.x, "y": r.fixed.y})
	check(not world.entities.has(LAMP) and not world.lamp_colors.has(LAMP), "backdrop put back: a lamp and its colour go")
	var built := {"t": "add", "e": [990960, pipe.proto_id, pipe.fixed.x, pipe.fixed.y, 0, {}]}
	changes.play(built)
	check((built["e"][5] as Dictionary).is_empty(), "backdrop put back: a file's message isn't written in: %s" % [built])
	changes.put_back()
	check(world.entities.has(LAMP) and int(world.lamp_colors.get(LAMP, -1)) == 0xff2010 and world.lamp_always.has(LAMP) and int(world.working[LAMP]) == 1,
		"backdrop put back: a lamp comes back lit, in its colour")
	var again: Variant = world.entities.get(pipe.unit)
	check(again != null and not again.extra.has("pc_mod") and not world.entities.has(990960), "backdrop put back: a pipe still finds its own neighbours")


## The start's lists in parts, and the ground's map of far lamps while the menu's layers and a game's change places.
func _flight_parts_and_lamps() -> void:
	var square := BackdropPictureScript.Square.new(Vector2i.ZERO, 2, 0, {1: Vector2i.ZERO, 2: Vector2i(9, 9)})
	var picture: RefCounted = BackdropPictureScript.new()
	picture.note({"t": "fl", "k": 10, "part": 1, "parts": 2, "l": [1, 1, 1, 50, 100, 15]})
	picture.note({"t": "fl", "k": 10, "part": 2, "parts": 2, "l": [2, 1, 1, 50, 100, 15]})
	picture.note({"t": "fl", "k": 70, "part": 1, "parts": 2, "l": [1, 1, 1, 99, 100, 15]})
	var out: Array = picture.start(80, func(m: Dictionary) -> Dictionary: return BackdropPictureScript.cut(m, square))
	check(out.size() == 1 and out[0]["part"] == out[0]["parts"] and out[0]["l"] == [1, 1, 1, 50, 100, 15],
		"backdrop parts: the last whole list stands, its parts counted again without the ones cut away: %s" % [out])
	var fire: Dictionary = BackdropPictureScript.cut({"t": "gf", "l": [1, "artillery-flare", 2048, 2048, 60], "si": 3, "fl": [9, 900000, 0]}, square)
	check(fire["l"].size() == 5 and not fire.has("fl") and not fire.has("si"), "backdrop parts: the flares of the whole surface stay out: %s" % [fire])
	var pole := [1, 4, 2048, 2048, 0, {"w": [5, 6], "wf": [0, 1000, 0, 4, 3, 90000, 0, 4]}]
	var add: Dictionary = BackdropPictureScript.cut({"t": "add", "e": pole}, square)
	check(add["e"][5] == {"w": [5, 6], "wf": [0, 1000, 0, 4]} and pole[5]["wf"].size() == 8, "backdrop parts: a wire's far end outside the square isn't named: %s" % [add])
	check(BackdropPictureScript.cut_record([1, 4, 2048, 2048, 0, {"wf": [0, 90000, 0, 4]}], square)[5] == {}, "backdrop parts: with none left nothing is said of them")
	check(BackdropPictureScript.cut({"t": "mst", "l": [1, 4096, 2, 4096]}, square)["l"] == [1, 4096] and BackdropPictureScript.cut({"t": "mst", "l": [2, 4096]}, square).is_empty(),
		"backdrop parts: only the square's machines, and no empty list, which would forget them all")
	picture = BackdropPictureScript.new()
	picture.note({"t": "pej", "k": 100, "l": [[1, 256, 256, 9, 0, 90, 140], [1, 512, 256, 9, 0, 95, 1595]]})
	picture.note({"t": "pej", "k": 120, "l": [[1, 512, 256, 9, 0, 95, 1595]]})
	out = picture.start(150, func(m: Dictionary) -> Dictionary: return BackdropPictureScript.cut(m, square))
	check(out.size() == 1 and out[0]["l"] == [[1, 512, 256, 9, 0, 95, 1595]], "backdrop parts: what drifts is there once, until it vanishes: %s" % [out])
	var later: Dictionary = MenuBackgroundScript._moved_on(out[0], {}, 500)
	check(later["l"] == [[1, 512, 256, 9, 0, 595, 2095]] and out[0]["l"][0][5] == 95, "backdrop parts: in the next loop it was thrown a loop later: %s" % [later])
	picture.left_surface()
	check(picture.start(150, func(m: Dictionary) -> Dictionary: return m).is_empty(), "backdrop parts: another surface has its own")
	var pod: Dictionary = BackdropPictureScript.cut({"t": "cp", "l": [[1, "descending", "surface", "a-secret-place", 256, 256]]}, square)
	check(pod["l"] == [[1, "descending", "surface", "", 256, 256]], "backdrop parts: a pod without the name of where it goes: %s" % [pod])
	var menus: Node = LampLayerScript.new()
	add_child(menus)
	var games: Node = LampLayerScript.new()
	add_child(games)
	menus.free()
	check(LampLayerScript.map_owner == games.get_instance_id(), "backdrop lamps: the menu's layer going leaves the game's map on the ground")
	games.free()
	check(LampLayerScript.map_owner == 0, "backdrop lamps: the last one takes it along")
