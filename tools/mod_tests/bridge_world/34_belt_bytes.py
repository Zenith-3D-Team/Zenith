# --- where the belt traffic goes (`/f3d-bs bytes`, belt_sim_write.lua BY; predictive verification P0c) --------------
# Off by default: nothing counted. `on`: the bytes of every `bs` block written and the lane reads by cause, per client
# (its port), and the drift/far/bre/build counters of all clients as rates; no word prints; `off` stops counting.

fresh_world()
by_bs = g.package.loaded["scripts.belt_sim"]
by_w = g.package.loaded["scripts.belt_sim_write"]


def by_opt(param):
    return [str(x) for x in by_bs.option_command(param).values()]


BX, BY0 = 260.5, 260.5
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
by_run = [spawn("transport-belt", BX + k, BY0, force="player", direction=4) for k in range(6)]
for a, b in zip(by_run, by_run[1:]):
    F.link_belts(a, b)
for k, e in enumerate(by_run):
    F.put_on_belt(e, 1, "iron-plate", 0.5, 9100 + k)
    F.put_on_belt(e, 2, "copper-plate", 0.25, 9200 + k)
for e in by_run:
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))


def by_parts(msgs):
    return len(of_type(msgs, "bs"))


send({"t": "bye"})
tick(1)
take()
send({"t": "hello", "v": 1, "sid": "bytes0", "w": 0, "z": 1, "bl": 1, "bs": 1})
send({"t": "focus", "x": fixed(BX), "y": fixed(BY0), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
tick(30)
pre = by_parts(take())
check(pre > 0 and not by_w.bytes.on and len(list(by_w.bytes.per.keys())) == 0,
      f"bs bytes off (the default): {pre} bs parts sent, nothing counted")
said_never = by_opt("bytes")
check("never on" in said_never[0], f"/f3d-bs bytes before on: says so: {said_never}")
check("bs bytes on" in by_opt("bytes on")[0] and by_w.bytes.on, "/f3d-bs bytes on: counting")
# A new client: every lane loaded and sent (load reads, sl and lm blocks).
send({"t": "bye"})
tick(1)
take()
send({"t": "hello", "v": 1, "sid": "bytes1", "w": 0, "z": 1, "bl": 1, "bs": 1})
send({"t": "focus", "x": fixed(BX), "y": fixed(BY0), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
got = 0
for _ in range(10):
    tick(12)
    got += by_parts(take())
per = by_w.bytes.per[CLIENT_PORT]
blocks = {k: int(v) for k, v in per.b.items()}
reads = {k: int(v) for k, v in per.r.items()}
check(got > 0 and int(per.parts) == got, f"bs bytes: one count a part sent to the client: {int(per.parts)} vs {got} bs")
check(blocks.get("sl", 0) > 0 and blocks.get("lm", 0) > 0 and blocks.get("head", 0) > 0,
      f"bs bytes: sl, lm and the head counted by block: {blocks}")
check(sum(v for k, v in reads.items() if k.endswith("_load") or k.endswith("_reload")) >= 6,
      f"bs bytes: the reload's lane reads counted by cause: {reads}")
said = by_opt("bytes")
check(len(said) == 2 and ("client %d" % CLIENT_PORT) in said[0] and "KB/s=" in said[0] and "sl=" in said[0]
      and "reads/s=" in said[0] and "all clients" in said[1],
      f"/f3d-bs bytes: a line a client (KB/s by block, reads/s by cause) and one of all clients' counters: {said}")
check("bs bytes off" in by_opt("bytes off")[0] and not by_w.bytes.on, "/f3d-bs bytes off: stopped")
n_off = int(per.parts)
tick(36)
take()
check(int(by_w.bytes.per[CLIENT_PORT].parts) == n_off, "bs bytes off: nothing more counted")
check("off" in by_opt("bytes")[1], "/f3d-bs bytes after off: the counts kept, said to be off")
check("no switch" not in " ".join(by_opt("bytes nonsense")) and "on, off" in by_opt("bytes nonsense")[0],
      "/f3d-bs bytes <other>: says the words it takes")
send({"t": "bye"})
tick(2)
take()
