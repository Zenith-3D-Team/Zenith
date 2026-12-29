# Bridge test slice 93_save_back_seats.py
# `/f3d-save` (save_back.lua, docs/SAVES-IN-PLACE.md): what goes into the player's save whatever the character is doing:
# its switches, no hidden driver of a remote drive, and a character without a player that sits in a vehicle or a hub.

fresh_world()


def sb_same(a, b):
    return a is not None and b is not None and a.valid and b.valid and a.unit_number == b.unit_number


def sb_save(name="world"):
    before = len(F.printed)
    F.commands["f3d-save"](lua.table_from({"name": "f3d-save", "parameter": name}))
    said = [str(l) for l in list(F.printed.values())[before:]]
    return json.loads("\n".join(l[5:] for l in said if l.startswith("RCON ")))


# 1. The personal roboport switched off (Alt+F) stays off for the stand-in after the save.
send({"t": "hello", "v": 1, "sid": "sb93", "w": 1})
tick(4)
F.make_offline_player(1, "owner", 20.5, 5.5)
F.commands["f3d-player"](lua.table_from({"name": "f3d-player", "parameter": "owner"}))
tick(2)
take()
sb_me = g.storage.f3d.puppet
send({"t": "eq_toggle", "what": "roboport", "on": 0})
tick(1)
check(g.storage.f3d.held_for == 1 and sb_me.allow_dispatching_robots is False, "save: the personal roboport is switched off")
sb_a = sb_save()
tick(8)
take()
sb_new = g.storage.f3d.puppet
check(sb_a["ok"] == 1 and sb_new and not sb_me.valid and sb_new.allow_dispatching_robots is False,
      f"save: and still is once the bridge stands in again: {sb_a}")
sb_new.allow_dispatching_robots = True
sb_save()
tick(8)
take()
check(g.storage.f3d.puppet.allow_dispatching_robots is True, "save: one that is on stays on")

# 2. A remote drive's hidden driver is in no save, whichever client drives; the client is told that it ended.
SB_PORT = CLIENT_PORT + 7
fresh_world()
send({"t": "hello", "v": 1, "sid": "sb93b", "w": 1})
tick(4)
send({"t": "hello", "v": 1, "sid": "sb93c", "w": 1}, port=SB_PORT)
tick(4)
take_by_port()
sb_me = g.storage.f3d.puppet
sb_x, sb_y = math.floor(sb_me.position.x / 2) * 2 + 1, math.floor(sb_me.position.y / 2) * 2 + 1
for dx in range(-6, 40, 2):
    spawn("straight-rail", sb_x + 40 + dx, sb_y + 3, force="player", direction=4)
sb_locos = [spawn("locomotive", sb_x + 38 + 24 * i, sb_y + 3, force="player", orientation=0.25) for i in range(2)]
sb_ports = (CLIENT_PORT, SB_PORT)


def sb_send(**keys):
    for loco, port in zip(sb_locos, sb_ports):
        send({"t": "drive", "rd": 1, "rv": 1, "u": loco.unit_number, "x": fixed(loco.position.x), "y": fixed(loco.position.y), **keys}, port=port)


def sb_drive():
    sb_send(a=0, s=0)  # as factorio_ui.gd's start, then a key held (player_input.gd)
    sb_send(a=1, s=0, h=1)
    tick(2)
    take_by_port()
    return [loco.get_driver() for loco in sb_locos]


sb_drivers = sb_drive()
check(all(d is not None and d.valid and not d.destructible for d in sb_drivers), "save: two clients drive a train remotely")
sb_saves = len(F.saves)
check(sb_save("a/b")["ok"] == 0 and all(sb_same(l.get_driver(), d) for l, d in zip(sb_locos, sb_drivers)),
      "save: one that is refused leaves the remote drive")
sb_a = sb_save()
sb_extra = g.storage.f3d_extra[SB_PORT]
# (Before the tick ends: Factorio writes the file then.)
check(sb_a["ok"] == 1 and len(F.saves) == sb_saves + 1 and all(l.get_driver() is None for l in sb_locos) and not any(d.valid for d in sb_drivers)
      and g.storage.f3d.remote_drive is None and sb_extra.remote_drive is None,
      f"save: no hidden driver is in the file: {sb_a}, {[l.get_driver() for l in sb_locos]}")


def sb_nobody():
    return all(l.get_driver() is None for l in sb_locos) and g.storage.f3d.remote_drive is None and sb_extra.remote_drive is None


# What was still on its way (a key held, one let go, a start) seats nobody, in the file or after it.
sb_send(a=1, s=0, h=1)
sb_send(a=0, s=0)
check(sb_nobody(), "save: a drive message that comes before the file is written seats no driver")
sb_got = {p: [] for p in sb_ports}
sb_at = 0
for at in (1, 3, 10, 60):
    tick(at - sb_at)
    sb_at = at
    sb_send(a=1, s=0)
    sb_send(a=0, s=0, h=1)
    check(sb_nobody(), f"save: nor does one {at} ticks later")
    for p, msgs in take_by_port().items():
        sb_got.setdefault(p, []).extend(msgs)
check(all({m["u"] for m in sb_got[p] if m["t"] == "rd"} == {0} for p in sb_ports), "save: both clients are told that the remote drive ended")
check(all(d is not None for d in sb_drive()), "save: and can start it again")
sb_save()
tick(130)
sb_send(a=1, s=0)
tick(2)
check(all(l.get_driver() is not None for l in sb_locos), "save: after two seconds any drive message counts again")
for p in sb_ports:
    send({"t": "drive", "rd": 0}, port=p)
tick(2)
take_by_port()

# 3. A world with no player in it: the lines Zenith adds to the save (client/data/first_player.lua) give the character to the
# first player Factorio makes, whatever it was doing. In Factorio alone: the bridge isn't there, only what the file holds.
SB_LINES = (MOD.parents[1] / "client" / "data" / "first_player.lua").read_text(encoding="utf-8")


def sb_first_player(own, index=9, again=False):
    """Factorio makes a player, and the lines run: (the player, the character they got from the game), with `again` what runs
    the lines for another one."""
    text = SB_LINES
    for key, value in (("$UNIT", own["u"]), ("$X", own["x"]), ("$Y", own["y"]), ("$SURFACE", json.dumps(own["s"]))):
        text = text.replace(key, str(value))
    handlers = sb_load(text)
    player, fresh = F.create_player(index, "first", 3.5, 3.5)
    F.seated_off_surface = True
    handlers[g.defines.events.on_player_created](lua.table_from({"player_index": index}))
    F.seated_off_surface = False
    if again:
        return player, fresh, handlers[g.defines.events.on_player_created]
    return player, fresh


def sb_load(text):
    return lua.eval("""function(text)
        local events
        local env = { storage = {}, script = { active_mods = {} } }
        env.require = function(name)
          assert(name == "event_handler")
          return { add_lib = function(lib) events = lib.events end }
        end
        assert(load(text, "first_player", "t", setmetatable(env, { __index = _G })))()
        return events
      end""")(text)


def sb_in_hub():
    me = sb_own_world()
    plat = g.game.forces.player.create_space_platform(lua.table_from({"name": "pf", "planet": "nauvis", "starter_pack": "space-platform-starter-pack"}))
    plat.apply_starter_pack()
    me.teleport(plat.hub.position, plat.surface)
    F.entity_data(me).hub = plat.hub
    tick(4)
    take()
    return me, plat


def sb_pods(plat):
    return len(list(plat.surface.find_entities_filtered(lua.table_from({"type": "cargo-pod"})).values()))


def sb_own_world():
    fresh_world()
    send({"t": "hello", "v": 1, "sid": "sb93d", "w": 1})
    tick(4)
    take()
    me = g.storage.f3d.puppet
    me.insert(lua.table_from({"name": "iron-gear-wheel", "count": 21}))
    return me


def sb_got(player, fresh, me):
    return sb_same(player.character, me) and me.get_item_count("iron-gear-wheel") == 21 and not fresh.valid


# On foot, as before.
sb_me = sb_own_world()
sb_a = sb_save()
check(sb_a["ok"] == 1 and sb_a["who"] == "own" and sb_got(*sb_first_player(sb_a["own"]), sb_me), f"first player: gets the character that stands there: {sb_a}")

# In a vehicle: any kind, driving or beside the driver, and one that went on after the save.
for kind, seat in (("car", "driver"), ("car", "passenger"), ("spidertron", "driver"), ("locomotive", "driver")):
    sb_me = sb_own_world()
    x, y = math.floor(sb_me.position.x / 2) * 2 + 41, math.floor(sb_me.position.y / 2) * 2 + 1
    if kind == "locomotive":
        for dx in range(-6, 8, 2):
            spawn("straight-rail", x + dx, y, force="player", direction=4)
    sb_v = spawn(kind, x, y, force="player")
    sb_v["set_" + seat](sb_me)
    sb_a = sb_save()
    check(sb_a["ok"] == 1 and sb_same(sb_v["get_" + seat](), sb_me), f"save: the character stays in its {kind}'s seat ({seat})")
    sb_a["own"]["x"] -= 9
    player, fresh = sb_first_player(sb_a["own"])
    check(sb_got(player, fresh, sb_me) and sb_same(sb_me.vehicle, sb_v), f"first player: gets the character that sits in a {kind} ({seat}), in its seat")

# In a platform's hub: beside it in the file, and in it again for Zenith once the file is written. The client sees neither.
sb_me = sb_own_world()
sb_plat = g.game.forces.player.create_space_platform(lua.table_from({"name": "pf", "planet": "nauvis", "starter_pack": "space-platform-starter-pack"}))
sb_plat.apply_starter_pack()
sb_me.teleport(sb_plat.hub.position, sb_plat.surface)
F.entity_data(sb_me).hub = sb_plat.hub
tick(4)
take()
sb_a = sb_save()
check(sb_a["ok"] == 1 and sb_a["who"] == "own" and sb_me.hub is None and sb_me.surface.name == sb_plat.surface.name and sb_a["own"]["s"] == sb_plat.surface.name,
      f"save: a character without a player stands beside its hub in the file: {sb_a}")
sb_msgs = []
for _ in range(10):
    tick(1)
    sb_msgs += of_type(take(), "me")
check(sb_same(sb_me.hub, sb_plat.hub) and sb_same(g.storage.f3d.puppet, sb_me)
      and not list(sb_plat.surface.find_entities_filtered(lua.table_from({"type": "cargo-pod"})).values()),
      "save: and is in it again after that, no pod left")
check(all("hub" in m for m in sb_msgs), f"save: Zenith is never told that it left the hub: {sb_msgs}")
sb_a = sb_save()
sb_player, sb_fresh = sb_first_player(sb_a["own"])
check(sb_got(sb_player, sb_fresh, sb_me) and sb_same(sb_me.hub, sb_plat.hub) and sb_player.physical_surface.name == sb_plat.surface.name,
      "first player: gets the character on a platform, and is in its hub")
# Such a file loaded in Zenith again: the character goes back into the hub.
sb_me = sb_own_world()
sb_plat = g.game.forces.player.create_space_platform(lua.table_from({"name": "pf", "planet": "nauvis", "starter_pack": "space-platform-starter-pack"}))
sb_plat.apply_starter_pack()
sb_me.teleport(sb_plat.hub.position, sb_plat.surface)
F.entity_data(sb_me).hub = sb_plat.hub
sb_save()
F.on_load()
tick(8)
take()
check(sb_same(sb_me.hub, sb_plat.hub) and sb_same(g.storage.f3d.puppet, sb_me), "save: loaded in Zenith, the character is in the hub")

# A hub with every hatch taken makes no pod: tried again until it does, the player told when it never does.
def sb_full(plat):
    """No hatch free from now on; returns what makes the hub's pods, to put it back."""
    make = F.entity_data(plat.hub).create_cargo_pod
    F.entity_data(plat.hub).create_cargo_pod = lua.eval("function() return nil end")
    return make


sb_me, sb_plat = sb_in_hub()
sb_make = sb_full(sb_plat)
sb_save()
tick(50)
check(sb_me.hub is None and sb_me.surface.name == sb_plat.surface.name, "save: no hatch is free, the character waits beside the hub")
check(sb_save()["ok"] == 1, "save: another one while it waits")
tick(50)
take()
F.entity_data(sb_plat.hub).create_cargo_pod = sb_make
tick(31)
check(sb_same(sb_me.hub, sb_plat.hub) and g.storage.f3d_into_hub is None and sb_pods(sb_plat) == 0 and not of_type(take(), "msg"),
      "save: and gets in once one is")
sb_full(sb_plat)
sb_save()
for _ in range(7):
    send({"t": "hello", "v": 1, "sid": "sb93d", "w": 1})  # (the client is there still)
    tick(100)
check(sb_me.hub is None and g.storage.f3d_into_hub is None and len([m for m in of_type(take(), "msg") if "beside" in m["text"]]) == 1,
      "save: after ten seconds it stays there, and the player is told once")
# One that went elsewhere meanwhile isn't fetched back.
sb_me, sb_plat = sb_in_hub()
sb_make = sb_full(sb_plat)
sb_save()
tick(10)
sb_me.teleport(lua.table_from({"x": 5.5, "y": 5.5}), g.game.surfaces[1])
F.entity_data(sb_plat.hub).create_cargo_pod = sb_make
tick(40)
check(sb_me.hub is None and sb_me.surface.index == 1 and g.storage.f3d_into_hub is None, "save: a character that left the platform meanwhile stays where it is")

# It can't be taken out (LuaControl.teleport says false, no error): nothing is saved, and it is in the hub still or again.
for sb_fails in (1, 2):
    sb_me, sb_plat = sb_in_hub()
    F.entity_data(sb_me).teleport = lua.eval("""function(old, fails)
        local n = 0
        return function(...)
          n = n + 1
          if n >= fails and n <= fails + 1 then return false end
          return old(...)
        end
      end""")(F.entity_data(sb_me).teleport, sb_fails)
    sb_saves = len(F.saves)
    sb_a = sb_save()
    check(sb_a["ok"] == 0 and "hub" in sb_a["why"] and len(F.saves) == sb_saves, f"save: refused when the character can't leave its hub ({sb_fails}): {sb_a}")
    tick(2)
    check(sb_same(sb_me.hub, sb_plat.hub) and sb_same(g.storage.f3d.puppet, sb_me), f"save: and it sits in there as before ({sb_fails})")

# The first player's lines: a pod that takes nobody goes away again.
sb_me, sb_plat = sb_in_hub()
sb_a = sb_save()
F.entity_data(sb_plat.hub).create_cargo_pod = lua.eval("""function(make, datas)
    return function()
      local pod = make()
      datas(pod).set_passenger = function() error("no passenger (the harness)") end
      return pod
    end
  end""")(F.entity_data(sb_plat.hub).create_cargo_pod, F.entity_data)
sb_player, sb_fresh = sb_first_player(sb_a["own"])
check(sb_got(sb_player, sb_fresh, sb_me) and sb_me.hub is None and sb_pods(sb_plat) == 0, "first player: beside the hub when no pod takes them, and no pod is left")

# Factorio refuses to move the player or to give the character: they keep the new one, are told, and the world opens.
for sb_flag in ("refuse_player_teleport", "refuse_set_controller"):
    sb_me, sb_plat = sb_in_hub()
    sb_a = sb_save()
    sb_before = len(F.printed)
    F[sb_flag] = True
    sb_player, sb_fresh = sb_first_player(sb_a["own"])
    F[sb_flag] = None
    check(sb_fresh.valid and sb_same(sb_player.character, sb_fresh) and sb_me.valid and sb_me.get_item_count("iron-gear-wheel") == 21
          and sb_player.physical_surface.index == 1 and any("couldn't be given" in str(l) for l in list(F.printed.values())[sb_before:]),
          f"first player: keeps the new character when the other can't be given ({sb_flag})")

# In a pod: refused, as for a player's.
sb_me, sb_plat = sb_in_hub()
sb_me.teleport(lua.table_from({"x": 5.5, "y": 5.5}), g.game.surfaces[1])
sb_pod = sb_plat.hub.create_cargo_pod()
sb_pod.set_passenger(sb_me)
sb_saves = len(F.saves)
sb_a = sb_save()
check(sb_a["ok"] == 0 and "on its way" in sb_a["why"] and len(F.saves) == sb_saves, f"save: a character without a player is refused in a pod too: {sb_a}")

# Not there at all: the first player is told.
sb_own_world()
sb_before = len(F.printed)
sb_player, sb_fresh, sb_run = sb_first_player({"u": 987654, "x": 0, "y": 0, "s": "nauvis"}, again=True)
check(sb_fresh.valid and sb_same(sb_player.character, sb_fresh) and any("wasn't found" in str(l) for l in list(F.printed.values())[sb_before:]),
      "first player: without the character they start as a new one, and are told")
sb_before = len(F.printed)
F.create_player(10, "second", 4.5, 4.5)
sb_run(lua.table_from({"player_index": 10}))
check(not any("Zenith" in str(l) for l in list(F.printed.values())[sb_before:]), "first player: whoever joins later isn't told of it")
