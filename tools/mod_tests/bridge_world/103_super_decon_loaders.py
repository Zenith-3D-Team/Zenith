# Bridge test slice 103: `decon` with `sf` (Ctrl+Shift, /f3d-perf decon_super), the artillery's rows of `chart.ov`
# and the loader's and the editor entities' windows (`set_loader`, `set_editor_entity`).

fresh_world()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(4)
take()
sd_me = g.storage.f3d.puppet
sd_x, sd_y = math.floor(sd_me.position.x) + 6, math.floor(sd_me.position.y) + 6
for sd_cx in range(sd_x // 32 - 1, sd_x // 32 + 3):
    for sd_cy in range(sd_y // 32 - 1, sd_y // 32 + 3):
        F.charted[f"{sd_cx},{sd_cy}"] = True
sd_chest = spawn("wooden-chest", sd_x + 0.5, sd_y + 0.5, force="player")
F.surface.set_tile(sd_x + 1, sd_y, "concrete")
sd_area = {"x1": fixed(sd_x), "y1": fixed(sd_y), "x2": fixed(sd_x + 3), "y2": fixed(sd_y + 1)}


def sd_drag(**how):
    """One drag over the chest and the concrete: (the chest marked, the tiles marked, what `hist` says)."""
    send({"t": "decon", "i": 0, **{**sd_area, **how}})
    tick(2)
    hist = of_type(take(), "hist")
    return (sd_chest.to_be_deconstructed(), sorted(k for k, v in F.tile_decon.items() if v), hist)


sd_plain = sd_drag()
check(sd_plain[0] and F.last_super_forced is False, f"decon without sf isn't super-forced: {sd_plain}")
check(not sd_drag(cancel=1)[0], "decon cancel takes the mark away")
sd_super = sd_drag(sf=1)
check(sd_super[0] and F.last_super_forced is True and len(sd_super[2]) == 1, f"decon sf 1 is super-forced, one undo step: {sd_super}")
send({"t": "undo", "h": sd_super[2][-1]["h"] if sd_super[2] else 0})
tick(2)
take()
check(not sd_chest.to_be_deconstructed(), "undo takes the chest's mark away")
# Over tiles alone they are marked, and remembered.
F.surface.set_tile(sd_x + 1, sd_y + 5, "concrete")
sd_bare = {"x1": fixed(sd_x), "y1": fixed(sd_y + 5), "x2": fixed(sd_x + 3), "y2": fixed(sd_y + 6)}
_, sd_tiles, sd_hist = sd_drag(sf=1, **sd_bare)
check(sd_tiles == [f"{sd_x + 1},{sd_y + 5}"] and len(sd_hist) == 1, f"decon sf 1 over bare concrete marks it: {sd_tiles} {sd_hist}")
send({"t": "undo", "h": sd_hist[-1]["h"] if sd_hist else 0})
tick(2)
take()
check(not [k for k, v in F.tile_decon.items() if v], "undo takes the tile's mark away")
sd_drag()
check(not sd_drag(sf=1, cancel=1)[0], "sf is ignored with cancel 1")
sd_drag()
g.storage.f3d_perf = lua.table_from({"decon_super": False})
check(not sd_drag(sf=1)[0], "/f3d-perf decon_super off: sf 1 cancels, as before")
g.storage.f3d_perf = None

# --- an artillery turret in a chart's `ov`: how far the remote can aim it, with the force's research as it is now ---
ar_cx, ar_cy = sd_x // 32 + 1, sd_y // 32 + 1
ar_x, ar_y = ar_cx * 32 + 16.5, ar_cy * 32 + 16.5
spawn("artillery-turret", ar_x, ar_y, force="player")
spawn("artillery-turret", ar_x + 5, ar_y, force="enemy")


def ar_rows():
    """The `a` rows of the chunk's chart, asked for afresh."""
    send({"t": "map", "cx1": ar_cx, "cy1": ar_cy, "cx2": ar_cx, "cy2": ar_cy, "res": 4})
    tick(3)
    return [r for m in of_type(take(), "chart") for r in m.get("ov", []) if r[0] == "a"]


for ar_fast in (True, False):  # both ways the overlay is written
    g.storage.f3d_perf = lua.table_from({"fg_cache_resume": ar_fast})
    sd_me.force.artillery_range_modifier = 0
    ar_first = ar_rows()
    check(ar_first == [["a", fixed(ar_x), fixed(ar_y), 560]],
          f"the force's artillery turret is in the chart with 224 x 2.5 tiles, the enemy's isn't (fg_cache_resume {ar_fast}): {ar_first}")
    sd_me.force.artillery_range_modifier = 0.3
    ar_more = ar_rows()
    check(ar_more == [["a", fixed(ar_x), fixed(ar_y), 728]], f"range research shows in the next chart, kept or not: {ar_more}")
sd_me.force.artillery_range_modifier = 0
g.storage.f3d_perf = None

# --- a loader's window, and the map editor's entities' (gui_mode "admins") --------------------------------------------
ld_x, ld_y = math.floor(sd_me.position.x), math.floor(sd_me.position.y)
F.commands["f3d-player"](lua.table_from({"name": "f3d-player", "parameter": "none"}))  # (the server's owner lets this client open them)


def ld_state(entity, cmd=None, who=0):
    """The open window after a command (None: opened now), and what was said; from player `who`'s machine."""
    p = entity.position
    msg = {"t": "open", "p": int(g.package.loaded["scripts.registry"].entity_id(entity.name)), "x": fixed(p.x), "y": fixed(p.y)}
    msg = {**(msg if cmd is None else cmd), "u": entity.unit_number}
    F.packet(json.dumps(msg), CLIENT_PORT, who)
    tick(2)
    msgs = take()
    gui = guis(msgs, entity)
    return (gui[-1] if gui else None), texts(msgs)


ld_loader = spawn("loader", ld_x + 2.5, ld_y + 1, force="player")
gui, said = ld_state(ld_loader)
check(gui and gui["kind"] == "loader" and gui["ldr"] == {"n": 5, "f": [""] * 5, "m": "none"}, f"an unwired loader opens with its filter slots: {gui} {said}")
gui, _ = ld_state(ld_loader, {"t": "set_loader", "i": 2, "f": "iron-plate", "m": "whitelist"})
check(gui and gui["ldr"] == {"n": 5, "f": ["", "iron-plate", "", "", ""], "m": "whitelist"} and ld_loader.get_filter(2).name == "iron-plate"
      and ld_loader.loader_filter_mode == "whitelist", f"set_loader sets one slot and the mode: {gui}")
gui, _ = ld_state(ld_loader, {"t": "set_loader", "i": 1, "f": "coal"})
gui, _ = ld_state(ld_loader, {"t": "set_loader", "i": 9, "f": "coal"})
gui, _ = ld_state(ld_loader, {"t": "set_loader", "i": 3, "f": "no such item"})
check(gui and gui["ldr"]["f"] == ["coal", "iron-plate", "", "", ""], f"set_loader leaves the other slots, and one that isn't there or no item, alone: {gui}")
gui, _ = ld_state(ld_loader, {"t": "set_loader", "i": 1, "f": ""})
check(gui and gui["ldr"]["f"] == ["", "iron-plate", "", "", ""], f"an empty f clears its slot: {gui}")

ld_chest = spawn("infinity-chest", ld_x - 1.5, ld_y + 1.5, force="player")
gui, said = ld_state(ld_chest)
check(gui and gui["kind"] == "container" and gui["inf"] in ({"f": [], "rm": 0}, {"f": {}, "rm": 0}), f"an infinity chest opens with its filters: {gui} {said}")
ld_state(ld_chest, {"t": "set_editor_entity", "inf": [3, "iron-plate", 100, "exactly"]})
gui, _ = ld_state(ld_chest, {"t": "set_editor_entity", "inf": [1, "coal", 5, "at-most"], "rm": 1})
check(gui and gui["inf"] == {"f": [[1, "coal", 5, "at-most", "normal"], [3, "iron-plate", 100, "exactly", "normal"]], "rm": 1}
      and ld_chest.remove_unfiltered_items, f"its filters one at a time, and `rm`: {gui}")
gui, _ = ld_state(ld_chest, {"t": "set_editor_entity", "inf": [1, "", 0, "at-least"]})
check(gui and [r[0] for r in gui["inf"]["f"]] == [3], f"an empty item clears its filter: {gui}")

ld_pipe = spawn("infinity-pipe", ld_x - 2.5, ld_y - 1.5, force="player")
gui, said = ld_state(ld_pipe)
check(gui is not None and not gui.get("ipf", 1), f"an infinity pipe without a filter: {gui} {said}")
gui, _ = ld_state(ld_pipe, {"t": "set_editor_entity", "ipf": ["water", 50, "add"]})
check(gui and gui["ipf"] == ["water", 50, "add", 15], f"its fluid, percent and mode, at the fluid's temperature: {gui}")
gui, _ = ld_state(ld_pipe, {"t": "set_editor_entity", "ipf": ["water", 12.5, "exactly", 90]})
check(gui and gui["ipf"] == ["water", 12.5, "exactly", 90], f"and with a temperature: {gui}")

ld_linked = spawn("linked-chest", ld_x + 0.5, ld_y - 2.5, force="player")
gui, said = ld_state(ld_linked)
check(gui and gui.get("link") == 0, f"a linked chest opens with its link: {gui} {said}")
gui, _ = ld_state(ld_linked, {"t": "set_editor_entity", "link": 4000000000})
check(gui and gui["link"] == 4000000000 and ld_linked.link_id == 4000000000, f"its link is set: {gui}")

ld_power = spawn("electric-energy-interface", ld_x + 3, ld_y - 2, force="player")
gui, said = ld_state(ld_power)
check(gui and gui["eei"]["buf"] == 1e10 and gui["eei"]["use"] == 0, f"an electric energy interface opens with its numbers: {gui} {said}")
gui, _ = ld_state(ld_power, {"t": "set_editor_entity", "prod": 1000, "use": 20.5, "buf": 5e6})
check(gui and gui["eei"] == {"prod": 1000, "use": 20.5, "buf": 5e6}, f"they are set, in joules a tick: {gui}")
gui, _ = ld_state(ld_power, {"t": "set_editor_entity", "use": -5})
check(gui and gui["eei"]["use"] == 20.5, f"a negative one isn't: {gui}")
# A mod's that Factorio opens for nobody (gui_mode "none", the default): its status, no settings, and none taken.
ld_hidden = spawn("mod-energy-interface", ld_x + 3, ld_y + 4, force="player")
gui, said = ld_state(ld_hidden)
check(gui is not None and "eei" not in gui, f"an energy interface with gui_mode none shows no settings: {gui} {said}")
ld_before = ld_hidden.power_usage
gui, said = ld_state(ld_hidden, {"t": "set_editor_entity", "use": 5})
check(ld_hidden.power_usage == ld_before and said == ["Nothing to open there"], f"and takes none: {said}")

# Who may open and set them, by the player whose machine it is (slice 110: by the player who is played): an admin; anyone a loader and the energy interface.
ld_guest = F.make_offline_player(9, "guest", 0, 0)
ld_guest.admin = False
ld_only = "Only admins can open that"
check(all(ld_state(e, who=9) == (None, [ld_only]) for e in (ld_chest, ld_pipe, ld_linked)), "who isn't an admin can't open the infinity and linked chests or the infinity pipe")
check(ld_state(ld_loader, who=9)[0] is not None and ld_state(ld_power, who=9)[0] is not None, "but a loader and an electric energy interface")
ld_state(ld_linked)
gui, said = ld_state(ld_linked, {"t": "set_editor_entity", "link": 7}, who=9)
check(said == [ld_only] and ld_linked.link_id == 4000000000, f"nor set one that is open: {said}")
ld_guest.admin = True
gui, said = ld_state(ld_linked, {"t": "set_editor_entity", "link": 7}, who=9)
check(ld_linked.link_id == 7 and gui and gui["link"] == 7, f"an admin can: {gui} {said}")
ld_guest.admin = False
F.multiplayer = False
check(ld_state(ld_chest, who=9)[0] is not None, "in single player everyone can")
F.multiplayer = True

# --- the artillery remote at another surface (`throw` `si`, /f3d-perf remote_artillery, off by default) ---------------
ra_there = g.game.planets["vulcanus"].create_surface()


def ra_flares(surface):
    return [e for e in surface.entities.values() if e.valid and e.name == "artillery-flare"]


def ra_throw(item="artillery-targeting-remote", x=20, **more):
    """What is said to a throw; the flares are in the worlds."""
    send({"t": "throw", "item": item, "x": fixed(x), "y": fixed(20), **more})
    tick(2)
    return texts(take())


def ra_welcome():
    """A new session's: the same one gets another welcome only 120 ticks after its last."""
    send({"t": "hello", "v": 1, "sid": f"ra{int(g.game.tick)}", "w": 0})
    tick(6)
    return of_type(take(), "welcome")


F.charted["0,0"] = True
ra_said = ra_throw(si=ra_there.index)
check(ra_said == ["That works only on the surface you are on"] and not ra_flares(ra_there) and not ra_flares(F.surface),
      f"off (the default): si fires nowhere, not on the character's surface either: {ra_said}")
ra_w = ra_welcome()
check(ra_w and "ra" not in ra_w[-1], f"and welcome doesn't offer it: {ra_w}")
g.storage.f3d_perf = lua.table_from({"remote_artillery": True})
ra_w = ra_welcome()
check(ra_w and ra_w[-1].get("ra") == 1, f"on: welcome says so: {ra_w}")
ra_said = ra_throw(si=ra_there.index)
check(len(ra_flares(ra_there)) == 1 and not ra_flares(F.surface) and ra_flares(ra_there)[0].force.name == sd_me.force.name,
      f"the remote's flare is on the surface named: {ra_said}")
ra_said = ra_throw(item="grenade", si=ra_there.index)
check(ra_said == ["That works only on the surface you are on"], f"nothing else may: {ra_said}")
ra_said = ra_throw(x=32 * 500, si=ra_there.index)
check(ra_said == ["Nothing is charted there"] and len(ra_flares(ra_there)) == 1, f"nor on ground the force hasn't charted: {ra_said}")
ra_said = ra_throw(si=9999)
check(ra_said == ["Nothing is charted there"], f"nor on a surface there isn't: {ra_said}")
send({"t": "view", "si": ra_there.index, "x": 0, "y": 0})
tick(2)
take()
ra_throw(si=ra_there.index)
check(len(ra_flares(ra_there)) == 2, "from the remote view too")
ra_said = ra_throw()
check(len(ra_flares(ra_there)) == 2 and not ra_flares(F.surface) and ra_said and "Not from another surface" in ra_said[0],
      f"without si it stays refused there: {ra_said}")
send({"t": "view", "si": 0})
F.default_group.set_allows_action(g.defines.input_action.remote_view_surface, False)
ra_said = ra_throw(si=ra_there.index)
check(len(ra_flares(ra_there)) == 2 and ra_said, f"nor for a permission group that may not look at other surfaces: {ra_said}")
F.default_group.set_allows_action(g.defines.input_action.remote_view_surface, True)
g.storage.f3d_perf = None
