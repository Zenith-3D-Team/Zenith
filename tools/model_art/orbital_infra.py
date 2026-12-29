"""Batch 011 — Orbital Hub, Cargo Bay & Rail/Heat Infra generators for the Foundry pack.

Builds 5 Factorio 2.1 HR-matched entity families (33 GLBs) in Z-up tile space
(+X east, +Y north, +Z up) and exports ground-centred glTF 2.0 binaries (-Z north):
  - space-platform-hub    (1 GLB, 8x8 command cockpit, NE thruster/cargo pit, SE dish, SW ochre pit)
  - cargo-bay*            (13 GLBs: 4x4 base + 12 modular 2x2 wall/corner/inner connection skirts)
  - rail-signal           (1 GLB, 3-lamp trackside cast-iron signal with anim_lit_green/yellow/red)
  - rail-chain-signal     (1 GLB, caged lantern + relay box with anim_lit_blue/green/red/yellow)
  - heat-pipe*            (17 GLBs: base + 16 autotile shapes with twin copper conductors & hot fins)
"""
from math import atan2, cos, dist, pi, radians, sin, sqrt, tau
from pathlib import Path

from forge import Model, O, X, Y, Z, add, basis, cross, dot, mul, rotate, sub, unit
from mechanisms import curved_pipe, dome
from power_grid import _lerp, _uv_sphere

ROOT = Path(__file__).resolve().parents[2]
PACK = ROOT / "model-packs" / "foundry"


# ---------------------------------------------------------------------------
# Shared geometry helpers (pure forge + math, <=16 swatches per GLB)
# ---------------------------------------------------------------------------

def _parabolic_dish(part, mat_face, mat_rim, mat_rib, center, forward, radius=0.86,
                    depth=0.22, n_az=16, n_rad=4):
    """Build a segmented concave parabolic dish facing `forward`."""
    fw = unit(forward)
    u, v = basis(fw)
    rings = []
    for ir in range(n_rad + 1):
        s = ir / n_rad
        r = radius * s
        z_off = depth * (s * s)
        ring = []
        for ia in range(n_az):
            ang = ia * tau / n_az
            radial = add(mul(u, cos(ang)), mul(v, sin(ang)))
            pt = add(center, add(mul(radial, r), mul(fw, z_off)))
            ring.append(pt)
        rings.append(ring)

    # Inner concave face + rear convex shell (offset along -fw).
    back_off = mul(fw, -0.045)
    for ia in range(n_az):
        ib = (ia + 1) % n_az
        # Center triangle fan (ir=0..1)
        part.face(mat_face, [center, rings[1][ia], rings[1][ib]])
        part.face(mat_rim, [add(center, back_off), add(rings[1][ib], back_off), add(rings[1][ia], back_off)])
        for ir in range(1, n_rad):
            a0, b0 = rings[ir][ia], rings[ir][ib]
            a1, b1 = rings[ir + 1][ia], rings[ir + 1][ib]
            part.face(mat_face, [a0, a1, b1, b0])
            part.face(mat_rim, [add(a0, back_off), add(b0, back_off), add(b1, back_off), add(a1, back_off)])
        # Outer rim band.
        f0, f1 = rings[-1][ia], rings[-1][ib]
        part.face(mat_rim, [f0, add(f0, back_off), add(f1, back_off), f1])

    # 8 rear structural radial ribs + central feed boom & receiver tripod.
    for k in range(8):
        ang = k * tau / 8
        radial = add(mul(u, cos(ang)), mul(v, sin(ang)))
        p0 = add(center, add(mul(radial, 0.14), mul(fw, -0.05)))
        p1 = add(center, add(mul(radial, radius * 0.94), mul(fw, depth * 0.85 - 0.05)))
        part.beam(mat_rib, p0, p1, 0.045, 0.055, up=fw)
    boom_tip = add(center, mul(fw, 0.62))
    part.cyl(mat_rib, center, boom_tip, 0.036, 6)
    part.cyl(mat_face, boom_tip, add(boom_tip, mul(fw, 0.08)), 0.058, 8)
    for k in range(3):
        ang = k * tau / 3 + 0.35
        radial = add(mul(u, cos(ang)), mul(v, sin(ang)))
        leg_base = add(center, add(mul(radial, radius * 0.72), mul(fw, depth * 0.52)))
        part.cyl(mat_rib, leg_base, add(center, mul(fw, 0.52)), 0.018, 5)


def _pit_interior(p, cx, cy, r_in, r_out, z_floor, z_rim, rim_mat, segs=22):
    """Deep cargo/thruster shaft pit with beveled rim, dark wall panels & copper conduit rings."""
    # Outer drum + beveled upper rim collar + inner steel lip.
    p.ring("gunmetal", (cx, cy, z_floor), (cx, cy, z_rim - 0.16), r_out, r_in + 0.04, segs)
    p.ring(rim_mat, (cx, cy, z_rim - 0.16), (cx, cy, z_rim), r_out + 0.02, r_in, segs)
    p.ring("rustic_steel", (cx, cy, z_rim - 0.12), (cx, cy, z_rim + 0.015), r_in + 0.04, r_in - 0.03, segs)
    p.cyl("charcoal", (cx, cy, z_floor), (cx, cy, z_floor + 0.04), r_in + 0.02, segs)

    # Vertical structural ribs & copper thermal conduit rings lining the inside pit wall.
    rib_count = 10
    for k in range(rib_count):
        ang = (k + 0.5) * tau / rib_count
        rx = cx + (r_in - 0.04) * cos(ang)
        ry = cy + (r_in - 0.04) * sin(ang)
        p.box("iron", (rx, ry, (z_floor + z_rim) * 0.5 - 0.04),
              (0.07, 0.14, z_rim - z_floor - 0.16), rot=(0, 0, ang))
    # Horizontal copper conduit rings inside pit.
    ring_heights = [z_floor + (z_rim - z_floor) * f for f in (0.34, 0.62, 0.82)] if (z_rim - z_floor) > 1.5 else [
        z_floor + (z_rim - z_floor) * f for f in (0.40, 0.72)
    ]
    for zr in ring_heights:
        p.ring("rustic_copper", (cx, cy, zr - 0.028), (cx, cy, zr + 0.028), r_in - 0.04, r_in - 0.11, 18)
    # Vertical copper riser conduits dropping down the pit interior.
    for k in range(6):
        ang = radians(25 + k * 58)
        px = cx + (r_in - 0.08) * cos(ang)
        py = cy + (r_in - 0.08) * sin(ang)
        p.cyl("rustic_copper", (px, py, z_floor + 0.08), (px, py, z_rim - 0.18), 0.032, 6)


def _louver_box(p, mat_body, mat_slat, center, size, slats=4, face="-y"):
    """Machinery housing with recessed horizontal cooling louver slats."""
    cx, cy, cz = center
    sx, sy, sz = size
    p.box(mat_body, center, size, bevel=min(0.03, min(size) * 0.12))
    for k in range(slats):
        z = cz - sz * 0.30 + k * (sz * 0.60 / max(1, slats - 1))
        if face == "-y":
            p.box(mat_slat, (cx, cy - sy * 0.505, z), (sx * 0.76, 0.02, sz * 0.09))
        elif face == "+x":
            p.box(mat_slat, (cx + sx * 0.505, cy, z), (0.02, sy * 0.76, sz * 0.09))
        elif face == "-x":
            p.box(mat_slat, (cx - sx * 0.505, cy, z), (0.02, sy * 0.76, sz * 0.09))


# ---------------------------------------------------------------------------
# 1. Space Platform Hub (8x8)
# ---------------------------------------------------------------------------

def _chamfered_case(p, mat, center, size, cut, taper=0.0):
    """Eight-sided pressings with recessed corners and a rolled-in shoulder."""
    cx, cy, cz = center
    w, d, h = (q * 0.5 for q in size)
    def layer(z, delta):
        x, y = w - delta, d - delta
        return [(cx + u, cy + v, cz + z) for u, v in (
            (-x + cut, -y), (x - cut, -y), (x, -y + cut), (x, y - cut),
            (x - cut, y), (-x + cut, y), (-x, y - cut), (-x, -y + cut))]
    low, high = layer(-h, 0), layer(h, taper)
    p.face(mat, low[::-1])
    p.face(mat, high)
    for i in range(8):
        p.face(mat, [low[i-1], low[i], high[i], high[i-1]])


def _dog_bolts(p, cx, cy, z, r, count, mat="rustic_steel"):
    """Low hex fasteners on a circular pitch. Hidden bottom faces are omitted."""
    for k in range(count):
        a = tau * (k + 0.5) / count
        x, y = cx + r * cos(a), cy + r * sin(a)
        rim = [(x + 0.038 * cos(a + t * tau / 6), y + 0.038 * sin(a + t * tau / 6), z + 0.03) for t in range(6)]
        p.face(mat, rim)
        for i in range(6):
            p.face(mat, [sub(rim[i-1], (0, 0, 0.032)), sub(rim[i], (0, 0, 0.032)), rim[i], rim[i-1]])


def _pressure_bands(b, x, y, radius, height):
    """External girdles and stiffeners following the round shafts."""
    for f in (0.24, 0.76):
        z = height * f
        b.ring("rust_smooth", (x, y, z - 0.065), (x, y, z + 0.065), radius+0.036, radius-0.025, 24)
    for k in range(12):
        a = (k + 0.5) * tau / 12
        b.box("rustic_steel", (x + radius*cos(a), y + radius*sin(a), height*0.50),
              (0.14, 0.12, height - 0.38), rot=(0, 0, a))
    for k in range(12):
        a = k * tau / 12
        b.box("iron", (x + (radius-0.22)*cos(a), y + (radius-0.22)*sin(a), height+0.005),
              (0.38, 0.036, 0.018), rot=(0, 0, a))


def _bridge_windows(b):
    """Sloped reinforced front glazing and wraparound inset side windows."""
    _chamfered_case(b, "iron", (-1.94, 2.30, 1.78), (2.11, 2.50, 0.26), 0.27)
    _chamfered_case(b, "fulgora_cream", (-1.94, 2.30, 2.32), (2.10, 2.47, 0.94), 0.27, 0.19)
    _chamfered_case(b, "rustic_steel", (-1.94, 2.30, 2.83), (1.86, 2.24, 0.15), 0.20, 0.04)
    _chamfered_case(b, "fulgora_cream", (-1.94, 2.30, 2.99), (1.88, 2.22, 0.26), 0.20, 0.09)
    # The panes stand off the sloping hull on rubber seals, below an overhanging visor.
    for x in (-2.39, -1.94, -1.49):
        b.box("charcoal", (x, 1.14, 2.36), (0.452, 0.082, 0.70), rot=(-0.20, 0, 0))
        b.box("glass", (x, 1.092, 2.37), (0.387, 0.033, 0.59), rot=(-0.20, 0, 0))
    b.box("rustic_steel", (-1.94, 1.19, 2.75), (1.50, 0.22, 0.08), bevel=0.024)
    for side in (-1, 1):
        for y in (1.93, 2.67):
            b.box("charcoal", (-1.94+side*0.96, y, 2.37), (0.095, 0.73, 0.69), rot=(0,-0.2*side,0))
            b.box("glass", (-1.94+side*1.01, y, 2.38), (0.03, 0.65, 0.56), rot=(0,-0.2*side,0))
    for x in (-2.38, -1.94, -1.50):
        b.box("gunmetal", (x, 3.45, 2.21), (0.39, 0.13, 0.62), rot=(0.2,0,0))
        for i in range(4):
            b.box("charcoal", (x, 3.55 - i * 0.025, 2.05+i*0.12), (0.30, 0.024, 0.07))
    for x, y in ((-2.28, 1.95), (-2.28, 2.83), (-1.56, 2.83)):
        b.box("iron", (x, y, 3.13), (0.63, 0.77, 0.07), bevel=0.022)
        b.box("glass", (x, y, 3.169), (0.54, 0.68, 0.025))
        b.box("rustic_steel", (x, y, 3.19), (0.58, 0.045, 0.03))
    # Raised enamel side cheeks screen the roof glass and meet the angled visor.
    for side in (-1,1):
        x = -1.94 + side*0.90
        b.box("enamel",(x,2.27,3.046),(0.215,1.83,0.252),bevel=0.073)
        b.box("enamel",(x,1.309,2.62),(0.238,0.49,1.01),bevel=0.087,rot=(-0.21,0,0))
        b.box("gunmetal",(x,1.00,2.326),(0.254,0.15,0.224),bevel=0.038)
        for y in (1.70,2.12,2.71,3.04):
            b.cyl("iron",(x,y,3.143),(x,y,3.209),0.043,6)
    b.box("enamel",(-1.94,1.295,2.973),(1.66,0.34,0.29),bevel=0.066,rot=(-0.19,0,0))
    b.box("enamel",(-2.525,1.073,2.318),(0.256,0.283,0.971),bevel=0.058,rot=(-0.23,0,0))
    for x in (-2.64, -1.24):
        b.cyl("ochre_smooth", (x, 1.68, 3.18), (x, 2.99, 3.18), 0.042, 6)
        for y in (1.69, 2.98):
            b.box("iron", (x,y,3.14), (0.10,0.11,0.12))


def _hub_pressure_cap(m, ux, uy, uz, ne):
    """A shallow domed door with two counterbalanced hinge arms and a bolted inspection plate."""
    lid_r = 1.52
    hinge = (ux + lid_r * ne[0], uy + lid_r * ne[1], uz + 0.06)
    lid = m.part("HubUpperLid", pivot=hinge)
    # The round plug rides the NE arms. The opposite half of the collar folds
    # away independently, with the locking dog and its ribs attached.
    front = m.part("HubFrontRim", pivot=(ux-lid_r*ne[0], uy-lid_r*ne[1], uz+.06))
    lid.cyl("iron", (ux,uy,uz+.018), (ux,uy,uz+.096), .917, 32)
    lid.cyl("gunmetal", (ux,uy,uz-.102), (ux,uy,uz+.021), .52, 12)
    profile = [(.94,.022), (1.515,.022), (1.515,.094), (1.442,.149),
               (1.12,.223), (.94,.23)]
    for k in range(32):
        a = k*tau/32
        leaf = lid if (k+4)%32 < 16 else front
        def pt(r, z, offset):
            return (ux+r*cos(a+offset),uy+r*sin(a+offset),uz+z)
        for j, ((r0,z0),(r1,z1)) in enumerate(zip(profile,profile[1:]+profile[:1])):
            mat = "iron" if j in (0, 1, 5) else "rustic_enamel"
            if j == 3 and 3 <= (k-9)%16 < 15:
                mat = "fulgora_blue"
            leaf.face(mat, [pt(r0,z0,0),pt(r0,z0,tau/32),pt(r1,z1,tau/32),pt(r1,z1,0)])
        if k % 16 == 12:
            leaf.face("iron", [pt(r,z,0) for r,z in profile])
        if k % 16 == 11:
            leaf.face("iron", [pt(r,z,tau/32) for r,z in reversed(profile)])
        if k % 4 == 2:
            leaf.box("rustic_steel",pt(1.28,.192,0),(.397,.040,.022),rot=(0,.22,a))
            leaf.box("iron",pt(1.22,.014,0),(.54,.074,.052),rot=(0,0,a))
    lid.cyl("rustic_steel",(ux,uy,uz+0.095),(ux,uy,uz+0.245),0.917,32)
    lid.cyl("rustic_enamel",(ux,uy,uz+0.245),(ux,uy,uz+0.291),0.887,32,r2=0.834)
    _dog_bolts(lid,ux,uy,uz+0.291,0.716,16,"iron")
    across = (-ne[1],ne[0],0.0)
    def at(d, t, z):
        return add((ux,uy,uz+z),add(mul(ne,d),mul(across,t)))
    # The two freestanding arms carry the cap. The opposite edge has a single locking dog.
    lid.box("rustic_steel",at(0.53,0,0.32),(0.46,1.02,0.091),bevel=0.035,rot=(0,0,pi/4))
    for off in (-0.43,0.43):
        lid.beam("charcoal",at(0.33,off,0.39),at(1.38,off,0.23),0.179,0.148)
        lid.beam("gunmetal",at(0.36,off,0.47),at(1.31,off,0.328),0.115,0.036)
        for dx in (0.48,0.78,1.08):
            lid.box("iron",at(dx,off,0.472-0.15*(dx-0.36)),(0.073,0.17,0.041),rot=(0,0.15,pi/4))
        lid.cyl("gunmetal",at(1.40,off-0.175,0.228),at(1.40,off+0.175,0.228),0.135,10)
        for t in (off-0.105,off+0.105):
            lid.cyl("iron",at(1.4,t-0.023,0.228),at(1.4,t+0.023,0.228),0.147,10)
    lid.pipe("gunmetal", [at(-.54,-.08,.28), at(-.54,-.08,.39), at(-.54,.08,.39),
                          at(-.54,.08,.28)], .022, 6)
    front.box("charcoal",at(-1.245,0,0.208),(0.47,0.68,0.081),rot=(0,-0.22,pi/4))
    for t in (-0.29,0.29):
        front.beam("gunmetal",at(-1.48,t,0.222),at(-0.95,t,0.315),0.074,0.093)
    front.cyl("iron",at(-1.41,-0.31,0.23),at(-1.41,0.31,0.23),0.096,10)
    front.box("rustic_steel",at(-1.38,0,0.30),(0.25,0.16,0.133),bevel=0.026,rot=(0,0,pi/4))


def _hub_lower_hatch(m, lx, ly, ne):
    """Recessed hazard-painted panels. Stripes terminate at the curved edges of the doors."""
    for name, side in (("HubLowerLidNE", 1), ("HubLowerLidSW", -1)):
        direction = mul(ne,side)
        across = (-direction[1],direction[0],0)
        angle = atan2(direction[1],direction[0])
        def point(d, t, z):
            return add((lx, ly, z), add(mul(direction, d), mul(across, t)))
        hp = m.part(name, pivot=point(1.30,0,1.075))
        plate = [point(0.018 + 1.252*cos(a), 1.252*sin(a), 1.04)
                 for a in (pi*(i/16-0.5) for i in range(17))]
        hp.prism("charcoal",plate,(0,0,0.07))
        # Clip the painted bands against the semicircle, leaving a steel lip along its edge.
        for j in range(-4,4):
            band = [(0.065 + 1.145*cos(a),1.145*sin(a)) for a in (pi*(i/18-0.5) for i in range(19))]
            for sign,limit in ((1,0.412*j+0.012),(-1,0.412*j+0.179)):
                polygon,band = band,[]
                for i,q in enumerate(polygon):
                    p = polygon[i-1]
                    dp = sign*(p[1] - 0.60*p[0] - limit)
                    dq = sign*(q[1] - 0.60*q[0] - limit)
                    if (dp>0) != (dq>0):
                        band.append(tuple(a + (b-a)*dp/(dp-dq) for a,b in zip(p,q)))
                    if dq>0:
                        band.append(q)
            if len(band)>2:
                hp.face("rustic_yellow",[point(d,t,1.115) for d,t in band])
        for t in (-0.68,0,0.68):
            w = sqrt(1.21**2-t*t)
            hp.box("iron",point(w*0.5+0.022,t,1.148),(w,0.078,0.085),rot=(0,0,angle))
            hp.box("iron",point(w*0.5+0.022,t,1.013),(w,0.10,0.06),rot=(0,0,angle))
            for dx in (0.13,0.66):
                hp.cyl("gunmetal",point(dx,t,1.19),point(dx,t,1.21),0.033,6)
        hp.box("iron",point(0.047,0,1.156),(0.068,2.46,0.094),rot=(0,0,angle))
        hp.box("gunmetal",point(0.05,0,1.208),(0.034,2.41,0.018),rot=(0,0,angle))
        for s in (-1,1):
            hp.cyl("rustic_steel",point(1.086,s*0.15,1.163),point(1.086,s*0.48,1.163),0.063,8)


def build_space_platform_hub():
    """8 x 8 cockpit, two access shafts and the telemetry block."""
    m = Model("space-platform-hub", seconds=2.0)
    b = m.body
    # Inset the frame under the pods so the machinery breaks up the silhouette.
    _chamfered_case(b, "charcoal", (0,0,0.07), (6.80,6.71,0.14), 1.19)
    _chamfered_case(b, "iron", (0,0,0.14), (6.68,6.61,0.035), 1.19)
    for x,y,r in ((-1.65,-1.72,1.82),(1.22,1.52,1.85)):
        b.cyl("iron",(x,y,0),(x,y,0.178),r,24)
    for x,y in ((-2.12,2.01),(2.07,-1.85)):
        _chamfered_case(b,"gunmetal",(x,y,0.076),(2.85,2.96,0.152),0.49)

    # -----------------------------------------------------------------------
    # NW Quadrant: Elevated Command Cockpit Bridge & Dual Antennas
    # -----------------------------------------------------------------------
    # Lower machinery pedestal & flanking west wing.
    _louver_box(b, "gunmetal", "charcoal", (-1.92, 2.15, 0.92), (1.98, 2.32, 1.56), slats=4, face="-y")
    b.box("fulgora_blue", (-2.05, 0.98, 0.65), (0.64, 0.10, 0.68), bevel=0.015)
    for lx in (-2.58, -1.26):
        b.cyl("iron", (lx, 0.92, 0.14), (lx, 0.92, 1.68), 0.085, 8)
    _louver_box(b, "gunmetal", "charcoal", (-3.22, 1.72, 1.10), (0.72, 2.65, 1.92), slats=5, face="-x")
    b.box("rustic_enamel", (-3.32, 0.02, 0.72), (0.58, 1.05, 1.16), bevel=0.04)
    b.cyl("iron", (-3.35, -0.02, 1.38), (-3.35, -0.02, 1.76), 0.18, 10)
    curved_pipe(b, "gunmetal", [(-3.18, 0.45, 1.02), (-2.80, 0.68, 0.98), (-2.48, 0.90, 0.56)],
                0.065, n=6, bend_r=0.10, flanges=False)

    _bridge_windows(b)
    # The bridge's port wing has a sloped blue lookout and a separate maintenance duct.
    _chamfered_case(b,"fulgora_cream",(-3.105,1.75,2.11),(0.922,2.44,0.39),0.17,0.09)
    b.box("iron",(-3.132,2.367,2.322),(0.492,0.717,0.138),bevel=0.06)
    for k in range(5):
        b.box("charcoal",(-3.14,2.115+0.124*k,2.395),(0.355,0.083,0.052))
    b.box("enamel",(-3.054,1.219,2.40),(0.792,1.134,0.543),bevel=0.131,rot=(0.33,0,0))
    b.box("iron",(-3.052,1.038,2.623),(0.645,0.825,0.078),bevel=0.036,rot=(0.33,0,0))
    b.box("fulgora_blue",(-3.052,1.018,2.663),(0.533,0.704,0.045),rot=(0.33,0,0))
    b.box("rustic_steel",(-3.052,1.003,2.687),(0.053,0.717,0.053),rot=(0.33,0,0))
    for x in (-3.36,-2.76):
        for y in (0.70,1.014,1.37):
            z = 2.677+0.346*(y-1.014)
            b.cyl("gunmetal",(x,y,z-0.07),(x,y,z+0.014),0.031,6)
    curved_pipe(b,"iron",[(-3.46,1.29,1.99),(-3.743,1.29,1.99),(-3.743,0.22,0.69),
                          (-3.743,-0.52,0.802),(-3.32,-0.93,0.899)],0.118,n=8,bend_r=0.25,flanges=False)
    for y in (-0.01,-0.39):
        b.cyl("gunmetal",(-3.743,y,0.734),(-3.743,y-0.084,0.748),0.153,8)
    for side in (-1,1):
        x = -1.92 + side * 0.68
        curved_pipe(b, "rustic_copper", [(x,1.10,1.68),(x,0.77,1.63),(x,0.77,0.42),
                                        (x-side*0.54,0.77,0.42),(x-side*0.54,1.02,0.42)],
                    0.062, n=7, bend_r=0.15, flanges=False)
        for z in (0.66,1.33):
            b.cyl("gunmetal", (x,0.77,z), (x,0.77,z+0.09), 0.093, 8)

    # Cockpit SE sensor drum + dual tall roof antennas (matching ~5.45 max height).
    for y0, y1, r, color in ((1.21,0.83,0.30,"iron"),(0.85,0.77,0.34,"rustic_steel"),
                              (0.77,0.69,0.26,"charcoal"),(0.69,0.65,0.21,"glass")):
        b.cyl(color, (-1.44,y0,1.96), (-1.44,y1,1.96), r, 12)
    b.ring("gunmetal",(-1.44,0.815,1.96),(-1.44,0.614,1.96),0.286,0.192,16)
    for i in range(8):
        a = i*tau/8
        x,z = -1.44+0.307*cos(a),1.96+0.307*sin(a)
        b.cyl("iron",(x,0.821,z),(x,0.738,z),0.032,6)
    b.cyl("glass",(-1.44,0.667,1.96),(-1.44,0.606,1.96),0.162,12,r2=0.107)
    b.box("rustic_enamel", (-1.60,2.03,3.19), (0.64,0.66,0.22), bevel=0.075)
    for i in range(4):
        b.box("iron", (-1.54,1.83+i*0.105,3.301), (0.32,0.055,0.02))
    b.cyl("rustic_enamel", (-1.80, 2.26, 3.12), (-1.80, 2.26, 3.68), 0.095, 8)
    b.cyl("rustic_steel", (-1.80, 2.26, 3.68), (-1.80, 2.26, 5.44), 0.026, 6, r2=0.012)
    b.cyl("iron", (-2.04, 2.48, 3.12), (-2.04, 2.48, 3.52), 0.075, 8)
    b.cyl("rustic_steel", (-2.04, 2.48, 3.52), (-2.04, 2.48, 4.52), 0.020, 6, r2=0.010)
    for z0,z1,r,mat in ((3.13,3.21,0.21,"iron"),(3.21,3.48,0.156,"enamel"),(3.48,3.57,0.132,"ochre_smooth")):
        b.cyl(mat,(-1.80,2.26,z0),(-1.80,2.26,z1),r,10)
    for mat,off in (("charcoal",0.0),("iron",0.07)):
        curved_pipe(b,mat,[(-1.78,2.16,3.45),(-1.56,2.18,3.43),(-1.28,2.32,3.36),
                           (-1.28+off,2.45,3.109)],0.026,n=5,bend_r=0.08,flanges=False)
    curved_pipe(b, "rustic_copper", [(-1.62, 2.22, 3.14), (-1.42, 1.92, 3.04), (-0.98, 1.54, 2.52), (-0.88, 1.22, 1.75)],
                0.028, n=6, bend_r=0.08, flanges=False)

    # -----------------------------------------------------------------------
    # NE Quadrant: Deep Recessed Thruster/Cargo Pit & Upper Hatch
    # -----------------------------------------------------------------------
    ux, uy, uz = 1.22, 1.52, 2.74
    _pit_interior(b, ux, uy, 1.42, 1.88, 0.14, uz, "iron", segs=24)
    _pressure_bands(b, ux, uy, 1.88, uz)
    for ang_deg in (30, 95, 155, 295, 345):
        ra = radians(ang_deg)
        b.box("iron", (ux + 1.90 * cos(ra), uy + 1.90 * sin(ra), uz - 0.34),
              (0.24, 0.28, 0.66), bevel=0.025, rot=(0, 0, ra))
        b.box("rustic_steel", (ux + 1.98 * cos(ra), uy + 1.98 * sin(ra), uz - 0.22),
              (0.06, 0.15, 0.28), rot=(0, 0, ra))
    # Prominent NE corner ochre bracket fins (iconic silhouette from ref-north.png).
    for bx, by, bz in ((2.78, 3.24, 3.04), (3.38, 2.52, 2.68)):
        b.box("iron", (bx, by, bz * 0.48), (0.42, 0.38, bz - 0.32), bevel=0.03)
        b.box("rustic_yellow", (bx, by, bz - 0.18), (0.46, 0.42, 0.42), bevel=0.04)
        b.cyl("charcoal", (bx, by - 0.22, bz - 0.18), (bx, by - 0.25, bz - 0.18), 0.08, 8)
    _louver_box(b, "rustic_enamel", "charcoal", (3.24, 1.38, 1.14), (0.86, 2.95, 1.98), slats=6, face="+x")

    # Central rounded cowl/latch intake housing between NE and SW pits.
    b.box("rustic_enamel", (0.42, -0.18, 1.72), (0.88, 0.92, 0.72), bevel=0.08, rot=(0.25, 0.0, 0.65))
    b.box("gunmetal",(-0.156,-0.039,2.109),(0.687,1.021,0.495),bevel=0.107,rot=(0.35,0,-0.69))
    b.box("iron",(-0.164,-0.114,2.35),(0.417,0.34,0.067),rot=(0.35,0,-0.69))
    b.ring("rustic_steel",(-0.386,-0.3,2.035),(-0.688,-0.665,1.886),0.166,0.103,10)
    b.cyl("charcoal",(-0.619,-0.582,1.918),(-0.644,-0.617,1.909),0.103,10)
    b.cyl("charcoal", (0.20, -0.45, 1.66), (0.10, -0.58, 1.56), 0.16, 10)
    b.box("rustic_yellow", (0.12, -0.78, 1.14), (0.52, 0.42, 0.34), bevel=0.03)

    ne = unit((1.0, 1.0, 0.0))
    _hub_pressure_cap(m, ux, uy, uz, ne)
    for k in range(6):
        a = tau*(k+0.5)/6
        pos = (ux+1.72*cos(a),uy+1.72*sin(a),uz)
        b.box("charcoal",pos,(0.282,0.221,0.178),bevel=0.028,rot=(0,0,a))
        b.box("gunmetal",add(pos,(0,0,0.11)),(0.26,0.11,0.064),rot=(0,0,a))
    for i,mat in enumerate(("iron","rustic_copper")):
        x = 3.21 + 0.154*i
        curved_pipe(b,mat,[(2.856,2.39,2.42),(x,2.29,2.42),(x,1.34,2.48),
                           (x,0.149,2.51),(2.704,-0.16,2.17)],0.075,n=7,bend_r=0.24,flanges=False)


    # -----------------------------------------------------------------------
    # SW Quadrant: Ochre-Accented Circular Cargo Hatch Pit & Split Trapdoors
    # -----------------------------------------------------------------------
    lx, ly, lz = -1.65, -1.72, 1.18
    _pit_interior(b, lx, ly, 1.44, 1.84, 0.14, lz, "fulgora_cream", segs=24)
    _pressure_bands(b, lx, ly, 1.84, lz)
    # Four iconic ochre clamp/hinge housings gripping the SW collar.
    for ang_deg, w_cl in ((180, 0.65), (110, 0.56), (5, 0.47), (235, 0.59)):
        ra = radians(ang_deg)
        b.box("ochre_smooth", (lx + 1.66 * cos(ra), ly + 1.66 * sin(ra), lz - 0.06),
              (0.42, w_cl, 0.34), bevel=0.03, rot=(0, 0, ra))
        b.box("charcoal", (lx + 1.66 * cos(ra), ly + 1.66 * sin(ra), lz + 0.115),
              (0.18, w_cl * 0.65, 0.02), rot=(0, 0, ra))
        for off in (-1,1):
            x = lx + 1.65*cos(ra) - off*(w_cl*0.5+0.04)*sin(ra)
            y = ly + 1.65*sin(ra) + off*(w_cl*0.5+0.04)*cos(ra)
            b.box("iron",(x,y,lz+0.04),(0.386,0.08,0.13),rot=(0,0,ra))
            b.cyl("gunmetal",(x,y,lz+0.104),(x,y,lz+0.14),0.052,6)
    _dog_bolts(b, lx, ly, lz, 1.72, 16)
    for k in range(8):
        a = (k+0.5)*tau/8
        b.box("gunmetal", (lx+1.50*cos(a), ly+1.50*sin(a), lz+0.014),
              (0.15,0.26,0.038), rot=(0,0,a))

    _hub_lower_hatch(m, lx, ly, ne)

    # -----------------------------------------------------------------------
    # SE Quadrant: Telemetry Consoles, Observation Bay & Parabolic Dish Array
    # -----------------------------------------------------------------------
    _chamfered_case(b, "iron", (2.12,-1.85,0.56), (2.85,2.95,0.88), 0.43)
    _chamfered_case(b, "rustic_enamel", (2.12,-1.85,1.04), (2.88,2.99,0.38), 0.41, 0.15)
    _chamfered_case(b, "fulgora_cream", (2.13,-1.83,1.54), (2.54,2.59,0.65), 0.34, 0.18)
    # Tapered pressure window surrounds the observation bay on three facets.
    for x,y,w,angle in ((2.10,-3.10,1.41,0),(3.015,-2.892,0.612,pi/4),(3.25,-2.32,0.764,pi/2)):
        for size,offset,z,mat in ((0.62,0.016,1.423,"iron"),(0.452,0.097,1.422,"fulgora_blue"),
                                  (0.291,0.124,1.411,"glass"),(0.062,0.109,1.722,"enamel")):
            b.box(mat,(x+offset*sin(angle),y-offset*cos(angle),z),(w,0.087,size),rot=(-0.26,0,angle))
        for i in (-1,1):
            b.box("gunmetal",(x+i*w*0.475*cos(angle)+0.16*sin(angle),y+i*w*0.475*sin(angle)-0.16*cos(angle),1.409),
                  (0.05,0.06,0.54),rot=(-0.26,0,angle))
    for i in range(6):
        b.box("charcoal", (3.557,-2.18+i*0.221,0.61), (0.055,0.133,0.51))
        b.box("rustic_steel", (3.599,-2.21+i*0.221,0.61), (0.042,0.058,0.52))
    for y in (-2.41, -1.71):
        b.box("gunmetal", (3.36,y,1.47), (0.126,0.53,0.52), rot=(0,-0.26,0))
        for k in range(4):
            b.box("charcoal", (3.47-0.023*k,y,1.34+0.093*k), (0.035,0.39,0.051))
    # A low instrument deck, recessed manifold and angled navigation panel.
    _chamfered_case(b,"rustic_steel",(2.10,-1.828,1.90),(2.27,2.296,0.117),0.354,0.042)
    _chamfered_case(b,"enamel",(1.624,-2.37,2.014),(1.217,1.019,0.146),0.134,0.055)
    b.box("iron",(1.60,-2.419,2.086),(0.735,0.098,0.056))
    b.box("gunmetal",(1.69,-2.38,2.12),(0.147,0.779,0.129),bevel=0.041)
    for x in (1.22,2.046):
        for y in (-2.68,-2.08):
            b.cyl("iron",(x,y,2.08),(x,y,2.114),0.039,6)
    _chamfered_case(b,"gunmetal",(1.543,-1.311,2.041),(0.732,0.951,0.237),0.083)
    for i in range(6):
        b.box("iron",(1.543,-1.63+i*0.119,2.189),(0.559,0.073,0.071))
    b.box("iron",(2.53,-2.201,2.029),(0.834,1.09,0.231),bevel=0.077,rot=(0.19,0,0.46))
    for dx,dy,mat in ((-0.241,0.141,"lime"),(0.231,-0.083,"signal_red"),(-0.066,-0.281,"lime")):
        x,y,z = 2.53+dx,-2.201+dy,2.161+0.19*dy
        b.box("gunmetal",(x,y,z),(0.326,0.321,0.147),bevel=0.046,rot=(0.19,0,0.46))
        b.cyl("charcoal",(x,y,z+0.052),(x,y,z+0.121),0.101,8)
        b.cyl(mat,(x,y,z+0.12),(x,y,z+0.164),0.061,8)
    for i,mat in enumerate(("rustic_copper","iron")):
        x = 1.03 + i*0.156
        curved_pipe(b,mat,[(2.39,-0.941,2.15),(x,-0.996,2.164),(x,-1.61,2.13),
                          (0.827,-1.98,1.88),(0.827,-2.663,1.66),(0.375,-2.663,0.884)],
                    0.079,n=7,bend_r=0.192,flanges=False)
    for y in (-1.195,-1.53):
        b.box("gunmetal",(1.107,y,2.149),(0.374,0.067,0.196),bevel=0.022)
    # Lower SE observation viewport + steel ladder rungs.
    b.box("fulgora_blue", (2.18,-3.329,0.59), (1.76,0.12,0.65), bevel=0.045)
    for k in range(4):
        b.box("glass", (1.595+k*0.39,-3.405,0.585), (0.35,0.05,0.47))
    for z in (0.32,0.85):
        b.box("rustic_steel",(2.18,-3.411,z),(1.68,0.078,0.062))
    for rx in (1.02,1.27):
        b.cyl("rustic_steel", (rx,-3.446,0.16), (rx,-3.446,1.08), 0.03, 6)
    for rz in (0.22,0.40,0.58,0.76,0.94):
        b.cyl("rustic_steel", (1.02,-3.446,rz), (1.27,-3.446,rz), 0.023, 6)
    for z in (0.22,1.01):
        b.box("iron",(1.145,-3.287,z),(0.31,0.32,0.082))
    # Twin armored cables run across the outside skin into the console.
    for shift, mat in ((0.0,"rustic_copper"),(0.19,"gunmetal")):
        curved_pipe(b, mat, [(0.79,-0.85-shift,1.44), (0.53,-0.85-shift,1.44),
                             (0.53,-2.58-shift,1.44),(0.53,-2.99-shift,0.81),
                             (0.53,-2.99-shift,0.39),(1.13,-2.99-shift,0.39)],
                    0.078, n=8, bend_r=0.25, flanges=False)
        for point in (-1.42,-2.22):
            b.cyl("iron",(0.53,point,1.44),(0.53,point+0.12,1.44),0.11,8)

    # Parabolic Dish Array on SE corner turret pedestal.
    mx, my = 2.48, -1.12
    b.cyl("rustic_steel",(mx,my,1.94),(mx,my,2.122),0.389,12)
    b.cyl("rustic_enamel", (mx, my, 2.08), (mx, my, 2.40), 0.30, 12)
    b.cyl("iron", (mx, my, 2.40), (mx, my, 2.86), 0.13, 10)
    _uv_sphere(b, "rustic_steel", (mx, my, 2.88), 0.16, segs=10, rings=5)
    dish_origin = (mx - 0.04, my + 0.04, 3.04)
    dish_axis = unit((0.53,0.25,0.86))
    _parabolic_dish(b, "rustic_enamel", "iron", "rustic_steel", dish_origin,
                    dish_axis, radius=0.90, depth=0.225, n_az=24, n_rad=4)
    # Extend the feed to the braced receiver at the focus, as on the SE antenna.
    b.cyl("gunmetal", add(dish_origin, mul(dish_axis, .665)),
          add(dish_origin, mul(dish_axis, 1.12)), .031, 8)
    b.cyl("rustic_steel", add(dish_origin, mul(dish_axis, .93)),
          add(dish_origin, mul(dish_axis, 1.07)), .063, 8)
    # Feed support ring, segmented dish panels and reinforcing outer hoop.
    u, v = basis(dish_axis)
    for k in range(12):
        radial = add(mul(u,cos(k*tau/12)),mul(v,sin(k*tau/12)))
        def on_dish(r):
            return add(dish_origin,add(mul(radial,r),mul(dish_axis,0.225*(r/0.90)**2+0.006)))
        for r in (0.0,0.30,0.60):
            b.beam("rustic_steel",on_dish(r),on_dish(r+0.30),0.023,0.018,up=dish_axis)
    for r in (0.49,0.896):
        c = add(dish_origin,mul(dish_axis,0.225*(r/0.90)**2))
        b.ring("rustic_steel",sub(c,mul(dish_axis,0.012)),add(c,mul(dish_axis,0.026)),r+0.016,r-0.018,24)
    b.cyl("gunmetal", (mx,my,2.23), (mx,my,2.35), 0.33, 12)
    b.cyl("ochre_smooth",(mx,my,2.55),(mx,my,2.67),0.20,10)

    # Mid-deck machinery & copper/steel/signal cable tangle tying the 4 quadrants together.
    b.cyl("iron",(-0.87,0.72,0.159),(-0.87,0.72,1.54),0.211,10)
    b.cyl("rustic_copper",(-0.87,0.72,1.32),(-0.87,0.72,1.63),0.137,8)
    b.box("gunmetal", (-0.42, 0.48, 0.78), (1.16, 1.38, 1.28), bevel=0.05)
    _uv_sphere(b, "rustic_enamel", (-0.18, 0.52, 1.54), 0.40, segs=12, rings=6, scale=(1.0, 1.25, 0.78))
    b.cyl("iron", (-0.18, 0.06, 1.54), (-0.18, -0.06, 1.54), 0.12, 8)
    for pts, r, mat in (
        ([(-0.87,0.72,1.571),(-0.87,0.434,1.58),(-0.693,0.192,1.46),(-0.29,0.212,1.481)],0.046,"charcoal"),
        ([(-0.87,0.72,1.428),(-0.87,0.431,1.448),(-0.727,0.19,1.375),(-0.29,0.202,1.336)],0.044,"iron"),
        ([(0.24, 0.88, 1.02), (0.62, 0.55, 1.38), (1.08, 0.25, 1.28), (1.55, 0.15, 1.38)], 0.062, "rustic_copper"),
        ([(0.05, -3.28, 0.34), (0.50, -3.48, 0.36), (1.02, -3.42, 0.54), (1.42, -3.32, 0.42)], 0.095, "gunmetal"),
        ([(-3.42, -3.22, 0.45), (-3.42, -2.55, 0.45), (-3.42, -1.92, 0.96)], 0.060, "iron"),
    ):
        curved_pipe(b, mat, pts, r, n=6, bend_r=0.10, flanges=False)

    _dog_bolts(b, ux, uy, uz, 1.72, 16)
    for x in (-2.60,-2.25,-1.90,-1.55,-1.28):
        b.cyl("iron", (x,1.39,3.119), (x,1.39,3.154), 0.033, 6)
    for k in range(7):
        x = 1.39+0.27*k
        b.cyl("gunmetal", (x,-3.337,0.98), (x,-3.392,0.98), 0.033, 6)

    # North & East rear structural ribs + copper service mains.
    for nx in (-2.65, -2.05, -1.45, 0.85, 1.55, 2.25):
        b.box("iron", (nx, 3.44, 0.85), (0.08, 0.08, 1.38))
    b.cyl("rustic_copper", (-2.80, 3.48, 0.62), (2.40, 3.48, 0.62), 0.055, 6)
    b.cyl("iron", (3.66, -2.80, 0.72), (3.66, 2.60, 0.72), 0.055, 6)
    for x in (-2.64,-1.76,0.91,1.89,2.32):
        b.box("iron",(x,3.305,0.61),(0.097,0.511,0.178))
    for y in (-2.73,-1.96,0.067,1.174,2.437):
        b.box("gunmetal",(3.457,y,0.72),(0.59,0.094,0.179))


    # Front & rear detail aprons.
    _louver_box(b, "gunmetal", "charcoal", (-2.95, -3.12, 0.34), (1.12, 0.52, 0.42), slats=3, face="-y")
    b.box("gunmetal", (0.0, -3.18, 0.28), (1.10, 0.44, 0.28), bevel=0.03)

    # Animated glow parts (`anim_glow_cockpit`, `anim_glow_panel`) recognized natively by Zenith.
    glow_cockpit = m.part("anim_glow_cockpit")
    for x in (-2.48,-2.17,-1.86):
        glow_cockpit.box("arc", (x, 1.039, 1.82), (0.24, 0.05, 0.08))
    for x, y in ((-2.28, 1.98), (-1.60, 2.86), (-2.26, 2.86)):
        glow_cockpit.box("arc", (x, y+0.16, 3.185), (0.14, 0.12, 0.03))
    glow_cockpit.cyl("arc", (-1.80, 2.26, 5.42), (-1.80, 2.26, 5.48), 0.032, 6)

    glow_panel = m.part("anim_glow_panel")
    for row, z in enumerate((0.68, 0.46)):
        for k in range(4):
            glow_panel.box("arc", (1.566 + 0.39 * k + 0.048 * row, -3.432, z), (0.12, 0.03, 0.08))
    glow_panel.cyl("lime",(2.289,-2.06,2.345),(2.289,-2.06,2.36),0.048,8)
    return m


# ---------------------------------------------------------------------------
# 2. Cargo Bay (4x4 base + 12 modular 2x2 autotile connection skirts)
# ---------------------------------------------------------------------------

def build_cargo_bay():
    """Factorio 2.1 HR cargo-bay: 4x4 octagonal/chamfered bay + BayHatch sliding lid."""
    m = Model("cargo-bay", seconds=2.0)
    b = m.body
    _chamfered_case(b, "charcoal", (0,-0.16,0.075), (3.10,2.58,0.15), 0.24)
    _chamfered_case(b, "iron", (-0.02,-0.19,0.31), (2.96,2.44,0.36), 0.24,0.05)
    _chamfered_case(b, "gunmetal", (-0.48,-0.05,0.80), (1.99,1.85,0.74), 0.18,0.12)
    top = 1.68

    # Recessed well. The mobile door withdraws across the solid east half of the casing.
    _chamfered_case(b,"iron",(-0.43,0.014,1.00),(2.12,1.84,0.22),0.19)
    b.box("charcoal",(-0.45,0.05,1.115),(1.41,1.20,0.067))
    for k in range(6):
        x = -0.995+0.211*k
        b.box("iron",(x,0.05,1.182),(0.142,1.04,0.091))
        b.box("fulgora_blue",(x,0.05,1.237),(0.125,0.63,0.039))
    for y in (-0.329,0.427):
        b.cyl("rustic_copper",(-1.15,y,1.30),(0.29,y,1.30),0.047,8)
        for x in (-0.98,-0.03):
            b.cyl("rust_smooth",(x,y,1.30),(x+0.12,y,1.30),0.076,8)

    # A continuous cast nose wraps around both rails. Its rolled ends give
    # adjacent bays a clear silhouette even when they share the same skirt.
    for side in (-1,1):
        x = side*1.263
        _chamfered_case(b,"fulgora_cream",(x,0.05,1.327),(0.475,1.692,0.615),0.133,0.057)
        b.cyl("gunmetal",(x,0.05,1.611),(x,0.05,1.66),0.133,8)
        b.cyl("iron",(x,0.05,1.66),(x,0.05,1.669),0.072,8)
        for y in (-0.495,0.601):
            b.cyl("iron",(x,y,1.62),(x,y,1.669),0.048,6)
        for z0,z1,r0,r1,mat in ((0.90,1.11,0.62,0.80,"iron"),
                                (1.11,1.48,0.8,0.8,"fulgora_cream"),
                                (1.48,1.635,0.8,0.72,"enamel")):
            def end_pt(i,r,z):
                a = pi*(i/10-0.5)
                return (side*(1.286+0.345*r*cos(a)),0.05+1.04*r*sin(a),z)
            for k in range(10):
                shell = [end_pt(k,r0,z0),end_pt(k+1,r0,z0),end_pt(k+1,r1,z1),end_pt(k,r1,z1)]
                b.face(mat,shell[::side])
            if z1 > 1.6:
                b.face("enamel",[end_pt(i,r1,z1) for i in range(11)][::side])

    for side in (-1,1):
        y = 0.05 + side*0.68
        b.box("enamel",(0,y,1.36),(2.657,0.341,0.59),bevel=0.092)
        b.box("iron",(0.05,y,1.655),(2.69,0.093,0.052))
        b.cyl("steel",(-1.305,y,1.682),(1.413,y,1.682),0.035,8)
        for x in (-1.28,1.471):
            b.box("rustic_steel",(x,y,1.679),(0.104,0.186,0.124),bevel=0.026)
            b.cyl("iron",(x,y,1.741),(x,y,1.755),0.034,6)
        for x in (-0.514,0.457):
            b.box("iron",(x,y+side*0.169,1.349),(0.043,0.029,0.415))
            for z in (1.24,1.502):
                b.cyl("gunmetal",(x,y+side*0.18,z),(x,y+side*0.199,z),0.037,6)

    # Armoured sliding bed with a cutout around the pressure lines.
    _chamfered_case(b,"rustic_enamel",(0.851,0.08,1.003),(1.307,1.634,1.09),0.107,0.036)
    b.box("charcoal",(0.822,0.06,1.56),(1.092,1.22,0.055))
    for y in (-0.31,0.325):
        b.cyl("rustic_copper",(0.29,y,1.602),(1.392,y,1.602),0.053,8)
        for x in (0.43,1.02):
            b.cyl("iron",(x,y,1.602),(x+0.122,y,1.602),0.067,8)
    b.prism("enamel",[(0.21,-0.568,1.60),(0.714,-0.568,1.60),
                      (0.795,-0.416,1.60),(0.79,-0.124,1.60),(0.934,0.021,1.60),
                      (1.42,0.021,1.60),(1.42,0.612,1.60),(0.21,0.612,1.60)],(0,0,0.077))
    for x,y in ((0.33,-0.451),(0.33,0.498),(1.194,0.446),(0.675,-0.205)):
        b.cyl("iron",(x,y,1.677),(x,y,1.696),0.046,6)
    # The exposed front drum has individual bronze slats inside two steel hoops.
    ax, az = 0.212,0.63
    b.cyl("charcoal",(ax,-1.491,az),(ax,-0.624,az),0.581,20)
    for i in range(10):
        a0, a1 = i*pi/10 + 0.013, (i+1)*pi/10 - 0.013
        def arch(a,y):
            return (ax+0.603*cos(a),y,az+0.603*sin(a))
        surface = [arch(a0,-1.48),arch(a0,-0.647),arch(a1,-0.647),arch(a1,-1.48)]
        b.face("rust_smooth" if i%3 else "rustic_copper",surface)
        for t in (-0.936,-1.384):
            tip = arch((a1+a0)*0.5,t)
            normal = (cos((a1+a0)*0.5),0,sin((a1+a0)*0.5))
            b.cyl("iron",sub(tip,mul(normal,0.025)),add(tip,mul(normal,0.015)),0.024,6)
    for y in (-1.552,-0.892):
        b.ring("fulgora_cream",(ax,y,az),(ax,y+0.106,az),0.626,0.544,20)
    b.cyl("iron",(ax,-1.527,az),(ax,-1.472,az),0.531,20)
    b.cyl("charcoal",(ax,-1.554,az),(ax,-1.526,az),0.452,20)
    for k in range(5):
        z = -0.29+0.145*k
        width = 2*sqrt(0.444**2-z**2)
        b.box("iron",(ax,-1.567,az+z),(width,0.061,0.081),rot=(0.26,0,0))

    # Left instrument rack and the bent return pipe on the loading face.
    b.box("charcoal",(-0.941,-1.01,0.727),(0.926,0.45,0.836),bevel=0.055)
    for x in (-1.20,-0.93,-0.66):
        b.cyl("rustic_steel",(x,-1.204,0.734),(x,-1.29,0.734),0.119,10)
        b.cyl("glass",(x,-1.286,0.734),(x,-1.315,0.734),0.089,10)
        b.box("steel",(x,-1.322,0.732),(0.014,0.014,0.104),rot=(0,0.59,0))
    for z in (0.462,1.003):
        b.cyl("rustic_copper",(-1.40,-1.257,z),(-0.46,-1.257,z),0.063,7)
        for x in (-1.27,-0.61):
            b.cyl("iron",(x,-1.257,z),(x+0.093,-1.257,z),0.084,7)
    curved_pipe(b,"iron",[(-1.29,-1.209,0.734),(-1.586,-1.213,0.734),(-1.586,-1.59,0.734),
                          (-1.586,-1.59,0.302),(-0.332,-1.59,0.302),(-0.332,-1.358,0.302)],
                0.116,n=8,bend_r=0.17,flanges=False)
    for x in (-1.37,-0.945,-0.576):
        b.cyl("rustic_steel",(x,-1.59,0.302),(x+0.094,-1.59,0.302),0.146,8)
    b.cyl("ochre_smooth",(-1.586,-1.59,0.435),(-1.586,-1.59,0.52),0.137,8)

    # Uneven height return ports and a copper manifold rise beside the drum.
    for side in (-1,1):
        y = 0.05+side*0.284
        curved_pipe(b,"rustic_copper",[(1.28,y,1.461),(1.676,y,1.46),(1.676,y,0.39),(1.21,y,0.39)],
                    0.056,n=7,bend_r=0.126,flanges=False)
    for z0,z1,r,mat in ((0.12,0.28,0.35,"iron"),(0.26,1.092,0.369,"fulgora_cream"),
                        (0.4,0.48,0.382,"rustic_steel"),(0.968,1.053,0.388,"rustic_steel")):
        b.cyl(mat,(1.198,-1.245,z0),(1.198,-1.245,z1),r,12)
    _chamfered_case(b,"enamel",(1.198,-1.157,1.177),(0.678,0.952,0.279),0.133,0.048)
    for x,y,r,h in ((1.198,-1.043,0.173,1.604),(1.343,-1.369,0.118,1.436),(1.068,-1.416,0.081,1.416)):
        b.cyl("rustic_steel",(x,y,1.299),(x,y,h-0.03),r,10)
        b.ring("iron",(x,y,h-0.094),(x,y,h),r+0.027,r*0.697,10)
        b.cyl("charcoal",(x,y,h-0.034),(x,y,h-0.024),r*0.701,10)
    b.cyl("iron",(1.198,-1.556,0.68),(1.198,-1.723,0.68),0.143,10)
    b.cyl("ochre_smooth",(1.198,-1.71,0.68),(1.198,-1.774,0.68),0.089,8)
    curved_pipe(b,"rustic_copper",[(0.689,-1.246,0.624),(0.868,-1.246,0.624),
                                   (0.868,-1.246,1.349),(0.868,-0.462,1.349)],
                0.062,n=7,bend_r=0.118,flanges=False)
    for y in (-1.152,-0.955,-0.779):
        b.cyl("iron",(0.868,y,1.349),(0.868,y+0.061,1.349),0.087,8)

    # North electronics modules, tie-downs, and the left-hand pressure trunk.
    for x in (-1.08,-0.323,0.43,1.04):
        _chamfered_case(b,"rustic_enamel",(x,0.80,0.97),(0.567,0.481,1.08),0.08,0.065)
        b.box("iron",(x,1.014,0.95),(0.38,0.068,0.69))
        for k in range(4):
            b.box("charcoal",(x,1.053,0.766+0.132*k),(0.26,0.036,0.048))
        for k in range(3):
            b.box("gunmetal",(x,0.712+0.09*k,1.52),(0.30,0.048,0.035))
    b.cyl("rustic_copper",(-1.26,1.074,0.53),(1.24,1.074,0.53),0.052,7)
    b.cyl("iron",(-1.55,-1.12,0.70),(-1.55,0.88,0.70),0.12,9)
    for y in (-0.86,-0.41,0.04,0.49):
        b.cyl("rustic_steel",(-1.55,y,0.70),(-1.55,y+0.08,0.70),0.162,9)
        b.box("iron",(-1.48,y+0.04,0.99),(0.206,0.11,0.64))
    b.box("cyan",(-1.239,-0.806,1.319),(0.096,0.034,0.063))
    b.box("lamp",(1.209,-0.806,1.319),(0.106,0.034,0.062))

    # All of the ochre shutter, including the rollers, translates along the same
    # 1.2-tile slide as the production bay. No stationary pipe crosses its path.
    # Return lines pass under the front slide rail into the service rack.
    for z in (1.176, 1.301):
        b.pipe("rustic_copper", [(-1.309, -.71, z), (-1.273, -.886, z),
                                (-.867, -.886, z), (-.746, -.968, z-.066),
                                (-.746, -1.03, 1.04)], .037, 7)
    b.pipe("rustic_copper", [(.71, -.764, 1.406), (.744, -.951, 1.36),
                            (.792, -1.341, .934), (.83, -1.434, .81), (.948, -1.434, .674)], .046, 8)
    for x in (-.467, .464):
        b.box("rustic_steel", (x, -.848, 1.32), (.138, .079, .211), .021)
        b.cyl("iron", (x, -.884, 1.345), (x, -.914, 1.345), .047, 6)
    lid = m.part("BayHatch",pivot=(-1.20,-0.35,top+0.04))
    _chamfered_case(lid,"iron",(-0.426,0.05,1.753),(1.342,1.315,0.091),0.085)
    _chamfered_case(lid,"rustic_yellow",(-0.426,0.05,1.829),(1.326,1.334,0.117),0.098)
    lid.box("rustic_yellow",(-.361,.05,1.895),(.868,1.003,.093),bevel=.044)
    for y in (-.443, .543):
        lid.box("iron", (-.356,y,1.949), (.787,.043,.026))
        lid.box("ochre_smooth", (-.356,y,1.965), (.649,.051,.026))
        for x in (-.682, -.034):
            lid.cyl("rustic_steel", (x,y,1.96), (x,y,1.994), .032, 6)
    for y in (-0.549,0.649):
        lid.box("ochre_smooth",(-0.383,y,1.929),(1.208,0.12,0.152),bevel=0.036)
        for x in (-0.912,0.098):
            lid.cyl("gunmetal",(x-0.095,y,1.827),(x+0.095,y,1.827),0.109,9)
            lid.cyl("ochre_smooth",(x,y,1.817),(x,y,2.058),0.118,10)
            lid.cyl("iron",(x,y,2.046),(x,y,2.074),0.054,6)
    for x,r,mat in ((0.15,0.097,"rustic_yellow"),(-0.911,0.189,"iron")):
        lid.cyl(mat,(x,-0.555,1.92),(x,0.655,1.92),r,14)
        for y in (-0.47,0.47):
            lid.cyl("rustic_steel",(x,y,1.92),(x,y+0.097,1.92),r+0.024,14)
    lid.box("iron",(-0.683,0.308,1.980),(0.419,0.198,0.112),bevel=0.039)
    lid.cyl("gunmetal",(-0.497,0.312,1.942),(-0.497,0.312,2.044),0.112,10)
    lid.cyl("charcoal",(-0.497,0.312,2.042),(-0.497,0.312,2.063),0.043,6)
    for i in range(6):
        y = -0.354 + 0.153*i
        for x in (-0.99,-0.827):
            lid.cyl("rustic_steel",(x,y,2.071),(x,y,2.107),0.024,6)
    return m


def _bay_side_strip(p, sx, y0, y1, cream_y0, cream_y1, grille=True):
    """Modular 2x2 cell east/west edge machinery strip matching placeholder autotile seams."""
    x_out = sx * 0.99
    x_in = sx * 0.26
    xc = (x_out + x_in) * 0.5
    xw = abs(x_out - x_in)
    p.box("charcoal", (xc, (y0 + y1) * 0.5, 0.09), (xw, y1 - y0, 0.18), bevel=0.02)
    mid = (cream_y0 + cream_y1) / 2
    span = cream_y1 - cream_y0
    hood = "iron" if sx > 0 else "rustic_enamel"
    p.box(hood, (xc, mid, 0.48), (xw - 0.14, span, 0.64), bevel=0.055)
    if grille:
        p.box("charcoal", (xc, mid, .82), (.43, span-.11, .08), .025)
        for k in range(6):
            gy = cream_y0 + .114 + k * (span-.228) / 5
            p.box("rustic_steel", (xc, gy, .874), (.365, .037, .045), rot=(.32, 0, 0))
        # Raised shroud at the north end, with its feed returning to the junction box.
        if cream_y1 > .8:
            p.box(hood, (xc, .79, 1.02), (.52, .28, .52), .045)
            p.box("charcoal", (xc, .643, 1.05), (.40, .035, .35))
            for i in range(5):
                p.box("rustic_steel", (xc, .61, .92+i*.06), (.34, .075, .028))
            curved_pipe(p, "green" if sx < 0 else "fulgora_blue",
                        [(xc-sx*.20,.65,1.12), (sx*.36,.49,.98),
                         (sx*.36,cream_y0-.08,.72), (xc,cream_y0-.14,.53)],
                        .036, n=6, bend_r=.07, flanges=False)
    for a, b in ((y0, cream_y0), (cream_y1, y1)):
        if b - a > 0.16:
            p.box("gunmetal", (xc, (a + b) * 0.5, 0.36), (xw - 0.14, b - a - 0.06, 0.36), bevel=0.02)
            p.box("iron", (xc, (a + b) * 0.5, 0.56), (xw - 0.26, b - a - 0.16, 0.05))
            if b - a > .35:
                p.cyl("rustic_copper", (xc, a, .59), (xc, b, .59), .062, 8)
                for y in (a+.08, b-.08):
                    p.cyl("iron", (xc,y-.035,.59), (xc,y+.035,.59), .09, 8)
    p.cyl("rustic_copper", (x_out - sx * 0.04, y0, 0.34), (x_out - sx * 0.04, y1, 0.34), 0.048, 6)
    p.cyl("rustic_steel", (x_out - sx * 0.12, y0, 0.22), (x_out - sx * 0.12, y1, 0.22), 0.036, 6)


def _bay_top_rail(p, x0, x1):
    """Modular 2x2 cell north docking rail."""
    xc, w = (x0 + x1) * 0.5, x1 - x0
    p.box("rustic_enamel", (xc, .90, .475), (w, .155, .14), .018)
    for px in (x0 + .16, x1 - .16):
        p.box("iron", (px, .90, .225), (.10, .12, .45))
        p.cyl("rustic_steel", (px,.90,.535), (px,.90,.58), .046, 6)
    for dx in (-.085, 0, .085):
        x = x0+.24+dx
        p.beam("charcoal", (x-.04,.96,.548), (x+.04,.84,.548), .036, .013)


def _bay_bottom_block(p, x0, x1, vent_x=None):
    """Modular 2x2 cell south deep machinery apron (`y in [-0.98, 0.45]`)."""
    xc, w = (x0 + x1) * 0.5, x1 - x0
    p.box("charcoal", (xc, -0.26, 0.075), (w, 1.43, 0.15), bevel=0.025)
    p.box("gunmetal", (xc, -0.05, 0.48), (w - 0.06, 0.98, 0.68), bevel=0.04)
    p.box("rust_smooth", (xc, -0.58, 0.38), (w - 0.10, 0.08, 0.44))
    for k in range(3):
        p.box("charcoal", (xc, -0.625, 0.26 + k * 0.11), (w - 0.18, 0.03, 0.05))
    if vent_x is not None:
        v0, v1 = vent_x
        p.box("rustic_enamel", ((v0 + v1) * 0.5, -0.02, 0.58), (v1 - v0, 0.94, 0.86), bevel=0.05)
        for k in range(4):
            p.box("charcoal", ((v0 + v1) * 0.5, -0.50, 0.58 + k * 0.10), (v1 - v0 - 0.12, 0.03, 0.04))
    for zp in (0.30, 0.48):
        p.cyl("rustic_copper", (x0, -0.70, zp), (x1, -0.70, zp), 0.044, 6)
    p.box("rustic_enamel", (xc, .20, .85), (w - .08, .38, .07), .02)
    for dx in (-.27, .27):
        x = xc + dx*w
        p.box("iron", (x,.20,.89), (.06,.385,.036))
        for y in (.075,.32):
            p.cyl("rustic_steel", (x,y,.90), (x,y,.938), .031, 6)
        for z in (.30, .48):
            p.cyl("iron", (x-.04,-.70,z), (x+.04,-.70,z), .076, 8)
    # The two copper runs return under the broad cover, beside the radiator.
    for i in range(2):
        x = x0+.17+i*.21
        curved_pipe(p, "rustic_copper", [(x,.06,.86),(x,-.17,.94),(x,-.69,.82),
                                         (x,-.70,.48-i*.18)], .052, n=7, bend_r=.105, flanges=False)
        p.cyl("iron", (x,-.38,.89), (x,-.48,.865), .081, 8)
    if vent_x is not None:
        x = sum(vent_x)/2
        p.box("iron", (x,.13,1.04), (.66,.51,.15), .045)
        p.box("charcoal", (x,.13,1.12), (.55,.38,.034))
        for i in range(7):
            p.box("tarnish", (x+(i-3)*.072,.13,1.14), (.037,.34,.044))


def _bay_inner_return(p, sx):
    x = .59*sx
    p.box("iron", (.65*sx,-.19,.93), (.52,.19,.056), .013)
    for i in range(3):
        p.box("charcoal", (.78*sx, .02+i*.073,.925), (.16,.038,.015))
    curved_pipe(p, "rustic_copper", [(x,-.15,.93), (x,-.39,.85), (x,-.54,.635),
                                      (x,-1.19,.635), (x,-1.32,.31)],
                .061, n=7, bend_r=.07, flanges=False)
    for y in (-.67,-1.08):
        p.cyl("iron", (x,y-.05,.635), (x,y+.05,.635), .097, 8)
    if sx < 0:
        p.box("rustic_steel", (-.735,-1.11,.645), (.25,.43,.16), .035)


def build_cargo_bay_variants():
    """Build all 12 modular 2x2 cargo-bay autotile connection GLBs."""
    models = []

    # 4 Walls
    m = Model("cargo-bay-wall-n")
    _bay_top_rail(m.body, -1.0, 1.0)
    m.body.cyl("iron", (.20,.73,.24), (.20,.73,.43), .235, 12)
    m.body.cyl("tarnish", (.20,.73,.43), (.20,.73,.50), .17, 12)
    _dog_bolts(m.body,.20,.73,.43,.191,8)
    curved_pipe(m.body, "rustic_copper", [(.20,.73,.47), (.20,.73,.81), (.20,.90,.81),
                                           (.20,.90,.51)], .086, n=10, bend_r=.09, flanges=False)
    curved_pipe(m.body, "green", [(-.69,.90,.50),(-.56,.88,.65),(-.37,.90,.51)],
                .018, n=5, bend_r=.06, flanges=False)
    models.append(m)

    m = Model("cargo-bay-wall-e")
    _bay_side_strip(m.body, 1, -1.0, 1.0, 0.15, 0.90)
    models.append(m)

    m = Model("cargo-bay-wall-s")
    _bay_bottom_block(m.body, -1.0, 1.0, vent_x=(0.15, 0.75))
    models.append(m)

    m = Model("cargo-bay-wall-w")
    _bay_side_strip(m.body, -1, -1.0, 1.0, -0.20, 0.90)
    m.body.cyl("iron", (-.64,-.8,.54), (-.64,-.8,.68), .21, 12)
    _dog_bolts(m.body,-.64,-.80,.68,.155,7)
    models.append(m)

    # 4 Outer Corners
    m = Model("cargo-bay-corner-nw")
    _bay_top_rail(m.body, -0.40, 1.0)
    _bay_side_strip(m.body, -1, -1.0, 0.40, -0.55, 0.20, grille=False)
    m.body.box("charcoal", (-0.74, 0.69, 0.10), (0.48, 0.58, 0.20), bevel=0.02)
    curved_pipe(m.body, "rustic_enamel", [(-0.74, -0.05, 0.68), (-0.74, 0.58, 0.68), (-0.42, 0.86, 0.58), (0.20, 0.88, 0.44)],
                0.125, n=8, bend_r=0.14, flange_mat="iron", flanges=True)
    m.body.cyl("iron", (-.74,.51,.73), (-.74,.51,.85), .145, 12)
    m.body.cyl("tarnish", (-.74,.51,.85), (-.74,.51,.86), .09, 10)
    curved_pipe(m.body, "fulgora_blue", [(-.74,.5,.74), (-.84,.18,.96), (-.84,-.68,.68),
                                        (-.76,-.95,.31)], .047, n=7, bend_r=.13, flanges=False)
    models.append(m)

    m = Model("cargo-bay-corner-ne")
    _bay_top_rail(m.body, -1.0, 0.50)
    _bay_side_strip(m.body, 1, -1.0, 1.0, -0.60, 0.10)
    m.body.box("gunmetal", (0.73, 0.64, 0.38), (0.50, 0.68, 0.75), bevel=0.04)
    m.body.box("rustic_enamel", (0.73, 0.65, 0.775), (0.42, 0.50, 0.05))
    curved_pipe(m.body, "rustic_copper", [(-.60,.90,.50), (-.60,.90,.63), (.30,.90,.63), (.52,.75,.79)],
                0.045, n=6, bend_r=0.08, flanges=False)
    models.append(m)

    m = Model("cargo-bay-corner-sw")
    _bay_bottom_block(m.body, -0.45, 1.0)
    _bay_side_strip(m.body, -1, 0.40, 1.0, 0.50, 0.95, grille=False)
    m.body.box("rustic_enamel", (-0.69, -0.25, 0.64), (0.58, 1.40, 1.28), bevel=0.06)
    for zb in (0.48, 0.74, 1.00):
        m.body.box("rustic_steel", (-0.69, -0.25, zb), (0.60, 1.22, 0.055))
    m.body.box("tarnish", (-.70,.32,1.34), (.38,.24,.12), bevel=.02)
    m.body.box("charcoal", (-.69,-.22,1.285), (.44,.62,.025))
    for i, mat in enumerate(("red","green","rustic_copper")):
        x = -.82+.13*i
        curved_pipe(m.body, mat, [(x,.13,1.27), (x,.04,1.36), (x,-.46,1.32), (x,-.50,1.27)],
                    .037, n=6, bend_r=.055, flanges=False)
    models.append(m)

    m = Model("cargo-bay-corner-se")
    _bay_bottom_block(m.body, -1.0, 0.45)
    _bay_side_strip(m.body, 1, 0.45, 1.0, 0.50, 0.95, grille=False)
    m.body.box("charcoal", (0.70, -0.25, 0.22), (0.56, 1.40, 0.44), bevel=0.03)
    curved_pipe(m.body, "rustic_enamel", [(0.70, 0.60, 0.98), (0.70, 0.12, 1.14), (0.70, -0.48, 0.84), (0.70, -0.84, 0.34)],
                0.22, n=10, bend_r=0.18, flange_mat="rustic_steel", flanges=True)
    curved_pipe(m.body, "fulgora_blue", [(0.48, 0.44, 1.16), (0.56, 0.44, 1.36), (0.66, 0.44, 1.16)],
                0.05, n=6, bend_r=0.06, flanges=False)
    models.append(m)

    # 4 Inner Corners
    m = Model("cargo-bay-inner-nw")
    m.body.box("charcoal", (-0.69, 1.02, 0.12), (0.58, 0.54, 0.24), bevel=0.02)
    curved_pipe(m.body, "rustic_enamel", [(-0.74, 0.80, 0.30), (-0.74, 1.02, 0.58), (-0.48, 1.22, 0.58)],
                0.095, n=8, bend_r=0.10, flange_mat="iron", flanges=True)
    m.body.cyl("iron", (-.74,1.01,.24), (-.74,1.01,.68), .16, 10)
    m.body.cyl("tarnish", (-.74,1.01,.68), (-.74,1.01,.726), .139, 10)
    m.body.beam("charcoal", (-.84,.94,.728), (-.64,1.08,.728), .035, .009)
    for x in (-.9,-.775,-.65):
        m.body.box("rustic_steel", (x,.83,.35), (.064,.18,.28), .012)
    models.append(m)

    m = Model("cargo-bay-inner-ne")
    m.body.box("charcoal", (0.72, 1.02, 0.12), (0.52, 0.44, 0.24), bevel=0.02)
    m.body.cyl("rustic_steel", (0.56, 1.02, 0.42), (0.88, 1.02, 0.42), 0.15, 10)
    m.body.cyl("iron", (0.54, 1.02, 0.42), (0.90, 1.02, 0.42), 0.08, 8)
    m.body.box("rustic_enamel", (.715,1.02,.28), (.42,.41,.20), .025)
    m.body.cyl("rustic_enamel", (.59,1.10,.40), (.59,1.10,.82), .122, 10)
    m.body.cyl("charcoal", (.59,1.10,.82), (.59,1.10,.84), .088, 10)
    for x, mat in ((.59,"green"),(.65,"red")):
        curved_pipe(m.body, mat, [(x,1.10,.71),(x,.86,.68),(x,.86,.4),(.87,.86,.31)],
                    .023, n=5, bend_r=.06, flanges=False)
    models.append(m)

    m = Model("cargo-bay-inner-sw")
    m.body.box("charcoal", (-0.64, -0.48, 0.10), (0.66, 1.82, 0.20), bevel=0.02)
    m.body.box("rustic_enamel", (-0.65, 0.02, 0.56), (0.58, 0.84, 0.72), bevel=0.04)
    m.body.box("gunmetal", (-0.65, -0.90, 0.38), (0.58, 0.88, 0.38), bevel=0.03)
    _bay_inner_return(m.body, -1)
    models.append(m)

    m = Model("cargo-bay-inner-se")
    m.body.box("charcoal", (0.64, -0.48, 0.10), (0.66, 1.82, 0.20), bevel=0.02)
    m.body.box("rustic_enamel", (0.65, 0.08, 0.56), (0.58, 0.74, 0.72), bevel=0.04)
    m.body.box("gunmetal", (0.65, -0.84, 0.36), (0.58, 0.98, 0.34), bevel=0.03)
    for zb in (0.45, 0.70):
        m.body.box("rustic_steel", (0.65, 0.08, zb), (0.60, 0.64, 0.045))
    _bay_inner_return(m.body, 1)
    models.append(m)

    return models


# ---------------------------------------------------------------------------
# 3. Rail Signal & Rail Chain Signal
# ---------------------------------------------------------------------------

def build_rail_signal():
    """The three windows sit at signal_lights.gd's local light positions."""
    m = Model("rail-signal")
    b = m.body
    tilt = radians(14)
    rot = (tilt, 0, radians(-16))
    for y, name, lens, glow in ((.43, "green", "rustic_green", "lime"),
                                (0, "yellow", "rustic_yellow", "lamp"),
                                (-.43, "red", "rustic_red", "signal_red")):
        for sign in (-1, 1):
            x = -.338 if sign < 0 else .312
            fy = y + (.075 if sign < 0 else -.055)
            b.beam("rib", (x, fy, .041), (.027, y+.013, .184), .208, .079)
            b.cyl("tarnish", (x, fy, 0), (x, fy, .074), .102, 8)
            b.cyl("black", (x, fy, .074), (x, fy, .085), .044, 8)
            b.cyl("steel", (x, fy, .085), (x, fy, .099), .031, 6)
        b.cyl("iron", (.03, y, .087), (.03, y, .185), .13, 10)
        b.cyl("black", (.03, y, .175), (.03, y, .284), .168, 12, r2=.151)
        b.box("rib", (.03, y+.006, .295), (.259, .302, .084), .04, rot)
        b.box(lens, (.03, y, .34), (.163, .22, .027), .012, rot)
        lit = m.part("anim_lit_" + name)
        lit.box(glow, (.03, y-.005, .356), (.147, .204, .013), .006, rot)
        # Alternating grille directions distinguish amber from the outer two.
        for i in (-1, 0, 1):
            if y == 0:
                b.box("iron", (.03+i*.047, y-.014-i*.013, .368), (.012, .258, .017), rot=rot)
            else:
                d = i*.062
                b.box("iron", (.03+.268*d, y-.01+d*.933, .368+d*sin(tilt)), (.202, .014, .016), rot=rot)
        for s in (-1, 1):
            b.box("iron", (.03+s*.093, y-.008-s*.027, .351), (.029, .254, .045), rot=rot)
    b.pipe("black", [(.116, -.43, .117), (.163, -.28, .069), (.116, 0, .117),
                     (.163, .28, .069), (.116, .43, .117)], .022, 6)
    return m


def build_rail_chain_signal():
    """A single guarded lantern with four mutually exclusive client light states."""
    m = Model("rail-chain-signal")
    b = m.body
    x, y, z = -.19, .02, .28
    b.box("rust_smooth", (x, y, .065), (.34, .383, .13), .028)
    b.box("rib", (x, y, .136), (.31, .357, .042), .015)
    b.cyl("iron", (x, y-.165, .165), (x, y+.165, .165), .085, 10)
    for name, mat in (("blue", "arc"), ("green", "lime"), ("red", "signal_red"), ("yellow", "lamp")):
        lit = m.part("anim_lit_" + name)
        lit.cyl(mat, (x, y-.145, .245), (x, y+.145, .245), .128, 14)
        lit.cyl(mat, (x, y-.16, .17), (x, y-.193, .17), .046, 8)
    for j in range(-2, 3):
        yy = y+j*.072
        arc = [(x+.14*cos(k*pi/8), yy, z-.035+.14*sin(k*pi/8)) for k in range(9)]
        b.pipe("iron", [(x+.14, yy, .145), *arc, (x-.14, yy, .145)], .011, 5)
    for i in range(7):
        a = pi*i/6
        xx, zz = x+.139*cos(a), .245+.139*sin(a)
        b.cyl("tarnish", (xx, y-.154, zz), (xx, y+.154, zz), .009, 5)

    # Offset relay, diagonal foot plates and the return loop around its terminals.
    b.box("iron", (.105, 0, .068), (.355, .338, .11), .017)
    for yy in (-.222, .222):
        b.beam("tarnish", (.034, yy-.074, .052), (.433, yy+.074, .052), .166, .104)
        b.cyl("steel", (.369, yy+.048, .104), (.369, yy+.048, .124), .028, 6)
    b.box("red", (.235, 0, .159), (.362, .462, .234), .032)
    b.box("rib", (.213, -.076, .283), (.207, .202, .033))
    for x0 in (.163, .252):
        b.box("black", (x0, -.076, .305), (.046, .129, .019))
        b.cyl("steel", (x0, .123, .273), (x0, .123, .319), .034, 6)
    b.pipe("rustic_copper", [(.163, .123, .298), (.282, .147, .361), (.368, .06, .338),
                             (.333, -.086, .272)], .021, 6)
    b.pipe("black", [(-.024, .057, .078), (.035, .073, .198), (.095, .089, .212)], .026, 6)
    return m


# ---------------------------------------------------------------------------
# 4. Heat Pipes (17 pieces: base + 16 autotile shapes)
# ---------------------------------------------------------------------------

# Bit order matches model_library.gd PIPE_SHAPES: N=1, E=2, S=4, W=8.
HEAT_PIPE_SHAPES = {
    "straight-vertical-single": (),
    "ending-up": ("N",),
    "ending-right": ("E",),
    "corner-up-right": ("N", "E"),
    "ending-down": ("S",),
    "straight-vertical": ("N", "S"),
    "corner-down-right": ("S", "E"),
    "t-right": ("N", "E", "S"),
    "ending-left": ("W",),
    "corner-up-left": ("N", "W"),
    "straight-horizontal": ("E", "W"),
    "t-up": ("N", "E", "W"),
    "corner-down-left": ("S", "W"),
    "t-left": ("N", "S", "W"),
    "t-down": ("E", "S", "W"),
    "cross": ("N", "E", "S", "W"),
}
_ARM_DIR = {"N": (0.0, 1.0), "E": (1.0, 0.0), "S": (0.0, -1.0), "W": (-1.0, 0.0)}


def _twin_bar(p, a, b):
    """Heat follows the two copper conductors. The lower saddle stays cold."""
    dx, dy = b[0] - a[0], b[1] - a[1]
    length = sqrt(dx * dx + dy * dy)
    if length < 1e-4:
        return
    ux, uy = dx / length, dy / length
    nx, ny = -uy, ux
    cx, cy = (a[0] + b[0]) * 0.5, (a[1] + b[1]) * 0.5
    is_x = abs(ux) > abs(uy)
    # Keep the socket profile in fittings.heat_pipe_junction exactly.
    sx, sy = (length, 0.28) if is_x else (0.28, length)
    p.box("rustic_brass", (cx, cy, 0.03), (sx, sy, 0.06))
    # Twin octagonal copper bars matching nuclear-reactor & heat-exchanger heat ports (side=+-0.09, z=0.085, r=0.076).
    for side in (-0.09, 0.09):
        p0 = (a[0] + nx * side, a[1] + ny * side, 0.085)
        p1 = (b[0] + nx * side, b[1] + ny * side, 0.085)
        p.cyl("thermal_copper", p0, p1, 0.076, 8)


def _clamp_collar(p, cx, cy, angle):
    """A folded steel saddle. The local X axis follows the copper pair."""
    ca, sa = cos(angle), sin(angle)

    def pt(x,y,z):
        return (cx+ca*x-sa*y, cy+sa*x+ca*y, z)

    for s in (-1,1):
        p.cyl("iron", pt(-.066,s*.09,.091), pt(.066,s*.09,.091), .091, 8)
        p.box("rustic_steel", pt(0,s*.174,.082), (.145,.042,.152), rot=(0,0,angle))
        p.cyl("tarnish", pt(0,s*.186,.087), pt(0,s*.209,.087), .036, 6)
    p.box("gunmetal", pt(0,0,.158), (.144,.302,.060), .015, rot=(0,0,angle))
    for x in (-.041,.041):
        for y in (-.105,0,.105):
            p.cyl("iron",pt(x,y,.186),pt(x,y,.2),.016,4)


def _end_radiator_cap(p, dx, dy, center):
    """Paired end sleeves with staggered perforations and dark recessed plugs."""
    def pt(t, offset, z):
        return (dx*(center+t)-dy*offset, dy*(center+t)+dx*offset,z)

    for s in (-.09,.09):
        p.cyl("iron", pt(-.139,s,.09),pt(.125,s,.09),.09,12)
        p.cyl("gunmetal", pt(-.129,s,.096),pt(-.066,s,.096),.095,10)
        p.ring("tarnish", pt(.108,s,.09),pt(.143,s,.09),.09,.064,10)
        p.cyl("black", pt(.12,s,.09),pt(.128,s,.09),.064,10)
        for row in range(-1,2):
            for i in range(3):
                a = row*pi/6
                t = -.037 + i*.053 + (row%2)*.018
                # Dark mouths tangent to the curved sleeve, with no hidden barrels.
                p.face("black", [pt(t+.017*cos(k*tau/5), s+.091*sin(a)+.017*sin(k*tau/5)*cos(a),
                                    .09+.091*cos(a)-.017*sin(k*tau/5)*sin(a)) for k in range(5)])
    p.box("iron", pt(0,0,.027), (.258,.254,.054), rot=(0,0,atan2(dy,dx)))


def _heat_elbow(p, conns):
    """Two 45-degree bends. Offset the mitres so both bars stay parallel."""
    (ax,ay),(bx,by) = (_ARM_DIR[c] for c in conns)
    reach = .336
    for side in (-.09,.09):
        stop = reach + (sqrt(2)-1)*side
        path = [(.50,side),(stop,side),(side,stop),(side,.50)]
        p.pipe("thermal_copper", [(ax*u+bx*v, ay*u+by*v,.085) for u,v in path], .076,8)
    # The two collars bisect their bends. Leave the tile-edge faces untouched.
    for x,y,x2,y2 in ((ax,ay,bx,by),(bx,by,ax,ay)):
        p.box("rustic_brass", (x*.416,y*.416,.03),
              (.168,.28,.06) if x else (.28,.168,.06))
        _clamp_collar(p, x*reach,y*reach, atan2(y*(1+sqrt(2))-y2, x*(1+sqrt(2))-x2))
    p.beam("rustic_brass", (ax*reach,ay*reach,.028), (bx*reach,by*reach,.028), .28,.056)


def _heat_tee(p, conns):
    """Three or four bolted sockets on one solid, unlit distributor."""
    for c in conns:
        dx,dy = _ARM_DIR[c]
        _twin_bar(p, (dx*.50,dy*.50), (dx*.125,dy*.125))
        # Narrow branch sockets meet the central cover without overlapping
        # each other at the corners.
        angle = atan2(dy,dx)
        p.box("gunmetal", (dx*.201,dy*.201,.089), (.109,.35,.178), .015, rot=(0,0,angle))
        for s in (-.104,0,.104):
            x,y = dx*.216-dy*s, dy*.216+dx*s
            p.cyl("iron",(x,y,.177),(x,y,.195), .016,5)
    p.box("iron", (0,0,.098), (.344,.344,.196), .029)
    sx = .315 if "E" in conns and "W" in conns else .235
    sy = .315 if "N" in conns and "S" in conns else .235
    p.box("tarnish", (0,0,.194), (sx,sy,.035), .012)


def _build_heat_pipe_model(name, conns):
    """Build one heat-pipe GLB in [-0.5, +0.5] tile bounds for connection tuple `conns`."""
    m = Model(name)
    b = m.body
    if not conns:
        _twin_bar(b, (0,-.22),(0,.22))
        for s in (-1,1):
            _end_radiator_cap(b,0,s,.228)
            _clamp_collar(b,0,s*.079,pi/2)
    elif len(conns) == 1:
        dx,dy = _ARM_DIR[conns[0]]
        _twin_bar(b,(dx*.5,dy*.5),(0,0))
        _end_radiator_cap(b,-dx,-dy,.122)
        _clamp_collar(b,dx*.065,dy*.065,atan2(dy,dx))
    elif sorted(conns) in (["N","S"], ["E","W"]):
        dx,dy = _ARM_DIR[conns[0]]
        _twin_bar(b,(-dx*.5,-dy*.5),(dx*.5,dy*.5))
        _clamp_collar(b,0,0,atan2(dy,dx))
    elif len(conns) == 2:
        _heat_elbow(b,conns)
    else:
        _heat_tee(b,conns)
    return m


def build_all_heat_pipes():
    models = [_build_heat_pipe_model("heat-pipe", ("N", "S"))]
    for shape, conns in HEAT_PIPE_SHAPES.items():
        models.append(_build_heat_pipe_model(f"heat-pipe-{shape}", conns))
    return models


# ---------------------------------------------------------------------------
# Verification & CLI entry point
# ---------------------------------------------------------------------------

def _verify_model(m):
    """Sanity-check triangle count, non-degenerate faces, normals & UVs."""
    from forge import cross as fcross, dot as fdot, sub as fsub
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
                n = fcross(fsub(b, a), fsub(c, a))
                assert fdot(n, n) > 1e-20, f"degenerate tri in {m.name}/{p.name}"
            for _, n, uv in verts:
                assert abs(fdot(n, n) - 1.0) < 1e-4, f"non-unit normal in {m.name}/{p.name}"
                assert all(0.0 <= v <= 1.0 for v in uv), f"bad uv in {m.name}/{p.name}: {uv}"
                swatches.add(int(8 * uv[0]) + 8 * int(8 * uv[1]))
    assert len(swatches) <= 16, f"{m.name} uses {len(swatches)} swatches (>16)"
    return tris, len(swatches)


def build_all(out_dir=PACK):
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    all_models = [
        build_space_platform_hub(),
        build_cargo_bay(),
        *build_cargo_bay_variants(),
        build_rail_signal(),
        build_rail_chain_signal(),
        *build_all_heat_pipes(),
    ]
    for m in all_models:
        tris, sw = _verify_model(m)
        m.save(out_dir / f"{m.name}.glb")
        print(f"{m.name:36s}  {tris:6d} tris  {sw:2d} swatches  parts={[p.name for p in m.parts]}")
    print(f"Exported {len(all_models)} GLBs to {out_dir}")


if __name__ == "__main__":
    build_all()
