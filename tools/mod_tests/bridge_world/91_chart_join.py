# Bridge test slice 91_chart_join.py
# A peer that joins a multiplayer game (or loads the save) while the far view's chart is being scanned, or just after
# a far chunk was cached, has `storage` and none of the modules' local state. What lod.lua writes to storage and sends
# must be the same on it as on the peers that were there, tick by tick: Factorio's lockstep compares every tick.
# On 0.3.3 the joiner skipped the chunks already scanned for some ticks while the others went on.

fresh_world()
cj_raw_next, cj_raw_pairs = g.next, g.pairs
cj_src16 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
lua.execute(cj_src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
lua.execute("""
-- A surface of 5,000 chunks. An iterator lists those there were when it was made; a new one lists them in another
-- order once a chunk came (nothing in Factorio's API says it would not).
F_cj = { chunks = {}, turn = false, listed = 0 }
for i = 0, 4999 do
  local x, y = 100 + i % 100, 100 + math.floor(i / 100)
  F_cj.chunks[#F_cj.chunks + 1] = { x = x, y = y }
  if (x + y) % 3 == 0 then F.charted[x .. "," .. y] = true end
end
game.get_surface(1).get_chunks = function()
  if debug.traceback():find("lod.lua", 1, true) then  -- (pollution.lua lists them too, for itself)
    F_cj.listed = F_cj.listed + 1
  end
  local list, n = {}, #F_cj.chunks
  for i = 1, n do list[i] = F_cj.chunks[F_cj.turn and n + 1 - i or i] end
  local i = 0
  return function()
    i = i + 1
    return list[i]
  end
end
local function raise(p, id, data)
  data.name, data.tick = id, game.tick
  storage = p.storage
  p.handlers[id](data)
  p.storage = storage
end
function F_cj_generate(x, y, ...)
  F_cj.chunks[#F_cj.chunks + 1] = { x = x, y = y }
  F_cj.turn = not F_cj.turn
  F.charted[x .. "," .. y] = true
  for _, p in ipairs({ ... }) do
    raise(p, defines.events.on_chunk_generated, { surface = game.get_surface(1), position = { x = x, y = y } })
    raise(p, defines.events.on_chunk_charted, { surface_index = 1, position = { x = x, y = y }, force = game.forces.player })
  end
end
function F_cj_delete(at, ...)
  local c = table.remove(F_cj.chunks, at)
  F.charted[c.x .. "," .. c.y] = nil
  for _, p in ipairs({ ... }) do
    raise(p, defines.events.on_chunk_deleted, { surface_index = 1, positions = { { x = c.x, y = c.y } } })
  end
end
function F_cj_clear(...)  -- (cleared, and half of its chunks there again)
  for i = #F_cj.chunks, 1, -2 do
    local c = table.remove(F_cj.chunks, i)
    F.charted[c.x .. "," .. c.y] = nil
  end
  F_cj.turn = not F_cj.turn
  for _, p in ipairs({ ... }) do raise(p, defines.events.on_surface_cleared, { surface_index = 1 }) end
end
-- One tick of the shared world on each peer; what each sent is in its `sent`.
function F_cj_tick(...)
  game.tick = game.tick + 1
  for _, p in ipairs({ ... }) do
    F.sent = {}
    raise(p, defines.events.on_tick, {})
    p.sent = F.sent
  end
  F.sent = {}
end
function F_cj_packet(payload, port, ...)
  for _, p in ipairs({ ... }) do
    raise(p, defines.events.on_udp_packet_received, { payload = payload, source_port = port, player_index = 0 })
  end
end
""")


def cj_peer(storage_of=None):
    p = g.F_load_peer(str(MOD / "control.lua"))
    p.storage = g.F_deep_copy(storage_of.storage) if storage_of else g.storage
    g.storage = p.storage
    p.on_load()
    return p


def cj_send(msg, *peers, port=CLIENT_PORT):
    if BINARY and msg["t"] == "hello":
        msg = {**msg, "bin": protocol.WIRE_VERSION}
    g.F_cj_packet(json.dumps(msg), port, *peers)


def cj_msgs(p):
    return [m for item in p.sent.values() for m in protocol.split_datagram(sent_data(item))]


def cj_tick(*peers):
    """One tick; how the second peer's storage or datagrams differ from the first's (None: not at all), and the first's messages."""
    g.F_cj_tick(*peers)
    diff = None
    if len(peers) == 2:
        a, b = (set(str(g.F_flatten(p.storage)).split("\n")) for p in peers)
        if a != b:
            diff = f"tick {int(g.game.tick)}: storage: only there {sorted(a - b)[:4]}; only the joiner {sorted(b - a)[:4]}"
        elif [sent_data(i) for i in peers[0].sent.values()] != [sent_data(i) for i in peers[1].sent.values()]:
            diff = f"tick {int(g.game.tick)}: sent"
    return diff, cj_msgs(peers[0])


def cj_chart(msgs, q):
    return {(row[j] + i, row[0]) for m in of_type(msgs, "lodm") if m["q"] == q for row in m["w"]
            for j in range(1, len(row), 2) for i in range(row[j + 1])}


def cj_charted():
    return {(int(c.x), int(c.y)) for c in g.F_cj.chunks.values() if F.charted[f"{int(c.x)},{int(c.y)}"]}


def cj_job(p):
    lod_ = p.storage.f3d.lod
    return lod_ and lod_.map_job


cj_hello = {"t": "hello", "v": 1, "sid": "chart-join", "w": 0, "lod": 1, "fc": 1}
cj_a = cj_peer()
cj_send(cj_hello, cj_a)
for _ in range(4):
    cj_tick(cj_a)
cj_send({**cj_hello, "w": 1}, cj_a)

try:
    # 1. A joiner in the middle of a scan; 2. the same with chunks generated and deleted while it runs.
    for cj_q, cj_changes in ((11, False), (12, True)):
        cj_send({"t": "lod_sub", "si": 1, "q": cj_q, "act": "map"}, cj_a)
        for _ in range(3):
            cj_tick(cj_a)
        check(cj_job(cj_a) is not None and cj_job(cj_a).rows is not None and cj_job(cj_a).pages is None,
              f"chart join {cj_q}: the scan is part way when the peer joins")
        cj_b = cj_peer(cj_a)
        check(g.F_flatten(cj_a.storage) == g.F_flatten(cj_b.storage), f"chart join {cj_q}: the joiner starts from the same storage")
        cj_diff, cj_got, cj_ticks = None, [], 0
        while cj_ticks < 40 and not cj_diff and (cj_job(cj_a) is not None or cj_job(cj_b) is not None):
            if cj_changes and cj_ticks == 0:
                g.F_cj_generate(-3000, 77, cj_a, cj_b)
            if cj_changes and cj_ticks == 1:
                g.F_cj_delete(50, cj_a, cj_b)
            cj_diff, cj_new = cj_tick(cj_a, cj_b)
            cj_got += cj_new
            cj_ticks += 1
        for _ in range(5):
            cj_diff = cj_diff or cj_tick(cj_a, cj_b)[0]
        check(cj_diff is None, f"chart join {cj_q}: storage and datagrams are the same on both peers every tick: {cj_diff}")
        check(cj_job(cj_a) is None and cj_chart(cj_got, cj_q) == cj_charted(),
              f"chart join {cj_q}: the chart came whole after {cj_ticks} more ticks ({len(cj_chart(cj_got, cj_q))} chunks)")

    # 3. A map being explored: a chunk generated every tick doesn't hold the chart up.
    cj_send({"t": "lod_sub", "si": 1, "q": 13, "act": "map"}, cj_a)
    cj_got, cj_ticks = [], 0
    while cj_ticks < 40 and (cj_ticks == 0 or cj_job(cj_a) is not None):
        g.F_cj_generate(-2000 + cj_ticks, 50, cj_a)
        cj_got += cj_tick(cj_a)[1]
        cj_ticks += 1
    check(cj_ticks <= 10 and cj_chart(cj_got, 13) == cj_charted(),
          f"chart join: a chunk generated every tick doesn't hold the chart up ({cj_ticks} ticks)")

    # 4. A fine far chunk asked for again: storage says it is cached, and only the peers that were there have the cache.
    F.charted["0,0"] = True
    for i in range(300):
        spawn("stone-wall", 0.5 + i % 30, 0.5 + i // 30, force="player")
    cj_want = {"t": "lod_sub", "si": 1, "res": 2, "act": "want", "c": [[0, 0]]}
    cj_send(cj_want, cj_a)
    cj_got = []
    for _ in range(40):
        cj_got += of_type(cj_tick(cj_a)[1], "lod")
    cj_b = cj_peer(cj_a)
    cj_send(cj_want, cj_a, cj_b)
    cj_diff, cj_again = None, []
    for _ in range(25):
        cj_d, cj_new = cj_tick(cj_a, cj_b)
        cj_diff = cj_diff or cj_d
        cj_again += of_type(cj_new, "lod")
    check(len(cj_got) == 1 and len(cj_again) == 1 and cj_again[0]["el"] == cj_got[0]["el"],
          f"chart join: the far chunk came both times ({len(cj_got)}, {len(cj_again)})")
    check(cj_diff is None, f"chart join: a far chunk cached before the join: storage and datagrams are the same: {cj_diff}")

    def cj_same(ticks, *peers):
        """The first difference over so many ticks, and what the first peer sent of the far chunks."""
        diff, got = None, []
        for _ in range(ticks):
            d, new = cj_tick(*peers)
            diff = diff or d
            got += of_type(new, "lod")
        return diff, got

    # 5. The surface is cleared in the middle of a scan, with a joiner: listed again, the same on both.
    cj_send({"t": "lod_sub", "si": 1, "q": 14, "act": "map"}, cj_a)
    for _ in range(3):
        cj_tick(cj_a)
    cj_b = cj_peer(cj_a)
    cj_listed = int(g.F_cj.listed)
    cj_diff, cj_got, cj_ticks = None, [], 0
    while cj_ticks < 40 and (cj_job(cj_a) is not None or cj_job(cj_b) is not None):
        if cj_ticks == 1:
            check(cj_job(cj_a).rows is not None, "chart join 14: part way as the surface is cleared")
            g.F_cj_clear(cj_a, cj_b)
        cj_d, cj_new = cj_tick(cj_a, cj_b)
        cj_diff, cj_got, cj_ticks = cj_diff or cj_d, cj_got + cj_new, cj_ticks + 1
    check(cj_diff is None and int(g.F_cj.listed) == cj_listed + 2 and cj_chart(cj_got, 14) == cj_charted(),
          f"chart join: a surface cleared mid-scan is listed again once on each peer, the same ({int(g.F_cj.listed) - cj_listed}): {cj_diff}")

    # 6. A join in the middle of a fine chunk's strips (nothing cached yet).
    F.charted["1,0"] = True
    for i in range(1500):
        spawn("stone-wall", 32.5 + i % 30, 0.5 + (i // 30) * 0.5, force="player")
    cj_send({**cj_want, "c": [[1, 0]]}, cj_a)
    cj_early = []
    while len(cj_early) < 10 and not (cj_a.storage.f3d.lod.job is not None and int(cj_a.storage.f3d.lod.job.step) >= 3):
        cj_early.append(len(of_type(cj_tick(cj_a)[1], "lod")))
    cj_step = cj_a.storage.f3d.lod.job
    check(cj_step is not None and 3 <= int(cj_step.step) < int(cj_step.strips), "chart join: the far chunk is part way through its strips")
    cj_b = cj_peer(cj_a)
    cj_diff, cj_got = cj_same(25, cj_a, cj_b)
    check(cj_diff is None and len(cj_got) == 1, f"chart join: a join between a far chunk's strips: the same on both: {cj_diff}")

    # 7. Coarse far chunks after a join: while the cache lasts, and past its expiry (3,600 ticks and up to 600 more).
    cj_far = {"t": "lod_sub", "si": 1, "act": "want", "c": [[0, 0], [1, 0]]}
    for cj_res in (8, 16):
        cj_send({**cj_far, "res": cj_res}, cj_a)
        cj_same(5, cj_a)
    cj_b = cj_peer(cj_a)
    for cj_later in (0, 3700, 600):
        lua.execute(f"game.tick = game.tick + {cj_later}")
        for p in (cj_a, cj_b):
            p.storage.f3d.client.last_seen = g.game.tick
        for cj_res in (8, 16):
            cj_send({**cj_far, "res": cj_res}, cj_a, cj_b)
            cj_diff, cj_got = cj_same(6, cj_a, cj_b)
            check(cj_diff is None and len(cj_got) == 2,
                  f"chart join: far chunks at {cj_res}, {cj_later} ticks on: the same on both ({len(cj_got)}): {cj_diff}")

    # 8. The chunk's only entity goes with no event, and the caches are of different ages: storage says nothing of the
    # chunk any more (a client's handshake), so both read it again and pay the same.
    F.charted["2,2"] = True
    cj_only = spawn("stone-furnace", 80.0, 80.0, force="player")
    cj_one = {"t": "lod_sub", "si": 1, "act": "want", "res": 8, "c": [[2, 2]]}
    cj_send(cj_one, cj_a)
    cj_same(5, cj_a)
    cj_b = cj_peer(cj_a)
    cj_only.destroy()
    cj_a.storage.f3d_lod, cj_b.storage.f3d_lod = None, None
    cj_send(cj_one, cj_a, cj_b)
    cj_diff, cj_got = cj_same(5, cj_a, cj_b)
    check(cj_diff is None and len(cj_got) == 1, f"chart join: an entity gone with no event: spent and sent alike: {cj_diff}")

    # 9. Two clients: one looks at another surface and back while the other's chart is scanned. The scan goes on, and
    # the chunks aren't listed again; nor for a further client, nor while one is left. Freed with the last.
    g.F.make_surface(60, "cj-other")
    lua.execute("""
      function F_cj_look(p, port, si)
        local s = p.storage.f3d_extra[port]
        s.view_si, s.view_from, s.view_at = si, si and 1, si and { x = 0, y = 0 }
      end
    """)
    cj_port2 = CLIENT_PORT + 41
    cj_hello2 = {**cj_hello, "sid": "chart-join-2"}
    cj_send({"t": "lod_sub", "si": 1, "q": 15, "act": "map"}, cj_a)
    cj_same(12, cj_a)
    cj_listed = int(g.F_cj.listed)
    cj_send(cj_hello2, cj_a, port=cj_port2)
    cj_same(12, cj_a)
    cj_send({**cj_hello, "w": 1}, cj_a)
    cj_send({**cj_hello2, "w": 1}, cj_a, port=cj_port2)
    for cj_i in range(2500):  # (enough for a scan of several ticks again)
        g.F_cj_generate(300 + cj_i % 100, 300 + cj_i // 100, cj_a)
    cj_send({"t": "lod_sub", "si": 1, "q": 16, "act": "map"}, cj_a)
    cj_same(1, cj_a)
    cj_places, cj_got, cj_seen = [], [], set()
    for cj_i in range(20):
        if cj_job(cj_a) is not None and cj_job(cj_a).at is not None and cj_job(cj_a).pages is None:
            cj_places.append(int(cj_job(cj_a).at))
        g.F_cj_look(cj_a, cj_port2, 60 if cj_i % 2 == 0 else None)
        cj_got += cj_tick(cj_a)[1]
        cj_seen.add(int(cj_a.storage.f3d_extra[cj_port2].surface_index))
    check(cj_seen == {1, 60}, f"chart join: the second client looked at the other surface and back {cj_seen}")
    check(len(cj_places) >= 2 and cj_places == sorted(set(cj_places)) and cj_chart(cj_got, 16) == cj_charted(),
          f"chart join: the first client's scan goes on meanwhile: {cj_places}")
    check(int(g.F_cj.listed) == cj_listed, f"chart join: nothing listed again for it ({int(g.F_cj.listed) - cj_listed})")
    cj_send({"t": "bye"}, cj_a)
    check(cj_a.storage.f3d_chunks is not None, "chart join: the list is kept while a client is left")
    # (No first client: the events still reach the list.)
    g.F_cj_generate(-2500, -2500, cj_a)
    g.F_cj_delete(1, cj_a)
    cj_send({"t": "lod_sub", "si": 1, "q": 17, "act": "map"}, cj_a, port=cj_port2)
    cj_got = []
    for _ in range(20):
        cj_got += cj_tick(cj_a)[1]
    check(cj_chart(cj_got, 17) == cj_charted() and int(g.F_cj.listed) == cj_listed,
          f"chart join: a chunk come and one gone with no first client are in the other's chart, from the same list "
          f"(wrong {sorted(cj_chart(cj_got, 17) ^ cj_charted())[:4]}, listed {int(g.F_cj.listed) - cj_listed})")
    cj_send({"t": "bye"}, cj_a, port=cj_port2)
    check(cj_a.storage.f3d_chunks is None, "chart join: the list goes with the last client")
finally:
    g.next, g.pairs = cj_raw_next, cj_raw_pairs
