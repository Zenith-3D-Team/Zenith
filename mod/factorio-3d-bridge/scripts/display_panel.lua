-- What a display panel shows over itself in the world (Factorio 2.1): the icon always, its text
-- when hovered or, with "Always show in Alt-mode", in Alt-mode. The client draws it from the
-- record's `extra.dpm` and the `dpm` rows of `aiu` (display_panels.gd).
--
-- Which message: with a red or green wire and messages (LuaDisplayPanelControlBehavior.records),
-- the first whose condition holds (CircuitConditionDefinition.fulfilled, read from the game, no
-- signals read here); none when none holds. Without, the panel's own icon and text. When the game
-- leaves `fulfilled` unset on every message, LuaEntity.display_panel_icon / display_panel_text
-- ("visible on the display panel", set by the control behaviour) are taken as they are.
--
-- Rides alt_mode.lua's channels: a record carries it, `aiu` its changes; a wired panel is in the
-- Alt-mode watch (a few a tick under the work budget), the rest change only through events.
-- Reads only; nothing in storage.

local M = {}

-- Text sent at most (bytes, cut on a UTF-8 boundary): the tooltip's and Alt-mode's line.
M.MAX_TEXT = 200

local function get_icon(e) return e.display_panel_icon end
local function get_text(e) return e.display_panel_text end
local function get_show(e) return e.display_panel_always_show end
local function get_cb(e) return e.get_control_behavior() end
local function get_records(cb) return cb.records end
local function get_network(e, id) return e.get_circuit_network(id) end
local function get_ids() return defines.wire_connector_id.circuit_red, defines.wire_connector_id.circuit_green end
local function get_name(p) return p.name end

-- A SignalID's [type, name], or nil.
local function signal(sig)
  if type(sig) ~= "table" then
    return nil
  end
  local name = sig.name
  if type(name) ~= "string" and name ~= nil then -- a prototype
    local ok, n = pcall(get_name, name)
    name = ok and n or nil
  end
  if type(name) ~= "string" or name == "" then
    return nil
  end
  local t = sig.type
  return { type(t) == "string" and t ~= "" and t or "item", name }
end

-- `s` cut to at most `n` bytes without splitting a UTF-8 character.
function M.cut(s, n)
  if type(s) ~= "string" then
    return ""
  end
  if #s <= n then
    return s
  end
  local i = n
  -- Step back over continuation bytes (10xxxxxx) to the start of the character at n + 1.
  while i > 0 do
    local b = s:byte(i + 1)
    if not b or b < 0x80 or b >= 0xC0 then
      break
    end
    i = i - 1
  end
  return s:sub(1, i)
end

local function wired(e)
  local okd, red, green = pcall(get_ids)
  if not okd then
    return false
  end
  for _, id in ipairs({ red, green }) do
    local ok, net = pcall(get_network, e, id)
    if ok and net then
      return true
    end
  end
  return false
end

-- The message a wired panel's records pick: (true, record or nil), or false when the game gives no
-- `fulfilled` to go by.
local function from_records(e)
  local ok, cb = pcall(get_cb, e)
  if not (ok and cb) then
    return false
  end
  local okr, records = pcall(get_records, cb)
  if not (okr and type(records) == "table") or #records == 0 then
    return false
  end
  local known = false
  for _, r in ipairs(records) do
    local c = type(r) == "table" and r.condition
    local f = type(c) == "table" and c.fulfilled
    if f ~= nil then
      known = true
    end
    if f == true then
      return true, r
    end
  end
  return known, nil
end

-- [icon type, icon name, text, show 0/1] for the message the panel shows now ("" type and name with
-- no icon), or nil when it shows nothing (or isn't a display panel).
function M.message(e)
  if not (e and e.type == "display-panel") then
    return nil
  end
  local icon, text
  local picked, rec = false, nil
  if wired(e) then
    picked, rec = from_records(e)
  end
  if picked then
    if not rec then
      return nil
    end
    icon, text = signal(rec.icon), rec.text
  else
    local ok, i = pcall(get_icon, e)
    icon = ok and signal(i) or nil
    local okt, t = pcall(get_text, e)
    text = okt and t or nil
  end
  text = M.cut(type(text) == "string" and text or "", M.MAX_TEXT)
  if not icon and text == "" then
    return nil
  end
  local oks, show = pcall(get_show, e)
  return { icon and icon[1] or "", icon and icon[2] or "", text, (oks and show == true) and 1 or 0 }
end

-- The message as one string, to see whether it changed ("" for none).
function M.signature(m)
  if not m then
    return ""
  end
  return m[1] .. ":" .. m[2] .. ":" .. m[4] .. ":" .. m[3]
end

-- An `aiu` dpm row: [unit, icon type, name, text, show] or [unit, ""].
function M.row(unit, m)
  if not m then
    return { unit, "" }
  end
  return { unit, m[1], m[2], m[3], m[4] }
end

return M
