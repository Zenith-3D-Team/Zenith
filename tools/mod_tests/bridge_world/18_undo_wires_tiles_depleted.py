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
# A second Shift+click takes the circuit wires, one entry for both colours; a third finds nothing.
send({"t": "wire", "k": "r", "a": uw_end(uw_a), "b": uw_end(uw_b)})
send({"t": "wire", "k": "g", "a": uw_end(uw_a), "b": uw_end(uw_b)})
send({"t": "wire", "k": "g", "a": uw_end(uw_a), "b": uw_end(uw_c)})
tick(2)
take()
uw_clear = {"t": "wire_clear", **{k: v for k, v in uw_end(uw_a).items() if k in ("u", "p", "x", "y")}}


def uw_circuit():
    return (uw_wired(uw_a, uw_b, uw_ids.circuit_red), uw_wired(uw_a, uw_b, uw_ids.circuit_green),
            uw_wired(uw_a, uw_c, uw_ids.circuit_green))


send(uw_clear)
tick(2)
uw_h1 = uw_hist(take())
check(not uw_wired(uw_a, uw_b, uw_ids.pole_copper) and not uw_wired(uw_a, uw_c, uw_ids.pole_copper) and uw_circuit() == (True, True, True),
      f"N3: the first clear takes the copper cables and leaves the circuit wires: {uw_circuit()}")
send(uw_clear)
tick(2)
uw_msgs = take()
uw_h2 = uw_hist(uw_msgs)
check(uw_circuit() == (False, False, False), f"N3: the second clear takes the red and green wires: {uw_circuit()}")
check(len(uw_h2) == 1 and uw_h2[0]["what"] == "wire removal" and uw_h2[0].get("n") == 3 and "nm" not in uw_h2[0],
      f"N3: as one undo entry of three wires, without a colour as they differ: {uw_h2}")
check(sorted(m["e"][0] for m in of_type(uw_msgs, "upd")) == sorted([uw_a.unit_number, uw_b.unit_number, uw_c.unit_number]),
      f"N3: the pole and both others are sent again, once each: {[m['e'][0] for m in of_type(uw_msgs, 'upd')]}")
check([m["s"] for m in of_type(uw_msgs, "ui_sfx")] == ["wire_disconnect"], f"N3: with the wire sound: {of_type(uw_msgs, 'ui_sfx')}")
send(uw_clear)
tick(2)
uw_msgs = take()
check(not uw_hist(uw_msgs) and not of_type(uw_msgs, "ui_sfx"), "N3: a pole without wires: no entry, no sound")
send({"t": "undo", "h": uw_h2[-1]["h"] if uw_h2 else 0})
tick(2)
take()
check(uw_circuit() == (True, True, True) and not uw_wired(uw_a, uw_b, uw_ids.pole_copper),
      f"N3: undo of the second clear brings the circuit wires back, not the copper: {uw_circuit()}")
uw_perf.command("pole_clear_circuit off")
send(uw_clear)
tick(2)
check(uw_circuit() == (True, True, True) and not uw_hist(take()), "pole_clear_circuit off: the circuit wires stay")
uw_perf.command("pole_clear_circuit default")
send(uw_clear)
tick(2)
take()
send({"t": "undo", "h": uw_h1[-1]["h"] if uw_h1 else 0})
tick(2)
take()
check(uw_circuit() == (False, False, False) and uw_wired(uw_a, uw_b, uw_ids.pole_copper) and uw_wired(uw_a, uw_c, uw_ids.pole_copper),
      "N3: undo of the first clear brings the copper cables back")
uw_chest = spawn("wooden-chest", uw_x + 4.5, uw_y + 3.5, force="player")
take()
send({"t": "wire_clear", **{k: v for k, v in uw_end(uw_chest).items() if k in ("u", "p", "x", "y")}})
tick(2)
check(any("Only electric poles" in m["text"] for m in of_type(take(), "msg")), "N3: anything but a pole is refused")
uw_chest.destroy()
# Wires a mod made (origin script) stay, are in no entry, and don't stand in the way of the circuit wires.
uw_s1 = spawn("small-electric-pole", uw_x - 1.5, uw_y + 0.5, force="player")
uw_s2 = spawn("small-electric-pole", uw_x - 1.5, uw_y + 3.5, force="player")
uw_type, uw_script = g.defines.wire_type, g.defines.wire_origin.script
F.connect(uw_s1, uw_s2, uw_type.copper, uw_script)
F.connect(uw_s1, uw_s2, uw_type.green, uw_script)
F.connect(uw_s1, uw_s2, uw_type.red)
take()


def uw_origins(kind):
    return [c.origin for c in uw_s1.get_wire_connector(kind, False).connections.values()]


uw_clear = {"t": "wire_clear", **{k: v for k, v in uw_end(uw_s1).items() if k in ("u", "p", "x", "y")}}
send(uw_clear)
tick(2)
uw_h = uw_hist(take())
check(len(uw_h) == 1 and uw_h[0].get("n") == 1 and uw_h[0].get("nm") == "red" and uw_origins(uw_ids.circuit_red) == [],
      f"N3: with a script's copper wire on the pole the player's red one goes at once, alone in its entry: {uw_h}")
check(uw_origins(uw_ids.pole_copper) == [uw_script] and uw_origins(uw_ids.circuit_green) == [uw_script], "N3: the script's wires stay")
send({"t": "undo", "h": uw_h[-1]["h"] if uw_h else 0})
tick(2)
take()
check(uw_origins(uw_ids.circuit_red) == [g.defines.wire_origin.player] and uw_origins(uw_ids.pole_copper) == [uw_script]
      and uw_origins(uw_ids.circuit_green) == [uw_script], "N3: undo puts the red wire back and adds none beside the script's")
# Another force's pole is refused, its copper too.
uw_e1 = spawn("small-electric-pole", uw_x - 1.5, uw_y - 1.5, force="enemy")
uw_e2 = spawn("small-electric-pole", uw_x - 4.5, uw_y - 1.5, force="enemy")
F.connect(uw_e1, uw_e2, uw_type.copper)
take()
send({"t": "wire_clear", **{k: v for k, v in uw_end(uw_e1).items() if k in ("u", "p", "x", "y")}})
tick(2)
uw_msgs = take()
check(any("another force" in m["text"] for m in of_type(uw_msgs, "msg")) and not uw_hist(uw_msgs)
      and uw_wired(uw_e1, uw_e2, uw_ids.pole_copper), f"N3: another force's pole keeps its cables: {of_type(uw_msgs, 'msg')}")
# Nor can a wire be made to it, from either end, or taken off; a friend's (its force lists the player's) and nobody's can.
uw_own = {"t": "wire", "k": "w", "a": uw_end(uw_s1), "b": uw_end(uw_e1)}
for uw_cmd in (uw_own, {**uw_own, "a": uw_own["b"], "b": uw_own["a"]}, {**uw_own, "a": uw_end(uw_e1), "b": uw_end(uw_e2)}):
    send(uw_cmd)
    tick(2)
    uw_msgs = take()
    check(any("another force" in m["text"] for m in of_type(uw_msgs, "msg")) and not uw_hist(uw_msgs) and not of_type(uw_msgs, "ui_sfx"),
          f"N3: a wire to another force's pole is refused: {of_type(uw_msgs, 'msg')}")
check(not uw_wired(uw_s1, uw_e1, uw_ids.pole_copper) and uw_wired(uw_e1, uw_e2, uw_ids.pole_copper), "N3: and nothing changed")
g.game.forces.enemy.friends["player"] = True
send({**uw_own, "a": uw_own["b"], "b": uw_own["a"]})
tick(2)
uw_h = uw_hist(take())
check(uw_wired(uw_s1, uw_e1, uw_ids.pole_copper) and len(uw_h) == 1, f"N3: a friend's pole can be wired, and undone: {uw_h}")
g.game.forces.enemy.friends["player"] = None
send({"t": "undo", "h": uw_h[-1]["h"] if uw_h else 0})
tick(2)
take()
check(uw_wired(uw_s1, uw_e1, uw_ids.pole_copper), "N3: no friend any more: undo leaves the wire")
uw_n = spawn("small-electric-pole", uw_x + 0.5, uw_y - 1.5, force="neutral")
send({**uw_own, "b": uw_end(uw_n)})
tick(2)
take()
check(uw_wired(uw_s1, uw_n, uw_ids.pole_copper), "N3: so can one that is nobody's")
uw_n.destroy()
for uw_pole in (uw_s1, uw_s2, uw_e1, uw_e2):
    uw_pole.destroy()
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

# Ctrl+Z twice, the first a long one that goes a slice at a time (area_jobs.lua): the second, of ghosts alone on the
# same ground, waits behind it instead of running first and finding nothing.
uw_order = lua.eval("""function()
  local history = package.loaded["scripts.history"]
  local kept = storage.f3d.area_jobs
  storage.f3d.area_jobs = {}
  local ground = { si = 1, x1 = 0, y1 = 0, x2 = 10, y2 = 10 }
  local long = {}
  for i = 1, 400 do long[i] = {} end
  local first = history.later({ what = "deconstruction", force = "player", list = long, ground = ground }, true)
  local second = history.later({ what = "blueprint", force = "player", placed = { {} }, marked = {}, parts = { {} },
    ground = ground }, true)
  local away = history.later({ what = "blueprint", force = "player", placed = { {} }, marked = {}, parts = { {} },
    ground = { si = 1, x1 = 50, y1 = 50, x2 = 60, y2 = 60 } }, true)
  storage.f3d.area_jobs = kept
  return tostring(first) .. " " .. tostring(second) .. " " .. tostring(away)
end""")
uw_got = uw_order()
check(uw_got == "true true false", f"undo: ghosts alone wait behind a long undo on their ground, not elsewhere: {uw_got}")
