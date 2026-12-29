#!/usr/bin/env python3
"""All the looks "Closer to Factorio" still owes, by itself: real Factorio and Zenith show the same scenes and get the same mouse
steps, and one page puts them side by side, with what could be measured. For a PC nobody sits at.

    python tools/look/closer_looks.py --list               # every point, its expected seconds and how far it is
    python tools/look/closer_looks.py --headless           # no window: every scene builds, every place is there in both games
    python tools/look/closer_looks.py                      # all that is left, those that decide the most first
    python tools/look/closer_looks.py --only red-button,wagon-doors
    python tools/look/closer_looks.py --page               # only the page again, from what is there

The points are data (tools/look/closer_points.py: the scene, the steps, what must match, the question and what hangs on it), and what
docs/FACTORIO-CHECKS.md wants seen beyond them comes last. First real Factorio alone, in runs of at most two minutes
(tools/ui_reference/look_run.py; longer only by what the game itself takes to start), then Zenith on a server with the same scripts
(zenith_side.py), at most two minutes a step. Only one of the two is open at a time. Both are muted; the windows are off the screen
but for the mouse steps, which need a screen of at least 1920x1080 at 100 % scaling that is not locked. A step that fails is tried again
later; a crash, a stop (Ctrl+C) or a restart loses only the step it was at: start the command again.

The first key or mouse input of a person ends it at once, in both games' parts: nothing more is pressed, the windows close, and it does not
start again by itself. What is finished stays; start the command again to go on. It waits ten seconds before it begins, for the hand that
started it. --stop-if-used: it starts only after two minutes without keyboard and mouse. If this program is killed, the games and the
server it started end with it.

Under --out (git-ignored: Factorio's graphics): index.html, results.json (question, answer, file and constant to change), pairs/ (left Factorio,
right Zenith), factorio/, zenith/, state.json. Factorio writes the player's name, the owner's Steam name, on its minimap and map: both
places are painted over in every picture before anything else uses it, and the names are off on the map.
Exit code: 0 all done, 1 something is left or failed, 75 the owner's test lock or the owner is in a game."""
from __future__ import annotations

import argparse
import collections
import ctypes
import datetime
import html
import json
import os
import pathlib
import re
import subprocess
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
REPO = HERE.parents[1]
sys.path[:0] = [str(HERE), str(HERE.parent), str(HERE.parent / "ui_reference")]
import closer_points  # noqa: E402
import look_run  # noqa: E402
from closer_points import FACTORIO_ONLY, POINTS, Point  # noqa: E402

CHECKS = REPO / "docs" / "FACTORIO-CHECKS.md"
LOOK_RUN = HERE.parent / "ui_reference" / "look_run.py"
TRIES = 2          # of a step in Zenith (look_run.py has its own for Factorio's)
ZENITH_START_S = 75.0
SHOWN = 8          # pictures of one series on the page
NARROW = 1427      # 1920 pixels of Zenith's Factorio view at Factorio's scale (planet_nauvis.py ZENITH_X)


def say(text: str) -> None:
    print(f"{datetime.datetime.now():%H:%M:%S} {text}", flush=True)


# --- the points --------------------------------------------------------------------------------------------------------------

KIND = {step.removeprefix("acc_"): kind for kind, step in look_run.CHECK_OF}
FULL = {step.removeprefix("acc_"): step for _kind, step in look_run.CHECK_OF}


def titles() -> dict:
    """N9-1 -> the check's own title."""
    out, section = {}, ""
    for line in CHECKS.read_text(encoding="utf-8").splitlines():
        if m := re.match(r"## ([A-Z]\d+) ", line):
            section = m.group(1)
        elif (m := re.match(r"### (\d+)\. (.+)", line)) and section:
            out[f"{section}-{m.group(1)}"] = m.group(2)
    return out


def all_points() -> list[Point]:
    """The owed points, then one for each check whose steps none of them has."""
    listed = {s for p in POINTS for s in p.steps}
    rest: dict[str, list] = collections.OrderedDict()
    for (_kind, step), check in look_run.CHECK_OF.items():
        short = step.removeprefix("acc_")
        if short not in listed:
            rest.setdefault(check, []).append(short)
    named = titles()
    return [*POINTS, *(Point(c.lower(), f"checks {c}", named.get(c, c), "The scene of that check in docs/FACTORIO-CHECKS.md.", "the two pictures", tuple(steps))
                       for c, steps in rest.items())]


def zenith_jobs(points: list[Point]) -> dict:
    """(client arguments) -> [(label, step)]: what Zenith shows, the plain client first."""
    jobs: dict[tuple, list] = {(): []}
    for p in points:
        jobs[()] += [("", s) for s in p.steps if s not in FACTORIO_ONLY and ("", s) not in jobs[()]]
        for label, (args, steps) in p.variants.items():
            jobs.setdefault(tuple(args), []).extend((label, s) for s in steps)
    return {k: v for k, v in jobs.items() if v}


# --- what is done ----------------------------------------------------------------------------------------------------------------

class Done:
    """state.json: Zenith's steps, "label/step" -> what came of it. Factorio's are look_run.py's own state."""

    def __init__(self, out: pathlib.Path, name: str = "state.json") -> None:
        self.path = out / name
        self.zenith: dict = look_run.load(self.path, {})

    def ok(self, label: str, step: str) -> bool:
        return bool(self.zenith.get(f"{label}/{step}", {}).get("ok"))

    def left(self, label: str, step: str) -> bool:
        d = self.zenith.get(f"{label}/{step}", {})
        return not d.get("ok") and d.get("tries", 0) < TRIES

    def note(self, label: str, step: str, ok: bool, more: dict) -> None:
        key = f"{label}/{step}"
        self.zenith[key] = {"ok": ok, "tries": self.zenith.get(key, {}).get("tries", 0) + (not ok), **more}
        tmp = self.path.with_suffix(".tmp")
        self.path.parent.mkdir(parents=True, exist_ok=True)
        tmp.write_text(json.dumps(self.zenith, indent=1, ensure_ascii=False), encoding="utf-8")
        os.replace(tmp, self.path)

    def forget(self, steps: set) -> None:
        self.zenith = {k: v for k, v in self.zenith.items() if k.split("/", 1)[1] not in steps}


def seconds_of(p: Point) -> float:
    known = look_run.load(look_run.SECONDS, {})
    total = 0.0
    for s in p.steps:
        own = known.get(FULL.get(s, s), 5.0)
        total += own + (0 if s in FACTORIO_ONLY else 12 + own * (1 if KIND.get(s) == "mouse" else 2))
    return total + sum(12 + 2 * known.get(FULL.get(s, s), 5.0) for _args, steps in p.variants.values() for s in steps)


def show(points: list[Point], out: pathlib.Path) -> None:
    fact, done, total = look_run.State(out / "factorio"), Done(out), 0.0
    for p in points:
        secs = seconds_of(p)
        total += secs
        mine = [s for s in p.steps if s not in FACTORIO_ONLY]
        have, ours = sum(FULL.get(s, s) in fact.done for s in p.steps), sum(done.ok("", s) for s in mine)
        state = "for a person" if not p.steps else "done" if have == len(p.steps) and ours == len(mine) else f"Factorio {have}/{len(p.steps)}, Zenith {ours}/{len(mine)}"
        print(f"{p.id:16s} {secs:4.0f} s  {state:28s} {p.question}")
    runs = runs_for(points, fact)
    start = sum(fact.start_s(r["mods"]) for r in runs)
    sessions = len(zenith_jobs(points)) + 1
    print(f"{len(points)} points, {sum(bool(p.steps) for p in points)} by itself, {sum(bool(p.person) for p in points)} with steps for a person")
    print(f"from nothing about {(total + start + sessions * ZENITH_START_S) / 60:.0f} minutes; {len(runs)} runs of Factorio are left")


# --- real Factorio ------------------------------------------------------------------------------------------------------------------

def runs_for(points: list[Point], state: look_run.State) -> list[dict]:
    """look_run.py's runs for these points: their groups in the points' order, pictures first (they don't need the screen)."""
    rank = {FULL.get(s, s): i for i, p in reversed(list(enumerate(points))) for s in p.steps}
    look_run.MOST_S = 120.0 + max(0.0, max([*state.start.values(), 0.0]) - 45.0)
    secs, out = look_run.load(look_run.SECONDS, {}), []
    for kind, plan, alone in (("pictures", look_run.PICTURES, False), ("mouse", look_run.MOUSE, False), ("mouse", look_run.LAST, True)):
        rows = [(min(rank[s] for s in g if s in rank), check, mods, [g]) for check, mods, groups in plan for g in groups if any(s in rank for s in g)]
        out += look_run.runs_of([r[1:] for r in sorted(rows, key=lambda r: r[0])], kind, state, secs, alone=alone)
    return out


def child(cmd: list, stop: pathlib.Path) -> int:
    """look_run.py, its lines passed on. On Ctrl+C it is asked to end by its own way, so that no key stays down and no game open."""
    import owner_game
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace",
                            env=dict(os.environ, PYTHONIOENCODING="utf-8"), creationflags=look_run.HIDDEN | getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0))
    try:
        for line in proc.stdout:
            print("  " + line.rstrip(), flush=True)
        return proc.wait()
    except BaseException:
        stop.parent.mkdir(parents=True, exist_ok=True)
        stop.write_text("", encoding="ascii")
        try:
            proc.communicate(timeout=20)
        except subprocess.TimeoutExpired:
            owner_game.end_tree(proc.pid)
        raise


class Person:
    """Between the parts, which watch for themselves: whether an input came that none of them made."""

    def __init__(self) -> None:
        self.seen = look_run.input_tick()

    def ours(self, note: pathlib.Path | None = None) -> None:
        """A part has ended without a person: what it pressed last is the last input known (in `note`, from look_run.py)."""
        try:
            self.seen = int(note.read_text(encoding="ascii")) if note else look_run.input_tick()
        except (OSError, ValueError):
            self.seen = look_run.input_tick()

    def after_others(self) -> None:
        """Another test had the window and may have used the mouse: not a person's. Goes on once the PC was left alone for ten seconds."""
        while look_run.unused_for() < 10:
            time.sleep(1)
        self.seen = look_run.input_tick()

    def here(self) -> bool:
        return look_run.input_tick() != self.seen


HERE_SAID = "a person used the PC; start the command again to go on"


def factorio(points: list[Point], a, ends: float, person: Person) -> str:
    """Runs until nothing is left of these points. Returns why it stopped, "" when it did not."""
    out, waits = a.out / "factorio", 0
    out.mkdir(parents=True, exist_ok=True)
    (out / "STOP").unlink(missing_ok=True)
    skipped, nothing = False, 0
    while True:
        state = look_run.State(out)
        runs = runs_for(points, state)
        if look_run.screen_locked() and any(r["kind"] == "mouse" for r in runs):
            if not skipped:
                say("the screen is locked: the mouse steps wait until it isn't (unlock it and start the command again)")
            skipped, runs = True, [r for r in runs if r["kind"] != "mouse"]
        if not runs:
            return ""
        if time.time() > ends:
            return "the time is up"
        if person.here():
            return HERE_SAID
        (out / look_run.LAST_INPUT).unlink(missing_ok=True)
        code = child([sys.executable, "-u", str(LOOK_RUN), "--one", "--out", str(out), "--run", json.dumps(runs[0]), "--most", str(look_run.MOST_S),
                      "--unattended", "--since", str(person.seen)], out / "STOP")
        if code == look_run.PERSON:
            return HERE_SAID
        if code in (look_run.BUSY, look_run.LOCKED):
            waits += 1
            if waits > 60:
                return "the PC or the window lock was not free for ten minutes"
            if code == look_run.LOCKED:
                time.sleep(10)
                person.after_others()
                continue
            for _ in range(20):
                time.sleep(0.5)
                if person.here():
                    return HERE_SAID
            continue
        person.ours(out / look_run.LAST_INPUT)
        if code == look_run.test_telemetry.EXIT_LOCKED:
            return "locked"
        waits, after = 0, look_run.State(out)
        nothing = nothing + 1 if code and (after.done, after.tries) == (state.done, state.tries) else 0
        if nothing == 3:
            return "look_run.py failed three times without a step (see above)"


# --- Zenith ----------------------------------------------------------------------------------------------------------------------------

def the_map(a) -> pathlib.Path:
    """A Space Age map with the bridge, made once; every server gets a copy."""
    from scratch_server import ScratchServer
    save = a.out / "map-space-age.zip"
    if not save.is_file():
        say("making the map (once)")
        maker = ScratchServer(udp_port=a.port, game_port=a.port + 1, rcon_port=a.port + 2, save_path=save, seed=123456)
        try:
            maker.prepare()
        finally:
            maker.cleanup()
    return save


def take(lock, person: Person) -> bool:
    """The window lock, waited for in short steps for up to an hour."""
    for n in range(360):
        try:
            lock.acquire()
        except SystemExit:
            time.sleep(10)
            continue
        if n:
            person.after_others()
        return True
    return False


def zenith(jobs: dict, a, done: Done, ends: float, person: Person | None = None) -> str:
    import frame_cap
    import planet_nauvis
    from belt_truth_run import WindowLock
    from zenith_side import Side, Used, screen_big_enough
    for args, wanted in jobs.items():
        starts = 0
        while any(done.left(*w) for w in wanted):
            if time.time() > ends:
                return "the time is up"
            if starts == 4:
                say(f"Zenith {' '.join(args)}: started four times, the rest is left")
                break
            starts += 1
            lock = None if a.headless else WindowLock(look_run.RUNS / "window.lock", owner="closer-looks", wait=0.0)
            if lock and not take(lock, person):
                return "another test had the window lock for an hour"
            side = None
            try:
                planet_nauvis.wait_for_memory()
                save = the_map(a)
                if person is not None and person.here():
                    return HERE_SAID
                say(f"Zenith starts{' with ' + ' '.join(args) if args else ''}: {sum(done.left(*w) for w in wanted)} steps")
                side = Side(a, a.out / ("headless" if a.headless else "zenith") / label_of(args), args, save,
                            frame_cap.choose("look", a.fps_cap), 0 if person is None else person.seen)
                for label, step in wanted:
                    if not done.left(label, step):
                        continue
                    if time.time() > ends:
                        return "the time is up"
                    if not a.headless and KIND.get(step) == "mouse" and (look_run.screen_locked() or not screen_big_enough()):
                        continue
                    began = time.time()
                    try:
                        got = side.step(FULL.get(step, step))
                        bad = bool(got.get("not_in_zenith")) if a.headless else not all((side.out / f"{pathlib.Path(p).stem}.jpg").exists() for p in got["pictures"])
                        done.note(label, step, not bad, {**got, "seconds": round(time.time() - began, 1), "folder": side.out.name})
                        say(f"  {label or 'Zenith'} {step}: {'ok' if not bad else 'missing: ' + json.dumps(got.get('not_in_zenith') or 'pictures')}")
                    except (Used, KeyboardInterrupt):
                        raise
                    except Exception as err:  # noqa: BLE001 (one step never ends the others)
                        done.note(label, step, False, {"error": str(err).splitlines()[0][:300] if str(err) else repr(err)})
                        say(f"  {label or 'Zenith'} {step}: FAILED: {done.zenith[f'{label}/{step}']['error']}")
                        if not side.alive():
                            break
                else:
                    if not a.headless and any(KIND.get(s) == "mouse" and done.left(x, s) for x, s in wanted) \
                            and (look_run.screen_locked() or not screen_big_enough()):
                        say("mouse steps are left: the screen is locked or smaller than 1920x1080")
                        break
            except Used:
                return HERE_SAID
            except (RuntimeError, OSError, TimeoutError, subprocess.SubprocessError) as err:
                say(f"Zenith or its server did not start: {str(err).splitlines()[0][:300]}")
            finally:
                if side is not None:
                    side.close()
                    if person is not None and not side.hands.stopped.is_set():
                        person.ours()
                if lock:
                    lock.release()
    return ""


def label_of(args: tuple) -> str:
    return re.sub(r"[^a-z0-9]+", "-", " ".join(args).lower()).strip("-") or "plain"


# --- the page ----------------------------------------------------------------------------------------------------------------------------

def pair(theirs: pathlib.Path, ours: pathlib.Path, to: pathlib.Path, gui: bool) -> None:
    """Left Factorio, right Zenith, the same tiles at the same scale; whole windows with their interface."""
    from PIL import Image
    a, b = Image.open(theirs).convert("RGB"), Image.open(ours).convert("RGB")
    if gui:
        b = b.resize((round(b.width * a.height / b.height), a.height), Image.LANCZOS)
    else:
        b = b.resize((NARROW, 1080), Image.LANCZOS)
        w, h = min(a.width, b.width), min(a.height, b.height)
        a, b = (im.crop(((im.width - w) // 2, (im.height - h) // 2, (im.width - w) // 2 + w, (im.height - h) // 2 + h)) for im in (a, b))
    both = Image.new("RGB", (a.width + b.width + 8, a.height), (255, 0, 255))
    both.paste(a, (0, 0))
    both.paste(b, (a.width + 8, 0))
    to.parent.mkdir(parents=True, exist_ok=True)
    both.save(to, quality=88)


def some(names: list[str]) -> list[str]:
    if len(names) <= SHOWN:
        return names
    return [names[round(i * (len(names) - 1) / (SHOWN - 1))] for i in range(SHOWN)]


def read_steps(out: pathlib.Path) -> list[dict]:
    try:
        text = (out / "factorio" / "steps.jsonl").read_text(encoding="utf-8")
    except OSError:
        return []
    return [json.loads(line) for line in text.splitlines() if line.strip()]


def results(points: list[Point], out: pathlib.Path) -> list[dict]:
    """Every point with its pictures (made into pairs here) and what was measured."""
    import look_measures
    done, steps = Done(out), look_measures.Steps(out / "factorio", read_steps(out))
    found = []
    for p in points:
        row = {"id": p.id, "card": p.card, "question": p.question, "build": p.build, "match": p.match, "decides": p.decides, "answer": "", "numbers": {}, "pictures": [],
               "missing": [], "person": list(p.person)}
        for s in p.steps:
            line, ours = steps.line.get(s), done.zenith.get(f"/{s}", {})
            theirs = [str(n) for n in (line or {}).get("pictures") or []]
            folder = out / "zenith" / str(ours.get("folder", "plain"))
            if line is None:
                row["missing"].append(f"Factorio: {s}")
            if s not in FACTORIO_ONLY and not ours.get("ok"):
                row["missing"].append(f"Zenith: {s}" + (f" ({ours['error']})" if ours.get("error") else ""))
            for n in some(theirs or [str(x) for x in ours.get("pictures", [])]):
                stem = pathlib.Path(n).stem
                left, right = (out / "factorio" / str(line["check"]) / n) if line else None, folder / f"{stem}.jpg"
                if left and left.exists() and right.exists():
                    to = out / "pairs" / f"{stem}.jpg"
                    pair(left, right, to, KIND.get(s) == "mouse" or bool(line.get("gui", True)))
                    row["pictures"].append([stem.removeprefix("acc_"), "both", f"pairs/{to.name}"])
                elif left and left.exists():
                    row["pictures"].append([stem.removeprefix("acc_"), "Factorio", left.relative_to(out).as_posix()])
                elif right.exists():
                    row["pictures"].append([stem.removeprefix("acc_"), "Zenith", right.relative_to(out).as_posix()])
        for label, (_args, names) in p.variants.items():
            for s in names:
                d = done.zenith.get(f"{label}/{s}", {})
                if not d.get("ok"):
                    row["missing"].append(f"Zenith, {label}: {s}")
                for n in some([str(x) for x in d.get("pictures", [])] if d.get("ok") else []):
                    at = out / "zenith" / str(d["folder"]) / (pathlib.Path(n).stem + ".jpg")
                    if at.exists():
                        row["pictures"].append([f"{pathlib.Path(n).stem.removeprefix('acc_')}, {label}", "Zenith", at.relative_to(out).as_posix()])
        if p.measure:
            steps.wanted = p.steps
            steps.ours = {s: done.zenith.get(f"/{s}", {}) for s in p.steps}
            try:
                row["answer"], row["numbers"] = getattr(look_measures, p.measure)(steps)
            except Exception as err:  # noqa: BLE001 (a picture unlike what the measure expects)
                row["answer"] = f"not clear: could not be measured ({type(err).__name__}: {err})"
        found.append(row)
    return found


def page(points: list[Point], out: pathlib.Path) -> list[dict]:
    rows, esc = results(points, out), html.escape
    (out / "results.json").write_text(json.dumps(rows, indent=1, ensure_ascii=False, default=str), encoding="utf-8")
    body = []
    decided = [r for r in rows if r["decides"]]
    body.append("<h2>What hangs on an answer</h2><table><tr><th>Question<th>Measured<th>File and constant</tr>" + "".join(
        f"<tr><td><a href='#{r['id']}'>{esc(r['question'])}</a><td>{esc(r['answer'] or 'look at the pictures')}<td>{esc(r['decides'])}</tr>" for r in decided) + "</table>")
    for r in rows:
        if not r["pictures"] and not r["missing"]:
            continue
        body.append(f"<h2 id='{r['id']}'>{esc(r['question'])}</h2><p class=c>{esc(r['card'])}</p><p>{esc(r['build'])} <b>Must match:</b> {esc(r['match'])}.</p>")
        if r["answer"]:
            body.append(f"<p class=a>Measured: {esc(r['answer'])}</p>")
        if r["decides"]:
            body.append(f"<p>Would change: <code>{esc(r['decides'])}</code></p>")
        if r["numbers"]:
            body.append(f"<details><summary>Numbers</summary><pre>{esc(json.dumps(r['numbers'], indent=1, ensure_ascii=False, default=str))}</pre></details>")
        if r["missing"]:
            body.append("<p class=m>Not there yet: " + esc("; ".join(r["missing"])) + "</p>")
        for name, whose, src in r["pictures"]:
            body.append(f"<figure><a href='{esc(src)}'><img loading=lazy src='{esc(src)}'></a><figcaption>{esc(name)} ({'left Factorio, right Zenith' if whose == 'both' else 'only ' + whose})</figcaption></figure>")
    body.append("<h2>For a person</h2>")
    for r in rows:
        if r["person"]:
            body.append(f"<h3>{esc(r['question'])}</h3><p class=c>{esc(r['card'])}</p><ol>" + "".join(f"<li>{esc(x)}</li>" for x in r["person"]) + "</ol>")
    (out / "index.html").write_text(
        "<!DOCTYPE html><html lang=en><meta charset=utf-8><title>Closer to Factorio: looks</title><style>body{background:#1c1c1c;color:#e4e4e4;font:16px/1.5 sans-serif;"
        "margin:2em auto;max-width:1500px;padding:0 1em}img{max-width:100%}a{color:#ffb74a}h2{margin-top:2.5em;border-top:1px solid #555;padding-top:1em}"
        ".c{color:#999}.a{background:#2d3b2d;padding:.6em}.m{color:#ff9a8a}table{border-collapse:collapse}td,th{border:1px solid #555;padding:.4em;text-align:left;vertical-align:top}"
        "figure{margin:1em 0}figcaption{color:#999}</style><h1>Closer to Factorio: the looks</h1>" + "\n".join(body), encoding="utf-8")
    return rows


# --- the command -----------------------------------------------------------------------------------------------------------------------------

def headless(points: list[Point], a, ends: float) -> int:
    """Factorio's own scripts on a server (look_run.py --dry), then every scene and place in Zenith without a window."""
    steps = [FULL.get(s, s) for p in points for s in p.steps]
    dry = child([sys.executable, "-u", str(LOOK_RUN), "--dry", "--keep-seconds", "--only", ",".join(steps)], a.out / "factorio" / "STOP")
    if dry == look_run.test_telemetry.EXIT_LOCKED:
        return dry
    done = Done(a.out, "headless.json")
    done.forget({s for p in points for s in p.steps})  # a proof is of now
    jobs = {k: v for k, v in zenith_jobs(points).items() if not k}
    why = zenith(jobs, a, done, ends)
    wrong = [f"{s}: {done.zenith.get('/' + s, {}).get('error') or json.dumps(done.zenith.get('/' + s, {}).get('not_in_zenith'))}" for v in jobs.values() for _x, s in v if not done.ok("", s)]
    print("\n".join(["", *wrong]))
    say(f"Factorio's scripts: {'all ran' if dry == 0 else 'SOME FAILED (BAD above)'}; in Zenith {sum(len(v) for v in jobs.values()) - len(wrong)} steps there, {len(wrong)} not"
        + (f"; stopped: {why}" if why else ""))
    return 1 if dry or wrong or why else 0


def with_me() -> None:
    import child_job
    if not child_job.end_children_with_me():
        say("Windows gave no job object: if this program is killed, end the games and the server by hand")


def main() -> int:
    import check
    import frame_cap
    import owner_game
    import test_profile
    import test_telemetry
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--list", action="store_true", help="every point with its expected seconds and state")
    ap.add_argument("--only", default="", help="these points, by id, comma-separated")
    ap.add_argument("--headless", action="store_true", help="no windows: every scene builds and is there in both games")
    ap.add_argument("--page", action="store_true", help="only write the page again")
    ap.add_argument("--again", action="store_true", help="also the steps that are done or were given up")
    ap.add_argument("--stop-if-used", action="store_true", help="start only after two minutes without keyboard and mouse")
    ap.add_argument("--minutes", type=float, default=0, help="start nothing new after so long (default: no end)")
    ap.add_argument("--out", type=pathlib.Path, default=test_profile.main_checkout(REPO) / "art-src" / "closer" / "looks-page")
    ap.add_argument("--port", type=int, default=36130, help="the first of four")
    ap.add_argument("--profile", choices=test_profile.PROFILES, default="bare", help="bare (the default): the Zenith model pack, no add-ons")
    ap.add_argument("--godot", default="", help="Godot 4.8 (default: $GODOT, our own build, or one found)")
    frame_cap.add_argument(ap, "look")
    a = ap.parse_args()
    a.out = a.out.resolve()
    points = all_points()
    only = {s.strip() for s in a.only.split(",") if s.strip()}
    if unknown := only - {p.id for p in points}:
        ap.error(f"no such point: {', '.join(sorted(unknown))} (see --list)")
    chosen = [p for p in points if not only or p.id in only]
    if a.list:
        show(chosen, a.out)
        return 0
    if a.page:
        page(points, a.out)
        print(a.out / "index.html")
        return 0
    if os.name != "nt":
        raise SystemExit("Windows only")
    test_telemetry.refuse_if_locked()
    a.godot = a.godot or check.godot_path()
    if not a.godot:
        raise SystemExit("Godot 4.8 was not found: give --godot or set GODOT")
    a.out.mkdir(parents=True, exist_ok=True)
    from belt_truth_run import ensure_import
    ensure_import(a.godot)
    ends = time.time() + a.minutes * 60 if a.minutes else float("inf")
    if a.headless:
        with_me()
        return headless(chosen, a, ends)
    owner_game.refuse()
    with_me()
    if a.stop_if_used and look_run.unused_for() < look_run.QUIET_S:
        say("NOT RUN: somebody used the PC less than two minutes ago")
        return 1
    try:
        ctypes.windll.shcore.SetProcessDpiAwareness(2)  # screen coordinates in real pixels
    except OSError:
        ctypes.windll.user32.SetProcessDPIAware()
    done = Done(a.out)
    if a.again:
        steps = {s for p in chosen for s in p.steps}
        done.forget(steps)
        fact = look_run.State(a.out / "factorio")
        for s in steps:
            fact.done.pop(FULL.get(s, s), None)
            fact.tries.pop(FULL.get(s, s), None)
        fact.save()
    say("begins in ten seconds: hands off keyboard and mouse. The first input of a person ends it")
    time.sleep(10)
    began, why, person = time.time(), "", Person()
    try:
        for part in ([p for p in chosen if p.decides], [p for p in chosen if not p.decides]):
            jobs = zenith_jobs(part)
            why = why or factorio(part, a, ends, person) or zenith(jobs, a, done, ends, person)
            if part:
                page(points, a.out)
    except KeyboardInterrupt:
        why = "Ctrl+C"
    finally:
        rows = page(points, a.out)
    mine = {p.id for p in chosen}
    print("\nquestion | answer | file and constant to change")
    for r in rows:
        if r["decides"] and r["id"] in mine:
            print(f"{r['question']} | {r['answer'] or 'look at the pictures'} | {r['decides']}")
    missing = [f"{r['id']}: {m}" for r in rows if r["id"] in mine for m in r["missing"]]
    print("\n".join(["", f"{len(missing)} steps are missing", *("  " + m for m in missing)]))
    say(f"{(time.time() - began) / 60:.0f} minutes{'; stopped: ' + why if why else ''}; the page: {a.out / 'index.html'}")
    if why == "locked":
        return test_telemetry.EXIT_LOCKED
    return 1 if missing else 0


if __name__ == "__main__":
    sys.exit(main())
