# Bridge test slice 88_bre_flood.py
# A client asks for thousands of belt lanes at once (`bre`, 20 packets of 512 in one frame: seen in the real client). The
# queue (belt_sim.lua H.BRE_KEEP) is full after the first few packets; from then on every lane asked for drops the oldest
# one waiting. With a limit that is a power of two each of these inserts made Lua build the queue's tables anew, and the
# game stood still for seconds. Checked: a lane past the limit costs about what one before it does, and the queue holds
# the newest lanes; all on one tick, no more are taken in than can wait, and the next tick takes some again.

fresh_world()

send({"t": "hello", "v": 1, "sid": "bf", "w": 1, "z": 1, "bl": 1, "bs": 1})
send({"t": "focus", "x": fixed(10), "y": fixed(10), "r": 48})
tick(12)
bf = lua.eval("""function(n, first, ticks)
  local bs = package.loaded["scripts.belt_sim"]
  local took = {}
  for base = 0, n - 1, 512 do
    local l, lv = {}, {}
    for j = 1, math.min(512, n - base) do l[j], lv[j] = first + (base + j) * 8 + 1, 2 end
    if ticks then storage.f3d.bs.bre_t = nil end
    local t0 = os.clock()
    bs.resend({ l = l, lv = lv })
    took[#took + 1] = (os.clock() - t0) * 1000
  end
  local waiting = 0
  for _ in pairs(storage.f3d.bs.bre) do waiting = waiting + 1 end
  return took, waiting, storage.f3d.bs.bre[first + n * 8 + 1] ~= nil, storage.f3d.bs.bre[first + 9] ~= nil
end""")
took, waiting, newest, oldest = bf(10240, 8000000, True)  # (each packet on a tick of its own)
took = [float(v) for v in took.values()]
early, late = sorted(took[:3])[1], sorted(took[4:])[len(took[4:]) // 2]
check(late <= max(8 * early, 8.0), f"bre flood: 512 lanes past the full queue take {late:.1f} ms, before it {early:.1f} ms (all: {[round(v, 1) for v in took]})")
check(1000 <= int(waiting) <= 1536 and newest and not oldest, f"bre flood: the newest lanes wait, at most BRE_KEEP: {waiting}, newest {newest}, oldest {oldest}")
lua.execute("storage.f3d.bs.breq_hi, storage.f3d.bs.breq_lo, storage.f3d.bs.bre_n, storage.f3d.bs.bre_seq, storage.f3d.bs.bre = nil, nil, nil, nil, {}")
tick(1)
over0, asked0 = int(g.package.loaded["scripts.belt_sim"].counts.bre_over or 0), int(g.package.loaded["scripts.belt_sim"].counts.bre_asked or 0)
took, waiting, newest, oldest = bf(10240, 9000000, False)
over, asked = int(g.package.loaded["scripts.belt_sim"].counts.bre_over or 0) - over0, int(g.package.loaded["scripts.belt_sim"].counts.bre_asked or 0) - asked0
check(asked == 1536 and over == 10240 - 1536 and oldest and not newest,
      f"bre flood on one tick: BRE_KEEP lanes taken in, the rest left for the client to ask again: {asked} taken, {over} left")
tick(1)
took, waiting, newest, oldest = bf(100, 9500000, False)
check(newest, "bre flood: the next tick takes lanes again")
