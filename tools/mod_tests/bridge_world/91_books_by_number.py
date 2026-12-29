# Bridge test slice 91_books_by_number.py
# An open blueprint, book or planner window saves and deletes by the item's own number (`no`,
# LuaItemStack.item_number), never by a bare slot number: sorting closes gaps while the window is open, and the
# edited book went over another one (or Delete destroyed the wrong one). With the item gone nothing is written and
# the client hears of it (it keeps the edit as a copy); a new selection goes into a new blueprint. A client without `no` works as before.

fresh_world()

send({"t": "hello", "v": 1, "sid": "bn", "w": 1})
tick(30)
take()
bn_main = g.storage.f3d.puppet.get_main_inventory()
bn_size = lua.eval("function(inv) return #inv end")(bn_main)


def bn_reset():
    """Belts in slot 1, book A in slot 2, book B in slot 3."""
    for i in range(1, bn_size + 1):
        bn_main[i].clear()
    bn_main[1].set_stack(lua.table_from({"name": "transport-belt", "count": 5}))
    bn_main[2].import_stack("0FAKE|blueprint-book|A|")
    bn_main[3].import_stack("0FAKE|blueprint-book|B|")
    tick(2)
    take()


def bn_books():
    return {i: bn_main[i].label for i in range(1, bn_size + 1)
            if bn_main[i].valid_for_read and bn_main[i].name in ("blueprint", "blueprint-book")}


def bn_ask(msg, kinds=("bp", "bp_ok")):
    send(msg)
    tick(2)
    return [m for m in take() if m["t"] in kinds and m.get("q") == msg.get("q")]


def bn_open(slot, q):
    return bn_ask({"t": "bp_get", "q": q, "i": slot})[0].get("no", 0)


def bn_gap():
    """The belts run out, and auto-sort closes the gap: A is in slot 1, B in 2."""
    bn_main[1].clear()
    send({"t": "sort", "inv": "main"})
    tick(2)
    take()


# 1. The edited book follows its item through the sort.
bn_reset()
no_a = bn_open(2, 1)
no_b = bn_open(3, 2)
check(no_a > 0 and no_b > 0 and no_a != no_b, f"bp carries the item's own number: {no_a}, {no_b}")
bn_gap()
check(bn_books() == {1: "A", 2: "B"}, f"(the sort moved both books up: {bn_books()})")
ok = bn_ask({"t": "bp_set", "q": 3, "i": 2, "no": no_a, "s": "0FAKE|blueprint-book|A edited|"})
check(bn_books() == {1: "A edited", 2: "B"} and len(ok) == 1 and ok[0]["t"] == "bp_ok" and ok[0]["i"] == 1 and ok[0].get("no", 0) > 0,
      f"bp_set with no: the edit goes into that book where it is now, the other book is untouched: {bn_books()} {ok}")

# 2. Written again at once, with the number from before the first write (the client hadn't heard of the new one).
ok = bn_ask({"t": "bp_set", "q": 4, "i": 2, "no": no_a, "s": "0FAKE|blueprint-book|A twice|"})
ok += bn_ask({"t": "bp_set", "q": 5, "i": 2, "no": no_a, "s": "0FAKE|blueprint-book|A thrice|"})
check(bn_books() == {1: "A thrice", 2: "B"} and [m["t"] for m in ok] == ["bp_ok", "bp_ok"],
      f"and so do the next ones, though a stack written anew has a new number: {bn_books()} {ok}")

# 3. Delete: only that book.
bn_reset()
no_a = bn_open(2, 6)
bn_gap()
send({"t": "bp_del", "i": 2, "no": no_a})
tick(2)
check(bn_books() == {2: "B"}, f"bp_del with no destroys that book, not the one now in its old slot: {bn_books()}")
take()
send({"t": "bp_del", "i": 2, "no": no_a})
tick(2)
said = [m["text"] for m in of_type(take(), "msg")]
check(bn_books() == {2: "B"} and any("any more" in s for s in said), f"with the book gone nothing is destroyed, and it is said: {bn_books()} {said}")

# 4. The book is gone: nothing is written over, and the client is told.
no = bn_ask({"t": "bp_set", "q": 7, "i": 2, "no": no_a, "s": "0FAKE|blueprint-book|A edited|"})
check(bn_books() == {2: "B"} and len(no) == 1 and no[0]["t"] == "bp" and no[0]["s"] == "" and "any more" in no[0].get("err", ""),
      f"bp_set for a book that is gone writes nothing and answers with err: {bn_books()} {no}")

# 5. Select new contents: into the blueprint of that number.
bn_reset()
bn_main[2].import_stack("0FAKE|blueprint|A|transport-belt")
bn_main[3].import_stack("0FAKE|blueprint|B|transport-belt")
no_a = bn_open(2, 8)
bn_gap()
spawn("wooden-chest", 3.5, 0.5, force="player")
area = {"x1": 0, "y1": -512, "x2": 1280, "y2": 512}
fresh = bn_ask({"t": "copy", "q": 0, "cut": 0, "bp": 1, "to": 2, "no": no_a, **area}, ("bp_ok",))
kept = bn_main[2].export_stack()
check(kept == "0FAKE|blueprint|B|transport-belt" and "wooden-chest" in bn_main[1].export_stack() and bn_main[1].label == "A"
      and fresh and fresh[0]["i"] == 1,
      f"copy with to and no: the new contents go into that blueprint: {bn_main[1].export_stack()} / {kept} {fresh}")
bn_main[1].clear()
before = bn_main[2].export_stack()
send({"t": "copy", "cut": 0, "bp": 1, "to": 2, "no": no_a, **area})
tick(2)
said = take()
fresh, words = of_type(said, "bp_ok"), [m["text"] for m in of_type(said, "msg")]
check(bn_main[2].export_stack() == before and [(m["i"], m.get("new")) for m in fresh] == [(1, 1)]
      and "wooden-chest" in bn_main[1].export_stack() and any("any more" in w for w in words),
      f"with it gone the selection is kept in a new blueprint, the other one is untouched: {bn_books()} {fresh} {words}")
for i in range(1, bn_size + 1):
    if not bn_main[i].valid_for_read:
        bn_main[i].set_stack(lua.table_from({"name": "transport-belt", "count": 1}))
bn_main[1].set_stack(lua.table_from({"name": "transport-belt", "count": 1}))
send({"t": "copy", "cut": 0, "bp": 1, "to": 2, "no": no_a, **area})
tick(2)
said = take()
check(bn_main[2].export_stack() == before and not of_type(said, "bp_ok") and any("full" in m["text"] for m in of_type(said, "msg")),
      f"and only with no free slot nothing is made: {of_type(said, 'msg')}")

# 6. A client from before `no`: the slot it names, and no new answers.
bn_reset()
ok = bn_ask({"t": "bp_set", "q": 9, "i": 3, "s": "0FAKE|blueprint-book|B edited|"})
quiet = bn_ask({"t": "bp_set", "q": 10, "i": 1, "s": "0FAKE|blueprint-book|C|"})
check(bn_books() == {2: "A", 3: "B edited"} and [m["t"] for m in ok] == ["bp_ok"] and quiet == [],
      f"without no the slot is written as before, and a refused string isn't answered: {bn_books()} {ok} {quiet}")
send({"t": "bp_del", "i": 3})
tick(2)
take()
check(bn_books() == {2: "A"}, f"bp_del without no: the slot named: {bn_books()}")

# 7. A new item (a book's page taken out): `no` 0. With no free slot the client hears of it, and keeps the page in the book.
bn_reset()
ok = bn_ask({"t": "bp_set", "q": 11, "i": 0, "no": 0, "s": "0FAKE|blueprint|Page|transport-belt"})
check(ok and ok[0]["t"] == "bp_ok" and bn_books().get(ok[0]["i"]) == "Page", f"bp_set 0 puts a new blueprint in a free slot: {ok} {bn_books()}")
for i in range(1, bn_size + 1):
    if not bn_main[i].valid_for_read:
        bn_main[i].set_stack(lua.table_from({"name": "transport-belt", "count": 1}))
full = bn_ask({"t": "bp_set", "q": 12, "i": 0, "no": 0, "s": "0FAKE|blueprint|Page 2|transport-belt"})
check(len(full) == 1 and full[0]["t"] == "bp" and full[0].get("err") and "Page 2" not in bn_books().values(),
      f"and with none free answers with err: {full}")
