-- Factorio's permission groups for those who play through Zenith (docs/RUNNING.md "Permission groups"). The game checks a
-- player's own input actions; what the bridge does for a client goes round that check, so session.lua's dispatch asks here
-- first. ACTION_OF says which of defines.input_action a command stands for. Nothing is remembered between commands: the
-- group is read from the game for each one, so every peer answers the same, whenever it joined.
--
-- A rule is
--   "a|b"          one action, by any of its names: gestures of the same effect, one allowed is enough;
--   { "a|b", "c" } several things at once: each must be allowed;
--   by_field(map)  each field present in the message adds its action(s);
--   choose(can, fn)  fn(msg) gives one of the above, or nil for free; `can` lists every action it may name.
-- A command in neither ACTION_OF nor FREE goes through and is logged; bridge test 99_permissions fails for it.

local barrier = require("scripts.barrier")
local circuit_settings = require("scripts.circuit_settings")
local mod_gui = require("scripts.mod_gui")
local perf = require("scripts.perf")
local puppet = require("scripts.puppet")
local takeover = require("scripts.takeover")
local transport = require("scripts.transport")
local trains = require("scripts.trains")

local M = {}

local MAX_NAMES = 8  -- actions named in one refusal
local SAY_AGAIN = 30 -- a held button comes every 9 ticks: silent for this long after the last refusal of the same command

---------------------------------------------------------------------------------------------
-- The rules

local function choose(can, fn)
  return { can = can, of = fn }
end

local function as_list(v)
  return type(v) == "table" and v or { v }
end

local function by_field(map)
  local fields, can = {}, {}
  for field, actions in pairs(map) do
    fields[#fields + 1] = field
    for _, a in ipairs(as_list(actions)) do
      can[#can + 1] = a
    end
  end
  table.sort(fields)
  return choose(can, function(m)
    local need, had = {}, {}
    for _, field in ipairs(fields) do
      if m[field] ~= nil then
        for _, a in ipairs(as_list(map[field])) do
          if not had[a] then
            had[a] = true
            need[#need + 1] = a
          end
        end
      end
    end
    return need
  end)
end

-- As the handlers read a whole number.
local function int(v, default)
  return math.floor(tonumber(v) or default or 0)
end

local ITEMS = "cursor_transfer|cursor_split|stack_transfer|stack_split|inventory_transfer|inventory_split"
local CIRCUIT_MODE = "set_circuit_mode_of_operation|set_behavior_mode"
-- (The client sends the whole schedule, so what it changes can't be told apart.)
local SCHEDULE = { "add_train_station", "remove_train_station", "change_train_wait_condition|change_train_wait_condition_data" }

-- set_cc: by the kind circuit_settings.lua gives each field.
local FIELD_ACTION = {
  c = "set_circuit_condition", s = "set_signal", b = CIRCUIT_MODE,
  input_networks = "set_control_behavior_input_networks", output_networks = "set_control_behavior_output_networks",
  connect_to_logistic_network = "switch_connect_to_logistic_network",
}
local field_actions = {}
for _, list in pairs(circuit_settings.FIELDS) do
  for _, f in ipairs(list) do
    field_actions[f[1]] = FIELD_ACTION[f[1]] or FIELD_ACTION[f[2]] or CIRCUIT_MODE
  end
end
field_actions.input_networks = FIELD_ACTION.input_networks
field_actions.output_networks = FIELD_ACTION.output_networks

-- set_cb: the window sends the combinator's whole settings and the bridge writes them all, what the message leaves out too.
local COMBINATOR = {
  ["constant-combinator"] = { "set_logistic_filter_item", "switch_constant_combinator_state", "add_logistic_section",
    "remove_logistic_section", "set_logistic_section_active", "change_logistic_point_group" },
  ["arithmetic-combinator"] = { "change_arithmetic_combinator_parameters" },
  ["selector-combinator"] = { "change_selector_combinator_parameters" },
  ["decider-combinator"] = { "modify_decider_combinator_condition", "add_decider_combinator_condition",
    "remove_decider_combinator_condition", "modify_decider_combinator_output", "add_decider_combinator_output",
    "remove_decider_combinator_output", "modify_decider_combinator_else_output", "add_decider_combinator_else_output",
    "remove_decider_combinator_else_output" },
}
local ANY_COMBINATOR = {}
for _, kind in ipairs({ "constant-combinator", "arithmetic-combinator", "selector-combinator", "decider-combinator" }) do
  for _, a in ipairs(COMBINATOR[kind]) do
    ANY_COMBINATOR[#ANY_COMBINATOR + 1] = a
  end
end

-- The open window's entity's type, a ghost's the building's.
local function open_type()
  local sc = storage.f3d.screen
  local e = sc and sc.entity
  if not (e and e.valid) then
    return nil
  end
  return e.type == "entity-ghost" and e.ghost_type or e.type
end

-- The console commands that change nothing: the rest needs admin_action too.
M.PLAYER_COMMANDS = { version = true, seed = true, time = true, evolution = true, players = true, admins = true, whisper = true,
  w = true, ["f3d-setting"] = true }

function M.changes_nothing(name, first)
  return M.PLAYER_COMMANDS[name or ""] == true or (name == "f3d-debug" and ((first or "") == "" or first == "state"))
end

-- (Marked "unsure": which action Factorio uses isn't known, the entry goes by the effect.)
M.ACTION_OF = {
  -- The character.
  walk = "start_walking", mine = "begin_mining", pickup = "change_picking_state", repair = "start_repair",
  shoot = "change_shooting_state", gun = "select_next_valid_gun", enter = "toggle_driving",
  craft = "craft", cancel_craft = "cancel_craft", drop = "drop_item", throw = "use_item", set_char_color = "set_player_color",
  -- (`rd` drives a locomotive from afar: it also takes the driver's seat and the train out of automatic.)
  drive = choose({ "change_riding_state", "change_heading_riding_state|change_riding_state", "toggle_driving", "set_train_stopped" }, function(m)
    local steer = m.hd ~= nil and "change_heading_riding_state|change_riding_state" or "change_riding_state"
    return m.rd ~= nil and { "toggle_driving", "set_train_stopped", steer } or steer
  end),
  -- Building.
  build = "build", rails = "build_rail", tile = "build_terrain", tile_mine = "begin_mining_terrain", blueprint = "build",
  paste = { "activate_paste", "build" }, clip_cycle = "activate_paste", rotate = "rotate_entity", flip = "flip_entity",
  undo = "undo", redo = "redo", paste_settings = "paste_entity_settings", toggle_entity = "toggle_selected_entity",
  unghost = "begin_mining|deconstruct", -- unsure
  decon = choose({ "cancel_deconstruct", "deconstruct" }, function(m)
    -- (planners.lua: with decon_super off, Ctrl+Shift cancels.)
    local cancel = m.cancel == 1 or m.cancel == true or (m.sf == 1 and not perf.on("decon_super"))
    return cancel and "cancel_deconstruct" or "deconstruct"
  end),
  upgrade = choose({ "cancel_upgrade", "upgrade" }, function(m)
    return (m.cancel == 1 or m.cancel == true) and "cancel_upgrade" or "upgrade"
  end),
  copy = choose({ "setup_blueprint|select_blueprint_entities", "copy", "deconstruct" }, function(m)
    if m.bp == 1 then
      return "setup_blueprint|select_blueprint_entities" -- unsure
    end
    return m.cut == 1 and { "copy", "deconstruct" } or "copy"
  end),
  modreq = "fast_entity_transfer|cursor_transfer|stack_transfer", -- unsure
  -- Blueprints, books, planners.
  bp_get = choose({ "import_blueprint_string|import_blueprint|grab_blueprint_record" }, function(m)
    return m.to ~= nil and "import_blueprint_string|import_blueprint|grab_blueprint_record" or nil
  end),
  -- (A slot above 0 holds the blueprint or planner being changed; 0 and the cursor, -1, take a string or a record. Unsure.)
  bp_set = choose({ "setup_blueprint", "import_blueprint_string|import_blueprint|setup_blueprint" }, function(m)
    return int(m.i) > 0 and "setup_blueprint" or "import_blueprint_string|import_blueprint|setup_blueprint"
  end),
  bp_rec = choose({ "grab_blueprint_record" }, function(m)
    return m.to ~= nil and "grab_blueprint_record" or nil
  end),
  bp_del = "destroy_item|destroy_opened_item", bp_page = "cycle_blueprint_book_forwards|cycle_blueprint_book_backwards",
  -- Windows and items.
  open = "open_gui",
  set_recipe = choose({ "reset_assembling_machine", "setup_assembling_machine" }, function(m)
    return tostring(m.recipe or "") == "" and "reset_assembling_machine|setup_assembling_machine" or "setup_assembling_machine"
  end),
  take = ITEMS, put = ITEMS, sort = ITEMS, move = "cursor_transfer|cursor_split",
  xfer = choose({ "stack_transfer", "stack_split", "inventory_transfer", "inventory_split", "send_stack_to_trash", "send_stacks_to_trash" }, function(m)
    local how = ({ half = "stack_split", all = "inventory_transfer", allhalf = "inventory_split" })[m.k] or "stack_transfer"
    if m.trash ~= 1 then
      return how
    end
    local trash = (m.k == "all" or m.k == "allhalf") and "send_stacks_to_trash" or "send_stack_to_trash"
    -- (Only from the character's own slots does `trash` always mean the trash.)
    return (m.from == "main" and m.u == nil) and trash or { trash, how }
  end),
  fast = choose({ "fast_entity_split", "fast_entity_transfer" }, function(m)
    return m.half == 1 and "fast_entity_split" or "fast_entity_transfer"
  end),
  inv_filter = "set_filter", set_bar = "set_inventory_bar",
  filter_paste = "set_filter", -- unsure
  qb_set = "quick_bar_set_slot", qb_sel = "quick_bar_pick_slot", qb_page = "quick_bar_set_selected_page",
  eq_put = "place_equipment", eq_take = "take_equipment", eq_move = { "take_equipment", "place_equipment" },
  eq_toggle = choose({ "toggle_personal_roboport", "toggle_equipment_movement_bonus" }, function(m)
    return m.what == "roboport" and "toggle_personal_roboport" or "toggle_equipment_movement_bonus"
  end),
  -- Buildings' settings.
  set_color = "set_entity_color", set_lamp = "set_lamp_always_on", set_desc = "set_combinator_description",
  set_switch = "switch_power_switch_state", set_pump = "set_pump_fluid_filter", set_collector = "select_asteroid_chunk_slot",
  set_artillery = "toggle_artillery_auto_targeting",
  flush = choose({ "flush_opened_entity_fluid_system", "flush_opened_entity_fluid" }, function(m)
    return m.pipe == 1 and "flush_opened_entity_fluid_system" or "flush_opened_entity_fluid"
  end),
  set_inserter = by_field({ f = "set_filter|select_item_filter" --[[unsure]], m = "switch_inserter_filter_mode_state",
    use = "set_use_inserter_filters", st = "set_inserter_max_stack_size", sp = "set_spoil_priority" }),
  set_loader = by_field({ f = "set_filter|select_item_filter" --[[unsure]], m = "switch_loader_filter_mode" }),
  set_editor_entity = by_field({ inf = "set_infinity_container_filter_item", rm = "set_infinity_container_remove_unfiltered_items",
    ipf = "set_infinity_pipe_filter", link = "set_linked_container_link_i_d", prod = "set_entity_energy_property",
    use = "set_entity_energy_property", buf = "set_entity_energy_property" }),
  set_splitter = by_field({ i = "set_splitter_priority", o = "set_splitter_priority", f = "set_splitter_priority|set_filter" }),
  set_panel = by_field({ text = "edit_display_panel", icon = "edit_display_panel_icon", show = "edit_display_panel_always_show",
    chart = "edit_display_panel_show_in_chart", msgs = "edit_display_panel_parameters|edit_display_panel_single_entry" }),
  set_speaker = by_field({ al = "change_programmable_speaker_alert_parameters",
    vctl = "change_programmable_speaker_circuit_parameters", vsig = "change_programmable_speaker_circuit_parameters",
    inst = "change_programmable_speaker_circuit_parameters", note = "change_programmable_speaker_circuit_parameters",
    pitch = "change_programmable_speaker_circuit_parameters", stop = "change_programmable_speaker_circuit_parameters",
    vol = "change_programmable_speaker_parameters", mode = "change_programmable_speaker_parameters",
    poly = "change_programmable_speaker_parameters" }),
  set_vehicle = by_field({ lbl = "change_entity_label", wo = "set_vehicle_automatic_targeting_parameters",
    wi = "set_vehicle_automatic_targeting_parameters" }),
  set_targets = by_field({ l = "select_entity_slot|set_filter" --[[unsure]], ign = "set_turret_ignore_unlisted" }),
  -- Circuits.
  wire = "wire_dragging", wire_clear = "remove_cables", set_pad = CIRCUIT_MODE,
  set_cc = choose({ FIELD_ACTION.c, FIELD_ACTION.s, CIRCUIT_MODE, FIELD_ACTION.input_networks, FIELD_ACTION.output_networks,
      FIELD_ACTION.connect_to_logistic_network }, function(m)
    local need = {}
    for field, action in pairs(field_actions) do
      if type(m.f) == "table" and m.f[field] ~= nil then
        need[#need + 1] = action
      end
    end
    table.sort(need) -- (pairs: every peer names them in the same order)
    return need
  end),
  set_cb = choose(ANY_COMBINATOR, function() return COMBINATOR[open_type() or ""] or ANY_COMBINATOR end),
  -- Logistics.
  set_requests = "set_logistic_filter_item",
  set_storage_filter = "set_logistic_filter_item|set_filter", -- unsure
  set_chest_logistics = by_field({ tu = "trash_not_requested_items", rb = "set_request_from_buffers",
    on = "toggle_entity_logistic_requests", mv = "toggle_enable_vehicle_logistics_while_moving" }),
  -- (The window sends both switches with everything: only one that changes asks.)
  set_char_requests = choose({ "set_logistic_filter_item", "toggle_personal_logistic_requests", "trash_not_requested_items" },
    function(m)
      local c = puppet.get()
      local ok, on, trash = pcall(function()
        local point = c.get_requester_point()
        return point.enabled, point.trash_not_requested
      end)
      local need = {}
      if m.l ~= nil then
        need[#need + 1] = "set_logistic_filter_item"
      end
      if m.on ~= nil and not (ok and on == (m.on == 1 or m.on == true)) then
        need[#need + 1] = "toggle_personal_logistic_requests"
      end
      if m.trash ~= nil and not (ok and trash == (m.trash == 1 or m.trash == true)) then
        need[#need + 1] = "trash_not_requested_items"
      end
      return need
    end),
  set_section = choose({ "remove_logistic_section", "add_logistic_section", "set_logistic_filter_item", "change_logistic_point_group",
      "set_logistic_section_active" }, function(m)
    if m.del == 1 then
      return "remove_logistic_section"
    end
    local need = {}
    if int(m.i) == 0 then
      need[#need + 1] = "add_logistic_section"
    end
    if m.f ~= nil or m.was ~= nil or m.now ~= nil or m.m ~= nil then -- `m`, the multiplier: unsure
      need[#need + 1] = "set_logistic_filter_item"
    end
    if m.g ~= nil then
      need[#need + 1] = "change_logistic_point_group"
    end
    if m.on ~= nil then
      need[#need + 1] = "set_logistic_section_active"
    end
    return need
  end),
  set_lnet_name = "set_logistic_network_name",
  -- Trains, and platforms: Factorio has no schedule actions of a platform's own.
  set_schedule = choose({ SCHEDULE[1], SCHEDULE[2], SCHEDULE[3], "set_schedule_record_allow_unloading" }, function()
    -- (A hub's records also say whether to unload.)
    return open_type() == "space-platform-hub" and { SCHEDULE[1], SCHEDULE[2], SCHEDULE[3], "set_schedule_record_allow_unloading" }
      or SCHEDULE
  end),
  set_interrupts = { "add_train_interrupt", "edit_interrupt", "remove_train_interrupt" }, rename_interrupt = "rename_interrupt",
  train_go = "go_to_train_station", train_temp = { "add_train_station", "go_to_train_station" },
  train_add_stop = "add_train_station", -- (its `waits` are the window's defaults for a new stop)
  train_station = "change_train_station",
  train_mode = by_field({ auto = "set_train_stopped", ctc = "set_copy_color_from_train_stop" }), train_mode_id = "set_train_stopped",
  plat_pause = "set_train_stopped", set_train_group = "change_train_name", -- both unsure
  couple = choose({ "connect_rolling_stock", "disconnect_rolling_stock" }, function(m)
    return tonumber(m.c) == 1 and "connect_rolling_stock" or "disconnect_rolling_stock"
  end),
  set_stop = choose({ "change_train_stop_station", "set_trains_limit", "set_train_stop_priority", CIRCUIT_MODE, FIELD_ACTION.c,
      FIELD_ACTION.s }, function(m)
    local need = {}
    if m.name ~= nil then
      need[#need + 1] = "change_train_stop_station"
    end
    if m.limit ~= nil then
      need[#need + 1] = "set_trains_limit"
    end
    if m.pri ~= nil then
      need[#need + 1] = "set_train_stop_priority"
    end
    if type(m.cb) == "table" then
      local mode, signal = false, false
      for key in pairs(m.cb) do
        signal = signal or trains.STOP_SIGNALS[key] ~= nil
        mode = mode or (key ~= "cond" and not trains.STOP_SIGNALS[key])
      end
      if mode then
        need[#need + 1] = CIRCUIT_MODE
      end
      if signal then
        need[#need + 1] = FIELD_ACTION.s
      end
      if m.cb.cond ~= nil then
        need[#need + 1] = FIELD_ACTION.c
      end
    end
    return need
  end),
  spider_go = "send_spidertron",
  -- Rockets and platforms.
  silo_launch = "launch_rocket", ride = "travel_to_space_platform", land = "land_at_planet",
  -- (From a silo's window the starter pack is launched at once.)
  plat_new = choose({ "create_space_platform", "launch_rocket" }, function(m)
    return m.u ~= nil and { "create_space_platform", "launch_rocket" } or "create_space_platform"
  end),
  plat_board = choose({ "land_at_planet", "travel_to_space_platform" }, function(m)
    return int(m.i) == 0 and "land_at_planet" or "travel_to_space_platform"
  end),
  plat_del = choose({ "delete_space_platform", "cancel_delete_space_platform" }, function(m)
    return m.c == 1 and "cancel_delete_space_platform" or "delete_space_platform"
  end),
  plat_name = "rename_space_platform",
  set_silo = "set_rocket_silo_send_to_orbit_automated_mode",
  set_hub = by_field({ prov = "providing_to_other_platforms", reqc = "request_missing_construction_materials",
    pa = "set_train_stopped" --[[unsure]] }),
  -- Research, the map, chat, mods' windows.
  research = "start_research", research_cancel = "cancel_research", research_move = "move_research",
  tag_add = "edit_custom_tag", tag_move = "edit_custom_tag", tag_del = "delete_custom_tag", view = "remote_view_surface",
  chat = "write_to_console",
  cmd = choose({ "write_to_console", "cheat", "toggle_map_editor", "admin_action" }, function(m)
    -- (The line's words as console.lua reads them; every other command, a new one too, is an admin's.)
    local text = tostring(m.text or ""):gsub("^%s*/?", "")
    local name, first = text:match("(%S+)%s*(%S*)")
    if M.changes_nothing(name, first) then
      return "write_to_console"
    end
    local need = { "write_to_console", "admin_action" }
    if name == "cheat" then
      need[3] = "cheat"
    elseif name == "editor" then
      need[3] = "toggle_map_editor"
    end
    return need
  end),
  mpress = "gui_click",
  mset = choose({ "gui_text_changed", "gui_checked_state_changed", "gui_selection_state_changed", "gui_value_changed",
    "gui_switch_state_changed", "gui_elem_changed" }, function(m)
    local event = mod_gui.event_of(m)
    return event and event:gsub("^on_", "") or nil
  end),
}

-- Commands no group is asked about.
M.FREE = {}
for _, t in ipairs({
  -- The connection, the streams, the client's own settings.
  "hello", "bye", "mux", "sub", "focus", "resync", "nack", "rate", "budget", "ups", "photo", "gfx", "bfar", "bfr", "bre", "gre", "lod_sub",
  "alt", "altc", "close", "mine_stop", "pickup_stop",
  -- What only reads.
  "map", "msearch", "alov", "mtr", "mrp", "lpad", "rpatch", "rblk", "pick", "hinfo", "pin_q", "spider_q", "smap", "stats", "bonuses", "perms", "pedia",
  "pedia_index", "pedia_locked", "sig_index", "lg_info", "lnets", "lnet", "lnet_find", "trains_list", "stations_list", "train_path", "train_access", "bp_lib",
  "filter_copy", "clip_get", "wfacts",
  -- Factorio has no action for it.
  "respawn",
  -- The add-on's own mod decides: remote.call("zenith", "allows", ...).
  "ext",
}) do
  M.FREE[t] = true
end

-- Commands whose `si` names the surface they act on: another than the character's is the remote view's. (The second line:
-- planning on the 2D map, session.lua MAP_OK.)
local BY_SURFACE = { open = true, unghost = true, tag_add = true, tag_move = true, tag_del = true, couple = true, drive = true, throw = true,
  build = true, blueprint = true, decon = true, upgrade = true, copy = true, paste = true, tile = true, rails = true }

-- What only ends something always passes, or a character would walk on for the rest of its hold.
local STOP = {
  walk = function(m) return m.a == nil and (tonumber(m.d) or 0) < 0 end,
  shoot = function(m) return (tonumber(m.m) or -1) < 0 end,
  repair = function(m) return m.x == nil or m.y == nil end,
  drive = function(m)
    if m.rd ~= nil then
      return int(m.rd, -1) == 0
    end
    return m.hd == nil and int(m.a) == 0 and int(m.s) == 0
  end,
  view = function(m) return int(m.si) <= 0 end,
}

---------------------------------------------------------------------------------------------
-- Asking the game

local ids = {}    -- action name -> its defines.input_action value, false for one this Factorio doesn't have
local logged = {} -- (only gates log lines)

local function log_once(key, text)
  if not logged[key] then
    logged[key] = true
    log("[Zenith] permissions: " .. text)
  end
end

local function action_id(name)
  local id = ids[name]
  if id == nil then
    local ok, v = pcall(function() return defines.input_action[name] end)
    id = ok and v or false
    ids[name] = id
    if not id then
      log_once(name, "this Factorio has no input action " .. name .. ": it counts as allowed")
    end
  end
  return id
end

-- The player the served client's character is, stands in for, or was before it died; nil for the bridge's own.
local function played()
  local c = puppet.get()
  return c and puppet.player_of(c) or puppet.held_for() or puppet.owner()
end
M.played = played

-- (The Default group is number 0: it can be renamed.)
local function group_of(p)
  return p and p.permission_group or game.permissions.get_group(0)
end

-- The groups that must all allow a command: the played player's, and that of the player whose machine the packet came in
-- on, who may not get more rights by playing another character. What comes in on the server itself (0) comes from nobody
-- the game knows: Default must allow it too, unless the server's owner picked the player by name.
local function groups(from_player)
  local p = played()
  local out = { group_of(p) }
  from_player = from_player or 0
  if p and p.index ~= from_player then
    if from_player > 0 then
      out[2] = group_of(game.get_player(from_player))
    elseif game.is_multiplayer() and not takeover.picked(storage.f3d, p) then
      out[2] = group_of(nil)
    end
  elseif not p and from_player > 0 then
    out[2] = group_of(game.get_player(from_player))
  end
  return out
end

-- Whether who plays the served client has an admin's rights. That is the player played, not where the packet came in: on a
-- server every Zenith's may come in on the server itself (0). A packet from a player's own machine needs that player to be
-- an admin as well. The bridge's own character is nobody, so not one, unless that machine's player is, or the server's owner
-- picked it (/f3d-player none in Factorio or over RCON). An admin picked in a Zenith's own console is only that client's word.
-- A client of the relay is none (session.lua's hello: `rl`): nobody has asked there who they are.
function M.is_admin(from_player)
  if not game.is_multiplayer() then
    return true
  end
  local client = storage.f3d.client
  if client and client.rl then
    return false
  end
  from_player = tonumber(from_player) or 0
  if from_player > 0 then
    local sender = game.get_player(from_player)
    if not (sender and sender.admin) then
      return false
    end
  end
  local p = played()
  if p then
    return p.admin == true and (from_player > 0 or not takeover.client_picked(storage.f3d, p))
  end
  return from_player > 0 or takeover.none_picked(storage.f3d)
end

-- Whether `group` allows one of the names in "a|b" (true when this Factorio has none of them).
local function allows(group, names)
  local known = false
  for name in names:gmatch("[^|]+") do
    local id = action_id(name)
    if id then
      known = true
      if group.allows_action(id) then
        return true
      end
    end
  end
  return not known
end

local function enforced()
  return settings.global["f3d-enforce-permissions"].value
end

local forbidden -- below

local function check(msg, from_player)
  local rule = M.ACTION_OF[msg.t]
  if not rule then
    log_once("cmd " .. msg.t, "no rule for the command '" .. msg.t .. "': it is allowed")
    return nil
  end
  local stops = STOP[msg.t]
  if stops and stops(msg) then
    return nil
  end
  local need = rule
  if type(rule) == "table" and rule.of then
    need = rule.of(msg)
  end
  need = as_list(need)
  local si = BY_SURFACE[msg.t] and int(msg.si) or 0
  if si > 0 then
    local c = puppet.get()
    if not (c and c.surface.index == si) then
      local more = { "remote_view_surface" }
      for _, actions in ipairs(need) do
        more[#more + 1] = actions
      end
      need = more
    end
  end
  if #need == 0 then
    return nil
  end
  return forbidden(need, from_player)
end

function forbidden(need, from_player)
  local names, had, of = {}, {}, nil
  for _, group in ipairs(groups(from_player)) do
    for _, actions in ipairs(need) do
      if not allows(group, actions) then
        local name = actions:match("^[^|]+")
        if not had[name] and #names < MAX_NAMES then
          had[name] = true
          names[#names + 1] = name
        end
        of = of or group.name
      end
    end
  end
  return #names > 0 and { names = names, group = of } or nil
end

-- What the command isn't allowed: {names = the input actions, group = the group's name}, or nil when it may go on. An error
-- in here lets it go on (barrier.lua logs it): it must never stop play.
function M.refused(msg, from_player)
  if M.FREE[msg.t] or not enforced() then
    return nil
  end
  return barrier.call("permissions", check, msg, from_player)
end

M.ends = {} -- command -> function(msg) that ends what its earlier ones, still allowed, left running (session.lua fills it in)

function M.denied(msg, no)
  local stop = M.ends[msg.t]
  if stop then
    stop(msg)
  end
  local words = {}
  for i, name in ipairs(no.names) do
    words[i] = name:gsub("_", " ")
  end
  local text = string.format("Your permission group \"%s\" doesn't allow this: %s", no.group, table.concat(words, ", "))
  if msg.t == "cmd" then -- (its sender waits for the answer)
    transport.send_reliable_priority({ t = "cmdr", id = int(msg.id), l = { text }, na = 1 })
    return
  end
  local s = storage.f3d
  s.perm_said = s.perm_said or {}
  local last = s.perm_said[msg.t]
  s.perm_said[msg.t] = game.tick
  if not last or game.tick - last > SAY_AGAIN or game.tick < last then
    transport.send_now({ t = "msg", text = text, s = "cannot_build", rf = 1, pm = no.names })
  end
end

-- For what shows only while a command runs, or lasts after it: whether every action of `need` is allowed. If not, it is
-- said and ended as for the command `t`. Asked as its commands are: by the machine the client's hello came from (kept in
-- `storage`, so every peer answers the same from on_tick; a save without it: the server itself).
function M.ask(t, need)
  local client = storage.f3d.client
  local no = enforced() and barrier.call("permissions", forbidden, need, client and client.pm or 0)
  if no then
    M.denied({ t = t }, no)
  end
  return not no
end

-- What stays open without a command of its own (another surface's view, a building's window) is asked about again now and
-- then (session.tick): the group may have changed.
local RECHECK = 60
function M.tick()
  local s = storage.f3d
  if game.tick % RECHECK ~= 51 or not (s.view_si or s.screen) or not enforced() then
    return
  end
  if s.view_si then
    M.ask("view", { M.ACTION_OF.view })
  end
  local e = s.screen and s.screen.entity
  if e and e.valid then
    local c = puppet.get()
    M.ask("open", { M.ACTION_OF.open, c and e.surface ~= c.surface and M.ACTION_OF.view or nil })
  end
end

-- For the `perms` answer: the name of the served client's player's group, and whether groups are enforced (1 / 0).
function M.mine()
  local ok, name = pcall(function() return group_of(played()).name end)
  return ok and name or "", enforced() and 1 or 0
end

-- remote.call("zenith", "allows", ...): whether the served client's player may do `action` (a defines.input_action name);
-- `machine`, optional: the player whose machine asked (on_message's).
function M.allows(action, machine)
  if type(action) ~= "string" or not action_id(action) then
    error("no input action " .. tostring(action))
  end
  if not enforced() then
    return true
  end
  for _, group in ipairs(groups(tonumber(machine))) do
    if not allows(group, action) then
      return false
    end
  end
  return true
end

return M
