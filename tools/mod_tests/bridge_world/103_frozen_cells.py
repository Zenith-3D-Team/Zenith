# --- frozen machines, cell by cell (scripts/frozen_cells.lua; hello `fzc`) --------------------------------------
# A stone wall stands in for whatever can freeze: nothing else in the stand-in game looks at one.

FZ_GAME = """
prototypes.entity["stone-wall"].heating_energy = 50000
"""


def fz_world():
    fresh_world()
    lua.execute(FZ_GAME)
    F.surface.planet.prototype.entities_require_heating = True


fz_hello = {}


def fz_tick(n):
    """Ticks with the client's hello going on (one unheard for 600 ticks is dropped)."""
    for i in range(n):
        if i % 100 == 0:
            send(fz_hello)
        tick(1)


def fz_start(sid, **flags):
    global fz_hello
    for w in (0, 1):
        fz_hello = {"t": "hello", "v": 1, "sid": sid, "w": w, **flags}
        send(fz_hello)
        tick(4)
    send({"t": "focus", "x": fixed(48), "y": fixed(48), "r": 64})
    tick(2)


def fz_cells(msgs, into):
    """The cells as a client keeps them: a cell's list replaces what was said of it, one without cx, cy all of them."""
    for m in of_type(msgs, "fz"):
        if "cx" in m:
            into[(m["cx"], m["cy"])] = set(m["l"] or [])
        else:
            into.clear()
            into[None] = set(m["l"] or [])
    return into


def fz_all(cells):
    return set().union(*cells.values()) if cells else set()


fz_world()
for i in range(50):
    for j in range(50):
        spawn("stone-wall", 10.5 + i, 10.5 + j, force="player")
fz_cold = [spawn("stone-wall", 5.5 + i, 62.5, force="player", frozen=True) for i in range(60)]
fz_units = {e.unit_number for e in fz_cold}
fz_mod = g.package.loaded["scripts.frozen_cells"]
fz_start("fz1", fzc=1)
msgs = take()
fz_tick(120)
msgs += take()
fz = of_type(msgs, "fz")
check([m for m in fz if "cx" not in m] == fz[:3] and all(not m["l"] for m in fz[:3]),
      f"fz: three empty lists of the whole first, which clear what the client still holds: {fz[:4]}")
cells = fz_cells(msgs, {})
check(fz_all(cells) == fz_units, f"fz: all 60 frozen among 2500 warm ones: {len(fz_all(cells))}")
check(all((x // 32, 62 // 32) in cells for x in (5, 40, 64)), f"fz: each in its own cell: {sorted(k for k in cells if k)}")
check(fz_mod.counts.most <= fz_mod.READS and fz_mod.counts.reads >= 2560, f"fz: at most {fz_mod.READS} read in a tick: {fz_mod.counts.most}")
check(not any(m["l"] in ([], {}) for m in fz[3:]), "fz: a cell with nothing frozen, never told of, isn't sent")

# Again in turn, as `fz` may be lost; no cell each second.
fz_tick(300)
again = [(m["cx"], m["cy"]) for m in of_type(take(), "fz")]
told = {k for k in cells if k}
check(set(again) == told and len(again) <= 2 * len(told), f"fz: each cell again every few seconds: {again}")

# One thaws, then a whole cell, then none is frozen any more.
gone = [e for e in fz_cold if math.floor(e.position.x / 32) == 0]
gone[0].frozen = False
fz_tick(130)
fz_cells(take(), cells)
check(fz_all(cells) == fz_units - {gone[0].unit_number}, "fz: one that thawed is gone from its cell")
for e in gone:
    e.frozen = False
fz_tick(130)
msgs = take()
fz_cells(msgs, cells)
check(cells[(0, 1)] == set() and fz_all(cells) == fz_units - {e.unit_number for e in gone}, "fz: a cell where all thawed comes empty")
fz_tick(600)
empties = sum(1 for m in of_type(msgs + take(), "fz") if (m["cx"], m["cy"]) == (0, 1))
check(empties == 3, f"fz: three times, then no more: {empties}")

# A machine taken away frozen.
fz_cold[-1].destroy()
fz_tick(130)
fz_cells(take(), cells)
check(fz_cold[-1].unit_number not in fz_all(cells), "fz: one taken away is gone from its cell")

# A client that doesn't say `fzc`: the whole list, as before.
fz_start("fz2")
take()
fz_tick(130)
fz = of_type(take(), "fz")
check(fz and not any("cx" in m or "cy" in m for m in fz) and len(fz) <= 3, f"fz: the old message once a second for an old client: {[sorted(m) for m in fz]}")

# A planet that needs no heating: only the three that clear the client, and no search.
fz_world()
F.surface.planet.prototype.entities_require_heating = False
spawn("stone-wall", 5.5, 5.5, force="player", frozen=True)
fz_start("fz3", fzc=1)
fz_tick(200)
fz = of_type(take(), "fz")
check(len(fz) == 3 and all(not m["l"] and "cx" not in m for m in fz), f"fz: nothing where nothing freezes: {fz}")
check(g.package.loaded["scripts.frozen_cells"].counts.searches == 0, "fz: and no cell searched")

# A cell with more than a tick may read: it goes on where it was, and what it read so far is in storage.
fz_world()
for i in range(60):
    for j in range(20):
        spawn("stone-wall", 0.5 + i / 2, 0.5 + j / 2, force="player", frozen=True)
fz_start("fz4", fzc=1)
fz_mod = g.package.loaded["scripts.frozen_cells"]
for _ in range(80):  # (the next round, if the first is through)
    if g.storage.f3d.frost and g.storage.f3d.frost.cell:
        break
    tick(1)
check(g.storage.f3d.frost.cell is not None and len(g.storage.f3d.frost.cell.found) == 1200, "fz: a cell of 1200 is kept half read")
fz_tick(60)
check(len(fz_all(fz_cells(take(), {}))) == 1200, "fz: a cell of 1200 is told whole, over several ticks")
