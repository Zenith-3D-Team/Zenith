#!/usr/bin/env python3
"""The mock server with strips of ground to walk over, for client/tests/step_marks_shots.gd:

    python tools/look/step_marks_mock.py --port 35410 --start 398.5,0.5

Sixteen tiles each from x = 400: sand-1, red-desert-1, dirt-4, grass-1, concrete, dry-dirt, stone-path; the same again from x = -512. F3D_MOCK_WALK: how many times
the walking speed (2.2: exoskeletons)."""
import os
import pathlib
import sys

os.environ["F3D_MOCK_GALLERY"] = "1"  # keeps trees and ore off x 370-650
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import mock_server  # noqa: E402

STRIPS = ("sand-1", "red-desert-1", "dirt-4", "grass-1", "concrete", "dry-dirt", "stone-path")
WEST = (-530, -130, -380, 130)  # no trees over the strips there
_tile_at = mock_server.MockGame.tile_at
_generate_chunk = mock_server.MockGame.generate_chunk


def tile_at(self, x, y):
    if 370 <= x < 650 and -130 <= y < 130:
        return STRIPS[min(max((x - 400) // 16, 0), len(STRIPS) - 1)]
    if -512 <= x < -400 and -130 <= y < 130:
        return STRIPS[(x + 512) // 16]
    return _tile_at(self, x, y)


def generate_chunk(self, cx, cy):
    if WEST not in self.clear_areas:
        self.clear_areas.append(WEST)
    _generate_chunk(self, cx, cy)


mock_server.MockGame.tile_at = tile_at
mock_server.MockGame.generate_chunk = generate_chunk
mock_server.WALK_SPEED *= float(os.environ.get("F3D_MOCK_WALK", "1"))

if __name__ == "__main__":
    mock_server.main()
