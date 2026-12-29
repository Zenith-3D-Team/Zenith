# Bridge test slice 95_big_books.py
# A long exchange string on its way from the client (`bp_set` in parts with `a`): the bridge says which part is the
# first missing (`bp_up`), so the client sends no more than Factorio's socket holds (256 KB between two ticks) and
# sends lost parts again. What comes twice is written once and answered again; a refusal is answered; a client without
# `a` (0.3.3) hears what it always did.

fresh_world()

send({"t": "hello", "v": 1, "sid": "bb", "w": 1})
tick(30)
bb_quals = of_type(take(), "quals")
check(bb_quals and bb_quals[-1].get("up") == 1, f"big books: quals says that uploads are answered: {bb_quals[-1:]}")
bb_main = g.storage.f3d.puppet.get_main_inventory()
bb_size = lua.eval("function(inv) return #inv end")(bb_main)
PART = 8000


def bb_ask(*msgs):
    """The answers of the kinds a planner command gets."""
    for m in msgs:
        problems = protocol.client_problems(m)
        check(not problems, f"big books: {problems}")
        send(m)
    tick(2)
    return [m for m in take() if m["t"] in ("bp", "bp_ok", "bp_up")]


def bb_upload(q, upload, data, slot, **more):
    parts = [data[k:k + PART] for k in range(0, len(data), PART)]
    return [{"t": "bp_set", "q": q, "i": slot, "id": upload, "part": k + 1, "parts": len(parts), "d": d, **more} for k, d in enumerate(parts)]


def bb_books():
    return [bb_main[i].label for i in range(1, bb_size + 1) if bb_main[i].valid_for_read and bb_main[i].name == "blueprint-book"]


def bb_clear():
    for i in range(1, bb_size + 1):
        bb_main[i].clear()


# 1. 640 KB, as the client sends it: 8 parts ahead of what has arrived; parts 11 and 12 are lost on the way.
bb_clear()
label = "".join(str(k % 10) for k in range(640000))
parts = bb_upload(1, 1000, f"0FAKE|blueprint-book|{label}|", 3, a=1, no=0)
have, sent_to, most, lost, answers = 0, 0, 0, {11, 12}, []
for _ in range(200):
    to = min(len(parts), have + 8)
    out = parts[sent_to:to] if to > sent_to else parts[have:to]  # nothing new to send: the missing ones again
    sent_to = max(sent_to, to)
    most = max(most, sum(len(m["d"]) for m in out))
    got = bb_ask(*[m for m in out if m["part"] not in lost])
    lost -= {m["part"] for m in out}
    have = max([have] + [m["w"] - 1 for m in got if m["t"] == "bp_up"])
    answers += [m for m in got if m["t"] != "bp_up"]
    if answers:
        break
check(len(answers) == 1 and answers[0]["t"] == "bp_ok" and answers[0]["i"] == 3 and answers[0]["q"] == 1 and bb_books() == [label],
      f"big books: a book of 640 KB arrives whole, lost parts sent again: {answers} {[len(b) for b in bb_books()]}")
check(most <= 8 * PART, f"big books: never more than 64 KB at a time: {most}")

# 2. How often it is said: every fourth part, and at once for one out of turn or come twice.
parts = bb_upload(2, 1001, "0FAKE|blueprint-book|" + "x" * (PART * 9) + "|", 4, a=1)
got = bb_ask(*parts[:4])
check([(m["id"], m["w"]) for m in got] == [(1001, 5)], f"big books: one bp_up for four parts: {got}")
got = bb_ask(parts[6]) + bb_ask(parts[0])
check([m["w"] for m in got] == [5, 5], f"big books: a part too early or again: the first missing is still 5: {got}")

# 3. The last part comes twice, for a new item: one book, answered twice.
bb_clear()
parts = bb_upload(3, 1002, "0FAKE|blueprint-book|" + "y" * (PART + 10) + "|", 0, a=1, no=0)
got = bb_ask(*parts) + bb_ask(*parts)
oks = [m for m in got if m["t"] == "bp_ok"]
check(len(bb_books()) == 1 and len(oks) == 2 and {(m["q"], m["i"], m.get("no")) for m in oks} == {(3, oks[0]["i"], oks[0].get("no"))},
      f"big books: an upload that comes twice makes one book, and is answered again: {len(bb_books())} {oks}")
one = {"t": "bp_set", "q": 4, "i": 0, "id": 1003, "a": 1, "s": "0FAKE|blueprint-book|Short|"}
got = bb_ask(one) + bb_ask(one)
check(bb_books().count("Short") == 1 and [m["t"] for m in got] == ["bp_ok", "bp_ok"], f"big books: a short one too: {bb_books().count('Short')} {got}")

# 4. A string the game refuses is answered, though the client named no item number.
got = bb_ask({"t": "bp_set", "q": 5, "i": -1, "id": 1004, "a": 1, "s": "0no blueprint"})
check(len(got) == 1 and got[0]["t"] == "bp" and got[0]["q"] == 5 and got[0].get("err"), f"big books: a refused string is answered with err: {got}")

# 5. Parts left over from an earlier string are no part of the next, also under the same id (older clients count from 1).
bb_ask(*bb_upload(6, 1, "0FAKE|blueprint-book|" + "o" * (PART * 4) + "|", 5)[:3])
got = bb_ask(*bb_upload(7, 1, "0FAKE|blueprint-book|" + "n" * (PART * 2) + "|", 5))
check([m["t"] for m in got] == ["bp_ok"] and bb_main[5].label == "n" * (PART * 2),
      f"big books: an older client's string after one that never arrived whole, and nothing new said to it: {got}")
got = bb_ask({"t": "bp_set", "q": 8, "i": -1, "s": "0no blueprint"})
check(got == [], f"big books: a client without `a` isn't told of a refusal: {got}")

# 6. A Zenith that crashed left half a string; the next one takes its place without a `bye`, and its string has the same
# id and as many parts.
bb_ask(*bb_upload(10, 1, "0FAKE|blueprint-book|" + "o" * (PART * 3) + "|", 6)[:3])
check(g.storage.f3d.bp_up is not None, "(half a string of the one that crashed)")
send({"t": "hello", "v": 1, "sid": "bb2", "w": 1})
tick(30)
take()
got = bb_ask(*bb_upload(1, 1, "0FAKE|blueprint-book|" + "n" * (PART * 3) + "|", 6))
check([m["t"] for m in got] == ["bp_ok"] and bb_main[6].label == "n" * (PART * 3),
      f"big books: a new client's string has nothing of the last one's in it: {got} {bb_main[6].label.count('o')} letters of the old")

# 7. A client that leaves takes its half string out of the save.
bb_ask(*bb_upload(9, 1005, "0FAKE|blueprint-book|" + "z" * (PART * 3) + "|", 5, a=1)[:2])
check(g.storage.f3d.bp_up is not None, "(half a string is kept while its client is there)")
send({"t": "bye"})
tick(3)
F.take_sent()
check(g.storage.f3d.bp_up is None, "big books: and dropped with it")
