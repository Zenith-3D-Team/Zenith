#!/usr/bin/env python3
"""Cozy's items made by hand, from cozy_kit's parts: the plain ones that ride belts by the thousand (ores, plates,
gears, circuits, flasks). They lie on y 0, about a quarter tile wide. The commonest stay near 100 triangles, none
passes 500. cozy_item_looks repaints the rest."""

import math

import numpy as np

import build_cozy_pack as pack
import cozy_asteroids
import cozy_kit as kit
import cozy_ores
from cozy_item_looks import source_of
from cozy_kit import Kit, Node
from cozy_rocks import crystal, fit

kit.PALETTE.update({
    "gear_iron": ("#A9B6C2", 0.66, 0.10), "gear_iron_light": ("#C6D0D8", 0.64, 0.10),
    "flask_glass": ("#DDEBEC", 0.30, 0.00), "flask_glint": ("#FFFFFF", 0.30, 0.00), "flask_steel": ("#B7C3CE", 0.60, 0.06),
    "plate_copper": ("#E08A5A", 0.66, 0.06), "plate_copper_light": ("#F3AE80", 0.62, 0.06), "plate_steel": ("#93A0AC", 0.64, 0.08), "plate_steel_light": ("#B9C4CD", 0.60, 0.08),
    "brick": ("#C9BBA6", 0.90, 0.00), "brick_light": ("#E0D5C2", 0.90, 0.00), "brick_dark": ("#9C8E7D", 0.92, 0.00),
    "gem_ice": ("#A6DBEE", 0.50, 0.00), "gem_ice_light": ("#E3F6FB", 0.46, 0.00), "gem_ice_dark": ("#6FB2D3", 0.56, 0.00),
    "gem_lithium": ("#C6E0D8", 0.60, 0.00), "gem_lithium_light": ("#EFFAF4", 0.56, 0.00), "gem_lithium_dark": ("#8FB9AF", 0.66, 0.00),
    "gem_holmium": ("#DB7CB0", 0.62, 0.00), "gem_holmium_light": ("#F5B4D4", 0.58, 0.00), "gem_holmium_dark": ("#9C4C7E", 0.68, 0.00),
    "gem_sulfur": ("#F0D04E", 0.76, 0.00), "gem_sulfur_light": ("#FBEB95", 0.72, 0.00), "gem_sulfur_dark": ("#C79A33", 0.80, 0.00),
    "gem_biosulfur": ("#C9CF50", 0.76, 0.00), "gem_biosulfur_light": ("#E8EC94", 0.72, 0.00), "gem_biosulfur_dark": ("#8C9438", 0.80, 0.00),
    "gem_carbon": ("#5B6270", 0.66, 0.02), "gem_carbon_light": ("#8A93A3", 0.60, 0.02), "gem_carbon_dark": ("#3F4551", 0.74, 0.02),
    "gem_uranium": ("#6DA24E", 0.72, 0.00), "gem_uranium_light": ("#94C46C", 0.68, 0.00), "gem_uranium_dark": ("#4B7440", 0.76, 0.00),
})


def _glow_of(item, **names):
    """Takes glowing materials over from the shipped model (name and glow don't change), in the plain colours given."""
    doc, _blob = pack.read_glb(source_of(item))
    for m in doc["materials"]:
        if m["name"] in names:
            kit.PALETTE[m["name"]] = (names[m["name"]], 0.45, 0.0)
            kit.EMISSIVE[m["name"]] = [*m["emissiveFactor"], m.get("extensions", {}).get("KHR_materials_emissive_strength", {}).get("emissiveStrength", 1.0)]


def _gear():
    k = Kit()
    k.prism(0, 0.0, 0, kit.gear_outline(0.13, 9, 0.24, land=0.36), 0.032, "gear_iron", b=0.006, hole=0.060)
    k.lathe(0, 0.032, 0, [(0.070, 0.0), (0.066, 0.011), (0.050, 0.011), (0.046, -0.026)], "gear_iron_light", n=11, top=False, foot=1.0)
    return k


def _plate(mat, light, high=0.035):
    """A plate with a pressed field and a rolled edge."""
    k = Kit()
    k.box(0, 0, 0, 0.27, high * 0.80, 0.21, mat, b=0.010)
    k.box(0, high * 0.80, 0, 0.19, high * 0.20, 0.13, light, b=0.004, foot=1.0)
    for x in (-0.112, 0.112):
        for z in (-0.082, 0.082):
            k.bolt(x, z, 0.0085, light, h=0.005, y=high * 0.80, n=4)
    return k


def _steel(mat="plate_steel", light="plate_steel_light"):
    """A girder: two flanges and the web between them."""
    k = Kit()
    for z in (-0.086, 0.086):
        k.box(0, 0, z, 0.30, 0.088, 0.044, light, b=0.009)
    k.box(0, 0.018, 0, 0.292, 0.036, 0.140, mat, b=0.0)
    for x in (-0.10, 0.0, 0.10):
        k.bolt(x, 0.0, 0.014, light, h=0.008, y=0.054, n=6)
    return k


def _plastic():
    k = Kit()
    for i, z in enumerate((-0.034, 0.034)):
        k.box((-0.006, 0.006)[i], 0, z, 0.238, 0.062, 0.058, ("item_white", "flask_glint")[i], b=0.012)
        for x in (-0.05, 0.05):
            k.box(x + (-0.006, 0.006)[i], 0.0, z, 0.010, 0.0645, 0.0605, "item_grey_light", b=0.0, foot=1.0)
    return k


def _brick():
    k = Kit()
    k.box(0, 0, 0, 0.24, 0.084, 0.15, "brick", b=0.012)
    k.box(0, 0.084, 0, 0.150, 0.004, 0.068, "brick_dark", b=0.0, foot=1.0)
    k.box(0, 0.085, 0, 0.128, 0.005, 0.048, "brick_light", b=0.0, foot=1.0)
    return k


def _circuit(board, light, chips):
    """A board with gold tracks and pins; the better ones carry more and bigger chips."""
    k = Kit()
    k.box(0, 0.006, 0, 0.262, 0.018, 0.212, board, b=0.005)
    y = 0.0245
    for x0, z0, x1, z1 in ((-0.115, -0.078, 0.06, -0.078), (-0.115, -0.045, -0.03, -0.045), (0.02, 0.078, 0.115, 0.078), (0.05, 0.045, 0.115, 0.045)):
        k.flat([((x0, y, z0 - 0.006), (x0, y, z1 + 0.006), (x1, y, z1 + 0.006)), ((x0, y, z0 - 0.006), (x1, y, z1 + 0.006), (x1, y, z1 - 0.006))], "item_gold", 0.95)
    for x, z, w, d, h, mat in chips:
        k.box(x, 0.024, z, w, h, d, mat, b=0.0 if w < 0.05 else 0.004, foot=1.0)
        if w > 0.05:  # its legs
            for s in (-1, 1):
                k.box(x, 0.024, z + s * (d * 0.5 + 0.004), w * 0.8, 0.007, 0.010, "flask_steel", b=0.0, foot=1.0)
    for x, z, r, mat in ((0.095, -0.062, 0.021, light), (-0.095, 0.066, 0.021, "item_grey_light")):
        k.cyl(x, 0.024, z, r, 0.030, mat, b=0.005, n=7, foot=1.0)
    return k


def _engine():
    """Three cylinders in a row on a crankcase, a flywheel at its end."""
    k = Kit()
    k.box(-0.012, 0.0, 0, 0.205, 0.062, 0.130, "item_grey_dark", b=0.010)
    k.box(-0.012, 0.062, 0, 0.180, 0.022, 0.100, "item_sand", b=0.006)
    for x in (-0.076, -0.012, 0.052):
        k.cyl(x, 0.084, 0, 0.026, 0.036, "item_grey_light", b=0.0, n=8, top=False, foot=1.0)
        k.box(x, 0.118, 0, 0.056, 0.020, 0.080, "item_tan", b=0.005, foot=1.0)
    with k.at(0.090, 0.055, 0, rz=-math.pi * 0.5):
        k.lathe(0, 0, 0, [(0.050, 0.0), (0.050, 0.030), (0.036, 0.034), (0.020, 0.034), (0.018, 0.044)], "item_orange", n=11, crease=40.0, foot=1.0)
    with k.at(-0.114, 0.055, 0, rz=math.pi * 0.5):
        k.cyl(0, 0, 0, 0.024, 0.020, "item_grey_light", b=0.0, n=8, foot=1.0)
    return k


def _magazine(body, light, tip):
    """A bent box of rounds, the first three showing at its mouth."""
    k = Kit()
    a = np.linspace(-0.42, 0.42, 5)
    rows = [np.stack([np.sin(a) * r, np.full(5, 0.0), -np.cos(a) * r + 0.225], axis=1) for r in (0.175, 0.292)]
    for lift, thick, inset, mat in ((0.0, 0.050, 0.0, body), (0.050, 0.004, 0.012, light)):
        rings = []
        for y, s in (((lift, 1.0), (lift + thick - 0.007, 1.0), (lift + thick, 0.93)) if mat == body else ((lift, 1.0), (lift + thick, 0.98))):
            outline = np.concatenate([rows[1] * [1, 1, 1], rows[0][::-1]])
            mid = outline.mean(axis=0)
            p = mid + (outline - mid) * s * (1.0 - inset * 14)
            p[:, 1] = y
            rings.append(p)
        k.loft(rings, mat, crease=30.0, foot=0.9)
    for i in range(3):  # brass rounds with their tips out
        x, z = 0.108 + 0.006 * i, -0.020 + 0.030 * i
        with k.at(x - 0.004, 0.026, z - 0.010, rz=-math.pi * 0.5, ry=-0.35):
            k.lathe(0, 0, 0, [(0.012, 0.0), (0.012, 0.022), (0.002, 0.044)], tip if i != 1 else "item_gold", n=6, top=False, foot=1.0)
    return fit(k, (-0.124, 0.0, -0.082), (0.124, 0.054, 0.082))


def _grenade():
    k = Kit()
    k.lathe(0, 0, 0, [(0.040, 0.0), (0.066, 0.026), (0.074, 0.056), (0.064, 0.088), (0.040, 0.108)], "item_olive", n=10, crease=60.0)
    for y, r in ((0.040, 0.0725), (0.072, 0.0715)):
        k.ring(0, y, 0, r, 0.005, "item_green_dark", n=10, m=3)
    k.cyl(0, 0.106, 0, 0.026, 0.024, "item_grey_light", b=0.004, n=8, foot=1.0)
    k.tube([(0.0, 0.132, 0.0), (0.046, 0.134, 0.0), (0.084, 0.100, 0.0), (0.086, 0.062, 0.0)], 0.0085, "item_grey", n=5)
    k.ring(-0.034, 0.122, 0.0, 0.019, 0.0045, "item_gold", n=9, m=3, rx=math.pi * 0.5)
    return k


def _rocket(body, nose):
    k = Kit()
    with k.at(-0.120, 0.045, 0, rz=-math.pi * 0.5):
        k.lathe(0, 0, 0, [(0.020, 0.0), (0.028, 0.014), (0.031, 0.030), (0.031, 0.150)], body, n=9, top=False, crease=50.0, foot=1.0)
        k.lathe(0, 0.150, 0, [(0.036, 0.0), (0.036, 0.012), (0.030, 0.045), (0.016, 0.080), (0.004, 0.096)], nose, n=9, crease=60.0, foot=1.0)
        k.ring(0, 0.060, 0, 0.031, 0.005, nose, n=9, m=3)
        for i in range(4):
            a = math.pi * (0.25 + 0.5 * i)
            with k.at(math.cos(a) * 0.030, 0.022, math.sin(a) * 0.030, ry=-a):
                k.box(0.012, -0.020, 0, 0.034, 0.048, 0.007, "item_grey", b=0.0, foot=1.0)
    return k


def _canister():
    """A fuel bottle lying down, a brass valve on its neck."""
    k = Kit()
    with k.at(-0.112, 0.060, 0, rz=-math.pi * 0.5):
        k.lathe(0, 0, 0, [(0.046, 0.0), (0.058, 0.012), (0.058, 0.150), (0.044, 0.172), (0.022, 0.180)], "item_red", n=11, crease=45.0, foot=1.0, bot=True)
        for y in (0.030, 0.128):
            k.ring(0, y, 0, 0.058, 0.0045, "item_grey_light", n=11, m=3)
        k.cyl(0, 0.176, 0, 0.018, 0.028, "item_gold", b=0.0, n=7, foot=1.0)
        k.box(0, 0.200, 0, 0.050, 0.014, 0.018, "item_gold", b=0.0, foot=1.0)
        k.lathe(0, 0.052, 0, [(0.0592, 0.0), (0.0592, 0.054)], "item_yellow", n=11, top=False, foot=1.0)
    return k


def _shells(hull):
    k = Kit()
    for i, (x, z) in enumerate(((-0.095, -0.048), (-0.085, 0.048))):
        with k.at(x, 0.047, z, rz=-math.pi * 0.5, rx=0.0):
            k.lathe(0, 0, 0, [(0.046, 0.0), (0.046, 0.010), (0.041, 0.012), (0.041, 0.056)], "item_gold", n=9, top=False, crease=40.0, foot=1.0, bot=True)
            k.lathe(0, 0.056, 0, [(0.0425, 0.0), (0.0425, 0.112), (0.034, 0.122), (0.014, 0.116)], hull, n=9, crease=40.0, foot=1.0)
    return k


def _cable():
    """A hank of wire: coils lying on one another, tied twice, one end loose."""
    k = Kit()
    for y, r, t, mat in ((0.012, 0.106, 0.014, "plate_copper"), (0.030, 0.090, 0.013, "plate_copper_light"), (0.012, 0.074, 0.013, "plate_copper")):
        k.ring(0, y, 0, r, t, mat, n=13, m=3)
    for a in (0.5, 0.5 + math.pi):
        with k.at(math.cos(a) * 0.092, 0.0, math.sin(a) * 0.092, ry=-a):
            k.box(0, 0, 0, 0.064, 0.050, 0.022, "item_brown", b=0.0)
    k.tube([(0.10, 0.012, 0.03), (0.127, 0.010, 0.075), (0.110, 0.009, 0.118)], 0.007, "plate_copper_light", n=4)
    return k


def _sticks():
    k = Kit()
    for i, (y, turn, mat) in enumerate(((0.012, 0.50, "gear_iron"), (0.035, -0.42, "gear_iron_light"))):
        with k.at(0, y, 0, ry=turn):
            with k.at(-0.128, 0, 0, rz=-math.pi * 0.5):
                k.lathe(0, 0, 0, [(0.008, 0.0), (0.0125, 0.006), (0.0125, 0.250), (0.008, 0.256)], mat, n=7, crease=30.0, foot=1.0, bot=True)
    return k


def _wood():
    """Three logs, their cut ends pale with a ring."""
    k = Kit()
    for x, y, r, turn in ((-0.052, 0.045, 0.047, 0.04), (0.052, 0.045, 0.046, -0.05), (0.0, 0.114, 0.043, 0.02)):
        with k.at(x, y, 0, ry=turn):
            with k.at(0, 0, 0.124, rx=-math.pi * 0.5):
                k.lathe(0, 0, 0, [(r * 0.92, 0.0), (r, 0.010), (r, 0.238), (r * 0.92, 0.248)], "item_brown", n=8, top=False, crease=70.0, foot=1.0)
                for h, s in ((0.248, 1), (0.0, -1)):
                    with k.at(0, h, 0, rx=0.0 if s > 0 else math.pi):
                        k.lathe(0, 0, 0, [(r * 0.92, 0.0), (r * 0.55, 0.002)], "item_sand", n=8, foot=1.0)
    k.cyl(-0.085, 0.066, -0.02, 0.015, 0.030, "item_brown", b=0.0, n=6, rz=0.7, foot=1.0)
    return k


def _gems(mat, seed, tall=0.80, glow=None):
    """One big gem and two chips; `glow`: the colour of a small crystal between them that glows."""
    k = Kit()
    cozy_ores._gem(k, mat, 0.008, 0.0, 0.072, tall, seed)
    cozy_ores._gem(k, mat + "_dark", -0.066, 0.030, 0.036, tall, seed + 1, bevel=0.0)
    cozy_ores._gem(k, mat + "_light", 0.050, 0.056, 0.034, tall, seed + 2, bevel=0.0)
    if glow:
        crystal(k, (-0.022, 0.0, 0.062), (-0.25, 1.0, 0.45), 0.017, 0.050, glow, n=5, point=0.45)
    return fit(k, (-0.100, 0.0, -0.080), (0.100, 0.085, 0.085))


def _uranium_metal(item):
    """Refined uranium: three crystals grown together."""
    if item == "uranium-235":
        _glow_of(item, dark="#3C8A3E", hi="#B2E86C", main="#66B848")
    main, light, dark = ("main", "hi", "dark") if item == "uranium-235" else ("item_green", "item_lime", "item_green_dark")
    k = Kit()
    cozy_ores._gem(k, main, 0.0, 0.0, 0.066, 0.7, 5)
    for p, way, r, h, mat in (((-0.04, 0.0, 0.0), (-0.5, 1.0, 0.1), 0.026, 0.10, dark), ((0.03, 0.0, 0.0), (0.45, 1.0, -0.1), 0.028, 0.11, light), ((0.0, 0.0, 0.03), (0.0, 0.8, 0.8), 0.024, 0.09, main)):
        crystal(k, p, way, r, h, mat, n=6, point=0.4)
    return fit(k, (-0.105, 0.0, -0.073), (0.105, 0.117, 0.073))


def _biter_egg():
    """A leathery egg on its side, ribbed, its pale end to the south."""
    k = Kit()
    k.ball(0, 0.095, -0.004, 0.092, 0.124, 0.092, "item_orange_dark", n=12, rows=7, turn=(math.pi * 0.5, 0.0, 0.0))
    for z, r in ((-0.055, 0.088), (0.0, 0.0975), (0.052, 0.0895)):
        k.ring(0, 0.095, z - 0.004, r, 0.0075, "item_orange", n=12, m=3, rx=math.pi * 0.5)
    with k.at(0, 0.095, 0.088, rx=math.pi * 0.5):
        k.lathe(0, 0, 0, [(0.066, 0.0), (0.058, 0.018), (0.026, 0.036)], "item_sand", n=12, foot=1.0)
    return fit(k, (-0.095, 0.0, -0.122), (0.095, 0.190, 0.122))


def _yumako_seeds():
    k = Kit()
    for x, z, turn in ((-0.075, -0.080, 0.3), (0.065, -0.070, -0.7), (-0.005, 0.005, 0.9), (-0.085, 0.080, -0.5), (0.078, 0.075, 0.2)):
        with k.at(x, 0.026, z, ry=turn):
            k.ball(0, 0, 0, 0.024, 0.046, 0.024, "item_red_dark", n=7, rows=5, turn=(math.pi * 0.5, 0.0, 0.0))
            k.ring(0, 0, 0, 0.0245, 0.007, "item_coral", n=7, m=3, rx=math.pi * 0.5)
    return k


def _chunk(kind):
    k = cozy_asteroids.build(kind, "chunk")
    return fit(k, (-0.104, 0.0, -0.110), (0.104, 0.120, 0.110))


CONE = ((0.078, 0.0), (0.094, 0.010), (0.098, 0.026), (0.070, 0.088))
ROUND = ((0.046, 0.0), (0.082, 0.022), (0.096, 0.062), (0.084, 0.102))


def _flask(liquid, light, round_=False, stopper="cork", sign=None):
    """A science pack: liquid in a flask, pale glass above it, a stopper, and a paper label."""
    k, n = Kit(), 12
    body = ROUND if round_ else CONE
    r, y = body[-1]
    k.lathe(0, 0, 0, body, liquid, n=n, top=False, crease=70.0, foot=0.82)
    k.lathe(0, y, 0, [(r, 0.0), (0.041, 0.128 - y), (0.036, 0.170 - y)], "flask_glass", n=n, top=False, crease=70.0, foot=1.0)
    k.lathe(0, 0.168, 0, [(0.036, 0.0), (0.046, 0.004), (0.045, 0.015)], "flask_glint", n=n, foot=1.0)
    k.cyl(0, 0.182, 0, 0.030, 0.026, stopper, r2=0.034, b=0.006, n=8, foot=1.0)
    y0, y1 = (0.060, 0.099) if round_ else (0.030, 0.072)
    at = lambda h: np.interp(h, [q[1] for q in body], [q[0] for q in body])
    for a0, a1, mat, out in ((58, 122, "cream", 0.0028), (20, 32, light, 0.0028)):
        a, rows = np.radians(np.linspace(a0, a1, 4 if mat == "cream" else 2)), []
        for h in (y0, (y0 + y1) * 0.5, y1):
            q = (at(h) + out) / (math.cos(math.radians(8)) if mat == "cream" else 1.0)
            rows.append([(math.cos(b) * q, h, math.sin(b) * q) for b in a])
        k.flat([t for u, v in zip(rows, rows[1:]) for i in range(len(a) - 1) for t in ((u[i], v[i], v[i + 1]), (u[i], v[i + 1], u[i + 1]))], mat, 0.95)
    with k.side("s", 0, (y0 + y1) * 0.5, at((y0 + y1) * 0.5) + 0.0065):
        k.prism(0, 0.0, 0, kit.gear_outline(0.013, 6, 0.28), 0.003, sign or liquid, rx=-0.29 if round_ else -0.42, foot=1.0)
    return k


def _science(name):
    """The flasks whose liquid glows as shipped keep that liquid."""
    look = SCIENCE[name]
    if name in LIQUIDS:
        _glow_of(name + "-science-pack", liquid=LIQUIDS[name])
    return _flask(look[0], look[1], *look[2:])


kit.PALETTE.update({
    "science_red": ("#DB4A40", 0.45, 0.00), "science_red_light": ("#F28A72", 0.45, 0.00), "science_green": ("#5DB552", 0.45, 0.00), "science_green_light": ("#A5DE8C", 0.45, 0.00),
    "science_grey": ("#6E7285", 0.45, 0.00), "science_grey_light": ("#A8ACBE", 0.45, 0.00), "science_blue": ("#45A9D0", 0.45, 0.00), "science_blue_light": ("#9CDCEF", 0.45, 0.00),
})
LIQUIDS = {"production": "#8F63C6", "utility": "#E9B93C", "space": "#D9DEE6", "agricultural": "#A9C84A", "metallurgic": "#E8813A", "electromagnetic": "#D560AE", "cryogenic": "#5B7BDD", "promethium": "#3E4A86"}
SCIENCE = {  # liquid, glint on the glass, round?, stopper, the label's sign
    "automation": ("science_red", "science_red_light"), "logistic": ("science_green", "science_green_light"), "military": ("science_grey", "science_grey_light", False, "item_grey_dark"),
    "chemical": ("science_blue", "science_blue_light"), "production": ("liquid", "flask_glint", False, "item_violet_dark", "item_violet"), "utility": ("liquid", "flask_glint", False, "item_gold_dark", "item_gold"),
    "space": ("liquid", "flask_glint", False, "flask_steel", "item_grey"), "agricultural": ("liquid", "flask_glint", True, "item_olive", "item_green"), "metallurgic": ("liquid", "flask_glint", True, "item_orange_dark", "item_orange"),
    "electromagnetic": ("liquid", "flask_glint", True, "item_magenta", "item_pink"), "cryogenic": ("liquid", "flask_glint", True, "item_blue_dark", "item_blue"), "promethium": ("liquid", "flask_glint", True, "item_violet_dark", "item_blue_dark"),
}
GEMS = {"coal": "ore_coal", "copper-ore": "ore_orange", "iron-ore": "ore_blue", "stone": "ore_sand", "sulfur": "gem_sulfur", "uranium-ore": "gem_uranium", "tungsten-ore": "ore_violet", "calcite": "ore_chalk",
        "ice": "gem_ice", "carbon": "gem_carbon", "lithium": "gem_lithium", "holmium-ore": "gem_holmium", "biosulfur": "gem_biosulfur"}
NUMBERED = ("coal", "copper-ore", "iron-ore", "stone", "sulfur", "uranium-ore")  # these come as -1 to -3 too


def _gem_item(name):
    kind, number = (name[:-2], int(name[-1])) if name[-2:] in ("-1", "-2", "-3") else (name, 0)
    if kind == "uranium-ore":
        _glow_of(kind, uranium_glow="#9BDD68")
    return _gems(GEMS[kind], sorted(GEMS).index(kind) * 10 + number * 3 + 400, glow="uranium_glow" if kind == "uranium-ore" else None)


BIG, SMALL = (0.10, 0.10, 0.026), (0.030, 0.045, 0.016)  # chips: width, depth, height
ITEMS = {
    "iron-gear-wheel": _gear, "iron-plate": lambda: _plate("gear_iron", "gear_iron_light"), "copper-plate": lambda: _plate("plate_copper", "plate_copper_light"),
    "steel-plate": _steel, "plastic-bar": _plastic, "stone-brick": _brick,
    "electronic-circuit": lambda: _circuit("item_green", "item_orange", [(-0.045, 0.030, 0.075, 0.060, 0.022, "item_black"), (0.055, 0.0, 0.040, 0.018, 0.014, "item_sand")]),
    "advanced-circuit": lambda: _circuit("item_red", "item_blue", [(-0.055, 0.030, 0.080, 0.058, 0.022, "item_black"), (0.045, 0.004, 0.070, 0.044, 0.020, "item_black"), (0.0, -0.058, 0.040, 0.016, 0.014, "item_sand")]),
    "processing-unit": lambda: _circuit("item_blue", "item_gold", [(0.0, 0.010, 0.120, 0.100, 0.022, "item_black"), (0.0, 0.010, 0.060, 0.050, 0.028, "flask_steel")]),
    "engine-unit": _engine, "firearm-magazine": lambda: _magazine("item_grey_dark", "item_gold", "item_gold"), "piercing-rounds-magazine": lambda: _magazine("item_red_dark", "item_red", "item_red"),
    "uranium-rounds-magazine": lambda: _magazine("item_green_dark", "item_green", "item_lime"), "grenade": _grenade, "rocket": lambda: _rocket("item_tan", "item_gold"),
    "explosive-rocket": lambda: _rocket("item_grey_dark", "item_red"), "flamethrower-ammo": _canister, "shotgun-shell": lambda: _shells("item_red"), "piercing-shotgun-shell": lambda: _shells("item_teal_dark"),
    "biter-egg": _biter_egg, "yumako-seed": _yumako_seeds, "copper-cable": _cable, "iron-stick": _sticks, "wood": _wood, "uranium-235": lambda: _uranium_metal("uranium-235"), "uranium-238": lambda: _uranium_metal("uranium-238"),
    **{f"{kind}-asteroid-chunk": lambda kind=kind: _chunk(kind) for kind in cozy_asteroids.BUILD},
    **{f"{name}-science-pack": lambda name=name: _science(name) for name in SCIENCE},
    **{name: lambda name=name: _gem_item(name) for name in (*GEMS, *(f"{kind}-{i}" for kind in NUMBERED for i in (1, 2, 3)))},
}


def models():
    """{model name: a function that writes it to a path and returns its triangles}"""
    return {"items/" + name: lambda path, name=name, make=make: kit.save(path, [Node(name, make())]) for name, make in ITEMS.items()}
