# Bridge test slice 91_two_client_chart.py
# Two clients ask for the explored map (`lod_sub` act map) of a surface with more chunks than one tick's scan
# (lod.lua MAP_SCAN_PER_TICK) in the same ticks: each scan ends, and each chart has every charted chunk.

fresh_world()
send({"t": "hello", "v": 1, "sid": "chart-a", "w": 1, "lod": 1})
send({"t": "hello", "v": 1, "sid": "chart-b", "w": 1, "lod": 1}, port=PORT_B)
tick(30)
take_by_port()
check(g.storage.f3d_extra[PORT_B] is not None and g.storage.f3d_extra[PORT_B].client is not None, "chart: two clients are connected")
# 5,000 generated and charted chunks, 100 a row, far from the characters.
lua.execute("""
  F_chart_chunks = game.get_surface(1).get_chunks
  storage.f3d_chunks = nil  -- (other chunks, with no event)
  for i = 0, 4999 do F.charted[(200 + i % 100) .. "," .. (200 + math.floor(i / 100))] = true end
  game.get_surface(1).get_chunks = function()
    local i = -1
    return function()
      i = i + 1
      if i >= 5000 then return nil end
      return { x = 200 + i % 100, y = 200 + math.floor(i / 100) }
    end
  end
""")
everything = {(200 + i % 100, 200 + i // 100) for i in range(5000)}


def charts(qa, qb, apart):
    """What each client's chart lists, asked for `apart` ticks after another, and the numbers it answers."""
    got = {CLIENT_PORT: [], PORT_B: []}

    def run(n):
        for _ in range(n):
            tick(1)
            for port, msgs in take_by_port().items():
                got[port] += [m for m in of_type(msgs, "lodm") if m["part"] >= 1]

    for port, sid in ((CLIENT_PORT, "chart-a"), (PORT_B, "chart-b")):
        send({"t": "hello", "v": 1, "sid": sid, "w": 1, "lod": 1}, port=port)
    send({"t": "lod_sub", "si": 1, "q": qa, "act": "map"})
    run(apart)
    send({"t": "lod_sub", "si": 1, "q": qb, "act": "map"}, port=PORT_B)
    run(60)
    out = []
    for port in (CLIENT_PORT, PORT_B):
        chunks = {(int(row[j]) + i, int(row[0])) for m in got[port] for row in m["w"]
                  for j in range(1, len(row), 2) for i in range(int(row[j + 1]))}
        out.append((chunks, {m["q"] for m in got[port]}))
    return out


for qa, qb, apart in ((11, 12, 0), (21, 22, 2), (31, 31, 0), (41, 41, 2)):
    (a, a_q), (b, b_q) = charts(qa, qb, apart)
    check(a_q == {qa} and b_q == {qb}, f"chart: both scans end (asked {apart} ticks apart, q {qa} and {qb}): {a_q} {b_q}")
    check(a == everything and b == everything, f"chart: and both have every chunk: {len(a)} and {len(b)} of {len(everything)}")
check(g.storage.f3d.lod.map_job is None and g.storage.f3d_extra[PORT_B].lod.map_job is None, "chart: no scan is left over")
lua.execute("game.get_surface(1).get_chunks = F_chart_chunks; F_chart_chunks = nil")
