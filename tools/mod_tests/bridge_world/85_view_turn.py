# Bridge test slice 85_view_turn.py
# view_turn (belt_sim_cert.lua view_step): whose check is next goes by when each belt in view was last confirmed (its
# lanes read, or its subject checked), not by a number in the scan's list. Checked, at rate levels 0 and 1, with the
# update's budget spent so only cert_view reads: walking over some hundreds of belts in view (scans in between, the list
# made anew each time), belts read shortly before their turn, belts built and mined, two clients: no belt that stayed in
# view waits longer than a round and a little, with no more checks than a round's worth. view_turn off (as before) does.
# The wait is taken from storage: from the belt's last read or check, or from when it came into view.
import math

fresh_world()

vt_bs = g.package.loaded["scripts.belt_sim"]
vt_opts = g.package.loaded["scripts.belt_sim_options"]
vt_budget = g.package.loaded["scripts.budget"]
vt_port2 = CLIENT_PORT + 9
vt_hello = {"t": "hello", "v": 1, "sid": "vt-a", "w": 1, "z": 1, "bl": 1, "bs": 1, "sxp": 1, "cr": 1}
vt_hello2 = {**vt_hello, "sid": "vt-b"}
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})


def vt_set(text):
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": text}))


g.VT_K = g.package.loaded["scripts.belt_sim_write"].LANE_KEYS
# (Every belt in view's last confirmation, in one call: {unit, tick}.)
vt_ages = lua.eval("""function(bs, ring)
  local b, out = storage.f3d.bs, {}
  local sc, cert = b and b.scan, b and b.cert
  if not (sc and sc.first and cert) then return out end
  local last = (sc.first[math.min(ring, (sc.top or 0) + 1)] or 1) - 1
  local K = VT_K
  for i = 1, last do
    local u = sc.units[i]
    if b.belts[u] then
      local read, checked = nil, nil
      for k = u * K + 1, u * K + K - 1 do
        local lr = b.lanes[k]
        if lr and (not read or lr[5] < read) then read = lr[5] end
      end
      local s = cert.sub[-u]
      if s then checked = s.check_t end
      out[u] = math.max(read or 0, checked or 0)
    end
  end
  return out
end""")

vt_x, vt_y = 12000.5, 12000.5
send(vt_hello)
send({"t": "focus", "x": fixed(vt_x), "y": fixed(vt_y), "r": 64, "vr": 20})
vt_n = 0


def vt_belt(x, y):
    global vt_n
    e = spawn("transport-belt", x, y, force="player", direction=0, lines=2)
    vt_n += 1
    F.put_on_belt(e, 1, "iron-plate", 0.25, 900000 + 2 * vt_n)
    F.put_on_belt(e, 1, "iron-plate", 0.75, 900001 + 2 * vt_n)
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    return e


vt_belts = [vt_belt(vt_x + dx, vt_y + dy) for dy in range(-18, 19, 2) for dx in range(-44, 45, 2)]
vt_two = False


def vt_tick():
    if int(g.game.tick) % 120 == 0:
        send(vt_hello)
        if vt_two:
            send(vt_hello2, vt_port2)
    tick(1)
    F.take_sent()


def vt_focus(x):
    send({"t": "focus", "x": fixed(x), "y": fixed(vt_y), "r": 64, "vr": 20})
    if vt_two:
        send({"t": "focus", "x": fixed(x + 3), "y": fixed(vt_y), "r": 64, "vr": 20}, vt_port2)


def vt_run(ticks, walk=0.0, reads=False, churn=False):
    """The longest wait of a belt that stayed in view, the checks a tick, and the belts in view."""
    since, worst, scans, most, built = {}, 0, set(), 0, []
    c0 = int(vt_bs.counts.cert_view or 0)
    for n in range(ticks):
        now = int(g.game.tick)
        if walk and n % 6 == 0:
            # (Back and forth, a character's pace.)
            span = 24.0
            at = (n * walk) % (4 * span)
            vt_focus(vt_x + (at if at < span else 2 * span - at if at < 3 * span else at - 4 * span))
        if reads and n % 6 == 0:
            # (Every belt read once in 1400 ticks, as other passes would: here its lanes' tick alone.)
            vt_read(now, 1400)
        if churn and n % 90 == 45:
            e = vt_belt(vt_x - 9 + 2 * (n // 90 % 10) + 1, vt_y + 1 + 2 * (n // 900))
            built.append(e)
            old = vt_belts.pop(len(vt_belts) // 2 + 7)
            F["raise"]("script_raised_destroy", lua.table_from({"entity": old}))
            old.destroy()
        vt_tick()
        now = int(g.game.tick)
        ages = vt_ages(vt_bs, int(vt_opts.screen_ring()))
        sc = g.storage.f3d.bs.scan
        scans.add(int(sc.tick))
        seen = {}
        for u, t in ages.items():
            since[u] = since.get(u, now)
            seen[u] = since[u]
            worst = max(worst, now - max(int(t), since[u]))
        most = max(most, len(seen))
        since = seen
    return worst, (int(vt_bs.counts.cert_view or 0) - c0) / ticks, most, len(scans), built


vt_read = lua.eval("""function(now, every)
  local b = storage.f3d.bs
  local K = VT_K
  for u in pairs(b.belts) do
    if (now + u * 97) % every < 6 then
      for k = u * K + 1, u * K + K - 1 do
        local lr = b.lanes[k]
        if lr then lr[5] = now end
      end
    end
  end
end""")

check(vt_opts.OPTIONS.view_turn is True, "view_turn: on by default")
for _ in range(400):
    vt_tick()
vt_can = vt_budget.can
vt_budget.can = lua.eval("function() return false end")  # (the budget spent by other work on every tick)
VT_REST = 48
for level, every in ((0, 300), (1, 600)):
    send({"t": "rate", "l": level})
    got = {}
    for turn in ("off", "on"):
        vt_set(f"view_turn {turn}")
        for _ in range(every + 100):
            vt_tick()
        check(min(1, int(vt_opts.pace_level())) == level, f"view_turn: pace level {level}: {vt_opts.pace_level()}")
        got[turn] = (vt_run(1800, walk=0.14), vt_run(3000, reads=True))
    for n, what in ((0, "walking"), (1, "read shortly before their turn")):
        off, on = got["off"][n], got["on"][n]
        print(f"    view_turn level {level} {what}: longest wait {off[0]} -> {on[0]} of a {every} round; checks a tick "
              f"{off[1]:.2f} -> {on[1]:.2f}; {on[2]} in view, {on[3]} scans")
        check(on[2] >= 300, f"view_turn: some hundreds of belts in view: {on[2]}")
        check(on[0] <= every + VT_REST, f"view_turn level {level}, {what}: none waits much over a round of {every}: {on[0]}")
        # (At level 1 the old way shows less in this short course: over a round, and worse than with view_turn.)
        check(off[0] > (every + 100 if level == 0 else max(every, on[0])), f"view_turn off level {level}, {what}: as before, some wait over a round: {off[0]}")
        check(on[1] <= on[2] / every + 0.01, f"view_turn level {level}, {what}: no more checks than a round's worth: {on[1]:.3f} a tick")
    check(got["on"][0][3] > 5, f"view_turn level {level}: the walk scanned anew: {got['on'][0][3]} times")

send({"t": "rate", "l": 0})
vt_set("view_turn on")
for _ in range(400):
    vt_tick()
vt_churn = vt_run(1500, churn=True)
check(vt_churn[0] <= 300 + VT_REST, f"view_turn: belts built and mined in view: none waits much over a round: {vt_churn[0]}")
for _ in range(700):
    vt_tick()
vt_left = lua.eval("""function()
  local b, n, gone = storage.f3d.bs, 0, 0
  for u in pairs(b.cert.vt or {}) do
    n = n + 1
    if not b.belts[u] then gone = gone + 1 end
  end
  return n, gone
end""")()
check(vt_left[1] == 0 and vt_left[0] >= 300, f"view_turn: mined belts leave the queue: {vt_left[1]} of {vt_left[0]} gone")

vt_two = True
send(vt_hello2, vt_port2)
vt_focus(vt_x)
for _ in range(400):
    vt_tick()
vt_both = vt_run(1500, walk=0.14)
check(vt_both[0] <= 300 + VT_REST, f"view_turn: two clients, walking: none waits much over a round: {vt_both[0]}")

vt_set("view_turn off")
for _ in range(20):
    vt_tick()
check(g.storage.f3d.bs.cert.vb is None and g.storage.f3d.bs.cert.vt is None, "view_turn off: the queue is gone from storage")
vt_budget.can = vt_can
vt_set("view_turn default")
