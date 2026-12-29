-- The bridge's own modules, for the places that can't `require` them (a module that requires the asker itself, so a
-- require at load time would go round in a circle; Factorio has no require at run time).
--
-- control.lua gives them all here once they are loaded. Never look one up in Lua's own table of loaded modules:
-- Factorio keeps a mod's files there under "__factorio-3d-bridge__/scripts/<name>.lua", the test stand-in under
-- "scripts.<name>", so such a look-up works in every test and finds nothing in the game (up to 0.3.3 the belt
-- simulation was told of no build, rotation, setting, transfer, research or teleport that way;
-- tools/rule_enforcer.py mod_module_lookup keeps it from coming back).
--
-- `/f3d-perf world_notices off` finds nothing again: as in 0.3.3, for comparing and as a way back.

local perf = require("scripts.perf")
local barrier = require("scripts.barrier")

local M = {}

local modules = {}

-- control.lua, as the mod loads: name -> the module's table. The same on every peer, nothing in `storage`.
function M.set(by_name)
  for name, module in pairs(by_name) do
    modules[name] = module
  end
end

-- The module, or nil: before control.lua has given it, and with world_notices off.
function M.get(name)
  if perf.F.world_notices == false then
    return nil
  end
  return modules[name]
end

-- Tells a module of something: `module.fn(...)`, if there is one. Its error is the barrier's (logged, in
-- /f3d-status): what asked goes on, so the client still gets the entity the notice was about.
function M.tell(name, fn, ...)
  local module = M.get(name)
  local f = module and module[fn]
  if f then
    barrier.call("notice_" .. fn, f, ...)
  end
end

return M
