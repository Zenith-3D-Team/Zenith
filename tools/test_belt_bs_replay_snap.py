#!/usr/bin/env python3
"""client/tests/belt_bs_replay.gd --every-tick on a capture as the live client makes it: the recording
sampled at the updates' ticks only (record.py --sample updates, belt_view_check.py's default), the hands'
events (`ie`) between the updates, and the capture's last line cut (the client stopped mid-write).

The client's job steps the simulation to the newest update's tick less the hands' slack (3), a tick the
recording never has: before the fix the replay compared 0 updates ("no update of the capture falls in the
recording") and gave up on the whole file for one cut line. Now it compares the simulation at every
recorded tick it stepped through (SnapJob), reads past the cut line and hands the `ie` events to the job
at their own tick.

    python tools/test_belt_bs_replay_snap.py        (needs Godot 4.8: $GODOT, else our 4.8 build)
"""

import json
import pathlib
import re
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import belt_view_check as bvc  # noqa: E402
import bs_offline  # noqa: E402
import test_bs_offline  # noqa: E402

failures = []


def check(cond, what):
    if not cond:
        failures.append(what)
        print("FAIL:", what)


def main():
    rec = test_bs_offline.made_up()
    with tempfile.TemporaryDirectory() as d:
        d = pathlib.Path(d)
        full = d / "full.json"
        full.write_text(json.dumps(rec))
        out = d / "raw.jsonl"
        bs_offline.main(["--mod", str(ROOT / "mod" / "factorio-3d-bridge"), "--truth", str(full), "--out", str(out),
                         "--focus", "1.5,0.5", "--radius", "16", "--cap", "6000", "--quiet"])
        msgs = [json.loads(l) for l in out.read_text().splitlines() if l.strip()]
        update_ticks = sorted({int(m["k"]) for m in msgs if m.get("t") == "bs"})
        check(len(update_ticks) >= 8 and all(b - a == 6 for a, b in zip(update_ticks, update_ticks[1:])),
              "the offline bridge sends an update every 6 ticks: %s" % update_ticks)
        # The recording as record.py --sample updates makes it: a row per update tick only.
        rec["sample"] = "updates"
        rec["ticks"] = [row for row in rec["ticks"] if int(row[0]) in set(update_ticks)]
        truth = d / "truth.json"
        truth.write_text(json.dumps(rec))
        # The capture: each update, then the hands' events 2 and 4 ticks after it (empty lists: no hands
        # here), and a last line cut short.
        lines = []
        n_ie = 0
        for m in msgs:
            lines.append(json.dumps(m))
            if m.get("t") == "bs":
                for dk in (2, 4):
                    lines.append(json.dumps({"t": "ie", "k": int(m["k"]) + dk, "l": [], "n": 0, "p": 2, "part": 1, "parts": 1, "z": 1}))
                    n_ie += 1
        lines.append(lines[0][: len(lines[0]) // 2])
        stream = d / "stream.jsonl"
        stream.write_text("\n".join(lines) + "\n")
        view = d / "view.jsonl"
        log = d / "replay.out"
        bvc.replay(bvc.godot_exe(""), str(ROOT), str(stream), str(truth), str(view), str(log), True, ())
        text = log.read_text(encoding="utf-8", errors="replace")
        check("1 lines cut (the capture's tail)" in text, "the cut last line is counted, not fatal")
        check("%d hands' events at their own ticks" % n_ie in text, "the `ie` events go to the job at their own ticks")
        check("Parse JSON failed" not in text, "no JSON error is printed for the cut line")
        m = re.search(r"compared (\d+) updates", text)
        compared = int(m.group(1)) if m else -1
        # (The last update's tick and its period bound the comparison; the first load isn't stepped through.)
        check(compared >= len(update_ticks) - 3, "the simulation is compared at the recorded ticks it steps through: %d of %d"
              % (compared, len(update_ticks)))
        views, drawn = bvc.read_views(view)
        check(len(views) == compared and compared > 0, "--view-dump holds a line per compared update (%d)" % len(views))
        check(all(int(v["tick"]) in set(update_ticks) for v in views), "every compared tick is a recorded one")
        # Also verify --replay update (every_tick=False) with --drawn-check (DiagJob extends SnapJob):
        view_u = d / "view_u.jsonl"
        log_u = d / "replay_u.out"
        bvc.replay(bvc.godot_exe(""), str(ROOT), str(stream), str(truth), str(view_u), str(log_u), False, ())
        text_u = log_u.read_text(encoding="utf-8", errors="replace")
        mu = re.search(r"compared (\d+) updates", text_u)
        compared_u = int(mu.group(1)) if mu else -1
        views_u, _ = bvc.read_views(view_u)
        check(compared_u >= len(update_ticks) - 1, "--replay update compares all update ticks: %d of %d" % (compared_u, len(update_ticks)))
        check(len(views_u) == compared_u and compared_u > 0, "--replay update --view-dump matches compared count (%d)" % len(views_u))
        if failures:
            print(text[-3000:])
            print(text_u[-3000:])
    if failures:
        print("%d check(s) failed" % len(failures))
        sys.exit(1)
    print("all belt_bs_replay snapshot checks passed")


if __name__ == "__main__":
    main()
