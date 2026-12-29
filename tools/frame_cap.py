#!/usr/bin/env python3
"""How many frames a test's client window draws, chosen by what the test looks for (standard library only).

A client on a fresh settings file has no frame cap: with V-Sync off it draws 200-500 frames a second, which heats the PC
and takes time from the game. Most tests need 60 or fewer. So every tool that opens a window names its purpose here and
takes the same switch, `--fps-cap auto|<n>|0` (0 = no cap; auto = the purpose's own, below).

In a script of your own, two lines before the client starts and one after it ended:

    import frame_cap                                  # (tools/ on sys.path)
    cap = frame_cap.choose("look")                    # look, film, logic, ups, belts, frames, soak, replay
    cmd = cap.apply(cmd)                              # cap and V-Sync into the --settings-file of cmd, --print-fps
    print(cap.result(log="<the client's --log-file>", ups=ups))

  python tools/frame_cap.py                           # the table of purposes
  python tools/frame_cap.py --settings belts --tiers yellow,red   # the two settings lines (PowerShell, other tools)

V-Sync goes off with a cap: together they gave frames in pairs of about 5 and 28 ms (tools/belt_truth_run.py settings()).
"""
from __future__ import annotations

import argparse
import dataclasses
import math
import os
import pathlib
import re
import shutil
import statistics
import sys

UPS_MIN = 59.0        # a run under it on average is INVALID (owner)
SLOW_FRAME = 1.25     # x the cap's frame time: a frame "under the cap"
SLOW_SHARE_MAX = 1.0  # % of the frames that may be
HEADROOM = SLOW_FRAME  # belts: the cap over what the formula needs, so that every frame a valid run may have is measured


@dataclasses.dataclass(frozen=True)
class Purpose:
    cap: int                  # 0 = none; belts and film work theirs out
    vsync: bool | None        # None: as the run's settings have it
    why: str
    needs: float = 0.0        # frames a second below which the result isn't one (0: any)
    strict: bool = False      # the owner's rule on frames under the cap applies


PURPOSES = {
    "look": Purpose(60, False, "one frame makes the picture; what moves in it runs on time, not on frames"),
    "film": Purpose(60, False, "twice the clip's frame rate (60 at least), so each picture of the clip is a new one", 30),
    "logic": Purpose(60, False, "behaviour in a window is judged as it is played, at 60", 30),
    "ups": Purpose(60, False, "the game runs 60 ticks a second; more frames only take processor time from it", 0, True),
    "belts": Purpose(0, False, "an item must move under 1/16 tile a frame to be told from the next one: faster belts need more "
                     "frames", 0, True),
    "frames": Purpose(0, None, "a cap hides how much time is left over: the frame's length then is the cap's"),
    "soak": Purpose(60, False, "hours of play as it is played: memory, crashes, UPS and frames over 16.7 ms", 0, True),
    "replay": Purpose(0, False, "every recorded frame is drawn once whatever the pace: a cap only makes it take longer"),
}
# Without a window nothing waits for a screen and nothing is drawn; tools/check.py's tests count frames as fast as they
# come. docs/RUNNING.md "Frame caps for tests" has what was measured.


def asked(text):
    """--fps-cap's value: "auto" or a whole number (0 = no cap)."""
    if str(text).strip().lower() == "auto":
        return "auto"
    try:
        n = int(text)
    except ValueError:
        n = -1
    if n < 0:
        raise argparse.ArgumentTypeError("auto, 0 (no cap) or frames a second, not %r" % text)
    return n


def add_argument(ap, purpose: str, more: str = "") -> None:
    """The shared --fps-cap switch for a tool of this purpose."""
    ap.add_argument("--fps-cap", type=asked, default="auto", metavar="auto|N|0",
                    help=("the client's frame cap: auto (default) = %s for this test (%s: %s), a number, or 0 for none%s (tools/frame_cap.py)"
                          % (_auto_text(purpose), purpose, PURPOSES[purpose].why, "; " + more if more else "")).replace("%", "%%"))


def _auto_text(purpose: str) -> str:
    if purpose == "belts":
        return "%d to %d, by the fastest belt" % (belt_cap([min(_tiers())]), belt_cap(None))
    return str(PURPOSES[purpose].cap or "no cap")


def _tiers() -> dict:
    import belt_truth_compare as C
    return C.TIERS


def belt_need(speeds=None) -> float:
    """Frames a game second at which the comparison can follow the fastest of these belts (tiles a tick; None: every tier)."""
    import belt_truth_compare as C
    sp = [float(s) for s in speeds or [] if s and s > 0] or list(C.TIERS)
    return C.fps_needed(max(sp))[0]


def belt_cap(speeds=None) -> int:
    """At the bare need half the frames come a hair late and drop out (measured: red at 60 39-53% of the frame pairs,
    turbo at 120 49%); with HEADROOM only frames that count as slow do."""
    return max(60, int(math.ceil(belt_need(speeds) * HEADROOM - 1e-9)))


@dataclasses.dataclass
class Choice:
    purpose: str
    cap: int
    vsync: bool | None
    auto: bool
    needs: float
    strict: bool
    note: str = ""

    def settings_lines(self) -> list[str]:
        """[graphics] lines of the run's settings file (none: that file is left as it is)."""
        if self.auto and not self.cap and self.vsync is None:
            return []
        return ["fps_cap=%d" % self.cap] + ([] if self.vsync is None else ["vsync=%s" % str(self.vsync).lower()])

    def engine_args(self) -> list[str]:
        """Before `--`, for a scene of its own that never reads Zenith's settings (they overrule these in the game)."""
        return (["--max-fps", str(self.cap)] if self.cap else []) + ([] if self.vsync is not False else ["--disable-vsync"]) + ["--print-fps"]

    def apply(self, cmd, copy_to=None) -> list[str]:
        """The client's command with this cap: written into its --settings-file (made when missing: then a new player's
        settings and the cap), `--print-fps` for the result line. copy_to: where a run on the owner's own settings gets
        its copy of them; their file is never written."""
        cmd = [str(c) for c in cmd]
        at = next((i for i, c in enumerate(cmd) if c.startswith("--settings-file=")), -1)
        given = cmd[at].split("=", 1)[1] if at >= 0 else "user://settings.cfg"
        path = user_path(given)
        if path == user_path("user://settings.cfg"):
            if copy_to is None:
                raise ValueError("this run is on the owner's own settings: give copy_to, a file of the run's own")
            copy = pathlib.Path(copy_to)
            copy.parent.mkdir(parents=True, exist_ok=True)
            copy.unlink(missing_ok=True)
            if path.exists():
                shutil.copyfile(path, copy)
            path, arg = copy, "--settings-file=" + copy.resolve().as_posix()
            if at >= 0:
                cmd[at] = arg
            else:
                if "--" not in cmd:
                    cmd.append("--")
                cmd[cmd.index("--") + 1:cmd.index("--") + 1] = [arg]
        if self.settings_lines():
            write_settings(path, self.settings_lines())
        if "--print-fps" not in cmd:
            cmd.insert(1, "--print-fps")
        return cmd

    def text(self) -> str:
        cap = "%d (%s)" % (self.cap, "auto" if self.auto else "asked") if self.cap else "none (%s)" % ("auto" if self.auto else "asked")
        return "purpose %s; cap %s%s; V-Sync %s" % (self.purpose, cap, ", " + self.note if self.note else "",
                                                   {None: "as the settings have it", True: "on", False: "off"}[self.vsync])

    def verdict(self, fps: dict | None, ups: float | None) -> list[str]:
        """Why the run is INVALID ([]: it isn't)."""
        why = []
        if ups is not None and ups < UPS_MIN:
            why.append("UPS %.1f under %g" % (ups, UPS_MIN))
        if fps is None:
            if self.needs or self.strict:
                why.append("frames not measured")
        elif self.needs and fps["mid"] < self.needs:
            why.append("%.0f frames a second, it needs %.0f" % (fps["mid"], self.needs))
        elif self.strict and self.cap:
            if fps.get("slow_pct") is not None:
                if fps["slow_pct"] > SLOW_SHARE_MAX:
                    why.append("%.1f%% of the frames under the cap (at most %g%%)" % (fps["slow_pct"], SLOW_SHARE_MAX))
            elif fps["mid"] < self.cap / SLOW_FRAME:
                why.append("%.0f frames a second under the cap of %d" % (fps["mid"], self.cap))
        return why

    def result(self, frames_ms=None, log=None, ups=None, no_ups: str = "not measured") -> str:
        """The run's one line: purpose, cap, V-Sync, the frames reached, the game's UPS and whether they do."""
        fps = from_ms(frames_ms, self.cap) if frames_ms else from_log(log) if log else None
        why = self.verdict(fps, ups)
        got = "not measured" if fps is None else "%.0f a second (slowest 1%%: %.0f)" % (fps["mid"], fps["low"]) if "slow_pct" in fps \
            else "%.0f a second (slowest second %.0f)" % (fps["mid"], fps["low"])
        line = "[frame-cap] %s; frames %s; UPS %s; %s" % (self.text(), got, "%.1f" % ups if ups is not None else no_ups,
                                                         "INVALID: " + "; ".join(why) if why else "ok")
        short = self.belts_short(fps["mid"]) if fps and self.purpose == "belts" and self.verdict(fps, None) \
            and (ups is None or ups >= UPS_MIN) else ""  # (a slow game lowers the frames too: "Hold the game at 60 UPS")
        return line + ("\n[frame-cap] " + short if short else "")

    def belts_short(self, mid: float) -> str:
        """For a PC that can't hold the cap: which belts the run can judge all the same, and what to run instead."""
        caps = {name: belt_cap([speed]) for speed, name in sorted(_tiers().items())}
        held = [n for n, c in caps.items() if c <= min(self.cap, mid + 1)]
        lost = [n for n, c in caps.items() if n not in held and c <= self.cap]
        if not held:
            return ("This PC drew %.0f frames a second here, not %d: too few to judge any belt's motion. Close other programs, "
                    "or test on a faster PC." % (mid, self.cap))
        return ("This PC drew %.0f frames a second here, not %d. That is enough for %s belts%s: run it again with "
                "--fps-cap %d and judge only %s." % (mid, self.cap, " and ".join(held), ", not for " + " and ".join(lost) if lost else "",
                                                     caps[held[-1]], " and ".join(held)))


def choose(purpose: str, fps_cap="auto", speeds=None, clip_fps: float = 0, given=()) -> Choice:
    """A purpose's cap, or the one asked for. speeds: the belts' speeds in the test (tiles a tick; None: every tier).
    clip_fps: the clip's frame rate. given: the tool's own setting lines; an fps_cap or vsync in them wins over auto."""
    p = PURPOSES[purpose]
    cap, vsync, needs, auto, note = p.cap, p.vsync, p.needs, True, ""
    if purpose == "belts":
        cap = belt_cap(speeds)
        note = "every belt tier" if speeds is None else "fastest belt %s" % _tier_name(max(speeds)) if speeds else "no belts found: every tier"
    elif purpose == "film" and clip_fps:
        cap, needs = max(60, int(math.ceil(clip_fps * 2))), float(clip_fps)
    if fps_cap not in (None, "auto"):
        cap, auto, note = int(fps_cap), False, ""
    for line in given or ():
        key, _, value = str(line).partition("=")
        key, value = key.strip().split("/")[-1], value.strip().strip('"')
        if key == "fps_cap" and auto:
            cap, auto, note = int(value), False, ""
        elif key == "vsync":
            vsync = value.lower() in ("true", "on", "1")
    return Choice(purpose, cap, vsync, auto, needs, p.strict, note)


def _tier_name(speed: float) -> str:
    return _tiers().get(round(float(speed), 5), "%.3f tiles a tick" % speed)


# --- the settings file ------------------------------------------------------------------------------------------------

def user_path(path) -> pathlib.Path:
    """A client settings path as this PC's file (user:// is Zenith's own folder)."""
    s = str(path)
    if not s.startswith("user://"):
        return pathlib.Path(s)
    if os.name == "nt":
        base = pathlib.Path(os.environ.get("APPDATA", ".")) / "Godot"
    elif sys.platform == "darwin":
        base = pathlib.Path.home() / "Library" / "Application Support" / "Godot"
    else:
        base = pathlib.Path(os.environ.get("XDG_DATA_HOME") or pathlib.Path.home() / ".local" / "share") / "godot"
    return base / "app_userdata" / "Zenith" / s[len("user://"):]


def write_settings(path, lines) -> None:
    """Puts [graphics] lines into a client settings file, over the same keys there. A missing file is made with the mark a
    new player's file has (settings.gd: without it the add-ons found would be switched on)."""
    path = pathlib.Path(path)
    if not path.exists():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("[graphics]\n\n%s\n\n[meta]\n\naddons_off_by_default=true\n" % "\n".join(lines), encoding="utf-8", newline="\n")
        return
    text = path.read_text(encoding="utf-8")
    keys = {line.split("=", 1)[0] for line in lines}
    out, section, done = [], "", False
    for line in text.splitlines():
        head = re.match(r"\s*\[([^\]]+)\]\s*$", line)
        if head:
            section = head.group(1)
        elif section == "graphics" and line.split("=", 1)[0].strip() in keys:
            continue
        out.append(line)
        if head and section == "graphics" and not done:
            out += ["", *lines]
            done = True
    if not done:
        out += ["", "[graphics]", "", *lines]
    path.write_text("\n".join(out) + "\n", encoding="utf-8", newline="\n")


# --- the frames reached -----------------------------------------------------------------------------------------------

def from_ms(ms, cap: int = 0) -> dict | None:
    """From every frame's length in ms: {mid: frames a second, low: the slowest 1%'s, slow_pct: under the cap}."""
    s = sorted(float(x) for x in ms or [] if x and x > 0)
    if len(s) < 10:
        return None
    target = 1000.0 / (cap or 60)
    return {"mid": 1000.0 * len(s) / sum(s), "low": 1000.0 / s[min(len(s) - 1, int(len(s) * 0.99))],
            "slow_pct": 100.0 * sum(x > target * SLOW_FRAME for x in s) / len(s), "n": len(s)}


_FPS = re.compile(r"Project FPS: (\d+)")


def from_log(path, last: int = 20) -> dict | None:
    """From Godot's --print-fps lines (one a second) in the client's log: the last `last` seconds, so not the loading. The
    very last one is left out (the quit)."""
    try:
        text = pathlib.Path(path).read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    got = [int(x) for x in _FPS.findall(text)]
    got = got[:-1][-last:] if len(got) > 3 else got
    return {"mid": float(statistics.median(got)), "low": float(min(got)), "n": len(got)} if got else None


def table() -> str:
    lines = ["%-7s %-11s %-9s %s" % ("purpose", "cap", "V-Sync", "why")]
    for name, p in PURPOSES.items():
        cap = "by belt" if name == "belts" else str(p.cap or "none")
        lines.append("%-7s %-11s %-9s %s" % (name, cap, "settings'" if p.vsync is None else "on" if p.vsync else "off", p.why))
    lines += ["", "belts: " + ", ".join("%s %d" % (n, belt_cap([s])) for s, n in sorted(_tiers().items()))]
    return "\n".join(lines)


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--settings", choices=PURPOSES, help="print this purpose's two settings.cfg lines")
    ap.add_argument("--fps-cap", type=asked, default="auto")
    ap.add_argument("--tiers", default="", help="(belts) yellow,red,blue,turbo: the tiers in the test")
    a = ap.parse_args(argv)
    if a.settings:
        want = [t for t in a.tiers.split(",") if t]
        speeds = [s for s, n in _tiers().items() if n in want] if want else None
        print("\n".join(choose(a.settings, a.fps_cap, speeds).settings_lines()))
    else:
        print(table())
    return 0


if __name__ == "__main__":
    sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
    sys.exit(main())
