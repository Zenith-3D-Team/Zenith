extends PanelContainer
## Factorio's entity info panel on the right of the screen: what the mouse is over in the world,
## with its name, quality, health, working state, recipe (when Alt-mode or a screen told us),
## train stop name (rich text), ore left, ghost (with the item it needs and how many the inventory has)
## and deconstruction / upgrade marks, then the entity's stats from Factoriopedia's data (crafting
## speed, energy, pollution, health, resistances, module slots...), as Factorio's tooltips list them,
## the craft's progress and the burning fuel (drawn on between the mod's answers, I26), a crafting
## machine's ingredients and products a second (J15) and what is
## inside: a machine's input, output and fuel, a chest's or wagon's contents (I2); a resource's amount (an
## infinite one's yield), the fluid it needs and the drills that mine it (L6); a pipe's pipeline extent and
## Factorio's "Pipeline overextended" (L11). factorio_ui.gd places it under the minimap and calls show_entity()
## every frame with the hovered entity (or null). With nothing hovered and the map view's resource patch under
## the mouse (ui_model.map_patch, `rpatch`), that patch: its name and amount summed, or its combined yield (L6).
##
## Laid out as Factorio 2.1's (measured on tools/ui_reference/hover.py's pictures): as wide as the
## side menu (256) and flush with it, a picture of the entity on a dark strip (its icon here, where
## Factorio films it), the name on the tooltip's cream title bar, a status dot and word, then the
## lines; no key hints.
##
## Zenith's own (N8): the model pack that draws the entity, its picture as the Model packs window's
## rows show it, a small frame action button at the right of the title bar; its tooltip names the
## pack and its credit, a click opens the Model packs window on that pack with the entity's family
## shown. Factorio's panel takes no mouse, and the mouse can't reach this one by itself (it shows
## what is under the mouse), so it holds its entity while the mouse is on it, or heading straight for
## it (HOLD_MSEC at most from leaving the entity), as a menu holds a submenu the mouse crosses to.
## `--entity-info-pack=off`: no symbol, the panel as before.

const LocaleNames := preload("res://scripts/world/locale_names.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const WorldMirror := preload("res://scripts/world/world.gd")
const Info := preload("res://scripts/ui/factorio/info_text.gd")
const AddonUi := preload("res://scripts/addons/addon_ui.gd")
const RichText := preload("res://scripts/ui/factorio/rich_text.gd")
const Slot := preload("res://scripts/ui/factorio/slot.gd")
const ProductionPanels := preload("res://scripts/ui/factorio/production_panels.gd")
const MachineScreen := preload("res://scripts/ui/factorio/machine_screen.gd")
const SmoothBar := preload("res://scripts/ui/factorio/smooth_bar.gd")
const StallWatchdog := preload("res://scripts/debug/stall_watchdog.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const ModelPacksWindow := preload("res://scripts/menu/model_packs_window.gd")
const ModelPreview := preload("res://scripts/ui/factorio/model_preview.gd")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

## With nothing hovered and a building in the hand, its stats, as Factorio's panel under the minimap does.
## `--held-info=off`: nothing then, as before.
static var held_info := Switches.on("--held-info")
## The pack symbol (N8); --entity-info-pack=off leaves it out.
static var show_pack := Switches.on("--entity-info-pack")
## Q7: `--entity-tooltip=full` lists health and resistances on non-combat buildings too, as before.
static var full_tooltip := Switches.has("--entity-tooltip=full")
var _hover_revision := -1
var _custom_mode := false
var _head: PanelContainer
## `--pipe-fluid-temp=on`: show `(%d °C)` fluid temperatures on pure pipe/tank hover info (off by default).
static var pipe_fluid_temp := Switches.on("--pipe-fluid-temp", false)
const PACK_SIZE := 24
## How long the panel holds its entity while the mouse heads for it across the world (ms).
const HOLD_MSEC := 600

const WIDTH := 256  # the side menu's width: Factorio's panel sits flush under it
const PICTURE := 96
## Entities whose modules and beacons the mod is asked about (`hinfo`, G12).
const EFFECT_TYPES := ["beacon", "assembling-machine", "furnace", "mining-drill", "lab", "rocket-silo"]
## Entities whose contents the mod is asked about (`hinfo` `inv`, I2), besides those above, the
## electric ones and those burning fuel.
const CONTENT_TYPES := ["container", "logistic-container", "linked-container", "infinity-container", "cargo-wagon",
	"fluid-wagon", "artillery-wagon", "infinity-cargo-wagon", "artillery-turret", "ammo-turret", "car",
	"spider-vehicle", "roboport", "space-platform-hub", "cargo-landing-pad", "locomotive", "boiler", "reactor",
	"burner-generator"]
## The contents' headings by role, in Factorio's words.
const ROLE_NAMES := {"chest": "Contents", "trash": "Trash", "cargo": "Cargo", "trunk": "Trunk", "ammo": "Ammo",
	"input": "Input", "output": "Output", "robots": "Robots", "repair": "Repair packs", "fuel": "Fuel",
	"burnt": "Burnt result",
	"rq": "Pending deliveries", "pu": "Pending pickups", "ow": "On the way"}
## Slots a row in the contents' grids, and their size (the panel is 256 wide).
const CONTENT_COLUMNS := 6
const CONTENT_SLOT := 36
## Entities whose pipeline Factorio's entity info measures (L11: `hinfo` pl, ox).
const PIPE_TYPES := ["pipe", "pipe-to-ground", "storage-tank", "infinity-pipe"]
## Thermal/fluid power entities that show fluid boxes + temperature on hover (`hinfo.fseg` / `fl`).
const THERMAL_FLUID_TYPES := ["boiler", "generator", "reactor", "burner-generator", "fusion-reactor", "fusion-generator"]
## Rolling stock types whose `hinfo` may carry train-wide fluids (Q23: `/f3d-perf train_hover_all`).
const ROLLING_STOCK := ["locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon"]
const EFFECT_NAMES := [["sp", "Speed"], ["pr", "Productivity"], ["co", "Consumption"], ["po", "Pollution"], ["q", "Quality"]]
## The "Consumes electricity" heading and the Electricity bar, sampled from Factorio's panel.
const HEADING := Color(1.0, 211 / 255.0, 73 / 255.0)
const BAR := Color(40 / 255.0, 209 / 255.0, 36 / 255.0)
## fluids_power.gd's power states (`pw`) as Factorio's status line words them.
const POWER_STATUS := {0: ["No power", "red"], 1: ["Low power", "yellow"], 2: ["Not plugged in electric network", "red"]}
## The state line says what the entity's window says, in Factorio's words and lamp colour, from the `reason`
## (LuaEntity.status) in the bridge's answer, for everything the game gives a state (a gate has none: no line);
## and a heat pipe, reactor or heat exchanger shows its temperature. `--entity-status=old`: Working / Not working
## from the machine states alone, no temperature, as before.
static var status_words := not (Switches.has("--entity-status=old"))
## Asked about for their state besides those asked for their contents, effects or power, and any with a machine state.
const STATUS_TYPES := ["rail-signal", "rail-chain-signal", "gate", "heat-pipe", "heat-interface", "power-switch",
	"train-stop", "land-mine", "cargo-bay", "thruster", "solar-panel", "fluid-turret", "constant-combinator",
	"lightning-attractor"]
## "Normal" says nothing on any card (chests, wagons, locomotives, landing pads have it all the time) and "Working"
## nothing on these: left out (whether Factorio's card shows them is not known). Any other state is shown.
const QUIET_TYPES := ["pipe", "pipe-to-ground", "storage-tank", "infinity-pipe", "transport-belt", "underground-belt", "splitter",
	"lane-splitter", "loader", "loader-1x1", "linked-belt", "wall", "electric-pole", "electric-energy-interface"]
## What `st` says of these is a light's colour or a door's phase, not whether they work.
const SIGNAL_TYPES := ["rail-signal", "rail-chain-signal"]
## A machine that stops or starts while pointed at is asked about again at once, at most this often.
const STATE_AGAIN_MSEC := 250
var _asked_state: Object = null
var _asked_working := -2
var _asked_state_msec := -1000000
## The reason shown in the state line now ("": none, or not from the bridge).
var _state_reason := ""

var model
var player: Node = null
## Opens the Model packs window on (pack id, family): factorio_ui.gd open_model_packs.
var open_pack := Callable()

var _title: Label
var _icon: TextureRect
var _status: Label
var _dot: TextureRect
var _lines := VBoxContainer.new()
var _key := ""
## What _key was last made from, compared first (show_entity runs every frame the mouse is over
## something): the record, its extra's hash, health, working and power states, the `hinfo` answer
## (a new Dictionary per answer) and how much Factoriopedia knows. The key itself took three
## JSON.stringify calls and a copy of the answer every frame (client-cpu.md 8).
var _seen_rec: Object = null
var _nat: Object = null
## --hover-rate=off: the panel rebuilt for every new entity and change while running too, as before.
static var run_rate := Switches.on("--hover-rate")
const RUN_REBUILD_MSEC := 100
var _rebuilt_msec := -1000000
## Full rebuilds and held-back ones so far (for tests and probes).
var rebuilds := 0
var held_backs := 0
## lt-hover: a hovered machine's `hinfo` answer comes once a second (its electricity, contents and rates moved), and
## each made every line's nodes anew (6-7 ms headless for an assembler, 10-17 ms in the laptop's window run, nodes
## made, shaped, laid out and freed). Now a rebuild goes down the lines shown: a line made from the same text (its
## signature, LINE_SIG) is kept as it is, a contents grid or the electricity bar has its slots and value set in
## place, only a changed line is made anew (put in at its place, the old one freed). Same look, same order.
## `--hover-panel=old`: every line's nodes made anew, as before.
static var in_place := not (Switches.value("--hover-panel", "").to_lower() in ["old", "off"])
const LINE_SIG := &"hover_line"
## The rebuild's place in _lines: the lines before it are this rebuild's.
var _at := 0
## Lines made (new nodes) and lines kept as shown, so far (tests, probes).
var lines_made := 0
var lines_kept := 0
## How many shown lines a rebuild looks past for one it can keep (a line gone from the middle).
const LOOK_AHEAD := 24
var _seen_extra := 0
var _seen_health := -2.0
var _seen_working := -2
const FROZEN := 100  ## `working` of a frozen entity (ui_model.gd frozen), over any state the bridge sends
var _seen_power := -2
var _seen_fluids := 0
var _seen_info: Dictionary = {}
var _seen_stats := -1
var _seen_full := false
var _seen_fluid_temp := true
var _no_info := {}  # (never written: the answer for entities nothing is asked about)
## The craft's progress and the fuel left, drawn on between `hinfo` answers (I26), for this unit.
var _craft := SmoothBar.new(true, 2500)
var _fuel := SmoothBar.new(false, 2500)
var _bars_unit := 0
var _bars_at := -1
var _craft_bar: ProgressBar = null
var _fuel_bar: ProgressBar = null
var _frame_msec := 0
## The pack symbol: the button, the pack and family it opens, what they were worked out from, the
## pictures read (ModelPacksWindow.pack_picture's cache).
var _pack_button: Button
var pack_id := ""
var pack_family := ""
var _pack_seen := ""
var _pack_pictures := {}
var _pack_holder: Control
var _pack_image: TextureRect
var _pack_preview: ModelPreview = null
var _pack_preview_want := ""
var _pack_models := {}
var _pack_models_version := -1
## Holding the entity while the mouse goes to the panel: where the mouse was last frame, when it
## left the entity (-1 on it), whether it was heading for the panel.
var _last_mouse := Vector2.INF
var _left_msec := -1
var _heading := false
## QOL E4: a ghost is asked about too (`hinfo`), and a ghost's or a building's item request proxy's pending
## deliveries and pickups and what robots are bringing it are listed (_request_lines). `--ghost-tooltip=off`:
## "Needs" alone, as before.
static var ghost_requests := Switches.on("--ghost-tooltip")
## QOL E3: Factorio's scroll-tooltip-up/-down (Shift + wheel, player_input.gd): the panel is as tall as the
## room under it (max_height, factorio_ui.gd) and its lines scroll in it (scroll). `--tooltip-keys=off`: as
## tall as its lines, running off the screen, as before.
static var scrolls := Switches.on("--tooltip-keys")
## The least of the lines kept showing when the room is short, and a wheel step (px at 100%).
const SCROLL_LEAST := 60
const SCROLL_STEP := 40
## The most the panel may be tall (factorio_ui.gd: from under the minimap to the screen's foot); 0: no limit.
var max_height := 0.0:
	set(v):
		if v != max_height:
			max_height = v
			_fit_height()
## The lines' scroll (QOL E3): the lines' box in it, and the entity it was last scrolled back to the top for.
var _scroll: ScrollContainer = null
var _body: Control = null
var _scroll_for: Object = null
## walk-t10: the first hover's build cost 16-19 ms (4K walk), each later one a few: what a build does the first time
## (status dots, the fonts' glyphs, the packs' pictures read, the line styles, names and Factoriopedia text) is done
## while the panel is hidden after join, one step a frame (_prebuild_step), ending in a build of the lines for a
## common machine that nobody sees (no hover-info request; at most one read-only Factoriopedia page asked for, which
## it warms). `--hover-prebuild=off`: all of it at the first
## hover, as before.
static var prebuild := Switches.on("--hover-prebuild")
## The steps left ([kind, arg]), null before they are planned (the welcome's prototypes known), and whether all ran.
var _pre_plan = null
var _pre_done := false
## ModelPacks.version the packs' pictures were read for (read again for a new one).
var _pre_packs := -1
## The hidden build (_dry_build) is running: show_entity sends no hover-info request.
var _dry := false
## Steps run so far (tests, probes).
var prebuild_steps := 0
## The characters whose glyphs are drawn ahead in the title's and the lines' fonts.
const GLYPHS := "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 .,:;/%()+-×'\"!?<>=[]›"
## The machines tried in turn for the hidden build (the first the prototypes have), then any of EFFECT_TYPES.
const SAMPLES := ["assembling-machine-2", "assembling-machine-1", "electric-mining-drill", "stone-furnace"]


func _ready() -> void:
	theme_type_variation = "FTooltip"
	add_theme_stylebox_override("panel", Kit.style_with_margins("tooltip", 4, 4, 4, 6))
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	custom_minimum_size.x = Kit.px(WIDTH)
	visible = false
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", Kit.px(4))
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(box)
	# the picture: Factorio films the entity; the client shows its icon on the same dark strip
	var picture := Kit.panel("FDeepFrame")
	picture.custom_minimum_size.y = Kit.px(PICTURE)
	picture.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_child(picture)
	_icon = TextureRect.new()
	_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_icon.custom_minimum_size = Kit.pxv(64, 64)
	_icon.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_icon.texture_filter = Kit.ICON_FILTER
	picture.add_child(_icon)
	var head := Kit.panel("FTooltipTitle")
	_head = head
	box.add_child(head)
	var head_row := HBoxContainer.new()
	head_row.add_theme_constant_override("separation", Kit.px(4))
	head_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	head.add_child(head_row)
	_title = Kit.label("", "FTooltipTitleLabel")
	_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_title.custom_minimum_size.x = Kit.px(WIDTH - 28 - (PACK_SIZE + 4 if show_pack else 0))
	_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head_row.add_child(_title)
	_pack_button = Button.new()
	_pack_button.name = "PackSymbol"
	_pack_button.theme_type_variation = "FFrameAction"
	_pack_button.focus_mode = Control.FOCUS_NONE
	_pack_button.custom_minimum_size = Kit.pxv(PACK_SIZE, PACK_SIZE)
	_pack_button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_pack_button.mouse_filter = Control.MOUSE_FILTER_STOP
	_pack_button.visible = false
	_pack_button.pressed.connect(open_pack_window)
	head_row.add_child(_pack_button)
	_pack_holder = Control.new()
	_pack_holder.name = "Picture"
	_pack_holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_pack_holder.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_pack_holder.offset_left = Kit.px(3)
	_pack_holder.offset_top = Kit.px(3)
	_pack_holder.offset_right = -Kit.px(3)
	_pack_holder.offset_bottom = -Kit.px(3)
	_pack_button.add_child(_pack_holder)
	_pack_image = TextureRect.new()
	_pack_image.name = "image"
	_pack_image.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_pack_image.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_pack_image.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_pack_image.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_pack_image.visible = false
	_pack_holder.add_child(_pack_image)
	if show_pack:
		_ensure_pack_preview()
	var body := MarginContainer.new()
	for side in ["left", "right"]:
		body.add_theme_constant_override("margin_" + side, Kit.px(6))
	body.mouse_filter = Control.MOUSE_FILTER_IGNORE
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body = body
	_scroll = ScrollContainer.new()
	_scroll.name = "LinesScroll"
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_SHOW_NEVER
	_scroll.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_scroll.follow_focus = false
	box.add_child(_scroll)
	_scroll.add_child(body)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", Kit.px(2))
	column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	body.add_child(column)
	var status := HBoxContainer.new()
	status.add_theme_constant_override("separation", Kit.px(6))
	column.add_child(status)
	_dot = TextureRect.new()
	_dot.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_dot.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_dot.custom_minimum_size = Kit.pxv(14, 14)
	_dot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	status.add_child(_dot)
	_status = Kit.label("")
	status.add_child(_status)
	_lines.add_theme_constant_override("separation", Kit.px(2))
	_lines.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(_lines)


## The hovered entity (a world record) or null; `mouse` where the mouse is (INF: unknown, the
## mouse captured), for holding the entity while it goes to the pack symbol; `fast`: camera/mouse
## whipping past entities, skipping transient hover rebuilds and `hinfo` sends until it slows; `running`: the
## character moving (player_input.gd HOVER_RUN_SPEED), the panel rebuilt at most every RUN_REBUILD_MSEC.
func show_entity(r, mouse := Vector2.INF, fast := false, running := false) -> void:
	StallWatchdog.crumb = "in_panel: poll_icons"
	Kit.poll_icons()  # icons read on a worker since (Kit.icon_into)
	r = _held(r, mouse)
	if r == null and player != null and model != null and not (model.map_patch as Dictionary).is_empty():
		_show_patch(model.map_patch)
		return
	if r == null and not _dry:
		var held = _held_proto()
		if held != null:
			_show_held(held)
			return
	if r == null or player == null:
		visible = false
		_key = ""
		_seen_rec = null
		if prebuild and player != null and not _dry:
			StallWatchdog.crumb = "in_panel: prebuild"
			_prebuild_step()
		return
	if fast and not is_same(r, _seen_rec):
		return
	# While running, entities slide under a still cursor: a rebuild (2-6 ms, R&D run-spikes) at most every
	# RUN_REBUILD_MSEC, the panel showing the last one meanwhile.
	var held_back := running and run_rate and visible and _key != "" and Time.get_ticks_msec() - _rebuilt_msec < RUN_REBUILD_MSEC
	if held_back and not is_same(r, _seen_rec):
		held_backs += 1
		return
	var world = player.get("world")
	var proto = world.protos.entity(r.proto_id) if world != null else null
	if proto == null:
		visible = false
		return
	var health := _health_of(r)
	var working := int(world.working.get(r.unit, -1)) if r.unit > 0 else -1
	if proto.type == "train-stop":
		working = -1  # (its lights, signal_lights.gd: no work to speak of)
	if model != null and "frozen" in model and model.frozen.has(r.unit):
		working = FROZEN
	if status_words and model != null and not _dry and model.has_method("invalidate_hover_info"):
		if not is_same(r, _asked_state):
			_asked_state = r
			_asked_working = working
		elif working != _asked_working and Time.get_ticks_msec() - _asked_state_msec >= STATE_AGAIN_MSEC * _again_factor():
			_asked_working = working
			_asked_state_msec = Time.get_ticks_msec()
			model.invalidate_hover_info(r.unit)  # its answer is about the state before
	var icon: Array = WorldMirror.alt_icon(r)
	var inner_name: String = proto.name
	var inner_type: String = proto.type
	if proto.type == "entity-ghost" and r.extra.has("gh"):
		var gp = world.protos.entity(int(r.extra["gh"]))
		if gp != null:
			inner_name = gp.name
			inner_type = gp.type
	if inner_type == "constant-combinator":
		icon = []  # (the signals it sends, no filter)
	var extra_hash: int = r.extra.hash()
	var stats: Dictionary = model.pedia_data("entity", inner_name) if model != null else {}
	var electric: bool = str(stats.get("etype", "")) == "electric" and proto.type != "entity-ghost"
	var effects: Dictionary = _no_info
	var burner: bool = str(stats.get("etype", "")) == "burner" and proto.type != "entity-ghost"
	var provider = AddonUi.hover_provider
	var ask_provider: bool = is_instance_valid(provider) and not full_tooltip and provider.handles_entity(proto.type, _no_info)
	if model != null and r.unit > 0 and (proto.type in EFFECT_TYPES or electric or burner or proto.type in CONTENT_TYPES
			or proto.type in PIPE_TYPES or proto.type in THERMAL_FLUID_TYPES or inner_type in ["roboport", "logistic-container"]
			or (ghost_requests and proto.type == "entity-ghost") or ask_provider
			or (status_words and (working >= 0 or proto.type in STATUS_TYPES))):
		if not fast and not _dry:
			if model.has_method("ask_hover_info_ex"):
				model.ask_hover_info_ex(r.unit, r.proto_id, r.fixed, running, extra_hash)
			else:
				model.ask_hover_info(r.unit, r.proto_id, r.fixed)
		if int(model.hover_info.get("u", 0)) == r.unit and not _dry:
			effects = model.hover_info
	elif model != null and proto.type == "resource":
		# A resource has no unit number: asked for by a key of its place, so another tile's answer isn't taken.
		var place := resource_key(r.fixed)
		if not fast and not _dry:
			if model.has_method("ask_hover_info_ex"):
				model.ask_hover_info_ex(place, r.proto_id, r.fixed, running, extra_hash)
			else:
				model.ask_hover_info(place, r.proto_id, r.fixed)
		if int(model.hover_info.get("u", 0)) == place:
			effects = model.hover_info
	if _hover_revision != AddonUi.hover_revision:
		_hover_revision = AddonUi.hover_revision
		_key = ""
	var detail: bool = is_instance_valid(provider) and not full_tooltip and provider.handles_entity(proto.type, effects)
	if not detail:
		StallWatchdog.crumb = "in_panel: update_pack"
		_update_pack(r, world, proto, inner_name)
	_report_bars(r.unit, effects, 0 if working == FROZEN else working)
	var power := _power_state(r)
	var want_fluids: bool = proto.type in ROLLING_STOCK or proto.type in PIPE_TYPES or proto.type in THERMAL_FLUID_TYPES or effects.has("fseg")
	var fboxes: Array = _fluid_boxes(r, effects) if want_fluids else []
	var fluids_hash: int = fboxes.hash()
	var show_fluid_temp: bool = pipe_fluid_temp or not (proto.type in PIPE_TYPES)
	if detail == _custom_mode and _key != "" and is_same(r, _seen_rec) and extra_hash == _seen_extra and health == _seen_health and working == _seen_working \
			and power == _seen_power and fluids_hash == _seen_fluids and is_same(effects, _seen_info) and stats.size() == _seen_stats \
			and full_tooltip == _seen_full and show_fluid_temp == _seen_fluid_temp:
		visible = true
		_draw_bars()
		return
	if held_back:
		held_backs += 1
		_draw_bars()
		return
	_seen_rec = r
	_seen_extra = extra_hash
	_seen_health = health
	_seen_working = working
	_seen_power = power
	_seen_fluids = fluids_hash
	_seen_info = effects
	_seen_stats = stats.size()
	_seen_full = full_tooltip
	_seen_fluid_temp = show_fluid_temp
	var key: String
	if in_place and _ensure_nat():
		key = str(_nat.call("hover_dirty_key", r.key, r.extra, health, working, icon, stats.size(), effects, power, fluids_hash, full_tooltip))
	else:
		# Not the bars' values: they move in place every frame (_draw_bars).
		var shown := effects.duplicate()
		for k in ["pr", "ps", "bn", "at"]:
			shown.erase(k)
		key = "%s|%s|%s|%s|%s|%d|%s|%d|%d|%s|%s|%s" % [str(r.key), JSON.stringify(r.extra), health, working, JSON.stringify(icon), stats.size(),
			JSON.stringify(shown), power, fluids_hash, effects.has("pr"), effects.has("bn"), full_tooltip]
	key += "|T1" if show_fluid_temp else "|T0"
	if detail:
		key += "|custom"
	visible = true
	if key == _key:
		_draw_bars()
		return
	StallWatchdog.crumb = "in_panel: rebuild"
	_key = key
	_rebuilt_msec = Time.get_ticks_msec()
	rebuilds += 1
	if not is_same(r, _scroll_for):
		_scroll_for = r
		_scroll.scroll_vertical = 0
	_craft_bar = null
	_fuel_bar = null
	_begin_lines()
	var shown_name: String = proto.name
	var ghost_inner = world.protos.entity(int(r.extra["gh"])) if proto.type == "entity-ghost" and r.extra.has("gh") else null
	if ghost_inner != null:
		shown_name = ghost_inner.name
	var owners: String = preload("res://scripts/ui/factorio/mod_owners.gd").text("entity", shown_name)
	_custom_header(detail)
	_title.text = Kit.entity_name(shown_name)
	_state_reason = ""
	if detail:
		provider.draw_entity(self, stats, effects, owners, power, 0 if working == FROZEN else working, health)
		_marks(r, world)
		_request_lines(effects)
		_finish_panel()
		return
	if owners != "":  # QOL E5: "Base mod › Space Age", first under the title as Factorio's
		_line(owners, preload("res://scripts/ui/factorio/mod_owners.gd").COLOR)
	if proto.type == "entity-ghost" and r.extra.has("gh"):
		_line("Ghost: robots will build it", Kit.DISABLED_TEXT)
		var item := _item_for(world, shown_name)
		if item != "":
			var have: int = model.count_of(item) if model != null else 0
			_line("Needs: %s (you have %d)" % [Kit.pretty(item), have], Kit.GREEN_TEXT if have > 0 else Kit.RED_TEXT, item)
		_request_lines(effects)
	Kit.icon_into(_icon, shown_name)
	if r.extra.has("q"):
		_line("Quality: %s" % str(r.extra["q"]).capitalize(), Kit.YELLOW_TEXT)
	# Factorio's status: a coloured dot and the word; short of power says so, as Factorio's does
	var state := _state_line(proto.type, effects, 0 if working == FROZEN else working, power)
	_status.get_parent().visible = not state.is_empty()
	if not state.is_empty():
		_status.text = state[0]
		_dot.texture = GuiAssets.status_dot(state[1]) if state[1] != "" else null
	if icon.size() >= 2:
		_line(("Recipe: " if icon[0] == "recipe" else "Filter: ") + (Kit.recipe_name(str(icon[1])) if icon[0] == "recipe" else Kit.pretty(str(icon[1]))))
	if effects.get("io") is Dictionary:
		_rates(effects["io"])
	if proto.type == "resource":
		_resource_lines(r, stats, effects)
	elif r.extra.has("a"):
		_line("Remaining: %s" % Kit.count_text(int(r.extra["a"])))
	if effects.get("pl") is Array and (effects["pl"] as Array).size() >= 2:
		var pl: Array = effects["pl"]
		_line("Pipeline extent: %d/%d" % [int(pl[0]), int(pl[1])], Kit.RED_TEXT if effects.has("ox") else Kit.WHITE)
	if r.extra.has("n") and _keep("S|" + str(r.extra["n"])) == null:
		var station := RichText.label("Station: " + str(r.extra["n"]), Kit.WHITE)
		station.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_add(station, "S|" + str(r.extra["n"]))
	_marks(r, world)
	if status_words and effects.get("temp") is Array and not (effects["temp"] as Array).is_empty():
		_line(ProductionPanels.temperature_text(int(effects["tc"]) / 100.0 if effects.has("tc") else float(effects["temp"][0])))
	_effect_lines(effects, proto.type == "beacon")
	_bar_lines(effects)
	var health_shown := false
	for line in Info.entity_lines(stats, not full_tooltip, false):
		if str(line[0]).begins_with("Size"):
			continue
		if electric and (str(line[0]).begins_with("Energy consumption") or str(line[0]).begins_with("Drain")):
			continue  # under "Consumes electricity" below, as Factorio has them
		if str(line[0]).begins_with("Health") and health >= 0.0 and stats.has("hp"):
			# the current health over the most, as Factorio's panel has it
			_line("Health: %d/%d" % [roundi(health * float(stats["hp"])), roundi(float(stats["hp"]))])
			health_shown = true
			continue
		_line(str(line[0]), line[2] if line.size() > 2 else Kit.WHITE)
	if not health_shown and health >= 0.0 and health < 1.0:
		if stats.has("hp"):
			_line("Health: %d/%d" % [roundi(health * float(stats["hp"])), roundi(float(stats["hp"]))])
		else:
			_line("Health: %d%%" % roundi(health * 100.0))
	if electric:
		_electricity(stats, effects.get("el", {}))
	if proto.type == "fluid-wagon" or proto.type in PIPE_TYPES or not fboxes.is_empty():
		_fluid_lines(fboxes, proto.type == "fluid-wagon" or proto.type in PIPE_TYPES, show_fluid_temp)
	if effects.get("ln") is Dictionary:
		_logistic_lines(effects["ln"] as Dictionary, icon)
	_contents(effects.get("inv", []))
	if proto.type != "entity-ghost":
		_request_lines(effects)
	_finish_panel()


## The state line: [text, the dot's colour], [] for none. `info` is the bridge's answer for it, empty until it comes.
func _state_line(type: String, info: Dictionary, working: int, power: int) -> Array:
	if info.has("ox"):
		return [MachineScreen.status_text("pipeline_overextended"), "red"]
	if status_words:
		var reason := str(info.get("reason", ""))
		if reason != "":
			if reason == "normal" or (reason == "working" and type in QUIET_TYPES):
				return []
			_state_reason = reason
			return [MachineScreen.status_text(reason), MachineScreen.status_color(reason)]
		if info.has("maxhp"):
			return []  # the bridge looked: the game has no state for it (a gate)
		if info.is_empty():
			if type == "gate":
				return []
			if power >= 0:  # the game calls a consumer away from every pole "No power" too
				return [MachineScreen.status_text("low_power" if power == 1 else "no_power"), "yellow" if power == 1 else "red"]
			if working == 1 and not (type in SIGNAL_TYPES):
				return [MachineScreen.status_text("working"), "green"]
			return ["", ""] if working >= 0 else []  # the line's room, until the answer says why
	if power >= 0:
		return POWER_STATUS[power]
	if working >= 0:
		return ["Working", "green"] if working == 1 else ["Not working", "yellow"]
	return []


func _marks(r, world) -> void:
	if r.extra.has("d") and _state_reason != "marked_for_deconstruction":
		_line("Marked for deconstruction", Kit.RED_TEXT)
	if r.extra.has("up"):
		var target = world.protos.entity(int(r.extra["up"]))
		var upq := str(r.extra.get("upq", ""))
		var tname: String = Kit.entity_name(target.name) if target != null else "?"
		if upq != "" and upq != "normal":
			_line("To be upgraded to %s (%s)" % [tname, upq.capitalize()], Kit.GREEN_TEXT)
		else:
			_line("To be upgraded to %s" % tname, Kit.GREEN_TEXT)


func _custom_header(detail: bool) -> void:
	if detail == _custom_mode:
		return
	_custom_mode = detail
	_icon.get_parent().visible = not detail
	if detail:
		_status.get_parent().visible = false
		_pack_button.visible = false
		_hide_pack_visuals()
		_pack_seen = ""
		pack_id = ""
	else:
		_body.add_theme_constant_override("margin_right", Kit.px(6))
		_lines.add_theme_constant_override("separation", Kit.px(2))
		_head.remove_theme_stylebox_override("panel")
		_head.custom_minimum_size.y = 0


func _finish_panel() -> void:
	_end_lines()
	_draw_bars()
	StallWatchdog.crumb = "in_panel: fit_height"
	_fit_height()
	reset_size()


func _ensure_nat() -> bool:
	if _nat == null:
		if NativeLibrary.ensure() and ClassDB.class_exists(&"MapLayersNative"):
			_nat = ClassDB.instantiate(&"MapLayersNative")
	return _nat != null


## The lines' scroll as tall as all of them, or (scrolls, a max_height) as tall as the room leaves, at least
## SCROLL_LEAST.
func _fit_height() -> void:
	if _scroll == null:
		return
	var want := _body.get_combined_minimum_size().y
	var tall := want
	if scrolls and max_height > 0.0:
		var others := get_combined_minimum_size().y - _scroll.get_combined_minimum_size().y
		tall = clampf(max_height - others, minf(want, Kit.px(SCROLL_LEAST)), want)
	if not is_equal_approx(_scroll.custom_minimum_size.y, tall):
		_scroll.custom_minimum_size.y = tall
		reset_size()


## True when the lines don't all fit (Shift + wheel scrolls them).
func overflows() -> bool:
	return scrolls and _scroll != null and visible and _body.get_combined_minimum_size().y > _scroll.custom_minimum_size.y + 0.5


## Factorio's scroll-tooltip-up/-down: `steps` wheel steps down (negative: up). False when the lines all fit
## (the wheel then zooms, as before).
func scroll(steps: int) -> bool:
	if not overflows():
		return false
	var last := int(_body.get_combined_minimum_size().y - _scroll.custom_minimum_size.y)
	_scroll.scroll_vertical = clampi(_scroll.scroll_vertical + steps * Kit.px(SCROLL_STEP), 0, last)
	return true


## Whether the hidden first build has steps left (`--hover-prebuild`).
func prebuilding() -> bool:
	return prebuild and not _pre_done


## One step of the hidden first build (show_entity, a frame with nothing hovered): planned once the welcome's
## prototypes are known; the packs' pictures read again when the packs change (ModelPacks.version).
func _prebuild_step() -> void:
	if _pre_done:
		if _pre_packs == ModelPacks.version:
			return
		_pre_done = false
		_pre_plan = _pack_steps()
	var world = player.get("world")
	if world == null or world.protos == null or (world.protos.entities as Dictionary).is_empty():
		return  # before the welcome
	if _pre_plan == null:
		_pre_plan = [["dots", null], ["glyphs", _title], ["glyphs", _status]]
		_pre_plan.append_array(_pack_steps())
		_pre_plan.append(["dry", null])
	var plan: Array = _pre_plan
	if plan.is_empty():
		_pre_done = true
		return
	var step: Array = plan[0]
	if str(step[0]) == "dry" and not ModelPacks.is_ready():
		return  # the packs still being read: the build would find no pack for its machine
	plan.pop_front()
	prebuild_steps += 1
	match str(step[0]):
		"dots":
			for c: String in GuiAssets.STATUS_DOTS:
				GuiAssets.status_dot(c)
		"glyphs":
			_warm_glyphs(step[1] as Control)
		"pack":
			_warm_pack(step[1] as Dictionary)
		"dry":
			_dry_build(world)
	if plan.is_empty():
		_pre_done = true


## A step for each pack that may draw an entity (the Factorio pack's cards too), for its picture.
func _pack_steps() -> Array:
	_pre_packs = ModelPacks.version
	var out: Array = []
	if not show_pack:
		return out
	var list: Array = ModelPacks.active().duplicate()
	if ModelPacks.factorio_usable():
		var f := ModelPacks.pack(ModelPacks.FACTORIO_ID)
		if not f.is_empty() and not list.any(func(p) -> bool: return str(p.get("id", "")) == ModelPacks.FACTORIO_ID):
			list.append(f)
	for p in list:
		if p is Dictionary and (p as Dictionary).has("root") and (p as Dictionary).has("info"):
			out.append(["pack", p])
	return out


## The glyphs of GLYPHS in `label`'s font at its size made now (a glyph is drawn into the font's cache the first
## time it is measured or drawn).
func _warm_glyphs(label: Control) -> void:
	if label == null:
		return
	var font := label.get_theme_font("font")
	var font_size := label.get_theme_font_size("font_size")
	if font == null:
		return
	for i in GLYPHS.length():
		font.get_char_size(GLYPHS.unicode_at(i), font_size)


## A pack's picture read into the panel's cache as _update_pack would read it (or its model's name when it has none).
func _warm_pack(p: Dictionary) -> void:
	if _pack_models_version != ModelPacks.version:
		_pack_models.clear()
		_pack_models_version = ModelPacks.version
	if ModelPacksWindow.pack_texture(p, _pack_pictures) == null and not ModelPacks.refused(p) and p.get("models") is Dictionary:
		ModelPacksWindow.pack_icon_model(p, _pack_models)


## The lines built once, hidden, for a common machine (SAMPLES), asking the mod nothing; the panel then as before
## (hidden, nothing shown, no rebuild counted), the pack symbol worked out for that machine kept.
func _dry_build(world) -> void:
	var proto = null
	for n: String in SAMPLES:
		if world.protos.entities_by_name.has(n):
			proto = world.protos.entities_by_name[n]
			break
	if proto == null:
		for id in world.protos.entities:
			if str(world.protos.entities[id].type) in EFFECT_TYPES:
				proto = world.protos.entities[id]
				break
	if proto == null:
		return
	var r := WorldMirror.Rec.new()
	r.key = "prebuild:%s" % proto.name
	r.proto_id = int(proto.id)
	r.extra = {}
	var was := rebuilds
	_dry = true
	show_entity(r)
	_dry = false
	visible = false
	_key = ""
	_seen_rec = null
	_scroll_for = null
	_rebuilt_msec = -1000000
	_bars_unit = 0
	_last_mouse = Vector2.INF
	_left_msec = -1
	rebuilds = was


func _ensure_pack_preview() -> ModelPreview:
	if _pack_preview == null:
		_pack_preview = ModelPreview.new()
		_pack_preview.name = "picture"
		_pack_preview.turning = false
		_pack_preview.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_pack_preview.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		_pack_preview.visible = false
		_pack_preview.viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
		_pack_preview.set_process(false)
		_pack_holder.add_child(_pack_preview)
	return _pack_preview


func _hide_pack_visuals() -> void:
	_pack_preview_want = ""
	if _pack_image != null:
		_pack_image.visible = false
	if _pack_preview != null:
		_pack_preview.visible = false
		_pack_preview.viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
		_pack_preview.set_process(false)


func _apply_pack_preview(want: String) -> void:
	if _pack_preview == null or _pack_preview_want != want or not _pack_preview.visible:
		return
	_pack_preview.show_model(want)


## The pack symbol for this entity (N8): the pack that draws it (its ghost's entity for a ghost), worked
## out again when the record, its extra or the packs (their order, switches, choices) change.
func _update_pack(r, world, proto, inner_name: String) -> void:
	# The key is a unit number or, for what has none (resources, trees, rocks, some ghosts), a "proto:x:y"
	# String (world.gd Rec): "%s" for it, as "%d" stopped this function every frame for those.
	var seen := "%s|%d|%d|%d|%s|%d" % [str(r.key), r.proto_id, r.dir, r.extra.hash(), inner_name, ModelPacks.version]
	if seen == _pack_seen:
		return
	_pack_seen = seen
	var version_changed := _pack_models_version != ModelPacks.version
	if version_changed:
		_pack_models.clear()
		_pack_models_version = ModelPacks.version
	var p: Dictionary = {}
	if show_pack:
		var inner_type: String = proto.type
		if inner_name != proto.name and world.protos.entity(int(r.extra.get("gh", 0))) != null:
			inner_type = world.protos.entity(int(r.extra["gh"])).type
		p = ModelLibrary.drawing_pack(inner_name, inner_type, r.extra, r.dir)
	var id := str(p.get("id", ""))
	pack_family = ModelPacks.family(inner_name) if id != "" else ""
	_pack_button.visible = id != ""
	if id == pack_id and not version_changed:
		return
	pack_id = id
	if id == "":
		_hide_pack_visuals()
		_pack_button.tooltip_text = ""
		return
	var texture := ModelPacksWindow.pack_texture(p, _pack_pictures)
	if texture != null:
		_hide_pack_visuals()
		_pack_image.texture = texture
		_pack_image.visible = true
	else:
		_pack_image.visible = false
		var preview := _ensure_pack_preview()
		preview.visible = true
		var want := ModelPacksWindow.pack_icon_model(p, _pack_models)
		_pack_preview_want = want
		if want == "":
			preview.show_model("")
		elif preview.model != want:
			_apply_pack_preview.call_deferred(want)
		elif not preview.settled() or preview._still_renders > 0 or preview._rendered_size != preview.viewport.size:
			preview._wake_render(1 if preview.settled() and preview._rendered_size == preview.viewport.size else 2)
	var lines := PackedStringArray(["Model: %s" % str(p["title"])])
	var credit := ModelPacksWindow.credit_line(p)
	if credit != "":
		lines.append(credit)
	lines.append("Click to open it in Model packs")
	_pack_button.tooltip_text = "\n".join(lines)


## The pack symbol's click: the Model packs window on its pack, the entity's family shown.
func open_pack_window() -> void:
	if pack_id != "" and open_pack.is_valid():
		open_pack.call(pack_id, pack_family)


## The record to show: `r`, or the one shown while the mouse is on the panel or heading straight for
## it from the entity (HOLD_MSEC at most), so the pack symbol can be reached and clicked.
func _held(r, mouse: Vector2):
	if not show_pack or not mouse.is_finite() or _seen_rec == null or not visible or _pack_button == null or not _pack_button.visible \
			or is_same(r, _seen_rec):
		_left_msec = -1
		_heading = false
		_last_mouse = mouse
		return r
	var now := Time.get_ticks_msec()
	var rect := get_global_rect()
	var hold := false
	if rect.grow(Kit.px(6)).has_point(mouse):
		hold = true
		_heading = true
		_left_msec = now  # on the panel it holds; off it again, the time runs from there
	else:
		if _left_msec < 0:
			_left_msec = now
		var step := mouse - _last_mouse if _last_mouse.is_finite() else Vector2.ZERO
		if step.length() >= 0.5:
			_heading = heads_for(rect, _last_mouse, step)
		hold = _heading and now - _left_msec <= HOLD_MSEC
	_last_mouse = mouse
	# The held building as the world has it now: gone (mined, destroyed) lets go; its chunk sent again
	# gives a new record (perhaps another pack), shown in the old one's place.
	var now_rec = _current(_seen_rec) if hold else null
	if now_rec == null:
		_left_msec = -1
		_heading = false
		return r
	return now_rec


## A record as the world holds it now, by its key (a new record when its chunk came again), or null
## when the world no longer has it. Synthetic mover records stay valid while the mover exists.
func _current(rec):
	if str(rec.key).begins_with("mover:"):
		var movers = player.get("movers") if player != null else null
		if movers != null and movers.has_method("position_of") and movers.position_of(rec.unit) != null:
			return rec
		return null
	var world = player.get("world") if player != null else null
	if world == null:
		return rec
	var entities = world.get("entities")
	if not (entities is Dictionary):
		return rec
	return (entities as Dictionary).get(rec.key)


## Whether a mouse at `from` moving by `step` heads for `rect`: the point as far along its way as
## the rect's middle is from it lies within the rect, widened by half its height.
static func heads_for(rect: Rect2, from: Vector2, step: Vector2) -> bool:
	if step.length() <= 0.0:
		return false
	var middle := rect.get_center()
	var ahead := from + step.normalized() * from.distance_to(middle)
	return step.dot(middle - from) > 0.0 and rect.grow(rect.size.y * 0.5).has_point(ahead)


## A resource has no unit number: `hinfo` asks for it by this key of its place (negative, so no unit has it).
static func resource_key(fixed: Vector2i) -> int:
	return -1 - (absi(fixed.x * 73856093 ^ fixed.y * 19349663) % 1000000000)


## Factorio's lines for a resource (L6): its amount now (`hinfo` ra, else the record's), an infinite one's yield
## (the amount over its normal amount: crude oil's 100% at 300,000), the fluid mining it needs ("Requires") and
## the drills that mine it ("Mined by"), from its Factoriopedia page.
func _resource_lines(r, stats: Dictionary, info: Dictionary) -> void:
	var amount := int(info.get("ra", r.extra.get("a", -1)))
	if amount >= 0:
		if stats.has("rinf") and float(stats.get("rnormal", 0.0)) > 0.0:
			_line("Yield: %d%%" % roundi(amount * 100.0 / float(stats["rnormal"])))
		else:
			_line("Amount: %s" % thousands(amount))
	if str(stats.get("fluid_req", "")) != "":
		_line("Requires: %s" % Kit.pretty(str(stats["fluid_req"])), Kit.WHITE, str(stats["fluid_req"]))
	var by: Array = stats.get("mined_by") if stats.get("mined_by") is Array else []
	if by.is_empty() or _keep("M|" + str(by)) != null:
		return
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", Kit.px(4))
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var head := Kit.label(LocaleNames.words("description.mined-by", "Mined by") + ":")
	head.add_theme_font_override("font", Kit.font("bold"))
	row.add_child(head)
	for drill in by:
		var t := TextureRect.new()
		Kit.icon_into(t, str(drill))
		t.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		t.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		t.custom_minimum_size = Kit.pxv(20, 20)
		t.texture_filter = Kit.ICON_FILTER
		t.tooltip_text = Kit.entity_name(str(drill))
		row.add_child(t)
	_add(row, "M|" + str(by))


## A whole number with Factorio's thousands commas: 1,234,567.
static func thousands(n: int) -> String:
	var digits := str(absi(n))
	var out := ""
	while digits.length() > 3:
		out = "," + digits.substr(digits.length() - 3) + out
		digits = digits.substr(0, digits.length() - 3)
	return ("-" if n < 0 else "") + digits + out


## The map view's resource patch under the mouse (L6): its picture and name, then the amounts summed (an
## infinite resource's yields: Factorio's "Crude oil combined yield 345%").
## The prototype the held item builds, or null (nothing held, not a building, the panel switched off).
func _held_proto():
	if not held_info or player == null or model == null or not bool(get_meta("enabled", true)):
		return null
	var item = player.get("cursor_item")
	var world = player.get("world")
	if not (item is String) or str(item) == "" or world == null:
		return null
	return world.protos.placed_entity(str(item))


## The held building's name, quality, owners and Factoriopedia stats (no health or state: it isn't in the world).
func _show_held(proto) -> void:
	var stats: Dictionary = model.pedia_data("entity", proto.name)
	var held_q = player.get("cursor_quality")
	var quality := str(held_q) if held_q is String and str(held_q) != "normal" else ""
	var key := "held|%s|%d|%s|%s" % [proto.name, stats.size(), full_tooltip, quality]
	visible = true
	_seen_rec = null
	if key == _key:
		return
	_key = key
	_craft_bar = null
	_fuel_bar = null
	_state_reason = ""
	_scroll_for = null
	_scroll.scroll_vertical = 0
	_begin_lines()
	_custom_header(false)
	_title.text = Kit.entity_name(proto.name)
	Kit.icon_into(_icon, proto.name)
	_status.get_parent().visible = false
	_pack_button.visible = false
	_hide_pack_visuals()
	_pack_seen = ""
	pack_id = ""
	var owners: String = preload("res://scripts/ui/factorio/mod_owners.gd").text("entity", proto.name)
	if owners != "":
		_line(owners, preload("res://scripts/ui/factorio/mod_owners.gd").COLOR)
	if quality != "" and _keep("Q|" + quality) == null:
		_add(_quality_row(quality), "Q|" + quality)
	var electric: bool = str(stats.get("etype", "")) == "electric"
	for line in Info.entity_lines(stats, not full_tooltip, false):
		var text := str(line[0])
		if text.begins_with("Size") or (electric and (text.begins_with("Energy consumption") or text.begins_with("Drain"))):
			continue
		_line(text, line[2] if line.size() > 2 else Kit.WHITE)
	if electric:
		_electricity(stats, {})
	_finish_panel()


## Factorio's quality marker (the quality's diamonds) before its name.
func _quality_row(quality: String) -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", Kit.px(4))
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var mark := TextureRect.new()
	mark.name = "QualityMark"
	mark.texture = Slot.quality_icon(quality)
	mark.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	mark.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	mark.custom_minimum_size = Kit.pxv(16, 16)
	row.add_child(mark)
	row.add_child(Kit.label("Quality: %s" % quality.capitalize()))
	return row


func _show_patch(patch: Dictionary) -> void:
	var name := str(patch.get("n", ""))
	var key := "patch|%s|%s|%s|%s" % [name, patch.get("a", 0), patch.get("y", -1), patch.get("q", 0)]
	visible = true
	_seen_rec = null
	if key == _key:
		return
	_key = key
	_craft_bar = null
	_fuel_bar = null
	for c in _lines.get_children():
		_lines.remove_child(c)
		c.queue_free()
	_at = 0
	_custom_header(false)
	_title.text = Kit.entity_name(name)
	Kit.icon_into(_icon, name)
	_status.get_parent().visible = false
	_pack_button.visible = false
	_hide_pack_visuals()
	_pack_seen = ""
	pack_id = ""
	if patch.has("y"):
		_line("%s combined yield %d%%" % [Kit.entity_name(name), int(patch["y"])])
	else:
		_line("Amount: %s%s" % ["at least " if patch.has("more") else "", thousands(int(patch.get("a", 0)))])
	_fit_height()
	reset_size()


## A `hinfo` answer's progress and fuel, once per answer, to the bars that run on between them.
func _report_bars(unit: int, info: Dictionary, working: int) -> void:
	if unit != _bars_unit:
		_bars_unit = unit
		_bars_at = -1
		_craft = SmoothBar.new(true, 2500)
		_fuel = SmoothBar.new(false, 2500)
	var at := int(info.get("at", -1))
	if at < 0 or at == _bars_at:
		return
	_bars_at = at
	# -1: the mod hasn't said; it runs until told otherwise. One with its output full stands.
	var running := working != 0 and str(info.get("st", "")) != "full"
	if info.has("pr"):
		_craft.report(int(info["pr"]) / 1000.0, int(info["ps"]) / 1000.0 if info.has("ps") else -1.0, running)
	if info.has("bn"):
		_fuel.report(int(info["bn"]) / 1000.0, -1.0, running)


## The bars moved on to now (show_entity runs every frame).
func _draw_bars() -> void:
	var now := Time.get_ticks_msec()
	var delta := clampf((now - _frame_msec) / 1000.0, 0.0, 0.25)
	_frame_msec = now
	var v := _craft.advance(delta)
	if is_instance_valid(_craft_bar) and v >= 0.0:
		ProductionPanels.set_percent(_craft_bar, v)
	var f := _fuel.advance(delta)
	if is_instance_valid(_fuel_bar) and f >= 0.0:
		_fuel_bar.value = f * 1000.0


## The craft's progress (green, with its %) and the fuel left in the burning item (red), as the
## machine's screen draws them.
func _bar_lines(info: Dictionary) -> void:
	if info.has("pr"):
		var kept := _keep("B|Progress")
		if kept != null:
			_craft_bar = kept.find_child("Progress", false, false) as ProgressBar  # its value moves every frame (_draw_bars)
		else:
			_craft_bar = ProductionPanels.text_bar(ProductionPanels.PRODUCTION_GREEN, int(info["pr"]) / 1000.0, "0%", 20)
			_craft_bar.name = "Progress"
			_add(_labelled("Progress:", _craft_bar), "B|Progress")
	if info.has("bn"):
		var kept := _keep("B|Fuel")
		if kept != null:
			_fuel_bar = kept.find_child("Fuel", false, false) as ProgressBar
		else:
			_fuel_bar = ProductionPanels.thin_bar(ProductionPanels.BURNING_RED, int(info["bn"]) / 1000.0)
			_fuel_bar.name = "Fuel"
			_add(_labelled("Fuel left:", _fuel_bar), "B|Fuel")


func _labelled(text: String, bar: Control) -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", Kit.px(6))
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var label := Kit.label(text)
	label.add_theme_font_override("font", Kit.font("bold"))
	row.add_child(label)
	bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(bar)
	return row


## A crafting machine's ingredients and products a second (J15, `hinfo` io: running flat out at its
## crafting speed with its modules and beacons, products with its productivity), under Factorio's
## headings: each the item's icon, its name and the rate on the right.
func _rates(io: Dictionary) -> void:
	for part in [["i", "Ingredients"], ["o", "Products"]]:
		var rows: Array = io.get(part[0]) if io.get(part[0]) is Array else []
		if rows.is_empty():
			continue
		_bold("%s:" % part[1])
		for rec in rows:
			if not (rec is Array and rec.size() >= 3):
				continue
			# A product that comes with a chance says it, as the recipe does: "0.7% × Uranium-235".
			var chance := Info.amount_text(1.0, [rec[3], 1, 1]) if rec.size() > 3 else ""
			var sig := "R|" + chance + str(rec[1])
			var kept := _keep(sig)
			if kept != null:  # the rate set in place
				var rate := kept.get_child(2) as Label
				if rate.text != rate_text(int(rec[2])):
					rate.text = rate_text(int(rec[2]))
				continue
			var row := HBoxContainer.new()
			row.add_theme_constant_override("separation", Kit.px(4))
			row.mouse_filter = Control.MOUSE_FILTER_IGNORE
			var t := TextureRect.new()
			Kit.icon_into(t, str(rec[1]))
			t.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			t.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			t.custom_minimum_size = Kit.pxv(20, 20)
			t.texture_filter = Kit.ICON_FILTER
			row.add_child(t)
			var label := Kit.label(chance + Kit.pretty(str(rec[1])))
			label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			label.clip_text = true
			row.add_child(label)
			row.add_child(Kit.label(rate_text(int(rec[2]))))
			_add(row, sig)


## A rate in thousandths a second as Factorio's tooltips write it: 2/s, 1.5/s, 0.75/s (two decimals
## at most; a rate too small for them isn't shown as 0).
static func rate_text(thousandths: int) -> String:
	if thousandths % 1000 == 0:
		return "%d/s" % (thousandths / 1000)
	if thousandths > 0 and thousandths < 10:
		return "<0.01/s"
	var text := "%.2f" % (thousandths / 1000.0)
	return text.rstrip("0").rstrip(".") + "/s"


## Logistic network summary, roboport robot/charging counts, storage filter, and active
## requester/buffer requests (`hinfo.ln`).
func _logistic_lines(ln: Dictionary, icon: Array) -> void:
	var nid := int(ln.get("id", 0))
	if nid == 0:
		if _state_reason != "out_of_logistic_network":
			_line(LocaleNames.words("gui.not-in-logistic-network", "Not in logistic network"), Kit.RED_TEXT)
	else:
		var nname := str(ln.get("name", ""))
		var label_name := RichText.plain(nname) if nname != "" else "#%d" % nid
		_line("Logistic network: %s" % label_name)
	if ln.get("log") is Array and (ln["log"] as Array).size() >= 2:
		var log_r: Array = ln["log"]
		_line("Logistic robots: %d / %d" % [int(log_r[0]), int(log_r[1])])
	if ln.get("con") is Array and (ln["con"] as Array).size() >= 2:
		var con_r: Array = ln["con"]
		_line("Construction robots: %d / %d" % [int(con_r[0]), int(con_r[1])])
	if ln.get("ch") is Array and (ln["ch"] as Array).size() >= 2:
		var ch: Array = ln["ch"]
		var charging := int(ch[0])
		var waiting := int(ch[1])
		if charging > 0 or waiting > 0:
			_line("Charging: %d (%d waiting)" % [charging, waiting])
	var fitem := str(ln.get("f", ""))
	if fitem != "":
		var fq := str(ln.get("fq", "normal"))
		var already := icon.size() >= 2 and str(icon[0]) != "recipe" and str(icon[1]) == fitem and (fq == "" or fq == "normal")
		if not already:
			var flabel := Kit.pretty(fitem)
			if fq != "" and fq != "normal":
				flabel += " (%s)" % fq.capitalize()
			_line("Filter: %s" % flabel, Kit.WHITE, fitem)
	if ln.get("req") is Array and not (ln["req"] as Array).is_empty():
		var reqs: Array = ln["req"]
		_bold("Logistic requests:")
		var req_sig := "Q|" + str(reqs)
		if _keep(req_sig) != null:
			return
		var grid := Kit.slot_grid(CONTENT_COLUMNS)
		grid.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var shown_count := 0
		for rq in reqs:
			if shown_count >= 12:
				break
			if not (rq is Array and (rq as Array).size() >= 2):
				continue
			var rarr: Array = rq
			var s := Slot.new()
			s.custom_minimum_size = Kit.pxv(CONTENT_SLOT, CONTENT_SLOT)
			s.icon_px = CONTENT_SLOT - 8
			s.mouse_filter = Control.MOUSE_FILTER_IGNORE
			s.set_stack(str(rarr[0]), int(rarr[1]))
			if rarr.size() >= 4 and str(rarr[3]) != "" and str(rarr[3]) != "normal":
				s.set_extra({"quality": str(rarr[3])})
			if rarr.size() >= 3 and int(rarr[2]) >= 0:
				s.max_count = int(rarr[2])
			grid.add_child(s)
			shown_count += 1
		_add(grid, req_sig)


## QOL E4: what a ghost or a building's item request proxy waits for (`hinfo` rq, pu, ow: [[item, count,
## quality?], ...]), each under its heading in Factorio's words (ROLE_NAMES: core.cfg's item-request-proxy-deliver
## and -pickup, logistic-request-tooltip-on-the-way) as a grid of slots, as the contents are.
func _request_lines(info: Dictionary) -> void:
	if not ghost_requests:
		return
	for role in ["rq", "pu", "ow"]:
		var rows: Array = info[role] if info.get(role) is Array else []
		var items: Array = []
		for it in rows:
			if it is Array and (it as Array).size() >= 2 and int(it[1]) > 0:
				items.append(it)
		if not items.is_empty():
			_contents([[role, items]])


## What is inside (I2): each inventory under its heading as a grid of Factorio's slots, the item's
## icon and its count, as the entity info lists them.
func _contents(inv: Array) -> void:
	for rec in inv:
		if not (rec is Array and rec.size() >= 2 and rec[1] is Array and not (rec[1] as Array).is_empty()):
			continue
		var role := str(rec[0])
		_bold("%s:" % str(ROLE_NAMES.get(role, role.capitalize())))
		var stacks: Array = []
		for it in rec[1]:
			if it is Array and it.size() >= 2:
				stacks.append(it)
		# One kind of line for every grid: a kept one has its slots set in place (the counts move every answer).
		var grid := _keep("G") as GridContainer
		if grid != null:
			_fill_slots(grid, stacks)
			continue
		grid = Kit.slot_grid(CONTENT_COLUMNS)
		grid.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_fill_slots(grid, stacks)
		_add(grid, "G")


## A contents grid's slots as `stacks` ([item, count, quality?]): slots kept and set in place, added or freed to
## the number of stacks.
func _fill_slots(grid: GridContainer, stacks: Array) -> void:
	while grid.get_child_count() > stacks.size():
		var gone := grid.get_child(grid.get_child_count() - 1)
		grid.remove_child(gone)
		gone.queue_free()
	for i in stacks.size():
		var it: Array = stacks[i]
		var s: Slot = grid.get_child(i) as Slot if i < grid.get_child_count() else null
		if s == null:
			s = Slot.new()
			s.custom_minimum_size = Kit.pxv(CONTENT_SLOT, CONTENT_SLOT)
			s.icon_px = CONTENT_SLOT - 8
			s.mouse_filter = Control.MOUSE_FILTER_IGNORE
			grid.add_child(s)
		s.set_stack(str(it[0]), int(it[1]))
		s.set_extra({"quality": str(it[2])} if it.size() >= 3 and str(it[2]) != "normal" else {})


## Factorio's "Consumes electricity" part at the foot of the panel (H20): a rule across, the
## lightning and the yellow heading over a fainter rule, Max. and Min. consumption (the mod's live
## figures with modules and beacons, else the prototype's), and the Electricity bar: the machine's
## buffer, full when it has all the power it wants.
func _electricity(stats: Dictionary, el: Dictionary) -> void:
	var most := float(el.get("mx", stats.get("energy", 0.0)))
	var least := float(el.get("mn", stats.get("drain", 0.0)))
	if most <= 0.0 and el.is_empty():
		return
	_electricity_heading()
	_line("Max. consumption: %s" % power_text(most))
	if least > 0.0:
		_line("Min. consumption: %s" % power_text(least))
	_electricity_bar(el)


func _electricity_heading() -> void:
	if _keep("U|top") == null:
		_add(_rule(Color(0.03, 0.02, 0.02), Color(0.45, 0.4, 0.33), Kit.px(3)), "U|top")
	_electric_head()
	if _keep("U|under") == null:
		_add(_rule(Color(0.23, 0.22, 0.2), Color(0, 0, 0, 0), 1), "U|under")


func _electricity_bar(el: Dictionary, detail := false) -> void:
	if el.has("b") and float(el["b"]) > 0.0:
		var value := roundi(clampf(float(el["e"]) / float(el["b"]), 0.0, 1.0) * 1000.0)
		var sig := "M|bar" if detail else "E|bar"
		var kept := _keep(sig)
		if kept != null:
			(kept.find_child("Electricity", false, false) as ProgressBar).value = value
			return
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", Kit.px(6))
		row.mouse_filter = Control.MOUSE_FILTER_IGNORE
		if detail:
			row.add_theme_constant_override("separation", Kit.px(3))
		var label := Kit.label(LocaleNames.words("description.electricity", "Electricity") + ":", "FHeading" if detail else "")
		label.add_theme_font_override("font", Kit.font("bold"))
		row.add_child(label)
		var bar := Kit.progress_bar(BAR)
		bar.max_value = 1000
		bar.value = value
		bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		bar.name = "Electricity"
		row.add_child(bar)
		_add(row, sig)


## "Consumes electricity" with Factorio's lightning, in its heading colour.
func _electric_head() -> void:
	var sig := "M|head" if _custom_mode else "E|head"
	if _keep(sig) != null:
		return
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", Kit.px(2 if _custom_mode else 6))
	head.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var bolt := TextureRect.new()
	bolt.texture = _bolt_icon()
	bolt.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	bolt.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	bolt.custom_minimum_size = Kit.pxv(16, 16)
	bolt.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	bolt.texture_filter = Kit.ICON_FILTER
	head.add_child(bolt)
	var title := Kit.label("%s %s" % [LocaleNames.words("tooltip-category.consumes", "Consumes"),
		LocaleNames.words("tooltip-category.electricity", "electricity")], "FHeading")
	title.add_theme_color_override("font_color", HEADING)
	head.add_child(title)
	_add(head, sig)


## A horizontal rule: `top` over `bottom` (Factorio's dark-then-light line), `height` pixels.
static func _rule(top: Color, bottom: Color, height: int) -> Control:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 0)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	for c in [top, bottom]:
		if c.a <= 0.0:
			continue
		var line := ColorRect.new()
		line.color = c
		line.custom_minimum_size.y = maxi(1, height - 1) if c == top else 1
		line.mouse_filter = Control.MOUSE_FILTER_IGNORE
		box.add_child(line)
	return box


## Watts as Factorio's entity info writes them: 217 kW, 77.5 kW, 7.0 kW, 1.2 MW.
static func power_text(w: float) -> String:
	var prefixes := [[1e9, "G"], [1e6, "M"], [1e3, "k"], [1.0, ""]]
	for p in prefixes:
		if absf(w) >= float(p[0]) or str(p[1]) == "":
			var v := w / float(p[0])
			return ("%d" % roundi(v) if absf(v) >= 100.0 else "%.1f" % v) + " %sW" % p[1]
	return "0 W"


static var _bolt_sheet: Texture2D = null
static var _bolt_tex: Texture2D = null


## Factorio's tooltip lightning (the left picture of its sheet, which holds smaller ones beside it).
static func _bolt_icon() -> Texture2D:
	var sheet := GuiAssets.core_sprite("icons/tooltips/tooltip-category-electricity.png")
	if sheet == null:
		return null
	if sheet == _bolt_sheet and _bolt_tex != null:
		return _bolt_tex
	var atlas := AtlasTexture.new()
	atlas.atlas = sheet
	atlas.region = Rect2(0, 0, sheet.get_height() * 0.8, sheet.get_height())
	_bolt_sheet = sheet
	_bolt_tex = atlas
	return atlas


## The hovered machine's power from fluids_power.gd (`pw`): -1 powered (or not electric), 0 no
## power, 1 low power, 2 not connected to any pole.
func _power_state(r) -> int:
	if r.unit == 0 or player == null or player.get_parent() == null:
		return -1
	var power = player.get_parent().get_node_or_null("FluidsPower")
	return int(power.power_state(r.unit)) if power != null and power.has_method("power_state") else -1


## Fluid contents of a hovered pipe/tank/machine (`hinfo.fseg`), fluid wagon (`hinfo.fl`),
## or FluidsPower (`fl` stream fallback).
func _fluid_boxes(r, effects: Dictionary) -> Array:
	var fseg: Variant = effects.get("fseg")
	if fseg is Array and (fseg as Array).size() >= 3:
		return [fseg as Array]
	var from_info: Variant = effects.get("fl")
	if from_info is Array and not (from_info as Array).is_empty():
		return from_info as Array
	if r.unit == 0 or player == null or player.get_parent() == null:
		return []
	var fp = player.get_parent().get_node_or_null("FluidsPower")
	if fp == null:
		return []
	var fl: Variant = fp.get("fluids")
	if fl is Dictionary and (fl as Dictionary).has(r.unit):
		var boxes: Variant = (fl as Dictionary)[r.unit]
		if boxes is Array:
			return boxes as Array
	return []


func _fluid_lines(boxes: Array, show_empty := true, show_temp := true) -> void:
	var shown := false
	var empty_cap := 0
	for box in boxes:
		if box is Dictionary:
			var fname := str((box as Dictionary).get("fluid", ""))
			var cap := int((box as Dictionary).get("capacity", 0))
			if fname == "":
				empty_cap = maxi(empty_cap, cap)
				continue
			var amt := int((box as Dictionary).get("amount", 0))
			var temp := int((box as Dictionary).get("temperature", 15))
			var text := "%s: %s / %s" % [Kit.pretty(fname), _fluid_amount(amt), _fluid_amount(cap)] if cap > 0 else "%s: %s" % [Kit.pretty(fname), _fluid_amount(amt)]
			if show_temp and temp != 15:
				text += " (%d °C)" % temp
			_line(text, Kit.WHITE, fname)
			shown = true
		elif box is Array and (box as Array).size() >= 2:
			var row: Array = box
			var fname := str(row[0])
			var cap := int(row[2]) if row.size() >= 3 else 0
			if fname == "":
				empty_cap = maxi(empty_cap, cap)
				continue
			var amt := int(row[1])
			var text := "%s: %s / %s" % [Kit.pretty(fname), _fluid_amount(amt), _fluid_amount(cap)] if cap > 0 else "%s: %s" % [Kit.pretty(fname), _fluid_amount(amt)]
			if show_temp and row.size() >= 4 and int(row[3]) != 15:
				text += " (%d °C)" % int(row[3])
			_line(text, Kit.WHITE, fname)
			shown = true
	if not shown and show_empty:
		if empty_cap > 0:
			_line("Fluid: Empty (0 / %s)" % _fluid_amount(empty_cap), Kit.DISABLED_TEXT)
		else:
			_line("Fluid: Empty", Kit.DISABLED_TEXT)


static func _fluid_amount(n: int) -> String:
	if n < 1000:
		return str(n)
	if n >= 1000000:
		return ("%.1f" % (n / 1000000.0)).trim_suffix(".0") + "M"
	return ("%.1f" % (n / 1000.0)).trim_suffix(".0") + "k"


## What Factorio's entity info adds for modules and beacons (G12): the modules in it, a beacon's
## distribution effectivity and the machines it reaches, a machine's beacons, then the effects (a
## machine's total; a beacon's its modules' sum, which 2.1.23 reports before the distribution
## effectivity), green where they help, red where they cost.
func _effect_lines(info: Dictionary, beacon: bool) -> void:
	if info.is_empty():
		return
	var mods: Array = info.get("m", [])
	if not mods.is_empty() and _keep("D|" + str(mods)) == null:
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", Kit.px(4))
		row.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var head := Kit.label(LocaleNames.words("gui-upgrade.modules", "Modules") + ":")
		head.add_theme_font_override("font", Kit.font("bold"))
		row.add_child(head)
		for m in mods:
			var t := TextureRect.new()
			Kit.icon_into(t, str(m[0]))
			t.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			t.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			t.custom_minimum_size = Kit.pxv(20, 20)
			t.texture_filter = Kit.ICON_FILTER
			t.tooltip_text = Kit.pretty(str(m[0]))
			row.add_child(t)
			row.add_child(Kit.label("x%d" % int(m[1])))
		_add(row, "D|" + str(mods))
	if beacon:
		if info.has("de"):
			_line("Distribution effectivity: %s" % effect_text(int(info["de"])).trim_prefix("+"))
		if info.has("n"):
			_line("Machines affected: %d" % int(info["n"]))
	elif info.has("b"):
		_line("Beacons: %d" % int(info["b"]))
	var eff: Dictionary = info.get("eff", {})
	if eff.is_empty():
		return
	_line("Module effects:" if beacon else LocaleNames.words("gui-technology-preview.effects", "Effects") + ":")
	for e in EFFECT_NAMES:
		if eff.has(e[0]):
			_line("%s: %s" % [e[1], effect_text(int(eff[e[0]]))], Kit.GREEN_TEXT if effect_helps(e[0], int(eff[e[0]])) else Kit.RED_TEXT)


## How much longer to wait between two questions about a machine whose state changes, while the bridge is short of time
## (ui_model.gd's own factor for its hover questions).
func _again_factor() -> int:
	return model._hinfo_ups_mult() if model.has_method("_hinfo_ups_mult") else 1


## An effect in thousandths as Factorio writes it: +150%, -15%, +2.5%.
static func effect_text(thousandths: int) -> String:
	var number := ("%d" % (thousandths / 10)) if thousandths % 10 == 0 else ("%.1f" % (thousandths / 10.0))
	return ("+" if thousandths > 0 else "") + number + "%"


## Speed, productivity and quality help when they go up; consumption and pollution when they go down.
static func effect_helps(kind: String, thousandths: int) -> bool:
	return thousandths > 0 if kind in ["sp", "pr", "q"] else thousandths < 0


## A rebuild starts at the first line (`--hover-panel=old`: with every line freed first, as before).
func _begin_lines() -> void:
	_at = 0
	if not in_place:
		for c in _lines.get_children():
			_lines.remove_child(c)
			c.queue_free()


## The shown line at the rebuild's place if it was made from `sig` (the rebuild moves past it), else null. A line
## a few further on that was (the lines between gone from this rebuild) is kept too, those between freed.
func _keep(sig: String) -> Control:
	var n := _lines.get_child_count()
	for i in range(_at, mini(n, _at + LOOK_AHEAD + 1)):
		var c := _lines.get_child(i)
		if str(c.get_meta(LINE_SIG, "")) != sig:
			continue
		for j in i - _at:
			var gone := _lines.get_child(_at)
			_lines.remove_child(gone)
			gone.queue_free()
		_at += 1
		lines_kept += 1
		return c as Control
	return null


## A line made anew from `sig`, put in at the rebuild's place (the shown line there is kept or freed further on).
func _add(node: Control, sig: String) -> void:
	node.set_meta(LINE_SIG, sig)
	_lines.add_child(node)
	if _at < _lines.get_child_count() - 1:
		_lines.move_child(node, _at)
	_at += 1
	lines_made += 1


## The shown lines past the rebuild's last freed.
func _end_lines() -> void:
	while _lines.get_child_count() > _at:
		var c := _lines.get_child(_at)
		_lines.remove_child(c)
		c.queue_free()


## A heading in bold (the rates', the contents', the requests').
func _bold(text: String) -> void:
	if _keep("H|" + text) != null:
		return
	var head := Kit.label(text)
	head.add_theme_font_override("font", Kit.font("bold"))
	_add(head, "H|" + text)


func _line(text: String, color := Kit.WHITE, item := "") -> void:
	# A "Name: value" line is known by its name, the value set in place (Max. consumption, Health, Amount move).
	var parts := Kit.key_value_split(text)
	var sig := "L|%s|%s|%s|%d" % [parts[0], color.to_html(), item, parts.size()]
	var kept := _keep(sig)
	if kept != null:
		if parts.size() == 2:
			var labels: Node = kept.get_child(1) if item != "" else kept
			var value := labels.get_child(1) as Label
			if value.text != parts[1]:
				value.text = parts[1]
		return
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 0)
	for part in Kit.key_value_labels(text, color):
		row.add_child(part)
	if item == "":
		_add(row, sig)
		return
	var l := row
	row = HBoxContainer.new()
	row.add_theme_constant_override("separation", Kit.px(4))
	var t := TextureRect.new()
	Kit.icon_into(t, item)
	t.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	t.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	t.custom_minimum_size = Kit.pxv(20, 20)
	t.texture_filter = Kit.ICON_FILTER
	row.add_child(t)
	row.add_child(l)
	_add(row, sig)


## The item that builds an entity: the one of the same name, or the one whose place result it is
## (the rail planner builds rails).
static func _item_for(world, entity: String) -> String:
	if world.protos.item_names.values().has(entity):
		return entity
	for item in world.protos.item_places:
		if str(world.protos.item_places[item]) == entity:
			return str(item)
	return ""


## 0..1 from the combat layer's health bars (entities below full health), 1 otherwise, -1 for
## entities without health (ore).
func _health_of(r) -> float:
	if r.unit == 0:
		return -1.0
	var combat = player.get("combat")
	var hp = combat.get("_health") if combat != null else null
	if hp is Dictionary and (hp as Dictionary).has(r.unit):
		return float(hp[r.unit])
	return 1.0
