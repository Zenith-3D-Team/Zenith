# One datagram a tick for the clients that come through the relay (relay_mux; transport.lua, session.lua `mux`,
# docs/PROTOCOL.md "The relay's mux socket", docs/multiplayer/mp-gc-transport.md step 5). Four clients: A and B
# batch (hello `b`) and say `mux`, C batches and does not, D does not batch and says `mux`.
import collections

MX_A = CLIENT_PORT
MX_B = CLIENT_PORT + 32
MX_C = CLIENT_PORT + 33
MX_D = CLIENT_PORT + 34
MX_PORTS = (MX_A, MX_B, MX_C, MX_D)
MX_MUX = 34290
mx_sids = {MX_A: "mx-a", MX_B: "mx-b", MX_C: "mx-c", MX_D: "mx-d"}
mx_hello_extra = {MX_A: {"b": 1}, MX_B: {"b": 1}, MX_C: {"b": 1}, MX_D: {}}
mx_expect = {}  # port -> the next reliable number
mx_marks = {p: [] for p in MX_PORTS}  # the markers each client was sent, in order (their numbers)
mx_counter = [0]

# The fake hands a datagram to Python as text unless it starts with 0xF3; a mux datagram starts with a port, so
# it is recorded as hex and flagged, as a binary one is.
lua.execute("""
  local real = helpers.send_udp
  MX_REAL_SEND_UDP = real
  helpers.send_udp = function(port, data, who)
    if port == %d then
      assert(who == nil or who == 0)
      F.sent[#F.sent + 1] = { port, (data:gsub(".", function(c) return string.format("%%02x", c:byte()) end)), true }
      return
    end
    return real(port, data, who)
  end
""" % MX_MUX)
mx_mark = lua.eval("""function(n)
  local session = package.loaded["scripts.session"]
  local transport = package.loaded["scripts.transport"]
  session.each_client(function()
    local c = storage.f3d.client
    if c then
      transport.send_now({ t = "msg", text = "mk" .. n .. "-" .. c.port })
    end
  end)
end""")
mx_big = lua.eval("""function(port, text)
  local session = package.loaded["scripts.session"]
  local transport = package.loaded["scripts.transport"]
  session.each_client(function()
    local c = storage.f3d.client
    if c and c.port == port then
      transport.send_now({ t = "msg", text = text })
    end
  end)
end""")
# Everything in storage (the clients' states, the shared tables), as a string: what `mux` must not change.
mx_dump = lua.eval("""function()
  local seen, out = {}, {}
  local function walk(v, path)
    local tv = type(v)
    if tv == "table" then
      if seen[v] then
        out[#out + 1] = path .. "=<seen>"
        return
      end
      seen[v] = true
      local keys = {}
      for k in pairs(v) do
        keys[#keys + 1] = k
      end
      table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
      for _, k in ipairs(keys) do
        walk(v[k], path .. "." .. tostring(k))
      end
    elseif tv == "number" or tv == "string" or tv == "boolean" then
      out[#out + 1] = path .. "=" .. tostring(v)
    else
      out[#out + 1] = path .. ":" .. tv
    end
  end
  walk(storage.f3d, "f3d")
  walk(storage.f3d_extra, "extra")
  walk(storage.f3d_mp, "mp")
  walk(storage.f3d_gov, "gov")
  return table.concat(out, "\\n")
end""")


def mx_bytes(data):
    return data if isinstance(data, bytes) else data.encode("utf-8", "surrogateescape")


def mx_perf(param):
    F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": param}))


def mx_frames(data):
    """A mux datagram's frames: [(client port, bytes)], and whether the whole datagram was frames."""
    out, at = [], 0
    while at + 6 <= len(data):
        port, n = struct.unpack_from("<HI", data, at)
        out.append((port, data[at + 6:at + 6 + n]))
        if at + 6 + n > len(data):
            return out, False
        at += 6 + n
    return out, at == len(data)


def mx_hello(port, w=1):
    send({"t": "hello", "v": 1, "sid": mx_sids[port], "w": w, **mx_hello_extra[port]}, port=port)


def mx_run(n, mark=True, hello=MX_PORTS):
    """n ticks, one marker a client each tick, a keepalive hello each 20 ticks from the clients in `hello`.
    Returns {sends: [(tick, "mux"|"own", port, bytes)], msgs: {port: [message]}, per_tick_mux: [datagrams on the mux
    port each tick]}. Every message is checked against the protocol and the reliable numbers for gaps."""
    sends, msgs, per_tick = [], {p: [] for p in MX_PORTS}, []
    for _ in range(n):
        now = int(g.game.tick)
        for port in hello:
            if now % 20 == 0:
                mx_hello(port)
        if mark:
            mx_counter[0] += 1
            mx_mark(mx_counter[0])
            for p in MX_PORTS:
                if p in hello:
                    mx_marks[p].append(mx_counter[0])
        tick(1)
        muxed = 0
        for item in F.take_sent().values():
            port, data = item[1], sent_data(item)
            if port == MX_MUX:
                muxed += 1
                frames, whole = mx_frames(data)
                check(whole and len(data) <= 60000, f"relay mux: a mux datagram is whole frames within 60000 bytes: {len(data)}")
                for cport, payload in frames:
                    sends.append((now + 1, "mux", cport, payload))
            else:
                sends.append((now + 1, "own", port, data))
        per_tick.append(muxed)
    for _, kind, port, payload in sends:
        for msg in protocol.split_datagram(payload):
            for problem in protocol.problems(msg):
                check(False, f"relay mux: protocol: {problem}")
            msgs.setdefault(port, []).append(msg)
            if "r" in msg:
                if msg["t"] == "welcome" or port not in mx_expect:
                    mx_expect[port] = msg["r"]
                check(msg["r"] == mx_expect[port],
                      f"relay mux: reliable numbers go on without gap or repeat on port {port}: {msg['r']} vs {mx_expect[port]}")
                mx_expect[port] = msg["r"] + 1
    return {"sends": sends, "msgs": msgs, "per_tick": per_tick}


def mx_marker_numbers(run, port):
    return [int(m["text"][2:].split("-")[0]) for m in run["msgs"].get(port, [])
            if m.get("t") == "msg" and str(m.get("text", "")).startswith("mk") and str(m["text"]).endswith("-%d" % port)]


def mx_markers_ok(run, port, n=60):
    """The client's markers came each once and in order: consecutive numbers, `n` of them give or take the one a
    dg_stride turn holds back across the run's end (or brings in from the run before)."""
    nums = mx_marker_numbers(run, port)
    return n - 1 <= len(nums) <= n + 1 and all(b == a + 1 for a, b in zip(nums, nums[1:])) and set(nums) <= set(mx_marks[port])


def mx_kinds(run, port):
    return collections.Counter(k for _, k, p, _ in run["sends"] if p == port)


def mx_types(run, port):
    return collections.Counter(m.get("t") for m in run["msgs"].get(port, []))


# --- four clients ----------------------------------------------------------------------------------------------
mx_was_mp = F.multiplayer
F.multiplayer = True
g.storage.f3d_extra = lua.table()
send({"t": "bye"})
tick(2)
for mx_port in MX_PORTS:
    mx_hello(mx_port, 0)
    tick(3)
for mx_i in range(40):  # (the welcome, ready and first chunks)
    for mx_port in MX_PORTS:
        if mx_i % 20 == 0:
            mx_hello(mx_port)
    tick(1)
F.take_sent()
mx_perf("relay_mux default")

# No `mux` said: everything goes on the clients' own ports, none to the mux port.
run = mx_run(60)
check(all(mx_kinds(run, p).get("mux", 0) == 0 and mx_kinds(run, p)["own"] > 0 for p in MX_PORTS) and sum(run["per_tick"]) == 0,
      f"relay mux: no `mux` said: every datagram on its client's own port, none on the mux port: {[mx_kinds(run, p) for p in MX_PORTS]}")
for mx_port in MX_PORTS:
    check(mx_markers_ok(run, mx_port),
          f"relay mux: no mux, port {mx_port}: its 60 markers each once, in order: {mx_marker_numbers(run, mx_port)[:3]}")
plain_types = {p: mx_types(run, p) for p in MX_PORTS}
mx_marks = {p: [] for p in MX_PORTS}

# The port `mux` names is not stored, it is not input, and only a connected client's counts. Stored is that the client
# came through the relay (`rl`: chat_lines.lua, permissions.lua), which one whose hello says `rl` has already.
lua.execute("storage.f3d.last_input = nil")
mx_before = mx_dump().split("\n")
check(g.storage.f3d.client.port == MX_A and not g.storage.f3d.client.rl, "relay mux: A's hello said nothing of the relay")
send({"t": "mux", "p": MX_MUX}, port=MX_A)
mx_after = mx_dump().split("\n")
mx_changed = [sorted((collections.Counter(a) - collections.Counter(b)).elements()) for a, b in ((mx_before, mx_after), (mx_after, mx_before))]
check(mx_changed == [["f3d.client.rl=false"], ["f3d.client.rl=true"]],
      f"relay mux: a first `mux` of a client whose hello says no `rl` stores that it came through the relay, nothing else: {mx_changed}")
send({"t": "mux", "p": MX_MUX}, port=MX_A)
check(mx_dump().split("\n") == mx_after, "relay mux: a `mux` changes nothing in storage")
check(lua.eval("storage.f3d.last_input") is None, "relay mux: a `mux` is not a player's input (mp_idle's last_input untouched)")
send({"t": "mux", "p": MX_MUX}, port=MX_B)
send({"t": "mux", "p": MX_MUX}, port=MX_D)
mx_stray = CLIENT_PORT + 99
send({"t": "mux", "p": MX_MUX}, port=mx_stray)  # no client there
for bad in (0, 65536, 3.5, "x", None, True, -4):
    send({"t": "mux", "p": bad}, port=MX_C)  # (not a port: ignored, C stays unmuxed)
send({"t": "mux"}, port=MX_C)

# A, B and D go by the mux port, one datagram a tick for all three, each frame holding its client's bytes; C keeps its
# own port and its dg_stride turn (not every tick).
tick(1)
F.take_sent()
run = mx_run(60)
check(all(n == 1 for n in run["per_tick"]), f"relay mux: one datagram a tick on the mux port for all three: {run['per_tick']}")
for mx_port in (MX_A, MX_B, MX_D):
    kinds = mx_kinds(run, mx_port)
    check(kinds["own"] == 0 and kinds["mux"] >= 60, f"relay mux: port {mx_port}: nothing on its own port, all in the mux datagram: {kinds}")
    check(mx_markers_ok(run, mx_port) and len(mx_marker_numbers(run, mx_port)) == 60,
          f"relay mux: port {mx_port}: its 60 markers each once, in order, in its own frames")
kinds = mx_kinds(run, MX_C)
check(kinds["mux"] == 0 and 20 <= kinds["own"] <= 40,
      f"relay mux: C (no `mux`) keeps its own port and its dg_stride turns (every second tick, not every tick): {kinds}")
check(mx_markers_ok(run, MX_C), "relay mux: C's markers come each once, in order")
mux_types = {p: mx_types(run, p) for p in MX_PORTS}
mx_marks = {p: [] for p in MX_PORTS}

# relay_mux off: the same messages per client, the same reliable numbers (the gap check above went on across the
# switch), every datagram on its own port.
mx_perf("relay_mux off")
run_off = mx_run(60)
check(sum(run_off["per_tick"]) == 0 and all(mx_kinds(run_off, p).get("mux", 0) == 0 for p in MX_PORTS),
      "relay_mux off: nothing on the mux port, however fresh the `mux` was")
for mx_port in MX_PORTS:
    check(mx_markers_ok(run_off, mx_port), f"relay_mux off: port {mx_port}: its markers each once, in order")
    off_types = mx_types(run_off, mx_port)
    # (The periodic jobs' phases move between two runs, so only what comes every tick or every second tick is compared;
    # the numbering and protocol checks in mx_run cover the rest, across the switch.)
    diff = {t: (mux_types[mx_port][t], off_types[t]) for t in ("msg", "me") if abs(mux_types[mx_port][t] - off_types[t]) > 1}
    check(not diff and mux_types[mx_port]["me"] >= 29, f"relay_mux: port {mx_port}: the same `me` and markers with it on and off over 60 ticks: {diff}")
mx_marks = {p: [] for p in MX_PORTS}
mx_perf("relay_mux default")
run = mx_run(10)
check(all(n == 1 for n in run["per_tick"]), "relay_mux back on: the mux datagrams again, with no new `mux` (the entries are fresh)")
mx_marks = {p: [] for p in MX_PORTS}

# The 60,000-byte split: two clients' 20 KB messages a tick do not fit one mux datagram: two, each frame whole.
mx_text = lambda tag: tag + "q" * 19990
for mx_tag, mx_who in (("A1-", MX_A), ("A2-", MX_A), ("B1-", MX_B), ("B2-", MX_B)):
    mx_big(mx_who, mx_text(mx_tag))
tick(1)
split, kinds_own, got_big = 0, [], {}
for item in F.take_sent().values():
    if item[1] == MX_MUX:
        split += 1
        frames, whole = mx_frames(sent_data(item))
        check(whole and len(sent_data(item)) <= 60000, f"relay mux split: each mux datagram is whole frames of at most 60000 bytes: {len(sent_data(item))}")
        for cport, payload in frames:
            for m in protocol.split_datagram(payload):
                if str(m.get("text", ""))[:3] in ("A1-", "A2-", "B1-", "B2-"):
                    got_big.setdefault(cport, []).append(m["text"][:2])
    else:
        kinds_own.append(item[1])
check(split == 2 and got_big.get(MX_A) == ["A1", "A2"] and got_big.get(MX_B) == ["B1", "B2"],
      f"relay mux split: 4 x 20 KB over two clients leave in {split} mux datagrams, each client's pieces whole and in order: {got_big}")
check(MX_A not in kinds_own and MX_B not in kinds_own, "relay mux split: nothing of theirs on their own ports")
tick(2)
F.take_sent()

# A datagram of 59,994 bytes still fits a frame (6 + 59,994 = 60,000), one of 59,995 goes the old way on D's own port.
# (D does not batch: its datagram is the message alone.)
mx_perf("relay_mux off")
mx_big(MX_D, "x" * 1000)
tick(1)
mx_sizes = [len(sent_data(i)) for i in F.take_sent().values() if i[1] == MX_D and len(sent_data(i)) > 1000]
mx_perf("relay_mux default")
check(len(mx_sizes) == 1, f"relay mux boundary: found D's 1000-character message: {mx_sizes}")
mx_base = mx_sizes[0] - 1000 if mx_sizes else 0
for mx_over, mx_kind in ((0, "mux"), (1, "own")):
    mx_big(MX_D, "x" * (59994 - mx_base + mx_over))
    tick(1)
    mx_seen = []
    for item in F.take_sent().values():
        data = mx_bytes(sent_data(item))
        if item[1] == MX_MUX:
            for cport, payload in mx_frames(data)[0]:
                if cport == MX_D and len(payload) > 1000:
                    mx_seen.append(("mux", len(payload)))
        elif item[1] == MX_D and len(data) > 1000:
            mx_seen.append(("own", len(data)))
    check(mx_seen == [(mx_kind, 59994 + mx_over)],
          f"relay mux boundary: a {59994 + mx_over}-byte datagram goes by {mx_kind}: {mx_seen}")

# An entry not renewed for 300 ticks falls back to the client's own port; say it again and it is back.
mx_marks = {p: [] for p in MX_PORTS}
run = mx_run(1)
check(run["per_tick"] == [1], "relay mux expiry: mux before")
send({"t": "mux", "p": MX_MUX}, port=MX_A)  # A renewed now; B and D are as old as the last time they said it
mx_age_at = int(g.game.tick)
run = mx_run(270, hello=MX_PORTS)  # B and D said it more than 300 ticks ago by the end of this
mux_seen = collections.Counter()
for tk, kind, port, payload in run["sends"]:
    mux_seen[(port, kind)] += 1
check(mux_seen[(MX_A, "mux")] > 0 and mux_seen[(MX_A, "own")] == 0, "relay mux expiry: A, renewed, still goes by mux")
check(mux_seen[(MX_B, "own")] > 0 and mux_seen[(MX_B, "mux")] > 0 and mux_seen[(MX_D, "own")] > 0,
      f"relay mux expiry: B and D go by mux first, then by their own ports once their entries are 300 ticks old: {dict(mux_seen)}")
mx_flip = min((tk for tk, kind, port, _ in run["sends"] if port == MX_B and kind == "own"), default=None)
mx_last_mux = max((tk for tk, kind, port, _ in run["sends"] if port == MX_B and kind == "mux"), default=None)
check(mx_flip is not None and mx_last_mux is not None and mx_last_mux < mx_flip and mx_flip - mx_last_mux <= 2,
      f"relay mux expiry: B's last mux tick {mx_last_mux}, first own tick {mx_flip}: one clean switch")
for mx_port in (MX_B, MX_D):
    send({"t": "mux", "p": MX_MUX}, port=mx_port)
run = mx_run(3)
check(all(mx_kinds(run, p).get("own", 0) == 0 for p in (MX_A, MX_B, MX_D)), "relay mux expiry: said again, B and D go by mux again")

send({"t": "mux", "p": MX_MUX}, port=MX_A)
# A `bye` drops the entry: the client that comes back (a new connection) has none until it is said again.
mx_marks = {p: [] for p in MX_PORTS}
send({"t": "bye"}, port=MX_B)
tick(2)
F.take_sent()
send({"t": "hello", "v": 1, "sid": "mx-b2", "w": 0, "b": 1}, port=MX_B)
mx_sids[MX_B] = "mx-b2"
mx_expect.pop(MX_B, None)
tick(3)
F.take_sent()
run = mx_run(40)
check(mx_kinds(run, MX_B)["mux"] == 0 and mx_kinds(run, MX_B)["own"] > 0,
      f"relay mux bye: after a bye the client's entry is gone (its datagrams go by its own port again): {mx_kinds(run, MX_B)}")
check(mx_kinds(run, MX_A)["own"] == 0 and mx_kinds(run, MX_A)["mux"] > 0, "relay mux bye: the others still go by mux")
send({"t": "mux", "p": MX_MUX}, port=MX_B)
run = mx_run(10)
check(mx_kinds(run, MX_B)["own"] == 0, "relay mux bye: said again, it goes by mux")

# Leave the world as found.
lua.execute("helpers.send_udp = MX_REAL_SEND_UDP MX_REAL_SEND_UDP = nil")
mx_perf("relay_mux default")
for mx_port in (MX_A, MX_B, MX_C, MX_D):
    send({"t": "bye"}, port=mx_port)
tick(2)
F.take_sent()
F.multiplayer = mx_was_mp
g.storage.f3d_extra = lua.table()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(3)
take()
