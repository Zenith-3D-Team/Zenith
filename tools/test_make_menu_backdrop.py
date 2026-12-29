#!/usr/bin/env python3
"""The menu's built-in backdrops (client/data/menu_world*.json) and the tool that cleans them (make_menu_backdrop.py):
what ships holds nothing of the player who recorded it, and a cleaned recording replays as the recording does.

    python tools/test_make_menu_backdrop.py
"""

import copy
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import make_menu_backdrop as tool  # noqa: E402

DATA = os.path.join(os.path.dirname(HERE), "client", "data")
RAW = {"asteroid": {"small-metallic-asteroid": {}}, "lab": {"lab": {}}, "train-stop": {"train-stop": {}}, "tile": {"foundation": {}},
       "item": {"lab": {"stack_size": 10}}}
fails = []


def check(ok, what):
    print(("ok    " if ok else "FAIL  ") + what)
    if not ok:
        fails.append(what)


def recording():
    """Two asteroids: 7 flies out after the 10th `mv`, 8 dies then; a lab, a named stop and another mod's machine."""
    msgs = [{"t": "protos", "dt": 0.0, "l": [[1.0, "small-metallic-asteroid", "asteroid"], [2.0, "lab", "lab"], [3.0, "train-stop", "train-stop"]]},
            {"t": "tprotos", "dt": 0.0, "l": [[5.0, "foundation"]]},
            {"t": "chunk", "dt": 0.0, "cx": 0.0, "cy": 0.0, "tiles": [5.0, 1024.0], "_tiles": [5.0] * 4},
            {"t": "ents", "dt": 0.0, "cx": 0.0, "cy": 0.0, "e": [[11.0, 2.0, 256.0, 256.0, 0.0], [12.0, 3.0, 512.0, 256.0, 0.0, {"n": "Jo's stop"}]]}]
    for i in range(20):
        l = [[7.0, 1.0, 100.0 + 10 * i, 50.0, 0.0], [8.0, 1.0, 0.0, 0.0, 0.0]] if i < 10 else []
        msgs.append({"t": "mv", "dt": i / 20.0, "k": 3.0 * i, "l": l})
    msgs.append({"t": "died", "dt": 0.5, "u": 8.0, "p": 1.0, "x": 0.0, "y": 0.0})
    msgs.append({"t": "ih", "dt": 0.6, "l": [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 9.0]})
    return {"v": 1.0, "save": "Jo's world", "taken": "today", "name": "Mine", "space": True, "messages": msgs}


def cleaned(snap):
    data, dropped = tool.clean(snap, RAW)
    return data, dropped, tool.carried_on(data["messages"])


def test_tool():
    snap = recording()
    data, dropped, flown = cleaned(snap)
    text = json.dumps(data)
    check("Jo" not in text and "Mine" not in text and "today" not in text, "the save, the name, the time and a stop's name are out")
    check(not dropped and tool.differences(snap, data, dropped, flown) == [], "the cleaned file replays as the recording")
    frames = [m for m in data["messages"] if m["t"] == "mv"]
    check(flown == {7: 10} and frames[-1]["l"] == [[7, 1, 290, 50, 0]], "an asteroid that flew out goes straight on; one that died doesn't: %s" % frames[-1]["l"])
    for what, spoil in {
        "an entity lost": lambda d: d["messages"][3]["e"].pop(),
        "a message lost": lambda d: d["messages"].pop(),
        "a moved mover": lambda d: d["messages"][5]["l"][0].__setitem__(2, 0),
        "a message's time": lambda d: d["messages"][6].__setitem__("dt", 9),
        "the file's own field": lambda d: d.pop("space"),
        "an inserter's hand": lambda d: d["messages"][-1]["l"].__setitem__(5, 77),
        "the save left in": lambda d: d.__setitem__("save", "x"),
    }.items():
        bad = copy.deepcopy(data)
        spoil(bad)
        check(tool.differences(snap, bad, dropped, flown) != [], "noticed: " + what)
    snap["messages"][0]["l"].append([4.0, "krastorio-thing", "lab"])
    snap["messages"][3]["e"].append([13.0, 4.0, 0.0, 0.0, 0.0])
    data, dropped, _ = cleaned(snap)
    check(dropped["protos"] == ["krastorio-thing"] and dropped["ents"] == [13.0] and "krastorio" not in json.dumps(data), "another mod's machine is dropped and told")
    data["messages"][3]["e"][0].append({"who": "Jo"})
    check(any("{}" in w for w in tool.unknown(data, RAW)), "a string that is nobody's is noticed, a field's name too")
    # Something dropped: what else differs is still seen.
    data, dropped, flown = cleaned(snap)
    check(tool.differences(snap, data, dropped, flown) == [], "with a machine dropped the rest replays the same")
    data["messages"][-1]["l"][5] = 77
    check(tool.differences(snap, data, dropped, flown) != [], "and a spoilt message is still noticed")
    data, dropped, flown = cleaned(snap)
    [m for m in data["messages"] if m["t"] == "mv"][-1]["l"][0][2] = 9999
    check(tool.differences(snap, data, dropped, flown) != [], "an asteroid that jumps on past the edge is noticed")


def test_shipped():
    files = sorted(f for f in os.listdir(DATA) if re.match(r"menu_world.*\.json$", f))
    check(files == ["menu_world.json", "menu_world_aquilo.json"], "the built-in backdrops: %s" % files)
    for name in files:
        with open(os.path.join(DATA, name), encoding="utf-8") as f:
            data = json.load(f)
        check(not any(k in data for k in tool.LEFT_OUT), "%s: no save, name or time" % name)
        said = tool.strings(data)
        odd = {k for w, c in said.items() if w.endswith("{}") for k in c if not re.fullmatch(r"[a-z0-9]+(-[a-z0-9]+)*", k)}
        check(not odd, "%s: no field named by a player: %s" % (name, sorted(odd)))
        text = [s for c in said.values() for s in c]
        check(not any(re.search(r"\d+\.\d+\.\d+\.\d+|[A-Za-z]:[\\/]|@|\s", s) and s != tool.STOP_NAME for s in text), "%s: no address, path, mail or typed text" % name)
        stops = [s for w, c in said.items() if w.startswith("messages(ents)") and w.endswith("[].n") for s in c]
        check(all(s == tool.STOP_NAME for s in stops), "%s: no train stop's name" % name)
        kinds = {m["t"] for m in data["messages"]}
        check(not kinds & {"players", "chat", "welcome", "gui", "plat_names"}, "%s: nothing of players or the server" % name)
    with open(os.path.join(DATA, "menu_world.json"), encoding="utf-8") as f:
        data = json.load(f)
    steps = [m for m in data["messages"] if m["t"] == "steps"]
    paths = list(tool.sound_paths(steps[0])) if steps else []
    check(len(steps) == 1 and paths != [] and all(p.split("/")[0] in tool.VANILLA_MODS for p in paths),
          "the default has the sound list, vanilla files' paths only (%d)" % len(paths))


test_tool()
test_shipped()
print("MENU BACKDROP TOOL FAILS: %d" % len(fails))
sys.exit(1 if fails else 0)
