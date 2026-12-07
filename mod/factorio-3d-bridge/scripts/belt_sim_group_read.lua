-- Whole lane groups read on one tick for belt_sim.lua (`/f3d-bs grp_read`, off by default; needs `grp` and
-- `grp_sum`; belt-predict P7, docs/PROTOCOL.md `bs` gr and `gre`). The client checks its simulation against the
-- groups' summaries (`gs`, belt_sim_group_sum.lua) and changes nothing while they agree; on a mismatch it asks for
-- the group (`gre` {l = [gid, ...]}) and swaps it whole on the tick it was read, so a group is never half old, half
-- new.
--
-- * Asked (`gre`, a client whose hello says `gr`): the group ids wait in storage.f3d.bs.grp.grq (once each, at most
--   GRQ_KEEP; GRE_MAX taken from one message), written from the packet handler as `bre`'s lanes are.
-- * Served at the summaries' step (belt_sim_group_sum.step, first, before the beat and the boundaries), oldest first,
--   while the update's units (grp_sum_units) last; the first group of an update always (else a group larger than the
--   units would never be read), never more than one past the units. A group dissolved since it was asked is dropped
--   (the client drops it too when its `lg` changes).
-- * A group with soft cuts (256 lanes, belt_sim_group.lua) is read with its whole soft chain, front first, on the
--   same tick: the client's line is not cut there.
-- * Sent as `gr` records, one a lane: [gid asked, tick, lanes in the read, this lane's place (0 first), lane key,
--   n, (uid, item, pos, stack) x n], as `sl` lists items; non-normal quality in `qu`. Items' ids, places and stacks
--   as the game has them on that one tick.
--
-- State (grq, grqs) changes only from the handler and on_tick; what goes out (p.gr) and the counters are
-- module-local or counters.

local transport = require("scripts.transport")
local options = require("scripts.belt_sim_options")
local registry = require("scripts.registry")

local floor = math.floor
local O = options.O

local M = {}
local H, BS, S

local LANE_KEYS = 8
local ITEM_UNITS = 4
-- Group ids one `gre` may ask for; group ids that may wait at once.
M.GRE_MAX = 32
M.GRQ_KEEP = 128
-- Soft-cut groups followed either way at most.
local CHAIN_MAX = 64

local function unit_of(key)
  return floor((key - 1) / LANE_KEYS)
end

local function fixed(v)
  return floor(v * 256 + 0.5)
end

-- Whether this client is answered: the switch, groups kept, its hello's `gr` (and a binary one of wire version 8).
local function on(b)
  local c = storage.f3d.client
  return O.grp_read == true and b ~= nil and b.grp ~= nil and c ~= nil and c.gr == true
    and (not transport.binary(1) or transport.binary(8))
end
M.on = on

local function count(field, n)
  local c = BS.counts
  c[field] = (c[field] or 0) + (n or 1)
end

-- `gre` {l = [gid, ...]} (belt_items.lua group_read): the groups wait for the next summaries' step.
function M.ask(cmd)
  local b = storage.f3d.bs
  if not (b and on(b) and type(cmd.l) == "table") then
    return
  end
  local g = b.grp
  -- (`u` 1: the client holds these groups unsettled, applying their lanes' reads as before; not read, only kept
  -- unsettled here so grp_nopc / grp_norun go on reading them.)
  if cmd.u == 1 then
    g.glastgre = g.glastgre or {}
    for j, id in ipairs(cmd.l) do
      if j > M.GRE_MAX then
        break
      end
      if type(id) == "number" and id > 0 and id == floor(id) then
        g.glastgre[id] = game.tick
      end
    end
    count("gr_unsettled")
    return
  end
  local q = g.grq or {}
  local set = g.grqs or {}
  g.grq, g.grqs = q, set
  local gre_seen = {}
  for j, id in ipairs(cmd.l) do
    if j > M.GRE_MAX then
      break
    end
    if type(id) == "number" and id > 0 and id == floor(id) then
      if H.cert and not gre_seen[id] then
        gre_seen[id] = true
        H.cert.on_gre(b, id, cmd.u)
      end
      if not set[id] then
        if #q >= M.GRQ_KEEP then
          count("gr_full")
          break
        end
        set[id] = true
        q[#q + 1] = id
        count("gr_asked")
        -- (grp_nopc / grp_norun: a group asked for is unsettled for SETTLE ticks: its reads go on.)
        g.glastgre = g.glastgre or {}
        g.glastgre[id] = game.tick
      end
    end
  end
end

local function has(fl, bit)
  return fl and floor(fl / bit) % 2 == 1
end

-- The group ids of `id`'s soft chain, front first (just `id` when it has no soft cut).
local function chain_of(g, id)
  local front = id
  local seen = { [id] = true }
  for _ = 1, CHAIN_MAX do
    if not has(g.fl[front], 2) then
      break
    end
    local keys = g.mem[front]
    local nk = keys and g.nx[keys[1]]
    local nid = nk and nk ~= 0 and g.gid[nk] or nil
    if not nid or seen[nid] or not g.mem[nid] then
      break
    end
    seen[nid] = true
    front = nid
  end
  local out = { front }
  local inout = { [front] = true }
  local cur = front
  for _ = 1, CHAIN_MAX do
    if not has(g.fl[cur], 4) then
      break
    end
    local keys = g.mem[cur]
    local last = keys and keys[#keys]
    local nid = nil
    for f in pairs(last and g.fd[last] or {}) do
      local fid = g.gid[f]
      if fid and fid ~= cur and g.mem[fid] then
        nid = fid
      end
    end
    if not nid or inout[nid] then
      break
    end
    inout[nid] = true
    out[#out + 1] = nid
    cur = nid
  end
  return out
end
M.chain_of = chain_of -- (tests)

-- The game's line of lane `key` and its methods, or nil.
local function line_of(b, key)
  local unit = unit_of(key)
  local rec = b.belts[unit]
  local belt = rec and rec[1]
  if not (belt and belt.valid) then
    return nil
  end
  local lines = H.lines_of(belt, unit)
  local i = key - unit * LANE_KEYS
  local line = lines[i]
  if not line then
    return nil
  end
  return line, H.fns(lines, i)
end

-- One lane's `gr` record into `out` (and its items' quality into qu). Returns the units.
local function read_into(b, out, qu, gid, now, total, seq, key)
  local m0 = #out
  out[m0 + 1], out[m0 + 2], out[m0 + 3], out[m0 + 4], out[m0 + 5] = S(gid), S(now), S(total), S(seq), S(key)
  local at = m0 + 6
  out[at] = 0
  local m = at
  local line, f = line_of(b, key)
  if not line then
    return 1
  end
  local ok, contents = pcall(f and f[3] or line.get_detailed_contents)
  if not (ok and contents) then
    return 1
  end
  local n = #contents
  if n > 0 then
    local total_items = f and f[1]() or line.get_item_count()
    local single = total_items == n
    local kind = single and H.one_kind and H.one_kind(line, f) or nil
    local one = kind and S(kind)
    local s1 = S(1)
    for x = 1, n do
      local it = contents[x]
      if one then
        out[m + 1], out[m + 2], out[m + 3], out[m + 4] = S(it.unique_id), one, S(fixed(it.position)), s1
      else
        local st = it.stack
        local c = st.count
        out[m + 1], out[m + 2], out[m + 3], out[m + 4] = S(it.unique_id), S(registry.item_id(st.name)),
          S(fixed(it.position)), S(c > 4 and 4 or c)
        local okq, q = pcall(function() return st.quality.name end)
        if okq and q and q ~= "normal" and qu then
          qu[#qu + 1] = S(it.unique_id)
          qu[#qu + 1] = q
        end
      end
      m = m + 4
    end
  end
  out[at] = S(n)
  return 1 + n * ITEM_UNITS
end

local function emit_group(b, p, g, id, now)
  local chain = chain_of(g, id)
  local keys = {}
  for _, cid in ipairs(chain) do
    for _, k in ipairs(g.mem[cid]) do
      keys[#keys + 1] = k
    end
  end
  local out, qu = nil, nil
  if p then
    out = p.gr
    if not out then
      out = {}
      p.gr = out
    end
    qu = p.qu
  else
    out = {}
  end
  local u = 0
  for seq, key in ipairs(keys) do
    u = u + read_into(b, out, qu, id, now, #keys, seq - 1, key)
  end
  count("gr_served")
  count("gr_lanes", #keys)
  count("gr_units", u)
  return u
end

-- Certainty scheduler single-group full read (when fail_streak > 0 and gr is available).
function M.emit_one(b, id, p)
  local g = b and b.grp
  if not (g and g.mem[id] and on(b)) then
    return 0
  end
  if g.grqs and g.grqs[id] then
    g.grqs[id] = nil
    if g.grq then
      local keep = {}
      for _, qid in ipairs(g.grq) do
        if qid ~= id then
          keep[#keep + 1] = qid
        end
      end
      g.grq = keep
    end
  end
  return emit_group(b, p, g, id, game.tick)
end

-- (belt_sim_group_sum.step, first) Groups asked for, read whole on this tick under `budget` units. Returns the units.
function M.step(b, p, budget)
  local g = b and b.grp
  if not (g and g.grq and #g.grq > 0 and on(b)) then
    return 0
  end
  local q, set = g.grq, g.grqs
  local now = game.tick
  local spent = 0
  local served = 0
  local i = 1
  while i <= #q do
    if served > 0 and spent >= budget then
      break
    end
    local id = q[i]
    i = i + 1
    set[id] = nil
    if not g.mem[id] then
      count("gr_dead")
    else
      local u = emit_group(b, p, g, id, now)
      if H.cert then
        H.cert.on_gr_served(b, id)
      end
      spent = spent + u
      served = served + 1
    end
  end
  -- (The served ones out of the queue, the rest keep their order.)
  local rest = {}
  for x = i, #q do
    rest[#rest + 1] = q[x]
  end
  g.grq = rest
  return spent
end

-- Ticks after a client's last `gre` for a group before the bridge counts it settled (grp_nopc, grp_norun).
M.SETTLE = 600

-- (grp_nopc, grp_norun) Whether belt `unit`'s loaded lanes all lie inside settled groups whose summaries go to a
-- client that verifies its lane reads (hello `vl`): each lane in a group, neither its front nor its back lane (the
-- ends keep their reads), the group not asked for (`gre`) in the last SETTLE ticks. Storage alone decides.
function M.quiet_unit(b, unit, now)
  local g = b and b.grp
  local c = storage.f3d.client
  if not (g and c and c.vl == true and H.group_sum.on(b)) then
    return false
  end
  local any = false
  for i = 1, LANE_KEYS do
    local key = unit * LANE_KEYS + i
    if b.lanes[key] then
      local id = g.gid[key]
      local keys = id and g.mem[id]
      if not keys or keys[1] == key or keys[#keys] == key then
        return false
      end
      local last = g.glastgre and g.glastgre[id]
      if last and now - last < M.SETTLE then
        return false
      end
      any = true
    end
  end
  return any
end

-- (`/f3d-bs groups`) The group reads' counts since loading.
function M.report(b)
  local c = BS.counts
  local g = b and b.grp
  return string.format(" grp_read=%s gr_asked=%d gr_served=%d gr_lanes=%d gr_units=%d gr_dead=%d gr_full=%d gr_waiting=%d",
    tostring(b ~= nil and on(b)), c.gr_asked or 0, c.gr_served or 0, c.gr_lanes or 0, c.gr_units or 0, c.gr_dead or 0,
    c.gr_full or 0, g and g.grq and #g.grq or 0)
end

function M.init(h, bs, s_fn)
  H, BS, S = h, bs, s_fn
end

return M
