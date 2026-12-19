# Bridge test slice 63_ug_geom_cache.py
# Regression for belt_sim_read geom_cache key: hidden underground lines (3, 4) of the same prototype,
# direction, type, line index, and line count can have different span lengths (`line.line_length`).
# Without `line.line_length` in `gkey`, the second underground pair inherited the first pair's cached
# span length (e.g. 5 tiles instead of 4, or 6 instead of 9).

fresh_world()

UGX, UGY = 7400.5, 7400.5
UG_HELLO = {"t": "hello", "v": 1, "sid": "ug-geom-63", "w": 1, "z": 1, "bl": 1, "bs": 1}

g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "geom_cache on"}))


def _collect_lm(ticks=16):
    lm = {}
    for _ in range(ticks):
        tick(1)
        for m in of_type(take(), "bs"):
            arr = m.get("lm", [])
            for i in range(0, len(arr), 12):
                lm[int(arr[i])] = [int(v) for v in arr[i + 1:i + 12]]
    return lm


def _spawn_ug_pair(name, x, y, direction, span):
    dx, dy = (1, 0) if direction == 4 else (0, 1)
    u_in = spawn(name, x, y, force="player", direction=direction, type="input", lines=4)
    u_out = spawn(name, x + dx * span, y + dy * span, force="player", direction=direction, type="output", lines=4)
    F.pair_undergrounds(u_in, u_out)
    for ln in (3, 4):
        F.set_line_length(u_in, ln, float(span))
    for ent in (u_in, u_out):
        F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
    return u_in, u_out


# 4 vs 5 tile regular undergrounds (same prototype, direction, sub, index, #lc)
ug4_in, _ = _spawn_ug_pair("underground-belt", UGX, UGY, 4, 4)
ug5_in, _ = _spawn_ug_pair("underground-belt", UGX, UGY + 2, 4, 5)
# 6 vs 9 tile south undergrounds
ug6_in, _ = _spawn_ug_pair("underground-belt", UGX + 2, UGY + 4, 8, 6)
ug9_in, _ = _spawn_ug_pair("underground-belt", UGX + 4, UGY + 4, 8, 9)

send(UG_HELLO)
send({"t": "focus", "x": fixed(UGX + 4), "y": fixed(UGY + 4), "r": 48})
send({"t": "bfar", "r": 0, "n": 16, "m": 0})
lm1 = _collect_lm(16)

k4_l3, k5_l3 = int(ug4_in.unit_number) * 8 + 3, int(ug5_in.unit_number) * 8 + 3
k6_l3, k9_l3 = int(ug6_in.unit_number) * 8 + 3, int(ug9_in.unit_number) * 8 + 3

check(k4_l3 in lm1 and k5_l3 in lm1, f"ug_geom_cache: 4 and 5 tile lm arrived ({k4_l3 in lm1}, {k5_l3 in lm1})")
check(k6_l3 in lm1 and k9_l3 in lm1, f"ug_geom_cache: 6 and 9 tile lm arrived ({k6_l3 in lm1}, {k9_l3 in lm1})")

check(lm1[k4_l3][0] == 4 and lm1[k4_l3][1] == 4 * 256,
      f"ug_geom_cache: 4-tile span must stay 1024u: {lm1[k4_l3]}")
check(lm1[k5_l3][0] == 4 and lm1[k5_l3][1] == 5 * 256,
      f"ug_geom_cache: 5-tile span must not inherit 4-tile length: {lm1[k5_l3]}")
check(lm1[k6_l3][0] == 4 and lm1[k6_l3][1] == 6 * 256,
      f"ug_geom_cache: 6-tile fast span must stay 1536u: {lm1[k6_l3]}")
check(lm1[k9_l3][0] == 4 and lm1[k9_l3][1] == 9 * 256,
      f"ug_geom_cache: 9-tile fast span must not inherit 6-tile length: {lm1[k9_l3]}")

# Verify cache hits still occur when span length actually matches (second 4-tile pair)
bs_mod = g.package.loaded["scripts.belt_sim"]
hits_before = int(bs_mod.counts.geom_cache_hits or 0)
ug4b_in, _ = _spawn_ug_pair("underground-belt", UGX, UGY + 4, 4, 4)
lm2 = _collect_lm(6)
hits_after = int(bs_mod.counts.geom_cache_hits or 0)
k4b_l3 = int(ug4b_in.unit_number) * 8 + 3
check(k4b_l3 in lm2 and lm2[k4b_l3][1] == 4 * 256,
      f"ug_geom_cache: second 4-tile pair has 1024u: {lm2.get(k4b_l3)}")
check(hits_after > hits_before,
      f"ug_geom_cache: matching-span pair should hit geom_cache ({hits_before} -> {hits_after})")
