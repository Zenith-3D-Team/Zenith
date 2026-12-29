# Bridge test slice 95_tree_looks.py
# Each tree's own look (tree_looks.lua, tree_watch.lua), for a client whose hello says `tv`.
#   1. What a chunk of 1,000 trees costs to send without and with it: the work budget's units, the numbers read off the
#      trees, and the bytes (the baseline figures for a forest chunk).
#   2. `tv` in a tree's record: picture, colour, leaves lost and grey as shares of their most; not without `tv` in the
#      hello. The welcome says the bridge gives it, and only then.
#   3. Trees change without an event: a small `tv` says so, once, the chunk's change count goes up and the chunk itself is not
#      sent again; one with clean air and whole trees is not looked at, one just looked at rests; a tree that is cut takes
#      nothing along.
#   4. Kept copies: one from before a change isn't taken for right; the trees of a chunk answered `same` are looked at once
#      whatever the air, also when all were whole; a count that rose for another reason is not hidden.
#   5. Woods past the nearest 81 chunks, a round that goes on when its chunk leaves the square; a burning wood is left until
#      the fire is out and then told whole; how many messages at most; the looks slow down with the rate.
# The stand-in game counts pictures, colours and stages from 1 and has four stages. That the real one does is for
# tools/live/trees_and_fire.py --only looks to show, not for this.

fresh_world()

TL_HELLO = {"t": "hello", "v": 1, "sid": "trees", "w": 1, "tv": 1, **({"bin": protocol.WIRE_VERSION} if BINARY else {})}
TL_PLAIN = {k: v for k, v in TL_HELLO.items() if k != "tv"}
TL_TREE = int(g.package.loaded["scripts.registry"].entity_id("tree-01"))


def tl_run(n, hello=TL_HELLO):
    out = []
    for i in range(n):
        if i % 100 == 0:
            send(hello)
        tick(1)
        out += take()
    return out


def tl_chunks(msgs, c):
    """What was said of a chunk: its `chunk` messages, and its trees' records by place."""
    heads = [m for m in msgs if m["t"] == "chunk" and (m["cx"], m["cy"]) == c]
    recs = {(r[2], r[3]): r for m in msgs if m["t"] == "ents" and (m["cx"], m["cy"]) == c for r in m["e"] if r[1] == TL_TREE}
    return heads, recs


def tl_parts(tv):
    return {"look": tv & 31, "colour": tv >> 5 & 255, "gone": tv >> 13 & 15, "grey": tv >> 17}


# The units the chunk reads are paid with (job "chunks"), added up in tl_spent[1].
tl_spent = lua.execute("""
  local B = package.loaded["scripts.budget"]
  local spend, got = B.spend, { 0 }
  B.spend = function(units, job)
    if job == "chunks" then got[1] = got[1] + units end
    return spend(units, job)
  end
  return got
""")


def tl_fresh(c, hello, have=None):
    """The chunk sent afresh to a client that has nothing, or the copy `have` (its `chunk` message)."""
    send({"t": "sub", "c": []})
    tl_run(20, hello)
    F.tree_reads = 0
    tl_spent[1] = 0
    send({"t": "sub", "c": [list(c)], **({"h": [[have["rs"], c[0], c[1], have["rv"], have["n"]]]} if have else {})})
    msgs = tl_run(80, hello)
    heads, recs = tl_chunks(msgs, c)
    size = sum(len(json.dumps(m, separators=(",", ":"))) for m in msgs if m["t"] == "ents" and (m["cx"], m["cy"]) == c)
    return heads, recs, size, int(F.tree_reads)


# 1 and 2.
tl_trees = [spawn("tree-01", 64.5 + i % 32, 0.5 + i // 32, graphics_variation=i % 12 + 1, tree_color_index=i % 8 + 1) for i in range(1000)]
send({**TL_PLAIN, "w": 0})
tl_wel = of_type(tl_run(5, TL_PLAIN), "welcome")
check(tl_wel and "tv" not in tl_wel[-1], "the welcome says nothing of trees to a client that didn't ask")
tl_heads, tl_recs, tl_bytes0, tl_reads0 = tl_fresh((2, 0), TL_PLAIN)
tl_units0 = int(tl_spent[1])
check(len(tl_recs) == 1000 and all(len(r) == 5 for r in tl_recs.values()) and tl_reads0 == 0,
      f"without `tv` in the hello the records are as ever and nothing more is read: {len(tl_recs)}, {tl_reads0} reads")
send({**TL_HELLO, "sid": "trees2", "w": 0})
TL_HELLO["sid"] = "trees2"
tl_wel = of_type(tl_run(5), "welcome")
check(tl_wel and tl_wel[-1].get("tv") == 1, "the welcome says the trees' records have their looks")
tl_heads, tl_recs, tl_bytes1, tl_reads1 = tl_fresh((2, 0), TL_HELLO)
tl_units1 = int(tl_spent[1])
print(f"tree looks: 1,000 trees, bytes as JSON {tl_bytes0} -> {tl_bytes1}, reads a tree {tl_reads0 / 1000:.2f} -> {tl_reads1 / 1000:.2f}, "
      f"budget units a chunk {tl_units0} -> {tl_units1}")
check(2000 <= tl_units0 and tl_units1 <= tl_units0 * 1.25,
      f"a forest chunk is two units a tree and its tiles, at most a quarter more with looks: {tl_units0} -> {tl_units1}")
check(len(tl_recs) == 1000 and all(len(r) == 6 and tl_parts(r[5]["tv"]) == {"look": i % 12, "colour": i % 8, "gone": 0, "grey": 0}
                                  for i in range(1000) for r in [tl_recs[(fixed(64.5 + i % 32), fixed(0.5 + i // 32))]]),
      f"every tree's picture and colour, counted from 0: {list(tl_recs.values())[:3]}")
check(4000 <= tl_reads1 <= 4100, f"a whole tree costs four reads: {tl_reads1} for 1,000")
F.tree_reads, F.tree_name_reads = 0, 0
g.package.loaded["scripts.tree_looks"].extra(tl_trees[0])
check(int(F.tree_name_reads) == 1, f"a tree's kind is found by one read of its name: {F.tree_name_reads}")
check(tl_bytes1 - tl_bytes0 <= 16000, f"and at most 16 bytes: {tl_bytes1 - tl_bytes0} for 1,000")
check(g.storage.f3d.tree_sums is None, "and nothing is kept of whole trees")
for tl_t in tl_trees[40:]:
    tl_t.destroy()
tl_trees = tl_trees[:40]
tl_at = [(fixed(64.5 + i % 32), fixed(0.5 + i // 32)) for i in range(40)]


def tl_told(msgs, c=(2, 0)):
    return [m for m in msgs if m["t"] == "tv" and (m["cx"], m["cy"]) == c]


def tl_trees_of(m):
    return {(m["cx"] * 8192 + x, m["cy"] * 8192 + y): state for x, y, state in zip(*[iter(m["l"])] * 3)}


def tl_rested():
    """As if the two minutes a chunk rests after a look were over."""
    g.storage.f3d.tree_rest = None


def tl_sick_chunks():
    return len(list(g.storage.f3d.tree_sums[1].keys()))


# 3.
tl_whole = tl_fresh((2, 0), TL_HELLO)[0][-1]
tl_run(60)
tl_trees[3].tree_stage_index, tl_trees[4].tree_stage_index, tl_trees[4].tree_gray_stage_index = 2, 4, 3
F.finds = lua.table_from({})
tl_msgs = tl_run(300)
check(not tl_told(tl_msgs) and not F.finds["tree"], f"clean air: no tree looked at: {tl_told(tl_msgs)}, {F.finds['tree']} searches")
F.pollution = lua.eval('{["2,0"] = 80}')
tl_msgs = tl_run(700)
check([(m["b"], tl_trees_of(m)) for m in tl_told(tl_msgs)] == [(1, {tl_at[3]: 5, tl_at[4]: 15 + 16 * 10})],
      f"polluted: the changed band, in it the two trees that aren't whole, a third of its leaves gone; bare and two thirds grey: {tl_told(tl_msgs)}")
check(not tl_chunks(tl_msgs, (2, 0))[0], "and the chunk is not sent again for it, not by the slow refresh either")
check(int(g.package.loaded["scripts.world"].rev(1, "2,0")) > tl_whole["rv"], "but its change count is higher")
tl_trees[3].tree_stage_index = 1
F.pollution = lua.eval("{}")
check(not tl_told(tl_run(600)), "a chunk that was looked at rests")
tl_rested()
tl_msgs = tl_told(tl_run(200))
check([(m["b"], tl_trees_of(m)) for m in tl_msgs] == [(1, {tl_at[4]: 15 + 16 * 10})],
      f"clean air again: a chunk with sick trees is still looked at, and one is whole again: {tl_msgs}")
F["raise"]("on_entity_died", lua.table_from({"entity": tl_trees[4], "force": g.game.forces.player}))
tl_trees[4].destroy()
check(tl_sick_chunks() == 0, "the one sick tree falls: its chunk's trees are whole")
tl_rested()
check(not tl_told(tl_run(200)), "and nothing is said for it")
# The bridge cuts one itself (a character without a player): Factorio raises nothing.
tl_trees[7].tree_stage_index = 4
F.pollution = lua.eval('{["2,0"] = 80}')
tl_rested()
check(len(tl_told(tl_run(200))) == 1, "another sickens")
g.package.loaded["scripts.tracker"].removing(tl_trees[7])
check(tl_sick_chunks() == 0, "cut by the bridge it is out of the sum too")
tl_trees[7].destroy()
F.pollution = lua.eval("{}")

# 4.
tl_heads, tl_recs, _, _ = tl_fresh((2, 0), TL_HELLO, have=tl_whole)
check(tl_heads and "same" not in tl_heads[0] and len(tl_recs) == 38, f"a copy from before the last changes is not answered `same`: {tl_heads}")
tl_now = tl_heads[-1]


def tl_back(have, change):
    """The client goes elsewhere, `change` happens, it comes back with its copy: what was said of the chunk."""
    send({"t": "sub", "c": []})
    tl_run(20)
    change()
    send({"t": "sub", "c": [[2, 0]], "h": [[have["rs"], 2, 0, have["rv"], have["n"]]]})
    msgs = tl_run(300)
    return tl_chunks(msgs, (2, 0))[0], tl_told(msgs)


def tl_sicken():
    # The cloud came and went: the air is clean again, all the copy's trees are whole.
    tl_trees[6].tree_stage_index = 4


tl_heads, tl_msgs = tl_back(tl_now, tl_sicken)
check([m.get("same") for m in tl_heads] == [tl_now["rv"]] and [tl_trees_of(m) for m in tl_msgs] == [{tl_at[6]: 15}],
      f"a whole copy, trees that sickened while away, clean air: `same`, then what changed: {tl_heads}, {tl_msgs}")
# The same after the game was closed: what the save keeps still says what a copy at the present count has.
tl_now = tl_fresh((2, 0), TL_HELLO)[0][-1]
TL_HELLO["sid"] = "trees3"
send({**TL_HELLO, "w": 0})
tl_run(30)


def tl_heal():
    tl_trees[6].tree_stage_index = 1


tl_heads, tl_msgs = tl_back(tl_now, tl_heal)
check([m.get("same") for m in tl_heads] == [tl_now["rv"]] and [(m["b"], m["l"]) for m in tl_msgs] == [(1, [])],
      f"after a new start: the copy says bare, the tree is whole: {tl_heads}, {tl_msgs}")
tl_heads, tl_msgs = tl_back(dict(tl_now, rv=int(g.package.loaded["scripts.world"].rev(1, "2,0"))), lambda: None)
check(tl_heads and "same" in tl_heads[0] and not tl_msgs, f"and nothing changed: nothing said: {tl_msgs}")
tl_job = lua.execute("""
  local looks = package.loaded["scripts.tree_looks"]
  local s = { client = { tv = true } }
  local count = 12
  local function rev() return count end
  local function bump() count = count + 1 return count end
  local late = { si = 1, k = "0,0", rev = 10, trees = { 5 } }
  looks.sending(s, late, rev, bump)
  local current = { si = 1, k = "0,0", rev = 13, trees = { 6 } }
  looks.sending(s, current, rev, bump)
  return late.rev, current.rev
""")
check(tuple(tl_job) == (10, 14), f"a chunk whose count rose while it was read keeps the count it began with, else it takes the new one: {tl_job}")

# 5.
lua.execute("F.surface.is_chunk_generated = function() return true end")
tl_square = [[x, y] for x in range(-2, 9) for y in range(-2, 9)]
send({"t": "sub", "c": tl_square})
tl_run(400)
tl_last = tuple(int(v) for v in list(g.storage.f3d.order.values())[-1].split(","))
tl_wood = [spawn("tree-01", c[0] * 32 + 20.5, c[1] * 32 + 20.5) for c in tl_square]
tl_run(900)
tl_rested()
F.pollution = lua.eval('{["%d,%d"] = 90}' % tl_last)
tl_wood[tl_square.index(list(tl_last))].tree_stage_index = 4
tl_msgs = tl_told(tl_run(600), tl_last)
check(len(tl_square) == 121 and [list(tl_trees_of(m).values()) for m in tl_msgs] == [[15]],
      f"a wood past the nearest 81 chunks follows its pollution too: {tl_last}, {tl_msgs}")
while g.storage.f3d.tree_far is None:
    tl_run(1)
tl_cursor = g.storage.f3d.tree_far
tl_next = lua.eval("function(t, k) return (next(t, k)) end")(g.storage.f3d.subs, tl_cursor)
send({"t": "sub", "c": [c for c in tl_square if f"{c[0]},{c[1]}" != tl_cursor]})
check(tl_cursor and g.storage.f3d.tree_far == tl_next, f"the round goes on when its chunk leaves the square: {tl_cursor} -> {g.storage.f3d.tree_far}, not from the start")
send({"t": "sub", "c": tl_square})
tl_run(120)
# Fire: the chunk is left while it burns (the client sees to it), and told whole when it is out.
F.pollution = lua.eval('{["2,0"] = 80}')
send({"t": "focus", "x": fixed(74.5), "y": fixed(6.5), "r": 32})
tl_run(120)
tl_fire = spawn("fire-flame-on-tree", 64.5 + 10, 0.5)
tl_run(60)
tl_trees[10].tree_stage_index = 3
tl_rested()
tl_msgs = tl_told(tl_run(500))
check(not tl_msgs, f"nothing said while it burns: {tl_msgs}")
tl_fire.destroy()
tl_msgs = tl_told(tl_run(600))
check([(m["b"], tl_trees_of(m)) for m in tl_msgs] == [(255, {tl_at[10]: 10})], f"once it is out all its bands, with the leaves the game has left it: {tl_msgs}")
tl_fire = spawn("fire-flame-on-tree", 64.5 + 11, 0.5)
tl_run(400)
tl_fire.destroy()
tl_msgs = tl_told(tl_run(600))
check([m["b"] for m in tl_msgs] == [255], f"also when nothing changed: the client's own reckoning ends with it: {tl_msgs}")
# Every wood sickens at once: how many messages at most.
F.pollution = lua.table_from({f"{c[0]},{c[1]}": 80 for c in tl_square})
for tl_t in tl_wood:
    tl_t.tree_stage_index = 2
tl_rested()
tl_n = sum(1 for m in tl_run(1200) if m["t"] == "tv")
check(4 <= tl_n <= 11, f"121 sick woods: a message every two seconds at most: {tl_n} in 20 s")


# A chunk whose trees are read over and over, at the usual rate and at the slowest.
def tl_looks():
    F.finds = lua.table_from({})
    for tl_i in range(96):
        if tl_i % 6 == 0:
            tl_rested()
        g.storage.f3d.tree_next = None  # (the pause after a message: not what is measured here)
        tl_run(5)
    return int(F.finds["tree"] or 0)


tl_run(120)
tl_quick = tl_looks()
send({"t": "rate", "l": 3})
tl_run(200)  # (rate.lua: the old pace goes on beside the new one for a moment)
tl_slow = tl_looks()
send({"t": "rate", "l": 0})
check(tl_quick > 0 and tl_slow <= tl_quick / 2, f"slowed down with the rest: {tl_quick} searches in 8 s, {tl_slow} at the slowest rate")
