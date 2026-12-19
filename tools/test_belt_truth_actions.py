#!/usr/bin/env python3
"""Unit tests for tools/belt_truth_actions.py (v2-own-actions): how late a put or a take is drawn against the client's
game clock. Pure Python, no game: the synthetic lane of test_belt_truth_compare (10 one-tile lines along x), one item
put at x 3.5 on tick 120 and taken at x 6.25 on tick 142, frames four a tick drawn from the game at a drawn tick
`behind` the client's clock."""
import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import belt_truth_actions as BA  # noqa: E402
import belt_truth_compare as C  # noqa: E402
import test_belt_truth_compare as TC  # noqa: E402

SPEED = 0.125
UID = 7
PUT_T, PUT_X = 120, 3.5
TAKE_T = 142  # the first tick the item is gone (last seen at 141: x 3.5 + 21 * 0.125 = 6.125)


def item_x(t):
    return PUT_X + (t - PUT_T) * SPEED


def game_ticks():
    """{tick: [(line, uid, place from the line's front)]}: the item from PUT_T to TAKE_T - 1."""
    out = {}
    for t in range(100, 181):
        row = []
        if PUT_T <= t < TAKE_T:
            x = item_x(t)
            j = int(x) + 1
            row.append((j, UID, 1.0 - (x - int(x))))
        out[t] = row
    return out


def frames(behind, put_lead=None, take_hide_at=None):
    """Frames four a tick for client clocks 110..175; each draws the game at g - behind. put_lead: the item is drawn
    from that client tick on at its game place (a stand-in ahead of the drawn tick); take_hide_at: a client tick from
    which the item is no longer drawn (hidden at once) though the drawn tick hasn't reached the take."""
    fr, clocks = [], {}
    f = 0
    for q in range(110 * 4, 176 * 4):
        g = q / 4.0
        dt = g - behind
        pts = []
        on = PUT_T <= dt < TAKE_T
        if put_lead is not None and put_lead <= g and dt < PUT_T:
            on = True
            dt_pos = PUT_T
        else:
            dt_pos = dt
        if take_hide_at is not None and g >= take_hide_at:
            on = False
        if on:
            pts.append((item_x(dt_pos), 0.25, "iron-plate", 0))
        fr.append((f, dt, [-100, -100, 100, 100], pts, f))
        clocks[f] = (g, None)
        f += 1
    return fr, clocks


class TestActions(unittest.TestCase):
    def setUp(self):
        self.lanes = C.Lanes(TC.lanes_meta(), ["packed-straight"])
        raw = game_ticks()
        L = self.lanes.lines
        # (entry places, as Analysis turns the game's)
        self.ticks = {t: [(j, u, L[j]["len"] - p) for j, u, p in row] for t, row in raw.items()}
        self.items = {UID: ("iron-plate", 1)}

    def run_lags(self, fr, clocks):
        return BA.action_lags(self.lanes, self.ticks, self.items, fr, ["packed-straight"], clocks)

    def test_events(self):
        _, puts, takes, _ = BA.find_events(self.lanes, self.ticks, self.items, ["packed-straight"])
        self.assertEqual([p[:2] for p in puts], [(PUT_T, UID)])
        self.assertEqual([t[:2] for t in takes], [(TAKE_T, UID)])

    def test_drawn_clock_lag_is_measured(self):
        # the drawing on its own tick 30 ticks behind the clock: put and take each drawn 30 ticks late
        res = self.run_lags(*frames(30.0))
        r = res["regions"]["packed-straight"]
        self.assertEqual(r["put"]["n"], 1)
        self.assertAlmostEqual(r["put"]["median"], 30.0, delta=0.5)
        self.assertEqual(r["take"]["n"], 1)
        self.assertAlmostEqual(r["take"]["median"], 30.0, delta=0.5)
        self.assertTrue(r["put"]["live"])
        self.assertAlmostEqual(res["clock"]["drawn_behind_median"], 30.0, delta=0.01)

    def test_shown_at_once(self):
        # a stand-in from the put's tick and the take hidden at once: both within a frame or so
        res = self.run_lags(*frames(30.0, put_lead=PUT_T, take_hide_at=TAKE_T))
        r = res["regions"]["packed-straight"]
        self.assertLessEqual(r["put"]["median"], 1.0)
        self.assertLessEqual(r["take"]["median"], 1.0)

    def test_old_log_without_clock(self):
        fr, _ = frames(0.0)
        res = self.run_lags(fr, {})
        self.assertFalse(res["clock"]["live"])
        self.assertTrue(BA.text(res))

    def test_entering_items_are_not_puts(self):
        # an item on the chain's first line from the first recorded tick on, and one reaching the chain's end: neither
        L = self.lanes.lines
        ticks = {t: [(1, 99, L[1]["len"] - (1.0 - min(0.9, (t - 100) * 0.01)))] for t in range(100, 181)}
        _, puts, takes, _ = BA.find_events(self.lanes, ticks, {99: ("iron-plate", 1)}, ["packed-straight"])
        self.assertEqual(puts, [])
        self.assertEqual(takes, [])


if __name__ == "__main__":
    unittest.main()
