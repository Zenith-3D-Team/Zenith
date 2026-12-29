extends Node3D
## What a game's picture has besides the menu backdrop's world, belts, hands and movers (menu_background.gd): shots, beams,
## explosions, smoke and exhaust, turrets, asteroid collectors, chunks and rockets, health bars, lamps, machines' glow, fluids, wires,
## ghosts, plants and stones, a platform's planet and the rocks it passes. The game's own layers (as main.gd makes them),
## with no player and no camera rig, heard as well (backdrop_sound.gd); fed from the file's messages (backdrop_picture.gd says which are kept).
##
## Not drawn: the player's own character and gun, the interface with its Alt mode, other players' names, pollution, the
## remote view's fog, weather, and the land beyond the square.
## `--menu-backdrop-layers=off`: none of it, as before.

const Fx := preload("res://scripts/fx/fx.gd")
const SceneLight := preload("res://scripts/fx/scene_light.gd")
const TurretLayer := preload("res://scripts/world/turrets.gd")
const CollectorLayer := preload("res://scripts/world/collectors.gd")
const RocketLayer := preload("res://scripts/world/rockets.gd")
const CombatLayer := preload("res://scripts/world/combat.gd")
const PassingAsteroids := preload("res://scripts/world/passing_asteroids.gd")
const BackdropPicture := preload("res://scripts/menu/backdrop_picture.gd")
const BackdropSound := preload("res://scripts/menu/backdrop_sound.gd")
const DecorativeLayer := preload("res://scripts/world/decoratives.gd")
const LampLayer := preload("res://scripts/world/lamp_lights.gd")
const SignalLayer := preload("res://scripts/world/signal_lights.gd")
const WorkingGlow := preload("res://scripts/world/working_glow.gd")
const FluidsPowerLayer := preload("res://scripts/world/fluids_power.gd")
const WireLayer := preload("res://scripts/world/wires.gd")
const GhostLayer := preload("res://scripts/world/ghosts.gd")
const TerritoryLayer := preload("res://scripts/world/territories.gd")
const DemolisherLayer := preload("res://scripts/world/demolishers.gd")
const DisplayPanels := preload("res://scripts/world/display_panels.gd")
const PlatformEdge := preload("res://scripts/world/platform_edge.gd")
const SpaceSky := preload("res://scripts/world/space_sky.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")
const WeaponFx := preload("res://scripts/fx/weapon_fx.gd")
const TreeBurns := preload("res://scripts/world/tree_burns.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Switches := preload("res://scripts/switches.gd")
const Wire := preload("res://scripts/util/wire.gd")

static var wanted := Switches.on("--menu-backdrop-layers")

var world: Node3D
var movers: Node
## The sky of a backdrop in space, made by the menu (null: on the ground).
var space_sky: SpaceSky = null
var model := UiModel.new()
var fx := Fx.new()
var turrets := TurretLayer.new()
var collectors := CollectorLayer.new()
var rockets := RocketLayer.new()
var combat := CombatLayer.new()
var passing := PassingAsteroids.new()
var edge := PlatformEdge.new()
var planets_stood: Variant = null  # the file's `spin` (planet_spin.gd told()), none in an older one
var decoratives := DecorativeLayer.new()
var fluids_power := FluidsPowerLayer.new()

var sound: BackdropSound = null

var _lamps := LampLayer.new()
var _signals := SignalLayer.new()
var _spot := Spot.new()
var _flight := {}  # the platform's newest `plat` record
var _lay := {}  # chunks (Vector2i) of which the file tells what lay there at the start (`crp`)
var _fell := {}  # and those it tells of only later: nothing lay there


## What the layers that follow a game's camera rig are given: the middle of the view, which stays where it is.
class Spot extends Node3D:
	var target: Node3D = self

	func focus_point() -> Vector2:
		return Vector2(position.x, position.z)


## Makes the layers. `eprops`: the file's, shared as main.gd shares the UI's. `planet`: whose air is heard ("" in space).
func setup(world_: Node3D, movers_: Node, eprops: Dictionary, in_space: bool, planet := "") -> void:
	world = world_
	movers = movers_
	model.eprops = eprops
	_spot.name = "Spot"
	add_child(_spot)
	decoratives.world = world
	decoratives.rig = _spot
	_put(decoratives, "Decoratives")
	_lamps.protos = world.protos
	_lamps.world = world
	_lamps.far_chunks = world.far_chunks
	_put(_lamps, "Lamps")
	_signals.protos = world.protos
	_signals.world = world
	_signals.far_chunks = world.far_chunks
	_put(_signals, "SignalLights")
	var glow := WorkingGlow.new()
	glow.world = world
	glow.far_chunks = world.far_chunks
	_put(glow, "WorkingGlow")
	_lamps.working_glow = glow
	_lamps.signal_lights = _signals
	fluids_power.world = world
	fluids_power.model = model
	_put(fluids_power, "FluidsPower")
	_lamps.power = fluids_power
	for made: Array in [[WireLayer.new(), "Wires"], [GhostLayer.new(), "Ghosts"], [DisplayPanels.new(), "DisplayPanels"]]:
		made[0].world = world
		_put(made[0], made[1])
	combat.world = world
	combat.movers = movers
	_put(combat, "Combat")
	var territories := TerritoryLayer.new()
	territories.model = model
	_put(territories, "Territories")
	var demolishers := DemolisherLayer.new()
	demolishers.model = model
	demolishers.protos = world.protos
	_put(demolishers, "Demolishers")
	rockets.movers = movers
	rockets.model = model
	rockets.fx = fx
	_put(rockets, "Rockets")
	passing.world = world
	passing.at_once = true  # (the platform has been on its way, and its deck is all there)
	_put(passing, "PassingAsteroids")
	edge.protos = world.protos
	edge.world = world
	edge.played_tick = 0
	_put(edge, "PlatformEdge")
	collectors.model = model
	collectors.world = world
	_put(collectors, "Collectors")
	fx.picture_only = true
	SceneLight.left = Vector3.ONE  # the picture's light is noon's, whatever the last game's was
	TreeBurns.reset()  # and its trees didn't burn in the last game
	fx.world = world
	fx.movers = movers
	fx.combat = combat
	fx.decoratives = decoratives
	_put(fx, "Fx")
	fx.set_planet("" if in_space else planet, in_space)
	fx.event_sounds.model = model
	fx.event_sounds.fluids = fluids_power
	sound = BackdropSound.new(fx)
	turrets.world = world
	turrets.movers = movers
	turrets.fx = fx
	_put(turrets, "Turrets")
	fx.weapons.turrets = turrets
	world.animator.turrets = turrets
	world.animator.collectors = collectors
	world.animator.rockets = rockets
	model.lightning_struck.connect(world.animator.strike)
	combat.stickers.weapons = fx.weapons
	movers.vehicles.model = model
	movers.vehicles.turrets = turrets
	movers.vehicles.sprites = fx.sprites
	movers.robot_items.ui_model = model
	_apply_settings()


func _put(layer: Node, called: String) -> void:
	layer.name = called
	add_child(layer)


## The graphics settings these layers have, as main.gd's _apply_game_settings().
func _apply_settings() -> void:
	WeaponFx.set_tracers(bool(Settings.get_value("graphics", "bullet_tracers")))
	WeaponFx.CombatLights.set_strength(float(Settings.get_value("graphics", "combat_light_strength")))
	decoratives.set_options(bool(Settings.get_value("graphics", "decoratives")), float(Settings.get_value("graphics", "decorative_density")))
	decoratives.distance = clampf(float(Settings.get_value("graphics", "decorative_distance")), 32.0, 320.0)
	decoratives.set_grass(str(Settings.get_value("graphics", "grass_3d")))


## A message of the file (its ticks moved on to this loop), as main.gd hands it out. `again`: in a later loop than the first.
func handle(msg: Dictionary, again := false) -> void:
	if str(msg.get("t", "")) in ["died", "afx"]:
		msg = BackdropPicture.from_file(msg)
	edge.played_tick = maxi(edge.played_tick, int(msg.get("k", 0)))
	match str(msg.get("t", "")):
		"mv", "afx", "gf", "steps", "eprops", "esnd":
			fx.handle(msg)
		"sk":
			combat.stickers.handle(msg)
		"vc":
			movers.handle_colors(msg)
		"crp":
			var told: Dictionary = _fell if float(msg.get("dt", 0.0)) > 0.0 else _lay
			told[Vector2i(int(msg.get("cx", 0)), int(msg.get("cy", 0)))] = true
			movers.creatures.handle_remains(msg, world.protos)
		"pj":
			turrets.handle_projectiles(msg)
			fx.handle(msg)
		"lt":
			fx.handle(msg)
			model.handle(msg)
		"ts":
			turrets.handle_states(msg)
			_get_ready()
		"tf":
			turrets.handle_fire(msg)
		"en":
			movers.creatures.handle_attacks(msg)
			_get_ready()
		"acol":
			collectors.handle(msg)
		"hp":
			combat.handle_health(msg)
		"died":
			_died(msg)
		"fl", "pw", "ht":
			fluids_power.handle(msg)
		"tr":
			movers.handle_trains(msg)
			model.handle(msg)
		"plat":
			_fly(msg, again)
		"ptd", "pej":
			msg = msg.duplicate()
			msg["si"] = world.surface_index  # (a file doesn't say which)
			edge.handle(msg)
		"dec", "dprotos", "iuse":
			decoratives.handle(msg)
		_:
			model.handle(msg)


## A fight's effects are made before its first shot.
func _get_ready() -> void:
	fx.weapons.prewarm_fights()
	movers.creatures.prewarm()


func _died(msg: Dictionary) -> void:
	fx.handle(msg)  # (first: it looks up what died)
	combat.handle_died(msg)
	var dead = world.protos.entity(int(msg.get("p", 0)))
	if dead == null:
		return
	var cause: Variant = Vector3(int(msg["cx"]) / 256.0, 0.0, int(msg["cy"]) / 256.0) if msg.has("cx") and msg.has("cy") else null
	movers.creatures.died_at(dead.name, Vector3(int(msg.get("x", 0)) / 256.0, 0.0, int(msg.get("y", 0)) / 256.0), cause,
		str(msg.get("dt", "")), int(msg.get("u", 0)), int(msg.get("dmg", 0)), str(msg.get("src", "")))


## The platform's flight. Its planet turns on through the loops: each would tell it the first one's time of day again.
func _fly(msg: Dictionary, again: bool) -> void:
	var l := Wire.array(msg.get("l"))
	if l.is_empty() or space_sky == null:
		return
	var first := _flight.is_empty()
	_flight = l[0]
	var days := Wire.array(msg.get("days"))
	space_sky.spin.heard(float(msg.get("k", 0)), [] if again else days)
	var planets := days.map(func(row: Variant) -> String: return str(row[0]) if row is Array and not (row as Array).is_empty() else "")
	space_sky.is_planet = func(location: String) -> bool: return location in planets  # (a mod's planet has a day too)
	if first:
		space_sky.spin.stand(planets_stood)
		space_sky.start(_flight)
	else:
		space_sky.show_for(_flight)


## A loop's start: what the last one left flying, burning or hurt goes; the file tells what stands. The sky and the rocks
## passing go on.
func restart() -> void:
	fx.start_sounds_over()
	fx.weapons.reset()
	combat.reset()
	rockets.reset()
	turrets.reset(true)
	edge.reset()
	fluids_power.handle({"t": "pw", "k": -2, "l": []})
	for t: String in ["ach", "legs", "rc", "seg", "cp"]:
		model.handle({"t": t, "l": []})
	for chunk: Vector2i in _fell:
		if not _lay.has(chunk):
			movers.creatures.handle_remains({"t": "crp", "cx": chunk.x, "cy": chunk.y, "l": []}, world.protos)


## Each frame. `at`: the middle of the view; `still`: nothing plays (a picture without its seconds).
func advance(delta: float, at: Vector2, sun: DirectionalLight3D) -> void:
	_spot.position = Vector3(at.x, 0.0, at.y)
	fx.picture_focus = at
	_lamps.focus = at
	_signals.focus = at
	sound.step(delta)
	if space_sky != null:
		space_sky.advance(delta, true, sun)
		passing.update(_flight, delta)


func _exit_tree() -> void:
	if world != null and is_instance_valid(world) and model.lightning_struck.is_connected(world.animator.strike):
		model.lightning_struck.disconnect(world.animator.strike)
