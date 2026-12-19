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


def _pin_matrix(part, glow, cx, cy, z_top, frame_w, frame_d, cols=4, rows=4,
                led_mat="cyan", pulse_part=None):
    """Top framed logic-pin matrix with strap clamps and indicator pips."""
    fw, fd = frame_w * 0.5, frame_d * 0.5
    # Outer steel bezel & dark recessed pin tray.
    part.box("rustic_steel", (cx, cy, z_top), (frame_w, frame_d, 0.06), bevel=0.01)
    part.box("black", (cx, cy, z_top + 0.018), (frame_w - 0.07, frame_d - 0.07, 0.036))

    # 4 riveted steel strap brackets clamping the matrix down the front/rear shoulders.
    for sx in (-1, 1):
        for sy in (-1, 1):
            bx = cx + sx * (fw * 0.52)
            by = cy + sy * (fd + 0.045)
            part.box("rustic_steel", (bx, by, z_top - 0.025), (0.065, 0.11, 0.05))

    # Grid of miniature dark-steel terminal pins inside the recessed bed.
    span_x = frame_w - 0.15
    span_y = frame_d - 0.15
    for ix in range(cols):
        px = cx - span_x * 0.5 + span_x * (ix / max(1, cols - 1))
        for iy in range(rows):
            py = cy - span_y * 0.5 + span_y * (iy / max(1, rows - 1))
            part.box("iron", (px, py, z_top + 0.044), (0.032, 0.032, 0.030))

    # Subtle glowing readout strip along the north inner bezel + animated status pip.
    glow.box(led_mat, (cx - 0.06, cy + fd - 0.055, z_top + 0.042), (0.14, 0.022, 0.016))
    if pulse_part is not None:
        pulse_part.box("signal_red", (cx + 0.09, cy + fd - 0.055, z_top + 0.042), (0.045, 0.024, 0.018))
        pulse_part.box("lime", (cx + 0.03, cy + fd - 0.055, z_top + 0.042), (0.036, 0.024, 0.018))


def _combinator_base(part, glow, pulse_part, body_mat, width, y_front, y_back,
                     body_h, pod_h, is_decider=False):
    """Shared combinator architecture: dual south pods, sloped body, rear crossbar & R/G insulators."""
    # Grounded dark cast-iron plinth skirt (z = 0.0 .. 0.07).
    part.box("charcoal", (0.0, (y_front + y_back) * 0.5, 0.035),
             (width * 0.88, (y_back - y_front) * 0.90, 0.07))

    # Main central sloped housing extruded along X (silhouette matches ref-east/ref-west).
    yc0 = -0.22
    yc1 = y_back - 0.14
    yz_profile = [
        (-width * 0.46, yc0, 0.05),
        (-width * 0.46, yc1, 0.05),
        (-width * 0.46, yc1 + 0.04, body_h * 0.56),
        (-width * 0.46, yc1 - 0.10, body_h),
        (-width * 0.46, yc0 + 0.10, body_h),
        (-width * 0.46, yc0 - 0.02, body_h * 0.68),
    ]
    part.prism(body_mat, yz_profile, (width * 0.92, 0.0, 0.0))

    # Side armor cheek ribs for beveled industrial depth.
    for sx in (-1, 1):
        part.box("iron", (sx * width * 0.465, (yc0 + yc1) * 0.5, body_h * 0.42),
                 (0.035, (yc1 - yc0) * 0.62, body_h * 0.48))

    # Dual south input terminal pods separated by a central wire channel.
    pod_y0 = y_front
    pod_y1 = yc0 + 0.02
    for sx, band in ((-1, "rustic_red"), (1, "rustic_green")):
        px = sx * 0.24
        pod_prof = [
            (px - 0.17, pod_y0, 0.03),
            (px - 0.17, pod_y1, 0.03),
            (px - 0.17, pod_y1, pod_h),
            (px - 0.17, pod_y0 + 0.10, pod_h * 0.72),
            (px - 0.17, pod_y0, pod_h * 0.46),
        ]
        part.prism(body_mat, pod_prof, (0.34, 0.0, 0.0))
        # Steel terminal boss & angled ceramic insulator pointing forward-up.
        part.box("iron", (px, pod_y0 + 0.22, pod_h * 0.78), (0.20, 0.22, 0.04))
        _insulator_post(part, (px, pod_y0 + 0.18, pod_h * 0.78), (0.0, -0.34, 0.94),
                        scale=0.92, band_mat=band)
        # Front jumper wire diving from the main housing face into the pod slot.
        _wire(part, band, [
            (sx * 0.07, yc0 - 0.01, body_h * 0.66),
            (sx * 0.16, yc0 - 0.12, body_h * 0.74),
            (px - sx * 0.04, pod_y1 - 0.04, pod_h * 0.92),
        ], r=0.022, n=5, bend_r=0.05)

    # Rear north crossbar & tall vertical ceramic output insulators (red -X, green +X).
    bar_y = y_back - 0.06
    bar_z = body_h * 0.84
    for sx, band in ((-1, "rustic_red"), (1, "rustic_green")):
        ix = sx * 0.25
        part.cyl("iron", (ix, bar_y, 0.08), (ix, bar_y, bar_z), 0.032, 6)
        _insulator_post(part, (ix, bar_y, bar_z), (0.0, 0.0, 1.0), scale=1.0, band_mat=band)
        # Jumper wire from rear cowl into the insulator base.
        _wire(part, band, [
            (sx * 0.18, yc1 - 0.04, body_h * 0.76),
            (ix + sx * 0.06, bar_y - 0.02, bar_z * 0.66),
            (ix, bar_y, bar_z + 0.03),
        ], r=0.020, n=5, bend_r=0.05)
    part.box("rustic_steel", (0.0, bar_y, bar_z - 0.01), (0.58, 0.045, 0.045))

    # Top-right cyan status beacon dome on the north shoulder (seen in both combinator sprites).
    dome_y = yc1 - 0.06
    part.cyl("iron", (0.23, dome_y, body_h - 0.02), (0.23, dome_y, body_h + 0.045), 0.068, 8)
    glow.cyl("cyan", (0.23, dome_y, body_h + 0.04), (0.23, dome_y, body_h + 0.095), 0.046, 8, r2=0.032)

    # Top-left slotted steel louver plate on the north shoulder.
    part.box("rustic_steel", (-0.13, dome_y, body_h + 0.01), (0.26, 0.14, 0.03))
    part.box("grille", (-0.13, dome_y, body_h + 0.022), (0.20, 0.09, 0.015))

    # Top pin matrix & subtle pulsing relay indicators.
    _pin_matrix(part, glow, 0.0, 0.06, body_h + 0.025, 0.48, 0.42,
                cols=4, rows=4, led_mat="cyan", pulse_part=pulse_part)

    # Side corrugated ochre bellows conduit & small cast-iron junction block.
    if is_decider:
        # East side radiator/relay box + hose (matches decider-combinator/ref-east.png).
        part.box("iron", (0.46, 0.10, 0.24), (0.08, 0.28, 0.24), bevel=0.012)
        _bellows_hose(part, "rustic_brass", [
            (0.45, -0.05, 0.16),
            (0.48, -0.10, 0.26),
            (0.44, -0.08, 0.36),
        ], 0.032, segs=6, amp=0.14)
        part.box("grille", (-0.45, 0.08, 0.30), (0.04, 0.22, 0.22))
    else:
        # West side bellows conduit & louver vent (matches arithmetic-combinator/ref-west.png).
        part.box("iron", (-0.46, 0.26, 0.14), (0.08, 0.18, 0.14), bevel=0.01)
        _bellows_hose(part, "rustic_brass", [
            (-0.46, 0.24, 0.20),
            (-0.50, 0.16, 0.32),
            (-0.44, 0.06, 0.40),
        ], 0.032, segs=6, amp=0.14)
        part.box("grille", (-0.45, -0.04, 0.24), (0.04, 0.18, 0.22))
        part.box("grille", (0.45, 0.10, 0.24), (0.04, 0.20, 0.22))


# ---------------------------------------------------------------------------
# 1. Arithmetic Combinator (1x2)
# ---------------------------------------------------------------------------

def build_arithmetic_combinator():
    """Factorio 2.1 HR arithmetic-combinator: weathered slate-blue body, dual pods & pin matrix."""
    m = Model("arithmetic-combinator", seconds=2.0)
    b = m.body
    glow = m.part("glow")
    pulse = m.part(
        "StatusPulse",
        pivot=(0.0, 0.215, 0.607),
        axis=Z,
        motion=lambda t: ((0.0, 0.0, 0.010 * sin(tau * t)), 0.0),
    )
    _combinator_base(
        b, glow, pulse,
        body_mat="vessel",
        width=0.96,
        y_front=-0.71,
        y_back=0.71,
        body_h=0.54,
        pod_h=0.34,
        is_decider=False,
    )
    # Extra west-side braided red jumper loop visible in ref-north.png & ref-west.png.
    _wire(b, "rustic_red", [
        (-0.24, -0.50, 0.30),
        (-0.42, -0.34, 0.44),
        (-0.34, -0.14, 0.44),
    ], r=0.020, n=5, bend_r=0.06)
    return m


# ---------------------------------------------------------------------------
# 2. Decider Combinator (1x2)
# ---------------------------------------------------------------------------

def build_decider_combinator():
    """Factorio 2.1 HR decider-combinator: taller weathered ochre comparator housing & R/G posts."""
    m = Model("decider-combinator", seconds=2.0)
    b = m.body
    glow = m.part("glow")
    pulse = m.part(
        "ComparatorPulse",
        pivot=(0.0, 0.215, 0.757),
        axis=Z,
        motion=lambda t: ((0.0, 0.0, 0.012 * sin(tau * t)), 0.0),
    )
    _combinator_base(
        b, glow, pulse,
        body_mat="rustic_yellow",
        width=0.96,
        y_front=-0.74,
        y_back=0.74,
        body_h=0.69,
        pod_h=0.42,
        is_decider=True,
    )
    # Heavy vertical clamp strap along the east face matching decider-combinator/ref-east.png.
    b.box("charcoal", (0.45, 0.06, 0.46), (0.04, 0.08, 0.34))
    return m


# ---------------------------------------------------------------------------
# 3. Constant Combinator (1x1)
# ---------------------------------------------------------------------------

def build_constant_combinator():
    """Factorio 2.1 HR constant-combinator: crimson housing, wrapped ochre bellows hose & R/G posts."""
    m = Model("constant-combinator", seconds=2.0)
    b = m.body
    glow = m.part("glow")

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
    b.prism("rustic_red", yz_profile, (0.84, 0.0, 0.0))

    # Side reinforcement plates & louvered vents (ref-east.png / ref-west.png).
    for sx in (-1, 1):
        b.box("rustic_steel", (sx * 0.43, 0.02, 0.26), (0.035, 0.34, 0.30))
        b.box("grille", (sx * 0.445, 0.02, 0.30), (0.02, 0.22, 0.18))
        b.box("iron", (sx * 0.43, -0.22, 0.14), (0.04, 0.18, 0.14))

    # Top-left slotted vent panel (steel frame + grille + 4 corner studs).
    b.box("rustic_steel", (-0.16, -0.04, 0.565), (0.28, 0.20, 0.03))
    b.box("grille", (-0.16, -0.04, 0.578), (0.22, 0.13, 0.015))
    for sx in (-1, 1):
        for sy in (-1, 1):
            b.box("iron", (-0.16 + sx * 0.115, -0.04 + sy * 0.075, 0.585), (0.022, 0.022, 0.016))

    # Top-right socket plate + thick corrugated ochre flex hose wrapping across the south face.
    b.box("rustic_steel", (0.19, -0.05, 0.565), (0.22, 0.22, 0.03))
    b.cyl("iron", (0.19, -0.05, 0.57), (0.19, -0.05, 0.61), 0.075, 8)
    _bellows_hose(b, "rustic_yellow", [
        (0.19, -0.05, 0.60),
        (0.22, -0.26, 0.52),
        (0.24, -0.43, 0.28),
        (0.02, -0.44, 0.24),
        (-0.24, -0.44, 0.24),
        (-0.43, -0.34, 0.16),
    ], 0.050, segs=8, amp=0.16)
    # Two vertical steel hose clamps on the south slope (matching ref-north.png).
    for cx in (-0.14, 0.08):
        b.box("rustic_steel", (cx, -0.425, 0.24), (0.045, 0.11, 0.14))

    # Rear-left wire socket + rear-right glowing cyan status dome.
    b.box("iron", (-0.21, 0.18, 0.565), (0.18, 0.16, 0.03))
    b.cyl("iron", (0.20, 0.18, 0.555), (0.20, 0.18, 0.60), 0.070, 8)
    glow.cyl("cyan", (0.20, 0.18, 0.595), (0.20, 0.18, 0.65), 0.046, 8, r2=0.030)

    # Subtle animated status LED strip beside the top vent.
    pulse = m.part(
        "SignalPulse",
        pivot=(-0.16, 0.12, 0.57),
        axis=Z,
        motion=lambda t: ((0.0, 0.0, 0.008 * sin(tau * t)), 0.0),
    )
    pulse.box("lime", (-0.18, 0.12, 0.57), (0.05, 0.03, 0.02))
    pulse.box("signal_red", (-0.11, 0.12, 0.57), (0.05, 0.03, 0.02))

    # North signal terminal crossbar + tall R/G ceramic insulators (red -X, green +X).
    bar_y = 0.37
    bar_z = 0.56
    for sx, band in ((-1, "rustic_red"), (1, "rustic_green")):
        ix = sx * 0.24
        b.cyl("iron", (ix, bar_y, 0.08), (ix, bar_y, bar_z), 0.030, 6)
        _insulator_post(b, (ix, bar_y, bar_z), (0.0, 0.0, 1.0), scale=1.0, band_mat=band)
        _wire(b, band, [
            (sx * 0.20, 0.18, 0.58),
            (ix, 0.29, 0.65),
            (ix, bar_y, bar_z + 0.03),
        ], r=0.020, n=5, bend_r=0.05)
    b.box("rustic_steel", (0.0, bar_y, bar_z - 0.01), (0.56, 0.045, 0.045))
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
    b.box("rustic_steel", (0.382, 0.075, 0.165), (0.108, 0.220, 0.190), bevel=0.014)
    b.cyl("iron", (0.395, 0.215, 0.245), (0.395, 0.215, 0.288), 0.026, 6)
    b.cyl("rustic_copper", (0.395, 0.215, 0.284), (0.395, 0.215, 0.392), 0.016, 6, r2=0.013)

    # Frosted molded rounded-square glass loaf dome reaching exact 0.600 height for lamp_lights.gd.
    stations = [
        (0.270, 0.218, 0.205, 0.070),
        (0.345, 0.208, 0.195, 0.074),
        (0.435, 0.186, 0.174, 0.076),
        (0.515, 0.156, 0.144, 0.074),
        (0.568, 0.116, 0.105, 0.062),
        (0.593, 0.068, 0.060, 0.036),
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
                "rustic_concrete",
                [r0[i], r0[j], r1[j], r1[i]],
                uv=[(u0, v0), (u1, v0), (u1, v1), (u0, v1)],
                normals=[n0[i], n0[j], n1[j], n1[i]],
            )

    r_top, n_top = rings[-1], norms[-1]
    for i in range(n_pts):
        j = (i + 1) % n_pts
        b.face(
            "rustic_concrete",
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
# 5. Programmable Speaker (1x1, tall ~3.58m, 3 radial flared horns)
# ---------------------------------------------------------------------------

def build_programmable_speaker():
    """Factorio 2.1 HR programmable-speaker: 2-tier riveted drum base, steel mast & 3 flared horns."""
    m = Model("programmable-speaker", seconds=2.0)
    b = m.body
    glow = m.part("glow")

    # Two-tiered riveted cylindrical base (z = 0.0 .. 0.86) matching ref-north.png.
    b.cyl("charcoal", (0.0, 0.0, 0.0), (0.0, 0.0, 0.05), 0.27, 10)
    b.cyl("tarnish", (0.0, 0.0, 0.05), (0.0, 0.0, 0.46), 0.255, 10)
    b.cyl("iron", (0.0, 0.0, 0.45), (0.0, 0.0, 0.50), 0.265, 10)
    b.cyl("tarnish", (0.0, 0.0, 0.50), (0.0, 0.0, 0.84), 0.195, 10, r2=0.175)
    b.cyl("iron", (0.0, 0.0, 0.83), (0.0, 0.0, 0.88), 0.185, 10)

    # 4 vertical cast ribs around the drum base + small signal terminal box at foot.
    for i in range(4):
        a = (i + 0.5) * tau / 4
        rx, ry = 0.25 * cos(a), 0.25 * sin(a)
        b.box("iron", (rx, ry, 0.25), (0.035, 0.035, 0.36), rot=(0.0, 0.0, a))
    b.box("iron", (0.24, -0.10, 0.22), (0.10, 0.12, 0.18))
    b.cyl("rustic_red", (0.27, -0.13, 0.32), (0.27, -0.13, 0.36), 0.018, 5)
    b.cyl("rustic_green", (0.27, -0.07, 0.32), (0.27, -0.07, 0.36), 0.018, 5)

    # Tall slender tapered brushed steel mast (z = 0.88 .. 3.04).
    b.cyl("charcoal", (0.0, 0.0, 0.88), (0.0, 0.0, 0.96), 0.12, 8, caps=False)
    b.cyl("rustic_steel", (0.0, 0.0, 0.96), (0.0, 0.0, 3.00), 0.100, 8, r2=0.076, caps=False)

    # Red & green signal wires spiraling neatly up the upper mast into the horn hub.
    _wire(b, "rustic_red", [
        (-0.08, -0.04, 2.05),
        (-0.11, -0.07, 2.40),
        (-0.05, -0.10, 2.75),
        (-0.02, -0.08, 2.98),
    ], r=0.017, n=4, bend_r=0.06)
    _wire(b, "rustic_green", [
        (0.08, -0.05, 1.95),
        (0.02, -0.11, 2.35),
        (0.07, -0.09, 2.72),
        (0.04, -0.08, 2.98),
    ], r=0.017, n=4, bend_r=0.06)

    # Top cylindrical hub cap (z = 2.96 .. 3.32) + subtle oscillating beacon cap.
    b.cyl("tarnish", (0.0, 0.0, 2.96), (0.0, 0.0, 3.30), 0.105, 8)
    pulse = m.part(
        "HornPulse",
        pivot=(0.0, 0.0, 3.32),
        axis=Z,
        motion=lambda t: ((0.0, 0.0, 0.020 * sin(tau * t)), 0.0),
    )
    pulse.cyl("iron", (0.0, 0.0, 3.30), (0.0, 0.0, 3.34), 0.092, 8)
    glow.cyl("signal_red", (0.0, 0.0, 3.33), (0.0, 0.0, 3.37), 0.045, 6)

    # Three radial flared exponential horns (matching Factorio's 3-horn cluster in ref-north.png).
    hub = (0.0, 0.0, 3.14)
    horns = [
        (-52.0, 14.0),   # Front-south-east horn (facing camera)
        (68.0, 30.0),    # High back-east horn
        (184.0, 16.0),   # West horn
    ]
    for az_deg, el_deg in horns:
        az, el = radians(az_deg), radians(el_deg)
        d = (cos(el) * cos(az), cos(el) * sin(az), sin(el))
        p_neck = add(hub, mul(d, 0.08))
        p_throat = add(hub, mul(d, 0.21))
        p_mid = add(hub, mul(d, 0.30))
        p_rim = add(hub, mul(d, 0.42))
        p_inner = add(hub, mul(d, 0.26))
        p_plug = add(hub, mul(d, 0.39))

        # Driver neck + 2-stage flared exponential horn bell.
        b.cyl("iron", p_neck, p_throat, 0.068, 8, r2=0.078)
        b.cyl("tarnish", p_throat, p_mid, 0.078, 8, r2=0.145, caps=False)
        b.cyl("tarnish", p_mid, p_rim, 0.145, 8, r2=0.225, caps=False)
        # Lip rim & recessed dark acoustic cavity + central bullet phase plug.
        b.ring("rustic_steel", add(p_rim, mul(d, -0.02)), p_rim, 0.230, 0.195, 8)
        b.cyl("charcoal", p_throat, add(p_rim, mul(d, -0.015)), 0.072, 8, r2=0.192, caps=True)
        pulse.cyl("rustic_steel", p_inner, p_plug, 0.052, 6, r2=0.008)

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
