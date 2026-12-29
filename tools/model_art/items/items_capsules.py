"""Wave 3 Foundry PBR 3D items: 6 grenades & capsules.

Builds Factorio 2.1 combat grenade and capsule items in Z-up tile coords via
item_forge.ItemModel and exports glTF 2.0 binaries to model-packs/foundry/items/.

Items:
  - cluster-grenade
  - poison-capsule
  - slowdown-capsule
  - defender-capsule
  - distractor-capsule
  - destroyer-capsule
"""
from __future__ import annotations

from math import cos, pi, sin, sqrt, tau
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from item_forge import (  # noqa: E402
    ItemModel,
    add,
    cross,
    mul,
    sub,
    unit,
)

REPO = HERE.parents[2]
OUT_DIR = REPO / "model-packs" / "foundry" / "items"


# ---------------------------------------------------------------------------
# Local low-poly geometry helpers
# ---------------------------------------------------------------------------

def _revolve(m: ItemModel, mat: str, pts, n: int = 10, smooth: bool = True, v_span=(0.0, 1.0)):
    """Revolve a 2D (r, z) polyline around +Z with outward CCW winding."""
    k = len(pts)
    if k < 2:
        return
    ang = [tau * i / n for i in range(n)]
    ca = [cos(a) for a in ang]
    sa = [sin(a) for a in ang]

    seg_n = []
    for i in range(k - 1):
        dr = pts[i + 1][0] - pts[i][0]
        dz = pts[i + 1][1] - pts[i][1]
        ln = sqrt(dr * dr + dz * dz)
        seg_n.append((1.0, 0.0) if ln < 1e-12 else (dz / ln, -dr / ln))

    if smooth:
        v_n = [seg_n[0]]
        for i in range(1, k - 1):
            nr = seg_n[i - 1][0] + seg_n[i][0]
            nz = seg_n[i - 1][1] + seg_n[i][1]
            ln = sqrt(nr * nr + nz * nz)
            v_n.append((nr / ln, nz / ln) if ln > 1e-9 else seg_n[i])
        v_n.append(seg_n[-1])
    else:
        v_n = None

    v0_all, v1_all = v_span
    rings = [[(r * ca[s], r * sa[s], z) for s in range(n)] for r, z in pts]
    for i in range(k - 1):
        lo, hi = rings[i], rings[i + 1]
        va = v0_all + (v1_all - v0_all) * (i / (k - 1))
        vb = v0_all + (v1_all - v0_all) * ((i + 1) / (k - 1))
        for s in range(n):
            s2 = (s + 1) % n
            u0, u1 = s / n, (s + 1) / n
            if smooth:
                nr0, nz0 = v_n[i]
                nr1, nz1 = v_n[i + 1]
                nrms = [
                    unit((nr0 * ca[s], nr0 * sa[s], nz0)),
                    unit((nr0 * ca[s2], nr0 * sa[s2], nz0)),
                    unit((nr1 * ca[s2], nr1 * sa[s2], nz1)),
                    unit((nr1 * ca[s], nr1 * sa[s], nz1)),
                ]
            else:
                nrms = None
            m.face(
                mat,
                [lo[s], lo[s2], hi[s2], hi[s]],
                uv=((u0, va), (u1, va), (u1, vb), (u0, vb)),
                normals=nrms,
            )


def _disk(m: ItemModel, mat: str, r: float, z: float, up: bool = True, n: int = 10):
    ang = [tau * i / n for i in range(n)]
    pts = [(r * cos(a), r * sin(a), z) for a in ang]
    if not up:
        pts.reverse()
    nz = 1.0 if up else -1.0
    m.face(mat, pts, normals=[(0.0, 0.0, nz)] * n)


def _open_box(m: ItemModel, mat: str, center, size, rot=(0.0, 0.0, 0.0), skip_caps=True):
    """Box with optional top/bottom face skipping when buried inside caps."""
    cx, cy, cz = center
    hx, hy, hz = size[0] * 0.5, size[1] * 0.5, size[2] * 0.5
    c, s = cos(rot[2]), sin(rot[2])

    def xf(lx, ly, lz):
        return (cx + lx * c - ly * s, cy + lx * s + ly * c, cz + lz)

    bot = [xf(-hx, -hy, -hz), xf(hx, -hy, -hz), xf(hx, hy, -hz), xf(-hx, hy, -hz)]
    top = [xf(-hx, -hy, hz), xf(hx, -hy, hz), xf(hx, hy, hz), xf(-hx, hy, hz)]
    for i in range(4):
        j = (i + 1) % 4
        m.face(mat, [bot[i], bot[j], top[j], top[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    if not skip_caps:
        m.face(mat, top, uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        m.face(mat, bot[::-1], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _curved_ribbon(m: ItemModel, mat: str, spine, half_w: float, thick: float, cap_ends: bool = True):
    """Solid curved metallic lever/strap along a polyline in the XZ plane (outward CCW)."""
    k = len(spine)
    if k < 2:
        return
    tans = []
    for i in range(k):
        if i == 0:
            tans.append(unit(sub(spine[1], spine[0])))
        elif i == k - 1:
            tans.append(unit(sub(spine[-1], spine[-2])))
        else:
            tans.append(unit(add(unit(sub(spine[i], spine[i - 1])), unit(sub(spine[i + 1], spine[i])))))

    side_y = (0.0, 1.0, 0.0)
    ht = thick * 0.5
    rings = []
    for p, t in zip(spine, tans):
        out_n = unit(cross(side_y, t))
        rings.append([
            add(p, add(mul(side_y, -half_w), mul(out_n, -ht))),
            add(p, add(mul(side_y, -half_w), mul(out_n, ht))),
            add(p, add(mul(side_y, half_w), mul(out_n, ht))),
            add(p, add(mul(side_y, half_w), mul(out_n, -ht))),
        ])

    for i in range(k - 1):
        r0, r1 = rings[i], rings[i + 1]
        v0, v1 = i / (k - 1), (i + 1) / (k - 1)
        for s in range(4):
            s2 = (s + 1) % 4
            m.face(mat, [r0[s], r0[s2], r1[s2], r1[s]], uv=((0.0, v0), (1.0, v0), (1.0, v1), (0.0, v1)))
    if cap_ends:
        m.face(mat, rings[0][::-1], normals=[mul(tans[0], -1.0)] * 4)
        m.face(mat, rings[-1], normals=[tans[-1]] * 4)


def _pull_ring(m: ItemModel, mat: str, center, major_r: float = 0.019, minor_r: float = 0.0042, segs: int = 6):
    """Low-poly upright torus ring in XZ plane with 3-sided tube cross-section (6*segs tris)."""
    cx, cy, cz = center
    rings = []
    for i in range(segs):
        a = tau * i / segs
        ca, sa = cos(a), sin(a)
        px, pz = cx + major_r * ca, cz + major_r * sa
        # Local cross-section: radial (ca, 0, sa) and depth (0, 1, 0).
        ring_pts = []
        ring_nrm = []
        for j in range(3):
            b = tau * j / 3.0
            cb, sb = cos(b), sin(b)
            n = (ca * cb, sb, sa * cb)
            ring_pts.append((px + minor_r * n[0], cy + minor_r * n[1], pz + minor_r * n[2]))
            ring_nrm.append(n)
        rings.append((ring_pts, ring_nrm))
    for i in range(segs):
        i2 = (i + 1) % segs
        p0, n0 = rings[i]
        p1, n1 = rings[i2]
        for j in range(3):
            j2 = (j + 1) % 3
            # Flipping quad order to [p0[j], p0[j2], p1[j2], p1[j]] matches outward normals n0/n1.
            m.face(
                mat,
                [p0[j], p0[j2], p1[j2], p1[j]],
                uv=((i / segs, j / 3.0), (i / segs, (j + 1) / 3.0), ((i + 1) / segs, (j + 1) / 3.0), ((i + 1) / segs, j / 3.0)),
                normals=[n0[j], n0[j2], n1[j2], n1[j]],
            )


def _stud(m: ItemModel, mat: str, pos, normal, radius: float = 0.008, height: float = 0.0055):
    """Low-poly 4-sided raised rivet stud (4 tris) aligned with outward `normal`."""
    n = unit(normal)
    ref = (0.0, 0.0, 1.0) if abs(n[2]) < 0.9 else (1.0, 0.0, 0.0)
    u = unit(cross(ref, n))
    v = unit(cross(n, u))
    apex = add(pos, mul(n, height))
    base = [
        add(pos, mul(u, radius)),
        add(pos, mul(v, radius)),
        add(pos, mul(u, -radius)),
        add(pos, mul(v, -radius)),
    ]
    for i in range(4):
        j = (i + 1) % 4
        m.face(mat, [base[i], base[j], apex], uv=((0.2, 0.2), (0.8, 0.2), (0.5, 0.9)))


def _add_fuse_head(
    m: ItemModel,
    steel_mat: str,
    steel_dk_mat: str,
    ring_mat: str,
    latch_mat: str,
    neck_r: float,
    neck_z0: float,
    neck_z1: float,
    lever_spine,
    lever_w: float = 0.022,
    lever_t: float = 0.008,
    ring_center=(-0.052, -0.006, 0.194),
    ring_r: float = 0.019,
):
    """Shared grenade/capsule fuse collar, striker housing, curved spoon lever & pull ring."""
    _revolve(
        m, steel_mat,
        [(neck_r + 0.007, neck_z0), (neck_r, neck_z1)],
        n=8, smooth=True,
    )
    box_z = neck_z1 + 0.010
    _open_box(m, steel_mat, (0.002, 0.0, box_z), (0.050, 0.034, 0.022), skip_caps=False)
    m.box(latch_mat, (-0.017, -0.019, box_z - 0.008), (0.022, 0.009, 0.026))
    _curved_ribbon(m, steel_mat, lever_spine, half_w=lever_w * 0.5, thick=lever_t, cap_ends=True)

    # Pin lug + low-poly upright safety pull ring on the -X side.
    rc = ring_center
    m.beam(steel_dk_mat, (-0.020, -0.006, rc[2] + 0.006), (rc[0] + ring_r * 0.85, rc[1], rc[2] + 0.006), 0.008, 0.008)
    _pull_ring(m, ring_mat, rc, major_r=ring_r, minor_r=0.0044, segs=6)


# ---------------------------------------------------------------------------
# 1. Cluster Grenade
# ---------------------------------------------------------------------------

class _Slim:
    """Faces handed on with x and y scaled: the icons' capsules are taller than they are wide."""

    def __init__(self, m, k, tall):
        for verts, _ in m._groups.values():
            verts[:] = [((p[0] * k, p[1] * tall, p[2] * k), n, uv) for p, n, uv in verts]


def _slim(m, k, tall=1.12):
    _Slim(m, k, tall)
    return m


def cluster_grenade() -> ItemModel:
    m = ItemModel("cluster-grenade")
    body = m.mat("body", "#383a3e", metallic=0.68, roughness=0.54, kind="iron")
    body_dk = m.mat("body_dk", "#222428", metallic=0.52, roughness=0.68, kind="iron")
    panel = m.mat(
        "panel", "#a81c18", metallic=0.0, roughness=0.28,
        kind="emissive", glow=(0.14, 0.02, 0.01),
    )
    steel = m.mat("steel", "#8c989e", metallic=0.86, roughness=0.38, kind="metal")
    steel_dk = m.mat("steel_dk", "#565e54", metallic=0.72, roughness=0.48, kind="metal")
    ring_m = m.mat("ring", "#c28c50", metallic=0.86, roughness=0.34, kind="metal")

    # Dark charcoal ribbed ovoid core (z = 0.000 .. 0.168).
    n_core = 10
    _disk(m, body_dk, 0.044, 0.000, up=False, n=n_core)
    _revolve(
        m, body,
        [(0.044, 0.000), (0.068, 0.026), (0.079, 0.084), (0.068, 0.144), (0.044, 0.168)],
        n=n_core, smooth=True,
    )

    # 3 tiers x 5 columns = 15 chunky glowing crimson-red-orange pineapple segments
    # sitting proud over the dark charcoal core with crisp chamfered dark-charcoal grooves.
    rows = (
        (0.024, 0.060, 0.065, 0.076),
        (0.068, 0.106, 0.077, 0.077),
        (0.114, 0.148, 0.074, 0.062),
    )
    n_cols = 7
    da_base = (tau / n_cols) * 0.39
    da_top = (tau / n_cols) * 0.30
    bump = 0.011
    for z0, z1, r0, r1 in rows:
        zc0 = z0 + 0.0045
        zc1 = z1 - 0.0045
        for c in range(n_cols):
            th = tau * (c + 0.5) / n_cols
            a0, a1 = th - da_base, th + da_base
            b0, b1 = th - da_top, th + da_top

            q_base = [
                ((r0 - 0.002) * cos(a0), (r0 - 0.002) * sin(a0), z0),
                ((r0 - 0.002) * cos(a1), (r0 - 0.002) * sin(a1), z0),
                ((r1 - 0.002) * cos(a1), (r1 - 0.002) * sin(a1), z1),
                ((r1 - 0.002) * cos(a0), (r1 - 0.002) * sin(a0), z1),
            ]
            q_out = [
                ((r0 + bump) * cos(b0), (r0 + bump) * sin(b0), zc0),
                ((r0 + bump) * cos(b1), (r0 + bump) * sin(b1), zc0),
                ((r1 + bump) * cos(b1), (r1 + bump) * sin(b1), zc1),
                ((r1 + bump) * cos(b0), (r1 + bump) * sin(b0), zc1),
            ]
            m.face(panel, q_out, uv=((0.1, 0.1), (0.9, 0.1), (0.9, 0.9), (0.1, 0.9)))
            for i in range(4):
                j = (i + 1) % 4
                m.face(panel if i in (0, 2) else body_dk, [q_base[i], q_base[j], q_out[j], q_out[i]],
                       uv=((0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)))

    lever_spine = [
        (0.012, 0.0, 0.214),
        (0.052, 0.0, 0.204),
        (0.080, 0.0, 0.172),
        (0.094, 0.0, 0.120),
        (0.096, 0.0, 0.072),
    ]
    _add_fuse_head(
        m,
        steel_mat=steel,
        steel_dk_mat=steel_dk,
        ring_mat=ring_m,
        latch_mat=steel_dk,
        neck_r=0.032,
        neck_z0=0.164,
        neck_z1=0.194,
        lever_spine=lever_spine,
        lever_w=0.022,
        lever_t=0.008,
        ring_center=(-0.054, -0.006, 0.194),
        ring_r=0.019,
    )
    return m


# ---------------------------------------------------------------------------
# 2 & 3. Caged Glass Canister Capsules (Poison = cyan-blue, Slowdown = amber)
# ---------------------------------------------------------------------------

def _caged_canister(
    name: str,
    core_hex: str,
    core_glow,
    cap_hex: str,
    rib_hex: str,
    recess_hex: str,
    latch_hex: str,
) -> ItemModel:
    m = ItemModel(name)
    core = m.mat("core", core_hex, metallic=0.0, roughness=0.16, kind="glass", glow=core_glow)
    cap = m.mat("cap", cap_hex, metallic=0.84, roughness=0.38, kind="metal")
    rib = m.mat("rib", rib_hex, metallic=0.82, roughness=0.48, kind="metal")
    recess = m.mat("recess", recess_hex, metallic=0.45, roughness=0.68, kind="iron")
    latch = m.mat("latch", latch_hex, metallic=0.78, roughness=0.46, kind="metal")

    n = 10
    # Stepped chamfered bottom cap (z = 0.000 .. 0.035).
    _disk(m, recess, 0.068, 0.000, up=False, n=n)
    _revolve(
        m, cap,
        [(0.068, 0.000), (0.078, 0.012), (0.078, 0.026), (0.066, 0.035)],
        n=n, smooth=True,
    )

    # Glowing glass inner canister core (z = 0.034 .. 0.146).
    _revolve(
        m, core,
        [(0.063, 0.034), (0.063, 0.146)],
        n=n, smooth=True, v_span=(0.05, 0.95),
    )

    # Stepped upper cap shoulder & dome lid (z = 0.145 .. 0.178).
    _revolve(
        m, cap,
        [(0.066, 0.145), (0.076, 0.155), (0.072, 0.168), (0.048, 0.178)],
        n=n, smooth=True,
    )

    # 5 sturdy protective vertical cage ribs (wide glowing window facing -Y stays clear!).
    rib_angles_deg = (-40.0, 14.0, 56.0, 128.0, 206.0)
    for deg in rib_angles_deg:
        th = (deg - 90.0) * (pi / 180.0)
        rx = 0.068 * cos(th)
        ry = 0.068 * sin(th)
        _open_box(m, rib, (rx, ry, 0.090), (0.015, 0.013, 0.116), rot=(0.0, 0.0, th), skip_caps=True)

    lever_spine = [
        (0.010, 0.0, 0.222),
        (0.050, 0.0, 0.214),
        (0.076, 0.0, 0.184),
        (0.088, 0.0, 0.136),
        (0.088, 0.0, 0.088),
    ]
    _add_fuse_head(
        m,
        steel_mat=cap,
        steel_dk_mat=rib,
        ring_mat=cap,
        latch_mat=latch,
        neck_r=0.032,
        neck_z0=0.172,
        neck_z1=0.202,
        lever_spine=lever_spine,
        lever_w=0.022,
        lever_t=0.008,
        ring_center=(-0.052, -0.008, 0.200),
        ring_r=0.018,
    )
    return m


def poison_capsule() -> ItemModel:
    # Factorio icon: BRIGHT CYAN-BLUE glass core inside cool blue-steel cage.
    return _caged_canister(
        "poison-capsule",
        core_hex="#1ec8ff",
        core_glow=(0.08, 0.62, 0.85),
        cap_hex="#a8b4bc",
        rib_hex="#8a949c",
        recess_hex="#1e262c",
        latch_hex="#8d6d52",
    )


def slowdown_capsule() -> ItemModel:
    # Factorio icon: BRIGHT AMBER-YELLOW glass core inside warm weathered gunmetal/bronze-grey cage.
    return _caged_canister(
        "slowdown-capsule",
        core_hex="#f2b418",
        core_glow=(0.80, 0.48, 0.04),
        cap_hex="#b4a49c",
        rib_hex="#8c7a72",
        recess_hex="#261c1a",
        latch_hex="#844a38",
    )


# ---------------------------------------------------------------------------
# 4, 5, 6. Combat Robot Capsules (Defender, Distractor, Destroyer)
# ---------------------------------------------------------------------------

def _combat_capsule_base(
    m: ItemModel,
    body_hex: str,
    body_dk_hex: str,
    trim_hex: str,
    eye_hex: str,
    eye_glow,
):
    """Shared cylindrical combat capsule lower canister + riveted band + front eye lens."""
    body = m.mat("body", body_hex, metallic=0.72, roughness=0.46, kind="metal")
    body_dk = m.mat("body_dk", body_dk_hex, metallic=0.76, roughness=0.52, kind="iron")
    trim = m.mat("trim", trim_hex, metallic=0.88, roughness=0.34, kind="metal")
    eye = m.mat("eye", eye_hex, metallic=0.0, roughness=0.14, kind="glass", glow=eye_glow)

    n = 10
    _disk(m, body_dk, 0.068, 0.000, up=False, n=n)
    # Lower rim foot -> dark groove -> main canister -> upper collar rim.
    _revolve(
        m, trim,
        [(0.068, 0.000), (0.075, 0.012), (0.070, 0.026)],
        n=n, smooth=True,
    )
    _revolve(
        m, body_dk,
        [(0.070, 0.026), (0.067, 0.036)],
        n=n, smooth=False,
    )
    _revolve(
        m, body,
        [(0.067, 0.036), (0.072, 0.044), (0.072, 0.116), (0.075, 0.128)],
        n=n, smooth=True,
    )

    # Rivets along the canister waist band.
    for deg in (-58, 58, 122, 180, -122):
        th = (deg - 90.0) * (pi / 180.0)
        _stud(m, trim, (0.072 * cos(th), 0.072 * sin(th), 0.104), (cos(th), sin(th), 0.0), radius=0.0058, height=0.0042)

    # Front protruding eye bezel + glowing glass lens facing -Y.
    m.bevel_box(trim, (0.0, -0.070, 0.072), (0.062, 0.028, 0.068), bevel=0.006, top_mat=trim)
    m.cyl(body_dk, (0.0, -0.080, 0.064), (0.0, -0.092, 0.064), 0.024, n=8, caps=True, smooth=True)
    m.xf(origin=(0.0, -0.091, 0.064), rot=(pi * 0.5, 0.0, 0.0)).dome(
        eye, (0.0, 0.0, 0.0), rx=0.0185, ry=0.0185, rz=0.012, segs=8, rings=2, bottom=False, smooth=True
    )
    return body, body_dk, trim


def defender_capsule() -> ItemModel:
    m = ItemModel("defender-capsule")
    _body, body_dk, trim = _combat_capsule_base(
        m,
        body_hex="#bcb6aa",
        body_dk_hex="#726a5e",
        trim_hex="#d0ccc2",
        eye_hex="#28b8f8",
        eye_glow=(0.06, 0.24, 0.36),
    )
    dome_col = m.mat("dome", "#3b84c4", metallic=0.22, roughness=0.26, kind="painted")
    dome_hi = m.mat("dome_hi", "#5ea8e0", metallic=0.24, roughness=0.20, kind="painted")
    fin_mat = m.mat("fin", "#908a86", metallic=0.72, roughness=0.42, kind="metal")

    # Glossy steel-blue domed cap sitting cleanly on the canister rim (z = 0.128 .. 0.194).
    _revolve(
        m, dome_col,
        [(0.075, 0.128), (0.078, 0.140), (0.072, 0.160)],
        n=10, smooth=True,
    )
    _revolve(
        m, dome_hi,
        [(0.072, 0.160), (0.056, 0.180), (0.022, 0.193)],
        n=10, smooth=True,
    )
    _disk(m, dome_hi, 0.022, 0.193, up=True, n=10)

    # Tiny upright rear dorsal fin angled gently back (+Y).
    fin_pts = [
        (-0.008, 0.020, 0.176),
        (0.008, 0.020, 0.176),
        (0.008, 0.064, 0.160),
        (-0.008, 0.064, 0.160),
    ]
    fin_top = [
        (-0.005, 0.042, 0.218),
        (0.005, 0.042, 0.218),
        (0.005, 0.068, 0.212),
        (-0.005, 0.068, 0.212),
    ]
    m.face(fin_mat, fin_top, uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    m.face(fin_mat, fin_pts[::-1], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    for i in range(4):
        j = (i + 1) % 4
        m.face(fin_mat if i != 2 else body_dk, [fin_pts[i], fin_pts[j], fin_top[j], fin_top[i]],
               uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    _open_box(m, trim, (0.0, 0.042, 0.174), (0.020, 0.040, 0.008), skip_caps=False)
    return m


def distractor_capsule() -> ItemModel:
    m = ItemModel("distractor-capsule")
    _body, body_dk, trim = _combat_capsule_base(
        m,
        body_hex="#b8b2a2",
        body_dk_hex="#6e685a",
        trim_hex="#ccc8ba",
        eye_hex="#dce628",
        eye_glow=(0.28, 0.30, 0.03),
    )
    lime_dk = m.mat("lime_dk", "#88a828", metallic=0.14, roughness=0.42, kind="painted")
    lime_hi = m.mat("lime_hi", "#a6c440", metallic=0.14, roughness=0.36, kind="painted")
    vent_dk = m.mat("vent_dk", "#181c16", metallic=0.30, roughness=0.78, kind="iron")
    blade = m.mat("blade", "#9a7c60", metallic=0.80, roughness=0.40, kind="metal")

    # Lime-green / chartreuse studded truncated dome with dark radial fan well on top.
    _revolve(
        m, lime_dk,
        [(0.075, 0.128), (0.080, 0.140), (0.074, 0.158)],
        n=10, smooth=False,
    )
    _revolve(
        m, lime_hi,
        [(0.074, 0.158), (0.044, 0.186)],
        n=10, smooth=False,
    )
    # Recessed dark top well rim & floor.
    _revolve(
        m, vent_dk,
        [(0.044, 0.186), (0.036, 0.184), (0.034, 0.168)],
        n=8, smooth=False,
    )
    _disk(m, vent_dk, 0.034, 0.168, up=True, n=8)

    # Ring of pale metallic rivet studs around the chartreuse sloped shoulder.
    for i in range(6):
        th = tau * (i + 0.5) / 6.0
        _stud(m, trim, (0.075 * cos(th), 0.075 * sin(th), 0.149), (cos(th) * 0.85, sin(th) * 0.85, 0.52),
              radius=0.007, height=0.0055)
    for i in range(4):
        th2 = tau * (i + 0.25) / 4.0
        _stud(m, trim, (0.060 * cos(th2), 0.060 * sin(th2), 0.171), (cos(th2) * 0.65, sin(th2) * 0.65, 0.76),
              radius=0.0065, height=0.0052)

    # Radial fan hub & 6 angled vent blades inside the top circular well.
    m.cyl(blade, (0.0, 0.0, 0.168), (0.0, 0.0, 0.181), 0.009, n=6, caps=True)
    for i in range(6):
        th = tau * i / 6.0
        c, s = cos(th), sin(th)
        tx, ty = -s, c
        pts = [
            (0.008 * c - 0.004 * tx, 0.008 * s - 0.004 * ty, 0.178),
            (0.031 * c - 0.005 * tx, 0.031 * s - 0.005 * ty, 0.176),
            (0.031 * c + 0.005 * tx, 0.031 * s + 0.005 * ty, 0.172),
            (0.008 * c + 0.004 * tx, 0.008 * s + 0.004 * ty, 0.174),
        ]
        m.face(blade, pts, uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        pts_b = [(p[0], p[1], p[2] - 0.0025) for p in pts[::-1]]
        m.face(body_dk, pts_b, uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    return m


def destroyer_capsule() -> ItemModel:
    m = ItemModel("destroyer-capsule")
    _body, body_dk, trim = _combat_capsule_base(
        m,
        body_hex="#bcaea0",
        body_dk_hex="#74665a",
        trim_hex="#d0c6b8",
        eye_hex="#f06820",
        eye_glow=(0.34, 0.11, 0.02),
    )
    red_dk = m.mat("red_dk", "#a82820", metallic=0.14, roughness=0.40, kind="painted")
    red_hi = m.mat("red_hi", "#c83a2c", metallic=0.16, roughness=0.32, kind="painted")
    seam = m.mat("seam", "#1e1614", metallic=0.35, roughness=0.72, kind="iron")
    knob = m.mat("knob", "#dfd9c4", metallic=0.52, roughness=0.28, kind="metal")

    # Crimson-red segmented dome cap (z = 0.128 .. 0.192).
    _revolve(
        m, red_dk,
        [(0.075, 0.128), (0.078, 0.140), (0.072, 0.160)],
        n=10, smooth=True,
    )
    _revolve(
        m, red_hi,
        [(0.072, 0.160), (0.056, 0.180), (0.025, 0.192)],
        n=10, smooth=True,
    )

    # 4 dark quadrant seam strips hugging the crimson dome curvature.
    seam_prof = [(0.079, 0.138), (0.0735, 0.160), (0.057, 0.180), (0.027, 0.192)]
    for i in range(4):
        th = (i * 90.0) * (pi / 180.0)
        c, s = cos(th), sin(th)
        tx, ty = -s, c
        hw = 0.0044
        for k in range(len(seam_prof) - 1):
            r0, z0 = seam_prof[k]
            r1, z1 = seam_prof[k + 1]
            m.face(seam, [
                (r0 * c - hw * tx, r0 * s - hw * ty, z0),
                (r0 * c + hw * tx, r0 * s + hw * ty, z0),
                (r1 * c + hw * tx, r1 * s + hw * ty, z1),
                (r1 * c - hw * tx, r1 * s - hw * ty, z1),
            ])

    # Rivet studs dotted across the 4 crimson dome segments (4 lower + 4 upper).
    for i in range(4):
        th = (i * 90.0 + 30.0) * (pi / 180.0)
        _stud(m, trim, (0.0735 * cos(th), 0.0735 * sin(th), 0.153), (cos(th) * 0.90, sin(th) * 0.90, 0.42),
              radius=0.007, height=0.0055)
        th2 = (i * 90.0 + 60.0) * (pi / 180.0)
        _stud(m, trim, (0.058 * cos(th2), 0.058 * sin(th2), 0.176), (cos(th2) * 0.68, sin(th2) * 0.68, 0.73),
              radius=0.0065, height=0.0052)

    # Dark collar + pale cream-white spherical top knob.
    m.cyl(body_dk, (0.0, 0.0, 0.188), (0.0, 0.0, 0.197), 0.025, n=8, caps=False)
    m.dome(knob, (0.0, 0.0, 0.196), rx=0.021, ry=0.021, rz=0.017, segs=8, rings=2, bottom=False, smooth=True)
    return m


# ---------------------------------------------------------------------------
# Registry & CLI export
# ---------------------------------------------------------------------------

BUILDERS = {
    "cluster-grenade": cluster_grenade,
    "poison-capsule": lambda: _slim(poison_capsule(), 0.7),
    "slowdown-capsule": lambda: _slim(slowdown_capsule(), 0.7),
    "defender-capsule": lambda: _slim(defender_capsule(), 0.8),
    "distractor-capsule": lambda: _slim(distractor_capsule(), 0.76),
    "destroyer-capsule": lambda: _slim(destroyer_capsule(), 0.76),
}


def main() -> int:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    for name, fn in BUILDERS.items():
        model = fn()
        out_path = OUT_DIR / f"{name}.glb"
        st = model.save(out_path, strict_size=True)
        sx, sz, h = st["size"]
        kb = out_path.stat().st_size / 1024.0
        print(
            f"{name:20s} tris={st['tris']:3d} swatches={st['swatches']:2d} "
            f"mats={st['mats']} size={sx:.3f}x{sz:.3f}x{h:.3f} "
            f"y_min={st['y_min']:.4f} KB={kb:.1f}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
