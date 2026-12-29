# Bridge test slice 91_world_facts.py
# What Zenith writes down about a world (world_facts.lua, `wfacts`): the numbers as the game has them, of the character's
# own force; nothing that can't be told; nothing left in storage; the same on every peer; a failure is one line in the log.

WF = "scripts.world_facts"


def wf_world(**kw):
    fresh_world(**kw)
    send({"t": "hello", "v": 1, "sid": "wf1", "w": 1})
    tick(12)
    take()


def wf_ask(ticks=6, **fields):
    send({"t": "wfacts", **fields})
    tick(ticks)
    return [m for m in take() if m["t"] == "wfacts"]


def wf_said(text):
    return [str(m) for m in take() if m["t"] == "msg" and text in str(m)]


# 1. A world without Space Age's places touched: the base game's answer.
wf_world()
got = wf_ask()
check(len(got) == 1 and "ml" not in got[0], f"wfacts: one message, and no mods unasked: {got}")
a = got[0]
check(a["tk"] == g.game.ticks_played and a["vis"] == ["nauvis"] and a["pf"] == 0 and a["rk"] == 0 and a["won"] == 0,
      f"wfacts: time, the planet, no platforms, no rockets, not won: {a}")
# automation, logistics and steel-processing (researched); "secret" is hidden.
names = [n for n, t in g.prototypes.technology.items() if not t.hidden and t.max_level != 4294967295]
check(a["rt"] == len(names) and a["rd"] == 1 and "rc" not in a, f"wfacts: technologies: {a}, {names}")
check(a["un"] == ["nauvis", "vulcanus"], f"wfacts: the places unlocked: {a}")
check(a["sp"] == [["automation-science-pack", 1]], f"wfacts: the one science pack this world has: {a}")
check(g.storage.f3d.wfacts is None, "wfacts: nothing stays in storage")
check(wf_ask(ticks=6, m=1)[0].get("ml") == [["base", "2.1.23"]], "wfacts: the mods without the bridge")

# 2. A world further on: a technology without an end and a disabled one don't count, a platform being deleted neither.
wf_world()
lua.execute("""
  local t = game.forces.player.technologies
  for _, n in ipairs({ "endless", "off", "more" }) do
    t[n] = F.make_tech(n, {}, { prototype = setmetatable({ hidden = false, essential = false, effects = {}, level = 1,
      max_level = n == "endless" and 4294967295 or 1 }, nil) })
    prototypes.technology[n] = t[n].prototype
  end
  t.off.enabled = false
  t.more.researched = true
  t.endless.researched = true
  game.forces.player.current_research = t.logistics
  game.forces.player.rockets_launched = 14
  game.finished_but_continuing = true
  local a = game.forces.player.create_space_platform({ name = "A", planet = "nauvis", starter_pack = "space-platform-starter-pack" })
  local b = game.forces.player.create_space_platform({ name = "B", planet = "nauvis", starter_pack = "space-platform-starter-pack" })
  F.platform_data[b].scheduled_for_deletion = 3600
  for i = 1, 120 do script.active_mods[string.format("mod-%03d", i)] = "1.0." .. i end
""")
lua.execute(f"""
  -- (the list of technologies is made once per load: this world is loaded again with the new ones)
  local M = package.loaded["{WF}"]
  M.TECHS_PER_TICK = 2
  local i = 1
  while true do
    local n, v = debug.getupvalue(M.warm, i)
    if not n then break end
    if n == "finite" then debug.setupvalue(M.warm, i, nil) end
    i = i + 1
  end
""")
send({"t": "wfacts", "m": 1})
tick(2)
check(g.storage.f3d.wfacts is not None and g.storage.f3d.wfacts.i == 2, "wfacts: a part of the technologies a tick")
tick(8)
got = [m for m in take() if m["t"] == "wfacts"]
mods = [r for m in got if "ml" in m for r in m["ml"]]
check([m.get("part") for m in got] == [1, 2, 3, None] and all(m["parts"] == 3 for m in got[:3]) and len(mods) == 121
      and mods == sorted(mods), f"wfacts: many mods come in parts: {[m.get('part') for m in got]}, {len(mods)}")
a = got[-1]
check(a["rt"] == 4 and a["rd"] == 2 and a["rc"] == "logistics", f"wfacts: without endless, hidden and disabled technologies: {a}")
check(a["pf"] == 1 and a["rk"] == 14 and a["won"] == 1, f"wfacts: platforms, rockets, won in free play: {a}")

# 2b. The science packs: in Factorio's order, done with a technology or with a level of an endless one.
lua.execute(f"""
  local t = game.forces.player.technologies
  local function tech(n, packs, extra)
    local with = {{}}
    for i, p in ipairs(packs) do with[i] = {{ type = "item", name = p, amount = 1 }} end
    t[n] = F.make_tech(n, {{}}, extra)
    prototypes.technology[n] = setmetatable({{ hidden = false, level = 1, max_level = n == "on-and-on" and 4294967295 or 1,
      research_unit_ingredients = with }}, nil)
    t[n].prototype = prototypes.technology[n]
  end
  tech("sp-a", {{ "pack-b", "pack-a" }}, {{ researched = true }})
  tech("sp-b", {{ "pack-a", "pack-c" }})
  tech("on-and-on", {{ "pack-d" }}, {{ level = 3 }})
  local M = package.loaded["{WF}"]
  local i = 1
  while true do
    local n = debug.getupvalue(M.warm, i)
    if not n then break end
    if n == "finite" then debug.setupvalue(M.warm, i, nil) end
    i = i + 1
  end
""")
a = wf_ask(16)[-1]
check(a["sp"] == [["automation-science-pack", 1], ["pack-a", 1], ["pack-b", 1], ["pack-c", 0], ["pack-d", 1]] and a["rt"] == 6 and a["rd"] == 3,
      f"wfacts: science packs that something was researched with: {a}")

# 3. A finished game that isn't free play: lost or won, Factorio doesn't say, so nor does this.
g.script.level.level_name = "wave-defense"
check("won" not in wf_ask(10)[-1], "wfacts: how another scenario ended isn't guessed")
g.script.level.level_name = "freeplay"

# 4. A platform over a planet makes its surface: nobody has been there until something is built or the character lands.
lua.execute("""
  local s = game.planets.vulcanus.create_surface()
  local was = game.forces.player.get_entity_build_count_statistics
  F.wf_built = {}
  rawset(game.forces.player, "get_entity_build_count_statistics", function(surface)
    return { input_counts = F.wf_built[surface.name] or {} }
  end)
""")
check(wf_ask(10)[-1]["vis"] == ["nauvis"], "wfacts: a planet that only has a surface wasn't visited")
lua.execute('F.wf_built.vulcanus = { ["stone-furnace"] = 2 }')
check(wf_ask(10)[-1]["vis"] == ["nauvis", "vulcanus"], "wfacts: one that was built on was")

# 5. Several forces: the character's own.
g.F.create_force = None
lua.execute("""
  local red = setmetatable({ name = "red", index = 9, valid = true, platforms = {}, rockets_launched = 2,
    technologies = {}, is_space_location_unlocked = function(n) return n == "nauvis" end,
    get_entity_build_count_statistics = function() return { input_counts = {} } end }, nil)
  for n, t in pairs(game.forces.player.technologies) do
    red.technologies[n] = { name = n, enabled = true, researched = false, level = 1, prototype = { level = 1 } }
  end
  F.wf_puppet = package.loaded["scripts.puppet"].get
  F.wf_red = { valid = true, force = red, surface = game.surfaces[1] }
  package.loaded["scripts.puppet"].get = function() return F.wf_red end
  package.loaded["scripts.world_facts"].ask({})
  storage.f3d.wfacts.f = 1 -- (counted half for another force: from the start again)
  storage.f3d.wfacts.i, storage.f3d.wfacts.done, storage.f3d.wfacts.total = 2, 2, 2
  for _ = 1, 9 do package.loaded["scripts.world_facts"].tick() end
  package.loaded["scripts.puppet"].get = F.wf_puppet
""")
a = [m for m in take() if m["t"] == "wfacts"][-1]
check(a["rk"] == 2 and a["rd"] == 0 and a["rt"] == 7 and all(r[1] == 0 for r in a["sp"]) and a["pf"] == 0 and a["un"] == ["nauvis"] and "rc" not in a,
      f"wfacts: with several forces the character's own: {a}")

# 6. No character (dead, or given back while the world is saved): the answer waits for it.
lua.execute('package.loaded["scripts.puppet"].get = function() return nil end package.loaded["scripts.world_facts"].ask({}) '
            'for _ = 1, 20 do package.loaded["scripts.world_facts"].tick() end')
check(not [m for m in take() if m["t"] == "wfacts"] and g.storage.f3d.wfacts is not None, "wfacts: no character, no answer yet")
lua.execute('package.loaded["scripts.puppet"].get = F.wf_puppet')
tick(8)
check([m for m in take() if m["t"] == "wfacts"] and g.storage.f3d.wfacts is None, "wfacts: it comes with the next character")

# 7. A fact this game hasn't got is left out; an answer that fails is a line in the log and nothing else.
lua.execute('F.wf_was = game.forces.player.is_space_location_unlocked game.forces.player.is_space_location_unlocked = nil')
a = wf_ask(10)[-1]
check("un" not in a and "vis" not in a and a["rk"] == 14, f"wfacts: without what this game hasn't got: {a}")
lua.execute('game.forces.player.is_space_location_unlocked = F.wf_was')
lua.execute('F.wf_techs = game.forces.player.technologies game.forces.player.technologies = nil')
lua.execute('for _ = 1, 1 do package.loaded["scripts.world_facts"].ask({}) package.loaded["scripts.world_facts"].tick() end')
lua.execute('game.forces.player.technologies = F.wf_techs')
sent = take()
check(not [m for m in sent if m["t"] in ("wfacts", "msg")] and g.storage.f3d.wfacts is None,
      f"wfacts: a failure tells nobody and stops there: {[m for m in sent if m['t'] in ('wfacts', 'msg')]}")

# 8. Asking is no player's input, and a new join drops an answer half made.
at = g.storage.f3d.last_input
tick(5)
send({"t": "wfacts"})
check(g.storage.f3d.last_input == at, "wfacts: asking doesn't count as playing (mp_idle)")
send({"t": "hello", "v": 1, "sid": "wf2", "w": 1})
tick(1)
check(g.storage.f3d.wfacts is None, "wfacts: a new join starts without it")
