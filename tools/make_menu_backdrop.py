#!/usr/bin/env python3
"""Makes the main menu's built-in backdrop, client/data/menu_world.json, from a player's backdrop snapshot.

    python tools/make_menu_backdrop.py <snapshot> [--dump data-raw-dump.json] [--sounds list.json] [--factorio DIR] [--check]

The snapshot is what the Esc menu's "Use this view as the menu backdrop" writes (a file in user://backdrops/,
user://menu-backdrop.json.gz before 0.2.2; backdrop_recorder.gd: Godot's compressed-file format, or plain JSON). The defaults shipped
since 0.2.2 were recorded that way in vanilla Space Age games. Before one can ship:

- every prototype name in it (entities and their types, tiles, items and the entities they build, fluids,
  resource categories, the mods of its sounds' files) is checked against vanilla Factorio's data.raw, from
  `factorio --dump-data` with no other mods (base, space-age, quality, elevated-rails, recycler, core; as
  tools/icon_index.py runs it) or --dump. A prototype row of any other mod is dropped with what uses it
  (its entities, its eprops), and listed; so are the names entities carry (Alt-mode's icon `ai`: recipes, items,
  fluids, signals; the fluids of `fc`): a field naming something else is left out of its entity;
- what the player typed is taken out: the save's name, the backdrop's name and the time it was taken are left out,
  and a train stop's name becomes "Train stop" (the rest of the file is numbers and prototype names);
- every string field left is listed by where it is, with how many and a few values, for the release check; one that
  is no vanilla prototype's name, no path of a vanilla file and none of the messages' own words (WORDS) stops the tool.

Added, as a recording doesn't have them:
- the bridge's sound list (`steps`), when the recording has none (the recorder keeps it since 0.3.4): from a headless
  vanilla Factorio (menu_backdrop_sounds.py) or --sounds, cut to what the backdrop has;
- an asteroid that flew out of what the bridge tells (some 75 tiles from the view's middle) vanished there, in plain sight
  once the camera turns: it flies straight on to the recording's end (carried_on()).

The result is then compared with the snapshot, message by message (differences()): anything that differs besides the
above stops the tool.

Whole numbers are written without ".0" (Godot wrote every number as a float). Two more cuts that change nothing
the menu draws: a chunk's `_tiles` (its tiles as the client decoded them, which the recorder kept with the message;
the menu reads `tiles`) is left out, and the inserter hands (`ih`) are delta-coded (`z` 1, as the bridge sends them
to a client that asks; the menu's inserter layer reads both). --check writes nothing.
The menu draws the result as menu_background.gd's default, from the snapshot's saved camera view.
"""

import argparse
import collections
import json
import math
import os
import struct
import sys
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(os.path.dirname(HERE), "client", "data", "menu_world.json")
VANILLA_MODS = ("core", "base", "space-age", "quality", "elevated-rails", "recycler")
STOP_NAME = "Train stop"
## The fields of the file and its messages: any other that is no vanilla name is listed as a string is.
FIELDS = set("""
    ac ai ao at b ba bd bs camera cb center col cr cs cu cw cx cy d days dmt dt e epm ept es ew fa fb fc fg fj fo
    fov fr from fx fy g gb hl i id ids ip isq k l lc ld len length lm low lp lr md messages middle mr ms n of og
    os ou p pa part parts passing pb pc pc_mod pf platform proj pu puppet pw q qu r rf rk rr rs rsd rv s sh sides
    size sl sm snap sp spd spin spr src ss sv sx t tb tbd tmr to tr tsd ttr u ua v vf vp vs w wb whole ww x xf xl
    y z zv txt planet space
""".split())
## Where clean() may take something out: these can't be compared whole once it did.
MAY_DROP = ("protos", "tprotos", "iprotos", "fprotos", "eprops", "ents")
LEFT_OUT = ("save", "taken", "name")
## The messages' own words: directions, connection kinds, the camera's projection, a belt group.
WORDS = {"", "perspective", "orthogonal", "i", "o", "s", "l", "r", "nl", "nr", "b", "f", "c", "m", "a", "g", "w", "t", "linked-belts", STOP_NAME}


def read_snapshot(path):
    with open(path, "rb") as f:
        b = f.read()
    if b[:4] != b"GCPF":
        return json.loads(b)
    # FileAccess.open_compressed: "GCPF", mode, block size, raw size, each block's size, the blocks.
    mode, block, total = struct.unpack_from("<III", b, 4)
    n = (total + block - 1) // block if total else 0
    sizes = struct.unpack_from("<%dI" % n, b, 16)
    off = 16 + 4 * n
    out = bytearray()
    for s in sizes:
        if mode == 3:
            out += zlib.decompress(b[off:off + s], 16 + 15)  # gzip
        elif mode == 1:
            out += zlib.decompress(b[off:off + s], -15)  # deflate
        else:
            raise SystemExit("%s: compression mode %d isn't read here (gzip or deflate)" % (path, mode))
        off += s
    return json.loads(bytes(out))


def whole(v):
    if isinstance(v, float) and v.is_integer() and abs(v) < 2 ** 53:
        return int(v)
    if isinstance(v, list):
        return [whole(x) for x in v]
    if isinstance(v, dict):
        return {k: whole(x) for k, x in v.items()}
    return v


def delta_coded(l, width):
    """A flat list of `width`-number records as differences from the record before (`z` 1)."""
    out = []
    prev = [0] * width
    for i in range(0, len(l) - width + 1, width):
        for j in range(width):
            out.append(l[i + j] - prev[j])
            prev[j] = l[i + j]
    return out


def clean(snap, raw):
    by_type = {t: set(v) for t, v in raw.items()}
    every = set().union(*by_type.values())
    items = set().union(*(set(v) for v in raw.values() if any(isinstance(p, dict) and "stack_size" in p for p in v.values())))
    # Alt-mode icon types (`ai`) -> the names they may hold.
    icon_names = {"item": items, "fluid": by_type.get("fluid", set()), "recipe": by_type.get("recipe", set()),
                  "virtual-signal": by_type.get("virtual-signal", set()), "entity": every}

    def vanilla_icon(ai):
        if not isinstance(ai, list) or len(ai) < 2:
            return True
        names = [ai[1]] + (ai[2] if len(ai) > 2 and isinstance(ai[2], list) else [])
        allowed = icon_names.get(ai[0], every)
        return all(n in allowed for n in names if isinstance(n, str) and n != "")

    def vanilla_fluids(fc):
        fluids = by_type.get("fluid", set())
        return all(not (isinstance(c, list) and len(c) > 4 and c[4] not in ("", None) and c[4] not in fluids) for c in fc or [])
    dropped = collections.defaultdict(list)
    gone_protos = set()
    messages = []
    for m in snap["messages"]:
        t = m.get("t")
        if t in ("protos", "tprotos", "iprotos", "fprotos"):
            keep = []
            for r in m.get("l", []):
                name = r[1]
                if t == "protos":
                    ok = r[2] in by_type and name in by_type[r[2]]
                elif t == "tprotos":
                    ok = name in by_type.get("tile", ())
                elif t == "fprotos":
                    ok = name in by_type.get("fluid", ())
                else:
                    ok = name in items and (len(r) < 3 or r[2] == "" or r[2] in every)
                if ok:
                    keep.append(r)
                else:
                    dropped[t].append(name)
                    if t == "protos":
                        gone_protos.add(int(r[0]))
            m = dict(m, l=keep)
        elif t == "eprops":
            keep = []
            for r in m.get("l", []):
                o = r[4] if len(r) > 4 and isinstance(r[4], dict) else {}
                rk = o.get("rk")
                cats = [rk] if isinstance(rk, str) else (rk or [])
                bad = [c for c in cats if c not in by_type.get("resource-category", ())]
                bad += [o[k] for k in ("ms", "rsd") if k in o and o[k].split("/")[0] not in VANILLA_MODS]
                if int(r[0]) in gone_protos or bad:
                    dropped["eprops"].append(r[0] if not bad else bad)
                else:
                    keep.append(r)
            m = dict(m, l=keep)
        elif t == "ents":
            keep = []
            for e in m.get("e", []):
                if int(e[1]) in gone_protos:
                    dropped["ents"].append(e[0])
                    continue
                if len(e) > 5 and isinstance(e[5], dict):
                    o = dict(e[5])
                    if "n" in o:
                        o["n"] = STOP_NAME
                    if "ai" in o and not vanilla_icon(o["ai"]):
                        dropped["ai"].append(o.pop("ai"))
                    if "fc" in o and not vanilla_fluids(o["fc"]):
                        dropped["fc"].append(o.pop("fc"))
                    e = e[:5] + [o] + e[6:]
                keep.append(e)
            m = dict(m, e=keep)
        elif t == "chunk":
            m = {k: v for k, v in m.items() if k != "_tiles"}
        messages.append(m)
    out = whole({k: v for k, v in snap.items() if k not in LEFT_OUT})
    out["messages"] = whole(messages)
    for m in out["messages"]:
        if m.get("t") == "ih" and int(m.get("z", 0)) != 1 and isinstance(m.get("l"), list):
            m["l"] = delta_coded(m["l"], 4)
            m["z"] = 1
    return out, dropped


def sound_paths(steps):
    for s in steps.get("s", []):
        if isinstance(s, list) and s:
            yield from s[0] if isinstance(s[0], list) else [s[0]]


def with_sounds(data, listed):
    """The bridge's sound list put after the other prototypes, cut to what is there or flies past."""
    import menu_backdrop_sounds
    used, tiles = set(), set()
    names = {}
    for m in data["messages"]:
        t = m["t"]
        if t == "protos":
            names.update({r[0]: r[1] for r in m["l"]})
        elif t == "ents":
            used.update(e[1] for e in m["e"])
        elif t == "mv":
            used.update(r[1] for r in m["l"])
        elif t == "died":
            used.add(m["p"])
        elif t == "chunk":
            tiles.update(m.get("tiles", [])[::2])
    tile_names = {r[1]: r[0] for m in data["messages"] if m["t"] == "tprotos" for r in m["l"] if r[0] in tiles}
    robots = ("logistic-robot", "construction-robot")  # (told apart from the rest, as `rb`)
    steps = menu_backdrop_sounds.trimmed(listed, {n: i for i, n in names.items() if i in used or n in robots}, tile_names)
    bad = [p for p in sound_paths(steps) if p.split("/")[0] not in VANILLA_MODS]
    if bad:
        raise SystemExit("sounds that aren't vanilla: %s" % bad)
    steps["dt"] = 0
    at = next((i for i, m in enumerate(data["messages"]) if m["t"] == "chunk"), len(data["messages"]))
    data["messages"].insert(at, steps)


def carried_on(messages):
    """An asteroid that ends without dying has flown out of the recording's reach: it flies on, straight, in every later
    `mv`. Returns {unit: updates added}."""
    frames = [m for m in messages if m["t"] == "mv"]
    dead = {m["u"] for m in messages if m["t"] == "died"}
    track = collections.defaultdict(list)
    for i, m in enumerate(frames):
        for r in m["l"]:
            track[r[0]].append((i, r))
    flying = {r[0] for m in messages if m["t"] == "protos" for r in m["l"] if r[2] == "asteroid"}
    added = {}
    for unit, v in track.items():
        last, row = v[-1]
        if last == len(frames) - 1 or unit in dead or len(v) < 2 or row[1] not in flying:
            continue
        first, was = v[max(0, len(v) - 15)]
        ticks = frames[last]["k"] - frames[first]["k"]
        vx, vy = (row[2] - was[2]) / ticks, (row[3] - was[3]) / ticks
        for m in frames[last + 1:]:
            t = m["k"] - frames[last]["k"]
            m["l"].append([unit, row[1], round(row[2] + vx * t), round(row[3] + vy * t)] + row[4:])
        added[unit] = len(frames) - 1 - last
    return added


def plain(l):
    """delta_coded() undone (`z` 1)."""
    out = list(l)
    for i in range(4, len(out)):
        out[i] += out[i - 4]
    return out


def differences(snap, data, dropped, flown):
    """What a replay of `data` would be told otherwise than one of `snap`, besides what clean(), with_sounds() and carried_on()
    say they do. Both as JSON reads them; numbers by value (1.0 is 1)."""
    out = ["the file's `%s`" % k for k in set(snap) | set(data) if k not in LEFT_OUT + ("messages",) and snap.get(k) != data.get(k)]
    out += ["`%s` left in" % k for k in LEFT_OUT if k in data]
    had_sounds = any(m["t"] == "steps" for m in snap["messages"])
    new = [m for m in data["messages"] if had_sounds or m["t"] != "steps"]
    if len(new) != len(snap["messages"]):
        return out + ["%d messages of %d" % (len(new), len(snap["messages"]))]
    tracks = collections.Counter()
    last, speed = {}, {}  # unit -> (tick, x, y), its fastest so far (a tick)
    for i, (a, b) in enumerate(zip(snap["messages"], new)):
        t = a["t"]
        a = {k: v for k, v in a.items() if k != "_tiles"}
        b = dict(b)
        if t == "ih" and a.get("z") != 1 and b.pop("z", 0) == 1:
            b["l"] = plain(b["l"])
        elif t == "mv":
            n = len(a["l"])
            tracks.update(r[0] for r in b["l"][n:])
            for j, r in enumerate(b["l"]):
                if r[0] in last and b["k"] > last[r[0]][0]:
                    k, x, y = last[r[0]]
                    v = math.hypot(r[2] - x, r[3] - y) / (b["k"] - k)
                    if j >= n and v > speed.get(r[0], 0) * 1.5 + 1:
                        out.append("message %d: %s jumps on past the recording's edge" % (i, r[0]))
                    speed[r[0]] = max(v, speed.get(r[0], 0))
                last[r[0]] = (b["k"], r[2], r[3])
            b["l"] = b["l"][:n]
        elif t == "ents":
            b["e"] = [e[:5] + [dict(e[5], n=o[5]["n"])] + e[6:] if len(o) > 5 and isinstance(o[5], dict) and "n" in o[5] and len(e) > 5 else e
                      for e, o in zip(b["e"], a["e"])] if len(b["e"]) == len(a["e"]) else b["e"]
        if a != b and not (dropped and t in MAY_DROP):
            out.append("message %d (%s at %s s): %s" % (i, t, a.get("dt"), [k for k in set(a) | set(b) if a.get(k) != b.get(k)]))
    if dict(tracks) != flown:
        out.append("movers added: %s, not %s" % (dict(tracks), flown))
    return out


def unknown(data, raw):
    """The strings that are neither vanilla's nor the messages' own words: {where: [values]}."""
    names = set(raw).union(*(set(v) for v in raw.values())) | WORDS
    out = {}
    for where, c in strings(data).items():
        if where == "messages(steps).xl[][]":
            continue  # (the bridge's own two-letter codes: docs/PROTOCOL.md `steps`)
        bad = [s for s in c if s not in names and not (where.endswith(").t") and where == "messages(%s).t" % s)
               and s.split("/")[0].strip("_") not in VANILLA_MODS]
        if bad:
            out[where] = bad
    return out


def strings(data):
    """Every string in the file: where (message kind and key path) -> Counter of values."""
    found = collections.defaultdict(collections.Counter)

    def walk(v, where):
        if isinstance(v, str):
            found[where][v] += 1
        elif isinstance(v, list):
            for x in v:
                walk(x, where + "[]")
        elif isinstance(v, dict):
            for k, x in v.items():
                if k not in FIELDS:
                    found[where + "{}"][k] += 1
                walk(x, where + "." + k)

    for k, v in data.items():
        if k != "messages":
            walk(v, k)
    for m in data["messages"]:
        for k, v in m.items():
            walk(v, "messages(%s).%s" % (m.get("t"), k))
    return found


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("snapshot")
    ap.add_argument("--dump", help="a data-raw-dump.json from vanilla Factorio (else it is made)")
    ap.add_argument("--sounds", help="a list menu_backdrop_sounds.vanilla_list() gave, as JSON (else it is asked for)")
    ap.add_argument("--factorio", help="the install (else tools/factorio_install.py finds it)")
    ap.add_argument("--out", default=OUT)
    ap.add_argument("--check", action="store_true", help="write nothing")
    args = ap.parse_args()
    if args.dump:
        with open(args.dump, encoding="utf-8") as f:
            raw = json.load(f)
    else:
        sys.path.insert(0, HERE)
        import icon_index
        raw = icon_index.dump(args.factorio or icon_index.FACTORIO)
    snap = read_snapshot(args.snapshot)
    left_out = {k: snap[k] for k in LEFT_OUT if k in snap}
    data, dropped = clean(snap, raw)
    if not any(m["t"] == "steps" for m in data["messages"]):
        if args.sounds:
            with open(args.sounds, encoding="utf-8") as f:
                listed = json.load(f)
        else:
            sys.path.insert(0, HERE)
            import menu_backdrop_sounds
            listed = menu_backdrop_sounds.vanilla_list(args.factorio)
        with_sounds(data, listed)
    flown = carried_on(data["messages"])
    print("asteroids flying on past the recording's edge:", len(flown))
    print("left out:", json.dumps(left_out))
    print("dropped (not vanilla):", json.dumps(dropped) if dropped else "nothing")
    for where, c in sorted(strings(data).items()):
        print("  %-40s %5d (%d distinct) %s" % (where, sum(c.values()), len(c), ", ".join(list(c)[:4])))
    text = json.dumps(data, separators=(",", ":"))
    print("%d messages, %d bytes, %s" % (len(data["messages"]), len(text), dict(collections.Counter(m["t"] for m in data["messages"]))))
    wrong = differences(snap, data, dropped, flown)
    if dropped:
        print("not compared whole, as something was dropped:", ", ".join(MAY_DROP))
    print("replays as the snapshot does:", "yes" if not wrong else "NO: " + "; ".join(wrong[:20]))
    strange = unknown(data, raw)
    print("names that aren't vanilla:", strange if strange else "none")
    if wrong or strange:
        raise SystemExit("nothing written")
    if not args.check:
        with open(args.out, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
        print("wrote", args.out)


if __name__ == "__main__":
    main()
