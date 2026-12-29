# Bridge test slice 91_big_copy.py
# A copy or cut of any size reaches the client. `clip` was one message: from about 3,000 buildings on it was over
# UDP's 65,507 bytes and never sent, while a cut took the buildings down all the same, and a client that had copied
# something before drew that and built the big one. Now it comes in parts (a client whose hello says `clp`), each
# with the copy's number; a client that can't join them gets an empty clipboard and nothing is taken down.

BC_SIDE = 64  # 4,096 chests: over 80 KB of `clip`


def bc_hello(clp):
    global bc_joins
    bc_joins = clp
    send({"t": "hello", "v": 1, "sid": "bc", "w": 1, **({"clp": 1} if clp else {})})


def bc_area(x1, y1, x2, y2):
    return {"x1": fixed(bc_x + x1), "y1": fixed(bc_y + y1), "x2": fixed(bc_x + x2), "y2": fixed(bc_y + y2)}


def bc_said(msgs):
    return [m["text"] for m in of_type(msgs, "msg")]


def bc_made():
    """Until a big copy is made (area_jobs.lua: a slice at a time), then some ticks for what it sends."""
    n = 0
    while g.storage.f3d.area_jobs and len(g.storage.f3d.area_jobs) and n < 3000:
        tick(1)
        n += 1
        if n % 60 == 0:
            bc_hello(bc_joins)
    tick(8)


def bc_marked():
    return sum(1 for _ in F.decon_marks.items())


def bc_joined(clips):
    return [tuple(r[:4]) for m in clips for r in m["l"]]


def bc_whole(clips, q):
    """The parts of one copy: 1..n in order, all with its number, every one well under a datagram."""
    return (len(clips) > 1 and [m.get("part") for m in clips] == list(range(1, len(clips) + 1))
            and all(m.get("parts") == len(clips) and m.get("q") == q for m in clips)
            and all(len(json.dumps(m, separators=(",", ":"))) < 25000 for m in clips))


fresh_world()
bc_hello(True)
tick(4)
take()
bc_me = g.storage.f3d.puppet
bc_x, bc_y = math.floor(bc_me.position.x) + 40, math.floor(bc_me.position.y) + 40
bc_tr = lua.eval('package.loaded["scripts.transport"]')
bc_lost = bc_tr.too_big or 0
for bc_i in range(BC_SIDE):
    for bc_j in range(BC_SIDE):
        spawn("wooden-chest", bc_x + bc_i + 0.5, bc_y + bc_j + 0.5, force="player")
spawn("lab", bc_x - 5.5, bc_y + 1.5, force="player")
tick(4)
take()
for bc_cx in range(bc_x // 32 - 2, bc_x // 32 + 4):  # (somebody sees it: a copy leaves out what lies in the fog)
    for bc_cy in range(bc_y // 32 - 2, bc_y // 32 + 4):
        F.charted[f"{bc_cx},{bc_cy}"] = True
        F.visible[f"player 1,{bc_cx},{bc_cy}"] = True
BC_BIG, BC_SMALL = bc_area(0, 0, BC_SIDE, BC_SIDE), bc_area(-8, 0, -4, 3)

# A small copy is one message as ever, with its number.
send({"t": "copy", **BC_SMALL, "cut": 0, "bp": 0, "q": 11})
tick(2)
bc_small = of_type(take(), "clip")
check(len(bc_small) == 1 and "part" not in bc_small[0] and bc_small[0].get("q") == 11 and len(bc_small[0]["l"]) == 1,
      f"big copy: a small one comes whole, with its number: {bc_small}")

# The big one, copied: every chest once, round the middle of the area.
send({"t": "copy", **BC_BIG, "cut": 0, "bp": 0, "q": 12})
bc_made()
bc_clips = of_type(take(), "clip")
bc_rows = bc_joined(bc_clips)
bc_same = sorted(bc_rows)  # (made in slices of the area, sent again as the game's blueprint lists them)
bc_half = BC_SIDE * 128
check(bc_whole(bc_clips, 12) and (bc_tr.too_big or 0) == bc_lost,
      f"big copy: 4,096 buildings come in parts, none over the limit: {[(m.get('part'), m.get('parts'), len(m['l'])) for m in bc_clips]}")
check(len(bc_rows) == BC_SIDE ** 2 and {r[1:] for r in bc_rows} == {(i * 256 + 128 - bc_half, j * 256 + 128 - bc_half, 0)
                                                                   for i in range(BC_SIDE) for j in range(BC_SIDE)},
      f"big copy: the parts hold every building once, at its place from the middle: {len(bc_rows)}")

# Asked for again (a part got lost for good): all of it, naming the request too. And a step through the history
# and back, each with its own number.
send({"t": "clip_get", "q": 12})
tick(8)
bc_again = of_type(take(), "clip")
check(bc_whole(bc_again, 12) and all(m.get("g") == 12 for m in bc_again) and sorted(bc_joined(bc_again)) == bc_same,
      f"big copy: clip_get brings it whole again: {[(m.get('part'), m.get('g')) for m in bc_again]}")
send({"t": "clip_cycle", "s": -1, "q": 13})
tick(4)
bc_back = of_type(take(), "clip")
send({"t": "clip_cycle", "s": 1, "q": 14})
tick(8)
bc_fwd = of_type(take(), "clip")
check(len(bc_back) == 1 and bc_back[0].get("q") == 13 and len(bc_back[0]["l"]) == 1 and bc_whole(bc_fwd, 14) and sorted(bc_joined(bc_fwd)) == bc_same,
      f"big copy: the history steps to it in parts: {bc_back} {len(bc_fwd)}")
# A copy the game never got: the answer names the one it has.
send({"t": "clip_get", "q": 99})
tick(8)
bc_other = of_type(take(), "clip")
check(bc_whole(bc_other, 14) and all(m.get("g") == 99 for m in bc_other), "big copy: clip_get for a copy that never came says which one it is")

# A new handshake sends it in parts as well.
tick(200)
take()
send({"t": "resync", "full": 1})
tick(60)
bc_join = of_type(take(), "clip")
check(bc_whole(bc_join, 14) and sorted(bc_joined(bc_join)) == bc_same, f"big copy: a join gets the kept copy: {len(bc_join)} parts")

# An older client can't join parts: an empty clipboard rather than the copy before it, it is told, and nothing is
# taken down.
bc_hello(False)
tick(2)
take()
check(bc_marked() == 0, "big copy: nothing marked so far")
send({"t": "copy", **BC_SMALL, "cut": 0, "bp": 0})
tick(2)
bc_old = of_type(take(), "clip")
check(len(bc_old) == 1 and "q" not in bc_old[0] and len(bc_old[0]["l"]) == 1, f"big copy: an older client's small copy is as before: {bc_old}")
send({"t": "copy", **BC_BIG, "cut": 1, "bp": 0})
bc_made()
bc_msgs = take()
bc_old = of_type(bc_msgs, "clip")
check(bc_old and all(len(m["l"]) == 0 and "part" not in m for m in bc_old) and any("too big" in t for t in bc_said(bc_msgs)),
      f"big copy: an older client gets an empty clipboard and the reason: {[len(m['l']) for m in bc_old]} {bc_said(bc_msgs)}")
check(bc_marked() == 0 and any("Nothing was cut" in t for t in bc_said(bc_msgs)) and (bc_tr.too_big or 0) == bc_lost,
      f"big copy: a cut an older client couldn't paste takes nothing down: {bc_marked()} marked")
# One that fits a datagram whole, though not a part, still reaches it.
send({"t": "copy", **bc_area(0, 0, BC_SIDE, 32), "cut": 0, "bp": 0})
bc_made()
bc_old = [m for m in of_type(take(), "clip") if m["l"]]  # (an empty one first: the old copy is gone at once)
check(len(bc_old) == 1 and len(bc_old[0]["l"]) == BC_SIDE * 32, f"big copy: 2,048 buildings go whole to an older client: {[len(m['l']) for m in bc_old]}")

# A cut of what the client has no entity for (a floor alone) takes nothing down either.
bc_hello(True)
tick(2)
take()
lua.execute("""
local reg = package.loaded["scripts.registry"]
F.reg_id = reg.entity_id
reg.entity_id = function(name) return name == "lab" and 0 or F.reg_id(name) end
""")
send({"t": "copy", **BC_SMALL, "cut": 1, "bp": 0, "q": 20})
tick(4)
lua.execute('package.loaded["scripts.registry"].entity_id = F.reg_id')
bc_msgs = take()
check(bc_marked() == 0 and any("can't paste a floor alone" in t for t in bc_said(bc_msgs)) and [m["l"] for m in of_type(bc_msgs, "clip")] in ([[]], [{}]),
      f"big copy: a cut the client can't paste takes nothing down: {bc_marked()} marked, {bc_said(bc_msgs)}")

# The big cut: all parts, every building marked, and the paste builds the whole of it.
send({"t": "copy", **BC_BIG, "cut": 1, "bp": 0, "q": 21})
bc_made()
bc_cut = of_type(take(), "clip")
check(bc_whole(bc_cut, 21) and bc_joined(bc_cut) == bc_rows and bc_marked() == BC_SIDE ** 2 and (bc_tr.too_big or 0) == bc_lost,
      f"big copy: a big cut arrives whole and marks its buildings: {len(bc_joined(bc_cut))} sent, {bc_marked()} marked")


# A paste names the copy the client draws (`q`, 0: one without a number). Another one than the clipboard's (a step
# through the history was lost, or came late) builds nothing, and the client gets the clipboard's.
def bc_paste(**more):
    F.last_built = None
    send({"t": "paste", "x": fixed(bc_x - 20.5), "y": fixed(bc_y + 20.5), "d": 0, **more})
    tick(2)
    msgs = take()
    return [b.name for b in (F.last_built or {}).values()], of_type(msgs, "clip"), bc_said(msgs)


for bc_cx in range(bc_x // 32 - 2, bc_x // 32 + 3):
    for bc_cy in range(bc_y // 32 - 2, bc_y // 32 + 3):
        F.charted[f"{bc_cx},{bc_cy}"] = True
send({"t": "copy", **BC_SMALL, "cut": 0, "bp": 0, "q": 30})
tick(2)
take()
bc_built, bc_clips, bc_why = bc_paste(q=29)
check(bc_built == [] and len(bc_clips) == 1 and bc_clips[0].get("q") == 30 and bc_clips[0].get("g") == 29 and len(bc_clips[0]["l"]) == 1
      and any("clipboard has changed" in t for t in bc_why), f"big copy: a paste of another copy builds nothing and brings the game's: {bc_built} {bc_clips} {bc_why}")
bc_built, bc_clips, bc_why = bc_paste(q=0)
check(bc_built == [] and len(bc_clips) == 1 and bc_clips[0].get("q") == 30, f"big copy: so does one of a copy without a number: {bc_built} {bc_clips}")
bc_built, bc_clips, bc_why = bc_paste(q=30)
check(bc_built == ["lab"] and bc_clips == [], f"big copy: a paste of the clipboard's copy builds it: {bc_built} {bc_clips} {bc_why}")
bc_built, bc_clips, bc_why = bc_paste()
check(bc_built == ["lab"] and bc_clips == [], f"big copy: an older client's paste (no number) is as before: {bc_built} {bc_clips} {bc_why}")

# A numbered step that changes nothing (the history is off) is answered: the client's clicks wait for it.
g.storage.f3d_perf = lua.table_from({"clip_history": False})
send({"t": "clip_cycle", "s": 1, "q": 31})
tick(2)
bc_clips = of_type(take(), "clip")
g.storage.f3d_perf = None
check(len(bc_clips) == 1 and bc_clips[0].get("g") == 31 and bc_clips[0].get("q") == 30, f"big copy: a step without a history is answered with the clipboard: {bc_clips}")

# A save without a clipboard says so in the handshake: the client may still draw another save's copy.
fresh_world()
bc_hello(True)
tick(60)
bc_clips = of_type(take(), "clip")
check(len(bc_clips) == 1 and len(bc_clips[0]["l"]) == 0 and "q" not in bc_clips[0], f"big copy: a handshake without a clipboard sends an empty one: {bc_clips}")
