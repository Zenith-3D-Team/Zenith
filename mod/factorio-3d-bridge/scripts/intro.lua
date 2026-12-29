-- What Factorio's freeplay tells each person when they first join a new world, for a client: `welcome.intro`, a
-- LocalisedString. Freeplay says it itself to a player created from Factorio; the bridge's character is none.
--
-- storage.f3d_intro, outside the clients' states: nil until the bridge's first handshake in the world, then false in a
-- world that wasn't new, else {seen = {[person] = the tick they were first told}, named = whether the unnamed one got a
-- name}. A person is the account the hello names (`pn`), all clients without one together "". Changed only from the
-- handshake, so every peer has the same.

local takeover = require("scripts.takeover")

local M = {}

-- A welcome can be lost and sent again: it has the text for so long. The client shows it once. (Who leaves while the
-- world loads and comes back later than that has missed it.)
local FOR = 600
local MOST_PEOPLE = 64
local LONGEST = 8000 -- bytes of a mod's own text, in a datagram the client can't do without

-- The one without a name turned out to be `name`.
local function adopt(book, name)
  local seen = book.seen
  if name ~= "" and not seen[name] and seen[""] and not book.named then
    book.named = true
    seen[name] = seen[""]
  end
end

-- The client `s` named its account after its handshake.
function M.named(s)
  local name = s.client and s.client.pn
  if storage.f3d_intro and name then
    adopt(storage.f3d_intro, name)
  end
end

-- The tick the client's person was first told, or nil when they aren't to be told.
local function told(s, book)
  local seen, name = book.seen, s.client and s.client.pn or ""
  adopt(book, name)
  if seen[name] then
    return seen[name]
  end
  if name ~= "" and game.get_player(name) then
    return nil -- they joined from Factorio
  elseif table_size(seen) < MOST_PEOPLE then
    seen[name] = game.tick
  end
  return seen[name]
end

local function text()
  local fp = remote.interfaces["freeplay"]
  if not fp or (fp.get_skip_intro and remote.call("freeplay", "get_skip_intro")) then
    return nil
  end
  local own = fp.get_custom_intro_message and remote.call("freeplay", "get_custom_intro_message")
  if not own then
    return { script.active_mods["space-age"] and "msg-intro-space-age" or "msg-intro" }
  end
  if type(own) ~= "table" then
    own = tostring(own)
  end
  local empty = own == "" or type(own) == "table" and next(own) == nil
  if empty or #helpers.table_to_json({ own }) > LONGEST then
    return nil
  end
  return own
end

-- For the welcome of the client `s`, which plays the character `c` (nil: none yet).
function M.field(s, c)
  if storage.f3d_intro == nil then
    if not c then
      return nil
    end
    -- (f3d_crash_site is there already in a world met before: this runs ahead of make_crash_site.)
    local new = storage.f3d_crash_site == nil and s.own_character == c and takeover.is_new(c)
    storage.f3d_intro = new and { seen = {} } or false
  end
  local tick = storage.f3d_intro and told(s, storage.f3d_intro)
  if not tick or game.tick - tick > FOR then
    return nil
  end
  return text()
end

return M
