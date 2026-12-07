# Bridge test slice 18: QOL-GAPS U1 and U2. Undo and redo of wires made and removed (wiring.lua) and of
# tiles placed and removed (tiles.lua), one entry per drag of the brush (`st`), as Factorio 2.0's undo
# has them; and the deconstruction planner's depleted-drill filter (depleted_drills.lua), kept by the
# planner's item_number since Factorio drops a settings key it doesn't know.

import json as uw_json

fresh_world()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(4)
uw_msgs = take()
uw_eid = {rec[1]: rec[0] for m in of_type(uw_msgs, "protos") for rec in m["l"]}
uw_tid = {rec[1]: rec[0] for m in of_type(uw_msgs, "tprotos") for rec in m["l"]}
uw_me = g.storage.f3d.puppet
uw_x, uw_y = math.floor(uw_me.position.x), math.floor(uw_me.position.y)
uw_ids = g.defines.wire_connector_id
uw_perf = g.package.loaded["scripts.perf"]
uw_cx, uw_cy = math.floor(uw_x / 32), math.floor(uw_y / 32)
for uw_i in (-1, 0, 1):
    for uw_j in (-1, 0, 1):
        F.charted[f"{uw_cx + uw_i},{uw_cy + uw_j}"] = True  # ghosts and planners want charted ground
send({"t": "sub", "c": [[uw_cx + dx, uw_cy + dy] for dx in (-1, 0, 1) for dy in (-1, 0, 1)]})
send({"t": "focus", "x": fixed(uw_x), "y": fixed(uw_y), "r": 64})
tick(4)
take()


def uw_end(entity):
    p = entity.position
    return {"u": entity.unit_number, "p": uw_eid[entity.name], "x": fixed(p.x), "y": fixed(p.y), "mx": fixed(p.x), "my": fixed(p.y)}


def uw_hist(msgs):
    return of_type(msgs, "hist")


def uw_wired(a, b, kind):
    return a.get_wire_connector(kind, False).is_connected_to(b.get_wire_connector(kind, False))


# --- wires -------------------------------------------------------------------------------------
uw_a = spawn("small-electric-pole", uw_x + 2.5, uw_y + 0.5, force="player")
uw_b = spawn("small-electric-pole", uw_x + 5.5, uw_y + 0.5, force="player")
uw_c = spawn("small-electric-pole", uw_x + 2.5, uw_y + 3.5, force="player")
take()
send({"t": "wire", "k": "r", "a": uw_end(uw_a), "b": uw_end(uw_b)})
tick(2)
uw_h = uw_hist(take())
check(uw_h and uw_h[-1]["what"] == "wire" and uw_h[-1].get("n") == 1 and uw_h[-1].get("nm") == "red"
      and uw_wired(uw_a, uw_b, uw_ids.circuit_red),
      f"U1: a red wire made is an undo entry, `wire`, one red wire: {uw_h}")
uw_add = uw_h[-1]["h"] if uw_h else 0
send({"t": "undo", "h": uw_add})
tick(2)
uw_msgs = take()
check(not uw_wired(uw_a, uw_b, uw_ids.circuit_red), "U1: undo takes the red wire away again")
check({m["e"][0] for m in of_type(uw_msgs, "upd")} >= {uw_a.unit_number, uw_b.unit_number} and not uw_hist(uw_msgs),
      f"and both ends are sent again (once each), the undo remembered as nothing new: {[m['e'][0] for m in of_type(uw_msgs, 'upd')]}")
check(len(of_type(uw_msgs, "upd")) == 2, f"each end sent once: {len(of_type(uw_msgs, 'upd'))}")
send({"t": "redo", "h": uw_add})
tick(2)
take()
check(uw_wired(uw_a, uw_b, uw_ids.circuit_red), "U1: redo makes the wire again")
send({"t": "wire", "k": "r", "a": uw_end(uw_a), "b": uw_end(uw_b)})
tick(2)
uw_h = uw_hist(take())
check(uw_h and uw_h[-1]["what"] == "wire removal" and not uw_wired(uw_a, uw_b, uw_ids.circuit_red),
      f"U1: the same pair again takes the wire away, `wire removal`: {uw_h}")
uw_del = uw_h[-1]["h"] if uw_h else 0
send({"t": "undo", "h": uw_del})
tick(2)
take()
check(uw_wired(uw_a, uw_b, uw_ids.circuit_red), "U1: undoing a wire's removal puts it back")
send({"t": "redo", "h": uw_del})
tick(2)
take()
check(not uw_wired(uw_a, uw_b, uw_ids.circuit_red), "and redo takes it away again")
# A pole's cables removed (Shift+click): one entry for all of them.
send({"t": "wire", "k": "w", "a": uw_end(uw_a), "b": uw_end(uw_b)})
send({"t": "wire", "k": "w", "a": uw_end(uw_a), "b": uw_end(uw_c)})
tick(2)
take()
send({"t": "wire_clear", **{k: v for k, v in uw_end(uw_a).items() if k in ("u", "p", "x", "y")}})
tick(2)
uw_h = uw_hist(take())
check(uw_h and uw_h[-1]["what"] == "wire removal" and uw_h[-1].get("n") == 2 and uw_h[-1].get("nm") == "copper"
      and not uw_wired(uw_a, uw_b, uw_ids.pole_copper) and not uw_wired(uw_a, uw_c, uw_ids.pole_copper),
      f"U1: removing a pole's cables is one entry, two copper wires: {uw_h}")
send({"t": "undo", "h": uw_h[-1]["h"] if uw_h else 0})
tick(2)
take()
check(uw_wired(uw_a, uw_b, uw_ids.pole_copper) and uw_wired(uw_a, uw_c, uw_ids.pole_copper), "U1: undo puts both cables back")
# An end rebuilt in the same place (robots rebuilding a mined pole) is found by its name and position.
send({"t": "undo", "h": uw_add})  # the red wire's addition: gone already, nothing to take away
tick(2)
take()
uw_b.destroy()
uw_b2 = spawn("small-electric-pole", uw_x + 5.5, uw_y + 0.5, force="player")
send({"t": "redo", "h": uw_add})
tick(2)
take()
check(uw_wired(uw_a, uw_b2, uw_ids.circuit_red), "U1: redo wires the pole built where the old one stood")
# /f3d-perf undo_wires_tiles off: not remembered, as before.
uw_perf.command("undo_wires_tiles off")
send({"t": "wire", "k": "g", "a": uw_end(uw_a), "b": uw_end(uw_b2)})
tick(2)
uw_msgs = take()
check(uw_wired(uw_a, uw_b2, uw_ids.circuit_green) and not uw_hist(uw_msgs), "undo_wires_tiles off: a wire made isn't remembered")
uw_perf.command("undo_wires_tiles default")

# --- tiles -------------------------------------------------------------------------------------
uw_me.insert(lua.table_from({"name": "concrete", "count": 20}))
uw_tx, uw_ty = uw_x + 1, uw_y + 6
F.surface.set_tile(uw_tx, uw_ty, "stone-path")  # a placed tile under one of them
send({"t": "tile", "item": "concrete", "x": fixed(uw_tx + 1.0), "y": fixed(uw_ty + 1.0), "n": 2, "st": 77})
tick(2)
uw_h = uw_hist(take())
uw_laid = [(uw_tx + dx, uw_ty + dy) for dx in (0, 1) for dy in (0, 1)]
check(uw_h and uw_h[-1]["what"] == "tiles" and uw_h[-1].get("n") == 4 and uw_h[-1].get("nm") == "concrete"
      and all(F.surface.get_tile(x, y).name == "concrete" for x, y in uw_laid),
      f"U1: tiles laid are an undo entry, `tiles`, four concrete: {uw_h}")
uw_tiles = uw_h[-1]["h"] if uw_h else 0
send({"t": "tile", "item": "concrete", "x": fixed(uw_tx + 2.5), "y": fixed(uw_ty + 0.5), "n": 1, "st": 77})
tick(2)
uw_h = uw_hist(take())
check(uw_h and uw_h[-1]["h"] == uw_tiles and uw_h[-1].get("n") == 5,
      f"U1: the same drag (st) adds to its entry, sent again with the new count (Factorio merges a drag): {uw_h}")
uw_laid.append((uw_tx + 2, uw_ty))
send({"t": "tile", "item": "concrete", "x": fixed(uw_tx + 3.5), "y": fixed(uw_ty + 0.5), "n": 1, "st": 78})
tick(2)
uw_h = uw_hist(take())
check(uw_h and uw_h[-1]["h"] == uw_tiles + 1, f"another drag is an entry of its own: {uw_h}")
send({"t": "undo", "h": uw_tiles})
tick(2)
uw_msgs = take()
uw_marked = sorted(k for k, v in F.tile_decon.items() if v)
uw_ghosts = [m["e"] for m in of_type(uw_msgs, "add") if m["e"][1] == uw_eid["tile-ghost"]]
check(uw_marked == sorted(f"{x},{y}" for x, y in uw_laid if (x, y) != (uw_tx, uw_ty)),
      f"U1: undo marks the tiles laid on the ground for deconstruction, as Factorio undoes building: {uw_marked}")
check(len(uw_ghosts) == 1 and uw_ghosts[0][5].get("tg") == uw_tid["stone-path"]
      and uw_ghosts[0][2:4] == [fixed(uw_tx + 0.5), fixed(uw_ty + 0.5)],
      f"and puts a ghost of the stone path back where concrete went over it (deconstructing wouldn't bring it back): {uw_ghosts}")
send({"t": "redo", "h": uw_tiles})
tick(2)
uw_msgs = take()
check(not [k for k, v in F.tile_decon.items() if v] and len(of_type(uw_msgs, "del")) == 1,
      f"U1: redo cancels those marks and takes the stone path's ghost away: {F.tile_decon}, {of_type(uw_msgs, 'del')}")
# Tile ghosts (Shift): undo takes them away, redo puts them back.
send({"t": "tile", "item": "concrete", "x": fixed(uw_tx + 6.5), "y": fixed(uw_ty + 0.5), "n": 1, "ghost": 1, "st": 79})
tick(2)
uw_msgs = take()
uw_h = uw_hist(uw_msgs)
check(uw_h and uw_h[-1]["what"] == "tiles" and len(of_type(uw_msgs, "add")) == 1, f"U1: a tile ghost placed is remembered too: {uw_h}")
send({"t": "undo", "h": uw_h[-1]["h"] if uw_h else 0})
tick(2)
uw_msgs = take()
check(len(of_type(uw_msgs, "del")) == 1 and not F.surface.get_tile(uw_tx + 6, uw_ty).has_tile_ghost("player"),
      "U1: undoing it takes the ghost away")
send({"t": "redo", "h": uw_h[-1]["h"] if uw_h else 0})
tick(2)
uw_msgs = take()
check(len(of_type(uw_msgs, "add")) == 1 and F.surface.get_tile(uw_tx + 6, uw_ty).has_tile_ghost("player"), "and redo puts it back")
# Mining tiles: undo puts a ghost of the tile back; a ghost taken away comes back as a ghost.
send({"t": "tile_mine", "x": fixed(uw_tx + 3.5), "y": fixed(uw_ty + 0.5), "n": 1, "st": 80})
send({"t": "tile_mine", "x": fixed(uw_tx + 6.5), "y": fixed(uw_ty + 0.5), "n": 1, "st": 80})
tick(2)
uw_msgs = take()
uw_h = uw_hist(uw_msgs)
check(uw_h and uw_h[-1]["what"] == "tile removal" and uw_h[-1].get("n") == 2 and uw_h[-1].get("nm") == "concrete"
      and len({m["h"] for m in uw_h}) == 1 and F.surface.get_tile(uw_tx + 3, uw_ty).name != "concrete",
      f"U1: a drag of tile mining is one `tile removal` entry (a tile and a ghost): {uw_h}")
send({"t": "undo", "h": uw_h[-1]["h"] if uw_h else 0})
tick(2)
uw_msgs = take()
uw_ghosts = sorted((m["e"][2], m["e"][5].get("tg")) for m in of_type(uw_msgs, "add") if m["e"][1] == uw_eid["tile-ghost"])
check(uw_ghosts == sorted([(fixed(uw_tx + 3.5), uw_tid["concrete"]), (fixed(uw_tx + 6.5), uw_tid["concrete"])]),
      f"U1: undoing it puts ghosts of what was removed back: {uw_ghosts}")
send({"t": "redo", "h": uw_h[-1]["h"] if uw_h else 0})
tick(2)
uw_msgs = take()
check(len(of_type(uw_msgs, "del")) == 2, f"and redo takes them away again: {of_type(uw_msgs, 'del')}")
uw_perf.command("undo_wires_tiles off")
send({"t": "tile", "item": "concrete", "x": fixed(uw_tx + 3.5), "y": fixed(uw_ty + 1.5), "n": 1, "st": 81})
tick(2)
uw_msgs = take()
check(F.surface.get_tile(uw_tx + 3, uw_ty + 1).name == "concrete" and not uw_hist(uw_msgs), "undo_wires_tiles off: tiles laid aren't remembered")
uw_perf.command("undo_wires_tiles default")

# --- U2: the depleted-drill filter -------------------------------------------------------------
uw_dx, uw_dy = uw_x - 20, uw_y + 20
uw_ore = spawn("iron-ore", uw_dx + 0.5, uw_dy + 0.5)
uw_full = spawn("electric-mining-drill", uw_dx + 0.5, uw_dy + 0.5, force="player")  # over ore
uw_empty = spawn("electric-mining-drill", uw_dx + 8.5, uw_dy + 0.5, force="player")  # nothing under it
uw_burner = spawn("burner-mining-drill", uw_dx + 14, uw_dy + 1, force="player")  # nothing under it
uw_chest = spawn("wooden-chest", uw_dx + 18.5, uw_dy + 0.5, force="player")
uw_area = {"x1": fixed(uw_dx - 2), "y1": fixed(uw_dy - 2), "x2": fixed(uw_dx + 20), "y2": fixed(uw_dy + 3)}
uw_dd = {"deconstruction_planner": {"item": "deconstruction-planner", "version": 1, "settings": {"zenith_depleted_drills": True}}}
send({"t": "bp_set", "q": 61, "i": 0, "s": "0J" + uw_json.dumps(uw_dd)})
tick(2)
uw_ok = of_type(take(), "bp_ok")
uw_slot = uw_ok[-1]["i"] if uw_ok else 0
check(uw_ok and uw_ok[-1]["item"] == "deconstruction-planner", f"U2: a planner with the filter is written into the inventory: {uw_ok}")
send({"t": "bp_get", "q": 62, "i": uw_slot})
tick(2)
uw_bp = of_type(take(), "bp")
uw_back = uw_json.loads(uw_bp[-1]["s"][2:]) if uw_bp and uw_bp[-1]["s"].startswith("0J") else {}
check(uw_back.get("deconstruction_planner", {}).get("settings", {}).get("zenith_depleted_drills") is True,
      f"U2: its string comes back with the filter, which Factorio itself drops on import: {uw_bp}")
send({"t": "decon", "i": uw_slot, "cancel": 0, **uw_area})
tick(2)
uw_h = uw_hist(take())
check(F.decon_marks[uw_empty] is True and F.decon_marks[uw_burner] is True and F.decon_marks[uw_full] is None
      and F.decon_marks[uw_chest] is None,
      "U2: it marks only the mining drills with nothing left to mine (not the one over ore, nor the chest)")
check(uw_h and uw_h[-1]["what"] == "deconstruction" and uw_h[-1].get("n") == 2, f"and is remembered for undo: {uw_h}")
send({"t": "decon", "i": uw_slot, "cancel": 1, **uw_area})
tick(2)
take()
check(F.decon_marks[uw_empty] is None and F.decon_marks[uw_burner] is None, "U2: Shift (cancel) takes those marks away")
# A whitelist still applies.
uw_dd["deconstruction_planner"]["settings"]["entity_filters"] = [{"name": "burner-mining-drill", "index": 1}]
send({"t": "bp_set", "q": 63, "i": uw_slot, "s": "0J" + uw_json.dumps(uw_dd)})
send({"t": "decon", "i": uw_slot, "cancel": 0, **uw_area})
tick(2)
take()
check(F.decon_marks[uw_burner] is True and F.decon_marks[uw_empty] is None, "U2: with a whitelist, only the depleted drills it names")
send({"t": "decon", "i": uw_slot, "cancel": 1, **uw_area})
# The planner moved to another slot keeps it (item_number); written again without it, it is gone.
uw_inv = uw_me.get_main_inventory()
uw_free = uw_inv.find_empty_stack()[1]
uw_inv[uw_free].swap_stack(uw_inv[uw_slot])
send({"t": "decon", "i": uw_free, "cancel": 0, **uw_area})
tick(2)
take()
check(F.decon_marks[uw_burner] is True and F.decon_marks[uw_full] is None, "U2: moved to another slot, the planner keeps the filter")
send({"t": "decon", "i": uw_free, "cancel": 1, **uw_area})
send({"t": "bp_set", "q": 64, "i": uw_free, "s": "0J" + uw_json.dumps(
    {"deconstruction_planner": {"item": "deconstruction-planner", "version": 1, "settings": {}}})})
send({"t": "decon", "i": uw_free, "cancel": 0, **uw_area})
tick(2)
take()
check(F.decon_marks[uw_full] is True and F.decon_marks[uw_chest] is True, "U2: without it, the planner takes everything again")
send({"t": "decon", "i": uw_free, "cancel": 1, **uw_area})
tick(2)
take()
