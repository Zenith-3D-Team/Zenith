# Bridge test slice 80_team_sight.py
# `/f3d-perf team_sight` (map_teams.lua, docs/decisions/MAP-OTHER-FORCES.md), the map and the players list: what a
# client gets of another team is what Factorio would show its force. "red" is hostile, "blue" a friend. The
# character stands at 0, 0 and sees 5 x 5 chunks; chunk 3, 3 is out of its sight.
#   1. A hostile and a friendly team's buildings: live in sight, as last seen out of sight, never their ghosts.
#   2. Stamps: none where a chunk is out of sight or holds another team's things.
#   3. A friend that shares its chart; a radar; Factorio's own sight and charting.
#   4. Players in `pl` and `plp`.
#   5. The memory: chunks and forces that go, storage the same with and without module-local caches.
#   6. The switch off, and one team: the same messages.
#   7. Who is another team, kept from tick to tick: learnt again when it changes, and only then.

ENEMY_WALL, FRIEND_WALL = [255, 26, 26], [204, 217, 204]  # map.lua's default enemy colour; a wall's friendly one


def chart(c, res=2, have=None, want="chart"):
    """The client asks for one chunk's picture and gets it."""
    msg = {"t": "map", "cx1": c[0], "cy1": c[1], "cx2": c[0], "cy2": c[1], "res": res}
    if have is not None:
        msg["h"] = [[c[0], c[1], have]]
    send(msg)
    for _ in range(30):
        tick(1)
        for m in of_type(take(), want):
            if (m["cx"], m["cy"]) == c:
                return m
    return None


def pixel(m, c, x, y, res=2):
    """The colour the picture has at tile x, y."""
    n = 32 // res
    i = int((y - c[1] * 32) // res) * n + int((x - c[0] * 32) // res)
    return m["pal"][m["px"][i]]


fresh_world()
team_world()

# 1. Out of sight, built before anyone looked: nothing of it, and no word that there is something.
red_far = team_build("stone-wall", *team_at(TEAM_FAR, 8.5, 8.5), force="red")
blue_far = team_build("stone-wall", *team_at(TEAM_FAR, 12.5, 8.5), force="blue")
own_far = team_build("stone-wall", *team_at(TEAM_FAR, 16.5, 8.5), force="player")
m = chart(TEAM_FAR)
ground = pixel(m, TEAM_FAR, *team_at(TEAM_FAR, 24.5, 24.5))
check(pixel(m, TEAM_FAR, *team_at(TEAM_FAR, 8.5, 8.5)) == ground, "a hostile wall never seen is not on the map")
check(pixel(m, TEAM_FAR, *team_at(TEAM_FAR, 12.5, 8.5)) == ground, "nor is a friend's that shares no chart")
check(pixel(m, TEAM_FAR, *team_at(TEAM_FAR, 16.5, 8.5)) == FRIEND_WALL, "the force's own wall out of sight is live, as before")
check("st" not in m, f"a chunk out of sight carries no stamp: {m.get('st')}")

# In sight: live, in Factorio's colours for a friend and an enemy; ghosts of neither.
red_near = team_build("stone-wall", *team_at(TEAM_NEAR, 8.5, 8.5), force="red")
blue_near = team_build("stone-wall", *team_at(TEAM_NEAR, 12.5, 8.5), force="blue")
team_build("entity-ghost", *team_at(TEAM_NEAR, 20.5, 8.5), force="red", ghost_name="stone-wall", inner_name="stone-wall")
team_build("entity-ghost", *team_at(TEAM_NEAR, 24.5, 8.5), force="player", ghost_name="stone-wall", inner_name="stone-wall")
m = chart(TEAM_NEAR)
ground = pixel(m, TEAM_NEAR, *team_at(TEAM_NEAR, 28.5, 28.5))
check(pixel(m, TEAM_NEAR, *team_at(TEAM_NEAR, 8.5, 8.5)) == ENEMY_WALL, "a hostile wall in sight is on the map, in the enemy's colour")
check(pixel(m, TEAM_NEAR, *team_at(TEAM_NEAR, 12.5, 8.5)) == FRIEND_WALL, "a friend's in the friendly colour")
check(pixel(m, TEAM_NEAR, *team_at(TEAM_NEAR, 20.5, 8.5)) == ground, "another team's ghost is not drawn")
check(pixel(m, TEAM_NEAR, *team_at(TEAM_NEAR, 24.5, 8.5)) not in (ground, ENEMY_WALL), "the force's own ghost is")
check("st" not in m, "a chunk with another team's buildings carries no stamp")

# 2. A chunk in sight without them keeps its stamp and its `same`.
m = chart((0, 1))
check("st" in m, "a chunk in sight with the force's own things alone keeps its stamp")
again = chart((0, 1), have=m["st"])
check(again is not None and again.get("same") == m["st"], f"and is answered `same`: {again}")
# A stamp held from when the chunk was in sight is not answered `same` out of sight.
far_rv = int(g.package.loaded["scripts.world"].rev(1, f"{TEAM_FAR[0]},{TEAM_FAR[1]}"))
n_far = 3
m = chart(TEAM_FAR, have=far_rv * 1048576 + n_far)
check("same" not in m, "out of sight a client that guesses the stamp gets a picture, not `same`")

# Out of sight again: as last seen, whatever happens there since.
team_stand(-80.0, -80.0)
team_remove(red_near)
team_build("stone-wall", *team_at(TEAM_NEAR, 8.5, 20.5), force="red")
tick(3)
m = chart(TEAM_NEAR)
check(pixel(m, TEAM_NEAR, *team_at(TEAM_NEAR, 8.5, 8.5)) == ENEMY_WALL, "a wall gone out of sight stays as last seen")
check(pixel(m, TEAM_NEAR, *team_at(TEAM_NEAR, 12.5, 8.5)) == FRIEND_WALL, "so does the friend's")
check(pixel(m, TEAM_NEAR, *team_at(TEAM_NEAR, 8.5, 20.5)) == ground, "one built there since isn't shown")
for res in (4, 8, 16, 32):
    m = chart(TEAM_NEAR, res=res)
    check(ENEMY_WALL in m["pal"] or FRIEND_WALL in m["pal"], f"remembered at {res} tiles a pixel too")
# Back in sight: as it is now.
team_stand(0.5, 0.5)
tick(3)
m = chart(TEAM_NEAR)
check(pixel(m, TEAM_NEAR, *team_at(TEAM_NEAR, 8.5, 8.5)) == ground, "back in sight the gone wall is gone")
check(pixel(m, TEAM_NEAR, *team_at(TEAM_NEAR, 8.5, 20.5)) == ENEMY_WALL, "and the new one is there")
# A change in sight is remembered though no picture was made of it.
late = team_build("stone-wall", *team_at(TEAM_NEAR, 16.5, 20.5), force="red")
tick(3)
team_stand(-80.0, -80.0)
tick(3)
m = chart(TEAM_NEAR)
check(pixel(m, TEAM_NEAR, *team_at(TEAM_NEAR, 16.5, 20.5)) == ENEMY_WALL, "a wall built in sight is remembered with no picture made")
team_stand(0.5, 0.5)

# 3. A friend's sight: only with its chart shared and the client's force on its own list of friends.
blue = g.game.forces["blue"]
team_shown("blue", True)
check(pixel(chart(TEAM_FAR), TEAM_FAR, *team_at(TEAM_FAR, 8.5, 8.5)) != ENEMY_WALL, "a friend's sight isn't the force's without a shared chart")
blue.share_chart = True
tick(1)
check(pixel(chart(TEAM_FAR), TEAM_FAR, *team_at(TEAM_FAR, 8.5, 8.5)) != ENEMY_WALL, "nor when it doesn't list the force as a friend")
blue.friends["player"] = True
tick(1)
m = chart(TEAM_FAR)
check(pixel(m, TEAM_FAR, *team_at(TEAM_FAR, 8.5, 8.5)) == ENEMY_WALL, "with both, what the friend sees is seen")
check(pixel(m, TEAM_FAR, *team_at(TEAM_FAR, 12.5, 8.5)) == FRIEND_WALL, "the friend's own wall too")
blue.share_chart = False
team_shown("blue", False)

# A working radar of the force; one without power shows nothing.
team_remove(red_far)
red_far = team_build("stone-wall", *team_at(TEAM_FAR, 4.5, 24.5), force="red")
radar = team_build("radar", *team_at(TEAM_FAR, 26.5, 26.5), force="player")
radar.status = g.defines.entity_status.no_power
tick(2)
check(pixel(chart(TEAM_FAR), TEAM_FAR, *team_at(TEAM_FAR, 4.5, 24.5)) != ENEMY_WALL, "a radar without power sees nothing")
radar.status = g.defines.entity_status.working
tick(2)
m = chart(TEAM_FAR)
check(pixel(m, TEAM_FAR, *team_at(TEAM_FAR, 4.5, 24.5)) == ENEMY_WALL, "a working one sees the chunk as it is")
check(pixel(m, TEAM_FAR, *team_at(TEAM_FAR, 8.5, 8.5)) != ENEMY_WALL, "and that the old wall is gone")
team_remove(radar)
tick(1)

# Factorio's own: a chunk it shows, and one a radar's sweep charts for a moment.
team_remove(red_far)
red_far = team_build("stone-wall", *team_at(TEAM_FAR, 8.5, 28.5), force="red")
tick(2)
check(pixel(chart(TEAM_FAR), TEAM_FAR, *team_at(TEAM_FAR, 4.5, 24.5)) == ENEMY_WALL, "out of sight the wall the radar saw stays")
team_event("on_chunk_charted", surface_index=1, position=team_pos(3, 3), force=g.game.forces["red"])
tick(2)
check(pixel(chart(TEAM_FAR), TEAM_FAR, *team_at(TEAM_FAR, 8.5, 28.5)) != ENEMY_WALL, "another team charting the chunk shows the force nothing")
team_event("on_chunk_charted", surface_index=1, position=team_pos(3, 3), force=g.game.forces["player"])
tick(2)
m = chart(TEAM_FAR)
check(pixel(m, TEAM_FAR, *team_at(TEAM_FAR, 8.5, 28.5)) == ENEMY_WALL and pixel(m, TEAM_FAR, *team_at(TEAM_FAR, 4.5, 24.5)) != ENEMY_WALL,
      "a chunk Factorio charts for the force is remembered as it was then")
team_remove(red_far)
team_shown("player", True)
check(pixel(chart(TEAM_FAR), TEAM_FAR, *team_at(TEAM_FAR, 8.5, 28.5)) != ENEMY_WALL, "a chunk Factorio shows is live")
team_shown("player", False)

# Biters' force: as before (not another team), and no search of them.
nest = team_build("stone-wall", *team_at(TEAM_FAR, 20.5, 20.5), force="enemy")
tick(2)
check(pixel(chart(TEAM_FAR), TEAM_FAR, *team_at(TEAM_FAR, 20.5, 20.5)) == ENEMY_WALL, "the biters' force is drawn as before")
g.game.forces["enemy"].players[1] = True
tick(2)
check(pixel(chart(TEAM_FAR), TEAM_FAR, *team_at(TEAM_FAR, 20.5, 20.5)) != ENEMY_WALL, "unless somebody plays on it")
g.game.forces["enemy"].players[1] = None
team_remove(nest)

# 4. Players: one of the hostile team, one friend, one of the force.
players = {}
for i, (name, force, x, y) in enumerate((("Rose", "red", 110.5, 110.5), ("Bluebell", "blue", 112.5, 112.5),
                                         ("Mate", "player", 114.5, 114.5)), start=2):
    F.make_offline_player(i, name, x, y)
    data = players[name] = F.player_data[F.players[i]]
    data.connected, data.force, data.tag, data.afk_time = True, g.game.forces[force], "", 0


def lists():
    pl = plp = None
    for _ in range(130):
        tick(1)
        msgs = take()
        pl = (of_type(msgs, "pl") or [pl])[-1]
        plp = (of_type(msgs, "plp") or [plp])[-1]
    return {r[1]: r for r in pl["l"]} if pl else {}, sorted(r[0] for r in plp["l"]) if plp else None


rows, on_map = lists()
check(set(rows) >= {"Rose", "Bluebell", "Mate"}, f"the players list keeps everybody: {sorted(rows)}")
check(rows["Rose"][7] == "" and rows["Bluebell"][7] == "", f"no word where another team's player is: {rows}")
check(rows["Mate"][7] != "" and rows["Rose"][2] == 1, "the force's own as before, and who is online")
check(on_map == [4], f"only the force's own player is on the map out of sight: {on_map}")
players["Rose"].physical_position = team_pos(40.5, 40.5)
rows, on_map = lists()
check(rows["Rose"][7] != "" and on_map == [2, 4], f"a hostile player in sight shows: {rows['Rose']}, {on_map}")
players["Rose"].show_on_map = False
players["Mate"].show_on_map = False
_, on_map = lists()
check(on_map == [], f"no player a script took off the map: {on_map}")
players["Rose"].show_on_map = True
players["Mate"].show_on_map = True

# 5. The memory.
seen = g.storage.f3d_team_seen["player"]
check(int(seen.n) == len(list(seen.c.keys())), f"the count of chunks remembered is right: {seen.n}")
check(len(list(g.storage.f3d_team_seen.keys())) == 1, "only for a force with a client")
team_stand(-80.0, -80.0)
tick(2)
team_event("on_forces_merged", source_name="red", source_index=5, destination=g.game.forces["blue"])
m = chart(TEAM_NEAR)
check(pixel(m, TEAM_NEAR, *team_at(TEAM_NEAR, 8.5, 20.5)) == FRIEND_WALL, "a force merged into a friend is remembered as the friend's")
team_event("on_chunk_deleted", surface_index=1, positions=lua.table_from([team_pos(1, 1)]))
check(seen.c["1,1,1"] is None and int(seen.n) == len(list(seen.c.keys())), "a deleted chunk is forgotten")
team_event("on_surface_cleared", surface_index=1)
check(int(seen.n) == 0 and not list(seen.c.keys()), f"so is a cleared surface: {seen.n}")

# What is written to storage doesn't depend on module-local caches: a peer that joined has none of them.


def play(forget_caches):
    team_world()
    for i in range(6):
        team_build("stone-wall", *team_at(TEAM_NEAR, 2.5 + 4 * i, 8.5), force="red")
        team_build("stone-wall", *team_at(TEAM_FAR, 2.5 + 4 * i, 8.5), force="blue" if i % 2 else "red")
    maps = g.package.loaded["scripts.map"]
    for i in range(40):
        if i % 10 == 0:
            send({"t": "map", "cx1": -3, "cy1": -3, "cx2": 3, "cy2": 3, "res": 4})
        if i == 15:
            team_stand(-80.0, -80.0)
        if i == 25:
            team_build("stone-wall", *team_at(TEAM_NEAR, 2.5, 20.5), force="red")
        if forget_caches:
            for name in ("scratches", "chart_cache"):
                check(forget(maps.tick, name), f"{name} can be forgotten")
        tick(1)
    take()
    return team_text("storage.f3d_team_seen") + team_text("storage.f3d.map")


kept, joined = play(False), play(True)
check("red" in kept and kept == joined, "the memory and the map's queue are the same on a peer without the caches")

# 6. The switch off: everything of every force, as before. One team: not one byte different, on or off.


def tour(teams, switch, foreign):
    """The same play with other settings: every message that isn't about time."""
    team_world(teams, switch)
    team_build("stone-wall", *team_at(TEAM_FAR, 16.5, 8.5), force="player")
    team_build("stone-wall", *team_at(TEAM_FAR, 20.5, 8.5), force="enemy")
    team_build("gun-turret", *team_at(TEAM_NEAR, 16.5, 8.5), force="player")
    if foreign:
        team_build("stone-wall", *team_at(TEAM_FAR, 8.5, 8.5), force="red")
    out = []
    for i in range(130):
        if i in (2, 60):
            send({"t": "map", "cx1": -3, "cy1": -3, "cx2": 3, "cy2": 3, "res": 4})
        tick(1)
        out += [m for m in take() if m["t"] in ("chart", "pl", "plp", "surfs", "tags", "mtr", "cov")]
    return out


one_on, one_off = tour(False, "on", False), tour(False, "off", False)
check(one_on == one_off and len(of_type(one_on, "chart")) >= 49,
      f"one team: the same messages with the switch on and off ({len(one_on)}, {len(one_off)})")
check(g.storage.f3d_team_seen is None, "and nothing kept in the save")
off = [m for m in of_type(tour(True, "off", True), "chart") if (m["cx"], m["cy"]) == TEAM_FAR and "px" in m]
check(off and pixel(off[0], TEAM_FAR, *team_at(TEAM_FAR, 8.5, 8.5), res=4) == ENEMY_WALL and "st" in off[0],
      "the switch off: another team's buildings out of sight as before")
check(g.storage.f3d_team_seen is None, "with nothing kept")

# 7. Who is another team is kept from tick to tick. No event tells of all that changes it, so after each change, with
# nothing said of it, the module has to answer in the next tick as one that has just been loaded does.
TEAM_ANSWERS = """function()
  local T, s, out = package.loaded["scripts.map_teams"], game.surfaces[1], {}
  local names = {}
  for name in pairs(game.forces) do names[#names + 1] = name end
  table.sort(names)
  out[1] = tostring(T.who())
  for _, name in ipairs(names) do
    local side, other = T.side(name)
    local f = game.forces[name]
    out[#out + 1] = name .. "=" .. side .. "," .. tostring(other) .. "," .. tostring(T.foreign(f)) .. "," .. tostring(T.charts_for_us(f))
  end
  for _, loose in ipairs({ false, true }) do
    for cy = -4, 4 do
      for cx = -4, 4 do out[#out + 1] = T.sees(s, cx, cy, loose) and "1" or "0" end
    end
  end
  return table.concat(out, " ")
end"""


def next_tick():
    """The game's next tick with nothing of the mod run in it yet."""
    lua.execute("rawset(game, 'tick', game.tick + 1)")


team_world()
teams = g.package.loaded["scripts.map_teams"]
answers = lua.eval(TEAM_ANSWERS)
red, blue = g.game.forces["red"], g.game.forces["blue"]
tick(5)
learnt = int(teams.counts.learnt)
tick(200)
check(int(teams.counts.learnt) == learnt, f"200 ticks with no change: nothing learnt again ({int(teams.counts.learnt) - learnt} times)")


def swap_teams():
    """As many forces as before, one of them another: red is gone, green is new."""
    red.valid = False
    g.game.forces["red"] = None
    F.force_count -= 1
    F.add_team("green")


def join_blue():
    F.whole_team("blue")
    g.storage.f3d.puppet.force = blue


for what, change, anew in (
    ("a friend no longer", lambda: F.friends.__setitem__("blue", None), True),
    ("a friend again", lambda: F.friends.__setitem__("blue", True), True),
    ("Factorio shows chunk 3, 3 to the friend", lambda: F.visible.__setitem__("blue 1,3,3", True), False),
    ("the friend shares its chart", lambda: blue.__setitem__("share_chart", True), False),
    ("and lists the force as its friend", lambda: blue.friends.__setitem__("player", True), True),
    ("the friend's list is empty again", lambda: blue.friends.__setitem__("player", None), True),
    ("and full again", lambda: blue.friends.__setitem__("player", True), True),
    ("the friend's chart isn't shared any more", lambda: blue.__setitem__("share_chart", False), True),
    ("somebody plays as the enemy", lambda: g.game.forces["enemy"].players.__setitem__(1, True), True),
    ("nobody does", lambda: g.game.forces["enemy"].players.__setitem__(1, None), True),
    ("a new force", lambda: F.add_team("pink"), True),
    ("one force gone and another made in one tick", swap_teams, True),
    ("the client plays for its friend", join_blue, True),
    ("the character goes far away", lambda: g.storage.f3d.puppet.teleport(team_pos(-80.0, -80.0)), False),
):
    next_tick()
    before = answers()
    learnt = int(teams.counts.learnt)
    next_tick()
    change()
    kept = answers()
    again = int(teams.counts.learnt) - learnt
    teams.reset()
    fresh = answers()
    check(kept == fresh, f"{what}: known the same tick: {kept[:200]} | {fresh[:200]}")
    check((again > 0) == anew, f"{what}: {'learnt again' if anew else 'nothing to learn again'}: {again}")
    check(kept != before or what in ("Factorio shows chunk 3, 3 to the friend", "the friend shares its chart"),
          f"{what}: the answers are others now")
g.game.forces["red"] = red  # (the fake's forces outlive a world)
red.valid = True
g.storage.f3d.puppet.force = g.game.forces["player"]

# The exact answers go into storage. The others are asked for by code that goes by a peer's own caches, so whether
# one was asked for before in the same tick must not show.
team_world()
sees = lua.eval('function(loose) return package.loaded["scripts.map_teams"].sees(game.surfaces[1], 3, 3, loose) end')
side = lua.eval('function() return (package.loaded["scripts.map_teams"].side("red")) end')
for asked in (False, True):
    g.storage.f3d.puppet.teleport(team_pos(0.5, 0.5))
    F.friends["red"] = None
    next_tick()
    if asked:
        check(not sees(True), "the loose look at the tick's beginning: out of sight")
    g.storage.f3d.puppet.teleport(team_pos(112.5, 112.5))
    F.friends["red"] = True
    check(sees(False) and side() == "friend", f"the exact one after the character moved and a friend was made{', the loose one asked before' if asked else ''}: as things are then")
F.friends["red"] = None

# A space platform of the force's own is in sight all over; ground is not, and neither is another team's platform.
platform = lua.eval("""function(index, force)
  return { index = index, valid = true, name = "surface-" .. index, platform = force and { valid = true, force = game.forces[force] } or nil }
end""")
on = lua.eval('function(surface, loose) return package.loaded["scripts.map_teams"].sees(surface, 40, 40, loose) end')
ours, theirs, ground = platform(71, "player"), platform(72, "red"), platform(73, None)
for loose in (False, True):
    for turn in range(3):
        next_tick()
        check(on(ours, loose) and not on(theirs, loose) and not on(ground, loose), f"platforms and ground, tick {turn}{', loose' if loose else ''}")
    next_tick()
    ours.platform.force, theirs.platform.force = g.game.forces["red"], g.game.forces["player"]
    check(not on(ours, loose) and on(theirs, loose), "a platform that changes hands is told apart the same tick")
    ours.platform.force, theirs.platform.force = g.game.forces["player"], g.game.forces["red"]

# The ground the bridge charts round its own character: as Factorio does round a player (5 x 5 chunks, measured with
# one), or further when the client asks (hello `chr`). With another team never further: what is charted is in sight for
# the force while a player of it is connected.
def charted_round(at=(16.5, 16.5), ticks=121):
    """How many chunks round the character were charted, each time."""
    F.chart_requests = lua.table_from([])
    tick(ticks)
    out = []
    for a in F.chart_requests.values():
        r = (a[2][1] - a[1][1]) / 64
        check([a[1][1], a[1][2], a[2][1], a[2][2]] == [at[0] - r * 32, at[1] - r * 32, at[0] + r * 32, at[1] + r * 32], "a square round the character")
        out.append(r)
    return out


for teams in (True, False):
    team_world(teams)
    g.storage.f3d.puppet.teleport(team_pos(16.5, 16.5))
    tick(1)
    for said, reach in ((None, 2), (4, 4), (5, 5), (99, 5), (3, 3), (2, 2), (-7, 2), ("x", 2), (None, 2)):
        send({"t": "hello", "v": 1, "sid": "team-80", "w": 1, "lv": 1, **({} if said is None else {"chr": said})})
        tick(1)
        got = charted_round()
        check(got and set(got) == {2 if teams else reach}, f"chr {said} {'with' if teams else 'without'} another team: {got}")
    # Entering a chunk charts at once, so that the edge of what is known stays 2 chunks off; a step within one doesn't.
    while int(g.game.tick) % 120 != 5:
        tick(1)
    g.storage.f3d.puppet.teleport(team_pos(31.5, 16.5))
    check(charted_round((31.5, 16.5), 3) == [], "a step within the chunk charts nothing yet")
    g.storage.f3d.puppet.teleport(team_pos(32.5, 16.5))
    check(charted_round((32.5, 16.5), 3) == [2], "into the next chunk: once, at once")
    check(g.storage.f3d.explored[1][3][0], "and the column ahead is explored")
    # A character that a Factorio player holds: Factorio charts round it, the bridge only what is asked for beyond that.
    real = lua.eval('function(p) return setmetatable({ player = true }, { __index = p }) end')(g.storage.f3d.puppet)
    F.chart_requests = lua.table_from([])
    round_it = lua.eval("""function()
      local fn = package.loaded["scripts.map"].tick
      for i = 1, 60 do
        local name, v = debug.getupvalue(fn, i)
        if name == "chart_round" then return v end
      end
    end""")()
    round_it(real)
    check(len(F.chart_requests) == 0, "held by a player: the bridge charts nothing")
    g.storage.f3d.client.chr = 4
    round_it(real)
    check(len(F.chart_requests) == (0 if teams else 1), f"but further when asked, with one team: {len(F.chart_requests)}")

# Two clients on two teams: each hears of its own force's machines (`al`), not of the other's. (What the passes found
# was once kept for all clients together.)
team_world()
send({"t": "hello", "v": 1, "sid": "team-80-red", "w": 0, "z": 1}, port=PORT_B)
tick(3)
F.whole_team("red")
g.storage.f3d_extra[PORT_B].puppet.force = g.game.forces["red"]
guns = {"player": team_build("gun-turret", *team_at((-3, 0), 8.0, 8.0), force="player"),
        "red": team_build("gun-turret", *team_at(TEAM_FAR, 8.0, 8.0), force="red")}
heard = {CLIENT_PORT: set(), PORT_B: set()}
for _ in range(30):
    send({"t": "hello", "v": 1, "sid": "team-80", "w": 1})
    send({"t": "hello", "v": 1, "sid": "team-80-red", "w": 1, "z": 1}, port=PORT_B)
    tick(50)
    for port, msgs in take_by_port().items():
        heard[port] |= {e[4] for m in of_type(msgs, "al") for kind in m["l"] for e in kind[2] if kind[0] == "no_ammo"}
for port, own, other in ((CLIENT_PORT, "player", "red"), (PORT_B, "red", "player")):
    check(heard[port] == {guns[own].unit_number}, f"{own}'s client is warned of its own empty turret, and not of {other}'s: {heard[port]}")
