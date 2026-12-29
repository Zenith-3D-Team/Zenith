-- Mods' own shortcut buttons and hotkeys, for the client's shortcut bar and Controls page.
--
-- `mshort`, once at the end of the handshake: what the prototypes say, in parts. Prototypes hold a
-- hotkey's default keys only; the ones a player set are in no API. The base game's own, the built-in
-- mods' and the bridge's aren't listed: the client has those.
-- `mshst`, with a real player: which of the buttons the mod has made available and which are switched on
-- (LuaPlayer.is_shortcut_available, is_shortcut_toggled), when it changed.
--
-- No script can press them: on_lua_shortcut and a custom input's event come only from a real click or key.

local transport = require("scripts.transport")
local perf = require("scripts.perf")
local mod_owners = require("scripts.mod_owners")
local mod_gui = require("scripts.mod_gui")

local M = {}

local OWN = { core = true, base = true, ["space-age"] = true, quality = true, ["elevated-rails"] = true, recycler = true,
  ["factorio-3d-bridge"] = true }
local PART_BYTES = 3000
-- `mshst` is sent unreliably: said again this often.
local INTERVAL, PHASE, REPEAT = 60, 39, 600

local function get(obj, key)
  local ok, v = pcall(function() return obj[key] end)
  if ok then
    return v
  end
  return nil
end

-- The mods' prototypes of a kind ("shortcut", "custom-input"), hidden ones left out, in `order`; a mod's together with `by_mod`.
local function of_mods(kind, list, history, by_mod)
  local out = {}
  for name, proto in pairs(list or {}) do
    local ok, h = pcall(history, kind, name)
    local mod = ok and type(h) == "table" and h.created
    if type(mod) == "string" and not OWN[mod] and not get(proto, "hidden") then
      out[#out + 1] = { name = name, proto = proto, mod = by_mod and mod or "", order = get(proto, "order") or "" }
    end
  end
  table.sort(out, function(a, b)
    if a.mod ~= b.mod then
      return a.mod < b.mod
    elseif a.order ~= b.order then
      return a.order < b.order
    end
    return a.name < b.name
  end)
  return out
end

local function name_of(proto)
  return proto and get(proto, "name") or ""
end

-- Module-local: made from prototypes alone, the same on every peer.
local parts, states

local function build()
  parts, states = {}, {}
  local part, size
  local function add(key, row)
    local b = #helpers.table_to_json(row)
    if not part or size + b > PART_BYTES then
      part, size = { s = {}, hk = {} }, 0
      parts[#parts + 1] = part
    end
    part[key][#part[key] + 1] = row
    size = size + b
  end
  local history = mod_owners.history_fn()
  if history then
    for _, e in ipairs(of_mods("shortcut", get(prototypes, "shortcut"), history)) do
      local p = e.proto
      local toggles = get(p, "toggleable") == true
      local action = get(p, "action") or "lua"
      add("s", { e.name, action, name_of(get(p, "item_to_spawn")), name_of(get(p, "technology_to_unlock")),
        toggles and 1 or 0, get(p, "localised_name") or e.name, get(p, "associated_control_input") or "" })
      -- (is_shortcut_available and is_shortcut_toggled are for a mod's own ones, says the API.)
      if action == "lua" then
        states[#states + 1] = { e.name, toggles }
      end
    end
    for _, e in ipairs(of_mods("custom-input", get(prototypes, "custom_input"), history, true)) do
      if get(e.proto, "enabled") ~= false then
        add("hk", { e.name, get(e.proto, "key_sequence") or "", get(e.proto, "linked_game_control") or "",
          get(e.proto, "localised_name") or e.name })
      end
    end
  end
  -- At least one part, so that the client forgets an earlier game's.
  if #parts == 0 then
    parts[1] = { s = {}, hk = {} }
  end
end

function M.warm()
  if not parts then
    build()
  end
end

function M.send(s)
  M.warm()
  s.mshst, s.mshst_at = nil, nil
  for i, p in ipairs(parts) do
    transport.send_reliable({ t = "mshort", part = i, parts = #parts, s = p.s, hk = p.hk })
  end
end

function M.tick()
  local s = storage.f3d
  local slot = s.mp_slot and perf.on("mp_phase") and s.mp_slot or 0
  if (game.tick + slot) % INTERVAL ~= PHASE then
    return
  end
  M.warm()
  if #states == 0 then
    return
  end
  local rows = {}
  local player = mod_gui.player()
  if player then
    for _, e in ipairs(states) do
      local ok, available = pcall(function() return player.is_shortcut_available(e[1]) end)
      if ok then
        local okt, on = pcall(function() return e[2] and player.is_shortcut_toggled(e[1]) end)
        rows[#rows + 1] = { e[1], available and 1 or 0, okt and on and 1 or 0 }
      end
    end
  end
  if #rows == 0 and not s.mshst then
    return
  end
  local text = helpers.table_to_json(rows)
  if text == s.mshst and game.tick - s.mshst_at < REPEAT then
    return
  end
  s.mshst, s.mshst_at = text, game.tick
  transport.send_now({ t = "mshst", l = rows })
end

return M
