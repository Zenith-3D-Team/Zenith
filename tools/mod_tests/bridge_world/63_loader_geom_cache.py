# Bridge test slice 63_loader_geom_cache.py
# The belt_sim_read geom_cache key tells an input loader from an output loader: both have the same prototype,
# direction, line index and length, but their lines run the other way round.

fresh_world()

LGX, LGY = 7600.5, 7600.5
LG_HELLO = {"t": "hello", "v": 1, "sid": "loader-geom-63", "w": 1, "z": 1, "bl": 1, "bs": 1}

g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "geom_cache on"}))


def lg_loader(y, kind):
    e = spawn("loader", LGX, y, force="player", direction=4, type=kind)
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    return e


def lg_run():
    for _ in range(16):
        tick(1)
        take()
    counts = g.package.loaded["scripts.belt_sim"].counts
    return int(counts.geom_cache_misses or 0), int(counts.geom_cache_hits or 0)


lg_loader(LGY, "output")
send(LG_HELLO)
send({"t": "focus", "x": fixed(LGX), "y": fixed(LGY), "r": 48})
send({"t": "bfar", "r": 0, "n": 16, "m": 0})
lg_first = lg_run()
check(lg_first[0] > 0, f"loader_geom_cache: the output loader's lines were worked out: {lg_first}")
lg_loader(LGY + 4, "input")
lg_second = lg_run()
check(lg_second[0] >= lg_first[0] + 2,
      f"loader_geom_cache: an input loader doesn't take an output loader's shapes ({lg_first} -> {lg_second})")
