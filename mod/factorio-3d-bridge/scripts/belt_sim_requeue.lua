-- The belts' queues lose nothing (anchors, hands, belts polled for an anchor, the schedule, actors without a target).
-- Each takes a tick's whole list out of storage and then works through it, so an error in one entry left all the rest
-- in no queue, for good and in the save too: the client heard nothing more of what those chests and machines did.
--
-- M.run looks at one entry: one that throws is put back by its queue with a delay (M.DELAY, doubled each time up to
-- M.DELAY_MAX), counted, and logged the first time (barrier.lua); it never stops the others.
-- M.look walks a list a few entries a tick and puts back what is due but in no queue: a save made by an older bridge,
-- or a step cut short elsewhere. What decides is in storage, so every peer puts back the same ones on the same tick:
-- b.q_fail[queue][id] = {times failed in a row, tick}, and each queue's cursor.

local barrier = require("scripts.barrier")

local M = {}

M.DELAY, M.DELAY_MAX, M.SPREAD = 30, 600, 8
M.KEEP = 7200     -- a failure not repeated for this long (its entity gone) is forgotten
M.LOOK = 8        -- entries of a list looked at a tick

local BS
local said_step, said_text, said_again

local function forget(b, kind, id)
  local f = b.q_fail
  f[kind][id] = nil
  if next(f[kind]) == nil then
    f[kind] = nil
    if next(f) == nil then
      b.q_fail = nil
    end
  end
end

local function count(name)
  BS.counts[name] = (BS.counts[name] or 0) + 1
end

-- fn(...) for entry `id` (a number) of queue `kind`: true and its result, or false and the ticks until it is to be tried
-- again. The caller puts it back, then calls M.say().
function M.run(b, kind, id, fn, ...)
  local ok, r = xpcall(fn, barrier.traced, ...)
  local f = b.q_fail
  local of = f and f[kind]
  if ok then
    if of and of[id] then
      forget(b, kind, id)
    end
    return true, r
  end
  local now = game.tick
  if not of then
    f = f or {}
    b.q_fail = f
    of = {}
    f[kind] = of
  end
  for k, e in pairs(of) do
    if now - e[2] > M.KEEP then
      of[k] = nil
    end
  end
  local e = of[id] or { 0, now }
  of[id] = e
  e[1], e[2] = e[1] + 1, now
  count("belt_requeued_errors")
  said_step, said_text, said_again = "belts: " .. kind, tostring(r), e[1] > 1
  return false, math.min(M.DELAY_MAX, M.DELAY * 2 ^ math.min(10, e[1] - 1)) + id % M.SPREAD
end

-- The last failure told: the first in a row logged, the others only counted (/f3d-status).
function M.say()
  local step, text = said_step, said_text
  said_step, said_text = nil, nil
  if step then
    barrier.failed(step, text, said_again)
  end
end

-- The next few of `list` (b[at]: the cursor): put_back(b, id, now) puts one back that is lost and says true.
function M.look(b, at, list, put_back, now)
  local n = list and #list or 0
  if n == 0 then
    return
  end
  local i = b[at] or 1
  for _ = 1, math.min(M.LOOK, n) do
    if i > n then
      i = 1
    end
    if put_back(b, list[i], now) then
      count("belt_lost_found")
    end
    i = i + 1
  end
  b[at] = i
end

function M.report()
  local c = BS.counts
  return string.format(" q_errors=%d q_lost_found=%d", c.belt_requeued_errors or 0, c.belt_lost_found or 0)
end

function M.init(bs)
  BS = bs
end

return M
