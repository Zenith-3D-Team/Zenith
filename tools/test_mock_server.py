"""Drives tools/mock_server.py tick by tick over real localhost UDP and checks its messages
against the protocol, so the mock stays a faithful stand-in for the mod.

    python3 tools/test_mock_server.py
"""

import json
import math
import pathlib
import socket
import struct
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import mock_server  # noqa: E402
import mock_space  # noqa: E402
import mock_machines  # noqa: E402
import mock_vehicles  # noqa: E402
import mock_turrets  # noqa: E402
import mock_shots  # noqa: E402
import protocol  # noqa: E402

# A FAIL line can hold any character: on Windows, output to a file or pipe is in the system's code page,
# and one character it lacks stopped the run with UnicodeEncodeError.
sys.stdout.reconfigure(errors="backslashreplace")

failures = []


def check(cond, what):
    if not cond:
        failures.append(what)
        print("FAIL:", what)


# PROTOCOL.md's table of the mod's messages says the same as protocol.py: a row each, R when reliable.
for problem in protocol.doc_problems():
    check(False, problem)

game = mock_server.MockGame(seed=1, drop=0.0)
game.build_starter_base()
game.build_cliffs()
game.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
game.sock.bind(("127.0.0.1", 0))
game.sock.setblocking(False)
server = game.sock.getsockname()

client = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
client.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 8 * 1024 * 1024)
client.bind(("127.0.0.1", 0))
client.setblocking(False)

expected_r = 1


def send(msg):
    client.sendto(json.dumps(msg).encode(), server)


# As the client asks: z delta-coded bi, ih, mv; b several messages to a datagram, joined by newlines.
HELLO = {"t": "hello", "v": 1, "sid": "test", "w": 1, "z": 1, "b": 1}


def step(n=1):
    for _ in range(n):
        # The real client says hello once a second as a keep-alive.
        if game.tick % 60 == 0:
            send(HELLO)
        game.step()


def decode(msg):
    """Undoes the delta coding the hello asked for (z), in place; z stays to show it was coded."""
    l = msg["l"]
    if msg["t"] == "mv":
        prev = [0, 0, 0, 0]
        for i, rec in enumerate(l):
            l[i] = [p + d for p, d in zip(prev, rec[:4])] + rec[4:]
            prev = l[i][:4]
    else:
        width = 9 if msg["t"] == "ie" else 4
        for i in range(width, len(l)):
            l[i] += l[i - width]


batched = 0  # the most messages seen in one datagram


def take():
    global expected_r
    out = []
    while True:
        try:
            data, _ = client.recvfrom(65536)
        except BlockingIOError:
            return out
        global batched
        lines = protocol.split_datagram(data)
        batched = max(batched, len(lines))
        for msg in lines:
            for problem in protocol.problems(msg):
                check(False, f"protocol: {problem}")
            if msg.get("z") == 1:
                decode(msg)
            if "r" in msg:
                if msg["t"] == "welcome":
                    expected_r = msg["r"]
                check(msg["r"] == expected_r, f"sequence gap: got {msg['r']}, expected {expected_r}")
                expected_r = msg["r"] + 1
            out.append(msg)


def of_type(msgs, t):
    return [m for m in msgs if m["t"] == t]


# handshake
send({"t": "hello", "v": 1, "sid": "test", "w": 0})
step(3)
msgs = take()
hs_msgs = msgs
check(msgs and msgs[0]["t"] == "welcome", "welcome first")
protos = {rec[1]: rec[0] for m in of_type(msgs, "protos") for rec in m["l"]}
check("transport-belt" in protos and "tree-01" in protos, "prototype dictionary sent")
check(of_type(msgs, "ready") and of_type(msgs, "recipes"), "ready and recipes sent")
# Step 5 task 3a: the mock sends vanilla's steps' sounds after eprops, as the bridge does (validated with the rest).
steps_m = of_type(msgs, "steps")
kinds_m = [m["t"] for m in msgs]
tids = {rec[1]: rec[0] for m in of_type(msgs, "tprotos") for rec in m["l"]}
st_tiles = {r[0]: r[1] for m in steps_m for r in m.get("tl", [])}
st_s = [e for m in steps_m for e in m.get("s", [])]
check(len(steps_m) == 1 and kinds_m.index("steps") > kinds_m.index("eprops")
      and st_s[st_tiles[tids["dirt-1"]] - 1] == ["base/sound/walking/sand", 80, 9] and st_tiles[tids["lava"]] == 0
      and st_s[steps_m[0]["u"][0] - 1][0] == "core/sound/walking/transport-belt"
      and any(st_s[i - 1][0] == "base/sound/walking/plant/plant" for _, i in (r for r in steps_m[0]["dl"])),
      "the mock sends vanilla's steps' sounds after eprops: dirt-1 is sand, lava silent, the belts' metal, plants' rustle")
check(not of_type(msgs, "smk"), "a client that doesn't say `smk` gets no smoke list")
check(not protocol.problems({"t": "smk", "k": 1, "r": 1, **mock_server.SMK}) and {r[0] for r in mock_server.SMK["e"]} <= set(protos.values())
      and len(mock_server.SMK["e"]) >= 4, f"what one that says it gets is as the bridge's: {protocol.problems({'t': 'smk', 'k': 1, 'r': 1, **mock_server.SMK})}")
# Stickers' names in words, or as numbers of a list for a client that says `skn`; loads as a whole list after a resync.
check(not any(protocol.problems({"k": 1, **m}) for m in ({"t": "sk", "l": [5, "fire-sticker", 60]}, {"t": "sk", "l": [5, 1, 60], "n": ["fire-sticker"]},
                                                          {"t": "sk", "l": {}, "n": {}}, {"t": "smk", "r": 1, "ld": [], "w": [250, 2000], "all": 1}))
      and all(protocol.problems({"k": 1, **m}) for m in ({"t": "sk", "l": [5, 1, 60]}, {"t": "sk", "l": [5, 2, 60], "n": ["fire-sticker"]},
                                                         {"t": "sk", "l": [5, "fire-sticker", 60], "n": ["fire-sticker"]}, {"t": "smk", "r": 1, "w": [250, 2000], "all": 1})),
      "protocol.py: `sk` with and without its list of names, `smk` `all`")
# QOL E5: where prototypes come from (mod_owners.lua's phist), with the handshake.
ph_rows = [r for m in of_type(msgs, "phist") for r in m["l"]]
check(any(r[2] == "entity" and "assembling-machine-2" in r[3] and r[0] == "base" and r[1] == ["space-age"] for r in ph_rows),
      f"the mock sends phist with the handshake: {ph_rows}")
mod_keys = [(m["s"], m["hk"]) for m in of_type(msgs, "mshort")]
check(mod_keys and all(m == ([], []) for m in mod_keys), "mshort: sent with the handshake, empty without --mod-window")
items = {rec[0]: rec[1] for m in of_type(msgs, "iprotos") for rec in m["l"]}
check("iron-plate" in items.values(), "item dictionary sent")
check(any(rec[1:] == ["rail", "straight-rail"] for m in of_type(msgs, "iprotos") for rec in m["l"]),
      "item records name the entity an item builds when it differs (rail -> straight-rail)")
hs_slots = of_type(msgs, "slots")
check(hs_slots and len(hs_slots[0]["l"]["main"]) == 80, "the handshake sends the inventory slot by slot")
check(of_type(msgs, "qb") and of_type(msgs, "rdet") and of_type(msgs, "techs"), "and the quickbar, recipe details and technologies")

# subscribe to a 5x5 area, nearest first
center = (0, 0)
wanted = sorted(((x, y) for x in range(-2, 3) for y in range(-2, 3)), key=lambda c: c[0] ** 2 + c[1] ** 2)
send({"t": "sub", "c": [list(c) for c in wanted]})
send({"t": "focus", "x": 0, "y": 0, "r": 48})
step(40)
msgs = take()
chunks = [(m["cx"], m["cy"]) for m in of_type(msgs, "chunk")]
check(sorted(chunks) == sorted(wanted), f"every subscribed chunk arrives once ({len(chunks)} of {len(wanted)})")
check(chunks[:1] == [(0, 0)], "nearest chunk first")
ents = [rec for m in of_type(msgs, "ents") for rec in m["e"]]
check(any(r[1] == protos["assembling-machine-1"] for r in ents), "starter base is in the snapshot")
check(any(r[1] == protos["iron-ore"] for r in ents), "ore patch is in the snapshot")
lamp_recs = [r for r in ents if r[1] == protos["small-lamp"]]
unplugged_rec = next(r for r in lamp_recs if r[2] == int(-6.5 * 256) and r[3] == int(-14.5 * 256))
powered_lamps = [r for r in lamp_recs if r[0] != unplugged_rec[0]]
check(len(powered_lamps) >= 3 and all(len(r) == 6 and r[5].get("lp") in (1, 3) for r in powered_lamps),
      f"mock powered lamps carry snapshot lp hints: {powered_lamps}")
check(any(len(r) == 6 and r[5].get("lp") == 3 for r in powered_lamps)
      and any(len(r) == 6 and "lc" in r[5] for r in powered_lamps),
      f"mock lamps include always-on lp=3 and lc colour hints: {powered_lamps}")
check(len(unplugged_rec) == 5 or "lp" not in unplugged_rec[5],
      f"mock unplugged lamp omits lp hint: {unplugged_rec}")
sig_recs = [r for r in ents if r[1] in (protos["rail-signal"], protos["rail-chain-signal"])]
check(len(sig_recs) >= 2 and all(len(r) == 6 and r[5].get("sg") in (1, 2, 3, 4) for r in sig_recs),
      f"mock rail signals carry snapshot sg hints: {sig_recs}")
cliffs = {r[5]["co"] for r in ents if r[1] == protos["cliff"]}
check(len(cliffs) == 14, f"the cliffs round the plateau show every straight, outer and inner piece, the free one both ends: {sorted(cliffs)}")
check(of_type(msgs, "mv"), "movers are streamed")
check(of_type(msgs, "me"), "character state is streamed")
check(not of_type(msgs, "dec"), "no decoratives unless the hello asks (dc)")

# decoratives: dc in the hello sends the dictionary and every subscribed chunk again
HELLO["dc"] = 1
send(HELLO)
step(60)
dmsgs = take()
did = {rec[1]: rec[0] for m in of_type(dmsgs, "dprotos") for rec in m["l"]}
check("green-carpet-grass" in did and "small-rock" in did, f"decorative dictionary sent: {sorted(did)}")
dec = {}
for m in of_type(dmsgs, "dec"):
    dec.setdefault((m["cx"], m["cy"]), []).extend(m["l"])
check(set(dec) == set(wanted), f"every subscribed chunk's decoratives ({len(dec)} of {len(wanted)})")
n = sum(len(v) // 4 for v in dec.values())
check(n > 100 and all(v in did.values() for l in dec.values() for v in l[0::4]), f"decoratives on the grass, with dictionary ids ({n})")
del HELLO["dc"]
send(HELLO)
step(2)
take()

# I18: a client whose hello says lv is told the counts of chunks that leave its subscription (kept);
# offered back with them, an unchanged chunk is answered with same.
HELLO["lv"] = 1
send(HELLO)
step(2)
send({"t": "sub", "c": [list(c) for c in wanted if c != (2, 2)]})
step(2)
kept = of_type(take(), "kept")
row = kept[0]["l"] if kept else []
check(len(row) == 4 and row[:2] == [2, 2], f"a chunk leaving the subscription is told as kept: {kept}")
if len(row) == 4:
    send({"t": "sub", "c": [list(c) for c in wanted], "h": [[kept[0]["rs"], 2, 2, row[2], row[3]]]})
    step(5)
    back = [m for m in of_type(take(), "chunk") if (m["cx"], m["cy"]) == (2, 2)]
    check(len(back) == 1 and back[0].get("same") == row[2], f"and offered back with those counts it is answered with same: {back}")
del HELLO["lv"]
send(HELLO)
step(2)
take()

# items ride the starter belt south
frames = {}
for m in of_type(msgs, "bi"):
    l = m["l"]
    frames.setdefault(m["k"], {}).update({l[i]: l[i + 1:i + 4] for i in range(0, len(l), 4)})
ticks = sorted(frames)
check(len(ticks) >= 2 and frames[ticks[-1]], "belt items are streamed")
check(all(m.get("z") == 1 for m in of_type(msgs, "bi")), "delta-coded, as the hello asked (z)")
if len(ticks) >= 2:
    a, b = frames[ticks[-2]], frames[ticks[-1]]
    check(all(items.get(v[0]) for v in b.values()), "belt items use ids from the item dictionary")
    check(all(abs(v[1] - (5 * 256 + 128)) == 64 for v in b.values()), "belt items sit on the two lanes of the belt at x=5.5")
    moved = [b[u][2] - a[u][2] for u in a if u in b]
    step_y = round((ticks[-1] - ticks[-2]) * mock_server.BELT_SPEED * 256)
    check(moved and all(abs(d - step_y) <= 1 for d in moved), f"belt items keep their ids and move south at belt speed: {moved[:3]}")

# bl: lanes that don't change are held (not sent) once settled; ln groups each part's items by lane.
HELLO["bl"] = 1
send(HELLO)
step(13)
take()
belt_speed = mock_server.BELT_SPEED
mock_server.BELT_SPEED = 0  # the belt backs up
step(24)
settling = of_type(take(), "bi")
step(24)
holding = of_type(take(), "bi")
check(settling and all("ln" in m for m in settling) and any(m["l"] for m in settling),
      f"bl: every bi part says which lane its items came from (ln), and changed lanes are sent: {[len(m['l']) for m in settling]}")
# (Every lane is still read in full every 16 updates: a few lanes come again now and then.)
check(holding and sum(len(m["l"]) for m in holding) * 4 <= sum(len(m["l"]) for m in settling)
      and all(m.get("dl", []) == [] for m in holding),
      f"bl: a stopped belt's lanes are held: few items sent, none dropped: {[(len(m['l']), m.get('dl')) for m in holding]}")
mock_server.BELT_SPEED = belt_speed
step(13)
moving = of_type(take(), "bi")
check(any(m["l"] for m in moving), "bl: when the belt moves again its lanes are sent again")

# bs: a client that simulates belts gets bs instead of bi: every lane in the square with its meta
# (lm) and items (sl) when it comes in, then sl only where the items on a lane are others, drift
# checks (pc) for the rest, bre answered with lm and sl.
game.build_belt_field(2, 3, x0=8, y0=14)
field_keys = {game.lane_key(b.x + dx, b.y) for column in game.belt_field for b in column for dx in (-0.25, 0.25)}
HELLO["bs"] = 1
send(HELLO)
step(13)
smsgs = take()
bs = of_type(smsgs, "bs")
lm = {m["lm"][i]: m["lm"][i + 1:i + 12] for m in bs for i in range(0, len(m.get("lm", [])), 12)}


def sl_keys(msgs):
    out = set()
    for m in msgs:
        sl, i = m.get("sl", []), 0
        while i < len(sl):
            out.add(sl[i])
            i += 3 + sl[i + 2] * 4
    return out


loads = sorted({m["k"]: m.get("ld") for m in bs}.items())
check(len(loads) >= 2 and loads[0][1] == 1 and loads[-1][1] is None and min(m["fr"] for m in bs if m.get("ld")) < 24,
      f"bs ld: the first load goes over updates, ld 1 and a smaller fr meanwhile, then stops: {loads}")
check(not of_type(smsgs, "bi") and field_keys <= set(lm) and field_keys <= sl_keys(bs),
      f"bs: the first load sends every lane's lm and sl, and no bi: {len(set(lm) & field_keys)} of {len(field_keys)}")
check(all(v[0] == 1 and v[1] == 256 and v[2] == round(mock_server.BELT_SPEED * 256) and v[4] - v[8] == 256 for v in lm.values()),
      f"bs lm: straight lanes a tile long running south at belt speed: {list(lm.values())[:2]}")
pcs, later = set(), []
for _ in range(34):
    step(6)
    later += of_type(take(), "bs")
pcs = {m["pc"][i] for m in later for i in range(0, len(m.get("pc", [])), 5)}
lm_again = set().union(*({m["lm"][i] for i in range(0, len(m.get("lm", [])), 12)} for m in later))
check(not lm_again & field_keys and all(not m.get("pc") or len(m["pc"]) % 5 == 0 for m in later),
      f"bs: no lane's meta again while it stays in the square ({len(pcs)} drift checks): {sorted(lm_again & field_keys)}")
key = sorted(field_keys)[0]
send({"t": "bre", "l": [key]})
step(7)
again = of_type(take(), "bs")
check(key in {m["lm"][i] for m in again for i in range(0, len(m.get("lm", [])), 12)} and key in sl_keys(again),
      f"bs bre: the lane comes again with lm and sl")
# lg (hello lg, belt_sim_group.lua's twin): the lane groups, each half of a column one group, south (its front) first;
# sent once, and again only when one changes.
HELLO["lg"] = 1
send(HELLO)
step(13)
lgm = of_type(take(), "bs")
grp = {}
for m in lgm:
    lg, i = m.get("lg", []), 0
    while i < len(lg):
        grp[lg[i]] = lg[i + 3:i + 3 + lg[i + 2]]
        i += 3 + lg[i + 2]
grouped = [k for keys in grp.values() for k in keys]
check(field_keys <= set(grouped) and len(grouped) == len(set(grouped))
      and all(keys[0] == gid and all(a // 8 % 65536 == b // 8 % 65536 + 1 for a, b in zip(keys, keys[1:])) for gid, keys in grp.items()),
      f"bs lg: every lane in one group, a column's half front (south) first: {list(grp.items())[:2]}")
step(13)
check(not any(m.get("lg") for m in of_type(take(), "bs")), "bs lg: not sent again while the groups stay as they are")
# gs (hello gs, belt_sim_group_sum.lua's twin): each group's full summary once a beat (300 ticks), staggered by its
# id (a short look: the checks after this one go by the mock's clock).
HELLO["gs"] = 1
send(HELLO)
step(150)
gsr = [r for m in of_type(take(), "bs") for r in zip(*[iter(m.get("gs", []))] * 6)]
check(gsr and {r[0] for r in gsr} <= set(grp) and all(r[2] >= 0 for r in gsr) and len({r[1] for r in gsr}) > 1
      and len({r[0] for r in gsr}) == len(gsr) and len(gsr) < len(grp),
      f"bs gs: full summaries of some groups, each once, over several ticks: {len(gsr)} of {len(grp)} {gsr[:1]}")
# gr (hello gr, belt_sim_group_read.lua's twin): a gre answered with the group's every lane, read on one tick.
HELLO["gr"] = 1
send(HELLO)
g0 = sorted(grp)[0]
send({"t": "gre", "l": [g0]})
step(13)
grr = [m.get("gr", []) for m in of_type(take(), "bs") if m.get("gr")]
flat = [v for r in grr for v in r]
recs, i = [], 0
while i + 6 <= len(flat):
    recs.append(flat[i:i + 6])
    i += 6 + 4 * flat[i + 5]
check(recs and {r[0] for r in recs} == {g0} and len({r[1] for r in recs}) == 1 and [r[4] for r in recs] == list(grp[g0])
      and all(r[2] == len(grp[g0]) for r in recs) and [r[3] for r in recs] == list(range(len(grp[g0]))),
      f"bs gr: the group asked for, every lane on one tick, front first: {recs[:3]}")
HELLO.pop("gr")
HELLO.pop("gs")
HELLO.pop("lg")
# ew: a column running out of the square's south edge (bfar n 6 round the focus): the lane on the
# last belt inside leads out (lm next -1), and while its items only move on alike its new front
# comes as ew (protocol.py checks each; the starter belt runs out of the square too); the lane past
# it isn't sent.
fx0, fy0 = math.floor(game.focus[0]), math.floor(game.focus[1])
game.build_belt_field(1, 6, x0=fx0 + 2, y0=fy0 + 3)
mock_server.BELT_SPEED = belt_speed / 8  # items rarely cross a tile between updates
send({"t": "bfar", "r": 0, "n": 6})
edge, out_keys = [], set()
for _ in range(20):
    step(6)
    edge += of_type(take(), "bs")
out_keys = {m["lm"][i] for m in edge for i in range(0, len(m.get("lm", [])), 12) if m["lm"][i + 11] == -1}
edge_lane = {game.lane_key(fx0 + 2.25, fy0 + 5.5), game.lane_key(fx0 + 2.75, fy0 + 5.5)}
ews = [(m["ew"][i], m["ew"][i + 1] == m["k"]) for m in edge for i in range(0, len(m.get("ew", [])), 4)]
past = {game.lane_key(fx0 + 2.25, fy0 + 6.5)}
check(edge_lane <= out_keys and edge_lane & {key for key, _ in ews} and {key for key, _ in ews} <= out_keys
      and all(on_k for _, on_k in ews)
      and not past & (set().union(*({m["lm"][i] for i in range(0, len(m.get("lm", [])), 12)} for m in edge))),
      f"bs ew: the lanes leading out are lm next -1 and send their front as ew: {sorted(out_keys)} {ews[:4]}")
mock_server.BELT_SPEED = belt_speed
# --belt-fullsim (`bfar` fs, additive): the simulated square reaches fs while n stays the client's draw window;
# fs 0 (or none) as before. The validator takes fs 0..640, never under n.
send({"t": "bfar", "r": 0, "n": 6, "fs": 12})
step(13)
fs_on = [m.get("fr") for m in of_type(take(), "bs") if "fr" in m]
send({"t": "bfar", "r": 0, "n": 6, "fs": 0})
step(13)
fs_off = [m.get("fr") for m in of_type(take(), "bs") if "fr" in m]
check(fs_on and set(fs_on) == {12} and fs_off and set(fs_off) == {6} and game.fs_r is None,
      f"mock bfar fs: the bs square is fs (12), back to n (6) with fs 0: {fs_on[:3]} {fs_off[:3]}")
check(not protocol.client_problems({"t": "bfar", "r": 440, "n": 128, "m": 6000, "u": 10000000})
      and not protocol.client_problems({"t": "bfar", "r": 440, "n": 128, "m": 0, "u": 0, "fs": 440})
      and not protocol.client_problems({"t": "bfar", "r": 0, "n": 6, "fs": 0}),
      "protocol allows bfar with and without fs")
check(all(protocol.client_problems(m) for m in ({"t": "bfar", "r": 440, "n": 128, "fs": 641}, {"t": "bfar", "r": 440, "n": 128, "fs": 64},
                                                {"t": "bfar", "r": 440, "n": 128, "fs": 12.5}, {"t": "bfar", "n": 128})),
      "protocol rejects bfar fs over 640, under n, not whole, and a bfar without r")
send({"t": "bfar", "r": 0})
del HELLO["bs"]
del HELLO["bl"]
send(HELLO)
step(2)
take()

# `rate` 3: belt items, movers and inserter hands less often, each saying how far apart (p), as
# the mod's rate.lua; the character's own state as often as ever.
send({"t": "rate", "l": 3})
step(125)  # movers and belt items keep their old ticks too for 120 ticks after a slow-down
take()
step(130)
rmsgs = take()
for t, every in (("bi", 48), ("mv", 16), ("ih", 12)):
    ks = sorted({m["k"] for m in of_type(rmsgs, t)})
    gaps = {b - a for a, b in zip(ks, ks[1:])}
    check(gaps == {every} and {m.get("p") for m in of_type(rmsgs, t)} == {every},
          f"rate 3: {t} every {every} ticks with p = {every} (gaps {gaps})")
me_ks = sorted({m["k"] for m in of_type(rmsgs, "me")})
check(me_ks and max(b - a for a, b in zip(me_ks, me_ks[1:])) <= 2, "rate 3: me as often as ever")
send({"t": "rate", "l": 0})
step(2)
take()

# inserter hands swing around their inserters; the sky reports the time of day
units = {r[0]: r for r in ents}
hands = [m["l"] for m in of_type(msgs, "ih")]
last = hands[-1] if hands else []
recs = [last[i:i + 4] for i in range(0, len(last), 4)]
check(len(recs) == 8, f"all eight starter inserters report a hand: {len(recs)}")
check(all(r[0] in units and math.hypot(r[1] - units[r[0]][2], r[2] - units[r[0]][3]) <= 256 + 2 for r in recs),
      "each hand is within a tile of its inserter")
check(any(r[3] for m in hands for r in [m[i:i + 4] for i in range(0, len(m), 4)]), "some hands carry items")
step(60)
later = take()
sky = of_type(later, "sky")
check(sky and 0 <= sky[-1]["d"] < 1000 and sky[-1]["n"] == 0, f"sky: daytime sent, no darkness at the start: {sky[-1:]}")
check(mock_server.darkness_at(0.5) == 0.85 and mock_server.darkness_at(0.1) == 0, "night is dark, noon is not")

# items lying on the ground next to the start, picked up with F
def ground(msgs):
    gi = of_type(msgs, "gi")
    l = gi[-1]["l"] if gi else []
    return [l[i:i + 3] for i in range(0, len(l), 3)]


lying = ground(msgs)
check(len(lying) == 12 and all(items.get(r[0]) for r in lying), f"items on the ground are streamed with item ids: {len(lying)}")
check(all(-5.1 <= r[1] / 256 <= -3.5 and 2.9 <= r[2] / 256 <= 3.9 for r in lying), "at the spill south-west of the start")
coal = game.player["inventory"].get("coal", 0)
game.player["x"], game.player["y"] = -4.3, 3.4
for _ in range(3):
    send({"t": "pickup"})
    step(9)
step(30)
msgs = take()
check(ground(msgs) == [], f"pickup takes every item in reach: {len(ground(msgs))} left")
check(of_type(msgs, "inv") and dict(map(tuple, of_type(msgs, "inv")[-1]["l"])).get("coal") == coal + 3,
      "picked-up items are in the inventory")
check(game.player["pickup"] is None, "pickup stops when the client stops repeating it")
send({"t": "pickup"})
step(1)
check(game.player["pickup"] is not None, "pickup held")
send({"t": "pickup_stop"})
step(1)
check(game.player["pickup"] is None, "pickup_stop ends the pickup at once")
game.player["x"], game.player["y"] = -3.0, 0.5
msgs = []

# walking east moves the character east
step(2)
start = of_type(take(), "me")[-1]
for _ in range(10):
    send({"t": "walk", "d": 4})
    step(6)
msgs = take()
end = of_type(msgs, "me")[-1]
check(end["x"] - start["x"] > 256 * 5 and abs(end["y"] - start["y"]) < 10, "walking east moves the character east")
send({"t": "walk", "d": -1})
step(2)
take()
# B7: walking at 20 degrees (0.055 turns) follows that line, and me says the angle
x0, y0 = game.player["x"], game.player["y"]
for _ in range(10):
    send({"t": "walk", "d": 2, "a": 55})
    step(6)
dx, dy = game.player["x"] - x0, y0 - game.player["y"]
mes = of_type(take(), "me")
check(abs(math.degrees(math.atan2(dx, dy)) - 19.8) < 1.0 and mes[-1].get("a") == 55,
      f"walking at an angle follows it: {math.degrees(math.atan2(dx, dy)):.2f} degrees, me {mes[-1:]}")
send({"t": "walk", "d": -1})
step(2)
take()
game.player["x"], game.player["y"] = x0, y0
step(2)
take()

# mine the nearest tree in reach (walk there first if needed)
me = end
trees = [r for r in ents if r[1] in (protos["tree-01"], protos["tree-02"])]
if trees:
    tree = min(trees, key=lambda r: math.hypot(r[2] - me["x"], r[3] - me["y"]))
    game.player["x"], game.player["y"] = tree[2] / 256 - 2, tree[3] / 256
    for _ in range(12):
        send({"t": "mine", "u": 0, "p": tree[1], "x": tree[2], "y": tree[3]})
        step(9)
    step(30)
    msgs = take()
    check(any(d["p"] == tree[1] and d["x"] == tree[2] for d in of_type(msgs, "del")), "mined tree is removed")
    mnd = [m for m in of_type(msgs, "mnd") if m["p"] == tree[1] and m["x"] == tree[2]]
    check(mnd and mnd[0]["g"] == 1 and mnd[0]["l"] == [["wood", 4]], f"J20: and said at once, with the wood it gave (mnd): {mnd}")
    inv = of_type(msgs, "inv")
    check(inv and any(e[0] == "wood" and e[1] >= 14 for e in inv[-1]["l"]), "wood added to the inventory")
else:
    check(False, "expected trees in the subscribed area")

# build a belt next to the character
game.player["x"], game.player["y"] = -3.0, 20.5
send({"t": "build", "item": "transport-belt", "x": -5 * 256, "y": 20 * 256 + 100, "d": 4})
step(3)
msgs = take()
adds = of_type(msgs, "add")
check(adds and adds[0]["e"][1] == protos["transport-belt"] and adds[0]["e"][2:5] == [-5 * 256 + 128, 20 * 256 + 128, 4],
      "belt built and snapped")

# fast-replace and rails
belts = game.player["inventory"]["transport-belt"]
send({"t": "build", "item": "transport-belt", "x": -5 * 256 + 128, "y": 20 * 256 + 128, "d": 8})
step(3)
msgs = take()
check(of_type(msgs, "upd") and of_type(msgs, "upd")[-1]["e"][4] == 8 and not of_type(msgs, "add")
      and game.player["inventory"]["transport-belt"] == belts, "the same belt over a belt turns it, for free")
send({"t": "build", "item": "fast-transport-belt", "x": -5 * 256 + 128, "y": 20 * 256 + 128, "d": 8})
step(3)
msgs = take()
check(of_type(msgs, "del") and of_type(msgs, "add") and of_type(msgs, "add")[0]["e"][1] == protos["fast-transport-belt"]
      and game.player["inventory"]["transport-belt"] == belts + 1, "a fast belt fast-replaces it and the old one comes back")
send({"t": "build", "item": "rail", "x": int(-1.3 * 256), "y": int(22.6 * 256), "d": 0})
step(3)
adds = of_type(take(), "add")
check(adds and adds[0]["e"][1] == protos["straight-rail"] and adds[0]["e"][2:4] == [-256, 23 * 256],
      f"rail builds a straight rail on the two-tile grid: {adds[:1]}")
# v032-snd-w2: a refused build carries `s` (cannot_build), as puppet.refuse; a plain message has none.
send({"t": "build", "item": "transport-belt", "x": 60 * 256, "y": 20 * 256, "d": 0})
step(2)
far = [m for m in of_type(take(), "msg") if m["text"] == "Out of reach"]
check(far and all(m.get("s") == "cannot_build" for m in far), f"v032-snd-w2: a build out of reach says so with s = cannot_build: {far}")
chests_had = game.player["inventory"].get("wooden-chest", 0)
game.player["inventory"]["wooden-chest"] = 0
send({"t": "build", "item": "wooden-chest", "x": -4 * 256, "y": 18 * 256, "d": 0})
step(2)
plain = [m for m in of_type(take(), "msg") if m["text"] == "You have no wooden-chest"]
# v032-snd-w2b: every refusal has the sound; beyond building and reach it is marked rf = 1 (refuse_any).
check(plain and all(m.get("s") == "cannot_build" and m.get("rf") == 1 for m in plain),
      f"v032-snd-w2b: none in the inventory is a refusal: s = cannot_build, rf = 1: {plain}")
check(far and all("rf" not in m for m in far), f"v032-snd-w2b: W2's reach refusal carries no rf: {far}")
game.player["inventory"]["wooden-chest"] = chests_had

# machine screens: a chest, an assembler, a furnace, reach
def find_ent(name, x, y):
    return next((r for r in ents if r[1] == protos[name] and r[2] == int(x * 256) and r[3] == int(y * 256)), None)


def open_cmd(rec):
    return {"t": "open", "u": rec[0], "p": rec[1], "x": rec[2], "y": rec[3]}


def screens(msgs, rec):
    return [m for m in of_type(msgs, "gui") if m["u"] == rec[0]]


def last_inv(msgs):
    inv = of_type(msgs, "inv")
    return {k: v for k, v in inv[-1]["l"]} if inv else {}


chest = find_ent("wooden-chest", 5.5, 10.5)
asm = find_ent("assembling-machine-1", 8.5, -2.5)
furnace = find_ent("stone-furnace", 2.0, -4.0)
lab = find_ent("lab", 16.5, 0.5)
check(chest and asm and furnace and lab, "the starter base has a chest, assembler, furnace and lab")
check(asm and len(asm) > 5 and asm[5].get("ai") == ["recipe", "iron-gear-wheel"] and not (len(chest) > 5 and "ai" in chest[5]),
      f"#9: a machine's record carries its Alt-mode icon (extra.ai), a chest's none: {asm}")
game.player["x"], game.player["y"] = 4.0, 9.0
step(2)
take()
plates = game.player["inventory"]["iron-plate"]
copper = game.player["inventory"].get("copper-plate", 0)
send(open_cmd(chest))
step(2)
msgs = take()
g = screens(msgs, chest)
check(g and g[0]["kind"] == "container" and dict(map(tuple, g[0]["inv"]["chest"])).get("iron-plate") == 50,
      f"chest screen with its contents: {g[:1]}")
send({"t": "take", "u": chest[0], "inv": "chest", "item": "iron-plate", "n": 20})
send({"t": "take", "u": chest[0], "item": "copper-plate", "n": 10})
send({"t": "put", "u": chest[0], "item": "wood", "n": 2})
step(2)
msgs = take()
g = screens(msgs, chest)
contents = dict(map(tuple, g[-1]["inv"]["chest"])) if g else {}
check(contents.get("iron-plate") == 30 and contents.get("copper-plate") == 20 and contents.get("wood") == 2,
      f"take and put change the chest: {contents}")
check(last_inv(msgs).get("iron-plate") == plates + 20 and last_inv(msgs).get("copper-plate") == copper + 10,
      f"and the character's inventory, at once: {last_inv(msgs)}")
step(31)
check(len(screens(take(), chest)) == 1, "the screen is re-sent twice a second")

game.player["x"], game.player["y"] = 5.0, -1.0
send(open_cmd(asm))
step(2)
msgs = take()
g = screens(msgs, asm)
check(g and g[0]["kind"] == "crafter" and g[0].get("recipe") == "iron-gear-wheel" and "electronic-circuit" in g[0].get("rl", []),
      f"assembler screen with its recipe and the recipe list: {g[:1]}")
check(not screens(msgs, chest), "opening another screen replaces the first")
send({"t": "set_recipe", "u": asm[0], "recipe": "copper-cable"})
send({"t": "put", "u": asm[0], "item": "copper-plate", "n": 5})
send({"t": "put", "u": asm[0], "item": "stone", "n": 5})
step(2)
msgs = take()
g = screens(msgs, asm)
check(g and g[-1].get("recipe") == "copper-cable" and g[-1]["inv"]["input"] == [["copper-plate", 5]] and g[-1]["inv"]["output"] == [],
      f"set_recipe empties the machine, put adds ingredients: {g[-1:]}")
check(last_inv(msgs).get("iron-gear-wheel", 0) >= 3, "the old recipe's items come back to the character")
check(any(m["text"] == "Can't put stone in there" for m in of_type(msgs, "msg")), "non-ingredients are refused")
step(70)
g = screens(take(), asm)
check(g and g[-1]["inv"]["output"] == [["copper-cable", 2]] and g[-1]["inv"]["input"] == [["copper-plate", 4]],
      f"the open assembler crafts: {g[-1:]}")
# F6: modules: one clicked within reach goes in; one asked for in a slot is shown as requested (mrq).
send({"t": "modreq", "item": "speed-module", "u": asm[0], "p": asm[1], "x": asm[2], "y": asm[3]})
send({"t": "modreq", "item": "productivity-module", "s": 2, "u": asm[0], "p": asm[1], "x": asm[2], "y": asm[3]})
step(2)
g = screens(take(), asm)
check(g and g[-1]["inv"]["modules"] == [["speed-module", 1]] and g[-1].get("mrq") == ["", "productivity-module"] and "far" not in g[-1],
      f"modreq: in reach the module goes in, a slot's request shows in mrq: {g[-1:]}")
send({"t": "modreq", "clr": 1, "u": asm[0], "p": asm[1], "x": asm[2], "y": asm[3]})
step(2)
g = screens(take(), asm)
check(g and "mrq" not in g[-1], f"modreq clr takes the requests back: {g[-1:]}")

game.player["x"], game.player["y"] = 0.0, -2.0
send(open_cmd(furnace))
step(2)
g = screens(take(), furnace)
check(g and g[0]["kind"] == "furnace" and g[0].get("recipe") == "iron-plate" and set(g[0]["inv"]) == {"input", "output", "fuel"}
      and "rl" not in g[0], f"furnace screen: {g[:1]}")
game.player["x"] = 40.0
step(31)
msgs = take()
check(any(m.get("closed") is True for m in screens(msgs, furnace)) and any(m["text"] == "Out of reach" for m in of_type(msgs, "msg")),
      "walking away closes the screen")
send(open_cmd(lab))
step(31)
msgs = take()
check(not of_type(msgs, "gui") and any(m["text"] == "Out of reach" for m in of_type(msgs, "msg")), "a lab out of reach won't open")
send(dict(open_cmd(lab), rv=1))
send({"t": "take", "u": lab[0], "item": "automation-science-pack", "n": 1})
step(31)
msgs = take()
check(screens(msgs, lab) and any(m["text"] == "Out of reach" for m in of_type(msgs, "msg")),
      "from the remote view (rv) the lab opens out of reach, for settings only (D10)")
send({"t": "close"})
game.player["x"], game.player["y"] = 14.0, 4.0
send(open_cmd(lab))
step(2)
g = screens(take(), lab)
check(g and g[0]["kind"] == "lab" and "recipe" not in g[0], f"lab screen: {g[:1]}")
send({"t": "close"})
step(31)
check(not of_type(take(), "gui"), "close stops the screen")

# combat: shoot the biters circling their nest, get bitten
game.player["x"], game.player["y"] = 72.0, 62.0
send({"t": "focus", "x": 72 * 256, "y": 62 * 256, "r": 48})
step(12)
take()
for _ in range(60):
    send({"t": "shoot", "m": 0, "x": 72 * 256, "y": 62 * 256})
    step(9)
msgs = take()
check(any(m.get("sh") == 1 for m in of_type(msgs, "me")), "me.sh is 1 while firing")
damaged = [l[i:i + 2] for l in (m["l"] for m in of_type(msgs, "hp")) for i in range(0, len(l), 2)]
check(any(0 < h < 1000 for _, h in damaged), f"hp: damaged biters report their health: {damaged[:3]}")
died = of_type(msgs, "died")
check(len(died) >= 2 and all(d["p"] in (protos["small-biter"], protos["medium-biter"]) for d in died),
      f"died: biters die when shot: {len(died)}")
check(died and all(d.get("cx") == mock_server.fixed(game.player["x"]) and d.get("cy") == mock_server.fixed(game.player["y"]) and d.get("dt") == "physical" for d in died),
      f"died: carries attacker position cx,cy and damage type dt: {died[:1]}")
check(died and all(d.get("dmg") in (333, 67) and d.get("src") == "firearm-magazine" for d in died),
      f"died: carries dmg and src: {died[:1]}")
after = msgs[msgs.index(died[0]) + 1:] if died else []
check(died and all(r[0] != died[0]["u"] for m in of_type(after, "mv") for r in m["l"]), "a dead biter leaves the movers")
hits = of_type(msgs, "afx")
check(hits and all(h["fx"] == "blood" for h in hits) and died[0]["u"] in {h["u"] for h in hits},
      f"afx: a biter that is hit bleeds (combat.lua's hit effect), the one that died too: {hits[:1]}")
check(hits and all(h.get("cx") == mock_server.fixed(game.player["x"]) and h.get("cy") == mock_server.fixed(game.player["y"]) and h.get("dt") == "physical" for h in hits),
      f"afx: carries attacker position cx,cy and damage type dt: {hits[:1]}")
check(hits and all(h.get("dmg") in (333, 67) and 0 <= h.get("hp") <= 1000 and h.get("src") == "firearm-magazine" for h in hits),
      f"afx: carries dmg, hp, src: {hits[:1]}")
guns = of_type(msgs, "guns")
check(guns and guns[-1]["sel"] == 1 and guns[-1]["l"][0][0] == "pistol" and 0 < guns[-1]["l"][0][2] < 10,
      f"guns: magazines get used up: {guns[-1:]}")
shots = of_type(msgs, "shot")
check(shots and all(m["g"] == "pistol" and m["a"] == "firearm-magazine" for m in shots),
      f"shot: each pistol round with its gun and ammo: {shots[:1]}")
gaps = [b["k"] - a["k"] for a, b in zip(shots, shots[1:])]
check(gaps and min(gaps) >= 15, f"shot: the pistol fires every 15 ticks at most (its cooldown): {gaps[:6]}")
send({"t": "shoot", "m": -1})
step(30)
check(of_type(take(), "me")[-1].get("sh") == 0, "shoot -1 stops firing")

# what weapons fire (mock_shots.py): shotgun pellets and a rocket fly and end, a grenade explodes
saved_guns = [list(g) for g in game.player["guns"]]
mock_shots.arm(game, ["shotgun", "rocket-launcher", "flamethrower"])
for sel in range(3):
    game.player["sel"] = sel
    for _ in range(12):
        send({"t": "shoot", "m": 0, "x": 72 * 256, "y": 62 * 256})
        step(9)
    send({"t": "shoot", "m": -1})
    step(80)
    msgs = take()
    flying = {m["p"][i + 1] for m in of_type(msgs, "pj") for i in range(0, len(m["p"]), 4)}
    ended = [e for m in of_type(msgs, "pj") for e in m["e"]]
    want = ["shotgun-pellet", "rocket", "handheld-flamethrower-fire-stream"][sel]
    check(want in flying and ended, f"pj: {want} in flight and ending: {sorted(flying)}, {len(ended) // 3} ended")
    if sel == 2:
        fires = [m["l"][i + 1] for m in of_type(msgs, "gf") for i in range(0, len(m["l"]), 5)]
        check("fire-flame" in fires and not of_type(msgs, "shot"), f"gf: the stream leaves fire-flame, and no shot for a stream gun: {fires[:3]}")
game.player["guns"], game.player["sel"] = saved_guns, 0
send({"t": "throw", "item": "artillery-targeting-remote", "x": 400 * 256, "y": 62 * 256})
step(20)
msgs = of_type(take(), "gf")
check(msgs and "artillery-flare" in msgs[-1]["l"] and msgs[-1]["fl"][1:] == [400 * 256, 62 * 256],
      f"gf: the artillery remote's flare on the ground and, with si, for the map: {msgs[-1:]}")
for bad in ({"fl": [1, 2]}, {"si": 1}, {"si": 1, "fl": [1, 2]}, {"si": 1, "fl": [1, 2, "x"]}):
    check(bool(protocol.problems({"t": "gf", "k": 1, "l": [], **bad})), f"gf rejects {bad}")
check(protocol.problems({"t": "gf", "k": 1, "l": [], "si": 1, "fl": {}}) == [], "gf: an empty fl, as Lua sends it")
send({"t": "throw", "item": "artillery-targeting-remote", "x": 410 * 256, "y": 62 * 256, "si": game.surface_index()})
step(20)
msgs = of_type(take(), "gf")
check(msgs and 410 * 256 in msgs[-1]["fl"], f"gf: aimed by the surface it says (the welcome's `ra`): {msgs[-1:]}")
game.player["inventory"]["grenade"] = 2
send({"t": "throw", "item": "grenade", "x": 78 * 256, "y": 62 * 256})
step(3)
step(60)
msgs = take()
booms = [m["x"][i] for m in of_type(msgs, "pj") for i in range(0, len(m["x"]), 3)]
check(booms == ["grenade-explosion"], f"pj.x: a thrown grenade's explosion where it lands: {booms} {[m['text'] for m in of_type(msgs, 'msg')]} {game.player['x']}")
step(1300)
take()
biter = next(m for m in game.movers if m["name"] == "small-biter" and m["dead_until"] <= game.tick)
for e in game.grids["char"]["eq"]:
    e[4] = 0  # the armour's shields take damage first: empty them
game.player["x"], game.player["y"] = game.mover_state(biter)[:2]
step(1)
game.player["x"], game.player["y"] = game.mover_state(biter)[:2]
step(20)
msgs = take()
me = of_type(msgs, "me")[-1]
check(me["hp"] < me["mhp"] == 250, f"biters bite: the character's health goes down: {me['hp']} of {me.get('mhp')}")
check(any(game.player["unit"] in m["l"][::2] for m in of_type(msgs, "hp")), "and the character shows up in hp")
en = of_type(msgs, "en")
check(en and abs(en[-1]["l"][1] / 256 - game.player["x"]) < 1 and abs(en[-1]["l"][2] / 256 - game.player["y"]) < 1,
      f"en: biting biters attack the character: {en[-1:]} at {game.player['x']}, {game.player['y']}")
check("sd" in me and "msd" in me and me["msd"] == 300, f"me: the armour's shields: {me}")
game.player["x"], game.player["y"] = -3.0, 0.5
send({"t": "focus", "x": 0, "y": 0, "r": 48})
step(2)
take()

# the character's gear: its power armour's grid, putting, moving, taking, toggles; info and players
game.gear_sent = {}  # as after a handshake
step(61)
msgs = take()
eq = [m for m in of_type(msgs, "eq") if m["kind"] == "char"]
check(eq and eq[-1]["w"] == 10 and len(eq[-1]["l"]) == len(mock_server.GEAR_START) and eq[-1]["nv"] == 1 and eq[-1]["mv"] == 600,
      f"eq: the armour's grid with its equipment, night vision and two exoskeletons: {eq[-1:]}")
check(of_type(msgs, "cinfo") and of_type(msgs, "cinfo")[-1]["eqmv"] == 600, "cinfo: the exoskeletons' running bonus")
pl = of_type(msgs, "pl")
check(pl and pl[-1]["l"][0][1] == "Engineer" and pl[-1]["l"][0][6] == 900, f"pl: the other players and their characters: {pl[-1:]}")
main = game.main_slots()
fi = next(i for i, s in enumerate(main) if s and s[0] == "energy-shield-equipment") + 1
send({"t": "eq_put", "kind": "char", "fi": fi, "x": 4, "y": 6})
send({"t": "eq_move", "kind": "char", "x": 5, "y": 7, "tx": 8, "ty": 8})
send({"t": "eq_toggle", "what": "roboport", "on": 0})
step(2)
eq = [m for m in of_type(take(), "eq") if m["kind"] == "char"]
placed = [r[:3] for r in eq[-1]["l"]] if eq else []
check(["energy-shield-equipment", 8, 8] in placed and eq[-1]["rb"] == 0 and game.player["inventory"]["energy-shield-equipment"] == 1,
      f"eq_put, eq_move and eq_toggle: {placed}")
send({"t": "eq_take", "kind": "char", "x": 9, "y": 9})
step(2)
eq = [m for m in of_type(take(), "eq") if m["kind"] == "char"]
check(eq and ["energy-shield-equipment", 8, 8] not in [r[:3] for r in eq[-1]["l"]]
      and game.player["inventory"]["energy-shield-equipment"] == 2, "eq_take puts it back in the inventory")

# driving the parked car: Enter, W, A, Enter
car = next(m for m in game.movers if m["kind"] == "parked")
game.player["x"], game.player["y"] = car["x"] + 1.0 + 3.1, car["y"]  # (it faces east: 1 tile to its front)
check(car["o"] == 0.25 and game.car_distance(car) > mock_server.ENTER_DISTANCE, "enter: 3.1 tiles from the car's front is too far")
game.player["x"] -= 0.2
check(game.car_distance(car) < mock_server.ENTER_DISTANCE, "enter: 2.9 isn't")
game.player["x"], game.player["y"] = car["x"], car["y"] - 2.0
send({"t": "enter"})
step(4)
entered = take()
me = of_type(entered, "me")[-1]
check(me.get("v") == car["unit"] and me.get("vs") == 0, f"enter gets into the parked car: {me}")
step(11)
vg = of_type(entered + take(), "guns")
check(vg and vg[-1].get("v") == car["unit"] and vg[-1]["l"][0][0] == "vehicle-machine-gun",
      f"guns in the car are the car's machine gun (N3): {vg[-1:]}")
start_x = me["x"]
for _ in range(8):
    send({"t": "drive", "a": 1, "s": 0})
    step(9)
msgs = take()
me = of_type(msgs, "me")[-1]
check(me["x"] - start_x > 2 * 256 and me["vs"] > 0, f"accelerating drives the car east and me follows it: {(me['x'] - start_x) / 256:.1f} tiles, vs {me['vs']}")
heading = [r[4] for m in of_type(msgs, "mv") for r in m["l"] if r[0] == car["unit"]]
for _ in range(6):
    send({"t": "drive", "a": 1, "s": -1})
    step(9)
msgs = take()
turned = [r[4] for m in of_type(msgs, "mv") for r in m["l"] if r[0] == car["unit"]]
turn = (turned[-1] - heading[-1] + 500) % 1000 - 500 if heading and turned else 0
check(turn < -50, f"steering left turns the car anticlockwise: {heading[-1:]} -> {turned[-1:]}")
for _ in range(6):
    send({"t": "drive", "a": 2, "s": 0})
    step(9)
me = of_type(take(), "me")[-1]
check(me["vs"] == 0, f"braking stops the car: vs {me['vs']}")
send({"t": "drive", "a": 0, "s": 0})
send({"t": "enter"})
step(4)
left = take()
me = of_type(left, "me")[-1]
check("v" not in me and abs(me["x"] / 256 - (car["x"] + 2.0)) < 0.01, f"enter again gets out, next to the car: {me}")
step(11)
vg = of_type(left + take(), "guns")
check(vg and "v" not in vg[-1] and vg[-1]["l"][0][0] == "pistol", f"out of the car the character's guns come back: {vg[-1:]}")
game.player["x"], game.player["y"] = -3.0, 0.5
send({"t": "enter"})
step(2)
check(any(m["text"] == "No vehicle nearby" for m in of_type(take(), "msg")), "enter with no vehicle near says so")

# the UI data: slots, moving stacks, quickbar, recipe details, crafting queue, research
def main_slots(msgs):
    sl = of_type(msgs, "slots")
    return sl[-1]["l"]["main"] if sl else []


game.slots_sig = None
step(30)
slots = main_slots(take())
inv = game.player["inventory"]
check(sum(v[1] for v in slots if v and v[0] == "iron-plate") == inv["iron-plate"], "slots add up to the inventory")
wood_at = next(i for i, v in enumerate(slots) if v and v[0] == "wood") + 1
send({"t": "move", "from": "main", "fi": wood_at, "to": "main", "ti": 80})
step(2)
slots = main_slots(take())
check(slots[wood_at - 1] == 0 and slots[79][0] == "wood", f"move: a stack to another slot: {slots[79]}")
plate_at = next(i for i, v in enumerate(slots) if v and v[0] == "iron-plate") + 1
send({"t": "move", "from": "main", "fi": plate_at, "to": "main", "ti": 79, "n": 5})
step(2)
slots = main_slots(take())
check(slots[78] == ["iron-plate", 5], f"move n=5 splits a stack: {slots[78]}")
inv["iron-plate"] += 1
step(30)
slots = main_slots(take())
check(slots[78] == ["iron-plate", 5] and slots[79][0] == "wood", "the client's layout survives the inventory changing")
game.player["x"], game.player["y"] = 4.0, 9.0
send(open_cmd(chest))
send({"t": "move", "from": "main", "fi": 80, "to": "chest", "ti": 1, "u": chest[0]})
step(2)
msgs = take()
g = screens(msgs, chest)
check(main_slots(msgs)[79] == 0 and g and any(v and v[0] == "wood" for v in g[-1]["slots"]["chest"]),
      f"move into the open chest; gui carries slots: {g[-1:]}")
send({"t": "close"})
send({"t": "qb_set", "i": 3, "item": "transport-belt"})
send({"t": "qb_sel", "i": 3})
step(2)
qb = of_type(take(), "qb")
check(qb and qb[-1]["held"] == "transport-belt" and qb[-1]["l"][2] == "transport-belt", f"quickbar: set and select: {qb[-1:]}")
send({"t": "craft", "recipe": "iron-gear-wheel", "n": 3})
step(10)
cq = of_type(take(), "cq")
check(cq and cq[-1]["l"][:1] == [[1, "iron-gear-wheel", 3, 0]] or cq and cq[-1]["l"][:1] == [[1, "iron-gear-wheel", 2, 0]],
      f"cq: the crafting queue: {cq[-1:]}")
send({"t": "cancel_craft", "i": 1, "n": 99})
step(2)
cq = of_type(take(), "cq")
check(cq and cq[-1]["l"] == [], f"cancel_craft empties it: {cq[-1:]}")
game.slots_sig = game.craftable_sig = None
step(30)
craftable = dict(map(tuple, of_type(take(), "craftable")[-1]["l"]))
check(craftable.get("iron-gear-wheel") == game.player["inventory"]["iron-plate"] // 2, f"craftable counts: {craftable}")
send({"t": "research", "name": "logistics"})
send({"t": "research", "name": "electronics"})
send({"t": "research", "name": "automation"})
step(2)
msgs = take()
rs = of_type(msgs, "rs")
check(rs and rs[-1]["cur"] == "logistics" and rs[-1]["q"] == ["electronics"], f"research and its queue: {rs[-1:]}")
check(any(m["text"] == "Can't research automation" for m in of_type(msgs, "msg")), "researched technologies are refused")
# research_move: `to` counts the research in progress, which the mock's `q` leaves out.
send({"t": "research", "name": "military"})
step(2)
take()
send({"t": "research_move", "name": "military", "to": 1})
step(2)
msgs = take()
rs = of_type(msgs, "rs")
saved = {r[0]: r[12] for m in of_type(msgs, "techs") for r in m["l"]}
check(rs and rs[-1]["cur"] == "military" and rs[-1]["q"] == ["logistics", "electronics"] and saved.get("logistics", 0) < 400,
      f"research_move to the front: it is researched, the other keeps its progress: {rs[-1:]} {saved.get('logistics')}")
send({"t": "research_move", "name": "logistics", "to": 1})
send({"t": "research_move", "name": "military", "to": 9})
step(2)
rs = of_type(take(), "rs")
check(rs and rs[-1]["cur"] == "logistics" and rs[-1]["q"] == ["military", "electronics"], f"and back; a place that isn't one changes nothing: {rs[-1:]}")
send({"t": "research", "name": "automation-2"})
send({"t": "research_move", "name": "automation-2", "to": 1})
step(2)
msgs = take()
check([m["text"] for m in of_type(msgs, "msg")] == ["Can't move automation-2 there: automation-2 needs electronics first"]
      and of_type(msgs, "rs")[-1]["cur"] == "logistics", f"not before one it needs: {of_type(msgs, 'msg')}")
check(not protocol.client_problems({"t": "research_move", "name": "military", "to": 1})
      and all(protocol.client_problems({"t": "research_move", **m}) for m in ({"name": "military"}, {"name": "military", "to": 1.5},
              {"name": "military", "to": "1"}, {"name": "military", "to": 0}, {"to": 1}, {"name": "", "to": 1})),
      "protocol.py: research_move's name and place")
for name in ("automation-2", "steel-processing", "logistic-science-pack", "military"):
    send({"t": "research_cancel", "name": name})
send({"t": "research_cancel", "name": "electronics"})
step(600)
msgs = take()
step(2)
msgs += take()
techs = {r[0]: r[6] for m in of_type(msgs, "techs") for r in m["l"]}
check(techs.get("logistics") == 2 and techs.get("logistics-2") == 0 and of_type(msgs, "rs")[-1]["cur"] == "",
      f"finished research resends the tree: {techs}")
check([m["l"] for m in of_type(msgs, "rdone")] == [[["logistics", 0]]], f"and says so once (rdone), naming the technology: {of_type(msgs, 'rdone')}")
# L12: a technology whose prerequisites aren't researched or queued gets them queued first, in order (as
# research.lua): Fluid handling needs Automation 2 and Engine, and through them Electronics and Logistic science.
game.researched.add("steel-processing")
send({"t": "research", "name": "fluid-handling"})
step(2)
rs = of_type(take(), "rs")
check(rs and rs[-1]["cur"] == "electronics" and rs[-1]["q"] == ["logistic-science-pack", "automation-2", "engine", "fluid-handling"],
      f"research of a locked technology queues its missing prerequisites first: {rs[-1:]}")
game.research, game.research_queue, game.research_progress = None, [], 0
# An infinite technology names the level it finished and goes on to the next (K23).
send({"t": "research", "name": "mining-productivity-3"})
step(605)
msgs = take()
levels = {r[0]: r[9] for m in of_type(msgs, "techs") for r in m["l"]}
check([m["l"] for m in of_type(msgs, "rdone")] == [[["mining-productivity-3", 3]]] and levels.get("mining-productivity-3") == 4,
      f"an infinite research's rdone names the level done, the tree the next: {of_type(msgs, 'rdone')} {levels.get('mining-productivity-3')}")

# blueprints, ghosts and planners
game.player["x"], game.player["y"] = -1.0, 24.0
take()
slots_now = game.main_slots()
slot_of = {name: i + 1 for i, v in enumerate(slots_now) if v for name in [v[0]]}
send({"t": "blueprint", "i": slot_of["blueprint"], "x": 256 * 1, "y": 256 * 26, "d": 0})
step(3)
ghosts = [m["e"] for m in of_type(take(), "add") if m["e"][1] == protos["entity-ghost"]]
check(len(ghosts) == 3 and {g[5]["gh"] for g in ghosts} == {protos["transport-belt"], protos["wooden-chest"]},
      f"blueprint places ghosts of its entities: {ghosts}")
belt_ghost = next(g for g in ghosts if g[5]["gh"] == protos["transport-belt"])
send({"t": "build", "item": "transport-belt", "x": belt_ghost[2], "y": belt_ghost[3], "d": 4})
step(3)
msgs = take()
check(any(d["u"] == belt_ghost[0] for d in of_type(msgs, "del")) and of_type(msgs, "add"), "building over a ghost replaces it")
area = {"x1": -3 * 256, "y1": 25 * 256, "x2": 3 * 256, "y2": 27 * 256}
send({"t": "decon", "i": 0, **area})
step(3)
msgs = take()
upd = [m["e"] for m in of_type(msgs, "upd")]
check(upd and all(e[5].get("d") == 1 for e in upd), f"decon marks the area: {len(upd)} entities")
gone = {d["u"] for d in of_type(msgs, "del")}
check(all(g[0] in gone for g in ghosts if g is not belt_ghost), f"decon deletes the ghosts in the area, as Factorio does: {gone}")
send({"t": "decon", "i": slot_of["deconstruction-planner"], "cancel": 1, **area})
send({"t": "upgrade", "i": slot_of["upgrade-planner"], **area})
step(3)
upd = [m["e"] for m in of_type(take(), "upd")]
check(any(e[5].get("up") == protos["fast-transport-belt"] for e in upd) and any("d" not in e[5] for e in upd),
      "cancel unmarks; upgrade marks belts with their target")
send({"t": "upgrade", "i": slot_of["upgrade-planner"], "cancel": 1, **area})
step(2)
take()
# decon u: only that entity (a train mined from the remote view, not the rail under it).
inside = [e for e in game.entities.values() if -3 <= e.x <= 3 and 25 <= e.y <= 27 and e.type not in ("resource", "entity-ghost", "tile-ghost")]
target = next(e for e in inside if e.unit > 0)
send({"t": "decon", "i": 0, "u": target.unit, "p": protos[target.name], **area})
step(3)
marked = [m["e"][0] for m in of_type(take(), "upd") if m["e"][5].get("d") == 1]
check(len(inside) > 1 and marked == [target.unit], f"decon u marks only that entity, not the rest of the box: {marked}")
send({"t": "decon", "i": 0, "cancel": 1, **area})
step(2)
take()
fast_belt = [e for e in game.entities.values() if e.name == "fast-transport-belt"]
send({"t": "upgrade", "i": slot_of["upgrade-planner"], "down": 1, "x1": -1000 * 256, "y1": -1000 * 256, "x2": 1000 * 256, "y2": 1000 * 256})
step(3)
take()
check(fast_belt and all(e.extra.get("up") == protos["transport-belt"] for e in fast_belt),
      f"down: 1 (right-drag) marks by the mappings the other way round ({len(fast_belt)} fast belts)")
send({"t": "upgrade", "i": slot_of["upgrade-planner"], "cancel": 1, "x1": -1000 * 256, "y1": -1000 * 256, "x2": 1000 * 256, "y2": 1000 * 256})
step(2)
take()

# exchange strings, the library, undo, super-forced build (planners.lua / history.lua)
send({"t": "bp_get", "q": 1, "i": slot_of["blueprint"]})
step(2)
bp = of_type(take(), "bp")
record = mock_server.bp_decode("".join(m["s"] for m in bp))
check(bp and bp[0]["item"] == "blueprint" and record["blueprint"]["label"] == "Belts into a chest",
      f"bp_get: the blueprint as a real exchange string: {record}")
record["blueprint"]["label"] = "Edited"
record["blueprint"]["icons"] = [{"signal": {"type": "virtual", "name": "signal-B"}, "index": 2}, {"signal": {"name": "transport-belt"}, "index": 1}]
data = mock_server.bp_encode(record)
send({"t": "bp_set", "q": 2, "i": slot_of["blueprint"], "id": 5, "part": 1, "parts": 2, "d": data[:10]})
send({"t": "bp_set", "q": 2, "i": slot_of["blueprint"], "id": 5, "part": 2, "parts": 2, "d": data[10:]})
send({"t": "bp_get", "q": 3, "i": slot_of["blueprint"]})
step(2)
msgs = take()
again = mock_server.bp_decode("".join(m["s"] for m in of_type(msgs, "bp")))
check(of_type(msgs, "bp_ok") and again["blueprint"]["label"] == "Edited", "bp_set in parts writes it back")
ic = [m.get("ic") for m in of_type(msgs, "slots")]
check(ic and [slot_of["blueprint"], [["item", "transport-belt"], ["virtual", "signal-B"]]] in (ic[-1] or []),
      f"slots carries the blueprint's icons in their order (ic): {ic[-1:]}")
send({"t": "copy", "cut": 0, "bp": 1, "to": slot_of["blueprint"], **area})
step(2)
ok = [m for m in of_type(take(), "bp_ok") if m.get("new") == 1]
send({"t": "bp_get", "q": 31, "i": slot_of["blueprint"]})
step(2)
moved = mock_server.bp_decode("".join(m["s"] for m in of_type(take(), "bp")))
check(ok and ok[-1]["i"] == slot_of["blueprint"] and moved["blueprint"]["label"] == "Edited" and moved["blueprint"]["entities"],
      "copy with to: Select new contents fills the same blueprint, its name kept")
# An item's own number (`no`): written, whatever slot is named; one that isn't there any more: said, nothing written.
send({"t": "bp_get", "q": 32, "i": slot_of["blueprint"]})
step(2)
bp_no = of_type(take(), "bp")[0].get("no", 0)
send({"t": "bp_set", "q": 33, "i": slot_of["upgrade-planner"], "no": bp_no, "s": mock_server.bp_encode(moved)})
send({"t": "bp_set", "q": 34, "i": slot_of["blueprint"], "no": 1, "s": mock_server.bp_encode(moved)})
send({"t": "bp_del", "i": slot_of["blueprint"], "no": 1})
step(2)
msgs = take()
check(bp_no > 0 and [(m["q"], m["i"], m.get("no")) for m in of_type(msgs, "bp_ok")] == [(33, slot_of["blueprint"], bp_no)]
      and [m["q"] for m in of_type(msgs, "bp") if m.get("err")] == [34],
      f"bp_set with no: into the blueprint of that number, else an err: {of_type(msgs, 'bp_ok')} {of_type(msgs, 'bp')}")
# A long string on its way (`a`): told which part is the first missing; what comes twice is written once, answered twice.
up_parts = [mock_server.bp_encode(moved)[k::1][:1] for k in range(5)] + [mock_server.bp_encode(moved)[5:]]
up_msgs = [{"t": "bp_set", "q": 35, "i": slot_of["blueprint"], "id": 77, "a": 1, "part": k + 1, "parts": 6, "d": d} for k, d in enumerate(up_parts)]
check(not any(protocol.client_problems(m) for m in up_msgs), "protocol: bp_set in parts with a")
check(bool(protocol.client_problems({**up_msgs[0], "part": 7})) and bool(protocol.client_problems({**up_msgs[0], "id": 0})),
      "protocol: not with a part past the last, or no id")
for k in (0, 1, 3, 4):  # part 3 is lost
    send(up_msgs[k])
step(2)
check([m["w"] for m in of_type(take(), "bp_up")] == [3, 3], "bp_up: part 3 is the first missing")
for k in (2, 3, 4, 5, 5):
    send(up_msgs[k])
step(2)
msgs = take()
check([(m["q"], m["i"]) for m in of_type(msgs, "bp_ok")] == [(35, slot_of["blueprint"])] * 2 and [m["w"] for m in of_type(msgs, "bp_up")][:1] == [6],
      f"bp_up says 6, then bp_ok, and once more for the part that came twice: {of_type(msgs, 'bp_up')} {of_type(msgs, 'bp_ok')}")
send({"t": "blueprint", "i": slot_of["blueprint"], "x": 40 * 256, "y": 40 * 256, "d": 0, "m": 1})
step(2)
flipped = [m["e"] for m in of_type(take(), "add") if m["e"][1] == protos["entity-ghost"]]
check(flipped, "blueprint with m: 1 places a mirrored copy")
send({"t": "bp_lib"})
step(2)
bpl = of_type(take(), "bpl")
check(bpl and [r[1] for r in bpl[0]["l"]] == ["blueprint", "blueprint-book"], f"bp_lib lists the game's library: {bpl}")
send({"t": "bp_rec", "q": 4, "src": "game", "ix": 2, "to": -1})
step(2)
ok = of_type(take(), "bp_ok")
check(ok and ok[0]["i"] == -1 and ok[0]["item"] == "blueprint-book", "bp_rec to -1: the book into the cursor")
send({"t": "bp_page", "i": -1, "a": 2})
send({"t": "blueprint", "i": -1, "x": 256 * 2, "y": 256 * 30, "d": 0})
step(3)
msgs = take()
ghosts = [m["e"] for m in of_type(msgs, "add") if m["e"][1] == protos["entity-ghost"]]
hist = of_type(msgs, "hist")
check(len(ghosts) == 3 and hist and hist[-1]["what"] == "blueprint", f"the book's second page places its three ghosts: {ghosts}")
send({"t": "undo", "h": hist[-1]["h"] if hist else 0})
step(2)
check(len(of_type(take(), "del")) == 3, "undo takes them away")
send({"t": "build", "item": "wooden-chest", "x": 256 * 8 + 128, "y": 256 * 30 + 128, "d": 0, "ghost": 1, "sf": 1})
step(2)
msgs = take()
check(any(m["e"][5].get("gh") == protos["wooden-chest"] for m in of_type(msgs, "add")) and of_type(msgs, "hist"),
      "super-forced build: a ghost, undoably")

# circuit network: the starter combinators
arith = next(r for r in ents if r[1] == protos["arithmetic-combinator"])
const = next(r for r in ents if r[1] == protos["constant-combinator"])
check(arith[5].get("r") == [const[0]], "the arithmetic combinator's record lists its red wire")
game.player["x"], game.player["y"] = 15.0, 4.0
send({"t": "open", "u": arith[0], "p": arith[1], "x": arith[2], "y": arith[3]})
step(2)
g = [m for m in of_type(take(), "gui") if m["u"] == arith[0]]
check(g and g[-1]["kind"] == "combinator" and g[-1]["cb"]["operation"] == "*" and g[-1]["sig"]["r"] == [["item", "iron-plate", 10]],
      f"combinator screen: settings and the signals it sees: {g[-1:]}")
send({"t": "open", "u": const[0], "p": const[1], "x": const[2], "y": const[3]})
send({"t": "set_cb", "u": const[0], "cb": {"enabled": True, "signals": [["item", "copper-plate", 7]]}})
step(2)
g = [m for m in of_type(take(), "gui") if m["u"] == const[0]]
check(g and g[-1]["cb"]["signals"] == [["item", "copper-plate", 7]], "set_cb changes a constant combinator")
check(game.alt_icon(game.entities[const[0]]) == ["item", "copper-plate"], "its signals are its Alt-mode icon")
send({"t": "set_desc", "u": const[0], "text": "Outpost"})
step(2)
g = [m for m in of_type(take(), "gui") if m["u"] == const[0]]
check(g and g[-1].get("desc") == "Outpost", f"set_desc: a combinator's description: {g[-1:]}")
# QOL E2: Factorio's "Toggle entity" over the constant combinator: off, on again.
send({"t": "toggle_entity", "u": const[0], "p": const[1], "x": const[2], "y": const[3]})
step(2)
g = [m for m in of_type(take(), "gui") if m["u"] == const[0]]
check(g and g[-1]["cb"]["enabled"] is False, f"toggle_entity switches the constant combinator off: {g[-1:]}")
send({"t": "toggle_entity", "u": const[0], "p": const[1], "x": const[2], "y": const[3]})
step(2)
g = [m for m in of_type(take(), "gui") if m["u"] == const[0]]
check(g and g[-1]["cb"]["enabled"] is True, "... and on again")
# QOL E5: Factoriopedia's "Show unresearched".
send({"t": "pedia_locked", "hide": 1})
step(1)
pl = of_type(take(), "plock")
check(pl and pl[-1]["hide"] == 1 and any(r[0] == "technology" for r in pl[-1]["l"]), f"pedia_locked hides the unresearched technologies: {pl[-1:]}")
send({"t": "pedia_locked", "hide": 0})
step(1)
pl = of_type(take(), "plock")
check(pl and pl[-1]["hide"] == 0 and not pl[-1]["l"], "... and shows them again")
send({"t": "pedia_locked", "all": 1})
step(1)
pl = of_type(take(), "plock")
check(pl and pl[-1]["hide"] == 0 and pl[-1].get("all") == 1 and any(r[0] == "technology" for r in pl[-1]["l"]),
      f"pedia_locked with all=1 returns locked list while hide=0: {pl[-1:]}")
# Wire tools: a green wire from the constant combinator to the lamp beside it, then off again.
lamp = find_ent("small-lamp", 13.5, 2.5)
game.player["x"], game.player["y"] = 14.0, 4.0
end = lambda r: {"u": r[0], "p": r[1], "x": r[2], "y": r[3], "mx": r[2], "my": r[3]}
send({"t": "wire", "k": "g", "a": end(const), "b": end(lamp)})
step(2)
msgs = take()
upd = {m["e"][0]: m["e"] for m in of_type(msgs, "upd")}
check([m["s"] for m in of_type(msgs, "ui_sfx")] == ["wire_connect_pole"], f"v032-snd-w2: a wire connected plays wire_connect_pole: {of_type(msgs, 'ui_sfx')}")
check(upd.get(lamp[0], [0] * 6)[5:] and upd[lamp[0]][5].get("g") == [const[0]], f"wire: a green wire's ends are sent again: {upd}")
send(open_cmd(lamp))
step(2)
g = screens(take(), lamp)
check(g and g[-1]["cc"]["o"] == "lamp" and g[-1]["cc"]["w"] == 1 and g[-1]["cc"]["nets"]["g"] > 0 and g[-1].get("col") == [255, 255, 255],
      f"a wired lamp shows its circuit settings, network and colour: {g[-1:]}")
send({"t": "set_cc", "u": lamp[0], "f": {"use_colors": 1, "circuit_enable_disable": 1}})
send({"t": "set_color", "u": lamp[0], "c": [10, 20, 30]})
step(2)
g = screens(take(), lamp)
check(g and g[-1]["cc"]["f"]["use_colors"] == 1 and g[-1]["col"] == [10, 20, 30], f"set_cc and set_color: {g[-1:]}")
send({"t": "set_lamp", "u": lamp[0], "ao": 1})
step(2)
g = screens(take(), lamp)
check(g and g[-1].get("ao") == 1, f"set_lamp: a lamp's Always on: {g[-1:]}")
send({"t": "wire", "k": "g", "a": end(const), "b": end(lamp)})
step(2)
msgs = take()
upd = {m["e"][0]: m["e"] for m in of_type(msgs, "upd")}
check([m["s"] for m in of_type(msgs, "ui_sfx")] == ["wire_disconnect"], f"v032-snd-w2: the same wire again plays wire_disconnect: {of_type(msgs, 'ui_sfx')}")
check(lamp[0] in upd and "g" not in (upd[lamp[0]][5:] or [{}])[0], "the same wire again removes it")
# Which connector a wire is on (extra.wn): the decider fed back into itself, the switch between two big poles.
mock_ents = {e.unit: e for e in game.entities.values() if e.unit}
decider = next(e for e in mock_ents.values() if e.name == "decider-combinator")
check(sorted(protocol.wire_ends(decider.extra)) == sorted([["r", const[0], 0, 0], ["g", find_ent("small-lamp", 13.5, 9.5)[0], 1, 0],
                                                          ["g", decider.unit, 1, 0], ["g", decider.unit, 0, 1]]),
      f"the decider's wires: {decider.extra}")
switch = next(e for e in mock_ents.values() if e.name == "power-switch" and e.extra.get("w"))
west, east = (mock_ents[u] for u in switch.extra["w"])
check([e[2:] for e in protocol.wire_ends(switch.extra)] == [[0, 0], [1, 0]] and west.x < switch.x < east.x
      and "wn" not in west.extra and "wn" not in east.extra, f"the switch's sides: {switch.extra} {west.extra} {east.extra}")
check(east.extra.get("wf") == [3, 30 * 256, 0, protos["big-electric-pole"]] and "wf" not in west.extra, f"the long wire's end: {east.extra}")
for e in (decider, switch, west, east):
    check(not protocol.entity_record_problems(e.record(), "mock"), f"{protocol.entity_record_problems(e.record(), 'mock')}")
before = json.dumps(decider.extra, sort_keys=True)
own = {**end(decider.record()), "my": decider.record()[3] + 128}, {**end(decider.record()), "my": decider.record()[3] - 128}
for ends in (6, 4, 6):  # a red wire from its input to its output, off, on again (undone below)
    send({"t": "wire", "k": "r", "a": own[0], "b": own[1]})
    step(2)
    check(len(protocol.wire_ends(decider.extra)) == ends, f"a wire to itself on and off: {decider.extra}")
send({"t": "undo", "h": of_type(take(), "hist")[-1]["h"]})
step(2)
take()
check(json.dumps(decider.extra, sort_keys=True) == before, f"undone: {decider.extra}")
# wire_clear on the east pole: its copper first, then its red and green wires as one entry; undo brings back each.
far_pole = game.entities[east.extra["w"][1]]
game.set_wire(east, far_pole, "r", True)
game.set_wire(east, decider, "g", True, 0, 1)  # to the decider's output
clear_was = {e.unit: sorted(protocol.wire_ends(e.extra)) for e in (east, switch, far_pole, decider)}
clear_cmd = {"t": "wire_clear", "u": east.unit}
take()
send(clear_cmd)
step()
msgs = take()
hist1 = of_type(msgs, "hist")
check("w" not in east.extra and east.extra.get("r") == [far_pole.unit] and east.extra.get("g") == [decider.unit]
      and east.extra.get("wf", [])[:4] == [1, 30 * 256, 0, protos["big-electric-pole"]], f"wire_clear takes the copper only: {east.extra}")
check(len(hist1) == 1 and hist1[0].get("n") == 2 and hist1[0].get("nm") == "copper", f"as one entry: {hist1}")
send(clear_cmd)
step()
msgs = take()
hist2 = of_type(msgs, "hist")
check(not any(k in east.extra for k in ("w", "r", "g", "wf")) and ["g", east.unit, 1, 0] not in protocol.wire_ends(decider.extra),
      f"the next takes the red and green ones: {east.extra} {decider.extra}")
check(len(hist2) == 1 and hist2[0].get("n") == 2 and "nm" not in hist2[0]
      and [m["s"] for m in of_type(msgs, "ui_sfx")] == ["wire_disconnect"], f"as one entry of two colours: {hist2}")
send(clear_cmd)
step()
check(not of_type(take(), "hist"), "a pole without wires: no entry")
for hist in (hist2, hist1):
    send({"t": "undo", "h": hist[-1]["h"] if hist else 0})
    step()
take()
check({e.unit: sorted(protocol.wire_ends(e.extra)) for e in (east, switch, far_pole, decider)} == clear_was,
      f"undo brings every wire back on its connector: {east.extra} {switch.extra} {decider.extra}")
game.set_wire(east, far_pole, "r", False)
game.set_wire(east, decider, "g", False, 0, 1)
# QOL U1: wires made and removed are undo entries (wiring.lua), with what and how many (hist n, nm).
send({"t": "wire", "k": "g", "a": end(const), "b": end(lamp)})
step(2)
hist = of_type(take(), "hist")
check(hist and hist[-1]["what"] == "wire" and hist[-1].get("n") == 1 and hist[-1].get("nm") == "green",
      f"U1: a wire made is an undo entry: {hist}")
send({"t": "undo", "h": hist[-1]["h"] if hist else 0})
step(2)
upd = {m["e"][0]: m["e"] for m in of_type(take(), "upd")}
check(lamp[0] in upd and "g" not in (upd[lamp[0]][5:] or [{}])[0], f"U1: undo takes the wire away: {upd.get(lamp[0])}")
send({"t": "redo", "h": hist[-1]["h"] if hist else 0})
step(2)
upd = {m["e"][0]: m["e"] for m in of_type(take(), "upd")}
check(upd.get(lamp[0], [0] * 6)[5:] and upd[lamp[0]][5].get("g") == [const[0]], f"U1: redo makes it again: {upd.get(lamp[0])}")
send({"t": "undo", "h": hist[-1]["h"] if hist else 0})
step(2)
take()
# Tiles laid in one drag (st) are one entry; undo puts the ground back (the mock has no robots).
send({"t": "tile", "item": "concrete", "x": 256 * 14 + 128, "y": 256 * 6 + 128, "n": 1, "st": 5})
send({"t": "tile", "item": "concrete", "x": 256 * 15 + 128, "y": 256 * 6 + 128, "n": 1, "st": 5})
step(2)
hist = of_type(take(), "hist")
check(len(hist) == 2 and hist[0]["h"] == hist[1]["h"] and hist[-1]["what"] == "tiles" and hist[-1].get("n") == 2
      and hist[-1].get("nm") == "concrete", f"U1: a drag of tiles is one entry, sent again as it grows: {hist}")
send({"t": "undo", "h": hist[-1]["h"] if hist else 0})
step(2)
flat = [v for m in of_type(take(), "tiles") for v in m["l"]]
check(len(flat) == 6 and flat[2] != mock_server.TID["concrete"] and flat[5] != mock_server.TID["concrete"],
      f"U1: undo takes the tiles up again: {flat}")
send({"t": "redo", "h": hist[-1]["h"] if hist else 0})
step(2)
flat = [v for m in of_type(take(), "tiles") for v in m["l"]]
check(flat[2::3] == [mock_server.TID["concrete"]] * 2, f"and redo lays them again: {flat}")
send({"t": "tile_mine", "x": 256 * 14 + 128, "y": 256 * 6 + 128, "n": 2, "st": 6})
step(2)
hist = of_type(take(), "hist")
check(hist and hist[-1]["what"] == "tile removal" and hist[-1].get("n") == 2, f"U1: tiles mined are an entry too: {hist}")
send({"t": "close"})
game.player["x"], game.player["y"] = -3.0, 0.5
step(2)
take()

# QOL U2: a deconstruction planner with the depleted-drill filter (depleted_drills.lua) marks only the mining
# drills with nothing under them.
dd_full = game.add(mock_server.Entity(game._unit(), "electric-mining-drill", 60.5, 60.5, 0, {}))
game.add(mock_server.Entity(0, "iron-ore", 60.5, 60.5, 0, {}))
dd_empty = game.add(mock_server.Entity(game._unit(), "electric-mining-drill", 68.5, 60.5, 0, {}))
dd_chest = game.add(mock_server.Entity(game._unit(), "wooden-chest", 72.5, 60.5, 0, {}))
send({"t": "bp_set", "q": 81, "i": 0, "s": mock_server.bp_encode(
    {"deconstruction_planner": {"item": "deconstruction-planner", "settings": {"zenith_depleted_drills": True}}})})
step(2)
ok = of_type(take(), "bp_ok")
dd_slot = ok[-1]["i"] if ok else 0
send({"t": "decon", "i": dd_slot, "x1": 256 * 56, "y1": 256 * 56, "x2": 256 * 76, "y2": 256 * 64, "cancel": 0})
step(2)
hist = of_type(take(), "hist")
check(dd_empty.extra.get("d") == 1 and "d" not in dd_full.extra and "d" not in dd_chest.extra and hist and hist[-1].get("n") == 1,
      f"U2: the depleted-drill filter marks only the drill with no ore under it: {hist}")
send({"t": "decon", "i": dd_slot, "x1": 256 * 56, "y1": 256 * 56, "x2": 256 * 76, "y2": 256 * 64, "cancel": 1})
step(2)
take()

# map: charts and tags
send({"t": "map", "cx1": 0, "cy1": 0, "cx2": 0, "cy2": 0, "res": 2})
send({"t": "map", "cx1": 9, "cy1": 0, "cx2": 10, "cy2": 0, "res": 2})
step(2)
msgs = take()
check(not [m for m in of_type(msgs, "chart") if (m["cx"], m["cy"]) == (0, 0)], "a new map request replaces the last one")
charts = {(m["cx"], m["cy"]): m for m in of_type(msgs, "chart")}
check(charts.get((10, 0), {}).get("n") == 0, "chunks far from the start aren't charted")
send({"t": "map", "cx1": 0, "cy1": 0, "cx2": 0, "cy2": 0, "res": 2})
step(2)
msgs = take()
c00 = next((m for m in of_type(msgs, "chart") if (m["cx"], m["cy"]) == (0, 0)), None)
check(c00 and c00["n"] == 16 and c00["pal"][c00["px"][1 * 16 + 2]] == [250, 200, 40],
      f"the starter belt is on the map: {c00 and c00['pal']}")
check(of_type(msgs, "tags"), "a map request sends the tags")
# chart_same: asked again with the picture's stamp, an unchanged chunk comes back as `same`.
st00 = c00.get("st") if c00 else None
send({"t": "map", "cx1": 0, "cy1": 0, "cx2": 0, "cy2": 0, "res": 2, "h": [[0, 0, st00]]})
step(2)
again00 = next((m for m in of_type(take(), "chart") if (m["cx"], m["cy"]) == (0, 0)), None)
check(isinstance(st00, int) and again00 and again00.get("same") == st00 and "px" not in again00,
      f"a chart carries its stamp, and an unchanged one asked with it comes back as same: {st00} {again00 and sorted(again00)}")
send({"t": "map", "cx1": -1, "cy1": -1, "cx2": 0, "cy2": 0, "res": 4})
step(3)
ov = [r for m in of_type(take(), "chart") for r in m.get("ov", [])]
check(any(r[0] == "e" and r[3] == 2.5 for r in ov), f"charts carry the map view's layers (poles): {ov[:4]}")
send({"t": "unghost", "q": 3, "x": 300 * 256, "y": 300 * 256})
step(1)
check([(m["q"], m["n"]) for m in of_type(take(), "unghost")] == [(3, 0)], "unghost with no ghost there answers n = 0")
# The 2D map's click: `pick` answers the building under a point of the map (the nearest centre), or nothing; the
# client then opens it with `rv`, from afar where radars cover it.
send({"t": "pick", "q": 8, "x": int(5.5 * 256) + 40, "y": int(10.5 * 256) - 40, "r": 64})
step(1)
pk = of_type(take(), "pick")
check(pk and pk[0]["q"] == 8 and pk[0].get("u") == chest[0] and pk[0]["p"] == protos["wooden-chest"] and pk[0]["x"] == chest[2],
      f"pick names the chest under the point: {pk}")
send({"t": "pick", "q": 9, "x": 300 * 256, "y": 300 * 256, "r": 64})
step(1)
pk = of_type(take(), "pick")
check(pk and pk[0]["q"] == 9 and "u" not in pk[0], f"pick with nothing there carries no unit: {pk}")
# G12: the hover panel's beacon effects (`hinfo`), with --beacon's beacon by the starter assemblers.
hb = game.add(mock_server.Entity(game._unit(), "beacon", 8.5, -6.5))
send({"t": "hinfo", "q": 6, "u": hb.unit, "p": 0, "x": 0, "y": 0})
send({"t": "hinfo", "q": 7, "u": find_ent("assembling-machine-1", 8.5, -2.5)[0], "p": 0, "x": 0, "y": 0})
step(1)
hi = {m["q"]: m for m in of_type(take(), "hinfo")}
check(hi.get(6, {}).get("eff") == {"sp": 1000, "co": 1400} and hi[6].get("n") == 1 and hi[6].get("m") == [["speed-module-3", 2]]
      and hi.get(7, {}).get("b") == 1 and hi[7].get("eff") == {"sp": 1500, "co": 2100},
      f"hinfo: a beacon's effects and the machines it reaches, a machine's beacons: {hi}")
el = hi.get(7, {}).get("el", {})
check(el.get("mx") == 77500 and el.get("mn") == 2500 and el.get("b", 0) > 0 and 0 <= el.get("e", -1) <= el["b"]
      and hi.get(6, {}).get("el", {}).get("mn") == 0,
      f"hinfo: an assembler's and a beacon's electricity (H20): {hi}")
hi_io = hi.get(7, {}).get("io", {})
hi_recipe = game.machines.get(find_ent("assembling-machine-1", 8.5, -2.5)[0], {}).get("recipe")
check(hi_io.get("o", [[None, None]])[0][:2] == ["item", hi_recipe] and hi_io.get("i") and all(r[2] > 0 for r in hi_io["i"] + hi_io["o"]),
      f"hinfo: an assembler's ingredients and products a second (J15): {hi_io} ({hi_recipe})")
check(hi[7].get("cs") == 500 and hi[7].get("ms") == 1000 and "ms" not in hi[6],
      f"hinfo: speed and duration follow the mock's craft clock: {hi}")
# The mock gallery's fluid recipes use local boxes, including empty outputs.
refinery = game.add(mock_server.Entity(game._unit(), "oil-refinery", -30.5, 35.5))
game.machines[refinery.unit] = {"recipe": "advanced-oil-processing", "status": "full_output", "inv": {},
                                "fb": [["water", 22, 40, 15], ["heavy-oil", 0, 100, 25]],
                                "finished": 7, "last": "Engineer", "hp": 325, "maxhp": 350,
                                "rawq": -100, "pollution": 7600}
wet = game.hover_info({"u": refinery.unit, "q": 91})
check([wet.get(k) for k in ("reason", "finished", "last", "hp", "maxhp", "rawq", "pollution")]
      == ["full_output", 7, "Engineer", 325, 350, -100, 7600],
      f"hinfo: detailed machine fields are independent of fluid and output counts: {wet}")
check(wet.get("st") == "full" and wet.get("io", {}).get("i", [[]])[0][:2] == ["fluid", "water"]
      and wet.get("fl") == [{"fluid": "water", "amount": 22, "capacity": 40, "temperature": 15, "role": "input"},
                           {"fluid": "heavy-oil", "amount": 0, "capacity": 100, "temperature": 25, "role": "output"}],
      f"hinfo: typed fluid recipe, blocked output, local storage by role: {wet}")
game.remove(refinery)
game.remove(hb)
rp = game.add(mock_server.Entity(game._unit(), "roboport", 60.0, -6.0))
send({"t": "hinfo", "q": 8, "u": game.roboport.unit, "p": 0, "x": 0, "y": 0})
step(1)
hr = {m["q"]: m for m in of_type(take(), "hinfo")}.get(8, {})
check(hr.get("rn") == [60 * 256, -6 * 256], f"hinfo: a roboport's links to the roboports beside it (H14): {hr}")
lchest = game.add(mock_server.Entity(game._unit(), "requester-chest", 64.5, -2.5))
check(game.hover_info({"u": lchest.unit, "q": 9}).get("rn", [])[:2] == [60 * 256, -6 * 256],
      f"hinfo: a logistic chest's nearest roboport first: {game.hover_info({'u': lchest.unit, 'q': 9})}")
game.remove(lchest)
game.remove(rp)
step(1)
take()
send({"t": "cmd", "id": 4, "text": "/version"})
send({"t": "cmd", "id": 5, "text": "/editor"})
step(1)
cmdr = {m["id"]: m for m in of_type(take(), "cmdr")}
check(cmdr.get(4, {}).get("l") == ["2.1.23"] and cmdr.get(5, {}).get("ok") == 0, f"cmd: the mock answers the bridge's console commands: {cmdr}")
send({"t": "cmd", "id": 6, "text": "/f3d-debug daytime 0.5"})
send({"t": "cmd", "id": 7, "text": "/f3d-debug freeze on"})
send({"t": "cmd", "id": 8, "text": "/f3d-debug speed 2"})
step(30)
cmdr = {m["id"]: m for m in of_type(take(), "cmdr")}
dbg = cmdr.get(8, {}).get("dbg", {})
check(dbg.get("dt") == 0.5 and dbg.get("fz") == 1 and dbg.get("sp") == 2 and abs(game.daytime() - 0.5) < 1e-9,
      f"cmd /f3d-debug: the mock's time of day, frozen, and speed, in the reply's dbg: {cmdr.get(8)}")
send({"t": "cmd", "id": 9, "text": "/f3d-debug freeze off"})
send({"t": "cmd", "id": 10, "text": "/f3d-debug speed 1"})
step(1)
take()
send({"t": "mtr"})
step(1)
mtr = of_type(take(), "mtr")
check(mtr and len(mtr[-1]["l"]) == 18 and mtr[-1]["l"][5] == 0xEB1200, f"mtr: the mock's train, three carriages: {mtr[-1:]}")
send({"t": "mrp", "q": 2})
send({"t": "lpad", "si": 1, "q": 3})
step(1)
msgs = take()
rp = of_type(msgs, "mrp")
check(rp and rp[-1]["last"] == 1 and rp[-1]["q"] == 2 and rp[-1]["l"][:4] == [22 * 256, -6 * 256, 25 * 256, 55 * 256],
      f"mrp: the mock's roboport with its logistic and construction radius: {rp[-1:]}")
lp = of_type(msgs, "lpad")
check(lp and lp[-1]["q"] == 3 and (lp[-1].get("x"), lp[-1].get("y")) == (-6 * 256, -21 * 256),
      f"lpad: Nauvis' landing pad: {lp[-1:]}")
send({"t": "tag_add", "x": 5 * 256, "y": 6 * 256, "text": "belt", "icon": ["item", "transport-belt"]})
send({"t": "tag_add", "x": 500 * 256, "y": 0, "text": "far"})
step(2)
msgs = take()
tags = of_type(msgs, "tags")
check(tags and tags[-1]["l"] == [[1, 5 * 256, 6 * 256, "belt", "item", "transport-belt"]], f"tag_add: {tags[-1:]}")
check(any("Can't put a tag there" in m["text"] for m in of_type(msgs, "msg")), "no tags where it isn't charted")
send({"t": "tag_del", "id": 1})
step(2)
tags = of_type(take(), "tags")
check(tags and tags[-1]["l"] == [], "tag_del removes it")
# M5: tag_move puts the same tag elsewhere (charted ground only); M4: msearch finds the world's machines by recipe,
# its ore in 8-tile cells and its stops by name.
send({"t": "tag_add", "x": 5 * 256, "y": 6 * 256, "text": "moved"})
step(2)
tags = of_type(take(), "tags")
moved_id = tags[-1]["l"][0][0] if tags and tags[-1]["l"] else 0
send({"t": "tag_move", "id": moved_id, "x": 9 * 256, "y": 10 * 256})
step(2)
tags = of_type(take(), "tags")
check(tags and tags[-1]["l"] == [[moved_id, 9 * 256, 10 * 256, "moved", "", ""]], f"tag_move: {tags[-1:]}")
send({"t": "tag_del", "id": moved_id})
send({"t": "msearch", "q": 4, "s": "gear", "n": ["iron-gear-wheel"]})
send({"t": "msearch", "q": 5, "s": "iron", "n": ["iron-ore"]})
send({"t": "msearch", "q": 6, "s": "west"})
step(2)
found = {m["q"]: m for m in of_type(take(), "msearch")}
check(set(found) == {4, 5, 6} and found[4]["p"] and all(r[0] == "iron-gear-wheel" for r in found[4]["p"]),
      f"msearch: the mock's assemblers making gears: {found.get(4)}")
check(found[5]["res"] and all(r[0] == "iron-ore" for r in found[5]["res"]) and [s[0] for s in found[6]["st"]] == ["West"],
      f"msearch: the iron ore's patches, the stop named West: {found.get(5, {}).get('res', [])[:1]} {found.get(6)}")
send({"t": "map", "cx1": -1, "cy1": -1, "cx2": 0, "cy2": 0, "res": 4, "si": 2})
send({"t": "tag_add", "x": 3 * 256, "y": 3 * 256, "text": "hub", "si": 2})
step(3)
msgs = take()
charts = [m for m in of_type(msgs, "chart") if m.get("si") == 2 and m["n"] > 0]
tags = of_type(msgs, "tags")
check(len(charts) == 4 and tags and tags[-1]["si"] == 2 and tags[-1]["l"][0][3] == "hub",
      f"the map of the platform from Nauvis (si 2), with its own tags: {len(charts)} charts, {tags[-1:]}")

# two clients at once: the second on its own port gets its own handshake, character and chunks,
# and each sees the other's character as a mover
client2 = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
client2.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 8 * 1024 * 1024)
client2.bind(("127.0.0.1", 0))
client2.setblocking(False)


def take2():
    out = []
    while True:
        try:
            data, _ = client2.recvfrom(65536)
        except BlockingIOError:
            return out
        msg = json.loads(data)
        for problem in protocol.problems(msg):
            check(False, f"protocol (second client): {problem}")
        out.append(msg)


take()
client2.sendto(json.dumps({"t": "hello", "v": 1, "sid": "second", "w": 0}).encode(), server)
step(3)
msgs2 = take2()
w2 = of_type(msgs2, "welcome")
check(w2 and w2[0]["u"] != game.player["unit"] and of_type(msgs2, "protos") and not of_type(take(), "welcome"),
      f"a second client gets its own welcome and character; the first gets no new handshake: {w2}")
client2.sendto(json.dumps({"t": "sub", "c": [[0, 0]]}).encode(), server)
client2.sendto(json.dumps({"t": "focus", "x": 0, "y": 0, "r": 48}).encode(), server)
msgs1, msgs2 = [], []
for _ in range(10):
    client2.sendto(json.dumps({"t": "hello", "v": 1, "sid": "second", "w": 1}).encode(), server)
    step(6)
    # Both read every few ticks: Linux caps a socket's receive buffer near 208 KB, and a client
    # that waits too long loses datagrams (a "sequence gap" in CI).
    msgs1 += take()
    msgs2 += take2()
check(of_type(msgs2, "chunk") and not of_type(msgs1, "chunk"), "each client gets the chunks it subscribed to")
mv2 = [m for m in of_type(msgs2, "mv")]
seen2 = set()
for m in mv2:
    prev = [0, 0, 0, 0]
    for r in m["l"]:
        if m.get("z") == 1:
            r = [p + d for p, d in zip(prev, r[:4])] + r[4:]
            prev = r[:4]
        seen2.add(r[0])
seen1 = {r[0] for m in of_type(msgs1, "mv") for r in m["l"]}  # take() already decoded the first client's
check(game.player["unit"] in seen2 and w2[0]["u"] in seen1, f"each sees the other's character as a mover")
# The add-on link (`ext`, mock_link.py): `who` from the second client answers it alone, with its character.
client2.sendto(json.dumps({"t": "ext", "ch": "zenith-link-test", "d": {"who": 1}}).encode(), server)
step(2)
who2, who1 = of_type(take2(), "ext"), of_type(take(), "ext")
check(who2 and who2[-1]["d"]["unit"] == w2[0]["u"] and who2[-1]["d"]["client"] == client2.getsockname()[1] and not who1,
      f"link: the second client's `who` names its own client and character, answered to it alone: {who2} {who1}")
client2.sendto(json.dumps({"t": "bye"}).encode(), server)
step(2)
check(not game.extras, "bye drops the second client only")
check(game.client is not None, "and the first stays")
client2.close()

# trains: stops, tr, train screens and schedules
west = game.entities[next(k for k, e in game.entities.items() if e.name == "train-stop" and e.extra.get("n") == "West")]
loco = game.mover_entity(700)
game.player["x"], game.player["y"] = loco.x, loco.y - 3
send({"t": "focus", "x": int(loco.x * 256), "y": int(loco.y * 256), "r": 48})
step(31)
msgs = take()
tr = of_type(msgs, "tr")
check(tr and tr[-1]["l"] and tr[-1]["l"][0][6] == [700, 701, 702] and tr[-1]["l"][0][5] in ("East", "West"),
      f"tr: the train near the focus, its carriages and where it is heading: {tr[-1:]}")
# The 3D remote view far from the character: the train runs through the starter roboport's
# construction area, which counts as seen (H13); with the roboport away no radar sees it.
game.player["x"] -= 300
while not 0 < loco.x < 40:  # (well inside that area: it runs on meanwhile)
    step(1)
    take()
    loco = game.mover_entity(700)
send({"t": "focus", "x": int(loco.x * 256), "y": int(loco.y * 256), "r": 48, "rv": 1})
step(62)
units = {rec[0] for m in of_type(take(), "mv") for rec in m["l"]}
check(700 in units, f"remote view: movers in a roboport's construction area are sent: {sorted(units)[:5]}")
robo_x = game.roboport.x
game.roboport.x = 5000.0
step(62)
msgs = take()
units = {rec[0] for m in of_type(msgs, "mv") for rec in m["l"]}
cov = of_type(msgs, "cov")
check(700 not in units and cov and cov[-1]["l"] == [] and cov[-1]["cr"] == 96,
      f"remote view: movers no radar sees aren't sent, and cov says what is seen: {sorted(units)[:5]} {cov[-1:]}")
game.roboport.x = robo_x
send({"t": "focus", "x": int(loco.x * 256), "y": int(loco.y * 256), "r": 48})
step(4)
check(700 in {rec[0] for m in of_type(take(), "mv") for rec in m["l"]}, "outside the remote view the train is sent again")
game.player["x"] += 300
loco = game.mover_entity(700)
game.player["x"], game.player["y"] = loco.x, loco.y - 3
send({"t": "open", "u": 700, "p": protos["locomotive"], "x": int(loco.x * 256), "y": int(loco.y * 256)})
step(2)
g = [m for m in of_type(take(), "gui") if m["u"] == 700]
check(g and g[-1]["kind"] == "train" and g[-1]["tr"]["sched"]["records"][0]["station"] == "East" and g[-1]["inv"]["fuel"] == [["coal", 20]],
      f"a locomotive's screen: schedule and fuel: {g[-1:]}")
records = [{"station": "West", "wait_conditions": [{"type": "full", "compare_type": "or"}]}]
send({"t": "set_schedule", "u": 700, "records": records})
send({"t": "train_mode", "u": 700, "auto": 0})
send({"t": "set_stop", "u": 700, "name": "nope"})
game.player["x"], game.player["y"] = game.mover_entity(700).x, loco.y - 3
step(2)
msgs = take()
g = [m for m in of_type(msgs, "gui") if m["u"] == 700]
check(g and g[-1]["tr"]["sched"]["records"] == records and g[-1]["tr"]["manual"] == 1, f"set_schedule and train_mode: {g[-1:]}")
check(any(m["text"] == "That isn't a train stop" for m in of_type(msgs, "msg")), "set_stop on a train is refused")
check(g and g[-1]["tr"]["cargo"] and g[-1]["tr"]["fuel"] == [["coal", 20]] and "East" in g[-1]["tr"]["stops"] and len(g[-1]["tr"]["pos"]) == 2,
      "a train's screen: its cargo, fuel, the stops to go to and where it is")
send({"t": "set_interrupts", "u": 700, "interrupts": [{"name": "Fuel", "conditions": [{"type": "fuel_item_count_any", "compare_type": "and"}],
                                                       "targets": [{"station": "East"}], "inside_interrupt": False}]})
send({"t": "train_temp", "u": 700, "station": "East"})
game.player["x"], game.player["y"] = game.mover_entity(700).x, game.mover_entity(700).y - 3
step(2)
g = [m for m in of_type(take(), "gui") if m["u"] == 700]
sch = g[-1]["tr"]["sched"] if g else {}
check(sch.get("interrupts") and sch["interrupts"][0]["name"] == "Fuel" and sch["records"][sch["current"] - 1].get("temporary"),
      f"set_interrupts and train_temp: {sch}")
check(sch.get("records") and sch["records"][sch["current"] - 1].get("wait_conditions") == [{"type": "time", "compare_type": "and", "ticks": 300}],
      f"train_temp: a temporary stop waits Factorio's 5 s: {sch}")
check(g and g[-1]["tr"].get("ints") == ["Fuel", "Unload anything"], f"tr.ints: the force's interrupt names: {g[-1]['tr'].get('ints') if g else None}")
send({"t": "set_interrupts", "u": 700, "interrupts": sch.get("interrupts", []) + [
    {"name": "Unload anything", "conditions": [], "targets": [], "inside_interrupt": False}]})
send({"t": "rename_interrupt", "u": 700, "old": "Fuel", "new": "Unload anything"})
send({"t": "rename_interrupt", "u": 700, "old": "Fuel", "new": "Refuel"})
step(2)
got = take()
g = [m for m in of_type(got, "gui") if m["u"] == 700]
ints = g[-1]["tr"]["sched"]["interrupts"] if g else []
check([i["name"] for i in ints] == ["Refuel", "Unload anything"] and ints[1]["targets"][0]["station"] == "[virtual-signal=signal-item-parameter] Unload"
      and ints[1]["conditions"][0]["condition"]["first_signal"]["name"] == "signal-item-parameter"
      and any(m["text"] == "Interrupt names must be unique." for m in of_type(got, "msg")),
      f"one of the force's interrupts added by name comes with its wildcards; rename_interrupt refuses a used name: {ints}")
# TRAIN-GAPS S3/S4/S7: Change station, Add station by name or a Shift+click near a stop, the missing stop (sx), tra.
waits = [{"type": "time", "compare_type": "or", "ticks": 1800}]
send({"t": "set_schedule", "u": 700, "records": [{"station": "East", "wait_conditions": waits}, {"station": "Gone", "wait_conditions": waits}]})
send({"t": "train_station", "u": 700, "i": 1, "station": "West"})
send({"t": "train_add_stop", "u": 700, "station": "East", "waits": waits})
send({"t": "train_add_stop", "u": 700, "x": int(west.x * 256), "y": int(west.y * 256), "r": 512, "waits": waits})
send({"t": "train_access", "u": 700})
game.player["x"], game.player["y"] = game.mover_entity(700).x, game.mover_entity(700).y - 3
step(2)
msgs = take()
g = [m for m in of_type(msgs, "gui") if m["u"] == 700]
tr = g[-1]["tr"] if g else {}
recs = tr.get("sched", {}).get("records", [])
check([r.get("station") for r in recs] == ["West", "Gone", "East", "West"] and recs[0].get("wait_conditions") == waits
      and tr.get("sx") == ["Gone"], f"train_station keeps the waits, train_add_stop by name and near a stop, sx: {tr}")
check(of_type(msgs, "tra") and of_type(msgs, "tra")[-1]["l"] == [], f"train_access answers tra: {of_type(msgs, 'tra')}")
send({"t": "trains_list"})
step(1)
trl = of_type(take(), "trl")
check(trl and trl[-1]["l"][0][0] == 1 and trl[-1]["l"][0][6] == 700, f"trains_list: the overview (trl): {trl}")
check(trl and trl[-1]["l"][0][14] == [r["station"] for r in game.train["records"] if r.get("station") and not r.get("temporary")],
      f"trl: the train's route, its stops without the temporary one (O1): {trl}")
send({"t": "stations_list"})
step(1)
tsl = [r for m in of_type(take(), "tsl") for r in m["l"]]
check(any(r[1] == "West" and r[2] == 1 for r in tsl) and any(r[1] == "East" for r in tsl), f"stations_list: the stops by name (tsl, O2): {tsl}")
send({"t": "set_schedule", "u": 700, "records": records})
send({"t": "train_mode", "u": 700, "auto": 1})
step(1)
take()
send({"t": "train_path", "id": 1})
step(1)
tp = of_type(take(), "tpath")
check(tp and tp[-1]["id"] == 1 and tp[-1]["l"] and tp[-1]["l"][0][0] == 1 and tp[-1]["l"][0][2] == -48 * 256,
      f"train_path: the train's path along its rail to its stop (O3): {tp}")
game.player["x"], game.player["y"] = west.x, west.y + 2
send({"t": "open", "u": west.unit, "p": protos["train-stop"], "x": int(west.x * 256), "y": int(west.y * 256)})
send({"t": "set_stop", "u": west.unit, "name": "Smelting", "limit": 1})
step(2)
g = [m for m in of_type(take(), "gui") if m["u"] == west.unit]
st = g[-1]["stop"] if g else {}
check(g and g[-1]["kind"] == "stop" and st["name"] == "Smelting" and st["limit"] == 1 and st["count"] == 0 and st["pri"] == 50,
      f"a train stop's screen and set_stop: {g[-1:]}")
send({"t": "set_stop", "u": west.unit, "pri": 70, "cb": {"en": 1, "send": 0}})
step(2)
st = [m for m in of_type(take(), "gui") if m["u"] == west.unit][-1]["stop"]
check(st["pri"] == 70 and st["cb"]["en"] == 1 and st["cb"]["send"] == 0, f"set_stop: priority and circuit settings: {st}")
send({"t": "close"})
game.player["x"], game.player["y"] = -3.0, 0.5
send({"t": "focus", "x": -3 * 256, "y": 128, "r": 48})
step(2)
take()

# logistics: the character's requests, the network, chests, the roboport, robot cargo
clog = of_type(hs_msgs, "clog")
check(clog and clog[-1]["on"] == 1 and clog[-1]["trash"] == 0 and clog[-1]["l"] == [] and len(clog[-1]["sec"]) == 1,
      f"clog comes with the handshake, with its one section: {clog}")
check(of_type(hs_msgs, "ccol") and of_type(hs_msgs, "ccol")[-1]["c"] == [255, 161, 66], "ccol: the character's colour at the handshake")
send({"t": "set_char_color", "c": [20, 40, 250]})
step(2)
check(of_type(take(), "ccol")[-1:] and game.char_color == [20, 40, 250], "set_char_color changes the character's colour")
send({"t": "set_section", "u": 0, "i": 0, "g": "Mall"})
step(2)
clog = of_type(take(), "clog")
check(clog and [x["g"] for x in clog[-1]["sec"]] == ["", "Mall"], f"set_section u=0 adds a character section: {clog[-1:]}")
for change in ({"now": ["iron-plate", "normal", 5, -1, "", -1]}, {"now": ["coal", "normal", 7, -1, "", -1]},
               {"was": ["iron-plate", "normal", 5, -1, "", -1], "now": ["iron-plate", "normal", 9, -1, "", -1]},
               {"was": ["coal", "normal", 7, -1, "", -1]}):
    send({"t": "set_section", "u": 0, "i": 2, **change})
step(2)
clog = of_type(take(), "clog")
check(clog and clog[-1]["sec"][1]["f"] == [["iron-plate", "normal", 9, -1, "", -1]] and clog[-1]["sec"][1]["n"] == 1,
      f"set_section was and now change one request: {clog[-1:]}")
send({"t": "set_section", "u": 0, "i": 2, "del": 1})
step(2)
clog = of_type(take(), "clog")
check(clog and len(clog[-1]["sec"]) == 1, "and del removes it")
send({"t": "set_char_requests", "l": [["iron-plate", 50, 100]], "trash": 1})
step(2)
clog = of_type(take(), "clog")
check(clog and clog[-1]["l"] == [["iron-plate", 50, 100]] and clog[-1]["trash"] == 1, f"set_char_requests: {clog}")
req = next(r for r in ents if r[1] == protos["requester-chest"])
sto = next(r for r in ents if r[1] == protos["storage-chest"])
port = next(r for r in ents if r[1] == protos["roboport"])
game.player["x"], game.player["y"] = 20.0, -1.0
send({"t": "focus", "x": 20 * 256, "y": -1 * 256, "r": 48})
send({"t": "open", "u": req[0], "p": req[1], "x": req[2], "y": req[3]})
send({"t": "set_requests", "u": req[0], "l": [["iron-gear-wheel", 20, -1]]})
step(61)
msgs = take()
g = [m for m in of_type(msgs, "gui") if m["u"] == req[0]]
check(g and g[-1]["lg"]["requests"] == [["iron-gear-wheel", 20, -1]] and g[-1]["lg"]["net"]["items"][0] == ["iron-plate", 120],
      f"a requester chest: requests and the network's contents: {g[-1:]}")
ln = of_type(msgs, "ln")
check(ln and ln[-1]["id"] == 1 and ln[-1]["log"] == [3, 3], f"ln inside the roboport's area: {ln[-1:]}")
check(any(m["l"] for m in of_type(msgs, "rc")), "rc: shuttling robots carry plates")
send({"t": "open", "u": sto[0], "p": sto[1], "x": sto[2], "y": sto[3]})
send({"t": "set_storage_filter", "u": sto[0], "item": "copper-plate"})
step(2)
g = [m for m in of_type(take(), "gui") if m["u"] == sto[0]]
check(g and g[-1]["lg"] == dict(g[-1]["lg"], mode="storage", filter="copper-plate"), f"a storage chest's filter: {g[-1:]}")
send({"t": "open", "u": port[0], "p": port[1], "x": port[2], "y": port[3]})
step(2)
g = [m for m in of_type(take(), "gui") if m["u"] == port[0]]
check(g and g[-1]["kind"] == "roboport" and g[-1]["inv"]["robots"] == [["logistic-robot", 3]], f"the roboport's screen: {g[-1:]}")
send({"t": "close"})
game.player["x"], game.player["y"] = -3.0, 0.5
send({"t": "focus", "x": -3 * 256, "y": 128, "r": 48})
step(2)
take()

# fluids, wires and power
fids = {rec[1]: rec[0] for rec in [r for m in of_type(hs_msgs, "fprotos") for r in m["l"]]}
check({"water", "steam"} <= set(fids), "fluid prototypes are sent")
poles = [r for r in ents if r[1] == protos["small-electric-pole"]]
check(len(poles) == 3 and all(len(r) == 6 and r[5].get("w") for r in poles), "poles list their copper wires")
game.player["x"], game.player["y"] = -9.0, -9.0
send({"t": "focus", "x": -9 * 256, "y": -9 * 256, "r": 48})
step(61)
msgs = take()
fl = of_type(msgs, "fl")[-1]["l"] if of_type(msgs, "fl") else []
boxes = [fl[i:i + 6] for i in range(0, len(fl), 6)]
check(any(b[2] == fids["steam"] and b[5] == 165 for b in boxes) and any(b[2] == fids["water"] for b in boxes),
      f"fl: water in the pipes and boiler, steam at 165 degrees: {boxes[:3]}")
pipes = [r for r in ents if r[1] == protos["pipe"] and r[2] == int(-10.5 * 256)]  # the boiler's (not N9's overextended line)
check(sorted(r[5].get("pc") for r in pipes) == [4, 5, 5, 5], f"pipes say which sides connect (north and south, the open end only south): {[r[5] for r in pipes]}")
ht = of_type(msgs, "ht")[-1]["l"] if of_type(msgs, "ht") else []
check(len(ht) == 8 and ht[1] == 600, f"ht: heat pipe temperatures: {ht}")
check(of_type(msgs, "ht")[-1].get("hr") == [protos["heating-tower"], 50, 1000], "ht: hr, the range of a glow that isn't 350 to 1000 degrees")
pw = of_type(msgs, "pw")[-1]["l"] if of_type(msgs, "pw") else []
check(2 in pw[1::2], f"pw: 2 for the lamp nobody wired up: {pw}")
boiler = next(r for r in ents if r[1] == protos["boiler"])
send({"t": "open", "u": boiler[0], "p": boiler[1], "x": boiler[2], "y": boiler[3]})
step(2)
g = [m for m in of_type(take(), "gui") if m["u"] == boiler[0]]
check(g and g[-1].get("fb", [[None]])[0][0] == "water" and g[-1].get("status") == "working", f"gui: the boiler's fluid boxes: {g[-1:]}")
send({"t": "close"})
# A whole low-power cycle (low_power_now), whatever tick this starts on, read as it goes: 20 s
# unread overflow a CI runner's receive buffer.
pw = []
for _ in range(20):
    step(60)
    pw += [m["l"] for m in of_type(take(), "pw")]
check(any(l[1:2] == [1] for l in pw), f"pw: an assembler runs low on power now and then: {pw[-1:]}")
game.player["x"], game.player["y"] = -3.0, 0.5
send({"t": "focus", "x": 0, "y": 0, "r": 48})
step(2)
take()

# the space platform: up, its deck, a trip, back down
tile_ids = {rec[1]: rec[0] for m in of_type(hs_msgs, "tprotos") for rec in m["l"]}
step(60)
pm = of_type(take(), "plat")
check(pm and pm[-1]["on"] == 0 and pm[-1]["here"] == "nauvis" and pm[-1]["l"][0]["loc"] == "nauvis",
      f"plat: the mock's platform waits in orbit: {pm[-1:]}")
# H7: waiting at its stop with another next (nx), then done there and held for
# cargo on its way (waiting_for_departure), still at its stop.
game.platform.update(sched={"c": 1, "l": ["nauvis", "vulcanus"]}, pa=0, hold=True)
step(60)
rec = of_type(take(), "plat")[-1]["l"][0]
check(rec["st"] == "waiting_at_station" and rec["loc"] == "nauvis" and rec.get("nx") == "vulcanus",
      f"plat: waiting at Nauvis, Vulcanus next: {rec}")
game.platform["sched"]["c"] = 2
step(60)
rec = of_type(take(), "plat")[-1]["l"][0]
check(rec["st"] == "waiting_for_departure" and rec["loc"] == "nauvis" and rec.get("nx") == "vulcanus" and "to" not in rec,
      f"plat: done at Nauvis, held for its cargo before leaving for Vulcanus: {rec}")
game.platform.update(sched=None, pa=1, hold=False)
send({"t": "plat_board", "i": 1})
step(2)
msgs = take()
surf = of_type(msgs, "surface")
check(surf and surf[0]["pf"] == 1 and surf[0]["surface"] == "platform-1" and of_type(msgs, "plat")[-1]["on"] == 1,
      f"plat_board: surface, then plat with on = 1: {surf}")
send({"t": "sub", "c": [[0, 0], [-1, -1]]})
send({"t": "focus", "x": 0, "y": 0, "r": 48})
step(10)
msgs = take()
tiles = {t for m in of_type(msgs, "chunk") for t in m["tiles"][0::2]}
hub = [e for m in of_type(msgs, "ents") for e in m["e"] if e[1] == protos["space-platform-hub"]]
check(tiles == {tile_ids["space-platform-foundation"], tile_ids["empty-space"]} and len(hub) == 1,
      f"the platform's chunks: foundation, empty space and the hub: {tiles} {hub}")
asteroids = [r for m in of_type(msgs, "mv") for r in m["l"] if r[1] == protos["medium-metallic-asteroid"]]
check(asteroids and not [m for m in of_type(msgs, "bi") if m["l"]], f"asteroids fly past as movers, and no belt items from the planet: {len(asteroids)}")
send({"t": "plat_del", "i": 1})
step(2)
msgs = take()
check(any("passengers" in m["text"] for m in of_type(msgs, "msg")) and not game.platform.get("ends"), "plat_del: refused with the character on board")
send({"t": "plat_name", "i": 1, "n": "Second Orbiter"})
step(2)
msgs = take()
check(of_type(msgs, "plat")[-1]["l"][0]["n"] == "Second Orbiter" and any(r[3] == "Second Orbiter" for m in of_type(msgs, "surfs") for r in m["l"]),
      f"plat_name: the new name in plat and surfs: {of_type(msgs, 'plat')}")
send({"t": "plat_name", "i": 1, "n": "Mock Orbiter"})
step(601)
msgs = take()
check(any(m["l"] for m in of_type(msgs, "ptd")) and any(m["l"] for m in of_type(msgs, "pej")), "ptd and pej: damaged foundation and items thrown overboard")
game.platform.update(sched={"c": 1, "l": ["vulcanus"]}, pa=0)
step(60 * 16)
rec = of_type(take(), "plat")[-1]["l"][0]
check(rec["st"] == "on_the_path" and rec["from"] == "nauvis" and rec["to"] == "vulcanus" and 400 < rec["d"] < 600,
      f"plat: the platform travels: {rec}")
send({"t": "plat_board", "i": 0})
step(1)
check(any(m["text"] == "The platform must be stopped at a planet to drop to it" for m in of_type(take(), "msg")),
      "plat_board 0 is refused while travelling")
game.platform.update(sched={"c": 1, "l": ["nauvis"]}, pa=0)
send({"t": "plat_pause", "i": 1, "p": 1})
step(61)
rec = of_type(take(), "plat")[-1]["l"][0]
check(rec["st"] == "paused" and rec["sch"] == {"c": 1, "l": ["nauvis"]}, f"plat_pause and the new destination: {rec}")
game.platform.update(loc="nauvis", to=None, d=0.0)
game.platform["from"] = None
send({"t": "plat_board", "i": 0})
step(2)
surf = of_type(take(), "surface")
check(surf and surf[0].get("planet") == "nauvis" and game.surface == "nauvis", f"plat_board 0 drops back to the planet: {surf}")
send({"t": "plat_del", "i": 1})
step(2)
msgs = take()
pm = of_type(msgs, "plat")[-1]
check(pm["l"] == [] and pm["dl"][0][:2] == [1, "Mock Orbiter"] and pm["dl"][0][2] > 17000 and not any(r[4] == 1 for m in of_type(msgs, "surfs") for r in m["l"]),
      f"plat_del: the platform counts down in dl: {pm}")
send({"t": "plat_del", "i": 1, "c": 1})
step(2)
pm = of_type(take(), "plat")[-1]
check(pm["dl"] == [] and pm["l"][0]["i"] == 1, f"plat_del c: it is back: {pm}")
# Riding up (#10) and life in the hub (#17), then down by cargo pod, on the mock's short timeline.
send({"t": "ride", "u": 0, "to": 1})
step(4)
msgs = take()
me = of_type(msgs, "me")
check(me and me[-1].get("ps") == "awaiting_launch" and me[-1].get("up") == 1 and of_type(msgs, "rk"),
      f"ride: into the rocket's pod (me.pod, up 1) and the launch (rk): {me[-1:]}")
step(sum(n for _, n in mock_server.RIDE_UP[:2]) - 4)
me = of_type(take(), "me")
check(me and (me[-1]["gy"] - me[-1]["y"]) / 256 > 150, f"ride: the pod climbs north of the silo: {me[-1:]}")
step(sum(n for _, n in mock_server.RIDE_UP[2:]) + 4)
msgs = take()
surf = of_type(msgs, "surface")
me = of_type(msgs, "me")
check(surf and surf[0]["pf"] == 1 and me and me[-1].get("hub") and "pod" not in me[-1] and any(m.get("ps") == "parking" for m in me),
      f"ride: onto the platform and into its hub (me.hub): {surf} {me[-1:]}")
send({"t": "walk", "d": 4})
send({"t": "mine", "u": 0, "p": 0, "x": 0, "y": 0})
step(10)
msgs = take()
check(of_type(msgs, "me")[-1]["x"] == 0 and any(m["text"] == "Not from inside the hub" for m in of_type(msgs, "msg")),
      "in the hub: no walking or mining")
send({"t": "land"})
step(sum(n for _, n in mock_server.RIDE_DOWN) + 4)
msgs = take()
me = of_type(msgs, "me")
check(any(m.get("up") == 0 and m.get("ps") == "descending" for m in me) and "pod" not in me[-1] and "hub" not in me[-1]
      and of_type(msgs, "surface")[-1]["planet"] == "nauvis", f"land: from the hub down to Nauvis in a cargo pod: {me[-1:]}")
game.player["x"], game.player["y"] = -3.0, 0.5
send({"t": "sub", "c": [list(c) for c in wanted]})
send({"t": "focus", "x": 0, "y": 0, "r": 48})
step(80)
take()

# Factorio's world controls and entity windows: drop, fast transfer, settings, clipboard, Alt-mode,
# chat, statistics, inserter / splitter / chest bar screens
game.player["x"], game.player["y"] = 7.0, 0.0
step(2)
take()
ins = find_ent("inserter", 6.5, -2.5)
send(open_cmd(ins))
step(2)
g = screens(take(), ins)
check(g and g[-1]["kind"] == "inserter" and g[-1]["ins"]["n"] == 5, f"an inserter's screen with its filters: {g[-1:]}")
send({"t": "set_inserter", "u": ins[0], "f": ["iron-plate"], "m": "blacklist", "use": 1, "st": 2})
step(2)
g = screens(take(), ins)
check(g and g[-1]["ins"]["f"][0] == "iron-plate" and g[-1]["ins"]["m"] == "blacklist" and g[-1]["ins"]["st"] == 2,
      f"set_inserter: {g[-1:]}")
# Audit F126: a filter's quality and comparison, both ways.
send({"t": "set_inserter", "u": ins[0], "f": ["iron-plate"], "q": ["rare"], "qc": ["="]})
step(2)
g = screens(take(), ins)
check(g and g[-1]["ins"]["q"][0] == "rare" and g[-1]["ins"]["qc"][0] == "=", f"set_inserter takes a quality: {g[-1:]}")
send({"t": "set_inserter", "u": ins[0], "f": ["iron-plate"]})
step(2)
g = screens(take(), ins)
check(not g or g[-1]["ins"]["q"][0] == "rare", f"a name alone leaves a rare filter rare: {g[-1:]}")
send({"t": "set_inserter", "u": ins[0], "f": ["iron-plate"], "q": ["normal"], "qc": ["="]})
step(2)
g = screens(take(), ins)
check(g and "q" not in g[-1]["ins"], f"a plain filter again has no q: {g[-1:]}")
send({"t": "alt", "on": 1})
step(61)
ai = of_type(take(), "ai")
check(ai and [ins[0], "item", "iron-plate"] in ai[-1]["l"] and any(r[1] == "recipe" for r in ai[-1]["l"]),
      f"Alt-mode icons: recipes and inserter filters: {ai[-1:]}")
send({"t": "set_inserter", "u": ins[0], "f": ["iron-plate", "", "coal"], "m": "blacklist", "use": 1, "st": 2})
step(61)
msgs = take()
ai = of_type(msgs, "ai")
check(ai and [ins[0], "item", "iron-plate", ["coal"]] in ai[-1]["l"], f"Alt-mode: every filter of an inserter: {ai[-1:]}")
aiu = [row for m in of_type(msgs, "aiu") for row in m["l"]]
check([ins[0], "item", "iron-plate", ["coal"]] in aiu, f"#9: a changed filter goes out as aiu, Alt-mode on or not: {aiu}")
send({"t": "set_inserter", "u": ins[0], "f": ["iron-plate"], "m": "blacklist", "use": 1, "st": 2})
send({"t": "alt", "on": 0})
plates = game.player["inventory"]["iron-plate"]
send({"t": "fast", "u": asm[0], "p": asm[1], "x": asm[2], "y": asm[3]})
step(2)
check(last_inv(take()).get("iron-gear-wheel", 0) > 0, "Ctrl+click takes an assembler's output")
send({"t": "alt", "on": 1})
send(open_cmd(asm))
send({"t": "set_recipe", "u": asm[0], "recipe": ""})
step(61)
msgs = take()
ai = of_type(msgs, "ai")
check(ai and all(r[0] != asm[0] for r in ai[-1]["l"]), f"Alt-mode: nothing over a machine with no recipe: {ai[-1:]}")
check([asm[0], ""] in [row for m in of_type(msgs, "aiu") for row in m["l"]], "#9: and aiu clears its icon")
# A display panel's message over it (extra.dpm), and its change in aiu's dpm.
panel = find_ent("display-panel", 18.5, 8.5)
check(panel and len(panel) == 6 and panel[5].get("dpm") == ["item", "iron-plate", "Iron plates", 1],
      f"display panel: its record carries its message: {panel}")
game.player["x"], game.player["y"] = 17.0, 7.0
step(2)
send(open_cmd(panel))
send({"t": "set_panel", "u": panel[0], "text": "Copper", "icon": {"type": "virtual", "name": "signal-A"}, "show": 0})
step(61)
dpm = [row for m in of_type(take(), "aiu") for row in m.get("dpm", [])]
check([panel[0], "virtual", "signal-A", "Copper", 0] in dpm, f"display panel: set_panel goes out as aiu dpm: {dpm}")
send({"t": "set_panel", "u": panel[0], "text": "", "icon": {}})
step(61)
dpm = [row for m in of_type(take(), "aiu") for row in m.get("dpm", [])]
check([panel[0], ""] in dpm, f"display panel: and aiu dpm clears it: {dpm}")
send({"t": "set_panel", "u": panel[0], "text": "Iron plates", "icon": {"type": "item", "name": "iron-plate"}, "show": 1})
send({"t": "close"})
step(61)
game.player["x"], game.player["y"] = 7.0, 0.0
send(open_cmd(asm))
step(2)
take()
send({"t": "set_recipe", "u": asm[0], "recipe": "iron-gear-wheel"})
step(2)
take()
plate_slot = next(i + 1 for i, v in enumerate(game.main_slots()) if v and v[0] == "iron-plate")
before = game.player["inventory"].get("iron-plate", 0)
send({"t": "xfer", "from": "main", "fi": plate_slot, "k": "half", "u": asm[0]})
step(2)
take()
moved = before - game.player["inventory"].get("iron-plate", 0)
check(moved > 0, f"xfer half (Shift+right click) puts part of the stack into the open machine: {moved}")
plates -= moved
send({"t": "close"})
send({"t": "alt", "on": 0})
step(2)
take()
send({"t": "drop", "item": "iron-plate", "x": 8 * 256, "y": 0})
step(2)
check(game.player["inventory"]["iron-plate"] == plates - 1 and game.ground[-1][0] == "iron-plate", "Z drops one item")
lying = len(game.ground)
game.tile_overrides[(8, 2)] = "lava"
send({"t": "drop", "item": "iron-plate", "x": 8 * 256 + 128, "y": 2 * 256 + 128})
step(2)
puffs = [m for m in of_type(take(), "esnd") if m["c"] == "bd"]
check(game.player["inventory"]["iron-plate"] == plates - 2 and len(game.ground) == lying and len(puffs) == 1 and puffs[0]["x"] == 8 * 256 + 128,
      f"Z over lava: the item is gone, with a puff: {puffs}")
del game.tile_overrides[(8, 2)]
send({"t": "copy", "x1": 6 * 256, "y1": -4 * 256, "x2": 11 * 256, "y2": -1 * 256, "cut": 0, "bp": 0})
step(2)
clip = of_type(take(), "clip")
check(clip and {r[0] for r in clip[-1]["l"]} >= {protos["assembling-machine-1"], protos["inserter"]}, f"copy: {clip[-1:]}")
check(clip and "q" not in clip[-1] and "part" not in clip[-1], "a copy without a number is answered without one, whole")
send({"t": "clip_get", "q": 77})
step(2)
again = of_type(take(), "clip")
check(len(again) == 1 and again[0]["l"] == clip[-1]["l"] and again[0].get("g") == 77 and "q" not in again[0],
      f"clip_get sends the clipboard again, naming the request: {again}")
clip_was, clp_was = game.clipboard, game.client.get("clp")
game.clipboard, game.clip_q, game.client["clp"] = [[1, i * 256, -i * 256, 4] for i in range(4000)], 5, True
game.send_clip()
step(20)
big = of_type(take(), "clip")
check(len(big) >= 3 and [m.get("part") for m in big] == list(range(1, len(big) + 1)) and all(m["parts"] == len(big) and m["q"] == 5 for m in big)
      and [r for m in big for r in m["l"]] == game.clipboard, f"a big copy comes in parts: {[(m.get('part'), m.get('parts')) for m in big]}")
game.clipboard, game.clip_q, game.client["clp"] = clip_was, 0, clp_was
send({"t": "paste", "x": 40 * 256, "y": 40 * 256, "d": 4, "q": 9})
step(2)
other = take()
check(not [m for m in of_type(other, "add") if m["e"][1] == protos["entity-ghost"]] and [m.get("g") for m in of_type(other, "clip")] == [9],
      f"a paste naming another copy builds nothing and brings the clipboard: {of_type(other, 'clip')}")
send({"t": "paste", "x": 40 * 256, "y": 40 * 256, "d": 4})
step(2)
ghosts = [m["e"] for m in of_type(take(), "add") if m["e"][1] == protos["entity-ghost"]]
check(len(ghosts) == len(clip[-1]["l"]) if clip else False, f"paste places ghosts: {ghosts}")
asm_ghost = next((g for g in ghosts if g[5]["gh"] == protos["assembling-machine-1"]), None)
check(asm_ghost and asm_ghost[2] % 256 == 128 and asm_ghost[3] % 256 == 128, f"a pasted 3x3 machine sits on its tiles: {asm_ghost}")
# `paste` bm and m (absent: forced, not flipped).
check([protocol.paste_options(m) for m in ({}, {"bm": 0}, {"bm": 2, "m": 1}, {"bm": 7, "m": 0})]
      == [(1, False), (0, False), (2, True), (1, False)], "paste's bm and m, and their defaults")
for e in [e for x in (60.5, 61.5, 69.5, 70.5) for e in game.in_way_of(protos["wooden-chest"], x, 60.5, 0)]:
    game.remove(e)  # (whatever grew there)
paste_tree = game.add(mock_server.Entity(game._unit(), "tree-01", 60.5, 60.5))
paste_clip, game.clipboard = game.clipboard, [[protos["inserter"], -128, 0, 4], [protos["wooden-chest"], 128, 0, 0]]
take()
pasted = {}
for how in ({"bm": 0}, {}, {"bm": 0, "x": 70, "m": 1}):
    send({"t": "paste", "d": 0, "y": 60 * 256 + 128, **how, "x": how.get("x", 61) * 256})
    step(2)
    msgs = take()
    pasted[len(pasted)] = ([(m["e"][5]["gh"], m["e"][2] / 256, m["e"][4]) for m in of_type(msgs, "add") if m["e"][1] == protos["entity-ghost"]],
                           "d" in paste_tree.extra)
chest_id, ins_id = protos["wooden-chest"], protos["inserter"]
check(pasted[0] == ([(chest_id, 61.5, 0)], False) and pasted[1] == ([(ins_id, 60.5, 4), (chest_id, 61.5, 0)], True)
      and pasted[2][0] == [(ins_id, 70.5, 12), (chest_id, 69.5, 0)],
      f"paste bm 0 leaves out what a tree is in the way of, without bm the tree is marked, m 1 is flipped: {pasted}")
# A drag's pastes (`st`) are one undo entry, as a blueprint's; a redo brings them all back.
def clip_ghosts():
    return sorted(e.x for e in game.entities.values() if e.type == "entity-ghost" and e.y == 80.5)


for e in [e for px in range(60, 72) for e in game.in_way_of(protos["wooden-chest"], px + 0.5, 80.5, 0)]:
    game.remove(e)
game.clipboard = [[protos["wooden-chest"], 0, 0, 0]]
take()
for paste_x, paste_st in ((62, 5), (64, 5), (66, 6)):
    send({"t": "paste", "x": paste_x * 256 + 128, "y": 80 * 256 + 128, "d": 0, "bm": 0, "st": paste_st})
    step(2)
paste_hist = of_type(take(), "hist")
check([m["n"] for m in paste_hist] == [1, 2, 1] and paste_hist[0]["h"] == paste_hist[1]["h"] != paste_hist[2]["h"],
      f"a drag's pastes are one undo entry, the next another: {paste_hist}")
send({"t": "undo", "h": paste_hist[0]["h"] if paste_hist else 0})
step(2)
paste_undone = clip_ghosts()
send({"t": "redo", "h": paste_hist[0]["h"] if paste_hist else 0})
step(2)
check(paste_undone == [66.5] and clip_ghosts() == [62.5, 64.5, 66.5], f"undone and redone as one: {paste_undone} {clip_ghosts()}")
take()
game.clipboard = paste_clip
send({"t": "chat", "text": "hi"})
send({"t": "stats", "kind": "item", "prec": 3})
step(2)
msgs = take()
check(any(m["text"] == "hi" for m in of_type(msgs, "chat")), "chat echoes")
send({"t": "chat", "text": "psst", "to": "Alice"})
step(2)
chats = [m for m in of_type(take(), "chat") if m["text"] == "psst"]
check([m.get("to") for m in chats] == ["Alice"], f"a whisper's echo says to whom: {chats}")
join = {"t": "chat", "k": 1, "from": "", "ev": "join", "pi": 2, "ls": ["multiplayer.player-joined-game", "Bob"], "text": "Bob has joined"}
check(not protocol.problems(join) and not protocol.problems({"t": "chat", "k": 1, "from": "Ann", "text": "x", "to": "*", "tg": "[AFK]"})
      and not protocol.problems({"t": "chat", "k": 1, "from": "", "text": "x", "to": "*"}), f"protocol.py: chat's lines: {protocol.problems(join)}")
check(all(protocol.problems({**join, **bad}) for bad in ({"ev": "won"}, {"from": "Ann"}, {"pi": -1}, {"ls": []}, {"ls": "x"}, {"text": ""}))
      and protocol.problems({"t": "chat", "k": 1, "from": "Ann", "text": "x", "pi": 1}) and protocol.problems({"t": "chat", "k": 1, "from": "Ann", "text": "x", "to": 3}),
      "protocol.py: and not those with a part missing or wrong")
check(not protocol.client_problems({"t": "chat", "text": "x"}) and not protocol.client_problems({"t": "chat", "text": "x", "to": "*"})
      and protocol.client_problems({"t": "chat"}) and protocol.client_problems({"t": "chat", "text": "x", "to": ["a"]})
      and protocol.client_problems({"t": "chat", "text": "x", "to": "a" * 101}), "protocol.py: chat from the client")
# Through the relay (hello `rl`): it stays for the port, and such a client is nobody's admin.
send({"t": "cmd", "id": 71, "text": "/kick Alice"})
send({**HELLO, "rl": 1})
send(HELLO)
send({"t": "cmd", "id": 72, "text": "/kick Alice"})
step(2)
told = {m["id"]: m for m in of_type(take(), "cmdr")}
check(game.client["rl"] is True and not told[71]["l"] and "needs RCON" in told[72]["l"][0], f"hello rl: no /kick for a client of the relay: {told}")
game.client["rl"] = False
st = of_type(msgs, "stats")
check(st and st[-1]["kind"] == "item" and st[-1]["l"][0][0] == "iron-plate", f"statistics: {st[-1:]}")
send({"t": "stats", "kind": "pollution", "prec": 2, "si": 0, "g": []})
send({"t": "stats", "kind": "item", "prec": 2, "q": "uncommon", "g": []})
send({"t": "stats", "kind": "item", "prec": 2, "q": "merged", "g": []})
send({"t": "stats", "kind": "electric", "prec": 2, "g": [], "sg": []})
send({"t": "pedia_index"})
send({"t": "sig_index"})
send({"t": "pedia", "kind": "item", "name": "stone-furnace"})
send({"t": "pedia", "kind": "technology", "name": "automation"})
send({"t": "pedia", "kind": "space-connection", "name": "nauvis-vulcanus"})
send({"t": "pedia", "kind": "item", "name": "nothing"})
send({"t": "lnets"})
send({"t": "lnet", "id": 2})
step(61 - game.tick % 60)
msgs = take()
st = of_type(msgs, "stats")
poll_st = [m for m in st if m["kind"] == "pollution"]
check(poll_st and poll_st[-1]["si"] == 0 and len(poll_st[-1]["gr"]) >= 1 and len(poll_st[-1]["gr"][0][1]) == 60,
      f"pollution statistics with graph lines: {poll_st[-1:]}")
unc_st = [m for m in st if m["kind"] == "item" and m.get("q") == "uncommon"]
mrg_st = [m for m in st if m["kind"] == "item" and m.get("q") == "merged"]
elec_st = [m for m in st if m["kind"] == "electric"]
check(unc_st and unc_st[-1]["l"] and unc_st[-1]["l"][0][0] == "iron-plate@uncommon"
      and mrg_st and mrg_st[-1]["l"][0][3] > 2520,
      f"mock stats quality filtering: uncommon={unc_st[-1:]}, merged={mrg_st[-1:]}")
check(elec_st and elec_st[-1].get("sgr") and len(elec_st[-1]["sgr"][0][1]) == 60,
      f"mock electric stats includes accumulator storage graph (sgr): {elec_st[-1:]}")
pidx = [r for m in of_type(msgs, "pidx") for r in m["l"]]
check(any(r[:2] == ["item", "iron-plate"] for r in pidx) and any(r[0] == "technology" for r in pidx), f"pidx: {pidx[:4]}")
sigx = [r[:2] for m in of_type(msgs, "sigx") for r in m["l"]]
check(["virtual", "my-mod-signal"] in sigx and {r[0] for r in sigx} == protocol.SIGNAL_TYPES, f"sigx: a mod's signal and every type: {sigx[:4]}")
pages = {(m["kind"], m["name"]): m for m in of_type(msgs, "pedia")}
furnace = pages.get(("item", "stone-furnace"), {}).get("d", {})
check(furnace.get("entity", {}).get("hp") == 200 and furnace.get("made") == ["stone-furnace"], f"pedia item page: {furnace}")
check(pages.get(("item", "nothing"), {}).get("found") == 0 and pages.get(("technology", "automation"), {}).get("found") == 1,
      "pedia: unknown pages answer found 0")
nets = of_type(msgs, "lnets")
check(nets and len(nets[-1]["l"]) == 2, f"lnets: {nets[-1:]}")
check(any(m["id"] == 2 and m["items"][0] == ["iron-plate", 1200] for m in of_type(msgs, "lnet")), "lnet: a network's items")
al = of_type(msgs, "al")
check(al and any(a[0] == "no_ammo" and a[2][0][3] == "gun-turret" for a in al[-1]["l"]) and any(a[0] == "destroyed" for a in al[-1]["l"]), f"al: {al[-1:]}")
spl = find_ent("splitter", 22.0, 4.5)
game.player["x"], game.player["y"] = 20.0, 4.0
send(open_cmd(spl))
send({"t": "set_splitter", "u": spl[0], "i": "left", "o": "right", "f": "iron-plate"})
step(2)
g = screens(take(), spl)
check(g and g[-1]["spl"] == {"i": "left", "o": "right", "f": "iron-plate"}, f"set_splitter: {g[-1:]}")
game.player["x"], game.player["y"] = 4.0, 9.0
send(open_cmd(chest))
send({"t": "set_bar", "u": chest[0], "n": 6})
step(2)
g = screens(take(), chest)
check(g and g[-1].get("bar") == 6, f"set_bar: {g[-1:]}")
game.player["inventory"]["car"] = 1
before = len(game.movers)
for dx, dy in ((4, 4), (-4, 4), (7, 0), (-7, 0), (0, 8), (0, -8)):  # the first spot nothing stands on
    if len(game.movers) == before:
        send({"t": "build", "item": "car", "x": int((game.player["x"] + dx) * 256), "y": int((game.player["y"] + dy) * 256), "d": 4})
        step(1)
made = [m for m in of_type(take(), "esnd") if m["c"] == "bt"]
check(len(made) == 1 and made[0]["p"] == protos["car"] and made[0]["o"] == 250 and len(game.movers) == before + 1,
      f"a car placed is a mover, told by `esnd` bt: {made}")
del game.movers[before:]
car = next(m for m in game.movers if m["unit"] == 601)  # parked wherever the driving checks left it
game.player["x"], game.player["y"] = car["x"] + 2, car["y"]
send({"t": "open", "u": 601, "p": protos["car"], "x": int(car["x"] * 256), "y": int(car["y"] * 256)})
step(2)
g = [m for m in of_type(take(), "gui") if m["u"] == 601]
check(g and g[-1]["kind"] == "vehicle" and set(g[-1]["inv"]) == {"fuel", "trunk", "car_ammo"}, f"a car opens with fuel, trunk and ammo: {g[-1:]}")
check(g and g[-1].get("wfl") == [], f"a trunk without filters says so: {g[-1:]}")
send({"t": "inv_filter", "u": 601, "i": 2, "item": "coal"})
send({"t": "filter_copy", "inv": "trunk", "u": 601, "i": 2})
send({"t": "filter_paste", "inv": "trunk", "u": 601, "i": 3})
step(2)
g = [m for m in of_type(take(), "gui") if m["u"] == 601]
check(g and g[-1].get("wfl") == [[2, "coal"], [3, "coal"]], f"a trunk's slot filters, set and pasted: {g[-1:]}")
send({"t": "close"})
# A character's corpse: unit 0, its window by the number both sides make from its place; things only come out, and with
# the last it goes.
body = mock_server.Entity(0, "character-corpse", game.player["x"] + 1.5, game.player["y"])
game.add(body, announce=True)
wid = protocol.corpse_window(body.record()[2], body.record()[3])
send({**open_cmd(body.record()), "rv": 1})
step(2)
check(not [m for m in of_type(take(), "gui") if m["u"] == wid], "a corpse doesn't open from the remote view")
send(open_cmd(body.record()))
step(2)
g = [m for m in of_type(take(), "gui") if m["u"] == wid]
check(g and g[-1]["kind"] == "container" and dict(map(tuple, g[-1]["inv"]["chest"])) == {"iron-plate": 30, "coal": 5}, f"a corpse opens like a chest: {g[-1:]}")
send({"t": "take", "u": wid, "item": "iron-plate", "n": 10})
send({"t": "put", "u": wid, "item": "iron-plate", "n": 5})
step(2)
g = [m for m in of_type(take(), "gui") if m["u"] == wid]
check(g and dict(map(tuple, g[-1]["inv"]["chest"])) == {"iron-plate": 20, "coal": 5}, f"some is taken from it, nothing put in: {g[-1:]}")
send({"t": "take", "u": wid, "item": "iron-plate", "n": 100})
send({"t": "take", "u": wid, "item": "coal", "n": 100})
step(2)
got = take()
check([m for m in of_type(got, "gui") if m["u"] == wid and m.get("closed")] and [m for m in of_type(got, "del") if m.get("p") == protos["character-corpse"]],
      "with its last thing the corpse goes and its window closes")
# The spidertron: its window (name, colour, auto targeting) and the remote (mock_vehicles.py).
spider = next(m for m in game.movers if m["unit"] == mock_vehicles.SPIDER)
game.player["x"], game.player["y"] = spider["x"] + 2, spider["y"]
send({"t": "open", "u": spider["unit"], "p": protos["spidertron"], "x": int(spider["x"] * 256), "y": int(spider["y"] * 256)})
send({"t": "set_vehicle", "u": spider["unit"], "lbl": "Spidey", "wi": 1})
step(2)
g = [m for m in of_type(take(), "gui") if m["u"] == spider["unit"]]
check(g and g[-1]["kind"] == "vehicle" and g[-1].get("veh") == {"grid": 1, "lbl": "Spidey", "at": [1, 1]} and len(g[-1]["guns"]) == 4,
      f"a spidertron opens with its name, targeting and four guns; set_vehicle changes them: {g[-1:]}")
send({"t": "close"})
send({"t": "spider_go", "l": [spider["unit"]], "x": int((spider["x"] + 3) * 256), "y": int(spider["y"] * 256)})
send({"t": "spider_go", "l": [spider["unit"]], "x": int((spider["x"] + 3) * 256), "y": int((spider["y"] + 3) * 256), "q": 1})
step(1)
spd = of_type(take(), "spd")
check(spd and len(spd[-1]["l"][0][1]) == 2, f"spider_go sends it, Shift queues: {spd[-1:]}")
step(60)
check(not spider["dest"], f"and it walks there: {spider['dest']}")
game.player["x"], game.player["y"] = 4.0, 9.0
send({"t": "inv_filter", "i": 3, "item": "iron-plate"})
step(2)
sl = of_type(take(), "slots")
check(sl and sl[-1].get("fl") == [[3, "iron-plate"]], f"inv_filter sets a slot filter: {sl[-1:]}")
send({"t": "inv_filter", "i": 3, "item": ""})
step(2)
sl = of_type(take(), "slots")
check(sl and "fl" not in sl[-1], "and clears it")
# I1: copy-inventory-filter / paste-inventory-filter between main slots.
send({"t": "inv_filter", "i": 3, "item": "iron-plate"})
send({"t": "filter_copy", "inv": "main", "i": 3})
send({"t": "filter_paste", "inv": "main", "i": 5})
step(2)
sl = of_type(take(), "slots")
check(sl and sl[-1].get("fl") == [[3, "iron-plate"], [5, "iron-plate"]], f"filter_copy / filter_paste copies a slot's filter: {sl[-1:]}")
send({"t": "filter_copy", "inv": "main", "i": 7})
send({"t": "filter_paste", "inv": "main", "i": 3})
step(2)
sl = of_type(take(), "slots")
check(sl and sl[-1].get("fl") == [[5, "iron-plate"]], f"and a slot without a filter copies none, whose paste clears one: {sl[-1:]}")
send({"t": "inv_filter", "i": 5, "item": ""})
send({"t": "close"})
step(2)
take()

# resync resends chunks
step(130)
take()
send({"t": "resync", "full": 0})
step(40)
msgs = take()
check(len(of_type(msgs, "chunk")) == len(wanted), "resync resends all subscribed chunks")
send({"t": "resync", "full": 0, "c": [list(wanted[0]), [999, 999]]})
step(10)
msgs = take()
check([(m["cx"], m["cy"]) for m in of_type(msgs, "chunk")] == [tuple(wanted[0])], "resync with a list resends only those chunks")

# a full resync starts the stream over
step(130)
take()
send({"t": "resync", "full": 1})
step(60)
msgs = take()
check(msgs and of_type(msgs, "welcome"), "full resync restarts with a welcome")
check("intro" not in of_type(msgs, "welcome")[0], "no first words but with --new-world")
check(of_type(msgs, "welcome")[0].get("ra") == 1, "the welcome says the artillery remote takes a surface")
game.intro = ["msg-intro"]  # --new-world
game.handshake()
step(1)
greeted = of_type(take(), "welcome")
check(greeted and greeted[-1]["intro"] == ["msg-intro"] and not protocol.problems(greeted[-1]), f"--new-world: `intro`: {greeted}")
check(all(protocol.problems({**greeted[-1], "intro": v}) for v in ([], "", 3, [3], ["a", {}], ["a", []])), "protocol.py: intro is a LocalisedString")
check(not protocol.problems({**greeted[-1], "intro": ["", ["mod.key", 3, True], "x"]}), "protocol.py: with parameters inside")
game.intro = None

# the other planets: each one's surface, planet data and streams; landing from the platform
def visit(planet, ticks):
    game.platform["loc"] = planet
    game.switch_surface(planet, 0.5, 0.5)
    step(ticks)
    return take()


hs_planet = of_type(hs_msgs, "planet")
check(hs_planet and hs_planet[-1]["name"] == "nauvis" and hs_planet[-1]["day"] == 25000, f"planet with the handshake: {hs_planet}")
msgs = visit("vulcanus", 4)
planet = of_type(msgs, "planet")
check(planet and planet[-1]["name"] == "vulcanus" and planet[-1]["props"]["gravity"] == 40 and planet[-1]["day"] == 5400,
      f"planet on arriving at Vulcanus: {planet}")
surf = of_type(msgs, "surface")
check(surf and surf[-1]["planet"] == "vulcanus", f"surface names the planet: {surf}")
check("ic" not in planet[-1], "planet: its conditions are checked")
game.conditions_ignored = True
game.send_planet()
step(1)
planet = of_type(take(), "planet")
check(planet and planet[-1].get("ic") == 1 and planet[-1]["nb"] == [] and not protocol.problems(planet[-1]), f"planet: ic where Factorio checks none: {planet}")
surf, game.surface = game.surface, "platform"
free = game.cant_craft("stone-furnace")
game.conditions_ignored = False
check(free is None and game.cant_craft("stone-furnace"), "and no recipe is forbidden there")
game.surface = surf
seg = of_type(msgs, "seg")
check(seg and len(seg[-1]["l"][0][2]) == 4 * 42 and seg[-1]["l"][0][1] == protos["small-demolisher"]
      and seg[-1]["l"][0][2][0] == protos["small-demolisher"] and seg[-1]["l"][0][2][-4] == protos["small-demolisher-tail-x0_32"],
      f"seg: the demolisher's head, 40 segments and tail: {seg[-1:]}")
msgs = visit("fulgora", 361)
lt = [r for m in of_type(msgs, "lt") for r in m["l"]]
check({r[2] for r in lt} == {0, 1}, f"lt: strikes on Fulgora, some caught by a rod: {lt}")
msgs = visit("gleba", 61)
pg = of_type(msgs, "pg")[-1]["l"] if of_type(msgs, "pg") else []  # once a second: the window may hold two
check(len(pg) == 24, f"pg: six yumako trees growing: {pg}")
check(any(m["l"] for m in of_type(msgs, "legs")) and any(m["l"] for m in of_type(msgs, "sp")), "legs and sp on Gleba")
send({"t": "sub", "c": [[-1, -1], [0, 0], [-1, 0], [0, -1]]})
send({"t": "focus", "x": -4 * 256, "y": 0, "r": 48})
step(20)
msgs = take()
check(any(m["l"] for m in of_type(msgs, "bf")), "bf: spoiling items ride Gleba's belt")
chest = next(e for e in game.entities.values() if e.name == "wooden-chest")
game.player["x"], game.player["y"] = chest.x, chest.y + 1
send({"t": "open", "u": chest.unit, "p": protos["wooden-chest"], "x": mock_server.fixed(chest.x), "y": mock_server.fixed(chest.y)})
step(2)
g = [m for m in of_type(take(), "gui") if m["u"] == chest.unit]
check(g and ["yumako", 40, "normal", 640] in g[-1]["slots"]["chest"], f"a chest of yumako shows its freshness: {g[-1:]}")
send({"t": "close"})
msgs = visit("aquilo", 61)
fz = [v for m in of_type(msgs, "fz") for v in m["l"]]
check(len(fz) == 2, f"fz: two inserters out of the heating tower's reach are frozen: {fz}")
fz_by_cell = set()
said = mock_server.mock_planets.frozen_messages([(5, 1, 1), (6, 40, 1)], fz_by_cell)
said += mock_server.mock_planets.frozen_messages([(5, 1, 1)], fz_by_cell)
check([(m["cx"], m["cy"], m["l"]) for m in said] == [(0, 0, [5]), (1, 0, [6]), (0, 0, [5]), (1, 0, [])]
      and not any(protocol.problems({**m, "k": 1}) for m in said), f"fz by cells (hello fzc): a thawed cell once more and empty: {said}")
check(protocol.problems({"t": "fz", "k": 1, "cx": 1, "l": [5]}), "fz: a cell has both cx and cy")
planet = of_type(msgs, "planet")
check(planet and [protos["heating-tower"], 12] in planet[-1]["heat"] and planet[-1]["sol"] == 10, f"planet: Aquilo's dim sun and heating radii: {planet}")
send({"t": "land"})
step(2)
check(any("Land from a platform" in m["text"] for m in of_type(take(), "msg")), "land on a planet is refused")
send({"t": "plat_board", "i": 1})
step(2)
take()
game.platform.update(pa=1, sched=None)
step(1)
send({"t": "land"})
step(sum(n for _, n in mock_server.RIDE_DOWN) + 4)
msgs = take()
check(any(m["text"] == "Going down to aquilo in a cargo pod" for m in of_type(msgs, "msg"))
      and of_type(msgs, "surface")[-1]["planet"] == "aquilo", f"land: from the platform down to Aquilo in a cargo pod: {[m['t'] for m in msgs]}")
game.platform.update(pa=0, sched={"c": 1, "l": ["vulcanus"]})
step(2)
pst = of_type(take(), "pst")
check(pst and pst[0]["st"] == "on_the_path" and pst[0]["loc"] == "", f"pst: the platform leaves: {pst}")

# death (--die-at): dead messages with the time left, then a new character at the spawn
old_unit = game.player["unit"]
game.die_at = game.tick
step(31)
msgs = take()
dead = of_type(msgs, "dead")
check(dead and 0 < dead[-1]["left"] <= mock_server.CHARACTER_RESPAWN_TICKS and not of_type(msgs[1:], "me"),
      f"dead: the respawn countdown, and no `me` while dead: {dead[-1:]}")
step(mock_server.CHARACTER_RESPAWN_TICKS)
welcome = of_type(take(), "welcome")
check(welcome and welcome[-1]["u"] != old_unit and game.player["hp"] == mock_server.CHARACTER_HEALTH,
      f"respawn: a new character, so a new welcome: {welcome[-1:]}")

# Space Age's screens (mock_space.py): the space map, a silo launching to the platform, the hub,
# the landing pad, a collector, quality, asteroid chunks
game.platform.update(loc="nauvis", to=None, d=0.0, pa=1, sched=None)
game.switch_surface("nauvis", -12.5, -1.5)
send({"t": "smap"})
step(2)
msgs = take()
sm = of_type(msgs, "smap")
check(sm and any(r[0] == "aquilo" for r in sm[0]["loc"]) and any(r[3] == 1000 for r in sm[0]["con"]),
      f"smap: the solar system with its connections: {sm[:1]}")
silo = game.space.silo
game.machine(silo).update(parts=0, st="building_rocket")
send({"t": "open", "u": silo.unit, "p": protos["rocket-silo"], "x": mock_server.fixed(silo.x), "y": mock_server.fixed(silo.y)})
step(2)
g = [m for m in of_type(take(), "gui") if m["u"] == silo.unit]
check(g and g[-1]["kind"] == "silo" and g[-1]["rk"]["to"] and "rocket" in g[-1]["slots"], f"the silo's screen: {g[-1:]}")
send({"t": "silo_launch", "u": silo.unit, "to": 1})
step(1)
check(any(m["text"] == "The rocket isn't ready" for m in of_type(take(), "msg")), "silo_launch before the rocket is built")
step(mock_space.PARTS_NEEDED * mock_space.PART_TICKS + sum(n for _, n, _ in mock_space.SILO_STEPS) + 1)
take()
send({"t": "silo_launch", "u": silo.unit, "to": 1})
game.space.rocket_wins = True  # --first-rocket-wins
step(4)
msgs = take()
check(not of_type(msgs, "won"), "no `won` while the rocket is still there")
rocket_id = protos["rocket-silo-rocket"]
check(of_type(msgs, "rk") and any(r[1] == rocket_id for m in of_type(msgs, "mv") for r in m["l"]),
      f"silo_launch: rk, and the rocket rises as a mover: {[m['t'] for m in msgs][:20]}")
# It falls from north of the pad, out of the focus at first, as Factorio's pods travel south to land.
step(mock_space.POD_DELAY + mock_space.POD_TICKS * 3 // 4)
msgs = take()
spots = [r[4:] for m in of_type(msgs, "cp") for r in m["l"]]
check(spots and spots[-1] == [int(game.space.pad.x * 256), int(game.space.pad.y * 256)]
      and any(r[1] == protos["cargo-pod"] for m in of_type(msgs, "mv") for r in m["l"]),
      f"then a cargo pod comes down on the landing pad, saying where it lands: {spots[-1:]}")
for x in game.movers:
    if x.get("name") == "rocket-silo-rocket":
        x["space_until"] = game.tick  # out of sight now, not after its half minute
step(4)
won = of_type(take(), "won")
check([[m["w"], m["sa"], m["lv"]] for m in won] == [[1, 0, "freeplay"]] and won[0]["played"] > 0 and not protocol.problems(won[0]),
      f"--first-rocket-wins: one `won` once the rocket has gone: {won}")
check(all(protocol.problems({**{"t": "won", "k": 1, "r": 1, "w": 1, "played": 5, "sa": 0, "lv": "freeplay"}, **m})
          for m in ({"w": 2}, {"played": -1}, {"played": 1.5}, {"sa": None}, {"lv": 3})), "protocol.py: won's four fields")
send({"t": "close"})
pad = game.space.pad
game.player["x"], game.player["y"] = pad.x, pad.y + 5
send({"t": "open", "u": pad.unit, "p": protos["cargo-landing-pad"], "x": mock_server.fixed(pad.x), "y": mock_server.fixed(pad.y)})
send({"t": "set_pad", "u": pad.unit, "req": 1})
step(2)
g = [m for m in of_type(take(), "gui") if m["u"] == pad.unit]
check(g and g[-1]["pad"]["cb"] == {"read": 1, "req": 1, "empty": 0} and g[-1]["pad"]["sec"], f"the landing pad's screen: {g[-1:]}")
send({"t": "close"})
step(12)
bq = of_type(take(), "bq")
check(any(m["l"] for m in bq), f"bq: some belt items are uncommon or rare: {bq[-1:]}")

send({"t": "plat_board", "i": 1})
step(12)
msgs = take()
planet = of_type(msgs, "planet")
check(planet and [protos["burner-mining-drill"], "gravity", 0.1, 1e9] in planet[-1].get("nb", []), f"planet.nb on the platform: {planet[-1:]}")
check(any(m["l"] for m in of_type(msgs, "ach")), "ach: asteroid chunks drift past the platform")
send({"t": "craft", "recipe": "stone-furnace", "n": 1})
step(2)
check(any("pressure is 0" in m["text"] for m in of_type(take(), "msg")), "a recipe that needs pressure is refused on the platform")
cols = sorted(e.unit for e in game.entities.values() if e.name == "asteroid-collector")
rows = [r for m in of_type(msgs, "acol") for r in m.get("l", [])]
check(cols and sorted(r[0] for r in rows) == cols and all(r[1:4] == [1, 200, 1] for r in rows),
      f"acol: every collector on the platform, an arm at 0.2 tiles a tick: {rows}")
step(1500)
msgs = take()
grabs = [g for m in of_type(msgs, "acol") for g in m.get("g", [])]
check(grabs and all(g[0] in cols and g[1] in mock_space.CHUNKS for g in grabs),
      f"acol g: the collectors catch the chunks drifting through their circles: {grabs[:4]}")
hub = game.entities[next(k for k, e in game.entities.items() if e.name == "space-platform-hub")]
send({"t": "open", "u": hub.unit, "p": protos["space-platform-hub"], "x": 0, "y": 0})
send({"t": "set_section", "u": hub.unit, "i": 0, "f": [["iron-gear-wheel", "rare", 10, -1, "vulcanus", 5]]})
send({"t": "set_schedule", "u": hub.unit, "records": [{"station": "vulcanus", "wait_conditions": [{"type": "time", "ticks": 600}]},
                                                      {"station": "nowhere"}]})
step(2)
g = [m for m in of_type(take(), "gui") if m["u"] == hub.unit]
h = g[-1]["hub"] if g else {}
check(h and len(h["sec"]) == 2 and h["sec"][1]["f"] == [["iron-gear-wheel", "rare", 10, -1, "vulcanus", 5]]
      and [r["station"] for r in h["sched"]["records"]] == ["vulcanus"] and g[-1]["slots"]["chest"][0][2] == "rare",
      f"the hub: requests, schedule, a rare stack: {h}")
send({"t": "close"})
send({"t": "plat_board", "i": 0})
step(2)
take()

check(batched > 1, f"a client that says b in its hello gets several messages to a datagram: up to {batched}")

# The graphics list (--mod-gfx): the welcome names it, the parts come a tick each, need asks again.
import mock_mod_gfx  # noqa: E402
game.mod_gfx = mock_mod_gfx.Sender()
w = game.mod_gfx.welcome_fields({})
check(w["gf"] == mock_mod_gfx.fingerprint() and w["gn"] == len(mock_mod_gfx.parts()) and "zenith-gfx-test" in w["mods"],
      f"--mod-gfx: the welcome's mods, gf and gn: {w}")
send({"t": "gfx", "fp": w["gf"]})
step(8)
parts = sorted(m["part"] for m in of_type(take(), "gfx"))
check(parts == list(range(1, w["gn"] + 1)), f"--mod-gfx: every part: {parts}")
listed = mock_mod_gfx.LIST["tiles"]
check(any("tint" in r for r in listed.values()) and any("liq" in r for r in listed.values())
      and not protocol.gfx_problems({"fp": "x", "part": 1, "parts": 1, "d": mock_mod_gfx.LIST}),
      "--mod-gfx: a tinted floor and coloured water in the list, as the protocol has them")
check(mock_mod_gfx.LIST["icons"]["shortcut"] and {"vt", "nw"} <= set(mock_mod_gfx.LIST["looks"]), "--mod-gfx: a shortcut's icon, a recipe's tint, wires not drawn")
send({"t": "gfx", "fp": w["gf"], "need": [2]})
step(4)
parts = [m["part"] for m in of_type(take(), "gfx")]
check(parts == [2], f"--mod-gfx: the parts asked again: {parts}")
game.mod_gfx = None

# --mod-window: mod_gui.lua's mgui, one window a message, each with Factorio's window size and scale.
mock_server.MOD_WINDOW = True
step(240)
mg = of_type(take(), "mgui")
mock_server.MOD_WINDOW = False
check(mg and all(len(m["l"]) == 1 and m["ids"] == [901, 902] and m.get("ds") == [1920, 1080, 1] for m in mg)
      and {m["l"][0]["i"] for m in mg} == {901, 902},
      f"mgui: one window a message, with ds, the top button too: {[(m['l'][0]['i'], m.get('ds')) for m in mg][:4]}")
views = {n["t"]: n for m in mg if m["l"] for row in m["l"][0]["e"].get("a", []) for n in row.get("a", []) if "po" in n or "ent" in n}
check(set(views) == {"minimap", "camera", "entity-preview"} and views["camera"]["po"] == [1280, 0] and views["entity-preview"]["ent"],
      f"mgui: the mod window's minimap, camera and entity preview say what they show: {views}")
# --mod-window: mod_shortcuts.lua's mshort and mshst.
mock_server.MOD_WINDOW = True
game.send_mod_shortcuts()
step(601)
got = take()
mock_server.MOD_WINDOW = False
check([r[0] for m in of_type(got, "mshort") for r in m["s"]] == ["mock-give-blueprint", "mock-overlay"]
      and [r[:2] for m in of_type(got, "mshort") for r in m["hk"]] == [["mock-overlay", "CONTROL + SHIFT + O"], ["mock-unset", ""]]
      and [m["l"] for m in of_type(got, "mshst")][:1] == [[["mock-overlay", 1, 1]]], f"mshort and mshst: {of_type(got, 'mshort')} {of_type(got, 'mshst')}")
# --goal: goal.lua's `goal`.
check(not of_type(got, "goal"), "no goal without --goal")
game.goal = "One\nTwo"
step(120)
game.goal = ""
got = of_type(take(), "goal")
check([[m["text"], m["lv"]] for m in got][:1] == [["One\nTwo", "freeplay"]] and len(got) <= 2, f"goal: told once it changes: {got}")
step(120)
check(of_type(take(), "goal")[0]["text"] == "", "goal: and when it is gone")
game.goal = None
check(not protocol.problems({"t": "goal", "k": 1, "text": ["goal-ore", 5, ["item-name.iron-ore"]], "lv": "level-01", "cp": "tutorial"}), "protocol.py: goal")
check(all(protocol.problems({**{"t": "goal", "k": 1, "text": "x", "lv": "a"}, **m}) for m in ({"text": 3}, {"text": []}, {"lv": None}, {"cp": 1})),
      "protocol.py: goal's fields")
# mset: the player's change to a mod's checkbox and textfield is set (a wrong kind of value isn't).
mock_server.MOD_WINDOW = True
send({"t": "mset", "ix": 919, "v": True})
send({"t": "mset", "ix": 920, "v": "hello"})
send({"t": "mset", "ix": 919, "v": "not a bool"})
step(240)
mg = [m for m in of_type(take(), "mgui") if m["l"] and m["l"][0]["i"] == 901]
mock_server.MOD_WINDOW = False


def _mgui_find(node, ix):
    if node.get("ix") == ix:
        return node
    for child in node.get("a", []):
        hit = _mgui_find(child, ix)
        if hit is not None:
            return hit
    return None


mset_box = _mgui_find(mg[-1]["l"][0]["e"], 919) if mg else None
mset_text = _mgui_find(mg[-1]["l"][0]["e"], 920) if mg else None
check(mset_box is not None and mset_box.get("s") is True and mset_text is not None and mset_text.get("tx") == "hello",
      f"mset: the mod window's checkbox and textfield take the player's values: {mset_box} {mset_text}")
# A client not drawing them says so in its hello (mg 0): one last empty message, then none.
mock_server.MOD_WINDOW = True
HELLO["mg"] = 0  # (step() says hello as a keep-alive)
send(HELLO)
step(240)
mg = of_type(take(), "mgui")
del HELLO["mg"]
send(HELLO)
step(2)
take()
mock_server.MOD_WINDOW = False
check(mg and all(m["l"] == [] and m["ids"] == [] for m in mg), f"mgui: mg 0 clears the windows and stops them: {mg[:3]}")
# Straight runs (br, with bl): the belt field's plain lanes come once with pl, then aren't sent.
game.build_belt_field(2, 6, x0=12, y0=-16)
# --belts-off: the column's belts come as `st` 5, then 0, and are wired.
game.wire_belts_off(1)
if game.tick % 300 < 5:
    step(60)  # (a turn on the last tick would come after it; a whole second, so that the keep-alives below stay where they are)
    take()
step(600)
off_rows = [m["l"] for m in of_type(take(), "st") if game.belts_off[0].unit in m["l"]]
check(len(off_rows) == 2 and {r[1] for r in off_rows} == {0, 5} and "r" in game.belts_off[0].extra,
      f"--belts-off: st 5 and 0 every 5 s: {[r[:2] for r in off_rows]}")
game.belts_off = []
game.belts_empty = 0
# J6: Alt-mode on (`altc`): `ac` lists the chests round the focus with what they hold most of; off, none.
send({"t": "sub", "c": [[0, 0]]})
send({"t": "focus", "x": int(5.5 * 256), "y": int(10.5 * 256), "r": 32})
send({"t": "altc", "on": 1, "g": 2})
step(61)
ac_rows = {r[0]: r for m in of_type(take(), "ac") if m["g"] == 2 for r in m["l"]}
ac_unit = next(e.unit for e in game.entities.values() if e.name == "wooden-chest" and (e.x, e.y) == (5.5, 10.5))
want_icons = game.chest_icons(game.machine(game.entities[ac_unit]))
check(want_icons and ac_rows.get(ac_unit) == [ac_unit, want_icons[0]] + ([want_icons[1:]] if len(want_icons) > 1 else []),
      f"altc: the starter chest's Alt-mode icons in `ac`, most held first (J6): {ac_rows} {want_icons}")
send({"t": "altc", "on": 0})
step(61)
check(not of_type(take(), "ac"), "altc off: no more `ac`")
# K1, K2: --alt-icons' machines: `am` lists the assembler's four modules, the lab's seven packs and two
# modules, the drill's and the beacon's modules (the client draws a beacon's only on hover).
game.build_alt_icons()
send({"t": "sub", "c": [[0, -1], [0, 0]]})
send({"t": "focus", "x": int(14.5 * 256), "y": int(-12.5 * 256), "r": 32})
send({"t": "altc", "on": 1, "g": 3, "lf": 1})  # lf: the locomotives too (--loco-fuel-icons=on)
step(61)
am_rows = {r[0]: r for m in of_type(take(), "am") if m["g"] == 3 for r in m["l"]}
am_by_name = {game.entities[u].name: r[1:] for u, r in am_rows.items() if u in game.entities and game.entities[u].y == -12.5}
check(am_by_name.get("assembling-machine-3") == [["speed-module", "speed-module", "productivity-module", "productivity-module"]]
      and am_by_name.get("lab") == [["speed-module", "productivity-module"], mock_machines.LAB_INPUTS]
      and am_by_name.get("electric-mining-drill") == [["speed-module"] * 3] and am_by_name.get("beacon") == [["speed-module"] * 2],
      f"altc: --alt-icons' modules and the lab's packs in `am` (K1, K2): {am_by_name}")
# K1's leftover: its gun turrets' ammo (none for the empty one), and the train's locomotive's fuel once the focus
# is on it.
am_turrets = sorted(r[1:] for u, r in am_rows.items() if u in game.entities and game.entities[u].name == "gun-turret" and game.entities[u].y == -12.0)
check(am_turrets == [[0, ["firearm-magazine"]], [0, ["piercing-rounds-magazine"]]],
      f"altc: --alt-icons' gun turrets' ammo in `am`, not the empty one (K1): {am_turrets}")
wet_drills = [e for e in game.entities.values() if e.name == "electric-mining-drill" and e.extra.get("fa") == 1]
check(len(wet_drills) == 1 and wet_drills[0].y == -16.5,
      f"--alt-icons: a drill taking fluid in (fa 1, the client's -wet model), as the bridge sends one over uranium ore: {len(wet_drills)}")
loco = game.mover_entity(mock_server.TRAIN_UNITS[0])
send({"t": "sub", "c": [[math.floor(loco.x / 32) + dx, math.floor(loco.y / 32) + dy] for dx in (-1, 0, 1) for dy in (-1, 0, 1)]})
send({"t": "focus", "x": int(loco.x * 256), "y": int(loco.y * 256), "r": 32})
step(61)
am_loco = [r for m in of_type(take(), "am") if m["g"] == 3 for r in m["l"] if r[0] == loco.unit]
check(am_loco == [[loco.unit, 0, ["coal"]]], f"altc: the locomotive's fuel in `am` (K1): {am_loco}")
wagon = game.mover_entity(mock_server.TRAIN_UNITS[1])
take()
send({"t": "altc", "on": 1, "g": 4})  # without lf: the cargo wagons' items still, no locomotive fuel
step(61)
am_now = [r for m in of_type(take(), "am") if m["g"] == 4 for r in m["l"]]
check(wagon.name == "cargo-wagon" and [wagon.unit, 0, ["iron-plate"]] in am_now and not any(r[0] == loco.unit for r in am_now),
      f"altc: a cargo wagon's items in `am` without `lf`, the locomotive's fuel only with it: {am_now}")
send({"t": "sub", "c": [[0, -1], [0, 0]]})
send({"t": "focus", "x": int(14.5 * 256), "y": int(-12.5 * 256), "r": 32})
eprops_x = {r[0]: r[4] for r in mock_server.EPROPS if len(r) > 4}
check(eprops_x.get(mock_server.EID["lab"], {}).get("isq", [[None]])[1][0] == "l"
      and eprops_x.get(mock_server.EID["assembling-machine-3"], {}).get("ids") == [0, -0.3, 1]
      and eprops_x.get(mock_server.EID["gun-turret"], {}).get("isq") == [["a", 0, -0.25, 0.5, 2, 1, 1.1, -0.1]]
      and eprops_x.get(mock_server.EID["locomotive"], {}).get("isq") == [["f", 0, 0.3, 0.5, 3, 4, 1.1, -0.1]],
      "the mock's eprops say where Alt-mode puts them (isq, ids), a gun turret's ammo and a locomotive's fuel too")
tank_x = eprops_x.get(mock_server.EID["storage-tank"], {})
check(len(tank_x.get("fj", [])) == 4 and "fb" not in tank_x,
      f"N9: the mock's storage tank joins its pipeline (fj, four connections), no arrows (fb): {tank_x}")
send({"t": "altc", "on": 0})
step(61)
check(not of_type(take(), "am"), "altc off: no more `am`")
# J26: only where the cursor is from the character (`n`, `ox`, `oy`, as the client sends over nothing
# in its view): the mock's sweep mines what is under that point, as the mod's does. (Last: its ticks
# would move the timed checks above.)
sweep_tree = next((e for e in game.entities.values() if e.type == "tree"), None)
if sweep_tree is not None:
    game.player["x"], game.player["y"] = sweep_tree.x - 2, sweep_tree.y
    for _ in range(12):
        send({"t": "mine", "n": 1, "ox": 2 * 256, "oy": 0})
        step(9)
    step(30)
    send({"t": "mine_stop"})
    step(2)
    take()
check(sweep_tree is not None and sweep_tree.key() not in game.entities, "J26: the mock's sweep mines the tree under the point")

# F off a belt (issue #18), last too (its ticks would move the timed checks above): a client that simulates belts
# (bs) again, the starter belt's lanes loaded first.
HELLO["bs"] = 1
send(HELLO)
step(40)
take()
# The starter belt's items within reach come off, said at once (pku: each one's lane and unique id, where it
# was), and their lanes come again in sl without them.
belt_x = game.belt[0].x
game.player["x"], game.player["y"] = belt_x + 0.9, game.belt[6].y
send({"t": "pickup"})
step(2)
pmsgs = take()
picked = [r for m in of_type(pmsgs, "pku") for r in m["l"]]
on_belt = [r for r in picked if r[4]]
check(on_belt and all(r[5] and math.hypot(r[2] / 256 - game.player["x"], r[3] / 256 - game.player["y"]) <= mock_server.PICKUP_DISTANCE + 0.01
                      and r[4] == game.lane_key(r[2] / 256, r[3] / 256) and items.get(r[7]) == r[0] for r in on_belt),
      f"F: the belt's items within reach are taken and said at once (pku, lane key and id): {on_belt[:3]}")
gone = {r[5] for r in on_belt}
step(14)
resent = [m for m in of_type(pmsgs + take(), "bs") if m["k"] > max((m2["k"] for m2 in of_type(pmsgs, "pku")), default=0)]
left_uids = set()
for m in resent:
    sl, i = m.get("sl", []), 0
    while i < len(sl):
        left_uids |= {sl[i + 3 + 4 * j] for j in range(sl[i + 2])}
        i += 3 + sl[i + 2] * 4
check({r[4] for r in on_belt} <= sl_keys(resent) and not gone & left_uids,
      f"F: the lanes taken from come again in sl without the taken items: {sorted({r[4] for r in on_belt})}")

# K10: the mock's coloured lamps in `st`'s lc: the circuit's one going red, green, blue every 300 ticks, the
# window's one amber.
step(620)
lamp_lc = {}
for m in of_type(take(), "st"):
    l = m.get("lc") or []
    for i in range(0, len(l), 2):
        lamp_lc.setdefault(l[i], []).append(l[i + 1])
cycler, amber = list(game.lamp_colors)
check(len(set(lamp_lc.get(cycler, [])) & {0xFF0000, 0x00FF00, 0x0000FF}) >= 2 and set(lamp_lc.get(amber, [])) <= {0xFFA000},
      f"K10: a lamp's colour goes in st's lc when it changes: {lamp_lc}")


# K20: the mock's always-on lamp says so in st's ao (with its first state); its Always on turned off sends
# ao 0, on again 1.
def ao_pairs(msgs):
    return {(a[i], a[i + 1]) for m in of_type(msgs, "st") for a in [m.get("ao") or []] for i in range(0, len(a), 2)}


always_unit = next(iter(game.always_on_lamps))
always_ent = next(e for e in game.entities.values() if e.unit == always_unit)
first = game.lamp_ao_sent.get(always_unit)
game.machine(always_ent)["ao"] = 0
step(31)
ao_off = ao_pairs(take())
game.machine(always_ent)["ao"] = 1
step(31)
ao_on = ao_pairs(take())
check(first == 1 and (always_unit, 0) in ao_off and (always_unit, 1) in ao_on,
      f"K20: the always-on lamp's ao: first {first}, turned off {ao_off}, on again {ao_on}")

# K13: a repair pack held on a damaged wall mends it (4 health a tick, a wall's modifier 2), says so in me's
# rp, its bar rises in hp, and stops without a target.
wall = next(e for e in game.entities.values() if e.unit in game.building_hp and e.name == "stone-wall")
game.player["x"], game.player["y"] = wall.x - 2.0, wall.y
step(2)
take()
before = game.building_hp[wall.unit]
send({"t": "repair", "u": wall.unit, "p": protos["stone-wall"], "x": mock_server.fixed(wall.x), "y": mock_server.fixed(wall.y),
      "item": "repair-pack"})
step(12)
rmsgs = take()
mended = game.building_hp.get(wall.unit, mock_server.BUILDING_HEALTH["stone-wall"]) - before
rp = [m for m in of_type(rmsgs, "me") if m.get("rp") == 1]
bars = [dict(zip(m["l"][::2], m["l"][1::2])).get(wall.unit) for m in of_type(rmsgs, "hp")]
check(36 <= mended <= 48 and rp and rp[-1]["rx"] == mock_server.fixed(wall.x) and any(b is not None and b > before * 1000 / 350 for b in bars),
      f"K13: repair mends the wall, me's rp says where, hp's bar rises: {mended} {rp[-1:]} {bars}")
send({"t": "repair"})
step(2)
held = game.building_hp.get(wall.unit)
step(10)
check(game.building_hp.get(wall.unit) == held and game.player["repair"] is None, "K13: repair without a target stops")
step(30)
slot_msgs = of_type(rmsgs + take(), "slots")
worn = [s for s in (slot_msgs[-1]["l"]["main"] if slot_msgs else []) if s and s[0] == "repair-pack"]
check(worn and len(worn[0]) == 5 and worn[0][2:4] == ["normal", -1] and 900 <= worn[0][4] < 1000,
      f"K13: the worn pack's slot carries its durability: {worn}")

# The add-on link (`ext`, mock_link.py, as link.lua): the welcome says so, an echo comes back, a burst
# stops at the cap, and what the bridge would drop is dropped. Every message through protocol.py.
step(61)
take()
send({"t": "hello", "v": 1, "sid": "link", "w": 0, "z": 1, "b": 1})
step(3)
welcome = of_type(take(), "welcome")
check(welcome and welcome[-1].get("ext") == 1 and "zenith-link-test" in welcome[-1].get("mods", {}),
      f"link: the welcome says ext 1 and lists the fixture mod: {welcome[-1:] and (welcome[-1].get('ext'), welcome[-1].get('mods'))}")
for problem in protocol.ext_problems({"t": "ext", "ch": "zenith-link-test/x", "d": {"echo": "hi"}}, "client"):
    check(False, f"link: a good client ext refused: {problem}")
for bad in ({"t": "ext", "ch": "bad channel", "d": 1}, {"t": "ext", "ch": "zenith-link-test"}, {"t": "ext", "ch": 5, "d": 1},
            {"t": "ext", "ch": "zenith-link-test", "d": "x" * 4100}, {"t": "ext", "ch": "zenith-link-test", "d": 1, "k": 3}):
    check(protocol.ext_problems(bad, "client"), f"link: protocol.py refuses a bad client ext: {str(bad)[:80]}")
step(61)
take()
send({"t": "ext", "ch": "zenith-link-test", "d": {"echo": [1, "two"]}})
step(2)
echo = of_type(take(), "ext")
check(echo and echo[-1]["ch"] == "zenith-link-test" and echo[-1]["d"] == {"echo": [1, "two"]}, f"link: an echo comes back: {echo}")
for bad in ({"ch": "zenith-link-test"}, {"ch": "not-loaded", "d": {"echo": 1}}, {"ch": "bad channel", "d": {"echo": 1}},
            {"ch": "zenith-link-test", "d": {"echo": "x" * 4100}}):
    send({"t": "ext", **bad})
step(2)
check(not of_type(take(), "ext"), "link: no data, a mod not in the game, a bad channel and over 4 KB are dropped")
step(61)
take()
send({"t": "ext", "ch": "zenith-link-test/b", "d": {"burst": 100}})
step(2)
burst = of_type(take(), "ext")
check(len(burst) == 60 and burst[-1]["d"] == {"i": 60}, f"link: a burst of 100 stops at the cap of 60 per 60 ticks ({len(burst)})")
step(61)
take()
for i in range(70):
    send({"t": "ext", "ch": "zenith-link-test", "d": {"echo": i}})
step(2)
echoes = of_type(take(), "ext")
check(len(echoes) == 60, f"link: 70 messages in, 60 answered (the cap in) ({len(echoes)})")
# A companion's error (`err`, link.lua failed): sent back on its channel, the channel closed after 10 within a minute.
check(not protocol.ext_problems({"t": "ext", "k": 1, "ch": "zenith-link-test", "err": "boom"}, "mod")
      and protocol.ext_problems({"t": "ext", "k": 1, "ch": "zenith-link-test", "err": ""}, "mod")
      and protocol.ext_problems({"t": "ext", "k": 1, "ch": "zenith-link-test", "err": "x", "d": 1}, "mod")
      and protocol.ext_problems({"t": "ext", "ch": "zenith-link-test", "err": "x"}, "client")
      and protocol.ext_problems({"t": "ext", "ch": "factorio-3d-bridge", "d": 1}, "client"),
      "link: protocol.py takes the bridge's err and refuses an empty one, one with d, a client's, and the bridge's own channel")
step(61)
take()
for i in range(10):
    send({"t": "ext", "ch": "zenith-link-test/boom", "d": {"boom": 1}})
    step(1)
step(1)
errs = [m for m in of_type(take(), "ext") if "err" in m]
check(len(errs) == 11 and "boom" in errs[0]["err"] and "closed after repeated errors" in errs[-1]["err"],
      f"link: a companion's errors come back as err, the 10th closes the channel ({len(errs)})")
send({"t": "ext", "ch": "zenith-link-test/boom", "d": {"echo": 1}})
send({"t": "ext", "ch": "zenith-link-test", "d": {"echo": 2}})
step(2)
after = of_type(take(), "ext")
check([m.get("d") for m in after] == [{"echo": 2}], f"link: a closed channel is dropped, the others still answer: {after}")

# Distant Horizon LOD (mock_server.py): hello.lod, welcome.lod, lod_sub map/revs/want/stop, procedural biomes.
HELLO_LOD = dict(HELLO, sid="dh-mock", w=0, lod=1, fc=1)
send(HELLO_LOD)
step(2)
wel = of_type(take(), "welcome")
check(wel and wel[-1].get("lod") == 1, f"dh mock: welcome carries lod=1 when asked: {wel[-1:]}")
check(wel and wel[-1].get("fog") and not protocol.problems(wel[-1]),
      "dh mock: an opted-in welcome carries validated arrival runs")
if wel:
    for bad in ([0, 1], [0, 0, 32], [0, 0, 3, 0, 1, 2], [1, 0, 1, 0, 0, 1], [0, 0, -1]):
        check(protocol.problems(dict(wel[-1], x=0, y=0, fog=bad)),
              f"dh mock: malformed arrival runs rejected: {bad}")

send({"t": "lod_sub", "si": 1, "q": 11, "act": "map"})
step(1)
msgs = take()
lodms = of_type(msgs, "lodm")
lodrs = of_type(msgs, "lodr")
check(lodms and lodms[0]["q"] == 11 and lodms[0]["si"] == 1 and len(lodms[0]["w"]) >= 500,
      f"dh mock: map returns wide charted row runs: {len(lodms)} parts, {lodms and len(lodms[0]['w'])} rows")
check(lodrs and lodrs[0]["q"] == 11 and len(lodrs[0]["l"]) >= 3,
      f"dh mock: map returns initial non-zero region revs: {lodrs}")

# Change something in region (0, 0) and ask revs with stale rev 0 vs current rev.
flat0 = lodrs[0]["l"]
revs_map = {(flat0[i], flat0[i + 1]): flat0[i + 2] for i in range(0, len(flat0), 3)}
rev00 = revs_map[(0, 0)]
send({"t": "lod_sub", "si": 1, "q": 12, "act": "revs", "rg": [[0, 0, 0], [9, 9, 0]]})
step(1)
rev_ans = of_type(take(), "lodr")
check(len(rev_ans) == 1 and rev_ans[0]["l"] == [0, 0, rev00], f"dh mock: revs reports stale region only: {rev_ans}")
send({"t": "lod_sub", "si": 1, "q": 13, "act": "revs", "rg": [[0, 0, rev00], [9, 9, 0]]})
step(1)
check(of_type(take(), "lodr")[0]["l"] == [], "dh mock: revs returns empty list when matched")

# Procedural & starter chunks across wide -256..256 range at all 5 resolutions + uncharted (500, 500).
for res_v in (32, 16, 8, 4, 2):
    send({"t": "lod_sub", "si": 1, "res": res_v, "act": "want",
          "c": [[0, 0], [32, 32], [-128, 64], [200, -180], [500, 500]]})
    step(2)
    lods = {(m["cx"], m["cy"]): m for m in of_type(take(), "lod") if m["res"] == res_v}
    check(len(lods) == 5, f"dh mock: got all 5 requested lod chunks at res {res_v}: {list(lods)}")
    check(lods[(500, 500)].get("none") == 1, f"dh mock: outside -256..256 returns none=1 at res {res_v}")
    expected_cells = (32 // res_v) ** 2
    for kc in ((0, 0), (32, 32), (-128, 64), (200, -180)):
        cm = lods[kc]
        check("none" not in cm and sum(cm["tl"][1::2]) == expected_cells and sum(cm["el"][2::3]) == expected_cells,
              f"dh mock: valid lod RLE sums at {kc} res={res_v}")

# Verify procedural area generates multiple tiles/entities and stop clears pending queue.
wide_chunks = [[cx, cy] for cx in range(10, 30) for cy in range(10, 14)]
send({"t": "lod_sub", "si": 1, "res": 8, "act": "want", "c": wide_chunks})
step(2)
wide_msgs = of_type(take(), "lod")
check(any(any(m["el"][i] > 0 for i in range(0, len(m["el"]), 3)) for m in wide_msgs),
      "dh mock: procedural chunks contain entities")
send({"t": "lod_sub", "act": "stop"})
step(2)
check(not of_type(take(), "lod"), "dh mock: stop cancels queued lod chunks")

# Multi-surface (platform si=2, planet si=3), unknown surface, cap at 256, and entity rotation rev bump:
send({"t": "lod_sub", "si": 2, "q": 14, "act": "map"})
step(1)
plat_m = of_type(take(), "lodm")
check(plat_m and plat_m[0]["si"] == 2 and plat_m[0]["w"] == [[-1, -1, 2], [0, -1, 2]],
      f"dh mock: space platform lodm returns 2x2 platform footprint: {plat_m}")
send({"t": "lod_sub", "si": 4, "res": 8, "act": "want", "c": [[0, 0], [99, 99]]})
step(2)
p_lods = {(m["cx"], m["cy"]): m for m in of_type(take(), "lod") if m["si"] == 4}
check((0, 0) in p_lods and "none" not in p_lods[(0, 0)] and p_lods.get((99, 99), {}).get("none") == 1,
      f"dh mock: planet si=4 (vulcanus) serves charted lod chunks and none=1 outside: {p_lods}")
send({"t": "lod_sub", "si": 999, "q": 15, "act": "map"})
send({"t": "lod_sub", "si": 1, "res": 7, "act": "want", "c": [[i, 0] for i in range(300)]})
step(1)
check(len(game.lod_queue) <= 256 and game.lod_res == 8 and not of_type(take(), "lodm"),
      "dh mock: unknown surface ignored, bad res falls back to 8, want capped at 256")
send({"t": "lod_sub", "act": "stop"})
step(1)
take()

# Rotating an entity bumps lod_revs and shows up in lod_sub revs:
rot_ent = next(e for e in game.entities.values() if e.unit)
rot_reg = (math.floor(rot_ent.x / 32 / 16), math.floor(rot_ent.y / 32 / 16))
rev_before_rot = revs_map.get(rot_reg, 0)
send({"t": "rotate", "x": mock_server.fixed(rot_ent.x), "y": mock_server.fixed(rot_ent.y), "u": rot_ent.unit})
step(1)
take()
send({"t": "lod_sub", "si": 1, "q": 16, "act": "revs", "rg": [[rot_reg[0], rot_reg[1], rev_before_rot]]})
step(1)
rot_revs = of_type(take(), "lodr")
check(rot_revs and len(rot_revs[0]["l"]) == 3 and rot_revs[0]["l"][2] > rev_before_rot,
      f"dh mock: entity rotation bumps region rev reported by revs: {rot_revs}")

# Check lod chunk carries pol on Nauvis and tick 150 emits valid pols:
send({"t": "lod_sub", "si": 1, "res": 8, "act": "want", "c": [[0, 0]]})
step(2)
nauvis_lods = [m for m in of_type(take(), "lod") if m["si"] == 1 and (m["cx"], m["cy"]) == (0, 0) and "none" not in m]
check(nauvis_lods and int(nauvis_lods[0].get("pol", 0)) > 0,
      f"dh mock: nauvis lod chunk carries non-zero pol: {nauvis_lods[:1]}")
saved_tick = game.tick
game.tick = 149
step(1)
mock_pols = of_type(take(), "pols")
game.tick = saved_tick
check(mock_pols and len(mock_pols[0].get("l", [])) >= 3 and len(mock_pols[0]["l"]) % 3 == 0,
      f"dh mock: emits pols sparse distant pollution on tick % 300 == 150: {mock_pols[:1]}")

# Reset without lod flag so binary test checks clean default welcome (without lod).
HELLO.update({"w": 0, "sid": "reset-after-dh"})
send(HELLO)
step(2)
reset_wel = of_type(take(), "welcome")
check(reset_wel and "lod" not in reset_wel[-1], f"dh mock: welcome omits lod when hello omits lod: {reset_wel[-1:]}")

# Binary frames (docs/PROTOCOL.md, "Binary frames"): a client whose hello says bin gets every datagram as
# frames, mv in binary, the rest as JSON text inside them, and a welcome that says bin.
HELLO.update({"sid": "binary", "w": 0, "bin": protocol.WIRE_VERSION})
send(HELLO)
HELLO["w"] = 1
send({"t": "sub", "c": [list(c) for c in wanted]})
raw = []
for _ in range(60):
    step(1)
    while True:
        try:
            raw.append(client.recvfrom(65536)[0])
        except BlockingIOError:
            break
binary = [d for d in raw if d[:1] == bytes((protocol.WIRE_MAGIC,))]
msgs = [m for d in raw for m in protocol.split_datagram(d)]
for m in msgs:
    for problem in protocol.problems(m):
        check(False, f"binary: protocol: {problem}")
check(raw and len(binary) == len(raw), f"bin: every datagram is binary frames ({len(binary)} of {len(raw)})")
check([m.get("bin") for m in of_type(msgs, "welcome")] == [protocol.WIRE_VERSION], f"bin: the welcome says bin {protocol.WIRE_VERSION}")
check(not HELLO.get("bs") or any(bytes((protocol.KIND_BS, 0)) in d for d in binary), "bin: bs arrives as kind-17 frames (wire version 2)")
check(of_type(msgs, "mv") and all("z" not in m for m in of_type(msgs, "mv")),
      "bin: mv arrives in binary, its records whole (no z)")
check(any(bytes((protocol.KIND_MV, 0)) in d for d in binary), "bin: ... as kind-16 frames")
# Wire version 3: chunk snapshots and their ents as reliable kind 19 and 20 frames, ih as kind 22.
check(any(bytes((protocol.KIND_CHUNK, protocol.FLAG_RELIABLE)) in d for d in binary)
      and any(bytes((protocol.KIND_ENTS, protocol.FLAG_RELIABLE)) in d for d in binary),
      "bin: chunk and ents arrive as reliable kind-19 and kind-20 frames (wire version 3)")
check(of_type(msgs, "chunk") and all("r" in m for m in of_type(msgs, "chunk") + of_type(msgs, "ents")),
      "bin: ... and keep their r")
check(any(len(e) > 5 for m in of_type(msgs, "ents") for e in m.get("e", [])), "bin: ents records keep their extras (the JSON tail)")
check(not of_type(msgs, "ih") or any(bytes((protocol.KIND_IH, 0)) in d for d in binary), "bin: ih arrives as kind-22 frames")
HELLO.pop("bin")
send(HELLO)
step(2)
take()
raw = []
for _ in range(20):
    step(1)
    while True:
        try:
            raw.append(client.recvfrom(65536)[0])
        except BlockingIOError:
            break
check(raw and not any(d[:1] == bytes((protocol.WIRE_MAGIC,)) for d in raw), "without bin again: JSON text")

# Simulated worker robots (`rb: 1`): JSON and binary v4 emit valid `rb` and exclude worker robots from `mv` and `rc`.
robot_eid = {mock_server.EID["logistic-robot"], mock_server.EID["construction-robot"]}
for use_bin in (False, True):
    HELLO["rb"] = 1
    if use_bin:
        HELLO["bin"] = 4
    else:
        HELLO.pop("bin", None)
    send(HELLO)
    rb_seen, mv_bots, rc_seen = [], [], []
    for _ in range(25):
        step(1)
        for m in take():
            if m["t"] == "rb":
                rb_seen.append(m)
            elif m["t"] == "mv":
                for rec in m["l"]:
                    if rec[1] in robot_eid:
                        mv_bots.append(rec)
            elif m["t"] == "rc":
                rc_seen.append(m)
    mode = "bin4" if use_bin else "json"
    check(rb_seen and any(len(m.get("u", [])) >= 11 for m in rb_seen), f"rb ({mode}): emits rb records")
    check(not mv_bots, f"rb ({mode}): excludes worker robots from mv: {mv_bots[:3]}")
    check(not rc_seen, f"rb ({mode}): skips rc when rb is active")

HELLO.update({"w": 0, "sid": "rb-altc-test", "rb": 1})
HELLO.pop("bin", None)
send(HELLO)
HELLO["w"] = 1
step(4)
take()
send({"t": "altc", "on": 1, "g": 1})
rc_alt_on = []
for _ in range(15):
    step(1)
    rc_alt_on.extend(m for m in take() if m["t"] == "rc")
check(bool(rc_alt_on) and all(not protocol.problems(m) for m in rc_alt_on),
      f"rb + altc on: mock server emits valid rc: {rc_alt_on[:2]}")
send({"t": "altc", "on": 0})
step(2)
rc_alt_clr = [m for m in take() if m["t"] == "rc"]
check(len(rc_alt_clr) >= 1 and rc_alt_clr[-1].get("l") == [],
      f"rb + altc off: mock server clears rc with empty l: {rc_alt_clr}")
rc_alt_after = []
for _ in range(15):
    step(1)
    rc_alt_after.extend(m for m in take() if m["t"] == "rc")
check(not rc_alt_after, f"rb + altc off: mock server stops rc after clear: {rc_alt_after}")

# hello rci: 1 streams rc under rb even when altc is off; rci=0 clears once and stops.
HELLO.update({"rci": 1})
send(HELLO)
rc_rci_on = []
for _ in range(15):
    step(1)
    rc_rci_on.extend(m for m in take() if m["t"] == "rc")
check(bool(rc_rci_on) and all(not protocol.problems(m) for m in rc_rci_on),
      f"rb + rci=1: mock server emits valid rc without altc: {rc_rci_on[:2]}")
HELLO.pop("rci", None)
send(HELLO)
step(2)
rc_rci_clr = [m for m in take() if m["t"] == "rc"]
check(len(rc_rci_clr) >= 1 and rc_rci_clr[-1].get("l") == [],
      f"rb + rci=0: mock server clears rc with empty l: {rc_rci_clr}")
rc_rci_after = []
for _ in range(15):
    step(1)
    rc_rci_after.extend(m for m in take() if m["t"] == "rc")
check(not rc_rci_after, f"rb + rci=0: mock server stops rc after clear: {rc_rci_after}")
HELLO.pop("rb", None)

# Selective NACK ring replay hit & aged-out chunk requeue miss fallback (and protocol.client_problems):
check(not protocol.client_problems({"t": "nack", "r": [1, 2], "c": [[0, 0]]})
      and bool(protocol.client_problems({"t": "nack", "r": []}))
      and bool(protocol.client_problems({"t": "nack", "r": list(range(1, 66))})),
      "protocol.client_problems validates nack schema (1-64 positive r, optional c)")
HELLO.update({"w": 0, "sid": "nack-ring-test"})
send(HELLO)
step(4)
take()
send({"t": "sub", "c": [[0, 0]]})
step(3)
take()
game.send_reliable({"t": "inv", "l": [["iron-plate", 777]]})
step(1)
ring_msgs = take()
inv_hit = next((m for m in ring_msgs if m.get("t") == "inv" and m.get("l") == [["iron-plate", 777]]), None)
check(inv_hit is not None, f"nack mock setup sent inv reliable frame: {ring_msgs}")
hit_r = inv_hit["r"]
rseq_before_nack = game.rseq
send({"t": "nack", "r": [hit_r], "c": [[0, 0]]})
game.receive()  # processes incoming UDP without stepping world updates; sends ring hit directly
for addr_b in list(game.batches):
    game.send_batch(addr_b)
hit_raw = []
while True:
    try:
        hit_raw.extend(protocol.split_datagram(client.recvfrom(65536)[0]))
    except BlockingIOError:
        break
check(len(hit_raw) == 1 and hit_raw[0].get("r") == hit_r and hit_raw[0].get("l") == [["iron-plate", 777]]
      and game.rseq == rseq_before_nack and not game.queue,
      f"nack mock hit: replayed exact r={hit_r} without incrementing rseq ({rseq_before_nack}->{game.rseq}) or queuing chunks: {hit_raw}")

# Push > NACK_RING_SIZE reliable messages so hit_r ages out, then nack with c=[[0,0]] must miss and requeue (0,0):
for idx in range(protocol.NACK_RING_SIZE + 8):
    game.send_reliable({"t": "inv", "l": [["copper-plate", idx + 1]]})
while game.outbox:
    step(1)
    take()
send({"t": "nack", "r": [hit_r], "c": [[0, 0]]})
game.receive()
for addr_b in list(game.batches):
    game.send_batch(addr_b)
miss_raw = []
while True:
    try:
        miss_raw.extend(protocol.split_datagram(client.recvfrom(65536)[0]))
    except BlockingIOError:
        break
check(not any(m.get("r") == hit_r for m in miss_raw) and (0, 0) in game.queue,
      f"nack mock miss (>256 aged out): skips ring replay and requeues chunk (0,0) (queue={game.queue})")
step(3)
requeued = take()
check(any(m.get("t") == "chunk" and (m.get("cx"), m.get("cy")) == (0, 0) for m in requeued),
      f"nack mock miss: requeued chunk (0,0) delivers cleanly: {[m['t'] for m in requeued]}")

# hello/bye clears nack_ring:
send({"t": "bye"})
game.receive()
check(all(x is None for x in game.nack_ring), "nack mock: bye clears nack_ring")

# Inserter events (`ie`), datagram numbering (`dg` via `dq`), and `raise`:
HELLO.update({"w": 0, "sid": "ie-dg-raise", "ie": 1, "dq": 1})
send(HELLO)
step(4)
msgs_ie = take()
for _ in range(SWING_TICKS := 80):
    step(1)
    msgs_ie.extend(take())
ie_msgs = of_type(msgs_ie, "ie")
ih_msgs = of_type(msgs_ie, "ih")
dg_msgs = of_type(msgs_ie, "dg")
check(bool(ie_msgs) and any(len(m["l"]) >= 9 and len(m["l"]) % 9 == 0 for m in ie_msgs),
      "ie=1 emits 9-int inserter event records")
check(not ih_msgs, f"ie=1 suppresses ih samples (got {len(ih_msgs)})")
check(bool(dg_msgs) and all(b["n"] > a["n"] for a, b in zip(dg_msgs, dg_msgs[1:])),
      f"dq=1 emits monotonically numbered dg trailers ({len(dg_msgs)} dgs)")

# Binary mode also emits valid KIND_DG frames and ie=2 emits both ie and ih:
HELLO.update({"w": 1, "ie": 2, "bin": protocol.WIRE_VERSION})
send(HELLO)
msgs_both = []
for _ in range(SWING_TICKS):
    step(1)
    msgs_both.extend(take())
check(bool(of_type(msgs_both, "ie")) and bool(of_type(msgs_both, "ih")) and bool(of_type(msgs_both, "dg")),
      "ie=2 + dq=1 + bin emits ie, ih, and binary dg frames")

# `raise` via /f3d-debug raise:
send({"t": "cmd", "id": 9901, "text": "/f3d-debug raise"})
step(2)
msgs_raise = take()
check(bool(of_type(msgs_raise, "raise")), "cmd /f3d-debug raise emits raise message")
HELLO.pop("ie", None)
HELLO.pop("dq", None)
HELLO.pop("bin", None)

# Batch 3 mock coverage: rblk, rdet.cm, and container sort (C1, C11, C12)
HELLO.update({"sid": "batch3-mock", "w": 0})
send(HELLO)
step(2)
b3_msgs = take()
b3_rdet = [m for m in of_type(b3_msgs, "rdet") if m.get("part") == 1]
check(b3_rdet and "assembling-machine-1" in b3_rdet[0].get("cm", {}).get("crafting", []),
      f"mock rdet part 1 sends cm crafting machines: {b3_rdet[:1] and b3_rdet[0].get('cm')}")
check(b3_rdet and b3_rdet[0].get("sc") == {"stone-furnace": [["pressure", 10, 1e9]]}, "and sc, the surface conditions")

send({"t": "rblk", "u": [101, 102, 103]})
step(1)
b3_rblk = of_type(take(), "rblk")
check(len(b3_rblk) == 1 and b3_rblk[0].get("b") == [[101, 1], [102, 1], [103, 1]],
      f"mock rblk returns [unit, block_id] rows: {b3_rblk}")

chest_ent = next(e for e in game.entities.values() if e.name == "wooden-chest")
game.player["x"], game.player["y"] = chest_ent.x - 1.0, chest_ent.y
game.machine(chest_ent)["inv"]["chest"] = {"copper-plate": 5, "coal": 3, "iron-plate": 10}
send({"t": "open", "u": chest_ent.unit, "p": protos["wooden-chest"],
      "x": mock_server.fixed(chest_ent.x), "y": mock_server.fixed(chest_ent.y)})
step(2)
take()
send({"t": "sort", "inv": "chest", "u": chest_ent.unit})
step(1)
b3_gui = [m for m in of_type(take(), "gui") if m.get("u") == chest_ent.unit]
check(list(game.machine(chest_ent)["inv"]["chest"].keys()) == ["coal", "copper-plate", "iron-plate"]
      and bool(b3_gui),
      f"mock sort inv=chest sorts chest inventory and refreshes gui: {list(game.machine(chest_ent)['inv']['chest'])}")
send({"t": "close"})
step(1)
take()

# Other #2: protocol.client_problems & mock_server clipboard bp_get (i == -2) + optional `to` slot
check(not protocol.client_problems({"t": "bp_get", "q": 1, "i": -2}), "protocol allows bp_get i=-2")
check(not protocol.client_problems({"t": "bp_get", "q": 1, "i": -2, "to": 0}), "protocol allows bp_get i=-2 to=0")
check(not protocol.client_problems({"t": "bp_get", "q": 1, "i": -2, "to": -1}), "protocol allows bp_get i=-2 to=-1")
check(not protocol.client_problems({"t": "bp_get", "q": 1, "i": -2, "to": 12}), "protocol allows bp_get i=-2 to=12")
check(bool(protocol.client_problems({"t": "bp_get", "q": 1, "i": -2, "to": -2})), "protocol rejects bp_get to=-2")
check(bool(protocol.client_problems({"t": "bp_get", "q": 1, "i": "bad"})), "protocol rejects non-int bp_get i")

# rel-031-arms: focus `ir` (live inserter radius) is optional, whole tiles 0..128; the mock keeps it as session.lua does.
check(not protocol.client_problems({"t": "focus", "x": 0, "y": 0, "r": 48}) and not protocol.client_problems({"t": "focus", "x": 0, "y": 0, "r": 48, "ir": 0})
      and not protocol.client_problems({"t": "focus", "x": 0, "y": 0, "r": 48, "ir": 128}), "protocol allows focus without ir and ir 0..128")
check(all(protocol.client_problems({"t": "focus", "x": 0, "y": 0, "r": 48, "ir": v}) for v in (-1, 129, 40.5, "40", True)),
      "protocol rejects focus ir outside whole tiles 0..128")
send({"t": "focus", "x": 0, "y": 0, "r": 48, "ir": 40})
step(1)
ir_kept = game.live_ir
send({"t": "focus", "x": 0, "y": 0, "r": 48, "ir": 400})
step(1)
ir_bad = game.live_ir
send({"t": "focus", "x": 0, "y": 0, "r": 48})
step(1)
check(ir_kept == 40 and ir_bad is None and game.live_ir is None, f"mock keeps focus ir 40, drops a bad one and none: {ir_kept}, {ir_bad}, {game.live_ir}")
take()

game.clipboard = []
send({"t": "bp_get", "q": 810, "i": -2})
step(1)
m_empty_clip = [m for m in of_type(take(), "bp") if m.get("q") == 810]
check(len(m_empty_clip) == 1 and "empty" in str(m_empty_clip[0].get("err", "")).lower(),
      f"mock bp_get i=-2 on empty clipboard returns error: {m_empty_clip}")

# Copy an entity into mock clipboard, then export (i=-2), save to=0, save to=specific slot, reject occupied, save to=-1.
send({"t": "copy", "x1": mock_server.fixed(chest_ent.x - 1), "y1": mock_server.fixed(chest_ent.y - 1),
      "x2": mock_server.fixed(chest_ent.x + 1), "y2": mock_server.fixed(chest_ent.y + 1), "cut": 0, "bp": 0})
step(1)
take()
send({"t": "bp_get", "q": 811, "i": -2})
step(1)
m_clip_bp = [m for m in of_type(take(), "bp") if m.get("q") == 811]
check(len(m_clip_bp) == 1 and m_clip_bp[0].get("i") == -2 and m_clip_bp[0].get("item") == "blueprint"
      and bool(m_clip_bp[0].get("s")),
      f"mock bp_get i=-2 exports clipboard blueprint string: {m_clip_bp}")

send({"t": "bp_get", "q": 812, "i": -2, "to": 0})
step(1)
m_save0 = take()
m_ok0 = [m for m in of_type(m_save0, "bp_ok") if m.get("q") == 812]
saved_slot = m_ok0[0]["i"] if m_ok0 else 0
check(len(m_ok0) == 1 and saved_slot >= 1 and m_ok0[0].get("item") == "blueprint"
      and bool(of_type(m_save0, "slots")) and bool(of_type(m_save0, "inv")),
      f"mock bp_get i=-2 to=0 saves clipboard to free slot and refreshes slots/inv: {m_ok0}")

send({"t": "bp_get", "q": 813, "i": -2, "to": saved_slot})
step(1)
m_occ = [m for m in of_type(take(), "bp") if m.get("q") == 813]
check(len(m_occ) == 1 and "empty" in str(m_occ[0].get("err", "")).lower(),
      f"mock bp_get i=-2 to=occupied slot returns error: {m_occ}")

send({"t": "bp_get", "q": 814, "i": -2, "to": -1})
step(1)
m_cur = [m for m in of_type(take(), "bp_ok") if m.get("q") == 814]
check(len(m_cur) == 1 and m_cur[0].get("i") == -1 and m_cur[0].get("item") == "blueprint" and bool(game.lib_cursor),
      f"mock bp_get i=-2 to=-1 copies clipboard into lib_cursor: {m_cur}")

hover_packet = {"t": "hinfo", "k": 1, "q": 1, "u": 1, "cs": 750, "ms": 10667, "st": "working",
                "reason": "working", "finished": 0, "last": "Engineer", "hp": 390, "maxhp": 400, "rawq": -100, "pollution": 7600,
                "fl": [{"fluid": "water", "amount": 0, "capacity": 40, "role": "input"}]}
check(not protocol.problems(hover_packet), "hinfo: compact crafter fields are valid with a dry input")
for bad in ({"cs": -1}, {"cs": True}, {"ms": 0}, {"ms": 2.5}, {"st": "stopped"},
            {"reason": ""}, {"last": 32}, {"finished": -1}, {"finished": 1.5}, {"hp": False}, {"maxhp": 0},
            {"rawq": 25}, {"rawq": -0.1}, {"pollution": "7.6"},
            {"fl": [dict(hover_packet["fl"][0], role="both")]}):
    check(bool(protocol.problems({**hover_packet, **bad})), f"hinfo rejects malformed hover metadata: {bad}")
check(protocol.problems({"t": "hinfo", "k": 1, "q": 1, "u": 1, "fl": [{"fluid": "water", "amount": 500, "capacity": 50000, "temperature": 15}]}) == [],
      "protocol accepts valid hinfo.fl fluid-wagon boxes")
fl_bad = protocol.problems({"t": "hinfo", "k": 1, "q": 1, "u": 1, "fl": [{"fluid": "", "amount": -1, "capacity": 10}]})
check(any("hinfo: fl" in p for p in fl_bad),
      f"protocol rejects invalid hinfo.fl entries: {fl_bad}")
check(protocol.problems({"t": "hinfo", "k": 1, "q": 1, "u": 1, "fseg": ["water", 12400, 25000, 15]}) == [],
      "protocol accepts valid hinfo.fseg")
check(protocol.problems({"t": "hinfo", "k": 1, "q": 1, "u": 1, "fseg": ["", 0, 100, 15]}) == [],
      "protocol accepts empty hinfo.fseg")
for extra in ({"pw": {"out": 600000, "max": 900000}}, {"pw": {"e": 2500000, "b": 5000000}},
              {"temp": [672, 1000]}, {"kills": 12}, {"held": ["iron-plate", 2, "rare"]}):
    check(protocol.problems({"t": "hinfo", "k": 1, "q": 1, "u": 1, **extra}) == [],
          f"protocol accepts machine hinfo field {extra}")
for bad_extra in ({"pw": {}}, {"pw": {"out": -1}}, {"pw": {"unknown": 1}}, {"temp": [500]}, {"temp": [500, -1]},
                  {"kills": -1}, {"held": ["", 1]}, {"held": ["iron-plate", 0]}):
    check(bool(protocol.problems({"t": "hinfo", "k": 1, "q": 1, "u": 1, **bad_extra})),
          f"protocol rejects malformed machine hinfo field {bad_extra}")
for mname in ("lab", "boiler", "steam-engine", "gun-turret", "inserter"):
    ent = game.add(mock_server.Entity(game._unit(), mname, 90.0, 90.0))
    take()
    send({"t": "hinfo", "q": 102, "u": ent.unit, "p": 0, "x": 0, "y": 0})
    step(1)
    mhs = [m for m in of_type(take(), "hinfo") if m.get("q") == 102]
    check(len(mhs) == 1 and not protocol.problems(mhs[0]), f"mock server produces valid hinfo for {mname}: {mhs}")
    game.remove(ent)
# What a combinator's signals are besides their names (`sg`): all four kinds.
rare = {"type": "item", "name": "iron-plate", "quality": "rare"}
iron_fluid = {"type": "fluid", "name": "water"}
for cname, settings, want in (
        ("arithmetic-combinator", {"first_signal": rare, "second_constant": 2, "operation": "*", "output_signal": iron_fluid},
         {"k": "a", "op": "*", "s1": "iron-plate", "c2": 2, "out": "water", "sg": {"s1": ["item", "rare"], "out": ["fluid"]}}),
        ("decider-combinator", {"conditions": [{"first_signal": rare, "comparator": ">", "constant": 5}], "outputs": [{"signal": iron_fluid}]},
         {"k": "d", "cn": 1, "c": {"cmp": ">", "s1": "iron-plate", "c": 5, "sg": {"s1": ["item", "rare"]}}, "on": 1, "o": "water", "cp": 1,
          "sg": {"o": ["fluid"]}}),
        ("selector-combinator", {"operation": "count", "count_signal": iron_fluid},
         {"k": "s", "op": "count", "max": 1, "c1": 0, "out": "water", "sg": {"out": ["fluid"]}}),
        ("constant-combinator", {"enabled": True, "sections": [{"g": "", "on": 1, "m": 1, "s": [["item", "iron-plate", 10, "rare"], ["fluid", "water", 3]]}]},
         {"k": "c", "on": 1, "n": 2, "s": [["iron-plate", 10, "rare"], ["water", 3]], "sg": {"s": [["item", "rare"], ["fluid"]]}})):
    ent = game.add(mock_server.Entity(game._unit(), cname, 90.0, 90.0))
    game.machine(ent)["cb"] = settings
    hc = game.hover_info({"u": ent.unit, "q": 103})
    check(hc.get("cb") == want and not protocol.problems({**hc, "k": 1}), f"hinfo: a {cname}'s signals with types and qualities: {hc}")
    game.remove(ent)
for bad_sg in ({"s1": ["item"]}, {"out": ["thing"]}, {"out": ["item", "normal"]}, {"out": "item"}, {}, {"k": ["item"]}):
    check(bool(protocol.problems({"t": "hinfo", "k": 1, "q": 1, "u": 1, "cb": {"k": "a", "out": "water", "sg": bad_sg}})),
          f"protocol rejects a malformed sg: {bad_sg}")
check(bool(protocol.problems({"t": "hinfo", "k": 1, "q": 1, "u": 1, "sw": {"on": 1, "cc": {"s1": "water", "sg": {"s1": []}}}})),
      "protocol looks at a condition's sg too")
check(not protocol.problems({"t": "hinfo", "k": 1, "q": 1, "u": 1, "cb": {"k": "a", "out": "water"}}), "and takes a summary without one")
fseg_bad = protocol.problems({"t": "hinfo", "k": 1, "q": 1, "u": 1, "fseg": ["water", -1, 100, 15]})
check(any("hinfo: fseg" in p for p in fseg_bad),
      f"protocol rejects invalid hinfo.fseg: {fseg_bad}")
p0 = pipes[0]
take()
send({"t": "hinfo", "q": 99, "u": p0[0], "p": p0[1], "x": p0[2], "y": p0[3]})
step(1)
hp0 = [m for m in of_type(take(), "hinfo") if m.get("q") == 99]
check(len(hp0) == 1 and hp0[0].get("fseg") == ["water", 550, 600, 15],
      f"mock server hinfo.fseg sums connected water pipe+boiler network (550/600): {hp0}")

# The bridge governor's `ups` report (gov.lua) and `gv` in wb: the mock stores the report and, with --gov-pressure, tells it.
check(not protocol.client_problems({"t": "ups", "u": 583, "ul": 591, "ld": 0, "h": 1})
      and all(protocol.client_problems(m) for m in ({"t": "ups", "u": 6001, "ul": 0, "ld": 0, "h": 1}, {"t": "ups", "u": 1.5, "ul": 0, "ld": 0, "h": 1},
                                                    {"t": "ups", "u": 1, "ul": 1, "ld": 2, "h": 1}, {"t": "ups", "u": 1, "ul": 1, "ld": 0}))
      and not protocol.problems({"t": "wb", "k": 1, "b": 300, "avg": 0, "max": 0, "over": 0, "n": 60, "q": {}, "gv": [3, 9, 3, 0, 0, 0]})
      and all(protocol.problems({"t": "wb", "k": 1, "b": 300, "avg": 0, "max": 0, "over": 0, "n": 60, "q": {}, "gv": gv})
              for gv in ([3, 9, 3, 0, 0], [3, 9, 3, 0, 0, -1], [3, 9, 3, 0, 0, 1.5])),
      "protocol: ups is {u, ul 0-6000, ld, h 0/1}; wb's gv is six whole numbers >= 0")
take()
step(61)
check(not [m for m in of_type(take(), "wb") if "gv" in m], "mock: no gv in wb without --gov-pressure")
game.gov_pressure = 4
send({"t": "ups", "u": 400, "ul": 410, "ld": 0, "h": 1})
step(61)
gvs = [m.get("gv") for m in of_type(take(), "wb")]
check(gvs and gvs[-1] == [4, 9, 3, 0, 0, 0], f"mock --gov-pressure 4: wb carries gv for a client that reported h 1: {gvs[-1:]}")
send({"t": "ups", "u": 400, "ul": 410, "ld": 0, "h": 0})
step(61)
check(not [m for m in of_type(take(), "wb") if "gv" in m], "mock --gov-pressure: no gv for a client that reports h 0")
send({"t": "ups", "u": 400, "ul": 410, "ld": 0, "h": 1})
step(361)
check(not [m for m in of_type(take(), "wb")[-1:] if "gv" in m], "mock --gov-pressure: no gv 5 seconds after the last report")
game.gov_pressure = None

# The relay's `mux` (docs/PROTOCOL.md, "The relay's mux socket"): protocol-valid only as {t, p 1-65535}; the mock ignores it
# without --mux; with --mux the client's datagrams come as frames [client port u16 LE][length u32 LE][bytes] on that
# port, one datagram a tick (when it has anything to say), and nothing on the client's own socket.
check(not protocol.client_problems({"t": "mux", "p": 40000}) and not protocol.client_problems({"t": "mux", "p": 1})
      and all(protocol.client_problems(m) for m in ({"t": "mux"}, {"t": "mux", "p": 0}, {"t": "mux", "p": 65536},
                                                    {"t": "mux", "p": 1.5}, {"t": "mux", "p": "5"}, {"t": "mux", "p": 5, "x": 1})),
      "protocol: mux is {t, p: whole number 1-65535}")
mux_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
mux_sock.bind(("127.0.0.1", 0))
mux_sock.setblocking(False)
mux_port = mux_sock.getsockname()[1]
take()
send({"t": "mux", "p": mux_port})
step(5)
check(len(take()) > 0 and not game.mux_ports, "mock without --mux: `mux` ignored, the client's own socket still gets everything")
game.mux_on = True
send({"t": "mux", "p": mux_port})
step(1)
take()
try:
    while True:
        mux_sock.recvfrom(65536)
except BlockingIOError:
    pass
mux_datagrams, mux_pieces = 0, []
for _ in range(20):
    step(1)
    try:
        while True:
            data, _ = mux_sock.recvfrom(65536)
            mux_datagrams += 1
            at = 0
            while at + 6 <= len(data):
                cport, n = struct.unpack_from("<HI", data, at)
                mux_pieces.append((cport, data[at + 6:at + 6 + n]))
                at += 6 + n
            check(at == len(data), "mock --mux: a mux datagram is whole frames")
    except BlockingIOError:
        pass
check(5 <= mux_datagrams <= 20 and len(mux_pieces) == mux_datagrams and all(p == client.getsockname()[1] for p, _ in mux_pieces),
      f"mock --mux: at most one mux datagram a tick, a frame each for the client's port: {mux_datagrams} datagrams, {len(mux_pieces)} frames")
check(all(protocol.split_datagram(b) for _, b in mux_pieces) and not take(),
      "mock --mux: each frame is a datagram of messages, and nothing comes on the client's own socket")
game.mux_on = False
game.mux_ports.clear()
mux_sock.close()
step(2)
check(len(take()) > 0, "mock: back to the client's own socket without --mux")

# R5: Heading driving mode (`hd`) turns the parked car toward the target world heading.
car = next(m for m in game.movers if m["unit"] == 601)
game.player["x"], game.player["y"] = car["x"], car["y"] - 2.0
send({"t": "focus", "x": int(round(car["x"] * 256)), "y": int(round(car["y"] * 256)), "r": 48})
send({"t": "enter"})
step(4)
car_ori_before = car["o"]
take()
for _ in range(8):
    send({"t": "drive", "a": 1, "s": 0, "hd": 0})  # target North (0)
    step(9)
msgs = take()
car_ori_after = [r[4] for m in of_type(msgs, "mv") for r in m["l"] if r[0] == car["unit"]]
check(bool(car_ori_after) and (abs(car_ori_after[-1] - 0) < 250 or car_ori_after[-1] > 750),
      f"R5: heading mode steers mock car toward target heading: {car_ori_before} -> {car_ori_after[-1:]}")
send({"t": "drive", "a": 0, "s": 0})
send({"t": "enter"})
step(2)

# R4: remote driving on the mock's locomotive emits `rd`, switches to manual, and `rd=0` stops.
mock_loco = next(m for m in game.movers if m["name"] == "locomotive")
lx, ly, _ = game.mover_state(mock_loco)
game.train["manual"] = False
take()
send({"t": "drive", "rd": 1, "u": mock_loco["unit"], "x": int(round(lx * 256)), "y": int(round(ly * 256)), "a": 0, "s": 0})
step(2)
rd_on = of_type(take(), "rd")
check(game.train["manual"] is True and any(m.get("u") == mock_loco["unit"] for m in rd_on),
      f"R4: mock remote driving switches train to manual and sends rd: {rd_on}")
send({"t": "couple", "c": 1})
step(2)
check(any("Nothing to connect to" in m["text"] for m in of_type(take(), "msg")),
      "R4: couple while remote driving in mock addresses the remote train")
send({"t": "drive", "rd": 0, "a": 0, "s": 0})
step(2)
rd_off = of_type(take(), "rd")
check(any(m.get("u") == 0 for m in rd_off), f"R4: mock rd=0 stops remote driving: {rd_off}")

# Belt playback: hello pb gives a `pb` every tick; put together, its lanes are the belts' own; without pb there is none.
_pb_was = dict(HELLO)
HELLO.update(bs=1, pb=1)
send(HELLO)
send({"t": "focus", "x": 0, "y": 0, "r": 48, "vr": 40})
take()
pb_lanes, pb_ks, pb_bad, pb_kinds = {}, [], [], set()
for _ in range(150):
    step()
    for m in of_type(take(), "pb"):
        pb_ks.append(m["k"])
        pb_kinds |= set(m["n"][::3])
        for key in m["d"]:
            pb_lanes.pop(key, None)
        for key, its in protocol.pb_lanes(m["l"]):
            pb_lanes[key] = its
        truth = {}
        for uid, _, x, y in game.belt_items() + game.belt_field_items():
            truth.setdefault(game.lane_key(x, y), set()).add(uid % 2 ** 32)
        pb_bad += [key for key in pb_lanes if key // 8 // 65536 % 6 == m["k"] % 6 and {u for u, _ in pb_lanes[key]} != truth.get(key, set())]
check(len(pb_ks) == 150 and all(b - a == 1 for a, b in zip(pb_ks, pb_ks[1:])), f"playback: a pb every tick ({len(pb_ks)} of 150)")
check(len(pb_lanes) > 4 and not pb_bad, f"playback: {len(pb_lanes)} lanes, each as it is at its reading: {pb_bad[:4]}")
check(all(u in pb_kinds for its in pb_lanes.values() for u, _ in its), "playback: every item listed was said what it is")
HELLO.clear()
HELLO.update(_pb_was)
send(HELLO)
step(2)
take()
step(20)
check(not of_type(take(), "pb"), "playback: none for a client that doesn't ask")

# Planned on the 2D map (`si`): a ghost however far, and nothing here for another surface.
mp_at = {"x": 256 * 400 + 128, "y": 256 * 400 + 128, "d": 0}
mp_here = game.surface_index()
take()
send({"t": "build", "item": "wooden-chest", "si": mp_here, **mp_at})
step(2)
mp_msgs = take()
mp_ghosts = [e for e in game.entities.values() if e.type == "entity-ghost" and (e.x, e.y) == (400.5, 400.5)]
check(len(mp_ghosts) == 1 and of_type(mp_msgs, "hist"), f"si: a click on the map places a ghost there, undoably: {len(mp_ghosts)} {of_type(mp_msgs, 'msg')}")
send({"t": "build", "item": "wooden-chest", "si": mp_here + 50, **mp_at})
step(2)
check(any("surface" in m["text"] for m in of_type(take(), "msg")), "si: a surface the mock hasn't got is refused")

# spks (speakers.lua's twin): a programmable speaker that sounds, changes its note, falls silent; its alert in `al`.
sk = next(e for e in game.entities.values() if e.type == "programmable-speaker")
sk_set = game.machine(sk)["spk"]
sk_set.update(mode="surface", poly=1, vol=0.5, inst=3, note=2)
sk_set["al"].update(show=1, map=1, icon={"type": "virtual", "name": "signal-A"}, msg="Out of coal")
step(61)
sk_none = take()
check(not of_type(sk_none, "spks") and not any(r[0] == "custom" for m in of_type(sk_none, "al") for r in m["l"]),
      "speakers: neither for a client that doesn't ask")
HELLO.update(spks=1, w=1)  # (w 0 would begin a new handshake with each hello)
send(HELLO)
step(62)
sk_msgs = take()
sk_at = [mock_server.fixed(sk.x), mock_server.fixed(sk.y), 1]
check([m["l"] for m in of_type(sk_msgs, "spks")] == [[[sk.unit, 1, *sk_at, 1, 10, 200, 50, "base/sound/programmable-speaker/piano1-03.ogg"]]],
      f"speakers: one row as it begins: {[m['l'] for m in of_type(sk_msgs, 'spks')]}")
sk_al = [r for m in of_type(sk_msgs, "al") for r in m["l"] if r[0] == "custom"]
check(sk_al and sk_al[0] == ["custom", 1, [[*sk_at, sk.name, sk.unit, "Out of coal", ["virtual", "signal-A"], 1]]],
      f"speakers: its alert with its message, icon and map mark: {sk_al[:1]}")
send({"t": "alov"})
step(1)
sk_over = of_type(take(), "alov")
check(sk_over and ["custom", 1, 1, *sk_at[:2], sk.unit, [[sk.name, 1]], "Out of coal", ["virtual", "signal-A"]] in sk_over[0]["l"]
      and any(r[0] == "destroyed" for r in sk_over[0]["l"]) and not any(r[0] == "no_fuel" for r in sk_over[0]["l"]),
      f"the Alert overview's lines, asked for: {sk_over[:1]}")
sk_set.update(vol=0.25)
step(2)  # (a reliable message made in a tick goes out with the next one's)
sk_vol = [m["l"] for m in of_type(take(), "spks")]
check(sk_vol == [[[sk.unit, 1, 25]]], f"speakers: only its new volume: {sk_vol} at tick {game.tick}")
step(302)  # (each 300 ticks, and out with the tick after)
check(any(m.get("on") == [sk.unit] for m in of_type(take(), "spks")), "speakers: every few seconds those that are on")
sk_set["al"]["show"] = 0
step(2)
check([m["l"] for m in of_type(take(), "spks")] == [[[sk.unit, 0]]], "speakers: and one as it ends")
check(protocol.problems({"t": "spks", "k": 1, "r": 1, "l": [[5, 1, 0, 0, 1, 3, 1, 200, 50, "a.ogg"]]})
      and protocol.problems({"t": "spks", "k": 1, "r": 1, "l": [[5, 1]]})
      and protocol.problems({"t": "al", "k": 1, "l": [["custom", 1, [[0, 0, 1, "programmable-speaker", 5, "hi"]]]]}),
      "speakers: an unknown mode, a short row that is on and an alert without its icon are refused")
HELLO.pop("spks")
send(HELLO)
step(2)
take()

# Machines' status and speed: hello mst gives `mst` on change; without it there is none.
_mst_was = dict(HELLO)
HELLO.update(mst=1, w=1)
send(HELLO)
take()
mst_said, mst_codes = {}, set()
for _ in range(640):
    step()
    for m in of_type(take(), "mst"):
        for u, v in zip(m["l"][::2], m["l"][1::2]):
            check(mst_said.get(u) != v, f"mst: only what changed: {u} {v}")
            mst_said[u] = v
            mst_codes.add(v & 255)
check(16 in mst_codes, f"mst: the roboport recharging in its turn: {mst_codes}")
check({32, 8, 16} <= {v >> 8 for v in mst_said.values()}, f"mst: one machine at 2x, one at half speed: {mst_said}")
check([game.beacon_colours(-1)] == [0], "mst: a beacon without modules has no colours")
for _mods, _want in (({"speed-module": 2}, 34), ({"efficiency-module": 1}, 1), ({"speed-module": 1, "efficiency-module": 1}, 18), ({"x": 1}, 15)):
    game.machines[-7] = {"inv": {"modules": _mods}}
    check(game.beacon_colours(-7) == _want, f"mst: a beacon's colours for {_mods}: {game.beacon_colours(-7)}")
# hello mt: the two slots' tiers above the colour byte, 2 bits each (a name's -2 or -3, else 1).
game.machines[-7] = {"inv": {"modules": {"speed-module-3": 1, "efficiency-module-2": 1}}}
check([game.beacon_colours(-7), game.beacon_colours(-7, True)] == [18, 18 + 256 * (3 + 4 * 2)],
      f"mst: a beacon's tiers by slot: {game.beacon_colours(-7, True)}")
check(protocol.client_problems({**HELLO, "mt": 2}) and not protocol.client_problems({**HELLO, "mt": 1}), "mst: hello mt is 1 or absent")
del game.machines[-7]
HELLO.clear()
HELLO.update(_mst_was)
send(HELLO)
step(2)
take()
step(40)
check(not of_type(take(), "mst"), "mst: none for a client that doesn't ask")

# Every RELIABLE | IMMEDIATE protocol type must be represented across tools/mock*.py:
import re as _re
_mock_src = "\n".join(p.read_text(encoding="utf-8") for p in sorted(pathlib.Path(__file__).resolve().parent.glob("mock*.py")))
_mock_types = set(_re.findall(r'["\']t["\']\s*:\s*["\']([a-z0-9_]+)["\']', _mock_src))
_mock_types |= set(_re.findall(r'send_(?:list|parts|now|reliable)\(\s*["\']([a-z0-9_]+)["\']', _mock_src))
_missing_mock = sorted((protocol.RELIABLE | protocol.IMMEDIATE) - _mock_types)
check(not _missing_mock, f"100% RELIABLE | IMMEDIATE mock coverage (missing: {_missing_mock})")

# Lists too long for one message (`gl`, `rmap`), as with an overhaul mod: here with a small limit.
_limit, mock_server.LIST_PART_BYTES = mock_server.LIST_PART_BYTES, 60
ll_was = game.player["x"], game.player["y"]
game.player["x"], game.player["y"] = 5.0, -1.0
game.send_recipe_details()
send({"t": "open", "u": asm[0], "p": asm[1], "x": asm[2], "y": asm[3]})
step(58)
ll_msgs = take()
game.player["x"], game.player["y"] = ll_was
mock_server.LIST_PART_BYTES = _limit
ll_rdet, ll_rmap = of_type(ll_msgs, "rdet"), [m for m in of_type(ll_msgs, "rmap") if m["lk"] == "cm"]
check("cm" not in ll_rdet[0] and [r for m in ll_rmap for r in m["l"]] == [["crafting", "assembling-machine-1"], ["crafting", "assembling-machine-2"]],
      f"rmap: rdet's map follows it: {ll_rmap}")
ll_gl, ll_gui = [m for m in of_type(ll_msgs, "gl") if m["lk"] == "rl"], of_type(ll_msgs, "gui")
check(len(ll_gl) > 1 and "electronic-circuit" in [r for m in ll_gl for r in m["l"]] and ll_gui and "rl" not in ll_gui[0],
      f"gl: a window's long list goes ahead of its state: {ll_gl[:2]}")
check(not [p for m in ll_msgs if m["t"] in ("gl", "rmap") for p in protocol.problems(m)], "gl, rmap: as the protocol says")

if failures:
    print(f"\n{len(failures)} check(s) failed")
    sys.exit(1)
print("all mock server checks passed")
