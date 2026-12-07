# Bridge test slice 18: QOL-GAPS M4 and M5. The map search (`msearch`: Factorio 2.0's surface-wide search
# for recipe production, resources and train stations; map_search.lua) and moving a map tag (`tag_move`,
# Factorio's move-tag: the tag dragged on the map).

fresh_world()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(4)
take()
ms_me = g.storage.f3d.puppet
ms_x, ms_y = math.floor(ms_me.position.x), math.floor(ms_me.position.y)
for ms_cx in range(-3, 4):
    for ms_cy in range(-3, 4):
        F.charted[f"{ms_cx},{ms_cy}"] = True


def ms_machine(name, x, y, recipe=None, force="player"):
    e = spawn(name, x, y, force=force)
    if recipe:
        e.set_recipe(recipe)
    return e


# Three gear assemblers side by side, one far off, another force's, and a furnace smelting iron.
ms_gears = [ms_machine("assembling-machine-1", ms_x + 10.5 + 4 * i, ms_y + 10.5, "iron-gear-wheel") for i in range(3)]
ms_far = ms_machine("assembling-machine-1", ms_x + 90.5, ms_y + 10.5, "iron-gear-wheel")
ms_theirs = ms_machine("assembling-machine-1", ms_x + 10.5, ms_y + 30.5, "iron-gear-wheel", force="enemy")
ms_belts = ms_machine("assembling-machine-1", ms_x + 20.5, ms_y + 20.5, "transport-belt")
ms_furnace = spawn("stone-furnace", ms_x + 30, ms_y + 30, force="player")
F.inventories[ms_furnace]["input"].insert(lua.table_from({"name": "iron-ore", "count": 5}))
ms_stop = spawn("train-stop", ms_x + 40, ms_y - 20, force="player", backer_name="Iron drop")
spawn("train-stop", ms_x + 44, ms_y - 20, force="player", backer_name="Copper")
# Iron ore: a block of 3 x 3 and, far off, a single ore.
for ms_i in range(3):
    for ms_j in range(3):
        spawn("iron-ore", ms_x + 50.5 + ms_i, ms_y + 50.5 + ms_j, amount=500)
spawn("iron-ore", ms_x - 60.5, ms_y + 50.5, amount=500)


def ms_answer(cmd, ticks=40):
    send(cmd)
    for _ in range(ticks):
        tick(1)
        got = of_type(take(), "msearch")
        if got:
            return got
    return []


got = ms_answer({"t": "msearch", "q": 1, "s": "gear", "n": ["iron-gear-wheel"]})
ms_p = got[0]["p"] if got else []
check(len(got) == 1 and got[0]["q"] == 1 and sorted(r[3] for r in ms_p) == [1, 3] and all(r[0] == "iron-gear-wheel" for r in ms_p)
      and got[0]["res"] in ([], {}) and got[0]["st"] in ([], {}),
      f"M4: the gear search finds the force's gear assemblers in two groups (3 side by side, 1 far off), not another force's: {got}")
ms_three = next((r for r in ms_p if r[3] == 3), None)
check(ms_three is not None and ms_three[4][0::3] == [round((ms_x + 10.5 + 4 * i) * 2) for i in range(3)]
      and ms_three[4][1::3] == [round((ms_y + 10.5) * 2)] * 3 and ms_three[4][2::3] == [3, 3, 3]
      and abs(ms_three[1] - fixed(ms_x + 14.5)) <= 1 and abs(ms_three[2] - fixed(ms_y + 10.5)) <= 1,
      f"M4: a group's middle, and each machine's middle in half tiles with its width: {ms_three}")

# A furnace's recipe (its input made it iron plate), found by the product's name.
got = ms_answer({"t": "msearch", "q": 2, "s": "iron plate", "n": ["iron-plate"]})
check(got and [(r[0], r[3]) for r in got[0]["p"]] == [("iron-plate", 1)], f"M4: a furnace is found by its recipe's product: {got}")

# "iron": the gear recipe by its name, the iron ore patches (cells of 8 tiles), the stop named "Iron drop".
got = ms_answer({"t": "msearch", "q": 3, "s": "iron", "n": ["iron-ore"]})
ms_msg = got[0] if got else {}
ms_r = ms_msg.get("res", [])
check(sorted(r[3] for r in ms_r) == [1, 9] and all(r[0] == "iron-ore" for r in ms_r)
      and sorted(r[0] for r in ms_msg.get("p", [])) == ["iron-gear-wheel", "iron-gear-wheel", "iron-plate"],
      f"M4: 'iron' finds the iron ore as two patches (9 and 1 ores) and the gear and plate recipes by their names: {ms_msg}")
ms_block = next((r for r in ms_r if r[3] == 9), None)
ms_cell = (ms_x + 50) // 8
check(ms_block is not None and len(ms_block[4]) % 3 == 0 and ms_block[4][2::3] and all(v > 0 for v in ms_block[4][2::3])
      and abs(ms_block[1] - fixed(ms_x + 51.5)) < 8 * 256,
      f"M4: a patch's cells as runs [cy, cx, length] and its middle near the ore: {ms_block}")
check([s[0] for s in ms_msg.get("st", [])] == ["Iron drop"] and ms_msg["st"][0][1] == fixed(ms_stop.position.x),
      f"M4: the train stop whose name holds the text: {ms_msg.get('st')}")

# Only what the force has charted: the far ore's chunk forgotten, it isn't found.
F.charted[f"{math.floor((ms_x - 60.5) / 32)},{math.floor((ms_y + 50.5) / 32)}"] = None
while g.game.tick % 120 != 1:
    tick(1)
take()
g.storage.f3d.explored = lua.table_from({})
got = ms_answer({"t": "msearch", "q": 4, "s": "iron ore", "n": ["iron-ore"]})
check(got and [r[3] for r in got[0]["res"]] == [9], f"M4: an uncharted chunk's ore isn't found: {got}")
F.charted[f"{math.floor((ms_x - 60.5) / 32)},{math.floor((ms_y + 50.5) / 32)}"] = True

# A new search takes the place of one still running; nothing matching: empty lists.
send({"t": "msearch", "q": 5, "s": "gear", "n": ["iron-gear-wheel"]})
got = ms_answer({"t": "msearch", "q": 6, "s": "nothing like it"})
check([m["q"] for m in got] == [6] and got[0]["p"] in ([], {}) and got[0]["res"] in ([], {}),
      f"M4: a new search replaces the running one; nothing found is empty lists: {got}")
check(g.storage.f3d.msearch is None, "M4: the search is gone once answered")
got = ms_answer({"t": "msearch", "q": 7, "s": ""}, ticks=2)
check(got and got[0]["q"] == 7 and got[0]["p"] in ([], {}), f"M4: an empty search is answered at once, empty: {got}")

# M5: a tag dragged on the map keeps its number, text and icon (2.1: LuaCustomChartTag.position written).
send({"t": "tag_add", "x": fixed(ms_x + 5), "y": fixed(ms_y + 6), "text": "base", "icon": ["item", "iron-plate"]})
tick(1)
ms_tags = of_type(take(), "tags")
ms_id = ms_tags[-1]["l"][-1][0] if ms_tags and ms_tags[-1]["l"] else 0
send({"t": "tag_move", "id": ms_id, "x": fixed(ms_x + 8.5), "y": fixed(ms_y + 9.5)})
tick(1)
ms_tags = of_type(take(), "tags")
check(ms_tags and ms_tags[-1]["l"] == [[ms_id, fixed(ms_x + 8.5), fixed(ms_y + 9.5), "base", "item", "iron-plate"]],
      f"M5: tag_move moves the tag there, the same tag: {ms_tags[-1:]}")
# Onto ground not charted: refused, the tag stays.
send({"t": "tag_move", "id": ms_id, "x": fixed(500), "y": 0})
tick(1)
msgs = take()
check(any("Can't put a tag there" in m["text"] for m in of_type(msgs, "msg"))
      and of_type(msgs, "tags")[-1]["l"][0][1] == fixed(ms_x + 8.5), "M5: a tag can't be moved where the map isn't charted")
# An older game (position read-only): made again there with its text, icon and last user, the old one gone.
F.tag_position_fixed = True
lua.execute("""
  local tags = game.forces.player.find_chart_tags(game.surfaces[1])
  tags[#tags].last_user = "owner"
""")
send({"t": "tag_move", "id": ms_id, "x": fixed(ms_x + 2.5), "y": fixed(ms_y + 3.5)})
tick(1)
ms_tags = of_type(take(), "tags")
ms_list = ms_tags[-1]["l"] if ms_tags else []
ms_last = list(F.tags.values())[-1] if len(F.tags) else None
check(len(ms_list) == 1 and ms_list[0][0] != ms_id and ms_list[0][1:] == [fixed(ms_x + 2.5), fixed(ms_y + 3.5), "base", "item", "iron-plate"]
      and ms_last is not None and ms_last.last_user == "owner",
      f"M5: without a writable position the tag is made again there, text, icon and last user kept: {ms_list}")
F.tag_position_fixed = False
