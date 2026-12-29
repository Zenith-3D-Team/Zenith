"""Batch 014 — Fulgora & Thermal generators for the Foundry pack.

Builds 5 Factorio 2.1 HR-matched entity models in Z-up tile coordinates
(+X east, +Y north, +Z up) and exports ground-centred glTF 2.0 binaries (-Z north):
  - steel-furnace       (2x2, tall riveted smelting furnace w/ east chimney & south fire mouth)
  - heating-tower       (3x3, armored burner tower w/ 4 twin-copper heat-pipe junctions)
  - lightning-rod       (1x1, slender Fulgora arrester spire w/ anim_lit_strike finial)
  - lightning-collector (2x2, heavy Fulgora collector tower w/ anim_lit_strike finial)
  - fusion-reactor      (6x6, Aquilo toroidal tokamak w/ plasma glow & 4 Zenith coolant ports)
"""
from math import atan2, cos, pi, radians, sin, sqrt, tau
from pathlib import Path

import finish
from fittings import coupling, heat_pipe_junction
from forge import Model, O, X, Y, Z, add, basis, cross, dot, mul, rotate, sub, unit
from glow_parts import check_glow, mouth, slit
from mechanisms import curved_pipe
from power_grid import _bellows_hose, _cubic_curve, _uv_sphere

ROOT = Path(__file__).resolve().parents[2]
PACK = ROOT / "model-packs" / "foundry"

# Factorio's plasma ({1, 0, 0.4} on the screen: fusion-system-pictures.lua default_fuel_glow_color), in linear light.
finish.GLOW["plasma"] = [1.0, .004, .133]


# ---------------------------------------------------------------------------
# Shared geometry helpers (pure forge + math, <=16 swatches per GLB)
# ---------------------------------------------------------------------------

def _torus_ring(part, mat, center, major_r, minor_rx, minor_rz, segs_u=24, segs_v=10):
    """Build a closed horizontal elliptical torus centered at `center`."""
    cx, cy, cz = center
    grid = []
    norms = []
    for iu in range(segs_u):
        u = iu * tau / segs_u
        cu, su = cos(u), sin(u)
        ring = []
        nring = []
        for iv in range(segs_v):
            v = iv * tau / segs_v
            cv, sv = cos(v), sin(v)
            rr = major_r + minor_rx * cv
            ring.append((cx + rr * cu, cy + rr * su, cz + minor_rz * sv))
            # Outward normal for elliptical cross-section.
            nring.append(unit((cv * cu / minor_rx, cv * su / minor_rx, sv / minor_rz)))
        grid.append(ring)
        norms.append(nring)
    for iu in range(segs_u):
        inext = (iu + 1) % segs_u
        u0, u1 = iu / segs_u, (iu + 1) / segs_u
        for iv in range(segs_v):
            ivn = (iv + 1) % segs_v
            v0, v1 = iv / segs_v, (iv + 1) / segs_v
            part.face(
                mat,
                [grid[iu][iv], grid[inext][iv], grid[inext][ivn], grid[iu][ivn]],
                [(u0, v0), (u1, v0), (u1, v1), (u0, v1)],
                [norms[iu][iv], norms[inext][iv], norms[inext][ivn], norms[iu][ivn]],
            )


def _helix_cable(part, mat, cx, cy, z0, z1, r0, r1, turns=1.6, steps=22, radius=0.020, n=5, phase=0.0):
    """Helical braided grounding cable spiraling up around a mast."""
    pts = []
    for i in range(steps + 1):
        t = i / steps
        ang = phase + t * turns * tau
        rr = r0 + (r1 - r0) * t
        zz = z0 + (z1 - z0) * t
        pts.append((cx + rr * cos(ang), cy + rr * sin(ang), zz))
    part.pipe(mat, pts, radius, n=n)


def _insulator_stack(part, cx, cy, z_base, count=4, disc_r=0.14, step=0.20, core_r=0.055):
    """Stacked ceramic disc insulator sheds matching Fulgora arrester sprites."""
    z_top = z_base + count * step
    part.cyl("rustic_steel", (cx, cy, z_base - 0.04), (cx, cy, z_top + 0.04), core_r, 6)
    for i in range(count):
        zc = z_base + (i + 0.5) * step
        part.cyl("ceramic", (cx, cy, zc - 0.030), (cx, cy, zc + 0.034), disc_r, 10, r2=disc_r * 0.78)
        part.cyl("iron", (cx, cy, zc - 0.050), (cx, cy, zc - 0.030), core_r * 1.18, 6)
    return z_top


def _lightning_finial(body, strike, cx, cy, z_base, height=1.42, width=0.125, depth=0.072):
    """Sharp flattened rust-copper spearhead finial with anim_lit_strike tip sheath."""
    # Lower mounting neck collar.
    body.cyl("rust_smooth", (cx, cy, z_base), (cx, cy, z_base + 0.14), width * 0.62, 8, r2=width * 0.48)
    # Offset heel kink characteristic of Factorio's Fulgora copper rod blade.
    z_kink = z_base + height * 0.22
    z_mid = z_base + height * 0.62
    z_tip = z_base + height
    # Tapered sharp blade body built as stacked lofted octagonal-diamond cross sections.
    sections = [
        (z_base + 0.12, -0.02, width * 0.42, depth * 0.55),
        (z_kink, 0.03, width * 0.92, depth * 0.62),
        (z_mid, 0.015, width * 0.64, depth * 0.48),
        (z_tip - 0.04, 0.0, width * 0.18, depth * 0.22),
    ]
    for i in range(len(sections) - 1):
        za, xa, wa, da = sections[i]
        zb, xb, wb, db = sections[i + 1]
        a_pts = [(cx + xa - wa, cy, za), (cx + xa, cy - da, za), (cx + xa + wa, cy, za), (cx + xa, cy + da, za)]
        b_pts = [(cx + xb - wb, cy, zb), (cx + xb, cy - db, zb), (cx + xb + wb, cy, zb), (cx + xb, cy + db, zb)]
        for k in range(4):
            kn = (k + 1) % 4
            body.face("copper" if k in (0, 3) else "rustic_copper", [a_pts[k], a_pts[kn], b_pts[kn], b_pts[k]])
    tip_pt = (cx, cy, z_tip)
    top_pts = [(cx - width * 0.18, cy, z_tip - 0.04), (cx, cy - depth * 0.22, z_tip - 0.04),
               (cx + width * 0.18, cy, z_tip - 0.04), (cx, cy + depth * 0.22, z_tip - 0.04)]
    for k in range(4):
        kn = (k + 1) % 4
        body.face("rustic_copper", [top_pts[k], top_pts[kn], tip_pt])

    # Narrow strike running down one edge, leaving the copper face exposed.
    strike.pipe("arc", [(cx,cy,z_tip+.012), (cx+.015,cy-depth*.49,z_mid),
                        (cx+.03,cy-depth*.62,z_kink), (cx,cy-.032,z_base+.14)],
                .012, n=4)


def _charge_gauge_bars(body, strike, cx, cy, z_bot, z_top, width=.14, depth=.03, count=5):
    """Five coloured lenses that brighten with anim_lit_strike."""
    h = z_top-z_bot
    face_y = cy - depth/2 - .02
    body.box("iron", (cx,cy,(z_bot+z_top)/2), (width+.07, depth+.04, h+.08), .016)
    body.box("charcoal", (cx,face_y,(z_bot+z_top)/2), (width,.02,h))
    step = (h-.05)/count
    for i in range(count):
        z = z_bot+.025+(i+.5)*step
        body.box("teal", (cx,face_y-.016,z), (width*.85,.019,step*.72))
        strike.box("cyan", (cx,face_y-.027,z), (width*.80,.007,step*.61))


def _bolt_ring(part, mat, cx, cy, z, r, count=8, br=0.022, h=0.03, sides=6):
    for i in range(count):
        a = i * tau / count
        bx, by = cx + r * cos(a), cy + r * sin(a)
        part.cyl(mat, (bx, by, z), (bx, by, z + h), br, sides)


# ---------------------------------------------------------------------------
# 1. Steel Furnace (2x2, <= 10,000 tris, south fire mouth at (0, -0.72, 0.42))
# ---------------------------------------------------------------------------

def _smelting_mouth(b, glow):
    """Sloping, open charge port around the client's working fire at (0,-.72,.42)."""
    def rim(w, h, d):
        # Plane faces south and up. The top corners taper into the cast body.
        outline = [(-w+.045,-h), (w-.045,-h), (w,-h+.045), (w-.04,h-.045),
                   (w-.085,h), (-w+.085,h), (-w+.04,h-.045), (-w,-h+.045)]
        return [(x,-.677+.60*z-.80*d,.42+.80*z+.60*d) for x,z in outline]

    rings = [rim(.543,.302,-.145), rim(.543,.302,-.008), rim(.51,.273,.03),
             rim(.414,.204,.043), rim(.37,.163,.011), rim(.355,.15,-.064)]
    for mat, rear, front in zip(("iron","tarnish","iron","jacket","black"), rings, rings[1:]):
        for i in range(8):
            b.face(mat, [rear[i-1],rear[i],front[i],front[i-1]])
    b.face("black", rings[-1])
    for x in (-.415,-.22,0,.22,.415):
        b.cyl("steel", (x,-.542,.621), (x,-.56,.645), .019, 6)
    # Dark coals show through the opening. The 48-frame fire itself is client-driven.
    for i in range(9):
        x = (i-4)*.072
        z = .325 + (i*7%5)*.009
        glow.box("hot", (x,-.71,z), (.079,.053,.055), rot=(-.62,0,i*.4))
    glow.box("molten", (0,-.698,.329), (.61,.015,.023))
    b.box("iron", (0,-.63,.207), (1.039,.427,.057), .015)


def build_steel_furnace():
    """Factorio 2.1 HR steel furnace: east bulbous riveted stack, west drums, brass ducts."""
    m = Model("steel-furnace")
    b = m.body
    glow = m.part("glow")

    # Ground plinth & dark cast-iron thermal skirt (within ~1.88 x 1.72, centered near 0).
    b.box("charcoal", (0.0, 0.02, 0.06), (1.84, 1.66, 0.12), bevel=0.03)
    b.box("iron", (0.0, 0.02, 0.14), (1.76, 1.56, 0.08))
    # Corner cast-iron buttress gusset fins around the base apron (matching ref-north.png).
    for fx, fy, ang in (
        (0.68, -0.72, -0.45), (0.86, -0.34, -0.15), (0.84, 0.25, 0.15),
        (-0.84, -0.25, pi + 0.15), (-0.82, 0.42, pi - 0.15),
    ):
        b.beam("rustic_steel", (fx, fy, 0.02), (fx * 0.80, fy * 0.80, 0.34), 0.065, 0.085, up=Z)

    # Central heavy riveted iron furnace body & sloped firebox shoulder.
    b.box("tarnish", (-0.08, 0.12, 0.64), (1.28, 1.12, 0.96), bevel=0.05)
    b.box("iron", (-0.12, 0.18, 1.16), (1.14, 0.98, 0.16))
    # Sloped upper side buttress cheeks flanking the firebox housing.
    for sx in (-1, 1):
        b.beam("iron", (sx * 0.56, -0.58, 0.14), (sx * 0.46, -0.36, 0.92), 0.16, 0.18, up=X)
        b.beam("rustic_steel", (sx * 0.52, -0.60, 0.16), (sx * 0.44, -0.40, 0.82), 0.06, 0.08, up=X)

    _smelting_mouth(b, glow)

    # -----------------------------------------------------------------------
    # East (+X) tall bulbous riveted chimney stack
    # -----------------------------------------------------------------------
    ex, ey = .573, .032
    b.cyl("iron", (ex, ey, 0.12), (ex, ey, 0.52), 0.29, 12, r2=.406)
    b.cyl("tarnish", (ex, ey, 0.52), (ex, ey, 0.96), 0.406, 12, r2=.38)
    b.cyl("iron", (ex, ey, 0.96), (ex, ey, 1.24), 0.38, 12, r2=.28)
    # Rolled riveted collar around waist of chimney belly.
    b.ring("iron", (ex,ey,.89), (ex,ey,1.01), .407,.36, 14)
    _bolt_ring(b, "rustic_steel", ex,ey,1.005,.389,count=10,br=.016,h=.023,sides=5)
    # Hollow flue with a rolled lip, two rivet lines and a stepped collar.
    b.cyl("iron", (ex,ey,1.22), (ex,ey,1.60), .28,14,r2=.208)
    b.ring("tarnish", (ex,ey,1.52), (ex,ey,1.62), .26,.19,14)
    b.cyl("black", (ex,ey,1.60), (ex,ey,1.625), .185,14)
    b.ring("iron", (ex,ey,1.60), (ex,ey,2.075), .19,.154,14)
    b.ring("tarnish", (ex,ey,2.065), (ex,ey,2.105), .202,.154,14)
    b.box("tarnish", (ex,ey-.181,1.832), (.088,.021,.46))
    for i in range(5):
        z = 1.66+i*.089
        for dx in (-.033,.033):
            b.cyl("steel",(ex+dx,ey-.183,z),(ex+dx,ey-.206,z),.015,6)
    b.box("rustic_brass", (ex-.213,ey-.063,1.47), (.069,.18,.22), .019)

    # -----------------------------------------------------------------------
    # West (-X) two-drum weathered iron/tarnish preheater & domed boiler chamber
    # -----------------------------------------------------------------------
    # SW slender tall preheater drum.
    wx1, wy1 = -0.66, -0.44
    b.cyl("iron", (wx1, wy1, 0.12), (wx1, wy1, 0.26), 0.24, 10, r2=0.20)
    b.cyl("tarnish", (wx1, wy1, 0.26), (wx1, wy1, 1.02), 0.20, 10, r2=0.19)
    b.cyl("tarnish", (wx1, wy1, 1.02), (wx1, wy1, 1.18), 0.19, 10, r2=0.12)
    b.ring("iron", (wx1, wy1, 0.56), (wx1, wy1, 0.63), 0.22, 0.18, 10)
    b.ring("iron", (wx1, wy1, 0.94), (wx1, wy1, 1.00), 0.215, 0.18, 10)
    b.box("rustic_steel", (wx1 - 0.08, wy1 - 0.18, 0.72), (0.14, 0.04, 0.28))
    # NW larger domed riveted blast chamber behind the SW drum.
    wx2, wy2 = -0.52, 0.34
    b.cyl("tarnish", (wx2, wy2, 0.12), (wx2, wy2, 1.26), 0.36, 12)
    b.cyl("tarnish", (wx2, wy2, 1.26), (wx2, wy2, 1.43), .36, 12, r2=.24)
    b.cyl("iron", (wx2, wy2, 1.43), (wx2, wy2, 1.51), 0.24, 10, r2=0.14)
    for zr in (0.72, 1.22):
        b.ring("iron", (wx2, wy2, zr), (wx2, wy2, zr + 0.06), .385, .335, 12)
    _bolt_ring(b, "rustic_steel", wx2, wy2, 1.27, .362, count=6, br=0.016, h=0.025, sides=4)

    # -----------------------------------------------------------------------
    # Three bright brass/steel curved duct pipes arcing W -> E chimney
    # -----------------------------------------------------------------------
    # Two clamped brass headers, a return from the little drum and a narrow
    # branch down to the lid. Each end seats in its own coupling.
    curved_pipe(b, "brass", [(wx2,wy2,1.47),(-.51,.29,1.64),(-.054,.19,1.745),
                             (.247,.094,1.686),(.44,.024,1.643)],
                .069,n=9,bend_r=.116,flanges=True)
    curved_pipe(b, "brass", [(-.60,-.39,1.11),(-.58,-.30,1.49),(-.35,-.17,1.52),
                             (.26,-.17,1.52),(.39,-.083,1.47)],
                .08,n=9,bend_r=.111,flanges=True)
    curved_pipe(b, "rustic_brass", [(wx1,wy1,1.10),(-.59,-.44,1.36),(-.26,-.325,1.323),
                                   (-.20,-.21,1.18)], .063,n=8,bend_r=.10,flanges=True)
    for x in (-.345,.207):
        b.cyl("iron",(x-.039,-.17,1.52),(x+.039,-.17,1.52),.108,10)
        b.cyl("jacket",(x-.013,-.17,1.52),(x+.013,-.17,1.52),.113,10)
    curved_pipe(b,"jacket",[(-.08,.34,1.203),(-.08,.34,1.43),(-.08,-.31,1.41),
                             (-.08,-.26,1.21)],.053,n=8,bend_r=.082,flanges=True)
    curved_pipe(b,"tarnish",[(.133,-.42,.70),(.174,-.38,1.212),
                              (.23,-.276,1.31),(.42,-.123,1.31)],.046,n=7,bend_r=.09,flanges=True)
    for dy in (-.16,.16):
        b.cyl("rustic_brass",(wx1+dy,wy1-.10,.20),(wx1+dy,wy1-.10,.99),.04,7)
        for z in (.32,.88):
            b.cyl("iron",(wx1+dy,wy1-.10,z),(wx1+dy,wy1-.10,z+.046),.058,7)
    # Short rear/south-west breather pipe linking SW drum into furnace wall.
    curved_pipe(
        b, "rustic_copper",
        [(wx1 + 0.14, wy1 + 0.02, 0.56), (-0.42, -0.44, 0.56)],
        0.036, n=5, bend_r=0.06, flanges=False,
    )

    # Rear north armored plate details for 360-degree silhouette parity.
    b.box("iron", (-0.08, 0.70, 0.58), (0.86, 0.10, 0.68))
    b.box("charcoal", (-0.08, 0.755, 0.56), (0.56, 0.02, 0.42))
    for rx in (-0.28, -0.08, 0.12):
        b.box("rustic_steel", (rx, 0.765, 0.56), (0.04, 0.02, 0.44))

    return m


# ---------------------------------------------------------------------------
# 2. Heating Tower (3x3, <= 14,000 tris, 4 twin-copper heat-pipe junctions)
# ---------------------------------------------------------------------------

def _heater_stack(b, fire):
    """Plum firebrick jacket, caged throat and hollow rolled exhaust lip."""
    x, y = -0.32, 0.33
    violet = "rustic_violet_steel"

    def band(mat, z0, z1, r, top=None):
        b.cyl(mat, (x, y, z0), (x, y, z1), r, 16, r2=top, caps=False)

    # The open mouth contains the existing smoke emitter at (0, 0.4).
    band("iron", 0.17, 0.54, 0.749)
    band(violet, 0.526, 1.623, 0.73, 0.71)
    b.cyl("iron", (x, y, 0.538), (x, y, 0.61), 0.76, 16)
    b.cyl("iron", (x, y, 1.612), (x, y, 1.72), 0.75, 16)
    band(violet, 1.71, 2.08, 0.744, 0.696)
    band(violet, 2.08, 2.27, 0.696, 0.514)
    band("rustic_brass", 2.27, 2.36, 0.52, 0.435)
    for k in range(8):
        a = (k+0.5) * tau/8
        c, s = cos(a), sin(a)
        b.box("iron", (x+0.712*c, y+0.712*s, 1.125), (0.086, 0.116, 1.09), rot=(0, 0, a))
        b.box("rustic_steel", (x+0.704*c, y+0.704*s, 1.922), (0.071, 0.093, 0.42), rot=(0, -0.13, a))
        b.box("rustic_cast", (x+0.742*c, y+0.742*s, 1.82), (0.098, 0.148, 0.22), rot=(0, 0, a))

    # Keep a dark outer flue around the glowing throat. The rolled upper
    # edge and recessed fuel bed stay readable from directly overhead.
    fire.cyl("hot", (x, y, 2.31), (x, y, 3.20), 0.394, 16, caps=False)
    for z in (2.36, 2.569, 2.778, 2.987, 3.196):
        band("rustic_cast", z-0.062, z+0.062, 0.411, 0.419)
        band("black", z-0.074, z-0.061, 0.395, 0.411)
    for k in range(10):
        a = k*tau/10
        b.box("rustic_brass", (x+0.418*cos(a), y+0.418*sin(a), 2.778),
              (0.074, 0.071, 0.915), rot=(0, 0, a))
    b.ring("iron", (x, y, 3.15), (x, y, 3.44), 0.441, 0.364, 16)
    _torus_ring(b, "rustic_steel", (x, y, 3.315), 0.448, 0.123, 0.142, 16, 6)
    _bolt_ring(b, "black", x, y, 3.432, 0.409, count=16, br=0.033, h=0.019, sides=4)
    b.ring("black", (x, y, 3.084), (x, y, 3.202), 0.379, 0.292, 16)
    fire.cyl("hot", (x, y, 3.084), (x, y, 3.143), 0.301, 16)
    # Eight retaining straps over the rolled rim and the drilled inner lip.
    for i in range(8):
        a = tau*i/8
        u,v = cos(a),sin(a)
        b.pipe("iron", [(x+r*u,y+r*v,z) for r,z in
                        ((.55,3.227),(.578,3.32),(.554,3.406),(.455,3.46),(.37,3.431))],
               .022,5)
    b.ring("rustic_copper", (x,y,3.394),(x,y,3.451),.368,.311,16)
    _bolt_ring(b,"black",x,y,3.439,.336,count=16,br=.018,h=.021,sides=6)
    # Rolled cage bands, hot slits underneath them and narrow joints on the jacket.
    for z in (2.34,2.555,2.763,2.973,3.18):
        b.ring("iron", (x,y,z),(x,y,z+.038),.452,.40,16)
    for i in range(10):
        a = (i+.5)*tau/10
        u,v = cos(a),sin(a)
        b.beam("iron",(x+.738*u,y+.738*v,1.74),(x+.696*u,y+.696*v,2.075),
               .027,.025,up=(u,v,0))
        b.cyl("rustic_steel", (x+.732*u,y+.732*v,1.80),
              (x+.762*u,y+.762*v,1.80), .03, 6)
    # Bent igniter and shield at opposite edges of the rim.
    for dy in (-0.055, 0.055):
        b.pipe("rustic_brass", [(x+0.51, y+0.12+dy, 3.33), (x+0.48, y+0.12+dy, 3.57),
                                (x+0.25, y+dy, 3.52), (x+0.18, y+dy, 3.33)], 0.024, 5)
    b.box("iron", (x-0.527, y-0.05, 3.319), (0.139, 0.255, 0.314), bevel=0.038)


def _heater_burner(b, fire):
    """Auxiliary stack, grate, preheater and east-side radiator."""
    violet = "rustic_violet_steel"
    x, y = 0.68, -0.305
    b.cyl(violet, (x, y, 0.22), (x, y, 1.54), 0.467, 12, r2=0.411)
    b.cyl("iron", (x, y, 0.89), (x, y, 0.98), 0.477, 12)
    b.cyl("rustic_brass", (x, y, 1.46), (x, y, 1.55), 0.447, 12)
    b.cyl(violet, (x, y, 1.54), (x, y, 1.84), 0.44, 12, r2=0.29)
    _bolt_ring(b, "iron", x, y, 1.818, 0.259, 8, 0.035, 0.065, 4)
    # Stepped stack, removable end cap and an open, soot-black bore.
    b.cyl(violet, (x, y, 1.8), (x, y, 2.7), 0.201, 10, r2=0.166, caps=False)
    b.cyl("iron", (x, y, 2.06), (x, y, 2.15), 0.228, 10)
    b.cyl("iron", (x, y, 2.69), (x, y, 2.78), 0.221, 10)
    b.cyl("rustic_steel", (x, y, 2.77), (x, y, 3.01), 0.228, 10, r2=0.118, caps=False)
    b.ring("iron", (x, y, 3.007), (x, y, 3.094), 0.117, 0.067, 8)
    b.cyl("charcoal", (x, y, 2.96), (x, y, 3.018), 0.071, 8)
    b.box("iron", (x+0.195, y, 2.21), (0.177, 0.206, 0.54), bevel=0.037)
    b.pipe("rustic_brass", [(0.884,-0.344,1.649), (0.929,-0.356,2.274),
                            (0.842,-0.34,2.375)], 0.053, 6)

    # Auxiliary flue service cover and retaining screw heads.
    b.box("rustic_cast",(x+.164,y-.116,2.307),(.163,.071,.315),.027)
    for z in (2.21,2.398):
        b.cyl("rustic_steel",(x+.175,y-.139,z),(x+.175,y-.181,z),.028,6)
    b.ring("rustic_brass",(x,y,2.547),(x,y,2.61),.186,.161,10)

    # The glowing surface is recessed behind the grate but in front of
    # the housing, including when the camera is almost at ground level.
    b.box(violet, (0.745, -0.906, 0.611), (0.735, 0.616, 0.981), bevel=0.093)
    b.cyl("rustic_brass", (0.745, -1.185, 0.559), (0.745, -1.257, 0.559), 0.23, 12)
    fire.cyl("hot", (0.745, -1.254, 0.559), (0.745, -1.264, 0.559), 0.18, 12)
    b.ring("rustic_cast", (.745,-1.25,.559), (.745,-1.297,.559), .223,.169,14)
    for i in range(-2, 3):
        b.box("iron", (0.745+i*0.066, -1.271, 0.559), (0.028, 0.047, 0.376-0.054*abs(i)))
    for i in (-1, 1):
        x_feed = 0.745+i*0.18
        b.cyl("rustic_brass", (x_feed, -0.915, 1.065), (x_feed, -0.915, 1.221), 0.115, 8)
        b.pipe("rustic_cast", [(x_feed, -0.915, 1.211), (x_feed, -0.857, 1.328),
                               (x_feed, -0.627, 1.406)], 0.082, 6)
        b.box("rustic_steel", (0.745+i*0.266, -1.215, 0.531), (0.081, 0.076, 0.526))

    # Brass burner tilted into the main boiler, with a recessed inspection boss.
    axis = unit((0.864, 0.234, 0.471))
    start = (-0.647, -0.834, 1.03)

    def drum(distance):
        return add(start, mul(axis, distance))

    b.cyl("rustic_brass", drum(0), drum(0.83), 0.339, 12)
    for t in (0, 0.69):
        b.cyl("iron", drum(t), drum(t+0.096), 0.373, 12)
    for t in (.186,.598):
        b.ring("rustic_copper",drum(t),drum(t+.046),.36,.33,12)
    u,v = basis(axis)
    for i in range(8):
        a = i*tau/8
        r = add(mul(u,.30*cos(a)),mul(v,.30*sin(a)))
        b.cyl("rustic_steel",add(drum(-.024),r),add(drum(.026),r),.025,6)
    b.beam("iron", (-0.656, -0.816, 0.478), drum(0.06), 0.24, 0.24)
    b.beam("rustic_cast", (-0.321, -0.671, 0.497), drum(0.684), 0.155, 0.183)
    b.cyl("rustic_steel", (-0.321, -1.04, 1.233), (-0.369, -1.159, 1.243), 0.133, 8)
    b.cyl("iron", (-0.369, -1.155, 1.243), (-0.383, -1.184, 1.245), 0.096, 8)
    b.pipe("hose_crimson", [drum(0.76), (0.168, -0.655, 1.503), (0.325, -0.633, 1.588),
                            (0.524, -0.547, 1.638)], 0.129, 8)
    b.cyl("iron", (0.337, -0.628, 1.59), (0.413, -0.597, 1.611), 0.168, 8)

    # Individual bellows ribs follow the short hose between the burner and the stack.
    a,d = (.117,-.658,1.489),(.342,-.624,1.592)
    for i in range(5):
        start_rib = add(a,mul(sub(d,a),i*.19))
        b.cyl("rustic_cast",start_rib,add(start_rib,mul(sub(d,a),.086)),.138,8)

    # Exposed fins wrap the gap between the two combustion chambers.
    b.box("charcoal", (0.62, 0.505, 1.037), (0.899, 0.927, 1.717), bevel=0.087)
    for i in range(6):
        b.box("iron", (0.64, 0.966, 0.57+i*0.207), (0.681, 0.088, 0.076))
        b.box("rustic_steel", (0.576, 0.152+i*0.133, 1.927), (0.711, 0.064, 0.143))
    # The intake follows the curve of the large jacket. Air spaces remain
    # visible between ribs at the front of the auxiliary stack.
    for i in range(10):
        a = -.76+.151*i
        u,v = cos(a),sin(a)
        b.beam("rustic_cast", (-.32+.662*u,.33+.662*v,1.971),
               (-.32+.963*u,.33+.963*v,1.936), .066,.11)
    for x_f in (0.316, 0.951):
        b.box("rustic_cast", (x_f, 1.015, 1.109), (0.084, 0.082, 1.305))


def _heater_manifold(b, heat):
    # The upper diagonal clears the burner. The lower crossfeed joins
    # the foot of the column to the front inlet.
    runs = [
        [(-0.789, -1.041, 0.226), (-0.789, -1.041, 1.638), (0.101, -0.596, 2.153), (0.101, -0.129, 2.126)],
        [(-0.79, -1.041, 0.749), (-0.378, -1.245, 0.828), (0.257, -1.2, 0.853), (0.53, -0.833, 1.161)],
        [(-0.81, 0.91, 0.385), (-1.175, 0.883, 0.851), (-1.175, -0.056, 1.65), (-0.734, -0.053, 1.972)],
        [(0.911, 0.854, 0.436), (1.197, 0.635, 1.294), (1.071, 0.462, 2.112), (0.169, 0.463, 2.12)],
    ]
    for run in runs:
        curved_pipe(heat, "thermal_copper", run, 0.089, n=7, bend_r=0.17, bend_steps=2, flanges=False)
    for z in (0.634, 1.475):
        b.cyl("iron", (-0.789, -1.041, z), (-0.789, -1.041, z+0.077), 0.122, 8)
    b.cyl("iron", (-0.113, -1.226, 0.837), (-0.015, -1.221, 0.843), 0.113, 8)
    b.cyl("rustic_cast", (0.101, -0.426, 2.145), (0.101, -0.167, 2.129), 0.132, 8)
    b.cyl("iron", (-0.331, -0.812, 1.902), (-0.27, -0.782, 1.939), 0.105, 8)
    b.cyl("iron", (-1.175, 0.226, 1.409), (-1.175, 0.314, 1.335), 0.126, 8)
    b.cyl("iron", (1.149, 0.569, 1.621), (1.129, 0.542, 1.744), 0.128, 8)

    curved_pipe(b, "hose_crimson", [(1.007, -0.92, 0.416), (1.236, -0.76, 0.631),
                                     (1.236, -0.456, 1.191), (0.935, -0.633, 1.305)],
                0.082, n=7, bend_r=0.15, bend_steps=2, flanges=False)
    for x, r, h in ((-0.212, 0.167, 0.664), (0.151, 0.14, 0.587)):
        b.cyl("rustic_brass", (x, -1.075, 0.22), (x, -1.075, h), r, 8)
        b.cyl("iron", (x, -1.075, h), (x, -1.075, h+0.087), r+0.013, 8)
    b.pipe("rustic_copper", [(-0.756, -1.102, 0.352), (-0.218, -1.277, 0.257),
                             (0.319, -1.234, 0.263), (0.563, -1.056, 0.417)], 0.068, 6)
    # Split ferrules on the front and rear lines.
    for a,d in ((runs[0][1],runs[0][2]),(runs[1][1],runs[1][2]),
                (runs[2][1],runs[2][2]),(runs[3][2],runs[3][3])):
        for t in (.21,.75):
            c = add(a,mul(sub(d,a),t))
            step = mul(unit(sub(d,a)),.034)
            b.cyl("rustic_cast",sub(c,step),add(c,step),.11,9)
            b.cyl("rustic_steel",add(c,step),add(c,mul(step,1.48)),.115,9)
    # West service ladder bolted to the boiler.
    for x in (-1.059, -0.795):
        b.box("rustic_steel", (x, -0.298, 1.052), (0.054, 0.054, 1.613))
    for i in range(7):
        b.box("iron", (-0.927, -0.303, 0.382+i*0.219), (0.281, 0.051, 0.049))
    b.beam("iron", (-1.059, -0.298, 1.826), (-0.809, 0.058, 1.826), 0.073)


def build_heating_tower():
    """Twin combustion stacks sharing a four-way thermal manifold."""
    m = Model("heating-tower", bake_ao=True)
    b = m.body
    fire = m.part("anim_glow_fire")
    heat = m.part("anim_glow_heat")
    for dx, dy in ((0, 1), (1, 0), (0, -1), (-1, 0)):
        heat_pipe_junction(b, 1.5*dx, 1.5*dy, dx, dy)
    b.box("charcoal", (0, 0, 0.117), (2.383, 2.35, 0.234), bevel=0.096)
    b.box("iron", (0, -0.829, 0.352), (2.107, 0.686, 0.327), bevel=0.056)
    for x, y, r, h in ((-0.821,-1.021,0.265,0.471), (0.935,-0.974,0.299,0.373),
                        (-0.927,0.864,0.344,0.564), (0.887,0.824,0.336,0.671)):
        b.cyl("iron", (x, y, 0.011), (x, y, h), r, 8)
        b.cyl("rustic_steel", (x, y, h), (x, y, h+0.084), r*1.022, 8)
    _heater_stack(b, fire)
    _heater_burner(b, fire)
    _heater_manifold(b, heat)
    return m


# ---------------------------------------------------------------------------
# 3. Lightning Rod (1x1, <= 3,000 tris, ~7.1 tiles tall, anim_lit_strike)
# ---------------------------------------------------------------------------

def build_lightning_rod():
    """Factorio 2.1 HR Fulgora lightning rod: bolted base, 3 surge coils, ceramic sheds & blade."""
    m = Model("lightning-rod")
    b = m.body
    strike = m.part("anim_lit_strike")

    # Heavy bolted cast-iron footing with 4 flared corner anchor pads (~0.90 x 0.88).
    b.box("charcoal", (0.0, 0.0, 0.045), (0.66, 0.66, 0.09))
    for sx, sy in ((-1, -1), (1, -1), (1, 1), (-1, 1)):
        b.beam("iron", (sx * 0.18, sy * 0.18, 0.14), (sx * 0.36, sy * 0.36, 0.04), 0.12, 0.08, up=Z)
        b.cyl("rustic_steel", (sx * 0.36, sy * 0.36, 0.0), (sx * 0.36, sy * 0.36, 0.075), 0.09, 6)
        b.cyl("iron", (sx * 0.36, sy * 0.36, 0.075), (sx * 0.36, sy * 0.36, 0.105), 0.035, 4)
    # Compact SW terminal junction box with tiny red/green insulated jumper leads.
    b.box("rustic_steel", (-0.24, -0.34, 0.14), (0.28, 0.18, 0.22))
    curved_pipe(b, "rustic_red", [(-0.28, -0.26, 0.24), (-0.26, -0.18, 0.36), (-0.16, -0.18, 0.36)], 0.016, n=4, flanges=False)
    curved_pipe(b, "rustic_green", [(-0.18, -0.26, 0.24), (-0.10, -0.22, 0.34), (-0.06, -0.22, 0.28)], 0.016, n=4, flanges=False)

    # Taller capacitor, with the shoulder below the blue arrester coils.
    b.cyl("tarnish", (0,0,.09), (0,0,1.18), .33, 12)
    for z, mat in ((.18,"iron"),(.65,"rustic_steel"),(1.16,"rustic_enamel")):
        b.ring(mat, (0,0,z), (0,0,z+.08), .357,.285,9)
    # Recessed dark cooling slots on drum flanks.
    for ang_deg in (10, 95, 185, 255):
        ra = radians(ang_deg)
        b.box("charcoal", (0.325 * cos(ra), 0.325 * sin(ra), 0.49), (0.04, 0.16, 0.36), rot=(0, 0, ra))
    # Prominent 5-bar charge gauge on south-east face (`anim_lit_strike`!).
    _charge_gauge_bars(b, strike, 0.17, -0.34, 0.49, 1.10, width=0.14, depth=0.04, count=5)

    # Coloured loops on the front junction box continue around the drum,
    # outside the retaining bands and into the lower ends of the arresters.
    for s, mat in ((-1,"rustic_red"), (1,"rustic_green")):
        curved_pipe(b, mat, [(-.26+s*.045,-.40,.22), (-.22,-.39,.37+s*.052),
                             (s*.32,-.30,.40+s*.052), (s*.37,-.19,.64),
                             (s*.30,-.13,1.03)], .023, n=5, bend_r=.068, flanges=False)
    for a in (radians(i*45) for i in range(8)):
        x,y = .318*cos(a),.318*sin(a)
        b.cyl("rustic_enamel", (x,y,1.235), (x,y,1.265), .025, 4)

    # Central bushing under the mast.
    b.cyl("tarnish", (0,0,1.18), (0,0,1.34), .22,10,r2=.16)
    b.cyl("iron", (0,0,1.34), (0,0,1.46), .14,8,r2=.09)
    b.cyl("rustic_copper", (0,0,1.46), (0,0,1.54), .065,6)

    # Three arched steel legs rising around the bushing.
    for k in range(3):
        ang = radians(-48 + k * 120)
        ca, sa = cos(ang), sin(ang)
        leg_pts = [
            (0.32 * ca, 0.32 * sa, 1.20),
            (0.36 * ca, 0.36 * sa, 1.79),
            (0.16 * ca, 0.16 * sa, 2.07),
            (0.09 * ca, 0.09 * sa, 2.86),
        ]
        for i in range(len(leg_pts) - 1):
            b.beam("rustic_steel", leg_pts[i], leg_pts[i + 1], 0.055, 0.055, up=Z)
        # Surge-coil vertical cylinder & white ceramic ball spark-gap at each leg shoulder!
        sx, sy = .42*ca, .42*sa
        b.cyl("iron", leg_pts[1], (sx,sy,1.745), .047, 6)
        curved_pipe(b, "rustic_copper", [(sx,sy,1.74), (sx,sy,1.48),
                                         (.346*ca,.346*sa,1.34), leg_pts[0]],
                    .022, n=5, bend_r=.07, flanges=False)
        b.cyl("fulgora_blue", (sx, sy, 1.72), (sx, sy, 2.08), 0.068, 8)
        b.ring("rustic_copper", (sx, sy, 1.72), (sx, sy, 1.76), 0.078, 0.058, 6)
        b.ring("rustic_copper", (sx, sy, 2.04), (sx, sy, 2.08), 0.078, 0.058, 6)
        b.cyl("rustic_steel", (sx, sy, 2.08), (sx, sy, 2.18), 0.022, 5)
        _uv_sphere(b, "ceramic", (sx, sy, 2.24), 0.068, segs=6, rings=4)
        strike.cyl("arc", (sx, sy, 2.09), (sx, sy, 2.14), 0.052, 6)
    # Triangular ties between the three arrester shoulders.
    for k in range(3):
        a0, a1 = radians(-48 + k * 120), radians(-48 + (k + 1) * 120)
        b.beam("tarnish", (0.40 * cos(a0), 0.40 * sin(a0), 1.78),
               (0.40 * cos(a1), 0.40 * sin(a1), 1.78), 0.075, 0.045, up=Z)

    # Slender tapered steel central mast (`z=2.76..4.76`) & helical grounding cable.
    b.cyl("rustic_steel", (0.0, 0.0, 2.70), (0.0, 0.0, 2.96), 0.125, 8, r2=0.09)
    b.cyl("rustic_enamel", (0.0, 0.0, 2.96), (0.0, 0.0, 3.06), 0.105, 8)
    b.cyl("rustic_steel", (0.0, 0.0, 3.06), (0.0, 0.0, 4.78), 0.068, 8, r2=0.046)
    b.cyl("iron", (0,0,1.28), (0,0,2.74), .041, 6)
    _helix_cable(b, "fulgora_blue", 0,0,1.19,4.84,.108,.069, turns=1.62, steps=24, radius=.026,n=5)

    # Four stacked ceramic disc insulators.
    z_fin = _insulator_stack(b, 0.0, 0.0, 4.78, count=4, disc_r=.113, step=.215, core_r=0.050)
    # Copper blade with strike overlay.
    _lightning_finial(b, strike, 0.0, 0.0, z_fin, height=1.48, width=.085, depth=.072)

    return m


# ---------------------------------------------------------------------------
# 4. Lightning Collector (2x2, <= 10,000 tris, ~8.2 tiles tall, anim_lit_strike)
# ---------------------------------------------------------------------------

def _collector_terminals(b):
    """South bank of standoffs under the cream deck, with return leads to the cans."""
    b.box("iron", (.12,-.63,1.65), (.80,.24,.72), .05)
    b.box("charcoal", (.12,-.752,1.67), (.64,.04,.52))
    for i in range(3):
        x = -.087 + i*.21
        b.cyl("rustic_copper", (x,-.735,1.84), (x,-.90,1.84), .063, 8)
        for y in (-.78,-.84):
            b.cyl("rustic_enamel", (x,y,1.84), (x,y-.032,1.84), .086, 8)
        b.cyl("iron", (x,-.889,1.84), (x,-.936,1.84), .04, 6)
    for x, mat in ((.04,"rustic_green"),(.22,"rustic_red")):
        curved_pipe(b, mat, [(x,-.78,1.83), (x,-.87,1.50), (x+.13,-.86,1.42),
                              (x+.13,-.78,1.22), (x+.08,-.74,1.15)],
                    .03, n=6, bend_r=.065, flanges=False)
    for s in (-1,1):
        x,y = .66*s, .12 if s<0 else .24
        b.cyl("iron", (x,y,1.17),(x,y,1.28),.195,10,r2=.123)
        for i in range(3):
            b.cyl("rustic_olive", (x,y,1.28+i*.084), (x,y,1.36+i*.084),.141,8,r2=.093)
        curved_pipe(b, "rustic_copper", [(x,y,1.51),(x,y,1.75),(.55*s,y,1.92),(.44*s,y,2.13)],
                    .04,n=6,bend_r=.09,flanges=False)
        curved_pipe(b, "fulgora_blue", [(.39*s,.06,2.40),(.74*s,.04,2.47),(.88*s,-.03,1.95),
                                         (.87*s,-.06,1.35), (x,y,1.21)],
                    .041,n=6,bend_r=.15,flanges=False)
        for z in (.44,1.02,1.75):
            b.cyl("tarnish", (.53*s,-.54,z), (.61*s,-.63,z), .042, 6)
    # The red and green cables leave below the charge meter and enter the neck.
    for x,mat in ((-.08,"rustic_red"),(.006,"rustic_green")):
        curved_pipe(b, mat, [(x,-.4,4.39), (x-.06,-.42,4.03), (x-.12,-.27,3.89),
                              (x*.6,-.06,3.73)],.027,n=5,bend_r=.09,flanges=False)


def build_lightning_collector():
    """Factorio 2.1 HR Fulgora lightning collector: 4-leg plinth, charge pod, spire & blade."""
    m = Model("lightning-collector")
    b = m.body
    strike = m.part("anim_lit_strike")

    # Ground base ring & 4 battered riveted steel/iron corner legs (~1.96 x 1.96).
    b.cyl("charcoal", (0.0, 0.0, 0.0), (0.0, 0.0, 0.12), 0.90, 10)
    leg_angles = (radians(-135), radians(-45), radians(45), radians(135))
    for ang in leg_angles:
        ca, sa = cos(ang), sin(ang)
        b.box("iron", (0.82 * ca, 0.82 * sa, 0.12), (0.28, 0.24, 0.24), rot=(0, 0, ang))
        leg_pts = [
            (0.84 * ca, 0.84 * sa, 0.16),
            (0.80 * ca, 0.80 * sa, 1.15),
            (0.68 * ca, 0.68 * sa, 1.92),
            (0.54 * ca, 0.54 * sa, 2.34),
        ]
        for i in range(len(leg_pts) - 1):
            b.beam("rustic_steel", leg_pts[i], leg_pts[i + 1], 0.12, 0.11, up=Z)
        # Mid-height riveted bracket plate on outer leg face.
        b.box("tarnish", (0.76 * ca, 0.76 * sa, 1.24), (0.14, 0.22, 0.28), rot=(0, 0, ang))

    # Two continuous curved rails hold the slotted guard at the foot.
    angles = [radians(-177+i*10) for i in range(11)]
    for z in (.14,.49):
        b.pipe("tarnish", [(.91*cos(a),.91*sin(a),z) for a in angles], .036,n=6)
    for a in angles:
        b.box("rustic_steel", (.91*cos(a),.91*sin(a),.315), (.075,.065,.36), rot=(0,0,a))
    for a in angles[::5]:
        b.beam("iron", (.91*cos(a),.91*sin(a),.16), (.78*cos(a),.78*sin(a),.065), .072,.05)
    # Corrugated oxide/copper bellows earthing hose looping to SE cast-iron ground foot pad.
    b.cyl("iron", (0.74, -0.76, 0.0), (0.74, -0.76, 0.18), 0.22, 8, r2=0.14)
    b.cyl("tarnish", (0.74, -0.76, 0.18), (0.74, -0.76, 0.30), 0.12, 8)
    _bellows_hose(
        b, "rust_smooth",
        [(0.34, -0.62, 0.42), (0.50, -0.78, 0.56), (0.64, -0.80, 0.36), (0.74, -0.76, 0.28)],
        0.072, segs=6, amp=0.15,
    )

    # Massive central fulgora_blue capacitor drum (`z=0.12..1.98`, `r=0.62`) + side drums.
    b.cyl("fulgora_blue", (0.0, 0.0, 0.12), (0.0, 0.0, 1.98), 0.62, 10)
    b.ring("iron", (0.0, 0.0, 0.92), (0.0, 0.0, 1.02), 0.65, 0.58, 10)
    b.ring("rustic_copper", (0.0, 0.0, 1.72), (0.0, 0.0, 1.82), 0.66, 0.58, 10)
    # Stepped olive bushing cone inside upper deck.
    b.cyl("rustic_olive", (0.0, 0.0, 1.98), (0.0, 0.0, 2.24), 0.42, 8, r2=0.22)
    # Side secondary copper/fulgora_blue capacitor canisters.
    for cx_d, cy_d, mat_d in ((-0.68, 0.12, "fulgora_blue"), (0.66, 0.24, "fulgora_blue"), (0.28, -0.68, "tarnish")):
        b.cyl(mat_d, (cx_d, cy_d, 0.16), (cx_d, cy_d, 1.18), 0.22, 8)
        b.ring("rustic_copper", (cx_d, cy_d, 0.56), (cx_d, cy_d, 0.63), 0.24, 0.20, 6)
        b.ring("iron", (cx_d, cy_d, 1.14), (cx_d, cy_d, 1.22), 0.23, 0.18, 6)
    # Small indicator terminal lamp & red/green jumper wires on front-SW drum flank.
    b.box("rustic_steel", (-0.30, -0.58, 0.72), (0.30, 0.16, 0.30))
    strike.cyl("arc", (-0.22, -0.66, 0.72), (-0.22, -0.71, 0.72), 0.055, 6)
    curved_pipe(b, "rustic_red", [(-0.46, -0.54, 0.70), (-0.54, -0.58, 0.44), (-0.30, -0.62, 0.38)], 0.022, n=4, flanges=False)
    curved_pipe(b, "rustic_green", [(-0.14, -0.62, 0.62), (0.06, -0.64, 0.42), (0.22, -0.62, 0.56)], 0.022, n=4, flanges=False)

    _collector_terminals(b)

    # Chamfered octagonal upper shoulder deck (`z=2.08..2.40`).
    b.cyl("tarnish", (0,0,2.08),(0,0,2.32), .805, 8, r2=.76)
    b.cyl("rustic_enamel", (0,0,2.32),(0,0,2.40), .782, 8, r2=.75)
    _bolt_ring(b, "iron", 0,0,2.40,.636,count=12,br=.041,h=.043)
    for a in leg_angles:
        ca, sa = cos(a),sin(a)
        b.beam("rustic_enamel", (.79*ca,.79*sa,2.04), (.55*ca,.55*sa,2.465), .156,.079)
        b.beam("tarnish", (.54*ca,.54*sa,2.42), (.276*ca,.276*sa,3.12), .118,.086)
        b.cyl("iron", (.74*ca,.74*sa,2.15), (.82*ca,.82*sa,2.15), .056, 6)
    b.ring("iron", (0.0, 0.0, 2.04), (0.0, 0.0, 2.12), 0.80, 0.62, 8)
    b.cyl("charcoal", (0.0, 0.0, 2.34), (0.0, 0.0, 2.44), 0.42, 8)
    # 3 angled ceramic spark-gap ball standoffs protruding from shoulder edges.
    for ang_deg in (148, -18, 250):
        ra = radians(ang_deg)
        ca, sa = cos(ra), sin(ra)
        p0 = (0.58 * ca, 0.58 * sa, 2.34)
        p1 = (0.80 * ca, 0.80 * sa, 2.66)
        b.cyl("rustic_steel", p0, p1, 0.032, 5)
        b.cyl("fulgora_blue", add(p0, mul(sub(p1, p0), 0.25)), add(p0, mul(sub(p1, p0), 0.68)), 0.062, 6)
        _uv_sphere(b, "rustic_enamel", p1, 0.072, segs=6, rings=3)
        strike.cyl("arc", add(p0, mul(sub(p1, p0), 0.68)), add(p0, mul(sub(p1, p0), 0.80)), 0.056, 5)

    # Tapered 4-legged open X-braced steel lattice mast (`z=2.38..4.14`).
    z_levels = (2.38, 3.24, 4.16)
    r_levels = (0.48, 0.30, 0.22)
    for k in range(4):
        ang = leg_angles[k]
        nxt = leg_angles[(k + 1) % 4]
        for i in range(len(z_levels) - 1):
            p0 = (r_levels[i] * cos(ang), r_levels[i] * sin(ang), z_levels[i])
            p1 = (r_levels[i + 1] * cos(ang), r_levels[i + 1] * sin(ang), z_levels[i + 1])
            q0 = (r_levels[i] * cos(nxt), r_levels[i] * sin(nxt), z_levels[i])
            q1 = (r_levels[i + 1] * cos(nxt), r_levels[i + 1] * sin(nxt), z_levels[i + 1])
            b.beam("rustic_steel", p0, p1, 0.068, 0.068, up=Z)
            b.beam("iron", p0, q0, 0.055, 0.045, up=Z)
            b.beam("tarnish", p0, q1, 0.036, 0.036, up=Z)
    # Bundled vertical power core cables rising up through the open lattice neck.
    for cx_c, cy_c, mat_c in ((-0.08, -0.05, "fulgora_blue"), (0.08, -0.05, "rustic_copper"),
                              (-0.05, 0.08, "rustic_green"), (0.06, 0.07, "rustic_red")):
        b.cyl(mat_c, (cx_c, cy_c, 2.18), (cx_c * 0.7, cy_c * 0.7, 4.24), 0.038, 5)

    # Elevated mid weathered steel capacitor/charge pod (`z=4.14..5.52`).
    b.cyl("iron", (0.0, 0.0, 4.10), (0.0, 0.0, 4.26), 0.30, 8, r2=0.38)
    b.cyl("rustic_enamel", (0,0,4.26), (0,0,5.26), .38, 10)
    b.cyl("tarnish", (0.0, 0.0, 5.26), (0.0, 0.0, 5.46), 0.38, 10, r2=0.26)
    b.ring("iron", (0.0, 0.0, 4.28), (0.0, 0.0, 4.36), 0.41, 0.35, 8)
    b.ring("rustic_copper", (0.0, 0.0, 5.22), (0.0, 0.0, 5.32), 0.41, 0.34, 8)
    # 4 vertical arched steel cage brackets gripping the mid pod shoulders.
    for ang in leg_angles:
        ca, sa = cos(ang), sin(ang)
        b.beam("rustic_steel", (0.40 * ca, 0.40 * sa, 4.30), (0.40 * ca, 0.40 * sa, 5.24), 0.055, 0.06, up=Z)
        b.beam("rustic_steel", (0.40 * ca, 0.40 * sa, 5.24), (0.14 * ca, 0.14 * sa, 5.84), 0.048, 0.05, up=Z)
    # Prominent vertical 5-bar charge indicator window on south face of the mid pod!
    _charge_gauge_bars(b, strike, 0.0, -0.385, 4.38, 5.14, width=0.19, depth=0.05, count=5)
    # Stacked copper induction collar rings crowning the mid pod (`z=5.46..5.90`).
    for zr in (5.52, 5.66, 5.80):
        b.ring("rustic_copper", (0.0, 0.0, zr - 0.032), (0.0, 0.0, zr + 0.032), 0.20, 0.11, 8)
    b.cyl("iron", (0,0,5.44), (0,0,5.91), .119, 8)

    # Upper mast, spiraling lead, 4 ceramic disc sheds & spearhead blade (`z=5.82..8.22`).
    b.cyl("rustic_steel", (0.0, 0.0, 5.44), (0.0, 0.0, 6.00), 0.10, 8, r2=0.065)
    _helix_cable(b, "fulgora_blue", 0.0, 0.0, 5.54, 6.84, 0.16, 0.08, turns=1.4, steps=12, radius=0.022, n=4)
    z_fin = _insulator_stack(b, 0.0, 0.0, 6.00, count=4, disc_r=.125, step=.213, core_r=0.054)
    _lightning_finial(b, strike, 0.0, 0.0, z_fin, height=1.42, width=.088, depth=.078)

    return m


# ---------------------------------------------------------------------------
# 5. Fusion Reactor (6x6, <= 10,500 tris, 4 Zenith coolant ports, plasma glow)
# ---------------------------------------------------------------------------

def build_fusion_reactor(profile="zenith"):
    """Factorio 2.1 HR Aquilo toroidal tokamak fusion reactor with 4 Zenith coolant ports.

    At work its plasma shows as in Factorio (fusion-reactor-glow.png): a long slit across the ring between every two
    coils, slits round the column, the crown and the four mouths to the generators."""
    m = Model("fusion-reactor", seconds=2.4)
    b = m.body
    glow = m.part("anim_glow_plasma")

    # 4 Zenith-profile fluid coolant couplings facing outward at (+/-3.0, +/-1.5, 0.50).
    coolant_ports = (
        ((-3.0, 1.5), (-1, 0)),
        ((-3.0, -1.5), (-1, 0)),
        ((3.0, 1.5), (1, 0)),
        ((3.0, -1.5), (1, 0)),
    )
    for face, normal in coolant_ports:
        coupling(b, face, normal, profile, horizontal=True)
        nx, ny = normal
        # Transition duct straight back into the torus cryostat ring (never past face!).
        cx_i, cy_i = face[0] - nx * 0.56, face[1] - ny * 0.56
        b.cyl("iron", (face[0] - nx * 0.24, face[1] - ny * 0.24, 0.50), (cx_i, cy_i, 0.50), 0.30, 10)
        b.box("tarnish", (face[0] - nx * 0.48, face[1] - ny * 0.48, 0.24), (0.56, 0.62, 0.48))
        b.ring("rustic_steel", (face[0] - nx * 0.42, face[1] - ny * 0.42, 0.50),
               (face[0] - nx * 0.50, face[1] - ny * 0.50, 0.50), 0.36, 0.26, 10)

    # 4 N/S plasma transfer housings strictly flush inside y = +/-3.00!
    for sy in (-1, 1):
        for sx in (-1.5, 1.5):
            fy = sy * 3.0
            # Chamfered outer steel/cream housing flush with tile edge y = +/-3.0.
            b.box("fulgora_blue", (sx, fy - sy * 0.39, 0.58), (1.06, 0.74, 1.16))
            b.box("rustic_enamel", (sx, fy - sy * 0.42, 1.10), (0.86, 0.60, 0.20))
            # Its collar and lip, flush with the tile's edge, and the plasma's mouth a hair inside the lip.
            b.box("iron", (sx, fy - sy * 0.09, 0.56), (0.84, 0.156, 0.84))
            b.ring("rustic_steel", (sx, fy - sy * 0.002, 0.56), (sx, fy - sy * 0.16, 0.56), 0.34, 0.27, 12)
            mouth(glow, (sx, fy - sy * 0.007, 0.56), (0, sy, 0), 0.25)
            # What shows of it from above once a generator stands against the port: a slit to either side of the hood.
            for side in (-1, 1):
                slit(b, glow, [((sx + side * 0.475, fy - sy * y, 1.16), (0, 0, 1)) for y in (0.70, 0.12)],
                     (1, 0, 0), 0.025, "iron")
            # Upper louver cooling grille bars over the transfer housing.
            for ky in (-0.54, -0.38, -0.22):
                b.box("charcoal", (sx, fy + sy * ky, 1.21), (0.64, 0.05, 0.03))

    # Heavy structural plinth base ring sitting strictly grounded at z=0.0.
    b.ring("charcoal", (0.0, 0.0, 0.0), (0.0, 0.0, 0.36), 2.74, 0.90, 20)
    b.cyl("tarnish", (0.0, 0.0, 0.0), (0.0, 0.0, 0.24), 1.38, 12)
    # Four radial iron structural footing pads at cardinal directions.
    for ang_deg in (0, 90, 180, 270):
        ra = radians(ang_deg)
        b.box("iron", (2.34 * cos(ra), 2.34 * sin(ra), 0.20), (0.94, 0.92, 0.40), rot=(0, 0, ra))

    # -----------------------------------------------------------------------
    # Heavy toroidal cryostat torus ring (fulgora_blue, 12 magnetic coils)
    # -----------------------------------------------------------------------
    maj_r, min_rx, min_rz, tor_z = 1.96, 0.72, 0.66, 1.18
    _torus_ring(b, "fulgora_blue", (0.0, 0.0, tor_z), maj_r, min_rx, min_rz, segs_u=20, segs_v=8)
    # Lower armored skirt drum directly under the torus connecting it firmly to the plinth.
    b.ring("tarnish", (0.0, 0.0, 0.34), (0.0, 0.0, 0.88), maj_r + 0.56, maj_r - 0.56, 20)
    # Circumferential copper magnetic feed bus ring along outer torus waist.
    _torus_ring(b, "rustic_copper", (0.0, 0.0, tor_z - 0.14), maj_r + min_rx + 0.03, 0.055, 0.055, segs_u=20, segs_v=5)
    _torus_ring(b, "rustic_brass", (0.0, 0.0, tor_z + 0.24), maj_r + min_rx + 0.02, 0.048, 0.048, segs_u=20, segs_v=5)

    # 12 heavy radial magnetic field coil ribs + recessed plasma viewing slots between them!
    for k in range(12):
        ang = k * tau / 12
        ca, sa = cos(ang), sin(ang)
        # Sleek continuous arched C-rib flange wrapping the torus cross section.
        rib_pts = []
        for iv in range(6):
            va = radians(-36 + iv * 44)
            rr = maj_r + (min_rx + 0.05) * cos(va)
            zz = tor_z + (min_rz + 0.05) * sin(va)
            rib_pts.append((rr * ca, rr * sa, zz))
        rmat = "iron" if k % 2 == 0 else "rustic_steel"
        for iv in range(len(rib_pts) - 1):
            b.beam(rmat, rib_pts[iv], rib_pts[iv + 1], 0.19, 0.16, up=Z)
        # A plasma slit across the ring halfway between two coils, from its outer flank up over the shoulder.
        pang = ang + tau / 24
        pca, psa = cos(pang), sin(pang)
        path = []
        # (At the four corners a hose crosses the ring's inner side, and the south-east pot's comes down on it.)
        for iv in range(3 if k == 10 else 4 if k % 3 == 1 else 5):
            va = radians(22 + iv * 22)
            cv, sv = cos(va), sin(va)
            path.append((((maj_r + min_rx * cv) * pca, (maj_r + min_rx * cv) * psa, tor_z + min_rz * sv),
                         unit((cv * pca / min_rx, cv * psa / min_rx, sv / min_rz))))
        slit(b, glow, path, (-psa, pca, 0), 0.10, "iron")
        # Radial copper cooling jumper descending from coil crown into inner reactor pit.
        curved_pipe(
            b, "rustic_copper",
            [((maj_r - 0.55) * ca, (maj_r - 0.55) * sa, tor_z + 0.16),
             (1.16 * ca, 1.16 * sa, tor_z - 0.18),
             (0.92 * ca, 0.92 * sa, 0.62)],
            0.048, n=5, bend_r=0.10, flanges=False,
        )

    # 4 small vertical turret vents/sensor caps perched atop torus shoulder (matching ref-north.png).
    for ang_deg in (-125, -48, 38, 138):
        ra = radians(ang_deg)
        vx, vy = 1.98 * cos(ra), 1.98 * sin(ra)
        b.cyl("fulgora_blue", (vx, vy, tor_z + 0.54), (vx, vy, tor_z + 0.94), 0.22, 10)
        b.cyl("rustic_steel", (vx, vy, tor_z + 0.94), (vx, vy, tor_z + 1.06), 0.24, 10, r2=0.18)
        b.cyl("charcoal", (vx, vy, tor_z + 1.06), (vx, vy, tor_z + 1.12), 0.14, 8)
        b.ring("rustic_copper", (vx, vy, tor_z + 0.68), (vx, vy, tor_z + 0.74), 0.245, 0.20, 8)

    # -----------------------------------------------------------------------
    # 4 Corner side cryo tanks: 2 tall SW/SE cream pots + 2 NW/NE olive domes
    # -----------------------------------------------------------------------
    for sx in (-1, 1):
        # Tall iconic SW & SE fulgora_cream vertical capacitor pots (matching ref-north.png!).
        tx_p, ty_p = sx * 2.02, -2.02
        b.cyl("tarnish", (tx_p, ty_p, 0.0), (tx_p, ty_p, 0.34), 0.44, 12)
        b.cyl("rustic_enamel", (tx_p, ty_p, 0.34), (tx_p, ty_p, 2.52), 0.42, 12)
        _uv_sphere(b, "rustic_enamel", (tx_p, ty_p, 2.52), 0.42, segs=12, rings=5, z_clip=0.0)
        b.ring("iron", (tx_p, ty_p, 1.06), (tx_p, ty_p, 1.14), 0.445, 0.40, 12)
        b.ring("iron", (tx_p, ty_p, 2.28), (tx_p, ty_p, 2.38), 0.445, 0.40, 12)
        # Vertical slatted crown rim + side relay panel box.
        b.box("iron", (tx_p + sx * 0.36, ty_p - 0.14, 1.54), (0.16, 0.28, 0.44))
        b.box("charcoal", (tx_p + sx * 0.44, ty_p - 0.14, 1.54), (0.04, 0.18, 0.30))
        # Curved copper jumper pipe looping from pot crown into torus shoulder.
        curved_pipe(
            b, "rustic_copper",
            [(tx_p, ty_p, 2.94), (tx_p * 0.88, ty_p * 0.86, 2.74), (tx_p * 0.78, ty_p * 0.68, 1.82)],
            0.058, n=6, bend_r=0.14, flanges=False,
        )
        # Rear NW & NE rounded olive ballast/cryo domes feeding brass bellows ducts inward!
        dx_b, dy_b = sx * 2.08, 2.08
        b.cyl("iron", (dx_b, dy_b, 0.0), (dx_b, dy_b, 0.56), 0.54, 10)
        _uv_sphere(b, "rustic_olive", (dx_b, dy_b, 1.24), 0.58, segs=10, rings=6)
        b.ring("rustic_steel", (dx_b, dy_b, 1.20), (dx_b, dy_b, 1.28), 0.61, 0.54, 10)
        _bellows_hose(
            b, "rustic_brass",
            [(dx_b - sx * 0.42, dy_b - 0.34, 1.38), (sx * 1.34, 1.38, 1.72), (sx * 0.96, 0.94, 1.58)],
            0.105, segs=6, amp=0.14,
        )

    # -----------------------------------------------------------------------
    # Tall central vertical solenoid core tower (~4.88 tiles tall)
    # -----------------------------------------------------------------------
    b.cyl("iron", (0.0, 0.0, 0.22), (0.0, 0.0, 1.18), 1.16, 16, r2=1.00)
    b.cyl("fulgora_blue", (0.0, 0.0, 1.18), (0.0, 0.0, 2.68), 1.00, 16, r2=0.90)
    b.cyl("fulgora_blue", (0.0, 0.0, 2.68), (0.0, 0.0, 4.18), 0.90, 16, r2=0.78)
    b.ring("iron", (0.0, 0.0, 1.84), (0.0, 0.0, 1.98), 1.04, 0.92, 16)
    b.ring("rustic_steel", (0.0, 0.0, 2.64), (0.0, 0.0, 2.76), 0.96, 0.86, 16)
    b.ring("iron", (0.0, 0.0, 3.68), (0.0, 0.0, 3.80), 0.86, 0.76, 16)

    # Iconic tall vertical fulgora_cream cryostat shield cladding on SW/front & NE crown!
    for ang_deg, z0, z1, r_sh, w_sh in (
        (-112, 1.86, 4.04, 0.94, 0.56),
        (58, 2.52, 4.24, 0.88, 0.52),
    ):
        ra = radians(ang_deg)
        b.box("rustic_enamel", (r_sh * cos(ra), r_sh * sin(ra), (z0 + z1) * 0.5),
              (0.24, w_sh, z1 - z0), bevel=0.04, rot=(0, 0, ra))
        b.cyl("charcoal", ((r_sh + 0.12) * cos(ra), (r_sh + 0.12) * sin(ra), z1 - 0.52),
              ((r_sh + 0.15) * cos(ra), (r_sh + 0.15) * sin(ra), z1 - 0.52), 0.11, 8)
    # Upright plasma slits round the column, in the bays between its hoops: low ones, and high ones where no cladding is.
    for z0, z1, r0, r1, angles in ((2.05, 2.56, 1.18, 2.68, (-78, -56, -12, 14, 84, 118, 166, 194)),
                                   (2.84, 3.60, 2.68, 4.18, (-66, -8, 100, 172))):
        top, bottom = ((1.00, 0.90) if r0 < 2 else (0.90, 0.78))
        for ang_deg in angles:
            # (On the flats of the column's sixteen sides.)
            ra = radians(22.5 * round(ang_deg / 22.5 - 0.5) + 11.25)
            ca, sa = cos(ra), sin(ra)
            path = []
            for z in (z0, z1):
                rr = (top + (bottom - top) * (z - r0) / (r1 - r0)) * cos(pi / 16)
                path.append(((rr * ca, rr * sa, z), (ca, sa, 0)))
            slit(b, glow, path, (-sa, ca, 0), 0.06, "iron")
    # Copper vertical bus bars & arched top crown jumper pipes on the solenoid!
    for ang_deg in (-145, -35, 145):
        ra = radians(ang_deg)
        ca, sa = cos(ra), sin(ra)
        curved_pipe(
            b, "rustic_copper",
            [(0.96 * ca, 0.96 * sa, 1.88), (1.02 * ca, 1.02 * sa, 3.08),
             (0.86 * ca, 0.86 * sa, 4.26), (0.34 * ca, 0.34 * sa, 4.54)],
            0.048, n=5, bend_r=0.14, flanges=False,
        )
    # Slatted circular crown ring & stepped ceramic feedthrough finial (`z=4.18..4.94`).
    b.ring("rustic_steel", (0.0, 0.0, 4.14), (0.0, 0.0, 4.38), 0.80, 0.42, 16)
    b.cyl("charcoal", (0.0, 0.0, 4.16), (0.0, 0.0, 4.30), 0.46, 12)
    for i in range(12):  # an open ring of light round the finial's foot
        a0, a1 = tau * i / 12, tau * (i + 1) / 12
        glow.face("plasma", [(0.26 * cos(a0), 0.26 * sin(a0), 4.325), (0.40 * cos(a0), 0.40 * sin(a0), 4.325),
                             (0.40 * cos(a1), 0.40 * sin(a1), 4.325), (0.26 * cos(a1), 0.26 * sin(a1), 4.325)])
    b.cyl("rustic_enamel", (0.0, 0.0, 4.28), (0.0, 0.0, 4.62), 0.24, 10, r2=0.18)
    b.cyl("rustic_enamel", (0.0, 0.0, 4.62), (0.0, 0.0, 4.90), 0.15, 8, r2=0.11)
    b.ring("iron", (0.0, 0.0, 4.56), (0.0, 0.0, 4.64), 0.27, 0.17, 10)

    # Shrouded subtle axial cryo cooling fan spinning on top of the south-west inner deck well.
    fx, fy, fz = -0.92, -0.88, 1.62
    b.cyl("iron", (fx, fy, 0.36), (fx, fy, fz - 0.08), 0.30, 10)
    b.ring("rustic_steel", (fx, fy, fz - 0.10), (fx, fy, fz + 0.08), 0.34, 0.27, 10)
    b.cyl("charcoal", (fx, fy, fz - 0.10), (fx, fy, fz - 0.05), 0.27, 10)
    fan = m.part("CryoFan", pivot=(fx, fy, fz), axis=Z, motion=lambda t: (O, 2 * tau * t))
    fan.cyl("rustic_steel", (fx, fy, fz - 0.05), (fx, fy, fz + 0.05), 0.08, 8)
    fan.cyl("rustic_copper", (fx, fy, fz + 0.05), (fx, fy, fz + 0.07), 0.045, 6)
    for k in range(4):
        a = k * tau / 4
        fan.box("rustic_chrome", (fx + 0.16 * cos(a), fy + 0.16 * sin(a), fz), (0.18, 0.085, 0.016), rot=(0.38, 0.0, a))

    check_glow(m)
    return m


# ---------------------------------------------------------------------------
# Verification & CLI entry point
# ---------------------------------------------------------------------------

def _verify_model(m):
    """Sanity-check triangle count, non-degenerate faces, normals & UVs."""
    tris = 0
    swatches = set()
    names = [p.name for p in m.parts]
    assert len(names) == len(set(names)), f"duplicate part names in {m.name}: {names}"
    for p in m.parts:
        assert p.groups, f"empty part {p.name} in {m.name}"
        for _, (verts, idxs) in p.groups.items():
            tris += len(idxs) // 3
            for i in range(0, len(idxs), 3):
                a, b, c = [verts[k][0] for k in idxs[i:i + 3]]
                n = cross(sub(b, a), sub(c, a))
                assert dot(n, n) > 1e-20, f"degenerate tri in {m.name}/{p.name}"
            for _, n, uv in verts:
                assert abs(dot(n, n) - 1.0) < 1e-4, f"non-unit normal in {m.name}/{p.name}"
                assert all(0.0 <= v <= 1.0 for v in uv), f"bad uv in {m.name}/{p.name}: {uv}"
                swatches.add(int(16 * uv[0]) + 16 * int(16 * uv[1]))
    assert len(swatches) <= 16, f"{m.name} uses {len(swatches)} swatches (>16)"
    return tris, len(swatches)


def build_all(out_dir=PACK):
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    all_models = [
        build_steel_furnace(),
        build_heating_tower(),
        build_lightning_rod(),
        build_lightning_collector(),
        build_fusion_reactor(),
    ]
    for m in all_models:
        tris, sw = _verify_model(m)
        m.save(out_dir / f"{m.name}.glb")
        print(f"{m.name:24s}  {tris:6d} tris  {sw:2d} swatches  parts={[p.name for p in m.parts]}")
    print(f"Exported {len(all_models)} GLBs to {out_dir}")


if __name__ == "__main__":
    build_all()
