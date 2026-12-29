# Bridge test slice 96_heat_temperatures.py
# `ht` says how hot heat exchangers are as well (boilers whose energy source is heat), beside heat pipes and reactors,
# and never a burner boiler, which has no temperature; `hr` names the prototypes whose glow doesn't go from 350 to
# 1000 degrees (Space Age's heating tower, from 50). With the searches kept between updates (gc_lean) and without.

fresh_world()

send({"t": "hello", "v": 1, "sid": "ht", "w": 1})
tick(2)
ht_f = g.storage.f3d.focus
ht_x, ht_y = math.floor(ht_f.x), math.floor(ht_f.y)
ht_all = [spawn("heat-pipe", ht_x + 4.5, ht_y + 4.5, force="player", temperature=700.4),
          spawn("heat-exchanger", ht_x + 4.5, ht_y + 7.0, force="player", temperature=512.6),
          spawn("nuclear-reactor", ht_x + 10.5, ht_y + 4.5, force="player")]
ht_burner = spawn("boiler", ht_x + 4.5, ht_y + 10.0, force="player")
ht_tower = next(i for i, p in enumerate(sorted(k for k in g.prototypes.entity.keys()), 1) if p == "heating-tower")


def ht_last(ticks=130):
    take()
    tick(ticks)
    parts = [m for m in of_type(take(), "ht")]
    whole = [m for m in parts if m["part"] == 1]
    return dict(zip(parts[-1]["l"][::2], parts[-1]["l"][1::2])) if parts else {}, whole[-1].get("hr") if whole else None


for ht_lean in (True, False):
    g.storage.f3d_perf = lua.table_from({"gc_lean": ht_lean})
    ht_now, ht_hr = ht_last()
    check(ht_now == {ht_all[0].unit_number: 700, ht_all[1].unit_number: 513, ht_all[2].unit_number: 500},
          f"ht: a heat pipe, a heat exchanger and a reactor, no burner boiler (gc_lean {ht_lean}): {ht_now}")
    check(ht_hr == [ht_tower, 50, 1000], f"ht: hr names the heating tower's range alone (gc_lean {ht_lean}): {ht_hr}")
g.storage.f3d_perf = None
ht_all[1].temperature = 641
check(ht_last()[0].get(ht_all[1].unit_number) == 641, "ht: a heat exchanger's new temperature comes with the next update")

# A wide detail radius: the heat is read in four pieces, each kept on its own, and every thing comes once.
g.settings["global"]["f3d-detail-radius"].value = 64
ht_far = [spawn("heat-pipe", ht_x + 0.5, ht_y + dy + 0.5, force="player", temperature=400 + dy) for dy in (-60, -33, -20, 20, 33, 60)]
g.storage.f3d.focus = lua.table_from({"x": ht_x, "y": ht_y, "r": 96})
tick(130)
take()
tick(60)
ht_flat = [v for m in of_type(take(), "ht") for v in m["l"]]
ht_units = ht_flat[::2]
check(sorted(ht_units) == sorted(e.unit_number for e in ht_all + ht_far), f"ht at radius 64: all heat things once, whatever piece they lie in: {ht_flat}")
ht_meta = g.storage.f3d.fp_meta
check(ht_meta is not None and sorted(int(k) for k in ht_meta.ht.keys()) == [41, 42, 43, 44], "ht at radius 64: four pieces")
g.settings["global"]["f3d-detail-radius"].value = 24
for e in ht_all + ht_far + [ht_burner]:
    e.destroy()
