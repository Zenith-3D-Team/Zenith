"""Batch 008 — Circuits & Signals generators for the Foundry pack.

Builds 5 Factorio 2.1 HR-matched models in Z-up tile space (+X east, +Y north, +Z up):
  - arithmetic-combinator (1x2, slate-blue chassis, dual front terminal pods, top pin matrix & R/G wires)
  - decider-combinator    (1x2, weathered ochre chassis, taller comparator housing, top matrix & R/G wires)
  - constant-combinator   (1x1, weathered crimson chassis, corrugated ochre flex hose, R/G rear posts)
  - small-lamp            (1x1, ribbed cast-steel pedestal, frosted rounded-square glass dome & side terminal)
  - programmable-speaker  (1x1, riveted olive-steel drum base, tall steel mast, 3 flared radial horns)
"""
import math
from math import cos, pi, radians, sin, sqrt, tau
from pathlib import Path

from forge import Model, O, X, Y, Z, add, cross, dot, mul, sub, unit
from mechanisms import curved_pipe
from power_grid import _bellows_hose


ROOT = Path(__file__).resolve().parents[2]
PACK = ROOT / "model-packs" / "foundry"


# ---------------------------------------------------------------------------
# Shared Lean Helpers
# ---------------------------------------------------------------------------

def _insulator_post(part, base, axis, scale=1.0, band_mat="rustic_red"):
    """Stacked Factorio ceramic wire insulator along `axis` (lean ~52 tris)."""
    ax = unit(axis)
    p0 = base
    p1 = add(p0, mul(ax, 0.045 * scale))
    p2 = add(p1, mul(ax, 0.055 * scale))
    p3 = add(p2, mul(ax, 0.050 * scale))
    p4 = add(p3, mul(ax, 0.045 * scale))
    p5 = add(p4, mul(ax, 0.038 * scale))
    part.cyl("iron", p0, p1, 0.036 * scale, 6)
    part.cyl("rustic_enamel", p1, p2, 0.054 * scale, 8)
    part.cyl("rustic_enamel", p2, p3, 0.046 * scale, 8)
    part.cyl(band_mat, p3, p4, 0.040 * scale, 8)
    part.cyl("rustic_steel", p4, p5, 0.028 * scale, 6)


def _wire(part, mat, pts, r=0.020, n=5, bend_r=0.07):
    """Lean insulated circuit wire along waypoints."""
    curved_pipe(part, mat, pts, r, n=n, bend_r=bend_r, bend_steps=2, flanges=False)


def _chamfer_rect(rx, ry, chamfer, cx=0.0, cy=0.0, z=0.0):
    """8-point chamfered rectangle in XY plane at Z."""
    return [
        (cx + rx, cy - ry + chamfer, z),
        (cx + rx, cy + ry - chamfer, z),
        (cx + rx - chamfer, cy + ry, z),
        (cx - rx + chamfer, cy + ry, z),
        (cx - rx, cy + ry - chamfer, z),
        (cx - rx, cy - ry + chamfer, z),
        (cx - rx + chamfer, cy - ry, z),
        (cx + rx - chamfer, cy - ry, z),
    ]


def _logic_case(part, paint, height, pod_height, length, led_y, *, comparator=False):
    """The symbol and powered LED sit at combinator_displays.gd's fixed spots."""
    part.box("black", (0, .025, .06), (.82, 1.17, .12), .04)
    if comparator:
        part.box(paint, (0, .09, .235), (.92, 1.07, .47), .08)
        part.box(paint, (0, .04, .53), (.826, .68, .32), .075)
        part.box("iron", (0, .55, .34), (.76, .22, .18), .038)
    else:
        part.box(paint, (0, .14, height/2), (.88, .91, height), .095)
    bar = .39 if comparator else .82*height
    part.box("iron", (0, .06, height+.028), (.51, .45, .06), .016)
    part.box("black", (0, .06, height+.06), (.435, .388, .012))
    for i in range(7):
        for j in range(6):
            part.box("iron", ((i-3)*.059, .06+(j-2.5)*.059, height+.072), (.036, .036, .013))
    for s, colour in ((-1, "red"), (1, "green")):
        x = s*.25
        for y in (-.20, .32):
            part.box("tarnish", (s*.18, y, height+.019), (.065, .135, .046))
            part.cyl("steel", (s*.18, y, height+.04), (s*.18, y, height+.05), .019, 6)
        # Split input feet and the output bar. Keep the central cable slot clear.
        if comparator:
            part.box(paint, (x, -.50, pod_height/2), (.35, .64, pod_height), .05)
        else:
            part.box(paint, (x, -.465, pod_height/2), (.295, .52, pod_height), .05)
        part.box("rib", (x, -.62, pod_height), (.24, .18, .036))
        _insulator_post(part, (x, -.61, pod_height), (0, -.62, .78), 1.08, colour)
        part.cyl("iron", (x, length, .04), (x, length, bar), .037, 8)
        _insulator_post(part, (x, length, bar), Z, 1.08, colour)
        _wire(part, colour, [(s*.035, -.285, pod_height*.82), (s*.08, -.39, pod_height+.095),
                             (x, -.43, pod_height+.12), (x, -.58, pod_height+.045)], .026)
        _wire(part, colour, [(x, length, bar+.018 if comparator else .84*height), (s*.39, length-.05, height*.72),
                             (s*.47, .38, height*.65), (s*.43, .18, height*.55)], .023)
        part.box("iron", (s*.43, .07, .42*height), (.066, .26, .33*height))
        for i in range(4):
            part.box("black", (s*.467, i*.054-.014, .42*height), (.025, .031, .31*height))
    part.box("rib", (0, length, bar-.014 if comparator else .80*height), (.58, .052, .048))
    if not comparator:
        part.box("steel", (-.115, .438, height), (.33, .16, .038), .014)
        for i in range(5):
            part.box("black", (-.235+i*.059, .438, height+.021), (.025, .107, .009))
    else:
        part.box("iron", (.23, .46, .535), (.16, .24, .23), .025)
    part.cyl("iron", (.23, led_y, height-.055), (.23, led_y, height+.05), .08, 10)
    part.cyl("glass", (.23, led_y, height+.05), (.23, led_y, height+.095), .054, 10, r2=.035)


def build_arithmetic_combinator():
    m = Model("arithmetic-combinator")
    b = m.body
    _logic_case(b, "vessel", .54, .32, .68, .515)
    _bellows_hose(b, "rustic_brass", [(-.41, .04, .29), (-.49, .26, .32),
                                      (-.47, .46, .44), (-.38, .48, .45)], .037, segs=9, amp=.17)
    _wire(b, "red", [(-.25, -.55, .38), (-.438, -.39, .46), (-.43, -.18, .56),
                     (-.33, -.15, .54)], .025)
    _wire(b, "green", [(.245, -.53, .39), (.43, -.41, .44), (.45, -.22, .32),
                       (.41, -.11, .27)], .024)
    return m


# ---------------------------------------------------------------------------
# 2. Decider Combinator (1x2)
# ---------------------------------------------------------------------------

def build_decider_combinator():
    m = Model("decider-combinator")
    b = m.body
    _logic_case(b, "rustic_yellow", .69, .42, .646, .54, comparator=True)
    # The comparator has a loop below each output, a sloping pair of shoulders
    # and a ribbed inspection cover on the east cheek.
    for s, band in ((-1, "red"), (1, "green")):
        x = s*.25
        b.beam("rustic_yellow", (x, -.22, .54), (x, -.64, .34), .30, .16)
        _wire(b, band, [(s*.06, .55, .38), (s*.08, .72, .32), (s*.12, .885, .055),
                        (s*.31, .885, .055), (x, .65, .425)], .029)
        _wire(b, band, [(s*.04, -.30, .51), (s*.105, -.39, .61),
                        (s*.32, -.38, .63), (s*.32, -.31, .47)], .027)
        b.beam("tarnish", (s*.391, -.38, .48), (s*.391, -.62, .365), .044, .15)
        b.cyl("steel", (s*.395, -.47, .44), (s*.431, -.47, .44), .031, 6)
    b.box("rib", (.449, .03, .33), (.061, .38, .34), .024)
    for j in range(3):
        b.box("tarnish", (.491, .03, .24+j*.08), (.048, .235, .038))
    _bellows_hose(b, "rustic_brass", [(.43, -.185, .24), (.48, -.16, .32),
                                      (.45, -.135, .47)], .028, segs=6, amp=.18)
    return m


# ---------------------------------------------------------------------------
# 3. Constant Combinator (1x1)
# ---------------------------------------------------------------------------

def build_constant_combinator():
    """Factorio 2.1 HR constant-combinator: crimson housing, wrapped ochre bellows hose & R/G posts."""
    m = Model("constant-combinator")
    b = m.body

    # Grounded charcoal skirt.
    b.box("charcoal", (0.0, -0.02, 0.03), (0.86, 0.80, 0.06))

    # Main crimson-red sloped housing extruded along X (steep north back, sloped south front).
    yz_profile = [
        (-0.42, -0.40, 0.04),
        (-0.42, 0.33, 0.04),
        (-0.42, 0.33, 0.46),
        (-0.42, 0.22, 0.56),
        (-0.42, -0.18, 0.56),
        (-0.42, -0.40, 0.22),
    ]
    b.prism("red", yz_profile, (0.84, 0.0, 0.0))

    # The two sides differ. A cast X cover sits opposite the deep louver bank.
    b.box("iron", (.423, .01, .19), (.044, .395, .26))
    for j in range(7):
        b.box("black", (.451, -.143+.051*j, .19), (.015, .026, .205))
    b.box("tarnish", (-.425, .015, .25), (.056, .33, .22), .018)
    for s in (-1, 1):
        b.beam("iron", (-.46, -.116, .25+.075*s), (-.46, .146, .25-.075*s), .026)
        b.beam("rib", (s*.37, -.383, .21), (s*.37, -.175, .56), .04)
        b.box("iron", (s*.37, -.31, .072), (.126, .194, .144), .023)

    # Top-left slotted vent panel (steel frame + grille + 4 corner studs).
    b.box("rustic_steel", (-0.16, -0.04, 0.565), (0.28, 0.20, 0.03))
    for i in range(6):
        b.box("black", (-.255+i*.038, -.04, .583), (.024, .121, .013))
    for sx in (-1, 1):
        for sy in (-1, 1):
            b.box("iron", (-0.16 + sx * 0.115, -0.04 + sy * 0.075, 0.585), (0.022, 0.022, 0.016))

    # Top-right socket plate + thick corrugated ochre flex hose wrapping across the south face.
    b.box("rustic_steel", (0.19, -0.05, 0.565), (0.22, 0.22, 0.03))
    b.cyl("iron", (0.19, -0.05, 0.57), (0.19, -0.05, 0.61), 0.075, 8)
    _bellows_hose(b, "rustic_yellow", [
        (.19, -.05, .61), (.245, -.11, .674), (.29, -.21, .63),
        (.305, -.34, .48), (.24, -.362, .42), (-.235, -.362, .42),
        (-.355, -.38, .335), (-.418, -.32, .22),
    ], .046, segs=32, amp=.22)
    for cx in (-.244, -.015, .196):
        b.box("rustic_steel", (cx, -.347, .424), (.036, .123, .132), .012)

    # Rear-left wire socket + rear-right glowing cyan status dome.
    b.box("iron", (-0.21, 0.18, 0.565), (0.18, 0.16, 0.03))
    b.cyl("iron", (0.20, 0.18, 0.555), (0.20, 0.18, 0.60), 0.070, 8)
    b.cyl("glass", (.20, .18, .595), (.20, .18, .65), .046, 8, r2=.030)
    for x in (-.18, .104):
        b.ring("iron", (x, .18, .565), (x, .18, .604), .06, .032, 8)

    # North signal terminal crossbar + tall R/G ceramic insulators (red -X, green +X).
    bar_y = 0.37
    bar_z = .46
    for sx, band in ((-1, "red"), (1, "green")):
        ix = sx * .225
        b.cyl("iron", (ix, bar_y, .08), (ix, bar_y, bar_z), .032, 6)
        _insulator_post(b, (ix, bar_y, bar_z), Z, band_mat=band)
        _wire(b, band, [(-.18 if sx < 0 else .104, .18, .573),
                        (ix*.66, .234, .665), (ix*.77, .425, .47),
                        (ix*.9, .468, .18), (ix*1.22, .47, .14),
                        (ix*1.26, .415, .36), (ix, bar_y, bar_z+.014)], .024)
    b.box("rustic_steel", (0, bar_y, bar_z-.01), (.54, .045, .045))
    return m


# ---------------------------------------------------------------------------
# 4. Small Lamp (1x1, <= 1500 tris, reaches 0.60 height for lamp_lights.gd)
# ---------------------------------------------------------------------------

def _rounded_rect_ring(rx, ry, cr, z, arc_steps=4):
    """20-point CCW rounded-rectangle ring in the XY plane at height `z`."""
    cr = min(cr, rx - 1e-4, ry - 1e-4)
    centers = [
        (rx - cr, ry - cr, 0.0),
        (-rx + cr, ry - cr, tau * 0.25),
        (-rx + cr, -ry + cr, tau * 0.50),
        (rx - cr, -ry + cr, tau * 0.75),
    ]
    pts = []
    for cx, cy, a0 in centers:
        for s in range(arc_steps + 1):
            a = a0 + (tau * 0.25) * (s / arc_steps)
            pts.append((cx + cr * cos(a), cy + cr * sin(a), z))
    return pts


def _taper_rib(part, mat, x0, x1, y0, y1, z0, z1, flare_axis, flare):
    """Build a vertical tapered cast buttress rib along Z flaring outward at `z0`."""
    dx0, dy0 = (flare if flare_axis == "x" else 0.0), (flare if flare_axis == "y" else 0.0)
    bot = [(x0, y0, z0), (x1, y0, z0), (x1, y1, z0), (x0, y1, z0)]
    tx0, tx1 = (x0 - dx0 if flare < 0 else x0), (x1 - dx0 if flare > 0 else x1)
    ty0, ty1 = (y0 - dy0 if flare < 0 else y0), (y1 - dy0 if flare > 0 else y1)
    top = [(tx0, ty0, z1), (tx1, ty0, z1), (tx1, ty1, z1), (tx0, ty1, z1)]
    part.face(mat, bot[::-1])
    part.face(mat, top)
    for i in range(4):
        j = (i + 1) % 4
        part.face(mat, [bot[i], bot[j], top[j], top[i]])


def build_small_lamp():
    """Factorio 2.1 HR small-lamp: cast-steel ribbed pedestal, flanged deck & frosted glass loaf dome."""
    m = Model("small-lamp", seconds=2.0)
    b = m.body

    # Recessed tapered cast-iron pedestal core (z = 0.00 .. 0.215) forming dark pockets between ribs.
    bot = _chamfer_rect(0.360, 0.340, 0.085, z=0.0)
    mid = _chamfer_rect(0.330, 0.310, 0.075, z=0.215)
    b.face("iron", bot[::-1])
    for i in range(8):
        j = (i + 1) % 8
        b.face("iron", [bot[i], bot[j], mid[j], mid[i]])

    # 8 tapered vertical buttress ribs (2 per face) in weathered steel matching the top flange.
    for cx_off in (-0.125, 0.125):
        _taper_rib(b, "rustic_steel", cx_off - 0.025, cx_off + 0.025, -0.378, -0.295, 0.0, 0.216, "y", -0.055)
        _taper_rib(b, "rustic_steel", cx_off - 0.025, cx_off + 0.025, 0.295, 0.378, 0.0, 0.216, "y", 0.055)
    for cy_off in (-0.115, 0.115):
        _taper_rib(b, "rustic_steel", -0.398, -0.315, cy_off - 0.024, cy_off + 0.024, 0.0, 0.216, "x", -0.055)
        _taper_rib(b, "rustic_steel", 0.315, 0.398, cy_off - 0.024, cy_off + 0.024, 0.0, 0.216, "x", 0.055)

    # Crisp flat beveled chamfered-square top mounting flange (z = 0.210 .. 0.262).
    fl0 = _chamfer_rect(0.358, 0.338, 0.082, z=0.210)
    fl1 = _chamfer_rect(0.342, 0.322, 0.078, z=0.262)
    b.face("iron", fl0[::-1])
    b.face("rustic_steel", fl1)
    for i in range(8):
        j = (i + 1) % 8
        b.face("rustic_steel", [fl0[i], fl0[j], fl1[j], fl1[i]])

    # 4 corner copper mounting bolts on top deck.
    for sx in (-1, 1):
        for sy in (-1, 1):
            b.cyl("rustic_copper", (sx * 0.262, sy * 0.244, 0.258), (sx * 0.262, sy * 0.244, 0.284), 0.021, 6)

    # Dark rubber gasket bezel seating the glass loaf onto the steel deck (z = 0.258 .. 0.282).
    gask0 = _rounded_rect_ring(0.236, 0.222, 0.076, 0.258, arc_steps=3)
    gask1 = _rounded_rect_ring(0.224, 0.210, 0.072, 0.282, arc_steps=3)
    n_g = len(gask0)
    for i in range(n_g):
        j = (i + 1) % n_g
        b.face("charcoal", [gask0[i], gask0[j], gask1[j], gask1[i]])

    # East (+X) cast-steel terminal junction box, gland collar & slender copper wire post.
    b.box("iron", (0.375, 0.075, 0.085), (0.115, 0.235, 0.070), bevel=0.008)
    b.box("rustic_steel", (0.382, 0.124, 0.165), (0.108, 0.236, 0.190), bevel=0.014)
    b.cyl("iron", (0.395, 0.215, 0.245), (0.395, 0.215, 0.288), 0.026, 6)
    b.cyl("rustic_copper", (0.395, 0.215, 0.284), (0.395, 0.215, 0.47), 0.016, 6, r2=0.013)

    # Raised retaining lip around the rubber seal and the two visible terminal studs.
    lower = _rounded_rect_ring(.272, .256, .063, .258, arc_steps=3)
    upper = _rounded_rect_ring(.254, .241, .055, .283, arc_steps=3)
    for i in range(n_g):
        j = (i+1) % n_g
        b.face("tarnish", [lower[i], lower[j], upper[j], upper[i]])
        b.face("steel", [upper[i], upper[j], gask1[j], gask1[i]])
    for y in (.015, .133):
        b.cyl("iron", (.389, y, .255), (.389, y, .271), .027, 8)
        b.cyl("rustic_copper", (.389, y, .271), (.389, y, .285), .016, 6)

    # Frosted molded rounded-square glass loaf dome reaching exact 0.600 height for lamp_lights.gd.
    stations = [
        (0.270, 0.218, 0.205, 0.070),
        (0.345, 0.216, 0.198, 0.074),
        (0.435, 0.202, 0.181, 0.076),
        (0.515, 0.184, 0.159, 0.074),
        (0.568, 0.156, 0.138, 0.062),
        (0.593, 0.114, 0.102, 0.052),
    ]
    rings = [_rounded_rect_ring(rx, ry, cr, z, arc_steps=4) for z, rx, ry, cr in stations]
    n_pts = len(rings[0])
    apex = (0.0, 0.0, 0.600)

    norms = []
    for k, ring in enumerate(rings):
        r_prev = rings[max(0, k - 1)]
        r_next = [apex] * n_pts if k == len(rings) - 1 else rings[k + 1]
        ring_norms = []
        for i in range(n_pts):
            tu = sub(ring[(i + 1) % n_pts], ring[i - 1])
            tv = sub(r_next[i], r_prev[i])
            ring_norms.append(unit(cross(tu, tv)))
        norms.append(ring_norms)

    for k in range(len(rings) - 1):
        r0, r1 = rings[k], rings[k + 1]
        n0, n1 = norms[k], norms[k + 1]
        v0 = 0.14 + 0.72 * (k / len(rings))
        v1 = 0.14 + 0.72 * ((k + 1) / len(rings))
        for i in range(n_pts):
            j = (i + 1) % n_pts
            ti0 = abs(((i / n_pts) * 4.0) % 2.0 - 1.0)
            ti1 = abs(((j / n_pts) * 4.0) % 2.0 - 1.0)
            u0 = 0.16 + 0.68 * ti0
            u1 = 0.16 + 0.68 * (1.0 - ti0 if abs(ti1 - ti0) > 0.6 else ti1)
            b.face(
                "collar" if k < 2 else "enamel",
                [r0[i], r0[j], r1[j], r1[i]],
                uv=[(u0, v0), (u1, v0), (u1, v1), (u0, v1)],
                normals=[n0[i], n0[j], n1[j], n1[i]],
            )

    r_top, n_top = rings[-1], norms[-1]
    for i in range(n_pts):
        j = (i + 1) % n_pts
        b.face(
            "enamel",
            [r_top[i], r_top[j], apex],
            uv=[
                (0.5 + r_top[i][0] * 2.5, 0.5 + r_top[i][1] * 2.5),
                (0.5 + r_top[j][0] * 2.5, 0.5 + r_top[j][1] * 2.5),
                (0.5, 0.5),
            ],
            normals=[n_top[i], n_top[j], (0.0, 0.0, 1.0)],
        )
    return m


# ---------------------------------------------------------------------------
# 5. Programmable speaker


def _horn(b, azimuth, elevation):
    a, e = radians(azimuth), radians(elevation)
    axis = (cos(e)*cos(a), cos(e)*sin(a), sin(e))
    u = (-sin(a), cos(a), 0)
    v = cross(axis, u)

    def along(length):
        return add((0, 0, 3.44), mul(axis, length))

    b.cyl("tarnish", along(.037), along(.18), .048, 10, r2=.056)
    b.cyl("rib", along(.148), along(.188), .065, 12)
    b.cyl("enamel", along(.18), along(.236), .071, 12, r2=.06)
    # Hollow bell. The inside wall faces the axis so the phase plug remains visible.
    for d0, d1, r0, r1 in ((.236, .295, .06, .083), (.295, .353, .083, .129),
                           (.353, .384, .129, .164)):
        b.cyl("reactor_cream", along(d0), along(d1), r0, 16, r2=r1, caps=False)
        for i in range(16):
            wall = []
            for j, d, r in ((i, d0, r0), (i, d1, r1), (i+1, d1, r1), (i+1, d0, r0)):
                angle = tau*j/16
                radial = add(mul(u, cos(angle)), mul(v, sin(angle)))
                wall.append(add(along(d), mul(radial, r-.012)))
            b.face("black", wall)
    b.ring("steel", along(.376), along(.399), .172, .146, 16)
    b.cyl("black", along(.231), along(.245), .05, 12)
    b.cyl("tarnish", along(.245), along(.352), .04, 10, r2=.022)
    b.cyl("enamel", along(.35), along(.363), .022, 10, r2=.01)


def build_programmable_speaker():
    m = Model("programmable-speaker")
    b = m.body
    for z, top, r, end, mat in (
            (0, .05, .178, .194, "iron"), (.05, .436, .194, .185, "rib"),
            (.436, .477, .194, .194, "tarnish"), (.477, .53, .169, .141, "iron"),
            (.53, .885, .141, .125, "tarnish"), (.885, .951, .135, .115, "black"),
            (.951, 3.31, .087, .067, "steel"), (3.30, 3.515, .091, .079, "reactor_cream"),
            (3.515, 3.55, .079, .048, "enamel")):
        b.cyl(mat, (0, 0, z), (0, 0, top), r, 14, r2=end)
    for i in range(6):
        a = tau*i/6
        b.cyl("iron", (.173*cos(a), .173*sin(a), .36), (.203*cos(a), .203*sin(a), .36), .021, 6)
    _wire(b, "green", [(-.045, -.035, 1.79), (-.09, -.052, 2.02),
                       (-.012, -.108, 2.66), (.066, -.072, 3.08), (.046, -.046, 3.365)], .019)
    _wire(b, "red", [(-.052, -.035, 2.59), (-.102, -.06, 2.85),
                     (-.075, -.102, 3.03), (.034, -.081, 3.32)], .018)
    for az, el in ((-56, 35), (55, 46), (180, 7)):
        _horn(b, az, el)
    return m


# ---------------------------------------------------------------------------
# Entrypoint & Verification
# ---------------------------------------------------------------------------

def _verify_model(m):
    """Run build.py-compatible geometry, UV, and animation sanity checks."""
    assert len({p.name for p in m.parts}) == len(m.parts)
    tris = 0
    mats = set()
    for p in m.parts:
        if p.motion:
            d, a = p.motion(0)
            e, b = p.motion(1)
            assert math.dist(d, e) < 1e-6 and abs(math.remainder(a - b, tau)) < 1e-6, p.name
            prev = a
            frames = round(m.seconds * 60)
            for i in range(1, frames + 1):
                pos, ang = p.motion(i / frames)
                assert all(math.isfinite(x) for x in pos)
                assert abs(math.remainder(ang - prev, tau)) < 0.51, (p.name, ang - prev)
                prev = ang
        for key, (vertices, indices) in p.groups.items():
            mats.add(key)
            tris += len(indices) // 3
            for i in range(0, len(indices), 3):
                a, b_v, c = [vertices[k][0] for k in indices[i:i + 3]]
                n = cross(sub(b_v, a), sub(c, a))
                assert dot(n, n) > 1e-20, (p.name, a, b_v, c)
            for _xyz, n, uv in vertices:
                assert abs(dot(n, n) - 1) < 1e-5 and all(0 <= v <= 1 for v in uv)
    return tris, sorted(mats)


TARGETS = (
    ("arithmetic-combinator", build_arithmetic_combinator),
    ("decider-combinator", build_decider_combinator),
    ("constant-combinator", build_constant_combinator),
    ("small-lamp", build_small_lamp),
    ("programmable-speaker", build_programmable_speaker),
)


def main():
    PACK.mkdir(parents=True, exist_ok=True)
    for name, fn in TARGETS:
        m = fn()
        tris, mats = _verify_model(m)
        out = PACK / f"{name}.glb"
        m.save(out)
        print(f"wrote {out.name:<28s} tris={tris:5d}  groups={mats}")


if __name__ == "__main__":
    main()
