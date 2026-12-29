"""Nauvis' cliffs as thin as Factorio's: the pillars of nauvis_cliffs.py, and a shelf that only hills bring up.

    python tools/model_art/nauvis_cliffs_thin.py [--out DIRECTORY]

Writes `cliff-<piece>-thin.glb` and its numbered variants, fourteen files (model_library.gd cliff_piece;
`--cliff-pieces=wide`: tools/models/nature/build_nauvis.py's). Measured from Factorio's cliff sprites, where a cliff is
at most 1.5 tiles thick, its foot included, and the wide ones are 3.7: every point is moved along the line across the cliff
(ACROSS), so all edges still have one cross-section and any piece joins any. Its colours are the sprites' too: dark brown
faces under pale tops (`cliff_cap`).

On hills the ground's 2-tile grid takes up to 1.5 tiles behind the line to climb to the top of a terrace. The shelf
(`shelf`) covers that slope. It is in the model below y = -0.5, a code and not a height, so on flat ground it lies buried;
the shaders lift it (ground_height.gdshaderinc cliff_shelf) to the level of the ground above, just under it, so it
shows only where the ground is still lower.
"""
import argparse
import json
from math import cos, hypot, pi, sin, sqrt
from pathlib import Path
import random
import struct

import finish
import nauvis_cliffs as wide

OUT = Path(__file__).resolve().parents[2] / "client/assets/models/packs/placeholders"
MATERIAL = "cliff-nauvis"  # model_library.gd CLIFF_SCREE: seated on the low ground, its foot over the slope in front
# Tiles from the cliff's line towards the low ground: in nauvis_cliffs.py -> here. Straight between them.
ACROSS = ((-1.52, -.42), (-.68, -.30), (-.26, -.17), (.02, .03), (.34, .30), (.72, .64), (1.06, .82), (1.72, 1.08))
CAP_FROM = 1.15  # an upward facet this high is one of the pale tops
# The shelf's rows behind the line and the y that says where the shaders put them (cliff_shelf there): TOP level with
# the ground above, LIP just under the ground where it is, in between the same share of the way.
TOP, LIP = -.6, -1.
RIM = -.2  # its edge behind the pillars, from which a rock wall goes down (at a joint; else up to RIM_AWAY further in)
RIM_AWAY = .12
SHELF = ((-.75, TOP), (-1.35, TOP), (-1.75, LIP))
INNER_MORE = .4  # an inner corner's slope is longer: in its middle the last two rows lie this share further back
STATIONS = 8


def across(r):
    points = ACROSS
    for (a, x), (b, y) in zip(points, points[1:]):
        if r <= b or b == points[-1][0]:
            return x + (y - x) * (r - a) / (b - a)


def moved(kind, p):
    """A point of the wide piece (glTF: x east, y up, z south) in the thin one."""
    x, y, z = p
    if kind not in ("outer", "inner"):
        return x, y, across(z)
    # Round the cell's corner, two tiles out: an outer piece faces away from it, an inner one towards it.
    cz, sign = (-2., 1) if kind == "outer" else (2., -1)
    dx, dz = x + 2., z - cz
    far = hypot(dx, dz)
    if far < 1e-6:
        return p
    k = (2. + sign * across(sign * (far - 2.))) / far
    return -2. + dx * k, y, cz + dz * k


def _normal(a, b, c):
    u = [q - p for p, q in zip(a, b)]
    v = [q - p for p, q in zip(a, c)]
    n = (u[1]*v[2] - u[2]*v[1], u[2]*v[0] - u[0]*v[2], u[0]*v[1] - u[1]*v[0])
    size = sqrt(sum(c * c for c in n))
    return (tuple(c / size for c in n), size) if size > 1e-9 else (None, 0.)


def _swatch(uv):
    return int(finish.GRID * uv[0]) + finish.GRID * int(finish.GRID * uv[1])


def _repaint(uv, old, new):
    """The same place on another swatch."""
    g = finish.GRID
    return ((uv[0]*g - old % g + new % g) / g, (uv[1]*g - old // g + new // g) / g)


def slimmed(kind, variant):
    model = wide.build_cliff(kind, variant)
    model.name = f"cliff-{kind}-thin" + (f"-{variant}" if variant else "")
    cap = list(finish.PALETTE).index("cliff_cap")
    crest = list(finish.PALETTE).index("cliff_crest")
    for part in model.parts:
        for key, (vertices, indices) in list(part.groups.items()):
            out, order = [], []
            for i in range(0, len(indices), 3):
                corners = [vertices[k] for k in indices[i:i + 3]]
                points = [moved(kind, c[0]) for c in corners]
                flat, area = _normal(*points)
                if flat is None or area < 1e-6:
                    continue
                was, _ = _normal(*(c[0] for c in corners))
                top = flat[1] >= .5 and sum(p[1] for p in points) / 3 >= CAP_FROM
                for point, (_, normal, uv) in zip(points, corners):
                    # Every facet is flat but those at a joint, whose shared normals lie across the cliff.
                    if was is not None and sum(a * b for a, b in zip(was, normal)) < .999:
                        normal = _leaned(kind, point, normal)
                    else:
                        normal = flat
                    old = _swatch(uv)
                    if top and old == crest:
                        uv = _repaint(uv, old, cap)
                    order.append(len(out))
                    out.append((point, normal, uv))
            part.groups[key] = (out, order)
    return model


def _leaned(kind, point, normal):
    """A joint's shared normal on the narrower profile: the same steepening for every piece, so both sides of a joint
    keep one normal."""
    if kind in ("outer", "inner"):
        dx, dz = point[0] + 2., point[2] - (-2. if kind == "outer" else 2.)
        far = hypot(dx, dz)
        out = dx / far, dz / far
    else:
        out = 0., 1.
    x, y, z = normal
    along = x * out[0] + z * out[1]
    more = (ACROSS[-1][0] - ACROSS[0][0]) / (ACROSS[-1][1] - ACROSS[0][1]) - 1.
    x, z = x + out[0] * along * more, z + out[1] * along * more
    size = sqrt(x*x + y*y + z*z)
    return x / size, y / size, z / size


def _spot(kind, t, r):
    """x, z at `t` along the piece, `r` towards the low ground from the line."""
    if kind == "outer":
        return -2. + (2. + r) * sin(t * pi / 2), -2. + (2. + r) * cos(t * pi / 2)
    if kind == "inner":
        return -2. + (2. - r) * sin(t * pi / 2), 2. - (2. - r) * cos(t * pi / 2)
    return {"sides": -2. + 4. * t, "exit": -2. + 2.5 * t, "entrance": 2. - 2.5 * t}[kind], r


def shelf(model, kind, variant):
    """The shelf behind the pillars and the rock wall under its edge. At a chain's end it sinks into the ground with the
    pillars; at a joint every piece has the same row of points."""
    rng = random.Random(f"{kind} {variant}")
    rows = []
    for k in range(STATIONS + 1):
        t = k / STATIONS
        joint = k == 0 or k == STATIONS and kind in ("sides", "outer", "inner")
        rim = RIM if joint else RIM + rng.uniform(0., RIM_AWAY)
        x, sunk = -2. + 2.5 * t, 0.
        if kind in ("exit", "entrance"):
            a = min(max((x + .9) / 1.4, 0.), 1.)
            sunk = 1. if k == STATIONS else a * a * (3. - 2. * a)
            rim *= 1. - .6 * sunk  # (the pillars grow thinner there)
        far = 1. + (INNER_MORE * sin(t * pi) if kind == "inner" and not joint else 0.)
        row = [(rim, LIP), (rim, TOP)] + [(r * (far if i else 1.), y) for i, (r, y) in enumerate(SHELF)]
        out = []
        for r, y in row:
            px, pz = _spot(kind, t, r)
            out.append((px, y + (LIP - y) * sunk, pz))
        rows.append(out)
    if kind == "entrance":  # built from its joint, like an exit: turned round so the faces look the same way
        rows.reverse()
    vertices, indices = model.body.groups["alloy"]
    for a, b in zip(rows, rows[1:]):
        for i in range(len(a) - 1):
            corners = [a[i], b[i], b[i + 1], a[i + 1]]
            if i == 0:  # the wall: seen over the pillars where they are low
                swatch = "cliff_rock" if rng.random() < .6 else "cliff_cleft"
                dx, dz = b[0][0] - a[0][0], b[0][2] - a[0][2]
                size = hypot(dx, dz)
                normal = -dz / size, 0., dx / size
            else:
                swatch, normal = "cliff_scree", (0., 1., 0.)
            start = len(vertices)
            for point, (u, v) in zip(corners, ((0., 0.), (1., 0.), (1., 1.), (0., 1.))):
                vertices.append((point, normal, finish.uv(swatch, u, v)))
            indices.extend(start + k for k in (0, 1, 2, 0, 2, 3))


def write(model, path):
    model.save(path)
    raw = path.read_bytes()
    size = struct.unpack_from("<I", raw, 12)[0]
    doc = json.loads(raw[20:20 + size])
    assert [m["name"] for m in doc["materials"]] == ["alloy"], model.name
    doc["materials"][0]["name"] = MATERIAL
    text = json.dumps(doc, separators=(",", ":"), allow_nan=False).encode()
    text += b" " * (-len(text) % 4)
    rest = raw[20 + size:]
    path.write_bytes(struct.pack("<4sIIII", b"glTF", 2, 20 + len(text) + len(rest), len(text), 0x4e4f534a) + text + rest)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=OUT)
    out = parser.parse_args().out
    joints, swatches = {}, set()
    for _, kind, variant in wide.CLIFF_SPECS:
        model = slimmed(kind, variant)
        shelf(model, kind, variant)
        points = [v[0] for part in model.parts for vertices, _ in part.groups.values() for v in vertices]
        triangles = sum(len(i) for part in model.parts for _, i in part.groups.values()) // 3
        swatches.add(tuple(sorted({_swatch(v[2]) for part in model.parts for vertices, _ in part.groups.values() for v in vertices})))
        for name, section in sections(kind, points).items():
            joints.setdefault(tuple(sorted(section)), []).append(model.name + " " + name)
        write(model, out / (model.name + ".glb"))
        print(f"{model.name:<24} {triangles} triangles")
    if len(joints) != 1:
        raise SystemExit(f"cross-sections differ: {joints}")
    if len(swatches) != 1:
        raise SystemExit(f"pictures differ: {swatches}")


def sections(kind, points):
    """The cross-section (tiles towards the face, height) at each edge that joins a neighbour."""
    edges = {} if kind == "entrance" else {"start": lambda p: (p[0] + 2., p[2])}
    if kind in ("sides", "entrance"):
        edges["end"] = lambda p: (2. - p[0], p[2])
    elif kind != "exit":
        sign = 1. if kind == "outer" else -1.
        edges["end"] = lambda p: (2. + sign * p[2], sign * p[0])
    out = {}
    for name, seen in edges.items():
        at = [(*seen(p), p[1]) for p in points]
        assert min(a[0] for a in at) > -.005, f"{kind} {name}: past its cell"
        out[name] = {(round(r, 2) + 0., round(y, 2) + 0.) for d, r, y in at if abs(d) < .002}
    return out


if __name__ == "__main__":
    main()
