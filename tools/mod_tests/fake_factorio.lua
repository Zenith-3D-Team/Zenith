-- A small stand-in for the Factorio runtime API: just enough of it to run the bridge mod's
-- control.lua outside the game. Like the real API, reading a key an object doesn't have is an
-- error, so typos and wrong-type property reads fail the tests instead of passing silently.
--
-- The harness (test_bridge.py) drives it through the global table F.

-- Factorio 2.1's string.pack, string.unpack and string.packsize (backported from Lua 5.4; lupa's Lua
-- 5.2 has none): only the options the bridge uses, little-endian, anything else throws, so a new
-- format shows up here first. Numbers are doubles, whole and in range, as in the game; a numeric string
-- is read as its number, as the game's does (belt_sim's lists hold text; the game truncates "1.5" to 1,
-- this throws, so a list that isn't whole numbers fails here first).
local PACK_OPTIONS = { B = { 1, false }, I2 = { 2, false }, I6 = { 6, false }, I4 = { 4, false }, i4 = { 4, true }, i8 = { 8, true } }
local function pack_items(fmt)
  local items, at = {}, 1
  if fmt:sub(1, 1) == "<" then
    at = 2
  end
  while at <= #fmt do
    local opt = fmt:match("^[Ii]%d", at) or fmt:sub(at, at)
    local spec = PACK_OPTIONS[opt]
    if not spec then
      error("fake string.pack: format option '" .. opt .. "' is not one the bridge uses (" .. fmt .. ")", 3)
    end
    items[#items + 1] = spec
    at = at + #opt
  end
  return items
end

function string.packsize(fmt)
  local n = 0
  for _, spec in ipairs(pack_items(fmt)) do
    n = n + spec[1]
  end
  return n
end

function string.pack(fmt, ...)
  local args = { ... }
  local out = {}
  for i, spec in ipairs(pack_items(fmt)) do
    local v, size, signed = args[i], spec[1], spec[2]
    if type(v) == "string" then
      v = tonumber(v) or v
    end
    if type(v) ~= "number" then
      error("bad argument #" .. (i + 1) .. " to 'pack' (number expected, got " .. type(v) .. ")", 2)
    end
    if v ~= math.floor(v) then
      error("bad argument #" .. (i + 1) .. " to 'pack' (number has no integer representation)", 2)
    end
    local lim = 2 ^ (size * 8)
    if (signed and (v < -lim / 2 or v >= lim / 2)) or (not signed and (v < 0 or v >= lim)) then
      error("bad argument #" .. (i + 1) .. " to 'pack' (integer overflow)", 2)
    end
    local bytes = {}
    for b = 1, size do
      bytes[b] = v % 256
      v = math.floor(v / 256)
    end
    out[#out + 1] = string.char(table.unpack(bytes))
  end
  return table.concat(out)
end

function string.unpack(fmt, s, pos)
  pos = pos or 1
  local out = {}
  for _, spec in ipairs(pack_items(fmt)) do
    local size, signed = spec[1], spec[2]
    if pos + size - 1 > #s then
      error("bad argument #2 to 'unpack' (data string too short)", 2)
    end
    local v = 0
    for b = size, 1, -1 do
      v = v * 256 + s:byte(pos + b - 1)
    end
    if signed and v >= 2 ^ (size * 8 - 1) then
      v = v - 2 ^ (size * 8)
    end
    out[#out + 1] = v
    pos = pos + size
  end
  out[#out + 1] = pos
  return table.unpack(out)
end

F = {
  sent = {},          -- {port, data} for every send_udp call ({port, hex, true} for a binary one)
  registered = setmetatable({}, { __mode = "k" }), -- entity -> register_on_object_destroyed number
  next_registration = 0,
  destroyed_queue = {}, -- registration numbers of destroyed entities, raised at the next tick
  spilled = {},       -- stacks spilled on the ground
  inventory_space = math.huge, -- items the character can still take when it mines something
  inventories = setmetatable({}, { __mode = "k" }), -- entity -> {role -> inventory}, for the harness
  slots = setmetatable({}, { __mode = "k" }), -- character -> {guns = slots, ammo = slots}, for the harness
  signals = setmetatable({}, { __mode = "k" }), -- entity -> {connector id -> {{signal = {type, name}, count}, ...}}
  networks = setmetatable({}, { __mode = "k" }), -- entity -> {connector id -> LuaCircuitNetwork-like {network_id}}
  lamp_signal_colors = setmetatable({}, { __mode = "k" }), -- lamp -> the Color its circuit network gives it (K10)
  stop_trains = setmetatable({}, { __mode = "k" }), -- train stop -> {LuaTrain-like, ...} (get_train_stop_trains)
  stopped_trains = setmetatable({}, { __mode = "k" }), -- train stop -> the LuaTrain standing at it (get_stopped_train)
  stop_disabled = setmetatable({}, { __mode = "k" }), -- train stop -> true: its control behaviour's `disabled`
  disabled_stops = setmetatable({}, { __mode = "k" }), -- train stop -> true: disabled by the circuit network
  path_requests = {}, -- request_train_path's requests, in order
  -- train stop -> {disabled = bool, circuit_limit = bool}: get_train_stops' is_disabled and
  -- limit_set_by_control_behavior filters
  stop_flags = setmetatable({}, { __mode = "k" }),
  rail_segments = setmetatable({}, { __mode = "k" }), -- rail entity -> {rail, ...}
  rail_overlaps = setmetatable({}, { __mode = "k" }), -- rail entity -> {rail, ...}
  rail_blocks = setmetatable({}, { __mode = "k" }), -- rail entity -> block id
  decon_marks = setmetatable({}, { __mode = "k" }), -- entity -> true when marked for deconstruction
  upgrade_marks = setmetatable({}, { __mode = "k" }), -- entity -> target prototype
  upgrade_qualities = setmetatable({}, { __mode = "k" }), -- entity -> its target's quality name, when not normal
  blueprint = {}, -- what the blueprint item holds: {{name, x, y}, ...} relative to its centre
  upgrades = {}, -- what the upgrade planner maps: entity name -> entity name
  game_blueprints = {}, -- game.blueprints: LuaRecords (F.make_record)
  player_blueprints = {}, -- an offline player's library (make_offline_player)
  fluid_setters = setmetatable({}, { __mode = "k" }), -- entity -> function(box, fluid, capacity)
  fluid_counters = setmetatable({}, { __mode = "k" }), -- entity -> function(count): F.set_fluids_count
  connectors = setmetatable({}, { __mode = "k" }), -- entity -> function(wire type) -> its connector
  printed = {},
  prints = {}, -- what game, a force or a player printed: {to, text, skip} (F.note_print)
  console_chats = {}, -- script.raise_console_chat: {player_index, message}
  multiplayer = true,
  next_unit = 100,
  handlers = {},
  handler_asked = {}, -- event id -> the handler get_event_handler last gave for it
  handlers_dropped = {}, -- event ids whose handler a later script.on_event threw away
  commands = {}, -- console command name -> handler
  profilers = 0, -- how many profilers the mod made
  train_data = setmetatable({}, { __mode = "k" }), -- LuaTrain -> its fields, for the harness to change
  train_schedules = setmetatable({}, { __mode = "k" }), -- LuaTrain -> its LuaSchedule's fields
  train_setters = setmetatable({}, { __mode = "k" }), -- carriage -> function(train)
  next_train = 0,
  network = nil, -- the logistic network every entity and position is in (F.make_network), or nil
  signals_changed = setmetatable({}, { __mode = "k" }), -- entity -> {connector id -> last changed tick}
  insert_specs = setmetatable({}, { __mode = "k" }), -- belt entity -> function(pos, mirrored) -> (line, lp)
  craft_events = {}, -- recipe name -> generated event id for LuaRecipePrototype.on_crafted_event
  auto_craft_events = false, -- set true to auto-assign distinct on_crafted_event IDs per recipe
  next_craft_event_id = 200000,
  ungenerated = {}, -- "cx,cy" -> true: no such chunk (get_tile gives an invalid tile there)
  charted = {}, -- "cx,cy" -> true for chunks the player force has charted
  charted_for = {}, -- another force's name -> its own such table (without one it reads the player force's)
  generated = {}, -- "cx,cy" -> true for chunks generated besides the 7 x 7 round 0, 0
  generate_requests = {}, -- { x, y, radius } passed to request_to_generate_chunks
  visible = {}, -- "force name si,cx,cy" -> true for chunks the game itself reveals to a force
  force_count = 3, -- #game.forces: the game's own three until a test adds teams (F.add_team); "ally" isn't counted
  chart_requests = {}, -- areas passed to force.chart
  chart_asked = {}, -- "force name cx,cy" -> true for the chunks in them: asked for, and with no player never carried out
  tags = {}, -- the player force's chart tags
  tag_number = 0,
  on_init = nil,
  on_load = nil, -- script.on_load's handler: F.on_load() plays loading a save
  players = {}, -- game.players: index -> LuaPlayer (F.make_offline_player)
  players_by = {}, -- index and name -> LuaPlayer
  game_surfaces = {}, -- game.surfaces: index -> LuaSurface
  trains = {}, -- id -> LuaTrain, for game.train_manager
  train_interrupts = setmetatable({}, { __mode = "k" }), -- LuaTrain -> {list}: its schedule's interrupts
  platform_interrupts = setmetatable({}, { __mode = "k" }), -- LuaSpacePlatform -> {list}
  segments = setmetatable({}, { __mode = "k" }), -- entity -> {fluid, capacity, id?, box?}: its pipeline (fluid segment)
  -- entity -> {[storage] = {filter = fluid name, conns = {PipeConnection, ...}}}: a crafting machine's fluid storages'
  -- filters and connections (get_fluid_filter, get_fluid_box_pipe_connections), set by the harness (L10).
  fluid_conns = setmetatable({}, { __mode = "k" }),
  by_unit = setmetatable({}, { __mode = "v" }), -- unit number -> vehicle, for game.get_entity_by_unit_number
  capsules = {}, -- capsules used: {name, x, y}
}

local function strict(name, t)
  return setmetatable(t, {
    __index = function(_, k)
      error(name .. " doesn't contain key " .. tostring(k), 2)
    end,
  })
end

-- The same, `nils` being the keys the API has as optional and this one hasn't got: nil, no error.
local function strict_but(name, nils, t)
  return setmetatable(t, {
    __index = function(_, k)
      if not nils[k] then
        error(name .. " doesn't contain key " .. tostring(k), 2)
      end
    end,
  })
end

---------------------------------------------------------------------------------------------
-- defines

local event_names = {
  "on_tick", "on_udp_packet_received", "on_built_entity", "on_robot_built_entity", "on_pre_build",
  "on_pre_player_mined_item", "on_pre_entity_settings_pasted", "on_gui_opened",
  "on_space_platform_built_entity", "script_raised_built", "script_raised_revive",
  "on_entity_cloned", "on_player_mined_entity", "on_robot_mined_entity", "on_pre_robot_exploded_cliff",
  "on_space_platform_mined_entity", "on_entity_died", "on_post_entity_died", "script_raised_destroy",
  "on_resource_depleted", "on_player_rotated_entity", "on_player_flipped_entity", "on_entity_settings_pasted", "on_entity_color_changed", "on_player_changed_color", "on_gui_closed", "on_gui_click", "on_player_dropped_item_into_entity", "on_player_created",
  "on_player_built_tile", "on_robot_built_tile", "on_space_platform_built_tile",
  "on_player_mined_tile", "on_robot_mined_tile", "on_space_platform_mined_tile",
  "script_raised_set_tiles", "on_chunk_generated", "on_chunk_charted", "on_chunk_deleted", "on_entity_damaged", "on_research_started", "on_research_finished",
  "on_research_reversed", "on_marked_for_deconstruction", "on_cancelled_deconstruction",
  "on_marked_for_upgrade", "on_cancelled_upgrade", "on_chart_tag_added", "on_chart_tag_modified",
  "on_chart_tag_removed", "on_entity_renamed", "on_console_chat", "on_rocket_launch_ordered",
  "on_space_platform_changed_state", "on_tower_planted_seed", "on_tower_pre_mined_plant",
  "on_player_joined_game", "on_player_left_game", "on_player_respawned", "on_achievement_gained", "on_biter_base_built",
  "on_segmented_unit_damaged", "on_surface_created", "on_pre_surface_deleted", "on_runtime_mod_setting_changed",
  "on_object_destroyed", "on_cargo_pod_started_ascending", "on_cargo_pod_finished_ascending",
  "on_cargo_pod_finished_descending",
  "on_train_changed_state", "on_player_main_inventory_changed", "on_player_ammo_inventory_changed",
  "on_player_armor_inventory_changed", "on_player_gun_inventory_changed", "on_player_trash_inventory_changed",
  "on_entity_logistic_slot_changed", "on_player_dropped_item", "on_picked_up_item",
  "on_player_fast_transferred", "on_player_cursor_stack_changed", "on_player_used_capsule",
  "on_blueprint_settings_pasted", "script_raised_teleported",
  "on_research_cancelled", "on_research_queued", "on_research_moved",
  "on_force_reset", "on_technology_effects_reset", "on_forces_merged",
  "on_player_changed_surface", "on_surface_cleared", "on_surface_deleted", "on_script_trigger_effect",
  "on_pre_scenario_finished",
  "on_console_command", "on_player_died", "on_player_kicked", "on_player_banned", "on_player_unbanned", "on_player_promoted",
  "on_player_demoted", "on_player_muted", "on_player_unmuted", "on_player_removed",
  "on_trigger_created_entity", "on_area_cloned", "on_brush_cloned", "on_surface_imported", "on_pre_ghost_deconstructed", "on_pre_ghost_upgraded",
}
local events = {}
for i, n in ipairs(event_names) do
  events[n] = i
end

-- Every defines.input_action of 2.1.28 (its published runtime-api.json), numbered here.
local input_actions, input_action_count = {}, 0
for n in ([[
activate_interrupt activate_paste add_decider_combinator_condition add_decider_combinator_else_output
add_decider_combinator_output add_logistic_section add_permission_group add_pin add_train_interrupt add_train_station
adjust_blueprint_snapping admin_action alt_select_blueprint_entities alternative_copy begin_mining
begin_mining_terrain build build_rail build_terrain cancel_craft cancel_deconstruct cancel_delete_space_platform
cancel_new_blueprint cancel_research cancel_select_area cancel_upgrade change_active_character_tab
change_active_item_group_for_crafting change_active_item_group_for_filters change_active_quick_bar
change_arithmetic_combinator_parameters change_entity_label change_heading_riding_state change_item_label
change_logistic_point_group change_multiplayer_config change_picking_state
change_programmable_speaker_alert_parameters change_programmable_speaker_circuit_parameters
change_programmable_speaker_parameters change_research_condition change_riding_state change_select_area
change_selector_combinator_parameters change_shooting_state change_train_name change_train_station
change_train_stop_station change_train_wait_condition change_train_wait_condition_data cheat clear_cursor
connect_rolling_stock copy copy_entity_settings copy_large_opened_blueprint copy_large_opened_item
copy_opened_blueprint copy_opened_item craft create_space_platform cursor_split cursor_transfer custom_input
cycle_blueprint_book_backwards cycle_blueprint_book_forwards cycle_quality_down cycle_quality_up deconstruct
delete_blueprint_library delete_blueprint_record delete_custom_tag delete_logistic_group delete_permission_group
delete_space_platform destroy_item destroy_opened_item disconnect_rolling_stock drag_decider_combinator_condition
drag_decider_combinator_else_output drag_decider_combinator_output drag_research_condition drag_train_schedule
drag_train_schedule_interrupt drag_train_wait_condition drop_blueprint_record drop_item edit_blueprint_tool_preview
edit_custom_tag edit_display_panel edit_display_panel_always_show edit_display_panel_icon
edit_display_panel_parameters edit_display_panel_show_in_chart edit_display_panel_single_entry edit_interrupt
edit_permission_group edit_pin export_blueprint fast_entity_split fast_entity_transfer flip_entity
flush_opened_entity_fluid flush_opened_entity_fluid_system flush_opened_entity_specific_fluid go_to_train_station
grab_blueprint_record gui_checked_state_changed gui_click gui_confirmed gui_elem_changed gui_hover
gui_inventory_action gui_inventory_bar_changed gui_inventory_filter_changed gui_leave gui_location_changed
gui_selected_tab_changed gui_selection_state_changed gui_switch_state_changed gui_text_changed gui_value_changed
import_blueprint import_blueprint_string import_blueprints_filtered import_permissions_string
instantly_create_space_platform inventory_split inventory_transfer land_at_planet launch_rocket lua_shortcut
map_editor_action market_offer mod_settings_changed modify_decider_combinator_condition
modify_decider_combinator_else_output modify_decider_combinator_output move_pin move_research open_achievements_gui
open_alerts_config_gui open_blueprint_library_gui open_blueprint_record open_bonus_gui open_character_gui
open_current_vehicle_gui open_equipment open_global_electric_network_gui open_gui open_item open_logistics_gui
open_mod_item open_new_platform_button_from_rocket_silo open_opened_entity_grid open_parent_of_opened_item
open_production_gui open_train_gui open_train_station_gui open_trains_gui parametrise_blueprint paste_entity_settings
pin_alert_group pin_custom_alert pin_search_result pipette place_equipment providing_to_other_platforms
quick_bar_pick_slot quick_bar_set_selected_page quick_bar_set_slot reassign_blueprint redo remote_view_entity
remote_view_surface remove_cables remove_decider_combinator_condition remove_decider_combinator_else_output
remove_decider_combinator_output remove_logistic_section remove_pin remove_train_interrupt remove_train_station
rename_interrupt rename_space_platform reorder_logistic_section request_missing_construction_materials
reset_assembling_machine rotate_entity select_area select_asteroid_chunk_slot select_blueprint_entities
select_entity_filter_slot select_entity_slot select_item_filter select_mapper_slot_from select_mapper_slot_to
select_next_valid_gun select_tile_slot send_spidertron send_stack_to_trash send_stacks_to_trash
send_train_to_pin_target set_behavior_mode set_car_weapons_control set_cheat_mode_quality set_circuit_condition
set_circuit_mode_of_operation set_combinator_description set_control_behavior_input_networks
set_control_behavior_output_networks set_copy_color_from_train_stop set_deconstruction_item_tile_selection_mode
set_deconstruction_item_trees_and_rocks_only set_entity_color set_entity_energy_property set_equipment_energy_property
set_filter set_ghost_cursor set_heat_interface_mode set_heat_interface_temperature set_infinity_container_filter_item
set_infinity_container_logistic_mode set_infinity_container_remove_unfiltered_items set_infinity_pipe_filter
set_inserter_max_stack_size set_inventory_bar set_lamp_always_on set_linked_container_link_i_d
set_loader_belt_stack_size_override set_logistic_filter_item set_logistic_network_name set_logistic_section_active
set_player_color set_pump_fluid_filter set_request_from_buffers set_research_finished_stops_game
set_rocket_silo_send_to_orbit_automated_mode set_schedule_record_allow_unloading set_signal set_splitter_priority
set_spoil_priority set_train_stop_priority set_train_stopped set_trains_limit set_turret_ignore_unlisted
set_use_inserter_filters set_vehicle_automatic_targeting_parameters setup_assembling_machine setup_blueprint
setup_single_blueprint_record spawn_item spectator_change_surface stack_split stack_transfer start_repair
start_research start_select_area start_walking stop_drag_build swap_asteroid_chunk_slots swap_entity_filter_slots
swap_entity_slots swap_infinity_container_filter_items swap_item_filters swap_logistic_filter_items swap_mappers
swap_tile_slots switch_connect_to_logistic_network switch_constant_combinator_state switch_inserter_filter_mode_state
switch_loader_filter_mode switch_mining_drill_filter_mode_state switch_power_switch_state take_equipment
toggle_artillery_auto_targeting toggle_blueprint_snap_to_grid toggle_deconstruction_item_entity_filter_mode
toggle_deconstruction_item_tile_filter_mode toggle_driving toggle_enable_vehicle_logistics_while_moving
toggle_entity_logistic_requests toggle_equipment_movement_bonus toggle_map_editor toggle_personal_logistic_requests
toggle_personal_roboport toggle_selected_entity toggle_show_entity_info toggle_tall_entity_visibility
trash_not_requested_items travel_to_space_platform undo upgrade upgrade_opened_blueprint_by_item
upgrade_opened_blueprint_by_record use_item wire_dragging write_to_console
]]):gmatch("%S+") do
  input_actions[n] = input_action_count
  input_action_count = input_action_count + 1
end

defines = strict("defines", {
  target_type = strict("defines.target_type", { render_object = 20 }),
  alert_type = strict("defines.alert_type", { entity_destroyed = 0, expansion_base_built = 18,
    unclaimed_cargo = 14, platform_tile_building_blocked = 5, fluid_mixing = 17, custom = 20 }),
  events = strict("defines.events", events),
  input_action = strict("defines.input_action", input_actions),
  print_skip = strict("defines.print_skip", { never = 0, if_redundant = 1, if_visible = 2 }),
  disconnect_reason = strict("defines.disconnect_reason", { quit = 0, dropped = 1, reconnect = 2, wrong_input = 3,
    desync_limit_reached = 4, cannot_keep_up = 5, afk = 6, kicked = 7, kicked_and_deleted = 8, banned = 9, switching_servers = 10 }),
  direction = strict("defines.direction", {
    north = 0, northnortheast = 1, northeast = 2, eastnortheast = 3, east = 4, eastsoutheast = 5,
    southeast = 6, southsoutheast = 7, south = 8, southsouthwest = 9, southwest = 10,
    westsouthwest = 11, west = 12, westnorthwest = 13, northwest = 14, northnorthwest = 15,
  }),
  -- Only the ones the mod reads; 2.1.23's attack is 1 (seen on units' distraction_command).
  command = strict("defines.command", { attack = 1, go_to_location = 2, attack_area = 5, wander = 6, stop = 8 }),
  distraction = strict("defines.distraction", { none = 0, by_enemy = 1, by_anything = 2, by_damage = 3 }),
  entity_status = strict("defines.entity_status", { working = 1, no_power = 2, no_ingredients = 3, low_power = 4, no_research_in_progress = 5, missing_science_packs = 6, not_plugged_in_electric_network = 7,
    no_fuel = 8, full_output = 9, no_ammo = 10, charging = 11, discharging = 12, fully_charged = 13,
    disabled_by_control_behavior = 14, no_minable_resources = 15, turned_off_during_daytime = 16, pipeline_overextended = 17,
    out_of_logistic_network = 18, waiting_for_space_in_destination = 19, waiting_for_source_items = 20, waiting_for_more_items = 21,
    item_ingredient_shortage = 22, fluid_ingredient_shortage = 23,
    no_recipe = 24, disabled_by_script = 25, marked_for_deconstruction = 26, frozen = 27, normal = 28, not_connected_to_rail = 29,
    recharging_after_power_outage = 30, no_input_fluid = 31, low_input_fluid = 32,
    no_modules_to_transmit = 33, disabled = 34 }),
  signal_state = strict("defines.signal_state", { open = 0, closed = 1, reserved = 2, reserved_by_circuit_network = 3 }),
  chain_signal_state = strict("defines.chain_signal_state", { none = 0, all_open = 1, partially_open = 2, none_open = 3 }),
  rail_layer = strict("defines.rail_layer", { ground = 0, elevated = 1 }),
  rail_direction = strict("defines.rail_direction", { front = 0, back = 1 }),
  wire_type = strict("defines.wire_type", { red = 1, green = 2, copper = 3 }),
  -- A combinator's input connectors share the ids of everything else's red and green ones.
  wire_connector_id = strict("defines.wire_connector_id", { circuit_red = 1, circuit_green = 2, combinator_input_red = 1,
    combinator_input_green = 2, combinator_output_red = 3, combinator_output_green = 4, pole_copper = 5,
    power_switch_left_copper = 5, power_switch_right_copper = 6 }),
  wire_origin = strict("defines.wire_origin", { player = 0, script = 1, radars = 2 }),
  deconstruction_item = strict("defines.deconstruction_item", {
    entity_filter_mode = strict("defines.deconstruction_item.entity_filter_mode", { whitelist = 0, blacklist = 1 }),
    tile_selection_mode = strict("defines.deconstruction_item.tile_selection_mode", { normal = 0, always = 1, never = 2, only = 3 }) }),
  control_behavior = strict("defines.control_behavior", {
    type = strict("defines.control_behavior.type", { generic_on_off = 0, inserter = 1, lamp = 2, constant_combinator = 3,
      arithmetic_combinator = 4, train_stop = 5, programmable_speaker = 6 }),
    inserter = strict("defines.control_behavior.inserter", {
      hand_read_mode = strict("defines.control_behavior.inserter.hand_read_mode", { hold = 0, pulse = 1 }),
    }),
    lamp = strict("defines.control_behavior.lamp", {
      color_mode = strict("defines.control_behavior.lamp.color_mode", { color_mapping = 0, components = 1, packed_rgb = 2 }),
    }),
  }),
  build_check_type = strict("defines.build_check_type", { script = 0, manual = 1, manual_ghost = 2, blueprint_ghost = 3 }),
  build_mode = strict("defines.build_mode", { normal = 0, forced = 1, superforced = 2 }),
  gui_type = strict("defines.gui_type", { none = 0, entity = 1, item = 6, custom = 13 }),
  logistic_member_index = strict("defines.logistic_member_index", {
    logistic_container = 0, logistic_container_trash_provider = 1,
    roboport_requester = 2, spidertron_requester = 3, cargo_landing_pad_requester = 4, rocket_silo_requester = 5,
    car_requester = 6,
  }),
  flow_precision_index = strict("defines.flow_precision_index", {
    five_seconds = 0, one_minute = 1, ten_minutes = 2, one_hour = 3, ten_hours = 4, fifty_hours = 5,
    two_hundred_fifty_hours = 6, one_thousand_hours = 7,
  }),
  shooting = strict("defines.shooting", { not_shooting = 0, shooting_enemies = 1, shooting_selected = 2 }),
  riding = strict("defines.riding", {
    acceleration = strict("defines.riding.acceleration", { nothing = 0, accelerating = 1, braking = 2, reversing = 3 }),
    direction = strict("defines.riding.direction", { left = 0, straight = 1, right = 2 }),
  }),
  controllers = strict("defines.controllers", { ghost = 0, character = 1, god = 2, editor = 4, spectator = 5, cutscene = 6, remote = 7 }),
  -- 2.0 names. The harness swaps assembling_machine_input for crafter_input to check the fallback.
  -- 2.1.24's numbers (read live): each entity type reads them its own way (INVENTORY_ROLES), so many share one.
  -- furnace_source and assembling_machine_input are 2.0's names (2.1 has crafter_input), kept for the fallback.
  inventory = strict("defines.inventory", {
    chest = 1, furnace_source = 2, assembling_machine_input = 2, lab_input = 2, character_guns = 3, character_ammo = 4,
    cargo_wagon = 1, logistic_container_trash = 2, roboport_robot = 1, roboport_material = 2, robot_cargo = 1, turret_ammo = 1,
    crafter_trash = 8,
    character_main = 1, character_armor = 5, character_trash = 8, item_main = 1,
    -- Space Age (space.lua): the hub's, the landing pad's and the silo's.
    hub_main = 1, hub_trash = 2, cargo_landing_pad_main = 1, cargo_landing_pad_trash = 2,
    rocket_silo_rocket = 9, rocket_silo_trash = 11,
    -- Turrets' and vehicles' ammo (turrets.lua).
    car_ammo = 3, spider_ammo = 3, artillery_turret_ammo = 1, artillery_wagon_ammo = 1,
    -- Module slots (modules.lua).
    crafter_modules = 4, lab_modules = 3, mining_drill_modules = 2, beacon_modules = 1,
    -- Vehicles' trunks and fuel (ui_actions.lua's fast transfer, N2).
    car_trunk = 2, car_trash = 8, spider_trunk = 2, spider_trash = 8, fuel = 1, burnt_result = 6,
    character_corpse = 1,
  }),
  rocket_silo_status = strict("defines.rocket_silo_status", {
    building_rocket = 0, create_rocket = 1, lights_blinking_open = 2, doors_opening = 3, doors_opened = 4,
    rocket_rising = 5, arms_advance = 6, rocket_ready = 7, launch_starting = 8, engine_starting = 9, arms_retract = 10,
    rocket_flying = 11, lights_blinking_close = 12, doors_closing = 13, launch_started = 14,
  }),
  -- 2.1's train states (no path_lost or destination_full any more).
  train_state = strict("defines.train_state", {
    on_the_path = 0, no_schedule = 1, no_path = 2, arrive_signal = 3, wait_signal = 4, arrive_station = 5,
    manual_control_stop = 6, manual_control = 7, wait_station = 8, destination_full = 9,
  }),
  -- As 2.1.23 numbers them.
  cargo_destination = strict("defines.cargo_destination", { invalid = 0, orbit = 1, station = 2, surface = 3, space_platform = 4 }),
  space_platform_state = strict("defines.space_platform_state", {
    waiting_for_starter_pack = 0, starter_pack_on_the_way = 1, on_the_path = 2, waiting_for_departure = 3,
    no_schedule = 4, no_path = 5, waiting_at_station = 6, paused = 7, starter_pack_requested = 8,
  }),
  robot_order_type = strict("defines.robot_order_type", {
    pickup = 0, repair = 1, construct = 2, deconstruct = 3, deliver_items = 4,
    upgrade = 5, explode_cliff = 6, deliver = 7, pickup_items = 8,
  }),
})

---------------------------------------------------------------------------------------------
-- script, commands, settings, log

script = strict("LuaBootstrap", {
  mod_name = "factorio-3d-bridge",
  active_mods = { ["factorio-3d-bridge"] = "0.1.0", base = "2.1.23" },
  level = { is_simulation = false, level_name = "freeplay", mod_name = "base" },
  on_init = function(f) F.on_init = f end,
  on_load = function(f) F.on_load = f end,
  on_configuration_changed = function(f) F.on_config = f end,
  on_event = function(ids, f)
    if type(ids) ~= "table" then
      ids = { ids }
    end
    for i = 1, #ids do
      -- A custom input's name (data.lua) is an event too.
      if type(ids[i]) ~= "number" and not (type(ids[i]) == "string" and ids[i]:sub(1, 4) == "f3d-") then
        error("on_event: bad event id at " .. i)
      end
      -- One handler an event for the whole mod, as in Factorio: a second script.on_event drops the first
      -- without a word, unless it asked for it (get_event_handler) and calls it.
      local had = F.handlers[ids[i]]
      if had and f and had ~= f and F.handler_asked[ids[i]] ~= had then
        F.handlers_dropped[#F.handlers_dropped + 1] = ids[i]
      end
      F.handlers[ids[i]] = f
    end
  end,
  get_event_handler = function(id)
    assert(type(id) == "number", "get_event_handler(event id)")
    F.handler_asked[id] = F.handlers[id]
    return F.handlers[id]
  end,
  -- Raises on_console_chat at once, in our own handler too. F.console_chats: what other mods heard.
  raise_console_chat = function(p)
    assert(type(p) == "table" and type(p.player_index) == "number" and type(p.message) == "string",
      "raise_console_chat{player_index, message}")
    F.console_chats[#F.console_chats + 1] = { p.player_index, p.message }
    if F.chat_error then
      error(F.chat_error)
    end
    F.raise("on_console_chat", { player_index = p.player_index, message = p.message })
  end,
  -- Custom events (link.lua): ids past every defines.events one, made anew on each load.
  generate_event_name = function()
    F.next_event_id = F.next_event_id + 1
    F.generated_events[F.next_event_id] = true
    return F.next_event_id
  end,
  -- Only generated events here (the real one allows a short list of game events too, which the bridge
  -- doesn't raise). Like Factorio, the data must hold no LuaObjects (an invalid one silently stops
  -- the event): plain values and tables only. Every handler a companion mod set (F.companion_on) runs
  -- at once, with name and tick added, before this returns.
  raise_event = function(id, data)
    assert(F.generated_events[id], "raise_event: " .. tostring(id) .. " isn't a generated event")
    assert(type(data) == "table", "raise_event(event, data table)")
    local function plain(v, depth)
      assert(depth < 64, "raise_event: data nested too deep")
      if type(v) == "table" and v.valid == true and v.index and v.get_mod then
        return  -- a LuaGuiElement (a valid LuaObject: events carry them, as on_gui_text_changed's element)
      elseif type(v) == "table" then
        assert(getmetatable(v) == nil, "raise_event: data holds a LuaObject")
        for k, x in pairs(v) do
          plain(k, depth + 1)
          plain(x, depth + 1)
        end
      else
        assert(type(v) ~= "function" and type(v) ~= "userdata", "raise_event: data holds a " .. type(v))
      end
    end
    plain(data, 0)
    F.raised_events[#F.raised_events + 1] = { id = id, data = data }
    for _, fn in ipairs(F.companions[id] or {}) do
      local e = {}
      for k, v in pairs(data) do
        e[k] = v
      end
      e.name, e.tick = id, game.tick
      fn(e)
    end
  end,
  raise_script_revive = function(p)
    assert(p.entity and p.entity.valid and (p.tags == nil or type(p.tags) == "table"), "raise_script_revive{entity, tags?}")
    F.raise("script_raised_revive", { entity = p.entity, tags = p.tags })
  end,
  -- The same number each time the same entity is registered (as in 2.1.23); on_object_destroyed
  -- names it when the entity goes.
  register_on_object_destroyed = function(e)
    assert(type(e) == "table" and e.valid, "register_on_object_destroyed(valid object)")
    if rawget(e, "vertical_alignment") then
      return e.id, e.id, defines.target_type.render_object
    end
    local n = F.registered[e]
    if not n then
      F.next_registration = F.next_registration + 1
      n = F.next_registration
      F.registered[e] = n
    end
    return n, e.unit_number or 0, 1
  end,
})

commands = strict("LuaCommandProcessor", {
  add_command = function(name, help, f)
    F.commands[name] = f
    if name == "f3d-status" then
      F.command = f
    end
  end,
})

settings = strict("LuaSettings", {
  startup = {
    ["f3d-craft-events"] = { value = false },
    ["f3d-blast-marks"] = { value = true },
    ["f3d-craft-events-allowlist"] = { value = "" },
  },
  global = {
    ["f3d-surface"] = { value = "nauvis" },
    ["f3d-chunks-per-tick"] = { value = 1 },
    ["f3d-bytes-per-tick"] = { value = 131072 },
    ["f3d-max-focus-radius"] = { value = 64 },
    ["f3d-mover-interval"] = { value = 2 },
    -- (8: a search every 8 ticks, as before the setting; the tests of the longer waits set 32.)
    ["f3d-mover-rescan"] = { value = 8 },
    ["f3d-detail-radius"] = { value = 24 },
    ["f3d-detail-interval"] = { value = 6 },
    ["f3d-spread-jobs"] = { value = true },
    ["f3d-binary-messages"] = { value = true },
    ["f3d-rev-ticks"] = { value = true },
    ["f3d-starter-kit"] = { value = true },
    ["f3d-character-corpses"] = { value = true },
    ["f3d-corpses-streamed"] = { value = true },
    ["f3d-name-tag"] = { value = true },
    ["f3d-player"] = { value = "" },
    ["f3d-act-as-player"] = { value = true },
    ["f3d-enforce-permissions"] = { value = true },
    ["f3d-chat-as-player"] = { value = true },
  },
  -- LuaSettings::get_player_settings(PlayerIdentification): the same table shape, one per player (F.add_mod_setting).
  get_player_settings = function(player)
    assert(player, "get_player_settings(player)")
    local index = type(player) == "table" and player.index or player
    F.player_settings[index] = F.player_settings[index] or {}
    local mine = F.player_settings[index]
    for name, value in pairs(F.player_setting_defaults) do
      mine[name] = mine[name] or { value = value }
    end
    return mine
  end,
})

-- A LocalisedString joined ({"", ...}) as text, another by its key; and what a print to `to` leaves behind:
-- F.prints {to, text, skip}, beside the line in F.printed.
local function flat(msg)
  if type(msg) ~= "table" then
    return tostring(msg)
  end
  local parts = {}
  for i = msg[1] == "" and 2 or 1, #msg do
    parts[#parts + 1] = flat(msg[i])
  end
  return table.concat(parts, msg[1] == "" and "" or " ")
end
function F.note_print(to, msg, opts)
  assert(opts == nil or type(opts) == "table", "print(message, PrintSettings)")
  F.prints[#F.prints + 1] = { to = to, text = flat(msg), skip = opts and opts.skip }
end

function log(msg)
  F.printed[#F.printed + 1] = "LOG " .. tostring(msg)
end

function print(msg)
  F.printed[#F.printed + 1] = "STDOUT " .. tostring(msg)
end

-- Factorio's core lualib mod-gui (the top-left button flow every mod shares), as 2.1 builds it.
package.preload["mod-gui"] = function()
  local M = { button_style = "mod_gui_button", frame_style = "non_draggable_frame" }
  function M.get_button_flow(player)
    local top = player.gui.top
    local outer = top.mod_gui_top_frame or top.add({ type = "frame", name = "mod_gui_top_frame", direction = "horizontal" })
    return outer.mod_gui_inner_frame or outer.add({ type = "frame", name = "mod_gui_inner_frame", direction = "horizontal" })
  end
  return M
end

-- Factorio's core lualib crash-site: what it was asked for, and as in the game the debris table comes back empty.
package.preload["crash-site"] = function()
  return {
    create_crash_site = function(surface, position, ship_items, part_items, ship_parts)
      local loot = {}
      for name, count in pairs(part_items) do
        loot[name] = count
      end
      for name in pairs(loot) do
        part_items[name] = nil
      end
      F.crash_sites[#F.crash_sites + 1] = { surface = surface, position = position, ship = ship_items, debris = loot, parts = ship_parts }
      if F.on_crash_site then
        F.on_crash_site(surface)
      end
    end,
  }
end
F.crash_sites = {}

-- LuaRendering, texts only (F.texts): gone with the entity they hang on, or when it changes surface.
F.texts = {}
local TEXT_KEYS = { text = true, surface = true, target = true, color = true, forces = true, alignment = true,
  vertical_alignment = true }
rendering = strict("LuaRendering", {
  clear = function()
    for _, o in ipairs(F.texts) do
      if o.valid then o.destroy() end
    end
  end,
  draw_text = function(p)
    for key in pairs(p) do
      assert(TEXT_KEYS[key], "draw_text: unknown parameter " .. tostring(key))
    end
    assert(p.text and p.surface and p.target and p.color, "draw_text{text, surface, target, color}")
    local gone = false
    local c, surface = p.target.entity, p.surface
    local fields = { id = F.next_render_id(), type = "text", text = p.text, target = p.target, forces = p.forces, surface = surface, destroy = function() gone = true end }
    local o = setmetatable({}, {
      __index = function(_, k)
        if k == "valid" then
          return not gone and c.valid and c.surface == surface
        end
        return fields[k] or error("LuaRenderObject doesn't contain key " .. tostring(k), 2)
      end,
    })
    F.texts[#F.texts + 1] = o
    F.drawings[fields.id] = o
    return o
  end,
  -- The invisible line drawings.lua draws to learn how far ids have got.
  draw_line = function(p)
    assert(p.surface and p.from and p.to and p.color and p.width, "draw_line{color, width, from, to, surface}")
    local id = F.next_render_id()
    return { id = id, destroy = function() end }
  end,
  get_object_by_id = function(id)
    return F.drawings[id]
  end,
  get_all_objects = function()
    local list = {}
    for id = 1, F.render_id do
      local o = F.drawings[id]
      if o and o.valid then
        list[#list + 1] = o
      end
    end
    return list
  end,
})

-- Drawings of other mods (drawings.lua): F.add_drawing{type=, surface=, target=, ...} as LuaRenderingObject reads.
F.drawings, F.render_id = {}, 0
function F.next_render_id()
  F.render_id = F.render_id + 1
  return F.render_id
end
function F.add_drawing(p)
  local o = { id = F.next_render_id(), valid = true, visible = true, only_in_alt_mode = false, render_mode = "game",
    draw_on_ground = false, filled = false, color = { r = 1, g = 1, b = 1, a = 1 }, time_to_live = 0, width = 2,
    scale = 1, orientation = 0, use_rich_text = false, scale_with_zoom = false, alignment = "center",
    vertical_alignment = "middle", gap_length = 0, dash_length = 0, dash_offset = 0, forces = {}, players = {} }
  for k, v in pairs(p) do
    o[k] = v
  end
  o.destroy = function()
    o.valid = false
    F.drawings[o.id] = nil
    F.render_gone[#F.render_gone + 1] = o.id
  end
  F.drawings[o.id] = o
  return o
end
F.render_gone = {}

-- A fake companion mod's handler for a generated event (link.lua), and what was raised.
F.next_event_id = 100000
F.generated_events = {}
F.companions = {}
F.raised_events = {}
function F.companion_on(id, fn)
  F.companions[id] = F.companions[id] or {}
  table.insert(F.companions[id], fn)
end

-- remote.add_interface: the `zenith` interface (console.lua); F.remote[name][fn] calls it.
F.remote = {}
remote = strict("LuaRemote", {
  add_interface = function(name, functions)
    assert(type(name) == "string" and type(functions) == "table", "add_interface(name, functions)")
    assert(not F.remote[name], "add_interface: interface " .. name .. " already exists")
    F.remote[name] = functions
  end,
  interfaces = F.remote,
  call = function(name, fn, ...)
    assert(F.remote[name] and F.remote[name][fn], "remote.call: no " .. tostring(name) .. "." .. tostring(fn))
    return F.remote[name][fn](...)
  end,
})

rcon = strict("LuaRCON", {
  print = function(msg) F.printed[#F.printed + 1] = "RCON " .. tostring(msg) end,
})

storage = {}

---------------------------------------------------------------------------------------------
-- prototypes

local function box(w, h)
  return { left_top = { x = -w / 2, y = -h / 2 }, right_bottom = { x = w / 2, y = h / 2 } }
end

-- What the game fills in for every product it hands out (2.1.7: ItemProduct and FluidProduct always have both chances;
-- `probability` is gone).
local function as_products(list)
  for _, p in pairs(list or {}) do
    p.independent_probability = p.independent_probability or 1
    p.shared_probability = p.shared_probability or { min = 0, max = 1 }
  end
  return list
end

local function entity_proto(name, type, w, h, extra)
  local p = {
    name = name, type = type, selection_box = box(w, h), collision_box = box(w - 0.2, h - 0.2),
    map_color = { r = 0.5, g = 0.5, b = 0.5, a = 1 }, friendly_map_color = { r = 0.2, g = 0.6, b = 0.9, a = 1 },
    tile_width = math.ceil(w), tile_height = math.ceil(h),
    mineable_properties = { minable = true, mining_time = 0.5, products = { { type = "item", name = name, amount = 1 } } },
    infinite_resource = false, mining_speed = nil, crafting_categories = nil,
    unit_numbered = true, rotatable = false, build_grid_size = 1,
    items_to_place_this = { { name = name, count = 1 } },
    max_health = 100, selection_priority = 50, selectable_in_game = true,
    allow_passengers = true, -- (LuaEntityPrototype: vehicles only; drivers too)
    hide_resistances = true, max_belt_stack_size = 1, localised_name = { "entity-name." .. name },
  }
  for k, v in pairs(extra or {}) do
    p[k] = v
  end
  as_products(p.mineable_properties and p.mineable_properties.products)
  return p
end

local entity_protos = {
  character = entity_proto("character", "character", 0.4, 0.4, { mining_speed = 0.5, crafting_categories = { crafting = true },
    resource_categories = { ["basic-solid"] = true }, -- (its mining_categories)
    enter_vehicle_distance = 3 }),
  ["transport-belt"] = entity_proto("transport-belt", "transport-belt", 1, 1, { rotatable = true, fast_replaceable_group = "transport-belt" }),
  ["fast-transport-belt"] = entity_proto("fast-transport-belt", "transport-belt", 1, 1, { rotatable = true, fast_replaceable_group = "transport-belt" }),
  ["straight-rail"] = entity_proto("straight-rail", "straight-rail", 2, 2, { rotatable = true, build_grid_size = 2 }),
  -- (Belts, undergrounds and splitters fast-replace each other: one group, as in the game's data.)
  ["underground-belt"] = entity_proto("underground-belt", "underground-belt", 1, 1, { rotatable = true, max_underground_distance = 5,
    fast_replaceable_group = "transport-belt" }),
  ["assembling-machine-1"] = entity_proto("assembling-machine-1", "assembling-machine", 3, 3, {
    crafting_categories = { crafting = true, ["basic-crafting"] = true, ["advanced-crafting"] = true },
    get_crafting_speed = function() return 0.5 end,
  }),
  ["stone-furnace"] = entity_proto("stone-furnace", "furnace", 2, 2, { crafting_categories = { smelting = true },
    get_crafting_speed = function() return 1 end,
    energy_usage = 1500, get_max_energy_usage = function() return 1500 end }),
  ["wooden-chest"] = entity_proto("wooden-chest", "container", 1, 1),
  lab = entity_proto("lab", "lab", 3, 3, { lab_inputs = { "automation-science-pack", "logistic-science-pack" },
    researching_speed = 1, energy_usage = 1000, get_max_energy_usage = function() return 1000 end }),
  -- (A drill: belt_sim.lua's actors; its drop spot and mining progress set by the harness.)
  ["burner-mining-drill"] = entity_proto("burner-mining-drill", "mining-drill", 2, 2, { rotatable = true, mining_speed = 0.25,
    resource_categories = { ["basic-solid"] = true }, require_resources_to_place = true,
    energy_usage = 2500, get_max_energy_usage = function() return 2500 end }),
  inserter = entity_proto("inserter", "inserter", 1, 1, { rotatable = true,
    inserter_pickup_position = { x = 0, y = -1 }, inserter_drop_position = { x = 0, y = 1.2 },
    get_inserter_rotation_speed = function() return 0.014 end, get_inserter_extension_speed = function() return 0.035 end }),
  ["fast-inserter"] = entity_proto("fast-inserter", "inserter", 1, 1, { rotatable = true, bulk = false, filter_count = 5,
    inserter_pickup_position = { 0, -1 }, inserter_drop_position = { 0, 1.2 },
    get_inserter_rotation_speed = function() return 0.04 end, get_inserter_extension_speed = function() return 0.1 end }),
  ["bulk-inserter"] = entity_proto("bulk-inserter", "inserter", 1, 1, { rotatable = true, bulk = true, filter_count = 5,
    inserter_pickup_position = { 0, -1 }, inserter_drop_position = { 0, 1.2 },
    get_inserter_rotation_speed = function() return 0.04 end, get_inserter_extension_speed = function() return 0.1 end }),
  ["stack-inserter"] = entity_proto("stack-inserter", "inserter", 1, 1, { rotatable = true, bulk = true, filter_count = 5,
    max_belt_stack_size = 4,
    inserter_pickup_position = { 0, -1 }, inserter_drop_position = { 0, 1.2 },
    get_inserter_rotation_speed = function() return 0.04 end, get_inserter_extension_speed = function() return 0.1 end }),
  -- 2.x lists each pipe connection's position for all four directions (north first).
  ["offshore-pump"] = entity_proto("offshore-pump", "offshore-pump", 1, 2, { rotatable = true,
    pumping_speed = 20, get_pumping_speed = function() return 20 end,
    fluidbox_prototypes = { { pipe_connections = { { connection_type = "normal", flow_direction = "output", direction = 0,
      positions = { { x = 0, y = -0.5 }, { x = 0.5, y = 0 }, { x = 0, y = 0.5 }, { x = -0.5, y = 0 } } } } } } }),
  -- A boiler with fluid boxes and no fuel inventory (heat source): it opens with no inventory.
  ["heat-exchanger"] = entity_proto("heat-exchanger", "boiler", 3, 2, { rotatable = true,
    heat_energy_source_prototype = { max_temperature = 1000, min_working_temperature = 500, minimum_glow_temperature = 350 },
    fluidbox_prototypes = { { pipe_connections = {} }, { pipe_connections = {} } } }),
  -- A burner boiler (ui_actions.lua's fast transfer): a fuel slot and a burnt result inventory of no slots.
  boiler = entity_proto("boiler", "boiler", 3, 2, { rotatable = true,
    fluidbox_prototypes = { { pipe_connections = {} }, { pipe_connections = {} } } }),
  splitter = entity_proto("splitter", "splitter", 2, 1, { rotatable = true, fast_replaceable_group = "transport-belt" }),
  ["power-switch"] = entity_proto("power-switch", "power-switch", 2, 2),
  gate = entity_proto("gate", "gate", 1, 1),
  ["gun-turret"] = entity_proto("gun-turret", "ammo-turret", 2, 2),
  ["small-lamp"] = entity_proto("small-lamp", "lamp", 1, 1),
  ["display-panel"] = entity_proto("display-panel", "display-panel", 1, 1, { rotatable = true }),
  ["programmable-speaker"] = entity_proto("programmable-speaker", "programmable-speaker", 1, 1, { max_polyphony = 10,
    instruments = { { name = "alarms", notes = { "alarm-1", "alarm-2" } }, { name = "piano", notes = { "F3", "F#3", "G3" } } } }),
  pipe = entity_proto("pipe", "pipe", 1, 1, { fast_replaceable_group = "pipe" }),
  ["infinity-pipe"] = entity_proto("infinity-pipe", "infinity-pipe", 1, 1, { fast_replaceable_group = "pipe", gui_mode = "admins" }),
  pump = entity_proto("pump", "pump", 1, 2, { rotatable = true, pumping_speed = 20, get_pumping_speed = function() return 20 end }),
  ["steam-engine"] = entity_proto("steam-engine", "generator", 3, 5, { rotatable = true,
    max_power_output = 15000, get_max_power_output = function() return 15000 end,
    fluidbox_prototypes = { { pipe_connections = {} } } }),
  ["solar-panel"] = entity_proto("solar-panel", "solar-panel", 3, 3, {
    max_power_output = 1000, get_max_power_output = function() return 1000 end }),
  -- (M2) Its direction is its pipe connection; the underground one is behind it, up to 10 tiles, to one facing back.
  ["pipe-to-ground"] = entity_proto("pipe-to-ground", "pipe-to-ground", 1, 1, { rotatable = true, fast_replaceable_group = "pipe",
    fluidbox_prototypes = { { pipe_connections = { { connection_type = "normal", flow_direction = "input-output", direction = 0 },
      { connection_type = "underground", flow_direction = "input-output", direction = 8, max_underground_distance = 10 } } } } }),
  ["arithmetic-combinator"] = entity_proto("arithmetic-combinator", "arithmetic-combinator", 1, 2, { rotatable = true }),
  ["land-mine"] = entity_proto("land-mine", "land-mine", 1, 1, { timeout = 120 }),
  ["constant-combinator"] = entity_proto("constant-combinator", "constant-combinator", 1, 1, { rotatable = true }),
  ["entity-ghost"] = entity_proto("entity-ghost", "entity-ghost", 1, 1),
  ["tile-ghost"] = entity_proto("tile-ghost", "tile-ghost", 1, 1),
  -- The rail planner's pieces (2.x) and the elevated rails' supports.
  ["half-diagonal-rail"] = entity_proto("half-diagonal-rail", "half-diagonal-rail", 2, 2, { rotatable = true }),
  ["curved-rail-a"] = entity_proto("curved-rail-a", "curved-rail-a", 2, 2, { rotatable = true }),
  ["elevated-straight-rail"] = entity_proto("elevated-straight-rail", "elevated-straight-rail", 2, 2, { rotatable = true }),
  ["rail-support"] = entity_proto("rail-support", "rail-support", 2, 2, { rotatable = true }),
  -- 2.x reads the supply area and wire reach through methods (they depend on quality).
  ["small-electric-pole"] = entity_proto("small-electric-pole", "electric-pole", 1, 1, {
    get_max_wire_distance = function() return 7.5 end, get_supply_area_distance = function() return 2.5 end,
  }),
  ["big-electric-pole"] = entity_proto("big-electric-pole", "electric-pole", 2, 2, {
    get_max_wire_distance = function() return 32 end, get_supply_area_distance = function() return 2 end,
  }),
  ["gun-turret"] = entity_proto("gun-turret", "ammo-turret", 2, 2, { attack_parameters = { range = 18, cooldown = 6,
    min_range = 0, damage_modifier = 1, ammo_categories = { "bullet" } } }),
  roboport = entity_proto("roboport", "roboport", 4, 4, { logistic_radius = 25, construction_radius = 55,
    recharge_minimum = 40000000 }),
  ["rail-signal"] = entity_proto("rail-signal", "rail-signal", 1, 1, { rotatable = true }),
  ["rail-chain-signal"] = entity_proto("rail-chain-signal", "rail-chain-signal", 1, 1, { rotatable = true }),
  accumulator = entity_proto("accumulator", "accumulator", 2, 2),
  ["construction-robot"] = entity_proto("construction-robot", "construction-robot", 0.5, 0.5, {
    speed = 0.06, energy_per_move = 5000, energy_per_tick = 50,
    speed_multiplier_when_out_of_energy = 0.2, min_to_charge = 0.2, max_to_charge = 0.95,
    max_energy = 3000000,
    get_max_energy = function(q) return 3000000 end,
  }),
  ["tree-01"] = entity_proto("tree-01", "tree", 1, 1, {
    unit_numbered = false, tree_color_count = 8, localised_name = { "entity-name.tree" }, autoplace_specification = { control = "trees", default_enabled = true },
    mineable_properties = { minable = true, mining_time = 0.3, products = { { type = "item", name = "wood", amount = 4 } } },
  }),
  -- A tree's name is not its inner name's text (localised_name), and Factoriopedia shows its red kind on its own page.
  ["tree-02-red"] = entity_proto("tree-02-red", "tree", 1, 1, {
    unit_numbered = false, localised_name = { "entity-name.tree-red" }, autoplace_specification = { control = "trees", default_enabled = true },
    factoriopedia_alternative = { name = "tree-01" },
    mineable_properties = { minable = true, mining_time = 0.5, products = { { type = "item", name = "wood", amount = 4 } } },
  }),
  ["huge-rock"] = entity_proto("huge-rock", "simple-entity", 3, 3, {
    unit_numbered = false,
    mineable_properties = { minable = true, mining_time = 3, products = {
      { type = "item", name = "stone", amount_min = 24, amount_max = 50 }, { type = "item", name = "coal", amount_min = 24, amount_max = 50 } } },
  }),
  ["iron-ore"] = entity_proto("iron-ore", "resource", 1, 1, {
    unit_numbered = false, collision_box = box(0.2, 0.2),
    mineable_properties = { minable = true, mining_time = 1, products = { { type = "item", name = "iron-ore", amount = 1 } } },
    resource_category = "basic-solid", resource_patch_search_radius = 3, normal_resource_amount = 1, minimum_resource_amount = 0,
  }),
  -- One the character can't mine, only the big mining drill (Space Age: its category isn't in `mining_categories`).
  ["tungsten-ore"] = entity_proto("tungsten-ore", "resource", 1, 1, {
    unit_numbered = false, collision_box = box(0.2, 0.2),
    mineable_properties = { minable = true, mining_time = 5, products = { { type = "item", name = "tungsten-ore", amount = 1 } } },
    resource_category = "hard-solid", resource_patch_search_radius = 3, normal_resource_amount = 1, minimum_resource_amount = 0,
  }),
  -- A resource that needs fluid to be mined (2.1's uranium ore: sulfuric acid), so a drill over it takes fluid in.
  ["uranium-ore"] = entity_proto("uranium-ore", "resource", 1, 1, {
    unit_numbered = false, collision_box = box(0.2, 0.2),
    mineable_properties = { minable = true, mining_time = 2, required_fluid = "sulfuric-acid", fluid_amount = 10,
      products = { { type = "item", name = "uranium-ore", amount = 1 } } },
    resource_category = "basic-solid", resource_patch_search_radius = 3, normal_resource_amount = 1, minimum_resource_amount = 0,
  }),
  -- 2.1's electric drill: its mining area 2.49 tiles about its centre (the wet drill over uranium ore).
  ["electric-mining-drill"] = entity_proto("electric-mining-drill", "mining-drill", 3, 3, { rotatable = true, mining_speed = 0.5,
    mining_drill_radius = 2.49, resource_categories = { ["basic-solid"] = true }, require_resources_to_place = true,
    energy_usage = 1500, get_max_energy_usage = function() return 1500 end,
    -- Its fluid input (2.1.24 reads its production_type "none"; no pipe connections here, so no `fb` is sent).
    fluidbox_prototypes = { { production_type = "none", pipe_connections = {} } } }),
  -- An infinite resource giving fluid (L6, L8): 2.1's crude oil, its well three by three.
  ["crude-oil"] = entity_proto("crude-oil", "resource", 3, 3, {
    unit_numbered = false, infinite_resource = true,
    mineable_properties = { minable = true, mining_time = 1, products = { { type = "fluid", name = "crude-oil", amount = 10 } } },
    resource_category = "basic-fluid", resource_patch_search_radius = 12, normal_resource_amount = 300000, minimum_resource_amount = 60000,
  }),
  -- 2.1.24's pumpjack: an output only, at the north-east tile northwards facing north (L8).
  pumpjack = entity_proto("pumpjack", "mining-drill", 3, 3, { rotatable = true, mining_speed = 1,
    mining_drill_radius = 0.49, vector_to_place_result = { x = 0, y = 0 }, resource_categories = { ["basic-fluid"] = true },
    require_resources_to_place = true,
    fluidbox_prototypes = { { pipe_connections = { { connection_type = "normal", flow_direction = "output", direction = 0,
      positions = { { x = 1, y = -1 }, { x = 1, y = 1 }, { x = -1, y = 1 }, { x = -1, y = -1 } } } } } } }),
  ["small-biter"] = entity_proto("small-biter", "unit", 0.5, 0.5, { attack_parameters = { range = 0.5 },
    vision_distance = 30 }),
  -- Harness only (no such unit in the game): a unit that sees 12 tiles, for enemy_sight's per-prototype vision.
  ["f3d-test-short-sighted"] = entity_proto("f3d-test-short-sighted", "unit", 0.5, 0.5, { attack_parameters = { range = 0.5 },
    vision_distance = 12 }),
  -- What weapons fire: none of these has a unit_number.
  ["shotgun-pellet"] = entity_proto("shotgun-pellet", "projectile", 0.2, 0.5, { unit_numbered = false }),
  grenade = entity_proto("grenade", "projectile", 0.2, 0.5, { unit_numbered = false }),
  ["rocket"] = entity_proto("rocket", "projectile", 0.2, 0.5, { unit_numbered = false,
    attack_result = { { type = "direct", action_delivery = { { type = "instant", target_effects = {
      { type = "create-entity", entity_name = "explosion" }, { type = "damage", damage = { amount = 200, type = "explosion" } } } } } } } }),
  ["artillery-projectile"] = entity_proto("artillery-projectile", "artillery-projectile", 0, 0, { unit_numbered = false }),
  ["handheld-flamethrower-fire-stream"] = entity_proto("handheld-flamethrower-fire-stream", "stream", 0, 0, { unit_numbered = false }),
  ["chain-tesla-gun-beam-start"] = entity_proto("chain-tesla-gun-beam-start", "beam", 0, 0, { unit_numbered = false }),
  ["grenade-explosion"] = entity_proto("grenade-explosion", "explosion", 0, 0, { unit_numbered = false }),
  ["fire-flame"] = entity_proto("fire-flame", "fire", 0, 0, { unit_numbered = false, tree_dying_factor = 0 }),
  ["fire-flame-on-tree"] = entity_proto("fire-flame-on-tree", "fire", 0, 0, { unit_numbered = false, tree_dying_factor = 0.8 }),
  ["fire-sticker"] = entity_proto("fire-sticker", "sticker", 0, 0, { unit_numbered = false }),
  ["slowdown-sticker"] = entity_proto("slowdown-sticker", "sticker", 0, 0, { unit_numbered = false }),
  ["poison-cloud"] = entity_proto("poison-cloud", "smoke-with-trigger", 0, 0, { unit_numbered = false }),
  ["small-spitter"] = entity_proto("small-spitter", "unit", 0.5, 0.5, { attack_parameters = { range = 13 } }),
  ["small-worm-turret"] = entity_proto("small-worm-turret", "turret", 1.4, 1.4, { turret_range = 25, turret_prepare_range = 33 }),
  car = entity_proto("car", "car", 2, 3),
  locomotive = entity_proto("locomotive", "locomotive", 2, 6, { fast_replaceable_group = "locomotive" }),
  explosion = entity_proto("explosion", "explosion", 1, 1),
  ["item-on-ground"] = entity_proto("item-on-ground", "item-entity", 0.3, 0.3, { unit_numbered = false }),
  ["stone-wall"] = entity_proto("stone-wall", "wall", 1, 1, { hide_resistances = false }),
  ["cargo-wagon"] = entity_proto("cargo-wagon", "cargo-wagon", 2, 6, { fast_replaceable_group = "cargo-wagon" }),
  ["fluid-wagon"] = entity_proto("fluid-wagon", "fluid-wagon", 2, 6, { fast_replaceable_group = "fluid-wagon" }),
  -- (2.1: a method with the quality; the attribute of 2.0 is gone.)
  radar = entity_proto("radar", "radar", 3, 3, { get_max_distance_of_nearby_sector_revealed = function(quality) return 3 end }),
  spidertron = entity_proto("spidertron", "spider-vehicle", 3, 3, { chunk_exploration_radius = 3 }),
  -- B2: an artillery turret's range is its gun's; a flamethrower turret has a hole in its range and a cone it aims over.
  ["artillery-turret"] = entity_proto("artillery-turret", "artillery-turret", 3, 3, {
    guns = { ["artillery-wagon-cannon"] = { name = "artillery-wagon-cannon", attack_parameters = { range = 224, min_range = 32 } } }, manual_range_modifier = 2.5 }),
  -- Q3x: the laser turret's own shot is a beam whose damage is the beam entity's attack result (base data).
  ["laser-turret"] = entity_proto("laser-turret", "electric-turret", 2, 2, { attack_parameters = { range = 24, cooldown = 40,
    damage_modifier = 2, ammo_categories = { "laser" }, ammo_type = { action = { { type = "direct", action_delivery = {
      { type = "beam", beam = "laser-beam", duration = 40, max_length = 24 } } } } } } }),
  ["laser-beam"] = entity_proto("laser-beam", "beam", 0, 0, { unit_numbered = false, damage_interval = 20,
    attack_result = { { type = "direct", action_delivery = { { type = "instant", target_effects = {
      { type = "damage", damage = { amount = 10, type = "laser" }, show_in_tooltip = true } } } } } } }),
  ["flamethrower-turret"] = entity_proto("flamethrower-turret", "fluid-turret", 2, 3, { turret_base_has_direction = true,
    attack_parameters = { range = 30, min_range = 6, turn_range = 1 / 3 } }),
  tank = entity_proto("tank", "car", 3, 4),
  -- 2.1's storage tank: four connections at two corners (base data: north and west at {-1, -1}, east and south at {1, 1}).
  ["storage-tank"] = entity_proto("storage-tank", "storage-tank", 3, 3, { rotatable = true,
    fluidbox_prototypes = { { pipe_connections = {
      { connection_type = "normal", flow_direction = "input-output", direction = 0, positions = { { x = -1, y = -1 }, { x = 1, y = -1 }, { x = 1, y = 1 }, { x = -1, y = 1 } } },
      { connection_type = "normal", flow_direction = "input-output", direction = 4, positions = { { x = 1, y = 1 }, { x = -1, y = 1 }, { x = -1, y = -1 }, { x = 1, y = -1 } } },
      { connection_type = "normal", flow_direction = "input-output", direction = 8, positions = { { x = 1, y = 1 }, { x = -1, y = 1 }, { x = -1, y = -1 }, { x = 1, y = -1 } } },
      { connection_type = "normal", flow_direction = "input-output", direction = 12, positions = { { x = -1, y = -1 }, { x = 1, y = -1 }, { x = 1, y = 1 }, { x = -1, y = 1 } } } } } } }),
  ["heat-pipe"] = entity_proto("heat-pipe", "heat-pipe", 1, 1),
  ["requester-chest"] = entity_proto("requester-chest", "logistic-container", 1, 1, { logistic_mode = "requester" }),
  ["storage-chest"] = entity_proto("storage-chest", "logistic-container", 1, 1, { logistic_mode = "storage" }),
  ["logistic-robot"] = entity_proto("logistic-robot", "logistic-robot", 0.5, 0.5, {
    speed = 0.05, energy_per_move = 5000, energy_per_tick = 50,
    speed_multiplier_when_out_of_energy = 0.2, min_to_charge = 0.2, max_to_charge = 0.95,
    max_energy = 1500000,
    get_max_energy = function(q) return 1500000 end,
  }),
  -- Space Age: Vulcanus, Fulgora, Gleba, Aquilo, travel.
  ["small-demolisher"] = entity_proto("small-demolisher", "segmented-unit", 6, 6),
  ["small-demolisher-segment"] = entity_proto("small-demolisher-segment", "segment", 5, 5, { unit_numbered = false }),
  -- A lightning entity stands where its bolt starts: source_offset above where it strikes, give
  -- or take half of source_variance (Fulgora's values, as 2.1.23 reads them).
  lightning = entity_proto("lightning", "lightning", 1, 1, { unit_numbered = false,
    source_offset = { 0, -25 }, source_variance = { 30, 6 } }),
  ["lightning-rod"] = entity_proto("lightning-rod", "lightning-attractor", 1, 1),
  ["yumako-tree"] = entity_proto("yumako-tree", "plant", 1, 1, { growth_ticks = 600 }),
  ["agricultural-tower"] = entity_proto("agricultural-tower", "agricultural-tower", 3, 3),
  -- A pentapod's five legs are spider-leg entities standing on its feet, made right after the
  -- body (so with the next unit numbers, as in 2.1.23); it has no get_spider_legs.
  ["small-stomper-pentapod"] = entity_proto("small-stomper-pentapod", "spider-unit", 2, 2, { spider_engine = { legs = {
    { leg = "small-stomper-pentapod-leg", ground_position = { -3.7, -5.1 } }, { leg = "small-stomper-pentapod-leg", ground_position = { -6, 1.9 } },
    { leg = "small-stomper-pentapod-leg", ground_position = { 0, 6.3 } }, { leg = "small-stomper-pentapod-leg", ground_position = { 6, 1.9 } },
    { leg = "small-stomper-pentapod-leg", ground_position = { 3.7, -5.1 } },
  } } }),
  ["small-stomper-pentapod-leg"] = entity_proto("small-stomper-pentapod-leg", "spider-leg", 0.5, 0.5),
  ["biter-spawner"] = entity_proto("biter-spawner", "unit-spawner", 5, 5),
  ["gleba-spawner"] = entity_proto("gleba-spawner", "unit-spawner", 5, 5),
  fish = entity_proto("fish", "fish", 1, 1, { unit_numbered = false }),
  ["heating-tower"] = entity_proto("heating-tower", "reactor", 3, 3, { heating_radius = 12, heat_buffer_prototype = { max_temperature = 1000,
    connections = { { position = { x = 0, y = -1 }, direction = 0 }, { position = { x = 1, y = 0 }, direction = 4 },
      { position = { x = 0, y = 1 }, direction = 8 }, { position = { x = -1, y = 0 }, direction = 12 } }, minimum_glow_temperature = 50 } }),
  ["nuclear-reactor"] = entity_proto("nuclear-reactor", "reactor", 5, 5, { heat_buffer_prototype = { max_temperature = 1000, minimum_glow_temperature = 350 } }),
  ["cargo-pod"] = entity_proto("cargo-pod", "cargo-pod", 2, 2),
  ["train-stop"] = entity_proto("train-stop", "train-stop", 2, 2, { rotatable = true }),
  cliff = entity_proto("cliff", "cliff", 3, 3, { unit_numbered = false }),
  ["space-platform-hub"] = entity_proto("space-platform-hub", "space-platform-hub", 8, 8),
  -- 2.1.23's prototype reads these; collection_radius throws there ("doesn't contain key").
  ["asteroid-collector"] = entity_proto("asteroid-collector", "asteroid-collector", 3, 3, { rotatable = true,
    arm_count_base = 1, arm_count_quality_scaling = 1, arm_speed_base = 0.2, arm_speed_quality_scaling = 0.05,
    collection_box_offset = 5, unpowered_arm_speed_scale = 0.3 }),
  ["rocket-silo"] = entity_proto("rocket-silo", "rocket-silo", 9, 9, { rocket_parts_required = 50,
    launch_to_space_platforms = true,  -- (Space Age's; nil in the base game)
    crafting_categories = { ["rocket-building"] = true }, crafting_speed = 1,
    energy_usage = 4166.67, get_max_energy_usage = function() return 4166.67 end }),
  -- The rocket waiting in a silo has no unit number (2.1.23).
  ["rocket-silo-rocket"] = entity_proto("rocket-silo-rocket", "rocket-silo-rocket", 3, 9, { unit_numbered = false }),
  ["cargo-landing-pad"] = entity_proto("cargo-landing-pad", "cargo-landing-pad", 8, 8,
    { get_max_distance_of_nearby_sector_revealed = function(quality) return 4 end }),
  ["cargo-bay"] = entity_proto("cargo-bay", "cargo-bay", 4, 4),
  -- Needs gravity (as most of Nauvis' buildings do), so it can't go on a platform.
  ["burner-inserter"] = entity_proto("burner-inserter", "inserter", 1, 1, {
    surface_conditions = { { property = "gravity", min = 0.1, max = 1e300 } },
  }),
  ["medium-metallic-asteroid"] = entity_proto("medium-metallic-asteroid", "asteroid", 2, 2),
  -- What a building waits for (modules.lua): no unit number, made with a target and `modules`.
  ["item-request-proxy"] = entity_proto("item-request-proxy", "item-request-proxy", 1, 1, { unit_numbered = false }),
}
-- A beacon (G12): its two module slots and how much of their effect it hands on.
entity_protos.beacon = entity_proto("beacon", "beacon", 3, 3, { distribution_effectivity = 1.5,
  get_supply_area_distance = function() return 3 end })
-- Module slots (LuaEntityPrototype.module_inventory_size, allowed_effects; nil = every category).
for _, n in pairs({ "assembling-machine-1", "lab", "beacon" }) do
  entity_protos[n].module_inventory_size = 2
  entity_protos[n].allowed_effects = { speed = true, productivity = n == "assembling-machine-1", consumption = true, pollution = true, quality = true }
end
-- Where Alt-mode draws an entity's icons (alt_mode.lua, K1, K2): every prototype's
-- icon_draw_specification (the game gives each one; the default {0, 0}, 1 stays out of eprops) and
-- icons_positioning, read back with every field filled in as 2.1 does: Space Age's lab and the
-- beacon's; the assembler has none, so Factorio's defaults. Vectors both ways the game writes them.
for _, p in pairs(entity_protos) do
  p.icon_draw_specification = { shift = { x = 0, y = 0 }, scale = 1, scale_for_many = 1, render_layer = "entity-info-icon" }
end
entity_protos["assembling-machine-1"].icon_draw_specification.shift = { x = 0, y = -0.3 }
entity_protos["wooden-chest"].icon_draw_specification.scale = 0.7
entity_protos.lab.icons_positioning = {
  { inventory_index = defines.inventory.lab_modules, shift = { x = 0, y = 0.9 }, scale = 0.5, max_icons_per_row = 4,
    max_icon_rows = 2, separation_multiplier = 1.1, multi_row_initial_height_modifier = -0.1 },
  { inventory_index = defines.inventory.lab_input, shift = { 0, 0 }, scale = 0.5, max_icons_per_row = 6,
    max_icon_rows = 2, separation_multiplier = 1 / 1.1, multi_row_initial_height_modifier = -0.1 },
}
entity_protos.beacon.icons_positioning = {
  { inventory_index = defines.inventory.beacon_modules, shift = { x = 0, y = 0 }, scale = 0.5, max_icons_per_row = 2,
    max_icon_rows = 2, separation_multiplier = 1.1, multi_row_initial_height_modifier = -0.3 },
}
-- 2.1's gun turret lists its ammo and its locomotive its fuel (read in real 2.1.24, K1's leftover).
entity_protos["gun-turret"].icons_positioning = {
  { inventory_index = defines.inventory.turret_ammo, shift = { 0, -0.25 }, scale = 0.5, max_icons_per_row = 2,
    max_icon_rows = 1, separation_multiplier = 1.1, multi_row_initial_height_modifier = -0.1 },
}
entity_protos.locomotive.icons_positioning = {
  { inventory_index = defines.inventory.fuel, shift = { 0, 0.3 }, scale = 0.5, max_icons_per_row = 3,
    max_icon_rows = 4, separation_multiplier = 1.1, multi_row_initial_height_modifier = -0.1 },
}
-- What an assembler draws (H20's entity info): 75 kW at most (joules a tick, by quality) and a
-- 2.5 kW drain; consumers' electric sources have an input priority.
entity_protos["assembling-machine-1"].energy_usage = 1250
entity_protos["assembling-machine-1"].get_max_energy_usage = function(quality)
  assert(quality == nil or type(quality) == "table" or type(quality) == "string", "get_max_energy_usage(quality?)")
  return 1250
end
entity_protos["assembling-machine-1"].electric_energy_source_prototype = { usage_priority = "secondary-input", drain = 2500 / 60,
  buffer_capacity = 1000, render_no_power_icon = true, render_no_network_icon = true,
  emissions_per_joule = { pollution = 4 / (1250 * 3600) } }
-- What stands on tiles (tiles the entity's layers hit are where it can't be built, e.g. empty space).
-- The character's, as 2.1's: its player layer is what water tiles stop.
entity_protos.character.collision_mask = { layers = { player = true, train = true, consider_tile_transitions = true } }
for _, n in pairs({ "wooden-chest", "assembling-machine-1", "burner-inserter" }) do
  entity_protos[n].collision_mask = { layers = { object = true, item = true, player = true, water_tile = true } }
end
-- Like most real prototypes, the wall has no map colour of its own: the map uses its type's.
entity_protos["stone-wall"].map_color = nil
entity_protos["stone-wall"].repair_speed_modifier = 2 -- as 2.1's: a repair pack mends walls twice as fast
entity_protos["stone-wall"].friendly_map_color = nil

local decorative_protos = {}
for _, n in pairs({ "green-carpet-grass", "brown-asterisk", "small-rock" }) do
  decorative_protos[n] = strict("LuaDecorativePrototype", { name = n })
end

local tile_protos = {
  ["grass-1"] = { name = "grass-1", map_color = { r = 0.2, g = 0.5, b = 0.1, a = 1 } },
  water = { name = "water", map_color = { r = 0.1, g = 0.2, b = 0.6, a = 1 } },
  concrete = { name = "concrete", map_color = { r = 0.4, g = 0.4, b = 0.4, a = 1 } },
  ["stone-path"] = { name = "stone-path", map_color = { r = 0.4, g = 0.38, b = 0.35, a = 1 } },
  ["space-platform-foundation"] = { name = "space-platform-foundation", map_color = { r = 0.3, g = 0.3, b = 0.32, a = 1 } },
  ["empty-space"] = { name = "empty-space", map_color = { r = 0, g = 0, b = 0, a = 1 } },
  lava = { name = "lava", map_color = { r = 0.6, g = 0.2, b = 0.1, a = 1 } },
}
tile_protos.water.fluid = { name = "water" }
-- What tile building reads (LuaTilePrototype): collision layers, mining, foundation.
for name, t in pairs(tile_protos) do
  t.collision_mask = { layers = name == "water" and { water_tile = true, player = true }
    or name == "lava" and { lava_tile = true, water_tile = true, player = true, item = true, object = true }
    or name == "empty-space" and { empty_space = true, object = true, item = true, player = true, water_tile = true }
    or { ground_tile = true } }
  local placed = name == "concrete" or name == "stone-path"
  t.mineable_properties = { minable = placed, products = placed and { { type = "item", name = name == "concrete" and "concrete" or "stone-brick", amount = 1 } } or nil }
  t.is_foundation = false
  t.localised_name = { "tile-name." .. name }
  -- Vulcanus's lava burns up what is dropped on it, with a puff (space-age's tiles-vulcanus.lua).
  t.destroys_dropped_items = name == "lava"
  t.default_destroyed_dropped_item_trigger = name == "lava" and { { type = "direct", action_delivery = { { type = "instant",
    source_effects = { { type = "create-trivial-smoke", smoke_name = "smoke" } } } } } } or {}
  t.items_to_place_this = placed and { { name = name == "concrete" and "concrete" or "stone-brick", count = 1 } } or {}
  strict_but("LuaTilePrototype", { fluid = true }, t)
end

local item_protos = {}
for _, n in pairs({ "transport-belt", "fast-transport-belt", "underground-belt", "assembling-machine-1", "stone-furnace", "locomotive", "splitter",
    "pipe", "pipe-to-ground", "rail-signal", "gun-turret", "laser-turret", "flamethrower-turret", "artillery-turret" }) do
  item_protos[n] = { name = n, place_result = entity_protos[n] }
end
-- 2.x: the rail item is a rail planner; its place_result is empty and `rails` lists what it builds.
for _, n in pairs({ "blueprint", "deconstruction-planner", "upgrade-planner", "blueprint-book" }) do
  item_protos[n] = { name = n, place_result = nil }
end
item_protos["wooden-chest"] = { name = "wooden-chest", place_result = entity_protos["wooden-chest"] }
-- Modules (LuaItemPrototype.type, category, module_effects as 2.x's plain numbers).
item_protos["speed-module"] = { name = "speed-module", type = "module", category = "speed", tier = 1, place_result = nil,
  module_effects = { speed = 0.2, consumption = 0.5, quality = -0.1 },
  beacon_tint = { { r = 0.441, g = 0.714, b = 1, a = 1 }, { r = 0.388, g = 0.976, b = 1, a = 1 } } }
item_protos["speed-module"].get_module_effects = function(quality)
  assert(type(quality) == "string", "get_module_effects expects a quality name")
  return item_protos["speed-module"].module_effects
end
item_protos["productivity-module"] = { name = "productivity-module", type = "module", category = "productivity", tier = 1,
  place_result = nil, module_effects = { productivity = 0.04, speed = -0.05, consumption = 0.4, pollution = 0.05 } }
item_protos.rail = { name = "rail", place_result = nil, rails = { entity_protos["straight-rail"], entity_protos["half-diagonal-rail"],
  entity_protos["curved-rail-a"], entity_protos["elevated-straight-rail"] }, support = entity_protos["rail-support"] }
for _, n in pairs({ "straight-rail", "elevated-straight-rail" }) do
  entity_protos[n].items_to_place_this = { { name = "rail", count = 1 } }
end
entity_protos["half-diagonal-rail"].items_to_place_this = { { name = "rail", count = 2 } }
entity_protos["curved-rail-a"].items_to_place_this = { { name = "rail", count = 3 } }
entity_protos["rail-support"].items_to_place_this = { { name = "rail-support", count = 1 } }
item_protos["rail-support"] = { name = "rail-support", place_result = entity_protos["rail-support"] }
entity_protos["transport-belt"].related_underground_belt = entity_protos["underground-belt"]
entity_protos["underground-belt"].items_to_place_this = { { name = "underground-belt", count = 1 } }
-- Tiles (place_as_tile_result: a tile that can't go where the condition's layers are) and capsules.
-- Both are plain tables in the game (PlaceAsTileResult, CapsuleAction), so missing keys read nil.
for item, tile in pairs({ concrete = "concrete", ["stone-brick"] = "stone-path" }) do
  item_protos[item] = { name = item, place_result = nil, place_as_tile_result = ({
    result = tile_protos[tile], condition_size = 1, condition = { layers = { water_tile = true } }, invert = false, tile_condition = {},
  }) }
end
item_protos.grenade = { name = "grenade", place_result = nil, capsule_action = ({
  type = "throw", attack_parameters = { range = 15, cooldown = 30 }, uses_stack = true }) }
item_protos["cliff-explosives"] = { name = "cliff-explosives", place_result = nil, capsule_action = ({
  type = "destroy-cliffs", attack_parameters = { range = 10, cooldown = 30 }, radius = 1.5, timeout = 0 }) }
item_protos["artillery-targeting-remote"] = { name = "artillery-targeting-remote", place_result = nil, capsule_action = ({
  type = "artillery-remote", flare = "artillery-flare" }) }
item_protos["burner-inserter"] = { name = "burner-inserter", place_result = entity_protos["burner-inserter"] }
-- Ammo named like the projectile it fires, which it doesn't build (issue #2).
item_protos.rocket = { name = "rocket", type = "ammo", place_result = nil, ammo_category = { name = "rocket" },
  -- Q3x: its damage lives in the projectile it names (pedia_dmg_follow).
  get_ammo_type = function()
    return { action = { { type = "direct", action_delivery = { { type = "projectile", projectile = "rocket", starting_speed = 0.1 } } } } }
  end }
item_protos["artillery-shell"] = { name = "artillery-shell", type = "ammo", place_result = nil }
entity_protos["burner-inserter"].items_to_place_this = { { name = "burner-inserter", count = 1 } }
-- The electric drill's item builds it (placing one over uranium ore: the "Uranium mining" research's rule).
item_protos["electric-mining-drill"] = { name = "electric-mining-drill", place_result = entity_protos["electric-mining-drill"] }
-- B7: wagons built from the inventory (one over another of its fast-replace group replaces it).
for _, n in pairs({ "cargo-wagon", "fluid-wagon" }) do
  item_protos[n] = { name = n, place_result = entity_protos[n] }
end
for _, n in pairs({ "iron-plate", "copper-plate", "wood", "coal", "pistol", "firearm-magazine", "flamethrower", "flamethrower-ammo", "burner-mining-drill", "iron-ore", "iron-gear-wheel", "advanced-circuit",
  "automation-science-pack", "uranium-fuel-cell", "depleted-uranium-fuel-cell", "space-platform-starter-pack" }) do
  item_protos[n] = { name = n, place_result = nil }
end
item_protos.coal.fuel_value = 4000000
item_protos["uranium-fuel-cell"].fuel_value = 8000000000
item_protos["space-platform-starter-pack"].type = "space-platform-starter-pack"
item_protos["pistol"].type = "gun"
item_protos["pistol"].attack_parameters = { type = "projectile", range = 15, cooldown = 15 }
item_protos["flamethrower"].type = "gun"
item_protos["flamethrower"].attack_parameters = { type = "stream", range = 15, cooldown = 1 }
item_protos["firearm-magazine"].type = "ammo"
item_protos["firearm-magazine"].ammo_category = { name = "bullet" }
item_protos["firearm-magazine"].magazine_size = 10
item_protos["firearm-magazine"].get_ammo_type = function()
  return { action = { { type = "direct", action_delivery = { { type = "instant", target_effects = {
    { type = "create-entity", entity_name = "explosion-hit" }, { type = "damage", damage = { amount = 5, type = "physical" } } } } } } } }
end
item_protos["flamethrower-ammo"].type = "ammo"
item_protos["flamethrower-ammo"].ammo_category = { name = "flamethrower" }
item_protos["flamethrower-ammo"].magazine_size = 100
-- (2.1: LuaItemPrototype has no inventory_size_bonus, only the method, on armour alone; quality adds 30 % a level,
-- rare mech armour 50 -> 80.)
local QUALITY_LEVEL = { normal = 0, uncommon = 1, rare = 2, epic = 3, legendary = 5 }
local function inventory_bonus(slots)
  return function(quality)
    local q = type(quality) == "table" and quality.name or quality or "normal"
    return math.floor(slots * (1 + 0.3 * QUALITY_LEVEL[q]) + 0.5)
  end
end
item_protos["heavy-armor"] = { name = "heavy-armor", type = "armor", place_result = nil, get_inventory_size_bonus = inventory_bonus(0),
  resistances = { fire = { type = "fire", decrease = 0, percent = 0.3 }, physical = { type = "physical", decrease = 6, percent = 0.3 },
    explosion = { type = "explosion", decrease = 20, percent = 0.3 } } }
-- N3: vehicles' guns (LuaEntityPrototype.indexed_guns, in slot order), as in the game's data.
for _, n in pairs({ "vehicle-machine-gun", "tank-machine-gun", "tank-cannon", "tank-flamethrower", "spidertron-rocket-launcher-1",
  "spidertron-rocket-launcher-2", "spidertron-rocket-launcher-3", "spidertron-rocket-launcher-4" }) do
  item_protos[n] = { name = n, type = "gun", place_result = nil }
end
item_protos["tank-flamethrower"].attack_parameters = { type = "stream", range = 13, cooldown = 1 }
entity_protos.car.indexed_guns = { item_protos["vehicle-machine-gun"] }
-- 2.1.24 (read live): the cannon first, then the machine gun and the flamethrower.
entity_protos.tank.indexed_guns = { item_protos["tank-cannon"], item_protos["tank-machine-gun"], item_protos["tank-flamethrower"] }
entity_protos.spidertron.indexed_guns = { item_protos["spidertron-rocket-launcher-1"], item_protos["spidertron-rocket-launcher-2"],
  item_protos["spidertron-rocket-launcher-3"], item_protos["spidertron-rocket-launcher-4"] }

-- Equipment (LuaEquipmentPrototype) and the items that place it.
local equipment_protos = {
  ["energy-shield-equipment"] = { type = "energy-shield-equipment", w = 2, h = 2, max_energy = 120000, max_shield = 50 },
  ["battery-equipment"] = { type = "battery-equipment", w = 1, h = 2, max_energy = 20000000 },
  ["exoskeleton-equipment"] = { type = "movement-bonus-equipment", w = 2, h = 4, max_energy = 400000, movement = 0.3 },
  ["night-vision-equipment"] = { type = "night-vision-equipment", w = 2, h = 2, max_energy = 120000 },
  ["personal-roboport-equipment"] = { type = "roboport-equipment", w = 2, h = 2, max_energy = 35000000 },
}
for name, e in pairs(equipment_protos) do
  e.name = name
  e.shape = { width = e.w, height = e.h }
  item_protos[name] = { name = name, place_result = nil, place_as_equipment_result = strict("LuaEquipmentPrototype",
    { name = name, type = e.type, shape = e.shape }) }
end
item_protos["power-armor"] = { name = "power-armor", place_result = nil, type = "armor", get_inventory_size_bonus = inventory_bonus(20) }
item_protos["repair-pack"] = { name = "repair-pack", place_result = nil, type = "repair-tool" }
-- (K13: 2.1's repair pack, speed 2 and 300 durability; quality multiplies the durability, not the speed,
-- by its level as the wiki lists: 300, 600, 900, 1200, 1800.)
item_protos["repair-pack"].speed = 2
item_protos["repair-pack"].durability = 300
local TOOL_QUALITY = { normal = 1, uncommon = 2, rare = 3, epic = 4, legendary = 6 }
local function tool_durability(name, quality)
  local q = type(quality) == "table" and quality.name or quality or "normal"
  return item_protos[name].durability * (TOOL_QUALITY[q] or 1)
end
item_protos["repair-pack"].get_durability = function(quality) return tool_durability("repair-pack", quality) end
local function is_tool(name)
  local ip = item_protos[name]
  return ip ~= nil and (ip.type == "tool" or ip.type == "repair-tool")
end

local fluid_protos = {
  water = { name = "water", base_color = { r = 0, g = 0.34, b = 0.6, a = 1 } },
  steam = { name = "steam", base_color = { r = 0.5, g = 0.5, b = 0.5, a = 1 } },
}

-- Space locations (LuaSpaceLocationPrototype) and the connections between them.
local space_locations = {}
for _, loc in pairs({ { "nauvis", "planet", 0, -5 }, { "vulcanus", "planet", 8.5, 3 }, { "solar-system-edge", "space-location", 0, 60 } }) do
  -- How the star map draws it (magnitude, draw_orbit, label_orientation); the edge has no orbit.
  -- (map_gen_settings: the API has it of planets alone.)
  space_locations[loc[1]] = strict_but("LuaSpaceLocationPrototype", { asteroid_spawn_definitions = true, map_gen_settings = loc[2] == "planet" }, { name = loc[1], type = loc[2], position = { x = loc[3], y = loc[4] },
    magnitude = loc[1] == "vulcanus" and 1.5 or 1, draw_orbit = loc[1] ~= "solar-system-edge", label_orientation = 0.25,
    -- Only Aquilo's machines need heating (planets.lua's fz skips the scan where this is false); tests may set it.
    entities_require_heating = false,
    -- planet.lua's surface properties: only what a planet names (Nauvis its day of 7 minutes, in ticks); the rest are the
    -- properties' default_value.
    surface_properties = loc[1] == "vulcanus" and { ["day-night-cycle"] = 5400, ["magnetic-field"] = 25, ["solar-power"] = 400,
      pressure = 4000, gravity = 40 } or loc[2] == "planet" and { ["day-night-cycle"] = 25200 } or {},
    -- What the ground holds and which asteroids are over it (LuaSpaceLocationPrototype), some of them.
    map_gen_settings = loc[1] == "nauvis" and { autoplace_controls = { ["iron-ore"] = {}, trees = {} }, autoplace_settings = {
      entity = { treat_missing_as_default = false, settings = { ["iron-ore"] = {}, ["huge-rock"] = {} } },
      tile = { treat_missing_as_default = false, settings = { ["grass-1"] = {}, water = {} } } } } or nil,
    asteroid_spawn_definitions = loc[1] == "vulcanus" and {
      { type = "asteroid-chunk", asteroid = "metallic-asteroid-chunk", probability = 0.0025, speed = 0.02, angle_when_stopped = 1 },
      { type = "asteroid-chunk", asteroid = "oxide-asteroid-chunk", probability = 0, speed = 0.02, angle_when_stopped = 1 },
      { type = "entity", asteroid = "medium-metallic-asteroid", probability = 0.001, speed = 0.02, angle_when_stopped = 1 } } or nil })
end
local function space_group(name, order)
  return strict("LuaGroup", { name = name, order = order })
end
local space_connections = {
  ["nauvis-vulcanus"] = strict("LuaSpaceConnectionPrototype", {
    name = "nauvis-vulcanus", from = space_locations.nauvis, to = space_locations.vulcanus, length = 15000,
    hidden = false, hidden_in_factoriopedia = false, parameter = false, order = "a",
    group = space_group("space", "e"), subgroup = space_group("space-connections", "f"),
    asteroid_spawn_definitions = { { asteroid = "metallic-asteroid-chunk", type = "asteroid-chunk",
      spawn_points = { { probability = 0.01, speed = 0.02, distance = 0.1 }, { probability = 0.02, speed = 0.02, distance = 0.9 } } } },
  }),
  ["nauvis-solar-system-edge"] = strict("LuaSpaceConnectionPrototype", {
    name = "nauvis-solar-system-edge", from = space_locations.nauvis, to = space_locations["solar-system-edge"], length = 100000,
    hidden = false, hidden_in_factoriopedia = false, parameter = false, order = "b",
    group = space_group("space", "e"), subgroup = space_group("space-connections", "f"),
    asteroid_spawn_definitions = { { asteroid = "metallic-asteroid-chunk", type = "asteroid-chunk",
      spawn_points = { { probability = 0.2, speed = 0.05, distance = 0.5 } } } },
  }),
}
local function asteroid_chunk(kind, hide)
  local function group(name, order) -- (LuaGroup, as below)
    return strict("LuaGroup", { name = name, order = order })
  end
  return strict_but("LuaAsteroidChunkPrototype", { factoriopedia_alternative = true }, { name = kind .. "-asteroid-chunk", hidden = false,
    hide_from_signal_gui = hide, hidden_in_factoriopedia = false, parameter = false, order = "a[" .. kind .. "]",
    group = group("space", "e"), subgroup = group("space-material", "e") })
end
local asteroid_chunks = {
  ["metallic-asteroid-chunk"] = asteroid_chunk("metallic", false),
  ["carbonic-asteroid-chunk"] = asteroid_chunk("carbonic", false),
  ["oxide-asteroid-chunk"] = asteroid_chunk("oxide", true),
}
-- Qualities (Space Age): the hidden quality-unknown is left out by the mod. Epic and legendary
-- aren't researched in the fake's force.
local qualities = {}
-- Factoriopedia (pedia.lua) reads order, next_probability, colour and the multiplier too.
for i, n in ipairs({ "normal", "uncommon", "rare", "epic", "legendary", "quality-unknown" }) do
  local level = ({ 0, 1, 2, 3, 5, 0 })[i]
  qualities[n] = strict("LuaQualityPrototype", { name = n, level = level, hidden = n == "quality-unknown",
    order = string.char(96 + i), next_probability = 0.1, color = { r = 1, g = 1, b = 1, a = 1 }, default_multiplier = 1 + 0.3 * level })
end

-- Remnants: corpses buildings leave (LuaEntityPrototype.corpses: name -> prototype). The
-- assembler's are its own; the chest and the lab share small-remnants.
entity_protos["artillery-flare"] = entity_proto("artillery-flare", "artillery-flare", 1, 1, { unit_numbered = false })
entity_protos["linked-belt"] = entity_proto("linked-belt", "linked-belt", 1, 1, { rotatable = true })
entity_protos["lane-splitter"] = entity_proto("lane-splitter", "lane-splitter", 1, 1, { rotatable = true })
-- (sched_loader) A 1x2 loader (type loader): 2 lines of 0.5 tiles, a container end, a filter.
entity_protos["loader"] = entity_proto("loader", "loader", 1, 2, { rotatable = true, filter_count = 5 })
-- The map editor's entities (gui_mode as in the base game's data; the energy interface's can't be read at run time).
entity_protos["infinity-chest"] = entity_proto("infinity-chest", "infinity-container", 1, 1, { gui_mode = "admins" })
entity_protos["linked-chest"] = entity_proto("linked-chest", "linked-container", 1, 1, { gui_mode = "admins" })
entity_protos["electric-energy-interface"] = entity_proto("electric-energy-interface", "electric-energy-interface", 2, 2)
entity_protos["mod-energy-interface"] = entity_proto("mod-energy-interface", "electric-energy-interface", 2, 2) -- (gui_mode "none")
-- Belts' speeds in tiles a tick, as 2.1.23's prototypes.
for name, v in pairs({ ["transport-belt"] = 0.03125, ["fast-transport-belt"] = 0.0625, ["underground-belt"] = 0.03125,
  splitter = 0.03125, ["linked-belt"] = 0.03125, ["lane-splitter"] = 0.03125, loader = 0.03125 }) do
  entity_protos[name].belt_speed = v
end
entity_protos["assembling-machine-1-remnants"] = entity_proto("assembling-machine-1-remnants", "corpse", 3, 3,
  { unit_numbered = false })
entity_protos["small-remnants"] = entity_proto("small-remnants", "corpse", 1, 1, { unit_numbered = false })
-- What a dead character leaves (corpses.lua): no unit number.
entity_protos["character-corpse"] = entity_proto("character-corpse", "character-corpse", 0.4, 0.4, { unit_numbered = false })
entity_protos["small-biter-corpse"] = entity_proto("small-biter-corpse", "corpse", 1, 1, { unit_numbered = false })
-- What a grenade or shell leaves on the ground (shots.lua's `gf.m`).
entity_protos["small-scorchmark-tintable"] = entity_proto("small-scorchmark-tintable", "corpse", 3, 3, { unit_numbered = false })
entity_protos["big-scorchmark-tintable"] = entity_proto("big-scorchmark-tintable", "corpse", 3, 3, { unit_numbered = false })
entity_protos["assembling-machine-1"].corpses = { ["assembling-machine-1-remnants"] = entity_protos["assembling-machine-1-remnants"] }
entity_protos["wooden-chest"].corpses = { ["small-remnants"] = entity_protos["small-remnants"] }
entity_protos.lab.corpses = { ["small-remnants"] = entity_protos["small-remnants"] }
-- What a tree leaves, dead or mined (remains.lua).
entity_protos["tree-01-stump"] = entity_proto("tree-01-stump", "corpse", 1, 1, { unit_numbered = false })
entity_protos["tree-01"].corpses = { ["tree-01-stump"] = entity_protos["tree-01-stump"] }
entity_protos["small-biter"].corpses = { ["small-biter-corpse"] = entity_protos["small-biter-corpse"] }
-- A worm leaves one of two: killed raised, or killed down in its hole (LuaEntityPrototype.folded_turret_corpses).
entity_protos["small-worm-corpse"] = entity_proto("small-worm-corpse", "corpse", 1, 1, { unit_numbered = false })
entity_protos["small-worm-corpse-burrowed"] = entity_proto("small-worm-corpse-burrowed", "corpse", 1, 1, { unit_numbered = false })
entity_protos["small-worm-turret"].corpses = { ["small-worm-corpse"] = entity_protos["small-worm-corpse"] }
entity_protos["small-worm-turret"].folded_turret_corpses = { ["small-worm-corpse-burrowed"] = entity_protos["small-worm-corpse-burrowed"] }

-- Machines freeze on Aquilo without heat: inserters do (heating_energy > 0).
entity_protos.inserter.heating_energy = 50000
entity_protos["transport-belt"].heating_energy = 50000
entity_protos.splitter.heating_energy = 50000
entity_protos["linked-belt"].heating_energy = 50000
entity_protos["lane-splitter"].heating_energy = 50000
item_protos.spoilage = { name = "spoilage", place_result = nil, get_spoil_ticks = function() return 0 end,
  spoil_result = nil, spoil_to_trigger_result = nil }
item_protos.yumako = { name = "yumako", place_result = nil, get_spoil_ticks = function() return 3600 end,
  spoil_result = item_protos.spoilage, spoil_to_trigger_result = nil }
item_protos["pentapod-egg"] = { name = "pentapod-egg", place_result = nil, get_spoil_ticks = function() return 900 end,
  spoil_result = nil, spoil_to_trigger_result = true }
-- (get_spoil_ticks: a method of every LuaItemPrototype, 0 for what doesn't spoil; of those a test adds later too.)
local function add_spoil_ticks(proto)
  if rawget(proto, "get_spoil_ticks") == nil then
    rawset(proto, "get_spoil_ticks", function() return 0 end)
  end
end
for _, proto in pairs(item_protos) do
  add_spoil_ticks(proto)
end
assert(getmetatable(item_protos) == nil)
setmetatable(item_protos, { __newindex = function(t, name, proto)
  if type(proto) == "table" then
    add_spoil_ticks(proto)
  end
  rawset(t, name, proto)
end })
-- Items that build an entity of their name (ghosts read it to say what they need).
for name, proto in pairs(entity_protos) do
  if rawget(proto, "items_to_place_this") == nil then
    proto.items_to_place_this = item_protos[name] and { { name = name, count = 1 } } or {}
  end
end
-- Filled from the player force's recipes below: what never changes of them (name, hidden, the
-- 2.1 `categories`).
local recipe_protos = {}

local surface_properties = {}
for n, v in pairs({ gravity = 10, pressure = 1000, ["magnetic-field"] = 90, ["solar-power"] = 100, ["day-night-cycle"] = 300,
  ["robot-energy-usage"] = 1 }) do
  surface_properties[n] = strict("LuaSurfacePropertyPrototype", { name = n, default_value = v, is_time = n == "day-night-cycle" })
end
-- LuaSurfacePrototype: a space platform's surface.
local surface_protos = { ["space-platform"] = strict("LuaSurfacePrototype", { name = "space-platform",
  surface_properties = { gravity = 0, pressure = 0, ["magnetic-field"] = 0, ["day-night-cycle"] = 0 } }) }

-- The bridge's graphics list (data-final-fixes.lua), as LuaModData: get(key) only. F.mod_data is
-- its data, which tests may change.
F.mod_data = {
  fp = "00c0ffee12345678", n = 2, v = 1, b = 0,
  p1 = '{"icons":{"item":{"gizmo":[["__my-mod__/graphics/icons/gizmo.png",64,null,null,null]]}}}',
  p2 = '{"tiles":{"my-floor":{"group":"ground-artificial","layer":60,"mat":["__my-mod__/graphics/terrain/floor.png",4,0.5],"water":0}}}',
}
-- The crafting machines' animation limits (data-final-fixes.lua's zenith-machine-looks): F.machine_looks.
F.machine_looks = { pp = { ["assembling-machine-1"] = { 0.125, 2.5 } }, fixed = {} }
-- The planets with lightning (data-final-fixes.lua's zenith-planets): F.planet_data, which tests may change.
-- `lut` and `luts`: the colour tables of the day, the game's own and planets' (planet `lut`).
F.planet_data = { lightning = { "fulgora" }, lut = { { 0, "" }, { 450, "core/graphics/color_luts/lut-night.png" } },
  luts = { vulcanus = { { 0, "space-age/graphics/lut/vulcanus-1-day.png" }, { 450, "space-age/graphics/lut/vulcanus-2-night.png" } } } }
-- What each speaker plays (data-final-fixes.lua's zenith-speakers): F.speaker_data (nil: no list).
F.speaker_data = { sp = { ["programmable-speaker"] = { r = 200, n = {
  { { "base/sound/programmable-speaker/alarm-1.ogg", 100 }, { "base/sound/programmable-speaker/alarm-2.ogg", 50 } },
  { { "base/sound/programmable-speaker/piano1-01.ogg", 100 }, { "base/sound/programmable-speaker/piano1-02.ogg", 100 }, 0 },
} } } }

-- Entities' own mining sounds (data-final-fixes.lua's zenith-mining-sounds, J11): F.mining_data.
F.mining_data = { ms = { ["iron-ore"] = "base/sound/axe-mining-test" }, rs = { ["stone-wall"] = "base/sound/manual-repair-simple" },
  -- v032-open-sounds: window sounds [prefix, volume x 100]; a chest with only its open sound, the ghost's own,
  -- UtilitySounds machine_gui_* (`ou`).
  os = { ["wooden-chest"] = { "base/sound/wooden-chest-open", 60 }, ["entity-ghost"] = { "base/sound/open-close/ghost-entity-open", 70 } },
  cs = { ["entity-ghost"] = { "base/sound/open-close/ghost-entity-close", 70 } },
  ou = { { "core/sound/machine-gui-open", 50 }, { "core/sound/machine-gui-close", 29 } },
  -- v032-snd-w3: a tree's own mined sound, a car's engine/no-fuel/brake sounds, the ghost's build sounds by size,
  -- concrete's build sounds and mined sound (a tile the game has; one it hasn't is left out), raw fish's eat sound
  -- and UtilityConstants' thresholds.
  md = { ["tree-01"] = { "base/sound/particles/tree-mined", 40 } },
  vs = { car = { { "base/sound/car-engine-start", 67 }, { "base/sound/car-engine-stop", 67 }, 0, { "base/sound/car-breaks", 20 }, 150 } },
  gb = { { "core/sound/build-ghost-small", 60 }, { "core/sound/build-ghost-medium", 70 }, { "core/sound/build-ghost-large", 70 },
    { "core/sound/build-ghost-large", 70 } },
  ts = { concrete = { { "core/sound/building-concrete-small", 100 }, 0, 0, { "base/sound/deconstruct-bricks", 80 } },
    ["no-such-tile"] = { { "x/sound/y", 10 }, 0, 0, 0 } },
  cu = { ["raw-fish"] = { "base/sound/eat", 60 } },
  ua = { 1.5, 6.5, 15, 26 }, ba = { 50, 200, 400 } }
-- The steps' sounds (data-final-fixes.lua's zenith-step-sounds, step_sounds.lua): F.step_data. Its
-- sounds' list is long enough for several `steps` parts (a mod set with many grounds).
F.step_data = {
  s = { { "base/sound/walking/grass", 80, 10 }, { "base/sound/walking/concrete", 80, 11 },
        { "base/sound/walking/rails/rails", 60, 12 }, { { "my-mod/sound/clank.ogg", "my-mod/sound/clonk.ogg" }, 50, 2 },
        { "base/sound/walking/plant/plant", 40, 5 }, { "space-age/sound/entity/mech-armor/mech-armor-steps-metallic", 20, 5 } },
  tile = { ["grass-1"] = 1, water = 0, concrete = 2, ["not-a-tile"] = 1 },
  entity = { ["straight-rail"] = 3, ["iron-ore"] = 4 },
  decorative = { ["brown-asterisk"] = 5 },
  armor = { ["power-armor"] = { 6, 0 } },
  u = { 4, 0 },
  nv = { 5, 1 },
  events = { ["wooden-chest"] = { rd = 4 }, ["small-biter"] = { ws = 5, wp = 1389, wm = 2, dy = 6 }, ["not-an-entity"] = { ws = 1 } },
  named = { ["fire-flame"] = { 4, 5 } },
  tile_more = { ["grass-1"] = { 1, 2 }, ["not-a-tile"] = { 1, 1 } },
  flight = { ["power-armor"] = { 6, 5, 4 }, ["not-an-item"] = { 1, 1, 1 } },
  accents = { ["assembling-machine-1"] = { { 32, 500, 4, 5, 0, 20, 6, 3 } }, ["not-an-entity"] = { { 8, 1000, 1, 1, 0 } } },
  around = { ["wooden-chest"] = { { 5, 75, 10, 30, 100, 80, -30 }, { 4, 70, 1, 20, 50, 0, 0 } } },
  tile_around = { water = { { 1, 60, 5, 40, 80, 20, 0 } } },
  hurt = { ["small-demolisher"] = { 900, 500 } },
  crash = { by = { car = { "vehicle", 5 } }, of = { ["wooden-chest"] = "wood" }, s = { ["vehicle/wood"] = 4, ["vehicle/default"] = 5 } },
}
for i = 1, 80 do
  table.insert(F.step_data.s, { "some-terrain-mod/sound/walking/a-rather-long-ground-name-" .. i, 70, 6 })
end
-- Smoke (data-final-fixes.lua's zenith-smoke, smoke_data.lua): long enough for several `smk` parts.
F.smoke_data = {
  an = { { "base/graphics/entity/smoke/smoke.png", 152, 120, 60, 5, 250, 1000, -531, -438, 1000, 1000, 1000, 1000, 0, 0, 0 },
    { "base/graphics/entity/crude-oil/oil-smoke-outer.png", 90, 188, 47, 16, 300, 1500, -62, -4000, 60, 60, 60, 200, 0, 0, 0 } },
  sm = { { 600, 0, 600, 600, 200, 1000, 400, 400, 400, 400, 1, 995, 1, 0 } },
  vs = { { a = { { 2 } } } },
  entity = { ["stone-furnace"] = { { 1, 5000, 0, -800, 800, 0, 0, 800, -800, 0, 100, 100, 0, 8000, 0, 965 } },
    ["steam-engine"] = { { 1, 313, 900, 0, -2000, -2000, 900, 0, -2000, -2000, 0, 0, 0, 8000, 0, 965 } },
    ["not-an-entity"] = { { 1, 1000, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 965 } } },
  picture = {}, standing = { ["iron-ore"] = { { { 1 } }, 1 } }, decor = {},
}
for i = 1, 60 do
  table.insert(F.smoke_data.an, { "some-smoke-mod/graphics/entity/a-rather-long-chimney-name/chimney-smoke-" .. i .. ".png",
    90, 188, 47, 16, 300, 1500, -62, -4000, 60, 60, 60, 200, 0, 0, 0 })
end
local mod_data = {
  ["zenith-smoke"] = strict("LuaModData", {
    name = "zenith-smoke", data_type = "zenith-smoke",
    get = function(key) return F.smoke_data and F.smoke_data[key] end,
  }),
  ["zenith-step-sounds"] = strict("LuaModData", {
    name = "zenith-step-sounds", data_type = "zenith-step-sounds",
    get = function(key) return F.step_data and F.step_data[key] end,
  }),
  ["zenith-graphics"] = strict("LuaModData", {
    name = "zenith-graphics", data_type = "zenith-graphics",
    get = function(key) return F.mod_data[key] end,
  }),
  ["zenith-gui-modes"] = strict("LuaModData", {
    name = "zenith-gui-modes", data_type = "zenith-gui-modes",
    get = function(key) return key == "eei" and { ["electric-energy-interface"] = "all" } or nil end,
  }),
  ["zenith-planets"] = strict("LuaModData", {
    name = "zenith-planets", data_type = "zenith-planets",
    get = function(key) return F.planet_data[key] end,
  }),
  ["zenith-speakers"] = strict("LuaModData", {
    name = "zenith-speakers", data_type = "zenith-speakers",
    get = function(key) return F.speaker_data and F.speaker_data[key] end,
  }),
  ["zenith-mining-sounds"] = strict("LuaModData", {
    name = "zenith-mining-sounds", data_type = "zenith-mining-sounds",
    get = function(key) return F.mining_data[key] end,
  }),
  ["zenith-machine-looks"] = strict("LuaModData", {
    name = "zenith-machine-looks", data_type = "zenith-machine-looks",
    get = function(key) return F.machine_looks[key] end,
  }),
}

-- Damage types (prototypes.damage_type)
local damage_type_protos = {}
for _, n in ipairs({ "physical", "impact", "fire", "laser", "poison", "explosion", "acid", "electric" }) do
  damage_type_protos[n] = strict("LuaDamagePrototype", { name = n })
end
F.damage_types = damage_type_protos

-- LuaModSettingPrototype. `spec`: name, mod, type ("int-setting"...), setting_type, default_value, and the optional ones.
F.mod_settings = {}
F.player_settings = {}
F.player_setting_defaults = {}
local SETTING_OPTIONAL = { minimum_value = true, maximum_value = true, allowed_values = true, allow_blank = true, auto_trim = true }
function F.add_mod_setting(spec)
  spec.hidden = spec.hidden or false
  spec.order = spec.order or ""
  spec.localised_name = spec.localised_name or { "mod-setting-name." .. spec.name }
  F.mod_settings[spec.name] = setmetatable(spec, { __index = function(_, k)
    if not SETTING_OPTIONAL[k] then
      error("LuaModSettingPrototype doesn't contain key " .. tostring(k), 2)
    end
  end })
  if spec.setting_type == "runtime-global" then
    settings.global[spec.name] = settings.global[spec.name] or { value = spec.default_value }
  elseif spec.setting_type == "startup" then
    settings.startup[spec.name] = settings.startup[spec.name] or { value = spec.default_value }
  else
    F.player_setting_defaults[spec.name] = spec.default_value
  end
end

-- LuaShortcutPrototype and LuaCustomInputPrototype: only the mods' that a test adds. `mod` is who made it
-- (get_history). F.shortcut_state[name] = { available, toggled }: what the player's is_shortcut_* say.
F.shortcuts, F.custom_inputs, F.shortcut_state = {}, {}, {}
local function add_optional(kind, class, list, spec, optional)
  local name, mod = spec.name, spec.mod
  spec.mod = nil
  spec.order, spec.hidden = spec.order or "", spec.hidden or false
  spec.localised_name = spec.localised_name or { kind .. "-name." .. name }
  F.prototype_history = F.prototype_history or {}
  F.prototype_history[kind .. "/" .. name] = { created = mod, changed = {} }
  list[name] = setmetatable(spec, { __index = function(_, k)
    if not optional[k] then
      error(class .. " doesn't contain key " .. tostring(k), 2)
    end
  end })
end
function F.add_shortcut(spec)
  spec.toggleable = spec.toggleable or false
  add_optional("shortcut", "LuaShortcutPrototype", F.shortcuts, spec,
    { item_to_spawn = true, technology_to_unlock = true, associated_control_input = true })
end
function F.add_custom_input(spec)
  if spec.enabled == nil then
    spec.enabled = true
  end
  add_optional("custom-input", "LuaCustomInputPrototype", F.custom_inputs, spec, { linked_game_control = true })
end

prototypes = strict("LuaPrototypes", {
  shortcut = F.shortcuts, custom_input = F.custom_inputs,
  mod_setting = F.mod_settings,
  mod_data = mod_data,
  utility_constants = strict("UtilityConstants", { default_pipeline_extent = 320, train_temporary_stop_wait_time = 300 }),
  entity = entity_protos, tile = tile_protos, item = item_protos, fluid = fluid_protos,
  space_location = space_locations, space_connection = space_connections, surface_property = surface_properties,
  surface = surface_protos,
  asteroid_chunk = asteroid_chunks, quality = qualities, recipe = recipe_protos, decorative = decorative_protos, technology = {},
  virtual_signal = {},
  damage_type = damage_type_protos,
  -- QOL E5: LuaPrototypes::get_history(type, name) -> {created, changed} (2.1.24): the base mod's own,
  -- unchanged, unless the harness sets F.prototype_history["<type>/<name>"] (false: "No history for
  -- the given key", as the real one throws for a name that isn't of that type).
  get_history = function(ptype, name)
    assert(type(ptype) == "string" and type(name) == "string", "get_history(type, name)")
    local h = F.prototype_history and F.prototype_history[ptype .. "/" .. name]
    if h == false then
      error("No history for the given key: " .. name)
    end
    return h or { created = "base", changed = {} }
  end,
  -- Only the "type" filter (enemy_sight.lua's units).
  get_entity_filtered = function(filters)
    assert(#filters == 1 and filters[1].filter == "type", "get_entity_filtered: only {filter = \"type\"} is faked")
    local out = {}
    for name, p in pairs(entity_protos) do
      if p.type == filters[1].type then
        out[name] = p
      end
    end
    return out
  end,
  -- Only the "type" filter (repair tools for the alerts).
  get_item_filtered = function(filters)
    assert(#filters == 1 and filters[1].filter == "type", "get_item_filtered: only {filter = \"type\"} is faked")
    local out = {}
    for name, item in pairs(item_protos) do
      if item.type == filters[1].type then
        out[name] = item
      end
    end
    return out
  end,
})

-- Factorio's global: the number of keys in a table.
function table_size(t)
  local n = 0
  for _ in pairs(t) do
    n = n + 1
  end
  return n
end

---------------------------------------------------------------------------------------------
-- forces

local function group(name, order)
  return strict("LuaGroup", { name = name, order = order })
end

-- Virtual signals: {name, subgroup, its order, order}. The skull is corpses.lua's map marker.
for _, v in pairs({ { "signal-everything", "virtual-signal-special", "a", "a[special]-[1everything]" },
  { "signal-A", "virtual-signal-letter", "c", "c[letters]-[A]" }, { "signal-skull", "pictographs", "k", "z[skull]" } }) do
  prototypes.virtual_signal[v[1]] = strict("LuaVirtualSignalPrototype", { name = v[1], hidden = false, parameter = false,
    special = v[1] == "signal-everything", group = group("signals", "y"), subgroup = group(v[2], v[3]), order = v[4] })
end

local function make_recipe(name, enabled, category, extra)
  -- 2.1 shape: `categories`; reading `category` is an error, like the real 2.1 API.
  local r = {
    name = name, enabled = enabled, hidden = false, hide_from_player_crafting = false, productivity_bonus = 0, categories = { category }, energy = 0.5, order = "a",
    group = group("intermediate-products", "c"), subgroup = group("intermediate-product", "a"),
    ingredients = {}, products = { { type = "item", name = name, amount = 1 } },
    object_name = "LuaRecipe", prototype = { parameter = false, hidden = false },
  }
  for k, v in pairs(extra or {}) do
    r[k] = v
  end
  as_products(r.products)
  r.prototype = setmetatable(r.prototype, {
    __index = function(t, k)
      if k == "on_crafted_event" then
        local id = F.craft_events[name]
        if id == nil and F.auto_craft_events then
          F.next_craft_event_id = F.next_craft_event_id + 1
          id = F.next_craft_event_id
          F.craft_events[name] = id
        end
        return id
      end
      error("LuaRecipePrototype doesn't contain key " .. tostring(k), 2)
    end,
  })
  return setmetatable(r, {
    __index = function(t, k)
      if k == "on_crafted_event" then
        return t.prototype.on_crafted_event
      elseif k == "parameter" then
        return t.prototype.parameter
      elseif k == "surface_conditions" then
        return nil -- of LuaRecipePrototype, which this stands in for; a test sets them
      elseif k == "type" then
        return "recipe" -- (these three too)
      elseif k == "localised_name" then
        return { "recipe-name." .. name }
      elseif k == "hide_from_signal_gui" then
        return false -- (the game hides one with its product's icon; a test sets it)
      end
      error("LuaRecipe doesn't contain key " .. tostring(k), 2)
    end,
  })
end

local function make_tech(name, prerequisites, extra)
  -- `level` is the level being researched (a levelled technology's goes up as each is done);
  -- `force` is set once the player force exists.
  local t = {
    name = name, order = "a-" .. name, researched = false, enabled = true, visible_when_disabled = false,
    prerequisites = prerequisites, research_unit_count = 10, research_unit_energy = 600, level = 1,
    research_unit_ingredients = { { type = "item", name = "automation-science-pack", amount = 1 } },
    prototype = strict("LuaTechnologyPrototype", { hidden = false, essential = false, effects = {}, level = 1, max_level = 1,
      research_unit_ingredients = { { type = "item", name = "automation-science-pack", amount = 1 } } }),
  }
  for k, v in pairs(extra or {}) do
    t[k] = v
  end
  return setmetatable(t, {
    __index = function(_, k)
      if k == "research_trigger" then
        return nil
      end
      error("LuaTechnology doesn't contain key " .. tostring(k), 2)
    end,
  })
end

local forces = {}
local techs = {}
techs.automation = make_tech("automation", {}, {
  prototype = strict("LuaTechnologyPrototype", { hidden = false, essential = true, level = 1, max_level = 1,
    research_unit_ingredients = { { type = "item", name = "automation-science-pack", amount = 1 } },
    effects = { { type = "unlock-recipe", recipe = "iron-gear-wheel" } } }),
})
techs.logistics = make_tech("logistics", { automation = techs.automation })
techs["steel-processing"] = make_tech("steel-processing", {}, { researched = true })
techs["secret"] = make_tech("secret", {}, { prototype = strict("LuaTechnologyPrototype", { research_unit_ingredients = {}, hidden = true, effects = {}, level = 1, max_level = 1 }) })

F.make_tech = make_tech -- for test technologies (a trigger one, a deeper chain); put in game.forces.player.technologies
F.research_rest = {} -- the queue after the current research (research_queue reads them with it first)

-- 2.1.24's add_research and research_queue, as measured in real headless 2.1.24 (L12): add_research takes a name
-- or a LuaTechnology and refuses (false) a researched or already queued one, a trigger technology (its
-- prototype has a research_trigger), one whose prerequisites aren't researched or queued before it, and an
-- eighth in the queue (the current research counts); it never queues prerequisites itself.
local QUEUE_MAX = 7
local function queue_list()
  local f = forces.player
  local q = {}
  if rawget(f, "current_research") then
    q[1] = rawget(f, "current_research")
  end
  for _, t in ipairs(F.research_rest) do
    q[#q + 1] = t
  end
  return q
end
local function can_queue(tech, q)
  local ok, trig = pcall(function() return tech.prototype.research_trigger end)
  if tech.researched or (ok and trig) or not tech.enabled or #q >= QUEUE_MAX then
    return false
  end
  local queued = {}
  for _, t in ipairs(q) do
    queued[t.name] = true
  end
  if queued[tech.name] then
    return false
  end
  for _, pre in pairs(tech.prerequisites) do
    if not (pre.researched or queued[pre.name]) then
      return false
    end
  end
  return true
end

-- current_research is nil when nothing is being researched; anything else unknown is an error.
-- LuaForce::get_entity_count(name): its entities of that prototype, on every surface.
local function entity_count(force_name)
  return function(name)
    assert(type(name) == "string" and prototypes.entity[name], "get_entity_count(entity prototype name)")
    local n = 0
    for _, surface in pairs(F.game_surfaces) do
      for _, e in ipairs(surface.entities) do
        if e.valid and e.name == name and e.force and e.force.name == force_name then
          n = n + 1
        end
      end
    end
    return n
  end
end

forces.player = setmetatable({
  get_entity_count = entity_count("player"),
  name = "player",
  index = 1,
  print = function(msg, opts)
    F.force_said[#F.force_said + 1] = msg
    F.note_print("force player", msg, opts)
  end,
  rail_planner_allow_elevated_rails = false,
  technologies = techs,
  research_progress = 0,
  -- Starts the research if none is running, otherwise queues it (2.x).
  add_research = function(t)
    local f = forces.player
    local tech = type(t) == "string" and techs[t] or t
    assert(type(tech) == "table" and tech.name, "add_research: unknown technology " .. tostring(t))
    if not can_queue(tech, queue_list()) then
      return false
    end
    if rawget(f, "current_research") == nil then
      rawset(f, "current_research", tech)
    else
      table.insert(F.research_rest, tech)
    end
    return true
  end,
  -- As Factorio: the stopped technology keeps its progress as saved_progress.
  cancel_current_research = function()
    local f = forces.player
    if rawget(f, "current_research") then
      rawset(rawget(f, "current_research"), "saved_progress", f.research_progress)
    end
    rawset(f, "current_research", nil)
    -- What depended on it leaves the queue; the next one left starts.
    local rest = F.research_rest
    F.research_rest = {}
    for _, t in ipairs(rest) do
      if can_queue(t, queue_list()) then
        if rawget(f, "current_research") == nil then
          rawset(f, "current_research", t)
        else
          table.insert(F.research_rest, t)
        end
      end
    end
  end,
  manual_mining_speed_modifier = 0,
  worker_robots_speed_modifier = 0,
  worker_robots_battery_modifier = 0,
  belt_stack_size_bonus = 0,
  mining_with_fluid = false, -- the "Uranium mining" research's effect (false on a new map)
  cliff_deconstruction_enabled = false, -- the "Cliff explosives" research's effect (Q5)
  character_logistic_requests = false,
  recipes = {
    ["iron-gear-wheel"] = make_recipe("iron-gear-wheel", true, "crafting", {
      ingredients = { { type = "item", name = "iron-plate", amount = 2 } },
    }),
    ["transport-belt"] = make_recipe("transport-belt", true, "crafting", {
      group = group("logistics", "b"), subgroup = group("belt", "b"), order = "a[transport-belt]",
      ingredients = { { type = "item", name = "iron-gear-wheel", amount = 1 }, { type = "item", name = "iron-plate", amount = 1 } },
      products = { { type = "item", name = "transport-belt", amount = 2 } },
    }),
    ["oil-processing"] = make_recipe("oil-processing", true, "oil-processing", {
      ingredients = { { type = "fluid", name = "crude-oil", amount = 100 } },
      products = { { type = "fluid", name = "petroleum-gas", amount = 45 } } }),
    ["laser-turret"] = make_recipe("laser-turret", false, "crafting"),
    -- Recipes with chances, as 2.1.28 has them: `independent_probability` times the width of `shared_probability` (at
    -- most one of the products that share it comes out); a mined thing with amount ranges is huge-rock.
    ["uranium-processing"] = make_recipe("uranium-processing", false, "centrifuging", {
      ingredients = { { type = "item", name = "uranium-ore", amount = 10 } },
      products = { { type = "item", name = "uranium-235", amount = 1, shared_probability = { min = 0, max = 0.007 } },
        { type = "item", name = "uranium-238", amount = 1, shared_probability = { min = 0.007, max = 1 } } } }),
    -- Kovarex: 40 of its 41 uranium-235 are the ones put in, left out by productivity.
    ["kovarex-enrichment-process"] = make_recipe("kovarex-enrichment-process", false, "centrifuging", { energy = 60,
      ingredients = { { type = "item", name = "uranium-235", amount = 40 }, { type = "item", name = "uranium-238", amount = 5 } },
      products = { { type = "item", name = "uranium-235", amount = 41, ignored_by_productivity = 40, ignored_by_stats = 40 },
        { type = "item", name = "uranium-238", amount = 2, ignored_by_productivity = 2, ignored_by_stats = 2 } } }),
    -- The recycler's half plate: no whole one, and one more half the time.
    ["iron-gear-wheel-recycling"] = make_recipe("iron-gear-wheel-recycling", true, "recycling", { hidden = true,
      localised_name = { "recipe-name.recycling", { "item-name.iron-gear-wheel" } },
      ingredients = { { type = "item", name = "iron-gear-wheel", amount = 1 } },
      products = { { type = "item", name = "iron-plate", amount = 0, extra_count_fraction = 0.5 } } }),
    -- Fulgora's scrap (three of its twelve results).
    ["scrap-recycling"] = make_recipe("scrap-recycling", false, "crafting", {
      ingredients = { { type = "item", name = "scrap", amount = 1 } },
      products = {
        { type = "item", name = "iron-gear-wheel", amount = 1, independent_probability = 1, shared_probability = { min = 0, max = 0.2 } },
        { type = "item", name = "stone", amount = 1, independent_probability = 1, shared_probability = { min = 0.46, max = 0.5 } },
        { type = "item", name = "holmium-ore", amount = 1, independent_probability = 1, shared_probability = { min = 0.59, max = 0.6 } } } }),
    ["yumako-processing"] = make_recipe("yumako-processing", false, "crafting", {
      ingredients = { { type = "item", name = "yumako", amount = 1 } },
      products = {
        { type = "item", name = "yumako-seed", amount = 1, independent_probability = 0.02, shared_probability = { min = 0, max = 1 } },
        { type = "item", name = "yumako-mash", amount = 2, independent_probability = 1, shared_probability = { min = 0, max = 1 } } } }),
    ["iron-plate"] = make_recipe("iron-plate", true, "smelting"),
    ["copper-cable"] = make_recipe("copper-cable", false, "crafting"),
    ["rocket-part"] = make_recipe("rocket-part", true, "rocket-building", { energy = 3, hidden = true }),
    -- Factorio's parameter recipes (blueprint parameters): crafting category, not hidden, never made.
    ["parameter-0"] = make_recipe("parameter-0", true, "crafting", { prototype = { parameter = true } }),
  },
  laboratory_speed_modifier = 0,
  artillery_range_modifier = 0,
  laboratory_productivity_bonus = 0,
  mining_drill_productivity_bonus = 0,
  research_progress = 0,
  get_spawn_position = function(surface) return { x = 0, y = 0 } end,
  find_logistic_network_by_position = function(position, surface)
    assert(position and surface and surface.index, "find_logistic_network_by_position(position, surface)")
    return F.network
  end,
  -- Space platforms by index; F.create_space_platform makes them.
  platforms = {},
  unlocked_locations = { nauvis = true, vulcanus = true },
  is_space_location_unlocked = function(name)
    assert(type(name) == "string", "is_space_location_unlocked takes a name")
    return forces.player.unlocked_locations[name] == true
  end,
  unlock_travel_to_space_platforms = true,
  create_space_platform = function(p) return F.create_space_platform(p) end,
  -- Logistic groups' names (2.1: get_logistic_groups(type?), with_trash by default).
  get_logistic_groups = function(...)
    assert(select("#", ...) == 0, "get_logistic_groups: leave the type out for request groups")
    local out = {}
    for name in pairs(F.logistic_groups) do
      out[#out + 1] = name
    end
    table.sort(out)
    return out
  end,
  get_logistic_group = function(name)
    assert(type(name) == "string", "get_logistic_group: string name")
    local g = F.logistic_groups[name]
    if not g then
      return nil
    end
    if type(g) == "table" and (g.members ~= nil or g.filters ~= nil) then
      return g
    end
    return { members = {}, filters = type(g) == "table" and g or {} }
  end,
  is_quality_unlocked = function(q)
    assert(type(q) == "string" and qualities[q], "is_quality_unlocked: a quality name")
    return q ~= "epic" and q ~= "legendary"
  end,
  -- Charting: F.charted["cx,cy"] marks charted chunks; chart() records the areas asked for.
  is_chunk_charted = function(surface, c)
    assert(surface and surface.index, "is_chunk_charted: surface first")
    local cx, cy = c.x or c[1], c.y or c[2]
    return F.charted[cx .. "," .. cy] == true
  end,
  -- A headless server with no player reveals nothing, even beside a working radar (2.1.23).
  -- F.visible["force si,cx,cy"] marks what a player or radar of the game's own reveals.
  is_chunk_visible = function(surface, c)
    assert(surface and surface.index and (c.x or c[1]), "is_chunk_visible(surface, chunk)")
    return F.visible["player " .. surface.index .. "," .. (c.x or c[1]) .. "," .. (c.y or c[2])] == true
  end,
  chart = function(surface, area)
    assert(surface and surface.index and area[1] and area[2], "chart(surface, area)")
    F.chart_requests[#F.chart_requests + 1] = area
    local a, b = area[1], area[2]
    for cx = math.floor((a.x or a[1]) / 32), math.floor((b.x or b[1]) / 32) do
      for cy = math.floor((a.y or a[2]) / 32), math.floor((b.y or b[2]) / 32) do
        F.chart_asked["player " .. cx .. "," .. cy] = true
      end
    end
  end,
  is_chunk_requested_for_charting = function(surface, c)
    assert(surface and surface.index and (c.x or c[1]), "is_chunk_requested_for_charting(surface, chunk)")
    return F.chart_asked["player " .. (c.x or c[1]) .. "," .. (c.y or c[2])] == true
  end,
  -- Chart tags (LuaCustomChartTag): position, text, icon (SignalID or nil), tag_number, destroy.
  find_chart_tags = function(surface, area)
    assert(surface and surface.index, "find_chart_tags: surface first")
    local out = {}
    for _, tag in ipairs(F.tags) do
      out[#out + 1] = tag
    end
    return out
  end,
  add_chart_tag = function(surface, spec)
    assert(surface and surface.index, "add_chart_tag: surface first")
    local x, y = spec.position.x or spec.position[1], spec.position.y or spec.position[2]
    assert(spec.icon == nil or (spec.icon.name and spec.icon.type), "add_chart_tag: icon is a SignalID")
    if not F.charted[math.floor(x / 32) .. "," .. math.floor(y / 32)] then
      return nil
    end
    F.tag_number = F.tag_number + 1
    local tag
    -- position, text, icon and last_user are read and written as in 2.1 (position writable since 2.0.68;
    -- F.tag_position_fixed = true plays an older game, where writing it fails); icon and last_user may be nil.
    local fields = { position = { x = x, y = y }, text = spec.text or "", icon = spec.icon, last_user = spec.last_user }
    local fixed = {
      valid = true, tag_number = F.tag_number,
      destroy = function()
        for i, t in ipairs(F.tags) do
          if t == tag then
            table.remove(F.tags, i)
          end
        end
      end,
    }
    local writable = { position = true, text = true, icon = true, last_user = true }
    tag = setmetatable({}, {
      __index = function(_, k)
        if fixed[k] ~= nil then
          return fixed[k]
        end
        if writable[k] then
          return fields[k]
        end
        error("LuaCustomChartTag doesn't contain key " .. tostring(k), 2)
      end,
      __newindex = function(_, k, v)
        assert(writable[k], "LuaCustomChartTag: " .. tostring(k) .. " is read-only")
        if k == "position" then
          assert(not F.tag_position_fixed, "LuaCustomChartTag: position is read-only")
          local px, py = v.x or v[1], v.y or v[2]
          assert(F.charted[math.floor(px / 32) .. "," .. math.floor(py / 32)], "LuaCustomChartTag: position not charted")
          v = { x = px, y = py }
        end
        fields[k] = v
      end,
    })
    F.tags[#F.tags + 1] = tag
    return tag
  end,
}, {
  __index = function(_, k)
    if k == "current_research" or k == "color" then
      return nil
    elseif k == "research_queue" then
      return queue_list() -- the current research first, as Factorio's
    end
    error("LuaForce doesn't contain key " .. tostring(k), 2)
  end,
  -- Written whole: names or technologies, the first the current research; one that can't be queued where it
  -- stands (researched, a trigger technology, its prerequisites not before it, the queue full) is dropped
  -- silently, as Factorio's (a dependent written before its prerequisite is dropped). One that stops being the
  -- current research keeps its progress as saved_progress, and the new one goes on from its own.
  __newindex = function(f, k, v)
    if k ~= "research_queue" then
      rawset(f, k, v)
      return
    end
    local was = rawget(f, "current_research")
    rawset(f, "current_research", nil)
    F.research_rest = {}
    for _, t in ipairs(v or {}) do
      local tech = type(t) == "string" and techs[t] or t
      assert(type(tech) == "table" and tech.name, "research_queue: unknown technology " .. tostring(t))
      if can_queue(tech, queue_list()) then
        if rawget(f, "current_research") == nil then
          rawset(f, "current_research", tech)
        else
          table.insert(F.research_rest, tech)
        end
      end
    end
    local is = rawget(f, "current_research")
    if is ~= was then
      if was then
        rawset(was, "saved_progress", f.research_progress)
      end
      f.research_progress = is and rawget(is, "saved_progress") or 0
      if is then
        rawset(is, "saved_progress", 0)
      end
    end
  end,
})
for name, r in pairs(forces.player.recipes) do
  prototypes.recipe[name] = r
end
for name, t in pairs(techs) do
  prototypes.technology[name] = t.prototype
  rawset(t, "force", forces.player)
end
local function make_other_force(t)
  t.valid = true
  t.players = t.players or {}
  t.share_chart = t.share_chart or false
  t.friends = {} -- names of the forces it lists as friends
  t.get_entity_count = entity_count(t.name)
  t.get_friend = function(other)
    assert(other and other.name, "get_friend(force)")
    return t.friends[other.name] == true
  end
  t.is_chunk_requested_for_charting = function(surface, c)
    assert(surface and surface.index and (c.x or c[1]), "is_chunk_requested_for_charting(surface, chunk)")
    return F.chart_asked[t.name .. " " .. (c.x or c[1]) .. "," .. (c.y or c[2])] == true
  end
  t.is_chunk_charted = function(surface, c)
    assert(surface and surface.index, "is_chunk_charted: surface first")
    return (F.charted_for[t.name] or F.charted)[(c.x or c[1]) .. "," .. (c.y or c[2])] == true
  end
  t.print = function(msg, opts) F.note_print("force " .. t.name, msg, opts) end
  t.is_chunk_visible = function(surface, c)
    assert(surface and surface.index and (c.x or c[1]), "is_chunk_visible(surface, chunk)")
    return F.visible[t.name .. " " .. surface.index .. "," .. (c.x or c[1]) .. "," .. (c.y or c[2])] == true
  end
  return setmetatable(t, {
    __index = function(_, k)
      if k == "color" then
        return nil
      end
      error("LuaForce doesn't contain key " .. tostring(k), 2)
    end,
    __newindex = function(f, k, v)
      rawset(f, k, v)
    end,
  })
end
forces.neutral = make_other_force({ name = "neutral", index = 3 })
for name, r in pairs(forces.player.recipes) do
  -- The force's LuaRecipe stands in for the prototype: Factoriopedia (pedia.lua) reads its
  -- ingredients and products too.
  recipe_protos[name] = r
end
-- Assigns distinct deterministic `on_crafted_event` IDs for `names` (or every recipe).
function F.enable_craft_events(names, base_id)
  local list = {}
  if type(names) == "table" then
    for _, name in ipairs(names) do
      list[#list + 1] = name
    end
  else
    for name in pairs(recipe_protos) do
      list[#list + 1] = name
    end
    table.sort(list)
  end
  local next_id = tonumber(base_id) or F.next_craft_event_id
  for i = 1, #list do
    next_id = next_id + 1
    F.craft_events[list[i]] = next_id
  end
  if next_id > F.next_craft_event_id then
    F.next_craft_event_id = next_id
  end
  return F.craft_events
end
forces.enemy = make_other_force({ name = "enemy", index = 2,
  -- /evolution (console.lua): the factor and its parts, per surface.
  get_evolution_factor = function(surface) assert(surface and surface.index, "get_evolution_factor(surface)") return 0.25 end,
  get_evolution_factor_by_time = function(surface) return 0.15 end,
  get_evolution_factor_by_pollution = function(surface) return 0.05 end,
  get_evolution_factor_by_killing_spawners = function(surface) return 0.05 end,
})
-- LuaForce::is_enemy (combat.lua's aim point): the player force is at war with "enemy" only; "ally" is a
-- second player-side force (a friend, cease fire on), and neutral is nobody's enemy.
forces.ally = make_other_force({ name = "ally", index = 4 })
rawset(forces.player, "is_enemy", function(other)
  assert(other and other.name, "is_enemy(force)")
  return other.name == "enemy"
end)
-- Repair packs (repair.lua): friends' buildings may be mended too; none until a test names one in F.friends.
F.friends = {}
rawset(forces.player, "get_friend", function(other)
  assert(other and other.name, "get_friend(force)")
  return F.friends[other.name] == true
end)
rawset(forces.player, "share_chart", false)
rawset(forces.player, "valid", true)
setmetatable(forces, { __len = function() return F.force_count end })
-- Another team (map_teams.lua): a force of its own, counted in #game.forces.
function F.add_team(name)
  local n = 5
  for _, force in pairs(forces) do
    n = math.max(n, rawget(force, "index") + 1)
  end
  forces[name] = make_other_force({ name = name, index = n, valid = true })
  F.force_count = F.force_count + 1
  return forces[name]
end
-- For a client that joins it: what this force lacks reads as the player force's.
function F.whole_team(name)
  local team = getmetatable(forces[name])
  team.__index = function(_, k)
    return forces.player[k]
  end
end
-- /cheat (console.lua)
rawset(forces.player, "research_all_technologies", function()
  F.researched_all = true
  for _, t in pairs(techs) do
    t.researched = true
  end
end)

---------------------------------------------------------------------------------------------
-- entities

local surfaces = {}

local function raise(name, data)
  local id = type(name) == "number" and name or defines.events[name]
  local f = id and F.handlers[id]
  if f then
    data = data or {}
    if id == defines.events.on_player_fast_transferred then
      if data.from_player == nil then
        data.from_player = true
      end
      if data.is_split == nil then
        data.is_split = false
      end
    end
    data.name = id
    data.tick = game.tick
    f(data)
  end
end
F.raise = raise
function F.fast_transfer(entity, from_player, is_split, player_index)
  raise("on_player_fast_transferred", {
    entity = entity,
    player_index = player_index or 1,
    from_player = from_player == nil and true or from_player,
    is_split = is_split == true,
  })
end
F.player_events = {} -- player events the fake raised for as_player.lua's checks

local STACK_SIZE = { ["iron-plate"] = 100, ["copper-plate"] = 100, wood = 100, coal = 50, ["iron-ore"] = 50,
  ["iron-gear-wheel"] = 100, ["transport-belt"] = 100, pistol = 5, ["firearm-magazine"] = 200 }

local function stack_size(name)
  return STACK_SIZE[name] or 50
end
for name, proto in pairs(prototypes.item) do
  proto.stack_size = stack_size(name)
end

-- Blueprint and planner methods on item stacks, by item (filled in once surfaces exist).
F.planner_methods = {}

local stack_handles = setmetatable({}, { __mode = "k" }) -- LuaItemStack view -> {slots, index}

-- What a stack is beside its name, count and quality, from a LuaItemStack or an ItemStackDefinition: how far it has
-- spoiled, its health, its top item's rounds or durability (nil: fresh, whole, full).
local function stack_data(stack)
  local h = stack_handles[stack]
  if h then
    return h[1][h[2]] or {}
  end
  return { spoil = rawget(stack, "spoil_percent"), health = rawget(stack, "health"), ammo = rawget(stack, "ammo"),
    durability = rawget(stack, "durability"), grid = rawget(stack, "grid"), own = rawget(stack, "own"), tags = rawget(stack, "tags") }
end

local function new_slot(name, count, quality, data)
  return { name = name, count = count, quality = quality, spoil = data.spoil, health = data.health, ammo = data.ammo,
    durability = data.durability, grid = data.grid, own = data.own, tags = data.tags }
  -- (grid: a tank's equipment, F.make_grid; own: a spidertron's {entity_label, entity_color, entity_logistic_sections})
end

-- `n` more items onto a slot: their age averages by count (measured in 2.1.28), health must be the same.
local function add_to_slot(slot, n, data)
  if slot.spoil or data.spoil then
    slot.spoil = ((slot.spoil or 0) * slot.count + (data.spoil or 0) * n) / (slot.count + n)
  end
  slot.ammo, slot.durability = data.ammo or slot.ammo, data.durability or slot.durability
  slot.count = slot.count + n
end

local function same_health(slot, data)
  return (slot.health or 1) == (data.health or 1)
end

-- A view of one slot, like LuaItemStack: reads follow the slot, count is writable, and
-- transfer_stack / swap_stack / set_stack / clear change it. Reading an empty stack's item is
-- an error, as in the game.
local function item_stack(slots, i)
  local methods = {}
  local view = setmetatable({}, {
    __index = function(_, k)
      if methods[k] then
        return methods[k]
      end
      local slot = slots[i]
      if k == "valid_for_read" then
        return slot ~= nil
      elseif k == "valid" then
        return true
      elseif k == "_slots" then
        return slots  -- (the tests' own: F.set_hand)
      end
      if not slot then
        error("LuaItemStack: can't read " .. tostring(k) .. " of an empty stack", 2)
      end
      -- Whether the slot would take the stack in its item's place: a filtered one (F.slot_takes[stack._slots] =
      -- {name = true}, as a machine's input has from its recipe) takes no other item (2.1.28). Robots, measured
      -- there with an item-request-proxy onto a slot holding another item: without a removal plan nothing is
      -- delivered to it and the proxy goes (a spidertron's trunk gets it in another slot); with one the old item
      -- goes to storage and the new one in, but into a slot that doesn't take it only the removal happens.
      if k == "can_set_stack" then
        return function(stack) return not (F.slot_takes or {})[slots] or (F.slot_takes[slots][stack.name] == true) end
      end
      if k == "name" or k == "count" then
        return slot[k]
      elseif k == "is_blueprint" then
        return slot.name == "blueprint"
      elseif k == "is_blueprint_book" then
        return slot.name == "blueprint-book"
      elseif k == "export_stack" then
        return function() return F.export(slot) end
      elseif slot.name == "blueprint-book" and k == "get_inventory" then
        return function(id)
          assert(id == defines.inventory.item_main, "a book has only item_main")
          return slot.pages
        end
      elseif slot.name == "blueprint-book" and k == "active_index" then
        return slot.active or 1
      elseif slot.name == "blueprint" and k == "set_blueprint_entities" then
        return function(list, fix) slot.bp, slot.fixed = list, fix end
      elseif slot.name == "blueprint" and k == "set_blueprint_tiles" then
        return function(list) slot.tiles, F.set_tiles = list, list end
      elseif slot.name == "blueprint" and k == "blueprint_snap_to_grid" then
        return slot.snap
      elseif slot.name == "blueprint" and k == "blueprint_absolute_snapping" then
        return slot.absolute == true
      elseif slot.name == "blueprint" and k == "get_blueprint_tiles" then
        return function() return F.stack_tiles or slot.tiles or {} end -- (F.stack_tiles: a test's own)
      elseif slot.name == "blueprint" and k == "fixed_positions" then
        return slot.fixed -- (no field of the game's: what set_blueprint_entities was last told)
      elseif slot.name == "blueprint" and k == "get_blueprint_entity_count" then
        return function() return #(slot.bp or {}) end
      elseif k == "is_deconstruction_item" then
        return slot.name == "deconstruction-planner"
      elseif k == "item_number" and (slot.name == "blueprint" or slot.name == "blueprint-book"
          or slot.name == "deconstruction-planner" or slot.name == "upgrade-planner") then
        if not slot.item_number then
          F.next_item_number = (F.next_item_number or 700) + 1
          slot.item_number = F.next_item_number
        end
        return slot.item_number
      -- A deconstruction planner's settings, from a "0J" string (F.import); a new one has none.
      elseif slot.name == "deconstruction-planner" and k == "trees_and_rocks_only" then
        return (slot.settings or {}).trees_and_rocks_only == true
      elseif slot.name == "deconstruction-planner" and k == "tile_selection_mode" then
        return (slot.settings or {}).tile_selection_mode or defines.deconstruction_item.tile_selection_mode.normal
      elseif slot.name == "deconstruction-planner" and k == "entity_filter_mode" then
        local modes = defines.deconstruction_item.entity_filter_mode
        return (slot.settings or {}).entity_filter_mode == 1 and modes.blacklist or modes.whitelist
      elseif slot.name == "deconstruction-planner" and k == "entity_filters" then
        local out = {}
        for _, f in pairs((slot.settings or {}).entity_filters or {}) do
          out[f.index] = { name = f.name }
        end
        return out
      elseif k == "is_upgrade_item" then
        return slot.name == "upgrade-planner"
      elseif k == "label" and (slot.name == "blueprint" or slot.name == "blueprint-book") then
        return slot.label
      elseif slot.name == "upgrade-planner" and k == "mapper_count" then
        return #(slot.mappers or {})
      elseif slot.name == "upgrade-planner" and k == "get_mapper" then
        -- 2.x: past mapper_count is out of bounds; an undefined source reads {type = "item"}.
        return function(index, kind)
          assert(kind == "from" or kind == "to", "get_mapper(index, 'from' | 'to')")
          local m = (slot.mappers or {})[index]
          assert(m, "get_mapper: index out of bounds")
          if kind == "from" then
            return m.from or { type = "item" }
          end
          return m.to
        end
      elseif slot.name == "upgrade-planner" and k == "set_mapper" then
        return function(index, kind, mapper)
          assert(kind == "from" or kind == "to", "set_mapper(index, 'from' | 'to', mapper)")
          slot.mappers = slot.mappers or {}
          for j = #slot.mappers + 1, index do
            slot.mappers[j] = {}
          end
          slot.mappers[index][kind] = mapper
        end
      elseif k == "preview_icons" and (slot.name == "blueprint" or slot.name == "blueprint-book"
          or slot.name == "deconstruction-planner" or slot.name == "upgrade-planner") then
        return slot.icons or {}
      elseif slot.name == "blueprint" and slot.bp and F.stack_blueprint[k] then
        return function(p) return F.stack_blueprint[k](slot, p) end
      elseif slot.name == "blueprint" and k == "create_blueprint" then
        return function(p) return F.stack_blueprint.create_blueprint(slot, p) end
      elseif F.planner_methods[k] and F.planner_methods[k].item == slot.name then
        return function(p) return F.planner_methods[k].fn(p, slot) end
      elseif k == "quality" then
        return qualities[slot.quality or "normal"]
      elseif k == "spoil_percent" then
        return slot.spoil or 0
      elseif k == "health" then
        return slot.health or 1
      elseif k == "grid" then
        return slot.grid
      elseif k == "tags" and rawget(item_protos[slot.name], "type") == "item-with-tags" then
        return slot.tags or {}
      elseif k == "entity_label" or k == "entity_color" then
        return slot.own and slot.own[k]
      elseif k == "entity_logistic_sections" then
        return slot.own and slot.own[k] or {}
      elseif k == "ammo" and (slot.ammo or (item_protos[slot.name] and rawget(item_protos[slot.name], "type") == "ammo")) then
        -- (nil where a test gave no rounds: the turrets' tests count magazines.)
        return slot.ammo
      elseif k == "durability" and is_tool(slot.name) then
        -- (The top item's: a fresh stack's is full.)
        return slot.durability or tool_durability(slot.name, slot.quality)
      elseif k == "prototype" then
        local ip = item_protos[slot.name]
        local proto = { stack_size = stack_size(slot.name),
          place_as_equipment_result = ip and ip.place_as_equipment_result or nil, type = ip and rawget(ip, "type") or "item",
          magazine_size = ip and rawget(ip, "magazine_size") or nil }
        if is_tool(slot.name) then
          proto.get_durability = function(quality) return tool_durability(slot.name, quality) end
        end
        if slot.name:match("armor$") then  -- (every armour has the method, 0 when it adds no slots)
          proto.get_inventory_size_bonus = ip and rawget(ip, "get_inventory_size_bonus") or inventory_bonus(0)
        end
        return strict("LuaItemPrototype", proto)
      end
      error("LuaItemStack doesn't contain key " .. tostring(k), 2)
    end,
    __newindex = function(_, k, v)
      if k == "label" and slots[i] and (slots[i].name == "blueprint" or slots[i].name == "blueprint-book") then
        slots[i].label = v
        return
      end
      if k == "preview_icons" and slots[i] then
        slots[i].icons = v
        return
      end
      if k == "active_index" and slots[i] and slots[i].name == "blueprint-book" then
        slots[i].active = v
        return
      end
      if k == "tile_selection_mode" and slots[i] and slots[i].name == "deconstruction-planner" then
        assert(type(v) == "number" and v >= 0 and v <= 3, "tile_selection_mode: one of the four")
        local settings = {}
        for key, was in pairs(slots[i].settings or {}) do -- (a stack copied from another shares its table here)
          settings[key] = was
        end
        settings.tile_selection_mode = v
        slots[i].settings = settings
        return
      end
      if k == "blueprint_snap_to_grid" and slots[i] and slots[i].name == "blueprint" then
        slots[i].snap = v
        return
      end
      if k == "blueprint_absolute_snapping" and slots[i] and slots[i].name == "blueprint" then
        slots[i].absolute = v
        return
      end
      if k == "spoil_percent" and slots[i] then
        assert(v >= 0 and v <= 1, "spoil_percent is 0..1")
        slots[i].spoil = v
        return
      end
      if k == "durability" and slots[i] and is_tool(slots[i].name) then
        -- (Capped at the item's full durability, as the game does; a tool's can't go below 0.)
        assert(type(v) == "number" and v >= 0, "durability is a number >= 0")
        slots[i].durability = math.min(v, tool_durability(slots[i].name, slots[i].quality))
        return
      end
      if k == "preview_icons" and slots[i] then
        slots[i].icons = v
        return
      end
      if k == "active_index" and slots[i] and slots[i].name == "blueprint-book" then
        assert(type(v) == "number" and v >= 1 and v <= 6, "active_index: a page of the book")
        slots[i].active = v
        return
      end
      assert(k == "count" and slots[i] and v >= 1, "LuaItemStack: can't write " .. tostring(k))
      if slots[i].count ~= v then
        slots[i].ammo, slots[i].durability = nil, nil -- (Writing a count fills the top item up: measured in 2.1.28.)
      end
      slots[i].count = v
    end,
  })
  stack_handles[view] = { slots, i }
  local function same(a, b)
    return a.name == b.name and (a.quality or "normal") == (b.quality or "normal")
  end
  -- 2.x: transfer_stack(stack, amount?) moves as much as fits; true if all of it moved.
  methods.transfer_stack = function(src, amount)
    local h = stack_handles[src]
    local from = h[1][h[2]]
    if not from then
      return false
    end
    from.count = from.count or 1 -- (an item on a belt)
    local want = math.min(amount or from.count, from.count)
    local to = slots[i]
    if to and not (same(to, from) and same_health(to, from)) then
      return false
    end
    local n = math.min(want, stack_size(from.name) - (to and to.count or 0))
    if n <= 0 then
      return false
    end
    if to then
      add_to_slot(to, n, from)
    else
      slots[i] = new_slot(from.name, n, from.quality, from)
    end
    from.count = from.count - n
    from.ammo, from.durability = nil, nil -- (the part taken gets the used top item)
    if from.count == 0 then
      h[1][h[2]] = nil
    end
    return n == want
  end
  methods.swap_stack = function(other)
    local h = stack_handles[other]
    slots[i], h[1][h[2]] = h[1][h[2]], slots[i]
    return true
  end
  methods.set_stack = function(spec)
    local h = spec and stack_handles[spec]
    if h then -- another LuaItemStack: a copy of it, blueprint and all
      local from = h[1][h[2]]
      if from then
        local copy = {}
        for k, v in pairs(from) do
          copy[k] = v
        end
        copy.item_number = nil -- a new item
        copy.count, copy.gone = copy.count or 1, nil -- (an item on a belt)
        if from.bp then
          local bp_copy = {}
          for idx, ent in ipairs(from.bp) do
            bp_copy[idx] = ent
          end
          copy.bp = bp_copy
        end
        slots[i] = copy
      else
        slots[i] = nil
      end
      return true
    end
    local q = spec and spec.quality
    if type(q) == "table" then -- a stack of the gun or ammo slots: its LuaQualityPrototype
      q = q.name ~= "normal" and q.name or nil
    end
    slots[i] = spec and new_slot(spec.name, spec.count or 1, q, stack_data(spec)) or nil
    return true
  end
  methods.clear = function()
    slots[i] = nil
  end
  -- Exchange strings: the fake's own format (F.export / F.import); 1 for anything else.
  methods.import_stack = function(data)
    local slot = F.import(data)
    if not slot then
      return 1
    end
    slots[i] = slot
    return 0
  end
  -- LuaItemStack.use_capsule(entity, position): what was thrown is kept in F.capsules; a throw
  -- takes one from the stack.
  methods.use_capsule = function(entity, position)
    assert(entity and entity.valid and position and (position.x or position[1]), "use_capsule(entity, target_position)")
    local stack = slots[i]
    local proto = prototypes.item[stack.name]
    assert(rawget(proto, "capsule_action"), "use_capsule: " .. stack.name .. " isn't a capsule")
    F.capsules[#F.capsules + 1] = { name = stack.name, quality = stack.quality or "normal",
      x = position.x or position[1], y = position.y or position[2] }
    stack.count = stack.count - 1
    if stack.count <= 0 then
      slots[i] = nil
    end
    return {}
  end
  return view
end

-- (F.make_inventory, below, for books' pages.)
-- An inventory of `size` slots, like LuaInventory: inv[i] and #inv give its stacks; insert fills
-- stacks of the same item first, then empty slots.
-- What LuaEntity.get_inventory(i) returns per entity type, by 2.1.24's numbers (read live), as roles of the
-- fake's inventories (a list: the first it has). Inventory 1 is a chest's, a burner's fuel, a wagon's cargo,
-- a turret's ammo, the hub's main...; 2 a crafter's or lab's input, a chest's trash, a trunk; 3 an output.
local INVENTORY_ROLES = {
  default = { { "chest", "fuel" }, "input", "output" },
  ["assembling-machine"] = { nil, "input", "output", nil, nil, nil, nil, "trash" },
  container = { "chest" },
  ["character-corpse"] = { "corpse" },
  ["logistic-container"] = { "chest", "trash" },
  ["space-platform-hub"] = { "chest", "trash" },
  ["cargo-landing-pad"] = { "chest", "trash" },
  ["rocket-silo"] = { nil, "input", "output", nil, nil, nil, nil, nil, "rocket", nil, "trash" },
  roboport = { "robots", "repair" },
  ["logistic-robot"] = { "robot_cargo" },
  ["construction-robot"] = { "robot_cargo" },
  ["cargo-wagon"] = { "cargo" },
  car = { "fuel", "trunk", "vehicle_ammo", nil, nil, nil, nil, "car_trash" },
  ["spider-vehicle"] = { nil, "trunk", "vehicle_ammo", nil, nil, nil, nil, "spider_trash" },
  locomotive = { "fuel" },
  ["ammo-turret"] = { "turret_ammo" },
  ["artillery-turret"] = { "vehicle_ammo" },
  ["artillery-wagon"] = { "vehicle_ammo" },
  boiler = { "fuel", nil, nil, nil, nil, "burnt" },
}

F.resize = setmetatable({}, { __mode = "k" }) -- inventory -> function(size), for one the game itself makes bigger
local function make_inventory(size, per_slot) -- per_slot: a module slot holds one
  size = size or 16
  local slots = {} -- index -> {name, count, quality} or nil
  local inv = {}
  -- An item name, or {name, quality} (2.x ItemWithQualityID: only that quality).
  inv.get_item_count = function(name)
    local n = 0
    local q = false -- (a bare name is normal quality alone, as 2.x counts it)
    if type(name) == "table" then
      q = name.quality ~= "normal" and name.quality or false
      name = name.name
    end
    for i = 1, size do
      if slots[i] and (name == nil or (slots[i].name == name
          and (slots[i].quality or "normal") == (q or "normal"))) then
        n = n + slots[i].count
      end
    end
    return n
  end
  -- Normal quality is stored as nil.
  local function quality_of(stack)
    local q = stack.quality
    if type(q) == "table" then -- a LuaItemStack's LuaQualityPrototype
      q = q.name
    end
    return q ~= "normal" and q or nil
  end
  inv.insert = function(stack)
    local quality = quality_of(stack)
    local left = stack.count or 1
    local data = stack_data(stack)
    for pass = 1, 2 do
      for i = 1, size do
        local slot = slots[i]
        if left > 0 and pass == 1 and slot and slot.name == stack.name and slot.quality == quality
            and same_health(slot, data) then
          local n = math.min(left, (per_slot or stack_size(stack.name)) - slot.count)
          if n > 0 then
            add_to_slot(slot, n, data)
          end
          left = left - n
        elseif left > 0 and pass == 2 and not slot then
          local n = math.min(left, per_slot or stack_size(stack.name))
          slots[i], left = new_slot(stack.name, n, quality, data), left - n
        end
      end
    end
    return (stack.count or 1) - left
  end
  inv.remove = function(stack)
    local quality = quality_of(stack)
    local left = stack.count or 1
    for i = size, 1, -1 do
      local slot = slots[i]
      if left > 0 and slot and slot.name == stack.name and slot.quality == quality then
        local n = math.min(left, slot.count)
        slot.count, left = slot.count - n, left - n
        if slot.count == 0 then
          slots[i] = nil
        end
      end
    end
    return (stack.count or 1) - left
  end
  inv.get_contents = function()
    local out, at = {}, {}
    for i = 1, size do
      local slot = slots[i]
      if slot then
        local key = slot.name .. "/" .. (slot.quality or "normal")
        if not at[key] then
          out[#out + 1] = { name = slot.name, count = 0, quality = slot.quality or "normal" }
          at[key] = out[#out]
        end
        at[key].count = at[key].count + slot.count
      end
    end
    return out
  end
  inv.is_empty = function()
    return next(slots) == nil
  end
  -- (Every slot taken: the alerts' platform storage check, alerts.lua.)
  inv.is_full = function()
    for k = 1, size do
      if not slots[k] then
        return false
      end
    end
    return true
  end
  inv.find_item_stack = function(name)
    local q = "normal" -- (ItemWithQualityID: a bare name is normal quality alone)
    if type(name) == "table" then
      assert(type(name.name) == "string", "find_item_stack{name, quality?}")
      name, q = name.name, name.quality or q
    end
    for k = 1, size do
      if slots[k] and slots[k].name == name and (slots[k].quality or "normal") == q then
        return item_stack(slots, k), k
      end
    end
    return nil
  end
  inv.find_empty_stack = function()
    for i = 1, size do
      if not slots[i] then
        return item_stack(slots, i), i
      end
    end
    return nil
  end
  inv.count_empty_stacks = function()
    local empty = 0
    for i = 1, size do
      if not slots[i] then
        empty = empty + 1
      end
    end
    return empty
  end
  -- Slot filters (the character's middle click): an ItemFilter by slot. A name alone means normal
  -- quality, "=" (2.1's ItemFilter); a table without a quality matches any quality.
  local filters = {}
  inv.supports_filters = function() return true end
  inv.get_filter = function(i)
    assert(i >= 1 and i <= size, "get_filter: index out of range")
    local f = filters[i]
    return f and { name = f.name, quality = f.quality, comparator = f.comparator } or nil
  end
  inv.set_filter = function(i, f)
    assert(i >= 1 and i <= size, "set_filter: index out of range")
    assert(f == nil or type(f) == "string" or (type(f) == "table" and (type(f.name) == "string" or type(f.quality) == "string")),
      "set_filter: an ItemFilter (an item name, or {name, quality?, comparator?}) or nil")
    if type(f) == "string" then
      f = { name = f, quality = "normal", comparator = "=" }
    elseif f then
      f = { name = f.name, quality = f.quality, comparator = f.comparator or "=" }
    end
    filters[i] = f
    return true
  end
  -- The red limit bar of a chest: get_bar() is the first slot machines may not use.
  local bar = size + 1
  inv.supports_bar = function() return true end
  inv.get_bar = function() return bar end
  inv.set_bar = function(b)
    assert(b == nil or (b >= 1 and b <= size + 1), "set_bar: out of range")
    bar = b or size + 1
  end
  inv.valid = true
  inv.sort_and_merge = function()
    -- (Blueprints, books and planners are moved, contents and item_number and all; they come last here.)
    local planners = {}
    for i = 1, size do
      local name = slots[i] and slots[i].name
      if name == "blueprint" or name == "blueprint-book" or name == "deconstruction-planner" or name == "upgrade-planner" then
        planners[#planners + 1], slots[i] = slots[i], nil
      end
    end
    local contents = inv.get_contents()
    table.sort(contents, function(a, b) return a.name < b.name end)
    for i = 1, size do
      slots[i] = nil
    end
    for _, item in ipairs(contents) do
      inv.insert({ name = item.name, count = item.count, quality = item.quality })
    end
    local at = 1
    for _, slot in ipairs(planners) do
      while slots[at] do
        at = at + 1
      end
      slots[at] = slot
    end
  end
  F.resize[inv] = function(n) size = n end
  inv.clear = function()
    for i = 1, size do
      slots[i] = nil
    end
  end
  return setmetatable(inv, {
    __index = function(_, k)
      if type(k) == "number" then
        assert(k >= 1 and k <= size, "LuaInventory: index out of range")
        return item_stack(slots, k)
      end
      error("LuaInventory doesn't contain key " .. tostring(k), 2)
    end,
    __len = function() return size end,
  })
end
F.make_inventory = make_inventory -- for blueprint books' pages (item_stack is defined first)

-- A gun or ammo inventory: numbered slots, read as inv[i] and #inv like the real LuaInventory.
-- The harness changes the slots ({name, count, ammo}) directly.
local function make_slots(size)
  local slots = {}
  local function quality_of(stack) -- (its name, nil for normal; a LuaItemStack has the prototype)
    local q = stack.quality
    q = type(q) == "table" and q.name or q
    return q ~= "normal" and q or nil
  end
  for i = 1, size do
    slots[i] = {}
  end
  local inv = setmetatable({}, {
    __index = function(_, k)
      if type(k) ~= "number" then
        error("LuaInventory doesn't contain key " .. tostring(k), 2)
      end
      assert(k >= 1 and k <= size, "LuaInventory: index out of range")
      local slot = slots[k]
      if not slot.name then
        return strict("LuaItemStack", { valid_for_read = false, clear = function() end }) -- (clearing an empty slot is fine)
      end
      local ip = item_protos[slot.name]
      local proto = strict("LuaItemPrototype", { name = slot.name, magazine_size = ip and ip.magazine_size or nil })
      local clear_fn = function()
        slot.name, slot.count, slot.ammo, slot.quality = nil, nil, nil, nil
      end
      return setmetatable({}, {
        __index = function(_, sk)
          if sk == "valid_for_read" then return slot.name ~= nil end
          if sk == "name" then return slot.name end
          if sk == "count" then return slot.count end
          if sk == "ammo" then return slot.ammo end
          if sk == "prototype" then return proto end
          if sk == "clear" then return clear_fn end
          if sk == "quality" then return slot.quality and qualities[slot.quality] or nil end
          error("LuaItemStack doesn't contain key " .. tostring(sk), 2)
        end,
        __newindex = function(_, sk, sv)
          assert(sk == "count" and slot.name and type(sv) == "number" and sv >= 1, "LuaItemStack: can't write " .. tostring(sk))
          slot.count = sv
        end,
      })
    end,
    __len = function() return size end,
  })
  rawset(inv, "remove", function(stack)
    local left = stack.count or 1
    for k = size, 1, -1 do
      local slot = slots[k]
      if left > 0 and slot.name == stack.name and slot.quality == quality_of(stack) then
        local n = math.min(left, slot.count or 0)
        slot.count, left = (slot.count or 0) - n, left - n
        if slot.count <= 0 then
          slot.name, slot.count, slot.ammo, slot.quality = nil, nil, nil, nil
        end
      end
    end
    return (stack.count or 1) - left
  end)
  -- Shift+click with nothing open sends guns and ammo here (inventory.lua's xfer).
  rawset(inv, "insert", function(stack)
    local left = stack.count or 1
    local quality = quality_of(stack)
    for k = 1, size do
      local slot = slots[k]
      if left > 0 and (not slot.name or (slot.name == stack.name and slot.quality == quality)) then
        local n = math.min(left, stack_size(stack.name) - (slot.count or 0))
        slot.name, slot.count, slot.quality, left = stack.name, (slot.count or 0) + n, quality, left - n
      end
    end
    return (stack.count or 1) - left
  end)
  rawset(inv, "get_item_count", function(name)
    local q = "normal"
    if type(name) == "table" then
      name, q = name.name, name.quality or q
    end
    local n = 0
    for k = 1, size do
      if slots[k].name and (name == nil or (slots[k].name == name and (slots[k].quality or "normal") == q)) then
        n = n + (slots[k].count or 0)
      end
    end
    return n
  end)
  -- (puppet.lua's `mnd` reads what the character holds in every inventory, J20.)
  rawset(inv, "get_contents", function()
    local out, at = {}, {}
    for k = 1, size do
      local name = slots[k].name
      if name then
        if not at[name] then
          out[#out + 1] = { name = name, count = 0, quality = "normal" }
          at[name] = out[#out]
        end
        at[name].count = at[name].count + slots[k].count
      end
    end
    return out
  end)
  return inv, slots
end

-- Transport lines run straight through the entity along its direction. Line 1 is the left lane,
-- line 2 the right. An underground belt's lines 3 and 4 stand for the tunnel: they start at the
-- front edge of the entity and run away from it, so their items are outside it.
local belt_lines = setmetatable({}, { __mode = "k" }) -- entity -> {line index -> items}
local belt_line_lengths = setmetatable({}, { __mode = "k" }) -- entity -> {line index -> length}

function F.set_line_length(entity, index, len)
  belt_line_lengths[entity] = belt_line_lengths[entity] or {}
  belt_line_lengths[entity][index] = len
end

-- An item on a line as get_detailed_contents' LuaItemStack: it reads the item; `count` writes its stack size
-- and clear() takes it off the line (F's pick-up, puppet.lua). Reading an emptied one throws, as the game's.
-- F.belt_stack_writes false: the reference changes nothing (a game that wouldn't let it: the name fallback).
local function belt_stack(items, it)
  local function clear()
    if F.belt_stack_writes == false then
      return
    end
    for k, other in ipairs(items) do
      if other == it then
        table.remove(items, k)
        break
      end
    end
    it.gone = true
  end
  -- (As measured in 2.1: `valid` only while the item is on the line in the same place counted from the front.)
  local function place()
    local n, found = 1, false
    for _, other in ipairs(items) do
      if other == it then
        found = true
      elseif other.position < it.position then
        n = n + 1
      end
    end
    return found and n
  end
  local at, uid = place(), it.unique_id
  local view = setmetatable({}, {
    __index = function(_, k)
      if k == "valid_for_read" then
        return not it.gone
      elseif k == "valid" then
        return place() == at and it.unique_id == uid
      elseif k == "clear" then
        return clear
      end
      if it.gone then
        error("LuaItemStack: an empty stack has no " .. tostring(k), 2)
      end
      if k == "name" then
        return it.name
      elseif k == "count" then
        return it.count or 1
      elseif k == "spoil_percent" then
        return it.spoil or 0
      elseif k == "spoil_tick" then
        return it.spoil_tick or 0
      elseif k == "health" then
        return it.health or 1
      elseif k == "quality" then
        return strict("LuaQualityPrototype", { name = it.quality or "normal" })
      elseif k == "prototype" then
        return strict("LuaItemPrototype", { name = it.name, type = rawget(item_protos[it.name] or {}, "type") or "item" })
      end
      error("LuaItemStack doesn't contain key " .. tostring(k), 2)
    end,
    __newindex = function(_, k, v)
      assert(k == "count", "LuaItemStack: can't write " .. tostring(k))
      assert(not it.gone and type(v) == "number" and v >= 0, "LuaItemStack: bad count")
      if F.belt_stack_writes == false then
        return
      end
      if v == 0 then
        clear()
      else
        it.count = v
      end
    end,
  })
  -- (transfer_stack and set_stack read it, and transfer_stack takes from it, as from a slot.)
  stack_handles[view] = { setmetatable({}, {
    __index = function() return not it.gone and it or nil end,
    __newindex = function(_, _, v)
      assert(v == nil, "a belt's stack is only emptied")
      clear()
    end,
  }), 1 }
  return view
end

local function make_transport_line(e, index)
  local items = belt_lines[e][index]
  local angle = e.direction / 16 * 2 * math.pi
  local fx, fy = math.sin(angle), -math.cos(angle)
  local rx, ry = -fy, fx
  -- As measured in 2.1.23 (live_check): a line's position 0 is at the belt's exit edge and grows
  -- backwards; the lanes are 0.234 tiles either side of the centre.
  local lane = (index % 2 == 1) and -0.234 or 0.234
  -- A splitter of 8 lines (spawned with lines = 8), as BELT-RULES.md measured 2.1's: lines 1-2 and 5-6 the left
  -- half's (looking the way items go), 3-4 and 7-8 the right's, 68 and 188 steps from its centre; the inputs
  -- (179 steps) end 51 steps past its centre, the outputs (128) at its front edge.
  local split8 = belt_lines[e] and #belt_lines[e] == 8 and F.datas[e] and F.datas[e].type == "splitter"
  if split8 then
    lane = ({ -188, -68, 68, 188 })[(index - 1) % 4 + 1] / 256
  end
  local line
  -- (F.renew_lines(entity): the game made it new lines; those handed out before are dead, `valid` false.)
  local born = F.line_age and F.line_age[e] or 0
  local function live()
    return e.valid and born == (F.line_age and F.line_age[e] or 0)
  end
  line = strict("LuaTransportLine", {
    line_length = (belt_line_lengths[e] and belt_line_lengths[e][index])
      or (split8 and (index <= 4 and 179 / 256 or 0.5) or (F.datas[e] and F.datas[e].type == "loader" and 0.5) or 1),
    -- As in 2.1.23: item 1 is the front one (the lowest position), and the map position comes second.
    get_item_position = function(k)
      local sorted = {}
      for _, it in ipairs(items) do
        sorted[#sorted + 1] = it
      end
      table.sort(sorted, function(a, b) return a.position < b.position end)
      local it = assert(sorted[k], "get_item_position: no item " .. tostring(k))
      return it.position, line.get_line_item_position(it.position)
    end,
    get_detailed_contents = function()
      F.detailed_reads = (F.detailed_reads or 0) + 1
      if not live() then
        error("LuaTransportLine API call when LuaTransportLine was invalid.", 2)
      end
      -- Front first (the lowest position), as the game returns them and as get_item_position counts;
      -- items put at the same position keep the order they were put in.
      local order = {}
      for k, it in ipairs(items) do
        order[k] = { it = it, k = k }
      end
      table.sort(order, function(a, b)
        if a.it.position ~= b.it.position then
          return a.it.position < b.it.position
        end
        return a.k < b.k
      end)
      local out = {}
      for _, o in ipairs(order) do
        local it = o.it
        out[#out + 1] = strict("DetailedItemOnLine", {
          stack = belt_stack(items, it),
          position = it.position,
          unique_id = it.unique_id,
        })
      end
      return out
    end,
    -- Every item on the line, stacks counted by their size.
    get_item_count = function()
      local n = 0
      for _, it in ipairs(items) do
        n = n + (it.count or 1)
      end
      return n
    end,
    -- Fast transfer on belts (ui_actions.lua): totals, taking items off, putting them on.
    get_contents = function()
      local out, at = {}, {}
      for _, it in ipairs(items) do
        local key = it.name .. "/" .. (it.quality or "normal")
        if not at[key] then
          out[#out + 1] = { name = it.name, count = 0, quality = it.quality or "normal" }
          at[key] = out[#out]
        end
        at[key].count = at[key].count + (it.count or 1)
      end
      return out
    end,
    remove_item = function(stack)
      assert(type(stack) == "table" and stack.name, "remove_item(items)")
      local left = stack.count or 1
      for k = #items, 1, -1 do
        if left > 0 and items[k].name == stack.name and (items[k].quality or "normal") == (stack.quality or "normal") then
          table.remove(items, k)
          left = left - 1
        end
      end
      return (stack.count or 1) - left
    end,
    can_insert_at_back = function()
      return #items < 4
    end,
    can_insert_at = function(pos)
      assert(type(pos) == "number", "can_insert_at(position)")
      if #items >= 4 then
        return false
      end
      for _, it in ipairs(items) do
        if math.abs((it.position or 0) - pos) < 0.24 then
          return false
        end
      end
      return true
    end,
    total_segment_length = (belt_line_lengths[e] and belt_line_lengths[e][index])
      or (split8 and (index <= 4 and 179 / 256 or 0.5) or (F.datas[e] and F.datas[e].type == "loader" and 0.5) or 1),
    input_lines = {},
    output_lines = {},
    -- (A copy: what is put on the line stays in the stack given, whatever its count; measured in 2.1.28.)
    insert_at = function(pos, stack, size)
      assert(type(pos) == "number" and stack.name and size == 1, "insert_at(position, items, belt_stack_size)")
      if pos > line.line_length or not line.can_insert_at(pos) then
        return false
      end
      F.next_item_id = (F.next_item_id or 9000) + 1
      local quality = type(stack.quality) == "table" and stack.quality.name or stack.quality
      local data = stack_data(stack)
      items[#items + 1] = { name = stack.name, quality = quality ~= "normal" and quality or nil, position = pos,
        unique_id = F.next_item_id, spoil = data.spoil, health = data.health }
      return true
    end,
    insert_at_back = function(stack)
      assert(type(stack) == "table" and stack.name and (stack.count or 1) == 1, "insert_at_back(items)")
      if #items >= 4 then
        return false
      end
      F.next_item_id = (F.next_item_id or 9000) + 1
      local quality = type(stack.quality) == "table" and stack.quality.name or stack.quality
      local data = stack_data(stack)
      items[#items + 1] = { name = stack.name, quality = quality ~= "normal" and quality or nil, position = 0.125 * #items,
        unique_id = F.next_item_id, spoil = data.spoil, health = data.health }
      return true
    end,
    owner = e,
    valid = true,
    get_line_item_position = function(position)
      local p = e.position
      local along = index <= 2 and 0.5 - position or 0.5 + position
      if split8 then
        along = (index <= 4 and 51 / 256 or 0.5) - position
      elseif F.datas[e] and F.datas[e].type == "loader" then
        -- (A 1x2 loader's lanes lie on its belt's side: ahead of its middle filling, behind it draining.)
        along = (F.datas[e].loader_type == "input" and -0.5 or 1) - position
      end
      return { x = p.x + fx * along + rx * lane, y = p.y + fy * along + ry * lane }
    end,
  })
  -- #line: the number of item stacks on it (2.1.23: a stack from a stack inserter is one entry).
  getmetatable(line).__len = function() return #items end
  -- line[k]: the k-th stack from the front, a LuaItemStack (2.1.24: `line[1].name`).
  local strict_index = getmetatable(line).__index
  getmetatable(line).__index = function(t, k)
    if type(k) == "number" then
      local sorted = {}
      for _, it in ipairs(items) do
        sorted[#sorted + 1] = it
      end
      table.sort(sorted, function(a, b) return a.position < b.position end)
      local it = assert(sorted[k], "line[k]: no item " .. tostring(k))
      F.stack_reads = (F.stack_reads or 0) + 1
      return belt_stack(items, it)
    end
    if k == "valid" then
      return live()
    end
    return strict_index(t, k)
  end
  return line
end

-- Interrupts as the game keeps them (checked in 2.1.24): a copy in every schedule, so get_interrupts
-- gives fresh tables and set_interrupts takes whatever it is given, while change_interrupt and
-- rename_interrupt change every schedule of the force (`lists()`: each schedule's list, as a
-- holder {list}) that has the name, and a rename to a name the force uses does nothing.
local function interrupt_copy(v)
  if type(v) ~= "table" or getmetatable(v) ~= nil then
    return v
  end
  local out = {}
  for k, x in pairs(v) do
    out[k] = interrupt_copy(x)
  end
  return out
end

local function interrupt_methods(holder, lists)
  return {
    get_interrupts = function() return interrupt_copy(holder.list) end,
    change_interrupt = function(i, int)
      local mine = assert(holder.list[i], "change_interrupt: no interrupt " .. tostring(i))
      assert(int.name == mine.name, "change_interrupt: the names must match")
      for _, h in ipairs(lists()) do
        for k, other in ipairs(h.list) do
          if other.name == int.name then
            h.list[k] = interrupt_copy(int)
          end
        end
      end
    end,
    rename_interrupt = function(old, new)
      assert(type(old) == "string" and type(new) == "string", "rename_interrupt(old_name, new_name)")
      for _, h in ipairs(lists()) do
        for _, other in ipairs(h.list) do
          if other.name == new then
            return
          end
        end
      end
      for _, h in ipairs(lists()) do
        for _, other in ipairs(h.list) do
          if other.name == old then
            other.name = new
          end
        end
      end
    end,
  }
end

-- The names of the LuaSchedule calls that changed a schedule, in order (a harness empties it).
F.schedule_calls = {}
-- True: the trains of a group share its records and interrupts, as in the game (each has its own `current`). Off for the
-- harnesses that give a group's trains schedules of their own.
F.share_groups = false
-- A LuaSchedule call that raises (its name), and drag_record taken as "in front of the record at `to`".
F.schedule_breaks = nil
F.drag_in_front = false

-- LuaSchedule's calls that change a part of a schedule, on tables {records, current, ticks_in_station}. As in 2.1.28:
-- each keeps the current stop (`current` moves with its record) and the time waited there, but remove_record of the
-- current one, which goes on to the next. scheds(): the schedule and those that share it; filled(rec): a record as the
-- game gives it; changed(): called after each.
local function record_calls(scheds, filled, changed)
  local function list()
    return scheds()[1].records
  end
  local function index_of(pos, what)
    assert(type(pos) == "table" and pos.interrupt_index == nil, what .. "(ScheduleRecordPosition)")
    return pos.schedule_index
  end
  local function waits_of(pos, what)
    local rec = assert(list()[index_of(pos, what)], what .. ": no such record")
    return rec.wait_conditions or {}
  end
  local function edit(name, fn)
    return function(...)
      F.schedule_calls[#F.schedule_calls + 1] = name
      assert(F.schedule_breaks ~= name, name .. ": broken by the harness")
      local out
      for _, s in ipairs(scheds()) do
        out = fn(s, ...)
      end
      changed()
      return out
    end
  end
  local function edit_waits(name, fn)
    return edit(name, function(s, pos, ...)
      local rec = assert(s.records[index_of(pos, name)], name .. ": no such record")
      rec.wait_conditions = interrupt_copy(rec.wait_conditions or {})
      fn(rec.wait_conditions, ...)
    end)
  end
  local calls = {
    get_record = function(pos) return interrupt_copy(list()[index_of(pos, "get_record")]) end,
    get_record_count = function() return #list() end,
    get_wait_conditions = function(pos) return interrupt_copy(waits_of(pos, "get_wait_conditions")) end,
    get_wait_condition = function(pos, i) return interrupt_copy(waits_of(pos, "get_wait_condition")[i]) end,
    get_wait_condition_count = function(pos) return #waits_of(pos, "get_wait_condition_count") end,
    add_record = edit("add_record", function(s, d)
      assert(type(d.station) == "string" or (d.rail and d.rail.valid), "add_record: station or rail")
      for _, w in ipairs(d.wait_conditions or {}) do
        assert(type(w.type) == "string", "add_record: a wait condition needs a type")
      end
      local at = d.index and index_of(d.index, "add_record") or #s.records + 1
      assert(at >= 1 and at <= #s.records + 1, "add_record: index out of range")
      table.insert(s.records, at, filled(d))
      if at <= s.current and #s.records > 1 then
        s.current = s.current + 1
      end
      return at
    end),
    remove_record = edit("remove_record", function(s, pos)
      local i = index_of(pos, "remove_record")
      if s.records[i] then
        table.remove(s.records, i)
        -- (checked live: the records after it move up; past the end it wraps to the first)
        if i < s.current then
          s.current = s.current - 1
        elseif i == s.current then
          s.ticks_in_station = 0
          if s.current > #s.records then
            s.current = 1
          end
        end
      end
    end),
    drag_record = edit("drag_record", function(s, from, to, interrupt)
      assert(interrupt == nil and s.records[from] and s.records[to], "drag_record(from, to)")
      local going = s.records[s.current]
      table.insert(s.records, (F.drag_in_front and from < to) and to - 1 or to, table.remove(s.records, from))
      for i, rec in ipairs(s.records) do
        if rawequal(rec, going) then
          s.current = i
        end
      end
    end),
    clear_records = edit("clear_records", function(s) s.records, s.current, s.ticks_in_station = {}, 1, 0 end),
    set_allow_unloading = edit("set_allow_unloading", function(s, pos, allow)
      assert(type(allow) == "boolean", "set_allow_unloading(position, boolean)")
      assert(s.records[index_of(pos, "set_allow_unloading")], "set_allow_unloading: no such record").allows_unloading = allow
    end),
    add_wait_condition = edit_waits("add_wait_condition", function(waits, i, kind)
      assert(type(kind) == "string" and i >= 1 and i <= #waits + 1, "add_wait_condition(position, index, type)")
      table.insert(waits, i, { type = kind, compare_type = "and" })
    end),
    remove_wait_condition = edit_waits("remove_wait_condition", function(waits, i)
      assert(waits[i], "remove_wait_condition: no such condition")
      table.remove(waits, i)
    end),
    change_wait_condition = edit_waits("change_wait_condition", function(waits, i, w)
      assert(waits[i] and type(w) == "table" and type(w.type) == "string", "change_wait_condition(position, index, WaitCondition)")
      waits[i] = interrupt_copy(w)
      waits[i].compare_type = w.compare_type or "and"
    end),
    set_wait_condition_mode = edit_waits("set_wait_condition_mode", function(waits, i, mode)
      assert(waits[i] and (mode == "and" or mode == "or"), "set_wait_condition_mode(position, index, mode)")
      waits[i].compare_type = mode
    end),
  }
  return calls
end

-- A LuaTrain of these carriages. Its schedule is a 2.x LuaSchedule: get_records (nil when
-- empty), set_records, go_to_station, current, group and record_calls'. The harness changes the rest through
-- F.train_data[train].
local function make_train(carriages, single_type)
  F.next_train = F.next_train + 1
  -- (ticks_in_station and tick_of_last_activity for the wait progress, S5: the harness sets them
  -- through F.train_schedules[train].)
  local sched = { current = 1, records = {}, group = "", ticks_in_station = 0, tick_of_last_activity = 0 }
  local td
  local holder = { list = {} }
  local function force_lists()
    local out = {}
    local force = carriages[1].force
    for _, train in pairs(F.trains) do
      local h, front = F.train_interrupts[train], F.train_data[train].carriages[1]
      if h and front.valid and front.force == force then
        out[#out + 1] = h
      end
    end
    return out
  end
  local methods = interrupt_methods(holder, force_lists)
  -- This train and the others of its group that share its schedule (F.share_groups).
  local function sharers()
    local out = { sched }
    for _, train in pairs(F.trains) do
      local other = F.train_schedules[train]
      if F.share_groups and sched.group ~= "" and other ~= sched and other.group == sched.group then
        out[#out + 1] = other
      end
    end
    return out
  end
  local edits = record_calls(sharers, function(d)
    return { station = d.station, rail = d.rail, rail_direction = d.rail_direction, temporary = d.temporary,
      created_by_interrupt = d.created_by_interrupt, wait_conditions = interrupt_copy(d.wait_conditions), allows_unloading = d.allows_unloading }
  end, function() end)
  local schedule = setmetatable({}, {
    __index = function(_, k)
      if k == "current" or k == "group" or k == "ticks_in_station" or k == "tick_of_last_activity" then
        return sched[k]
      elseif edits[k] then
        return edits[k]
      elseif k == "get_records" then
        return function()
          if #sched.records == 0 then
            return nil
          end
          local out = {}
          for i, r in ipairs(sched.records) do
            out[i] = interrupt_copy(r)
          end
          return out
        end
      elseif k == "set_records" then
        return function(records)
          for _, r in ipairs(records) do
            assert(r.station or r.rail, "set_records: a record needs a station or a rail")
            assert(r.rail == nil or r.rail.valid, "set_records: rail must be a LuaEntity")
            for _, w in ipairs(r.wait_conditions or {}) do
              assert(type(w.type) == "string", "set_records: a wait condition needs a type")
            end
          end
          F.schedule_calls[#F.schedule_calls + 1] = "set_records"
          -- the real game sends the train back to the first record, stops it dead and forgets its wait (checked live)
          for _, s in ipairs(sharers()) do
            s.records, s.current, s.ticks_in_station = interrupt_copy(records), 1, 0
          end
          td.speed = 0
        end
      elseif k == "go_to_station" then
        return function(i)
          assert(i >= 1 and i <= #sched.records, "go_to_station: no record " .. tostring(i))
          F.schedule_calls[#F.schedule_calls + 1] = "go_to_station"
          sched.current, sched.ticks_in_station, td.speed = i, 0, 0 -- (it stops dead, or waits again: 2.1.28)
          td.manual_mode = false -- as the real go_to_station (checked live)
        end
      elseif methods[k] then
        return methods[k]
      elseif k == "set_interrupts" then
        return function(list)
          for _, int in ipairs(list) do
            assert(type(int.name) == "string", "set_interrupts: an interrupt needs a name")
            for _, w in ipairs(int.conditions or {}) do
              assert(type(w.type) == "string", "set_interrupts: a condition needs a type")
            end
            for _, r in ipairs(int.targets or {}) do
              assert(r.station or (r.rail and r.rail.valid), "set_interrupts: a target needs a station or a rail")
            end
          end
          F.schedule_calls[#F.schedule_calls + 1] = "set_interrupts"
          holder.list = interrupt_copy(list)
          for _, train in pairs(F.trains) do
            if F.share_groups and sched.group ~= "" and F.train_schedules[train].group == sched.group then
              F.train_interrupts[train].list = interrupt_copy(list)
            end
          end
        end
      end
      error("LuaSchedule doesn't contain key " .. tostring(k), 2)
    end,
  })
  td = {
    id = F.next_train, state = defines.train_state.no_schedule, manual_mode = false, speed = 0, valid = true,
    carriages = carriages, get_schedule = function() return schedule end, group = "",
    -- (A path, LuaRailPath-like {valid, total_distance, travelled_distance}, the harness gives one: S6.)
    has_path = false,
  }
  td.front_stock = carriages[1]
  td.cargo_wagons, td.fluid_wagons = {}, {}
  for _, c in ipairs(carriages) do
    local ct = c.type or single_type
    if ct == "cargo-wagon" then
      td.cargo_wagons[#td.cargo_wagons + 1] = c
    elseif ct == "fluid-wagon" then
      td.fluid_wagons[#td.fluid_wagons + 1] = c
    end
  end
  -- An item name or an ItemFilter {name, quality}, over its cargo wagons.
  td.get_item_count = function(item)
    assert(type(item) == "string" or type(item) == "table", "get_item_count(ItemFilter)")
    local n = 0
    for _, c in ipairs(td.cargo_wagons) do
      local inv = F.inventories[c] and F.inventories[c].cargo
      n = n + (inv and inv.get_item_count(item) or 0)
    end
    return n
  end
  td.get_fluid_count = function() return 0 end
  -- Items in its cargo wagons ({name, count, quality}); no fluids.
  td.get_contents = function()
    local out = {}
    for _, c in ipairs(td.carriages) do
      local inv = F.inventories[c] and F.inventories[c].cargo
      for _, it in ipairs(inv and inv.get_contents() or {}) do
        out[#out + 1] = it
      end
    end
    return out
  end
  td.get_fluid_contents = function() return {} end
  td.locomotives = { front_movers = {}, back_movers = {} }
  -- path: a LuaRailPath-like {valid, current, size, rails} the harness sets (nil: no path)
  local optional = { station = true, path_end_stop = true, path = true }
  local train = setmetatable({}, {
    __index = function(_, k)
      local v = td[k]
      if v == nil and not optional[k] then
        error("LuaTrain doesn't contain key " .. tostring(k), 2)
      end
      return v
    end,
    __newindex = function(_, k, v)
      if k == "group" then
        -- 2.1: joining a group takes the group's schedule; the schedule says the group too
        assert(type(v) == "string", "LuaTrain.group is a string")
        for other, s in pairs(F.train_schedules) do
          if F.share_groups and v ~= "" and s ~= sched and s.group == v then
            sched.records, holder.list = interrupt_copy(s.records), interrupt_copy(F.train_interrupts[other].list)
          end
        end
        td.group, sched.group = v, v
        for _, other in pairs(v ~= "" and not F.share_groups and F.trains or {}) do
          local od = F.train_data[other]
          if od ~= td and od.group == v and od.carriages[1].valid then
            sched.records, holder.list = F.train_schedules[other].records, interrupt_copy(F.train_interrupts[other].list)
          end
        end
        if sched.current > #sched.records then
          sched.current = 1
        end
        return
      end
      assert(k == "manual_mode", "LuaTrain: can't write " .. tostring(k))
      td.manual_mode = v
    end,
  })
  F.train_data[train] = td
  F.train_interrupts[train] = holder
  F.train_schedules[train] = sched
  F.trains[td.id] = train
  return train
end

-- Makes one train of these carriages (rolling stock entities, front first).
function F.couple(...)
  local carriages = { ... }
  -- The trains they made alone are gone, as in the game.
  for id, old in pairs(F.trains) do
    for _, c in ipairs(F.train_data[old].carriages) do
      for _, mine in ipairs(carriages) do
        if c == mine then
          F.trains[id] = nil
        end
      end
    end
  end
  local train = make_train(carriages)
  for _, carriage in ipairs(carriages) do
    F.train_setters[carriage](train)
  end
  return train
end

-- A logistic section: `filters` as LogisticFilter ({value = {type, name, quality, comparator},
-- min, max?}), checked when written.
-- A section in a group shares its filters with every other section of that group
-- (F.logistic_groups[name]). `signals`: a constant combinator's, which also takes virtual signals and
-- fluids. F.section_writes counts the writes of `filters`.
F.logistic_groups = {}
F.section_writes = 0
local function make_section(group, is_manual, signals)
  local filters = group and (F.logistic_groups[group] or {}) or {}
  local fields = { active = true, multiplier = 1, group = group or "", is_manual = is_manual ~= false }
  return setmetatable({}, {
    __index = function(_, k)
      if k == "filters" then
        return group and (F.logistic_groups[group] or {}) or filters
      elseif fields[k] ~= nil then
        return fields[k]
      end
      error("LuaLogisticSection doesn't contain key " .. tostring(k), 2)
    end,
    __newindex = function(_, k, v)
      if k == "active" or k == "multiplier" then
        fields[k] = v
        return
      end
      if k == "group" then
        -- Joining a group takes its filters (a new name makes the group); "" leaves it, keeping them.
        assert(type(v) == "string", "LuaLogisticSection.group is a string")
        if v == "" then
          filters = group and (F.logistic_groups[group] or {}) or filters
          group = nil
        else
          F.logistic_groups[v] = F.logistic_groups[v] or filters
          group = v
        end
        fields.group = v
        return
      end
      assert(k == "filters", "LuaLogisticSection: can't write " .. tostring(k))
      for _, f in ipairs(v) do
        assert(f.value and f.value.name, "a logistic filter needs value {type, name, quality}") -- (no type: an item's, says 2.1.28)
        assert(f.value.quality or f.min == 0, "a logistic filter with a minimum needs a quality")
        assert(not signals or f.min == 0 or (f.value.comparator or "=") == "=", "a logistic filter with a minimum takes no quality range")
        -- (A group shared with a combinator also holds signals and fluids.)
        assert(signals or (f.value.type or "item") ~= "item" or item_protos[f.value.name], "unknown item " .. tostring(f.value.name))
        assert(type(f.min) == "number" and (f.max == nil or f.max >= f.min), "a logistic filter needs min <= max")
      end
      assert(#v <= 1000, "a section has room for 1000 filters")
      F.section_writes = F.section_writes + 1
      filters = v
      if group then
        F.logistic_groups[group] = v
      end
    end,
  })
end

-- Something with logistic sections: a requester chest's LuaLogisticSections or the character's
-- requester LuaLogisticPoint (which also has enabled and trash_not_requested).
-- F.drop_empty_groups: a group goes with its last section (what the game does isn't documented).
local added_sections = {}
local function make_sections(point, first)
  local sections = { first }
  local fields = { enabled = true, trash_not_requested = false, targeted_items_deliver = {}, targeted_items_pickup = {} }
  return setmetatable({}, {
    __index = function(_, k)
      if k == "get_section" then
        return function(i) return sections[i] end
      elseif k == "add_section" then
        return function(group)
          assert(group == nil or type(group) == "string", "add_section(group?)")
          sections[#sections + 1] = make_section(group ~= "" and group or nil)
          added_sections[sections[#sections]] = true
          return sections[#sections]
        end
      elseif k == "remove_section" then
        return function(i)
          assert(sections[i], "remove_section: no section " .. tostring(i))
          if not sections[i].is_manual then
            return false
          end
          local gone = table.remove(sections, i)
          added_sections[gone] = nil
          local empty = F.drop_empty_groups == true
          for sec in pairs(added_sections) do
            empty = empty and sec.group ~= gone.group
          end
          if empty then
            F.logistic_groups[gone.group] = nil
          end
          return true
        end
      elseif k == "sections" then
        local copy = {}
        for i, sec in ipairs(sections) do
          copy[i] = sec
        end
        return copy
      elseif k == "sections_count" then
        return #sections
      elseif point and k == "logistic_network" then
        return F.network
      elseif point and fields[k] ~= nil then
        return fields[k]
      end
      error((point and "LuaLogisticPoint" or "LuaLogisticSections") .. " doesn't contain key " .. tostring(k), 2)
    end,
    __newindex = function(_, k, v)
      assert(point and fields[k] ~= nil, "can't write " .. tostring(k))
      fields[k] = v
    end,
  })
end

-- A LuaLogisticCell of a roboport (or another owner) with its two radii (squares round the owner).
local function in_square(owner, r, position)
  assert(type(position) == "table", "a position")
  local x, y = position.x or position[1], position.y or position[2]
  return math.abs(x - owner.position.x) <= r and math.abs(y - owner.position.y) <= r
end

function F.make_cell(owner, logistic_radius, construction_radius)
  return strict("LuaLogisticCell", {
    valid = true, owner = owner, logistic_radius = logistic_radius, construction_radius = construction_radius,
    mobile = owner.type ~= "roboport",
    charging_robots = {}, to_charge_robots = {},
    stationed_logistic_robot_count = 0, stationed_construction_robot_count = 0,
    charging_robot_count = 0, to_charge_robot_count = 0,
    is_in_construction_range = function(position) return in_square(owner, construction_radius, position) end,
  })
end

-- A LuaLogisticNetwork for F.network: robot counts and contents ({{name, count}, ...}).
-- `cells` (optional): its LuaLogisticCells (F.make_cell).
function F.make_network(id, robots, contents, cells)
  local own_cells = cells or F.network_cells or {}
  local fields = {
    valid = true, network_id = id,
    available_logistic_robots = robots[1], all_logistic_robots = robots[2],
    available_construction_robots = robots[3], all_construction_robots = robots[4],
    cells = own_cells, storages = {}, providers = {}, active_providers = {}, requesters = {},
    construction_robots = {}, logistic_robots = {}, custom_name = "",
    find_cell_closest_to = function(position)
      assert(type(position) == "table", "find_cell_closest_to(position)")
      local x, y = position.x or position[1], position.y or position[2]
      local best, best_d
      for _, c in pairs(own_cells) do
        local d = (c.owner.position.x - x) ^ 2 + (c.owner.position.y - y) ^ 2
        if not best_d or d < best_d then
          best, best_d = c, d
        end
      end
      return best
    end,
    get_contents = function()
      local out = {}
      for _, c in ipairs(contents) do
        out[#out + 1] = { name = c[1], count = c[2], quality = c[3] or "normal" }
      end
      return out
    end,
    get_item_count = function(item)
      assert(type(item) == "string" or type(item) == "table", "get_item_count(item)")
      local n, q = 0, type(item) == "table" and item.quality or "normal"
      for _, c in ipairs(contents) do
        if c[1] == (type(item) == "table" and item.name or item) and (c[3] or "normal") == q then
          n = n + c[2]
        end
      end
      return n
    end,
  }
  return setmetatable({}, {
    __index = function(_, k)
      if fields[k] ~= nil then
        return fields[k]
      end
      error("LuaLogisticNetwork doesn't contain key " .. tostring(k), 2)
    end,
    __newindex = function(_, k, v)
      assert(k == "custom_name", "LuaLogisticNetwork: can't write " .. tostring(k))
      fields.custom_name = tostring(v)
    end,
  })
end

F.proxies = setmetatable({}, { __mode = "k" }) -- target -> its item-request-proxy
-- A carriage's ghost -> what the blueprint gave it: {group, manual_mode, filter (its first slot's), plans
-- (BlueprintInsertPlans), wished (equipment), records, interrupts}. Only `revive` hands it on: a script can't read the
-- ghost's train. A car's or spidertron's ghost too (its trunk, sections, name and grid read as nothing, 2.1.28): {filter,
-- filters (its logistic section's), label, color, wished, plans, gunner (driver_is_gunner)}.
F.ghost_trains = setmetatable({}, { __mode = "k" })
-- The keys LuaEntity's __index works out itself, whatever the entity's data holds.
local WORKED_OUT = { bounding_box = true, force_index = true, surface_index = true, item_request_proxy = true,
  item_requests = true, previous_recipe = true }

local function make_entity(surface, params)
  local proto = entity_protos[params.name]
  assert(proto, "unknown entity " .. tostring(params.name))
  local pos = params.position
  local data = {
    valid = true, name = proto.name, type = proto.type,
    position = { x = pos.x or pos[1], y = pos.y or pos[2] },
    direction = params.direction or 0, surface = surface,
    force = params.force and (type(params.force) == "string" and forces[params.force] or params.force) or forces.neutral,
    prototype = proto, health = 100, max_health = 100, minable = true, rotatable = proto.rotatable, destructible = true,
    object_name = "LuaEntity",
    last_user = params.last_user,
    quality = qualities[params.quality or "normal"] or strict("LuaQualityPrototype", { name = params.quality }),
  }
  data.get_health_ratio = function() return data.health / data.max_health end
  if proto.type == "tree" then
    -- (Counted from 1, as graphics_variation is; a tree with 3 leaf pictures has 4 stages, the last bare.)
    data.graphics_variation = params.graphics_variation or 1
    data.tree_color_index, data.tree_color_index_max = params.tree_color_index or 1, proto.tree_color_count or 1
    data.tree_stage_index, data.tree_stage_index_max = params.tree_stage_index or 1, 4
    data.tree_gray_stage_index, data.tree_gray_stage_index_max = params.tree_gray_stage_index or 1, 4
  end
  if proto.type == "character-corpse" then
    -- No player's (the bridge's own character's), as 2.1.24 says for one: 65536.
    data.character_corpse_player_index = params.character_corpse_player_index or 65536
  end
  if proto.type == "rail-signal" or proto.type == "rail-chain-signal" then
    data.signal_state = 1 -- defines.signal_state.closed
    data.rail_layer = params.rail_layer or 0 -- defines.rail_layer.ground
  end
  if proto.type == "rail-chain-signal" then
    data.chain_signal_state = 3 -- defines.chain_signal_state.none_open
  end
  data.to_be_deconstructed = function() return F.decon_marks[data.self] == true end
  data.to_be_upgraded = function() return F.upgrade_marks[data.self] ~= nil end
  -- 2.1: the target's prototype and quality (B7: rolling stock upgrades are quality upgrades in the base game).
  data.get_upgrade_target = function()
    local target = F.upgrade_marks[data.self]
    return target, target and qualities[F.upgrade_qualities[data.self] or "normal"] or nil
  end
  data.order_deconstruction = function(force)
    assert(force, "order_deconstruction(force)")
    F.decon_marks[data.self] = true
    raise("on_marked_for_deconstruction", { entity = data.self })
    return true
  end
  data.cancel_deconstruction = function(force)
    assert(force, "cancel_deconstruction(force)")
    F.decon_marks[data.self] = nil
    raise("on_cancelled_deconstruction", { entity = data.self })
  end
  data.order_upgrade = function(p)
    assert(p.force and p.target and p.target.name, "order_upgrade{target, force}")
    if data.ghost_prototype then
      -- 2.1.28, measured: a ghost becomes the other one at once, the same entity with all its settings; no event.
      data.ghost_name, data.ghost_prototype = p.target.name, entity_protos[p.target.name]
      data.ghost_type = entity_protos[p.target.name].type
      data.quality = qualities[p.target.quality or "normal"]
      return true
    end
    F.upgrade_marks[data.self] = entity_protos[p.target.name]
    F.upgrade_qualities[data.self] = p.target.quality ~= "normal" and p.target.quality or nil
    raise("on_marked_for_upgrade", { entity = data.self, target = entity_protos[p.target.name] })
    return true
  end
  data.cancel_upgrade = function(force)
    assert(force, "cancel_upgrade(force)")
    F.upgrade_marks[data.self] = nil
    F.upgrade_qualities[data.self] = nil
    raise("on_cancelled_upgrade", { entity = data.self })
    return true
  end
  if proto.type == "tile-ghost" then
    assert(tile_protos[params.inner_name], "tile-ghost: unknown tile " .. tostring(params.inner_name))
    data.ghost_name = params.inner_name
  end
  if proto.type == "item-request-proxy" then
    assert(params.target and params.target.valid and type(params.modules) == "table",
      "item-request-proxy: create_entity{target = entity, modules = {BlueprintInsertPlan...}}")
    data.proxy_target = params.target
    data.insert_plan = params.modules
    -- What it is to take out (BlueprintInsertPlan, 2.0's removal_plan); `item_requests` is the insert plan's
    -- items summed ([{name, count, quality}], read in __index as the game works it out).
    data.removal_plan = params.removal_plan or {}
  end
  if proto.type == "entity-ghost" then
    -- 2.x: the modules it is to get (BlueprintInsertPlan), and what they add up to.
    data.insert_plan = {}
    data.ghost_name = params.inner_name
    data.ghost_prototype = entity_protos[params.inner_name]
    data.ghost_type = entity_protos[params.inner_name].type
    local ghost_recipe = params.recipe
    local ghost_recipe_quality = qualities.normal
    if data.ghost_type == "assembling-machine" or data.ghost_type == "furnace" then
      data.get_recipe = function()
        return ghost_recipe and forces.player.recipes[ghost_recipe] or nil, ghost_recipe and ghost_recipe_quality or nil
      end
    end
    if data.ghost_type == "assembling-machine" then
      data.set_recipe = function(name, quality)
        assert(quality == nil or (name ~= nil and qualities[quality]), "set_recipe(name, quality?)")
        ghost_recipe_quality = qualities[quality or "normal"]
        if name ~= nil and not forces.player.recipes[name] then
          error("Unknown recipe " .. tostring(name))
        end
        ghost_recipe = name
        return {}
      end
    end
    data.item_requests = params.item_requests
    if data.ghost_type == "underground-belt" then
      data.belt_to_ground_type = params.type or "input"
    elseif data.ghost_type == "linked-belt" then
      data.linked_belt_type = params.type or "input"
    elseif data.ghost_type == "logistic-container" or data.ghost_type == "roboport" then
      local gm = data.ghost_prototype.logistic_mode
      local sections = make_sections(true)
      data.get_logistic_sections = function() return sections end
      data.get_logistic_point = function(i) return sections end
      if gm == "requester" then
        data.request_from_buffers = false
      elseif gm == "storage" then
        local gfilter = nil
        data.get_filter = function(i)
          assert(i == 1, "a storage chest has one filter")
          return gfilter and { name = item_protos[gfilter.name], quality = { name = gfilter.quality or "normal" } } or nil
        end
        data.set_filter = function(...)
          local i, item = ...
          assert(i == 1 and (select("#", ...) == 1 or item ~= nil), "set_filter(1) clears; set_filter(1, item) sets")
          if item == nil then
            gfilter = nil
          elseif type(item) == "table" then
            assert(item_protos[item.name], "unknown item " .. tostring(item.name))
            gfilter = { name = item.name, quality = item.quality or "normal" }
          else
            assert(item_protos[item], "unknown item " .. tostring(item))
            gfilter = { name = item, quality = "normal" }
          end
        end
      end
    elseif data.ghost_type == "display-panel" then
      data.display_panel_text = ""
    elseif data.ghost_type == "car" or data.ghost_type == "spider-vehicle" then
      data.get_logistic_sections = function() return nil end
      data.orientation = params.orientation or 0
    elseif data.ghost_type == "inserter" then
      data.use_filters = params.use_filters == true
      data.inserter_filter_mode = params.inserter_filter_mode or "whitelist"
      data.inserter_stack_size_override = params.inserter_stack_size_override or 0
    end
    -- A rolling stock ghost faces its way by orientation; its direction reads north (issue #13: the
    -- client drew every train ghost facing one way). Reviving it builds the carriage turned so.
    local stock = { locomotive = true, ["cargo-wagon"] = true, ["fluid-wagon"] = true, ["artillery-wagon"] = true }
    local stock_direction
    if stock[data.ghost_type] then
      stock_direction = data.direction
      data.orientation = (params.orientation or data.direction / 16) % 1
      data.direction = 0
    end
    -- Fills the ghost in: the real entity where it stood (2.x returns collided items, the entity
    -- and an item request proxy). Items lying on the ground in its footprint are picked up and
    -- returned as array[ItemWithQualityCount], as 2.1's revive does.
    data.revive = function(p)
      local spec = { name = data.ghost_name, position = data.position, direction = stock_direction or data.direction,
        force = data.force, type = data.belt_to_ground_type, quality = data.quality.name, preserve_ghosts_and_corpses = true }
      local b = entity_protos[data.ghost_name].collision_box
      local x, y = data.position.x, data.position.y
      if stock_direction then -- (a carriage: no rail under it, nothing built and the ghost stays)
        if #surface.find_entities_filtered({ type = "straight-rail", area = { { x - 0.5, y - 0.5 }, { x + 0.5, y + 0.5 } } }) == 0 then
          return nil
        end
        spec.orientation = data.orientation
      end
      local vehicle = data.ghost_type == "car" or data.ghost_type == "spider-vehicle"
      local collided, lying = {}, {}
      for _, other in ipairs(surface.entities) do
        local q = other.position
        if other.type == "item-entity" and q.x >= x + b.left_top.x and q.x <= x + b.right_bottom.x
            and q.y >= y + b.left_top.y and q.y <= y + b.right_bottom.y then
          lying[#lying + 1] = other
        end
      end
      if F.takes_up and (data.ghost_type == "underground-belt" or data.ghost_type == "transport-belt") then
        lying = {} -- (nothing is said of what a belt does with them, F.take_up)
      end
      for _, other in ipairs(lying) do
        collided[#collided + 1] = { name = other.stack.name, count = other.stack.count, quality = "normal" }
        other.destroy()
      end
      local gave = F.ghost_trains[data.self]
      data.destroy()
      local real = surface.create_entity(spec)
      F.move_wires(data.self, real)
      if vehicle then
        real.orientation = data.orientation
      end
      if gave then
        if vehicle then
          real.driver_is_gunner = gave.gunner ~= false
          if data.ghost_type == "spider-vehicle" then
            real.entity_label, real.color = gave.label or real.entity_label, gave.color or real.color
            if gave.filters then
              real.get_logistic_sections().add_section().filters = gave.filters
            end
          end
        else
          real.train.group, real.train.manual_mode = gave.group or "", gave.manual_mode == true
          local schedule = real.train.get_schedule()
          if gave.records and not schedule.get_records() then
            schedule.set_records(gave.records)
            schedule.set_interrupts(gave.interrupts or {})
          end
        end
        if gave.filter then
          real.get_inventory(vehicle and 2 or 1).set_filter(1, gave.filter)
        end
        for _, eq in ipairs(gave.wished or {}) do
          real.grid.put({ name = eq, ghost = true })
        end
      end
      local plans = gave and gave.plans or vehicle and data.insert_plan
      if plans and next(plans) then
        surface.create_entity({ name = "item-request-proxy", position = real.position, force = real.force, target = real,
          modules = plans, preserve_ghosts_and_corpses = true })
      end
      if ghost_recipe and data.ghost_type == "assembling-machine" then
        real.set_recipe(ghost_recipe, ghost_recipe_quality.name)
      end
      if stock_direction and data.color then
        real.color = data.color
      end
      if p and p.raise_revive then
        raise("script_raised_revive", { entity = real, tags = data.tags })
      end
      return collided, real, nil
    end
  end
  -- Units are commandable; the harness sets the command and distraction (LuaCommandable's
  -- command / distraction_command, nil when it has none).
  -- set_distraction_command records what it was given (F.distractions, in order) and sets distraction_command;
  -- parent_group and spawner nil unless the harness sets them.
  if proto.type == "unit" then
    data.orientation = params.orientation or (data.direction or 0) / 16  -- where it looks, standing or walking
    local cmds = {}
    local readable = { command = true, distraction_command = true, parent_group = true, spawner = true }
    local set_distraction = function(c)
      assert(type(c) == "table" and c.type, "set_distraction_command: a Command")
      cmds.distraction_command = c
      F.distractions = F.distractions or {}
      F.distractions[#F.distractions + 1] = { unit = data.self, command = c, tick = game.tick }
    end
    data.commandable = setmetatable({}, {
      __index = function(_, k)
        if readable[k] then
          return cmds[k]
        elseif k == "set_distraction_command" then
          return set_distraction
        end
        error("LuaCommandable doesn't contain key " .. tostring(k), 2)
      end,
      __newindex = function(_, k, v)
        assert(readable[k], "LuaCommandable: can't write " .. tostring(k))
        cmds[k] = v  -- harness only (the real ones take set_command / set_distraction_command)
      end,
    })
  end
  if proto.heating_energy then
    data.frozen = params.frozen or false
  end
  if proto.type == "beam" then
    local source, target = params.source, params.target
    data.get_beam_source = function()
      return source and { entity = source } or { position = params.source_position }
    end
    data.get_beam_target = function()
      return target and { entity = target } or { position = params.target_position }
    end
  end
  if proto.type == "smoke-with-trigger" then
    data.time_to_live = params.time_to_live or 1200
  end
  if proto.type == "sticker" then
    data.sticked_to = params.target
    data.time_to_live = params.time_to_live or 1800
  end
  if proto.type == "land-mine" then
    data.armed = params.armed or false
    data.timeout = params.timeout or proto.timeout
  end
  local optional = {
    unit_number = true, status = true, vehicle = true, crafting_queue = true, player = true, trains_limit = true, grid = true,
    selected = true, electric_network_id = true, electric_network = true, logistic_network = true, signal_state = true, splitter_filter = true,
    shooting_target = true, commandable = true, chain_signal_state = true, item_request_proxy = true, max_health = true,
    last_user = true, electric_emissions_per_joule = true,
    -- A character's hub and cargo pod (LuaControl), nil when it sits in neither.
    hub = true, cargo_pod = true, cargo_pod_origin = true,
    connected_rail = true, burner = true, electric_buffer_size = true, energy = true, consumption_bonus = true,
    display_panel_icon = true,
  }
  local writable = {
    graphics_variation = true, tree_color_index = true, tree_stage_index = true, tree_gray_stage_index = true,
    amount = true, walking_state = true, direction = true, health = true, riding_state = true,
    shooting_state = true, selected_gun_index = true, selected = true, backer_name = true, trains_limit = true,
    train_stop_priority = true, always_on = true, combinator_description = true, armed = "harness", timeout = true,
    display_panel_text = true, display_panel_icon = true, display_panel_always_show = true, display_panel_show_in_chart = true,
    entity_label = true, artillery_auto_targeting = true, insert_plan = true, removal_plan = true,
    player = "harness", frozen = "harness", tick_grown = true, units = "harness", owned_plants = "harness", max_health = "harness",
    cargo_pod_destination = true, cargo_pod_state = "harness",
    held_stack = "harness", held_stack_position = "harness", position = "harness", crafting_progress = "harness",
    bonus_progress = "harness", energy_generated_last_tick = "harness", crafting_speed = "harness", speed_bonus = "harness", researching_speed = "harness",
    speed = "harness", shooting_target = "harness", orientation = "harness",
    relative_turret_orientation = true, torso_orientation = "harness", driver_is_gunner = true,
    crafting_queue_progress = "harness", status = "harness", energy = "harness", electric_buffer_size = "harness", consumption_bonus = "harness",
    signal_state = "harness", chain_signal_state = "harness", rail_layer = "harness", trains_count = "harness", connected_rail = "harness",
    electric_network_id = "harness", electric_network = "harness", is_flying = "harness", flight_height = "harness", productivity_bonus = "harness",
    color = true, last_user = true, character_inventory_slots_bonus = true, grid = "harness", allow_dispatching_robots = true,
    ignore_unprioritised_targets = true,
    mirroring = true, use_filters = true, inserter_filter_mode = true, inserter_stack_size_override = true, belt_stack_size_override = true, inserter_target_pickup_count = "harness",
    request_from_buffers = true,
    splitter_input_priority = true, splitter_output_priority = true, splitter_filter = true, power_switch_state = true,
    rocket_silo_status = "harness", send_to_orbit_automatically = true, use_transitional_requests = true,
    providing_to_other_platforms = true, request_missing_construction_materials = true,
    ignore_unprioritised_targets = true, belt_shape = "harness", destructible = "harness", force = "harness",
  }
  -- What an inserter takes from and puts on, and where a drill drops its ore (nil: nothing there);
  -- set by the harness (`e.pickup_target = belt`), only on the kinds that have them.
  if proto.type == "inserter" then
    optional.pickup_target, optional.drop_target = true, true
    writable.pickup_target, writable.drop_target = "harness", "harness"
  elseif proto.type == "mining-drill" then
    -- What it mines now (LuaEntity.mining_target), nil until the harness sets it.
    optional.drop_target, optional.mining_target = true, true
    writable.drop_target, writable.mining_target = "harness", "harness"
    local r = proto.mining_drill_radius or 0.99
    data.mining_area = { left_top = { x = data.position.x - r, y = data.position.y - r },
      right_bottom = { x = data.position.x + r, y = data.position.y + r } }
  elseif proto.type == "entity-ghost" then
    data.tags, optional.tags = params.tags, true
    optional.item_requests = true
    writable.item_requests = "harness"
    writable.request_from_buffers = true
    -- The wreck that made it (2.1), nil for a ghost somebody placed.
    optional.created_by_corpse = true
    writable.created_by_corpse = "harness"
  end
  -- Where an inserter takes from and puts: its prototype's places (north) turned with it, as in the game, until the harness
  -- sets them. Where a drill drops (drop_position): nil until the harness sets it (the real ones always have one). A drill's
  -- mining progress and its bonus's, 0 until set.
  if proto.type == "inserter" then
    writable.pickup_position, writable.drop_position = "harness", "harness"
  elseif proto.type == "logistic-robot" or proto.type == "construction-robot" then
    data.robot_order_queue = params.robot_order_queue or {}
    data.energy = params.energy ~= nil and params.energy or (proto.type == "construction-robot" and 3000000 or 1500000)
    data.orientation = params.orientation or 0
    data.logistic_network = params.logistic_network
    optional.logistic_network = true
    writable.robot_order_queue = "harness"
    writable.logistic_network = "harness"
  elseif proto.type == "cargo-bay" then
    -- (2.1: the landing pad or platform hub it is connected to "if any"; set by the harness.)
    optional.cargo_bay_connection_owner = true
    writable.cargo_bay_connection_owner = "harness"
  elseif proto.type == "mining-drill" then
    optional.drop_position, optional.mining_target = true, true
    data.status = defines.entity_status.working
    data.mining_progress, data.bonus_mining_progress = 0, 0
    data.speed_bonus, data.productivity_bonus = 0, 0
    if proto.name ~= "burner-mining-drill" then
      data.electric_network_id = 1
      data.electric_buffer_size, data.energy, data.consumption_bonus = 1000, 1000, 0
    end
    writable.drop_position, writable.mining_progress, writable.bonus_mining_progress, writable.mining_target = "harness", "harness", "harness", "harness"
  end
  if proto.type == "pump" then -- the rails each side is joined to (2.1), which the harness sets
    data.pump_output_rail_targets, data.pump_input_rail_targets = {}, {}
    writable.pump_output_rail_targets, writable.pump_input_rail_targets = "harness", "harness"
  end
  -- Fluid storages (pipes one, machines as the harness sets) and wire connectors, empty until the
  -- harness fills them (F.set_fluid, F.connect). 2.1 has no LuaEntity.fluidbox: storages are read
  -- by index with get_fluid / get_fluid_capacity up to fluids_count, and written with set_fluid.
  local boxes, capacities = {}, {}
  local is_pipe_type = proto.type == "pipe" or proto.type == "pipe-to-ground" or proto.type == "storage-tank" or proto.type == "infinity-pipe"
  local box_count = is_pipe_type and 1 or 0
  local function storage_index(i)
    assert(type(i) == "number" and i >= 1 and i <= box_count, "fluid storage index out of range: " .. tostring(i))
  end
  data.fluids_count = box_count
  data.get_fluid = function(i)
    storage_index(i)
    return boxes[i]
  end
  data.get_fluid_capacity = function(i)
    storage_index(i)
    return capacities[i] or 100
  end
  -- 2.x fluid segments: the harness's F.segments[entity] = {fluid, capacity} stands for the
  -- pipeline the first storage is in (or the entity alone).
  data.has_fluid_segment = function(i)
    storage_index(i)
    return is_pipe_type or F.segments[data.self] ~= nil
  end
  data.get_fluid_segment_fluid = function(i)
    storage_index(i)
    local seg = F.segments[data.self]
    return seg and seg.fluid or boxes[i]
  end
  data.get_fluid_segment_capacity = function(i)
    storage_index(i)
    local seg = F.segments[data.self]
    return seg and seg.capacity or capacities[i] or 100
  end
  if is_pipe_type then
    -- (L11) The segment's id and extent box: the harness's, or the entity alone.
    data.get_fluid_segment_id = function(i)
      storage_index(i)
      local seg = F.segments[data.self]
      return seg and seg.id or data.unit_number
    end
    data.get_fluid_segment_extent_bounding_box = function(i)
      storage_index(i)
      local seg = F.segments[data.self]
      if seg and seg.box then
        return seg.box
      end
      local b, p = data.prototype.collision_box, data.position
      return { left_top = { x = p.x + b.left_top.x, y = p.y + b.left_top.y },
        right_bottom = { x = p.x + b.right_bottom.x, y = p.y + b.right_bottom.y } }
    end
    data.clear_fluid_segment_fluid = function(i)
      storage_index(i)
      local old = boxes[i]
      F.segments[data.self] = nil
      boxes[i] = nil
      return old
    end
    data.remove_fluid = function(spec)
      assert(type(spec) == "table" and type(spec.index) == "number" and type(spec.amount) == "number",
        "remove_fluid{index, amount}")
      storage_index(spec.index)
      local f = boxes[spec.index]
      if f then
        local left = f.amount - spec.amount
        boxes[spec.index] = left > 0 and strict("Fluid", { name = f.name, amount = left, temperature = f.temperature }) or nil
      end
    end
  end
  -- A car's colour is nil until it is painted.
  if proto.type == "car" then
    optional.color = true
  elseif proto.type == "corpse" then
    optional.graphics_variation = true
  elseif proto.type == "pipe" then
    -- (No filter on it nor on the pipes it hangs together with.)
    data.get_fluid_filter, data.get_fluid_segment_filter = function() end, function() end
  elseif proto.type == "infinity-pipe" or proto.type == "infinity-container" or proto.type == "linked-container" or proto.type == "loader"
      or proto.type == "electric-energy-interface" or proto.type == "mining-drill" then
    -- A circuit wire may hang on these (not on the last): none does, and none has a behaviour (making one isn't modelled).
    for _, get in ipairs({ "get_circuit_network", "get_control_behavior", "get_or_create_control_behavior" }) do
      data[get] = data[get] or function() end
    end
  end
  -- (L10) A machine's fluid storages' filters and connections, from the harness (F.fluid_conns).
  if proto.type == "assembling-machine" or proto.type == "furnace" or proto.type == "rocket-silo"
      or proto.type == "mining-drill" or proto.type == "offshore-pump" or proto.type == "pump"
      or proto.type == "boiler" or proto.type == "generator" or proto.type == "reactor" or proto.type == "fluid-turret" then
    data.get_fluid_filter = function(i)
      local c = (F.fluid_conns[data.self] or {})[i]
      return c and c.filter and strict("LuaFluidPrototype", { name = c.filter }) or nil
    end
    data.get_fluid_box_pipe_connections = function(i)
      local c = (F.fluid_conns[data.self] or {})[i]
      return c and c.conns or {}
    end
  end
  local function set_fluid(i, fluid, capacity)
    box_count = math.max(box_count, i)
    data.fluids_count = box_count
    boxes[i] = fluid and strict("Fluid", { name = fluid.name, amount = fluid.amount, temperature = fluid.temperature or 15 }) or nil
    capacities[i] = capacity or capacities[i]
  end
  -- How many fluid storages the entity has now (F.set_fluids_count): a mining drill's box comes and goes with what
  -- it mines (2.1.24: 1 over uranium ore, kept when the ore runs out or with one uranium tile in an iron drill's
  -- area; 0 over iron ore alone), so the harness sets it. Storages past the count are emptied.
  local function set_count(n)
    box_count = n
    data.fluids_count = n
    for k in pairs(boxes) do
      if k > n then
        boxes[k] = nil
      end
    end
  end
  local connectors = {} -- connector id -> {wire_type, connections, owner}
  data.get_wire_connectors = function(create)
    assert(create == false, "get_wire_connectors: pass false")
    local out = {}
    for id, c in pairs(connectors) do
      out[id] = c
    end
    return out
  end
  local function connector(id)
    if not connectors[id] then
      local cid = defines.wire_connector_id
      local wire_type = (id == cid.circuit_red or id == cid.combinator_output_red) and defines.wire_type.red
        or (id == cid.circuit_green or id == cid.combinator_output_green) and defines.wire_type.green
        or defines.wire_type.copper
      local c = { wire_type = wire_type, wire_connector_id = id, connections = {}, real_connections = {},
        connection_count = 0, real_connection_count = 0, network_id = 1, owner = false }
      c.real_connections = c.connections
      local function index_of(target)
        for i, conn in ipairs(c.connections) do
          if conn.target == target and conn.origin == defines.wire_origin.player then
            return i
          end
        end
      end
      c.is_connected_to = function(target, ...)
        assert(select("#", ...) == 0 and target and target.wire_type, "is_connected_to(connector)")
        return index_of(target) ~= nil
      end
      c.can_wire_reach = function(target)
        local a, b = c.owner.position, target.owner.position
        return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) <= (F.wire_reach or 9)
      end
      c.connect_to = function(target, reach_check, ...)
        assert(select("#", ...) <= 1 and (...) ~= nil == (select("#", ...) == 1) and target and target.wire_type == c.wire_type,
          "connect_to(connector of the same wire type, reach_check?, origin?)")
        if index_of(target) then
          return false
        end
        table.insert(c.connections, { target = target, origin = defines.wire_origin.player })
        table.insert(target.connections, { target = c, origin = defines.wire_origin.player })
        c.connection_count = #c.connections
        c.real_connection_count = #c.connections
        target.connection_count = #target.connections
        target.real_connection_count = #target.connections
        return true
      end
      c.disconnect_from = function(target, ...)
        assert(select("#", ...) == 0, "disconnect_from(connector)")
        local i, j = index_of(target), nil
        for k, conn in ipairs(target.connections) do
          if conn.target == c and conn.origin == defines.wire_origin.player then
            j = k
          end
        end
        if i then
          table.remove(c.connections, i)
        end
        if j then
          table.remove(target.connections, j)
        end
        c.connection_count = #c.connections
        c.real_connection_count = #c.connections
        target.connection_count = #target.connections
        target.real_connection_count = #target.connections
        return i ~= nil
      end
      c.disconnect_all = function(...)
        assert(select("#", ...) == 0, "disconnect_all()")
        -- (Without an origin: the player's wires only.)
        local mine, kept = defines.wire_origin.player, {}
        for _, conn in ipairs(c.connections) do
          if conn.origin ~= mine then
            kept[#kept + 1] = conn
          else
            local other = conn.target.connections
            for k = #other, 1, -1 do
              if other[k].target == c and other[k].origin == mine then
                table.remove(other, k)
              end
            end
            conn.target.connection_count = #other
            conn.target.real_connection_count = #other
          end
        end
        local removed = #kept < #c.connections
        c.connections = kept
        c.real_connections = kept
        c.connection_count = #kept
        c.real_connection_count = #kept
        return removed
      end
      connectors[id] = strict("LuaWireConnector", c)
    end
    return connectors[id]
  end
  if proto.unit_numbered then
    data.unit_number = F.next_unit
    F.next_unit = F.next_unit + 1
  end
  local sb = proto.selection_box
  data.selection_box = {
    left_top = { x = data.position.x + sb.left_top.x, y = data.position.y + sb.left_top.y },
    right_bottom = { x = data.position.x + sb.right_bottom.x, y = data.position.y + sb.right_bottom.y },
  }
  local t = proto.type
  local e = {}
  if t == "transport-belt" then
    -- Switched off by the circuit or logistic network it reads as its status (and not as
    -- disabled_by_control_behavior, which is false on a belt in 2.1); no control behaviour until asked for.
    -- One made here is kept where the harness keeps belts' behaviours (F.belt_behaviors), so
    -- get_control_behavior (below) returns it either way.
    data.status = defines.entity_status.working
    data.get_or_create_control_behavior = function()
      F.belt_behaviors[e] = F.belt_behaviors[e]
        or strict("LuaTransportBeltControlBehavior", {
          valid = true,
          circuit_enable_disable = false,
          connect_to_logistic_network = false,
          read_contents = false,
          read_contents_mode = 0,
          circuit_condition = { comparator = "<", constant = 0 },
          logistic_condition = { comparator = "<", constant = 0 },
        })
      return F.belt_behaviors[e]
    end
  end
  if t == "transport-belt" or t == "underground-belt" or t == "splitter" or t == "linked-belt" or t == "lane-splitter"
      or t == "loader" then
    -- (A splitter has 2 lines here unless spawned with lines = 8: the game's, inputs 1-4, outputs 5-8.)
    local count = (t == "splitter" and params.lines == 8) and 8 or (t == "underground-belt" or t == "lane-splitter") and 4 or 2
    belt_lines[e] = {}
    for i = 1, count do
      belt_lines[e][i] = {}
    end
    data.get_max_transport_line_index = function() return count end
    data.belt_neighbours = setmetatable({}, { __index = function(_, k)
      local links = F.belt_links[e]
      if k == "inputs" or k == "outputs" then
        return links and links[k] or {}
      end
      error("belt_neighbours has no " .. tostring(k), 2)
    end })
    data.get_transport_line = function(i)
      assert(belt_lines[e][i], "get_transport_line: no line " .. tostring(i))
      return make_transport_line(e, i)
    end
    -- A belt's control behaviour exists once it has a circuit connection (F.belt_behaviors[e],
    -- set by the harness); nil otherwise.
    data.get_control_behavior = function() return F.belt_behaviors[e] end
    data.get_item_insert_specification = function(pos, mirrored)
      local custom = F.insert_specs[e]
      if custom then
        return custom(pos, mirrored)
      end
      local li = (mirrored == true) and 1 or 2
      if t == "splitter" and count >= 8 then
        li = (mirrored == true) and 1 or 3
      end
      return li, 0.5
    end
  end
  if t == "transport-belt" then
    data.belt_shape = "straight"
  elseif t == "underground-belt" then
    data.belt_to_ground_type = params.type or "input"
    -- Its other end (2.1's `underground_belt_neighbour`; 2.0 called it `neighbours`), set by the
    -- harness (F.pair_undergrounds), nil when unpaired.
    optional.underground_belt_neighbour = true
    writable.underground_belt_neighbour = "harness"
  elseif t == "linked-belt" then
    data.linked_belt_type = params.linked_belt_type or "input"
    optional.linked_belt_neighbour = true
    writable.linked_belt_neighbour = "harness"
  elseif t == "loader" then
    -- (sched_loader) output fills its belt from its container, input drains into it; the container and the filter set
    -- by the harness (loader_container, F.loader_filters).
    data.loader_type = params.type or "output"
    data.loader_filter_mode = "none"
    optional.loader_container = true
    writable.loader_container = "harness"
    writable.loader_type = "harness"
    writable.loader_filter_mode = true
    data.filter_slot_count = proto.filter_count
    local filters = {}
    data.get_filter = function(i)
      assert(type(i) == "number", "get_filter(index)")
      local f = F.loader_filters[e]
      return filters[i] or (f and { name = f } or nil)
    end
    data.set_filter = function(i, f)
      assert(i >= 1 and i <= data.filter_slot_count, "set_filter: slot out of range")
      assert(f == nil or prototypes.item[type(f) == "table" and f.name or f], "set_filter: an ItemFilter or nil")
      filters[i] = type(f) == "string" and { name = f, quality = "normal", comparator = "=" } or f
    end
  elseif t == "infinity-container" then
    local filters = {} -- index -> InfinityInventoryFilter
    data.remove_unfiltered_items = false
    writable.remove_unfiltered_items = true
    data.infinity_container_filters = filters
    data.set_infinity_container_filter = function(i, f)
      assert(f == nil or (prototypes.item[f.name] and f.count >= 0), "set_infinity_container_filter(index, InfinityInventoryFilter)")
      local list = {}
      for _, old in ipairs(data.infinity_container_filters) do
        if old.index ~= i then
          list[#list + 1] = old
        end
      end
      if f then
        list[#list + 1] = { index = i, name = f.name, quality = f.quality or "normal", count = f.count or 0, mode = f.mode or "at-least" }
      end
      table.sort(list, function(a, b) return a.index < b.index end)
      data.infinity_container_filters = list
    end
  elseif t == "infinity-pipe" then
    local filter
    data.get_infinity_pipe_filter = function() return filter end
    data.set_infinity_pipe_filter = function(f)
      assert(f == nil or (prototypes.fluid[f.name] and f.percentage >= 0), "set_infinity_pipe_filter(InfinityPipeFilter)")
      filter = f and { name = f.name, percentage = f.percentage, mode = f.mode or "at-least", temperature = f.temperature or 15 }
    end
  elseif t == "linked-container" then
    data.link_id = 0
    writable.link_id = true
  elseif t == "electric-energy-interface" then
    data.power_production, data.power_usage, data.electric_buffer_size, data.energy = 5e11 / 60, 0, 1e10, 0
    writable.power_production, writable.power_usage, writable.electric_buffer_size = true, true, true
  elseif t == "resource" then
    data.amount = params.amount or 3
  elseif t == "car" or t == "locomotive" or t == "cargo-wagon" or t == "fluid-wagon" then
    -- A vehicle: a driver's seat (and a car's passenger seat), a burner, speed. Getting in moves
    -- the character to the vehicle; getting out puts it two tiles east of it.
    data.orientation = params.orientation or 0.25
    data.speed = 0
    -- (LuaEntity.is_military_target: a car's and a tank's prototypes say true, rolling stock's false.)
    data.is_military_target = t == "car"
    data.burner = strict("LuaBurner", { remaining_burning_fuel = 0, inventory = make_inventory() })
    local seats = {}
    local function seat(name, who)
      local old = seats[name]
      if old then
        old.vehicle_seat(nil)
      end
      seats[name] = who
      if who then
        assert(who.type == "character", "set_" .. name .. ": expected a character")
        who.vehicle_seat(e)
      end
    end
    data.get_driver = function() return seats.driver end
    data.set_driver = function(who) seat("driver", who) end
    if t == "car" then
      data.get_passenger = function() return seats.passenger end
      data.set_passenger = function(who) seat("passenger", who) end
      if proto.name == "tank" then
        local car_sections = make_sections(true)
        data.get_logistic_sections = function() return car_sections end
        data.get_logistic_point = function(i)
          assert(i == defines.logistic_member_index.car_requester, "get_logistic_point(car_requester)")
          return car_sections
        end
      else
        data.get_logistic_sections = function() return nil end
        data.get_logistic_point = function() return nil end
      end
    else
      data.train = make_train({ e }, t)
      F.train_setters[e] = function(train) data.train = train end
      -- Coupling (connect-train / disconnect-train): connecting joins the nearest other rolling stock
      -- within 8 tiles that isn't in this train yet; disconnecting leaves every carriage on its own.
      local function rail_dir(dir, what)
        assert(dir == defines.rail_direction.front or dir == defines.rail_direction.back, what .. "(defines.rail_direction)")
      end
      data.connect_rolling_stock = function(dir)
        rail_dir(dir, "connect_rolling_stock")
        local mine = F.train_data[data.train].carriages
        local best, best_d = nil, 64
        for _, other in pairs(F.by_unit) do
          if other.valid and other ~= e and other.type ~= "car" and other.type ~= "spider-vehicle" and other.type ~= "character" then
            local inside = false
            for _, m in ipairs(mine) do
              inside = inside or m == other
            end
            local dx, dy = other.position.x - e.position.x, other.position.y - e.position.y
            if not inside and dx * dx + dy * dy < best_d then
              best, best_d = other, dx * dx + dy * dy
            end
          end
        end
        if not best then
          return false
        end
        local all = {}
        for _, m in ipairs(mine) do
          all[#all + 1] = m
        end
        for _, m in ipairs(F.train_data[best.train].carriages) do
          all[#all + 1] = m
        end
        F.couple(table.unpack(all))
        return true
      end
      data.disconnect_rolling_stock = function(dir)
        rail_dir(dir, "disconnect_rolling_stock")
        local mine = F.train_data[data.train].carriages
        if #mine < 2 then
          return false
        end
        for _, m in ipairs(mine) do
          F.couple(m)
        end
        return true
      end
    end
  elseif t == "spider-vehicle" then
    -- A spidertron: its name, colour, auto targeting and autopilot waypoints (2.1's SpiderVehicle).
    data.entity_label = ""
    data.orientation, data.speed = 0, 0
    data.color = { r = 1, g = 0.5, b = 0, a = 1 }
    -- Its seats, as a car's (turrets.lua asks who fires its guns; enemy_sight.lua's character drives one).
    -- A military target (its prototype says so).
    data.is_military_target = true
    local seats = {}
    local function seat(name, who)
      local old = seats[name]
      if old then
        old.vehicle_seat(nil)
      end
      seats[name] = who
      if who then
        assert(who.type == "character", "set_" .. name .. ": expected a character")
        who.vehicle_seat(e)
      end
    end
    data.get_driver = function() return seats.driver end
    data.set_driver = function(who) seat("driver", who) end
    data.get_passenger = function() return seats.passenger end
    data.set_passenger = function(who) seat("passenger", who) end
    local targeting = { auto_target_without_gunner = true, auto_target_with_gunner = false }
    local waypoints = {}
    -- 2.1: the last `patrol` waypoints are looped round (autopilot_patrol_size), and what it follows.
    local patrol, follow = 0, nil
    local spider_logistics_moving = true
    local spider_sections = make_sections(true)
    data.logistic_network = F.network
    data.get_logistic_sections = function() return spider_sections end
    data.get_logistic_point = function(i)
      assert(i == defines.logistic_member_index.spidertron_requester, "get_logistic_point(spidertron_requester)")
      return spider_sections
    end
    data.add_autopilot_destination = function(p, attempt_patrol)
      assert(type(p) == "table" and type(p.x or p[1]) == "number", "add_autopilot_destination(MapPosition)")
      assert(attempt_patrol == nil or type(attempt_patrol) == "boolean", "add_autopilot_destination(position, attempt_patrol?)")
      local x, y = p.x or p[1], p.y or p[2]
      -- As 2.1.24: following stops, the follow point staying the first waypoint; onto a waypoint but
      -- the last (within 2 tiles) with attempt_patrol, a patrol round it and the rest, nothing added;
      -- anything else added drops a patrol.
      if follow then
        waypoints = { { x = follow.position.x, y = follow.position.y } }
        follow = nil
      end
      if attempt_patrol then
        for i = 1, #waypoints - 1 do
          local w = waypoints[i]
          if (w.x - x) ^ 2 + (w.y - y) ^ 2 <= 4 then
            patrol = #waypoints - i + 1
            return
          end
        end
      end
      patrol = 0
      waypoints[#waypoints + 1] = { x = x, y = y }
    end
    F.spider_fields = F.spider_fields or setmetatable({}, { __mode = "k" })
    F.spider_fields[data] = {
      get = function(k)
        if k == "vehicle_automatic_targeting_parameters" then
          return { auto_target_without_gunner = targeting.auto_target_without_gunner,
            auto_target_with_gunner = targeting.auto_target_with_gunner }
        elseif k == "enable_logistics_while_moving" then
          return spider_logistics_moving
        elseif k == "autopilot_destinations" then
          local out = {}
          for i, w in ipairs(waypoints) do
            out[i] = { x = w.x, y = w.y }
          end
          return out
        elseif k == "autopilot_destination" then
          if follow and follow.valid then
            return { x = follow.position.x, y = follow.position.y }
          end
          return waypoints[1]
        elseif k == "autopilot_patrol_size" then
          return patrol
        elseif k == "follow_target" then
          return follow and follow.valid and follow or nil
        end
      end,
      set = function(k, v)
        if k == "vehicle_automatic_targeting_parameters" then
          assert(type(v) == "table" and type(v.auto_target_with_gunner) == "boolean"
            and type(v.auto_target_without_gunner) == "boolean", "VehicleAutomaticTargetingParameters")
          targeting = { auto_target_without_gunner = v.auto_target_without_gunner, auto_target_with_gunner = v.auto_target_with_gunner }
          return true
        elseif k == "enable_logistics_while_moving" then
          assert(type(v) == "boolean", "enable_logistics_while_moving is boolean")
          spider_logistics_moving = v
          return true
        elseif k == "autopilot_destination" then
          waypoints = v and { { x = v.x or v[1], y = v.y or v[2] } } or {}
          patrol, follow = 0, nil
          return true
        elseif k == "autopilot_patrol_size" then
          assert(type(v) == "number" and v >= 0 and v == math.floor(v), "autopilot_patrol_size is uint32")
          patrol = v
          return true
        elseif k == "follow_target" then
          assert(v == nil or (type(v) == "table" and v.valid), "follow_target is a LuaEntity or nil")
          follow, waypoints, patrol = v, {}, 0
          return true
        end
      end,
    }
  elseif t == "artillery-turret" or t == "artillery-wagon" then
    data.artillery_auto_targeting = true
  elseif t == "heat-pipe" or proto.heat_energy_source_prototype then
    data.temperature = params.temperature or 15  -- (nil for a burner boiler: it has no heat)
    writable.temperature = "harness"
  elseif t == "pipe" then
    -- 2.x: a pipe's four ordinary connections, each to whatever pipe stands on the next tile.
    data.get_fluid_box_pipe_connections = function(i)
      assert(i == 1, "get_fluid_box_pipe_connections: a pipe has one fluid box")
      local out = {}
      for _, d in ipairs({ { 0, -1 }, { 1, 0 }, { 0, 1 }, { -1, 0 } }) do
        local tx, ty = data.position.x + d[1], data.position.y + d[2]
        local target = nil
        for _, other in ipairs(surface.entities) do
          if other.valid and other.position.x == tx and other.position.y == ty and (other.type == "pipe"
              or (other.type == "pipe-to-ground" and F.faces(other, data.position))) then
            target = other
          end
        end
        -- A plain table: `target` is optional (nil when nothing is connected there).
        out[#out + 1] = {
          connection_type = "normal", flow_direction = "input-output",
          position = { x = data.position.x + d[1] * 0.5, y = data.position.y + d[2] * 0.5 },
          target_position = { x = tx, y = ty }, target = target,
        }
      end
      return out
    end
  elseif t == "pipe-to-ground" then
    -- (M2) 2.1.24's two: the ordinary one its direction faces (to a pipe there, or a pipe-to-ground facing back),
    -- and the underground one behind it to the first of its kind on that line within its reach, when that one faces
    -- back (measured: an "underground" connection whose target is the other end).
    data.get_fluid_box_pipe_connections = function(i)
      assert(i == 1, "get_fluid_box_pipe_connections: a pipe-to-ground has one fluid box")
      local v = F.dir_vector(data.direction)
      local p = data.position
      local tx, ty = p.x + v[1], p.y + v[2]
      local near = nil
      for _, other in ipairs(surface.entities) do
        if other.valid and other.position.x == tx and other.position.y == ty and (other.type == "pipe"
            or (other.type == "pipe-to-ground" and F.faces(other, p))) then
          near = other
        end
      end
      local far = nil
      for k = 1, 10 do
        local ux, uy = p.x - v[1] * k, p.y - v[2] * k
        local hit = nil
        for _, other in ipairs(surface.entities) do
          if other.valid and other.name == data.name and other.position.x == ux and other.position.y == uy then
            hit = other
          end
        end
        if hit then
          far = hit.direction == (data.direction + 8) % 16 and hit or nil
          break
        end
      end
      return {
        { connection_type = "normal", flow_direction = "input-output", position = { x = p.x + v[1] * 0.5, y = p.y + v[2] * 0.5 },
          target_position = { x = tx, y = ty }, target = near },
        { connection_type = "underground", flow_direction = "input-output", position = { x = p.x, y = p.y },
          target_position = { x = p.x - v[1], y = p.y - v[2] }, target = far },
      }
    end
  elseif t == "logistic-container" or t == "roboport" then
    data.logistic_network = F.network
    if t == "roboport" then
      -- Its logistic cell (H14): neighbours are the roboports whose logistic squares meet its own.
      local r = proto.logistic_radius or 25
      local cell_charging = params.charging_robots or {}
      local cell_to_charge = params.to_charge_robots or {}
      local robo_sections = make_sections(true)
      data.get_logistic_sections = function() return robo_sections end
      data.get_logistic_point = function(i)
        assert(i == defines.logistic_member_index.roboport_requester, "get_logistic_point(roboport_requester)")
        return robo_sections
      end
      data.logistic_cell = setmetatable({ valid = true, object_name = "LuaLogisticCell", logistic_radius = r,
        construction_radius = proto.construction_radius or 55, logistics_connection_distance = r,
        mobile = false, charging_robots = cell_charging, to_charge_robots = cell_to_charge,
        stationed_logistic_robot_count = params.stationed_logistic_robot_count or 0,
        stationed_construction_robot_count = params.stationed_construction_robot_count or 0,
        charging_robot_count = #cell_charging,
        to_charge_robot_count = #cell_to_charge }, {
        __index = function(_, k)
          if k == "owner" then
            return data.self
          elseif k == "neighbours" then
            local out, p = {}, data.position
            for _, o in pairs(data.surface.find_entities_filtered({ area = { { p.x - 2 * r, p.y - 2 * r }, { p.x + 2 * r, p.y + 2 * r } },
              type = "roboport" })) do
              if o ~= data.self then
                out[#out + 1] = o.logistic_cell
              end
            end
            return out
          end
          error("LuaLogisticCell doesn't contain key " .. tostring(k), 2)
        end,
      })
    end
    if proto.logistic_mode == "requester" or proto.logistic_mode == "buffer" then
      -- The requester point carries the sections and "trash unrequested" (machine_info.lua).
      local sections = make_sections(true)
      data.get_logistic_sections = function() return sections end
      data.get_logistic_point = function(i)
        assert(i == defines.logistic_member_index.logistic_container, "get_logistic_point(logistic_container)")
        return sections
      end
      data.request_from_buffers = false
      writable.request_from_buffers = true
    elseif proto.logistic_mode == "storage" then
      local filter = nil
      data.get_filter = function(i)
        assert(i == 1, "a storage chest has one filter")
        -- 2.1 gives prototypes, not names (seen in 2.1.23).
        return filter and { name = item_protos[filter.name], quality = { name = filter.quality or "normal" } } or nil
      end
      data.set_filter = function(...)
        local i, item = ...
        assert(i == 1 and (select("#", ...) == 1 or item ~= nil), "set_filter(1) clears; set_filter(1, item) sets")
        if item == nil then
          filter = nil
        elseif type(item) == "table" then
          assert(item_protos[item.name], "unknown item " .. tostring(item.name))
          filter = { name = item.name, quality = item.quality or "normal" }
        else
          assert(item_protos[item], "unknown item " .. tostring(item))
          filter = { name = item, quality = "normal" }
        end
      end
    end
  elseif t == "cliff" then
    data.cliff_orientation = params.cliff_orientation or "west-to-east"
  elseif t == "plant" then
    data.tick_grown = params.tick_grown or 0
  elseif t == "unit-spawner" then
    data.units = {}
  elseif t == "agricultural-tower" then
    data.owned_plants = {}
  elseif t == "cargo-pod" then
    local passenger = nil
    data.cargo_pod_state = "awaiting_launch"
    data.cargo_pod_destination = { type = defines.cargo_destination.invalid }
    data.cargo_pod_origin = params.origin
    -- As in 2.1.23, a character sitting in a hub can't become a passenger: nothing happens.
    data.set_passenger = function(who)
      assert(who == nil or who.type == "character", "set_passenger: a character")
      if who and who.hub then
        return
      end
      if passenger and passenger.valid then
        F.entity_data(passenger).cargo_pod = nil
      end
      passenger = who
      F.pod_passenger = who
      if who then
        F.entity_data(who).cargo_pod = e
        F.entity_data(who).position = { x = data.position.x, y = data.position.y }
      end
    end
    data.get_passenger = function() return passenger end
    -- The trip at once (seen in 2.1.28, save_back.lua): up, then down to where it was sent.
    data.force_finish_ascending = function()
      assert(data.cargo_pod_destination.type ~= defines.cargo_destination.invalid, "force_finish_ascending: the pod has nowhere to go")
      data.cargo_pod_state = "descending"
    end
    data.force_finish_descending = function()
      assert(data.cargo_pod_state == "descending", "force_finish_descending: the pod isn't descending")
      F.pod_arrive(e)
    end
  elseif t == "space-platform-hub" then
    data.create_cargo_pod = function(...)
      assert(select("#", ...) == 0, "create_cargo_pod: leave the optional params out")
      return surface.create_entity({ name = "cargo-pod", position = { x = data.position.x - 2, y = data.position.y }, force = data.force, origin = e })
    end
    local sections = make_sections(false)
    data.get_logistic_sections = function() return sections end
    data.providing_to_other_platforms = false
    data.request_missing_construction_materials = true
    data.status = defines.entity_status.working
  elseif t == "cargo-landing-pad" then
    local sections = make_sections(false)
    data.get_logistic_sections = function() return sections end
    local behavior = nil
    data.get_control_behavior = function() return behavior end
    data.get_or_create_control_behavior = function()
      behavior = behavior or strict("LuaCargoLandingPadControlBehavior", { read_contents = true, set_requests = false, read_empty_slots = false })
      return behavior
    end
  elseif t == "radar" then
    data.status = defines.entity_status.working
  elseif t == "rocket-silo" then
    -- A Space Age silo has one section from the start, for what the platforms ask: not manual, whether
    -- use_transitional_requests is on or off (picture run of 2.1.28).
    local silo_sections = make_sections(true, make_section(nil, false))
    data.get_logistic_sections = function() return silo_sections end
    data.get_logistic_point = function(i)
      assert(i == defines.logistic_member_index.rocket_silo_requester, "get_logistic_point(rocket_silo_requester)")
      return silo_sections
    end
    data.rocket_parts = 0
    data.rocket_silo_status = defines.rocket_silo_status.building_rocket
    data.send_to_orbit_automatically = false
    data.use_transitional_requests = false
    data.status = defines.entity_status.working
    data.electric_network_id = 1
    data.electric_buffer_size, data.energy = 1000, 1000
    data.electric_drain, data.consumption_bonus = 0, 0
    data.products_finished = 0
    writable.products_finished = "harness"
    -- false while no rocket stands ready, as in the game; the harness sets rocket_silo_status.
    -- launch_rocket(destination?, character?): positional in 2.1.23.
    data.launch_rocket = function(dest, character)
      assert(dest == nil or (type(dest) == "table" and dest.type and dest.destination == nil), "launch_rocket(destination {type, ...}?, character?)")
      if data.rocket_silo_status ~= defines.rocket_silo_status.rocket_ready then
        return false
      end
      F.launched = dest
      data.rocket_silo_status = defines.rocket_silo_status.launch_started
      if character then
        -- The character goes into the rocket's cargo pod, at the top of the rocket.
        local pod = surface.create_entity({ name = "cargo-pod", position = { x = data.position.x, y = data.position.y - 4.8 }, force = data.force, origin = e })
        pod.cargo_pod_destination = dest
        pod.set_passenger(character)
      end
      return true
    end
  elseif t == "asteroid-collector" then
    local filters = {}
    -- 2.1.23 says 0 filter slots for a collector, yet set_filter takes any slot.
    data.filter_slot_count = 0
    data.status = defines.entity_status.working
    data.get_filter = function(i)
      assert(i >= 1, "get_filter: slot out of range")
      return filters[i] and asteroid_chunks[filters[i]] or nil
    end
    data.set_filter = function(...)
      local i, f = ...
      assert(i >= 1, "set_filter: slot out of range")
      assert(select("#", ...) == 2, "set_filter(i, nil) clears")
      assert(f == nil or asteroid_chunks[f], "set_filter: an asteroid chunk name")
      filters[i] = f
    end
  elseif t == "straight-rail" or t == "half-diagonal-rail" or t == "curved-rail-a" or t == "curved-rail-b"
      or t == "legacy-straight-rail" or t == "legacy-curved-rail" or t == "elevated-straight-rail"
      or t == "elevated-half-diagonal-rail" or t == "elevated-curved-rail-a" or t == "elevated-curved-rail-b"
      or t == "rail-ramp" then
    data.get_rail_segment_rails = function(_dir)
      return F.rail_segments[data.self] or { data.self }
    end
    data.get_rail_segment_overlaps = function(_dir)
      return F.rail_overlaps[data.self] or {}
    end
    data.is_rail_in_same_rail_block_as = function(other)
      if other == data.self then
        return true
      end
      local b1, b2 = F.rail_blocks[data.self], F.rail_blocks[other]
      return b1 ~= nil and b1 == b2
    end
    -- A straight rail's LuaRailEnd: its ends a tile either way along it (north-south or east-west);
    -- other rails have none here (the mod then uses their middle).
    if t == "straight-rail" then
      data.get_rail_end = function(dir)
        assert(dir == defines.rail_direction.front or dir == defines.rail_direction.back, "get_rail_end(defines.rail_direction)")
        local p, d = data.position, data.direction or 0
        local sign = dir == defines.rail_direction.front and -1 or 1
        local at = (d == 4 or d == 12) and { x = p.x + sign, y = p.y } or { x = p.x, y = p.y + sign }
        return strict("LuaRailEnd", { valid = true, rail = e, direction = dir, location = { position = at, direction = d } })
      end
    end
  elseif t == "train-stop" then
    data.backer_name = params.backer_name or "Stop"
    data.connected_rail = params.connected_rail
    data.trains_count = 0
    writable.trains_count = "harness"
    data.train_stop_priority = 50
    -- LuaTrainStopControlBehavior: made on first use, like the game's get_or_create. As in the
    -- game it has a type (so gui.cc comes for a stop too), the generic on/off fields (`disabled`:
    -- F.stop_disabled[e], set by a test) and 2.1.7's input / output wire selections.
    local behavior = nil
    local fields = { circuit_enable_disable = false, send_to_train = true, read_from_train = false, read_stopped_train = false,
      set_trains_limit = false, read_trains_count = false, set_priority = false, connect_to_logistic_network = false }
    local signals = { stopped_train_signal = true, trains_limit_signal = true, trains_count_signal = true, priority_signal = true,
      circuit_condition = true, logistic_condition = true }
    local selections = { input_networks = true, output_networks = true }
    local function make_behavior()
      local vals = {}
      return setmetatable({}, {
        __index = function(_, k)
          if k == "type" then
            return defines.control_behavior.type.train_stop
          elseif k == "disabled" then
            return F.stop_disabled[e] == true
          elseif fields[k] ~= nil then
            return vals[k] == nil and fields[k] or vals[k]
          elseif signals[k] then
            return vals[k]
          elseif selections[k] then
            return vals[k] or { red = true, green = true }
          end
          error("LuaTrainStopControlBehavior doesn't contain key " .. tostring(k), 2)
        end,
        __newindex = function(_, k, v)
          assert(fields[k] ~= nil or signals[k] or selections[k], "LuaTrainStopControlBehavior: can't write " .. tostring(k))
          if fields[k] ~= nil then
            assert(type(v) == "boolean", k .. " is a boolean")
          elseif selections[k] then
            assert(type(v) == "table" and type(v.red) == "boolean" and type(v.green) == "boolean", k .. " is a CircuitNetworkSelection")
          elseif v ~= nil and k ~= "circuit_condition" and k ~= "logistic_condition" then
            assert(type(v.name) == "string" and type(v.type) == "string", k .. " is a SignalID")
          end
          vals[k] = v
        end,
      })
    end
    data.get_control_behavior = function() return behavior end
    data.get_or_create_control_behavior = function()
      behavior = behavior or make_behavior()
      return behavior
    end
    data.get_circuit_network = function(id)
      assert(id == defines.wire_connector_id.circuit_red or id == defines.wire_connector_id.circuit_green, "get_circuit_network(wire connector id)")
      return nil
    end
    data.get_stopped_train = function() return F.stopped_trains[e] end
    data.get_train_stop_trains = function() return F.stop_trains[e] or {} end
  elseif t == "item-entity" then
    local st = params.stack
    -- (Its stack moved out of it, it is gone from the ground.)
    local slot = new_slot(st.name, st.count or 1, st.quality, stack_data(st))
    data.stack = item_stack(setmetatable({}, {
      __index = function() return slot end,
      __newindex = function(_, _, v)
        slot = v
        if not v and data.valid then
          data.destroy()
        end
      end,
    }), 1)
    data.to_be_looted, writable.to_be_looted = false, "boolean"
    data.is_registered_for_deconstruction = function(force)
      assert(force, "is_registered_for_deconstruction(force)")
      return F.decon_marks[data.self] == true
    end
  elseif t == "lab" then
    data.status = defines.entity_status.missing_science_packs
    data.electric_network_id = 1
    data.researching_speed = proto.researching_speed or 1
    data.productivity_bonus = 0
    data.speed_bonus = 0
    data.electric_buffer_size, data.energy, data.consumption_bonus = 1000, 1000, 0
    local lab_cb = nil
    data.get_control_behavior = function() return lab_cb end
    data.get_or_create_control_behavior = function()
      lab_cb = lab_cb or strict("LuaControlBehavior", { valid = true })
      return lab_cb
    end
  elseif t == "assembling-machine" or t == "furnace" or t == "lamp" then
    data.status = defines.entity_status.working
    -- Within reach of a pole; nil (2.1) when out of reach of every pole.
    if proto.name ~= "stone-furnace" then
      data.electric_network_id = 1
    end
    if t == "assembling-machine" or t == "furnace" then
      data.products_finished = 0
      writable.products_finished = "harness"
      local mach_cb = nil
      data.get_control_behavior = function() return mach_cb end
      data.get_or_create_control_behavior = function()
        mach_cb = mach_cb or strict("LuaControlBehavior", {
          valid = true,
          circuit_enable_disable = false,
          connect_to_logistic_network = false,
          circuit_set_recipe = false,
          circuit_read_contents = false,
          circuit_read_ingredients = false,
          circuit_read_recipe_finished = false,
          circuit_read_working = false,
        })
        return mach_cb
      end
    end
    if t == "assembling-machine" then
      data.electric_buffer_size, data.energy = 1000, 1000
      -- Joules a tick (2.5 kW), and the modules' and beacons' consumption effect (-0.8 at the most).
      data.electric_drain, data.consumption_bonus = 2500 / 60, 0
    end
  elseif t == "electric-pole" then
    -- The pole's network: consumption and production, and its accumulators' storage.
    data.electric_network_statistics = F.flow_statistics and F.flow_statistics("electric") or nil
    -- 2.1: the pole's sub network, whose parent has the last update's flow (joules per tick).
    local network = strict("LuaElectricNetwork", { valid = true, object_name = "LuaElectricNetwork",
      flow_last_tick = { maximum_consumption = 1000, consumption_satisfaction = 0.5, maximum_production = 2000,
        production_satisfaction = 0.25, accumulator_energy = 2500000, accumulator_capacity = 5000000,
        total_transfer = 500, primary_output = 0, secondary_output = 2000, tertiary_output = 0, solar_output = 0,
        primary_demand = 0, secondary_demand = 1000, secondary_demand_usage = 0.5, tertiary_demand = 0, lamp_satisfaction = 1 } })
    data.electric_network = strict("LuaElectricSubNetwork", { valid = true, object_name = "LuaElectricSubNetwork",
      id = 1, parent_network = network })
  elseif t == "power-switch" then
    data.power_switch_state = false
    -- E2: LuaPowerSwitchControlBehavior (a LuaGenericOnOffControlBehavior), none until wired or asked for;
    -- its circuit networks by connector id, set by the harness: F.networks[e][id].
    local behavior = nil
    data.get_control_behavior = function() return behavior end
    data.get_or_create_control_behavior = function()
      behavior = behavior or strict("LuaPowerSwitchControlBehavior", { circuit_enable_disable = false,
        connect_to_logistic_network = false, circuit_condition = { comparator = "<", constant = 0 },
        logistic_condition = { comparator = "<", constant = 0 }, valid = true })
      return behavior
    end
    data.get_circuit_network = function(id)
      assert(id == defines.wire_connector_id.circuit_red or id == defines.wire_connector_id.circuit_green, "get_circuit_network(wire connector id)")
      return F.networks[e] and F.networks[e][id] or nil
    end
  elseif t == "gate" then
    -- A gate's state (LuaEntity.is_opened / is_opening / is_closed / is_closing, gates only): the harness sets
    -- gate_phase ("closed", "opening", "opened", "closing"); not a Factorio key.
    data.gate_phase = "closed"
    writable.gate_phase = "harness"
    data.is_opened = function() return data.gate_phase == "opened" end
    data.is_opening = function() return data.gate_phase == "opening" end
    data.is_closed = function() return data.gate_phase == "closed" end
    data.is_closing = function() return data.gate_phase == "closing" end
  elseif t == "ammo-turret" then
    -- Priority targets by index (set_priority_target(i) clears one and closes the gap).
    local targets = {}
    data.ignore_unprioritised_targets = false
    -- 2.1.23 counts arguments: clearing a slot needs an explicit nil.
    data.set_priority_target = function(...)
      local i, name = ...
      assert(select("#", ...) == 2 and type(i) == "number" and i >= 1 and i <= #targets + 1, "set_priority_target(index, entity_id or nil)")
      if name == nil then
        table.remove(targets, i)
      else
        assert(entity_protos[name], "set_priority_target: unknown entity " .. tostring(name))
        targets[i] = entity_protos[name]
      end
    end
    setmetatable(data, { __index = function(_, k)
      if k == "priority_targets" then
        local out = {}
        for i, proto in ipairs(targets) do
          out[i] = proto
        end
        return out
      end
    end })
  end
  if t == "ammo-turret" or t == "electric-turret" or t == "fluid-turret" or t == "artillery-turret" then
    data.status = defines.entity_status.working
    data.kills = 0
    writable.kills = "harness"
  elseif t == "generator" or t == "solar-panel" then
    data.energy_generated_last_tick = t == "generator" and 0 or nil
    data.status = defines.entity_status.working
    data.power_production = 0
    writable.power_production = "harness"
    if t == "generator" then
      data.energy_generated_last_tick = 0
      writable.energy_generated_last_tick = "harness"
    end
  elseif t == "accumulator" then
    data.status = defines.entity_status.charging
    data.power_production = 0
    writable.power_production = "harness"
    data.electric_buffer_size, data.energy = 5000000, 2500000
  elseif t == "reactor" then
    data.status = defines.entity_status.working
    data.temperature = 500
    writable.temperature = "harness"
  elseif t == "boiler" or t == "offshore-pump" or t == "pump" or t == "beacon" or t == "roboport" then
    data.status = defines.entity_status.working
  end
  if t == "splitter" or t == "lane-splitter" then
    data.splitter_input_priority, data.splitter_output_priority = "none", "none"
  end
  if t == "splitter" then
    local sp_cb = nil
    data.get_control_behavior = function() return sp_cb or F.belt_behaviors[e] end
    data.get_or_create_control_behavior = function()
      sp_cb = sp_cb or F.belt_behaviors[e] or strict("LuaSplitterControlBehavior", {
        valid = true,
        set_filter = false,
        set_input_side = false,
        set_output_side = false,
        input_side_condition = { comparator = "<", constant = 0 },
        output_side_condition = { comparator = "<", constant = 0 },
        filter_condition = { comparator = "<", constant = 0 },
        input_left_condition = { comparator = "<", constant = 0 },
        input_right_condition = { comparator = "<", constant = 0 },
        output_left_condition = { comparator = "<", constant = 0 },
        output_right_condition = { comparator = "<", constant = 0 },
      })
      return sp_cb
    end
  elseif t == "inserter" then
    -- Filters by slot (fast and bulk inserters have five); the rest have none.
    local filters = {}
    data.filter_slot_count = proto.filter_count or 0
    data.use_filters = false
    data.inserter_filter_mode = "whitelist"
    data.inserter_stack_size_override = 0
    data.belt_stack_size_override = 0
    data.inserter_target_pickup_count = 1
    if proto.name ~= "burner-inserter" then
      data.electric_network_id = 1
      data.electric_buffer_size, data.energy = 1000, 1000
    end
    data.get_filter = function(i)
      assert(i >= 1 and i <= data.filter_slot_count, "get_filter: slot out of range")
      local f = filters[i]
      return f and { name = f.name, quality = f.quality or "normal", comparator = f.comparator or "=" } or nil
    end
    -- An ItemFilter: a name (of normal quality), or {name?, quality?, comparator?}.
    data.set_filter = function(i, f)
      assert(i >= 1 and i <= data.filter_slot_count, "set_filter: slot out of range")
      assert(f == nil or type(f) == "string" or type(f) == "table", "set_filter: an ItemFilter or nil")
      filters[i] = type(f) == "string" and { name = f } or f
    end
    -- An empty hand resting over the pickup side.
    local d = data.direction / 16 * 2 * math.pi
    data.held_stack_position = { x = data.position.x - math.sin(d), y = data.position.y + math.cos(d) }
    data.held_stack = item_stack({}, 1)
    -- No control behaviour until it is wired or asked for (get_or_create_control_behavior).
    local behavior = nil
    local function check_condition(c)
      assert(type(c) == "table" and type(c.comparator) == "string" and type(c.constant) == "number",
        "a CircuitConditionDefinition {first_signal?, comparator, constant, second_signal?}")
      for _, k in pairs({ "first_signal", "second_signal" }) do
        assert(c[k] == nil or (type(c[k].type) == "string" and type(c[k].name) == "string"), k .. " is a SignalID")
      end
    end
    data.get_control_behavior = function() return behavior end
    data.get_or_create_control_behavior = function()
      if not behavior then
        local vals = { circuit_enable_disable = false, connect_to_logistic_network = false,
          circuit_condition = { comparator = "<", constant = 0 }, logistic_condition = { comparator = "<", constant = 0 } }
        behavior = setmetatable({}, {
          __index = function(_, k)
            assert(vals[k] ~= nil, "LuaInserterControlBehavior doesn't contain key " .. tostring(k))
            return vals[k]
          end,
          __newindex = function(_, k, v)
            assert(vals[k] ~= nil, "LuaInserterControlBehavior: can't write " .. tostring(k))
            if k == "circuit_condition" or k == "logistic_condition" then
              check_condition(v)
            else
              assert(type(v) == "boolean", k .. " is a boolean")
            end
            vals[k] = v
          end,
        })
      end
      return behavior
    end
  end

  if t == "inserter" or t == "lamp" then
    -- LuaInserterControlBehavior / LuaLampControlBehavior: made on first use; every field typed.
    local fields = { circuit_enable_disable = "b", circuit_condition = "c", connect_to_logistic_network = "b",
      logistic_condition = "c" }
    -- 2.1.7's wire selections ("w"): an inserter chooses both sides' wires, a lamp only its input's
    -- (its output_networks reads nil, as the game's where the behaviour can't choose).
    fields.input_networks = "w"
    if t == "inserter" then
      for k, v in pairs({ circuit_set_filters = "b", circuit_read_hand_contents = "b", circuit_hand_read_mode = "n",
        circuit_set_stack_size = "b", circuit_stack_control_signal = "s", output_networks = "w" }) do
        fields[k] = v
      end
    else
      for k, v in pairs({ use_colors = "b", color_mode = "n", red_signal = "s", green_signal = "s", blue_signal = "s",
        rgb_signal = "s" }) do
        fields[k] = v
      end
    end
    local defaults = { b = false, n = 0 }
    local behavior = nil
    local function make_behavior()
      local vals = { type = defines.control_behavior.type[t] }
      return setmetatable({}, {
        __index = function(_, k)
          if k == "type" then
            return vals.type
          elseif k == "color" and t == "lamp" then
            return vals.use_colors and F.lamp_signal_colors[e] or nil
          elseif fields[k] then
            if vals[k] == nil and fields[k] == "c" then
              return { comparator = "<", constant = 0, fulfilled = false }
            end
            if vals[k] == nil and fields[k] == "w" then
              return { red = true, green = true }
            end
            return vals[k] == nil and defaults[fields[k]] or vals[k]
          elseif k == "output_networks" then
            return nil
          end
          error("Lua" .. (t == "lamp" and "Lamp" or "Inserter") .. "ControlBehavior doesn't contain key " .. tostring(k), 2)
        end,
        __newindex = function(_, k, v)
          local kind = fields[k]
          assert(kind, "control behaviour: can't write " .. tostring(k))
          if kind == "b" then
            assert(type(v) == "boolean", k .. " is a boolean")
          elseif kind == "n" then
            assert(type(v) == "number", k .. " is a define")
          elseif kind == "s" then
            assert(v == nil or (type(v.name) == "string" and type(v.type) == "string"), k .. " is a SignalID or nil")
          elseif kind == "w" then
            assert(type(v) == "table" and type(v.red) == "boolean" and type(v.green) == "boolean", k .. " is a CircuitNetworkSelection")
          else
            assert(type(v) == "table" and type(v.comparator) == "string", k .. " is a CircuitConditionDefinition")
          end
          vals[k] = v
        end,
      })
    end
    data.get_control_behavior = function() return behavior end
    data.get_or_create_control_behavior = function()
      behavior = behavior or make_behavior()
      return behavior
    end
    data.get_circuit_network = function(id)
      assert(id == defines.wire_connector_id.circuit_red or id == defines.wire_connector_id.circuit_green, "get_circuit_network(wire connector id)")
      return F.networks[e] and F.networks[e][id] or nil
    end
    if t == "lamp" then
      data.color = { r = 1, g = 1, b = 1, a = 1 }
      data.always_on = false
    end
    -- K10: the colour a lamp shows from its circuit network's colour signals, LuaLampControlBehavior.color
    -- (read-only), set by the harness: F.lamp_signal_colors[lamp] = {r, g, b, a}; nil while "Use colors" is off.
  end

  -- Inventories by role. get_inventory knows two indexes: 1 (chest) and 2 (crafter, furnace or
  -- lab input), the way defines.inventory numbers them in 2.0.
  local invs = {}
  if t == "container" or t == "logistic-container" or t == "infinity-container" or t == "linked-container" then
    invs.chest = make_inventory(F.chest_slots and F.chest_slots(data)) -- (F.chest_slots(entity): its size; 16 slots each)
    local c_cb = nil
    data.get_control_behavior = function() return c_cb end
    data.get_or_create_control_behavior = function()
      c_cb = c_cb or strict("LuaControlBehavior", { valid = true })
      return c_cb
    end
    if proto.logistic_mode == "requester" then
      invs.trash = make_inventory(10)
    end
  elseif t == "character-corpse" then
    invs.corpse = make_inventory(20)
  elseif t == "roboport" then
    invs.robots, invs.repair = make_inventory(7), make_inventory(7)
  elseif t == "logistic-robot" or t == "construction-robot" then
    invs.robot_cargo = make_inventory(1)
  elseif t == "cargo-wagon" then
    invs.cargo = make_inventory(40)
  elseif t == "assembling-machine" then
    invs.input, invs.output, invs.modules, invs.trash = make_inventory(6), make_inventory(4), make_inventory(2), make_inventory(0)
    rawset(invs.modules, "index", defines.inventory.crafter_modules)
  elseif t == "space-platform-hub" then
    invs.chest, invs.trash = make_inventory(40), make_inventory(10)
  elseif t == "cargo-landing-pad" then
    invs.chest, invs.trash = make_inventory(40), make_inventory(10)
  elseif t == "rocket-silo" then
    invs.input, invs.output, invs.rocket, invs.trash = make_inventory(3), make_inventory(1), make_inventory(10), make_inventory(20)
  elseif t == "furnace" then
    invs.input, invs.output, invs.fuel = make_inventory(1), make_inventory(1), make_inventory(1)
  elseif t == "lab" then
    invs.input, invs.modules = make_inventory(3), make_inventory(2)
    rawset(invs.modules, "index", defines.inventory.lab_modules)
  elseif t == "beacon" then
    invs.modules = make_inventory(2, 1)
    rawset(invs.modules, "index", defines.inventory.beacon_modules)
  end
  if t == "ammo-turret" then
    invs.turret_ammo = make_inventory(1)
  elseif t == "car" or t == "spider-vehicle" or t == "artillery-turret" or t == "artillery-wagon" then
    invs.vehicle_ammo = make_inventory((t == "artillery-turret" and 1) or (t == "spider-vehicle" and 4) or 3)
  end
  -- A car's trunk and a spidertron's (F.trunk_size slots, the harness fills them), and a burner
  -- vehicle's fuel slot: its burner's inventory.
  if t == "car" or t == "spider-vehicle" then
    invs.trunk = make_inventory(F.trunk_size or 20)
  end
  if t == "spider-vehicle" then
    invs.spider_trash = make_inventory(10)
  elseif proto.name == "tank" then
    invs.car_trash = make_inventory(10)
  elseif t == "asteroid-collector" then
    invs.output = make_inventory(39)
  end
  if (t == "car" or t == "locomotive") and data.burner then
    invs.fuel = data.burner.inventory
  end
  if proto.name == "boiler" or t == "reactor" then
    invs.fuel, invs.burnt = make_inventory(1), make_inventory(t == "reactor" and 1 or 0)
  elseif proto.name == "burner-mining-drill" or proto.name == "burner-inserter" then
    invs.fuel = make_inventory(1)
  end
  if proto.name == "stone-furnace" or proto.name == "burner-mining-drill" or proto.name == "burner-inserter"
      or proto.name == "boiler" or t == "reactor" then
    local bvals = { remaining_burning_fuel = 0, inventory = invs.fuel, currently_burning = false }
    data.burner = setmetatable({}, {
      __index = function(_, k)
        if k == "currently_burning" then
          return bvals.currently_burning or nil
        end
        if bvals[k] == nil then
          error("LuaBurner doesn't contain key " .. tostring(k), 2)
        end
        return bvals[k]
      end,
      __newindex = function(_, k, v)
        if k ~= "remaining_burning_fuel" and k ~= "currently_burning" then
          error("LuaBurner: can't write " .. tostring(k), 2)
        end
        bvals[k] = v == nil and false or v
      end,
    })
  end
  -- Each inventory's index, as get_inventory finds it (2.1.24's numbers): get_inventory(i).index == i.
  for i, role in pairs(INVENTORY_ROLES[t] or INVENTORY_ROLES.default) do
    for _, r in ipairs(type(role) == "table" and role or { role }) do
      if invs[r] and rawget(invs[r], "index") == nil then
        rawset(invs[r], "index", i)
      end
    end
  end
  -- Where turrets point (the weapon's orientation; a vehicle's turret relative to its body), as
  -- turrets.lua reads them; the harness turns them.
  if t == "ammo-turret" or t == "electric-turret" or t == "fluid-turret" then
    data.orientation = 0
  elseif t == "car" or t == "artillery-turret" or t == "artillery-wagon" then
    data.relative_turret_orientation = 0
  end
  if t == "spider-vehicle" then
    data.torso_orientation = 0
  end
  if t == "car" or t == "spider-vehicle" then
    data.driver_is_gunner = true
    data.selected_gun_index = 1
    optional.logistic_cell, optional.logistic_network = true, true
    writable.logistic_cell, writable.logistic_network = "harness", "harness"
    data.logistic_cell = params.logistic_cell
    data.logistic_network = params.logistic_network or (proto.name == "tank" and F.network or nil)
  end
  data.self = e
  F.datas[e] = data
  if t == "car" or t == "spider-vehicle" or t == "locomotive" or t == "cargo-wagon" or t == "fluid-wagon" or t == "character" then
    F.by_unit[data.unit_number] = e
  end
  F.inventories[e] = invs
  data.mirroring = false
  -- 2.1.7's LuaEntity.flip{horizontal}, as 2.1.24 does it (a headless check): the mirroring toggles and
  -- the direction mirrors over the map's vertical axis (H: east <-> west) or horizontal one (V: north
  -- <-> south); false for what can't be flipped (F.unflippable[type]).
  data.flip = function(p)
    assert(type(p) == "table" and type(p.horizontal) == "boolean", "flip{horizontal = bool}")
    if F.unflippable[t] then
      return false
    end
    data.mirroring = not data.mirroring
    data.direction = p.horizontal and (16 - data.direction) % 16 or (24 - data.direction) % 16
    return true
  end
  -- Copies what the fake knows of settings: assembler recipe, inserter filters/stack override,
  -- splitter priorities/filter, and assembler-onto-inserter logistic condition.
  data.copy_settings = function(source, by_player)
    assert(source and source.valid, "copy_settings: a valid entity")
    if by_player ~= nil then
      raise("on_pre_entity_settings_pasted", { source = source, destination = e, player_index = by_player.index })
      F.player_events[#F.player_events + 1] = "on_entity_settings_pasted"
    end
    local result = {}
    if t == "assembling-machine" and (source.type == "assembling-machine"
        or source.type == "entity-ghost" and source.ghost_type == "assembling-machine") then
      local r = source.get_recipe()
      result = data.set_recipe(r and r.name or nil)
    elseif t == "display-panel" then
      data.display_panel_text = source.display_panel_text
    elseif (t == "car" or t == "spider-vehicle") and source.type == t then -- (not the grid: measured in 2.1.28)
      for i = 1, #data.get_inventory(2) do
        data.get_inventory(2).set_filter(i, source.get_inventory(2).get_filter(i))
      end
      data.orientation, data.driver_is_gunner = source.orientation, source.driver_is_gunner
      if t == "spider-vehicle" then
        data.entity_label, data.color = source.entity_label, source.color
        local to = data.get_logistic_sections()
        for i = to.sections_count, 1, -1 do
          to.remove_section(i)
        end
        for _, sec in ipairs(source.get_logistic_sections().sections) do
          to.add_section(sec.group).filters = sec.filters
        end
      end
    elseif t == "inserter" and source.type == "assembling-machine" then
      -- One of Factorio's special pastes, as the engine does it: an assembler's recipe onto an inserter
      -- enables it while the product is under a number in the logistic network.
      local r = source.get_recipe()
      if r then
        local cb = e.get_or_create_control_behavior()
        cb.connect_to_logistic_network = true
        cb.logistic_condition = { first_signal = { type = "item", name = r.name }, comparator = "<", constant = 10 }
      end
    elseif t == "inserter" and source.type == "inserter" then
      data.use_filters = source.use_filters
      data.inserter_filter_mode = source.inserter_filter_mode
      data.inserter_stack_size_override = source.inserter_stack_size_override
      data.belt_stack_size_override = source.belt_stack_size_override
      local n = math.min(data.filter_slot_count or 0, source.filter_slot_count or 0)
      for i = 1, n do
        local f = source.get_filter(i)
        data.set_filter(i, f and f.name or nil)
      end
    elseif t == "splitter" and source.type == "splitter" then
      data.splitter_input_priority = source.splitter_input_priority
      data.splitter_output_priority = source.splitter_output_priority
      data.splitter_filter = source.splitter_filter
    elseif t == "loader" and source.type == t then
      data.loader_filter_mode = source.loader_filter_mode
      for i = 1, math.min(data.filter_slot_count, source.filter_slot_count) do
        data.set_filter(i, source.get_filter(i))
      end
    elseif t == "infinity-container" and source.type == t then
      data.remove_unfiltered_items = source.remove_unfiltered_items
      local list = {}
      for i, f in ipairs(source.infinity_container_filters) do
        list[i] = { index = f.index, name = f.name, quality = f.quality, count = f.count, mode = f.mode }
      end
      data.infinity_container_filters = list
    elseif t == "infinity-pipe" and source.type == t then
      data.set_infinity_pipe_filter(source.get_infinity_pipe_filter())
    elseif t == "linked-container" and source.type == t then
      data.link_id = source.link_id
    elseif t == "electric-energy-interface" and source.type == t then
      data.power_production, data.power_usage = source.power_production, source.power_usage
      data.electric_buffer_size = source.electric_buffer_size
    elseif t == "arithmetic-combinator" and source.type == t then
      e.get_control_behavior().parameters = source.get_control_behavior().parameters
    end
    if by_player ~= nil then
      raise("on_entity_settings_pasted", { source = source, destination = e, player_index = by_player.index })
    end
    return result
  end
  -- Circuit signals the harness puts on the entity's networks (F.signals[e][connector id]).
  data.get_signals = function(connector)
    local by = F.signals[e]
    return by and by[connector] or nil
  end
  data.get_signals_changed = function(connector, tick_of_last_check)
    F.signals_changed_asked = (F.signals_changed_asked or 0) + 1
    if connector ~= defines.wire_connector_id.circuit_red and connector ~= defines.wire_connector_id.circuit_green then
      return nil
    end
    if not F.networks[e] or not F.networks[e][connector] then
      return nil
    end
    if tick_of_last_check == nil then
      return true
    end
    local sc = F.signals_changed[e]
    local changed_at = sc and sc[connector] or 0
    return changed_at > tick_of_last_check
  end
  -- One signal's value on these connectors' networks, summed (a train's circuit wait reads its stop's).
  data.get_signal = function(sig, connector, extra)
    assert(type(sig) == "table" and type(sig.name) == "string" and connector, "get_signal(SignalID, wire connector id, extra?)")
    local n = 0
    for _, c in ipairs({ connector, extra }) do
      for _, s in ipairs((F.signals[e] or {})[c] or {}) do
        if s.signal.name == sig.name and (s.signal.type or "item") == (sig.type or "item") then
          n = n + s.count
        end
      end
    end
    return n
  end
  if t == "arithmetic-combinator" or t == "decider-combinator" or t == "constant-combinator" or t == "selector-combinator" then
    data.combinator_description = ""
  end
  if t == "programmable-speaker" then
    -- Its parameters and alert_parameters (read as copies, written whole), and LuaProgrammableSpeakerControlBehavior:
    -- circuit_parameters, circuit_condition (`fulfilled` as the harness sets it) and 2.1.7's input_networks. The
    -- behaviour is made on first use.
    local parts = {
      parameters = { playback_volume = 1, playback_mode = "local", allow_polyphony = false, volume_controlled_by_signal = false },
      alert_parameters = { show_alert = false, show_on_map = true, alert_message = "" },
    }
    local function copy(v)
      local out = {}
      for k, x in pairs(v) do
        out[k] = x
      end
      return out
    end
    data.status = defines.entity_status.working
    data.parameters, data.alert_parameters = parts.parameters, parts.alert_parameters
    writable.parameters, writable.alert_parameters = true, true
    local speaker_cb = nil
    data.get_control_behavior = function() return speaker_cb end
    data.get_or_create_control_behavior = function()
      if not speaker_cb then
        local vals = { circuit_parameters = { signal_value_is_pitch = false, stop_playing_sounds = false, instrument_id = 0, note_id = 0 },
          circuit_condition = { comparator = "<", constant = 0 }, input_networks = { red = true, green = true } }
        speaker_cb = setmetatable({}, {
          __index = function(_, k)
            if k == "valid" then
              return true
            elseif k == "type" then
              return defines.control_behavior.type.programmable_speaker
            elseif vals[k] then
              return copy(vals[k])
            end
            error("LuaProgrammableSpeakerControlBehavior doesn't contain key " .. tostring(k), 2)
          end,
          __newindex = function(_, k, v)
            assert(vals[k] and type(v) == "table", "LuaProgrammableSpeakerControlBehavior: can't write " .. tostring(k))
            vals[k] = copy(v)
          end,
        })
      end
      return speaker_cb
    end
    data.get_circuit_network = function(id)
      assert(id == defines.wire_connector_id.circuit_red or id == defines.wire_connector_id.circuit_green, "get_circuit_network(wire connector id)")
      return F.networks[e] and F.networks[e][id] or nil
    end
  end
  if t == "display-panel" then
    -- 2.1's display panel: its icon (a SignalID or nil) and text "visible on the display panel", and
    -- LuaDisplayPanelControlBehavior.records ({text, icon, condition = CircuitConditionDefinition}),
    -- each condition's `fulfilled` as the harness sets it. Made on first use.
    data.display_panel_text = ""
    data.display_panel_always_show = false
    data.display_panel_show_in_chart = false
    local panel_cb = nil
    data.get_control_behavior = function() return panel_cb end
    data.get_or_create_control_behavior = function()
      if not panel_cb then
        local vals = { records = {} }
        panel_cb = setmetatable({}, {
          __index = function(_, k)
            if k == "type" then
              return 17
            elseif k == "records" then
              return vals.records
            elseif k == "records_count" then
              return #vals.records
            elseif k == "valid" then
              return true
            end
            error("LuaDisplayPanelControlBehavior doesn't contain key " .. tostring(k), 2)
          end,
          __newindex = function(_, k, v)
            assert(k == "records", "LuaDisplayPanelControlBehavior: can't write " .. tostring(k))
            assert(type(v) == "table", "records is an array of DisplayPanelMessageDefinition")
            for _, r in ipairs(v) do
              assert(type(r) == "table" and type(r.condition) == "table", "a record needs a condition")
            end
            vals.records = v
          end,
        })
      end
      return panel_cb
    end
    data.get_circuit_network = function(id)
      assert(id == defines.wire_connector_id.circuit_red or id == defines.wire_connector_id.circuit_green, "get_circuit_network(wire connector id)")
      return F.networks[e] and F.networks[e][id] or nil
    end
  end
  if t == "arithmetic-combinator" then
    local behavior = { parameters = { first_signal = { type = "item", name = "iron-plate" }, second_constant = 2, operation = "*",
      output_signal = { type = "item", name = "iron-plate" } } }
    data.get_control_behavior = function() return behavior end
  elseif t == "constant-combinator" then
    -- Sections: filters, group ("" none), active, multiplier; logistic groups are shared.
    local function new_section(group)
      return make_section(group ~= "" and group or nil, true, true)
    end
    local sections = { new_section() }
    local behavior = setmetatable({ enabled = true }, {
      __index = function(_, k)
        if k == "get_section" then
          return function(i) return sections[i] end
        elseif k == "sections_count" then
          return #sections
        elseif k == "sections" then
          return { table.unpack(sections) }
        elseif k == "add_section" then
          return function(group)
            sections[#sections + 1] = new_section(group)
            return sections[#sections]
          end
        elseif k == "remove_section" then
          return function(i)
            assert(sections[i], "remove_section: no section " .. tostring(i))
            table.remove(sections, i)
            return true
          end
        end
        error("LuaConstantCombinatorControlBehavior doesn't contain key " .. tostring(k), 2)
      end,
    })
    data.get_control_behavior = function() return behavior end
  end
  F.fluid_setters[e] = set_fluid
  F.fluid_counters[e] = set_count
  -- By connector id; a second connector (output, right) only on combinators and power switches.
  data.get_wire_connector = function(id, create)
    assert(type(id) == "number" and type(create) == "boolean", "get_wire_connector(id, or_create)")
    local ids = defines.wire_connector_id
    if id == ids.pole_copper and t ~= "electric-pole" and t ~= "power-switch"
        or id == ids.power_switch_right_copper and t ~= "power-switch"
        or (id == ids.combinator_output_red or id == ids.combinator_output_green) and not t:find("-combinator", 1, true)
        or t == "constant-combinator" and id > ids.circuit_green then
      return nil
    end
    local c = connector(id)
    rawset(c, "owner", e)
    return c
  end
  F.connectors[e] = function(wire_type) -- the first connector for that kind of wire
    local ids = defines.wire_connector_id
    local c = connector(wire_type == defines.wire_type.red and ids.circuit_red or wire_type == defines.wire_type.green and ids.circuit_green
      or ids.pole_copper)
    rawset(c, "owner", e)
    return c
  end
  -- By 2.1.24's numbers (read live), which each entity type reads its own way: inventory 1 is a chest's, a
  -- burner's fuel, a wagon's cargo, a turret's ammo, the hub's main...
  local roles = INVENTORY_ROLES[t] or INVENTORY_ROLES.default
  data.get_inventory = function(i)
    local role = roles[i]
    if type(role) == "table" then
      for _, r in ipairs(role) do
        if invs[r] then
          return invs[r]
        end
      end
      return nil
    end
    return role and invs[role] or nil
  end
  -- As 2.1.24 answers (read live): a locomotive's or burner mining drill's output inventory is its
  -- fuel slot, a boiler's its burnt result inventory of no slots, a car's its trunk.
  data.get_output_inventory = function()
    if t == "locomotive" or proto.name == "burner-mining-drill" then
      return invs.fuel
    elseif t == "car" then
      return invs.trunk
    end
    return invs.output or invs.burnt
  end
  data.get_fuel_inventory = function() return invs.fuel end
  data.get_burnt_result_inventory = function() return invs.burnt end
  data.get_module_inventory = function() return invs.modules end

  local recipe = nil
  if t == "container" or t == "logistic-container" or t == "assembling-machine" or t == "furnace" or t == "lab" or t == "ammo-turret" then
    -- Where the game would put an inserted item: fuel in the fuel slot, ingredients (any item,
    -- here) in the input once a recipe is set.
    data.insert = function(stack)
      local target = invs.chest or invs.input or invs.turret_ammo
      if t == "furnace" and (stack.name == "coal" or stack.name == "wood") then
        target = invs.fuel
      elseif t == "assembling-machine" and not recipe then
        return 0
      end
      return target.insert(stack)
    end
    data.can_insert = function(stack) return true end
  elseif t == "car" or t == "spider-vehicle" or t == "locomotive" or t == "cargo-wagon" or t == "fluid-wagon" then
    -- As the game's LuaEntity.insert on a vehicle: fuel into the fuel slot, ammo into the ammo
    -- slots, what doesn't fit there (and anything else) into the trunk; a locomotive takes only
    -- fuel, a wagon everything into its cargo.
    local FUEL = { coal = true, wood = true }
    data.insert = function(stack)
      local count = stack.count or 1
      local done = 0
      local function into(inv)
        if inv and done < count then
          local d = stack_data(stack)
          done = done + inv.insert({ name = stack.name, count = count - done, quality = stack.quality, spoil_percent = d.spoil,
            health = d.health, ammo = d.ammo, durability = d.durability })
        end
      end
      if FUEL[stack.name] then
        into(invs.fuel)
      elseif stack.name == "firearm-magazine" then
        into(invs.vehicle_ammo)
      end
      if t ~= "locomotive" then
        into(invs.trunk or invs.cargo)
      end
      return done
    end
    data.can_insert = function(stack) return true end
  elseif t == "space-platform-hub" then
    data.insert = function(stack) return invs.chest.insert(stack) end
    data.can_insert = function(stack) return true end
  end
  local recipe_quality = qualities.normal
  if t == "assembling-machine" or t == "furnace" or t == "rocket-silo" then
    data.crafting_progress = 0
    data.bonus_progress = 0
    data.is_crafting = function() return data.crafting_progress > 0 end
    -- With modules and beacons in the game; the prototype's here (assembler 1 and stone furnace).
    data.crafting_speed = t == "furnace" and 1 or (t == "rocket-silo" and 1 or 0.5)
    -- Modules', beacons' and research's productivity together (the harness sets it).
    data.productivity_bonus = 0
    -- 2.x returns the recipe and its quality.
    data.get_recipe = function()
      if t == "furnace" then
        local r = invs.input.get_item_count("iron-ore") > 0 and forces.player.recipes["iron-plate"] or nil
        -- (previous_recipe: the last recipe it had, which the game keeps when the input runs out)
        data.f3d_prev_recipe = r or data.f3d_prev_recipe
        return r, qualities.normal
      end
      return recipe, recipe and recipe_quality or nil
    end
    -- Module and beacon effects (2.x: plain numbers); the harness sets F.effects.
    data.effects = F.effects or {}
  end
  -- Beacons and what they reach (G12): within 5 tiles here; the game uses the beacon's supply area.
  local function near(types)
    local p = data.position
    return data.surface.find_entities_filtered({ area = { { p.x - 5, p.y - 5 }, { p.x + 5, p.y + 5 } }, type = types })
  end
  if t == "assembling-machine" or t == "furnace" or t == "lab" or t == "mining-drill" or t == "rocket-silo" then
    data.get_beacons = function() return near("beacon") end
  elseif t == "beacon" then
    data.effects = F.effects or {}
    data.get_beacon_effect_receivers = function() return near({ "assembling-machine", "furnace", "lab", "mining-drill", "rocket-silo" }) end
  end
  if t == "assembling-machine" or t == "rocket-silo" then
    -- Changing the recipe empties the machine and returns what was in it (2.x shape).
    data.set_recipe = function(name, quality)
      assert(quality == nil or (name ~= nil and qualities[quality]), "set_recipe(name, quality?)")
      recipe_quality = qualities[quality or "normal"]
      if name ~= nil and not forces.player.recipes[name] then
        error("Unknown recipe " .. tostring(name))
      end
      local returned = {}
      for _, inv in pairs({ invs.input, invs.output }) do
        for _, it in pairs(inv.get_contents()) do
          returned[#returned + 1] = { name = it.name, count = it.count, quality = it.quality }
          inv.remove(it)
        end
      end
      recipe = name and forces.player.recipes[name] or nil
      data.crafting_progress = 0
      return returned
    end
  end

  data.destroy = function(p)
    if p and p.raise_destroy then
      raise("script_raised_destroy", { entity = e })
    end
    if F.registered[e] then
      F.destroyed_queue[#F.destroyed_queue + 1] = F.registered[e]
    end
    for i, other in ipairs(data.surface.entities) do
      if other == e then
        table.remove(data.surface.entities, i)
        break
      end
    end
    data.valid = false
    if F.proxies[e] and F.proxies[e].valid then -- (what was asked for it goes with it)
      F.proxies[e].destroy()
    end
    return true
  end
  data.teleport = function(position, to)
    assert(type(position) == "table", "teleport(position, surface?)")
    to = to or data.surface
    -- 2.1.23: a character in a hub doesn't move on its own surface; another surface takes it out.
    if data.hub and to == data.surface then
      return false
    end
    data.hub = nil
    local from_surface = data.surface
    if to ~= from_surface then
      assert(t == "character" or t == "car", "teleport: only characters and cars cross surfaces")
      for i, other in ipairs(from_surface.entities) do
        if other == e then
          table.remove(from_surface.entities, i)
          break
        end
      end
      to.entities[#to.entities + 1] = e
      data.surface = to
    end
    data.position = { x = position.x or position[1], y = position.y or position[2] }
    if to ~= from_surface and t == "character" and data.player and data.player.valid then
      raise("on_player_changed_surface", { player_index = data.player.index, surface_index = from_surface.index })
    end
    return true
  end
  data.rotate = function(p)
    local before = data.direction
    if t == "underground-belt" then
      -- As 2.1.24 turns one: half way round as its other end (entrance <-> exit), and a connected
      -- pair together, with no event for the other end.
      local function flip(d)
        d.direction = (d.direction + 8) % 16
        d.belt_to_ground_type = d.belt_to_ground_type == "input" and "output" or "input"
      end
      flip(data)
      local other = data.underground_belt_neighbour
      if other and other.valid then
        flip(F.datas[other])
      end
    else
      data.direction = (data.direction + ((p and p.reverse) and -4 or 4)) % 16
    end
    if p and p.by_player ~= nil then
      F.player_events[#F.player_events + 1] = "on_player_rotated_entity"
      raise("on_player_rotated_entity", { entity = e, previous_direction = before, player_index = p.by_player.index })
    end
    return true
  end
  data.deplete = function()
    raise("on_resource_depleted", { entity = e })
    data.destroy()
  end

  if t == "character" then
    local requester = make_sections(true)
    optional.logistic_cell, optional.logistic_network = true, true
    writable.logistic_cell, writable.logistic_network = "harness", "harness"
    data.logistic_cell = params.logistic_cell
    data.logistic_network = params.logistic_network or (proto.name == "tank" and F.network or nil)
    data.color = { r = 1, g = 0.63, b = 0.26, a = 1 }  -- the default player colour
    -- Only once the force has researched character logistics (2.1.23: nil before).
    data.get_requester_point = function()
      if forces.player.character_logistic_requests then
        return requester
      end
      return nil
    end
    data.clear_selected_entity = function() data.selected = nil end
    local inventory = make_inventory(80)
    local queue = {}
    data.crafting_queue_progress = 0
    local guns, gun_slots = make_slots(3)
    local ammo, ammo_slots = make_slots(3)
    F.slots[e] = { guns = gun_slots, ammo = ammo_slots }
    data.health, data.max_health = 250, 250
    data.shooting_state = { state = defines.shooting.not_shooting, position = { x = 0, y = 0 } }
    data.selected_gun_index = 1
    local armor, trash = make_inventory(1), make_inventory(10)
    data.character_inventory_slots_bonus = 0
    data.get_inventory = function(i)
      if i == defines.inventory.character_guns then
        return guns
      elseif i == defines.inventory.character_ammo then
        return ammo
      elseif i == defines.inventory.character_main then
        return inventory
      elseif i == defines.inventory.character_armor then
        return armor
      elseif i == defines.inventory.character_trash then
        return trash
      end
      return nil
    end
    data.walking_state = { walking = false, direction = 0 }
    F.walkers[#F.walkers + 1] = data
    data.riding_state = { acceleration = defines.riding.acceleration.nothing, direction = defines.riding.direction.straight }
    data.vehicle_seat = function(v)
      if v then
        data.position = { x = v.position.x, y = v.position.y }
      elseif data.vehicle then
        data.position = { x = data.vehicle.position.x + 2, y = data.vehicle.position.y }
      end
      data.vehicle = v
    end
    data.allow_dispatching_robots = true
    data.reach_distance = 10
    data.build_distance = 10
    data.character_running_speed = 0.15
    data.character_additional_mining_categories = {}
    -- LuaControl.driving = true, the game's own Enter: a seat in the nearest vehicle whose collision box is less than
    -- enter_vehicle_distance away (measured in 2.1.28). Guesses, each the harder one for the bridge: which of several it
    -- takes, that another force's isn't kept from a script, that an occupied spidertron gives its second seat.
    data.get_in = function()
      local best, best_d
      for _, v in ipairs(data.surface.entities) do
        if v.type == "car" or v.type == "spider-vehicle" or v.type == "locomotive" or string.find(v.type, "%-wagon$") then
          local o, b = v.orientation * 2 * math.pi, v.prototype.collision_box
          local x, y = data.position.x - v.position.x, data.position.y - v.position.y
          local ax, ay = x * math.cos(o) + y * math.sin(o), y * math.cos(o) - x * math.sin(o)
          local dx = math.max(b.left_top.x - ax, 0, ax - b.right_bottom.x)
          local dy = math.max(b.left_top.y - ay, 0, ay - b.right_bottom.y)
          local d = math.sqrt(dx * dx + dy * dy)
          if d < (best_d or e.prototype.enter_vehicle_distance or 3) then
            best, best_d = v, d
          end
        end
      end
      if best and best.prototype.allow_passengers == false then
        return
      elseif best and not best.get_driver() then
        best.set_driver(e)
      elseif best and (best.type == "car" or best.type == "spider-vehicle") and not best.get_passenger() then
        best.set_passenger(e)
      end
    end
    data.drop_item_distance = 10
    data.resource_reach_distance = 2.7
    data.item_pickup_distance = 1
    data.character_mining_speed_modifier = 0
    data.crafting_queue_size = 0
    data.is_flying = false
    data.flight_height = 0
    data.get_main_inventory = function() return inventory end
    -- Guns and ammo go to their own inventories, the way the game sorts them.
    data.insert = function(stack)
      local slots = (stack.name == "pistol" and gun_slots) or (stack.name == "firearm-magazine" and ammo_slots) or nil
      if not slots then
        -- (F.inventory_space, as mine_entity: a belt item F takes fills it too.) A LuaItemStack is read as
        -- the game reads one: name, count and quality.
        local room = math.min(stack.count or 1, F.inventory_space)
        if room <= 0 then
          return 0
        end
        local d = stack_data(stack)
        local n = inventory.insert({ name = stack.name, count = room, quality = stack.quality, spoil_percent = d.spoil,
          health = d.health, ammo = d.ammo, durability = d.durability })
        F.inventory_space = F.inventory_space - n
        return n
      end
      for _, slot in ipairs(slots) do
        if not slot.name or slot.name == stack.name then
          slot.name, slot.count = stack.name, (slot.count or 0) + (stack.count or 1)
          slot.ammo = slots == ammo_slots and 10 or nil
          return stack.count or 1
        end
      end
      return 0
    end
    data.can_insert = function(stack) return F.inventory_space > 0 end
    -- (By name alone: normal quality, and not the trash slots: measured in 2.1.28.)
    data.get_item_count = function(name)
      assert(type(name) == "string", "get_item_count(item)")
      return inventory.get_item_count({ name = name, quality = "normal" }) + guns.get_item_count(name) + ammo.get_item_count(name)
    end
    -- (F's pick-up hands back what a lane wouldn't give up.)
    data.remove_item = function(stack)
      local want = stack.count or 1
      local n = inventory.remove({ name = stack.name, count = want, quality = stack.quality })
      F.inventory_space = F.inventory_space + n
      -- As LuaControl.remove_item: from all the character's inventories (freeplay's kit's pistol, L13).
      for _, slots in ipairs({ gun_slots, ammo_slots }) do
        for _, slot in ipairs(slots) do
          if n < want and slot.name == stack.name and (slot.quality or "normal") == (stack.quality or "normal") then
            local take = math.min(want - n, slot.count or 0)
            slot.count, n = (slot.count or 0) - take, n + take
            if slot.count <= 0 then
              slot.name, slot.count, slot.ammo = nil, nil, nil
            end
          end
        end
      end
      return n
    end
    -- Reach is measured to the target's collision box, and what is gathered (ore, trees, rocks) has the shorter resource
    -- reach (measured in 2.1.28; mining by the character itself stops at the same places).
    data.can_reach_entity = function(target)
      local b, at, p = target.prototype.collision_box, target.position, data.position
      local dx = math.max(at.x + b.left_top.x - p.x, 0, p.x - at.x - b.right_bottom.x)
      local dy = math.max(at.y + b.left_top.y - p.y, 0, p.y - at.y - b.right_bottom.y)
      local gathered = target.type == "resource" or target.type == "tree" or target.type == "simple-entity"
      return math.sqrt(dx * dx + dy * dy) <= (gathered and data.resource_reach_distance or data.reach_distance)
    end
    -- LuaControl.mine_tile: the tile's item back, the ground it was laid on back.
    data.mine_tile = function(tile)
      assert(tile.prototype, "mine_tile takes a LuaTile")
      local mp = tile.prototype.mineable_properties
      if not mp.minable then
        return false
      end
      for _, product in pairs(mp.products) do
        inventory.insert({ name = product.name, count = product.amount })
      end
      local key = tile.position.x .. "," .. tile.position.y
      data.surface.tiles[key] = nil
      data.surface.hidden_tiles[key] = nil
      F.tile_decon[key] = nil
      return true
    end
    -- Without `force` it fails when the products don't fit; with it (true: leave it out otherwise) what doesn't
    -- fit is spilled (M2, as 2.1.24 spills it). A belt's items come with it (measured in 2.1.24).
    data.mine_entity = function(target, force)
      assert(force == nil or force == true, "mine_entity: leave out force, or pass true")
      local products = {}
      if target.type == "item-entity" then
        products[1] = { name = target.stack.name, amount = target.stack.count, stack = target.stack }
      else
        for _, product in pairs(target.prototype.mineable_properties.products) do
          products[#products + 1] = { name = product.name, amount = product.amount }
        end
        for _, it in ipairs(F.belt_items_of(target)) do
          products[#products + 1] = { name = it.name, amount = it.count }
        end
      end
      local spill = {}
      for _, product in pairs(products) do
        if F.inventory_space < product.amount then
          if not force then
            return false
          end
          spill[#spill + 1] = { name = product.name, count = product.amount }
        else
          F.inventory_space = F.inventory_space - product.amount
          inventory.insert(product.stack or { name = product.name, count = product.amount })
        end
      end
      for _, stack in ipairs(spill) do
        F.spilled[#F.spilled + 1] = stack
      end
      target.destroy()
      return true
    end
    data.begin_crafting = function(p)
      if not forces.player.recipes[p.recipe] then
        error("Unknown recipe " .. p.recipe)
      end
      queue[#queue + 1] = { index = #queue + 1, recipe = p.recipe, count = p.count, prerequisite = false }
      data.crafting_queue_size = data.crafting_queue_size + p.count
      data.crafting_queue = #queue > 0 and queue or nil
      return p.count
    end
    data.cancel_crafting = function(p)
      for k, item in ipairs(queue) do
        if item.index == p.index then
          assert(p.count >= 1 and p.count <= item.count, "cancel_crafting: bad count")
          item.count = item.count - p.count
          data.crafting_queue_size = data.crafting_queue_size - p.count
          if item.count == 0 then
            table.remove(queue, k)
          end
        end
      end
      data.crafting_queue = #queue > 0 and queue or nil
    end
    -- Limited by the ingredients in the main inventory.
    data.get_craftable_count = function(name)
      local recipe = forces.player.recipes[name]
      local n = nil
      for _, ing in pairs(recipe.ingredients) do
        local can = math.floor(inventory.get_item_count(ing.name) / ing.amount)
        n = n and math.min(n, can) or can
      end
      return n or 0
    end
  end

  setmetatable(e, {
    __index = function(_, k)
      if F.tree_reads and (k == "graphics_variation" or string.sub(k, 1, 5) == "tree_") then
        F.tree_reads = F.tree_reads + 1 -- (a test counts what a tree's record reads)
      end
      if F.tree_reads and t == "tree" and k == "name" then
        F.tree_name_reads = (F.tree_name_reads or 0) + 1
      end
      -- (Most reads: a field that is there and isn't one of those worked out below.)
      if not WORKED_OUT[k] and not (F.spider_fields and F.spider_fields[data]) then
        local v = data[k]
        if v ~= nil then
          return v
        end
      end
      if k == "bounding_box" then
        local b, p = proto.collision_box, data.position
        -- (BoundingBox: the third member is there when it isn't zero.)
        local turned = (t == "car" or t == "locomotive" or t == "cargo-wagon" or t == "fluid-wagon") and data.orientation or 0
        return { left_top = { x = p.x + b.left_top.x, y = p.y + b.left_top.y },
                 right_bottom = { x = p.x + b.right_bottom.x, y = p.y + b.right_bottom.y },
                 orientation = turned ~= 0 and turned or nil }
      end
      if k == "force_index" then  -- (LuaControl; F.force_reads counts them)
        F.force_reads = (F.force_reads or 0) + 1
        return F.force_ids and F.force_ids[e] or data.force.index
      end
      if k == "surface_index" then
        return data.surface.index
      end
      local spider = F.spider_fields and F.spider_fields[data]
      if spider and spider.get(k) ~= nil then
        return spider.get(k)
      end
      if k == "item_request_proxy" then
        local proxy = F.proxies[e]
        return proxy and proxy.valid and proxy or nil
      end
      if k == "item_requests" and t == "item-request-proxy" then
        local out, by = {}, {}
        for _, plan in pairs(data.insert_plan or {}) do
          local id = plan.id or {}
          local q = id.quality or "normal"
          local key = tostring(id.name) .. "/" .. tostring(q)
          local n = 0
          for _, at in pairs(plan.items and plan.items.in_inventory or {}) do
            n = n + (at.count or 1)
          end
          if by[key] then
            by[key].count = by[key].count + n
          else
            by[key] = { name = id.name, count = n, quality = q }
            out[#out + 1] = by[key]
          end
        end
        return out
      end
      -- 2.x: a furnace's last recipe as {name, quality} (prototypes); nil before its first. Other
      -- entities haven't got it.
      if k == "previous_recipe" and t == "furnace" then
        data.get_recipe()
        local r = data.f3d_prev_recipe
        return r and { name = prototypes.recipe[r.name], quality = qualities.normal } or nil
      end
      local v = data[k]
      if v == nil and data.type == "inserter" and (k == "pickup_position" or k == "drop_position") then
        local at, turn = proto["inserter_" .. k], (data.direction or 0) / 16 * 2 * math.pi
        local x, y, c, s = at.x or at[1], at.y or at[2], math.cos(turn), math.sin(turn)
        return { x = data.position.x + x * c - y * s, y = data.position.y + x * s + y * c }
      end
      if v == nil and not optional[k] and not (spider and (k == "autopilot_destination" or k == "follow_target")) then
        error("LuaEntity (" .. t .. ") doesn't contain key " .. tostring(k), 2)
      end
      return v
    end,
    __newindex = function(_, k, v)
      local spider = F.spider_fields and F.spider_fields[data]
      if spider and spider.set(k, v) then
        return
      end
      if k == "driving" and t == "character" then
        assert(v == true, "LuaControl.driving: only getting in is stood in for")
        return data.get_in()
      end
      -- (Whether the game takes it from a wagon's seat isn't known: here it doesn't, so the bridge must not try.)
      if k == "riding_state" and data.vehicle and string.find(data.vehicle.type, "%-wagon$") then
        error("LuaEntity: riding_state in a wagon", 2)
      end
      if not writable[k] then
        error("LuaEntity: can't write " .. tostring(k), 2)
      end
      -- A direction is one of defines.direction's 16 and a position finite, as the game insists.
      if k == "walking_state" and type(v) == "table" and v.direction ~= nil then
        local d = v.direction
        if not (type(d) == "number" and d == math.floor(d) and d >= 0 and d < 16) then
          error("LuaEntity: walking_state.direction must be a defines.direction, not " .. tostring(d), 2)
        end
      end
      if k == "shooting_state" and type(v) == "table" and type(v.position) == "table" then
        local p = v.position
        local x, y = p.x or p[1], p.y or p[2]
        if not (type(x) == "number" and type(y) == "number" and x == x and y == y and math.abs(x) < 1e7 and math.abs(y) < 1e7) then
          error("LuaEntity: shooting_state.position must be a finite position on the map", 2)
        end
      end
      data[k] = v
    end,
  })
  surface.entities[#surface.entities + 1] = e
  if t == "item-request-proxy" then
    F.proxies[params.target] = e
  end
  if proto.spider_engine and t == "spider-unit" then
    for _, leg in ipairs(proto.spider_engine.legs) do
      make_entity(surface, { name = leg.leg, force = params.force,
        position = { x = data.position.x + leg.ground_position[1], y = data.position.y + leg.ground_position[2] } })
    end
  end
  return e
end

-- The searches read each entity's own table: every one of them goes through all entities, and an entity's __index for each
-- of their fields was most of a test's time.
local function bounds(e)
  e = F.datas[e] or e
  local b = e.prototype.collision_box
  local p = e.position
  return p.x + b.left_top.x, p.y + b.left_top.y, p.x + b.right_bottom.x, p.y + b.right_bottom.y
end

-- A name filter (a string or a list of them) as {name = true}.
local function name_set(list)
  if type(list) == "string" then
    return { [list] = true }
  end
  local set = {}
  for _, x in pairs(list) do
    set[x] = true
  end
  return set
end

local function list_has(list, v)
  if type(list) == "string" then
    return list == v
  end
  for _, x in pairs(list) do
    if x == v then
      return true
    end
  end
  return false
end

local function make_surface(index, name, default_tile)
  local surface = {
    index = index, name = name, entities = {}, tiles = {}, daytime = 0.2, darkness = 0, valid = true,
    wind_orientation = 0.25, wind_speed = 0.02,
    ticks_per_day = 25000, always_day = false, freeze_daytime = false, min_brightness = 0.15, solar_power_multiplier = 1,
    dusk = 0.25, evening = 0.45, morning = 0.55, dawn = 0.75,
    map_gen_settings = { seed = 123456789 }, -- /seed (console.lua)
    peaceful_mode = false, no_enemies_mode = false, ignore_surface_conditions = false,
  }
  -- Surface properties (F.surface_props on the harness side); Nauvis's by default.
  surface.props = { gravity = 10, pressure = 1000, ["magnetic-field"] = 90, ["solar-power"] = 100, ["day-night-cycle"] = 25000,
    ["robot-energy-usage"] = 1 }
  surface.get_property = function(prop)
    assert(prototypes.surface_property[prop], "get_property: unknown surface property " .. tostring(prop))
    return surface.props[prop] or 0
  end
  -- LuaSegmentedUnit: F.add_segmented_unit puts them here.
  surface.segmented = {}
  surface.get_segmented_units = function() return surface.segmented end
  surface.hidden_tiles = {} -- "x,y" -> the tile hidden under a placed one (set_tiles over a natural tile)
  F.tile_decon = {} -- "x,y" -> true: ordered for deconstruction (LuaTile.order_deconstruction)
  surface.get_tile = function(x, y)
    local key = x .. "," .. y
    -- Where no chunk is generated, or it was deleted, the game gives a tile that isn't valid: reading its name fails.
    -- (Only the chunks in F.ungenerated: many tests build far outside the 7 x 7 chunks this map calls generated.)
    if F.ungenerated[math.floor(x / 32) .. "," .. math.floor(y / 32)] then
      return setmetatable({ valid = false, object_name = "LuaTile" }, { __index = function(_, k)
        error("LuaTile API call when LuaTile was invalid: " .. tostring(k), 2)
      end })
    end
    local n = surface.tiles[key] or default_tile or ((x < -40) and "water" or "grass-1")
    return setmetatable({ name = n, position = { x = x, y = y }, valid = true, prototype = tile_protos[n],
      to_be_deconstructed = function(force) return F.tile_decon[key] == true end,
      order_deconstruction = function(force, ...)
        assert(force and select("#", ...) == 0, "order_deconstruction(force)")
        if tile_protos[n].mineable_properties.minable then
          F.tile_decon[key] = true
        end
      end,
      cancel_deconstruction = function(force, ...)
        assert(force and select("#", ...) == 0, "cancel_deconstruction(force)")
        F.tile_decon[key] = nil
      end,
      get_tile_ghosts = function(force)
        local out = {}
        for _, e in ipairs(surface.entities) do
          if e.type == "tile-ghost" and math.floor(e.position.x) == x and math.floor(e.position.y) == y then
            out[#out + 1] = e
          end
        end
        return out
      end,
      has_tile_ghost = function(force)
        for _, e in ipairs(surface.entities) do
          if e.type == "tile-ghost" and math.floor(e.position.x) == x and math.floor(e.position.y) == y then
            return true
          end
        end
        return false
      end }, { __index = function(_, k)
        if k == "hidden_tile" then
          return surface.hidden_tiles[key]
        end
        error("LuaTile doesn't contain key " .. tostring(k), 2)
      end })
  end
  -- 2.x signature: (tiles, correct_tiles, remove_colliding_entities, remove_colliding_decoratives, raise_event).
  surface.set_tiles = function(tiles, correct, remove_entities, remove_decoratives, raise_event)
    assert(type(tiles) == "table" and correct ~= nil and remove_entities ~= nil and remove_decoratives ~= nil and raise_event ~= nil,
      "set_tiles: pass every argument")
    local changed = {}
    for _, t in pairs(tiles) do
      assert(tile_protos[t.name], "set_tiles: unknown tile " .. tostring(t.name))
      local key = t.position.x .. "," .. t.position.y
      local was = surface.get_tile(t.position.x, t.position.y).name
      -- Only natural tiles (not mineable) become hidden, as in the game (LuaTile.hidden_tile).
      if not tile_protos[was].mineable_properties.minable then
        surface.hidden_tiles[key] = was
      end
      F.tile_decon[key] = nil
      surface.tiles[key] = t.name
      changed[#changed + 1] = { position = t.position, name = t.name } -- (Tile: no old_tile, unlike a built tile's event)
    end
    if raise_event then
      raise("script_raised_set_tiles", { surface_index = surface.index, tiles = changed })
    end
  end
  surface.count_entities_filtered = function(f)
    local n = 0
    for _, e in pairs(surface.find_entities_filtered(f)) do
      local layers = e.prototype.collision_mask and e.prototype.collision_mask.layers
      local hit = f.collision_mask == nil
      for _, layer in pairs(f.collision_mask or {}) do
        hit = hit or (layers and layers[layer]) or false
      end
      if hit then
        n = n + 1
      end
    end
    return f.limit and math.min(n, f.limit) or n
  end
  surface.count_tiles_filtered = function(f)
    for k in pairs(f) do
      assert(k == "area" or k == "name" or k == "collision_mask" or k == "limit", "count_tiles_filtered: unexpected filter " .. tostring(k))
    end
    local named -- TileID or an array of them; the game refuses names it hasn't got
    for _, name in pairs(type(f.name) == "table" and f.name or { f.name }) do
      assert(tile_protos[name], "count_tiles_filtered: unknown tile name " .. tostring(name))
      named = named or {}
      named[name] = true
    end
    local a = f.area
    local x1, y1 = a[1][1] or a[1].x, a[1][2] or a[1].y
    local x2, y2 = a[2][1] or a[2].x, a[2][2] or a[2].y
    local n = 0
    for ty = math.floor(y1), math.ceil(y2) - 1 do
      for tx = math.floor(x1), math.ceil(x2) - 1 do
        local tile = surface.get_tile(tx, ty)
        local layers = tile.prototype.collision_mask.layers
        local hit = f.collision_mask == nil
        for layer in pairs(f.collision_mask or {}) do
          hit = hit or layers[layer] == true
        end
        if hit and (not named or named[tile.name]) then
          n = n + 1
        end
      end
    end
    return f.limit and math.min(n, f.limit) or n
  end
  surface.find_tiles_filtered = function(f)
    for k in pairs(f) do
      assert(k == "area" or k == "collision_mask" or k == "limit" or k == "name" or k == "to_be_deconstructed",
        "find_tiles_filtered: unexpected filter " .. tostring(k))
    end
    local a, out = f.area, {}
    local names = f.name and name_set(f.name)
    for ty = math.floor(a[1][2]), math.ceil(a[2][2]) - 1 do
      for tx = math.floor(a[1][1]), math.ceil(a[2][1]) - 1 do
        local tile = surface.get_tile(tx, ty)
        local hit = f.collision_mask == nil
        for layer in pairs(f.collision_mask or {}) do
          hit = hit or tile.prototype.collision_mask.layers[layer] == true
        end
        hit = hit and (not names or names[tile.name] == true)
          and (f.to_be_deconstructed == nil or tile.to_be_deconstructed() == f.to_be_deconstructed)
        if hit and #out < (f.limit or math.huge) then
          out[#out + 1] = tile
        end
      end
    end
    return out
  end
  surface.create_trivial_smoke = function(p)
    assert(p.name and p.position, "create_trivial_smoke takes {name, position}")
    F.smokes = F.smokes or {}
    F.smokes[#F.smokes + 1] = p.name
  end
  surface.set_tile = function(x, y, n)
    surface.tiles[x .. "," .. y] = n
  end
  -- Decoratives: F.add_decorative puts {name, x, y, amount} here. find_decoratives_filtered
  -- takes only an area (the bridge's one use) and returns 2.x DecorativeResults.
  surface.decoratives = {}
  surface.find_decoratives_filtered = function(f)
    assert(type(f) == "table" and f.area, "find_decoratives_filtered: the bridge passes an area")
    for k in pairs(f) do
      assert(k == "area", "find_decoratives_filtered: unexpected filter " .. tostring(k))
    end
    local a = f.area
    local x1, y1 = a[1][1] or a[1].x, a[1][2] or a[1].y
    local x2, y2 = a[2][1] or a[2].x, a[2][2] or a[2].y
    local out = {}
    for _, d in ipairs(surface.decoratives) do
      if d.x >= x1 and d.x < x2 and d.y >= y1 and d.y < y2 then
        out[#out + 1] = {
          position = { x = d.x, y = d.y },
          decorative = strict("LuaDecorativePrototype", { name = d.name }),
          amount = d.amount,
        }
      end
    end
    return out
  end
  surface.is_chunk_generated = function(c)
    local cx, cy = c.x or c[1], c.y or c[2]
    return (math.abs(cx) <= 3 and math.abs(cy) <= 3 or F.generated[cx .. "," .. cy] == true) and not F.ungenerated[cx .. "," .. cy]
  end
  surface.request_to_generate_chunks = function(p, radius)
    F.chunk_generate_requests = (F.chunk_generate_requests or 0) + 1
    F.generate_requests[#F.generate_requests + 1] = { p.x or p[1], p.y or p[2], radius or 0 }
  end
  surface.force_generate_chunk_requests = function() end
  -- LuaChunkIterator: called again and again, it gives each generated chunk, then nil.
  surface.get_chunks = function()
    local cx, cy = -4, -3
    return function()
      cx = cx + 1
      if cx > 3 then
        cx, cy = -3, cy + 1
      end
      if cy > 3 then
        return nil
      end
      return { x = cx, y = cy, area = { left_top = { x = cx * 32, y = cy * 32 }, right_bottom = { x = cx * 32 + 32, y = cy * 32 + 32 } } }
    end
  end
  -- A character is put on the nearest land eastwards (the fake map is water west of x = -40).
  surface.find_non_colliding_position = function(name, center, radius)
    if name ~= "character" then
      return center
    end
    local x, y = center.x or center[1], center.y or center[2]
    for d = 0, radius or 10 do
      if surface.get_tile(math.floor(x + d), math.floor(y)).name ~= "water" then
        return { x = x + d, y = y }
      end
    end
    return nil
  end
  -- (The enemy force's targets too: what worms look for.)
  local MILITARY = { character = true, car = true, ["spider-vehicle"] = true, ["ammo-turret"] = true, ["electric-turret"] = true }
  surface.find_nearest_enemy = function(p)
    assert(p.position and p.force and p.max_distance, "find_nearest_enemy{position, max_distance, force}")
    local best, best_d
    local px, py = p.position.x or p.position[1], p.position.y or p.position[2]
    local force = type(p.force) == "string" and p.force or p.force.name
    for _, e in ipairs(surface.entities) do
      if e.force.name ~= force and e.force.name ~= "neutral" and (e.type == "unit" or e.type == "unit-spawner" or e.type == "turret"
          or (force == "enemy" and MILITARY[e.type])) then
        local d = (e.position.x - px) ^ 2 + (e.position.y - py) ^ 2
        if d <= p.max_distance ^ 2 and (not best_d or d < best_d) then
          best, best_d = e, d
        end
      end
    end
    return best
  end
  surface.find_entity = function(name, position)
    local quality = type(name) == "table" and name.quality or nil
    name = type(name) == "table" and name.name or name
    for _, e in ipairs(surface.entities) do
      if e.name == name and (not quality or (e.quality and e.quality.name or "normal") == quality) and e.position.x == (position.x or position[1]) and e.position.y == (position.y or position[2]) then
        return e
      end
    end
    return nil
  end
  surface.find_logistic_networks_by_construction_area = function(position, force)
    assert(position and force, "find_logistic_networks_by_construction_area(position, force)")
    if F.construction_networks then
      return F.construction_networks
    end
    -- The force's networks (F.lnets) with a cell whose construction area holds the point.
    local out = {}
    for _, net in pairs(F.lnets[surface.name] or {}) do
      for _, c in pairs(net.cells) do
        if c.is_in_construction_range(position) then
          out[#out + 1] = net
          break
        end
      end
    end
    return out
  end
  surface.find_entities_filtered = function(f)
    -- (Tests count searches by their type filter: F.finds["cargo-pod"], F.finds["unit,turret"]...)
    if F.finds and f.type then
      local key = type(f.type) == "table" and table.concat(f.type, ",") or tostring(f.type)
      F.finds[key] = (F.finds[key] or 0) + 1
    end
    if f.limit and not f.collision_mask and f.limit <= 0 then
      return {}
    end
    local out = {}
    local ax1, ay1, ax2, ay2, px, py
    if f.area then
      local a1, a2 = f.area[1] or f.area.left_top, f.area[2] or f.area.right_bottom
      ax1, ay1 = a1.x or a1[1], a1.y or a1[2]
      ax2, ay2 = a2.x or a2[1], a2.y or a2[2]
    end
    if f.position then
      px, py = f.position.x or f.position[1], f.position.y or f.position[2]
    end
    local types, names = f.type and name_set(f.type), f.name and name_set(f.name)
    local only_types, only_names = not f.invert and types, not f.invert and names
    local datas = F.datas
    for _, entity in ipairs(surface.entities) do
      local e = datas[entity] or entity
      -- (The name filters first: they are the cheapest and leave out most.)
      local ok = (not only_types or only_types[e.type]) and (not only_names or only_names[e.name])
      -- (In the game a character in a vehicle or a hub isn't on the surface; a test that needs it so says F.seated_off_surface.)
      if F.seated_off_surface and e.type == "character" and (e.vehicle or e.hub) then
        ok = false
      end
      if ok and ax1 then
        local x1, y1, x2, y2 = bounds(entity)
        ok = x1 < ax2 and x2 > ax1 and y1 < ay2 and y2 > ay1
      end
      if ok and px and not f.radius then
        local x1, y1, x2, y2 = bounds(entity)
        ok = px >= x1 and px <= x2 and py >= y1 and py <= y2
      end
      if ok and px and f.radius then
        local p = e.position
        ok = (p.x - px) ^ 2 + (p.y - py) ^ 2 <= f.radius ^ 2
      end
      if ok then
        local match = true
        if f.type then
          match = match and types[e.type] or false
        end
        if f.name then
          match = match and names[e.name] or false
        end
        if f.ghost_name then
          match = match and e.type == "entity-ghost" and list_has(f.ghost_name, e.ghost_name)
        end
        if f.to_be_deconstructed ~= nil then
          match = match and (e.to_be_deconstructed ~= nil and e.to_be_deconstructed()) == f.to_be_deconstructed
        end
        if f.force then
          -- A force, its name, or a list of either (a FilterForceID or an array of them).
          local list = (type(f.force) == "string" or rawget(f.force, "name")) and { f.force } or f.force
          local hit = false
          for _, want in ipairs(list) do
            hit = hit or e.force.name == (type(want) == "string" and want or want.name)
          end
          match = match and hit
        end
        if f.invert then
          match = not match
        end
        ok = match
      end
      if ok then
        out[#out + 1] = entity
        if f.limit and not f.collision_mask and #out >= f.limit then
          break
        end
      end
    end
    return out
  end
  -- LuaSurface.find_units: units in an area of a force, or of the forces in `condition` to it (only "enemy",
  -- here any other force but neutral). F.finds.find_units counts the calls.
  surface.find_units = function(f)
    assert(f.area and f.force and f.condition, "find_units takes {area, force, condition}")
    assert(f.condition == "enemy" or f.condition == "same", "find_units: only the enemy and same conditions are faked")
    if F.finds then
      F.finds.find_units = (F.finds.find_units or 0) + 1
    end
    local want = type(f.force) == "string" and f.force or f.force.name
    local a1, a2 = f.area[1] or f.area.left_top, f.area[2] or f.area.right_bottom
    local out = {}
    for _, e in ipairs(surface.entities) do
      local p = e.position
      local name = e.force.name
      local match = e.type == "unit" and p.x >= (a1.x or a1[1]) and p.x <= (a2.x or a2[1])
        and p.y >= (a1.y or a1[2]) and p.y <= (a2.y or a2[2])
        and (f.condition == "same" and name == want or f.condition == "enemy" and name ~= want and name ~= "neutral")
      if match then
        out[#out + 1] = e
      end
    end
    return out
  end
  surface.can_place_entity = function(p)
    assert(p.build_check_type ~= nil, "expected a build_check_type")
    local x, y = p.position.x or p.position[1], p.position.y or p.position[2]
    -- 2.1.28, measured, a ghost as a forced blueprint puts it: not on water, a building or another ghost; trees, rocks
    -- and what is marked for deconstruction don't stop it.
    if p.build_check_type == defines.build_check_type.blueprint_ghost then
      assert(p.forced, "the fake knows the forced ghost check alone")
      local inner = p.name == "entity-ghost" and p.inner_name or p.name
      -- Asked for as a ghost, these are refused everywhere; by their own name they answer as any other.
      local never = { ["transport-belt"] = true, ["underground-belt"] = true, splitter = true, ["lane-splitter"] = true,
        loader = true, ["loader-1x1"] = true, ["linked-belt"] = true, ["offshore-pump"] = true, ["mining-drill"] = true }
      if p.name == "entity-ghost" and never[entity_protos[inner].type] then
        return false
      end
      if surface.get_tile(math.floor(x), math.floor(y)).name == "water" then
        return false
      end
      local a = entity_protos[inner]
      for _, e in ipairs(surface.entities) do
        local b = entity_protos[e.type == "entity-ghost" and e.ghost_name or e.name]
        if e.type ~= "tree" and e.type ~= "simple-entity" and e.type ~= "character" and e.type ~= "item-entity"
            and e.type ~= "resource" and e.type ~= "tile-ghost" and not F.decon_marks[e]
            and math.abs(e.position.x - x) < ((a.tile_width or 1) + (b.tile_width or 1)) / 2
            and math.abs(e.position.y - y) < ((a.tile_height or 1) + (b.tile_height or 1)) / 2 then
          return false
        end
      end
      return true
    end
    -- 2.1.28, measured: what is marked for deconstruction stops the manual check, not the ghost one.
    if p.build_check_type == defines.build_check_type.manual_ghost then
      for _, e in ipairs(surface.entities) do
        if F.decon_marks[e] and e.position.x == x and e.position.y == y then
          return true
        end
      end
    end
    -- Rails are on a layer of their own: only other rails collide with them.
    local rail = entity_protos[p.name].type == "straight-rail"
    -- Space Age: the surface's properties must meet the prototype's surface conditions, and the
    -- tiles mustn't collide with it (empty space). The script check looks at neither (2.1.23).
    local manual = p.build_check_type ~= defines.build_check_type.script
    for _, cond in ipairs(manual and entity_protos[p.name].surface_conditions or {}) do
      local v = surface.props[cond.property] or 0
      if v < cond.min or v > cond.max then
        return false
      end
    end
    local mask = entity_protos[p.name].collision_mask
    if manual and mask then
      local w, h = entity_protos[p.name].tile_width, entity_protos[p.name].tile_height
      if surface.count_tiles_filtered({ area = { { x - w / 2 + 0.1, y - h / 2 + 0.1 }, { x + w / 2 - 0.1, y + h / 2 - 0.1 } },
          collision_mask = mask.layers, limit = 1 }) > 0 then
        return false
      end
    end
    -- 2.1.24, measured: a drill with a fluid input (a box that isn't an output) whose mining area holds a resource it mines
    -- that needs fluid is refused by the manual check until the force can mine with fluid, even with other ore beside it.
    local proto = entity_protos[p.name]
    if manual and proto.type == "mining-drill" and proto.mining_drill_radius then
      local wet = false
      for _, b in ipairs(proto.fluidbox_prototypes or {}) do
        wet = wet or b.production_type ~= "output"
      end
      local force = type(p.force) == "string" and forces[p.force] or p.force
      if wet and force and not force.mining_with_fluid then
        local r = proto.mining_drill_radius
        for _, e in ipairs(surface.entities) do
          local rp = entity_protos[e.name]
          if e.type == "resource" and rp and rp.mineable_properties.required_fluid
              and (proto.resource_categories or {})[rp.resource_category]
              and math.abs(e.position.x - x) <= r and math.abs(e.position.y - y) <= r then
            return false
          end
        end
      end
    end
    -- 2.1 answers true where the entity could fast-replace what stands there.
    if surface.can_fast_replace({ name = p.name, position = p.position, direction = p.direction, force = p.force }) then
      return true
    end
    -- A carriage on another one: along its rail, by both their lengths.
    local CARRIAGE = { locomotive = true, ["cargo-wagon"] = true, ["fluid-wagon"] = true, ["artillery-wagon"] = true }
    if manual and CARRIAGE[proto.type] then
      local along = (p.direction or 0) % 8 == 4 and "x" or "y"
      for _, e in ipairs(surface.entities) do
        if CARRIAGE[e.type] then
          local dx, dy = math.abs(e.position.x - x), math.abs(e.position.y - y)
          if (along == "x" and dx or dy) < 5.8 and (along == "x" and dy or dx) < 1.8 then
            return false
          end
        end
      end
    end
    -- Where a harness gives both prototypes a mask: buildings whose footprints overlap on a common layer, as in the game.
    -- (Without masks only what stands at the new one's middle counts, below.)
    if manual and mask then
      local w, h = proto.tile_width / 2 - 0.1, proto.tile_height / 2 - 0.1
      for _, e in ipairs(surface.entities) do
        local theirs = e.type ~= "character" and entity_protos[e.name] and entity_protos[e.name].collision_mask
        local x1, y1, x2, y2 = bounds(e)
        if theirs and x + w > x1 and x - w < x2 and y + h > y1 and y - h < y2 then
          for layer in pairs(mask.layers) do
            if theirs.layers[layer] then
              return false
            end
          end
        end
      end
    end
    for _, e in ipairs(surface.entities) do
      -- (Things on the ground don't stop a player's build; whether the manual check says so too isn't measured.)
      if e.type ~= "resource" and e.type ~= "character" and e.type ~= "entity-ghost" and (e.type == "straight-rail") == rail
          and not (manual and e.type == "item-entity") then
        local x1, y1, x2, y2 = bounds(e)
        if x > x1 and x < x2 and y > y1 and y < y2 then
          return false
        end
      end
    end
    return true
  end
  surface.spill_item_stack = function(p)
    assert(p.position and p.stack, "spill_item_stack takes {position, stack}")
    -- (What was spilled as it was then: the stack given may be a slot that is emptied afterwards.)
    local d, q = stack_data(p.stack), p.stack.quality
    q = type(q) == "table" and q.name or q
    F.spilled[#F.spilled + 1] = { name = p.stack.name, count = p.stack.count, quality = q ~= "normal" and q or nil,
      spoil_percent = d.spoil, health = d.health, force = p.force, position = p.position }
    return {}
  end
  -- Fast-replace: the entities of the same fast-replaceable group standing under the new one's
  -- footprint (a splitter over the two belts it covers), of another kind or quality.
  local function replaceable(p)
    local proto = entity_protos[p.name]
    local group = proto.fast_replaceable_group
    local x, y = p.position.x or p.position[1], p.position.y or p.position[2]
    local w, h = proto.tile_width, proto.tile_height
    if p.direction == 4 or p.direction == 12 then
      w, h = h, w
    end
    local out = {}
    for _, e in ipairs(surface.entities) do
      if group and e.prototype.fast_replaceable_group == group and math.abs(e.position.x - x) < w / 2
          and math.abs(e.position.y - y) < h / 2 and (e.name ~= p.name or e.quality.name ~= (p.quality or "normal")) then
        out[#out + 1] = e
      end
    end
    return out[1] and out or nil
  end
  -- Rolling stock (B7): 2.1.24's can_fast_replace answers false for it, and create_entity's fast_replace
  -- replaces only one standing exactly there (measured; one a little off builds nothing).
  local STOCK = { locomotive = true, ["cargo-wagon"] = true, ["fluid-wagon"] = true, ["artillery-wagon"] = true }
  local function stock_at(p)
    local proto = entity_protos[p.name]
    local x, y = p.position.x or p.position[1], p.position.y or p.position[2]
    for _, e in ipairs(surface.entities) do
      if STOCK[e.type] and e.prototype.fast_replaceable_group == proto.fast_replaceable_group and e.position.x == x
          and e.position.y == y and (e.name ~= p.name or e.quality.name ~= (p.quality or "normal")) then
        return { e }
      end
    end
    return nil
  end
  surface.can_fast_replace = function(p)
    assert(p.build_check_type == nil, "can_fast_replace takes no build_check_type")
    if STOCK[entity_protos[p.name].type] then
      return false
    end
    -- One not square turned across the one standing there: only with room for it (measured in 2.1.28, a steam engine;
    -- create_entity looks at nothing and builds over what stands there).
    local proto = entity_protos[p.name]
    local x, y = p.position.x or p.position[1], p.position.y or p.position[2]
    local w, h = proto.tile_width, proto.tile_height
    local across = (p.direction or 0) % 8 == 4
    if across then
      w, h = h, w
    end
    for _, old in ipairs(w ~= h and surface.entities or {}) do
      if old.valid and old.position.x == x and old.position.y == y and ((old.direction or 0) % 8 == 4) ~= across
          and old.prototype.fast_replaceable_group == proto.fast_replaceable_group then
        for _, e in ipairs(surface.entities) do
          local ew, eh = e.prototype.tile_width or 1, e.prototype.tile_height or 1
          if (e.direction or 0) % 8 == 4 then
            ew, eh = eh, ew
          end
          if e ~= old and e.valid and e.type ~= "character" and e.type ~= "item-entity" and e.type ~= "entity-ghost"
              and math.abs(e.position.x - x) < (w + ew) / 2 and math.abs(e.position.y - y) < (h + eh) / 2 then
            return false
          end
        end
        return true
      end
    end
    -- It is told no quality or underground kind, and asks as for a normal entrance: an exit facing the same way is
    -- "no" (measured in 2.1.28; create_entity replaces it).
    for _, e in ipairs(replaceable(p) or {}) do
      if not (e.type == "underground-belt" and entity_protos[p.name].type == e.type and e.belt_to_ground_type == "output"
          and e.direction == (p.direction or 0)) then
        return true
      end
    end
    return false
  end
  -- What a fast-replace does with an old one: settings and what fits go into the new one. The building itself and the
  -- rest go to the character, then on the ground; to nobody without one (`spill = false`).
  local function hand_over(old, made, p)
    if old.type == made.type then
      pcall(made.copy_settings, old)
      F.move_wires(old, made)
      local proxy = old.item_request_proxy
      if proxy then
        F.datas[proxy].proxy_target, F.proxies[made], F.proxies[old] = made, proxy, nil
      end
      -- (Measured in 2.1.24: its train stays, but in manual mode, and so do colour and filters. In 2.1.28: one that is
      -- alone in its train comes out with no group, records or interrupts.)
      if STOCK[old.type] then
        local was = old.train
        if #was.carriages > 1 then
          local all, s, list = {}, F.train_schedules[was], F.train_interrupts[was].list
          for i, carriage in ipairs(was.carriages) do
            all[i] = carriage == old and made or carriage
          end
          local train = F.couple(table.unpack(all))
          local new = F.train_schedules[train]
          new.records, new.current, F.train_interrupts[train].list = s.records, s.current, list
          train.group = s.group
        end
        made.train.manual_mode, F.datas[made].color = true, F.datas[old].color
        F.datas[made].grid = F.datas[old].grid
        if old.type == "cargo-wagon" then
          made.get_inventory(1).set_filter(1, old.get_inventory(1).get_filter(1))
        end
      end
    end
    local left = {}
    for _, product in pairs(old.prototype.mineable_properties.products or {}) do
      left[#left + 1] = { name = product.name, count = product.amount, quality = old.quality.name,
        health = old.get_health_ratio() < 1 and old.get_health_ratio() or nil }
    end
    for role, inv in pairs(F.inventories[old] or {}) do
      local to = F.inventories[made][role]
      for i = 1, #inv do
        local st = inv[i]
        if st.valid_for_read then
          local n = to and to.insert(st) or 0
          if n < st.count then
            local d = stack_data(st)
            left[#left + 1] = { name = st.name, count = st.count - n, quality = st.quality.name, spoil_percent = d.spoil,
              health = d.health, ammo = d.ammo }
          end
        end
      end
    end
    for _, it in ipairs(F.belt_items_of(old)) do
      left[#left + 1] = { name = it.name, count = it.count }
    end
    for _, stack in ipairs(p.character and left or {}) do
      stack.count = stack.count - p.character.insert(stack)
      if stack.count > 0 then
        surface.spill_item_stack({ position = p.character.position, stack = stack })
      end
    end
    old.destroy()
  end
  surface.create_entity = function(p)
    local e
    -- (F.wont_build(p): "nil" or "error" where the game would refuse this one.)
    local wont = F.wont_build and F.wont_build(p)
    if wont then
      assert(wont == "nil", "create_entity: refused by the test")
      return nil
    end
    if p.fast_replace then
      -- Without a player or character: spill = false deletes what the old entity held. With `character`
      -- (M2), its products and the items on it go to that character, as 2.1.24's (measured).
      assert(p.spill == false or (p.character and p.spill == nil),
        "fast_replace without a player: pass spill = false, or the character to give the items to")
      local olds
      if STOCK[entity_protos[p.name].type] then
        olds = stock_at(p)
        if not olds then
          return nil
        end
      else
        olds = replaceable(p)
      end
      assert(olds, "create_entity: nothing to fast-replace")
      e = make_entity(surface, p)
      for _, old in ipairs(olds) do
        -- F.both_ends: an underground's other end replaced along with it. A script's build never does (measured in
        -- 2.1.28); kept for building.lua's guard should a version start to.
        local far = F.both_ends and old.type == "underground-belt" and e.type == old.type and old.underground_belt_neighbour
        hand_over(old, e, p)
        if far then
          local other = make_entity(surface, { name = p.name, quality = p.quality, force = p.force, position = far.position,
            direction = far.direction, type = far.belt_to_ground_type })
          hand_over(far, other, p)
        end
      end
    elseif p.name ~= "entity-ghost" and replaceable(p) then
      -- Without fast_replace the game won't build over an entity it would replace: nil.
      return nil
    end
    if p.name ~= "entity-ghost" and not p.preserve_ghosts_and_corpses then
      -- (2.1's docs: "colliding ghosts and corpses" go with the creation "of some entity types"; here a carriage's do
      -- with every one's, since which types it means isn't said.)
      local b, x, y = entity_protos[p.name].collision_box, p.position.x or p.position[1], p.position.y or p.position[2]
      for _, g in ipairs(surface.find_entities_filtered({ type = "entity-ghost",
          area = { { x + b.left_top.x, y + b.left_top.y }, { x + b.right_bottom.x, y + b.right_bottom.y } } })) do
        if STOCK[g.ghost_type] then
          g.destroy()
        end
      end
    end
    e = e or make_entity(surface, p)
    if p.item then -- (what the stack it is made of holds: measured in 2.1.28)
      local d = stack_data(p.item)
      e.health = e.max_health * (d.health or 1)
      if d.grid then
        e.grid = d.grid
      end
      if d.own and e.type == "spider-vehicle" then
        e.entity_label, e.color = d.own.entity_label or e.entity_label, d.own.entity_color or e.color
        for _, sec in ipairs((d.own.entity_logistic_sections or {}).sections or {}) do
          e.get_logistic_sections().add_section(sec.group).filters = sec.filters
        end
      end
    end
    if F.new_grid and (e.type == "car" or e.type == "spider-vehicle" or STOCK[e.type]) and not e.grid then
      e.grid = F.new_grid()
    end
    -- (F.crushes: what lies on the ground under a new building is gone. Whether the game does that isn't measured.)
    for _, other in ipairs(F.crushes and e.type ~= "entity-ghost" and e.type ~= "item-entity"
        and surface.find_entities_filtered({ type = "item-entity", area = e.bounding_box }) or {}) do
      other.destroy()
    end
    F.take_up(surface, e)
    if e.type == "underground-belt" then
      F.pair_as_built(surface, e)
    end
    if p.raise_built then
      raise("script_raised_built", { entity = e })
      if F.other_mod then -- (F.other_mod(e): what another mod does as it hears of it)
        F.other_mod(e)
      end
    end
    return e
  end
  -- Marks what the area holds (not characters, resources or ghosts), raising the game's events.
  local function in_area(area)
    local a1, a2 = area[1], area[2]
    local out = {}
    for _, e in ipairs(surface.entities) do
      local p = e.position
      if p.x >= a1[1] and p.x <= a2[1] and p.y >= a1[2] and p.y <= a2[2]
          and e.type ~= "character" and e.type ~= "resource" and e.type ~= "entity-ghost" and e.type ~= "tile-ghost" then
        out[#out + 1] = e
      end
    end
    return out
  end
  local function mark(p, on)
    assert(p.area and p.force and p.surface == nil, "deconstruct_area takes {area, force}")
    assert(p.super_forced == nil or type(p.super_forced) == "boolean", "super_forced is a boolean")
    F.last_super_forced = p.super_forced == true
    -- Placed tiles too, only where the area holds no entity (measured by script in the real game).
    if on and p.super_forced and #in_area(p.area) == 0 then
      for ty = math.floor(p.area[1][2]), math.ceil(p.area[2][2]) - 1 do
        for tx = math.floor(p.area[1][1]), math.ceil(p.area[2][1]) - 1 do
          surface.get_tile(tx, ty).order_deconstruction(p.force)
        end
      end
    end
    if on then
      -- Ghosts aren't marked: Factorio deletes them at once, with no event (2.1.23).
      local a1, a2 = p.area[1], p.area[2]
      local ghosts = {}
      for _, e in ipairs(surface.entities) do
        local q = e.position
        if (e.type == "entity-ghost" or e.type == "tile-ghost") and q.x >= a1[1] and q.x <= a2[1] and q.y >= a1[2] and q.y <= a2[2] then
          ghosts[#ghosts + 1] = e
        end
      end
      for _, e in ipairs(ghosts) do
        e.destroy()
      end
    end
    for _, e in ipairs(in_area(p.area)) do
      if (F.decon_marks[e] == true) ~= on then
        F.decon_marks[e] = on or nil
        raise(on and "on_marked_for_deconstruction" or "on_cancelled_deconstruction", { entity = e })
      end
    end
  end
  surface.deconstruct_area = function(p) mark(p, true) end
  -- Pollution by chunk "cx,cy" (F.pollution), at any position in it.
  surface.get_pollution = function(p)
    local x, y = p.x or p[1], p.y or p[2]
    return (F.pollution or {})[math.floor(x / 32) .. "," .. math.floor(y / 32)] or 0
  end
  -- 2.1: Vulcanus' demolisher territories; F.territories = {{{x=, y=}, ...}, ...} chunk lists;
  -- F.cleared_territories[i] = true: territory i's demolisher is dead (no segmented units).
  surface.get_territories = function()
    local out = {}
    for i, chunks in ipairs(F.territories or {}) do
      local units = (F.cleared_territories or {})[i] and {} or { {} }
      out[i] = strict("LuaTerritory", {
        get_chunks = function() return chunks end,
        get_segmented_units = function() return units end,
      })
    end
    return out
  end
  surface.cancel_deconstruct_area = function(p) mark(p, false) end
  local function planner(p)
    assert(p.surface == surface and p.force and p.area, "planner methods take {surface, force, area}")
    local copy = { area = p.area, force = p.force, super_forced = p.super_forced }
    return copy
  end
  F.planner_methods.build_blueprint = { item = "blueprint", fn = function(p)
    assert(p.surface and p.force and p.position and p.build_mode ~= nil, "build_blueprint takes {surface, force, position, build_mode}")
    F.last_build_mode = p.build_mode
    local made = {}
    for _, b in ipairs(F.blueprint) do
      made[#made + 1] = p.surface.create_entity({
        name = "entity-ghost", inner_name = b.name, force = p.force, raise_built = p.raise_built,
        position = { x = p.position[1] + b.x, y = p.position[2] + b.y },
      })
    end
    return made
  end }
  F.planner_methods.is_blueprint_setup = { item = "blueprint", fn = function() return #F.blueprint > 0 end }
  -- On the surface it is given; tile_selection_mode "only" (3) leaves entities alone. F.decon_modes: the modes used, each
  -- once in a row.
  local function planner_marks(on)
    return function(p, slot)
      assert(p.surface and p.surface.valid and p.force and p.area, "planner methods take {surface, force, area}")
      local mode = (slot.settings or {}).tile_selection_mode or 0
      F.decon_modes = F.decon_modes or {}
      if F.decon_modes[#F.decon_modes] ~= mode then
        F.decon_modes[#F.decon_modes + 1] = mode
      end
      if mode ~= 3 then
        p.surface[on and "deconstruct_area" or "cancel_deconstruct_area"]({ area = p.area, force = p.force })
      end
    end
  end
  F.planner_methods.deconstruct_area = { item = "deconstruction-planner", fn = planner_marks(true) }
  F.planner_methods.cancel_deconstruct_area = { item = "deconstruction-planner", fn = planner_marks(false) }
  local function upgrade(p, on)
    -- The planner's own mappings when it has any (set_mapper), else the test's F.upgrades.
    local map = F.upgrades
    local h = p.item and stack_handles[p.item]
    local slot = h and h[1][h[2]]
    if slot and slot.mappers and #slot.mappers > 0 then
      map = {}
      for _, m in ipairs(slot.mappers) do
        if m.from and m.from.name and m.to and m.to.name then
          map[m.from.name] = m.to.quality and m.to.quality ~= "normal" and { m.to.name, m.to.quality } or m.to.name
        end
      end
    end
    -- A ghost the area touches is another one at once (2.x: the old one goes, a new one comes), not a mark.
    local a1, a2 = p.area[1], p.area[2]
    local ghosts = {}
    for _, e in ipairs(on and surface.entities or {}) do
      if e.type == "entity-ghost" and map[e.ghost_name] and type(map[e.ghost_name]) == "string" then
        local proto, q = entity_protos[e.ghost_name], e.position
        if q.x - proto.tile_width / 2 < a2[1] and q.x + proto.tile_width / 2 > a1[1]
            and q.y - proto.tile_height / 2 < a2[2] and q.y + proto.tile_height / 2 > a1[2] then
          ghosts[#ghosts + 1] = e
        end
      end
    end
    for _, e in ipairs(ghosts) do
      local spec = { name = "entity-ghost", inner_name = map[e.ghost_name], position = { x = e.position.x, y = e.position.y },
        direction = e.direction, force = e.force }
      e.destroy()
      surface.create_entity(spec)
    end
    for _, e in ipairs(in_area(planner(p).area)) do
      local to = map[e.name]
      local quality = type(to) == "table" and to[2] or nil
      local target = to and entity_protos[type(to) == "table" and to[1] or to]
      if target and (F.upgrade_marks[e] ~= nil) ~= on then
        F.upgrade_marks[e] = on and target or nil
        F.upgrade_qualities[e] = on and quality or nil
        raise(on and "on_marked_for_upgrade" or "on_cancelled_upgrade", { entity = e, target = target })
      end
    end
  end
  -- Upgrade planners have no area methods of their own in 2.1: the surface takes the planner as
  -- `item`.
  local function upgrade_spec(p)
    assert(p.area and p.force and p.surface == nil, "upgrade_area takes {area, force, item}")
    assert(p.item and p.item.valid_for_read and p.item.is_upgrade_item, "upgrade_area: item must be an upgrade planner stack")
    return { surface = surface, area = p.area, force = p.force, item = p.item }
  end
  surface.upgrade_area = function(p) upgrade(upgrade_spec(p), true) end
  surface.cancel_upgrade_area = function(p) upgrade(upgrade_spec(p), false) end
  surface.clear = function(opts)
    local ignore_chars = opts == nil or opts.ignore_characters ~= false
    local keep = {}
    for _, ent in ipairs(surface.entities) do
      if ignore_chars and ent.valid and ent.type == "character" then
        keep[#keep + 1] = ent
      else
        local ed = F.datas[ent]
        if ed then
          ed.valid = false
        end
      end
    end
    surface.entities = keep
    surface.tiles = {}
    surface.hidden_tiles = {}
    surface.segmented = {}
    raise("on_surface_cleared", { surface_index = surface.index })
  end
  surfaces[index] = surface
  surfaces[name] = surface
  F.game_surfaces[index] = surface
  -- A planet's surface has `planet`, a platform's `platform`; reading the other gives nil.
  return setmetatable(surface, {
    __index = function(_, k)
      if k == "platform" or k == "planet" then
        return nil
      elseif k == "pollutant_type" then
        return not surface.platform and strict("LuaAirbornePollutantPrototype", { name = "pollution" }) or nil
      end
      error("LuaSurface doesn't contain key " .. tostring(k), 2)
    end,
  })
end

local nauvis = make_surface(1, "nauvis")
F.make_surface = make_surface
F.surface = nauvis
F.surface_list = {}
local planets = {}
planets.nauvis = strict("LuaPlanet", {
  name = "nauvis", prototype = space_locations.nauvis, surface = nauvis,
  create_surface = function() return nauvis end,
})
rawset(nauvis, "planet", planets.nauvis)
-- Vulcanus's surface doesn't exist until something asks for it.
local vulcanus_surface
planets.vulcanus = setmetatable({ name = "vulcanus", prototype = space_locations.vulcanus }, {
  __index = function(_, k)
    if k == "surface" then
      return vulcanus_surface
    elseif k == "create_surface" then
      return function()
        if not vulcanus_surface then
          vulcanus_surface = make_surface(#F.surface_list + 2, "vulcanus")
          rawset(vulcanus_surface, "planet", planets.vulcanus)
          F.surface_list[#F.surface_list + 1] = vulcanus_surface
        end
        return vulcanus_surface
      end
    end
    error("LuaPlanet doesn't contain key " .. tostring(k), 2)
  end,
})

---------------------------------------------------------------------------------------------
-- space platforms

F.platform_data = setmetatable({}, { __mode = "k" })
F.force_said = {} -- LuaForce.print of the player force, as it was given (F.prints has it as text)

-- LuaSpacePlatform. The harness moves it with F.platform_travel and F.platform_arrive.
function F.create_space_platform(p)
  assert(type(p) == "table" and p.planet and p.starter_pack, "create_space_platform{planet, starter_pack}")
  assert(space_locations[p.planet], "create_space_platform: unknown planet " .. tostring(p.planet))
  local pack = type(p.starter_pack) == "table" and p.starter_pack.name or p.starter_pack
  assert(item_protos[pack], "create_space_platform: unknown starter pack " .. tostring(pack))
  local index = #forces.player.platforms + 1
  local data = {
    valid = true, index = index, name = p.name or ("Platform " .. index), force = forces.player,
    state = defines.space_platform_state.waiting_for_starter_pack, paused = true,
    space_location = space_locations[p.planet], speed = 0, scheduled_for_deletion = 0, weight = 1250000, hidden = false,
    damaged_tiles = {}, ejected_items = {}, -- the harness fills them
  }
  -- As the game lists it: the position as {x =, y =}, the movement as a plain pair.
  data.eject_item = function(item, position, movement)
    data.ejected_items[#data.ejected_items + 1] = {
      item = { name = item.name, quality = "normal" }, position = { x = position[1], y = position[2] },
      movement = { movement[1], movement[2] }, platform_speed_at_creation = 0,
      creation_tick = game.tick, expiration_tick = game.tick + 1500,
    }
  end
  data.destroy = function(ticks)
    assert(ticks == nil or type(ticks) == "number" and ticks >= 0, "destroy(ticks?)")
    data.destroyed_with = ticks
    data.scheduled_for_deletion = ticks or 1
  end
  data.cancel_deletion = function()
    data.scheduled_for_deletion = 0
  end
  local holder = { list = {} }
  local methods = interrupt_methods(holder, function()
    local out = {}
    for _, other in ipairs(forces.player.platforms) do
      out[#out + 1] = F.platform_interrupts[other]
    end
    return out
  end)
  -- Asteroid chunks floating over the platform ({name, position, movement}); the harness adds them.
  data.chunks = {}
  data.find_asteroid_chunks_filtered = function(f)
    assert(type(f) == "table" and f.area, "find_asteroid_chunks_filtered{area, limit?}")
    local a1, a2 = f.area[1], f.area[2]
    local out = {}
    for _, ch in ipairs(data.chunks) do
      if ch.position.x >= a1[1] and ch.position.x <= a2[1] and ch.position.y >= a1[2] and ch.position.y <= a2[2] then
        out[#out + 1] = ch
      end
    end
    return out
  end
  local optional = { space_location = true, space_connection = true, distance = true, hub = true, surface = true, schedule = true }
  local writable = { paused = true, schedule = true, name = true, speed = true }
  local platform = setmetatable({}, {
    __index = function(_, k)
      local v = data[k]
      if v == nil and not optional[k] then
        error("LuaSpacePlatform doesn't contain key " .. tostring(k), 2)
      end
      return v
    end,
    __newindex = function(_, k, v)
      assert(writable[k], "LuaSpacePlatform: can't write " .. tostring(k))
      if k == "schedule" and v ~= nil then
        assert(type(v.records) == "table" and v.current, "schedule = {current, records}")
        local records = {}
        for i, rec in ipairs(v.records) do
          assert(type(rec.station) == "string" and space_locations[rec.station], "schedule record station " .. tostring(rec.station))
          records[i] = { station = rec.station, wait_conditions = {}, allows_unloading = true, temporary = false, created_by_interrupt = false }
        end
        v = { current = v.current, records = records }
      end
      data[k] = v
      if k == "paused" or k == "schedule" then
        F.platform_state(data)
      end
    end,
  })
  data.apply_starter_pack = function()
    if data.hub then
      return nil
    end
    local surface = make_surface(#F.surface_list + 2, "platform-" .. index, "empty-space")
    for y = -8, 7 do
      for x = -8, 7 do
        surface.tiles[x .. "," .. y] = "space-platform-foundation"
      end
    end
    rawset(surface, "platform", platform)
    F.surface_list[#F.surface_list + 1] = surface
    data.surface = surface
    data.hub = surface.create_entity({ name = "space-platform-hub", position = { 0, 0 }, force = forces.player })
    F.platform_state(data)
    return data.hub
  end
  -- Read back every field is there (ScheduleRecord: "When reading this will always be present").
  local function platform_record(rec)
    assert(type(rec.station) == "string" and space_locations[rec.station], "a space location " .. tostring(rec.station))
    return { station = rec.station, wait_conditions = interrupt_copy(rec.wait_conditions or {}), temporary = rec.temporary or false,
      created_by_interrupt = rec.created_by_interrupt or false, allows_unloading = rec.allows_unloading ~= false }
  end
  local edits = record_calls(function()
    data.schedule = data.schedule or { current = 1, records = {}, ticks_in_station = 0 }
    return { data.schedule }
  end, platform_record, function()
    if #data.schedule.records == 0 then
      data.schedule = nil
    end
    F.platform_state(data)
  end)
  data.get_schedule = function()
    local schedule = strict("LuaSchedule", {
      group = "",
      go_to_station = function(i)
        assert(data.schedule and data.schedule.records[i], "go_to_station: no record " .. tostring(i))
        F.schedule_calls[#F.schedule_calls + 1] = "go_to_station"
        data.schedule = { current = i, records = data.schedule.records, ticks_in_station = 0 }
        data.paused = false -- "including changing the train/space platform to automatic mode"
        F.platform_state(data)
      end,
      get_records = function() return data.schedule and interrupt_copy(data.schedule.records) or {} end,
      set_records = function(records)
        for _, rec in ipairs(records) do
          assert(type(rec.station) == "string" and space_locations[rec.station], "set_records: a space location " .. tostring(rec.station))
          for _, w in ipairs(rec.wait_conditions or {}) do
            assert(type(w.type) == "string", "a wait condition needs a type")
          end
        end
        F.schedule_calls[#F.schedule_calls + 1] = "set_records"
        local list = {}
        for i, rec in ipairs(records) do
          list[i] = platform_record(rec)
        end
        data.schedule = #list > 0 and { current = 1, records = list, ticks_in_station = 0 } or nil
        F.platform_state(data)
      end,
      get_interrupts = methods.get_interrupts,
      change_interrupt = methods.change_interrupt,
      rename_interrupt = methods.rename_interrupt,
      set_interrupts = function(list)
        for _, int in ipairs(list) do
          assert(type(int.name) == "string" and type(int.conditions) == "table" and type(int.targets) == "table", "an interrupt")
        end
        F.schedule_calls[#F.schedule_calls + 1] = "set_interrupts"
        holder.list = interrupt_copy(list)
      end,
    })
    -- `current` is live: a schedule asked for before a change shows what is current after it.
    return setmetatable({}, { __index = function(_, k)
      if k == "current" then
        return data.schedule and data.schedule.current or 0
      elseif k == "ticks_in_station" then
        return data.schedule and data.schedule.ticks_in_station or 0
      end
      return edits[k] or schedule[k]
    end })
  end
  F.platform_data[platform] = data
  F.platform_interrupts[platform] = holder
  forces.player.platforms[index] = platform
  return platform
end

-- The state the game would give it: paused, no schedule, waiting where it is, or under way.
function F.platform_state(data)
  local st = defines.space_platform_state
  if not data.hub then
    data.state = st.waiting_for_starter_pack
  elseif data.paused then
    data.state = st.paused
  elseif not data.schedule then
    data.state = st.no_schedule
  elseif data.space_connection then
    data.state = st.on_the_path
  else
    data.state = st.waiting_at_station
  end
end

-- Sets a platform off along a connection, `distance` (0..1) of the way.
function F.platform_travel(platform, connection, distance, speed)
  local data = F.platform_data[platform]
  data.space_location, data.space_connection = nil, space_connections[connection]
  data.distance, data.speed = distance, speed
  F.platform_state(data)
end

-- An entity's fields as the harness sees them (writable whatever the API allows).
F.datas = setmetatable({}, { __mode = "k" })
-- What LuaEntity.flip refuses (2.1.24: a chest's flip returns false), by type.
F.unflippable = { container = true, ["logistic-container"] = true, ["train-stop"] = true, ["rail-signal"] = true,
  ["rail-chain-signal"] = true }
function F.entity_data(e)
  return F.datas[e]
end

-- A cargo pod at the end of its trip, as 2.1.23 ends one: its passenger lands where the pod was
-- sent (inside the hub when that was a platform's hub) and the pod goes.
function F.pod_arrive(pod)
  local data = F.datas[pod]
  local who = pod.get_passenger()
  local dest = data.cargo_pod_destination
  if who then
    local w = F.datas[who]
    w.cargo_pod = nil
    if dest.type == defines.cargo_destination.station then
      who.teleport(dest.station.position, dest.station.surface)
      w.hub = dest.station.type == "space-platform-hub" and dest.station or nil
    else
      who.teleport(dest.position or { 0, 0 }, dest.surface)
    end
  end
  pod.destroy()
end

function F.platform_arrive(platform, location)
  local data = F.platform_data[platform]
  data.space_location, data.space_connection, data.distance, data.speed = space_locations[location], nil, nil, 0
  F.platform_state(data)
end

---------------------------------------------------------------------------------------------
-- blueprints held in a stack (the bridge's clipboard): create_blueprint stores what the area holds,
-- relative to the area's centre

-- What stands on the tiles a ghost of `name` would take at `pos` (not itself, characters, ores or ghosts).
local function in_way_of(surface, name, pos)
  local out = {}
  local a = entity_protos[name]
  for _, e in ipairs(surface.entities) do
    local b, q = entity_protos[e.name], e.position
    if e.type ~= "character" and e.type ~= "resource" and e.type ~= "entity-ghost" and e.type ~= "tile-ghost"
        and not (e.name == name and q.x == pos.x and q.y == pos.y)
        and math.abs(q.x - pos.x) < ((a.tile_width or 1) + (b.tile_width or 1)) / 2
        and math.abs(q.y - pos.y) < ((a.tile_height or 1) + (b.tile_height or 1)) / 2 then
      out[#out + 1] = e
    end
  end
  return out
end

F.no_modules = {}
-- Something in a machine's trash slots, as the game puts it there: a script can't, there are none till then.
function F.throw_out(e, stack)
  local trash = e.get_inventory(defines.inventory.crafter_trash)
  F.resize[trash](#trash + 1)
  trash[#trash].set_stack(stack)
end
F.stack_blueprint = {
  create_blueprint = function(slot, p)
    assert(p.surface and p.force and p.area, "create_blueprint takes {surface, force, area}")
    local a1, a2 = p.area[1], p.area[2]
    -- 2.1.23 keeps the entities at their map positions; build_blueprint centres them.
    slot.bp = {}
    for _, e in ipairs(p.surface.entities) do
      local q = e.position
      if q.x >= a1[1] and q.x <= a2[1] and q.y >= a1[2] and q.y <= a2[2] and e.type ~= "character"
          and e.type ~= "resource" and e.type ~= "tile-ghost" and e.unit_number and e.force == p.force then
        -- Ghosts are copied as the entity they stand for (2.1.23).
        local bp_ent = { entity_number = #slot.bp + 1, name = e.type == "entity-ghost" and e.ghost_name or e.name, position = { x = q.x, y = q.y },
          direction = e.direction }
        if e.type == "assembling-machine" or e.type == "furnace" or (e.type == "entity-ghost" and (e.ghost_type == "assembling-machine" or e.ghost_type == "furnace")) then
          local okr, rec = pcall(e.get_recipe)
          if okr and rec then
            bp_ent.recipe = rec.name
          end
        end
        slot.bp[#slot.bp + 1] = bp_ent
      end
    end
    slot.tiles = nil
    if F.blueprint_extra then
      F.blueprint_extra(slot) -- (a test's wires, couplings and tiles)
    end
    return {}
  end,
  -- A copy, as the game's is: changing it doesn't change the blueprint.
  get_blueprint_entities = function(slot)
    local out = {}
    for n, b in ipairs(slot.bp) do
      local e = {}
      for k, v in pairs(b) do
        if k == "wires" then
          e[k] = {}
          for i, w in ipairs(v) do
            e[k][i] = { w[1], w[2], w[3], w[4] }
          end
        elseif k == "stock_connections" then
          e[k] = { stock = v.stock, front = v.front, back = v.back }
        else
          e[k] = type(v) == "table" and { x = v.x or v[1], y = v.y or v[2] } or v
        end
      end
      out[n] = e
    end
    return out
  end,
  is_blueprint_setup = function(slot) return #slot.bp > 0 end,
  -- Over a machine of its own kind a blueprint makes no ghost, it gives its recipe. What the new recipe doesn't take
  -- is deleted, a craft under way too, or with `by_player` goes to the player (measured in 2.1.28, every build mode).
  -- A silo's recipe is fixed: a blueprint without one leaves it.
  paste_recipe = function(e, b, by_player)
    local recipe, quality = e.get_recipe()
    if e.type == "rocket-silo" and not b.recipe then
      return
    end
    if (recipe and recipe.name) == b.recipe and (not recipe or quality.name == (b.recipe_quality or "normal")) then
      return
    end
    local input, modules = e.get_inventory(2), e.get_module_inventory()
    local hold, n = make_inventory(20), 0
    for _, inv in ipairs({ input, e.get_inventory(3) }) do
      for i = 1, #inv do
        n = n + 1
        hold[n].swap_stack(inv[i])
      end
    end
    -- A craft that is done and waits for room (progress 1) puts its products into the output, one under way gives back
    -- what it has taken, which goes the same way as the rest.
    local made = e.is_crafting() and e.crafting_progress >= 1 and recipe.products or {}
    if e.is_crafting() and e.crafting_progress < 1 then
      for _, it in ipairs(recipe.ingredients) do
        if it.type == "item" then
          n = n + 1
          hold[n].set_stack({ name = it.name, count = it.amount, quality = quality.name })
        end
      end
    end
    e.set_recipe(b.recipe, b.recipe and b.recipe_quality)
    for _, it in ipairs(made) do
      if it.type == "item" then
        e.get_inventory(3).insert({ name = it.name, count = it.amount, quality = quality.name })
      end
    end
    local uses = {}
    for _, it in ipairs(b.recipe and e.get_recipe().ingredients or {}) do
      uses[it.name] = true
    end
    if F.no_modules[b.recipe] then -- (test recipes that take no productivity module)
      for i = 1, #modules do
        n = n + 1
        hold[n].swap_stack(modules[i])
      end
    end
    for i = 1, n do
      if hold[i].valid_for_read then
        if uses[hold[i].name] then
          input.insert(hold[i])
        elseif by_player then
          by_player.character.insert(hold[i])
        end
      end
    end
  end,
  build_blueprint = function(slot, p)
    assert(p.surface and p.force and p.position and p.build_mode ~= nil, "build_blueprint takes {surface, force, position, build_mode}")
    local made = {}
    local force = type(p.force) == "string" and forces[p.force] or p.force -- (a ForceID: its name too)
    local x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
    for _, b in ipairs(slot.bp) do
      local bx, by = b.position.x or b.position[1], b.position.y or b.position[2]
      x1, y1, x2, y2 = math.min(x1, bx), math.min(y1, by), math.max(x2, bx), math.max(y2, by)
    end
    local cx, cy = math.floor((x1 + x2) / 2), math.floor((y1 + y2) / 2)
    F.last_build_mode = p.build_mode
    local px, py = p.position.x or p.position[1], p.position.y or p.position[2]
    if slot.snap and slot.absolute then -- in the grid's cell the position is in (a relative grid changes nothing)
      px, py, cx, cy = math.floor(px / slot.snap.x) * slot.snap.x, math.floor(py / slot.snap.y) * slot.snap.y, 0, 0
    end
    local turns = math.floor((p.direction or 0) / 4) -- (the places turn; the fake's ghosts keep their direction)
    for _, b in ipairs(slot.bp) do
      local dx, dy = (b.position.x or b.position[1]) - cx, (b.position.y or b.position[2]) - cy
      for _ = 1, turns do
        dx, dy = -dy, dx
      end
      local at = { x = px + dx, y = py + dy }
      local there
      for _, e in ipairs(p.surface.entities) do
        if (e.type == "assembling-machine" or e.type == "rocket-silo") and e.name == b.name and e.force == force and e.position.x == at.x and e.position.y == at.y then
          there = e
        end
      end
      local in_way = in_way_of(p.surface, b.name, at)
      if there then
        F.stack_blueprint.paste_recipe(there, b, p.by_player)
        if p.by_player or p.raise_built then
          raise("on_blueprint_settings_pasted", { entity = there })
        end
      -- normal: only where nothing is in the way; forced marks trees and rocks, super-forced buildings too.
      -- (A normal placement doesn't go onto water either.)
      elseif p.build_mode ~= defines.build_mode.normal
          or (#in_way == 0 and p.surface.get_tile(math.floor(at.x), math.floor(at.y)).name ~= "water") then
        for _, e in ipairs(in_way) do
          if p.build_mode == defines.build_mode.superforced or e.type == "tree" or e.type == "simple-entity" then
            e.order_deconstruction(p.force)
          end
        end
        made[#made + 1] = p.surface.create_entity({
          name = "entity-ghost", inner_name = b.name, force = p.force, raise_built = p.raise_built,
          position = at, direction = b.direction, recipe = b.recipe,
        })
        if #made == 1 then F.last_built = {} end
        F.last_built[#made] = b
      end
    end
    return made
  end,
}

-- Exchange strings in the fake's own format: "0FAKE|item|label|entity,entity=recipe,..." with "|64x64" for an absolute snap grid. Real strings
-- are base64 zlib JSON; the mod never looks inside them, so any format the fake can read back does.
local PLANNER_KEYS = { ["deconstruction-planner"] = "deconstruction_planner", ["upgrade-planner"] = "upgrade_planner" }
-- What a deconstruction planner keeps of a string's settings (anything else is dropped on import, as
-- 2.1.24 does).
local KNOWN_SETTINGS = { trees_and_rocks_only = true, entity_filters = true, entity_filter_mode = true, tile_filters = true,
  tile_filter_mode = true, tile_selection_mode = true }

function F.export(slot)
  if slot.settings and PLANNER_KEYS[slot.name] then
    return "0J" .. F_to_json({ [PLANNER_KEYS[slot.name]] = { item = slot.name, label = slot.label, settings = slot.settings, version = 1 } })
  end
  local names = {}
  for _, b in ipairs(slot.bp or {}) do
    names[#names + 1] = b.name .. (b.recipe and "=" .. b.recipe or "")
  end
  return "0FAKE|" .. slot.name .. "|" .. (slot.label or "") .. "|" .. table.concat(names, ",")
    .. (slot.snap and slot.absolute and "|" .. slot.snap.x .. "x" .. slot.snap.y or "")
end

function F.import(data)
  if tostring(data):sub(1, 2) == "0J" then
    local ok, t = pcall(F_from_json, tostring(data):sub(3))
    for item, key in pairs(PLANNER_KEYS) do
      local body = ok and type(t) == "table" and t[key]
      if type(body) == "table" then
        local settings = {}
        for k, v in pairs(type(body.settings) == "table" and body.settings or {}) do
          if KNOWN_SETTINGS[k] then
            settings[k] = v
          end
        end
        return { name = item, count = 1, label = body.label, settings = settings }
      end
    end
    return nil
  end
  local item, label, entities = string.match(tostring(data), "^0FAKE|([^|]*)|([^|]*)|(.*)$")
  if not item_protos[item or ""] then
    return nil
  end
  local slot = { name = item, count = 1, label = label ~= "" and label or nil }
  if item == "blueprint" then
    slot.bp = {}
    local rest, sx, sy = string.match(entities, "^(.*)|(%d+)x(%d+)$")
    if rest then
      entities, slot.snap, slot.absolute = rest, { x = tonumber(sx), y = tonumber(sy) }, true
    end
    for name in string.gmatch(entities, "[^,]+") do
      local entity, recipe = string.match(name, "^([^=]+)=?(.*)$")
      slot.bp[#slot.bp + 1] = { entity_number = #slot.bp + 1, name = entity, position = { x = #slot.bp, y = 0 }, direction = 0,
        recipe = recipe ~= "" and recipe or nil }
    end
  elseif item == "blueprint-book" then
    slot.pages = F.make_inventory(3)
    slot.pages[1].set_stack({ name = "blueprint", count = 1 })
    slot.pages[2].set_stack({ name = "blueprint", count = 1 })
  end
  return slot
end

-- A blueprint library record (LuaRecord) holding an exchange string.
function F.make_record(type_name, label, data)
  return strict("LuaRecord", {
    type = type_name, label = label, export_record = function() return data end,
    preview_icons = { { signal = { type = "item", name = "transport-belt" }, index = 1 } },
  })
end

-- LuaFlowStatistics: counts by name the harness sets in F.flow[kind] = {name = {in, out}}.
F.flowed = {}
F.flow = { item = { ["iron-plate"] = { 120, 30 }, ["iron-gear-wheel"] = { 10, 4 } }, fluid = {}, kill = { ["small-biter"] = { 3, 0 } } }
local function flow_statistics(kind)
  local counts = F.flow[kind]
  local input, output = {}, {}
  for name, c in pairs(counts) do
    input[name], output[name] = c[1], c[2]
  end
  -- Only electric network statistics store anything (accumulators): {name = {in, out, stored}}.
  -- Optional per-quality counts in F.flow_quality[kind][quality][name] = {in, out, stored?}.
  local storage = {}
  for name, c in pairs(counts) do
    if kind == "electric" and c[3] then
      storage[name] = c[3]
    end
  end
  local function q_counts()
    local fq = F.flow_quality and F.flow_quality[kind]
    local qi, qo, qs = { normal = input }, { normal = output }, { normal = storage }
    if fq then
      for qual, tbl in pairs(fq) do
        qi[qual], qo[qual], qs[qual] = {}, {}, {}
        for name, c in pairs(tbl) do
          if c[1] and c[1] > 0 then qi[qual][name] = c[1] end
          if c[2] and c[2] > 0 then qo[qual][name] = c[2] end
          if kind == "electric" and c[3] and c[3] > 0 then qs[qual][name] = c[3] end
        end
      end
    end
    return qi, qo, qs
  end
  local function split_id(id)
    if type(id) == "table" then
      return id.name, id.quality or "normal"
    end
    return id, "normal"
  end
  local function lookup_entry(id)
    local name, qual = split_id(id)
    if qual ~= "normal" then
      local fq = F.flow_quality and F.flow_quality[kind] and F.flow_quality[kind][qual]
      return fq and fq[name] or nil, name, qual
    end
    return counts[name], name, "normal"
  end
  local qi, qo, qs = q_counts()
  return strict("LuaFlowStatistics", {
    input_counts = input, output_counts = output, storage_counts = storage,
    input_quality_counts = qi, output_quality_counts = qo, storage_quality_counts = qs,
    get_input_count = function(id)
      local c = lookup_entry(id)
      return c and c[1] or 0
    end,
    get_output_count = function(id)
      local c = lookup_entry(id)
      return c and c[2] or 0
    end,
    get_storage_count = function(id)
      local c = lookup_entry(id)
      return (kind == "electric" and c and c[3]) or 0
    end,
    -- What the mod adds (crafting.lua: the bridge character's hand-crafts), kept in F.flowed.
    on_flow = function(name, count)
      assert(type(name) == "string" and type(count) == "number", "on_flow(item, count)")
      F.flowed[#F.flowed + 1] = { kind, name, count }
    end,
    get_flow_count = function(p)
      assert(p.name and (p.category == "input" or p.category == "output" or p.category == "storage") and p.precision_index,
        "get_flow_count takes {name, category, precision_index}")
      assert(p.sample_index == nil or (p.sample_index >= 1 and p.sample_index <= 300), "sample_index is 1..300")
      local c = lookup_entry(p.name)
      if p.category == "storage" then
        return (kind == "electric" and c and c[3] or 0) / 2
      end
      return c and (p.category == "input" and c[1] or c[2]) / 10 or 0
    end,
  })
end
F.flow.electric = { ["assembling-machine-1"] = { 600, 0 }, ["steam-engine"] = { 0, 900 }, accumulator = { 0, 0, 2500000 } }
F.flow_statistics = flow_statistics
rawset(forces.player, "get_item_production_statistics", function(surface)
  assert(surface and surface.index, "get_item_production_statistics(surface)")
  return flow_statistics("item")
end)
rawset(forces.player, "get_fluid_production_statistics", function(surface) return flow_statistics("fluid") end)
rawset(forces.player, "get_kill_count_statistics", function(surface) return flow_statistics("kill") end)
F.flow.build = { ["transport-belt"] = { 40, 2 } }
F.flow.pollution = { ["assembling-machine-1"] = { 12, 0 }, ["grass-1"] = { 0, 9 } }
rawset(forces.player, "get_entity_build_count_statistics", function(surface)
  assert(surface and surface.index, "get_entity_build_count_statistics(surface)")
  return flow_statistics("build")
end)
-- The force's logistic networks by surface name (the L window); F.lnets sets them.
F.lnets = {}
rawset(forces.player, "logistic_networks", setmetatable({}, { __pairs = function() return pairs(F.lnets) end,
  __index = function(_, k) return F.lnets[k] end }))
rawset(forces.player, "inserter_stack_size_bonus", 1)
rawset(forces.player, "rockets_launched", 0)
rawset(forces.player, "bulk_inserter_capacity_bonus", 0)
-- Research bonuses by ammo category and turret (the Bonuses window).
rawset(forces.player, "get_ammo_damage_modifier", function(cat) return cat == "bullet" and 0.8 or 0 end)
rawset(forces.player, "get_gun_speed_modifier", function(cat) return 0 end)
rawset(forces.player, "get_turret_attack_modifier", function(turret) return turret == "gun-turret" and 0.4 or 0 end)

---------------------------------------------------------------------------------------------
-- game, helpers

-- A LuaPermissionGroup that allows everything until set_allows_action; `name` can be written, as in the game.
local function permission_group(id, name, players)
  local denied = {}
  local group = { group_id = id, name = name, players = players, valid = true }
  local function known(action)
    assert(type(action) == "number" and action % 1 == 0 and action >= 0 and action < input_action_count,
      "allows_action takes a defines.input_action")
  end
  group.allows_action = function(action)
    known(action)
    return not denied[action]
  end
  group.set_allows_action = function(action, allow)
    known(action)
    denied[action] = not allow or nil
    return true
  end
  return strict("LuaPermissionGroup", group)
end
F.default_group = permission_group(0, "Default", { F.player })
F.permission_groups = { F.default_group, permission_group(1, "Admin", {}) }
-- A new group; a player is in one by its permission_group (F.player: F.player_group).
function F.add_permission_group(name)
  local group = permission_group(#F.permission_groups, name, {})
  F.permission_groups[#F.permission_groups + 1] = group
  return group
end

F.saves = {} -- what game.server_save was asked for, and the game as it was (save_back.lua)
game = strict("LuaGameScript", {
  tick = 0,
  ticks_played = 3725 * 60, -- /time (console.lua): 1 hour, 2 minutes and 5 seconds
  finished = false, finished_but_continuing = false, -- (world_facts.lua)
  speed = 1, tick_paused = false, -- /f3d-debug (console.lua)
  server_save = function(name)
    F.server_saved = true
    F.saves[#F.saves + 1] = { name = name, tick = game.tick, speed = game.speed, paused = game.tick_paused,
      frozen = surfaces[1].freeze_daytime }
  end,
  forces = forces,
  is_multiplayer = function() return F.multiplayer end,
  -- Permission groups (the Permissions window): Default with the harness's player.
  permissions = strict("LuaPermissionGroups", { groups = F.permission_groups, get_group = function(which)
    for _, group in ipairs(F.permission_groups) do
      if group.group_id == which or group.name == which then
        return group
      end
    end
    return nil
  end }),
  get_player = function(i) return F.players_by[i] or ((i == 1 or i == "player") and F.player or nil) end,
  -- Only prototypes flagged get-by-unit-number (vehicles) are found, as in the game.
  get_entity_by_unit_number = function(u)
    assert(type(u) == "number", "get_entity_by_unit_number(uint32)")
    local e = F.by_unit[u]
    return e and e.valid and e or nil
  end,
  players = F.players,
  surfaces = F.game_surfaces,
  train_manager = strict("LuaTrainManager", {
    get_trains = function(filter)
      assert(type(filter) == "table", "get_trains(TrainFilter)")
      local out = {}
      for _, train in pairs(F.trains) do
        local front = F.train_data[train].carriages[1]
        if front.valid and (not filter.force or front.force == filter.force)
            and (not filter.surface or front.surface == filter.surface) then
          out[#out + 1] = train
        end
      end
      return out
    end,
    get_train_by_id = function(id)
      local train = F.trains[id]
      return train and F.train_data[train].carriages[1].valid and train or nil
    end,
    get_train_stops = function(filter)
      assert(type(filter) == "table", "get_train_stops(TrainStopFilter)")
      local out = {}
      local names = filter.station_name
      if type(names) == "string" then
        names = { names }
      end
      local function named(e)
        if not names then
          return true
        end
        for _, n in ipairs(names) do
          if e.backer_name == n then
            return true
          end
        end
        return false
      end
      for _, e in ipairs((filter.surface or F.surface).entities) do
        -- (is_full: as many trains as its limit; a stop without a limit is never full.)
        if e.valid and e.type == "train-stop" and (not filter.force or e.force == filter.force) and named(e)
            and (filter.is_connected_to_rail == nil or (e.connected_rail ~= nil) == filter.is_connected_to_rail)
            and (filter.is_disabled == nil
              or (F.disabled_stops[e] == true or F.stop_disabled[e] == true or (F.stop_flags[e] and F.stop_flags[e].disabled or false)) == filter.is_disabled)
            and (filter.limit_set_by_control_behavior == nil
              or (F.stop_flags[e] and F.stop_flags[e].circuit_limit or false) == filter.limit_set_by_control_behavior)
            and (filter.is_full == nil or filter.is_full == (e.trains_limit ~= nil and e.trains_count >= e.trains_limit)) then
          out[#out + 1] = e
        end
      end
      return out
    end,
    -- The pathfinder: F.reachable(goal) says whether a goal (a train stop, or {rail, direction}: tell
    -- them apart with rawget) can be got to (all of them by default); F.path_requests keeps each request.
    request_train_path = function(req)
      assert(type(req) == "table" and type(req.goals) == "table", "request_train_path{goals, ...}")
      assert(req.train or req.starts, "request_train_path: train or starts")
      F.path_requests[#F.path_requests + 1] = req
      local accessible, n = {}, 0
      for i, goal in ipairs(req.goals) do
        if rawget(goal, "rail") ~= nil then -- a RailEndGoal (a plain table; an entity's keys are strict)
          assert(goal.rail.valid and (goal.direction == 0 or goal.direction == 1), "RailEndGoal{rail, direction}")
        else
          assert(goal.type == "train-stop" and goal.connected_rail ~= nil, "Given train stop is not connected to any rails, cannot be used as a target")
        end
        accessible[i] = F.reachable == nil or F.reachable(goal) == true
        if accessible[i] then
          n = n + 1
        end
      end
      local t = req.type or "path"
      if t == "all-goals-accessible" or t == "all-goals-penalties" then
        return { accessible = accessible, amount_accessible = n, steps_count = F.path_steps or #req.goals }
      end
      return { found_path = n > 0, steps_count = F.path_steps or #req.goals }
    end,
  }),
  get_surface = function(id) return surfaces[id] end,
  delete_surface = function(target)
    local surf = type(target) == "table" and target or surfaces[target]
    if not (surf and surf.valid) then
      return
    end
    local si = surf.index
    for _, ent in ipairs(surf.entities) do
      local ed = F.datas[ent]
      if ed then
        ed.valid = false
      end
    end
    surf.entities = {}
    surf.valid = false
    surfaces[si] = nil
    surfaces[surf.name] = nil
    F.game_surfaces[si] = nil
    raise("on_surface_deleted", { surface_index = si })
  end,
  -- pollution.lua reads whether pollution is on and when trees start to take damage.
  map_settings = { pollution = { enabled = true, min_pollution_to_damage_trees = 60 } },
  get_pollution_statistics = function(surface)
    assert(surface and surface.index, "get_pollution_statistics(surface)")
    return flow_statistics("pollution")
  end,
  planets = planets,
  print = function(msg, opts)
    F.note_print("*", msg, opts)
    if type(msg) == "table" then -- a localised string {"", ...}: its pieces
      local parts = {}
      for i = 2, #msg do
        parts[#parts + 1] = tostring(msg[i])
      end
      msg = table.concat(parts)
    end
    F.printed[#F.printed + 1] = tostring(msg)
  end,
  -- "Does nothing if this is a single player game" (2.1.28's docs); the events come at once.
  kick_player = function(who, reason) F.console_act("kick", who, reason) end,
  ban_player = function(who, reason) F.console_act("ban", who, reason) end,
  unban_player = function(who) F.console_act("unban", who) end,
  mute_player = function(who) F.console_act("mute", who) end,
  unmute_player = function(who) F.console_act("unmute", who) end,
  blueprints = F.game_blueprints,
  take_screenshot = function(opts)
    F.screenshots = F.screenshots or {}
    F.screenshots[#F.screenshots + 1] = opts or {}
  end,
  create_inventory = function(size)
    assert(type(size) == "number" and size >= 1, "create_inventory: a size")
    local inv = make_inventory(size)
    F.script_inventories = (F.script_inventories or 0) + 1 -- those not destroyed yet
    rawset(inv, "destroy", function()
      assert(inv.valid, "destroy: the inventory is gone")
      inv.valid = false
      F.script_inventories = F.script_inventories - 1
    end)
    return inv
  end,
})

-- LuaProfiler: only its methods; the game prints it inside a localised string.
local function make_profiler(stopped)
  F.profilers = F.profilers + 1
  local p = { ms = 0, running = not stopped }
  return strict("LuaProfiler", {
    -- As in the game: restart carries on from the time it had, reset starts again from zero.
    restart = function() p.running = true end,
    stop = function() p.running = false end,
    add = function(other) end,
    divide = function(n) assert(type(n) == "number" and n > 0, "divide by a positive number") end,
    reset = function() p.ms = 0 p.running = true end,
  })
end

-- Files the mod wrote with helpers.write_file: name -> text (appends concatenated).
F.written = {}
helpers = strict("LuaHelpers", {
  create_profiler = make_profiler,
  table_to_json = function(t) return F_to_json(t) end,
  write_file = function(name, data, append)
    assert(type(name) == "string" and type(data) == "string", "write_file: a file name and text")
    F.written[name] = (append and F.written[name] or "") .. data
  end,
  json_to_table = function(s) return F_from_json(s) end,
  -- The fake's "encoding" of a string (real ones are base64 zlib): "J" and the text; nil for what isn't one.
  decode_string = function(s)
    assert(type(s) == "string", "decode_string takes a string")
    return s:sub(1, 1) == "J" and s:sub(2) or nil
  end,
  encode_string = function(s)
    assert(type(s) == "string", "encode_string takes a string")
    return "J" .. s
  end,
  send_udp = function(port, data, who)
    assert(type(port) == "number", "send_udp: port must be a number")
    assert(type(data) == "string", "send_udp: data must be a string")
    if F.multiplayer then
      -- From the server (0); only the launcher request goes from the pressing player's machine.
      assert(who == 0 or (port == 34209 and type(who) == "number" and who > 0),
        "send_udp: on a server the bridge must send from the server (0)")
    else
      assert(who == nil, "send_udp: single-player must not pass for_player")
    end
    -- A binary datagram (transport.lua's frames) can't be handed to Python as text: as hex, flagged.
    if data:byte(1) == 0xF3 then
      F.sent[#F.sent + 1] = { port, (data:gsub(".", function(c) return string.format("%02x", c:byte()) end)), true }
    else
      F.sent[#F.sent + 1] = { port, data }
    end
  end,
  recv_udp = function(who) end,
})

---------------------------------------------------------------------------------------------
-- harness entry points

-- With F.walk_moves on (the walking checks), characters walk as Factorio moves them: each tick a
-- character whose walking_state says walking steps 0.15 tiles its way, unless F.walk_blocked(x, y)
-- says the place it would step to is taken (a test's wall). Off, positions stay where tests put them.
F.walkers = {}
F.walk_moves = false
F.walk_blocked = nil

function F.tick()
  game.tick = game.tick + 1
  for _, w in ipairs(F.walk_moves and F.walkers or {}) do
    local ws = rawget(w, "walking_state")
    if ws and ws.walking and w.position then
      local a = (ws.direction or 0) / 16 * 2 * math.pi
      local x, y = w.position.x + 0.15 * math.sin(a), w.position.y - 0.15 * math.cos(a)
      if not (F.walk_blocked and F.walk_blocked(x, y)) then
        w.position = { x = x, y = y }
      end
    end
  end
  -- The game raises on_object_destroyed later, not inside destroy().
  local queue = F.destroyed_queue
  F.destroyed_queue = {}
  for _, n in ipairs(queue) do
    raise("on_object_destroyed", { registration_number = n, useful_id = 0, type = 1 })
  end
  local gone = F.render_gone
  F.render_gone = {}
  for _, id in ipairs(gone) do
    raise("on_object_destroyed", { registration_number = id, useful_id = id, type = defines.target_type.render_object })
  end
  raise("on_tick", {})
end

-- player_index: the player whose machine the packet came in on (0, the server itself, by default).
function F.packet(payload, port, player_index)
  raise("on_udp_packet_received", { payload = payload, source_port = port, player_index = player_index or 0 })
end

-- A LuaSegmentedUnit (a demolisher) on a surface: segments {{x, y, orientation}, ...}, head first.
function F.add_segmented_unit(surface, name, segment_name, segments)
  local list = {}
  for i, sg in ipairs(segments) do
    list[i] = strict("LuaSegment", { prototype = entity_protos[segment_name], position = { x = sg[1], y = sg[2] }, orientation = sg[3] })
  end
  F.next_unit = F.next_unit + 1
  local unit = strict("LuaSegmentedUnit", { valid = true, unit_number = F.next_unit, prototype = entity_protos[name], segments = list,
    surface = surface, max_health = 1000 })
  table.insert(surface.segmented, unit)
  return unit
end

function F.spawn(name, x, y, extra)
  local p = { name = name, position = { x = x, y = y }, force = (extra and extra.force) or "neutral" }
  for k, v in pairs(extra or {}) do
    p[k] = v
  end
  return make_entity(nauvis, p)
end

-- Puts an item on one of a belt's transport lines, `position` tiles from the line's start.
function F.add_decorative(surface, name, x, y, amount)
  assert(prototypes.decorative[name], "add_decorative: no decorative " .. name)
  surface.decoratives[#surface.decoratives + 1] = { name = name, x = x, y = y, amount = amount or 1 }
end

function F.put_on_belt(entity, line, name, position, unique_id, spoil, quality, count, spoil_tick)
  local items = belt_lines[entity][line]
  items[#items + 1] = { name = name, position = position, unique_id = unique_id, spoil = spoil, quality = quality,
    count = count, spoil_tick = spoil_tick }
end

-- Sets the size of a stack on a belt (an inserter took part of it: nothing moves).
function F.set_stack_count(entity, line, unique_id, count)
  for _, it in ipairs(belt_lines[entity][line]) do
    if it.unique_id == unique_id then
      it.count = count
    end
  end
end

-- Takes an item off a belt's line by its unique id (an inserter took it, or it ran off the end); whether it was there.
function F.take_from_belt(entity, line, unique_id)
  local items = belt_lines[entity][line]
  for i, it in ipairs(items) do
    if it.unique_id == unique_id then
      table.remove(items, i)
      return true
    end
  end
  return false
end

-- (sched_loader) Loaders' filters: entity -> item name (nil: none).
F.loader_filters = setmetatable({}, { __mode = "k" })

-- Belts' control behaviours (a circuit connection): entity -> behaviour.
F.belt_behaviors = setmetatable({}, { __mode = "k" })

-- (F.takes_up = n: a belt built over things on the ground takes one of each of the first n of them onto its lanes and
-- deletes the rest of those stacks; the others are pushed far off, past a field of belts. Measured in 2.1.28.)
function F.take_up(surface, e)
  if not (F.takes_up and (e.type == "underground-belt" or e.type == "transport-belt")) then
    return
  end
  for i, other in ipairs(surface.find_entities_filtered({ type = "item-entity", area = e.bounding_box })) do
    local st = other.stack
    if i <= F.takes_up then
      assert(e.get_transport_line((i - 1) % 2 + 1).insert_at_back({ name = st.name, count = 1, quality = st.quality.name,
        spoil_percent = st.spoil_percent, health = st.health }))
    else
      surface.create_entity({ name = "item-on-ground", position = { x = e.position.x + 40, y = e.position.y + i * 0.3 }, stack = st })
    end
    other.destroy()
  end
end

-- An underground entrance and its exit, each the other's `underground_belt_neighbour`.
function F.pair_undergrounds(a, b)
  a.underground_belt_neighbour = b
  b.underground_belt_neighbour = a
end

-- The unit step of a 4-way direction (north is y - 1).
function F.dir_vector(d)
  return ({ [0] = { 0, -1 }, [4] = { 1, 0 }, [8] = { 0, 1 }, [12] = { -1, 0 } })[d % 16] or { 0, 0 }
end

-- Whether `e` (a pipe-to-ground) has its pipe connection on the tile at `p`.
function F.faces(e, p)
  local v = F.dir_vector(e.direction)
  return e.position.x + v[1] == p.x and e.position.y + v[2] == p.y
end

-- The items on a belt's lines as {name, count} (what mining or a character's fast-replace hands over).
function F.belt_items_of(e)
  local out = {}
  for _, items in pairs(belt_lines[e] or {}) do
    for _, it in ipairs(items) do
      out[#out + 1] = { name = it.name, count = it.count or 1 }
    end
  end
  return out
end

-- (M2) An underground belt a script builds pairs as the game pairs it: an exit with the nearest of its kind
-- behind it facing its way, an entrance with the nearest ahead, when that one is the other type (another of the
-- same type there cuts it off). Spawned ones are paired by the harness (F.pair_undergrounds).
function F.pair_as_built(surface, e)
  local v = F.dir_vector(e.direction)
  local sign = e.belt_to_ground_type == "output" and -1 or 1
  for k = 1, e.prototype.max_underground_distance or 5 do
    local x, y = e.position.x + v[1] * k * sign, e.position.y + v[2] * k * sign
    for _, other in ipairs(surface.entities) do
      if other.valid and other ~= e and other.name == e.name and other.direction == e.direction
          and other.position.x == x and other.position.y == y then
        if other.belt_to_ground_type ~= e.belt_to_ground_type then
          local old = other.underground_belt_neighbour
          if old and old.valid then
            old.underground_belt_neighbour = nil
          end
          F.pair_undergrounds(e, other)
        end
        return
      end
    end
  end
end

-- Belt a feeds belt b (their belt_neighbours, as the harness sets them).
F.belt_links = setmetatable({}, { __mode = "k" })
-- An entity changes its force (a script, or forces merged), with no event. (F.force_ids[entity]: only its force_index
-- is another, for a character, as the fake's other forces have next to nothing on them.)
function F.set_force(entity, name)
  F.datas[entity].force = assert(forces[name], name)
end
function F.renew_lines(entity)
  F.line_age = F.line_age or setmetatable({}, { __mode = "k" })
  F.line_age[entity] = (F.line_age[entity] or 0) + 1
end
function F.link_belts(a, b)
  F.belt_links[a] = F.belt_links[a] or { inputs = {}, outputs = {} }
  F.belt_links[b] = F.belt_links[b] or { inputs = {}, outputs = {} }
  table.insert(F.belt_links[a].outputs, b)
  table.insert(F.belt_links[b].inputs, a)
end

-- Moves an item along its line (as the belt carries it), or off the belt with position nil.
function F.move_on_belt(entity, line, unique_id, position)
  local items = belt_lines[entity][line]
  for k, it in ipairs(items) do
    if it.unique_id == unique_id then
      if position then
        it.position = position
      else
        table.remove(items, k)
      end
      return
    end
  end
end

-- Puts fluid in an entity's box i ({name, amount, temperature}, or nil to empty it).
function F.set_fluid(entity, i, fluid, capacity)
  F.fluid_setters[entity](i, fluid, capacity)
end

-- Sets how many fluid storages an entity has now (a mining drill's box, which the game adds and takes away).
function F.set_fluids_count(entity, n)
  F.fluid_counters[entity](n)
end

-- Connects two entities with a wire (defines.wire_type) between their first connectors, both ways, as 2.x
-- connectors do; `origin` (defines.wire_origin) the player's unless given.
function F.connect(a, b, wire_type, origin)
  origin = origin or defines.wire_origin.player
  local ca, cb = F.connectors[a](wire_type), F.connectors[b](wire_type)
  table.insert(ca.connections, { target = cb, origin = origin })
  table.insert(cb.connections, { target = ca, origin = origin })
  ca.connection_count = #ca.connections
  ca.real_connection_count = #ca.connections
  cb.connection_count = #cb.connections
  cb.real_connection_count = #cb.connections
end

-- Moves an inserter's hand and puts an item in it (`name` nil for an empty hand).
function F.set_hand(entity, x, y, name, count)
  entity.held_stack_position = { x = x, y = y }
  -- (As measured in 2.1: a stack kept from held_stack goes on showing what the hand holds.)
  local slot = name and { name = name, count = count or 1 } or nil
  if entity.held_stack then
    entity.held_stack._slots[1] = slot
  else
    entity.held_stack = item_stack({ slot }, 1)
  end
end

-- A LuaPlayer playing this character (single-player, hybrid mode), with a quickbar of 10 pages
-- of 10 item filters. game.get_player returns it.
-- A player's GUI (mod_gui.lua reads it): LuaGuiElement-like tables with add, destroy, children.
local gui_index = 0
function F.gui_element(props, mod)
  gui_index = gui_index + 1
  local e = { children = {}, index = gui_index, valid = true, visible = true, enabled = true }
  for k, v in pairs(props) do
    e[k] = v
  end
  e.style = { name = props.style or props.type }
  e.add = function(p)
    local child = F.gui_element(p, mod)
    child.parent = e
    e.children[#e.children + 1] = child
    if p.name then
      e[p.name] = child  -- LuaGuiElement[name]: a child by name
    end
    return child
  end
  e.get_mod = function() return mod end
  e.force_auto_center = function() e.auto_centered = true end
  e.destroy = function()
    e.valid = false
    if e.parent and e.name and e.parent[e.name] == e then
      e.parent[e.name] = nil
    end
    local siblings = e.parent and e.parent.children or {}
    for i, c in ipairs(siblings) do
      if c == e then
        table.remove(siblings, i)
        break
      end
    end
  end
  return e
end

F.alerts = { enabled = true, muted = false, tick = 0 }

function F.make_player(character)
  local quickbar, active = {}, { 1 }
  local selected = nil
  local gui = {}
  for _, root in ipairs({ "top", "left", "center", "screen", "relative", "goal" }) do
    gui[root] = F.gui_element({ type = "empty-widget", name = root }, "core")
  end
  F.player_gui = gui
  local function key(page, slot)
    assert(type(page) == "number" and page >= 1 and page <= 10, "quick bar page " .. tostring(page))
    assert(type(slot) == "number" and slot >= 1 and slot <= 10, "quick bar slot " .. tostring(slot))
    return (page - 1) * 10 + slot
  end
  -- The cursor (one slot), what's open, and the player methods as_player.lua uses: building from
  -- the cursor and mining as the player raise the player events, as 2.1.24's docs say.
  local cursor_slots = {}
  local cursor = item_stack(cursor_slots, 1)
  local opened = nil
  local player_color = { r = 1, g = 0.5, b = 0, a = 1 }
  local chat_color = { r = 1, g = 0.5, b = 0, a = 1 }
  local this
  local function main_inventory()
    return character.get_main_inventory()
  end
  local methods = {
    -- F.alerts: {enabled, muted, tick} of the player's one expansion alert (event_sounds.lua).
    is_shortcut_available = function(name)
      assert(F.shortcuts[name], "Unknown shortcut " .. tostring(name))
      return (F.shortcut_state[name] or { true })[1]
    end,
    is_shortcut_toggled = function(name)
      assert(F.shortcuts[name], "Unknown shortcut " .. tostring(name))
      return (F.shortcut_state[name] or {})[2] or false
    end,
    -- F.goal: what set_goal_description was given.
    get_goal_description = function() return F.goal or "" end,
    is_alert_enabled = function() return F.alerts.enabled end,
    is_alert_muted = function() return F.alerts.muted end,
    get_alerts = function(filter)
      -- F.custom_alerts: {[surface index] = {[type] = {Alert, ...}}} a mod raised (mod_alerts.lua).
      if filter.type == defines.alert_type.custom then
        F.custom_alert_reads = (F.custom_alert_reads or 0) + 1
        return F.custom_alerts or {}
      end
      if F.owner_alerts then  -- (a test's own answer)
        return F.owner_alerts(filter)
      end
      return { [1] = { [filter.type] = { { tick = F.alerts.tick } } } }
    end,
    can_build_from_cursor = function(p)
      assert(p.mirror == nil, "can_build_from_cursor has no mirror")
      if not cursor.valid_for_read then
        return false
      end
      local item = prototypes.item[cursor.name]
      local place = item and item.place_result
      if not place then
        return false
      end
      -- (Too far to its nearest edge: the build distance's edge is the bridge's assumption too, not measured.)
      local x, y = p.position.x or p.position[1], p.position.y or p.position[2]
      local w, h = place.tile_width, place.tile_height
      if p.direction == 4 or p.direction == 12 then
        w, h = h, w
      end
      local dx = math.max(math.abs(x - character.position.x) - w / 2, 0)
      local dy = math.max(math.abs(y - character.position.y) - h / 2, 0)
      if math.sqrt(dx * dx + dy * dy) > character.build_distance then
        return false
      end
      return character.surface.can_place_entity({ name = place.name, position = p.position, direction = p.direction,
        force = character.force, build_check_type = defines.build_check_type.manual })
    end,
    build_from_cursor = function(p)
      if not this.can_build_from_cursor({ position = p.position, direction = p.direction }) then
        return
      end
      local place = prototypes.item[cursor.name].place_result
      raise("on_pre_build", { player_index = 1, position = p.position, direction = p.direction or 0 })
      local w, h = place.tile_width, place.tile_height
      if p.direction == 4 or p.direction == 12 then
        w, h = h, w
      end
      local x, y = p.position.x or p.position[1], p.position.y or p.position[2]
      for _, g in ipairs(character.surface.find_entities_filtered({
        area = { { x - w / 2 + 0.05, y - h / 2 + 0.05 }, { x + w / 2 - 0.05, y + h / 2 - 0.05 } },
        type = "entity-ghost",
      })) do
        g.destroy()
      end
      local fast = character.surface.can_fast_replace({ name = place.name, position = p.position,
        direction = p.direction or 0, force = character.force })
      local built = character.surface.create_entity({ name = place.name, position = p.position,
        direction = p.direction or 0, force = character.force, fast_replace = fast or nil,
        character = fast and character or nil, last_user = this })
      if built then
        if cursor.count <= 1 then
          cursor.clear()
        else
          cursor.count = cursor.count - 1
        end
        F.player_events[#F.player_events + 1] = "on_built_entity"
        raise("on_built_entity", { entity = built, player_index = 1 })
      end
    end,
    clear_cursor = function()
      if cursor.valid_for_read then
        main_inventory().insert({ name = cursor.name, count = cursor.count })
        cursor.clear()
      end
      return true
    end,
    mine_entity = function(target, force)
      assert(force == nil or force == true, "mine_entity: leave out force, or pass true")
      if not (target and target.valid) then
        return false
      end
      F.player_events[#F.player_events + 1] = "on_player_mined_entity"
      raise("on_pre_player_mined_item", { entity = target, player_index = 1 })
      raise("on_player_mined_entity", { entity = target, player_index = 1, buffer = nil })
      if force then
        return character.mine_entity(target, true)
      end
      return character.mine_entity(target)
    end,
    toggle_map_editor = function()
      F.editor_toggled = (F.editor_toggled or 0) + 1
      F.in_editor = not F.in_editor
    end,
  }
  local player = setmetatable({}, {
    __index = function(_, k)
      if methods[k] then
        return methods[k]
      elseif k == "valid" then
        return true
      elseif k == "controller_type" then
        return F.in_editor and defines.controllers.editor or defines.controllers.character
      elseif k == "surface" then
        return character.surface
      elseif k == "cursor_stack" then
        return cursor
      elseif k == "cursor_ghost" or k == "cursor_record" then
        return nil
      elseif k == "opened" then
        return opened
      elseif k == "opened_gui_type" then
        return opened and defines.gui_type.entity or defines.gui_type.none
      elseif k == "character" then
        return character
      elseif k == "gui" then
        return gui
      elseif k == "index" then
        return 1
      elseif k == "connected" then
        return true
      elseif k == "permission_group" then
        return F.player_group or F.default_group
      elseif k == "cheat_mode" then
        return F.cheat_mode == true
      elseif k == "admin" then
        return F.player_admin ~= false  -- the single-player or hosting player is an admin
      elseif k == "name" then
        return "player"
      elseif k == "force" then
        return character.force
      elseif k == "color" then
        return player_color
      elseif k == "chat_color" then
        return chat_color
      elseif k == "physical_surface_index" then
        return character.surface.index
      elseif k == "selected" then
        return selected
      elseif k == "print" then
        return function(msg, opts)
          F.note_print("player", msg, opts)
          F.printed[#F.printed + 1] = "PLAYER " .. (type(msg) == "table" and tostring(msg[1]) or tostring(msg))
        end
      elseif k == "tag" then
        return ""
      elseif k == "get_quick_bar_slot" then
        return function(page, slot)
          local name = quickbar[key(page, slot)]
          if type(name) == "table" then  -- a library record (QuickBarSlot type "record", I3)
            return { type = "record", record = name.record }
          end
          local quality = "normal"
          local item, q = string.match(name or "", "^(.-)/(.+)$")
          if item then
            name, quality = item, q
          end
          return name and { type = "filter", filter = { name = name, quality = quality } } or nil
        end
      elseif k == "set_quick_bar_slot" then
        return function(page, slot, filter)
          assert(select("#", page, slot, filter) == 3 or filter == nil, "set_quick_bar_slot(page, slot, filter)")
          if type(filter) == "table" and filter.type == "record" then
            assert(type(filter.record) == "table" and rawget(filter.record, "export_record"),
              "set_quick_bar_slot: a QuickBarSlot {type = \"record\", record = LuaRecord}")
            quickbar[key(page, slot)] = { record = filter.record }
            return
          end
          if type(filter) == "table" and filter.type == "filter" then
            filter = filter.filter.name .. "/" .. filter.filter.quality
          end
          if type(filter) == "table" then
            filter = filter.name
          end
          assert(filter == nil or item_protos[filter], "set_quick_bar_slot: unknown item " .. tostring(filter))
          quickbar[key(page, slot)] = filter
        end
      elseif k == "get_active_quick_bar_page" then
        return function(i) return active[i] end
      elseif k == "set_active_quick_bar_page" then
        return function(i, page) active[i] = page end
      end
      error("LuaPlayer doesn't contain key " .. tostring(k), 2)
    end,
    __newindex = function(_, k, v)
      if k == "cheat_mode" then -- /cheat (console.lua)
        F.cheat_mode = v
        return
      end
      if k == "color" then
        player_color = v
        return
      end
      if k == "chat_color" then
        chat_color = v
        return
      end
      if k == "opened" then
        if opened and opened ~= v then
          F.player_events[#F.player_events + 1] = "on_gui_closed"
          if type(opened) == "table" and rawget(opened, "get_mod") then  -- a GUI element (a mod's window); entities are strict proxies
            raise("on_gui_closed", { element = opened, player_index = 1, gui_type = defines.gui_type.custom })
          elseif F.grids[opened] then  -- (an armour's or vehicle's grid: no entity)
            raise("on_gui_closed", { player_index = 1, gui_type = defines.gui_type.item })
          else
            raise("on_gui_closed", { entity = opened, player_index = 1, gui_type = defines.gui_type.entity })
          end
        end
        opened = v
        if v then
          F.player_events[#F.player_events + 1] = "on_gui_opened"
          if F.grids[v] then
            raise("on_gui_opened", { player_index = 1, gui_type = defines.gui_type.item })
            return
          end
          raise("on_gui_opened", { entity = v, player_index = 1, gui_type = defines.gui_type.entity })
        end
        return
      end
      assert(k == "selected", "LuaPlayer: can't write " .. tostring(k))
      selected = v
    end,
  })
  this = player
  character.player = player
  F.player = player
  F.quickbar = quickbar
  return player
end

-- A player of a save who isn't connected (a single-player save loaded on a server): their
-- character is logged off, so `character` is nil, but the LuaPlayer still has its inventories,
-- logistic requests and quickbar (as 2.1.23 does). F.connect_player brings them in with a character.
function F.make_offline_player(index, name, x, y)
  local main, guns, ammo, armor, trash = make_inventory(80), make_inventory(3), make_inventory(3), make_inventory(1), make_inventory(10)
  local requester = make_sections(true)
  local quickbar, active = {}, { 1 }
  local d = {
    index = index, name = name, connected = false, admin = false, cheat_mode = false, controller_type = defines.controllers.character,
    last_online = 50, physical_surface = surfaces[1], physical_position = { x = x, y = y },
    force = forces.player, color = { r = 1, g = 0.5, b = 0, a = 0.5 }, character_inventory_slots_bonus = 0,
    show_on_map = true,
    blueprints = F.player_blueprints,
    gui = {}, valid = true, permission_group = F.default_group,
    chat_color = { r = 0.2, g = 0.4, b = 0.6, a = 1 }, tag = "",
  }
  for _, root in ipairs({ "top", "left", "center", "screen", "relative", "goal" }) do
    d.gui[root] = F.gui_element({ type = "empty-widget", name = root }, "core")
  end
  -- Away in the remote view or with the map open, every inventory reads empty until exit_remote_view (real 2.1).
  local nothing = make_inventory(80)
  local function in_view()
    return not d.connected and d.controller_type == defines.controllers.remote
  end
  d.exit_remote_view = function()
    d.views_left = (d.views_left or 0) + 1
    if d.controller_type == defines.controllers.remote then
      d.controller_type, d.physical_controller_type = d.physical_controller_type or defines.controllers.character, nil
    end
  end
  d.get_main_inventory = function() return in_view() and nothing or main end
  d.get_inventory = function(i)
    if in_view() then
      return nothing
    end
    if d.left_dead then -- (away without a character: nothing to look into)
      return nil
    end
    return ({ [defines.inventory.character_main] = main, [defines.inventory.character_guns] = guns,
      [defines.inventory.character_ammo] = ammo, [defines.inventory.character_armor] = armor,
      [defines.inventory.character_trash] = trash })[i]
  end
  d.get_requester_point = function() return requester end
  d.insert = function(stack) return in_view() and 0 or main.insert(stack) end
  d.print = function(msg, opts)
    F.note_print(name, msg, opts)
    F.printed[#F.printed + 1] = "PLAYER " .. (type(msg) == "table" and tostring(msg[1]) or tostring(msg))
  end
  d.get_quick_bar_slot = function(page, slot)
    local n = quickbar[(page - 1) * 10 + slot]
    if type(n) == "table" then  -- a library record (I3)
      return { type = "record", record = n.record }
    end
    return n and { type = "filter", filter = { name = n, quality = "normal" } } or nil
  end
  d.set_quick_bar_slot = function(page, slot, filter)
    if type(filter) == "table" and filter.type == "record" then
      quickbar[(page - 1) * 10 + slot] = { record = filter.record }
      return
    end
    quickbar[(page - 1) * 10 + slot] = type(filter) == "table" and filter.name or filter
  end
  d.get_active_quick_bar_page = function(i) return active[i] end
  d.set_active_quick_bar_page = function(i, page) active[i] = page end
  local player
  -- LuaPlayer::set_controller: only the character controller (L13: a player takes the bridge's character);
  -- the character they had stays in the world, controlled by nobody.
  d.set_controller = function(p)
    assert(type(p) == "table" and p.type == defines.controllers.character, "set_controller{type = character, character = ...}")
    local c = p.character
    assert(c and c.valid and c.type == "character", "set_controller: character must be a valid character")
    if F.refuse_set_controller then
      error("set_controller refused (the harness)")
    end
    if not d.connected then
      -- An away player (seen in 2.1.28, save_back.lua): the character is theirs and logs off at once with
      -- what it carries and its health; it must be on the surface they are on.
      assert(c.surface.index == d.physical_surface.index, "LuaEntity belongs to surface " .. c.surface.name)
      F.logged_off = { player = d.index, unit_number = c.unit_number, health = c.health, vehicle = c.vehicle }
      d.character = c
      F.disconnect_player(player)
      return
    end
    if d.character and d.character.valid then
      d.character.player = nil
    end
    d.character = c
    c.player = player
    d.controller_type = defines.controllers.character
  end
  local optional = { character = true, crafting_queue = true, permission_group = true, hub = true, cargo_pod = true, ticks_to_respawn = true,
    opened_gui_type = true }
  d.get_goal_description = d.get_goal_description or function() return "" end
  d.get_alerts = d.get_alerts or function() return {} end -- (none raised for these players)
  player = setmetatable({}, {
    __index = function(_, k)
      if k == "surface" then
        return (d.character and d.character.valid and d.character.surface) or d.physical_surface
      elseif k == "force_index" then
        return d.force.index
      elseif k == "physical_surface_index" then
        return d.physical_surface.index
      elseif k == "physical_controller_type" then
        if d.controller_type == defines.controllers.remote and not d.physical_controller_type then
          error("LuaPlayer doesn't contain key physical_controller_type", 2) -- (an engine that doesn't say)
        end
        return d.physical_controller_type or d.controller_type
      elseif k == "teleport" then
        return function(at, surface)
          if F.refuse_player_teleport then
            return false
          end
          d.physical_position, d.physical_surface = { x = at.x, y = at.y }, surface or d.physical_surface
          return true
        end
      end
      local v = d[k]
      if v == nil and not optional[k] then
        error("LuaPlayer doesn't contain key " .. tostring(k), 2)
      end
      return v
    end,
    __newindex = function(_, k, v)
      assert(k == "character_inventory_slots_bonus" or k == "cheat_mode" or k == "admin" or k == "permission_group" or k == "ticks_to_respawn",
        "LuaPlayer: can't write " .. tostring(k))
      local was = d[k]
      d[k] = v
      if k == "admin" and was ~= v then
        raise(v and "on_player_promoted" or "on_player_demoted", { player_index = index })
      end
    end,
  })
  F.players[index] = player
  F.players_by[index] = player
  F.players_by[name] = player
  F.player_data = F.player_data or {}
  F.player_data[player] = d
  return player
end

-- game.kick_player and its like, with the events in the docs' order. F.console_acts: {what, name, reason}.
local ACT_EVENTS = { kick = "on_player_kicked", ban = "on_player_banned", unban = "on_player_unbanned", mute = "on_player_muted",
  unmute = "on_player_unmuted" }
F.console_acts = {}
function F.console_act(what, who, reason)
  assert(type(who) == "table" or type(who) == "number" or type(who) == "string", what .. "_player(PlayerIdentification)")
  assert(reason == nil or type(reason) == "string", what .. "_player: reason")
  local p = type(who) == "table" and who or game.get_player(who)
  assert(p or ((what == "ban" or what == "unban") and type(who) == "string"), what .. "_player: no such player")
  if not F.multiplayer then
    return
  end
  local name = p and p.name or who
  F.console_acts[#F.console_acts + 1] = { what, name, reason }
  raise(ACT_EVENTS[what], { player_index = p and p.index or nil, player_name = (what == "ban" or what == "unban") and name or nil, reason = reason })
  raise("on_console_command", { command = what, parameters = name })
end

-- The player joins with this character (logged on again).
function F.connect_player(player, character)
  local d = F.player_data[player]
  d.connected = true
  if character and d.kept == character then
    local list = character.surface.entities
    list[#list + 1] = character
  end
  d.kept = nil
  d.left_dead = nil
  d.character = character
  if character then -- (none: they are dead)
    character.player = player
  end
  raise("on_player_joined_game", { player_index = d.index })
end

-- Base's freeplay scenario (2.1.24's base/script/freeplay/freeplay.lua): its remote interface and
-- storage. F.create_player plays its on_player_created: the starting kit, and for the first player
-- the starting area charted and, unless disabled, the crash site (F.freeplay.crash_sites counts them).
function F.add_freeplay()
  local fp = {
    created_items = { ["iron-plate"] = 8, wood = 1, pistol = 1, ["firearm-magazine"] = 10,
      ["burner-mining-drill"] = 1, ["stone-furnace"] = 1 },
    init_ran = nil, disable_crashsite = nil, skip_intro = nil, crash_sites = 0, intros = 0,
  }
  F.freeplay = fp
  remote.add_interface("freeplay", {
    get_created_items = function() return fp.created_items end,
    set_created_items = function(map) fp.created_items = map or error("can't be nil") end,
    get_init_ran = function() return fp.init_ran end,
    get_disable_crashsite = function() return fp.disable_crashsite end,
    set_disable_crashsite = function(b) fp.disable_crashsite = b end,
    get_skip_intro = function() return fp.skip_intro end,
    set_skip_intro = function(b) fp.skip_intro = b end,
    get_custom_intro_message = function() return fp.custom_intro end,
    set_custom_intro_message = function(message) fp.custom_intro = message end,
  })
end

-- With what the bridge needs to make the crash site itself. Apart, since it takes 8 magazines and 8 plates from the
-- character's kit, which the other slices count on.
function F.add_crash_site()
  local function given(t)
    return function()
      local out = {}
      for k, v in pairs(t) do
        out[k] = v
      end
      return out
    end
  end
  local interface = remote.interfaces["freeplay"]
  interface.get_ship_items = given({ ["firearm-magazine"] = 8 })
  interface.get_debris_items = given({ ["iron-plate"] = 8 })
  interface.get_ship_parts = given({ { name = "crash-site-spaceship-wreck-small", variations = 6 } })
end

-- A new player joins the server from Factorio (a peer's first join): created with a character at
-- (x, y), freeplay's on_player_created first (when F.add_freeplay was called; the scenario's
-- handler and the mod's run in an order the bridge mustn't depend on), then on_player_created and
-- on_player_joined_game for the mod.
function F.create_player(index, name, x, y)
  local player = F.make_offline_player(index, name, x, y)
  local d = F.player_data[player]
  local c = F.spawn("character", x, y, { force = "player" })
  d.connected = true
  d.character = c
  c.player = player
  local fp = F.freeplay
  if fp then
    for item, count in pairs(fp.created_items) do
      c.insert({ name = item, count = count })
    end
    if not fp.init_ran then
      fp.init_ran = true
      if not fp.disable_crashsite then
        fp.crash_sites = fp.crash_sites + 1 -- the ship, its fires, the cutscene
      end
    end
    if not fp.skip_intro then
      fp.intros = fp.intros + 1
    end
  end
  raise("on_player_created", { player_index = index })
  raise("on_player_joined_game", { player_index = index })
  return player, c
end

-- The player leaves: their character is logged off (2.x), out of the world, and its things stay with
-- the LuaPlayer (moved into the offline player's own inventories here). keep_entity: the logged-off
-- character's LuaEntity stays valid (what 2.1 does with it isn't documented), else it is gone.
function F.disconnect_player(player, keep_entity)
  local d = F.player_data[player]
  local c = d.character
  d.left_dead = not (c and c.valid) or nil
  if c and c.valid then
    d.physical_position = { x = c.position.x, y = c.position.y }
    d.physical_surface = c.surface
    for _, id in ipairs({ defines.inventory.character_main, defines.inventory.character_guns,
        defines.inventory.character_ammo, defines.inventory.character_armor, defines.inventory.character_trash }) do
      local from, to = c.get_inventory(id), d.get_inventory(id)
      for i = 1, #from do
        local stack = from[i]
        if stack.valid_for_read then
          to.insert({ name = stack.name, count = stack.count })
          pcall(function() stack.clear() end)
        end
      end
    end
    if F.slots[c] then
      for _, slots in pairs(F.slots[c]) do
        for _, slot in ipairs(slots) do
          slot.name, slot.count, slot.ammo = nil, nil, nil
        end
      end
    end
    c.player = nil
    if not keep_entity then
      c.destroy()
    else
      for i, e in ipairs(d.physical_surface.entities) do
        if e == c then
          table.remove(d.physical_surface.entities, i) -- valid, but not in the world (F.connect_player puts it back)
          d.kept = c
          break
        end
      end
    end
  end
  d.connected = false
  d.character = nil
  raise("on_player_left_game", { player_index = d.index, reason = defines.disconnect_reason.quit })
  return c
end

-- The wires of one entity to the one that takes its place, as the game's revive and fast replace do.
function F.move_wires(from, to)
  for _, c in pairs(from.get_wire_connectors(false)) do
    local new = to.get_wire_connector(c.wire_connector_id, true)
    local targets = {}
    for i, conn in ipairs(c.connections) do
      targets[i] = conn.target
    end
    for _, target in ipairs(targets) do
      c.disconnect_from(target)
      if new then
        new.connect_to(target, false)
      end
    end
  end
end

-- A LuaEquipmentGrid of w x h cells (the harness gives it to a character or car as `grid`).
-- Equipment occupies rectangles; put, take and move take tables as in 2.1. Batteries hold energy,
-- shields add up, exoskeletons add movement unless inhibit_movement_bonus is set.
F.grids = setmetatable({}, { __mode = "k" })
function F.make_grid(w, h)
  local list = {}
  local inhibit = false
  local function eq_at(x, y)
    for _, e in ipairs(list) do
      local p, sh = e.position, e.shape
      if x >= p.x and x < p.x + sh.width and y >= p.y and y < p.y + sh.height then
        return e
      end
    end
    return nil
  end
  local function fits(name, x, y, except)
    local pr = equipment_protos[name]
    if x < 0 or y < 0 or x + pr.w > w or y + pr.h > h then
      return false
    end
    for dx = 0, pr.w - 1 do
      for dy = 0, pr.h - 1 do
        local o = eq_at(x + dx, y + dy)
        if o and o ~= except then
          return false
        end
      end
    end
    return true
  end
  local function make_equipment(name, x, y, quality, ghost)
    local pr = equipment_protos[name]
    local d = { name = name, type = pr.type, position = { x = x, y = y }, shape = { width = pr.w, height = pr.h },
      energy = pr.max_energy / 2, max_energy = pr.max_energy, shield = (pr.max_shield or 0) / 2, max_shield = pr.max_shield or 0,
      movement_bonus = pr.movement or 0, quality = strict("LuaQualityPrototype", { name = quality or "normal" }), valid = true,
      prototype = strict("LuaEquipmentPrototype", { name = name, take_result = item_protos[name],
        logistic_parameters = pr.type == "roboport-equipment"
          and { robot_limit = 10, charging_station_count = 2, construction_radius = 15 } or nil }) }
    if ghost then
      d.name, d.type, d.ghost_name = "equipment-ghost", "equipment-ghost", name
    end
    return setmetatable({}, {
      __index = function(_, k)
        if d[k] == nil then
          error("LuaEquipment doesn't contain key " .. tostring(k), 2)
        end
        return d[k]
      end,
      __newindex = function(_, k, v)
        assert(k == "energy" or k == "shield" or k == "position", "LuaEquipment: can't write " .. tostring(k))
        d[k] = v
      end,
    })
  end
  local methods = {
    put = function(p)
      assert(type(p) == "table" and p.name, "put{name, position?, quality?, ghost?}")
      assert(equipment_protos[p.name], "put: unknown equipment " .. tostring(p.name))
      local at = p.position
      if not at then
        for y = 0, h - 1 do
          for x = 0, w - 1 do
            if not at and fits(p.name, x, y) then
              at = { x = x, y = y }
            end
          end
        end
      end
      if not at or not fits(p.name, at.x, at.y) then
        return nil
      end
      local e = make_equipment(p.name, at.x, at.y, p.quality, p.ghost)
      list[#list + 1] = e
      return e
    end,
    get = function(position)
      assert(type(position) == "table" and position.x, "get(position)")
      return eq_at(position.x, position.y)
    end,
    take = function(p)
      assert(type(p) == "table", "take{equipment or position}")
      local e = p.equipment or (p.position and eq_at(p.position.x, p.position.y))
      for i, o in ipairs(list) do
        if o == e then
          table.remove(list, i)
          return { name = e.name, count = 1, quality = e.quality.name }
        end
      end
      return nil
    end,
    move = function(p, extra)
      assert(type(p) == "table" and extra == nil and p.equipment and p.position, "move{equipment, position} (2.1 takes a table)")
      local e, to = p.equipment, p.position
      if not fits(e.name, to.x, to.y, e) then
        return false
      end
      e.position = { x = to.x, y = to.y }
      return true
    end,
    get_generator_energy = function() return 0 end,
    clear = function() list = {} end,
  }
  local sums = { shield = true, max_shield = true, movement_bonus = true }
  local grid = setmetatable({}, {
    __index = function(_, k)
      if methods[k] then
        return methods[k]
      elseif k == "object_name" then
        return "LuaEquipmentGrid"
      elseif k == "width" then
        return w
      elseif k == "height" then
        return h
      elseif k == "valid" then
        return true
      elseif k == "equipment" then
        local out = {}
        for i, e in ipairs(list) do
          out[i] = e
        end
        return out
      elseif k == "inhibit_movement_bonus" then
        return inhibit
      elseif sums[k] then
        local n = 0
        for _, e in ipairs(list) do
          if k ~= "movement_bonus" or not inhibit then
            n = n + e[k]
          end
        end
        return n
      elseif k == "available_in_batteries" or k == "battery_capacity" then
        local n = 0
        for _, e in ipairs(list) do
          if e.type == "battery-equipment" then
            n = n + (k == "battery_capacity" and e.max_energy or e.energy)
          end
        end
        return n
      elseif k == "inventory_bonus" then
        return 0
      end
      error("LuaEquipmentGrid doesn't contain key " .. tostring(k), 2)
    end,
    __newindex = function(_, k, v)
      assert(k == "inhibit_movement_bonus", "LuaEquipmentGrid: can't write " .. tostring(k))
      inhibit = v
    end,
  })
  F.grids[grid] = true
  return grid
end

-- To Lua's type() a LuaObject is "userdata" since 2.0.7 (changelog), a table here: code that asks for a table passes
-- here and fails in the game. The dictionaries and objects in F.userdata answer as the game's do. Only prototypes.tile (history.lua
-- took it for no list at all) and power armour's grid so far: for all the others the stand-in still differs.
F.userdata = setmetatable({}, { __mode = "k" })
F.userdata[tile_protos] = true
do
  local lua_type = type
  function type(v)
    local t = lua_type(v)
    if t == "table" and F.userdata[v] then
      return "userdata"
    end
    return t
  end
end

-- An armour's grid prototype is a LuaObject too (the game's power armour: 6x8).
item_protos["power-armor"].equipment_grid = strict("LuaEquipmentGridPrototype", { width = 6, height = 8 })
F.userdata[item_protos["power-armor"].equipment_grid] = true

function F.raise(name, data)
  return raise(name, data)
end

function F.take_sent()
  local out = F.sent
  F.sent = {}
  return out
end
