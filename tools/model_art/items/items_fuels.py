"""Wave 1 Foundry PBR 3D items: fuels & nuclear cells (8 items).

Builds:
  - solid-fuel
  - rocket-fuel
  - nuclear-fuel
  - uranium-235
  - uranium-238
  - uranium-fuel-cell
  - depleted-uranium-fuel-cell
  - fusion-power-cell

Pure Python + Pillow via `item_forge.py`. Run directly to export GLBs into
`model-packs/foundry/items/<name>.glb`.
"""
from __future__ import annotations

from math import cos, hypot, radians, sin, sqrt, tau
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent.parent
OUT_DIR = REPO / "model-packs" / "foundry" / "items"

if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from item_forge import ItemModel, unit  # noqa: E402


# ---------------------------------------------------------------------------
# Shared geometry helpers (watertight outward-wound revolved profiles)
# ---------------------------------------------------------------------------

def _revolve_z(target, profile_rz, seg_mats, n=12, smooth_segs=None):
    """Revolve an open `(r, z)` profile bottom->outside->top->well around local +Z.

    `seg_mats` has length `len(profile_rz) - 1`. Faces are wound CCW outward.
    """
    smooth_segs = set() if smooth_segs is None else set(smooth_segs)
    rings = []
    dirs = [(cos(tau * i / n), sin(tau * i / n)) for i in range(n)]
    for r, z in profile_rz:
        rings.append([(r * dx, r * dy, z) for dx, dy in dirs])

    for k in range(len(profile_rz) - 1):
        r0, z0 = profile_rz[k]
        r1, z1 = profile_rz[k + 1]
        dr, dz = r1 - r0, z1 - z0
        ln = hypot(dr, dz)
        if ln < 1e-9:
            continue
        mat = seg_mats[k]
        nr, nz = dz / ln, -dr / ln
        p0, p1 = rings[k], rings[k + 1]
        is_smooth = k in smooth_segs
        v0, v1 = k / max(1, len(profile_rz) - 1), (k + 1) / max(1, len(profile_rz) - 1)

        if r0 <= 1e-6:
            c0 = (0.0, 0.0, z0)
            nrm = (0.0, 0.0, -1.0 if nz < 0 else 1.0)
            for i in range(n):
                j = (i + 1) % n
                target.face(
                    mat,
                    [c0, p1[j], p1[i]],
                    uv=((0.5, 0.5), (0.5 + 0.45 * dirs[j][0], 0.5 + 0.45 * dirs[j][1]),
                        (0.5 + 0.45 * dirs[i][0], 0.5 + 0.45 * dirs[i][1])),
                    normals=[nrm, nrm, nrm],
                )
        elif r1 <= 1e-6:
            c1 = (0.0, 0.0, z1)
            nrm = (0.0, 0.0, -1.0 if nz < 0 else 1.0)
            for i in range(n):
                j = (i + 1) % n
                target.face(
                    mat,
                    [p0[i], p0[j], c1],
                    uv=((0.5 + 0.45 * dirs[i][0], 0.5 + 0.45 * dirs[i][1]),
                        (0.5 + 0.45 * dirs[j][0], 0.5 + 0.45 * dirs[j][1]), (0.5, 0.5)),
                    normals=[nrm, nrm, nrm],
                )
        else:
            for i in range(n):
                j = (i + 1) % n
                u0, u1 = i / n, (i + 1) / n
                if is_smooth:
                    ni = (nr * dirs[i][0], nr * dirs[i][1], nz)
                    nj = (nr * dirs[j][0], nr * dirs[j][1], nz)
                    nrms = [ni, nj, nj, ni]
                else:
                    nrms = None
                target.face(
                    mat,
                    [p0[i], p0[j], p1[j], p1[i]],
                    uv=((u0, v0), (u1, v0), (u1, v1), (u0, v1)),
                    normals=nrms,
                )


def _revolve_x(target, profile_xr, seg_mats, n=12, smooth_segs=None, z_offset=0.0):
    """Revolve an `(x, r)` profile from -X nozzle tip to +X rear cap around local X.

    Faces are wound CCW outward.
    """
    smooth_segs = set() if smooth_segs is None else set(smooth_segs)
    dirs = [(cos(tau * i / n), sin(tau * i / n)) for i in range(n)]
    rings = []
    for x, r in profile_xr:
        rings.append([(x, r * dy, z_offset + r * dz) for dy, dz in dirs])

    for k in range(len(profile_xr) - 1):
        x0, r0 = profile_xr[k]
        x1, r1 = profile_xr[k + 1]
        dx, dr = x1 - x0, r1 - r0
        ln = hypot(dx, dr)
        if ln < 1e-9:
            continue
        mat = seg_mats[k]
        nx, nr = -dr / ln, dx / ln
        p0, p1 = rings[k], rings[k + 1]
        is_smooth = k in smooth_segs
        v0, v1 = k / max(1, len(profile_xr) - 1), (k + 1) / max(1, len(profile_xr) - 1)

        if r0 <= 1e-6:
            c0 = (x0, 0.0, z_offset)
            nrm = (-1.0 if nx < 0 else 1.0, 0.0, 0.0)
            for i in range(n):
                j = (i + 1) % n
                target.face(
                    mat,
                    [c0, p1[j], p1[i]],
                    uv=((0.5, 0.5), (0.5 + 0.45 * dirs[j][0], 0.5 + 0.45 * dirs[j][1]),
                        (0.5 + 0.45 * dirs[i][0], 0.5 + 0.45 * dirs[i][1])),
                    normals=[nrm, nrm, nrm],
                )
        elif r1 <= 1e-6:
            c1 = (x1, 0.0, z_offset)
            nrm = (-1.0 if nx < 0 else 1.0, 0.0, 0.0)
            for i in range(n):
                j = (i + 1) % n
                target.face(
                    mat,
                    [p0[i], p0[j], c1],
                    uv=((0.5 + 0.45 * dirs[i][0], 0.5 + 0.45 * dirs[i][1]),
                        (0.5 + 0.45 * dirs[j][0], 0.5 + 0.45 * dirs[j][1]), (0.5, 0.5)),
                    normals=[nrm, nrm, nrm],
                )
        else:
            for i in range(n):
                j = (i + 1) % n
                u0, u1 = i / n, (i + 1) / n
                if is_smooth:
                    ni = (nx, nr * dirs[i][0], nr * dirs[i][1])
                    nj = (nx, nr * dirs[j][0], nr * dirs[j][1])
                    nrms = [ni, nj, nj, ni]
                else:
                    nrms = None
                target.face(
                    mat,
                    [p0[i], p0[j], p1[j], p1[i]],
                    uv=((u0, v0), (u1, v0), (u1, v1), (u0, v1)),
                    normals=nrms,
                )


def _stadium_pts(cx, half_straight, r, per_end=4):
    """CCW rounded stadium loop in XY plane centred at `(cx, 0)`."""
    pts = []
    # +X semicircle: -pi/2 -> +pi/2
    for i in range(per_end):
        a = -tau * 0.25 + tau * 0.5 * (i / (per_end - 1))
        pts.append((cx + half_straight + r * cos(a), r * sin(a)))
    # -X semicircle: +pi/2 -> 3*pi/2
    for i in range(per_end):
        a = tau * 0.25 + tau * 0.5 * (i / (per_end - 1))
        pts.append((cx - half_straight + r * cos(a), r * sin(a)))
    return pts


def _cyl_z(r_cyl, y, z_offset):
    return z_offset + sqrt(max(1e-8, r_cyl * r_cyl - y * y))


# ---------------------------------------------------------------------------
# Family builders
# ---------------------------------------------------------------------------

def _build_fuel_canister(name, barrel_hex, rim_hex, dark_hex, nozzle_hex, fuel_hex, fuel_glow):
    """Horizontal pressure canister with ribbed nozzle collar + recessed glowing fuel window."""
    m = ItemModel(name)
    m_barrel = m.mat("barrel", barrel_hex, metallic=0.80, roughness=0.40, kind="metal")
    m_rim = m.mat("rim", rim_hex, metallic=0.86, roughness=0.30, kind="metal")
    m_dark = m.mat("dark", dark_hex, metallic=0.62, roughness=0.58, kind="iron")
    m_nozzle = m.mat("nozzle", nozzle_hex, metallic=0.72, roughness=0.46, kind="metal")
    m_fuel = m.mat("fuel", fuel_hex, metallic=0.0, roughness=0.22, kind="emissive", glow=fuel_glow)

    xf = m.xf(rot=(0.0, 0.0, radians(48.0)))
    r_barrel = 0.058
    z_c = 0.066

    # Profile: (-X) nozzle tip -> stepped ribbed collar -> front flange -> barrel -> rear flange -> cap
    compact_profile = [
        (-0.162, 0.000),  # 0: nozzle tip center
        (-0.162, 0.022),  # 1: nozzle stub tip
        (-0.130, 0.028),  # 2: nozzle neck
        (-0.130, 0.056),  # 3: ribbed nozzle flange face
        (-0.104, 0.066),  # 4: front flange outer crown
        (-0.088, r_barrel),  # 5: barrel front join
        (0.088, r_barrel),   # 6: barrel rear join
        (0.104, 0.066),   # 7: rear flange crown
        (0.124, 0.054),   # 8: rear dark end flange
        (0.132, 0.032),   # 9: rear cap bevel
        (0.132, 0.000),   # 10: rear cap center
    ]
    compact_mats = [
        m_dark,    # 0->1 nozzle tip face
        m_nozzle,  # 1->2 nozzle stub
        m_dark,    # 2->3 nozzle rib step
        m_dark,    # 3->4 front ribbed collar
        m_rim,     # 4->5 front steel flange bevel
        m_barrel,  # 5->6 main barrel
        m_rim,     # 6->7 rear steel flange bevel
        m_dark,    # 7->8 rear dark flange
        m_nozzle,  # 8->9 rear bevel cap
        m_dark,    # 9->10 rear cap center
    ]
    _revolve_x(xf, compact_profile, compact_mats, n=12, smooth_segs={1, 3, 5, 7, 8}, z_offset=z_c)

    # Recessed oval/stadium fuel window along upper side (shifted slightly toward rear closed cap like Factorio icon)
    wx_c = 0.012
    outer_xy = _stadium_pts(wx_c, 0.040, 0.041, per_end=4)
    inner_xy = _stadium_pts(wx_c, 0.036, 0.032, per_end=4)
    nw = len(outer_xy)

    base_o = [(x, y, _cyl_z(r_barrel, y, z_c) - 0.005) for x, y in outer_xy]
    top_o = [(x, y, _cyl_z(r_barrel, y, z_c) + 0.0095) for x, y in outer_xy]
    top_i = [(x, y, _cyl_z(r_barrel, y, z_c) + 0.0095) for x, y in inner_xy]
    core_i = [(x, y, _cyl_z(r_barrel, y, z_c) + 0.0032) for x, y in inner_xy]

    for i in range(nw):
        j = (i + 1) % nw
        u0, u1 = i / nw, (i + 1) / nw
        # Outer bezel wall
        xf.face(m_dark, [base_o[i], base_o[j], top_o[j], top_o[i]], uv=((u0, 0), (u1, 0), (u1, 1), (u0, 1)))
        # Top bezel rim
        xf.face(m_rim, [top_o[i], top_o[j], top_i[j], top_i[i]], uv=((u0, 0), (u1, 0), (u1, 1), (u0, 1)))
        # Recessed inner bezel wall
        xf.face(m_dark, [top_i[i], top_i[j], core_i[j], core_i[i]], uv=((u0, 0), (u1, 0), (u1, 1), (u0, 1)))

    # Glowing curved fuel core built as 3 longitudinal strips so chords clear the barrel cylinder everywhere
    for k in range(3):
        a, b, c, d = k, k + 1, 6 - k, 7 - k
        pts = [core_i[a], core_i[b], core_i[c], core_i[d]]
        nrms = [unit((0.0, inner_xy[idx][1] / r_barrel, 1.0)) for idx in (a, b, c, d)]
        xf.face(m_fuel, pts, uv=((0, k / 3.0), (0, (k + 1) / 3.0), (1, (k + 1) / 3.0), (1, k / 3.0)), normals=nrms)
    # Black valve block and two silver knobs at the nozzle end, as in the icon.
    xf.bevel_box(m_dark, (-0.142, 0.0, z_c), (0.026, 0.066, 0.062), bevel=0.005)
    for sy in (-1.0, 1.0):
        xf.cyl(m_rim, (-0.142, 0.030 * sy, z_c + 0.012), (-0.142, 0.052 * sy, z_c + 0.012), 0.012, n=6)
    return m


def _build_uranium_ore(name, main_hex, hi_hex, dark_hex, metallic=0.0, rough=0.88, kind="rock", glow=None, hi_glow=None, dark_glow=None):
    """Faceted irregular crystalline uranium ore chunk with smaller side spur."""
    m = ItemModel(name)
    m_main = m.mat("main", main_hex, metallic=metallic, roughness=rough, kind=kind, glow=glow)
    m_hi = m.mat("hi", hi_hex, metallic=metallic, roughness=max(0.18, rough - 0.08), kind=kind, glow=hi_glow)
    m_dark = m.mat("dark", dark_hex, metallic=metallic, roughness=min(0.96, rough + 0.06), kind=kind, glow=dark_glow)

    # One fat six-sided lump with a flat, tilted top, a tight shoulder on the right and a low chip.
    def lump(cx, cy, levels, turn, wob):
        n = len(wob)
        rings = [[(cx + rx * w * cos(turn + tau * i / n), cy + ry * w * sin(turn + tau * i / n), z)
                  for i, w in enumerate(wob)] for rx, ry, z in levels]
        mid = (cx, cy, levels[-1][2] * 0.45)

        def out(p):  # half-smooth normals round the facets off
            return unit((p[0] - mid[0], p[1] - mid[1], (p[2] - mid[2]) * 1.3))

        def tri(mat, pts):
            u = [pts[1][k] - pts[0][k] for k in range(3)]
            v = [pts[2][k] - pts[0][k] for k in range(3)]
            f = unit((u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0]))
            m.face(mat, pts, normals=[unit(tuple(a + b for a, b in zip(out(p), f))) for p in pts])

        for k, (lo, hi) in enumerate(zip(rings, rings[1:])):
            for i in range(n):
                j = (i + 1) % n
                mat = m_hi if k == len(rings) - 2 else (m_dark if k == 0 else m_main)
                tri(mat, [lo[i], lo[j], hi[j]])
                tri(mat, [lo[i], hi[j], hi[i]])
        top = rings[-1]
        peak = (cx - 0.010, cy, levels[-1][2] + 0.009)
        for i in range(n):
            tri(m_main, [top[i], top[(i + 1) % n], peak])

    lump(-0.022, 0.0, [(0.072, 0.066, 0.0), (0.104, 0.094, 0.030), (0.108, 0.098, 0.078), (0.098, 0.088, 0.120), (0.074, 0.066, 0.140)],
         0.35, (1.0, 0.95, 1.03, 0.98, 1.02, 0.95, 1.01, 0.97, 1.0))
    lump(0.082, 0.010, [(0.038, 0.045, 0.0), (0.056, 0.064, 0.030), (0.048, 0.056, 0.080), (0.028, 0.034, 0.104)],
         0.1, (1.0, 0.9, 1.08, 0.92, 1.05, 0.95))
    lump(0.030, -0.082, [(0.030, 0.022, 0.0), (0.044, 0.030, 0.018), (0.030, 0.022, 0.044)],
         0.8, (1.0, 0.9, 1.1, 0.95, 1.0))
    return m


def _build_fuel_cell(name, core_hex, rim_hex, steel_dark_hex, core_kind="emissive", core_rough=0.24, core_metal=0.0, core_glow=None, rim_kind="metal", rim_metal=0.84, rim_rough=0.34):
    """Standing flanged cylindrical fuel cell (~0.18 dia x 0.18 tall) with recessed glowing or spent core."""
    m = ItemModel(name)
    m_core = m.mat("core", core_hex, metallic=core_metal, roughness=core_rough, kind=core_kind, glow=core_glow)
    m_rim = m.mat("rim", rim_hex, metallic=rim_metal, roughness=rim_rough, kind=rim_kind)
    m_dark = m.mat("steel_dark", steel_dark_hex, metallic=max(0.45, rim_metal - 0.10), roughness=min(0.75, rim_rough + 0.14), kind=rim_kind)

    # Profile: bottom center -> base flange -> core waist -> top flange -> recessed inner well -> top core disk
    profile = [
        (0.000, 0.000),  # 0: bottom center
        (0.082, 0.000),  # 1: bottom flat edge
        (0.092, 0.010),  # 2: lower rim bevel
        (0.092, 0.032),  # 3: lower rim outer wall
        (0.073, 0.038),  # 4: lower flange top shoulder
        (0.073, 0.142),  # 5: core cylinder wall
        (0.092, 0.148),  # 6: upper flange under shoulder
        (0.092, 0.172),  # 7: upper rim outer wall
        (0.084, 0.180),  # 8: upper rim outer top bevel
        (0.068, 0.180),  # 9: upper rim flat lip inner edge
        (0.066, 0.156),  # 10: inner rim wall into top core well
        (0.000, 0.156),  # 11: recessed top core disk center
    ]
    seg_mats = [
        m_dark,  # 0->1 bottom base
        m_dark,  # 1->2 lower bevel
        m_rim,   # 2->3 lower flange outer ring
        m_dark,  # 3->4 lower shoulder
        m_core,  # 4->5 core cylinder waist
        m_dark,  # 5->6 upper under-shoulder
        m_rim,   # 6->7 upper flange outer ring
        m_rim,   # 7->8 upper rim bevel
        m_rim,   # 8->9 upper rim flat ring
        m_dark,  # 9->10 inner recessed rim wall
        m_core,  # 10->11 recessed top core disk
    ]
    # 9 quads/band * 12*2 + 2*12 caps = 216 + 24 = 240 tris
    _revolve_z(m, profile, seg_mats, n=12, smooth_segs={2, 4, 6, 7, 9})
    return m


# ---------------------------------------------------------------------------
# Item builders
# ---------------------------------------------------------------------------

def solid_fuel():
    """Plain dark matte grey cube with soft edges, turned a third as in Factorio's icon."""
    m = ItemModel("solid-fuel")
    body = m.mat("body", "#565656", metallic=0.0, roughness=0.88, kind="concrete")
    top = m.mat("top", "#7a7a7a", metallic=0.0, roughness=0.80, kind="concrete")
    m.bevel_box(body, (0.0, 0.0, 0.083), (0.165, 0.165, 0.166), bevel=0.012, rot=(0.0, 0.0, radians(28.0)), top_mat=top)
    return m


def rocket_fuel():
    """Metallic steel cylindrical canister with ribbed nozzle collar + amber-orange glowing fuel window."""
    return _build_fuel_canister(
        "rocket-fuel",
        barrel_hex="#6f6d68",
        rim_hex="#a9a59c",
        dark_hex="#23221f",
        nozzle_hex="#4a4741",
        fuel_hex="#e88200",
        fuel_glow=(0.30, 0.10, 0.0),
    )


def nuclear_fuel():
    """Sleek steel cylindrical canister matching rocket-fuel with vivid radioactive-green glowing window."""
    return _build_fuel_canister(
        "nuclear-fuel",
        barrel_hex="#666c66",
        rim_hex="#9ea59b",
        dark_hex="#252924",
        nozzle_hex="#525a50",
        fuel_hex="#32c818",
        fuel_glow=(0.08, 0.30, 0.02),
    )


def uranium_235():
    """Faceted irregular glowing bright lime-green crystalline ore chunk with smaller side spur."""
    return _build_uranium_ore(
        "uranium-235",
        main_hex="#3a8a2a",
        hi_hex="#86bc62",
        dark_hex="#2a6420",
        metallic=0.0,
        rough=0.30,
        kind="crystal",
        glow=(0.02, 0.07, 0.01),
        hi_glow=(0.06, 0.13, 0.03),
        dark_glow=(0.02, 0.08, 0.01),
    )


def uranium_238():
    """Faceted ore chunk matching uranium-235 silhouette in muted matte forest-olive-green (no glow)."""
    return _build_uranium_ore(
        "uranium-238",
        main_hex="#2e5c2c",
        hi_hex="#417a3a",
        dark_hex="#1d3c1d",
        metallic=0.0,
        rough=0.90,
        kind="rock",
        glow=None,
        hi_glow=None,
    )


def uranium_fuel_cell():
    """Standing flanged steel cylindrical fuel cell with bright glowing lime-green core."""
    return _build_fuel_cell(
        "uranium-fuel-cell",
        core_hex="#2bb01c",
        rim_hex="#c4cac2",
        steel_dark_hex="#445242",
        core_kind="emissive",
        core_rough=0.25,
        core_metal=0.0,
        core_glow=(0.05, 0.20, 0.02),
        rim_kind="metal",
        rim_metal=0.84,
        rim_rough=0.34,
    )


def depleted_uranium_fuel_cell():
    """Standing flanged tarnished steel fuel cell with dull dark spent olive-charcoal core (no glow)."""
    return _build_fuel_cell(
        "depleted-uranium-fuel-cell",
        core_hex="#1b3a1a",
        rim_hex="#a6aaa2",
        steel_dark_hex="#313830",
        core_kind="concrete",
        core_rough=0.92,
        core_metal=0.0,
        core_glow=None,
        rim_kind="iron",
        rim_metal=0.58,
        rim_rough=0.56,
    )


def fusion_power_cell():
    """Standing flanged dark gunmetal cylindrical cell with bright sky-cyan glowing core."""
    return _build_fuel_cell(
        "fusion-power-cell",
        core_hex="#2496c0",
        rim_hex="#aab8c0",
        steel_dark_hex="#25363d",
        core_kind="emissive",
        core_rough=0.20,
        core_metal=0.0,
        core_glow=(0.03, 0.13, 0.22),
        rim_kind="metal",
        rim_metal=0.85,
        rim_rough=0.34,
    )


BUILDERS = {
    "solid-fuel": solid_fuel,
    "rocket-fuel": rocket_fuel,
    "nuclear-fuel": nuclear_fuel,
    "uranium-235": uranium_235,
    "uranium-238": uranium_238,
    "uranium-fuel-cell": uranium_fuel_cell,
    "depleted-uranium-fuel-cell": depleted_uranium_fuel_cell,
    "fusion-power-cell": fusion_power_cell,
}


def main():
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    for name, fn in BUILDERS.items():
        model = fn()
        out_path = OUT_DIR / f"{name}.glb"
        st = model.save(out_path)
        sx, sz, h = st["size"]
        print(
            f"{name:28s} tris={st['tris']:3d}  mats={st['mats']}  "
            f"swatches={st['swatches']:2d}  size={sx:.3f}x{sz:.3f}x{h:.3f}  "
            f"y_min={st['y_min']:.4f}  -> {out_path}"
        )


if __name__ == "__main__":
    main()
