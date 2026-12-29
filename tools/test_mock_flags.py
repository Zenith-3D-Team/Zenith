#!/usr/bin/env python3
"""What the mock server sends only to a client whose hello asks for it, each message by protocol.py's rules, and one bad
row of each refused: stumps and corpses (`cx`: `crp`), trees' looks (`tv`), stickers (`sk`), smoke (`smk`), an undo entry
told again and the clipboard in parts (`ha`); `names` and `vc`, which everyone gets; and the optional fields the bridge
sends that nothing else here asks for (`wk`, chances, `sky` `ad`, `gfx` `bank` and tints, the silo's `tl`).

    python tools/test_mock_flags.py

A few seconds: the mock tick by tick over localhost UDP, as test_mock_server.py, which has everything else.
"""
import json
import pathlib
import socket
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import mock_machines  # noqa: E402
import mock_mod_gfx  # noqa: E402
import mock_server  # noqa: E402
import protocol  # noqa: E402

sys.stdout.reconfigure(errors="backslashreplace")
failures = []


def check(cond, what):
    if not cond:
        failures.append(what)
        print("FAIL:", what)


class Client:
    """The mock's game and one client of it, saying hello with `flags`."""

    def __init__(self, sid, prepare=None, **flags):
        self.game = mock_server.MockGame(seed=1, drop=0.0)
        self.game.build_starter_base()
        if prepare:
            prepare(self.game)
        self.game.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.game.sock.bind(("127.0.0.1", 0))
        self.game.sock.setblocking(False)
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 8 * 1024 * 1024)
        self.sock.bind(("127.0.0.1", 0))
        self.sock.setblocking(False)
        self.hello = {"t": "hello", "v": 1, "sid": sid, "w": 0, "b": 1, **flags}
        self.send(self.hello)
        self.hello["w"] = 1
        self.first = self.run(6)
        self.protos = {rec[1]: rec[0] for m in self.first if m["t"] == "protos" for rec in m["l"]}

    def send(self, msg):
        for problem in protocol.client_problems(msg):
            check(False, f"a command the protocol refuses: {problem}")
        self.sock.sendto(json.dumps(msg).encode(), self.game.sock.getsockname())

    def run(self, ticks=2):
        """So many ticks on: every message, each looked at by the protocol's rules."""
        out = []
        for _ in range(ticks):
            if self.game.tick % 60 == 59:
                self.send(self.hello)
            self.game.step()
            while True:
                try:
                    data, _ = self.sock.recvfrom(65536)
                except BlockingIOError:
                    break
                out += protocol.split_datagram(data)
        for msg in out:
            for problem in protocol.problems(msg):
                check(False, f"protocol: {problem}")
        return out

    def ask(self, msg, ticks=2):
        self.send(msg)
        return self.run(ticks)

    def close(self):
        self.sock.close()
        self.game.sock.close()


def of(msgs, t):
    return [m for m in msgs if m["t"] == t]


def refused(msg, word, what):
    """protocol.py finds fault with `msg` and says so with `word`."""
    found = protocol.problems({"k": 1, **({"r": 1} if msg["t"] in protocol.RELIABLE else {}), **msg})
    check(any(word in p for p in found), f"refused: {what}: {found}")


CHUNKS = [[x, y] for x in range(-2, 2) for y in range(-2, 2)]


def looks(c):
    """Everything of the first seconds with the chunks round the start: (messages, tree records)."""
    c.send({"t": "focus", "x": 0, "y": 0, "r": 96})
    msgs = c.first + c.ask({"t": "sub", "c": CHUNKS}, 340)
    trees = {c.protos[n] for n in c.protos if n.startswith("tree-") and "stump" not in n}
    return msgs, [e for m in of(msgs, "ents") for e in m["e"] if e[1] in trees]


def test_a_client_without_the_flags():
    c = Client("old")
    msgs, trees = looks(c)
    kinds = {m["t"] for m in msgs}
    check(not kinds & {"crp", "tv", "sk", "smk", "spks"}, f"nothing it didn't ask for: {sorted(kinds & {'crp', 'tv', 'sk', 'smk', 'spks'})}")
    check("tv" not in of(msgs, "welcome")[0] and trees and not any("tv" in x for e in trees for x in e[5:]), "no tree says how it looks")
    names = [r for m in of(msgs, "names") for r in m["l"]]
    check(names and all(r[0] == "entity" and r[1].startswith("tree-") and r[2] == ["entity-name.tree"] for r in names), f"`names` for everyone: {names[:2]}")
    vc = of(msgs, "vc")
    check(vc and vc[0]["l"][:3] == [601, 0xFF331A, 255], f"`vc` for everyone: {vc[:1]}")
    c.close()


def test_a_client_with_them():
    c = Client("new", cx=1, tv=1, sk=1, smk=1, ha=1)
    msgs, trees = looks(c)
    check(of(msgs, "welcome")[0].get("tv") == 1 and trees and all("tv" in e[5] for e in trees), "every tree says how it looks")
    crp = of(msgs, "crp")
    check(len(crp) == 1 and (crp[0]["cx"], crp[0]["cy"]) == (-1, 0) and crp[0]["l"][:2] == [c.protos["tree-01-stump"], c.protos["tree-01"]]
          and len(crp[0]["l"]) == 4 * protocol.CRP_WIDTH, f"the stumps and dead biters of their chunk: {crp}")
    smk = of(msgs, "smk")
    check(len(smk) == 2 and smk[0].get("part") == 1 and smk[1].get("w") == [250, 2000] and smk[1]["ld"][1::2] == [10] * (len(smk[1]["ld"]) // 2)
          and smk[1]["ld"], f"the smoke's list, then the wind and the engines' loads: {[list(m) for m in smk]}")
    sk = of(msgs, "sk")
    check(len(sk) >= 20 and sk[-1]["l"] and set(sk[-1]["l"][1::3]) <= {"fire-sticker", "slowdown-sticker"}, f"what sticks to the biters, four times a second: {sk[-1:]}")
    tree = next(e for e in trees if e[3] % 8192 < 16 * 256)  # (the mock changes a chunk's upper half)
    cx, cy = tree[2] // 8192, tree[3] // 8192
    c.game.trees_change(cx, cy)
    told = of(c.run(2), "tv")
    check(bool(told) and (told[0]["cx"], told[0]["cy"], told[0]["b"]) == (cx, cy, 15), f"trees that changed are told: {told}")

    r = c.protos["tree-01-stump"]
    refused({"t": "crp", "cx": 0, "cy": 0, "l": [r, 0, 8192, 0, 0, 0]}, "crp", "a stump in the next chunk")
    refused({"t": "crp", "cx": 0, "cy": 0, "l": [r, 0, 5]}, "crp", "half a row")
    refused({"t": "tv", "cx": 0, "cy": 0, "b": 1, "l": [100, 2000, 5]}, "tv", "a tree in a band that isn't told")
    refused({"t": "sk", "l": [5, "", 60]}, "sk", "a sticker without a name")
    refused({"t": "smk", "ld": [5, 101]}, "smk", "a load over the most")
    refused({"t": "smk", "part": 1, "parts": 1, "e": [[1, [[1, 2, 3]]]]}, "smk", "a source too short")
    refused({"t": "names", "part": 1, "parts": 1, "l": [["planet", "x", "X"]]}, "names", "a kind that isn't one")
    refused({"t": "vc", "l": [5, 0x1000000, 255]}, "vc", "a colour of more than 24 bits")
    refused({"t": "vc", "l": []}, "vc", "none at all")
    c.close()


def test_a_flag_said_later():
    c = Client("later")
    c.hello["smk"] = 1
    check(len(of(c.ask(c.hello), "smk")) == 2 and not of(c.ask(c.hello), "smk"), "smoke is sent as it is first asked for, once")
    c.close()


def build(x, st):
    return {"t": "build", "item": "wooden-chest", "x": (x * 256) + 128, "y": 60 * 256 + 128, "d": 0, "ghost": 1, "si": 1, "st": st}


def test_undo():
    for ha in (0, 1):
        c = Client(f"undo-{ha}", **({"ha": 1} if ha else {}))
        hist = of(c.ask(build(60, 3)) + c.ask(build(62, 3)) + c.ask(build(64, 4)), "hist")
        check([(m["h"], m["n"], m.get("again")) for m in hist] == [(1, 1, None), (1, 2, 1), (2, 1, None)], f"a drag of ghosts is one entry, the next another: {hist}")
        ghosts = lambda: sorted(e.x for e in c.game.entities.values() if e.type == "entity-ghost" and e.y == 60.5)
        c.ask({"t": "undo", "h": 1})
        check(ghosts() == [64.5], f"undoing the drag takes all of its ghosts: {ghosts()}")
        c.ask({"t": "redo", "h": 1})
        check(ghosts() == [60.5, 62.5, 64.5], f"and redoing it brings them back: {ghosts()}")
        # A big area is counted a moment later: `n` 0 first, then again, but not to an older client that has a newer entry by then.
        area = {"t": "decon", "i": 0, "x1": -100 * 256, "y1": -100 * 256, "x2": 100 * 256, "y2": 100 * 256, "cancel": 0}
        c.send(area)
        c.send(build(70, 5))
        hist = of(c.run(5), "hist")
        check([(m["h"], m["n"] > 0, m.get("again")) for m in hist] == [(3, False, None), (4, True, None)] + ([(3, True, 1)] if ha else []),
              f"hello ha {ha}: a big mark's count: {hist}")
        area.update(x1=400 * 256, x2=500 * 256, y1=400 * 256, y2=500 * 256)
        hist = of(c.ask(area, 5), "hist")
        check([(m["h"], m["n"], m.get("again")) for m in hist] == [(5, 0, None), (5, 0, 1)] and 5 not in c.game.history, f"one that marked nothing goes again: {hist}")
        hist = of(c.ask({**area, "x2": 401 * 256}), "hist")
        check(not hist, f"a small one that marks nothing is none: {hist}")
        c.close()


def test_clipboard():
    def belts(game):
        for i in range(700):
            game.add(mock_server.Entity(game._unit(), "transport-belt", 200.5 + i % 70, 200.5 + i // 70, 0))

    for clp in (0, 1):
        c = Client(f"clip-{clp}", belts, **({"clp": 1} if clp else {}))
        copy = {"t": "copy", "x1": 200 * 256, "y1": 200 * 256, "x2": 270 * 256, "y2": 210 * 256, "cut": 0, "bp": 0}
        was, mock_server.CLIP_PART_BYTES = mock_server.CLIP_PART_BYTES, 5000
        clip = of(c.ask(copy, 4), "clip")
        parts = [(m.get("part"), m.get("parts")) for m in clip]
        check(parts == ([(i + 1, len(clip)) for i in range(len(clip))] if clp else [(None, None)]) and (len(clip) > 1) == bool(clp),
              f"hello clp {clp}: 700 rows in parts for a client that joins them: {parts}")
        check(len({tuple(r[:4]) for m in clip for r in m["l"]}) == 700 and sum(len(m["l"]) for m in clip) == 700, "every row once")
        whole = len(clip)
        clip = of(c.ask({**copy, "y2": 290 * 256}, 4), "clip")
        check(len(clip) == whole + 1 and clip[0]["l"] == [], "a big copy without a number empties the clipboard first")
        clip = of(c.ask({**copy, "y2": 290 * 256, "q": 9}, 4), "clip")
        check(len(clip) == whole and all(m.get("q") == 9 for m in clip), f"one with a number doesn't: {[(len(m['l']), m.get('q')) for m in clip]}")
        mock_server.CLIP_PART_BYTES = was
        c.close()
    refused({"t": "clip", "l": [], "part": 4, "parts": 3}, "clip", "a part past the last")
    refused({"t": "clip", "l": [[1, 0, 0, 0]], "w": 1}, "clip", "still being made, but with rows")


def test_fields():
    c = Client("fields", lambda game: mock_machines.build_gallery(game, mock_server.Entity))
    msgs, _ = looks(c)
    ghosts = [e for m in of(msgs, "ents") for e in m["e"] if e[1] == c.protos["entity-ghost"]]
    check(len(ghosts) == 1 and ghosts[0][5] == {"gh": c.protos["assembling-machine-1"], "wk": 1}, f"the ghost over a wreck: {ghosts}")
    refused({"t": "add", "e": [7, 1, 0, 0, 0, {"wk": 1}]}, "wk", "a wreck under what is no ghost")

    scrap = next((r for m in of(msgs, "rdet") for r in m["l"] if r[0] == "scrap-recycling"), None)
    check(scrap is not None and len(scrap) == 11 and scrap[9][0] == ["item", "iron-gear-wheel", 0.2] and scrap[10][0] == [0.2, 1, 1]
          and len(scrap[10]) == 12, f"scrap's twelve chances in the crafting tooltip: {scrap}")
    refused({"t": "rdet", "part": 1, "parts": 1, "l": [[*(scrap or [""] * 10)[:10], [[1, 1, 1]]]]}, "detail", "one chance for twelve products")
    page = of(c.ask({"t": "pedia", "kind": "recipe", "name": "iron-gear-wheel-recycling"}), "pedia")
    check(page and page[0]["found"] == 1 and page[0]["d"]["prod_detail"] == [[1, 0, 1, 0.5]], f"half a plate on its page: {page}")
    recycler = next(e for e in c.game.entities.values() if e.name == "recycler")
    card = of(c.ask({"t": "hinfo", "q": 1, "u": recycler.unit, "p": 0, "x": 0, "y": 0}), "hinfo")
    check(card and card[0]["io"]["o"][0][3] == 0.2 and len(card[0]["io"]["o"]) == 12, f"the recycler's card: {card}")
    screen = {"t": "gui", "u": recycler.unit}
    mock_machines.fill(screen, recycler, c.game.machine(recycler), "furnace", mock_server.MACHINE_RECIPES, mock_server.SMELTING, False)
    check(screen["rd"]["od"][-1] == [0.01, 1, 1] and not protocol.machine_info_problems(screen, "furnace"), f"its window: {screen['rd']}")
    check(protocol.machine_info_problems({**screen, "rd": {**screen["rd"], "od": [[2, 1, 1]] * 12}}, "furnace"), "refused: a chance over 1")

    silo = c.game.space.silo
    info = lambda: c.game.space.gui_fields(silo, c.game.machine(silo), "silo")["rk"]
    check("tl" not in info(), "travelling to platforms is researched")
    c.game.travel_locked = True
    check(info().get("tl") == 1, "and says so when it isn't")

    check("ad" not in of(msgs, "sky")[-1], "the day goes on on Nauvis")
    c.game.switch_surface("platform", 0.0, 0.0)
    sky = of(c.run(130), "sky")
    check(sky and sky[-1].get("ad") == 1, f"a platform is always in its day: {sky[-1:]}")
    refused({"t": "sky", "d": 0, "n": 0, "ad": 2}, "ad", "sky ad 2")
    c.close()

    d = mock_mod_gfx.LIST
    gfx = {"t": "gfx", "fp": "x", "part": 1, "parts": 1}
    pics = d["decor"]["zenith-test-pebbles"]["pics"]
    check(d["tiles"]["grass-1"]["bank"][1] == 0 and [p[8][4] for p in pics if len(p) > 8] == [0, 1] and not protocol.gfx_problems({**gfx, "d": d}),
          "the graphics list has a bank and both kinds of tint")
    refused({**gfx, "d": {"tiles": {"a": {**d["tiles"]["grass-1"], "bank": ["x.png", 2]}}}}, "bank", "a bank neither steep nor a beach")
    refused({**gfx, "d": {"decor": {"a": {"layer": "x", "box": [0, 0, 1, 1], "pics": [[*pics[0][:8], [1, 1, 1, 1]]]}}}}, "decorative", "a tint without its kind")


def test_commands():
    hello = {"t": "hello", "v": 1, "sid": "x", "w": 1}
    good = lambda m: not protocol.client_problems(m)
    check(good({**hello, **{k: 1 for k in protocol.HELLO_FLAGS}, "ie": 2, "pn": "zen"}), "a hello with every flag")
    for k in ("sk", "spks", "tv", "ha", "smk", "cx", "pb"):
        check(any(k in p for p in protocol.client_problems({**hello, k: 2})), f"refused: hello {k} 2")
    check(not good({**hello, "ie": 3}) and not good({**hello, "pn": "x" * 101}), "refused: ie 3, a name too long")
    plan = {"t": "blueprint", "i": 1, "x": 0, "y": 0, "d": 0}
    check(good({**plan, "si": 2, "st": 7, "sf": 1}), "planned on the map, in a drag, super-forced")
    for bad in ({"si": 0}, {"si": "nauvis"}, {"st": 1.5}, {"sf": 2}):
        check(not good({**plan, **bad}), f"refused: blueprint {bad}")
    paste = {"t": "paste", "x": 0, "y": 0, "d": 0, "bm": 0}
    check(good({**paste, "st": 7}) and not good({**paste, "st": 1.5}), "a paste carries its drag's number, a whole one")
    overview = {"t": "alov", "m": 0, "l": [[]]}
    refused(overview, "alov", "an empty line of the Alert overview, named and not an IndexError")


for test in (test_a_client_without_the_flags, test_a_client_with_them, test_a_flag_said_later, test_undo, test_clipboard, test_fields, test_commands):
    test()
print(f"test_mock_flags: {len(failures)} failure(s)" if failures else "test_mock_flags: OK")
sys.exit(1 if failures else 0)
