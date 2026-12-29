# Bridge test slice 84_save_back.py
# `/f3d-save` (save_back.lua, docs/SAVES-IN-PLACE.md): the character is given back to the save's player before the
# game is saved, and played again after it; `/f3d-pause` and `/f3d-setting`, Zenith's own without Lua commands.

fresh_world()


def same(a, b):
    return a is not None and b is not None and a.unit_number == b.unit_number


def rcon_cmd(name, parameter=""):
    before = len(F.printed)
    F.commands[name](lua.table_from({"name": name, "parameter": parameter}))
    said = [str(l) for l in list(F.printed.values())[before:]]
    return "\n".join(l[5:] for l in said if l.startswith("RCON "))


def console(text):
    send({"t": "cmd", "id": 1, "text": text})


def save(name="world"):
    return json.loads(rcon_cmd("f3d-save", name))


# 1. A world with no player in it: the bridge's own character stays, and the answer says which it is.
send({"t": "hello", "v": 1, "sid": "sb1", "w": 1})
tick(4)
take()
own = g.storage.f3d.puppet
a = save()
check(a["ok"] == 1 and a["who"] == "own" and a["own"]["u"] == own.unit_number and a["own"]["s"] == "nauvis"
      and same(g.storage.f3d.puppet, own) and len(F.saves) == 1 and F.saves[1].name == "world",
      f"save: no player in the world: saved, the character stays and is named: {a}")
tick(6)

# 2. A save's away player.
owner = F.make_offline_player(1, "owner", 20.5, 5.5)
owner.get_main_inventory().insert(lua.table_from({"name": "iron-gear-wheel", "count": 20}))
rcon_cmd("f3d-player", "owner")
tick(2)
take()
stand_in = g.storage.f3d.puppet
check(g.storage.f3d.held_for == 1, "save: the bridge stands in for the save's player")
stand_in.health = 99
stand_in.selected_gun_index = 2
unit = stand_in.unit_number
g.game.speed = 1
console("/f3d-debug speed 2")
console("/f3d-debug freeze on")
check(g.game.speed == 2 and g.game.surfaces[1].freeze_daytime, "save: the debug menu's speed and freeze are on")
a = save("back to factorio")
check(a["ok"] == 1 and a["who"] == "player" and F.logged_off.player == 1 and F.logged_off.unit_number == unit
      and F.logged_off.health == 99 and not stand_in.valid
      and owner.get_main_inventory().get_item_count("iron-gear-wheel") == 20,
      f"save: the character and what it carries is the player's own again: {a}")
check(F.saves[2].name == "back to factorio" and F.saves[2].speed == 1 and not F.saves[2].frozen,
      "save: the file has the world's own speed and day, not the debug menu's")
again = save("too soon")
check(again["ok"] == 0 and len(F.saves) == 2 and again["first"]["ok"] == 1 and again["first"]["who"] == "player",
      f"save: a second one while the first is being written is refused, with the first one's answer: {again}")
tick(2)
check(g.storage.f3d.puppet is None, "save: nobody is played while the file is written")
msgs = take()
tick(8)
msgs += take()
new = g.storage.f3d.puppet
check(new and new.valid and new.unit_number != unit and g.storage.f3d.held_for == 1 and new.health == 99
      and new.get_main_inventory().get_item_count("iron-gear-wheel") == 20,
      "save: then the bridge stands in again, with the things and the health")
check(new.selected_gun_index == 2, f"save: and the same weapon: {new.selected_gun_index}")
check(not of_type(msgs, "welcome"), "save: the client isn't greeted anew for it")
check(any(m.get("u") == new.unit_number for m in of_type(msgs, "me")), "save: `me` tells it the new character")
check(g.game.speed == 2 and g.game.surfaces[1].freeze_daytime and g.storage.f3d_saving is None,
      "save: the debug menu's speed and freeze are back")
g.game.speed = 1.5  # (a command's, not the menu's)
save("a speed of the world's own")
check(F.saves[len(F.saves)].speed == 1.5 and not F.saves[len(F.saves)].frozen, "save: a speed set since by something else is the world's own")
tick(8)
take()
new = g.storage.f3d.puppet
g.game.speed = 1
console("/f3d-debug freeze off")

# 2b. A planner's drag over a big area, taken on as the game is saved: with nobody played nothing is in sight, so it waits
# (area_jobs.lua) instead of leaving out what the character sees.
send({"t": "hello", "v": 1, "sid": "sb1", "w": 0})
g.package.loaded["scripts.map"].watch_radars(g.game.surfaces[1])
tick(30)
sb_tree = spawn("tree-01", new.position.x + 6, new.position.y + 4)
send({"t": "decon", "i": 0, "cancel": 0, "x1": fixed(new.position.x - 50), "y1": fixed(new.position.y - 50),
      "x2": fixed(new.position.x + 50), "y2": fixed(new.position.y + 50)})
sb_jobs = lua.eval("function() return storage.f3d.area_jobs and #storage.f3d.area_jobs or 0 end")
check(sb_jobs() == 1, "save: a drag over a big area is still to be done")
save("while marking")
tick(3)
check(g.storage.f3d.puppet is None and sb_jobs() == 1 and not sb_tree.to_be_deconstructed(), "save: the drag waits while nobody is played")
for _ in range(60):
    tick(1)
check(sb_jobs() == 0 and sb_tree.to_be_deconstructed(), "save: then it marks what the character sees")
sb_tree.destroy()
take()
new = g.storage.f3d.puppet

# 3. A vehicle: the player sits in it in the file, and the new stand-in after it.
car = spawn("car", new.position.x, new.position.y, force="player")
car.set_driver(new)
save("car")
check(same(F.logged_off.vehicle, car), "save: the character is given back in its car")
tick(8)
take()
check(same(car.get_driver(), g.storage.f3d.puppet), "save: and drives it again")
car.set_driver(None)

# 3b. In a space platform's hub: the player sits in it in the file, and the new stand-in is put back into it.
plat = g.game.forces.player.create_space_platform(lua.table_from({"name": "pf", "planet": "nauvis", "starter_pack": "space-platform-starter-pack"}))
plat.apply_starter_pack()
g.storage.f3d.puppet.teleport(plat.hub.position, plat.surface)
F.entity_data(g.storage.f3d.puppet).hub = plat.hub
a = save("hub")
check(a["ok"] == 1 and owner.physical_surface.name == plat.surface.name, f"save: in a platform's hub the player is moved to that surface: {a}")
tick(8)
take()
stand_in = g.storage.f3d.puppet
check(stand_in and stand_in.hub is not None and same(stand_in.hub, plat.hub)
      and not list(plat.surface.find_entities_filtered(lua.table_from({"type": "cargo-pod"})).values()),
      "save: and the new stand-in is in the hub again, no pod left")
# 3c. On the way in a pod: refused, nothing changes.
stand_in.teleport(lua.table_from({"x": 5.5, "y": 5.5}), g.game.surfaces[1])
F.entity_data(stand_in).hub = None
pod = plat.hub.create_cargo_pod()
pod.set_passenger(stand_in)
saves = len(F.saves)
a = save("flying")
check(a["ok"] == 0 and "on its way" in a["why"] and len(F.saves) == saves and same(g.storage.f3d.puppet, stand_in), f"save: refused in a cargo pod: {a}")
pod.set_passenger(None)
pod.destroy()

# 3d. Away from Nauvis: while nobody is played the bridge still reads the surface the client shows.
vulcanus = g.game.planets.vulcanus.create_surface()
stand_in.teleport(lua.table_from({"x": 5.5, "y": 5.5}), vulcanus)
send({"t": "hello", "v": 1, "sid": "sb1", "w": 1, "bs": 1})
tick(4)
take()
send({"t": "sub", "c": [[0, 0], [1, 0], [0, 1]]})
tick(12)
take()
surface = g.package.loaded["scripts.world"].surface
check(g.storage.f3d.surface_index == vulcanus.index and surface().index == vulcanus.index, "save: the client shows Vulcanus")
belts = g.storage.f3d.bs
belts_si = belts and belts.si
a = save("vulcanus")
shown, sent = [], []
for _ in range(8):
    shown.append(int(surface().index))
    tick(1)
    sent += take()
wrong = [m for m in sent if m.get("t") in ("chunk", "surface", "welcome")
         and int(m.get("si", m.get("rs", vulcanus.index))) != vulcanus.index]
check(a["ok"] == 1 and a["who"] == "player" and set(shown) == {int(vulcanus.index)} and not wrong,
      f"save: away from Nauvis the save's ticks read the character's surface, not Nauvis: {shown} {wrong[:2]}")
check(belts_si == vulcanus.index and lua.eval("rawequal")(g.storage.f3d.bs, belts) and g.storage.f3d.bs.si == vulcanus.index,
      f"save: and the belts loaded there are kept: {belts_si}")
stand_in = g.storage.f3d.puppet
check(stand_in and stand_in.surface.index == vulcanus.index, "save: the stand-in is back on Vulcanus")

# 3e. Dead there: the same until it respawns, 600 ticks.
send({"t": "hello", "v": 1, "sid": "sb1", "w": 1, "bs": 1})
tick(4)
send({"t": "sub", "c": [[0, 0], [1, 0], [0, 1]]})
tick(12)
take()
belts = g.storage.f3d.bs
dead_unit = stand_in.unit_number
F["raise"]("on_entity_died", lua.table_from({"entity": stand_in}))
stand_in.destroy()
shown, kept, sent = set(), belts is not None and belts.si == vulcanus.index, []
for _ in range(59):
    send({"t": "hello", "v": 1, "sid": "sb1", "w": 1, "bs": 1})
    for _ in range(10):
        shown.add(int(surface().index))
        kept = kept and lua.eval("rawequal")(g.storage.f3d.bs, belts)
        tick(1)
    sent += take()
wrong = [m for m in sent if m.get("t") in ("chunk", "surface", "welcome")
         and int(m.get("si", m.get("rs", vulcanus.index))) != vulcanus.index]
check(g.storage.f3d.puppet is None and of_type(sent, "dead") and shown == {int(vulcanus.index)} and not wrong,
      f"death: away from Nauvis the bridge reads the surface it died on until the respawn, not Nauvis: {shown} {wrong[:2]}")
check(kept and g.storage.f3d.bs.si == vulcanus.index, "death: and the belts loaded there are kept")
send({"t": "hello", "v": 1, "sid": "sb1", "w": 1, "bs": 1})
tick(20)
sent = of_type(take(), "welcome")
stand_in = g.storage.f3d.puppet
check(stand_in and stand_in.unit_number != dead_unit and stand_in.surface.index == vulcanus.index and g.storage.f3d.death is None
      and sent and sent[-1]["u"] == stand_in.unit_number and sent[-1]["si"] == vulcanus.index,
      f"death: then a new character there, with a welcome: {sent[-1:]}")
stand_in.teleport(lua.table_from({"x": 5.5, "y": 5.5}), g.game.surfaces[1])
tick(4)
take()

# 4. Factorio refuses the character: nothing is saved, nothing changes.
stand_in = g.storage.f3d.puppet
saves = len(F.saves)
F.refuse_set_controller = True
a = save("refused")
F.refuse_set_controller = False
check(a["ok"] == 0 and "refused" in a["why"] and len(F.saves) == saves and same(g.storage.f3d.puppet, stand_in)
      and stand_in.valid and g.storage.f3d_saving is None and g.storage.f3d.handed is None,
      f"save: the character refused: not saved, played on: {a}")

# 5. Names that aren't a file name; not on a server.
for bad in ("a/b", "..\\x", 'a"b'):
    check(save(bad)["ok"] == 0 and len(F.saves) == saves, f"save: refused for the name {bad!r}")
F.multiplayer = False
check(save("single")["ok"] == 0 and len(F.saves) == saves, "save: not in a game that isn't on a server")
F.multiplayer = True

# 6. A paused game runs for its save (Zenith pauses it again); pause without Lua.
check(rcon_cmd("f3d-pause", "on") == "paused" and g.game.tick_paused is True, "pause: on")
a = save("paused")
check(a["ok"] == 1 and a["paused"] == 1 and not g.game.tick_paused, f"save: a paused game runs again to be saved, and the answer says so: {a}")
tick(1)
check(rcon_cmd("f3d-pause", "on") == "paused" and not g.game.tick_paused, "pause: asked for during a save, it waits for it")
tick(10)
take()
check(g.game.tick_paused is True and g.storage.f3d.puppet and g.storage.f3d.puppet.valid, "pause: and comes once the character is played again")
g.game.tick_paused = False
tick(2)
check(json.loads(rcon_cmd("f3d-save"))["ok"] == 1 and F.saves[len(F.saves)].name is None, "save: without a name, over the save the server runs on")
tick(8)
take()
check(rcon_cmd("f3d-pause", "on") == "paused" and rcon_cmd("f3d-pause", "off") == "resumed" and not g.game.tick_paused, "pause: off")

# 6b. Zenith's Esc menu: only a game played alone, and only a pause of its own.
check(rcon_cmd("f3d-pause", "check") == "running 0", "pause: check: running, nobody else")
check(rcon_cmd("f3d-pause", "menu") == "paused" and g.game.tick_paused is True, "pause: menu: alone, paused")
check(rcon_cmd("f3d-pause", "check") == "paused 0" and rcon_cmd("f3d-pause", "menu") == "already", "pause: menu: paused already is said")
check(rcon_cmd("f3d-pause", "off") == "resumed" and not g.game.tick_paused, "pause: menu: let go")
save("menu")
check(rcon_cmd("f3d-pause", "menu") == "busy" and not g.game.tick_paused, "pause: menu: not while a save is written")
rcon_cmd("f3d-pause", "on")
check(rcon_cmd("f3d-pause", "check") == "paused 0" and g.storage.f3d_pause_after is not None, "pause: check: a pause that waits for a save counts, and stays")
rcon_cmd("f3d-pause", "off")
tick(8)
take()
g.storage.f3d_hold = lua.table_from({"speed": 1, "ends": g.game.tick + 30})
check(rcon_cmd("f3d-pause", "menu") == "busy" and not g.game.tick_paused, "pause: menu: not while a screenshot holds the game")
g.storage.f3d_hold = None

# 7. A restored save (loaded while the character was given back): stood in again, with its health.
save("loaded")
F.on_load()
tick(8)
take()
check(g.storage.f3d.puppet and g.storage.f3d.puppet.valid and g.storage.f3d.held_for == 1, "save: a save made that way is played on after loading")

# 8. Dead: saved without a character (its things lie in the corpse).
g.storage.f3d.puppet.destroy()
g.storage.f3d.puppet = None
a = save("dead")
check(a["ok"] == 1 and a["who"] in ("none", "player"), f"save: with no character there is still a save: {a}")
tick(8)
take()

# 9. The map settings.
have = json.loads(rcon_cmd("f3d-setting"))
check("f3d-chunks-per-tick" in have, f"setting: listed as JSON: {have}")
was = have["f3d-chunks-per-tick"]
check(rcon_cmd("f3d-setting", "f3d-chunks-per-tick 3") == "" and g.settings["global"]["f3d-chunks-per-tick"].value == 3,
      "setting: one is changed")
check("no setting" in rcon_cmd("f3d-setting", "f3d-nope 1") and "not a value" in rcon_cmd("f3d-setting", "f3d-chunks-per-tick hello"),
      "setting: one there isn't, and what isn't a value, are refused")
rcon_cmd("f3d-setting", f"f3d-chunks-per-tick {was}")

# 10. `/f3d-pause menu` and who else is there: another Zenith, another player; not the player's own Factorio.
fresh_world()
send({"t": "hello", "v": 1, "sid": "sb2", "w": 1})
tick(4)
send({"t": "hello", "v": 1, "sid": "sb2-b", "w": 0}, port=PORT_B)
tick(4)
check(rcon_cmd("f3d-pause", "menu") == "shared" and rcon_cmd("f3d-pause", "check") == "running 1" and not g.game.tick_paused,
      "pause: menu: not with a second Zenith")
send({"t": "bye"}, port=PORT_B)
tick(4)
check(rcon_cmd("f3d-pause", "check") == "running 0", "pause: check: it has left")
friend, _ = F.create_player(1, "friend", 25.5, 5.5)
tick(2)
check(rcon_cmd("f3d-pause", "menu") == "shared" and rcon_cmd("f3d-pause", "check") == "running 1" and not g.game.tick_paused,
      "pause: menu: not with another player there")
F.disconnect_player(friend)
tick(2)
g.storage.f3d.puppet.player = friend
F.player_data[friend].connected = True
check(rcon_cmd("f3d-pause", "menu") == "paused", "pause: menu: the player's own Factorio, joined as the character, is nobody else")
rcon_cmd("f3d-pause", "off")
F.take_sent()
fresh_world()
