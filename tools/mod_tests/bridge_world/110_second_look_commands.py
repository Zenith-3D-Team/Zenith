# Bridge test slice 110: who may open editor windows on a server (permissions.lua is_admin), a paste that changes only a
# loader's or an editor entity's settings, a platform with somebody on the way to it, and what a hovered combinator's
# signals are besides their names (`hinfo` `sg`).

fresh_world()
SL_HELLO = {"t": "hello", "v": 1, "sid": "sl110", "w": 1, "lv": 1}
send(SL_HELLO)
tick(4)
take()
sl_me = g.storage.f3d.puppet
sl_x, sl_y = math.floor(sl_me.position.x), math.floor(sl_me.position.y)


def sl_do(cmd, who=0):
    """What a command brings, sent from player `who`'s machine (0: the server itself)."""
    send(SL_HELLO)
    F.packet(json.dumps(cmd), CLIENT_PORT, who)
    tick(4)
    return take()


def sl_pick(name):
    F.commands["f3d-player"](lua.table_from({"name": "f3d-player", "parameter": name}))
    tick(2)
    take()


# --- 1. editor windows: the player who is played must be an admin, wherever the packet comes in -----------------------
SL_ONLY = "Only admins can open that"
sl_linked = spawn("linked-chest", sl_x + 0.5, sl_y - 2.5, force="player")
sl_box = spawn("infinity-chest", sl_x - 1.5, sl_y + 1.5, force="player")
sl_pipe = spawn("infinity-pipe", sl_x - 2.5, sl_y - 1.5, force="player")


def sl_opens(e, who=0):
    msgs = sl_do(open_cmd(e), who)
    said = SL_ONLY in texts(msgs)
    check(said != any("closed" not in m for m in guis(msgs, e)), f"110: a window or the reason why not: {msgs}")
    return not said


def sl_links(n, who=0):
    sl_do({"t": "set_editor_entity", "u": sl_linked.unit_number, "link": n}, who)
    return sl_linked.link_id == n


check(not any(sl_opens(e) for e in (sl_linked, sl_box, sl_pipe)), "110: the bridge's own character is no admin")
send({"t": "cmd", "id": 1, "text": "/f3d-player none"})
tick(2)
take()
check(g.storage.f3d.owner_pick == 0 and not sl_opens(sl_linked), "110: nor when it was picked from Zenith's own console")
sl_pick("none")
check(sl_opens(sl_linked), "110: but when the server's owner picked it")

sl_owner = F.make_offline_player(1, "owner", sl_x + 0.5, sl_y + 0.5)
sl_pick("owner")
check(g.storage.f3d.held_for == 1, "110: the bridge stands in for a player who is away")
check(not any(sl_opens(e) for e in (sl_linked, sl_box, sl_pipe)), "110: a stand-in for a player who isn't an admin opens none, from the server itself too")
sl_owner.admin = True
check(all(sl_opens(e) for e in (sl_box, sl_pipe, sl_linked)) and sl_links(5), "110: for an admin it opens and sets them")
send({"t": "cmd", "id": 2, "text": "/f3d-player owner"})
tick(2)
take()
check(g.storage.f3d.client_pick is True and not sl_opens(sl_linked), "110: not for an admin picked in Zenith's own console")
sl_pick("owner")
check(sl_opens(sl_linked), "110: picked in Factorio's again")
send({**SL_HELLO, "rl": 1})
check(not sl_links(6) and sl_linked.link_id == 5, "110: who counts as an admin over the relay is checked: the open window")
check(not any(sl_opens(e) for e in (sl_box, sl_pipe, sl_linked)), "110: who counts as an admin over the relay is checked: opening one")
sl_pick("none")
check(not sl_opens(sl_linked), "110: who counts as an admin over the relay is checked: the bridge's own character")
sl_pick("owner")
g.storage.f3d.client.rl = None
check(sl_opens(sl_linked), "110: beside the server as before")
sl_owner.admin = False
check(not sl_links(6) and sl_linked.link_id == 5, "110: no admin any more: the open window sets nothing")

sl_real = spawn("character", sl_x + 0.5, sl_y + 0.5, force="player")
F.connect_player(sl_owner, sl_real)
tick(2)
take()
check(g.storage.f3d.puppet.unit_number == sl_real.unit_number and not sl_opens(sl_linked) and not sl_opens(sl_linked, 1),
      "110: a connected player who isn't an admin opens none")
sl_boss = F.make_offline_player(2, "boss", 0, 0)
sl_boss.admin = True
check(not sl_opens(sl_linked, 2), "110: nor when an admin's machine plays them")
sl_owner.admin, sl_boss.admin = True, False
check(sl_opens(sl_linked) and sl_opens(sl_linked, 1), "110: a connected admin opens them")
g.storage.f3d.client.rl = True
check(not sl_opens(sl_linked, 1), "110: who counts as an admin over the relay is checked: a player's own machine")
g.storage.f3d.client.rl = None
check(sl_opens(sl_linked), "110: and without the relay again")
check(not sl_links(8, 2) and sl_links(9, 1) and not sl_opens(sl_linked, 2), "110: but not another player's machine that plays the admin")
F.multiplayer = False
sl_owner.admin = False
check(sl_opens(sl_linked), "110: in single player everyone")

# A world of its own for the rest: the bridge's own character.
fresh_world()
send(SL_HELLO)
tick(4)
take()
sl_me = g.storage.f3d.puppet
sl_x, sl_y = math.floor(sl_me.position.x), math.floor(sl_me.position.y)

# --- 2. a paste that changes only one of these settings is a paste ----------------------------------------------------
def sl_paste(what, name, first, change):
    """Two of `name`, both set by `first`, the source also by `change` (Lua over `e`): the paste is said, a second one isn't."""
    src, dst = spawn(name, sl_x + 3.5, sl_y + 8.5, force="player"), spawn(name, sl_x + 7.5, sl_y + 8.5, force="player")
    for e in (src, dst):
        lua.eval("function(e) " + first + " end")(e)
    cmd = {"t": "paste_settings", "f": list(target_of(src).values()), **target_of(dst)}

    def pasted():
        return any(m["s"] == "entity-settings-pasted" for m in of_type(sl_do(cmd), "ui_sfx"))
    check(not pasted(), f"110: {what}: nothing to paste, nothing said")
    lua.eval("function(e) " + change + " end")(src)
    check(pasted() and not pasted(), f"110: {what}: a paste of only that is said, once")
    src.destroy()
    dst.destroy()


SL_FILTER = "e.set_infinity_container_filter(1, { name = 'coal', quality = '%s', count = %d, mode = '%s' })"
sl_paste("a loader's filter mode", "loader", "e.set_filter(1, 'coal')", "e.loader_filter_mode = 'whitelist'")
sl_paste("a filter's quality", "loader", "e.set_filter(1, 'coal')", "e.set_filter(1, { name = 'coal', quality = 'rare', comparator = '=' })")
sl_paste("a filter's comparison", "loader", "e.set_filter(1, 'coal')", "e.set_filter(1, { name = 'coal', quality = 'normal', comparator = '>' })")
for sl_what, sl_new in (("count", ("normal", 6, "at-least")), ("quality", ("rare", 5, "at-least")), ("mode", ("normal", 5, "exactly"))):
    sl_paste(f"an infinity filter's {sl_what}", "infinity-chest", SL_FILTER % ("normal", 5, "at-least"), SL_FILTER % sl_new)
sl_paste("an infinity chest's other items", "infinity-chest", "", "e.remove_unfiltered_items = true")
SL_FLUID = "e.set_infinity_pipe_filter({ name = 'water', percentage = %s, mode = 'at-least', temperature = %d })"
sl_paste("an infinity pipe's fluid", "infinity-pipe", "", SL_FLUID % ("0.5", 15))
sl_paste("an infinity pipe's temperature", "infinity-pipe", SL_FLUID % ("0.5", 15), SL_FLUID % ("0.5", 90))
sl_paste("a linked chest's link", "linked-chest", "", "e.link_id = 7")
for sl_key in ("power_production", "power_usage", "electric_buffer_size"):
    sl_paste(f"an energy interface's {sl_key}", "electric-energy-interface", "", f"e.{sl_key} = 1234")

# --- 3. a platform isn't deleted under who flies to it ----------------------------------------------------------------
sl_force = g.game.forces.player
for _ in (1, 2):
    sl_force.create_space_platform(lua.table_from({"planet": "nauvis", "starter_pack": "space-platform-starter-pack"})).apply_starter_pack()
sl_one, sl_two = sl_force.platforms[1], sl_force.platforms[2]
SL_ABOARD = "Space platforms can't be deleted while passengers are on board."
sl_pod = spawn("cargo-pod", sl_x + 10, sl_y + 10, force="player")
sl_types = g.defines.cargo_destination


def sl_deleted(dest):
    """Whether the second platform can be deleted while the pod is bound for `dest`; brought back at once."""
    sl_pod.cargo_pod_destination = lua.table_from(dest)
    refused = SL_ABOARD in texts(sl_do({"t": "plat_del", "i": 2}))
    gone = sl_two.scheduled_for_deletion != 0
    check(refused != gone, "110: plat_del: deleted, or the reason why not")
    if gone:
        sl_do({"t": "plat_del", "i": 2, "c": 1})
    return gone


sl_there = {"type": sl_types.station, "station": sl_two.hub}
check(sl_deleted(sl_there), "110: plat_del: an empty pod on its way stops nothing")
F.entity_data(sl_me).cargo_pod = sl_pod
check(not sl_deleted(sl_there), "110: plat_del: not while the character flies to it")
check(not sl_deleted({"type": sl_types.surface, "surface": sl_two.surface}), "110: plat_del: nor to a spot on it")
check(sl_deleted({"type": sl_types.station, "station": sl_one.hub}), "110: plat_del: flying to another one doesn't matter")
F.entity_data(sl_me).cargo_pod = None
sl_boss = F.make_offline_player(2, "boss", 0, 0)
F.player_data[sl_boss].cargo_pod = sl_pod
check(not sl_deleted(sl_there), "110: plat_del: nor while another player flies to it")
F.player_data[sl_boss].cargo_pod = None
check(sl_deleted(sl_there), "110: plat_del: landed elsewhere, it can go")

# --- 4. a hovered combinator's signals: type and quality ---------------------------------------------------------------
sl_arith = spawn("arithmetic-combinator", sl_x + 14.5, sl_y + 0.5, force="player")
sl_arith.get_control_behavior().parameters = lua.table_from({
    "first_signal": {"name": "iron-plate", "quality": "rare"}, "second_signal": {"type": "virtual", "name": "signal-A"}, "operation": "*",
    "output_signal": {"type": "fluid", "name": "water"}}, recursive=True)
sl_msg = of_type(sl_do({"t": "hinfo", "q": 1, **target_of(sl_arith)}), "hinfo")[-1]
check(sl_msg["cb"] == {"k": "a", "op": "*", "s1": "iron-plate", "s2": "signal-A", "out": "water",
                       "sg": {"s1": ["item", "rare"], "s2": ["virtual"], "out": ["fluid"]}}, f"110: hinfo: an arithmetic combinator: {sl_msg}")
sl_const = spawn("constant-combinator", sl_x + 16.5, sl_y + 0.5, force="player")
sl_const.get_control_behavior().get_section(1).filters = lua.table_from([
    {"value": {"type": "item", "name": "iron-plate", "quality": "rare"}, "min": 5}, {"value": {"type": "virtual", "name": "signal-A", "quality": "normal"}, "min": 2}],
    recursive=True)
sl_msg = of_type(sl_do({"t": "hinfo", "q": 2, **target_of(sl_const)}), "hinfo")[-1]
check(sl_msg["cb"].get("s") == [["iron-plate", 5, "rare"], ["signal-A", 2]] and sl_msg["cb"].get("sg") == {"s": [["item", "rare"], ["virtual"]]},
      f"110: hinfo: a constant combinator's rows are as before, their kinds beside them: {sl_msg}")

# The kinds the fake game has no entity for, from what the real one would give.
SL_FILL = lua.eval("""function(type, fields, behavior)
  local e, msg = load("return " .. fields)(), {}
  e.type = type
  local b = load("return " .. behavior)()
  e.get_control_behavior = function() return b end
  package.loaded["scripts.hover_details"].fill(msg, e, {}, {})
  return msg
end""")
SL_COND = "{ first_signal = { type = 'fluid', name = 'water' }, second_signal = { name = 'coal', quality = 'rare' }, comparator = '>' }"
SL_COND_OUT = {"s1": "water", "s2": "coal", "cmp": ">", "sg": {"s1": ["fluid"], "s2": ["item", "rare"]}}
for sl_type, sl_fields, sl_behavior, sl_want in (
        ("decider-combinator", "{}", "{ parameters = { conditions = { " + SL_COND + " }, outputs = { { signal = { type = 'recipe', name = 'x' } } } } }",
         {"cb": {"k": "d", "cn": 1, "c": SL_COND_OUT, "on": 1, "o": "x", "cp": 1, "act": 0, "sg": {"o": ["recipe"]}}}),
        ("selector-combinator", "{}", "{ parameters = { operation = 'count', count_signal = { name = 'coal', quality = 'rare' } } }",
         {"cb": {"k": "s", "op": "count", "out": "coal", "sg": {"out": ["item", "rare"]}}}),
        ("power-switch", "{ power_switch_state = true }", "{ circuit_enable_disable = true, circuit_condition = " + SL_COND + " }",
         {"sw": {"on": 1, "cc": SL_COND_OUT}}),
        ("display-panel", "{ display_panel_icon = { type = 'fluid', name = 'water' } }", "{}", {"dp": {"icon": "water", "sg": {"icon": ["fluid"]}}}),
        ("programmable-speaker", "{ alert_parameters = { icon_signal_id = { type = 'fluid', name = 'water' } } }",
         "{ circuit_condition = " + SL_COND + " }", {"spk": {"icon": "water", "cond": SL_COND_OUT, "sg": {"icon": ["fluid"]}}})):
    sl_msg = to_py(SL_FILL(sl_type, sl_fields, sl_behavior))
    check(sl_msg == sl_want and not protocol.problems({"t": "hinfo", "k": 1, "q": 1, "u": 1, **sl_msg}), f"110: hinfo: a {sl_type}: {sl_msg}")

# --- console commands over the relay: only what is listed as changing nothing -------------------------------------------
fresh_world()
F.multiplayer = True
send({**SL_HELLO, "rl": 1})
tick(4)
take()
lua.execute("""SL_RAN = {} for _, n in ipairs({"f3d-player", "brand-new"}) do
  package.loaded["scripts.console"].extra[n] = function() SL_RAN[#SL_RAN + 1] = n end end""")


def sl_cmd(text, who=0):
    """The answer to a console command, and whether it was refused as one of the relay's."""
    said = of_type(sl_do({"t": "cmd", "id": 5, "text": text}, who), "cmdr")
    check(len(said) == 1, f"110: {text} is answered once: {said}")
    return said[0], "Over the network" in " ".join(said[0].get("l") or [])


SL_SHUT = ("/cheat all", "/cheat", "/server-save", "/f3d-debug speed 2", "/f3d-debug freeze 1", "/f3d-debug teleport 5 5", "/f3d-player owner", "/brand-new",
           "/f3d-perf relay_commands on", "/kick x", "/nothing-of-that-name", "/")
SL_OPEN = ("/version", "/seed", "/time", "/evolution", "/players", "/admins", "/f3d-debug state", "/f3d-debug")
sl_speed = g.game.speed
for sl_text in SL_SHUT:
    sl_said, sl_no = sl_cmd(sl_text)
    check(sl_no and sl_said.get("na") == 1, f"110: {sl_text} over the relay is refused: {sl_said}")
check(g.game.speed == sl_speed and len(lua.globals().SL_RAN) == 0 and not g.storage.f3d_perf, "110: and none of them ran")
for sl_text in SL_OPEN:
    check(not sl_cmd(sl_text)[1], f"110: {sl_text} changes nothing: answered")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "relay_commands on"}))
check(not sl_cmd("/f3d-debug speed 2")[1] and g.game.speed == 2, "110: the server's owner can open them")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "relay_commands default"}))
check(sl_cmd("/f3d-debug speed 3")[1] and g.game.speed == 2, "110: and shut them again")
g.storage.f3d.client.rl = None
check(not sl_cmd("/f3d-debug speed 1")[1] and g.game.speed == 1, "110: a Zenith beside the server as before")
sl_cmd("/f3d-perf relay_commands on")
check(not g.package.loaded["scripts.perf"].on("relay_commands"), "110: but it can't open them to others")
g.storage.f3d.client.rl = True
F.multiplayer = False
check(not sl_cmd("/f3d-debug speed 2")[1], "110: in single player nothing is refused")
g.game.speed = 1
F.multiplayer = True
