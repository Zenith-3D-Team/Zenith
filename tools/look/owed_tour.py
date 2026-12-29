#!/usr/bin/env python3
"""One window tour for every look beside Factorio that the plans still owe, so that the PC is needed only once.

    python tools/look/owed_tour.py --list                 # every scene, its plan rows, the estimate; starts nothing
    python tools/look/owed_tour.py                        # all of them, one planet after the other
    python tools/look/owed_tour.py --short                # about half an hour: 0.3.4's, most likely wrong first
    python tools/look/owed_tour.py --short --continue     # after a stop: only the scenes that have no picture yet
    python tools/look/owed_tour.py --only vulcanus,closer-worms,gleba-farm
    python tools/look/owed_tour.py --page                 # only the page again, from the pictures there are

It draws nothing itself. It starts the looks that exist, one after the other, each with a scratch server and Factorio of its own,
Zenith muted in a 1920x1080 window with the Zenith model pack: closer_looks.py (the "Closer to Factorio" rows) and
planet_{nauvis,vulcanus,gleba,fulgora,aquilo}.py. One start takes all the chosen scenes of a planet (Nauvis two: the land, then
the rest with the windows and cards). A look that draws no new picture and says nothing for --stall-s seconds is ended with
everything it started; its scenes without a picture are tried again without the first of them (the one it was stuck at).

Under --out (art-src/look/owed, never tracked: the pictures show Factorio's graphics): index.html (local only), rows/ (every picture
named by plan, row and scene), one folder per look with what that look writes itself, and <look>.log.
Hands off keyboard and mouse while it runs: several looks end at the first input. Exit code: 0 every scene has a picture, 1 some
are missing, 75 the test lock, the owner is in a game
or back at the PC (nothing more is started)."""
from __future__ import annotations

import argparse
import html
import json
import os
import pathlib
import shutil
import subprocess
import sys
import threading
import time
from dataclasses import dataclass

HERE = pathlib.Path(__file__).resolve().parent
REPO = HERE.parents[1]
sys.path[:0] = [str(HERE), str(HERE.parent), str(HERE.parent / "ui_reference")]

ACC = ("factorio-accuracy-wave1", "factorio-accuracy-later")
PLANS = {"nauvis": "planet-nauvis", "vulcanus": "planet-vulcanus", "gleba": "planet-gleba", "fulgora": "planet-fulgora",
         "aquilo": "planet-aquilo"}
LOOKS = ("closer", "nauvis-land", "nauvis-rest", "vulcanus", "gleba", "fulgora", "aquilo")
START_S = {"closer": 120, "nauvis-land": 150, "nauvis-rest": 150, "vulcanus": 150, "gleba": 150, "fulgora": 300, "aquilo": 300}
FULL_S = {"nauvis-land": 600, "nauvis-rest": 600, "vulcanus": 720, "gleba": 1020, "fulgora": 720, "aquilo": 720}  # a whole run, estimated


def w(*rows):
    return [(ACC[0], r) for r in rows]


def later(*rows):
    return [(ACC[1], r) for r in rows]


# closer_points.py's points by name -> the accuracy rows each one shows.
CLOSER = {
    "paste-drag": w(5), "remote-artillery": later(62, 63, 64), "heat-range": w(54), "alert-grow": w(49, 50),
    "wagon-doors": later(99, 100), "train-lights": later(21), "red-button": w(46, 47), "worms": later(94), "wagon-attach": w(41),
    "concrete-super": later(69), "q-resources": w(25, 27), "q-ground": w(25, 26, 28), "boarding": later(67),
    "wall-light": later(6, 7), "combinator-alt": later(1, 2, 3, 5), "platform-delete": later(75, 76, 77),
    "remote-unexplored": later(62), "e-confirms": later(66, 68), "icon-boxes": later(54, 55), "choosers": later(49, 50, 51, 52),
    "paste": w(2, 3, 4), "stop-lights": later(19, 20), "beacons": later(24), "heat-glow": later(22), "area": w(38, 39, 40),
    "wire-hover": w(43, 44), "wire-ends": w(6, 7, 9, 10), "combinators": later(4), "mines": later(96), "machine-speed": w(12, 13, 16),
    "lamps": w(17, 18), "warnings": later(8, 9, 10, 11), "cold": w(53), "gleba": w(52), "puff": later(118), "rail-shift": later(119),
    "queue": later(46, 47), "win": later(42), "conditions": later(70, 72, 73), "editor": later(102, 103, 104, 105),
    "mod-settings": later(58, 59, 60), "long-text": later(56), "keys": w(30, 32), "tiles-lost": later(79, 80), "flare": later(95),
}

# A planet's own look: (name, its plan's rows). The name is one the look's --only takes (Fulgora: --stations, a name's start).
# A name in WHOLE is no station: it is pictured only by a run without --only.
PLANET = {
    "nauvis-land": [("ground", [27, 36]), ("paving", [5]), ("water", [26]), ("shore", [6]), ("trees", [37]), ("tree-states", [37]),
                    ("ores", [32]), ("oil", [47]), ("cliffs", [35]), ("rocks", [35]), ("meadow", [25]), ("desert", [34]),
                    ("edges", [36])],
    "nauvis-rest": [("flipped", [1]), ("remnants", [7]), ("enemies", [18]), ("vehicles", [20]), ("nuclear", [28, 33]),
                    ("fire", [29]), ("corpses", [30, 31]), ("grenade", [8, 9]), ("machines", [38, 40]), ("steam", [39]),
                    ("lamps", [41]), ("lamps-base", [41]), ("machines-ghost", [42]), ("defence", [43]), ("rail-curves", [44]),
                    ("atomic", [0, 45, 46]), ("machines-hurt", [48]), ("launch", [49]), ("robots", [51]),
                    ("windows", [3, 4, 11, 14, 17, 21, 24, 50, 53])],
    "vulcanus": [("demolisher-small", [0, 10, 16]), ("demolisher-medium", [16]), ("demolisher-big", [9, 16]), ("remains", [1, 26]),
                 ("attack", [2, 28]), ("shore", [3, 34]), ("territory", [4, 30]), ("lava", [6, 7, 13, 14]),
                 ("ground-ash", [11, 29]), ("ground-rock", [12, 24]), ("chimneys", [15, 21]), ("nature", [20, 23]),
                 ("cliffs", [17, 33]), ("decoratives", [18, 19]), ("machines", [8, 22, 31]), ("fluids", [25])],
    "gleba": [("farm", [6, 8, 12, 20]), ("harvest", [20]), ("capture", [4]), ("hunger", [9]), ("goods", [13, 31, 35]),
              ("stompers", [15, 30, 33]), ("stompers-die", [21]), ("strafers-die", [21]), ("jellystem", [17, 18]),
              ("yumako", [18, 19]), ("cliffs", [22]), ("wild-lake", [16, 23]), ("wild-upland", [24, 25]), ("biochambers", [26]),
              ("wetland", [27]), ("lowland", [28]), ("plants-wet", [29]), ("plants-dry", [29]), ("nests", [30]), ("eggs", [34]),
              ("boompuff", [32]), ("windows", [1, 2, 3, 5, 7, 10, 11, 36])],
    "fulgora": [("point-recycler", [1]), ("tiles-oil", [2, 11]), ("rails", [3, 21]), ("hold-rod", [4, 8]), ("hold-collector", [4]),
                ("storm-day", [5]), ("bolt-rod", [6]), ("bolt-collector", [6]), ("point-rod", [7]), ("point-collector", [7]),
                ("point-solar", [9]), ("coast", [10, 13]), ("ruins-small", [12]), ("ruins-vault", [12]), ("ruin-field", [12]),
                ("tiles-land", [14, 19]), ("chain-scrap", [14]), ("bolt-ground", [15]), ("chain-machines", [16]),
                ("tesla", [17]), ("fulgurites", [18]), ("sunk-ruins", [18]), ("vault-place", [18]), ("ruins-rocks", [20]),
                ("plants", [22]), ("storm-night", [23])],
    "aquilo": [("thaw", [0]), ("cold", [3, 5]), ("guns", [4]), ("ocean", [7, 8, 9]), ("island", [10, 13, 14, 17]),
               ("fusion", [11]), ("chain", [12]), ("tiles", [14]), ("fluids", [15]), ("brine", [16]), ("fluorine", [16]),
               ("heat", [18])],
}
WHOLE = {("nauvis-rest", "windows"), ("gleba", "windows")}
WILD = {"cliffs", "shore", "meadow", "desert", "edges"}  # planet_nauvis.py names these places' pictures wild-<name>
# What a look says when the owner is back at the PC: the tour ends there.
OWNER_BACK = ("a person used the PC", "somebody is using", "somebody is at the PC")

# Rows with no scene of their own that a picture of another one answers too.
ALSO = {
    "closer-paste": w(1), "closer-wire-ends": w(8), "closer-machine-speed": w(14, 15), "closer-lamps": w(15),
    "closer-win": later(41), "closer-platform-delete": later(78), "nauvis-ores": later(13, 17), "nauvis-machines": later(13),
    "closer-wagon-doors": [("planet-nauvis", 52), ("nauvis-mechanics", 9)], "nauvis-robots": [("nauvis-mechanics", 7)],
}

# --short, about half an hour: only what is in 0.3.4 (int/034-b; so no Vulcanus, Gleba, Fulgora or Aquilo, whose work is on the
# planets branch), and of that what a constant or a guess hangs on, or what was changed last (the status lamps).
SHORT = (
    "closer-paste-drag", "closer-remote-artillery", "closer-alert-grow", "closer-wagon-doors", "closer-train-lights",
    "closer-red-button", "closer-wagon-attach", "closer-q-ground", "closer-wall-light", "closer-combinator-alt",
    "closer-platform-delete", "closer-e-confirms", "closer-stop-lights", "closer-wire-ends", "closer-lamps", "closer-win",
    "nauvis-ground", "nauvis-water", "nauvis-nuclear", "nauvis-corpses", "nauvis-atomic", "nauvis-machines", "nauvis-defence",
)


@dataclass
class Scene:
    id: str
    look: str
    name: str
    rows: list  # [(plan, row)]
    seconds: float


def scenes() -> list[Scene]:
    import closer_looks
    out = []
    for p in closer_looks.all_points():
        if p.steps and p.id in CLOSER:  # (a point without steps is for a person: nothing to picture)
            out.append(Scene(f"closer-{p.id}", "closer", p.id, CLOSER[p.id], closer_looks.seconds_of(p)))
    for look, listed in PLANET.items():
        plan = PLANS[look.split("-")[0]]
        each = max(15.0, (FULL_S[look] - START_S[look]) / len(listed))
        prefix = "" if look.startswith("nauvis") else f"{look}-"
        out += [Scene(f"{prefix or 'nauvis-'}{name}", look, name, [(plan, r) for r in rows], each) for name, rows in listed]
    for s in out:
        s.rows = s.rows + ALSO.get(s.id, [])
    return out


def estimate(chosen: list[Scene]) -> float:
    looks = {s.look for s in chosen}
    return sum(s.seconds for s in chosen) + sum(START_S[k] for k in looks)


def uncovered(main: pathlib.Path, all_scenes: list[Scene]) -> list[str]:
    """Rows that want a look and have no scene here: accuracy rows marked Running, planet rows not Done."""
    have = {r for s in all_scenes for r in s.rows}
    out = []
    for plan in (*ACC, *PLANS.values(), "nauvis-mechanics"):
        try:
            rows = json.loads((main / "docs" / "tracker" / "plans" / f"{plan}.json").read_text(encoding="utf-8"))["rows"]
        except (OSError, ValueError, KeyError):
            out.append(f"{plan}: plan not read")
            continue
        left = [i for i, r in enumerate(rows) if (r.get("status") == "Running" if plan in ACC else r.get("status") != "Done")
                and (plan, i) not in have]
        if left:
            out.append(f"{plan}: rows {', '.join(map(str, left))}")
    return out


# --- the pictures ------------------------------------------------------------------------------------------------------------

def named(folder: pathlib.Path, name: str, pattern: str, since: float) -> list[pathlib.Path]:
    """The pictures of station `name`: the name itself or the name and an ending that is no other station's."""
    others = {n for listed in PLANET.values() for n, _ in listed if n != name and n.startswith(name + "-")}
    found = []
    for p in folder.glob(pattern.format(name)):
        stem = p.stem.removeprefix("factorio-").removeprefix("zenith-")
        if not any(stem == o or stem.startswith(o + "-") for o in others) and p.stat().st_mtime >= since:
            found.append(p)
    return found


def pictures(scene: Scene, out: pathlib.Path, since: float = 0.0) -> list[tuple]:
    """[(name, Factorio's or None, Zenith's or None, a pair made by the look or None)] of one scene."""
    folder = out / scene.look
    if scene.look == "closer":
        try:
            results = json.loads((folder / "results.json").read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return []
        got = []
        for r in results:
            if r["id"] != scene.name:
                continue
            for stem, side, path in r["pictures"]:
                file = folder / path
                if file.exists() and file.stat().st_mtime >= since:
                    got.append((stem, file if side == "Factorio" else None, file if side not in ("Factorio", "both") else None,
                                file if side == "both" else None))
        return got
    pairs: dict[str, list] = {}
    if scene.look == "fulgora":
        for side, sub, tail in ((0, "factorio", ""), (1, "zenith", "-f6")):
            for p in named(folder / sub, scene.name, "{}*.png", since):
                if side and not p.stem.endswith(tail) and not p.stem.startswith("play-"):
                    continue
                pairs.setdefault(p.stem.removesuffix(tail), [None, None])[side] = p
    elif scene.look in ("vulcanus", "aquilo"):
        where = folder / "window" if scene.look == "aquilo" else folder
        for side, who in enumerate(("factorio", "zenith")):
            for p in named(where, scene.name, who + "-{}*.png", since):
                pairs.setdefault(p.stem.removeprefix(who + "-"), [None, None])[side] = p
    else:
        station = f"wild-{scene.name}" if scene.look == "nauvis-land" and scene.name in WILD else scene.name
        for side, who in enumerate(("factorio", "zenith")):
            for p in named(folder, station, "{}*-" + who + ".png", since):
                pairs.setdefault(p.stem.removesuffix("-" + who), [None, None])[side] = p
        if scene.name == "windows":
            for side, who in enumerate(("factorio", "zenith")):
                for start in ("window", "card", "page", "tech"):
                    for p in folder.glob(f"{start}*-{who}.png"):
                        if p.stat().st_mtime >= since:
                            pairs.setdefault(p.stem.removesuffix("-" + who), [None, None])[side] = p
    return [(n, f, z, None) for n, (f, z) in sorted(pairs.items())]


def done(scene: Scene, out: pathlib.Path, since: float) -> bool:
    if scene.look == "closer":
        since = 0.0  # (it keeps what an earlier run finished and does not take it again)
    return any(z or both or f for _n, f, z, both in pictures(scene, out, since))


def page(all_scenes: list[Scene], out: pathlib.Path, missing_rows: list[str]) -> int:
    rows_dir = out / "rows"
    rows_dir.mkdir(parents=True, exist_ok=True)
    body, lacking = [], []
    for s in all_scenes:
        got = pictures(s, out)
        if not got:
            lacking.append(s.id)
            continue
        label = ", ".join(f"{p} {r}" for p, r in s.rows)
        body.append(f"<h2 id='{s.id}'>{html.escape(s.id)}</h2><p>{html.escape(label)}</p>")
        for name, theirs, ours, both in got:
            cells = []
            for side, file in (("factorio", theirs), ("zenith", ours), ("pair", both)):
                if file is None:
                    continue
                shown = None
                for plan, row in s.rows:
                    to = rows_dir / f"{plan}-{row:03d}-{s.id}-{name}-{side}{file.suffix}"
                    shutil.copyfile(file, to)
                    shown = shown or to
                cells.append(f"<figure><img loading=lazy src='rows/{shown.name}'><figcaption>{side}</figcaption></figure>")
            if theirs is None and both is None:
                cells.insert(0, "<figure><figcaption>Factorio: the player's own game takes no picture here</figcaption></figure>")
            body.append(f"<h3>{html.escape(name)}</h3><div class=p>{''.join(cells)}</div>")
    head = ("<!doctype html><meta charset=utf-8><title>Owed looks</title><style>body{background:#222;color:#ddd;font:14px sans-serif}"
            ".p{display:flex;gap:8px;align-items:flex-start}figure{flex:1;margin:0}img{width:100%}</style><h1>Owed looks</h1>"
            "<p>Local only: these pictures show Factorio's graphics.</p>")
    notes = "<h2>No picture yet</h2><p>" + html.escape(", ".join(lacking) or "none") + "</p><h2>Rows this tour has no scene for</h2><ul>"
    notes += "".join(f"<li>{html.escape(m)}</li>" for m in missing_rows) + "</ul>"
    (out / "index.html").write_text(head + notes + "".join(body), encoding="utf-8")
    return len(lacking)


# --- running the looks -------------------------------------------------------------------------------------------------------

def commands(look: str, chosen: list[Scene], every: bool, out: pathlib.Path, godot: str) -> list[list[str]]:
    """What to run for one look: a base first where the look needs one and there is none."""
    folder = out / look
    names = [s.name for s in chosen]
    engine = ["--godot", godot] if godot else []
    whole = every or any((look, n) in WHOLE for n in names)
    listed = ",".join(names)
    script = lambda name: [sys.executable, str(HERE / name)]  # noqa: E731
    if look == "closer":
        return [[*script("closer_looks.py"), "--out", str(folder), "--only", listed, "--profile", "bare", *engine]]
    if look == "nauvis-land":
        stations = names if not every else ["ground", "paving", "water", "trees", "tree-states", "rocks", "ores", "oil", "wild"]
        return [[*script("planet_nauvis.py"), "--out", str(folder), "--only", ",".join(stations), "--profile", "bare", *engine]]
    if look == "nauvis-rest":
        return [[*script("planet_nauvis.py"), "--out", str(folder), *(["--part", "2"] if whole else ["--only", listed]),
                 "--profile", "bare", *engine]]
    if look == "gleba":
        return [[*script("planet_gleba.py"), "--out", str(folder), *([] if whole else ["--only", listed]), "--minutes", "25",
                 "--profile", "bare", *engine]]
    if look == "vulcanus":
        return [[*script("planet_vulcanus.py"), "--out", str(folder), *([] if whole else ["--only", listed]), *engine]]
    if look == "aquilo":
        base = [] if (folder / "aquilo-base.zip").exists() else [[*script("planet_aquilo.py"), "base", "--out", str(folder), *engine]]
        return [*base, [*script("planet_aquilo.py"), "pictures", "--out", str(folder), *([] if whole else ["--only", listed]), *engine]]
    base = [] if (folder / "fulgora-base.zip").exists() else [[*script("planet_fulgora.py"), "base", "--out", str(folder)]]
    return [*base, [*script("planet_fulgora.py"), "pictures", "--out", str(folder), *([] if whole else ["--stations", listed])]]


def run(cmd: list[str], folder: pathlib.Path, log: pathlib.Path, stall_s: float, limit_s: float, env: dict) -> int:
    """One look, ended with all it started when it goes quiet or takes too long. Quiet: no line of output and no new file."""
    import owner_game
    folder.mkdir(parents=True, exist_ok=True)
    print("  " + " ".join(cmd[1:]), flush=True)
    proc = subprocess.Popen(cmd, cwd=REPO, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8",
                            errors="replace", creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    heard, back = [time.time()], [False]

    def listen() -> None:
        with log.open("a", encoding="utf-8") as f:
            for line in proc.stdout:
                heard[0] = time.time()
                back[0] = back[0] or any(said in line for said in OWNER_BACK)
                f.write(line)
                f.flush()
                print("    " + line.rstrip(), flush=True)

    reader = threading.Thread(target=listen, daemon=True)
    reader.start()
    began = time.time()
    try:
        while proc.poll() is None:
            time.sleep(5.0)
            newest = heard[0]
            for p in folder.rglob("*"):
                if p.suffix in (".png", ".jpg", ".json", ".log"):
                    try:
                        newest = max(newest, p.stat().st_mtime)
                    except OSError:
                        pass  # (gone again)
            # (a look that waits longer than --stall-s for the window lock is ended too: nothing else should run beside the tour)
            if time.time() - newest > stall_s or time.time() - began > limit_s:
                print(f"  ended: {'quiet for too long' if time.time() - newest > stall_s else 'over its time'}", flush=True)
                owner_game.end_tree(proc.pid)
                proc.wait(30)
                return -1
    finally:
        if proc.poll() is None:
            owner_game.end_tree(proc.pid)
    reader.join(10)
    if back[0]:
        import test_telemetry
        return test_telemetry.EXIT_LOCKED
    return proc.returncode


def tour(chosen: list[Scene], all_scenes: list[Scene], out: pathlib.Path, a, missing_rows: list[str]) -> int:
    import test_telemetry
    env = {**os.environ, "PYTHONUNBUFFERED": "1", "PYTHONIOENCODING": "utf-8"}
    began = time.time()
    for look in LOOKS:
        mine = [s for s in chosen if s.look == look]
        every = len(mine) == len([s for s in all_scenes if s.look == look])
        stuck = 0
        while mine and stuck < 4:
            since = time.time()
            print(f"{time.strftime('%H:%M:%S')} {look}: {len(mine)} scenes, about {estimate(mine) / 60:.0f} minutes", flush=True)
            code = 0
            for cmd in commands(look, mine, every, out, a.godot):
                code = run(cmd, out / look, out / f"{look}.log", a.stall_s, estimate(mine) * 2 + 600, env)
                if code:
                    break
            if look == "closer" and code:  # (an ended run has not written its results)
                run([sys.executable, str(HERE / "closer_looks.py"), "--page", "--out", str(out / look)], out / look,
                    out / f"{look}.log", a.stall_s, 600.0, env)
            page(all_scenes, out, missing_rows)
            if code == test_telemetry.EXIT_LOCKED:
                print("STOPPED: the test lock, the owner's game or somebody at the PC; nothing more is started", flush=True)
                return code
            if code == 0:
                break  # (what has no picture now would have none a second time either)
            left = [s for s in mine if not done(s, out, since)]
            mine, every, stuck = left[1:], False, stuck + 1
            if left:
                print(f"  given up: {left[0].id}; {len(mine)} scenes go on", flush=True)
    lacking = page(all_scenes, out, missing_rows)
    have = [s for s in chosen if not done(s, out, began)]
    print(f"{(time.time() - began) / 60:.0f} minutes; without a picture: {', '.join(s.id for s in have) or 'none'}; "
          f"the page ({lacking} scenes of all have none): {out / 'index.html'}", flush=True)
    return 1 if have else 0


def main() -> int:
    import test_profile
    import test_telemetry
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--list", action="store_true", help="every scene, its rows and the estimate; starts nothing")
    ap.add_argument("--only", default="", help="scene ids or looks (" + ",".join(LOOKS) + "), comma-separated")
    ap.add_argument("--short", action="store_true", help="about half an hour: what is in 0.3.4 and most likely wrong")
    ap.add_argument("--continue", dest="resume", action="store_true", help="skip the scenes that already have a picture under --out")
    ap.add_argument("--page", action="store_true", help="only write the page again")
    ap.add_argument("--stall-s", type=float, default=420.0, help="a look this long without a line or a new file is stuck")
    ap.add_argument("--out", type=pathlib.Path, default=None, help="default: art-src/look/owed of the main checkout")
    ap.add_argument("--godot", default="", help="handed to every look that takes it (else each look's own default)")
    a = ap.parse_args()
    main_checkout = test_profile.main_checkout(REPO)
    out = (a.out or main_checkout / "art-src" / "look" / "owed").resolve()
    for tree in (REPO.resolve(), main_checkout.resolve()):
        if out.is_relative_to(tree) and not out.is_relative_to(tree / "art-src"):
            ap.error("--out inside a checkout must be under art-src/: the pictures never go into the repo")
    all_scenes = scenes()
    only = {s.strip() for s in a.only.split(",") if s.strip()}
    if unknown := only - {s.id for s in all_scenes} - set(LOOKS):
        ap.error(f"no such scene: {', '.join(sorted(unknown))} (see --list)")
    chosen = [s for s in all_scenes if not only or s.id in only or s.look in only]
    if a.short:
        chosen = [s for s in chosen if s.id in SHORT]
    if a.resume:
        chosen = [s for s in chosen if not done(s, out, 0.0)]
    missing_rows = uncovered(main_checkout, all_scenes)
    print(f"{len(chosen)} scenes, about {estimate(chosen) / 60:.0f} minutes (an estimate, not measured)", flush=True)
    if a.list:
        for s in chosen:
            print(f"{s.id:28s} {s.seconds:5.0f} s  " + ", ".join(f"{p} {r}" for p, r in s.rows))
        print("no scene for:\n  " + "\n  ".join(missing_rows or ["nothing"]))
        return 0
    out.mkdir(parents=True, exist_ok=True)
    if a.page:
        page(all_scenes, out, missing_rows)
        print(out / "index.html")
        return 0
    if os.name != "nt":
        raise SystemExit("Windows only")
    test_telemetry.refuse_if_locked()
    print("hands off keyboard and mouse: several looks end at the first input", flush=True)
    return tour(chosen, all_scenes, out, a, missing_rows)


if __name__ == "__main__":
    sys.exit(main())
