-- Text and binary part writers for belt_sim.lua: integer formatting (`S`, `NUM`, `STR`),
-- JSON and binary frame encoders (`part_text`, `part_bin`), and multi-part range packing
-- (`build_parts`). Module-local caches/buffers only; never touches `storage`.

local transport = require("scripts.transport")
local world = require("scripts.world")
local profile = require("scripts.profile")

local M = {}
-- The `/f3d-bs` switches table (belt_sim_options.lua's `O`), set by that module when it loads: it requires this
-- one, so this one can't require it back.
M.O = {}

local floor = math.floor
local ceil = math.ceil

-- Lane keys: unit number * LANE_KEYS + line index (a splitter has 8 lines).
local LANE_KEYS = 8
M.LANE_KEYS = LANE_KEYS

-- What is sent is written as text where it is read (S): the small integers most of a `bs` part is
-- (positions, counts, item ids) from NUM, the big ones (unique ids, lane keys, the tick) memoised in
-- STR, emptied once it holds STR_MAX (keys and the tick recur every update, an item's id while it is
-- on the watched lanes). tostring of a number is the dear part of writing one, and a loop in Lua
-- over the numbers at send time cost as much again. Module-local: the same text on every peer.
local NUM = {}
for v = -1, 8192 do
  NUM[v] = tostring(v)
end
-- For a client that gets binary frames (transport.binary(2), docs/PROTOCOL.md "Binary frames") the numbers
-- stay numbers (`raw`, set each tick by belt_sim.tick): string.pack takes them at about 31 ns each, against 59
-- for their text and 34 for table.concat of it (2.1, live), and no text is made. Either encoder takes
-- either kind, so a list written before the client's hello changed it is still sent whole.
local STR, str_n = {}, 0
local STR_MAX = 60000
local raw = false

function M.set_raw(v)
  local old = raw
  raw = v
  return old
end

-- (`/f3d-bs bytes`, off by default) Where the belt traffic goes: the bytes of each `bs` block written (part_text,
-- part_bin; `head` the part's head, `qu` the qualities' block) and the lane reads by cause (read_lane's rw_/ru_
-- causes, `split` a splitter step's reads, `pc_ids` a packed drift check's ids, `bfar` a far lane's contents), per
-- client (its port; 0 none). Module-local, counting only: nothing read from it changes storage or what is sent, so
-- peers may differ. Off: one test of `BY.on` a part or a read.
local BY = { on = false, t0 = 0, per = {}, base = nil, causes = nil }
M.bytes = BY
local CAUSE_KEYS = { "dc_packed_interior", "dc_rot_interior", "anc_out_retry", "anc_pnet_probe", "anc_craft_verif_sum" }
M.CAUSE_KEYS = CAUSE_KEYS

local function by_client()
  local s = storage.f3d
  local key = s and s.client and s.client.port or 0
  local per = BY.per[key]
  if not per then
    per = { b = {}, r = {}, parts = 0 }
    BY.per[key] = per
  end
  return per
end

-- One lane read of `cause` for the served client.
function M.count_read(cause)
  if BY.on then
    local r = by_client().r
    r[cause] = (r[cause] or 0) + 1
  end
end

-- One bounded diagnostic cause count (fixed keys in BY.causes; zero allocations when BY.on is false).
function M.count_cause(key, n)
  if BY.on then
    local c = BY.causes
    if not c then
      c = {}
      BY.causes = c
    end
    c[key] = (c[key] or 0) + (n or 1)
  end
end

-- One lane group summary (gs, belt_sim_group_sum.lua) of `cause` (boundary, beat, schedule) for the served client.
function M.count_gs(cause)
  if BY.on then
    local per = by_client()
    local t = per.g
    if not t then
      t = {}
      per.g = t
    end
    t[cause] = (t[cause] or 0) + 1
  end
end

-- (A part's block sizes, kept in `sizes` while it is written: added only once it is whole, part_bin trying 4 then 8 wide.)
local function add_sizes(sizes)
  local per = by_client()
  local b = per.b
  for k, v in pairs(sizes) do
    b[k] = (b[k] or 0) + v
  end
  per.parts = per.parts + 1
end

local function piece_bytes(out, from, to)
  local n = 0
  for j = from, to do
    n = n + #out[j]
  end
  return n
end

function M.S(v)
  if raw then
    return v
  end
  local s = NUM[v]
  if s then
    return s
  end
  s = STR[v]
  if not s then
    if str_n >= STR_MAX then
      STR, str_n = {}, 0
    end
    s = tostring(v)
    STR[v] = s
    str_n = str_n + 1
  end
  return s
end

-- The text of one part: its fields' ranges written as JSON lists. The lists hold the numbers' text
-- already (S, where they are written), so each range is one table.concat in C, no loop over the
-- numbers here (the perfbridge2 round: that loop was most of bse.text, 6-10 ms an update at -62,-26).
local PART_FIELDS = { "lm", "sl", "ew", "sh", "pc", "pu", "dl", "of", "sx", "lg", "ss", "sv", "sb", "gs", "gr", "sp", "pf", "gh" }
local FIELD_HEAD = {}
for _, field in ipairs(PART_FIELDS) do
  FIELD_HEAD[field] = ',"' .. field .. '":['
end
local part_out = {}
local part_out_n = 0

function M.part_text(head, k, part)
  local out, on = part_out, 3
  out[1], out[2], out[3] = head, ',"part":', k
  local sizes = BY.on and { head = #head + 8 + #tostring(k) } or nil
  for _, field in ipairs(PART_FIELDS) do
    local ranges = part[field]
    if ranges and #ranges > 0 then
      local on0 = on
      out[on + 1] = FIELD_HEAD[field]
      on = on + 1
      for r = 1, #ranges, 3 do
        if r > 1 then
          out[on + 1] = ","
          on = on + 1
        end
        out[on + 1] = table.concat(ranges[r], ",", ranges[r + 1], ranges[r + 2])
        on = on + 1
      end
      out[on + 1] = "]"
      on = on + 1
      if sizes then
        sizes[field] = piece_bytes(out, on0 + 1, on)
      end
    end
  end
  local ranges = part.qu
  local on_qu = on
  if #ranges > 0 then
    out[on + 1] = ',"qu":['
    on = on + 1
    local first = true
    for r = 1, #ranges, 3 do
      local list = ranges[r]
      for y = ranges[r + 1], ranges[r + 2], 2 do
        if not first then
          out[on + 1] = ","
          on = on + 1
        end
        first = false
        out[on + 1] = list[y]
        out[on + 2] = ',"'
        out[on + 3] = list[y + 1]
        out[on + 4] = '"'
        on = on + 4
      end
    end
    out[on + 1] = "]"
    on = on + 1
  end
  for i = on + 1, part_out_n do
    out[i] = nil
  end
  part_out_n = on
  if sizes then
    if on > on_qu then
      sizes.qu = piece_bytes(out, on_qu + 1, on)
    end
    add_sizes(sizes)
  end
  return table.concat(out, "", 1, on)
end

-- The binary twin of part_text, for a client that gets binary frames (docs/PROTOCOL.md, "Binary frames",
-- kind 17): the same ranges packed with string.pack, never turned into text. The head's numbers as u32
-- (fx, fy signed), then one block a field in BIN_FIELDS' order, then qu. Every lane key (a record's
-- first number, and lm's next) is written as two numbers, the belt's unit number and the line index
-- (signed as the key: lm's next -1 is 0, -1), so a part stays 32-bit whatever the unit numbers reach.
-- `width` 4 or 8; throws when a number doesn't fit (spool_step tries 8, then the text). For a client of wire
-- version 5 or later a part with crossing hints ends with one more block, sx (7 numbers a record, no lane keys);
-- without hints it ends at qu's text as before, which is all an older client reads. Wire version 6: a part with lane
-- groups (lg, belt_sim_group.lua) has sx's block whatever (count 0 when no hints), then lg's ([gid, flags, n,
-- key x n] a record, the keys whole: a part with one past 32 bits goes 8 wide). Wire version 7: a part with the
-- sources' schedule (ss / sv / sb, belt_sim_sched.lua) has sx's and lg's blocks whatever (counts 0 when none), then
-- ss's, sv's and sb's (11, 12 and 2 numbers a record, as they are). Wire version 8: a part with lane groups'
-- summaries (gs, belt_sim_group_sum.lua) has sx's, lg's, ss's, sv's and sb's blocks whatever, then gs's (6 a record);
-- one with whole group reads (gr, belt_sim_group_read.lua) has all those whatever (gs's count 0 when none), then gr's
-- ([gid, tick, lanes, seq, key, n, (uid, item, pos, stack) x n] a record, keys whole).
local BIN_FIELDS = { "lm", "sl", "ew", "sh", "pc", "pu", "dl", "of" }
-- Numbers a record (0: sl, by its count) and whether it starts with a lane key.
local BIN_STRIDE = { lm = 12, sl = 0, ew = 4, sh = 2, pc = 5, pu = 3, dl = 1, of = 2 }
local BIN_KEYED = { lm = true, sl = true, ew = true, sh = true, pc = true, pu = true, dl = true }

local function as_num(v)
  if type(v) == "number" then
    return v
  end
  return tonumber(v)
end

-- A lane key (a number or its text) as the belt's unit number and line index: 0 is 0, 0; minus a
-- key (lm's next leading out) has the line negative.
local function lane_pair(key)
  local v = as_num(key)
  if v == 0 then
    return 0, 0
  end
  local a = v < 0 and -v or v
  local unit = floor((a - 1) / LANE_KEYS)
  local line = a - unit * LANE_KEYS
  return unit, v < 0 and -line or line
end

local bin_tmp = {}
local bin_out = {}
local bin_names = {}
local SCHED_FIELDS = { "ss", "sv", "sb", "gs" }
-- Numbers a record of each (belt_sim_sched.lua).
M.SCHED_STRIDE = { ss = 11, sv = 12, sb = 2, gs = 6 }

function M.part_bin(scalars, k, number, part, width)
  local pack, run_format = string.pack, transport.run_format
  local out = bin_out
  for j = #out, 1, -1 do
    out[j] = nil
  end
  out[1] = pack("<I4I4I4I4I4i4i4I4I4", k, number, scalars[1], scalars[2], scalars[3], scalars[4], scalars[5],
    scalars[6], scalars[7])
  local sizes = BY.on and { head = #out[1] } or nil
  local tmp = bin_tmp
  for _, field in ipairs(BIN_FIELDS) do
    local ranges = part[field]
    local head = #out + 1
    out[head] = ""
    local count = 0
    if field == "sl" then
      -- (A range is one lane: its key split, the rest packed straight from the list.)
      for r = 1, #ranges, 3 do
        local list, a, b = ranges[r], ranges[r + 1], ranges[r + 2]
        local u, l = lane_pair(list[a])
        if b - a <= transport.PACK_RUN then
          out[#out + 1] = pack(run_format(width, b - a + 2), u, l, table.unpack(list, a + 1, b))
        else
          out[#out + 1] = pack(run_format(width, 2), u, l)
          transport.pack_runs(out, list, a + 1, b, width)
        end
        count = count + b - a + 2
      end
    elseif #ranges > 0 then
      -- (Short records, or few: copied with their keys split, then packed.)
      local stride, keyed = BIN_STRIDE[field], BIN_KEYED[field]
      local n = 0
      for r = 1, #ranges, 3 do
        local list, a, b = ranges[r], ranges[r + 1], ranges[r + 2]
        for x = a, b, stride do
          local y = 0
          if keyed then
            tmp[n + 1], tmp[n + 2] = lane_pair(list[x])
            n, y = n + 2, 1
          end
          for j = x + y, x + stride - 1 do
            n = n + 1
            tmp[n] = list[j]
          end
          if field == "lm" then
            -- (Its last number, next, is a key too.)
            tmp[n], tmp[n + 1] = lane_pair(list[x + 11])
            n = n + 1
          end
        end
      end
      transport.pack_runs(out, tmp, 1, n, width)
      count = n
      for j = n, 1, -1 do
        tmp[j] = nil
      end
    end
    out[head] = pack("<BI4", width, count)
    if sizes and count > 0 then
      sizes[field] = piece_bytes(out, head, #out)
    end
  end
  -- qu: the items' unique ids as a block, then their quality names joined by commas (u32 bytes, the text).
  local ranges = part.qu
  local at = #out + 1
  local names, n = bin_names, 0
  for r = 1, #ranges, 3 do
    local list = ranges[r]
    for y = ranges[r + 1], ranges[r + 2], 2 do
      n = n + 1
      tmp[n] = list[y]
      names[n] = list[y + 1]
    end
  end
  out[#out + 1] = pack("<BI4", width, n)
  transport.pack_runs(out, tmp, 1, n, width)
  for j = n, 1, -1 do
    tmp[j] = nil
  end
  local text = n > 0 and table.concat(names, ",", 1, n) or ""
  for j = n, 1, -1 do
    names[j] = nil
  end
  out[#out + 1] = pack("<I4", #text) .. text
  if sizes then
    sizes.qu = piece_bytes(out, at, #out)
  end
  -- sx (wire version 5): its records' numbers as they are.
  ranges = part.sx or {}
  local lg = part.lg or {}
  local with_gh = transport.binary(10) and part.gh ~= nil and #part.gh > 0
  local with_pf = with_gh or (transport.binary(10) and part.pf ~= nil and #part.pf > 0)
  local with_sp = with_pf or (transport.binary(9) and part.sp ~= nil and #part.sp > 0)
  local with_gr = with_sp or (transport.binary(8) and part.gr ~= nil and #part.gr > 0)
  local with_gs = with_gr or (transport.binary(8) and part.gs ~= nil and #part.gs > 0)
  local with_sched = with_gs or (transport.binary(7) and ((part.ss and #part.ss > 0) or (part.sv and #part.sv > 0)
    or (part.sb and #part.sb > 0)))
  local with_lg = (lg and #lg > 0 and transport.binary(6)) or with_sched
  if (ranges and #ranges > 0 and transport.binary(5)) or with_lg then
    at = #out + 1
    n = 0
    for r = 1, #ranges, 3 do
      local list = ranges[r]
      for y = ranges[r + 1], ranges[r + 2] do
        n = n + 1
        tmp[n] = list[y]
      end
    end
    out[#out + 1] = pack("<BI4", width, n)
    transport.pack_runs(out, tmp, 1, n, width)
    for j = n, 1, -1 do
      tmp[j] = nil
    end
    if sizes then
      sizes.sx = piece_bytes(out, at, #out)
    end
  end
  -- lg (wire version 6): its records' numbers as they are.
  if with_lg then
    at = #out + 1
    n = 0
    for r = 1, #lg, 3 do
      local list = lg[r]
      for y = lg[r + 1], lg[r + 2] do
        n = n + 1
        tmp[n] = list[y]
      end
    end
    out[#out + 1] = pack("<BI4", width, n)
    transport.pack_runs(out, tmp, 1, n, width)
    for j = n, 1, -1 do
      tmp[j] = nil
    end
    if sizes then
      sizes.lg = piece_bytes(out, at, #out)
    end
  end
  -- ss, sv, sb (wire version 7): their records' numbers as they are, a block each; then gs (wire version 8).
  if with_sched then
    for _, field in ipairs(SCHED_FIELDS) do
      if field == "gs" and not with_gs then
        break
      end
      local rs = part[field] or {}
      at = #out + 1
      n = 0
      for r = 1, #rs, 3 do
        local list = rs[r]
        for y = rs[r + 1], rs[r + 2] do
          n = n + 1
          tmp[n] = list[y]
        end
      end
      out[#out + 1] = pack("<BI4", width, n)
      transport.pack_runs(out, tmp, 1, n, width)
      for j = n, 1, -1 do
        tmp[j] = nil
      end
      -- (`/f3d-bs bytes`: counted as the JSON writer counts them; they were written after the sizes were added up.)
      if sizes and n > 0 then
        sizes[field] = piece_bytes(out, at, #out)
      end
    end
  end
  -- gr (wire version 8): whole group reads, their numbers as they are.
  if with_gr then
    at = #out + 1
    local rs = part.gr or {}
    n = 0
    for r = 1, #rs, 3 do
      local list = rs[r]
      for y = rs[r + 1], rs[r + 2] do
        n = n + 1
        tmp[n] = list[y]
      end
    end
    out[#out + 1] = pack("<BI4", width, n)
    transport.pack_runs(out, tmp, 1, n, width)
    for j = n, 1, -1 do
      tmp[j] = nil
    end
    if sizes and n > 0 then
      sizes.gr = piece_bytes(out, at, #out)
    end
  end
  -- sp (wire version 9): spoiling items' spoil_ticks (`[uid, spoil_tick, ...]`).
  if with_sp then
    at = #out + 1
    local rs = part.sp or {}
    n = 0
    for r = 1, #rs, 3 do
      local list = rs[r]
      for y = rs[r + 1], rs[r + 2] do
        n = n + 1
        tmp[n] = list[y]
      end
    end
    out[#out + 1] = pack("<BI4", width, n)
    transport.pack_runs(out, tmp, 1, n, width)
    for j = n, 1, -1 do
      tmp[j] = nil
    end
    if sizes and n > 0 then
      sizes.sp = piece_bytes(out, at, #out)
    end
  end
  -- pf (wire version 10): piece fingerprints (`[unit, line, tick, total, mid_pos, hash, ...]`).
  if with_pf then
    at = #out + 1
    local rs = part.pf or {}
    n = 0
    for r = 1, #rs, 3 do
      local list, a, b = rs[r], rs[r + 1], rs[r + 2]
      for x = a, b, 5 do
        tmp[n + 1], tmp[n + 2] = lane_pair(list[x])
        tmp[n + 3] = list[x + 1]
        tmp[n + 4] = list[x + 2]
        tmp[n + 5] = list[x + 3]
        tmp[n + 6] = list[x + 4]
        n = n + 6
      end
    end
    out[#out + 1] = pack("<BI4", width, n)
    transport.pack_runs(out, tmp, 1, n, width)
    for j = n, 1, -1 do
      tmp[j] = nil
    end
    if sizes and n > 0 then
      sizes.pf = piece_bytes(out, at, #out)
    end
  end
  -- gh (wire version 10 optional trailing block when hello gh=1): homogeneous full belt runs, 8 ints/record.
  if with_gh then
    at = #out + 1
    n = 0
    ranges = part.gh
    for r = 1, #ranges, 3 do
      local list = ranges[r]
      for y = ranges[r + 1], ranges[r + 2] do
        n = n + 1
        tmp[n] = list[y]
      end
    end
    out[#out + 1] = pack("<BI4", width, n)
    transport.pack_runs(out, tmp, 1, n, width)
    for j = n, 1, -1 do
      tmp[j] = nil
    end
    if sizes and n > 0 then
      sizes.gh = piece_bytes(out, at, #out)
    end
  end
  if sizes then
    add_sizes(sizes)
  end
  local res = table.concat(out)
  for j = #out, 1, -1 do
    out[j] = nil
  end
  return res
end

local function is_near_unit(b, sc, near_r, unit)
  if not sc or not unit or unit <= 0 then
    return true
  end
  local j = sc.idx and sc.idx[unit]
  if j then
    return sc.rings[j] <= near_r
  end
  local rec = b.belts[unit]
  if rec then
    return math.max(math.abs(rec[2] - sc.fx), math.abs(rec[3] - sc.fy)) <= near_r
  end
  return false
end

-- Packs an update's payload into `bs` parts (near-first when near_spool is active) and returns
-- `parts, head, scalars`. Each part's fields are kept as ranges of the update's lists (nothing copied).
function M.build_parts(b, p, period, fr, work, loading, most, near_spool, walk_near)
  local te = profile.start()
  local sc = b.scan
  local parts = {}
  local cur, size = nil, 0
  local function new_part()
    cur = { lm = {}, sl = {}, qu = {}, pc = {}, pu = {}, pf = {}, gh = {}, dl = {}, of = {}, ew = {}, sh = {}, sx = {}, lg = {},
      ss = {}, sv = {}, sb = {}, gs = {}, gr = {}, sp = {} }
    parts[#parts + 1] = cur
    size = 0
  end
  new_part()
  -- (A range: list, from, to; coalesced for fixed-stride fields so part_text does one C concat per part.)
  local function add(field, list, from, to)
    if size > 0 and size + (to - from + 1) > most then
      new_part()
    end
    local out = cur[field]
    local m = #out
    if field ~= "sl" and m > 0 and out[m - 2] == list and out[m] + 1 == from then
      out[m] = to
    else
      out[m + 1], out[m + 2], out[m + 3] = list, from, to
    end
    size = size + (to - from + 1)
  end
  local dl, of, lm, sl, qu, ew, sh, pc, sx = p.dl, p.of, p.lm, p.sl, p.qu, p.ew, p.sh, p.pc, p.sx or {}
  local lg = p.lg or {}
  local ss, sv, sb, gs, gr, sp, pf, gh = p.ss or {}, p.sv or {}, p.sb or {}, p.gs or {}, p.gr or {}, p.sp or {}, p.pf or {}, p.gh or {}
  local c_gh = storage and storage.f3d and storage.f3d.client and storage.f3d.client.gh == true
  -- Recheck at assembly in case a reconnect downgraded an in-flight payload or pf_verify/gh turned off.
  if (transport.binary(2) and not transport.binary(10)) or M.O.pf_verify == false then
    pf = {}
  end
  if not c_gh or (transport.binary(2) and not transport.binary(10)) or M.O.hrun_compress == false then
    gh = {}
  end
  local pf_at, pf_used
  if #pf > 0 then
    pf_at, pf_used = {}, {}
    for z = 1, #pf, 5 do
      local pk = as_num(pf[z])
      local pt = as_num(pf[z + 1])
      if pk and pt then
        local by_t = pf_at[pk]
        if not by_t then
          by_t = {}
          pf_at[pk] = by_t
        end
        by_t[pt] = z
      end
    end
  end
  -- (pc 7 wide here: the last two its packed lane's front and back ids, 0 when not packed, sent in
  -- `pu` in the same part; matching `pf` fingerprint records ride in the same part as their `pc`.)
  local pu = {}
  local function emit_pc(y)
    add("pc", pc, y, y + 4)
    if pc[y + 5] ~= 0 then
      local m = #pu
      pu[m + 1], pu[m + 2], pu[m + 3] = pc[y], pc[y + 5], pc[y + 6]
      local out = cur.pu
      local k = #out
      if k > 0 and out[k - 2] == pu and out[k] == m then
        out[k] = m + 3
      else
        out[k + 1], out[k + 2], out[k + 3] = pu, m + 1, m + 3
      end
      size = size + 3
    end
    if pf_at then
      local pk = as_num(pc[y])
      local by_t = pk and pf_at[pk]
      local z = by_t and by_t[as_num(pc[y + 1])]
      if z and not pf_used[z] then
        pf_used[z] = true
        local out = cur.pf
        local k = #out
        if k > 0 and out[k - 2] == pf and out[k] + 1 == z then
          out[k] = z + 4
        else
          out[k + 1], out[k + 2], out[k + 3] = pf, z, z + 4
        end
        size = size + 5
      end
    end
  end
  local est = #dl + #of + #lm + #sl + #qu + #sp + #ew + #sh + #sx + #lg + #ss + #sv + #sb + #gs + #gr + #pc + #pf + ceil(#pc / 7) * 3
  local use_near = near_spool and sc and est > most
  local near_u, near_k
  if use_near then
    local near_r = tonumber(walk_near) or 96
    local near_cache = {}
    near_u = function(u)
      local v = near_cache[u]
      if v == nil then
        v = is_near_unit(b, sc, near_r, u)
        near_cache[u] = v
      end
      return v
    end
    near_k = function(k)
      local v = as_num(k)
      return near_u(v and floor((v - 1) / LANE_KEYS) or 0)
    end
  end
  local function emit_band(want, dl_list, sh_list, sx_list)
    local filter = want ~= nil
    -- (sx_packed: crossing hints and packed rows first, in the update's first part: the client steps to an update's
    -- tick once any part of it came, and a row that lets a front go must come before it steps past that front.)
    local sx_first = M.O.sx_packed
    if sx_first then
      for y = 1, #sx_list, 56 do
        add("sx", sx_list, y, math.min(#sx_list, y + 55))
      end
    end
    for x = 1, #dl_list, 64 do
      add("dl", dl_list, x, math.min(#dl_list, x + 63))
    end
    for x = 1, #of, 2 do
      if not filter or near_u(tonumber(of[x]) or 0) == want then
        add("of", of, x, x + 1)
      end
    end
    -- Each lane's meta goes in the part with (or before) its items: metas first, by key.
    for x = 1, #lm, 12 do
      if not filter or near_k(lm[x]) == want then
        add("lm", lm, x, x + 11)
      end
    end
    local x = 1
    while x <= #sl do
      local n = sl[x + 2]
      if not filter or near_k(sl[x]) == want then
        add("sl", sl, x, x + 2 + n * 4)
      end
      x = x + 3 + n * 4
    end
    -- (lg: a lane group a range, [gid, flags, n, key x n], after the metas; banded by its front.)
    x = 1
    while x <= #lg do
      local n = tonumber(lg[x + 2]) or 0
      if not filter or near_k(lg[x]) == want then
        add("lg", lg, x, x + 2 + n)
      end
      x = x + 3 + n
    end
    -- (gs: the groups' summaries, 6 numbers a record, a range each; banded by the group's id, its front lane.)
    for y = 1, #gs, 6 do
      if not filter or near_k(gs[y]) == want then
        add("gs", gs, y, y + 5)
      end
    end
    -- (gh: homogeneous full belt runs, 8 numbers a record; banded by the group's id.)
    for y = 1, #gh, 8 do
      if not filter or near_k(gh[y]) == want then
        add("gh", gh, y, y + 7)
      end
    end
    -- (gr: whole group reads, a lane a range, [gid, tick, lanes, seq, key, n, items x 4]; banded by the group's id.)
    x = 1
    while x <= #gr do
      local n = tonumber(gr[x + 5]) or 0
      if not filter or near_k(gr[x]) == want then
        add("gr", gr, x, x + 5 + n * 4)
      end
      x = x + 6 + n * 4
    end
    if not want then
      for y = 1, #qu, 2 do
        add("qu", qu, y, y + 1)
      end
      for y = 1, #sp, 64 do
        add("sp", sp, y, math.min(#sp, y + 63))
      end
      -- (ss / sv / sb: the sources' schedule, after the metas (an ss goes with its belt's lm), a few records a range.)
      for y = 1, #ss, 44 do
        add("ss", ss, y, math.min(#ss, y + 43))
      end
      for y = 1, #sv, 48 do
        add("sv", sv, y, math.min(#sv, y + 47))
      end
      for y = 1, #sb, 64 do
        add("sb", sb, y, math.min(#sb, y + 63))
      end
    end
    for y = 1, #ew, 4 do
      if not filter or near_k(ew[y]) == want then
        add("ew", ew, y, y + 3)
      end
    end
    for y = 1, #sh_list, 64 do
      add("sh", sh_list, y, math.min(#sh_list, y + 63))
    end
    -- (sx: crossing hints, 7 numbers a record, a few records a range.)
    if not sx_first then
      for y = 1, #sx_list, 56 do
        add("sx", sx_list, y, math.min(#sx_list, y + 55))
      end
    end
    for y = 1, #pc, 7 do
      if not filter or near_k(pc[y]) == want then
        emit_pc(y)
      end
    end
    if pf_at then
      for z = 1, #pf, 5 do
        if not pf_used[z] and (not filter or near_k(pf[z]) == want) then
          pf_used[z] = true
          add("pf", pf, z, z + 4)
        end
      end
    end
  end
  if use_near then
    local dl_n, dl_o, sh_n, sh_o, sx_n, sx_o = {}, {}, {}, {}, {}, {}
    for x = 1, #dl do
      local t = near_k(dl[x]) and dl_n or dl_o
      t[#t + 1] = dl[x]
    end
    for y = 1, #sh - 1, 2 do
      local t = near_k(sh[y]) and sh_n or sh_o
      local m = #t
      t[m + 1], t[m + 2] = sh[y], sh[y + 1]
    end
    for y = 1, #sx - 6, 7 do
      local t = near_u(tonumber(sx[y]) or 0) and sx_n or sx_o
      local m = #t
      for k = 0, 6 do
        t[m + 1 + k] = sx[y + k]
      end
    end
    emit_band(true, dl_n, sh_n, sx_n)
    emit_band(false, dl_o, sh_o, sx_o)
  else
    emit_band(nil, dl, sh, sx)
  end
  profile.stop("bse.build", te)
  local head = ',"parts":' .. #parts .. ',"p":' .. period .. ',"w":' .. floor(work)
    .. ',"fx":' .. world.fixed(sc and sc.fx or 0) .. ',"fy":' .. world.fixed(sc and sc.fy or 0) .. ',"fr":' .. fr
    .. (loading and ',"ld":1' or "")
  local scalars = { #parts, period, floor(work), world.fixed(sc and sc.fx or 0), world.fixed(sc and sc.fy or 0), fr,
    loading and 1 or 0 }
  return parts, head, scalars
end

return M
