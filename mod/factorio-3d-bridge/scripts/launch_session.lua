-- Launch-session overrides for the switch commands (`/f3d-bs launch ...`, `/f3d-perf launch ...`; docs/RUNNING.md
-- "Bridge options for one session"). A switch set with `launch <name> <value>` keeps the value it had before
-- (storage.<rec>[name] = { v = prior }, only the first time) and takes the new one; `launch reset` puts every
-- recorded prior back and forgets them. Zenith sends `launch reset` at each join before any launch pairs, so a
-- world loaded later without the experimental launcher runs as it did before it. A plain `/f3d-bs <name> <value>`
-- (the player's own choice) forgets that name's record, so a reset never undoes it.
-- storage is changed only from the commands (the same path as the plain switch commands).

local M = {}

-- `launch <rest>` -> rest, else nil.
function M.match(param)
  return tostring(param or ""):match("^%s*launch%s+(.-)%s*$")
end

-- The switch `name` in storage[store] is set by `set_fn()` as a launch override: the value before is recorded once.
-- Returns what set_fn returns.
function M.apply(store, rec, name, set_fn)
  local saved = storage[rec] and storage[rec][name]
  local prior = storage[store] and storage[store][name]
  local out = set_fn()
  storage[rec] = storage[rec] or {}
  storage[rec][name] = saved or { v = prior }
  return out
end

-- A plain command set `name`: the player's choice wins over a recorded prior.
function M.forget(rec, name)
  local r = storage[rec]
  if r then
    r[name] = nil
    if next(r) == nil then
      storage[rec] = nil
    end
  end
end

-- Puts every recorded prior back into storage[store] and forgets them. Returns how many.
function M.reset(store, rec)
  local r = storage[rec]
  if r == nil then
    return 0
  end
  local n = 0
  for name, p in pairs(r) do
    if p.v ~= nil or storage[store] then
      storage[store] = storage[store] or {}
      storage[store][name] = p.v
    end
    n = n + 1
  end
  storage[rec] = nil
  return n
end

return M
