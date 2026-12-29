-- How fast Factorio lets a crafting machine's animation run: perceived_performance (minimum and maximum, in crafting
-- speed) and match_animation_speed_to_activity. The runtime API gives neither, so the data stage
-- (data-final-fixes.lua) lists them in a `mod-data` prototype, "zenith-machine-looks", that machine_state.lua reads.
-- Never sent to the client. A prototype that can't be read is left out: no limits.

local M = {}

M.NAME = "zenith-machine-looks"

local TYPES = { "assembling-machine", "furnace" }
local HUGE = 1e9  -- (no maximum: mod-data takes no infinity)

local function number(v)
  return type(v) == "number" and v == v and v or nil
end

-- pp: name -> { minimum, maximum }; fixed: name -> true for one drawn at one speed whatever it does.
function M.lists(raw)
  local pp, fixed = {}, {}
  for _, t in pairs(TYPES) do
    for name, proto in pairs(raw[t] or {}) do
      local ok, least, most, still = pcall(function()
        local p = proto.perceived_performance or {}
        local lo, hi = number(p.minimum), number(p.maximum)
        return lo and math.max(0, lo), hi and math.min(HUGE, hi), proto.match_animation_speed_to_activity == false
      end)
      if ok then
        if least or most then
          pp[name] = { least or 0, most or HUGE }
        end
        if still then
          fixed[name] = true
        end
      end
    end
  end
  return { pp = pp, fixed = fixed }
end

function M.prototype(raw)
  return { type = "mod-data", name = M.NAME, data_type = M.NAME, data = M.lists(raw) }
end

local lists
-- Runtime: one prototype's limits, { min, max, fixed }.
function M.of(name)
  if not lists then
    local ok, pp, fixed = pcall(function()
      local data = prototypes.mod_data[M.NAME]
      return data.get("pp"), data.get("fixed")
    end)
    lists = { pp = ok and pp or {}, fixed = ok and fixed or {} }
  end
  local p = lists.pp[name] or {}
  return { min = p[1] or 0, max = p[2] or HUGE, fixed = lists.fixed[name] == true }
end

return M
