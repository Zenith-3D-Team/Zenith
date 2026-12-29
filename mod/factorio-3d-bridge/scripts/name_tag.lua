-- The name over the character the bridge plays, for the players of its own force.
--
-- Factorio writes a name over the characters of its players only, so people who joined with plain
-- Factorio saw this one without. A client says itself which account it plays under (hello `pn`) and
-- can say any name, so the tag never reads like a player's: `Zenith`, or `<name> (Zenith)`.
--
-- Kept in storage.f3d.tag, one per client, and made only from the handshake, commands and events, so
-- every peer has the same. Map setting f3d-name-tag (on).

local M = {}

local OFFSET = { 0, -2.2 }
local WHITE = { r = 1, g = 1, b = 1 }
local LONGEST = 40 -- bytes

-- Without rich text tags, brackets and control characters, cut between two characters.
local function clean(name)
  if type(name) ~= "string" then
    return ""
  end
  name = name:gsub("%b[]", ""):gsub("[%[%]%c]", "")
  if #name > LONGEST then
    name = name:sub(1, LONGEST):gsub("[\192-\255][\128-\191]*$", "")
  end
  return (name:match("^%s*(.-)%s*$"))
end

function M.label(s)
  local away = s.held_for and game.get_player(s.held_for)
  local name = clean(away and away.name or s.client and s.client.pn)
  return name ~= "" and name .. " (Zenith)" or "Zenith"
end

local function enabled()
  local set = settings.global["f3d-name-tag"]
  return set ~= nil and set.value
end

function M.remove(s)
  local tag = s.tag
  s.tag = nil
  if tag and storage.f3d_tag_ids then
    storage.f3d_tag_ids[tag.id or 0] = nil
  end
  if tag and tag.o.valid then
    tag.o.destroy()
  end
end

-- The tag of the client `s` as it should be now: none while no client plays the character. The game removes it with the character, and when the
-- character goes to another surface.
function M.update(s)
  local c = s.puppet
  local tag = s.tag
  local ok, player = pcall(function() return c.player end)
  local wanted = s.client ~= nil and c ~= nil and c.valid and ok and not player and enabled()
  local text = wanted and M.label(s) or nil
  if wanted and tag and tag.o.valid and tag.unit == c.unit_number and tag.text == text then
    return
  end
  M.remove(s)
  if not wanted then
    return
  end
  -- (An account name that isn't proper text could be refused.)
  local made, o = pcall(rendering.draw_text, { text = text, surface = c.surface, target = { entity = c, offset = OFFSET },
    color = WHITE, forces = { c.force }, alignment = "center", vertical_alignment = "middle" })
  if made and o then
    s.tag = { o = o, id = o.id, unit = c.unit_number, text = text }
    -- (drawings.lua leaves our own out of what it sends.)
    storage.f3d_tag_ids = storage.f3d_tag_ids or {}
    storage.f3d_tag_ids[o.id] = true
  end
end

return M
