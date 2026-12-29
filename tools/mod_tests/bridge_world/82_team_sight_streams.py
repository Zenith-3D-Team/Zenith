# Bridge test slice 82_team_sight_streams.py
# `/f3d-perf team_sight` (map_teams.lua, docs/decisions/VIEW-OTHER-FORCES.md): what moves, works, fires, sounds and is
# hovered. The same seconds are played twice, with a busy base in a chunk and without it, and all the client is sent
# is compared: out of the force's sight the two are the same, message for message; in sight, for the force's own base,
# and with the switch off, each kind of message tells of the base (so the comparison sees what it should).

fresh_world()

TS_C = TEAM_FAR
TS_MID = (TS_C[0] * 32 + 16.0, TS_C[1] * 32 + 16.0)
# What Zenith's hello asks for beside the belts and hands (bridge.gd _send_hello): each brings messages of its own.
TS_FLAGS = {"cx": 1, "tv": 1, "sk": 1, "skn": 1, "smk": 1, "spks": 1, "ha": 1, "mst": 1, "fzc": 1}


def ts_base(force):
    """One of each thing that has messages of its own, in chunk TEAM_FAR."""
    at = lambda x, y: team_at(TS_C, x, y)  # noqa: E731
    b = {}
    b["car"] = spawn("car", *at(4.5, 4.5), force=force)
    b["asm"] = spawn("assembling-machine-1", *at(8.5, 4.5), force=force)
    b["asm"].set_recipe("iron-gear-wheel")
    b["dark"] = spawn("assembling-machine-1", *at(12.5, 4.5), force=force)
    b["dark"].status = g.defines.entity_status.no_power
    b["dark"].electric_network_id = None
    b["mods"] = spawn("assembling-machine-1", *at(16.5, 4.5), force=force)
    F.inventories[b["mods"]]["modules"].insert(lua.table_from({"name": "speed-module", "count": 1}))
    b["chest"] = spawn("wooden-chest", *at(20.5, 4.5), force=force)
    F.inventories[b["chest"]]["chest"].insert(lua.table_from({"name": "coal", "count": 50}))
    b["gate"] = spawn("gate", *at(24.5, 4.5), force=force)
    b["pipe"] = spawn("pipe", *at(4.5, 9.5), force=force)
    F.set_fluid(b["pipe"], 1, lua.table_from({"name": "water", "amount": 80, "temperature": 15}))
    b["heat"] = spawn("heat-pipe", *at(6.5, 9.5), force=force, temperature=512)
    b["ins"] = spawn("inserter", *at(8.5, 9.5), force=force, direction=4)
    F.set_hand(b["ins"], *at(9.0, 9.5), "iron-plate")
    b["gun"] = spawn("gun-turret", *at(12.0, 10.0), force=force)
    b["gun"].orientation = 0.25
    b["loco"] = spawn("locomotive", *at(16.0, 12.0), force=force)
    b["robot"] = spawn("logistic-robot", *at(20.5, 9.5), force=force)
    b["robot"].get_inventory(g.defines.inventory.robot_cargo).insert(lua.table_from({"name": "iron-plate", "count": 4}))
    b["rod"] = spawn("lightning-rod", *at(28.5, 14.5), force=force)
    b["b1"] = spawn("transport-belt", *at(4.5, 16.5), force=force, direction=4)
    b["b2"] = spawn("transport-belt", *at(5.5, 16.5), force=force, direction=4)
    F.link_belts(b["b1"], b["b2"])
    F.put_on_belt(b["b1"], 1, "iron-plate", 0.5, 8201)
    b["silo"] = spawn("rocket-silo", *at(24.5, 14.5), force=force)
    b["item"] = spawn("item-on-ground", *at(10.5, 20.5), stack={"name": "iron-plate", "count": 1})
    b["rocket"] = spawn("rocket", *at(14.0, 20.0))
    b["fire"] = spawn("fire-flame", *at(18.0, 20.0))
    b["lamp"] = spawn("small-lamp", *at(28.5, 9.5), force=force)
    b["tower"] = spawn("agricultural-tower", *at(28.5, 24.5), force=force)
    b["wall"] = spawn("stone-wall", *at(3.5, 28.5), force=force)
    b["hurt"] = spawn("wooden-chest", *at(6.5, 28.5), force=force)
    b["rail"] = spawn("straight-rail", *at(21.0, 21.0), force=force, direction=0)
    F.rail_segments[b["rail"]] = lua.table_from([b["rail"]])
    F.rail_blocks[b["rail"]] = 1
    b["engine"] = spawn("steam-engine", *at(28.5, 4.5), force=force)
    b["engine"].energy_generated_last_tick = 9000
    for e in b.values():
        team_event("script_raised_built", entity=e)
    spawn("small-biter-corpse", *at(14.5, 28.5))
    return b


def ts_act(b, i, biter, plant):
    """What happens at the base, step i."""
    x, y = team_at(TS_C, 4.5 + i * 0.25, 4.5)
    b["car"].teleport(team_pos(x, y))
    b["robot"].teleport(team_pos(*team_at(TS_C, 20.5 + i * 0.25, 9.5)))
    b["loco"].teleport(team_pos(*team_at(TS_C, 16.0 + i * 0.25, 12.0)))
    b["rocket"].teleport(team_pos(*team_at(TS_C, 14.0 + i * 0.25, 20.0)))
    b["asm"].status = g.defines.entity_status.working if i % 8 < 4 else g.defines.entity_status.no_ingredients
    b["asm"].crafting_progress = (i % 10) / 10
    b["gate"].gate_phase = "opened" if i % 8 < 4 else "closed"
    F.set_hand(b["ins"], *team_at(TS_C, 8.0 + i % 4 * 0.4, 9.5), "iron-plate")
    b["gun"].shooting_target = biter
    if i == 0:
        biter.commandable.command = lua.table_from({"type": g.defines.command.attack, "target": b["wall"]})
        spawn("fire-sticker", *team_at(TS_C, 2.0, 28.0), target=biter, time_to_live=900)
        b["hurt"].health = 50
        team_event("on_entity_damaged", entity=b["hurt"])
    if i == 10:
        for hit in (b["gun"], biter):
            other = biter if hit == b["gun"] else b["gun"]
            team_event("on_entity_damaged", entity=hit, cause=other, source=other, force=other.force, final_damage_amount=5,
                       final_health=50, damage_type=g.prototypes.damage_type["physical"])
    if i == 12:
        team_event("on_tower_planted_seed", tower=b["tower"], plant=plant, seed=lua.table_from({"name": "yumako-seed"}))
        team_event("on_rocket_launch_ordered", rocket_silo=b["silo"], rocket=b["silo"])
    if i == 14:
        team_event("on_entity_died", entity=b["lamp"], cause=biter, source=biter, damage_type=g.prototypes.damage_type["physical"])
        b["lamp"].destroy()
    if i == 16:
        team_event("on_script_trigger_effect", effect_id="zenith-flash/6000/60/5/60/0/200/800", surface_index=1, target_position=team_pos(*TS_MID))


def ts_play(base=None, sight=None, switch=None, teams=True, hello=None, share=True, each=None):
    """Two seconds with the client's camera at the base; each(i) is called before every step. The messages by kind."""
    team_world(teams=teams, switch=switch)
    if teams and share:
        g.game.forces["blue"].share_chart = True
        g.game.forces["blue"].friends["player"] = True
    if sight:
        F.visible[f"{sight} 1,{TS_C[0]},{TS_C[1]}"] = True
    # A biter and a plant, there in every play: what fights the base, and what its tower harvests.
    biter = spawn("small-biter", *team_at(TS_C, 2.0, 28.0), force="enemy")
    plant = spawn("yumako-tree", *team_at(TS_C, 27.5, 27.5), tick_grown=g.game.tick + 3000)
    b = ts_base(base) if base else None
    F.planet_data.lightning = lua.table_from(["fulgora", "nauvis"])
    forget(g.package.loaded["scripts.planets"].tick, "lightning_cache")
    bolt = None
    send({"t": "hello", "v": 1, "sid": "team-80", "w": 1, "lv": 1, "z": 1, "lod": 1, **TS_FLAGS, **(hello or {}),
          **({"bin": protocol.WIRE_VERSION} if BINARY else {})})
    send({"t": "focus", "x": fixed(TS_MID[0]), "y": fixed(TS_MID[1]), "r": 40})
    send({"t": "sub", "c": [list(TS_C)]})
    send({"t": "altc", "on": 1, "g": 3})
    send({"t": "alt", "on": 1})
    send({"t": "bfar", "r": 200, "n": 64, "m": 0})
    out = {}
    for i in range(65):
        if each:
            each(i)
        if i == 30:
            send({"t": "lod_sub", "si": 1, "act": "want", "res": 8, "c": [list(TS_C)]})
        if i == 40:
            send({"t": "lod_sub", "si": 1, "act": "want", "res": 2, "c": [list(TS_C)]})
        if i == 50:
            send({"t": "lod_sub", "si": 1, "q": 7, "act": "map"})
        # A bolt that strikes near the base, where its rod draws it.
        if i == 15:
            bolt = spawn("lightning", *team_at(TS_C, 30.5, 14.5 - 24))
        elif i == 30:
            bolt.destroy()
        if i == 25:
            x, y = team_at(TS_C, 8.5, 4.5)
            send({"t": "rblk", "u": [b["rail"].unit_number if b else 987654]})
            send({"t": "hinfo", "q": 5, "u": b["asm"].unit_number if b else 987654, "p": 0, "x": fixed(x), "y": fixed(y)})
        if b:
            ts_act(b, i, biter, plant)
        elif i == 12:
            team_event("script_raised_built", entity=plant)
        tick(2)
        for m in take():
            out.setdefault(m["t"], []).append(m)
    return out


def ts_said(msgs):
    """The messages without when they went (a chunk with more in it may take a tick longer), how much work they took
    (`bs` w) and the unit number the client itself named (hinfo)."""
    drop = {"k", "w"}
    return [{k: v for k, v in m.items() if not (k in drop and m["t"] != "me") and (m["t"], k) != ("hinfo", "u")} for m in msgs]


def ts_told(a, b):
    """The kinds of message that differ. (`wb`, how much work the mod did, may.)"""
    return {t for t in set(a) | set(b) if t != "wb" and ts_said(a.get(t, [])) != ts_said(b.get(t, []))}


def ts_diff(hello=None, **kw):
    """What a base adds to the messages: the kinds, and one or two of each for the text of a failure."""
    a, b = ts_play(hello=hello, **kw), ts_play(hello=hello, **{**kw, "base": None})
    kinds = ts_told(a, b)
    return kinds, {t: [m for m in ts_said(a.get(t, [])) if m not in ts_said(b.get(t, []))][:2] for t in kinds}


# 1. Every kind of message, for a client that is told each belt item and robot, and one that simulates them.
TS_LIVE = {"mv", "st", "ts", "tf", "pj", "gf", "gi", "ih", "fl", "ht", "pw", "ac", "am", "atk", "afx", "died", "esnd", "tr",
           "chunk", "ents", "add", "del", "hinfo", "lod", "lodr", "rk", "bfar", "hp", "en", "rblk", "ai", "lt", "smk", "mst", "crp", "sk"}
TS_NOBODYS = {"pj", "gf", "afx", "crp", "sk"}  # nobody's things: with other teams about, not even at the force's own dark base
TS_SIM = {"b": 1, "bl": 1, "bs": 1, "rb": 1, "ie": 2, "ho": 1}
for ts_hello, ts_kinds in ((None, TS_LIVE | {"bi", "rc"}), (TS_SIM, TS_LIVE | {"bs", "rb"})):
    how = "simulating client" if ts_hello else "plain client"
    for what, kw in (("a hostile base", {"base": "red"}), ("a friend's", {"base": "blue"}),
                     ("a friend sees it but shares no chart", {"base": "red", "sight": "blue", "share": False})):
        kinds, said = ts_diff(ts_hello, **kw)
        check(not kinds, f"{how}, {what}, out of sight: nothing tells of it: {said}")
    for what, kw in (("a hostile base in sight", {"base": "red", "sight": "player"}), ("a friend's in sight", {"base": "blue", "sight": "player"}),
                     ("in a friend's shared sight", {"base": "red", "sight": "blue"}), ("the switch off", {"base": "red", "switch": "off"}),
                     ("the force's own, no other team", {"base": "player", "teams": False})):
        kinds, said = ts_diff(ts_hello, **kw)
        check(ts_kinds <= kinds, f"{how}, {what}: all is told; missing {sorted(ts_kinds - kinds)}")
    kinds, said = ts_diff(ts_hello, base="player")
    check(ts_kinds - TS_NOBODYS <= kinds, f"{how}, the force's own base out of sight stays live; missing {sorted(ts_kinds - TS_NOBODYS - kinds)}")
    on, off = ts_play("player", teams=False, hello=ts_hello), ts_play("player", teams=False, hello=ts_hello, switch="off")
    check(on == off, f"{how}, one team: message for message the same with the switch on and off: {ts_told(on, off)}")
check(any("f" in m for m in ts_play("red", sight="player").get("lt", [])), "a bomb's flash in sight is told: out of sight it is the fog that hides it")

# 2. What is written to storage is the same, every step, on a peer that has none of the modules' caches, while the base
# comes into sight and goes out of it: Factorio's own, and a roboport's (what sends at once keeps that for a second or two).
TS_CLEAR = """
function()
  local met, cleared = {}, 0
  local function walk(fn)
    if met[fn] then return end
    met[fn] = true
    for i = 1, 255 do
      local name, v = debug.getupvalue(fn, i)
      if not name then break end
      if name == "RP_SEEN" then v.map, v.count, cleared = {}, 0, cleared + 1 end
      if type(v) == "function" then walk(v) end
    end
  end
  for _, fn in pairs(package.loaded["scripts.map"]) do
    if type(fn) == "function" then walk(fn) end
  end
  return cleared
end
"""
TS_NETWORK = """{ valid = true, find_cell_closest_to = function()
  return { valid = true, mobile = false, is_in_construction_range = function() return true end }
end }"""
TS_STORES = ("f3d", "f3d_team_seen", "f3d_lod", "f3d_sched")


def ts_peer(joined, cover):
    """The stores' text before every step."""
    said, clear = [], None

    def each(i):
        nonlocal clear
        if cover:
            F.construction_networks = lua.table_from([lua.eval(TS_NETWORK)] if 4 <= i < 12 or 30 <= i < 36 else [])
        else:
            F.visible[f"player 1,{TS_C[0]},{TS_C[1]}"] = True if 20 <= i < 45 else None
        if joined:
            clear = clear or lua.eval(TS_CLEAR)
            g.package.loaded["scripts.map_teams"].reset()
            check(clear() > 0 or i > 0, "the roboports' cache is found, and cleared")
        said.append([team_text(f"storage.{k}") for k in TS_STORES])

    ts_play("red", hello=TS_SIM, each=each)
    F.construction_networks = None
    return said


for cover in (False, True):
    ts_kept, ts_joined = ts_peer(False, cover), ts_peer(True, cover)
    check("stone-wall" in ts_kept[-1][1], "the base is remembered")
    apart = [(i, k, a, b) for i, (x, y) in enumerate(zip(ts_kept, ts_joined)) for k, a, b in zip(TS_STORES, x, y) if a != b]
    for i, k, a, b in apart[:1]:
        at = next((n for n, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
        check(False, f"storage.{k} differs between peers at step {i} ({'a roboport' if cover else 'Factorio'} shows the base): "
              f"...{a[max(0, at - 80):at + 60]} | {b[max(0, at - 80):at + 60]}")
    check(not apart, "storage is the same on both peers all along")

# 3. The far view: as last seen out of sight, at every size; the region's count says nothing of what goes on there.
team_world()
send({"t": "hello", "v": 1, "sid": "team-80", "w": 1, "lod": 1, **({"bin": protocol.WIRE_VERSION} if BINARY else {})})
tick(2)
ts_wall_id = int(g.package.loaded["scripts.registry"].entity_id("stone-wall"))


def ts_far(res):
    """The wall cells of the chunk at that size, and the revision sent with it."""
    take()
    send({"t": "lod_sub", "si": 1, "act": "want", "res": res, "c": [list(TS_C)]})
    for _ in range(40):
        tick(1)
        got = [m for m in of_type(take(), "lod") if (m["cx"], m["cy"], m["res"]) == (*TS_C, res)]
        if got:
            cells = [e for i in range(0, len(got[-1]["el"]), 3) for e in [got[-1]["el"][i]] * got[-1]["el"][i + 2]]
            return {i for i, e in enumerate(cells) if e == ts_wall_id}, got[-1]["rv"]
    check(False, f"no lod at {res}")
    return set(), 0


def ts_cell(x, y, res):
    return int(y // res) * (32 // res) + int(x // res)


def ts_region():
    return int(g.package.loaded["scripts.world"].region_rev(1, TS_C[0] // 16, TS_C[1] // 16))


TS_SIZES = (2, 4, 8, 16, 32)
for older in ("", "lod_opt_034", "lod_one_search"):
    team_world()
    if older:
        F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": f"{older} off"}))
    send({"t": "hello", "v": 1, "sid": "team-80", "w": 1, "lod": 1, **({"bin": protocol.WIRE_VERSION} if BINARY else {})})
    tick(2)
    count = ts_region()
    first = team_build("stone-wall", *team_at(TS_C, 4.5, 4.5), force="red")
    how = f"far view{', ' + older + ' off' if older else ''}"
    check(all(ts_far(res) == (set(), 0) for res in TS_SIZES), f"{how}: a wall never seen isn't in it, nor in its revision")
    check(ts_region() == count, f"{how}: nor in the region's count: {count} {ts_region()}")
    team_shown("player", True)
    tick(3)
    check(all(ts_far(res)[0] == {ts_cell(4.5, 4.5, res)} for res in TS_SIZES), f"{how}: in sight it is")
    team_event("on_chunk_charted", surface_index=1, position=team_pos(*TS_C), force=g.game.forces["player"])
    tick(3)
    seen_count = ts_region()
    check(seen_count > count, f"{how}: and the region's count goes up")
    team_shown("player", False)
    tick(3)
    seen_rv = ts_far(8)[1]
    team_remove(first)
    team_build("stone-wall", *team_at(TS_C, 20.5, 20.5), force="red")
    team_event("on_chunk_charted", surface_index=1, position=team_pos(*TS_C), force=g.game.forces["red"])
    tick(3)
    check(all(ts_far(res)[0] == {ts_cell(4.5, 4.5, res)} for res in TS_SIZES), f"{how}: out of sight again, as last seen: {ts_far(8)}")
    check(ts_region() == seen_count and ts_far(8)[1] == seen_rv, f"{how}: with no word of a change")
    team_build("stone-wall", *team_at(TS_C, 28.5, 4.5), force="player")
    check(ts_region() > seen_count and ts_far(2)[0] == {ts_cell(4.5, 4.5, 2), ts_cell(28.5, 4.5, 2)}, f"{how}: the force's own wall there is live")
    team_shown("player", True)
    tick(3)
    check(ts_far(2)[0] == {ts_cell(20.5, 20.5, 2), ts_cell(28.5, 4.5, 2)}, f"{how}: back in sight, as it is")

# 4. What needs a scene of its own: belts built and switched off, a pinned vehicle, a spidertron's leader.


def ts_scene(force, seen, hello=None):
    """A client that has looked at the chunk while it was in sight; then in sight still, or not."""
    team_world()
    F.visible[f"player 1,{TS_C[0]},{TS_C[1]}"] = True
    b = {"belt": spawn("transport-belt", *team_at(TS_C, 4.5, 16.5), force=force, direction=4),
         "wired": spawn("transport-belt", *team_at(TS_C, 4.5, 20.5), force=force, direction=4),
         "lamp": spawn("small-lamp", *team_at(TS_C, 5.5, 21.5), force=force),
         "car": spawn("car", *team_at(TS_C, 10.5, 10.5), force=force),
         "spider": spawn("spidertron", 4.0, 4.0, force="player")}
    F.connect(b["wired"], b["lamp"], g.defines.wire_type.red)
    F.put_on_belt(b["belt"], 1, "iron-plate", 0.5, 8301)
    send({"t": "hello", "v": 1, "sid": "team-80", "w": 1, "lv": 1, "z": 1, **(hello or {}),
          **({"bin": protocol.WIRE_VERSION} if BINARY else {})})
    send({"t": "focus", "x": fixed(TS_MID[0]), "y": fixed(TS_MID[1]), "r": 40})
    send({"t": "sub", "c": [list(TS_C)]})
    tick(20)
    team_shown("player", seen)
    tick(12)
    take()
    return b


def ts_run(n):
    out = []
    for _ in range(n):
        tick(1)
        out += take()
    return out


for seen in (True, False):
    how = "in sight" if seen else "out of sight"
    b = ts_scene("blue", seen, TS_SIM)
    unit = b["wired"].unit_number
    b["wired"].status = g.defines.entity_status.disabled_by_control_behavior
    states = {m["l"][i]: m["l"][i + 1] for m in of_type(ts_run(40), "st") for i in range(0, len(m["l"]), 2)}
    check((states.get(unit) == 5) == seen, f"a belt switched off {how}: {states}")
    # A belt built onto the loaded one: with what is on it, at once.
    new = spawn("transport-belt", *team_at(TS_C, 5.5, 16.5), force="blue", direction=4)
    F.link_belts(b["belt"], new)
    F.put_on_belt(new, 1, "copper-plate", 0.5, 8302)
    team_event("script_raised_built", entity=new)
    told = [m for m in ts_run(3) if m["t"] == "bs" and (m.get("lm") or m.get("sl"))]
    check(bool(told) == seen, f"a belt built {how}: {told}")
    # A friend's car pinned, and one a spidertron follows.
    car = b["car"].unit_number
    send({"t": "pin_q", "l": [car]})
    tick(1)
    pins = of_type(take(), "pinp")
    check(pins and [r[0] for r in pins[-1]["l"]] == ([car] if seen else []) and not pins[-1]["g"], f"a friend's car pinned, {how}: {pins}")
    send({"t": "spider_go", "l": [b["spider"].unit_number], "x": fixed(100), "y": fixed(100), "f": car})
    tick(1)
    check((b["spider"].follow_target is not None) == seen, f"a spidertron told to follow it, {how}")
    b["spider"].follow_target = b["car"]
    take()
    send({"t": "spider_q", "l": [b["spider"].unit_number]})
    tick(1)
    spd = of_type(take(), "spd")
    check(spd and (spd[-1]["l"][0][3] == car) == seen, f"what a spidertron follows, {how}: {spd}")

# 5. A radar of the force's own, and a client that never opens its map: with no real player on the force Factorio lights
# no chunk, and the bridge goes by the radars itself.
team_world()
ts_wall = team_build("stone-wall", *team_at(TS_C, 4.5, 4.5), force="red")
send({"t": "hello", "v": 1, "sid": "team-80", "w": 1, "lv": 1, **({"bin": protocol.WIRE_VERSION} if BINARY else {})})
send({"t": "sub", "c": [list(TS_C)]})
for ts_radar in (False, True):
    if ts_radar:
        team_build("radar", *team_at(TS_C, 20.5, 20.5), force="player", status=g.defines.entity_status.working)
    ts_seen = {r[0] for m in of_type(ts_run(90), "ents") for r in m["e"]}
    check((ts_wall.unit_number in ts_seen) == ts_radar, f"a hostile wall with a radar of the force's own there: {ts_radar}: {ts_seen}")


# 6. Loaded belts are kept 16 tiles past the square the scan looks at. Another team's aren't: nothing would see their
# chunk go dark there.
def ts_names(m, lanes):
    """Whether a message holds one of these numbers."""
    if isinstance(m, (dict, list)):
        return any(ts_names(v, lanes) for v in (m.values() if isinstance(m, dict) else m))
    return not isinstance(m, bool) and m in lanes


for force in ("player", "red"):
    b = ts_scene(force, True, TS_SIM)
    ts_unit = b["belt"].unit_number
    ts_loaded = lua.eval("function(u) return storage.f3d.bs.belts[u] ~= nil end")
    check(ts_loaded(ts_unit), f"{force}'s belt in the square is loaded")
    send({"t": "focus", "x": fixed(TS_MID[0] + 18.5), "y": fixed(TS_MID[1]), "r": 40})  # (the square goes 24 out)
    ts_run(60)
    check(ts_loaded(ts_unit) == (force == "player"), f"{force}'s belt just past the square is kept: {ts_loaded(ts_unit)}")
    team_shown("player", False)
    ts_run(60)
    b["belt"].direction = 0
    team_event("on_player_rotated_entity", entity=b["belt"], previous_direction=4)
    F.put_on_belt(b["belt"], 1, "copper-plate", 0.25, 8399)
    ts_heard = [m["t"] for m in ts_run(60) if ts_names(m, {ts_unit, *range(ts_unit * 8, ts_unit * 8 + 9)})]
    check(bool(ts_heard) == (force == "player"), f"{force}'s belt there, turned out of sight, is told of: {ts_heard}")

# 7. The client's force becomes another one, and forces are merged: what is another team's now, and what isn't, is sent
# again, in the chunks the client has and for its far view.
for merged in (False, True):
    how = "red merged into the client's force" if merged else "the client joins red"
    team_world()
    ts_theirs = team_build("stone-wall", *team_at(TS_C, 4.5, 4.5), force="red")
    ts_belt = team_build("transport-belt", *team_at(TS_C, 8.5, 4.5), force="red", direction=4)
    ts_ours = team_build("stone-wall", *team_at(TS_C, 12.5, 4.5), force="player")
    send({"t": "hello", "v": 1, "sid": "team-80", "w": 1, "lv": 1, **TS_SIM, **({"bin": protocol.WIRE_VERSION} if BINARY else {})})
    send({"t": "focus", "x": fixed(TS_MID[0]), "y": fixed(TS_MID[1]), "r": 40})
    send({"t": "sub", "c": [list(TS_C)]})
    ts_first = [r[0] for m in of_type(ts_run(60), "ents") for r in m["e"]]
    check(ts_ours.unit_number in ts_first and ts_theirs.unit_number not in ts_first, f"{how}: before, only its own is sent: {ts_first}")
    check(not ts_run(60) or not of_type(take(), "ents"), f"{how}: and no more than once")
    count = ts_region()
    if merged:
        for e in (ts_theirs, ts_belt):
            e.force = g.game.forces["player"]
        team_event("on_forces_merged", source_name="red", source_index=4, destination=g.game.forces["player"])
    else:
        F.whole_team("red")
        g.storage.f3d.puppet.force = g.game.forces["red"]
    ts_after = [r[0] for m in of_type(ts_run(60), "ents") for r in m["e"]]
    check(ts_theirs.unit_number in ts_after, f"{how}: its new own wall is sent: {ts_after}")
    check((ts_ours.unit_number in ts_after) == merged, f"{how}: the wall of its force before, out of sight now, is not named: {ts_after}")
    check(bool(lua.eval("function(u) return storage.f3d.bs.belts[u] ~= nil end")(ts_belt.unit_number)), f"{how}: and its belt is loaded")
    check(ts_region() > count, f"{how}: its far view asks again")
