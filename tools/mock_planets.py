"""What the mock server says about the other planets in the newer fields (docs/PROTOCOL.md): frozen machines by cells."""

import math

CELL = 32


def frozen_messages(units, cells):
    """`fz` for the frozen `units` [(unit, x, y), ...]: whole, or a message a cell for a client whose hello says fzc. A
    cell whose machines have all thawed is sent once more, empty: `cells` keeps the ones said to hold some (None for a
    client without fzc)."""
    if cells is None:
        return [{"t": "fz", "l": sorted(u for u, _, _ in units)}]
    now = {}
    for u, x, y in units:
        now.setdefault((math.floor(x / CELL), math.floor(y / CELL)), []).append(u)
    out = [{"t": "fz", "cx": cx, "cy": cy, "l": sorted(now.get((cx, cy), []))} for cx, cy in sorted(cells | set(now))]
    cells.clear()
    cells.update(now)
    return out
