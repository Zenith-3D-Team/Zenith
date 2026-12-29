"""Builds the starter pack (model-packs/starter/): small original models that show the standard's rules.

    python tools/models/starter_pack.py [--out DIR]

- `stone-furnace.glb`: a machine that stands still, with a fire that lights while it works;
- `assembling-machine-1.glb`: the three ways to move a part, side by side (a named node, a node bound
  in pack.json and a glTF clip);
- `pipe*.glb` and `pipe-to-ground.glb`: a complete tileset;
- `items/iron-gear-wheel.glb`: an item for belts and inserters.

Plain Python, no Blender: the shapes, colours and pictures all come from the code below and from
nothing else, so the pack can be CC0. docs/MODEL-PACK-STANDARD.md section 1.4 lists what each file
is an example of.
"""

import argparse
import math
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)

import glb_write  # noqa: E402
from glb_write import Model, Part, cross, unit  # noqa: E402

OUT = os.path.join(REPO, "model-packs", "starter")

# ---------------------------------------------------------------------------------------------
# The pictures: one 256 x 256 sheet of 4 x 4 swatches at 64 pixels a tile. Every model carries the
# same three files, so the client keeps them in memory once (standard section 6.6).

SHEET, CELL, MARGIN, DENSITY = 256, 64, 4, 64.0
PIECE = (CELL - 2 * MARGIN) / DENSITY  # the most of a tile one swatch covers

# name: (cell, sRGB colour, roughness, metallic, pattern)
SWATCHES = {
    "paint": (0, (86, 112, 122), 0.55, 0.0, "panel"),
    "paint_plain": (1, (86, 112, 122), 0.55, 0.0, "grain"),
    "accent": (2, (214, 126, 44), 0.5, 0.0, "grain"),
    "steel": (3, (132, 134, 136), 0.42, 0.85, "brushed"),
    "dark": (4, (52, 55, 60), 0.6, 0.6, "grain"),
    "rust": (5, (118, 82, 60), 0.8, 0.2, "speckle"),
    "stone": (6, (142, 134, 120), 0.92, 0.0, "blocks"),
    "stone_dark": (7, (104, 97, 88), 0.95, 0.0, "speckle"),
    "brass": (8, (176, 140, 74), 0.35, 0.9, "brushed"),
    "soot": (9, (26, 24, 24), 0.95, 0.0, "speckle"),
    "fire": (10, (255, 132, 36), 0.9, 0.0, "embers"),
    "lamp": (11, (126, 232, 150), 0.3, 0.0, "grain"),
}
# The two that give light: the colour above is the light's, this one what is seen when the machine stands still.
COLD = {"fire": (46, 40, 38), "lamp": (34, 56, 42)}


def noise(x, y, seed=0):
    """0 to 1, the same everywhere: a hash of the pixel."""
    n = (x * 374761393 + y * 668265263 + seed * 362437) & 0xFFFFFFFF
    n = ((n ^ (n >> 13)) * 1274126177) & 0xFFFFFFFF
    return ((n ^ (n >> 16)) & 7) / 7.0  # eight steps, so the PNG stays small


def pattern(kind, x, y, seed):
    """(brightness, height) of a swatch's pixel; x and y inside its 56 pixel face."""
    n = noise(x // 2, y // 2, seed) - 0.5
    size = CELL - 2 * MARGIN
    if kind == "brushed":
        return 1.0 + 0.10 * (noise(x // 9, y, seed) - 0.5), 0.0
    if kind == "speckle":
        return 1.0 + 0.30 * n, 0.4 * n
    if kind == "panel":  # a seam round the plate and a rivet in each corner
        edge = min(x, y, size - 1 - x, size - 1 - y)
        cx, cy = min(x, size - 1 - x) - 7, min(y, size - 1 - y) - 7
        rivet = max(0.0, 1.0 - math.hypot(cx, cy) / 3.0)
        return (0.72 if edge < 1 else 1.0 + 0.06 * n + 0.12 * rivet), (-1.0 if edge < 1 else 1.2 * rivet)
    if kind == "blocks":  # courses of cut stone, every other one shifted by half
        row, along = y // 14, (x + (7 if (y // 14) % 2 else 0)) % 28
        joint = y % 14 < 1 or along < 1
        return (0.62 if joint else 1.0 + 0.16 * n + 0.10 * (noise(row, (x + 7 * (row % 2)) // 28, seed) - 0.5)), \
            (-1.0 if joint else 0.3 * n)
    if kind == "embers":
        return 0.55 + 0.6 * noise(x // 5, y // 5, seed), 0.0
    return 1.0 + 0.08 * n, 0.0


def sheets():
    """(base colour, occlusion-roughness-metallic, normal, emission) PNGs."""
    base = bytearray(b"\x80" * (SHEET * SHEET * 3))
    orm = bytearray(bytes((255, 200, 0)) * (SHEET * SHEET))
    normal = bytearray(bytes((128, 128, 255)) * (SHEET * SHEET))
    glow = bytearray(SHEET * SHEET * 3)
    size = CELL - 2 * MARGIN
    for name, (cell, colour, rough, metal, kind) in SWATCHES.items():
        left, top = (cell % 4) * CELL, (cell // 4) * CELL

        def at(px, py):  # the margin repeats the face's edge, so smaller mips don't bleed
            return min(max(px - MARGIN, 0), size - 1), min(max(py - MARGIN, 0), size - 1)

        for py in range(CELL):
            for px in range(CELL):
                x, y = at(px, py)
                light, height = pattern(kind, x, y, cell)
                right = pattern(kind, min(x + 1, size - 1), y, cell)[1]
                below = pattern(kind, x, min(y + 1, size - 1), cell)[1]
                nx, ny, nz = unit((height - right, below - height, 2.0))  # +Y towards the picture's top
                i = ((top + py) * SHEET + left + px) * 3
                base[i:i + 3] = bytes(min(255, max(0, round(c * light))) for c in COLD.get(name, colour))
                orm[i:i + 3] = bytes((round(255 * min(1.0, 1.0 + 0.35 * min(height, 0.0))),
                                      round(255 * min(1.0, rough + 0.12 * (1.0 - light))), round(255 * metal)))
                normal[i:i + 3] = bytes(round(127.5 + 127.5 * c) for c in (nx, ny, nz))
                if name in COLD:
                    glow[i:i + 3] = bytes(min(255, max(0, round(c * light))) for c in colour)
    return [glb_write.png(SHEET, SHEET, s) for s in (base, orm, normal, glow)]


# ---------------------------------------------------------------------------------------------
# Shapes. Everything has its origin at the footprint's centre on the ground; x east, y up, z south.

def quad(part, material, swatch, a, b, c, d):
    """A flat rectangle a (bottom left), b, c, d seen from outside, cut so the pictures keep their scale."""
    ab, ad = [b[k] - a[k] for k in range(3)], [d[k] - a[k] for k in range(3)]
    dc = [c[k] - d[k] for k in range(3)]
    wide, high = math.dist(a, b), math.dist(a, d)
    across, up = max(1, math.ceil(wide / PIECE - 1e-6)), max(1, math.ceil(high / PIECE - 1e-6))
    cell = SWATCHES[swatch][0]
    left, top = (cell % 4) * CELL + MARGIN, (cell // 4) * CELL + MARGIN
    w, h = min(wide / across, PIECE) * DENSITY, min(high / up, PIECE) * DENSITY
    uv = [(left / SHEET, (top + h) / SHEET), ((left + w) / SHEET, (top + h) / SHEET),
          ((left + w) / SHEET, top / SHEET), (left / SHEET, top / SHEET)]

    def at(i, j):
        s, t = i / across, j / up
        return tuple(a[k] + ab[k] * s + (ad[k] + (dc[k] - ab[k]) * s) * t for k in range(3))

    for i in range(across):
        for j in range(up):
            part.face(material, [at(i, j), at(i + 1, j), at(i + 1, j + 1), at(i, j + 1)], uv)


def box(part, material, swatch, lo, hi, bevel=0.03, bottom=False, faces="news", top=True):
    """A box with chamfered upright and top edges. `faces`: the sides drawn; the bottom only when asked."""
    (x0, y0, z0), (x1, y1, z1) = lo, hi
    b = min(bevel, (x1 - x0) / 3, (z1 - z0) / 3, (y1 - y0) / 2)
    ring = [(x0 + b, z1), (x1 - b, z1), (x1, z1 - b), (x1, z0 + b), (x1 - b, z0), (x0 + b, z0), (x0, z0 + b), (x0, z1 - b)]
    inner = [(min(max(x, x0 + b), x1 - b), min(max(z, z0 + b), z1 - b)) for x, z in ring]
    sides = {0: "s", 2: "e", 4: "n", 6: "w"}
    for i in range(8):
        if i in sides and sides[i] not in faces:
            continue
        (ax, az), (bx, bz) = ring[i], ring[(i + 1) % 8]
        quad(part, material, swatch, (ax, y0, az), (bx, y0, bz), (bx, y1 - b, bz), (ax, y1 - b, az))
        if top and b > 0:
            (cx, cz), (dx, dz) = inner[i], inner[(i + 1) % 8]
            if i in sides:
                quad(part, material, swatch, (ax, y1 - b, az), (bx, y1 - b, bz), (dx, y1, dz), (cx, y1, cz))
            else:
                flat(part, material, swatch, [(ax, y1 - b, az), (bx, y1 - b, bz), (cx, y1, cz)])
    if top:
        quad(part, material, swatch, (x0 + b, y1, z1 - b), (x1 - b, y1, z1 - b), (x1 - b, y1, z0 + b), (x0 + b, y1, z0 + b))
    if bottom:
        quad(part, material, swatch, (x0 + b, y0, z0 + b), (x1 - b, y0, z0 + b), (x1 - b, y0, z1 - b), (x0 + b, y0, z1 - b))


def flat(part, material, swatch, points):
    """A small polygon, its picture laid on straight along its first edge."""
    cell = SWATCHES[swatch][0]
    left, top = (cell % 4) * CELL + MARGIN, (cell // 4) * CELL + MARGIN
    n = unit(cross([points[1][k] - points[0][k] for k in range(3)], [points[2][k] - points[0][k] for k in range(3)]))
    u = unit([points[1][k] - points[0][k] for k in range(3)])
    v = cross(n, u)
    rows = [(sum((p[k] - points[0][k]) * u[k] for k in range(3)), sum((p[k] - points[0][k]) * v[k] for k in range(3)))
            for p in points]
    lo = [min(r[k] for r in rows) for k in (0, 1)]
    uv = [((left + min(r[0] - lo[0], PIECE) * DENSITY) / SHEET, (top + (PIECE - min(r[1] - lo[1], PIECE)) * DENSITY) / SHEET)
          for r in rows]
    part.face(material, points, uv)


AXES = {"y": ((1, 0, 0), (0, 1, 0), (0, 0, 1)), "z": ((1, 0, 0), (0, 0, 1), (0, -1, 0)), "x": ((0, 0, -1), (1, 0, 0), (0, -1, 0))}


def lathe(part, material, swatch, centre, profile, axis="y", sides=12, smooth=True):
    """A turned shape: `profile` is (radius, height along the axis), drawn from the outside in the order given."""
    ax, ay, az = AXES[axis]
    cell = SWATCHES[swatch][0]
    left, top = (cell % 4) * CELL + MARGIN, (cell // 4) * CELL + MARGIN

    def put(r, h, a):
        c, s = r * math.cos(a), r * math.sin(a)
        return tuple(centre[k] + ax[k] * c + ay[k] * h + az[k] * s for k in range(3))

    for (r0, h0), (r1, h1) in zip(profile, profile[1:]):
        long = math.hypot(r1 - r0, h1 - h0)
        if long < 1e-6:
            continue
        nr, nh = (h1 - h0) / long, -(r1 - r0) / long
        cuts = max(1, math.ceil(long / PIECE))
        for j in range(cuts):
            ra, rb = r0 + (r1 - r0) * j / cuts, r0 + (r1 - r0) * (j + 1) / cuts
            ha, hb = h0 + (h1 - h0) * j / cuts, h0 + (h1 - h0) * (j + 1) / cuts
            for i in range(sides):
                a0, a1 = math.tau * i / sides, math.tau * (i + 1) / sides
                mid = (a0 + a1) / 2
                corners = [(ra, ha, a0), (rb, hb, a0), (rb, hb, a1), (ra, ha, a1)]
                points = [put(*c) for c in corners]
                angles = [a0, a0, a1, a1] if smooth else [mid] * 4
                normals = [tuple(nr * (ax[k] * math.cos(a) + az[k] * math.sin(a)) + nh * ay[k] for k in range(3)) for a in angles]
                w = min(math.tau * max(ra, rb) / sides, PIECE) * DENSITY
                h = min(long / cuts, PIECE) * DENSITY
                uv = [(left / SHEET, (top + h) / SHEET), (left / SHEET, top / SHEET),
                      ((left + w) / SHEET, top / SHEET), ((left + w) / SHEET, (top + h) / SHEET)]
                keep = [k for k in range(4) if not (k == 3 and ra < 1e-6) and not (k == 2 and rb < 1e-6)]
                points, normals, uv = [points[k] for k in keep], [normals[k] for k in keep], [uv[k] for k in keep]
                seen = cross([points[1][k] - points[0][k] for k in range(3)], [points[2][k] - points[0][k] for k in range(3)])
                if sum(seen[k] * normals[0][k] for k in range(3)) < 0:
                    points, normals, uv = points[::-1], normals[::-1], uv[::-1]
                part.face(material, points, uv, normals)


def gear(part, material, swatch, centre, outer, inner, thick, teeth, bore=0.0):
    """A spur gear lying flat, its underside open to nothing: it sits on something."""
    cx, cy, cz = centre
    ring = []
    for t in range(teeth):
        for share, r in ((-0.27, inner), (-0.15, outer), (0.15, outer), (0.27, inner)):
            a = math.tau * (t + share) / teeth
            ring.append((cx + r * math.cos(a), cz - r * math.sin(a)))
    low, high = cy, cy + thick
    for (ax, az), (bx, bz) in zip(ring, ring[1:] + ring[:1]):
        flat(part, material, swatch, [(ax, low, az), (bx, low, bz), (bx, high, bz), (ax, high, az)])
        flat(part, material, swatch, [(cx, high, cz), (ax, high, az), (bx, high, bz)])
    if bore:
        lathe(part, material, "dark", (cx, high, cz), [(bore, 0.0), (bore, 0.02), (0.0, 0.02)], sides=10)


# ---------------------------------------------------------------------------------------------
# The models.

def materials(model, pictures, *names):
    base, orm, normal, glow = pictures
    model.samplers = [{"magFilter": 9729, "minFilter": 9987, "wrapS": 10497, "wrapT": 10497}]
    for name in names:
        pbr = {"baseColorTexture": {"index": model.image(base)}, "metallicRoughnessTexture": {"index": model.image(orm)}}
        entry = {"pbrMetallicRoughness": pbr, "normalTexture": {"index": model.image(normal)},
                 "occlusionTexture": {"index": model.image(orm)}}
        if name != "starter":  # these glow while the machine works
            entry.update(emissiveTexture={"index": model.image(glow)}, emissiveFactor=[1.0, 1.0, 1.0])
        model.materials[name] = entry


def stone_furnace(pictures):
    """2 x 2 tiles, standing still. The mouth faces south, open at the fire card's place (section 10.2)."""
    model = Model("Zenith tools/models/starter_pack.py")
    materials(model, pictures, "starter", "starter_fire")
    body = model.add(Part("furnace"))
    s = "starter"
    box(body, s, "stone_dark", (-0.96, 0.0, -0.96), (0.96, 0.16, 0.96), 0.04)
    # Two cheeks, a back and a lintel leave a real opening: a painted-on mouth would hide the fire.
    box(body, s, "stone", (-0.82, 0.16, -0.80), (-0.26, 1.0, 0.80), 0.04)
    box(body, s, "stone", (0.26, 0.16, -0.80), (0.82, 1.0, 0.80), 0.04)
    box(body, s, "stone", (-0.26, 0.16, -0.80), (0.26, 1.0, 0.30), 0.0, faces="n")
    box(body, s, "stone", (-0.26, 0.62, 0.30), (0.26, 1.0, 0.80), 0.0, faces="s", bottom=True)
    box(body, s, "stone_dark", (-0.72, 1.0, -0.70), (0.72, 1.14, 0.70), 0.05)
    box(body, s, "soot", (-0.26, 0.16, 0.28), (0.26, 0.20, 0.74), 0.0, faces="s")
    quad(body, s, "soot", (-0.26, 0.20, 0.30), (0.26, 0.20, 0.30), (0.26, 0.62, 0.30), (-0.26, 0.62, 0.30))
    for x in (-0.31, 0.31):  # the iron frame round the mouth
        box(body, s, "dark", (x - 0.05, 0.16, 0.80), (x + 0.05, 0.70, 0.86), 0.015)
    box(body, s, "dark", (-0.36, 0.62, 0.80), (0.36, 0.72, 0.87), 0.015, bottom=True)
    box(body, "starter_fire", "fire", (-0.20, 0.20, 0.34), (0.20, 0.30, 0.66), 0.05)
    # The chimney is the highest part and stands where the client's smoke rises (section 10.1).
    lathe(body, s, "rust", (0.0, 1.14, -0.25),
          [(0.24, 0.0), (0.21, 0.42), (0.26, 0.42), (0.26, 0.50), (0.17, 0.50), (0.17, 0.20), (0.0, 0.20)], sides=14)
    return model


def assembler(pictures):
    """3 x 3 tiles. Three ways to move a part: `anim_spin_gear`, `Press` (pack.json) and the clip `working`."""
    model = Model("Zenith tools/models/starter_pack.py")
    materials(model, pictures, "starter", "starter_lamp")
    s = "starter"
    body = model.add(Part("body"))
    box(body, s, "dark", (-1.42, 0.0, -1.42), (1.42, 0.14, 1.42), 0.04)
    box(body, s, "paint", (-1.25, 0.14, -1.25), (1.25, 0.92, 1.25), 0.06)
    box(body, s, "accent", (-1.28, 0.70, -1.28), (1.28, 0.78, 1.28), 0.02, bottom=True)
    box(body, s, "paint_plain", (-0.55, 0.14, 1.25), (0.55, 0.62, 1.34), 0.03)
    for x in (-0.36, 0.0, 0.36):  # work lamps on the south side
        lathe(body, "starter_lamp", "lamp", (x, 0.44, 1.34), [(0.06, 0.0), (0.05, 0.03), (0.0, 0.04)], axis="z", sides=8)
    for x in (-1.0, 1.0):
        for z in (-1.0, 1.0):
            lathe(body, s, "steel", (x, 0.92, z), [(0.10, 0.0), (0.10, 0.05), (0.0, 0.05)], sides=6, smooth=False)
    # The press's frame: two columns and a beam.
    for x in (0.28, 1.0):
        lathe(body, s, "steel", (x, 0.92, -0.62), [(0.05, 0.0), (0.05, 0.62), (0.0, 0.62)], sides=8)
    box(body, s, "paint_plain", (0.16, 1.48, -0.78), (1.12, 1.62, -0.46), 0.03, bottom=True)
    box(body, s, "dark", (0.36, 0.92, -0.82), (0.92, 0.99, -0.42), 0.02)

    # 1. A name the client knows. The node's origin is on the axle; it turns about its own Y.
    wheel = model.add(Part("anim_spin_gear", (-0.55, 0.94, -0.35)))
    gear(wheel, s, "brass", (0.0, 0.0, 0.0), 0.52, 0.42, 0.10, 14, bore=0.10)
    pinion = model.add(Part("Pinion", (-0.55, 0.94, 0.42)))
    # 2. Names of your own, bound to a motion in pack.json: the pinion turns the other way at 14/6
    #    of the speed, and the press head goes down and back.
    gear(pinion, s, "steel", (0.0, 0.0, 0.0), 0.255, 0.15, 0.10, 6, bore=0.05)
    press = model.add(Part("Press", (0.64, 1.30, -0.62)))
    box(press, s, "steel", (-0.20, 0.0, -0.13), (0.20, 0.12, 0.13), 0.02, bottom=True)
    lathe(press, s, "steel", (0.0, 0.12, 0.0), [(0.07, 0.0), (0.07, 0.24), (0.0, 0.24)], sides=10)

    # 3. A glTF clip: any node the action moves. The loop ends where it began.
    arm = model.add(Part("Arm", (0.62, 0.92, 0.55)))
    lathe(arm, s, "accent", (0.0, 0.0, 0.0), [(0.20, 0.0), (0.20, 0.10), (0.12, 0.14), (0.12, 0.34), (0.0, 0.34)], sides=12)
    box(arm, s, "paint_plain", (-0.07, 0.34, -0.62), (0.07, 0.46, 0.10), 0.02, bottom=True)
    box(arm, s, "dark", (-0.05, 0.18, -0.62), (0.05, 0.34, -0.52), 0.01, bottom=True)
    keys, turns = [], []
    for k, degrees in ((0.0, 0.0), (0.8, 0.0), (1.4, 70.0), (2.2, 70.0), (2.8, 0.0), (3.2, 0.0)):
        half = math.radians(degrees) / 2
        keys.append(k)
        turns.append((0.0, math.sin(half), 0.0, math.cos(half)))
    model.animations = [{"name": "working", "tracks": [("Arm", "rotation", keys, turns)]}]
    return model


PIPE_Y, PIPE_R, PIPE_IN, FLANGE = 0.25, 0.17, 0.13, 0.21
NORTH, EAST, SOUTH, WEST = 1, 2, 4, 8
PIPES = {  # Factorio's names: `up` is north
    "straight-vertical-single": 0, "ending-up": NORTH, "ending-right": EAST, "corner-up-right": NORTH | EAST,
    "ending-down": SOUTH, "straight-vertical": NORTH | SOUTH, "corner-down-right": EAST | SOUTH,
    "t-right": NORTH | EAST | SOUTH, "ending-left": WEST, "corner-up-left": NORTH | WEST,
    "straight-horizontal": EAST | WEST, "t-up": NORTH | EAST | WEST, "corner-down-left": SOUTH | WEST,
    "t-left": NORTH | SOUTH | WEST, "t-down": EAST | SOUTH | WEST, "cross": 15,
}
ARMS = {NORTH: ("z", -1), SOUTH: ("z", 1), EAST: ("x", 1), WEST: ("x", -1)}


def arm(part, side, start):
    """An open half pipe from `start` to the tile's edge, a flange at its end; inside and outside are both modelled."""
    axis, sign = ARMS[side]
    outline = [(PIPE_R, start), (PIPE_R, 0.42), (FLANGE, 0.42), (FLANGE, 0.5), (PIPE_IN, 0.5), (PIPE_IN, start)]
    if sign < 0:  # turned round: the same outline read the other way
        outline = [(r, -h) for r, h in outline][::-1]
    lathe(part, "starter", "steel", (0.0, PIPE_Y, 0.0), outline, axis=axis, sides=12)


def pipe(pictures, mask):
    model = Model("Zenith tools/models/starter_pack.py")
    materials(model, pictures, "starter")
    part = model.add(Part("pipe"))
    if mask in (NORTH | SOUTH, EAST | WEST):
        axis = "z" if mask & NORTH else "x"
        lathe(part, "starter", "steel", (0.0, PIPE_Y, 0.0), [
            (PIPE_IN, 0.5), (PIPE_IN, -0.5)], axis=axis, sides=12)
        lathe(part, "starter", "steel", (0.0, PIPE_Y, 0.0), [
            (PIPE_IN, -0.5), (FLANGE, -0.5), (FLANGE, -0.42), (PIPE_R, -0.42), (PIPE_R, 0.42), (FLANGE, 0.42),
            (FLANGE, 0.5), (PIPE_IN, 0.5)], axis=axis, sides=12)
        return model
    if mask == 0:  # nothing beside it: a short closed length
        lathe(part, "starter", "steel", (0.0, PIPE_Y, 0.0), [
            (0.0, -0.36), (FLANGE, -0.36), (FLANGE, -0.28), (PIPE_R, -0.28), (PIPE_R, 0.28), (FLANGE, 0.28),
            (FLANGE, 0.36), (0.0, 0.36)], axis="z", sides=12)
        return model
    hub = 0.20
    box(part, "starter", "accent", (-hub, PIPE_Y - hub, -hub), (hub, PIPE_Y + hub, hub), 0.05, bottom=True)
    for side in ARMS:
        if mask & side:
            arm(part, side, hub)
    return model


def pipe_to_ground(pictures):
    """One model, facing north: the open end is north, the hood goes down to the south. The client turns it."""
    model = Model("Zenith tools/models/starter_pack.py")
    materials(model, pictures, "starter")
    part = model.add(Part("pipe-to-ground"))
    arm(part, NORTH, 0.06)
    box(part, "starter", "accent", (-0.24, 0.0, -0.06), (0.24, 0.50, 0.42), 0.06)
    box(part, "starter", "dark", (-0.32, 0.0, -0.14), (0.32, 0.06, 0.48), 0.02)
    return model


def gear_item(pictures):
    """An item: one mesh, its middle on the origin, lying on the ground."""
    model = Model("Zenith tools/models/starter_pack.py")
    materials(model, pictures, "starter")
    part = model.add(Part("iron-gear-wheel"))
    gear(part, "starter", "steel", (0.0, 0.0, 0.0), 0.15, 0.115, 0.05, 8, bore=0.045)
    return model


def models():
    """File name without `.glb` -> Model."""
    pictures = sheets()
    out = {"stone-furnace": stone_furnace(pictures), "assembling-machine-1": assembler(pictures),
           "pipe": pipe(pictures, NORTH | SOUTH), "pipe-to-ground": pipe_to_ground(pictures),
           "items/iron-gear-wheel": gear_item(pictures)}
    for shape, mask in PIPES.items():
        out["pipe-" + shape] = pipe(pictures, mask)
    return out


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", default=OUT)
    a = ap.parse_args(argv)
    os.makedirs(os.path.join(a.out, "items"), exist_ok=True)
    total = 0
    for name, model in models().items():
        path = os.path.join(a.out, *name.split("/")) + ".glb"
        model.save(path)
        total += os.path.getsize(path)
        print("%-32s %5d triangles" % (name, model.triangles()))
    print("%d KB in all" % (total // 1024))
    return 0


if __name__ == "__main__":
    sys.exit(main())
