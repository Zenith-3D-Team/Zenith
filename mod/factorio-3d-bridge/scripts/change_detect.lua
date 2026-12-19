-- Shared circuit, geometry, and research change classification helpers (`/f3d-perf circuit_ev_034`,
-- Experimental, default off).
--
-- Persist the bounded settings_sigs cache in `storage.f3d_cd_sigs` (mutated only from events)
-- so MP hot-join and save/load remain bit-for-bit deterministic across peers.
-- Resolves `obs_cache` lazily to avoid a circular require with `tracker` -> `obs_cache` -> `tracker`.

local perf = require("scripts.perf")

local M = {}

M.counts = {
  paste_noop_skipped = 0,
  geom_dedup_skipped = 0,
}

local function obs034()
  local f = perf.F
  return f ~= nil and f.opt_034_master == true and f.obs_cache_034 == true
end

local function read_field(obj, key)
  return obj[key]
end

local function call_get_cb(entity)
  return entity.get_control_behavior()
end

local function call_signals_changed(entity, connector_id, last_tick)
  return entity.get_signals_changed(connector_id, last_tick)
end

-- Per-class Factorio 2.1 control behavior field layouts: only fields valid on that class are probed so
-- strict userdata / mock metatables never error on fields belonging to another subclass.
local SPEC_GENERIC_ON_OFF = {
  logistic = true,
  active = { "circuit_enable_disable" },
  read = {},
}
local SPEC_TRANSPORT_BELT = {
  logistic = true,
  active = { "circuit_enable_disable" },
  read = { "read_contents" },
}
local SPEC_SPLITTER = {
  logistic = false,
  active = { "set_input_side", "set_output_side", "set_filter" },
  read = {},
}
local SPEC_INSERTER = {
  logistic = true,
  active = { "circuit_enable_disable", "circuit_set_filters", "circuit_set_stack_size" },
  read = { "circuit_read_hand_contents" },
}
local SPEC_ASSEMBLER = {
  logistic = true,
  active = { "circuit_enable_disable", "circuit_set_recipe" },
  read = {
    "circuit_read_contents", "circuit_read_ingredients", "circuit_read_recipe_finished",
    "circuit_read_working", "read_fuel",
  },
}
local SPEC_FURNACE = {
  logistic = true,
  active = { "circuit_enable_disable" },
  read = {
    "circuit_read_contents", "circuit_read_ingredients", "circuit_read_recipe_finished",
    "circuit_read_working", "read_fuel",
  },
}
local SPEC_LOADER = {
  logistic = true,
  active = { "circuit_enable_disable", "circuit_set_filters" },
  read = { "circuit_read_transfers" },
}
local SPEC_MINING_DRILL = {
  logistic = true,
  active = { "circuit_enable_disable" },
  read = { "circuit_read_resources" },
}
local SPEC_LAMP = {
  logistic = true,
  active = { "circuit_enable_disable", "use_colors" },
  read = {},
}
local SPEC_PUMP = {
  logistic = true,
  active = { "circuit_enable_disable", "set_filter" },
  read = {},
}
local SPEC_TRAIN_STOP = {
  logistic = true,
  active = { "circuit_enable_disable", "send_to_train", "set_trains_limit", "set_priority" },
  read = { "read_from_train", "read_stopped_train", "read_trains_count" },
}
local SPEC_TURRET = {
  logistic = true,
  active = { "circuit_enable_disable", "set_priority_list", "set_ignore_unlisted_targets" },
  read = { "read_ammo" },
}
local SPEC_ARTILLERY_TURRET = {
  logistic = true,
  active = { "circuit_enable_disable" },
  read = { "read_ammo" },
}
local SPEC_BOILER = {
  logistic = true,
  active = { "circuit_enable_disable" },
  read = { "read_fuel" },
}
local SPEC_AG_TOWER = {
  logistic = true,
  active = { "circuit_enable_disable", "enable_planting_condition", "enable_harvesting_condition" },
  read = { "read_contents" },
}
local SPEC_ASTEROID_COLLECTOR = {
  logistic = true,
  active = { "circuit_enable_disable", "set_filter" },
  read = { "read_content", "include_hands" },
}
local SPEC_CONTAINER = {
  logistic = false,
  active = {},
  read = { "read_contents", "read_empty_slots" },
}
local SPEC_LOGISTIC_CONTAINER = {
  logistic = false,
  active = { "set_requests", "circuit_condition_enabled" },
  read = { "read_contents", "read_empty_slots" },
}
local SPEC_CARGO_LANDING_PAD = {
  logistic = false,
  active = { "set_requests" },
  read = { "read_contents", "read_empty_slots" },
}
local SPEC_SPACE_PLATFORM_HUB = {
  logistic = false,
  active = { "set_requests", "send_to_platform" },
  read = {
    "read_contents", "read_moving_from", "read_moving_to",
    "read_speed", "read_damage_taken", "read_empty_slots",
  },
}
local SPEC_LAB = {
  logistic = false,
  active = { "set_research" },
  read = { "read_contents", "read_fuel", "read_research_cost", "read_technology_level" },
}
local SPEC_WALL = {
  logistic = false,
  active = { "open_gate" },
  read = { "read_sensor" },
}
local SPEC_RAIL_SIGNAL = {
  logistic = false,
  active = { "close_signal" },
  read = { "read_signal" },
}
local SPEC_ACCUMULATOR = { logistic = false, active = {}, read = { "read_charge" } }
local SPEC_HEAT_PIPE = { logistic = false, active = {}, read = { "read_temperature" } }
local SPEC_REACTOR = { logistic = false, active = {}, read = { "read_fuel", "read_temperature" } }
local SPEC_ROBOPORT = { logistic = false, active = {}, read = { "read_logistics", "read_robot_stats" } }
local SPEC_ROCKET_SILO = {
  logistic = false,
  active = {},
  read = { "read_launched" },
  read_mode_field = "read_mode",
}
local SPEC_SINGLE_FLUID_BOX = {
  logistic = false,
  active = {},
  read = { "read_temperature" },
  read_mode_field = "circuit_exclusive_mode_of_operation",
}
local SPEC_ALWAYS_CIRCUIT = { always_circuit = true }

local SPEC_BY_OBJ = {
  LuaGenericOnOffControlBehavior = SPEC_GENERIC_ON_OFF,
  LuaPowerSwitchControlBehavior = SPEC_GENERIC_ON_OFF,
  LuaLandMineControlBehavior = SPEC_GENERIC_ON_OFF,
  LuaTransportBeltControlBehavior = SPEC_TRANSPORT_BELT,
  LuaSplitterControlBehavior = SPEC_SPLITTER,
  LuaInserterControlBehavior = SPEC_INSERTER,
  LuaAssemblingMachineControlBehavior = SPEC_ASSEMBLER,
  LuaFurnaceControlBehavior = SPEC_FURNACE,
  LuaLoaderControlBehavior = SPEC_LOADER,
  LuaMiningDrillControlBehavior = SPEC_MINING_DRILL,
  LuaLampControlBehavior = SPEC_LAMP,
  LuaPumpControlBehavior = SPEC_PUMP,
  LuaTrainStopControlBehavior = SPEC_TRAIN_STOP,
  LuaTurretControlBehavior = SPEC_TURRET,
  LuaArtilleryTurretControlBehavior = SPEC_ARTILLERY_TURRET,
  LuaBoilerControlBehavior = SPEC_BOILER,
  LuaAgriculturalTowerControlBehavior = SPEC_AG_TOWER,
  LuaAsteroidCollectorControlBehavior = SPEC_ASTEROID_COLLECTOR,
  LuaContainerControlBehavior = SPEC_CONTAINER,
  LuaProxyContainerControlBehavior = SPEC_CONTAINER,
  LuaLogisticContainerControlBehavior = SPEC_LOGISTIC_CONTAINER,
  LuaCargoLandingPadControlBehavior = SPEC_CARGO_LANDING_PAD,
  LuaSpacePlatformHubControlBehavior = SPEC_SPACE_PLATFORM_HUB,
  LuaLabControlBehavior = SPEC_LAB,
  LuaWallControlBehavior = SPEC_WALL,
  LuaRailSignalBaseControlBehavior = SPEC_RAIL_SIGNAL,
  LuaAccumulatorControlBehavior = SPEC_ACCUMULATOR,
  LuaHeatPipeControlBehavior = SPEC_HEAT_PIPE,
  LuaReactorControlBehavior = SPEC_REACTOR,
  LuaRoboportControlBehavior = SPEC_ROBOPORT,
  LuaRocketSiloControlBehavior = SPEC_ROCKET_SILO,
  LuaSingleFluidBoxControlBehavior = SPEC_SINGLE_FLUID_BOX,
  LuaArithmeticCombinatorControlBehavior = SPEC_ALWAYS_CIRCUIT,
  LuaDeciderCombinatorControlBehavior = SPEC_ALWAYS_CIRCUIT,
  LuaSelectorCombinatorControlBehavior = SPEC_ALWAYS_CIRCUIT,
  LuaConstantCombinatorControlBehavior = SPEC_ALWAYS_CIRCUIT,
  LuaProgrammableSpeakerControlBehavior = SPEC_ALWAYS_CIRCUIT,
  LuaDisplayPanelControlBehavior = SPEC_ALWAYS_CIRCUIT,
  LuaRadarControlBehavior = SPEC_ALWAYS_CIRCUIT,
}

local SPEC_BY_TYPE_NAME = {
  generic_on_off = SPEC_GENERIC_ON_OFF,
  land_mine = SPEC_GENERIC_ON_OFF,
  transport_belt = SPEC_TRANSPORT_BELT,
  splitter = SPEC_SPLITTER,
  inserter = SPEC_INSERTER,
  assembling_machine = SPEC_ASSEMBLER,
  furnace = SPEC_FURNACE,
  loader = SPEC_LOADER,
  mining_drill = SPEC_MINING_DRILL,
  lamp = SPEC_LAMP,
  pump = SPEC_PUMP,
  train_stop = SPEC_TRAIN_STOP,
  turret = SPEC_TURRET,
  artillery_turret = SPEC_ARTILLERY_TURRET,
  boiler = SPEC_BOILER,
  agricultural_tower = SPEC_AG_TOWER,
  asteroid_collector = SPEC_ASTEROID_COLLECTOR,
  container = SPEC_CONTAINER,
  proxy_container = SPEC_CONTAINER,
  logistic_container = SPEC_LOGISTIC_CONTAINER,
  cargo_landing_pad = SPEC_CARGO_LANDING_PAD,
  space_platform_hub = SPEC_SPACE_PLATFORM_HUB,
  lab = SPEC_LAB,
  wall = SPEC_WALL,
  rail_signal = SPEC_RAIL_SIGNAL,
  rail_chain_signal = SPEC_RAIL_SIGNAL,
  accumulator = SPEC_ACCUMULATOR,
  heat_pipe = SPEC_HEAT_PIPE,
  reactor = SPEC_REACTOR,
  roboport = SPEC_ROBOPORT,
  rocket_silo = SPEC_ROCKET_SILO,
  single_fluid_box = SPEC_SINGLE_FLUID_BOX,
  arithmetic_combinator = SPEC_ALWAYS_CIRCUIT,
  decider_combinator = SPEC_ALWAYS_CIRCUIT,
  selector_combinator = SPEC_ALWAYS_CIRCUIT,
  constant_combinator = SPEC_ALWAYS_CIRCUIT,
  programmable_speaker = SPEC_ALWAYS_CIRCUIT,
  display_panel = SPEC_ALWAYS_CIRCUIT,
  radar = SPEC_ALWAYS_CIRCUIT,
}

local SPEC_BY_ETYPE = {
  ["transport-belt"] = SPEC_TRANSPORT_BELT,
  splitter = SPEC_SPLITTER,
  ["lane-splitter"] = SPEC_SPLITTER,
  inserter = SPEC_INSERTER,
  ["assembling-machine"] = SPEC_ASSEMBLER,
  furnace = SPEC_FURNACE,
  loader = SPEC_LOADER,
  ["loader-1x1"] = SPEC_LOADER,
  ["mining-drill"] = SPEC_MINING_DRILL,
  lamp = SPEC_LAMP,
  pump = SPEC_PUMP,
  ["power-switch"] = SPEC_GENERIC_ON_OFF,
  ["land-mine"] = SPEC_GENERIC_ON_OFF,
  ["train-stop"] = SPEC_TRAIN_STOP,
  ["ammo-turret"] = SPEC_TURRET,
  ["electric-turret"] = SPEC_TURRET,
  ["fluid-turret"] = SPEC_TURRET,
  turret = SPEC_TURRET,
  ["artillery-turret"] = SPEC_ARTILLERY_TURRET,
  boiler = SPEC_BOILER,
  ["agricultural-tower"] = SPEC_AG_TOWER,
  ["asteroid-collector"] = SPEC_ASTEROID_COLLECTOR,
  container = SPEC_CONTAINER,
  ["proxy-container"] = SPEC_CONTAINER,
  ["logistic-container"] = SPEC_LOGISTIC_CONTAINER,
  ["cargo-landing-pad"] = SPEC_CARGO_LANDING_PAD,
  ["space-platform-hub"] = SPEC_SPACE_PLATFORM_HUB,
  lab = SPEC_LAB,
  wall = SPEC_WALL,
  gate = SPEC_WALL,
  ["rail-signal"] = SPEC_RAIL_SIGNAL,
  ["rail-chain-signal"] = SPEC_RAIL_SIGNAL,
  accumulator = SPEC_ACCUMULATOR,
  ["heat-pipe"] = SPEC_HEAT_PIPE,
  reactor = SPEC_REACTOR,
  roboport = SPEC_ROBOPORT,
  ["rocket-silo"] = SPEC_ROCKET_SILO,
  ["storage-tank"] = SPEC_SINGLE_FLUID_BOX,
  pipe = SPEC_SINGLE_FLUID_BOX,
  ["pipe-to-ground"] = SPEC_SINGLE_FLUID_BOX,
  ["arithmetic-combinator"] = SPEC_ALWAYS_CIRCUIT,
  ["decider-combinator"] = SPEC_ALWAYS_CIRCUIT,
  ["selector-combinator"] = SPEC_ALWAYS_CIRCUIT,
  ["constant-combinator"] = SPEC_ALWAYS_CIRCUIT,
  ["programmable-speaker"] = SPEC_ALWAYS_CIRCUIT,
  ["display-panel"] = SPEC_ALWAYS_CIRCUIT,
  radar = SPEC_ALWAYS_CIRCUIT,
}

local FALLBACK_ACTIVE_FIELDS = {
  "circuit_enable_disable", "circuit_set_filters", "circuit_set_stack_size", "circuit_set_recipe",
  "set_input_side", "set_output_side", "set_filter", "use_colors", "set_requests",
  "circuit_condition_enabled", "set_research", "send_to_train", "set_trains_limit", "set_priority",
  "open_gate", "close_signal", "enable_planting_condition", "enable_harvesting_condition",
  "set_priority_list", "set_ignore_unlisted_targets", "send_to_platform",
}

local FALLBACK_READ_FIELDS = {
  "read_contents", "circuit_read_contents", "circuit_read_hand_contents", "circuit_read_ingredients",
  "circuit_read_recipe_finished", "circuit_read_working", "circuit_read_resources", "circuit_read_transfers",
  "read_fuel", "read_ammo", "read_charge", "read_temperature", "read_signal", "read_logistics",
  "read_robot_stats", "read_from_train", "read_stopped_train", "read_trains_count", "read_launched",
  "read_empty_slots", "read_sensor", "read_research_cost", "read_technology_level", "read_content",
  "read_moving_from", "read_moving_to", "read_speed", "read_damage_taken", "include_hands",
}

local spec_by_type_id
local function resolve_spec_by_type(tp)
  if not spec_by_type_id then
    spec_by_type_id = {}
    local ok_cb, cb_def = pcall(read_field, defines, "control_behavior")
    local ok_t, types = false, nil
    if ok_cb and type(cb_def) == "table" then
      ok_t, types = pcall(read_field, cb_def, "type")
    end
    if ok_t and type(types) == "table" then
      for name, val in pairs(types) do
        if SPEC_BY_TYPE_NAME[name] then
          spec_by_type_id[val] = SPEC_BY_TYPE_NAME[name]
        end
      end
    end
  end
  return spec_by_type_id[tp]
end

local function lookup_spec(entity, cb)
  local ok_obj, obj_name = pcall(read_field, cb, "object_name")
  if ok_obj and type(obj_name) == "string" then
    if SPEC_BY_OBJ[obj_name] then
      return SPEC_BY_OBJ[obj_name], false
    end
    if obj_name ~= "LuaControlBehavior" then
      return nil, true
    end
  end
  local ok_tp, tp = pcall(read_field, cb, "type")
  if ok_tp and tp ~= nil then
    local spec = resolve_spec_by_type(tp)
    if spec then
      return spec, false
    end
    return nil, true
  end
  local ok_et, et = pcall(read_field, entity, "type")
  if ok_et and type(et) == "string" then
    if et == "entity-ghost" then
      local ok_gt, gt = pcall(read_field, entity, "ghost_type")
      if ok_gt and type(gt) == "string" and SPEC_BY_ETYPE[gt] then
        return SPEC_BY_ETYPE[gt], false
      end
    elseif SPEC_BY_ETYPE[et] then
      return SPEC_BY_ETYPE[et], false
    end
    return nil, true
  end
  return nil, false
end

local function probe_unknown_cb(cb, explicit_unknown)
  local ok_l, conn_l = pcall(read_field, cb, "connect_to_logistic_network")
  if ok_l and conn_l == true then
    return "logistic"
  end
  if explicit_unknown or not ok_l then
    return "circuit"
  end
  for i = 1, #FALLBACK_ACTIVE_FIELDS do
    local ok_a, v_a = pcall(read_field, cb, FALLBACK_ACTIVE_FIELDS[i])
    if not ok_a or v_a == true then
      return "circuit"
    end
  end
  for i = 1, #FALLBACK_READ_FIELDS do
    local ok_r, v_r = pcall(read_field, cb, FALLBACK_READ_FIELDS[i])
    if ok_r and v_r == true then
      return "readonly"
    end
  end
  return "circuit"
end

local function cb_kind_and_cb(entity)
  if entity == nil then
    return "none", nil
  end
  local ok_v, valid = pcall(read_field, entity, "valid")
  if ok_v and valid == false then
    return "none", nil
  end
  local ok_fn, cb_fn = pcall(read_field, entity, "get_control_behavior")
  if not ok_fn or type(cb_fn) ~= "function" then
    return "none", nil
  end
  local ok_cb, cb = pcall(call_get_cb, entity)
  if not ok_cb then
    return "circuit", nil
  end
  if cb == nil then
    return "none", nil
  end
  local spec, explicit_unknown = lookup_spec(entity, cb)
  if not spec then
    return probe_unknown_cb(cb, explicit_unknown), cb
  end
  if spec.always_circuit then
    return "circuit", cb
  end
  if spec.logistic then
    local ok_l, conn_l = pcall(read_field, cb, "connect_to_logistic_network")
    if ok_l and conn_l == true then
      return "logistic", cb
    end
    if not ok_l then
      return "circuit", cb
    end
  end
  local active = spec.active
  for i = 1, #active do
    local ok_a, v_a = pcall(read_field, cb, active[i])
    if not ok_a or v_a == true then
      return "circuit", cb
    end
  end
  local read_fields = spec.read
  for i = 1, #read_fields do
    local ok_r, v_r = pcall(read_field, cb, read_fields[i])
    if ok_r and v_r == true then
      return "readonly", cb
    end
  end
  if spec.read_mode_field then
    local ok_m, mode_v = pcall(read_field, cb, spec.read_mode_field)
    if ok_m and mode_v ~= nil and mode_v ~= 0 and mode_v ~= "none" then
      return "readonly", cb
    end
  end
  return "none", cb
end

-- Classifies an entity's control behavior into "none", "readonly", "circuit", or "logistic".
-- Output-only readers (e.g. read_contents / circuit_read_*) return "readonly"; unknown or
-- erroring control behaviors fall back conservatively to "logistic" or "circuit".
function M.cb_kind(entity)
  local kind = cb_kind_and_cb(entity)
  return kind
end

-- Checks whether signals on relevant circuit connectors changed since `last_tick`.
-- Returns true conservatively for logistic-connected entities, nil/invalid `last_tick`, or any
-- missing/unsupported API error.
function M.signals_changed(entity, last_tick)
  if entity == nil then
    return true
  end
  local ok_v, valid = pcall(read_field, entity, "valid")
  if ok_v and valid == false then
    return true
  end
  if type(last_tick) ~= "number" or last_tick < 0 then
    return true
  end
  local kind, cb = cb_kind_and_cb(entity)
  if kind == "logistic" then
    return true
  end
  local ok_fn, gsc_fn = pcall(read_field, entity, "get_signals_changed")
  if not ok_fn or type(gsc_fn) ~= "function" then
    return true
  end
  local check_red, check_green = true, true
  if cb ~= nil then
    local ok_in, inp = pcall(read_field, cb, "input_networks")
    if ok_in and type(inp) == "table" then
      check_red = inp.red ~= false
      check_green = inp.green ~= false
    end
  end
  if not check_red and not check_green then
    return false
  end
  local ok_ids, wcid = pcall(read_field, defines, "wire_connector_id")
  if not ok_ids or type(wcid) ~= "table" then
    return true
  end
  local saw_bool = false
  if check_red then
    local ok_id, cid = pcall(read_field, wcid, "circuit_red")
    if not ok_id or cid == nil then
      return true
    end
    local ok_c, changed = pcall(call_signals_changed, entity, cid, last_tick)
    if not ok_c then
      return true
    end
    if changed == true then
      return true
    end
    if changed == false then
      saw_bool = true
    end
  end
  if check_green then
    local ok_id, cid = pcall(read_field, wcid, "circuit_green")
    if not ok_id or cid == nil then
      return true
    end
    local ok_c, changed = pcall(call_signals_changed, entity, cid, last_tick)
    if not ok_c then
      return true
    end
    if changed == true then
      return true
    end
    if changed == false then
      saw_bool = true
    end
  end
  if not saw_bool and kind == "circuit" then
    return true
  end
  return false
end

local geom_listeners = {}

function M.register_geom_listener(fn)
  if type(fn) ~= "function" then
    return
  end
  for i = 1, #geom_listeners do
    if geom_listeners[i] == fn then
      return
    end
  end
  geom_listeners[#geom_listeners + 1] = fn
end

local function resolve_obs_cache()
  local oc = package.loaded["scripts.obs_cache"]
  if oc then
    return oc
  end
  local ok, mod = pcall(require, "scripts.obs_cache")
  return ok and mod or nil
end

do
  local geom_tick = -1
  local geom_seen = {}
  local geom_seen_n = 0
  local GEOM_TICK_CAP = 4096

  local function geom_should_run(surface_index, unit, reason, entity)
    local tick = (game and game.tick) or 0
    if geom_tick ~= tick then
      geom_tick = tick
      geom_seen = {}
      geom_seen_n = 0
    end
    local ukey = unit ~= nil and tostring(unit) or (entity ~= nil and tostring(entity) or "nil")
    local k = tostring(surface_index or "") .. "|" .. ukey .. "|" .. tostring(reason or "")
    local tok = (storage and storage.f3d) or false
    local entry = geom_seen[k]
    if entry ~= nil and not entry[tok] then
      entry[tok] = true
      M.counts.geom_dedup_skipped = (M.counts.geom_dedup_skipped or 0) + 1
      return false
    end
    if entry == nil then
      if geom_seen_n >= GEOM_TICK_CAP then
        geom_seen = {}
        geom_seen_n = 0
      end
      geom_seen_n = geom_seen_n + 1
    end
    geom_seen[k] = { [tok] = true }
    return true
  end

  function M.notify_geometry(surface_index, unit, reason, entity)
    if entity ~= nil then
      if unit == nil then
        local ok_u, u = pcall(read_field, entity, "unit_number")
        if ok_u then
          unit = u
        end
      end
      if surface_index == nil then
        local ok_s, s = pcall(read_field, entity, "surface")
        if ok_s and s ~= nil then
          local ok_i, si = pcall(read_field, s, "index")
          if ok_i then
            surface_index = si
          end
        end
      end
    end
    if not geom_should_run(surface_index, unit, reason, entity) then
      return false
    end
    if obs034() then
      local oc = resolve_obs_cache()
      if oc then
        if oc.invalidate_geometry then
          if unit ~= nil then
            pcall(oc.invalidate_geometry, surface_index, unit)
          elseif entity ~= nil then
            pcall(oc.invalidate_geometry, entity)
          end
        elseif oc.invalidate_entity then
          pcall(oc.invalidate_entity, entity or unit, surface_index)
        end
      end
    end
    for i = 1, #geom_listeners do
      geom_listeners[i](surface_index, unit, reason, entity)
    end
    return true
  end
end

do
  local SIG_CACHE_CAP = 16384
  local MAX_SIG_FILTERS = 16
  local fallback_store = { sigs = {}, ring = {}, slot = {}, pos = 0 }
  local pre_paste_tick = {}
  local pre_paste_n = 0
  local paste_wave_tick = -1
  local paste_wave = {}
  local paste_wave_n = 0

  local function sig_store(create)
    if not storage then
      return fallback_store
    end
    local st = storage.f3d_cd_sigs
    if st then
      return st
    end
    if not create then
      return nil
    end
    st = { sigs = {}, ring = {}, slot = {}, pos = 0 }
    storage.f3d_cd_sigs = st
    return st
  end

  function M.reset()
    if storage then
      storage.f3d_cd_sigs = nil
    end
    fallback_store = { sigs = {}, ring = {}, slot = {}, pos = 0 }
    pre_paste_tick = {}
    pre_paste_n = 0
    paste_wave_tick = -1
    paste_wave = {}
    paste_wave_n = 0
  end

  local KNOWN_SIG_TYPES = {
    ["assembling-machine"] = true,
    furnace = true,
    ["rocket-silo"] = true,
    splitter = true,
    ["lane-splitter"] = true,
    inserter = true,
    loader = true,
    ["loader-1x1"] = true,
    ["transport-belt"] = true,
    ["underground-belt"] = true,
    ["linked-belt"] = true,
    ["mining-drill"] = true,
    lamp = true,
    pump = true,
  }

  local CB_EXTRA_MODE_FIELDS = {
    "circuit_mode_of_operation",
    "read_contents_mode",
    "circuit_hand_read_mode",
    "color_mode",
  }

  local CB_SPLITTER_CONDS = {
    "input_side_condition",
    "output_side_condition",
    "filter_condition",
    "input_left_condition",
    "input_right_condition",
    "output_left_condition",
    "output_right_condition",
  }

  local CB_DYNAMIC_FIELDS = {
    circuit_set_recipe = true,
    circuit_set_filters = true,
    set_filter = true,
    set_input_side = true,
    set_output_side = true,
  }

  local LAMP_SIGNALS = { "red_signal", "green_signal", "blue_signal", "rgb_signal" }
  local ASM_SIGNALS = { "circuit_recipe_finished_signal", "circuit_working_signal" }

  local function call_get_recipe(entity)
    return entity.get_recipe()
  end

  local function call_get_filter(entity, i)
    return entity.get_filter(i)
  end

  local function call_get_fluid_filter(entity, i)
    return entity.get_fluid_filter(i)
  end

  local function safe_name(v)
    if v == nil then
      return ""
    end
    if type(v) == "string" then
      return v
    end
    local ok, n = pcall(read_field, v, "name")
    if ok and type(n) == "string" then
      return n
    end
    return tostring(v)
  end

  local function filter_tok(f)
    if f == nil then
      return ""
    end
    if type(f) == "string" then
      return f
    end
    local ok_n, name = pcall(read_field, f, "name")
    local n = ok_n and safe_name(name) or ""
    local ok_q, q = pcall(read_field, f, "quality")
    local qn = ok_q and safe_name(q) or ""
    local ok_c, cmp = pcall(read_field, f, "comparator")
    local cn = (ok_c and type(cmp) == "string") and cmp or ""
    return n .. "@" .. qn .. ":" .. cn
  end

  local function sig_tok(s)
    if s == nil then
      return ""
    end
    local ok_t, st = pcall(read_field, s, "type")
    local ok_n, sn = pcall(read_field, s, "name")
    local ok_q, sq = pcall(read_field, s, "quality")
    return (ok_t and tostring(st or "") or "") .. ":" .. (ok_n and safe_name(sn) or "") .. "@" .. (ok_q and safe_name(sq) or "")
  end

  local function cond_tok(c)
    if c == nil then
      return ""
    end
    local ok_cmp, cmp = pcall(read_field, c, "comparator")
    local ok_con, con = pcall(read_field, c, "constant")
    local ok_s1, s1 = pcall(read_field, c, "first_signal")
    local ok_s2, s2 = pcall(read_field, c, "second_signal")
    return (ok_cmp and tostring(cmp or "") or "") .. ":" .. (ok_con and tostring(con or "") or "")
      .. ":" .. (ok_s1 and sig_tok(s1) or "") .. ":" .. (ok_s2 and sig_tok(s2) or "")
  end

  local function pos_tok(p)
    if p == nil then
      return ""
    end
    local ok_x, x = pcall(read_field, p, "x")
    local ok_y, y = pcall(read_field, p, "y")
    if not ok_x or x == nil then
      ok_x, x = pcall(read_field, p, 1)
    end
    if not ok_y or y == nil then
      ok_y, y = pcall(read_field, p, 2)
    end
    if type(x) == "number" and type(y) == "number" then
      return tostring(math.floor(x * 256 + 0.5)) .. "," .. tostring(math.floor(y * 256 + 0.5))
    end
    return ""
  end

  local function color_tok(c)
    if type(c) ~= "table" then
      return ""
    end
    local r, g, b, a = c.r or c[1], c.g or c[2], c.b or c[3], c.a or c[4]
    if type(r) ~= "number" or type(g) ~= "number" or type(b) ~= "number" then
      return ""
    end
    return tostring(r) .. "," .. tostring(g) .. "," .. tostring(b) .. "," .. tostring(a or 1)
  end

  local function net_tok(n)
    if type(n) ~= "table" then
      return ""
    end
    return (n.red ~= false and "1" or "0") .. (n.green ~= false and "1" or "0")
  end

  local function cb_sig(entity, et)
    local ok_fn, cb_fn = pcall(read_field, entity, "get_control_behavior")
    if not ok_fn or type(cb_fn) ~= "function" then
      return "-", false
    end
    local ok_cb, cb = pcall(call_get_cb, entity)
    if not ok_cb then
      return nil, false
    end
    if cb == nil then
      return "-", false
    end
    local spec, explicit_unknown = lookup_spec(entity, cb)
    if not spec or explicit_unknown or spec.always_circuit then
      return nil, false
    end
    local ok_sc, sc = pcall(read_field, cb, "sections_count")
    if ok_sc and type(sc) == "number" and sc > 0 then
      return nil, false
    end
    local parts = {}
    local ok_en, en = pcall(read_field, cb, "enabled")
    parts[#parts + 1] = (ok_en and en ~= nil) and (en and "1" or "0") or "-"
    if spec.logistic then
      local ok_l, conn_l = pcall(read_field, cb, "connect_to_logistic_network")
      parts[#parts + 1] = (ok_l and conn_l == true) and "1" or "0"
    end
    local dynamic = false
    for i = 1, #spec.active do
      local f = spec.active[i]
      local ok_a, va = pcall(read_field, cb, f)
      local on = ok_a and va == true
      parts[#parts + 1] = on and "1" or "0"
      if on and CB_DYNAMIC_FIELDS[f] then
        dynamic = true
      end
    end
    for i = 1, #spec.read do
      local ok_r, vr = pcall(read_field, cb, spec.read[i])
      parts[#parts + 1] = (ok_r and vr == true) and "1" or "0"
    end
    if spec.read_mode_field then
      local ok_rm, rmg = pcall(read_field, cb, spec.read_mode_field)
      parts[#parts + 1] = ok_rm and tostring(rmg or "") or ""
    end
    for i = 1, #CB_EXTRA_MODE_FIELDS do
      local ok_m, mv = pcall(read_field, cb, CB_EXTRA_MODE_FIELDS[i])
      parts[#parts + 1] = ok_m and tostring(mv or "") or ""
    end
    local ok_cc, cc = pcall(read_field, cb, "circuit_condition")
    parts[#parts + 1] = ok_cc and cond_tok(cc) or ""
    local ok_lc, lc = pcall(read_field, cb, "logistic_condition")
    parts[#parts + 1] = ok_lc and cond_tok(lc) or ""
    local ok_in, inp = pcall(read_field, cb, "input_networks")
    parts[#parts + 1] = ok_in and net_tok(inp) or ""
    local ok_out, outp = pcall(read_field, cb, "output_networks")
    parts[#parts + 1] = ok_out and net_tok(outp) or ""
    if et == "splitter" or et == "lane-splitter" then
      for i = 1, #CB_SPLITTER_CONDS do
        local ok_sc2, scv = pcall(read_field, cb, CB_SPLITTER_CONDS[i])
        parts[#parts + 1] = ok_sc2 and cond_tok(scv) or ""
      end
    elseif et == "inserter" then
      local ok_cs, cs = pcall(read_field, cb, "circuit_stack_control_signal")
      parts[#parts + 1] = ok_cs and sig_tok(cs) or ""
    elseif et == "lamp" then
      for i = 1, #LAMP_SIGNALS do
        local ok_ls, lsv = pcall(read_field, cb, LAMP_SIGNALS[i])
        parts[#parts + 1] = ok_ls and sig_tok(lsv) or ""
      end
    elseif et == "assembling-machine" then
      for i = 1, #ASM_SIGNALS do
        local ok_as, asv = pcall(read_field, cb, ASM_SIGNALS[i])
        parts[#parts + 1] = ok_as and sig_tok(asv) or ""
      end
    end
    return table.concat(parts, ";"), dynamic
  end

  local function append_filters(entity, parts)
    local ok_fc, fcnt = pcall(read_field, entity, "filter_slot_count")
    if ok_fc and type(fcnt) == "number" and fcnt > MAX_SIG_FILTERS then
      return false
    end
    local nflt = (ok_fc and type(fcnt) == "number" and fcnt > 0) and fcnt or 0
    for i = 1, nflt do
      local ok_f, flt = pcall(call_get_filter, entity, i)
      if not ok_f then
        return false
      end
      parts[#parts + 1] = filter_tok(flt)
    end
    return true
  end

  local function sig_inserter(entity, parts)
    local ok_uf, uf = pcall(read_field, entity, "use_filters")
    if not ok_uf then
      return false
    end
    local ok_fm, fm = pcall(read_field, entity, "inserter_filter_mode")
    local ok_ss, ss = pcall(read_field, entity, "inserter_stack_size_override")
    local ok_bs, bs_ov = pcall(read_field, entity, "belt_stack_size_override")
    parts[#parts + 1] = (uf == true) and "1" or "0"
    parts[#parts + 1] = ok_fm and tostring(fm or "") or ""
    parts[#parts + 1] = ok_ss and tostring(ss or "") or ""
    parts[#parts + 1] = ok_bs and tostring(bs_ov or "") or ""
    if not append_filters(entity, parts) then
      return false
    end
    local ok_pp, pp = pcall(read_field, entity, "pickup_position")
    local ok_dp, dp = pcall(read_field, entity, "drop_position")
    parts[#parts + 1] = ok_pp and pos_tok(pp) or ""
    parts[#parts + 1] = ok_dp and pos_tok(dp) or ""
    return true
  end

  local function sig_loader(entity, parts)
    local ok_fm, fm = pcall(read_field, entity, "loader_filter_mode")
    local ok_bs, bs_ov = pcall(read_field, entity, "belt_stack_size_override")
    parts[#parts + 1] = ok_fm and tostring(fm or "") or ""
    parts[#parts + 1] = ok_bs and tostring(bs_ov or "") or ""
    return append_filters(entity, parts)
  end

  local function compute_settings_sig(entity)
    if entity == nil then
      return nil, false
    end
    local ok_v, valid = pcall(read_field, entity, "valid")
    if not ok_v or valid ~= true then
      return nil, false
    end
    local ok_t, et = pcall(read_field, entity, "type")
    if not ok_t or type(et) ~= "string" then
      return nil, false
    end
    if et == "entity-ghost" or et == "tile-ghost" or not KNOWN_SIG_TYPES[et] then
      return nil, false
    end
    local ok_n, name = pcall(read_field, entity, "name")
    local ok_d, dir = pcall(read_field, entity, "direction")
    if not ok_n or type(name) ~= "string" or not ok_d or type(dir) ~= "number" then
      return nil, false
    end
    local ok_ip, ip = pcall(read_field, entity, "insert_plan")
    if ok_ip and type(ip) == "table" and next(ip) ~= nil then
      return nil, false
    end
    local ok_m, mir = pcall(read_field, entity, "mirroring")
    local parts = { et, name, tostring(dir), (ok_m and mir == true) and "1" or "0" }
    if et == "assembling-machine" or et == "rocket-silo" then
      local ok_r, rec, rq = pcall(call_get_recipe, entity)
      if not ok_r then
        return nil, false
      end
      parts[#parts + 1] = rec and safe_name(rec) or ""
      parts[#parts + 1] = rq and safe_name(rq) or ""
      if et == "rocket-silo" then
        local ok_al, al = pcall(read_field, entity, "send_to_orbit_automatically")
        parts[#parts + 1] = (ok_al and al == true) and "1" or "0"
      end
    elseif et == "splitter" or et == "lane-splitter" then
      local ok_sip, sip = pcall(read_field, entity, "splitter_input_priority")
      local ok_sop, sop = pcall(read_field, entity, "splitter_output_priority")
      if et == "splitter" and (not ok_sip or not ok_sop) then
        return nil, false
      end
      local ok_sf, sf = pcall(read_field, entity, "splitter_filter")
      parts[#parts + 1] = ok_sip and tostring(sip or "") or ""
      parts[#parts + 1] = ok_sop and tostring(sop or "") or ""
      parts[#parts + 1] = ok_sf and filter_tok(sf) or ""
    elseif et == "inserter" then
      if not sig_inserter(entity, parts) then
        return nil, false
      end
    elseif et == "loader" or et == "loader-1x1" then
      if not sig_loader(entity, parts) then
        return nil, false
      end
    elseif et == "underground-belt" then
      local ok_bg, bg = pcall(read_field, entity, "belt_to_ground_type")
      parts[#parts + 1] = ok_bg and tostring(bg or "") or ""
    elseif et == "mining-drill" then
      local ok_dp, dp = pcall(read_field, entity, "drop_position")
      parts[#parts + 1] = ok_dp and pos_tok(dp) or ""
    elseif et == "lamp" then
      local ok_ao, ao = pcall(read_field, entity, "always_on")
      local ok_col, col = pcall(read_field, entity, "color")
      parts[#parts + 1] = (ok_ao and ao == true) and "1" or "0"
      parts[#parts + 1] = ok_col and color_tok(col) or ""
    elseif et == "pump" then
      local ok_ff, ff = pcall(call_get_fluid_filter, entity, 1)
      parts[#parts + 1] = ok_ff and filter_tok(ff) or ""
    end
    local cb_s, dynamic = cb_sig(entity, et)
    if cb_s == nil then
      return nil, false
    end
    parts[#parts + 1] = cb_s
    return table.concat(parts, "|"), dynamic
  end

  function M.settings_sig(entity)
    local sig = compute_settings_sig(entity)
    return sig
  end

  function M.get_cached_settings_sig(unit)
    if unit == nil then
      return nil
    end
    local st = sig_store(false)
    return st and st.sigs[unit] or nil
  end

  function M.forget_settings_sig(unit)
    if unit == nil then
      return
    end
    local st = sig_store(false)
    if st then
      local slot = st.slot[unit]
      if slot ~= nil and st.ring[slot] == unit then
        st.ring[slot] = nil
      end
      st.slot[unit] = nil
      st.sigs[unit] = nil
    end
    if pre_paste_tick[unit] ~= nil then
      pre_paste_tick[unit] = nil
      if pre_paste_n > 0 then
        pre_paste_n = pre_paste_n - 1
      end
    end
  end

  function M.set_cached_settings_sig(unit, sig)
    if unit == nil then
      return
    end
    if sig == nil then
      M.forget_settings_sig(unit)
      return
    end
    local st = sig_store(true)
    if st.sigs[unit] ~= nil then
      st.sigs[unit] = sig
      return
    end
    st.pos = (st.pos % SIG_CACHE_CAP) + 1
    local old_u = st.ring[st.pos]
    if old_u ~= nil and st.slot[old_u] == st.pos then
      st.sigs[old_u] = nil
      st.slot[old_u] = nil
    end
    st.ring[st.pos] = unit
    st.slot[unit] = st.pos
    st.sigs[unit] = sig
  end

  function M.update_settings_sig(entity)
    if entity == nil then
      return nil
    end
    local ok_u, u = pcall(read_field, entity, "unit_number")
    if not ok_u or type(u) ~= "number" then
      return nil
    end
    local sig = compute_settings_sig(entity)
    if sig ~= nil then
      M.set_cached_settings_sig(u, sig)
    else
      M.forget_settings_sig(u)
    end
    return sig
  end

  function M.note_pre_paste(entity)
    if entity == nil then
      return
    end
    local ok_u, u = pcall(read_field, entity, "unit_number")
    if not ok_u or type(u) ~= "number" then
      return
    end
    local sig = M.update_settings_sig(entity)
    if sig ~= nil then
      local tick = (game and game.tick) or 0
      if pre_paste_n >= SIG_CACHE_CAP then
        pre_paste_tick = {}
        pre_paste_n = 0
      end
      if pre_paste_tick[u] == nil then
        pre_paste_n = pre_paste_n + 1
      end
      pre_paste_tick[u] = tick
    end
  end

  function M.is_paste_noop(entity, defer_count)
    if entity == nil then
      return false
    end
    local ok_u, u = pcall(read_field, entity, "unit_number")
    if not ok_u or type(u) ~= "number" then
      return false
    end
    local tick = (game and game.tick) or 0
    if paste_wave_tick ~= tick then
      paste_wave_tick = tick
      paste_wave = {}
      paste_wave_n = 0
    end
    local tok = (storage and storage.f3d) or false
    local w = paste_wave[u]
    if w ~= nil and not w.clients[tok] then
      w.clients[tok] = true
      return w.is_noop
    end
    local prior = M.get_cached_settings_sig(u)
    local cur, dynamic = compute_settings_sig(entity)
    local is_noop = (prior ~= nil and cur ~= nil and prior == cur)
      and (not dynamic or pre_paste_tick[u] == tick)
    local counted = false
    if is_noop then
      if not defer_count then
        M.counts.paste_noop_skipped = (M.counts.paste_noop_skipped or 0) + 1
        counted = true
      end
    elseif cur ~= nil then
      M.set_cached_settings_sig(u, cur)
    else
      M.forget_settings_sig(u)
    end
    if w == nil then
      if paste_wave_n >= SIG_CACHE_CAP then
        paste_wave = {}
        paste_wave_n = 0
      end
      paste_wave_n = paste_wave_n + 1
    end
    paste_wave[u] = { is_noop = is_noop, counted = counted, clients = { [tok] = true } }
    return is_noop
  end

  function M.confirm_paste_noop(entity)
    if entity == nil then
      return
    end
    local ok_u, u = pcall(read_field, entity, "unit_number")
    if not ok_u or type(u) ~= "number" then
      return
    end
    local tick = (game and game.tick) or 0
    if paste_wave_tick ~= tick then
      return
    end
    local w = paste_wave[u]
    if w and not w.counted then
      w.counted = true
      M.counts.paste_noop_skipped = (M.counts.paste_noop_skipped or 0) + 1
    end
  end
end

local RESEARCH_RESET_KINDS = {
  force_reset = true,
  technology_effects_reset = true,
  research_cancelled = true,
  cancelled = true,
  reset = true,
  unknown = true,
}

local EFFECT_CATEGORY = {
  ["mining-drill-productivity-bonus"] = "mining_prod",
  ["mining-with-fluid"] = "mining_prod",
  ["inserter-stack-size-bonus"] = "inserter_stack",
  ["bulk-inserter-capacity-bonus"] = "inserter_stack",
  ["belt-stack-size-bonus"] = "belt_stack",
  ["laboratory-speed"] = "craft_speed",
  ["laboratory-productivity"] = "craft_speed",
  ["change-recipe-productivity"] = "craft_speed",
  ["character-crafting-speed"] = "craft_speed",
  ["beacon-distribution"] = "all",
  ["unlock-recipe"] = "none",
  ["unlock-quality"] = "none",
  ["unlock-space-location"] = "none",
  ["unlock-space-platforms"] = "none",
  ["unlock-travel-to-space-platforms"] = "none",
  ["unlock-circuit-network"] = "none",
  ["unlock-logistic-network"] = "none",
  ["ammo-damage"] = "none",
  ["turret-attack"] = "none",
  ["gun-speed"] = "none",
  ["artillery-range"] = "none",
  ["follower-robot-lifetime"] = "none",
  ["maximum-following-robots-count"] = "none",
  ["worker-robot-speed"] = "none",
  ["worker-robot-storage"] = "none",
  ["worker-robot-battery"] = "none",
  ["character-running-speed"] = "none",
  ["character-health-bonus"] = "none",
  ["character-inventory-slots-bonus"] = "none",
  ["character-build-distance"] = "none",
  ["character-item-drop-distance"] = "none",
  ["character-reach-distance"] = "none",
  ["character-resource-reach-distance"] = "none",
  ["character-item-pickup-distance"] = "none",
  ["character-loot-pickup-distance"] = "none",
  ["character-logistic-requests"] = "none",
  ["character-logistic-trash-slots"] = "none",
  ["character-mining-speed"] = "none",
  ["cargo-landing-pad-count"] = "none",
  ["max-cargo-bay-unloading-distance"] = "none",
  ["cliff-deconstruction-enabled"] = "none",
  ["create-ghost-on-entity-death"] = "none",
  ["deconstruction-time-to-live"] = "none",
  ["max-failed-attempts-per-tick-per-construction-queue"] = "none",
  ["max-successful-attempts-per-tick-per-construction-queue"] = "none",
  ["rail-planner-allow-elevated-rails"] = "none",
  ["rail-support-on-deep-oil-ocean"] = "none",
  ["train-braking-force-bonus"] = "none",
  ["vehicle-logistics"] = "none",
  ["give-item"] = "none",
  ["nothing"] = "none",
}

local function read_effects_table(tech)
  local ok_p, proto = pcall(read_field, tech, "prototype")
  if ok_p and proto ~= nil then
    local ok_e, eff = pcall(read_field, proto, "effects")
    if not ok_e or type(eff) ~= "table" then
      return nil
    end
    return eff
  end
  local ok_e, eff = pcall(read_field, tech, "effects")
  if not ok_e or type(eff) ~= "table" then
    return nil
  end
  return eff
end

local function classify_effects(effects)
  local found = nil
  for _, fx in pairs(effects) do
    local et = fx and fx.type
    local cat = type(et) == "string" and EFFECT_CATEGORY[et] or nil
    if cat == nil then
      return "all"
    end
    if cat == "all" then
      return "all"
    end
    if cat ~= "none" then
      if found == nil then
        found = cat
      elseif found ~= cat then
        return "all"
      end
    end
  end
  return found or "none"
end

-- Classifies a technology change into "craft_speed", "mining_prod", "inserter_stack", "belt_stack",
-- "all", or "none". Falls back conservatively to "all" on resets, missing tech, or read errors.
function M.classify_research(tech_or_nil, kind)
  if kind ~= nil and RESEARCH_RESET_KINDS[kind] then
    return "all"
  end
  if tech_or_nil == nil then
    return "all"
  end
  local ok_v, valid = pcall(read_field, tech_or_nil, "valid")
  if ok_v and valid == false then
    return "all"
  end
  local effects = read_effects_table(tech_or_nil)
  if effects == nil then
    return "all"
  end
  local ok_c, cat = pcall(classify_effects, effects)
  if not ok_c or cat == nil then
    return "all"
  end
  return cat
end

return M
