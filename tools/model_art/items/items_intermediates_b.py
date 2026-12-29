"""Wave 1 Foundry PBR item builders: intermediates batch B.

Builds:
  - iron-stick
  - repair-pack
  - satellite
  - wood
"""
from __future__ import annotations

import math
from math import cos, pi, radians, sin, tau
from pathlib import Path
import random
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from item_forge import ItemModel, O, X, Y, Z, add, cross, mul, rotate, sub, unit  # noqa: E402

OUT_DIR = HERE.parents[2] / "model-packs" / "foundry" / "items"


def _loft_profile(m, xf, profile, n=10, cap_start=None, cap_end=None, smooth=True):
    """Loft a closed watertight body of revolution along local X.

    `profile` is a list of (x, r, mat_name_of_following_segment).
    The last entry's material is unused for sides.
    """
    rings = []
    for x, r, _ in profile:
        pts = [(x, r * cos(tau * i / n), r * sin(tau * i / n)) for i in range(n)]
        rings.append(pts)

    for k in range(len(profile) - 1):
        x0, r0, mat = profile[k]
        x1, r1, _ = profile[k + 1]
        dx = x1 - x0
        dr = r0 - r1
        ln = max(1e-9, math.hypot(dx, dr))
        nx_c = dr / ln
        nr_c = dx / ln
        p0, p1 = rings[k], rings[k + 1]
        for i in range(n):
            j = (i + 1) % n
            t0, t1 = tau * i / n, tau * j / n
            if smooth:
                ni = (nx_c, nr_c * cos(t0), nr_c * sin(t0))
                nj = (nx_c, nr_c * cos(t1), nr_c * sin(t1))
                normals = [ni, nj, nj, ni]
            else:
                normals = None
            u0, u1 = i / n, (i + 1) / n
            xf.face(mat, [p0[i], p0[j], p1[j], p1[i]], uv=((u0, 0.0), (u1, 0.0), (u1, 1.0), (u0, 1.0)), normals=normals)

    if cap_start is not None:
        xf.face(cap_start, rings[0][::-1], normals=[(-1.0, 0.0, 0.0)] * n)
    if cap_end is not None:
        xf.face(cap_end, rings[-1], normals=[(1.0, 0.0, 0.0)] * n)


def _tri_strut(xf, mat, a, b, r):
    """Lightweight 3-sided strut tube (6 tris, no end caps) for tripod arms."""
    axis = sub(b, a)
    ln = math.sqrt(axis[0] ** 2 + axis[1] ** 2 + axis[2] ** 2)
    if ln < 1e-8:
        return
    w = mul(axis, 1.0 / ln)
    ref = Z if abs(w[2]) < 0.9 else Y
    u = unit(cross(ref, w))
    v = cross(w, u)
    dirs = [add(mul(u, cos(tau * i / 3)), mul(v, sin(tau * i / 3))) for i in range(3)]
    pa = [add(a, mul(d, r)) for d in dirs]
    pb = [add(b, mul(d, r)) for d in dirs]
    for i in range(3):
        j = (i + 1) % 3
        xf.face(mat, [pa[i], pa[j], pb[j], pb[i]], uv=((0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)))


def _disc_cap(xf, mat, x, r, n, normal_x):
    """Flat circular cap perpendicular to local X with planar radial UVs."""
    pts = []
    uvs = []
    for i in range(n):
        th = tau * i / n if normal_x > 0 else -tau * i / n
        cy, cz = cos(th), sin(th)
        pts.append((x, r * cy, r * cz))
        uvs.append((0.5 + 0.45 * cy, 0.5 + 0.45 * cz))
    xf.face(mat, pts, uv=uvs, normals=[(normal_x, 0.0, 0.0)] * n)


def build_iron_stick() -> ItemModel:
    """Sleek forged cylindrical iron rod with bevelled end-caps (~0.28 long)."""
    m = ItemModel("iron-stick")
    rod = m.mat("rod", "#8d9092", metallic=0.88, roughness=0.44, kind="metal")
    bevel = m.mat("bevel", "#b7b6b3", metallic=0.90, roughness=0.38, kind="metal")
    end = m.mat("end", "#555a5c", metallic=0.84, roughness=0.52, kind="metal")

    xf = m.xf(rot=(0.0, 0.0, radians(-60.0)))
    profile = [
        (-0.140, 0.0195, bevel),
        (-0.130, 0.0245, rod),
        (0.130, 0.0245, bevel),
        (0.140, 0.0195, bevel),
    ]
    _loft_profile(m, xf, profile, n=20, cap_start=end, cap_end=end, smooth=True)
    return m


def _c_jaw_pts(r, gap_half, throat_x, neck_half, neck_x):
    """11-vertex CCW concave C-shaped open wrench jaw facing -X."""
    return [
        (neck_x, -neck_half),
        (0.006, -r * 0.88),
        (-r * 0.55, -r * 0.88),
        (-r * 0.96, -r * 0.40),
        (-r * 0.78, -gap_half),
        (throat_x, -gap_half * 0.75),
        (throat_x, gap_half * 0.75),
        (-r * 0.78, gap_half),
        (-r * 0.96, r * 0.40),
        (-r * 0.55, r * 0.88),
        (0.006, r * 0.88),
    ]


def build_repair_pack() -> ItemModel:
    """Crossed double-C open-jaw steel wrench and yellow-handled flathead screwdriver."""
    m = ItemModel("repair-pack")
    steel = m.mat("steel", "#b4a99f", metallic=0.88, roughness=0.40, kind="metal")
    steel_edge = m.mat("steel_edge", "#dcd8d2", metallic=0.92, roughness=0.28, kind="metal")
    chrome = m.mat("chrome", "#d4dde6", metallic=0.95, roughness=0.20, kind="metal")
    amber = m.mat("amber", "#e2a218", metallic=0.04, roughness=0.36, kind="painted")
    amber_dark = m.mat("amber_dark", "#a66c10", metallic=0.04, roughness=0.48, kind="painted")
    grip = m.mat("grip", "#2a2b2d", metallic=0.0, roughness=0.84, kind="rubber")

    # 1. Double open-jaw steel spanner/wrench (NW to SE, z=0..0.015)
    wxf = m.xf(origin=(0.0, 0.0, 0.0), rot=(0.0, 0.0, radians(-36.0)))
    wxf.box(steel, (0.002, 0.0, 0.0075), (0.168, 0.025, 0.012), top_mat=steel_edge)
    wxf.box(steel_edge, (0.002, 0.0, 0.014), (0.132, 0.012, 0.002))

    # Larger NW jaw (angled ~14 deg off shaft like a real spanner)
    jaw_nw_pts = [add((-0.106, 0.003, 0.0), rotate((x, y, 0.0), (0.0, 0.0, radians(14.0))))
                  for x, y in _c_jaw_pts(r=0.044, gap_half=0.017, throat_x=-0.005, neck_half=0.013, neck_x=0.030)]
    wxf.prism(steel, [(p[0], p[1]) for p in jaw_nw_pts], 0.0, 0.015, cap_mat=steel_edge, concave=True)

    # Smaller SE jaw (mirrored to face +X, angled slightly)
    jaw_se_pts = [add((0.107, -0.002, 0.0), rotate((x, y, 0.0), (0.0, 0.0, pi + radians(14.0))))
                  for x, y in _c_jaw_pts(r=0.036, gap_half=0.0135, throat_x=-0.004, neck_half=0.012, neck_x=0.026)]
    wxf.prism(steel, [(p[0], p[1]) for p in jaw_se_pts], 0.0, 0.015, cap_mat=steel_edge, concave=True)

    # 2. Crossed yellow-handled flathead screwdriver (SW to NE, resting cleanly above wrench shaft)
    sxf = m.xf(origin=(-0.004, -0.002, 0.025), rot=(0.0, 0.0, radians(34.0)))

    # Sculpted amber handle + bolster collar (grounded bottom at z=0.025 - 0.025 = 0.0)
    handle_prof = [
        (-0.144, 0.012, amber),
        (-0.130, 0.023, amber),
        (-0.066, 0.025, amber_dark),
        (-0.052, 0.015, amber),
        (-0.037, 0.020, amber),
    ]
    _loft_profile(m, sxf, handle_prof, n=10, cap_start=amber, cap_end=amber_dark, smooth=True)

    # Dark rubber grip grooves nested symmetrically around the amber barrel
    for ang_deg in (40.0, 140.0, 220.0, 320.0):
        ang = radians(ang_deg)
        gy = 0.0235 * cos(ang)
        gz = 0.0235 * sin(ang)
        sxf.box(grip, (-0.098, gy, gz), (0.056, 0.0065, 0.008), rot=(ang, 0.0, 0.0))

    # Chrome bolster neck + cylindrical shaft (clears wrench shaft top 0.015 cleanly: 0.025 - 0.008 = 0.017)
    shaft_prof = [
        (-0.037, 0.012, chrome),
        (-0.027, 0.012, chrome),
        (-0.024, 0.008, chrome),
        (0.082, 0.008, chrome),
    ]
    _loft_profile(m, sxf, shaft_prof, n=8, cap_start=None, cap_end=None, smooth=True)

    # Flared flathead chisel tip (2 lofted rectangular segments -> 18 tris)
    sections = [
        (0.082, 0.0080, 0.0075),
        (0.118, 0.0195, 0.0046),
        (0.148, 0.0145, 0.0018),
    ]
    rings = []
    for sx, hy, hz in sections:
        rings.append([(sx, -hy, -hz), (sx, hy, -hz), (sx, hy, hz), (sx, -hy, hz)])
    for k in range(2):
        r0, r1 = rings[k], rings[k + 1]
        for i in range(4):
            j = (i + 1) % 4
            sxf.face(chrome, [r0[i], r0[j], r1[j], r1[i]], uv=((0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)))
    sxf.face(steel_edge, rings[-1], uv=((0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)))
    return m


def build_satellite() -> ItemModel:
    """Miniature orbital satellite with ribbed bus, parabolic dish, beacon, and 2 gridded solar wings."""
    m = ItemModel("satellite")
    bus_silver = m.mat("bus_silver", "#a2a6aa", metallic=0.88, roughness=0.38, kind="metal")
    bus_warm = m.mat("bus_warm", "#927c68", metallic=0.84, roughness=0.44, kind="metal")
    bus_dark = m.mat("bus_dark", "#484b4e", metallic=0.86, roughness=0.52, kind="metal")
    dish_white = m.mat("dish_white", "#e2e2e0", metallic=0.52, roughness=0.32, kind="metal")
    dish_back = m.mat("dish_back", "#8d9296", metallic=0.78, roughness=0.46, kind="metal")
    solar_blue = m.mat("solar_blue", "#2872cc", metallic=0.20, roughness=0.24, kind="glass")
    solar_grid = m.mat("solar_grid", "#ccd6e0", metallic=0.82, roughness=0.32, kind="metal")
    beacon = m.mat("beacon", "#ff2626", metallic=0.0, roughness=0.22, kind="emissive", glow=(1.0, 0.14, 0.12))

    # Diagonal spacecraft attitude matching Factorio icon
    sxf = m.xf(origin=(0.0, 0.0, 0.0), rot=(radians(6.0), radians(-12.0), radians(-34.0)))

    # 1. Ribbed cylindrical bus body (watertight profile along local X, 5 bands -> 108 tris)
    bus_prof = [
        (-0.114, 0.030, bus_dark),
        (-0.102, 0.044, bus_silver),
        (-0.048, 0.044, bus_dark),
        (-0.032, 0.033, bus_warm),
        (0.020, 0.046, bus_silver),
        (0.052, 0.023, bus_dark),
    ]
    _loft_profile(m, sxf, bus_prof, n=10, cap_start=bus_dark, cap_end=None, smooth=True)

    # 2. Flaring white-silver parabolic dish antenna (2-ring curved bowl + rim)
    nd = 10
    inner_pts = [(0.052, 0.014), (0.072, 0.045), (0.095, 0.068)]
    outer_pts = [(0.048, 0.020), (0.068, 0.049), (0.095, 0.072)]
    in_rings = [[(x, r * cos(tau * i / nd), r * sin(tau * i / nd)) for i in range(nd)] for x, r in inner_pts]
    out_rings = [[(x, r * cos(tau * i / nd), r * sin(tau * i / nd)) for i in range(nd)] for x, r in outer_pts]

    for k in range(2):
        for i in range(nd):
            j = (i + 1) % nd
            u0, u1 = i / nd, (i + 1) / nd
            # Inner dish faces inward/forward toward +X
            sxf.face(dish_white, [in_rings[k][j], in_rings[k][i], in_rings[k + 1][i], in_rings[k + 1][j]],
                     uv=((u0, 0.0), (u1, 0.0), (u1, 1.0), (u0, 1.0)))
            # Outer shell faces outward/backward toward -X
            sxf.face(dish_back, [out_rings[k][i], out_rings[k][j], out_rings[k + 1][j], out_rings[k + 1][i]],
                     uv=((u0, 0.0), (u1, 0.0), (u1, 1.0), (u0, 1.0)))
    for i in range(nd):
        j = (i + 1) % nd
        sxf.face(dish_white, [out_rings[-1][i], out_rings[-1][j], in_rings[-1][j], in_rings[-1][i]],
                 uv=((0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)))

    # 3. Tripod feed horn + glowing red beacon tip
    feed_base = (0.110, 0.0, 0.0)
    for i in range(3):
        ang = tau * i / 3.0 + pi / 6.0
        anchor = (0.082, 0.054 * cos(ang), 0.054 * sin(ang))
        _tri_strut(sxf, bus_dark, anchor, feed_base, 0.0042)

    sxf.cyl(dish_back, (0.104, 0.0, 0.0), (0.118, 0.0, 0.0), 0.011, r2=0.006, n=6, caps=True)
    # Tiny glowing red beacon octahedron (8 tris)
    bc = (0.124, 0.0, 0.0)
    br = 0.009
    verts_b = [
        (bc[0] + br, bc[1], bc[2]),
        (bc[0] - br, bc[1], bc[2]),
        (bc[0], bc[1] + br, bc[2]),
        (bc[0], bc[1] - br, bc[2]),
        (bc[0], bc[1], bc[2] + br),
        (bc[0], bc[1], bc[2] - br),
    ]
    for a, b, c in (
        (0, 2, 4), (0, 4, 3), (0, 3, 5), (0, 5, 2),
        (1, 4, 2), (1, 3, 4), (1, 5, 3), (1, 2, 5),
    ):
        sxf.face(beacon, [verts_b[a], verts_b[b], verts_b[c]], uv=((0.2, 0.2), (0.8, 0.2), (0.5, 0.8)))

    # 4. Two dark-blue gridded solar-panel wings on steel booms
    for side in (-1.0, 1.0):
        # Sturdy 3-sided steel boom extending firmly from bus into wing frame (0 extra tris)
        _tri_strut(sxf, solar_grid, (-0.006, side * 0.036, 0.004), (-0.006, side * 0.076, 0.004), 0.0078)
        wxf = sxf.xf(origin=(-0.006, side * 0.108, 0.004), rot=(radians(side * 16.0), 0.0, 0.0))
        # Silver backing frame
        pw, pl, pt = 0.092, 0.074, 0.007
        wxf.box(solar_grid, O, (pw, pl, pt))
        # Crisp blue cell field on top & bottom
        ix, iy = pw * 0.45, pl * 0.45
        for zf, flip in ((pt * 0.5 + 0.0007, False), (-pt * 0.5 - 0.0007, True)):
            quad = [(-ix, -iy, zf), (ix, -iy, zf), (ix, iy, zf), (-ix, iy, zf)]
            wxf.face(solar_blue, quad[::-1] if flip else quad, uv=((0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)))
            # Thin silver cell grid lines (1 spine along Y + 2 crossbars along X)
            zg = zf + (-0.0004 if flip else 0.0004)
            hw = 0.0028
            for xs in (0.0,):
                g = [(xs - hw, -iy, zg), (xs + hw, -iy, zg), (xs + hw, iy, zg), (xs - hw, iy, zg)]
                wxf.face(solar_grid, g[::-1] if flip else g, uv=((0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)))
            for ys in (-iy * 0.34, iy * 0.34):
                g = [(-ix, ys - hw, zg), (ix, ys - hw, zg), (ix, ys + hw, zg), (-ix, ys + hw, zg)]
                wxf.face(solar_grid, g[::-1] if flip else g, uv=((0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)))
    return m


def _wood_log(xf, mats, length, r, seed):
    """Bark log along local X: furrowed bark, a dark bark rim and a bright sawn face at each end."""
    bark, bark_dark, bark_light, end_outer, end_inner, end_core = mats
    rng = random.Random(seed)
    n = 9
    hx = length * 0.5
    rad = [r * (0.93 + 0.11 * (i % 2) + rng.uniform(-0.03, 0.03)) for i in range(n)]
    rings = []
    for x in (-hx, 0.0, hx):
        ring = []
        for i in range(n):
            th = tau * i / n
            rr = rad[i] * rng.uniform(0.96, 1.04)
            ring.append((x, rr * cos(th), rr * sin(th)))
        rings.append(ring)

    cycle = ((bark, bark_light, bark_dark), (bark_dark, bark, bark_light))
    for k in range(2):
        r0, r1 = rings[k], rings[k + 1]
        for i in range(n):
            j = (i + 1) % n
            xf.face(cycle[k][(i + seed) % 3], [r0[i], r0[j], r1[j], r1[i]],
                    uv=((i / n, k * 0.5), ((i + 1) / n, k * 0.5), ((i + 1) / n, (k + 1) * 0.5), (i / n, (k + 1) * 0.5)))

    xf.face(bark_dark, rings[0][::-1], normals=[(-1.0, 0.0, 0.0)] * n)
    xf.face(bark_dark, rings[-1], normals=[(1.0, 0.0, 0.0)] * n)
    for sx, nx in ((-hx, -1.0), (hx, 1.0)):
        _disc_cap(xf, end_outer, sx + nx * 0.0012, r * 0.82, 9, nx)
        _disc_cap(xf, end_inner, sx + nx * 0.0022, r * 0.54, 8, nx)
        _disc_cap(xf, end_core, sx + nx * 0.0032, r * 0.18, 6, nx)


def build_wood() -> ItemModel:
    """Three cut logs, two lying side by side and one on top, sawn faces to the front-left."""
    m = ItemModel("wood")
    bark = m.mat("bark", "#9a581a", metallic=0.0, roughness=0.82, kind="wood")
    bark_dark = m.mat("bark_dark", "#56290a", metallic=0.0, roughness=0.88, kind="wood")
    bark_light = m.mat("bark_light", "#d08c34", metallic=0.0, roughness=0.78, kind="wood")
    end_outer = m.mat("end_outer", "#ffae34", metallic=0.0, roughness=0.76, kind="painted")
    end_inner = m.mat("end_inner", "#ffd87c", metallic=0.0, roughness=0.74, kind="painted")
    end_core = m.mat("end_core", "#c8781e", metallic=0.0, roughness=0.80, kind="painted")
    mats = (bark, bark_dark, bark_light, end_outer, end_inner, end_core)

    root = m.xf(rot=(0.0, 0.0, radians(50.0)))
    r = 0.040
    _wood_log(root.xf(origin=(-0.016, -0.040, r), rot=(0.2, 0.0, radians(-2.0))), mats, 0.205, r, 11)
    _wood_log(root.xf(origin=(0.022, 0.040, r), rot=(-0.3, 0.0, radians(2.0))), mats, 0.215, r, 23)
    top_xf = root.xf(origin=(0.016, 0.000, r + 0.066), rot=(0.5, 0.0, radians(-5.0)))
    _wood_log(top_xf, mats, 0.200, 0.038, 37)

    # Sawn branch stub on the top log
    stub_xf = top_xf.xf(origin=(0.030, 0.004, 0.026), rot=(radians(-14.0), radians(8.0), 0.0))
    stub_xf.cyl(bark, (0.0, 0.0, 0.0), (0.0, 0.0, 0.028), 0.018, r2=0.015, n=8, caps=True, cap_mat=end_outer, smooth=False)
    stub_xf.cyl(end_inner, (0.0, 0.0, 0.028), (0.0, 0.0, 0.0292), 0.010, n=6, caps=True, cap_mat=end_inner, smooth=False)
    return m


BUILDERS = {
    "iron-stick": build_iron_stick,
    "repair-pack": build_repair_pack,
    "satellite": build_satellite,
    "wood": build_wood,
}


def main():
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    for name, fn in BUILDERS.items():
        model = fn()
        out = OUT_DIR / f"{name}.glb"
        st = model.save(out, strict_size=True)
        sx, sz, h = st["size"]
        print(
            f"{name:16s} tris={st['tris']:3d}  swatches={st['swatches']:2d}  "
            f"mats={st['mats']}  size={sx:.3f}x{sz:.3f}x{h:.3f}  y_min={st['y_min']:.4f}"
        )


if __name__ == "__main__":
    main()
