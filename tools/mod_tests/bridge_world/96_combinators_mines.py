# Bridge test slice 96: a combinator's operation (`extra.op`, circuits.lua) and a land mine not armed yet (`extra.lm`,
# world_chunk.lua) in their records.

fresh_world()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(4)
take()
cm_record = lua.eval('function(e) return package.loaded["scripts.world"].record(e) end')
cm_operation = lua.eval("""function(kind, parameters)
  return package.loaded["scripts.circuits"].operation({ type = kind,
    get_control_behavior = function() return parameters and { parameters = parameters } or nil end })
end""")
cm_me = g.storage.f3d.puppet
cm_x, cm_y = math.floor(cm_me.position.x), math.floor(cm_me.position.y)
for cm_cx in range(cm_x // 32 - 1, cm_x // 32 + 2):
    for cm_cy in range(cm_y // 32 - 1, cm_y // 32 + 2):
        F.charted[f"{cm_cx},{cm_cy}"] = True
send({"t": "sub", "c": [[x, y] for x in range(cm_x // 32 - 1, cm_x // 32 + 2) for y in range(cm_y // 32 - 1, cm_y // 32 + 2)]})
tick(120)
take()


def cm_extra(e):
    rec = to_py(cm_record(e))
    return rec[5] if len(rec) == 6 else {}


def cm_op(kind, parameters):
    return cm_operation(kind, None if parameters is None else lua.table_from(parameters, recursive=True))


def cm_updates(e):
    """The `op` of each `upd` sent for the entity since the last take()."""
    return [(m["e"][5] if len(m["e"]) == 6 else {}).get("op") for m in of_type(take(), "upd") if m["e"][0] == e.unit_number]


# 1. The codes: each operation's symbol, Factorio's defaults with nothing set, both spellings of a comparison.
got = [cm_op("arithmetic-combinator", {"operation": o}) for o in ("+", "-", "*", "/", "%", "^", "<<", ">>", "AND", "OR", "XOR")]
check(got == list(range(1, 12)), f"op: the eleven arithmetic operations are 1 to 11: {got}")
got = [cm_op("decider-combinator", {"conditions": [{"comparator": c}, {"comparator": "="}]})
       for c in ("=", ">", "<", "\u2260", "\u2265", "\u2264", "!=", ">=", "<=")]
check(got == [1, 2, 3, 4, 5, 6, 4, 5, 6], f"op: a decider shows its first condition's comparison: {got}")
got = [cm_op("selector-combinator", p) for p in (
    {"operation": "select", "select_max": True}, {"operation": "select", "select_max": False}, {"operation": "count"},
    {"operation": "random"}, {"operation": "stack-size"}, {"operation": "rocket-capacity"}, {"operation": "quality-transfer"},
    {"operation": "quality-filter"}, {"operation": "quality-select"}, {"operation": "time"})]
check(got == [1, 2, 3, 4, 5, 6, 7, 7, 7, 8], f"op: the selector's operations: {got}")
got = [cm_op(k, p) for k in ("arithmetic-combinator", "decider-combinator", "selector-combinator") for p in (None, {})]
check(got == [3, 3, 3, 3, 1, 1], f"op: nothing set is *, < and the most: {got}")
got = [cm_op("arithmetic-combinator", {"operation": "?"}), cm_op("decider-combinator", {"conditions": 5}), cm_op("constant-combinator", {})]
check(got == [None, None, None], f"op: an unknown or unreadable operation and a constant combinator have none: {got}")

# 2. In the record, and sent again when it changes: from Zenith's window, Factorio's, and a paste.
cm_arith = spawn("arithmetic-combinator", cm_x + 3.5, cm_y + 3.0, force="player")
check(cm_extra(cm_arith).get("op") == 3, f"op: with the record: {cm_extra(cm_arith)}")
send(open_cmd(cm_arith))
tick(2)
take()
cm_cb = {"first_signal": {"type": "item", "name": "iron-plate"}, "second_constant": 2, "operation": "+",
         "output_signal": {"type": "item", "name": "iron-plate"}}
send({"t": "set_cb", "u": cm_arith.unit_number, "cb": cm_cb})
tick(2)
got = cm_updates(cm_arith)
check(got == [1], f"op: set_cb with another operation sends the record again: {got}")
send({"t": "set_cb", "u": cm_arith.unit_number, "cb": {**cm_cb, "second_constant": 7}})
tick(2)
got = cm_updates(cm_arith)
check(got == [], f"op: with the same operation it doesn't: {got}")
cm_arith.get_control_behavior().parameters = lua.table_from({"operation": "XOR"})
F["raise"]("on_gui_closed", lua.table_from({"entity": cm_arith, "player_index": 1}))
tick(2)
got = cm_updates(cm_arith)
check(got == [11], f"op: a window closed in Factorio sends it: {got}")
cm_arith.get_control_behavior().parameters = lua.table_from({"operation": "-"})
F["raise"]("on_entity_settings_pasted", lua.table_from({"destination": cm_arith, "source": cm_arith, "player_index": 1}))
tick(2)
got = cm_updates(cm_arith)
check(got == [2], f"op: settings pasted onto it in Factorio send it: {got}")

# 3. A mine: the ticks until it is armed, none once it is; an enemy's is told apart, armed or not.
cm_mine = spawn("land-mine", cm_x + 5.5, cm_y + 3.5, force="player")
check(cm_extra(cm_mine).get("lm") == 120, f"lm: a fresh mine has the ticks left: {cm_extra(cm_mine)}")
cm_mine.timeout = 30
check(cm_extra(cm_mine).get("lm") == 30, f"lm: read when the record is made: {cm_extra(cm_mine)}")
cm_mine.armed = True
check("lm" not in cm_extra(cm_mine), f"lm: an armed mine has none: {cm_extra(cm_mine)}")
cm_foe = spawn("land-mine", cm_x + 7.5, cm_y + 3.5, force="enemy")
check(cm_extra(cm_foe).get("lm") == -121, f"lm: an enemy's not armed: -1 - the ticks: {cm_extra(cm_foe)}")
cm_foe.armed = True
check(cm_extra(cm_foe).get("lm") == -1, f"lm: an enemy's armed one: -1: {cm_extra(cm_foe)}")
cm_ally = spawn("land-mine", cm_x + 9.5, cm_y + 3.5, force="ally", armed=True)
check("lm" not in cm_extra(cm_ally), f"lm: a friend's armed one looks like one's own: {cm_extra(cm_ally)}")
for e in (cm_arith, cm_mine, cm_foe, cm_ally):
    e.destroy()
tick(2)
take()
