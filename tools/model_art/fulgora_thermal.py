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

from fittings import coupling
from forge import Model, O, X, Y, Z, add, basis, cross, dot, mul, rotate, sub, unit
from mechanisms import curved_pipe
from power_grid import _bellows_hose, _cubic_curve, _uv_sphere

ROOT = Path(__file__).resolve().parents[2]
PACK = ROOT / "model-packs" / "foundry"


# ---------------------------------------------------------------------------
# Shared geometry helpers (pure forge + math, <=16 swatches per GLB)
# ---------------------------------------------------------------------------

def _heat_pipe_junction(p, x, y, dx, dy):
    """Twin copper heat-pipe socket flush at tile edge matching orbital_infra.py heat-pipe."""
    # Exact heat-pipe cross-section: side=+-0.09, z=0.085, r=0.076, brass saddle 0.28x0.06.
    nx, ny = -dy, dx
    p0 = (x - dx * 0.62, y - dy * 0.62, 0.085)
    p1 = (x, y, 0.085)
    is_x = abs(dx) > abs(dy)
    # Brass saddle plate under twin copper bars (kept strictly flush at tile boundary).
    cx_s, cy_s = x - dx * 0.31, y - dy * 0.31
    p.box("rustic_brass", (cx_s, cy_s, 0.03), (0.62 if is_x else 0.28, 0.28 if is_x else 0.62, 0.06))
    for side in (-0.09, 0.09):
        a = (p0[0] + nx * side, p0[1] + ny * side, 0.085)
        b = (p1[0] + nx * side, p1[1] + ny * side, 0.085)
        p.cyl("rustic_copper", a, b, 0.076, 8)
    # Bolted cast-iron socket collar slightly recessed inward so bars project flush to edge.
    cx, cy = x - dx * 0.14, y - dy * 0.14
    p.box("iron", (cx, cy, 0.095), (0.20 if is_x else 0.40, 0.40 if is_x else 0.20, 0.19))
    p.box("charcoal", (cx + dx * 0.08, cy + dy * 0.08, 0.09), (0.04 if is_x else 0.30, 0.30 if is_x else 0.04, 0.15))
    for kx in (-1, 1):
        bx = cx + (0.0 if is_x else kx * 0.14)
        by = cy + (kx * 0.14 if is_x else 0.0)
        p.cyl("rustic_steel", (bx, by, 0.185), (bx, by, 0.205), 0.018, 4)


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
        part.cyl("rustic_enamel", (cx, cy, zc - 0.030), (cx, cy, zc + 0.034), disc_r, 10, r2=disc_r * 0.78)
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
            body.face("rustic_copper" if k in (0, 3) else "rust_smooth", [a_pts[k], a_pts[kn], b_pts[kn], b_pts[k]])
    tip_pt = (cx, cy, z_tip)
    top_pts = [(cx - width * 0.18, cy, z_tip - 0.04), (cx, cy - depth * 0.22, z_tip - 0.04),
               (cx + width * 0.18, cy, z_tip - 0.04), (cx, cy + depth * 0.22, z_tip - 0.04)]
    for k in range(4):
        kn = (k + 1) % 4
        body.face("rustic_copper", [top_pts[k], top_pts[kn], tip_pt])

    # anim_lit_strike glow tip & thin discharge collar wrapping the spearhead tip.
    strike.cyl("arc", (cx, cy, z_kink + 0.04), (cx, cy, z_kink + 0.11), width * 0.72, 8)
    strike.cyl("cyan", (cx, cy, z_mid), (cx, cy, z_tip + 0.06), width * 0.42, 8, r2=0.012)
    strike.cyl("arc", (cx, cy, z_base + 0.02), (cx, cy, z_base + 0.07), width * 0.78, 8)


def _charge_gauge_bars(body, strike, cx, cy, z_bot, z_top, width=0.14, depth=0.03, face="-y", count=5):
    """Recessed 5-bar Fulgora cyan/arc charge indicator window."""
    h = z_top - z_bot
    pad = 0.035
    if face == "-y":
        body.box("iron", (cx, cy, (z_bot + z_top) * 0.5), (width + 0.07, depth + 0.04, h + 0.08))
        body.box("charcoal", (cx, cy - depth * 0.52, (z_bot + z_top) * 0.5), (width, 0.02, h))
        step = (h - pad * 2) / count
        for i in range(count):
            zi = z_bot + pad + (i + 0.5) * step
            strike.box("arc" if i % 2 == 0 else "cyan", (cx, cy - depth * 0.70, zi),
                       (width * 0.80, 0.018, step * 0.64))
    else:
        body.box("iron", (cx, cy, (z_bot + z_top) * 0.5), (depth + 0.04, width + 0.07, h + 0.08))
        body.box("charcoal", (cx + depth * 0.52, cy, (z_bot + z_top) * 0.5), (0.02, width, h))
        step = (h - pad * 2) / count
        for i in range(count):
            zi = z_bot + pad + (i + 0.5) * step
            strike.box("arc" if i % 2 == 0 else "cyan", (cx + depth * 0.70, cy, zi),
                       (0.018, width * 0.80, step * 0.64))


def _bolt_ring(part, mat, cx, cy, z, r, count=8, br=0.022, h=0.03, sides=6):
    for i in range(count):
        a = i * tau / count
        bx, by = cx + r * cos(a), cy + r * sin(a)
        part.cyl(mat, (bx, by, z), (bx, by, z + h), br, sides)


# ---------------------------------------------------------------------------
# 1. Steel Furnace (2x2, <= 3,600 tris, south fire mouth at (0, -0.72, 0.42))
# ---------------------------------------------------------------------------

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

    # Heavy riveted south firebox surround aligned to working_glow.gd Z-up (0.0, -0.72, 0.42).
    b.box("rustic_steel", (0.0, -0.60, 0.42), (1.06, 0.26, 0.62), bevel=0.045)
    b.box("iron", (0.0, -0.69, 0.42), (0.94, 0.10, 0.50))
    # Deep recessed firebox cavity framing & glowing ember bed visible through iron grate bars.
    b.box("charcoal", (0.0, -0.59, 0.42), (0.76, 0.18, 0.34))
    glow.box("hot", (0.0, -0.61, 0.42), (0.70, 0.08, 0.29))
    glow.box("molten", (0.0, -0.64, 0.34), (0.64, 0.05, 0.14))
    # Refractory firebox lip & sill right below the opening.
    b.box("refractory", (0.0, -0.69, 0.22), (0.82, 0.14, 0.06))
    # 4 vertical cast-iron grate bars guarding the recessed molten fire mouth.
    for gx in (-0.24, -0.08, 0.08, 0.24):
        b.box("iron", (gx, -0.715, 0.42), (0.036, 0.034, 0.34))
    # Horizontal sill frame & top bezel lip across south mouth (flush at y=-0.73).
    b.box("rustic_steel", (0.0, -0.725, 0.59), (0.86, 0.04, 0.055))
    b.box("rustic_steel", (0.0, -0.725, 0.25), (0.86, 0.04, 0.05))
    # Small rivets along the firebox bezel frame.
    for rx in (-0.38, -0.19, 0.0, 0.19, 0.38):
        b.cyl("rustic_steel", (rx, -0.74, 0.635), (rx, -0.755, 0.635), 0.016, 4)
        b.cyl("rustic_steel", (rx, -0.74, 0.205), (rx, -0.755, 0.205), 0.016, 4)

    # -----------------------------------------------------------------------
    # East (+X) tall bulbous riveted chimney stack (~2.48 tiles tall)
    # -----------------------------------------------------------------------
    ex, ey = 0.50, 0.14
    b.cyl("iron", (ex, ey, 0.12), (ex, ey, 0.52), 0.36, 12, r2=0.49)
    b.cyl("tarnish", (ex, ey, 0.52), (ex, ey, 0.96), 0.49, 12, r2=0.45)
    b.cyl("iron", (ex, ey, 0.96), (ex, ey, 1.24), 0.45, 12, r2=0.33)
    # Rolled riveted collar around waist of chimney belly.
    b.ring("rustic_steel", (ex, ey, 0.94), (ex, ey, 1.04), 0.50, 0.43, 12)
    _bolt_ring(b, "rustic_steel", ex, ey, 1.02, 0.47, count=8, br=0.018, h=0.025, sides=4)
    # Tapered tall upper flue stack rising to z=2.44 with thick rolled black lip.
    b.cyl("iron", (ex, ey, 1.24), (ex, ey, 1.88), 0.33, 12, r2=0.25)
    b.cyl("tarnish", (ex, ey, 1.88), (ex, ey, 2.38), 0.25, 12, r2=0.21)
    b.ring("rustic_steel", (ex, ey, 1.56), (ex, ey, 1.63), 0.305, 0.275, 12)
    b.ring("iron", (ex, ey, 2.34), (ex, ey, 2.48), 0.235, 0.175, 12)
    b.cyl("charcoal", (ex, ey, 2.28), (ex, ey, 2.37), 0.175, 10)
    # Subtle vertical rivet seam flange on the chimney stack front face.
    b.box("rustic_steel", (ex, ey - 0.27, 1.86), (0.045, 0.03, 0.96), rot=(0.08, 0.0, 0.0))
    for rz in (1.42, 1.72, 2.02, 2.24):
        rr = 0.31 - (rz - 1.35) * 0.10
        b.cyl("rustic_steel", (ex - 0.05, ey - rr, rz), (ex - 0.05, ey - rr - 0.025, rz), 0.014, 4)
        b.cyl("rustic_steel", (ex + 0.05, ey - rr, rz), (ex + 0.05, ey - rr - 0.025, rz), 0.014, 4)
    # Small side bolted access plate on east chimney upper neck.
    b.box("rustic_steel", (ex - 0.26, ey - 0.06, 1.84), (0.05, 0.18, 0.24))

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
    b.cyl("tarnish", (wx2, wy2, 0.12), (wx2, wy2, 1.26), 0.42, 12)
    b.cyl("tarnish", (wx2, wy2, 1.26), (wx2, wy2, 1.56), 0.42, 12, r2=0.26)
    b.cyl("iron", (wx2, wy2, 1.56), (wx2, wy2, 1.66), 0.26, 10, r2=0.14)
    for zr in (0.72, 1.22):
        b.ring("iron", (wx2, wy2, zr), (wx2, wy2, zr + 0.06), 0.445, 0.40, 12)
    _bolt_ring(b, "rustic_steel", wx2, wy2, 1.26, 0.43, count=6, br=0.016, h=0.025, sides=4)

    # -----------------------------------------------------------------------
    # Three bright brass/steel curved duct pipes arcing W -> E chimney
    # -----------------------------------------------------------------------
    # Topmost sweeping duct from NW dome crown into upper chimney stack.
    curved_pipe(
        b, "rustic_brass",
        [(wx2, wy2, 1.62), (-0.42, 0.30, 1.98), (0.0, 0.22, 2.08), (0.34, 0.18, 2.02)],
        0.062, n=6, bend_r=0.14, flanges=True,
    )
    # Middle horizontal spanning duct from SW/NW ridge across front into chimney throat.
    curved_pipe(
        b, "rustic_brass",
        [(-0.62, -0.18, 1.48), (-0.42, -0.24, 1.52), (0.06, -0.12, 1.54), (0.34, 0.08, 1.62)],
        0.066, n=6, bend_r=0.12, flanges=True,
    )
    # Lower U-loop manifold from SW drum top down & back into furnace body.
    curved_pipe(
        b, "rustic_brass",
        [(wx1, wy1, 1.16), (-0.58, -0.34, 1.32), (-0.34, -0.30, 1.02), (-0.22, -0.10, 1.06), (0.24, 0.04, 1.22)],
        0.056, n=6, bend_r=0.10, flanges=False,
    )
    # Secondary copper feeder line on east side of firebox collar into chimney belly.
    curved_pipe(
        b, "rustic_copper",
        [(0.18, -0.44, 0.90), (0.22, -0.18, 1.06), (0.36, -0.02, 1.04)],
        0.042, n=6, bend_r=0.08, flanges=False,
    )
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
# 2. Heating Tower (3x3, <= 5,200 tris, 4 twin-copper heat-pipe junctions)
# ---------------------------------------------------------------------------

def build_heating_tower():
    """Factorio 2.1 HR heating tower: armored Aquilo burner tower & 4 heat-pipe ports."""
    m = Model("heating-tower")
    b = m.body
    glow = m.part("glow")

    # Exact 4 ground-level twin-copper heat-pipe junctions at tile edges (+/-1.50).
    for px, py, dx, dy in (
        (0.0, 1.50, 0, 1),
        (1.50, 0.0, 1, 0),
        (0.0, -1.50, 0, -1),
        (-1.50, 0.0, -1, 0),
    ):
        _heat_pipe_junction(b, px, py, dx, dy)

    # Heavy cast-iron/tarnish base deck & perimeter plinth (compact inside 3x3).
    b.cyl("charcoal", (0.0, 0.0, 0.0), (0.0, 0.0, 0.16), 1.36, 12)
    b.box("iron", (0.0, 0.0, 0.18), (2.28, 2.24, 0.12))
    # Corner armored footing drums at SW/SE/NW/NE corners.
    for sx, sy, r_d, h_d in (
        (-0.88, -0.84, 0.30, 0.58),
        (0.86, -0.84, 0.28, 0.50),
        (-0.86, 0.86, 0.30, 0.62),
        (0.84, 0.84, 0.30, 0.58),
    ):
        b.cyl("tarnish", (sx, sy, 0.0), (sx, sy, h_d), r_d, 8)
        b.cyl("iron", (sx, sy, h_d), (sx, sy, h_d + 0.09), r_d * 1.04, 8)
        _bolt_ring(b, "rustic_steel", sx, sy, h_d + 0.09, r_d * 0.72, count=4, br=0.018, h=0.025, sides=4)

    # -----------------------------------------------------------------------
    # Main NW/Center Tall Thermal Combustion Tower (~3.70 tiles tall)
    # -----------------------------------------------------------------------
    tx, ty = -0.26, 0.16
    # Lower octagonal armored firebox body.
    b.cyl("tarnish", (tx, ty, 0.16), (tx, ty, 1.56), 0.88, 12)
    # Corner vertical armor plates & dark louvered thermal fire ports.
    for k in range(6):
        ang = k * tau / 6 + 0.25
        ax, ay = tx + 0.84 * cos(ang), ty + 0.84 * sin(ang)
        b.box("iron", (ax, ay, 0.86), (0.20, 0.28, 1.24), rot=(0, 0, ang))
    # Recessed south & west boiler grate vents revealing hot/molten core.
    for ang_deg in (-145, -75, 45, 135):
        ra = radians(ang_deg)
        vx, vy = tx + 0.84 * cos(ra), ty + 0.84 * sin(ra)
        b.box("charcoal", (vx, vy, 0.78), (0.12, 0.36, 0.50), rot=(0, 0, ra))
        glow.box("hot", (tx + 0.81 * cos(ra), ty + 0.81 * sin(ra), 0.78), (0.06, 0.28, 0.42), rot=(0, 0, ra))
        glow.box("molten", (tx + 0.83 * cos(ra), ty + 0.83 * sin(ra), 0.68), (0.05, 0.24, 0.16), rot=(0, 0, ra))
        for z_bar in (0.64, 0.78, 0.92):
            b.box("iron", (tx + 0.89 * cos(ra), ty + 0.89 * sin(ra), z_bar), (0.03, 0.38, 0.032), rot=(0, 0, ra))

    # Stepped heavy dome hood shoulder (`z=1.56..2.22`).
    b.ring("iron", (tx, ty, 1.54), (tx, ty, 1.72), 0.96, 0.78, 14)
    b.cyl("tarnish", (tx, ty, 1.68), (tx, ty, 2.02), 0.86, 14, r2=0.72)
    b.cyl("rustic_steel", (tx, ty, 2.02), (tx, ty, 2.24), 0.72, 14, r2=0.56)
    _bolt_ring(b, "rustic_steel", tx, ty, 1.72, 0.89, count=8, br=0.022, h=0.028, sides=4)

    # Slatted copper-ribbed vertical heat-exchanger neck (`z=2.24..3.12`).
    b.cyl("charcoal", (tx, ty, 2.24), (tx, ty, 3.12), 0.47, 12)
    glow.cyl("hot", (tx, ty, 2.34), (tx, ty, 3.00), 0.485, 10)
    for k in range(10):
        ang = k * tau / 10
        fx, fy = tx + 0.525 * cos(ang), ty + 0.525 * sin(ang)
        b.box("rustic_copper", (fx, fy, 2.68), (0.08, 0.06, 0.82), rot=(0, 0, ang))
        b.box("iron", (tx + 0.56 * cos(ang), ty + 0.56 * sin(ang), 2.68), (0.04, 0.045, 0.88), rot=(0, 0, ang))
    for zr in (2.28, 2.68, 3.06):
        b.ring("iron", (tx, ty, zr - 0.04), (tx, ty, zr + 0.04), 0.58, 0.49, 12)

    # Flared thick steel exhaust crown collar (`z=3.10..3.68`, open top flue without blocking cap).
    b.cyl("tarnish", (tx, ty, 3.10), (tx, ty, 3.44), 0.56, 14, r2=0.68, caps=False)
    b.ring("rustic_steel", (tx, ty, 3.42), (tx, ty, 3.68), 0.68, 0.44, 14)
    b.ring("iron", (tx, ty, 3.42), (tx, ty, 3.56), 0.52, 0.42, 12)
    b.cyl("charcoal", (tx, ty, 3.16), (tx, ty, 3.46), 0.42, 12, caps=False)
    b.cyl("charcoal", (tx, ty, 3.14), (tx, ty, 3.20), 0.42, 12)
    glow.cyl("molten", (tx, ty, 3.20), (tx, ty, 3.24), 0.34, 10)
    # West crown side deflector baffle matching ref-north.png.
    for k in range(5):
        ang = radians(140 + k * 20)
        bx, by = tx + 0.72 * cos(ang), ty + 0.72 * sin(ang)
        b.box("rustic_steel", (bx, by, 3.46), (0.08, 0.16, 0.24), rot=(0, 0, ang))
    # Twin small breather pipes perched atop the NE rim of the crown.
    for dy_p in (-0.06, 0.06):
        curved_pipe(
            b, "rustic_steel",
            [(tx + 0.34, ty + 0.28 + dy_p, 3.46), (tx + 0.46, ty + 0.32 + dy_p, 3.74),
             (tx + 0.56, ty + 0.24 + dy_p, 3.64)],
            0.024, n=5, bend_r=0.05, flanges=False,
        )

    # -----------------------------------------------------------------------
    # Mid-SW tilted olive/tarnish economizer drum + oxide bellows
    # -----------------------------------------------------------------------
    # Angled bolted cylindrical vessel matching ref-north.png silhouette.
    b.cyl("tarnish", (-0.64, -0.78, 1.06), (-0.18, -0.50, 1.56), 0.34, 12)
    b.cyl("tarnish", (-0.68, -0.80, 1.02), (-0.62, -0.76, 1.08), 0.36, 12)
    b.cyl("iron", (-0.20, -0.52, 1.54), (-0.14, -0.48, 1.60), 0.36, 12)
    # Circular bolted side hatch facing south-west.
    b.cyl("rustic_steel", (-0.42, -0.78, 1.24), (-0.48, -0.89, 1.18), 0.16, 8)
    b.cyl("iron", (-0.48, -0.89, 1.18), (-0.50, -0.92, 1.16), 0.13, 8)
    # Corrugated rust-red oxide sleeve pipe linking economizer drum up to east stack junction.
    _bellows_hose(
        b, "rust_smooth",
        [(-0.14, -0.48, 1.58), (0.14, -0.42, 1.66), (0.44, -0.34, 1.56)],
        0.095, segs=6, amp=0.14,
    )

    # -----------------------------------------------------------------------
    # East/SE secondary condenser/vent stack (`~2.68` tiles tall)
    # -----------------------------------------------------------------------
    sx, sy = 0.64, -0.26
    b.cyl("tarnish", (sx, sy, 0.16), (sx, sy, 1.38), 0.44, 12)
    b.ring("iron", (sx, sy, 0.68), (sx, sy, 0.76), 0.47, 0.41, 12)
    # Prominent south firebox inspection porthole with gated glowing ember disc!
    b.box("iron", (sx, sy - 0.44, 0.46), (0.42, 0.10, 0.36))
    b.cyl("charcoal", (sx, sy - 0.46, 0.46), (sx, sy - 0.50, 0.46), 0.15, 8)
    glow.cyl("molten", (sx, sy - 0.47, 0.46), (sx, sy - 0.505, 0.46), 0.125, 8)
    b.box("iron", (sx, sy - 0.515, 0.46), (0.28, 0.02, 0.028))
    b.box("iron", (sx, sy - 0.515, 0.46), (0.028, 0.02, 0.28))
    # Small pressure gauge bezel above the porthole.
    b.cyl("rustic_brass", (sx, sy - 0.45, 0.72), (sx, sy - 0.49, 0.72), 0.068, 8)
    b.cyl("rustic_enamel", (sx, sy - 0.485, 0.72), (sx, sy - 0.50, 0.72), 0.052, 8)
    # Mid-height spherical condenser bulge + vertical riser + conical diffuser nozzle.
    _uv_sphere(b, "tarnish", (sx, sy, 1.56), 0.32, segs=10, rings=5)
    b.cyl("tarnish", (sx, sy, 1.72), (sx, sy, 2.30), 0.22, 10, r2=0.19)
    b.ring("iron", (sx, sy, 2.02), (sx, sy, 2.09), 0.24, 0.18, 10)
    b.cyl("tarnish", (sx, sy, 2.30), (sx, sy, 2.58), 0.23, 10, r2=0.11)
    b.ring("iron", (sx, sy, 2.56), (sx, sy, 2.70), 0.105, 0.065, 8)
    b.cyl("charcoal", (sx, sy, 2.52), (sx, sy, 2.62), 0.065, 8)

    # -----------------------------------------------------------------------
    # Sweeping copper thermal manifold pipes, canisters, ladder & rear box
    # -----------------------------------------------------------------------
    # Iconic diagonal copper heat pipe sweeping from SW footing up across torso to main neck.
    curved_pipe(
        b, "rustic_copper",
        [(-0.88, -0.82, 0.56), (-0.86, -0.78, 1.24), (-0.42, -0.48, 1.72), (0.04, -0.06, 2.12)],
        0.072, n=6, bend_r=0.16, flanges=True,
    )
    # Horizontal lower copper header across south face from SW drum to SE boiler stack.
    curved_pipe(
        b, "rustic_copper",
        [(-0.84, -0.82, 0.72), (-0.28, -0.90, 0.72), (0.36, -0.70, 0.84)],
        0.062, n=6, bend_r=0.14, flanges=False,
    )
    # West copper side riser curling up into the main combustion dome.
    curved_pipe(
        b, "rustic_copper",
        [(-0.88, 0.76, 0.56), (-1.08, 0.42, 1.18), (-0.98, 0.04, 1.78), (-0.72, 0.16, 1.98)],
        0.068, n=6, bend_r=0.14, flanges=False,
    )
    # East corrugated oxide exhaust return loop from SE boiler lower wall to NE foot.
    _bellows_hose(
        b, "rust_smooth",
        [(0.88, -0.46, 0.46), (1.06, -0.18, 0.76), (0.98, 0.24, 1.16), (0.72, 0.42, 1.24)],
        0.075, segs=6, amp=0.12,
    )
    # Twin vertical brass filter canisters perched on lower south-west frame.
    for cx_c, cy_c, r_c, h_c in ((-0.26, -0.92, 0.11, 0.44), (-0.54, -0.90, 0.095, 0.38)):
        b.cyl("rustic_brass", (cx_c, cy_c, 0.20), (cx_c, cy_c, 0.20 + h_c), r_c, 8)
        b.ring("iron", (cx_c, cy_c, 0.20 + h_c * 0.48), (cx_c, cy_c, 0.20 + h_c * 0.56), r_c + 0.018, r_c - 0.01, 8)
    # Lower west vertical ladder frame rails & rungs.
    for ly_r in (-0.36, -0.12):
        b.box("rustic_steel", (-1.12, ly_r, 0.90), (0.04, 0.04, 1.32))
    for rz in (0.38, 0.58, 0.78, 0.98, 1.18, 1.38):
        b.box("iron", (-1.12, -0.24, rz), (0.03, 0.24, 0.03))
    # Rear NE armored heat exchanger louver box for balanced 360-degree look.
    b.box("iron", (0.58, 0.58, 0.94), (0.78, 0.76, 1.28))
    b.box("refractory", (0.58, 0.96, 0.88), (0.50, 0.06, 0.62))
    for zl in (0.68, 0.84, 1.00):
        b.box("rustic_steel", (0.58, 1.00, zl), (0.52, 0.03, 0.04))
    # Upper radiator fin bridge linking main dome to east secondary stack.
    b.box("rustic_steel", (0.18, 0.14, 1.98), (0.46, 0.42, 0.34))
    for kf in range(4):
        b.box("charcoal", (0.18, -0.02 + kf * 0.10, 2.16), (0.42, 0.04, 0.03))

    return m


# ---------------------------------------------------------------------------
# 3. Lightning Rod (1x1, <= 2,200 tris, ~7.1 tiles tall, anim_lit_strike)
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

    # Lower vertical cylindrical steel/tarnish capacitor drum (`z=0.09..0.98`).
    b.cyl("tarnish", (0.0, 0.0, 0.09), (0.0, 0.0, 0.94), 0.31, 12)
    b.ring("iron", (0.0, 0.0, 0.56), (0.0, 0.0, 0.63), 0.335, 0.295, 12)
    b.ring("rustic_steel", (0.0, 0.0, 0.92), (0.0, 0.0, 1.00), 0.33, 0.26, 12)
    # Recessed dark cooling slots on drum flanks.
    for ang_deg in (10, 95, 185, 255):
        ra = radians(ang_deg)
        b.box("charcoal", (0.305 * cos(ra), 0.305 * sin(ra), 0.42), (0.04, 0.16, 0.36), rot=(0, 0, ra))
    # Prominent 5-bar charge gauge on south-east face (`anim_lit_strike`!).
    _charge_gauge_bars(b, strike, 0.14, -0.32, 0.28, 0.86, width=0.14, depth=0.04, face="-y", count=5)

    # Stepped tarnish/iron central HV bushing dome atop drum (`z=0.98..1.30`).
    b.cyl("tarnish", (0.0, 0.0, 0.98), (0.0, 0.0, 1.12), 0.22, 10, r2=0.16)
    b.cyl("iron", (0.0, 0.0, 1.12), (0.0, 0.0, 1.24), 0.14, 8, r2=0.09)
    b.cyl("rustic_copper", (0.0, 0.0, 1.24), (0.0, 0.0, 1.32), 0.065, 6)

    # 3-legged arched steel lattice cage rising around the bushing (`z=0.96..2.85`).
    for k in range(3):
        ang = radians(-30 + k * 120)
        ca, sa = cos(ang), sin(ang)
        leg_pts = [
            (0.32 * ca, 0.32 * sa, 0.96),
            (0.36 * ca, 0.36 * sa, 1.66),
            (0.24 * ca, 0.24 * sa, 2.18),
            (0.09 * ca, 0.09 * sa, 2.86),
        ]
        for i in range(len(leg_pts) - 1):
            b.beam("rustic_steel", leg_pts[i], leg_pts[i + 1], 0.055, 0.055, up=Z)
        # Surge-coil vertical cylinder & white ceramic ball spark-gap at each leg shoulder!
        sx, sy = 0.37 * ca, 0.37 * sa
        b.cyl("fulgora_blue", (sx, sy, 1.72), (sx, sy, 2.08), 0.068, 8)
        b.ring("rustic_copper", (sx, sy, 1.72), (sx, sy, 1.76), 0.078, 0.058, 6)
        b.ring("rustic_copper", (sx, sy, 2.04), (sx, sy, 2.08), 0.078, 0.058, 6)
        b.cyl("rustic_steel", (sx, sy, 2.08), (sx, sy, 2.18), 0.022, 5)
        _uv_sphere(b, "rustic_enamel", (sx, sy, 2.24), 0.068, segs=6, rings=4)
        strike.cyl("arc", (sx, sy, 2.09), (sx, sy, 2.14), 0.052, 6)
    # Horizontal triangular riveted tie ring bracing the 3 legs at z=1.68.
    for k in range(3):
        a0, a1 = radians(-30 + k * 120), radians(-30 + (k + 1) * 120)
        b.beam("tarnish", (0.35 * cos(a0), 0.35 * sin(a0), 1.68),
               (0.35 * cos(a1), 0.35 * sin(a1), 1.68), 0.075, 0.045, up=Z)

    # Slender tapered steel central mast (`z=2.76..4.76`) & helical grounding cable.
    b.cyl("rustic_steel", (0.0, 0.0, 2.70), (0.0, 0.0, 2.96), 0.125, 8, r2=0.09)
    b.cyl("rustic_enamel", (0.0, 0.0, 2.96), (0.0, 0.0, 3.06), 0.105, 8)
    b.cyl("rustic_steel", (0.0, 0.0, 3.06), (0.0, 0.0, 4.78), 0.068, 8, r2=0.046)
    _helix_cable(b, "fulgora_blue", 0.0, 0.0, 1.38, 4.76, 0.16, 0.072, turns=1.8, steps=14, radius=0.022, n=4)

    # 4 stacked ceramic disc insulator sheds (`z=4.76..5.58`).
    z_fin = _insulator_stack(b, 0.0, 0.0, 4.78, count=4, disc_r=0.145, step=0.20, core_r=0.050)
    # Tall copper spearhead discharge finial topped with anim_lit_strike (`z=5.58..7.06`).
    _lightning_finial(b, strike, 0.0, 0.0, z_fin, height=1.48, width=0.125, depth=0.072)

    return m


# ---------------------------------------------------------------------------
# 4. Lightning Collector (2x2, <= 3,400 tris, ~8.2 tiles tall, anim_lit_strike)
# ---------------------------------------------------------------------------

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

    # Curved slatted steel fender guard on SW base corner (matching ref-north.png).
    for k in range(7):
        ang = radians(-168 + k * 14)
        gx, gy = 0.91 * cos(ang), 0.91 * sin(ang)
        b.box("rustic_steel", (gx, gy, 0.34), (0.055, 0.16, 0.32), rot=(0, 0, ang))
        b.box("charcoal", (0.89 * cos(ang), 0.89 * sin(ang), 0.34), (0.03, 0.06, 0.24), rot=(0, 0, ang))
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

    # Chamfered octagonal weathered tarnish armored upper shoulder deck (`z=2.08..2.40`).
    b.cyl("tarnish", (0.0, 0.0, 2.08), (0.0, 0.0, 2.40), 0.78, 8)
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
    b.cyl("rustic_steel", (0.0, 0.0, 4.26), (0.0, 0.0, 5.26), 0.38, 10)
    b.cyl("tarnish", (0.0, 0.0, 5.26), (0.0, 0.0, 5.46), 0.38, 10, r2=0.26)
    b.ring("iron", (0.0, 0.0, 4.28), (0.0, 0.0, 4.36), 0.41, 0.35, 8)
    b.ring("rustic_copper", (0.0, 0.0, 5.22), (0.0, 0.0, 5.32), 0.41, 0.34, 8)
    # 4 vertical arched steel cage brackets gripping the mid pod shoulders.
    for ang in (0, pi * 0.5, pi, pi * 1.5):
        ca, sa = cos(ang), sin(ang)
        b.beam("rustic_steel", (0.40 * ca, 0.40 * sa, 4.30), (0.40 * ca, 0.40 * sa, 5.24), 0.055, 0.06, up=Z)
        b.beam("rustic_steel", (0.40 * ca, 0.40 * sa, 5.24), (0.14 * ca, 0.14 * sa, 5.84), 0.048, 0.05, up=Z)
    # Prominent vertical 5-bar charge indicator window on south face of the mid pod!
    _charge_gauge_bars(b, strike, 0.0, -0.37, 4.38, 5.14, width=0.19, depth=0.05, face="-y", count=5)
    # Stacked copper induction collar rings crowning the mid pod (`z=5.46..5.90`).
    for zr in (5.52, 5.66, 5.80):
        b.ring("rustic_copper", (0.0, 0.0, zr - 0.032), (0.0, 0.0, zr + 0.032), 0.20, 0.11, 8)
    strike.ring("arc", (0.0, 0.0, 5.56), (0.0, 0.0, 5.62), 0.22, 0.18, 8)

    # Upper mast, spiraling lead, 4 ceramic disc sheds & spearhead blade (`z=5.82..8.22`).
    b.cyl("rustic_steel", (0.0, 0.0, 5.44), (0.0, 0.0, 6.00), 0.10, 8, r2=0.065)
    _helix_cable(b, "fulgora_blue", 0.0, 0.0, 5.54, 6.84, 0.16, 0.08, turns=1.4, steps=12, radius=0.022, n=4)
    z_fin = _insulator_stack(b, 0.0, 0.0, 6.00, count=4, disc_r=0.155, step=0.20, core_r=0.054)
    _lightning_finial(b, strike, 0.0, 0.0, z_fin, height=1.42, width=0.135, depth=0.078)

    return m


# ---------------------------------------------------------------------------
# 5. Fusion Reactor (6x6, <= 10,500 tris, 4 Zenith coolant ports, plasma glow)
# ---------------------------------------------------------------------------

def build_fusion_reactor(profile="zenith"):
    """Factorio 2.1 HR Aquilo toroidal tokamak fusion reactor with 4 Zenith coolant ports."""
    m = Model("fusion-reactor", seconds=2.4)
    b = m.body
    glow = m.part("glow")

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
            b.box("fulgora_blue", (sx, fy - sy * 0.38, 0.58), (1.06, 0.76, 1.16))
            b.box("rustic_enamel", (sx, fy - sy * 0.42, 1.10), (0.86, 0.60, 0.20))
            # Flush plasma transfer port collar & recessed magenta plasma throat!
            b.box("iron", (sx, fy - sy * 0.08, 0.56), (0.84, 0.16, 0.84))
            b.cyl("rustic_steel", (sx, fy - sy * 0.02, 0.56), (sx, fy - sy * 0.16, 0.56), 0.34, 12)
            b.cyl("charcoal", (sx, fy - sy * 0.05, 0.56), (sx, fy - sy * 0.20, 0.56), 0.26, 10)
            glow.cyl("plasma", (sx, fy - sy * 0.14, 0.56), (sx, fy - sy * 0.21, 0.56), 0.22, 10)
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
        # Recessed oval/slotted plasma viewing port centered halfway between coils.
        pang = ang + tau / 24
        pca, psa = cos(pang), sin(pang)
        # Outer angled viewing slot on upper-outer torus shoulder.
        pr = maj_r + min_rx * 0.62
        pz = tor_z + min_rz * 0.72
        b.box("iron", (pr * pca, pr * psa, pz), (0.34, 0.54, 0.10), rot=(0, 0.66, pang))
        b.box("charcoal", ((pr - 0.01) * pca, (pr - 0.01) * psa, pz - 0.015), (0.24, 0.44, 0.07), rot=(0, 0.66, pang))
        glow.box("plasma", ((pr - 0.01) * pca, (pr - 0.01) * psa, pz + 0.005),
                 (0.18, 0.36, 0.045), rot=(0, 0.66, pang))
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
    # Recessed vertical plasma core viewing slits around the solenoid mid-section!
    for ang_deg in (-65, -20, 25, 118, 162, 205):
        ra = radians(ang_deg)
        b.box("charcoal", (0.89 * cos(ra), 0.89 * sin(ra), 2.38), (0.08, 0.18, 0.76), rot=(0, 0, ra))
        glow.box("plasma", (0.875 * cos(ra), 0.875 * sin(ra), 2.38), (0.05, 0.12, 0.66), rot=(0, 0, ra))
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
    b.cyl("charcoal", (0.0, 0.0, 4.16), (0.0, 0.0, 4.34), 0.46, 12)
    glow.cyl("plasma", (0.0, 0.0, 4.22), (0.0, 0.0, 4.30), 0.40, 12)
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
