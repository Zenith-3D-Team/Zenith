# Bridge test slice 93_machine_state.py
# `mst` (machine_state.lua): what each machine near is doing and how fast it runs, for a client whose hello says `mst`:
# on change only, again for a machine that comes back or a client that starts over, and nothing at all for a client that
# doesn't ask or with `/f3d-perf machine_state off`.

fresh_world()
ms_es = g.defines.entity_status
ms_mod = lua.eval('package.loaded["scripts.machine_state"]')


def ms_hear(n):
    """What `mst` said over n ticks: unit -> [(status, second byte), ...]."""
    got = {}
    for _ in range(n):
        alive(1)
        for m in of_type(take(), "mst"):
            for u, v in zip(m["l"][::2], m["l"][1::2]):
                got.setdefault(u, []).append((v % 256, v // 256))
    return got


def ms_focus(x=0, y=0):
    send({"t": "focus", "x": fixed(x), "y": fixed(y), "r": 48})


ms_asm = spawn("assembling-machine-1", 6.5, -14.5, force="player")
ms_furnace = spawn("stone-furnace", 12.0, -14.0, force="player")
ms_drill = spawn("electric-mining-drill", 18.5, -14.5, force="player")
ms_engine = spawn("steam-engine", 24.5, -14.5, force="player")
ms_beacon = spawn("beacon", 30.5, -14.5, force="player")
ms_lamp = spawn("small-lamp", 36.5, -14.5, force="player")
for e in (ms_asm, ms_furnace, ms_drill, ms_engine, ms_beacon, ms_lamp):
    e.status = ms_es.working
ms_a, ms_d, ms_e = ms_asm.unit_number, ms_drill.unit_number, ms_engine.unit_number
ms_all = {ms_a: (0, 16), ms_furnace.unit_number: (0, 16), ms_d: (0, 16), ms_e: (0, 4), ms_beacon.unit_number: (0, 0)}

# Everything once, with its speed; an engine without load runs at a quarter, a lamp is not in it.
say(mst=1)
ms_focus()
got = ms_hear(400)
check({u: v[-1] for u, v in got.items()} == ms_all, f"mst: every machine near, a lamp left out: {got}")

# Nothing changes: nothing sent for 600 ticks, and each machine's speed read about once in 300.
reads, sent = int(ms_mod.counts.speed_reads), int(ms_mod.counts.sent)
got = ms_hear(600)
reads = int(ms_mod.counts.speed_reads) - reads
check(not got and int(ms_mod.counts.sent) == sent, f"mst: 600 ticks with nothing changing send nothing: {got}")
check(4 <= reads <= 12, f"mst: the four machines with a speed and the beacon read about twice each in 600 ticks: {reads}")

# Its status, on change.
said = []
for status in (ms_es.full_output, ms_es.no_power, ms_es.low_power, ms_es.no_ammo, ms_es.fluid_ingredient_shortage, None, ms_es.working):
    ms_asm.status = status
    got = ms_hear(60)
    check(set(got) <= {ms_a}, f"mst: only the machine that changed: {got}")
    said += got.get(ms_a, [])
check(said == [(c, 16) for c in (3, 6, 7, 1, 13, 255, 0)], f"mst: each status once, by its code: {said}")

# Its speed, within its turn; kept within what its prototype lets the animation run at (0.125 to 2.5 here, of 0.5).
for speed, want in ((1.0, 32), (50.0, 80), (0.01, 4), (0.5, 16)):
    ms_asm.crafting_speed = speed
    got = ms_hear(330)
    check(got == {ms_a: [(0, want)]}, f"mst: crafting speed {speed} is {want} sixteenths: {got}")
ms_drill.speed_bonus = 0.5
got = ms_hear(330)
check(got == {ms_d: [(0, 24)]}, f"mst: a drill 50% faster: {got}")

# An engine's load in quarters; a demand that wobbles changes nothing.
ms_engine.energy_generated_last_tick = 7500
got = ms_hear(330)
check(got == {ms_e: [(0, 8)]}, f"mst: an engine at half load: {got}")
wobble = {}
for energy in (9650, 9100, 9650):  # (2.57 and 2.43 quarters: either side of where the plain rounding turns)
    ms_engine.energy_generated_last_tick = energy
    wobble.update(ms_hear(330))
check(not wobble, f"mst: a load going up and down round a middle says nothing: {wobble}")
ms_engine.energy_generated_last_tick = 15000
got = ms_hear(330)
check(got == {ms_e: [(0, 16)]}, f"mst: at full load: {got}")
ms_now = {**ms_all, ms_d: (0, 24), ms_e: (0, 16)}

# Out of the area and back, unchanged: said again (the client may have an older value of it), with its speed at once.
ms_focus(400, 0)
away = ms_hear(200)
ms_focus()
got = ms_hear(200)
check(not away and {u: v[0] for u, v in got.items()} == ms_now, f"mst: machines that come back are said again: {away} {got}")
check(all(len(v) == 1 for v in got.values()), f"mst: ... once: {got}")

# Reliable messages lost (the client asks for its chunks again), then a new client: all of it again.
send({"t": "resync", "full": 0, "c": [[0, -1]]})
got = ms_hear(60)
check(got == {u: [v] for u, v in ms_now.items()}, f"mst: said again after a resync of chunks: {got}")
say(mst=1, sid="s2")
ms_focus()
got = ms_hear(400)
check({u: v[-1] for u, v in got.items()} == ms_now, f"mst: a new client hears all of it: {got}")

# Switched off nothing is read or sent; on again, all of it.
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "machine_state off"}))
reads = int(ms_mod.counts.speed_reads)
ms_asm.status = ms_es.no_power
stops = []
for _ in range(120):
    alive(1)
    stops += [m["l"] for m in of_type(take(), "mst")]
check(stops == [[]], f"mst: switched off, the client is told once to forget them: {stops}")
got = ms_hear(330)
check(not got and int(ms_mod.counts.speed_reads) == reads and g.storage.f3d.mst is None, f"mst: machine_state off: {got}")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "machine_state default"}))
got = ms_hear(60)
check({u: v[-1] for u, v in got.items()} == {**ms_now, ms_a: (6, 16)}, f"mst: on again: {got}")

# A client that doesn't ask (an older Zenith) hears `st` as ever and nothing of this, and nothing is read for it.
say(sid="s3")
ms_focus()
reads, kinds, states = int(ms_mod.counts.speed_reads), set(), {}
for _ in range(400):
    alive(1)
    for m in take():
        kinds.add(m["t"])
        if m["t"] == "st":
            states.update(zip(m["l"][::2], m["l"][1::2]))
check("mst" not in kinds and states.get(ms_a) == 0 and states.get(ms_d) == 1 and int(ms_mod.counts.speed_reads) == reads
      and g.storage.f3d.mst is None, f"mst: none for a client that doesn't ask: {sorted(kinds)}")

# 2,000 machines within 64 tiles: said once, then nothing, for under 10 entity reads a tick.
for i in range(2000):
    spawn("assembling-machine-1", -58.0 + 2.6 * (i % 45), -56.0 + 2.6 * (i // 45), force="player").status = ms_es.working
ms_many = [e for e in F.surface.entities.values() if e.name == "assembling-machine-1"]
for e in ms_many:
    e.crafting_speed = 1.0
say(mst=1, sid="s4")
send({"t": "focus", "x": 0, "y": 0, "r": 64})
got = ms_hear(700)
check(len(got) >= 2000, f"mst: 2,000 machines said: {len(got)}")
reads = int(ms_mod.counts.speed_reads)
got = ms_hear(600)
reads = int(ms_mod.counts.speed_reads) - reads
check(not got, f"mst: 2,000 machines standing as they are send nothing for 600 ticks: {len(got)}")
send({"t": "resync", "full": 0, "c": [[0, -1]]})
got = ms_hear(60)
check(len(got) >= 2000 and all(got[e.unit_number] == [(0 if e.status == ms_es.working else 6, 32)] for e in ms_many),
      f"mst: all said again after lost messages, each with the speed known of it: {len(got)}")
send({"t": "resync", "c": [[0, -1]]})
got = ms_hear(60)
check(not got, f"mst: a kept chunk that is out of date says none of them again: {len(got)}")
check(3000 <= reads < 6000, f"mst: under 10 entity reads a tick for 2,000 machines: {reads / 600:.1f}")
