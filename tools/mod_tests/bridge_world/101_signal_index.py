# Bridge test slice 101: what a signal chooser can offer (`sig_index` -> `sigx`, pedia.lua), and a signal's quality in a
# train stop's settings (trains.lua) and in what an entity sees on its networks (circuits.lua).

fresh_world()
# Before the first tick, which builds the index ahead: a mod's signals, one hidden, one a blueprint parameter; an item
# Factoriopedia hides but the chooser has; a recipe with its product's picture.
lua.execute("""
local function virtual(name, extra)
  local p = { name = name, hidden = false, parameter = false, special = false, group = { name = "signals", order = "y" },
    subgroup = { name = "virtual-signal-letter", order = "c" }, order = "zz[mod]" }
  for k, v in pairs(extra or {}) do p[k] = v end
  prototypes.virtual_signal[name] = setmetatable(p, { __index = function(_, k) error("LuaVirtualSignalPrototype doesn't contain key " .. tostring(k)) end })
end
virtual("my-mod-signal")
virtual("si-hidden", { hidden = true })
virtual("si-parameter", { parameter = true })
local function item(name, key)
  local p = {}
  for k, v in pairs(prototypes.item["iron-plate"]) do p[k] = v end
  p.name = name
  p[key] = true
  prototypes.item[name] = setmetatable(p, getmetatable(prototypes.item["iron-plate"]))
end
item("si-no-page", "hidden_in_factoriopedia")
item("si-hidden-item", "hidden")
prototypes.recipe["iron-gear-wheel"].hide_from_signal_gui = true
""")
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(40)
check(not of_type(take(), "sigx"), "sigx: comes only when asked for")


def si_ask():
    send({"t": "sig_index"})
    tick(6)
    return of_type(take(), "sigx")


si_msgs = si_ask()
si_rows = [r for m in si_msgs for r in m["l"]]
si_have = {(r[0], r[1]) for r in si_rows}
check(si_msgs and [m["part"] for m in si_msgs] == list(range(1, si_msgs[0]["parts"] + 1)), f"sigx: every part, in order: {len(si_msgs)}")
for si_want in (("virtual", "signal-everything"), ("virtual", "my-mod-signal"), ("item", "iron-plate"), ("item", "si-no-page"), ("fluid", "water"),
                ("recipe", "copper-cable"), ("quality", "rare"), ("space-location", "vulcanus"), ("asteroid-chunk", "metallic-asteroid-chunk"),
                ("entity", "small-biter")):
    check(si_want in si_have, f"sigx: {si_want} is offered")
for si_not in (("virtual", "si-hidden"), ("virtual", "si-parameter"), ("item", "si-hidden-item"), ("recipe", "iron-gear-wheel"),
               ("asteroid-chunk", "oxide-asteroid-chunk"), ("quality", "quality-unknown"), ("entity", "transport-belt")):
    check(si_not not in si_have, f"sigx: {si_not} is not")
check(["virtual", "my-mod-signal", "signals", "virtual-signal-letter", "zz[mod]"] in si_rows, "sigx: a row has its group, subgroup and order")
si_virtual = [r[1] for r in si_rows if r[0] == "virtual"]
check(si_virtual == ["signal-everything", "signal-A", "my-mod-signal", "signal-skull"], f"sigx: by subgroup order, then order: {si_virtual}")
si_groups = si_msgs[0].get("g", []) if si_msgs else []
check(["signals", "y"] in si_groups and not any("g" in m for m in si_msgs[1:]) and si_groups == sorted(si_groups, key=lambda x: (x[1], x[0])),
      f"sigx: the groups, in order, with the first part: {si_groups}")
si_order = [x[0] for x in si_groups]
si_at = [si_order.index(r[2]) for r in si_rows]
check(si_at == sorted(si_at), "sigx: the rows follow the groups' order")
check([m["l"] for m in si_ask()] == [m["l"] for m in si_msgs], "sigx: asked again, the same answer")
si_bad = [[p for p in protocol.problems({"t": "sigx", "part": 1, "parts": 1, "l": [[t, "nauvis", "space", "planets", "a"]]}) if "entry must be" in p]
          for t in ("planet", "space-location")]
check(si_bad[0] and not si_bad[1], f"protocol.py refuses a type that is not one of Factorio's: {si_bad}")

# A train stop's signals keep their quality both ways; normal is left out.
si_me = g.storage.f3d.puppet.position
si_cx, si_cy = math.floor(si_me.x) // 32, math.floor(si_me.y) // 32
for si_x in range(si_cx - 1, si_cx + 2):
    for si_y in range(si_cy - 1, si_cy + 2):
        F.charted[f"{si_x},{si_y}"] = True
send({"t": "sub", "c": [[x, y] for x in range(si_cx - 1, si_cx + 2) for y in range(si_cy - 1, si_cy + 2)]})
tick(60)
take()
si_stop = spawn("train-stop", math.floor(si_me.x) + 3, math.floor(si_me.y) + 3, force="player", backer_name="Signals")
send(open_cmd(si_stop))
tick(2)
take()
si_cond = {"first_signal": {"type": "item", "name": "iron-plate", "quality": "rare"}, "comparator": ">", "second_signal": {"type": "recipe", "name": "copper-cable"}}
send({"t": "set_stop", "u": si_stop.unit_number, "cb": {"limit": 1, "limit_sig": {"type": "quality", "name": "rare"},
      "pri_sig": {"type": "item", "name": "iron-plate", "quality": "epic"}, "cond": si_cond}})
tick(2)
si_guis = guis(take(), si_stop)
si_cb = si_guis[-1]["stop"]["cb"] if si_guis else {}
check(si_cb.get("limit_sig") == {"type": "quality", "name": "rare"} and si_cb.get("pri_sig") == {"type": "item", "name": "iron-plate", "quality": "epic"}
      and "count_sig" not in si_cb, f"a stop's signals: any type, with their quality, none when not set: {si_cb}")
check({k: si_cb.get("cond", {}).get(k) for k in si_cond} == si_cond, f"and its condition's: {si_cb.get('cond')}")
send({"t": "set_stop", "u": si_stop.unit_number, "cb": {"limit_sig": {}}})
tick(2)
si_guis = guis(take(), si_stop)
check(si_guis and "limit_sig" not in si_guis[-1]["stop"]["cb"], "{} clears a stop's signal")

# A combinator on a recipe and a rare item, and the qualities on its networks.
si_arith = spawn("arithmetic-combinator", math.floor(si_me.x) - 2.5, math.floor(si_me.y) + 3.0, force="player")
F.signals[si_arith] = lua.table_from({g.defines.wire_connector_id.circuit_red: [
    {"signal": {"type": "item", "name": "iron-plate", "quality": "normal"}, "count": 4}, {"signal": {"name": "iron-plate", "quality": "rare"}, "count": 2},
    {"signal": {"type": "recipe", "name": "copper-cable"}, "count": 1}]}, recursive=True)
send(open_cmd(si_arith))
si_set = {"first_signal": {"type": "recipe", "name": "copper-cable"}, "operation": "+", "second_signal": {"type": "item", "name": "iron-plate", "quality": "rare"},
          "output_signal": {"type": "quality", "name": "rare"}}
send({"t": "set_cb", "u": si_arith.unit_number, "cb": si_set})
tick(2)
si_guis = guis(take(), si_arith)
check(si_guis and si_guis[-1]["cb"] == si_set, f"a combinator's recipe, rare item and quality signals come back as set: {si_guis[-1:]}")
check(si_guis and si_guis[-1]["sig"]["r"] == [["item", "iron-plate", 4], ["item", "iron-plate", 2, "rare"], ["recipe", "copper-cable", 1]],
      f"sig: a quality is a fourth value, normal has none: {si_guis[-1]['sig'] if si_guis else None}")
send({"t": "close"})
tick(2)
take()
