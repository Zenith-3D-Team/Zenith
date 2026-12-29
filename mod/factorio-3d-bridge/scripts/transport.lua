-- Moves JSON messages between the mod and the 3D client over localhost UDP.
--
-- Two kinds of outgoing messages:
--   * reliable: world data (chunks, entity adds/removes). Numbered with `r`, queued in
--     storage, and sent at a bounded byte rate. The client asks for a resync on a gap.
--   * immediate: frequent state that the next update replaces anyway (player, movers).

local profile = require("scripts.profile")
local photo = require("scripts.photo")
local perf = require("scripts.perf")

local M = {}

local warned = false

-- What this tick sent (datagrams, bytes), for the trace (`f3dsend` lines beside `f3dtrace`'s, end_tick):
-- measuring only, module-local.
local sent_n, sent_bytes = 0, 0

-- Datagram numbering, for a client whose hello says `dq`: every datagram it gets ends with a line
-- {"t":"dg","n":N,"k":tick,"b":bytes} (N counting from 1 since the mod loaded, `b` the bytes before
-- it), so the client can tell a datagram the OS dropped (Windows keeps 64 KB of unread datagrams
-- per socket: a tick's burst over that loses its tail) from one that was never sent. Module-local:
-- measuring only, nothing in storage depends on it. While the profiler traces (/f3d-profile trace)
-- each datagram is logged too: "f3ddg <tick> <n> <bytes> <type:count,...>", read beside the client's
-- --udp-trace by tools/udp_loss_check.py.
local dg_n = 0
local DG_BYTES = 64  -- room kept in a batch for the `dg` line
local BIN_DG_BYTES = 18  -- exact binary `dg` frame size: <BBI4I4I4I4> (6 + 12)
local MAX_DATAGRAM = 65507
-- This tick's message types per datagram being built (tracing only): port -> {type -> count}.
local batch_types = {}
-- Message types already logged as too big for one datagram (log only).
local too_big_warned = {}

local function numbering()
  local client = storage.f3d and storage.f3d.client
  return client and client.dq
end

local function type_of(data)
  return data:match('^{"t":"([%w_]+)"') or data:match('"t":"([%w_]+)"') or "?"
end

-- (`t`, optional: the type of a binary message, whose bytes don't say it.)
local function count_type(types, data, t)
  t = t or type_of(data)
  types[t] = (types[t] or 0) + 1
end

local types_buf = {}
local function types_text(types)
  if perf.on("gc_lean") then
    local out = types_buf
    local n = 0
    for t, c in pairs(types) do
      n = n + 1
      out[n] = t .. ":" .. c
    end
    for i = n + 1, #out do
      out[i] = nil
    end
    table.sort(out)
    return table.concat(out, ",")
  end
  local out = {}
  for t, n in pairs(types) do
    out[#out + 1] = t .. ":" .. n
  end
  table.sort(out)
  return table.concat(out, ",")
end

-- On a server only the server instance talks to the client. Single-player has no separate
-- server, so the local instance sends.
local function instance()
  if game.is_multiplayer() then
    return 0
  end
  return nil
end

-- Binary frames (docs/PROTOCOL.md, "Binary frames"), for a client whose hello says `bin` (session.lua):
-- each datagram is 0xF3, the wire version, then frames of kind u8, flags u8, length u32 and the body.
-- Kind 0 carries a JSON message's text as it is, so every message not yet written in binary rides
-- along unchanged; kind 1 is the datagram's `dg` line; 16 and up are messages written in binary
-- (string.pack writes a number in 36-43 ns in Factorio 2.1, against 290-670 as text: R&D
-- binary-protocol-rd). Whether a datagram is binary depends only on the client's hello.
-- The version is what the client's hello and this bridge both read (session.lua): 1 has `mv`, 2 adds
-- `bs` and `bfar` (kinds 17, 18), 3 `chunk`, `ents`, `st` and `ih` (19-22; the first three reliable: kept in
-- the outbox as their bytes, send_reliable_frame), 4 `rb` (23), 5 `bs`'s crossing hints (`sx`, a block after qu's
-- text, only in a part that has some), 6 `bs`'s lane groups (`lg`, after sx's block, written then even when
-- empty; only in a part that has some, for a client whose hello says `lg`), 7 `bs`'s sources' schedule (`ss`, `sv`,
-- `sb`: three blocks after lg's, sx's and lg's written then even when empty; only in a part that has some, for a
-- client whose hello says `ss`), 8 `bs`'s lane groups' summaries (`gs`: a block after sb's, sx's to sb's written then
-- even when empty; only in a part that has some, for a client whose hello says `gs`; and whole group reads, `gr`, a
-- block after gs's, sx's to gs's written then even when empty, for a client whose hello says `gr`), 9 `bs`'s
-- spoiling items (`sp`: after gr's, sx's to gr's written then even when empty), 10 `bs`'s piece fingerprints
-- (`pf`: after sp's, sx's to sp's written then even when empty; stride 6 `[unit, line, tick, total, mid_pos, hash]`),
-- 11 `pb` (kind 24, belt_playback.lua; only for a client whose hello says `pb`), 12 `mst` (kind 25, reliable,
-- machine_state.lua; only for a client whose hello says `mst`).
-- A datagram's second byte is the version the client was answered.
M.WIRE_VERSION = 12
M.KIND_JSON, M.KIND_DG, M.KIND_MV, M.KIND_BS, M.KIND_BFAR = 0, 1, 16, 17, 18
M.KIND_CHUNK, M.KIND_ENTS, M.KIND_ST, M.KIND_IH, M.KIND_RB = 19, 20, 21, 22, 23
M.KIND_PB = 24
M.KIND_MST = 25
M.FLAG_RELIABLE = 1
local WIRE_HEADS = {}
local function wire_head(version)
  local h = WIRE_HEADS[version]
  if not h then
    h = string.char(0xF3, version)
    WIRE_HEADS[version] = h
  end
  return h
end

-- This client's wire version when it gets binary frames, else nil.
local function binary_to(port)
  local client = storage.f3d and storage.f3d.client
  return client and client.port == port and client.bin or nil
end

-- Whether the client gets binary frames (of wire version `version` or later, default 1): a module
-- writes its message in binary only then.
function M.binary(version)
  local client = storage.f3d and storage.f3d.client
  return client ~= nil and client.bin ~= nil and client.bin >= (version or 1)
end

local function encode(msg)
  msg.k = game.tick
  return helpers.table_to_json(msg)
end

local dg_buf = {}

-- (relay_mux) Clients that come through server/relay.py tell the bridge by `mux` the relay's one extra UDP port
-- (docs/PROTOCOL.md, "The relay's mux socket"). Their datagrams of a tick then leave as frames
-- [client port u16][length u32][bytes] in one buffer per mux port, sent together by end_tick: one send_udp (about
-- 1.5 ms whatever its size) for all of them. Module-local output state only: it decides which socket the bytes leave
-- by, as the batches do, and nothing in storage reads or writes it (a peer that loaded the save knows no mux until the
-- relay says it again, and sends the old way meanwhile).
local MUX_TTL = 300  -- ticks a `mux` is believed without being said again (the relay says it every second)
local MUX_BYTES = 60000
local mux = {}  -- client port -> { port (the mux socket's), tick (when last said) }
local mux_bufs = {}  -- mux port -> { parts, n (parts used), bytes }

-- The mux port this client's datagrams go by, or nil (never said, not said for MUX_TTL ticks, or switched off).
local function mux_for(port)
  local e = mux[port]
  if not e then
    return nil
  end
  if game.tick - e.tick > MUX_TTL then
    mux[port] = nil
    return nil
  end
  if not perf.on("relay_mux") then
    return nil
  end
  return e.port
end

function M.set_mux(port, mux_port)
  local e = mux[port]
  if e then
    e.port, e.tick = mux_port, game.tick
  else
    mux[port] = { port = mux_port, tick = game.tick }
  end
end

function M.forget_mux(port)
  if port then
    mux[port] = nil
  end
end

-- helpers.send_udp as every datagram uses it.
local function raw_send(port, data)
  local who = instance()
  local ok, err
  -- (tr.udp: the engine's send alone, in /f3d-profile's sections.)
  local tu = profile.start()
  if who then
    ok, err = pcall(helpers.send_udp, port, data, who)
  else
    ok, err = pcall(helpers.send_udp, port, data)
  end
  profile.stop("tr.udp", tu)
  if not ok and not warned then
    warned = true
    log("[factorio-3d-bridge] send_udp failed: " .. tostring(err))
  end
  sent_n, sent_bytes = sent_n + 1, sent_bytes + #data
end

local function mux_flush(mux_port, buf)
  if buf.n == 0 then
    return
  end
  local parts, n = buf.parts, buf.n
  local data = table.concat(parts, "", 1, n)
  for i = 1, n do
    parts[i] = nil
  end
  buf.n, buf.bytes = 0, 0
  raw_send(mux_port, data)
end

-- One datagram of `port`'s as a frame on its mux port; false when it cannot (a frame over MUX_BYTES with its header).
local function mux_append(mux_port, port, data)
  if #data + 6 > MUX_BYTES then
    return false
  end
  local buf = mux_bufs[mux_port]
  if not buf then
    buf = { parts = {}, n = 0, bytes = 0 }
    mux_bufs[mux_port] = buf
  end
  if buf.bytes + #data + 6 > MUX_BYTES then
    mux_flush(mux_port, buf)
  end
  local n = buf.n
  buf.parts[n + 1] = string.pack("<BBI4", port % 256, math.floor(port / 256), #data)
  buf.parts[n + 2] = data
  buf.n = n + 2
  buf.bytes = buf.bytes + #data + 6
  return true
end

-- The one place every datagram leaves by (send_datagram and send_batch's gc_lean path). `types` (log only):
-- the datagram's message types and counts.
local function finish_datagram(port, data, types)
  if #data > MAX_DATAGRAM then
    -- Over UDP's limit the OS refuses it (Windows error 10040) and it is lost: say which message, once a type
    -- a load, rather than lose it silently. Its module has to send it in parts (eprops-split).
    local what = types and types_text(types) or type_of(data)
    if not too_big_warned[what] then
      too_big_warned[what] = true
      log("[factorio-3d-bridge] datagram of " .. #data .. " bytes is over UDP's " .. MAX_DATAGRAM
        .. "-byte limit, not sent: " .. what)
    end
    M.too_big = (M.too_big or 0) + 1
    return
  end
  local mux_port = next(mux) ~= nil and mux_for(port)
  if mux_port and mux_append(mux_port, port, data) then
    return
  end
  raw_send(port, data)
end

-- Optional arguments are left out rather than passed as nil. `types` (tracing only): the datagram's
-- message types and counts, for its log line.
local function send_datagram(port, data, types, bin)
  local client = storage.f3d and storage.f3d.client
  if client and client.dq and client.port == port and #data + DG_BYTES <= MAX_DATAGRAM then
    dg_n = dg_n + 1
    if bin then
      data = data .. string.pack("<BBI4I4I4I4", M.KIND_DG, 0, 12, dg_n, game.tick, #data)
    elseif perf.on("gc_lean") then
      local buf = dg_buf
      buf[1], buf[2], buf[3], buf[4], buf[5], buf[6], buf[7], buf[8] =
        data, '\n{"t":"dg","n":', dg_n, ',"k":', game.tick, ',"b":', #data, "}"
      data = table.concat(buf, "", 1, 8)
      buf[1] = nil
    else
      data = data .. '\n{"t":"dg","n":' .. dg_n .. ',"k":' .. game.tick .. ',"b":' .. #data .. "}"
    end
    if profile.tracing() then
      profile.note("f3ddg " .. game.tick .. " " .. dg_n .. " " .. #data .. " " .. (types and types_text(types) or ""))
    end
  end
  finish_datagram(port, data, types)
end

-- Sending a datagram costs the game about a millisecond whatever its size (helpers.send_udp in
-- 2.1.23 on a laptop: 0.6 to 2.7 ms for 100 bytes to 60 KB), and the bridge sent one per message:
-- on a big base belt items alone took 20 a tick, 50 ms. A client that says `b` in its hello gets
-- the messages joined by newlines into datagrams of up to BATCH_BYTES, sent when one fills and at
-- the end of each tick (end_tick). Only what is sent depends on this buffer, never storage.
local BATCH_BYTES = 60000
-- (Tests only: M.test_batch_bytes raises the cap so a batch can pass UDP's limit and meet finish_datagram's guard.)
local PRIO_BYTES = 32768
local BULK_HEADROOM = 12000  -- steady-state headroom inside BATCH_BYTES for immediate messages (mv/rb/bs/ih)
local NACK_RING_SIZE = 256
local NACK_MAX_SCAN = 64
local batches = {}  -- port -> {parts, bytes, binary}: a binary batch's parts are frames (binary: its version)
local batch_pool = {}
-- (dg_stride) With two or more clients each client's batch leaves every second tick, the clients alternating (its
-- slot, given in the order they are first seen): a datagram costs the game about 1.6 ms a client a tick whatever
-- its size (docs/multiplayer/mp-gc-transport.md). Messages keep their own `k`, so some arrive a tick later. A batch
-- with a priority-lane message in it (replies, unblocked deltas: b[4]) or over STRIDE_HOLD_BYTES goes at once.
-- Module-local, deciding only when a datagram leaves: never storage.
local STRIDE_HOLD_BYTES = 16384
local stride_slots, stride_next = {}, 0  -- (only before mp.lua has counted: the slot is s.mp_slot, b[5])
local marking_prio = false  -- the priority lane is being flushed: its batch goes this tick
local types_pool = {}
local single_types = {}
-- Reliable retransmit ring per client port (UDP output cache only, never in storage): port -> { [r % 256] = entry }.
local nack_rings = {}
local nack_ports = setmetatable({}, { __mode = "k" })

local function pop_batch(bin)
  local pn = #batch_pool
  if pn > 0 then
    local b = batch_pool[pn]
    batch_pool[pn] = nil
    b[2] = bin and 2 or 0
    b[3] = bin
    return b
  end
  return { {}, bin and 2 or 0, bin }
end

local function pop_types()
  local pn = #types_pool
  if pn > 0 then
    local t = types_pool[pn]
    types_pool[pn] = nil
    return t
  end
  return {}
end

local function send_batch(port)
  local b = batches[port]
  if not b then
    return
  end
  batches[port] = nil
  local types = batch_types[port]
  batch_types[port] = nil
  if perf.on("gc_lean") then
    local parts, bytes, bin = b[1], b[2], b[3]
    local pn = #parts
    local client = storage.f3d and storage.f3d.client
    local raw_len = bin and bytes or (bytes - 1)
    local add_dg = client and client.dq and client.port == port and raw_len + DG_BYTES <= MAX_DATAGRAM
    if bin then
      local buf, bn = dg_buf, 1
      buf[1] = wire_head(bin)
      for i = 1, pn do
        bn = bn + 1
        buf[bn] = parts[i]
      end
      if add_dg then
        dg_n = dg_n + 1
        bn = bn + 1
        buf[bn] = string.pack("<BBI4I4I4I4", M.KIND_DG, 0, 12, dg_n, game.tick, raw_len)
      end
      local data = table.concat(buf, "", 1, bn)
      for i = 1, bn do
        buf[i] = nil
      end
      if add_dg and profile.tracing() then
        profile.note("f3ddg " .. game.tick .. " " .. dg_n .. " " .. #data .. " " .. (types and types_text(types) or ""))
      end
      finish_datagram(port, data, types)
    elseif add_dg then
      dg_n = dg_n + 1
      local buf, bn = dg_buf, 0
      for i = 1, pn do
        if i > 1 then
          bn = bn + 1
          buf[bn] = "\n"
        end
        bn = bn + 1
        buf[bn] = parts[i]
      end
      buf[bn + 1] = '\n{"t":"dg","n":'
      buf[bn + 2] = dg_n
      buf[bn + 3] = ',"k":'
      buf[bn + 4] = game.tick
      buf[bn + 5] = ',"b":'
      buf[bn + 6] = raw_len
      buf[bn + 7] = "}"
      local data = table.concat(buf, "", 1, bn + 7)
      for i = 1, bn + 7 do
        buf[i] = nil
      end
      if profile.tracing() then
        profile.note("f3ddg " .. game.tick .. " " .. dg_n .. " " .. #data .. " " .. (types and types_text(types) or ""))
      end
      finish_datagram(port, data, types)
    else
      finish_datagram(port, table.concat(parts, "\n"), types)
    end
    for i = 1, pn do
      parts[i] = nil
    end
    b[2], b[3], b[4], b[5] = 0, nil, nil, nil
    batch_pool[#batch_pool + 1] = b
    if types then
      for k in pairs(types) do
        types[k] = nil
      end
      types_pool[#types_pool + 1] = types
    end
    return
  end
  if b[3] then
    send_datagram(port, wire_head(b[3]) .. table.concat(b[1]), types, true)
  else
    send_datagram(port, table.concat(b[1], "\n"), types)
  end
end

-- One message to `port`: JSON text, or with `kind` (a binary client only) a binary body of that frame
-- kind, `t` its type for the trace, `flags` the frame's (M.FLAG_RELIABLE: the body has `r` after `k`).
local function send_raw(port, data, kind, t, flags)
  local client = storage.f3d and storage.f3d.client
  local tracing = profile.tracing()
  local bin = binary_to(port)
  local lean = perf.on("gc_lean")
  local cap = M.test_batch_bytes or BATCH_BYTES
  local types, t_name
  if tracing then
    if lean then
      t_name = t or type_of(data)
    else
      types = {}
      count_type(types, data, t)
    end
  end
  if bin then
    data = string.pack("<BBI4", kind or M.KIND_JSON, flags or 0, #data) .. data
  end
  if not (client and client.b and client.port == port) or #data >= cap then
    send_batch(port)  -- what was queued goes first
    if lean and tracing then
      single_types[t_name] = 1
      send_datagram(port, bin and wire_head(bin) .. data or data, single_types, bin)
      single_types[t_name] = nil
    else
      send_datagram(port, bin and wire_head(bin) .. data or data, types, bin)
    end
    return
  end
  local b = batches[port]
  -- (A `dq` client's datagram ends with its `dg` line: room is kept for it. A batch is all text or
  -- all frames: a hello that changes `bin` starts a new one.)
  local tight = perf.on("batch_pack_tight")
  local dg_res = numbering() and ((tight and bin) and BIN_DG_BYTES or DG_BYTES) or 0
  local sep = (tight and bin) and 0 or 1
  if b and (b[3] ~= bin or b[2] + #data + sep > cap - dg_res) then
    send_batch(port)
    b = nil
  end
  if tracing then
    local all = batch_types[port]
    if lean then
      if not all then
        all = pop_types()
        batch_types[port] = all
      end
      all[t_name] = (all[t_name] or 0) + 1
    elseif not all then
      batch_types[port] = types
    else
      for k, v in pairs(types) do
        all[k] = (all[k] or 0) + v
      end
    end
  end
  if not b then
    b = lean and pop_batch(bin) or { {}, bin and 2 or 0, bin }
    batches[port] = b
  end
  -- (dg_stride) The client's slot (mp.lua, in storage: the same on every peer and kept for the client's life).
  b[5] = storage.f3d and storage.f3d.mp_slot
  b[1][#b[1] + 1] = data
  b[2] = b[2] + #data + (bin and 0 or 1)
  if marking_prio then
    b[4] = true
  end
end

-- A message written in binary by its module (only for a client that gets them: M.binary()): `kind`
-- its frame kind (M.KIND_*), `t` its type (for the trace), `body` its bytes from k on.
function M.send_frame(kind, t, body)
  local client = storage.f3d.client
  if client and client.bin then
    send_raw(client.port, body, kind, t)
  end
end

-- A binary message's body: `scalars` (k first, then the kind's fields) as u32, then one block of
-- numbers first..last of `flat`, `width` 4 or 8 bytes each (signed, little-endian). string.pack is
-- fed up to PACK_RUN numbers a call by table.unpack, with no Lua loop over them (that is where its
-- speed comes from). Throws when a number doesn't fit (callers pcall it and send text instead).
local PACK_RUN = 200
M.PACK_RUN = PACK_RUN
local run_formats = { [4] = {}, [8] = {} }
-- string.pack's format for `count` signed numbers of `width` bytes (made once).
local function run_format(width, count)
  local f = run_formats[width][count]
  if not f then
    f = "<" .. string.rep(width == 4 and "i4" or "i8", count)
    run_formats[width][count] = f
  end
  return f
end
M.run_format = run_format

-- Appends numbers first..last of `flat` to `out` as packed pieces, PACK_RUN numbers a call (none when
-- last < first). Numbers may be numeric strings (belt_sim's lists): string.pack reads them as numbers.
function M.pack_runs(out, flat, first, last, width)
  for i = first, last, PACK_RUN do
    local j = math.min(i + PACK_RUN - 1, last)
    out[#out + 1] = string.pack(run_format(width, j - i + 1), table.unpack(flat, i, j))
  end
end

local function pack_block_as(out, flat, first, last, width)
  out[#out + 1] = string.pack("<BI4", width, math.max(0, last - first + 1))
  M.pack_runs(out, flat, first, last, width)
end

-- One block (width u8, count u32, the numbers) of numbers first..last of `flat` (default all) appended to
-- `out`: 4 bytes each, or 8 when one doesn't fit 32 bits. Throws when neither takes them (a number not
-- whole or not finite): callers pcall and send text instead.
function M.pack_block(out, flat, first, last)
  first, last = first or 1, last or #flat
  local n = #out
  if not pcall(pack_block_as, out, flat, first, last, 4) then
    for i = #out, n + 1, -1 do
      out[i] = nil
    end
    pack_block_as(out, flat, first, last, 8)
  end
end

local pack_out = {}
local head_formats = {}
local function head_format(count)
  local f = head_formats[count]
  if not f then
    f = "<" .. string.rep("I4", count)
    head_formats[count] = f
  end
  return f
end

function M.pack_message(scalars, flat, first, last, width)
  local count = math.max(0, last - first + 1)
  if perf.on("gc_lean") then
    local out = pack_out
    out[1] = string.pack(head_format(#scalars), table.unpack(scalars))
    out[2] = string.pack("<BI4", width, count)
    for i = 3, #out do
      out[i] = nil
    end
    M.pack_runs(out, flat, first, last, width)
    local res = table.concat(out)
    for i = 1, #out do
      out[i] = nil
    end
    return res
  end
  local out = { string.pack("<" .. string.rep("I4", #scalars), table.unpack(scalars)), string.pack("<BI4", width, count) }
  M.pack_runs(out, flat, first, last, width)
  return table.concat(out)
end

-- (dg_stride) How many clients are connected: the first and storage.f3d_extra's.
local function client_count()
  local mp = storage.f3d_mp
  if mp and mp.n then
    return mp.n  -- (mp.lua: live clients only; the first client gone no longer counts)
  end
  local n = 1
  for _ in pairs(storage.f3d_extra or {}) do
    n = n + 1
  end
  return n
end

-- Reads the solo client's effective rate level directly from storage (avoiding a circular require with rate.lua).
local function solo_rate_level()
  local s = storage.f3d
  if not s then
    return 0
  end
  local own = s.rate or 0
  if s.rate_hold then
    return own
  end
  return math.max(own, s.mp_floor or 0, s.gov_level or 0)
end

-- Sends what is waiting for every client; once a tick, after the modules ran.
local stride_ports = {}
function M.end_tick()
  local n_clients = client_count()
  local stride = perf.on("dg_stride")
    and (n_clients >= 2 or (n_clients == 1 and perf.on("call_pace") and solo_rate_level() >= 2))
  if not stride then
    for port in pairs(batches) do
      send_batch(port)
    end
  else
    -- (The ports first: send_batch takes a port out of `batches` while it is walked.)
    local n = 0
    for port in pairs(batches) do
      n = n + 1
      stride_ports[n] = port
    end
    local tick = game.tick
    for i = 1, n do
      local port = stride_ports[i]
      stride_ports[i] = nil
      local b = batches[port]
      local slot = b[5]
      if not slot and n_clients == 1 then
        slot = 0
      elseif not slot then
        slot = stride_slots[port]
        if not slot then
          slot = stride_next
          stride_slots[port] = slot
          stride_next = 1 - stride_next
        end
      end
      -- (Odd (tick + slot): rate.lua's jobs have odd phases on the same (tick + slot), so they leave as read.)
      -- (relay_mux: a muxed client's batch goes every tick: one send_udp carries all the relay's clients.)
      if (tick + slot) % 2 == 1 or b[4] or b[2] >= STRIDE_HOLD_BYTES or (next(mux) ~= nil and mux_for(port)) then
        send_batch(port)
      else
        M.counts_stride = (M.counts_stride or 0) + 1
      end
    end
  end
  for mux_port, buf in pairs(mux_bufs) do
    mux_flush(mux_port, buf)
  end
  if profile.tracing() then
    -- The tick's datagrams and bytes: tools/trace_sends.py reads them beside f3dtrace's times.
    profile.note("f3dsend " .. game.tick .. " " .. sent_n .. " " .. sent_bytes)
  end
  sent_n, sent_bytes = 0, 0
end

-- Reads pending packets; each one arrives later as on_udp_packet_received.
function M.poll()
  local who = instance()
  local ok, err
  if who then
    ok, err = pcall(helpers.recv_udp, who)
  else
    ok, err = pcall(helpers.recv_udp)
  end
  if not ok and not warned then
    warned = true
    log("[factorio-3d-bridge] UDP is unavailable (" .. tostring(err) .. "). Launch Factorio with --enable-lua-udp <port>.")
  end
end

-- A message written as JSON text by its module: `fields`, the fields after t and k, starting
-- with a comma (big lists cost far less as table.concat than through helpers.table_to_json).
local text_buf = {}
local function make_text(t, k, fields)
  local buf = text_buf
  buf[1] = '{"t":"'
  buf[2] = t
  buf[3] = '","k":'
  buf[4] = k
  buf[5] = fields
  buf[6] = "}"
  local s = table.concat(buf, "", 1, 6)
  buf[5] = nil
  return s
end

function M.send_text(t, fields)
  local client = storage.f3d.client
  if client then
    if perf.on("gc_lean") then
      send_raw(client.port, make_text(t, game.tick, fields))
    else
      send_raw(client.port, '{"t":"' .. t .. '","k":' .. game.tick .. fields .. "}")
    end
  end
end

-- The same, stamped with tick `k` instead of this one (a part sent after its update's tick).
function M.send_text_at(t, k, fields)
  local client = storage.f3d.client
  if client then
    if perf.on("gc_lean") then
      send_raw(client.port, make_text(t, k, fields))
    else
      send_raw(client.port, '{"t":"' .. t .. '","k":' .. k .. fields .. "}")
    end
  end
end

-- Bytes of records one part of a long list holds: one message over UDP's 65,507-byte datagram is never sent.
M.LIST_PART_BYTES = 30000

local function record_bytes(v)
  if type(v) == "string" then
    return #v + 3
  end
  return #helpers.table_to_json({ v }) - 1
end

function M.list_bytes(list)
  local n = 0
  for _, v in ipairs(list) do
    n = n + record_bytes(v)
  end
  return n
end

-- The list in parts of at most LIST_PART_BYTES (a bigger record alone), in order; at least one part.
function M.list_parts(list)
  local parts, part, size = {}, {}, 0
  for _, v in ipairs(list) do
    local b = record_bytes(v)
    if size + b > M.LIST_PART_BYTES and size > 0 then
      parts[#parts + 1] = part
      part, size = {}, 0
    end
    part[#part + 1] = v
    size = size + b
  end
  parts[#parts + 1] = part
  return parts
end

-- `msg` with `list` as `l`, through `send`: in several messages with `part` and `parts` when it is too long for
-- one, else one message without them. The client's _gather puts them together.
function M.send_list(send, msg, list)
  local parts = M.list_parts(list)
  for i, l in ipairs(parts) do
    local out = {}
    for k, v in pairs(msg) do
      out[k] = v
    end
    out.l = l
    if #parts > 1 then
      out.part, out.parts = i, #parts
    end
    send(out)
  end
end

function M.send_now(msg, prio)
  local client = storage.f3d.client
  if client then
    if prio then
      local was = marking_prio
      marking_prio = true
      send_raw(client.port, encode(msg))
      marking_prio = was
    else
      send_raw(client.port, encode(msg))
    end
  end
end

local function ensure_prio(s)
  if not s.outbox_prio then
    s.outbox_prio = {}
    s.outbox_prio_head = 1
    s.outbox_prio_tail = 0
  end
  if not s.outbox_chunks then
    s.outbox_chunks = {}
  end
  if not s.outbox_chunk_wait then
    s.outbox_chunk_wait = {}
  end
end

local function track_chunk(s, msg, ckey)
  if not ckey and (msg.t == "chunk" or msg.t == "ents") and msg.cx ~= nil and msg.cy ~= nil then
    ckey = msg.cx .. "," .. msg.cy
  end
  if ckey then
    ensure_prio(s)
    msg.__ckey = ckey
    s.outbox_chunks[ckey] = (s.outbox_chunks[ckey] or 0) + 1
  end
end

local function stamp_entry_si(s, entry, rs)
  if type(entry) == "table" and entry.t ~= "surface" and entry.t ~= "welcome" and entry.__si == nil then
    entry.__si = rs or entry.rs or s.surface_index
  end
end

local function queue_priority(s, entry, cx, cy)
  ensure_prio(s)
  stamp_entry_si(s, entry, nil)
  if cx ~= nil and cy ~= nil then
    local ckey = cx .. "," .. cy
    if (s.outbox_chunks[ckey] or 0) > 0 then
      local wait = s.outbox_chunk_wait[ckey]
      if not wait then
        wait = {}
        s.outbox_chunk_wait[ckey] = wait
      end
      wait[#wait + 1] = entry
      return
    end
  end
  s.outbox_prio_tail = s.outbox_prio_tail + 1
  s.outbox_prio[s.outbox_prio_tail] = entry
end

function M.send_reliable(msg, ckey)
  local s = storage.f3d
  if not s.client then
    return
  end
  if msg.t == "welcome" then
    s.ready_sent = false
  end
  stamp_entry_si(s, msg, nil)
  track_chunk(s, msg, ckey)
  s.outbox_tail = s.outbox_tail + 1
  s.outbox[s.outbox_tail] = msg
end

-- Priority reliable message (player actions: inventory, slots, quickbar, blueprint acks, and entity
-- deltas whose chunk has no snapshot waiting in `outbox`): flushes ahead of bulk chunks/state with `r`
-- assigned at flush time (unless `ready` hasn't flushed yet). Falls back to `outbox` when `prio_queue` is
-- off, or waits in `outbox_chunk_wait[ckey]` until chunk `(cx, cy)` finishes flushing its snapshots.
function M.send_reliable_priority(msg, cx, cy)
  local s = storage.f3d
  if not s.client then
    return
  end
  if not perf.on("prio_queue") then
    return M.send_reliable(msg)
  end
  queue_priority(s, msg, cx, cy)
end

-- Priority binary reliable frame: routes into `outbox_prio` or `outbox_chunk_wait[ckey]`, falling
-- back to `M.send_reliable_frame` when `prio_queue` is off.
function M.send_reliable_frame_priority(kind, t, body, version, cx, cy)
  local s = storage.f3d
  if not s.client then
    return
  end
  if not perf.on("prio_queue") then
    return M.send_reliable_frame(kind, t, body, version)
  end
  queue_priority(s, { t = t, __bin = body, __kind = kind, __v = version }, cx, cy)
end

-- A reliable message written as JSON text by its module (chunk snapshots: world.lua): `fields`, the
-- fields after t, k and r, starting with a comma. helpers.table_to_json in the flush cost 0.3-0.5 ms a
-- KB there, outside the work budget (1.4-2 ms a tick while chunks streamed on the owner's base, 40-65
-- ms ticks in photo mode); the text is made in the module's own slices instead. Kept in the outbox as
-- {t, __text, __ckey?}: the same text on every peer, made from game reads, `r` stamped when flushed.
function M.send_reliable_text(t, fields, ckey)
  local s = storage.f3d
  if not s.client then
    return
  end
  local entry = { t = t, __text = fields }
  stamp_entry_si(s, entry, nil)
  track_chunk(s, entry, ckey)
  s.outbox_tail = s.outbox_tail + 1
  s.outbox[s.outbox_tail] = entry
end

-- A reliable message written in binary by its module (chunk snapshots, `st`), for a client of wire version
-- `version` or later (M.binary): `kind` its frame kind, `t` its type, `body` its bytes after `k` and `r` (the
-- flush puts those in front). Kept in the outbox as {t, __bin, __kind, __v, __ckey?}: the same bytes on every peer,
-- made from game reads, `r` stamped when flushed. A hello that leaves the client below `version` with such
-- messages waiting starts the stream over (session.lua), so the flush never meets one it can't send.
function M.send_reliable_frame(kind, t, body, version, ckey, rs)
  local s = storage.f3d
  if not s.client then
    return
  end
  local entry = { t = t, __bin = body, __kind = kind, __v = version }
  stamp_entry_si(s, entry, rs)
  track_chunk(s, entry, ckey)
  s.outbox_tail = s.outbox_tail + 1
  s.outbox[s.outbox_tail] = entry
end

local EMPTY_LIST = {}
local function states_body(l, lc, ao)
  if perf.on("gc_lean") then
    local out = pack_out
    for i = 1, #out do
      out[i] = nil
    end
    M.pack_block(out, l)
    M.pack_block(out, lc or EMPTY_LIST)
    M.pack_block(out, ao or EMPTY_LIST)
    local res = table.concat(out)
    for i = 1, #out do
      out[i] = nil
    end
    return res
  end
  local out = {}
  M.pack_block(out, l)
  M.pack_block(out, lc or {})
  M.pack_block(out, ao or {})
  return table.concat(out)
end

-- `st`, reliable (movers.lua, belt_switch.lua): `l` [unit, state, ...], optional `lc` and `ao` (left out when
-- empty), as kind 21 for a wire version 3 client (three blocks; one string.pack refuses: as JSON), else JSON.
-- When `priority == true`, routes through the priority reliable lane.
function M.send_states(l, lc, ao, priority)
  lc = lc and #lc > 0 and lc or nil
  ao = ao and #ao > 0 and ao or nil
  if M.binary(3) then
    local ok, body = pcall(states_body, l, lc, ao)
    if ok then
      if priority == true then
        M.send_reliable_frame_priority(M.KIND_ST, "st", body, 3)
      else
        M.send_reliable_frame(M.KIND_ST, "st", body, 3)
      end
      return
    end
  end
  local msg = { t = "st", l = l, lc = lc, ao = ao }
  if priority == true then
    M.send_reliable_priority(msg)
  else
    M.send_reliable(msg)
  end
end

local mst_formats = {}
local function mst_format(pairs_n)
  local f = mst_formats[pairs_n]
  if not f then
    f = "<" .. string.rep("I4I2", pairs_n)
    mst_formats[pairs_n] = f
  end
  return f
end

local function fits_frame(l, first, last)
  for i = first + 1, last, 2 do
    if l[i] >= 65536 then
      return false
    end
  end
  return true
end

local function machine_states_body(l, first, last)
  local out = { string.pack("<I4", (last - first + 1) / 2) }
  for i = first, last, PACK_RUN do
    local j = math.min(i + PACK_RUN - 1, last)
    out[#out + 1] = string.pack(mst_format((j - i + 1) / 2), table.unpack(l, i, j))
  end
  return table.concat(out)
end

-- `mst`, reliable (machine_state.lua): `l` [unit, status + 256 * second byte, ...], at most MST_MOST machines a
-- message (about 50 KB as JSON). As kind 25 for a wire version 12 client: a count u32, then unit u32, status u8,
-- second byte u8 a machine; else, or with a unit number past 32 bits or a value past 16 (a beacon's tiers, hello `mt`),
-- JSON. An empty `l`: the client forgets them all.
M.MST_MOST = 3000
function M.send_machine_states(l)
  for first = 1, math.max(1, #l), 2 * M.MST_MOST do
    local last = math.min(first + 2 * M.MST_MOST - 1, #l)
    local ok, body
    if M.binary(12) and fits_frame(l, first, last) then
      ok, body = pcall(machine_states_body, l, first, last)
    end
    if ok then
      M.send_reliable_frame(M.KIND_MST, "mst", body, 12)
    else
      M.send_reliable({ t = "mst", l = first == 1 and last == #l and l or { table.unpack(l, first, last) } })
    end
  end
end

-- Whether the outbox holds a binary message (session.lua: a hello that drops the client's version below it).
function M.binary_waiting(version)
  local s = storage.f3d
  local min_v = version or 0
  for i = s.outbox_head, s.outbox_tail do
    local msg = s.outbox[i]
    if msg and msg.__bin and msg.__v > min_v then
      return true
    end
  end
  if s.outbox_prio then
    for i = s.outbox_prio_head, s.outbox_prio_tail do
      local msg = s.outbox_prio[i]
      if msg and msg.__bin and msg.__v > min_v then
        return true
      end
    end
  end
  if s.outbox_chunk_wait then
    for _, list in pairs(s.outbox_chunk_wait) do
      for i = 1, #list do
        local msg = list[i]
        if msg and msg.__bin and msg.__v > min_v then
          return true
        end
      end
    end
  end
  return false
end

-- The JSON text of a value for such messages: integers and short strings by hand, anything else (a
-- table of mixed values, a number that isn't finite) through helpers.table_to_json, as before.
local ESCAPES = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }
local function escape_char(c)
  return ESCAPES[c] or string.format("\\u%04x", string.byte(c))
end

function M.json_string(v)
  if v:find('[%c"\\]') then
    v = v:gsub('[%c"\\]', escape_char)
  end
  return '"' .. v .. '"'
end

local function plain_number(v)
  return v == v and v > -1e14 and v < 1e14 and v == math.floor(v)
end

local json_value
-- A list of integers, or nil when it is anything else.
local function int_list(v)
  local n = #v
  if n == 0 then
    return nil
  end
  local c = 0
  for _ in pairs(v) do
    c = c + 1
  end
  if c ~= n then
    return nil
  end
  for i = 1, n do
    local x = v[i]
    if type(x) ~= "number" or not plain_number(x) then
      return nil
    end
  end
  return "[" .. table.concat(v, ",") .. "]"
end

json_value = function(v)
  local t = type(v)
  if t == "number" then
    if plain_number(v) then
      return M.small[v] or tostring(v)
    end
  elseif t == "string" then
    return M.json_string(v)
  elseif t == "boolean" then
    return v and "true" or "false"
  elseif t == "table" then
    local text = int_list(v)
    if text then
      return text
    end
    return helpers.table_to_json(v)
  end
  return helpers.table_to_json({ v }):sub(2, -2)
end

-- An object of string keys (a record's extras) as JSON text, in pairs' order (Factorio's is the same
-- on every peer).
local json_buf = {}
function M.json_object(t)
  if perf.on("gc_lean") then
    local parts, pn = json_buf, 1
    parts[1] = "{"
    local first = true
    for k, v in pairs(t) do
      if not first then
        pn = pn + 1
        parts[pn] = ","
      end
      first = false
      parts[pn + 1] = '"'
      parts[pn + 2] = k
      parts[pn + 3] = '":'
      parts[pn + 4] = json_value(v)
      pn = pn + 4
    end
    pn = pn + 1
    parts[pn] = "}"
    local res = table.concat(parts, "", 1, pn)
    for i = 1, pn do
      parts[i] = nil
    end
    return res
  end
  local parts = {}
  for k, v in pairs(t) do
    parts[#parts + 1] = '"' .. k .. '":' .. json_value(v)
  end
  return "{" .. table.concat(parts, ",") .. "}"
end

-- Lists for a client that says `z` in its hello are delta-coded: in each part, every number is
-- the difference from the same field of the record before it. Neighbours in these lists sit
-- next to each other in the world (items lane by lane, inserters and movers by chunk), so the
-- differences are short: belt items take about 12 bytes instead of 27.
local function compact()
  local c = storage.f3d.client
  return c and c.z
end

-- Text of the small numbers delta-coded lists are mostly made of.
local small = {}
for v = -4096, 4096 do
  small[v] = tostring(v)
end

-- For lists written elsewhere (belt items write their parts over the ticks they are read in):
-- whether the client wants them delta-coded, and the text of small numbers.
M.compact = compact
M.small = small

-- The text of one part: numbers first..last of `flat` (groups of `width`), delta-coded for a `z`
-- client.
local slice_buf = {}
function M.encode_groups(flat, width, first, last)
  if not compact() then
    return table.concat(flat, ",", first, last)
  end
  local n = last - first + 1
  if n <= 0 then
    return ""
  end
  local lean = perf.on("gc_lean")
  local slice = lean and slice_buf or {}
  for i = first, math.min(first + width - 1, last) do
    slice[i - first + 1] = flat[i]
  end
  -- Differences are mostly small: their text comes from a table, which is faster than
  -- table.concat formatting each number.
  for i = first + width, last do
    local v = flat[i] - flat[i - width]
    slice[i - first + 1] = small[v] or v
  end
  return lean and table.concat(slice, ",", 1, n) or table.concat(slice, ",")
end

-- Sends parts made by encode_groups as `t` messages stamped with tick `k` (at least one, empty).
-- `extra`, optional: more fields for every part, as JSON text starting with a comma; `tails`,
-- optional: more for single parts, by part, written after the list. Returns the bytes sent.
local part_buf = {}
function M.send_parts(t, k, bodies, extra, tails)
  local client = storage.f3d.client
  if not client then
    return
  end
  local parts = math.max(1, #bodies)
  local bytes = 0
  if perf.on("gc_lean") then
    local buf = part_buf
    buf[1] = '{"t":"'
    buf[2] = t
    buf[3] = '","k":'
    buf[4] = k
    buf[5] = ',"parts":'
    buf[6] = parts
    buf[7] = client.z and ',"z":1' or ""
    buf[8] = extra or ""
    buf[9] = ',"part":'
    local head = table.concat(buf, "", 1, 9)
    buf[1] = head
    buf[3] = ',"l":['
    buf[5] = "]"
    buf[7] = "}"
    for part = 1, parts do
      buf[2] = part
      buf[4] = bodies[part] or ""
      buf[6] = tails and tails[part] or ""
      local text = table.concat(buf, "", 1, 7)
      bytes = bytes + #text
      send_raw(client.port, text)
    end
    buf[1], buf[4], buf[6], buf[8] = nil, nil, nil, nil
    return bytes
  end
  local head = '{"t":"' .. t .. '","k":' .. k .. ',"parts":' .. parts .. (client.z and ',"z":1' or "") .. (extra or "") .. ',"part":'
  for part = 1, parts do
    local text = head .. part .. ',"l":[' .. (bodies[part] or "") .. "]" .. (tails and tails[part] or "") .. "}"
    bytes = bytes + #text
    send_raw(client.port, text)
  end
  return bytes
end

-- `flat` is groups of `width` numbers; sent as `t` messages of at most `per` groups, parts
-- sharing the tick `k`. An empty list is still sent, as one empty part.
--
-- These are the biggest messages (thousands of belt items ten times a second), and
-- helpers.table_to_json was most of their cost (measured with tools/busy_base.py), so the JSON is
-- written here: the numbers are integers, which table.concat writes as JSON does.
-- `extra`, optional: more fields for every part, as JSON text starting with a comma. Returns the
-- bytes sent (nil without a client).
local bodies_buf = {}
function M.send_groups(t, flat, width, per, extra)
  if not storage.f3d.client then
    return
  end
  local n = per * width
  local lean = perf.on("gc_lean")
  local bodies = lean and bodies_buf or {}
  local count = math.max(1, math.ceil(#flat / n))
  for part = 1, count do
    bodies[part] = M.encode_groups(flat, width, (part - 1) * n + 1, math.min(part * n, #flat))
  end
  if lean then
    for i = count + 1, #bodies do
      bodies[i] = nil
    end
  end
  local bytes = M.send_parts(t, game.tick, bodies, extra)
  if lean then
    for i = 1, count do
      bodies[i] = nil
    end
  end
  return bytes
end

-- `list` is records (arrays) whose first four numbers are delta-coded for a `z` client; anything
-- after them (a mover's orientation) stays as is.
-- `p`, optional: the ticks until the next such list (rate.lua), for the client's gliding.
function M.send_records(t, list, per, p)
  local z = compact()
  local parts = math.max(1, math.ceil(#list / per))
  for part = 1, parts do
    local slice = {}
    local first = (part - 1) * per + 1
    for i = first, math.min(part * per, #list) do
      local rec = list[i]
      if z and i > first then
        local prev, coded = list[i - 1], {}
        for j = 1, #rec do
          coded[j] = j <= 4 and rec[j] - prev[j] or rec[j]
        end
        rec = coded
      end
      slice[#slice + 1] = rec
    end
    M.send_now({ t = t, part = part, parts = parts, z = z and 1 or nil, p = p, l = slice })
  end
end

function M.backlog()
  local s = storage.f3d
  local n = s.outbox_tail - s.outbox_head + 1
  if s.outbox_prio then
    n = n + (s.outbox_prio_tail - s.outbox_prio_head + 1)
  end
  if s.outbox_chunk_wait then
    for _, list in pairs(s.outbox_chunk_wait) do
      n = n + #list
    end
  end
  return n
end

function M.reset()
  local s = storage.f3d
  local port = s.client and s.client.port or nack_ports[s]
  if port then
    nack_rings[port] = nil
  end
  if nack_ports[s] then
    nack_rings[nack_ports[s]] = nil
    nack_ports[s] = nil
  end
  s.rseq = 0
  s.outbox = {}
  s.outbox_head = 1
  s.outbox_tail = 0
  s.outbox_prio = {}
  s.outbox_prio_head = 1
  s.outbox_prio_tail = 0
  s.outbox_chunks = {}
  s.outbox_chunk_wait = {}
  s.ready_sent = nil
end

-- Resends up to `NACK_MAX_SCAN` reliable messages matching `r_list` from this client's module-local
-- ring buffer without mutating `s.rseq` or `storage`. Returns `(hits, misses)` lists of integers.
function M.retransmit(r_list)
  local s = storage.f3d
  local client = s and s.client
  if not client or type(r_list) ~= "table" then
    return {}, {}
  end
  local prev_port = nack_ports[s]
  if prev_port and prev_port ~= client.port then
    nack_rings[prev_port] = nil
    nack_rings[client.port] = nil
    nack_ports[s] = client.port
  end
  local ring = nack_rings[client.port]
  local hits, misses = {}, {}
  local count = math.min(#r_list, NACK_MAX_SCAN)
  local cbin = client.bin or 0
  for i = 1, count do
    local r = r_list[i]
    if type(r) == "number" and r == r and r >= 0 and r < 1e14 and r == math.floor(r) then
      local entry = ring and ring[r % NACK_RING_SIZE]
      if entry and entry.r == r and (not entry.bin or cbin >= entry.v) then
        send_raw(client.port, entry.data, entry.kind, entry.t, entry.flags)
        hits[#hits + 1] = r
      else
        misses[#misses + 1] = r
      end
    end
  end
  return hits, misses
end

local function port_ring(s, client)
  if not client then
    return nil
  end
  local prev_port = nack_ports[s]
  if prev_port and prev_port ~= client.port then
    nack_rings[prev_port] = nil
    nack_rings[client.port] = nil
  end
  nack_ports[s] = client.port
  local ring = nack_rings[client.port]
  if not ring then
    ring = {}
    nack_rings[client.port] = ring
  end
  return ring
end

local function flush_budget()
  local budget = settings.global["f3d-bytes-per-tick"].value
  if photo.on() then
    budget = budget * photo.BYTES -- a screenshot loading its chunks (photo.lua)
  end
  return budget, math.max(budget, PRIO_BYTES)
end

local function flush_message(s, client, ring, msg)
  msg.__si = nil
  s.rseq = s.rseq + 1
  msg.r = s.rseq
  if msg.t == "ready" then
    s.ready_sent = true
  end
  -- (A message its module wrote as text, send_reliable_text: no table_to_json here.)
  local data, sent_bytes
  local did_send = false
  if msg.__bin then
    data = string.pack("<I4I4", game.tick, msg.r) .. msg.__bin
    sent_bytes = #data
    if client and (client.bin or 0) >= msg.__v then
      send_raw(client.port, data, msg.__kind, msg.t, M.FLAG_RELIABLE)
      did_send = true
    end
  else
    if msg.__text then
      if perf.on("gc_lean") then
        local buf = text_buf
        buf[1] = '{"t":"'
        buf[2] = msg.t
        buf[3] = '","k":'
        buf[4] = game.tick
        buf[5] = ',"r":'
        buf[6] = msg.r
        buf[7] = msg.__text
        buf[8] = "}"
        data = table.concat(buf, "", 1, 8)
        buf[7] = nil
      else
        data = '{"t":"' .. msg.t .. '","k":' .. game.tick .. ',"r":' .. msg.r .. msg.__text .. "}"
      end
    else
      data = encode(msg)
    end
    sent_bytes = #data
    if client then
      send_raw(client.port, data)
      did_send = true
    end
  end
  if did_send and ring then
    if msg.r == 1 then
      ring = {}
      nack_rings[client.port] = ring
    end
    local slot = msg.r % NACK_RING_SIZE
    local entry = perf.on("gc_lean") and ring[slot]
    if entry then
      entry.r = msg.r
      entry.data = data
      entry.kind = msg.__bin and msg.__kind or nil
      entry.t = msg.t
      entry.flags = msg.__bin and M.FLAG_RELIABLE or nil
      entry.bin = msg.__bin ~= nil
      entry.v = msg.__v or 0
    else
      ring[slot] = {
        r = msg.r,
        data = data,
        kind = msg.__bin and msg.__kind or nil,
        t = msg.t,
        flags = msg.__bin and M.FLAG_RELIABLE or nil,
        bin = msg.__bin ~= nil,
        v = msg.__v or 0,
      }
    end
  end
  return sent_bytes, ring
end

-- Flushes only `outbox_prio` (up to `math.max(budget, PRIO_BYTES)`): used at the end of `serve()`
-- when `flush_end` is on so interactive replies and unblocked deltas leave on the same tick.
function M.flush_priority()
  local s = storage.f3d
  if not s or not s.client or s.ready_sent == false then
    return
  end
  ensure_prio(s)
  if s.outbox_prio_head > s.outbox_prio_tail then
    return
  end
  local client = s.client
  local ring = port_ring(s, client)
  local _, prio_budget = flush_budget()
  -- prio_cap: counts what M.flush already sent this tick, so the tick's total stays within the
  -- priority budget (two full budgets in one tick overran the ~64 KB Windows keeps unread).
  local sent = 0
  if perf.on("prio_cap") and s.flush_sent_tick == game.tick then
    sent = s.flush_sent or 0
  end
  while s.outbox_prio_head <= s.outbox_prio_tail and sent < prio_budget do
    local msg = s.outbox_prio[s.outbox_prio_head]
    s.outbox_prio[s.outbox_prio_head] = nil
    s.outbox_prio_head = s.outbox_prio_head + 1
    local bytes
    marking_prio = true
    bytes, ring = flush_message(s, client, ring, msg)
    marking_prio = false
    sent = sent + bytes
  end
  if s.outbox_prio_head > s.outbox_prio_tail then
    s.outbox_prio_head = 1
    s.outbox_prio_tail = 0
  end
end

local function bulk_wire_bytes(msg, client)
  local bin = client and client.bin
  if msg.__bin then
    if bin and bin >= msg.__v then
      return 14 + #msg.__bin
    end
    return 0
  end
  if msg.__text then
    return #msg.__text + 28 + (bin and 6 or 1)
  end
  return 0
end

function M.flush()
  local s = storage.f3d
  ensure_prio(s)
  local client = s.client
  local ring = port_ring(s, client)
  local budget, prio_budget = flush_budget()
  local tight = perf.on("batch_pack_tight")
  local bulk_budget = budget
  if tight and s.ready_sent ~= false and client and client.b and not photo.on() and not M.test_batch_bytes then
    local bin = client.bin ~= nil
    local dg_res = client.dq and (bin and BIN_DG_BYTES or DG_BYTES) or 0
    local wire_head_len = bin and 2 or 0
    local tight_cap = math.max(1, BATCH_BYTES - dg_res - wire_head_len - BULK_HEADROOM)
    bulk_budget = math.min(budget, tight_cap)
  end
  local wire_extra = (tight and client) and (client.bin and 6 or 1) or 0
  local sent = 0
  while true do
    local msg
    local prio = false
    if s.ready_sent ~= false and s.outbox_prio_head <= s.outbox_prio_tail and sent < prio_budget then
      prio = true
      msg = s.outbox_prio[s.outbox_prio_head]
      s.outbox_prio[s.outbox_prio_head] = nil
      s.outbox_prio_head = s.outbox_prio_head + 1
    elseif s.outbox_head <= s.outbox_tail and sent < bulk_budget then
      local peek = s.outbox[s.outbox_head]
      if tight and sent > 0 and bulk_budget < budget then
        local est = bulk_wire_bytes(peek, client)
        if est > 0 and sent + est > bulk_budget then
          break
        end
      end
      msg = peek
      s.outbox[s.outbox_head] = nil
      s.outbox_head = s.outbox_head + 1
      if msg.__ckey then
        local ckey = msg.__ckey
        msg.__ckey = nil
        local n = (s.outbox_chunks[ckey] or 0) - 1
        if n > 0 then
          s.outbox_chunks[ckey] = n
        else
          s.outbox_chunks[ckey] = nil
          local wait = s.outbox_chunk_wait[ckey]
          if wait then
            s.outbox_chunk_wait[ckey] = nil
            if type(wait) == "table" then
              for i = 1, #wait do
                s.outbox_prio_tail = s.outbox_prio_tail + 1
                s.outbox_prio[s.outbox_prio_tail] = wait[i]
              end
            end
          end
        end
      end
    else
      break
    end
    local bytes
    marking_prio = prio
    bytes, ring = flush_message(s, client, ring, msg)
    marking_prio = false
    sent = sent + bytes + wire_extra
  end
  s.flush_sent_tick = game.tick
  s.flush_sent = sent
  if s.outbox_head > s.outbox_tail then
    s.outbox_head = 1
    s.outbox_tail = 0
  end
  if s.outbox_prio_head > s.outbox_prio_tail then
    s.outbox_prio_head = 1
    s.outbox_prio_tail = 0
  end
end

return M
