"""Batch 030 -- Crash Site for the Foundry pack.

Builds 5 Factorio 2.1 HR-matched crash-site landmark and wreckage models in
Z-up tile coordinates (+X east, +Y north, +Z up), exported as ground-centred
glTF 2.0 binaries (-Z north) via forge.Model:
  - crash-site-spaceship                (~16.3 x 12.6 x 4.9, target  8,000-14,000 tris)
  - crash-site-spaceship-wreck-big-1    (~ 2.5 x  0.75 x 4.6, target 1,200-2,200 tris)
  - crash-site-spaceship-wreck-big-2    (~ 2.7 x  3.2 x 2.4, target  1,400-2,400 tris)
  - crash-site-spaceship-wreck-medium-1 (~ 2.15 x 1.80 x 0.62, target  800-1,500 tris)
  - crash-site-spaceship-wreck-medium-2 (~ 2.03 x 1.58 x 1.67, target 1,000-1,800 tris)

Uses only existing swatches in tools/model_art/finish.py (<= 16 per GLB), with
dielectric weathered colony-ship yellow-ochre paint (`crash_ochre`), charred
soot (`crash_scorch`), dark weathered metals, earth apron, and subtle recessed
ember / beacon glows (`hot`, `signal_red`).
"""
from math import cos, pi, radians, sin, sqrt, tau
from pathlib import Path
import random

import finish
from forge import Model, O, X, Y, Z, add, basis, cross, dot, mul, rotate, sub, unit

# The colony ship's paint swatches: bright dirty yellow (hull, engines) and the fins' olive.
PAINTS = ("rustic_yellow", "crash_ochre", "crash_shroud")

ROOT = Path(__file__).resolve().parents[2]
PACK = ROOT / "model-packs" / "foundry"

# Max 16 swatches per GLB (crash-site-spaceship uses all 16; wrecks use fewer).
TARGET_RANGES = {
    "crash-site-spaceship": (8000, 14000),
    "crash-site-spaceship-wreck-big-1": (1200, 2200),
    "crash-site-spaceship-wreck-big-2": (1400, 2400),
    "crash-site-spaceship-wreck-medium-1": (800, 1500),
    "crash-site-spaceship-wreck-medium-2": (1000, 1800),
}


# ---------------------------------------------------------------------------
# Transform proxy & math helpers
# ---------------------------------------------------------------------------

def _lerp(a, b, t):
    if isinstance(a, (tuple, list)):
        return tuple(x + (y - x) * t for x, y in zip(a, b))
    return a + (b - a) * t


def _clamp(v, lo, hi):
    return lo if v < lo else (hi if v > hi else v)


class _Xf:
    """Delegate forge.Part geometry calls into a local translated/rotated frame."""

    def __init__(self, part, origin=O, rot=O):
        self._p = part
        self._o = origin
        self._r = rot

    def pt(self, p):
        return add(self._o, rotate(p, self._r))

    def vec(self, v):
        return rotate(v, self._r)

    def pts(self, seq):
        return [self.pt(p) for p in seq]

    def face(self, mat, points, uv=None, normals=None, concave=False):
        nrms = [unit(self.vec(n)) for n in normals] if normals else None
        self._p.face(mat, self.pts(points), uv=uv, normals=nrms, concave=concave)

    def quad(self, mat, a, b, c, d, uv=None, normals=None):
        self.face(mat, [a, b, c, d], uv=uv, normals=normals)

    def prism(self, mat, points, offset):
        self._p.prism(mat, self.pts(points), self.vec(offset))

    def box(self, mat, center, size, bevel=0, rot=O):
        hx, hy, hz = size[0] * 0.5, size[1] * 0.5, size[2] * 0.5
        bv = min(bevel, min(hx, hy, hz) * 0.90)
        def v(sx, sy, sz, k):
            px = sx * (hx - (bv if k != 0 else 0.0))
            py = sy * (hy - (bv if k != 1 else 0.0))
            pz = sz * (hz - (bv if k != 2 else 0.0))
            return self.pt(add(center, rotate((px, py, pz), rot)))
        def emit(quad_pts):
            c_w = self.pt(center)
            if dot(cross(sub(quad_pts[1], quad_pts[0]), sub(quad_pts[2], quad_pts[0])), sub(quad_pts[0], c_w)) < 0:
                quad_pts.reverse()
            self._p.face(mat, quad_pts)
        for i in range(3):
            j, k = (i + 1) % 3, (i + 2) % 3
            for s in (-1, 1):
                a = [1, 1, 1]
                a[i] = s
                plane = []
                for aj, ak in ((-1, -1), (1, -1), (1, 1), (-1, 1)):
                    a[j], a[k] = aj, ak
                    plane.append(v(a[0], a[1], a[2], i))
                emit(plane)
                if bv > 0:
                    for aj in (-1, 1):
                        a[j] = aj
                        strip = []
                        for ak, l_idx in ((-1, i), (-1, j), (1, j), (1, i)):
                            a[k] = ak
                            strip.append(v(a[0], a[1], a[2], l_idx))
                        emit(strip)
        if bv > 0:
            for sx in (-1, 1):
                for sy in (-1, 1):
                    for sz in (-1, 1):
                        emit([v(sx, sy, sz, 0), v(sx, sy, sz, 1), v(sx, sy, sz, 2)])

    def beam(self, mat, a, b, width, depth=None, up=Z):
        self._p.beam(mat, self.pt(a), self.pt(b), width, depth, up=self.vec(up))

    def cyl(self, mat, a, b, r, n=10, r2=None, caps=True):
        self._p.cyl(mat, self.pt(a), self.pt(b), r, n, r2=r2, caps=caps)

    def ring(self, mat, a, b, outer, inner, n=12):
        self._p.ring(mat, self.pt(a), self.pt(b), outer, inner, n)

    def pipe(self, mat, points, r, n=8):
        self._p.pipe(mat, self.pts(points), r, n)


def _loft_rings(p, rings, mat_fn, closed=False, cap_start=None, cap_end=None, smooth=False,
                inside=False):
    """Loft between concentric rings of equal vertex count.

    Outward normal assumes each ring runs CCW around the travel direction (from
    rings[k] toward rings[k+1]). Set inside=True to face inward.
    """
    m = len(rings)
    n = len(rings[0])
    # Precompute vertex normals if smooth shading requested.
    vnorms = None
    if smooth:
        vnorms = [[(0.0, 0.0, 0.0)] * n for _ in range(m)]
        for k in range(m - 1):
            r0, r1 = rings[k], rings[k + 1]
            for i in range(n):
                j = (i + 1) % n
                a, b, c, d = r0[i], r0[j], r1[j], r1[i]
                cr = cross(sub(b, a), sub(c, a))
                if inside:
                    cr = mul(cr, -1.0)
                if dot(cr, cr) > 1e-18:
                    fn = unit(cr)
                    vnorms[k][i] = add(vnorms[k][i], fn)
                    vnorms[k][j] = add(vnorms[k][j], fn)
                    vnorms[k + 1][j] = add(vnorms[k + 1][j], fn)
                    vnorms[k + 1][i] = add(vnorms[k + 1][i], fn)
        for k in range(m):
            for i in range(n):
                nv = vnorms[k][i]
                vnorms[k][i] = unit(nv) if dot(nv, nv) > 1e-14 else Z

    for k in range(m - 1):
        r0, r1 = rings[k], rings[k + 1]
        for i in range(n):
            j = (i + 1) % n
            if not closed and j == 0:
                continue
            mat = mat_fn(k, i) if callable(mat_fn) else mat_fn
            if mat is None:
                continue
            if inside:
                pts = [r0[j], r0[i], r1[i], r1[j]]
                nrms = [vnorms[k][j], vnorms[k][i], vnorms[k + 1][i], vnorms[k + 1][j]] if smooth else None
            else:
                pts = [r0[i], r0[j], r1[j], r1[i]]
                nrms = [vnorms[k][i], vnorms[k][j], vnorms[k + 1][j], vnorms[k + 1][i]] if smooth else None
            # Skip tiny degenerate faces.
            cr = cross(sub(pts[1], pts[0]), sub(pts[2], pts[0]))
            if dot(cr, cr) < 1e-12:
                continue
            uv = [(0, 0), (1, 0), (1, 1), (0, 1)]
            if mat in PAINTS:
                uv = [(_clamp(.5 + (q[0] + .4 * q[1]) / 11.0, .02, .98),
                       _clamp(.5 + (q[2] + .4 * q[1]) / 11.0, .02, .98)) for q in pts]
            p.face(mat, pts, uv=uv, normals=nrms)

    if cap_start is not None:
        c0 = (sum(v[0] for v in rings[0]) / n, sum(v[1] for v in rings[0]) / n, sum(v[2] for v in rings[0]) / n)
        for i in range(n):
            j = (i + 1) % n
            pts = [rings[0][i], rings[0][j], c0] if inside else [rings[0][j], rings[0][i], c0]
            cr = cross(sub(pts[1], pts[0]), sub(pts[2], pts[0]))
            if dot(cr, cr) > 1e-12:
                p.face(cap_start, pts)

    if cap_end is not None:
        ce = (sum(v[0] for v in rings[-1]) / n, sum(v[1] for v in rings[-1]) / n, sum(v[2] for v in rings[-1]) / n)
        for i in range(n):
            j = (i + 1) % n
            pts = [rings[-1][j], rings[-1][i], ce] if inside else [rings[-1][i], rings[-1][j], ce]
            cr = cross(sub(pts[1], pts[0]), sub(pts[2], pts[0]))
            if dot(cr, cr) > 1e-12:
                p.face(cap_end, pts)


def _circle_ring(center, u, v, rx, ry, n, phase=0.0, wobble_fn=None):
    pts = []
    for i in range(n):
        a = tau * i / n + phase
        dr = wobble_fn(i, a) if wobble_fn else 0.0
        px = (rx + dr) * cos(a)
        py = (ry + dr) * sin(a)
        pts.append(add(center, add(mul(u, px), mul(v, py))))
    return pts


def _nozzle_vanes(xf, z0, z1, r_outer, r_inner, count=22, twist=0.0,
                  mat_vane="steel", mat_edge="iron", mat_wall="crash_scorch"):
    """Dense ring of radial ribbed exhaust/compressor vanes lining a hollow mouth."""
    # Inner dark backing drum wall
    inner_r0 = _circle_ring((0, 0, z0), X, Y, r_outer, r_outer, count)
    inner_r1 = _circle_ring((0, 0, z1), X, Y, r_outer * 0.96, r_outer * 0.96, count)
    _loft_rings(xf, [inner_r0, inner_r1], mat_wall, closed=True, inside=True)

    # Radial vanes (each vane = 1 thin pitched fin box/blade facing inward)
    half_t = max(0.012, (tau * r_inner / count) * 0.19)
    depth = z1 - z0
    zc = (z0 + z1) * 0.5
    for i in range(count):
        a = tau * i / count
        ca, sa = cos(a), sin(a)
        tx, ty = -sa, ca
        ri = r_inner
        ro = r_outer * 0.99
        # Front edge slightly shifted for subtle compressor twist
        dt = twist
        p00 = (ri * ca - half_t * tx, ri * sa - half_t * ty, z0 + 0.02)
        p01 = (ro * ca - half_t * tx, ro * sa - half_t * ty, z0 + 0.02)
        p10 = (ri * ca + dt * tx - half_t * tx, ri * sa + dt * ty - half_t * ty, z1 - 0.02)
        p11 = (ro * ca + dt * tx - half_t * tx, ro * sa + dt * ty - half_t * ty, z1 - 0.02)
        q00 = (ri * ca + half_t * tx, ri * sa + half_t * ty, z0 + 0.02)
        q01 = (ro * ca + half_t * tx, ro * sa + half_t * ty, z0 + 0.02)
        q10 = (ri * ca + dt * tx + half_t * tx, ri * sa + dt * ty + half_t * ty, z1 - 0.02)
        q11 = (ro * ca + dt * tx + half_t * tx, ro * sa + dt * ty + half_t * ty, z1 - 0.02)
        m = mat_vane if i % 2 == 0 else mat_edge
        # Top visible lip + two flank faces + inner face (4 quads per vane = crisp & cheap)
        xf.quad(mat_vane, p10, p11, q11, q10)
        xf.quad(m, p00, p01, p11, p10)
        xf.quad(m, q10, q11, q01, q00)
        xf.quad(mat_vane, q00, q10, p10, p00)


def _strut_truss(xf, a, b, width=0.22, height=0.16, bays=4, mat="iron"):
    """Lightweight open triangular truss frame."""
    d = sub(b, a)
    length = sqrt(dot(d, d))
    if length < 1e-4:
        return
    ax = unit(d)
    u, v = basis(ax, Z)
    hw = width * 0.5
    top_l = [add(_lerp(a, b, i / bays), add(mul(u, -hw), mul(v, height))) for i in range(bays + 1)]
    top_r = [add(_lerp(a, b, i / bays), add(mul(u, hw), mul(v, height))) for i in range(bays + 1)]
    bot_l = [add(_lerp(a, b, i / bays), mul(u, -hw)) for i in range(bays + 1)]
    bot_r = [add(_lerp(a, b, i / bays), mul(u, hw)) for i in range(bays + 1)]
    r = max(0.018, width * 0.09)
    xf.beam(mat, top_l[0], top_l[-1], r * 2)
    xf.beam(mat, top_r[0], top_r[-1], r * 2)
    xf.beam(mat, bot_l[0], bot_l[-1], r * 2)
    xf.beam(mat, bot_r[0], bot_r[-1], r * 2)
    for i in range(bays):
        xf.beam(mat, bot_l[i], top_l[i + 1], r * 1.4)
        xf.beam(mat, bot_r[i], top_r[i + 1], r * 1.4)
        xf.beam(mat, top_l[i], top_r[i], r * 1.4)


def _ribbed_hose(xf, points, r, collar_count=10, mat_hose="rubber", mat_rib="charcoal"):
    """Corrugated industrial hose/cable with spaced collar rings."""
    xf.pipe(mat_hose, points, r, n=7)
    # Sample collars evenly along polyline segments
    segs = [(points[i], points[i + 1]) for i in range(len(points) - 1)]
    lens = [sqrt(dot(sub(b, a), sub(b, a))) for a, b in segs]
    total = sum(lens)
    if total < 1e-4 or collar_count <= 0:
        return
    for c_idx in range(1, collar_count + 1):
        target = total * c_idx / (collar_count + 1)
        acc = 0.0
        for (a, b), sl in zip(segs, lens):
            if acc + sl >= target and sl > 1e-5:
                t = (target - acc) / sl
                ax = unit(sub(b, a))
                p0 = add(_lerp(a, b, t), mul(ax, -r * 0.35))
                p1 = add(_lerp(a, b, t), mul(ax, r * 0.35))
                xf.cyl(mat_rib, p0, p1, r * 1.24, n=7, caps=True)
                break
            acc += sl


def _dirt_ring(p, center_xy, rx_outer, ry_outer, rx_inner, ry_inner, h_peak,
               n=24, seed=0, mat_outer="crash_soil", mat_inner="crash_scorch",
               rim_mod=None, ridge_ratio=0.55):
    """Low organic impact-gouge earth berm cleanly grounded at z=0.0."""
    rng = random.Random(seed)
    cx, cy = center_xy
    phases = [rng.random() * tau for _ in range(4)]

    def jitter(a):
        w = 0.08 * sin(a * 3 + phases[0]) + 0.06 * cos(a * 5 + phases[1]) + 0.04 * sin(a * 7 + phases[2])
        if rim_mod:
            w += rim_mod(a)
        return w

    r_out, r_mid, r_in = [], [], []
    for i in range(n):
        a = tau * i / n
        j = jitter(a)
        ca, sa = cos(a), sin(a)
        sc = 1.0 + j
        r_out.append((cx + rx_outer * sc * ca, cy + ry_outer * sc * sa, 0.0))
        rm_x = rx_inner + (rx_outer - rx_inner) * (1.0 - ridge_ratio)
        rm_y = ry_inner + (ry_outer - ry_inner) * (1.0 - ridge_ratio)
        hh = h_peak * _clamp(0.76 + 0.32 * sin(a * 4 + phases[3]) + 0.18 * cos(a * 7 + phases[0]), 0.35, 1.35)
        r_mid.append((cx + rm_x * sc * ca, cy + rm_y * sc * sa, hh))
        r_in.append((cx + rx_inner * sc * ca, cy + ry_inner * sc * sa, 0.02))

    # Winding CCW from outside: r_out -> r_mid -> r_in makes outward normals point UP/OUT.
    def mat_outer_fn(k, i):
        return mat_outer

    _loft_rings(p, [r_out, r_mid], mat_outer_fn, closed=True, smooth=True)
    _loft_rings(p, [r_mid, r_in], lambda k, i: mat_inner if (i // 2) % 2 == 0 else "crash_soil", closed=True, smooth=True)


def _ground_model(model, target_min_y=0.0):
    """Shift all vertices vertically so glTF min Y equals target_min_y."""
    min_y = min(pos[1] for part in model.parts for verts, _ in part.groups.values() for pos, _, _ in verts)
    dy = target_min_y - min_y
    if abs(dy) > 1e-6:
        for part in model.parts:
            for key, (verts, idxs) in list(part.groups.items()):
                part.groups[key] = ([((v[0], v[1] + dy, v[2]), n, uv) for v, n, uv in verts], idxs)


def _fill(model, half_x, half_y, up):
    """Stretches the model about the middle of its ground plan to +-half_x east (and as much north,
    held to +-half_y), and its heights by `up`."""
    pts = [v for part in model.parts for verts, _ in part.groups.values() for v, _, _ in verts]
    # Godot's axes here: x east, y up, z south.
    cx = (min(q[0] for q in pts) + max(q[0] for q in pts)) / 2
    cz = (min(q[2] for q in pts) + max(q[2] for q in pts)) / 2
    k = half_x / max(abs(q[0] - cx) for q in pts)
    kz = min(k * 1.25, half_y / max(abs(q[2] - cz) for q in pts))
    for part in model.parts:
        for key, (verts, idxs) in list(part.groups.items()):
            out = []
            for v, n, uv in verts:
                out.append((((v[0] - cx) * k, v[1] * up, (v[2] - cz) * kz), unit((n[0] / k, n[1] / up, n[2] / kz)), uv))
            part.groups[key] = (out, idxs)


def _rivet_line(xf, a, b, count=6, normal=Z, r=0.022, h=0.018, mat="iron"):
    """Small hexagonal rivet studs placed cleanly along a seam edge."""
    n = unit(normal)
    for i in range(count):
        t = (i + 0.5) / count
        base = _lerp(a, b, t)
        xf.cyl(mat, add(base, mul(n, -h * 0.4)), add(base, mul(n, h)), r, n=5, caps=True)


# ---------------------------------------------------------------------------
# Shared sub-assemblies
# ---------------------------------------------------------------------------

def _build_engine_pod(part, origin, rot, scale=1.0, vane_count=22, n_seg=20,
                      ochre_top=True, seed=0, painted=False):
    """Reusable colony-ship thruster nacelle pod (local +Z = exhaust mouth)."""
    rng = random.Random(seed)
    xf = _Xf(part, origin, rot)
    s = scale

    # Outer cowling barrel (bottom buried yellow-ochre -> mid blue-grey shroud -> bright nozzle rim)
    stations = [
        (0.00 * s, 0.72 * s),
        (0.32 * s, 0.78 * s),
        (0.68 * s, 0.76 * s),
        (0.84 * s, 0.69 * s),
        (1.16 * s, 0.68 * s),
        (1.36 * s, 0.63 * s),
        (1.48 * s, 0.56 * s),
        (1.52 * s, 0.47 * s),
    ]
    rings = []
    for si, (zc, rad) in enumerate(stations):
        def wob(i, a, si=si):
            if si >= 5:
                return 0.018 * s * sin(a * 5 + seed) + 0.012 * s * cos(a * 3)
            return 0.012 * s * sin(a * 4 + si)
        rings.append(_circle_ring((0, 0, zc), X, Y, rad, rad, n_seg, wobble_fn=wob))

    def mat_fn(k, i):
        a = tau * i / n_seg
        if k <= 1:
            if ochre_top:
                if sin(a) < -0.52:
                    return "crash_scorch"
                if k == 0 and sin(a) < -0.22:
                    return "rust_smooth"
                return "rustic_yellow"
            return "rustic_steel"
        if painted and k in (2, 3, 4):
            return "charcoal" if k == 2 and sin(a) > -0.2 else "rustic_yellow"
        if painted and k >= 5:
            return "crash_shroud"
        if k == 2:
            return "charcoal"
        if k in (3, 4):
            return "pylon_steel" if sin(a) > -0.35 else "rustic_steel"
        if k == 5:
            return "rustic_steel"
        return "steel"

    _loft_rings(xf, rings, mat_fn, closed=True, cap_start="crash_scorch", smooth=True)

    # Riveted circumferential clamping hoop bands
    for zb, rb, hb, mb in ((0.22 * s, 0.80 * s, 0.07 * s, "charcoal"),
                           (0.68 * s, 0.785 * s, 0.08 * s, "iron"),
                           (1.16 * s, 0.705 * s, 0.06 * s, "charcoal")):
        xf.ring(mb, (0, 0, zb - hb * 0.5), (0, 0, zb + hb * 0.5), rb, rb - 0.05 * s, n=min(n_seg, 16))

    # Panel seam stiffener ribs along lower cowling
    for k in range(4):
        a = tau * k / 4.0 + 0.4
        ca, sa = cos(a), sin(a)
        p0 = (0.76 * s * ca, 0.76 * s * sa, 0.14 * s)
        p1 = (0.73 * s * ca, 0.73 * s * sa, 0.74 * s)
        xf.beam("iron" if k % 2 == 0 else "rust_smooth", p0, p1, 0.045 * s, 0.055 * s, up=(ca, sa, 0))

    # Recessed dark nozzle lip & dense radial exhaust vanes
    _nozzle_vanes(xf, 0.96 * s, 1.48 * s, 0.49 * s, 0.34 * s, count=vane_count,
                  twist=0.05 * s, mat_vane="steel", mat_edge="iron", mat_wall="crash_scorch")
    # Deep dark recessed exhaust core disk
    xf.cyl("crash_scorch", (0, 0, 0.88 * s), (0, 0, 0.98 * s), 0.39 * s, n=12, caps=True)
    # Subtle scorched ring deep inside throat
    if ochre_top and rng.random() > -1:
        xf.ring("rust_smooth", (0, 0, 0.98 * s), (0, 0, 1.03 * s), 0.35 * s, 0.25 * s, n=12)


def _fin_half(z, x, stations):
    """The fin's half thickness at height fraction `z` and place `x` along its chord."""
    h = stations[-1][0]
    at = z * h
    for low, high in zip(stations, stations[1:]):
        if at <= high[0] or high is stations[-1]:
            t = _clamp((at - low[0]) / (high[0] - low[0]), 0.0, 1.0)
            front, back, half = (_lerp(low[k], high[k], t) for k in (1, 2, 3))
            break
    # The airfoil section of airfoil_ring: distance from the middle of the chord, in chords.
    u = (x - (front + back) / 2) / (back - front)
    for (a, p), (b, q) in zip(_SECTION, _SECTION[1:]):
        if u <= b:
            return half * _lerp(p, q, _clamp((u - a) / (b - a), 0.0, 1.0))
    return 0.0


_SECTION = ((-.5, 0.0), (-.46, .48), (-.28, .88), (.02, 1.0), (.32, .86), (.5, 0.0))


def _build_tail_fin(part, origin, rot, height=4.55, base_chord=2.35, thickness=0.52,
                    with_beacon=True, with_flap=True, with_base_collar=True, hook=False):
    """Tapered riveted yellow-ochre vertical stabilizer fin matching Factorio 2.1 HR sprite."""
    xf = _Xf(part, origin, rot)
    # Station profiles along local +Z: (z, x_front_lead, x_back_trail, half_thick_y)
    # Leading edge (-X) slopes steeply rightward toward top; trailing edge (+X) is nearly vertical.
    h = height
    bc = base_chord
    ht = thickness * 0.5
    # Broad rounded swept trapezoid tail fin matching Factorio 2.1 HR sprite!
    stations = [
        (0.00 * h, -0.50 * bc, 0.50 * bc, ht * 1.16),
        (0.16 * h, -0.46 * bc, 0.49 * bc, ht * 1.02),
        (0.36 * h, -0.34 * bc, 0.48 * bc, ht * 0.88),
        (0.58 * h, -0.22 * bc, 0.47 * bc, ht * 0.74),
        (0.80 * h, -0.10 * bc, 0.46 * bc, ht * 0.60),
        (0.92 * h, -0.02 * bc, 0.43 * bc, ht * 0.46),
        (0.98 * h,  0.04 * bc, 0.36 * bc, ht * 0.32),
        (1.00 * h,  0.10 * bc, 0.26 * bc, ht * 0.16),
    ]

    # 10-point airfoil cross-section around CCW perimeter in XY plane (from trailing edge)
    def airfoil_ring(zc, xf0, xb0, hy):
        xc = (xf0 + xb0) * 0.5
        c = xb0 - xf0
        profile = [
            (xb0, 0.0),
            (xc + 0.32 * c, hy * 0.86),
            (xc + 0.02 * c, hy * 1.00),
            (xc - 0.28 * c, hy * 0.88),
            (xf0 + 0.04 * c, hy * 0.48),
            (xf0, 0.0),
            (xf0 + 0.04 * c, -hy * 0.48),
            (xc - 0.28 * c, -hy * 0.88),
            (xc + 0.02 * c, -hy * 1.00),
            (xc + 0.32 * c, -hy * 0.86),
        ]
        return [(px, py, zc) for px, py in profile]

    rings = [airfoil_ring(*st) for st in stations]

    def fin_mat(k, i):
        if k == 0:
            return "crash_scorch" if i in (0, 5, 4, 6) else "crash_ochre"
        if i in (0, 5):
            return "charcoal"
        if k in (4, 5) and i in (2, 8):
            return "crash_ochre"
        if k == 6:
            return "crash_ochre" if i % 2 == 0 else "rust_smooth"
        return "crash_ochre"

    _loft_rings(xf, rings, fin_mat, closed=True, cap_start="crash_scorch", cap_end="crash_ochre")

    # Raised dark riveted panel seam bands across both flanks
    for z_frac, x0f, x1f in () if hook else ((0.24, -0.38, 0.48), (0.52, -0.24, 0.46), (0.78, -0.08, 0.44)):
        zf = h * z_frac
        xa, xb = x0f * bc, x1f * bc
        for sy in (-1, 1):
            yf = sy * (ht * (1.0 - 0.44 * z_frac) + 0.010)
            xf.beam("rust_smooth", (xa, yf, zf), (xb, yf, zf), 0.046, 0.022, up=(0, sy, 0))

    # Diagonal panel seam matching sprite
    for sy in () if hook else (-1, 1):
        xf.beam("charcoal", (-0.16 * bc, sy * (ht * 0.92 + 0.012), 0.18 * h),
                (0.42 * bc, sy * (ht * 0.62 + 0.012), 0.74 * h), 0.044, 0.020, up=(0, sy, 0))

    if hook:
        # Down the trailing side, back across and up again in a hook; a second line follows the leading edge.
        for sy in (-1, 1):
            for line in (((.30, .93), (.33, .50), (-.02, .36), (-.14, .52), (.06, .60), (.02, .86)),
                         ((-.36, .14), (-.02, .80), (.08, .95)), ((-.34, .20), (.46, .20))):
                # Cut in short lengths, each point just proud of the flank there.
                pts = [(x * bc, sy * (_fin_half(z, x * bc, stations) + .05), z * h)
                       for x, z in [(_lerp(a[0], b[0], k / 4), _lerp(a[1], b[1], k / 4))
                                    for a, b in zip(line, line[1:]) for k in range(4)] + [line[-1]]]
                for q0, q1 in zip(pts, pts[1:]):
                    xf.beam("charcoal", q0, q1, 0.06, 0.04, up=(0, sy, 0))
                _rivet_line(xf, pts[0], pts[len(pts) // 2], count=5, normal=(0, sy, 0), r=0.03, h=0.04, mat="iron")

    # Recessed leading-edge rudder/control surface flap cleanly aligned with slope
    if with_flap:
        for sy in (-1, 1):
            # Follow leading edge from z=0.22..0.82
            p0 = (-0.34 * bc, sy * (ht * 0.84 + 0.014), 0.24 * h)
            p1 = (-0.06 * bc, sy * (ht * 0.56 + 0.014), 0.80 * h)
            p2 = (0.09 * bc, sy * (ht * 0.56 + 0.014), 0.82 * h)
            p3 = (-0.18 * bc, sy * (ht * 0.84 + 0.014), 0.26 * h)
            xf.beam("charcoal", p0, p1, 0.056, 0.036, up=(0, sy, 0))
            xf.beam("charcoal", p1, p2, 0.052, 0.036, up=(0, sy, 0))
            xf.beam("charcoal", p2, p3, 0.052, 0.036, up=(0, sy, 0))
            xf.beam("charcoal", p3, p0, 0.056, 0.036, up=(0, sy, 0))
        # Raised hinge knuckles bridging flap seam
        for hf in (0.36, 0.54, 0.70):
            t_h = (hf - 0.24) / 0.56
            hx_pos = _lerp(-0.18 * bc, 0.09 * bc, t_h)
            hz_pos = hf * h
            xf.box("iron", (hx_pos, 0.0, hz_pos), (0.13, thickness * _lerp(0.92, 0.64, t_h), 0.085), bevel=0.012)

    # Tucked stubby angled beacon boss emerging cleanly from leading edge + red bulb
    if with_beacon:
        bx, bz = -0.43 * bc, 0.24 * h
        xf.box("crash_ochre", (bx - 0.03, 0.0, bz), (0.34, ht * 1.12, 0.24),
               bevel=0.04, rot=(0, radians(-28), 0))
        xf.cyl("charcoal", (bx - 0.14, 0.0, bz + 0.07), (bx - 0.21, 0.0, bz + 0.12),
               0.105, n=8, r2=0.088, caps=True)
        # Red emissive beacon dome
        xf.cyl("signal_red", (bx - 0.19, 0.0, bz + 0.10), (bx - 0.27, 0.0, bz + 0.16),
               0.082, n=8, r2=0.056, caps=True)
        xf.cyl("signal_red", (bx - 0.27, 0.0, bz + 0.16), (bx - 0.30, 0.0, bz + 0.18),
               0.056, n=6, r2=0.022, caps=True)

    # Tapered organic base fairing embedded seamlessly into scorched earth (no blocky slab!)
    if with_base_collar:
        b_lo = [(-0.56 * bc, -ht * 1.24, 0.0), (0.54 * bc, -ht * 1.24, 0.0),
                (0.56 * bc, ht * 1.24, 0.0), (-0.54 * bc, ht * 1.24, 0.0)]
        b_hi = [(-0.48 * bc, -ht * 1.08, 0.30), (0.48 * bc, -ht * 1.08, 0.30),
                (0.50 * bc, ht * 1.08, 0.30), (-0.46 * bc, ht * 1.08, 0.30)]
        _loft_rings(xf, [b_lo, b_hi], "crash_ochre" if hook else "crash_scorch", closed=True)


def _build_wing_slab(part, origin, rot, length=4.2, root_w=2.1, tip_w=1.45, thick=0.28,
                     with_detail=True):
    """Swept yellow-ochre wing panel with central weathered grey metallic panel strip."""
    xf = _Xf(part, origin, rot)
    segs = 6
    rings = []
    for k in range(segs + 1):
        t = k / segs
        x = t * length
        w = _lerp(root_w, tip_w, t)
        if k == segs:
            w *= 0.86
        ht = thick * 0.5 * (1.0 - 0.38 * t)
        hw = w * 0.5
        # 8-point flattened airfoil ring centered along local +X
        ring = [
            (x, -hw, 0.0),
            (x, -hw * 0.62, ht * 0.90),
            (x, 0.0, ht * 1.00),
            (x, hw * 0.62, ht * 0.90),
            (x, hw, 0.0),
            (x, hw * 0.62, -ht * 0.82),
            (x, 0.0, -ht * 0.90),
            (x, -hw * 0.62, -ht * 0.82),
        ]
        rings.append(ring)

    def wing_mat(k, i):
        if i in (0, 4):
            return "charcoal"
        if i in (1, 2, 5, 6) and k in (0, 1, 2, 3):
            if i == 2 or i == 1:
                return "rustic_steel" if k % 2 == 0 else "pylon_steel"
        if k == segs - 1:
            return "crash_ochre"
        return "crash_ochre" if (i + k) % 4 != 0 else "crash_ochre"

    _loft_rings(xf, rings, wing_mat, closed=True, cap_start="crash_scorch", cap_end="crash_ochre")

    # Raised central weathered grey metallic structural panel + small conduit pipes
    if with_detail:
        zc_top = thick * 0.52
        xf.box("rustic_steel", (length * 0.42, 0.0, zc_top - 0.02),
               (length * 0.72, root_w * 0.34, 0.07), bevel=0.015)
        xf.box("pylon_steel", (length * 0.36, 0.0, zc_top + 0.02),
               (length * 0.46, root_w * 0.22, 0.06), bevel=0.012)
        for sy in (-0.30, 0.26):
            xf.beam("charcoal", (0.12, sy * root_w * 0.95, zc_top - 0.02),
                    (length * 0.88, sy * tip_w * 0.95, zc_top * 0.66), 0.045, 0.03)
        # Small pipes/ribs along center strip
        for py in (-0.12, 0.04, 0.14):
            xf.cyl("iron", (0.18, py, zc_top + 0.04), (length * 0.68, py * 0.85, zc_top * 0.76 + 0.04),
                   0.028, n=6, caps=True)
        # Cross panel seam ribs
        for t_seam in (0.24, 0.52, 0.76):
            xs = t_seam * length
            ws = _lerp(root_w, tip_w, t_seam) * 0.90
            zs = thick * 0.5 * (1.0 - 0.38 * t_seam)
            xf.beam("rust_smooth", (xs, -ws * 0.48, zs + 0.008), (xs, ws * 0.48, zs + 0.008), 0.042, 0.025)


# ---------------------------------------------------------------------------
# Model 1: crash-site-spaceship (Hero Wreck)
# ---------------------------------------------------------------------------

def build_spaceship():
    """Hero crashed colony ship matching Factorio 2.1 sprite (~16.3 x 12.6 x 4.9)."""
    m = Model("crash-site-spaceship", seconds=2.0)
    p = m.body

    # 2. Aft fuselage hull (X ~ -3.8 to +1.4, sloping down eastward)
    aft_xf = _Xf(p, (-0.9, 0.15, 1.38), (radians(-11), radians(10), radians(-4)))
    aft_stations = [
        (-3.0, 1.48, 1.15),
        (-2.1, 1.76, 1.38),
        (-1.0, 1.98, 1.56),
        (0.1, 2.02, 1.58),
        (1.2, 1.92, 1.48),
        (2.1, 1.78, 1.34),
    ]
    n_hull = 16
    aft_rings = []
    for si, (sx, ry, rz) in enumerate(aft_stations):
        def h_wob(i, a, si=si):
            # Flatten bottom belly slightly + add impact buckling creases
            return -0.18 * max(0.0, -sin(a)) + 0.05 * sin(a * 5 + si * 1.3)
        # Travel axis is +X, cross-section in (Y, Z): cross(Y, Z) = +X -> CCW around +X!
        aft_rings.append(_circle_ring((sx, 0, 0), Y, Z, ry, rz, n_hull, wobble_fn=h_wob))

    def aft_mat(k, i):
        a = tau * i / n_hull
        if sin(a) < -0.55:
            return "crash_scorch"
        if k == 4 and sin(a) > 0.35:
            return "crash_scorch"
        if k == 0:
            return "rustic_steel" if sin(a) > -0.2 else "crash_scorch"
        if sin(a) > 0.18:
            return "rustic_yellow" if k != 2 else "rustic_yellow"
        return "rustic_yellow"

    _loft_rings(aft_xf, aft_rings, aft_mat, closed=True, cap_start="crash_scorch", cap_end="crash_scorch", smooth=True)

    # Heavy external structural rib hoops around the aft fuselage
    for sx, ry, rz, mat_h in (
        (-2.2, 1.84, 1.45, "charcoal"),
        (-1.1, 2.04, 1.62, "iron"),
        (0.0, 2.08, 1.64, "charcoal"),
        (1.1, 1.98, 1.54, "pylon_steel"),
    ):
        r0 = _circle_ring((sx - 0.10, 0, 0), Y, Z, ry, rz, n_hull)
        r1 = _circle_ring((sx + 0.10, 0, 0), Y, Z, ry, rz, n_hull)
        _loft_rings(aft_xf, [r0, r1], mat_h, closed=True)
        # Top cap edge highlights & seam rivets
        for j in range(0, n_hull, 2):
            a = tau * j / n_hull
            if sin(a) > -0.2:
                rp = (sx, (ry + 0.04) * cos(a), (rz + 0.04) * sin(a))
                aft_xf.box("rustic_steel", rp, (0.14, 0.12, 0.08), rot=(a, 0, 0))

    # Torn armor plates buckling off the aft fuselage flanks
    for px, py, pz, sx, sy, sz, rot, mat in (
        (-0.3, -1.78, 0.55, 1.35, 0.14, 0.92, (radians(-18), radians(6), radians(-14)), "rustic_yellow"),
        (0.8, -1.62, 0.85, 1.15, 0.14, 0.84, (radians(14), radians(-10), radians(22)), "rustic_yellow"),
        (0.2, 1.82, 0.60, 1.45, 0.14, 0.88, (radians(16), radians(4), radians(12)), "rustic_yellow"),
        (-1.4, -1.72, -0.35, 1.25, 0.14, 0.78, (radians(-24), radians(12), radians(8)), "rustic_yellow"),
        (1.6, -1.35, 0.15, 1.05, 0.12, 0.95, (radians(-32), radians(-8), radians(-18)), "pylon_steel"),
    ):
        aft_xf.box(mat, (px, py, pz), (sx, sy, sz), bevel=0.025, rot=rot)
        aft_xf.box("crash_scorch", (px, py + (0.04 if py > 0 else -0.04), pz - 0.02),
                   (sx * 0.92, 0.05, sz * 0.86), rot=rot)

    # Dorsal housing deck directly under the main tail fin + twin circular vent drums + red beacon
    dorsal = _Xf(p, (-0.55, 0.25, 2.75), (radians(-10), radians(9), radians(-3)))
    dorsal.box("rustic_yellow", (0.0, 0.0, 0.12), (2.55, 1.78, 0.42), bevel=0.06)
    dorsal.box("rustic_yellow", (0.25, -0.1, 0.30), (1.95, 1.42, 0.24), bevel=0.04)
    # Twin circular dorsal exhaust/vent turrets
    for vx, vy in ((0.42, -0.28), (0.98, -0.08)):
        dorsal.cyl("charcoal", (vx, vy, 0.38), (vx, vy, 0.62), 0.28, n=12, r2=0.25, caps=True)
        dorsal.ring("iron", (vx, vy, 0.56), (vx, vy, 0.66), 0.26, 0.16, n=12)
        dorsal.cyl("crash_scorch", (vx, vy, 0.54), (vx, vy, 0.61), 0.16, n=10, caps=True)
    # Glowing red dorsal warning beacon strips (matches glowing red light near tail base in sprite!)
    dorsal.box("charcoal", (-0.18, -0.58, 0.46), (0.48, 0.24, 0.22), bevel=0.03)
    dorsal.box("signal_red", (-0.22, -0.68, 0.48), (0.34, 0.08, 0.12), bevel=0.015)
    dorsal.box("signal_red", (-0.08, -0.58, 0.58), (0.14, 0.12, 0.08), bevel=0.015)
    # Small recessed pipes running across dorsal deck
    dorsal.pipe("rustic_steel", [(-0.8, 0.45, 0.40), (0.5, 0.42, 0.44), (1.15, 0.15, 0.38)], 0.055, n=7)
    dorsal.pipe("iron", [(-0.5, -0.35, 0.42), (0.2, -0.38, 0.46), (0.85, -0.32, 0.42)], 0.045, n=7)

    # Subtle recessed ember glow inside the torn lower belly breach below the tail fin!
    bay_glow = _Xf(p, (-0.85, -1.22, 1.15), (radians(-15), radians(10), radians(-22)))
    bay_glow.box("crash_scorch", (0.0, 0.18, 0.0), (1.65, 0.55, 1.05), bevel=0.05)
    bay_glow.box("hot", (0.0, 0.02, -0.08), (0.85, 0.22, 0.48), bevel=0.03)
    bay_glow.box("hot", (0.22, -0.06, -0.22), (0.42, 0.16, 0.24), bevel=0.02)
    # Framing bent grate bars over the glowing breach
    for bx in (-0.42, -0.14, 0.14, 0.42):
        bay_glow.beam("iron", (bx, -0.18, -0.45), (bx + 0.08, -0.12, 0.38), 0.045, 0.045)
    bay_glow.beam("rustic_steel", (-0.65, -0.18, -0.12), (0.65, -0.14, -0.18), 0.05, 0.05)

    # 3. Massive upright swept tail fin (hero silhouette landmark up to Z ~ 4.98!)
    _build_tail_fin(
        p,
        origin=(-0.50, 0.28, 2.52),
        rot=(radians(-10), radians(6), radians(-10)),
        height=2.02,
        base_chord=2.46,
        thickness=0.50,
        with_beacon=True,
        with_flap=True,
        with_base_collar=False,
    )
    # Lower extended dorsal fin root collar
    _build_tail_fin(
        p,
        origin=(-0.48, 0.26, 2.02),
        rot=(radians(-10), radians(6), radians(-10)),
        height=0.98,
        base_chord=2.68,
        thickness=0.62,
        with_beacon=False,
        with_flap=False,
        with_base_collar=True,
    )

    # Twin horizontal stabilizer fins flaring NW and SE from the tail spine
    _build_wing_slab(p, origin=(-0.95, 0.95, 2.78),
                     rot=(radians(-10), radians(-14), radians(118)),
                     length=2.35, root_w=1.35, tip_w=0.82, thick=0.22, with_detail=True)
    _build_wing_slab(p, origin=(-0.15, -0.65, 2.38),
                     rot=(radians(18), radians(10), radians(-68)),
                     length=1.95, root_w=1.22, tip_w=0.72, thick=0.20, with_detail=False)

    # 4. Open torn central hull bay (X ~ +1.0 to +3.6) exposing internal ribs & plumbing
    mid_xf = _Xf(p, (2.25, 0.10, 1.15), (radians(-10), radians(12), radians(-5)))
    # Dark scorched belly tray
    mid_xf.box("crash_scorch", (0.0, 0.0, -0.68), (2.9, 2.8, 0.34), bevel=0.05)
    # Rear (north) surviving yellow-ochre curved bulkhead wall
    for k in range(5):
        ang = radians(18 + k * 24)
        cy = 1.48 * cos(ang)
        cz = 1.28 * sin(ang)
        mid_xf.box("rustic_yellow" if k % 2 == 0 else "rustic_yellow",
                   (0.0, cy, cz), (2.7, 0.18, 0.62), bevel=0.025, rot=(ang, 0, 0))
    # Torn curved open hoop ribs arching across the breached bay
    for rx in (-0.95, -0.15, 0.68, 1.32):
        for seg_i in range(7):
            a0 = radians(-25 + seg_i * 28)
            a1 = radians(-25 + (seg_i + 1) * 28)
            r_y, r_z = 1.56, 1.38
            p0 = (rx, r_y * cos(a0), r_z * sin(a0))
            p1 = (rx, r_y * cos(a1), r_z * sin(a1))
            mat_r = "pylon_steel" if rx > 0.3 else "rustic_steel"
            mid_xf.beam(mat_r if seg_i % 2 == 0 else "iron", p0, p1, 0.14, 0.18, up=(1, 0, 0))
    # Snaking interior corrugated hoses & coolant pipes
    _ribbed_hose(mid_xf, [(-1.3, -0.95, -0.25), (-0.4, -1.15, -0.35), (0.6, -0.75, -0.12), (1.4, -0.55, 0.10)],
                 0.12, collar_count=10, mat_hose="rubber", mat_rib="charcoal")
    _ribbed_hose(mid_xf, [(-1.2, -0.55, 0.25), (-0.3, -0.68, 0.15), (0.5, -0.32, 0.42), (1.2, 0.12, 0.28)],
                 0.09, collar_count=8, mat_hose="rustic_steel", mat_rib="iron")
    _ribbed_hose(mid_xf, [(-0.8, -1.42, -0.55), (0.1, -1.62, -0.78), (0.95, -1.25, -0.52)],
                 0.14, collar_count=8, mat_hose="rubber", mat_rib="charcoal")
    # Crushed interior deck truss frames
    _strut_truss(mid_xf, (-1.1, -0.3, -0.45), (1.2, 0.4, -0.22), width=0.45, height=0.28, bays=4, mat="iron")
    _strut_truss(mid_xf, (-0.9, 0.4, -0.18), (1.0, -0.5, 0.22), width=0.35, height=0.22, bays=4, mat="pole_rust")

    # 5. Forward nose section / buckled bow (X ~ +3.6 to +6.9) + recessed cockpit canopy
    bow_xf = _Xf(p, (4.85, 0.18, 0.96), (radians(-12), radians(16), radians(-8)))
    bow_stations = [
        (-1.45, 1.56, 1.24),
        (-0.65, 1.42, 1.12),
        (0.25, 1.18, 0.92),
        (1.05, 0.86, 0.68),
        (1.65, 0.48, 0.36),
    ]
    bow_rings = [_circle_ring((sx, 0, 0), Y, Z, ry, rz, 14) for sx, ry, rz in bow_stations]

    def bow_mat(k, i):
        a = tau * i / 14
        if sin(a) < -0.52:
            return "crash_scorch"
        if k == 0:
            return "rustic_steel" if sin(a) > -0.2 else "crash_scorch"
        if k == 1 and 1.10 < a < 2.25:
            return "glass"
        if k >= 3:
            return "crash_scorch"
        return "rustic_yellow"

    _loft_rings(bow_xf, bow_rings, bow_mat, closed=True, cap_start="crash_scorch", cap_end="crash_scorch", smooth=True)

    # Recessed faceted cockpit canopy glazing + dark frame + subtle console amber pip
    bow_xf.box("charcoal", (-0.15, 0.0, 0.98), (1.28, 1.38, 0.36), bevel=0.04, rot=(0, radians(14), 0))
    bow_xf.box("glass", (-0.10, 0.0, 1.08), (1.06, 1.16, 0.24), bevel=0.03, rot=(0, radians(14), 0))
    # Canopy mullions
    for my in (-0.36, 0.0, 0.36):
        bow_xf.beam("iron", (-0.58, my, 1.24), (0.38, my * 0.85, 1.02), 0.055, 0.055)
    # Subtle console amber pip deep inside canopy edge
    bow_xf.box("hot", (-0.25, -0.18, 0.94), (0.18, 0.14, 0.08))

    # Torn dramatic bow hoop ring framing the far-east buried nose (iconic sprite silhouette!)
    bow_xf.ring("pylon_steel", (-0.35, -0.12, 0.12), (-0.08, -0.12, 0.12), 1.62, 1.38, n=16)
    bow_xf.ring("iron", (0.52, -0.05, -0.04), (0.76, -0.05, -0.04), 1.34, 1.12, n=14)
    # Broken nose strut frame resting outward
    bow_xf.beam("rustic_steel", (0.4, -1.25, 0.2), (1.75, -1.05, -0.35), 0.16, 0.12)
    bow_xf.beam("iron", (0.8, 1.15, 0.15), (1.95, 0.85, -0.25), 0.15, 0.11)

    # 6. Twin massive thruster engine pods (West / Left side)
    _build_engine_pod(p, origin=(-4.35, 0.92, 0.72),
                      rot=(radians(8), radians(-74), radians(16)),
                      scale=1.32, vane_count=20, n_seg=18, ochre_top=True, seed=401)
    _build_engine_pod(p, origin=(-3.85, -0.68, 0.68),
                      rot=(radians(-6), radians(-72), radians(-8)),
                      scale=1.28, vane_count=20, n_seg=18, ochre_top=True, seed=402)
    # Curved weathered blue-grey shroud arch clamping the twin engine pods to the aft hull
    shroud = _Xf(p, (-3.65, 0.10, 1.52), (radians(-8), radians(12), radians(-5)))
    shroud.box("pylon_steel", (0.0, 0.0, 0.15), (0.88, 3.05, 0.32), bevel=0.05)
    shroud.box("rustic_steel", (-0.18, 0.0, 0.32), (0.48, 2.75, 0.18), bevel=0.03)
    # Curved fairing pipes feeding into engine pods
    _ribbed_hose(p, [(-3.55, 0.22, 1.68), (-4.15, 0.65, 1.88), (-4.95, 0.85, 1.65)],
                 0.095, collar_count=6, mat_hose="rustic_steel", mat_rib="charcoal")
    _ribbed_hose(p, [(-3.25, -0.38, 1.58), (-3.85, -0.62, 1.72), (-4.45, -0.78, 1.48)],
                 0.095, collar_count=6, mat_hose="rubber", mat_rib="charcoal")

    # 7. Swept broken port wing (NW / top-left corner of sprite!)
    _build_wing_slab(
        p,
        origin=(-2.65, 1.65, 0.58),
        rot=(radians(22), radians(-26), radians(126)),
        length=4.75,
        root_w=2.45,
        tip_w=1.55,
        thick=0.34,
        with_detail=True,
    )

    # 8. Tilted dorsal shield / hatch panel propped behind mid fuselage (NE)
    hatch = _Xf(p, (2.25, 2.32, 2.52), (radians(-48), radians(14), radians(-12)))
    hatch.box("pylon_steel", (0.0, 0.0, 0.0), (1.92, 1.48, 0.16), bevel=0.06)
    hatch.box("rustic_steel", (0.0, 0.0, 0.09), (1.55, 1.15, 0.06), bevel=0.03)
    for hy in (-0.42, 0.0, 0.42):
        hatch.beam("iron", (-0.82, hy, -0.10), (0.82, hy, -0.10), 0.08, 0.08)
    # Hinge struts anchoring hatch down into fuselage
    p.beam("iron", (1.95, 1.72, 1.35), (2.05, 2.15, 2.35), 0.12, 0.12)
    p.beam("iron", (2.65, 1.65, 1.25), (2.55, 2.10, 2.28), 0.12, 0.12)

    # 9. Broken front radiator cowling block (SW) + detached intake ring + snaking pipe
    _build_radiator_block(p, origin=(-2.35, -2.05, 0.52),
                          rot=(radians(18), radians(-16), radians(-22)), scale=0.92)
    # Yellow-ochre crushed nose fairing beside radiator
    fair = _Xf(p, (-1.95, -1.55, 0.85), (radians(-14), radians(22), radians(-34)))
    fair.box("rustic_yellow", (0.0, 0.0, 0.0), (1.42, 1.18, 1.24), bevel=0.08)
    fair.box("rust_smooth", (0.0, -0.58, 0.05), (1.15, 0.08, 0.92), bevel=0.02)
    fair.beam("charcoal", (-0.70, -0.60, 0.0), (0.70, -0.60, 0.0), 0.08, 0.06)

    # Detached curved grey turbine intake ring resting in front-left dirt
    _build_turbine_intake(p, origin=(-4.72, -3.15, 0.42),
                          rot=(radians(8), radians(102), radians(24)), scale=0.66, vane_count=18)
    # Snaking pipe connecting detached intake back to radiator housing
    _ribbed_hose(p, [(-4.12, -2.92, 0.52), (-3.65, -3.05, 0.36), (-3.25, -2.42, 0.58), (-2.75, -2.18, 0.62)],
                 0.065, collar_count=8, mat_hose="rustic_steel", mat_rib="charcoal")

    # Small foreground open truss wreckage shard
    fg_truss = _Xf(p, (-1.85, -4.15, 0.08), (radians(6), radians(-12), radians(28)))
    _strut_truss(fg_truss, (-0.55, 0.0, 0.0), (0.55, 0.15, 0.22), width=0.32, height=0.20, bays=3, mat="pole_rust")

    # 10. Detached broken starboard wingtip lying in South foreground dirt (bottom-center!)
    _build_wing_slab(
        p,
        origin=(-0.25, -3.35, 0.20),
        rot=(radians(6), radians(4), radians(-102)),
        length=2.75,
        root_w=1.78,
        tip_w=1.18,
        thick=0.24,
        with_detail=True,
    )

    # The radome on its mast behind the middle of the ship.
    p.cyl("iron", (2.7, 0.9, 1.9), (2.8, 1.0, 3.35), 0.13, n=8, caps=True)
    p.cyl("rustic_steel", (2.8, 1.0, 3.25), (2.81, 1.01, 3.50), 0.34, n=10, r2=0.72, caps=True)
    p.cyl("pylon_steel", (2.81, 1.01, 3.50), (2.83, 1.03, 3.86), 0.72, n=8, r2=0.55, caps=True)
    p.cyl("pylon_steel", (2.83, 1.03, 3.86), (2.84, 1.04, 4.12), 0.55, n=8, r2=0.20, caps=True)

    # Hull plating still hanging over the open middle, and the straps that held it, arched and bent.
    for x, y, z, sx, sy, rx, ry, rz in (
            (1.55, 0.35, 2.42, 1.15, 1.25, -12, 8, -6), (2.75, -0.15, 2.22, 1.05, 1.05, 16, 12, 10),
            (3.85, 0.30, 1.98, 1.20, 1.35, -8, 16, -14), (2.05, -1.12, 1.62, 1.30, 0.95, 44, 6, 4),
            (3.45, -0.98, 1.38, 1.05, 0.85, 40, 14, -12), (0.85, -0.55, 2.55, 0.80, 0.75, 22, 6, 24)):
        at = _Xf(p, (x, y, z), (radians(rx), radians(ry), radians(rz)))
        at.box("rustic_yellow", (0.0, 0.0, 0.0), (sx, sy, 0.16), bevel=0.04)
        _rivet_line(at, (-sx * 0.42, -sy * 0.36, 0.08), (sx * 0.42, -sy * 0.36, 0.08), count=5, r=0.04, h=0.03)
        at.beam("iron", (-sx * 0.45, sy * 0.18, 0.09), (sx * 0.45, sy * 0.12, 0.09), 0.07, 0.04)
    for x, ry, rz, z0, lean, mat in ((0.55, 2.05, 1.75, 1.20, 0.25, "steel"), (1.95, 1.78, 1.62, 1.05, -0.35, "pylon_steel"),
                                     (3.30, 1.62, 1.48, 0.96, 0.20, "steel"), (4.55, 1.36, 1.22, 0.86, -0.15, "rustic_steel"),
                                     (5.45, 1.05, 0.98, 0.74, 0.30, "pylon_steel")):
        arc = [(x + lean * sin(radians(t)), 0.12 + ry * cos(radians(t)), z0 + rz * sin(radians(t)))
               for t in range(-10, 195, 29)]
        for q0, q1 in zip(arc, arc[1:]):
            p.beam(mat, q0, q1, 0.22, 0.09, up=(1, 0, 0))
    # The broad belly plate torn off toward the south, yellow round a bare grey panel.
    _build_wing_slab(p, origin=(1.25, -0.95, 1.05), rot=(radians(14), radians(22), radians(-98)),
                     length=2.30, root_w=2.55, tip_w=1.70, thick=0.22, with_detail=True)

    # The ship fills the space its picture does.
    _fill(m, 7.95, 6.3, 1.12)
    # Clamp ground contact cleanly to y=0.0
    _ground_model(m, 0.0)
    return m


# ---------------------------------------------------------------------------
# Model 2: crash-site-spaceship-wreck-big-1 (Tall Upright Tail Fin)
# ---------------------------------------------------------------------------

def build_wreck_big_1():
    """Tall upright yellow-ochre riveted tail fin with red tip beacon (~2.5 x 0.75 x 4.6)."""
    m = Model("crash-site-spaceship-wreck-big-1", seconds=2.0)
    p = m.body

    # Low scorched earth/dirt collar around base

    # Main tall tail fin matching real sprite proportions (X ~ 2.5, Y ~ 0.74, Z ~ 4.62)
    _build_tail_fin(
        p,
        origin=(0.08, 0.0, 0.04),
        rot=(radians(1.5), radians(0.0), 0.0),
        height=4.56,
        base_chord=2.36,
        thickness=0.52,
        with_beacon=True,
        with_flap=False,
        with_base_collar=True,
        hook=True,
    )

    _ground_model(m, 0.0)
    return m


# ---------------------------------------------------------------------------
# Model 3: crash-site-spaceship-wreck-big-2 (Twin Thruster Nacelles)
# ---------------------------------------------------------------------------

def build_wreck_big_2():
    """Twin tilted thruster/engine nacelle pods (~2.7 x 3.2 x 2.4)."""
    m = Model("crash-site-spaceship-wreck-big-2", seconds=2.0)
    p = m.body

    # Grounded scorched earth berm cradling both angled thruster pods

    # Rear-north pod (tilted toward WNW and upward)
    _build_engine_pod(
        p,
        origin=(0.30, 0.64, 0.34),
        rot=(radians(-6), radians(-44), radians(10)),
        scale=1.10,
        vane_count=18,
        n_seg=16,
        ochre_top=True,
        painted=True,
        seed=322,
    )
    # Front-south pod (slightly lower and forward)
    _build_engine_pod(
        p,
        origin=(0.42, -0.58, 0.28),
        rot=(radians(8), radians(-48), radians(-8)),
        scale=1.34,
        vane_count=18,
        n_seg=16,
        ochre_top=True,
        painted=True,
        seed=323,
    )

    # Bridging structural steel cradle bracket + snapped fuel line linking the pair
    p.beam("iron", (0.35, -0.45, 0.55), (0.28, 0.55, 0.62), 0.22, 0.20)
    p.beam("charcoal", (-0.18, -0.48, 1.05), (-0.22, 0.52, 1.12), 0.16, 0.14)
    p.pipe("rustic_steel", [(0.62, -0.92, 0.85), (0.95, -0.65, 0.42), (0.98, 0.12, 0.34)], 0.055, n=7)

    # Small scorched ground debris chunks near front lip
    for dx, dy, sz, rz in ((-0.75, -0.95, 0.16, 0.4), (-0.52, -1.18, 0.12, 1.1), (0.85, -1.02, 0.14, -0.5)):
        p.box("crash_scorch", (dx, dy, sz * 0.45), (sz * 1.4, sz * 0.9, sz), rot=(0.2, 0.15, rz))

    _ground_model(m, 0.0)
    return m


# ---------------------------------------------------------------------------
# Model 4: crash-site-spaceship-wreck-medium-1 (Louvered Radiator Vent Housing)
# ---------------------------------------------------------------------------

def _build_radiator_block(part, origin, rot, scale=1.0):
    """Shared curved heavy metallic radiator housing with twin rows of louvered slats."""
    xf = _Xf(part, origin, rot)
    s = scale
    # Outer beveled trapezoidal hood casing
    pts_bot = [
        (-0.98 * s, -0.78 * s, -0.18 * s),
        (0.92 * s, -0.86 * s, -0.18 * s),
        (0.98 * s, 0.86 * s, -0.18 * s),
        (-0.96 * s, 0.78 * s, -0.18 * s),
    ]
    pts_top = [
        (-0.92 * s, -0.70 * s, 0.28 * s),
        (0.84 * s, -0.76 * s, 0.44 * s),
        (0.88 * s, 0.76 * s, 0.44 * s),
        (-0.90 * s, 0.70 * s, 0.28 * s),
    ]
    # Build 4 thick outer walls around the recessed radiator bay
    _loft_rings(xf, [pts_bot, pts_top],
                lambda k, i: "wood" if i % 2 == 0 else "rustic_steel",
                closed=True)
    # Recessed dark interior floor
    xf.box("crash_scorch", (0.0, 0.0, -0.02 * s), (1.74 * s, 1.38 * s, 0.24 * s))

    # Top beveled picture-frame rim rails
    for a, b, w in (
        ((-0.88 * s, -0.68 * s, 0.29 * s), (0.82 * s, -0.74 * s, 0.44 * s), 0.20 * s),
        ((-0.86 * s, 0.68 * s, 0.29 * s), (0.84 * s, 0.74 * s, 0.44 * s), 0.20 * s),
        ((-0.84 * s, -0.68 * s, 0.29 * s), (-0.84 * s, 0.68 * s, 0.29 * s), 0.22 * s),
        ((0.78 * s, -0.74 * s, 0.44 * s), (0.80 * s, 0.74 * s, 0.44 * s), 0.24 * s),
    ):
        xf.beam("wood", a, b, w, 0.16 * s, up=Z)

    # Central dark divider spine
    xf.beam("charcoal", (-0.72 * s, 0.0, 0.18 * s), (0.70 * s, 0.0, 0.30 * s), 0.11 * s, 0.20 * s, up=Z)

    # Twin rows of 7 angled louvered radiator slats (slightly wavy/bent from crash impact!)
    for row_sign in (-1, 1):
        yc = row_sign * 0.34 * s
        for k in range(7):
            t = (k + 0.5) / 7.0
            xs = _lerp(-0.62 * s, 0.58 * s, t)
            zs = _lerp(0.18 * s, 0.31 * s, t)
            coil = [(xs - 0.07 * s, yc - 0.25 * s, zs - 0.02 * s), (xs + 0.07 * s, yc - 0.08 * s, zs + 0.09 * s),
                    (xs + 0.07 * s, yc + 0.08 * s, zs + 0.09 * s), (xs - 0.07 * s, yc + 0.25 * s, zs - 0.02 * s)]
            xf.pipe("rustic_steel" if k % 2 else "pylon_steel", coil, 0.062 * s, n=6)


def build_wreck_medium_1():
    """Louvered curved metallic radiator vent housing embedded in dirt (~2.15 x 1.80 x 0.62)."""
    m = Model("crash-site-spaceship-wreck-medium-1", seconds=2.0)
    p = m.body


    _build_radiator_block(p, origin=(0.02, 0.0, 0.08),
                          rot=(radians(3), radians(-4), radians(14)), scale=0.86)

    # Small side rivet seam strips & torn bracket flange
    xf = _Xf(p, (0.02, 0.0, 0.08), (radians(3), radians(-4), radians(14)))
    for sy in (-0.68, 0.68):
        _rivet_line(xf, (-0.66, sy, 0.26), (0.66, sy, 0.40),
                    count=6, normal=Z, r=0.020, h=0.016, mat="charcoal")
    # Small cylindrical mounting bolt boss on south edge
    xf.cyl("iron", (0.26, -0.78, 0.02), (0.26, -0.78, 0.14), 0.10, n=8, caps=True)

    _ground_model(m, 0.0)
    return m


# ---------------------------------------------------------------------------
# Model 5: crash-site-spaceship-wreck-medium-2 (Buried Turbine Intake Ring)
# ---------------------------------------------------------------------------

def _build_turbine_intake(part, origin, rot, scale=1.0, vane_count=26, length=1.0):
    """Shared ogive cylindrical turbine intake ring with compressor vanes & fan cone."""
    xf = _Xf(part, origin, rot)
    s = scale
    n_seg = 24
    # Stations along local +Z from rear buried tail (-0.85) to open intake mouth (+0.62)
    stations = [
        (-0.88 * s, 0.56 * s),
        (-0.48 * s, 0.72 * s),
        (-0.08 * s, 0.78 * s),
        (0.28 * s, 0.76 * s),
        (0.52 * s, 0.69 * s),
        (0.64 * s, 0.60 * s),
        (0.66 * s, 0.50 * s),
    ]
    # `length` shortens the cowl behind the mouth, for one lying on its own.
    rings = [_circle_ring((0, 0, zc if zc > 0 else zc * length), X, Y, rad, rad, n_seg) for zc, rad in stations]

    def cowl_mat(k, i):
        if k == 0:
            return "crash_scorch"
        if k == 1:
            return "rustic_steel"
        if k in (2, 3, 4):
            return "crash_shroud"
        return "steel"

    _loft_rings(xf, rings, cowl_mat, closed=True, cap_start="crash_scorch", smooth=True)

    # Subtle exterior cowling seam hoop & longitudinal ribs for rich silhouette detail
    xf.ring("charcoal", (0, 0, -0.10 * s), (0, 0, -0.04 * s), 0.80 * s, 0.75 * s, n=n_seg)
    for k in range(6):
        a = tau * k / 6.0
        ca, sa = cos(a), sin(a)
        xf.beam("iron", (0.73 * s * ca, 0.73 * s * sa, -0.44 * s * length),
                (0.77 * s * ca, 0.77 * s * sa, 0.24 * s), 0.036 * s, 0.040 * s, up=(ca, sa, 0))

    # Notched bolt/slot detail around intake lip rim
    for k in range(12):
        a = tau * k / 12.0
        ca, sa = cos(a), sin(a)
        xf.box("charcoal", (0.64 * s * ca, 0.64 * s * sa, 0.54 * s),
               (0.06 * s, 0.08 * s, 0.08 * s), rot=(0, 0, a))

    # Dense ring of 26 ribbed radial compressor vanes lining the intake throat
    _nozzle_vanes(xf, 0.06 * s, 0.60 * s, 0.52 * s, 0.36 * s, count=vane_count,
                  twist=0.04 * s, mat_vane="pylon_steel", mat_edge="iron", mat_wall="crash_scorch")

    # Recessed dark core & subtle central fan cone/spinner
    xf.cyl("crash_scorch", (0, 0, -0.02 * s), (0, 0, 0.14 * s), 0.39 * s, n=16, caps=True)
    xf.cyl("charcoal", (0, 0, 0.12 * s), (0, 0, 0.36 * s), 0.22 * s, r2=0.07 * s, n=12, caps=True)
    xf.cyl("iron", (0, 0, 0.35 * s), (0, 0, 0.42 * s), 0.075 * s, r2=0.03 * s, n=10, caps=True)

    # Small side sensor/mount boss on outer east flank (local -Y rotated to right/east in sprite)
    xf.cyl("iron", (0.08 * s, -0.72 * s, 0.28 * s), (0.08 * s, -0.88 * s, 0.28 * s), 0.11 * s, n=10, caps=True)
    xf.cyl("charcoal", (0.08 * s, -0.86 * s, 0.28 * s), (0.08 * s, -0.96 * s, 0.28 * s), 0.085 * s, r2=0.05 * s, n=10, caps=True)


def build_wreck_medium_2():
    """Buried cylindrical turbine intake ring with fan cone & radial vanes (~2.03 x 1.58 x 1.67)."""
    m = Model("crash-site-spaceship-wreck-medium-2", seconds=2.0)
    p = m.body


    # Open mouth tilted slightly toward SSW (-Y, -X) and up ~20° so viewer sees straight into vanes!
    _build_turbine_intake(
        p,
        origin=(0.0, 0.12, 0.55),
        rot=(radians(18), radians(24), radians(0)),
        scale=1.06,
        length=0.40,
        vane_count=26,
    )

    _ground_model(m, 0.0)
    return m


# ---------------------------------------------------------------------------
# Registry, validation & CLI entrypoint
# ---------------------------------------------------------------------------

BUILDERS = (
    ("crash-site-spaceship", build_spaceship),
    ("crash-site-spaceship-wreck-big-1", build_wreck_big_1),
    ("crash-site-spaceship-wreck-big-2", build_wreck_big_2),
    ("crash-site-spaceship-wreck-medium-1", build_wreck_medium_1),
    ("crash-site-spaceship-wreck-medium-2", build_wreck_medium_2),
)


def _verify_model(m):
    """Validate <= 16 swatches, zero degenerate tris, unit normals, valid UVs."""
    swatches = set()
    tris = 0
    lo = [float("inf")] * 3
    hi = [float("-inf")] * 3
    for p in m.parts:
        for _, (verts, idxs) in p.groups.items():
            tris += len(idxs) // 3
            for i in range(0, len(idxs), 3):
                a, b, c = [verts[k][0] for k in idxs[i:i + 3]]
                n = cross(sub(b, a), sub(c, a))
                assert dot(n, n) > 1e-20, f"degenerate tri in {m.name}/{p.name}"
            for pos, n, uv in verts:
                assert abs(dot(n, n) - 1.0) < 1e-4, f"non-unit normal in {m.name}/{p.name}: {n}"
                assert all(0.0 <= v <= 1.0 for v in uv), f"bad uv in {m.name}/{p.name}: {uv}"
                swatches.add(int(finish.GRID * uv[0]) + finish.GRID * int(finish.GRID * uv[1]))
                for idx in range(3):
                    lo[idx] = min(lo[idx], pos[idx])
                    hi[idx] = max(hi[idx], pos[idx])
    assert len(swatches) <= 16, f"{m.name} uses {len(swatches)} swatches (>16)"
    assert abs(lo[1]) <= 0.02, f"{m.name} min Y {lo[1]:.4f} not grounded"
    return tris, len(swatches), [hi[i] - lo[i] for i in range(3)], (lo[1], hi[1])


def main(out_dir=PACK):
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    for name, fn in BUILDERS:
        m = fn()
        tris, sw, size, (y_min, y_max) = _verify_model(m)
        m.save(out_dir / f"{name}.glb")
        tlo, thi = TARGET_RANGES[name]
        print(f"{name:36s} {tris:6d} tris [{tlo:5d}-{thi:5d}]  {sw:2d} sw  "
              f"size=({size[0]:.2f} x {size[2]:.2f} x {size[1]:.2f})  y=[{y_min:.3f}, {y_max:.3f}]")
    print(f"Exported {len(BUILDERS)} GLBs to {out_dir}")


if __name__ == "__main__":
    import sys
    out = Path(sys.argv[1]) if len(sys.argv) > 1 else PACK
    main(out)
