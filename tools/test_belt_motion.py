#!/usr/bin/env python3
"""tools/belt_view_check.py's MotionScorer on synthetic captures: a jump, a pull-back, a frozen lane, a ghost moving,
a same-kind phantom and an early stop are each detected; a clean capture scores clean."""

import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import belt_view_check as bvc  # noqa: E402

STEP = 8 / 256.0
EAST = (1.0, 0.0)


def view(items):
    """{uid: x} -> {uid: (x, y, kind, dir)} on one lane going east."""
    return {u: (x, 0.0, "iron-plate", EAST) for u, x in items.items()}


def run(frames, **kw):
    """frames: [(tick, drawn {uid: x}, game {uid: x})] -> the scorer."""
    s = bvc.MotionScorer(step=STEP, **kw)
    for t, d, g in frames:
        s.step_tick(t, view(d), view(g))
    return s


def moving(n, start=0.0, drawn_uids=(1, 2), jump_at=None, freeze_from=None):
    out = []
    for t in range(n):
        g = {u: start + u * 0.5 + STEP * t for u in drawn_uids}
        d = dict(g)
        out.append((t, d, g))
    return out


def check(cond, what):
    print(("ok   " if cond else "FAIL ") + what)
    return cond


def main():
    ok = True
    # Clean: drawn equals the game, everything moving.
    s = run(moving(30))
    sm = s.summary()
    ok &= check(all(sm[k] == 0 for k in ("jumps", "frozen", "ghost_moving", "same_kind_phantom", "id_phantom", "early_stop")),
                "a clean capture scores clean (%s)" % sm)
    ok &= check(sm["compared"] == 58, "clean: every uid compared every tick")

    # Jump: uid 1 leaps half a tile forward at tick 10 (and stays on the game's line afterwards is not needed).
    fr = moving(20)
    t, d, g = fr[10]
    d[1] += 0.5
    fr[10] = (t, d, g)
    s = run(fr)
    ok &= check(s.totals["jumps"] >= 1 and any(e[1] == "jump" and e[2] == 1 for e in s.events), "a jump is detected, by uid")
    ok &= check(s.per_tick[10][1]["jumps"] == 1, "the jump counts at its tick")

    # Pull-back: uid 2 snaps back 0.1 tile (inside travel + allow of a step but against the lane).
    fr = moving(20)
    t, d, g = fr[10]
    d[2] -= 0.15
    fr[10] = (t, d, g)
    s = run(fr)
    ok &= check(s.totals["pull_backs"] >= 1, "a pull-back against the lane is a jump")

    # Frozen: uid 1 stands from tick 5 while the game's moves.
    fr = moving(20)
    stand = fr[5][1][1]
    fr = [(t, ({**d, 1: stand} if t >= 5 else d), g) for t, d, g in fr]
    s = run(fr)
    ok &= check(s.totals["frozen"] >= 1 and all(e[2] == 1 for e in s.events if e[1] == "frozen"), "a frozen drawn uid is detected")
    ok &= check(s.totals["early_stop"] == 0, "frozen for 14 ticks is not yet an early stop")

    # Early stop: the same, 30 ticks.
    fr = moving(40)
    stand = fr[5][1][1]
    fr = [(t, ({**d, 1: stand} if t >= 5 else d), g) for t, d, g in fr]
    s = run(fr)
    ok &= check(s.totals["early_stop"] == 1, "stood 20+ ticks before the game's did: one early stop (%d)" % s.totals["early_stop"])

    # A game uid that stops too is not frozen.
    fr = moving(30)
    stand_g = {u: x for u, x in fr[10][2].items()}
    fr = [(t, ({u: stand_g[u] for u in d} if t >= 10 else d), ({u: stand_g[u] for u in g} if t >= 10 else g)) for t, d, g in fr]
    s = run(fr)
    ok &= check(s.totals["frozen"] == 0 and s.totals["ghost_moving"] == 0 and s.totals["early_stop"] == 0,
                "drawn and game both standing: clean")

    # Ghost: the game's uid 2 stops, the drawn keeps going.
    fr = moving(20)
    frozen_g = fr[8][2][2]
    fr = [(t, d, ({**g, 2: frozen_g} if t >= 8 else g)) for t, d, g in fr]
    s = run(fr)
    ok &= check(s.totals["ghost_moving"] >= 1 and s.totals["frozen"] == 0, "a drawn uid moving while the game's stands is a ghost")

    # Same-kind phantom: drawn uid 9 sits where the game's uid 2 is; the game has no uid 9.
    fr = moving(10)
    fr = [(t, {**d, 9: g[2] + 0.02}, g) for t, d, g in fr]
    s = run(fr)
    ok &= check(s.totals["same_kind_phantom"] == 10 and s.totals["id_phantom"] == 10,
                "a drawn uid with no game uid, beside a same-kind game item, is a same-kind phantom (%s)" % dict(s.totals))
    # By-name matching would call this a one-to-one match of uid 2 and 9? uid 2 itself is drawn right, so no unseen item.
    # A phantom far from every game item is an id phantom but not a same-kind one.
    fr = moving(10)
    fr = [(t, {**d, 9: 50.0}, g) for t, d, g in fr]
    s = run(fr)
    ok &= check(s.totals["id_phantom"] == 10 and s.totals["same_kind_phantom"] == 0, "a phantom far from any game item is not same-kind")
    # A different kind nearby does not count as same kind.
    s = bvc.MotionScorer(step=STEP)
    g = {2: (1.0, 0.0, "copper-plate", EAST)}
    d = {9: (1.02, 0.0, "iron-plate", EAST)}
    s.step_tick(0, d, g)
    ok &= check(s.totals["id_phantom"] == 1 and s.totals["same_kind_phantom"] == 0, "the near game item is another kind")

    # The uid right but off its place by more than 0.15 is an id phantom too.
    s = bvc.MotionScorer(step=STEP)
    s.step_tick(0, {1: (0.5, 0.0, "iron-plate", EAST)}, {1: (0.0, 0.0, "iron-plate", EAST)})
    ok &= check(s.totals["id_phantom"] == 1, "a drawn uid 0.5 tile from the game's own is a phantom by id")

    # Mixed belts: the scorer's default step is the fastest belt's (blue); a yellow lane (own step in the dir's
    # third value) standing while the game's moves is frozen, and a 0.1 tile hop on it is a jump.
    yel = (1.0, 0.0, STEP)
    s = bvc.MotionScorer(step=3 * STEP)
    for t in range(4):
        s.step_tick(t, {1: (0.0, 0.0, "iron-plate", yel), 2: (5.0 + STEP * t + (0.1 if t == 3 else 0), 0.0, "iron-plate", yel)},
                    {1: (STEP * t, 0.0, "iron-plate", yel), 2: (5.0 + STEP * t, 0.0, "iron-plate", yel)})
    ok &= check(s.totals["frozen"] >= 1 and s.totals["jumps"] == 1, "a yellow lane is judged by its own step beside a blue one (%s)" % dict(s.totals))

    # A pull-back across a long gap (sampled captures, 60 ticks) is a thing that went round a turn: no jump by itself.
    s = bvc.MotionScorer(step=STEP)
    s.step_tick(0, {1: (1.0, 0.0, "iron-plate", EAST)}, {1: (1.0, 0.0, "iron-plate", EAST)})
    s.step_tick(60, {1: (0.9, 0.0, "iron-plate", EAST)}, {1: (0.9, 0.0, "iron-plate", EAST)})
    ok &= check(s.totals["pull_backs"] == 0, "no pull-back is judged over a 60 tick gap")

    s = bvc.MotionScorer(step=STEP)
    for t in range(0, 300, 60):
        s.step_tick(t, {1: (1.0, 0.0, "iron-plate", EAST)}, {1: (1.0 + STEP * t, 0.0, "iron-plate", EAST)})
    ok &= check(s.totals["early_stop"] == 0 and s.totals["frozen"] > 0, "no early stop is claimed from a capture sampled every 60 ticks")

    # Summary formats.
    ok &= check("jumps" in bvc.format_motion(run(moving(5)).summary()), "format_motion")
    print("belt motion scorer: %s" % ("PASS" if ok else "FAIL"))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
