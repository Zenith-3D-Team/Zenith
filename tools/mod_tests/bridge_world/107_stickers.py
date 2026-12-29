# Bridge test slice 107_stickers.py
# `sk` (stickers.lua): what sticks to creatures near the focus, one area search for all of them.

fresh_world()


def sk_hear(n):
    """Every `sk` said over n ticks, as lists of (unit, sticker's name, ticks left)."""
    got = []
    for _ in range(n):
        alive(1)
        for m in of_type(take(), "sk"):
            names = m.get("n")
            l = list(m["l"]) if m["l"] else []
            got.append([(u, names[s - 1] if names else s, left) for u, s, left in zip(l[::3], l[1::3], l[2::3])])
    return got


def sk_perf(value):
    F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": f"stickers {value}"}))


sk_biter = spawn("small-biter", 6.0, 6.0, force="enemy")
say(sk=1, skn=1)
send({"t": "focus", "x": 0, "y": 0, "r": 48})
got = sk_hear(200)
check(got == [], f"stickers: nothing is sent while nothing is stuck: {got}")

sk_fire = spawn("fire-sticker", 6.0, 6.0, target=sk_biter, time_to_live=900)
got = sk_hear(120)
check(got and all(m == [(sk_biter.unit_number, "fire-sticker", 900)] for m in got),
      f"stickers: a burning biter is in sk: {got}")
check(4 <= len(got) <= 9, f"stickers: up to four times a second while there are any: {len(got)} in 120")

# Gone: one empty list, then nothing.
sk_fire.destroy()
got = sk_hear(300)
check(got == [[]], f"stickers: it leaves when the sticker ends, with one empty list: {got}")

# Switched off: none. On again: said.
sk_fire = spawn("fire-sticker", 6.0, 6.0, target=sk_biter, time_to_live=900)
sk_perf("off")
got = sk_hear(120)
check(got == [], f"stickers: /f3d-perf stickers off sends none: {got}")
sk_perf("default")
got = sk_hear(120)
check(bool(got), f"stickers: on again: {got}")

# A client that doesn't ask is told nothing.
say(sid="s2")
send({"t": "focus", "x": 0, "y": 0, "r": 48})
got = sk_hear(120)
check(got == [], f"stickers: none for a client that doesn't ask for `sk`: {got}")
