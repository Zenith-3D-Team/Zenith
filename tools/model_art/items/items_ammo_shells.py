"""Wave 3 Foundry PBR 3D items: 7 ammo shells & energy rounds.

Builds Factorio 2.1 / Space Age ammo shells in Z-up tile coords via
item_forge.ItemModel and exports glTF 2.0 binaries to model-packs/foundry/items/.

Exports:
  - cannon-shell
  - explosive-cannon-shell
  - uranium-cannon-shell
  - explosive-uranium-cannon-shell
  - artillery-shell
  - tesla-ammo
  - railgun-ammo
"""
from __future__ import annotations

from math import cos, pi, radians, sin, sqrt, tau
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from item_forge import ItemModel, Z, add, mul, unit  # noqa: E402

REPO = HERE.parents[2]
OUT_DIR = REPO / "model-packs" / "foundry" / "items"


# ---------------------------------------------------------------------------
# Geometry helpers (winding follows right-hand outward rule: travel normal = (dz, -dr))
# ---------------------------------------------------------------------------

def _revolve_section(target, mat: str, pts, n: int = 12, smooth: bool = True, v_span=(0.0, 1.0)):
    """Revolve a 2D (r, z) polyline around +Z with clean outward normals."""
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
        seg_n.append((dz / ln, -dr / ln) if ln > 1e-12 else (1.0, 0.0))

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
            target.face(
                mat,
                [lo[s], lo[s2], hi[s2], hi[s]],
                uv=((u0, va), (u1, va), (u1, vb), (u0, vb)),
                normals=nrms,
            )


def _revolve_ogive(target, mat: str, pts, tip_z: float, n: int = 12):
    """Revolve an ogive profile ending cleanly at a single apex (0, 0, tip_z)."""
    full = list(pts) + [(0.0, tip_z)]
    k = len(full)
    ang = [tau * i / n for i in range(n)]
    ca = [cos(a) for a in ang]
    sa = [sin(a) for a in ang]

    seg_n = []
    for i in range(k - 1):
        dr = full[i + 1][0] - full[i][0]
        dz = full[i + 1][1] - full[i][1]
        ln = sqrt(dr * dr + dz * dz)
        seg_n.append((dz / ln, -dr / ln) if ln > 1e-12 else (1.0, 0.0))

    v_n = [seg_n[0]]
    for i in range(1, k - 1):
        nr = seg_n[i - 1][0] + seg_n[i][0]
        nz = seg_n[i - 1][1] + seg_n[i][1]
        ln = sqrt(nr * nr + nz * nz)
        v_n.append((nr / ln, nz / ln) if ln > 1e-9 else seg_n[i])
    v_n.append((0.0, 1.0))

    rings = [[(r * ca[s], r * sa[s], z) for s in range(n)] for r, z in pts]
    for i in range(len(pts) - 1):
        lo, hi = rings[i], rings[i + 1]
        va = i / (k - 1)
        vb = (i + 1) / (k - 1)
        nr0, nz0 = v_n[i]
        nr1, nz1 = v_n[i + 1]
        for s in range(n):
            s2 = (s + 1) % n
            u0, u1 = s / n, (s + 1) / n
            nrms = [
                unit((nr0 * ca[s], nr0 * sa[s], nz0)),
                unit((nr0 * ca[s2], nr0 * sa[s2], nz0)),
                unit((nr1 * ca[s2], nr1 * sa[s2], nz1)),
                unit((nr1 * ca[s], nr1 * sa[s], nz1)),
            ]
            target.face(
                mat,
                [lo[s], lo[s2], hi[s2], hi[s]],
                uv=((u0, va), (u1, va), (u1, vb), (u0, vb)),
                normals=nrms,
            )

    apex = (0.0, 0.0, tip_z)
    top_r = rings[-1]
    nr0, nz0 = v_n[-2]
    va = (len(pts) - 1) / (k - 1)
    for s in range(n):
        s2 = (s + 1) % n
        u0, u1 = s / n, (s + 1) / n
        n0 = unit((nr0 * ca[s], nr0 * sa[s], nz0))
        n1 = unit((nr0 * ca[s2], nr0 * sa[s2], nz0))
        n_tip = unit(add(add(n0, n1), (0.0, 0.0, 0.8)))
        target.face(
            mat,
            [top_r[s], top_r[s2], apex],
            uv=((u0, va), (u1, va), (0.5 * (u0 + u1), 1.0)),
            normals=[n0, n1, n_tip],
        )


def _disk(target, mat: str, r: float, z: float, up: bool = True, n: int = 12):
    ang = [tau * i / n for i in range(n)]
    pts = [(r * cos(a), r * sin(a), z) for a in ang]
    if not up:
        pts.reverse()
    nz = 1.0 if up else -1.0
    target.face(mat, pts, normals=[(0.0, 0.0, nz)] * n)


def _radial_pillars(target, mat: str, r_in: float, r_out: float, z0: float, z1: float, angles, half_ang: float):
    """Vertical wedge pillars between r_in and r_out (outer + 2 side faces; caps buried)."""
    for a in angles:
        t0, t1 = a - half_ang, a + half_ang
        c0, s0 = cos(t0), sin(t0)
        c1, s1 = cos(t1), sin(t1)
        lo_i0 = (r_in * c0, r_in * s0, z0)
        lo_o0 = (r_out * c0, r_out * s0, z0)
        lo_o1 = (r_out * c1, r_out * s1, z0)
        lo_i1 = (r_in * c1, r_in * s1, z0)
        hi_i0 = (r_in * c0, r_in * s0, z1)
        hi_o0 = (r_out * c0, r_out * s0, z1)
        hi_o1 = (r_out * c1, r_out * s1, z1)
        hi_i1 = (r_in * c1, r_in * s1, z1)
        # Outer face (+r)
        target.face(mat, [lo_o0, lo_o1, hi_o1, hi_o0], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        # Side face at t0 (-tangent)
        target.face(mat, [lo_i0, lo_o0, hi_o0, hi_i0], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        # Side face at t1 (+tangent)
        target.face(mat, [lo_o1, lo_i1, hi_i1, hi_o1], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _outward_box(target, mat: str, x_in: float, x_out: float, hy: float, z0: float, z1: float, side: float = 1.0):
    """Box protruding along +X (side=1) or -X (side=-1), omitting buried inner face."""
    xa, xb = (x_in, x_out) if side > 0 else (-x_out, -x_in)
    p = [
        (xa, -hy, z0), (xb, -hy, z0), (xb, hy, z0), (xa, hy, z0),
        (xa, -hy, z1), (xb, -hy, z1), (xb, hy, z1), (xa, hy, z1),
    ]
    faces = [
        (4, 5, 6, 7),  # top
        (3, 2, 1, 0),  # bottom
        (0, 1, 5, 4),  # -Y
        (2, 3, 7, 6),  # +Y
        (1, 2, 6, 5) if side > 0 else (3, 0, 4, 7),  # outer face
    ]
    for f in faces:
        target.face(mat, [p[i] for i in f], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


# ---------------------------------------------------------------------------
# Item Builders
# ---------------------------------------------------------------------------

def _cannon_shell(
    name: str,
    core_hex: str,
    core_glow,
    core_metallic: float,
    core_rough: float,
    core_kind: str,
    nose_hex: str,
    nose_band_hex: str,
    nose_metallic: float,
    nose_rough: float,
    nose_kind: str,
) -> ItemModel:
    m = ItemModel(name)
    root, m = m, _Slim(m, 0.63)
    casing = root.mat("casing", "#8a7648", metallic=0.80, roughness=0.38, kind="metal")
    casing_dk = root.mat("casing_dk", "#5a4f38", metallic=0.78, roughness=0.46, kind="metal")
    core = root.mat("core", core_hex, metallic=core_metallic, roughness=core_rough, kind=core_kind, glow=core_glow)
    nose = root.mat("nose", nose_hex, metallic=nose_metallic, roughness=nose_rough, kind=nose_kind)
    nose_band = root.mat("nose_band", nose_band_hex, metallic=nose_metallic, roughness=min(0.6, nose_rough + 0.06), kind=nose_kind)

    n = 12
    # Grounded base cap.
    _disk(m, casing_dk, 0.058, 0.000, up=False, n=n)
    # The icon's flange at the foot.
    _revolve_section(m, casing, [(0.064, 0.000), (0.082, 0.004), (0.082, 0.015), (0.056, 0.022)], n=n, smooth=False, v_span=(0.0, 0.4))
    # Stepped base extractor rim & groove.
    _revolve_section(
        m, casing_dk,
        [(0.058, 0.000), (0.064, 0.012), (0.052, 0.026)],
        n=n, smooth=False, v_span=(0.0, 0.35),
    )
    # Lower collar ring flanking the recessed core/windows.
    _revolve_section(
        m, casing,
        [(0.052, 0.026), (0.061, 0.036), (0.061, 0.056), (0.047, 0.056)],
        n=n, smooth=False, v_span=(0.25, 0.65),
    )
    # Recessed inner cylinder core (dark brass-olive or glowing neon-green uranium).
    _revolve_section(
        m, core,
        [(0.048, 0.055), (0.048, 0.148)],
        n=n, smooth=True, v_span=(0.1, 0.9),
    )
    # 4 vertical brass-olive cage pillars framing wide flat-facing side windows.
    _radial_pillars(
        m, casing,
        r_in=0.046, r_out=0.060,
        z0=0.055, z1=0.148,
        angles=(pi * 0.25, pi * 0.75, pi * 1.25, pi * 1.75),
        half_ang=0.22,
    )
    # Upper collar ring stepping neatly inward to the nose cone seat.
    _revolve_section(
        m, casing,
        [(0.047, 0.147), (0.061, 0.147), (0.061, 0.168), (0.051, 0.180)],
        n=n, smooth=False, v_span=(0.35, 0.85),
    )
    # Subtle lower crimp ring transitioning into the smooth ogive nose cone.
    _revolve_section(
        m, nose_band,
        [(0.051, 0.179), (0.049, 0.188)],
        n=n, smooth=True, v_span=(0.0, 0.2),
    )
    # Smooth pointed ogive nose cone.
    _revolve_ogive(
        m, nose,
        [(0.049, 0.188), (0.045, 0.214), (0.036, 0.242), (0.021, 0.268), (0.007, 0.285)],
        tip_z=0.299,
        n=n,
    )
    return root


class _Slim:
    """Faces handed on with x and y scaled, so a revolved shell gets the icon's slender shape."""

    def __init__(self, target, k):
        self.target, self.k = target, k

    def face(self, mat, pts, uv=None, normals=None, concave=False):
        k = self.k
        self.target.face(mat, [(p[0] * k, p[1] * k, p[2]) for p in pts], uv=uv,
                         normals=None if normals is None else [unit((q[0] / k, q[1] / k, q[2])) for q in normals],
                         concave=concave)


def cannon_shell() -> ItemModel:
    return _cannon_shell(
        "cannon-shell",
        core_hex="#6e6046",
        core_glow=None,
        core_metallic=0.76,
        core_rough=0.48,
        core_kind="metal",
        nose_hex="#8c7440",
        nose_band_hex="#c2a86c",
        nose_metallic=0.86,
        nose_rough=0.28,
        nose_kind="metal",
    )


def explosive_cannon_shell() -> ItemModel:
    return _cannon_shell(
        "explosive-cannon-shell",
        core_hex="#6e6046",
        core_glow=None,
        core_metallic=0.76,
        core_rough=0.48,
        core_kind="metal",
        nose_hex="#e8301c",
        nose_band_hex="#b8a070",
        nose_metallic=0.18,
        nose_rough=0.30,
        nose_kind="painted",
    )


def uranium_cannon_shell() -> ItemModel:
    return _cannon_shell(
        "uranium-cannon-shell",
        core_hex="#149c20",
        core_glow=(0.02, 0.28, 0.04),
        core_metallic=0.0,
        core_rough=0.20,
        core_kind="emissive",
        nose_hex="#8c7440",
        nose_band_hex="#c2a86c",
        nose_metallic=0.86,
        nose_rough=0.28,
        nose_kind="metal",
    )


def explosive_uranium_cannon_shell() -> ItemModel:
    return _cannon_shell(
        "explosive-uranium-cannon-shell",
        core_hex="#149c20",
        core_glow=(0.02, 0.28, 0.04),
        core_metallic=0.0,
        core_rough=0.20,
        core_kind="emissive",
        nose_hex="#e8301c",
        nose_band_hex="#b8a070",
        nose_metallic=0.18,
        nose_rough=0.30,
        nose_kind="painted",
    )


def artillery_shell() -> ItemModel:
    m = ItemModel("artillery-shell")
    copper = m.mat("copper", "#b0784e", metallic=0.86, roughness=0.30, kind="metal")
    copper_dk = m.mat("copper_dk", "#8a5a38", metallic=0.84, roughness=0.40, kind="metal")
    band = m.mat("band", "#4a453e", metallic=0.82, roughness=0.44, kind="metal")
    steel_nose = m.mat("steel_nose", "#d29468", metallic=0.88, roughness=0.26, kind="metal")
    cavity = m.mat("cavity", "#1d1a18", metallic=0.45, roughness=0.72, kind="iron")

    # Tilt shell diagonally upward like the Factorio icon (nose up-right/back, hollow base front-left).
    xf = m.xf(rot=(0.0, radians(76.0), radians(46.0)))
    n = 12

    # Hollow-looking stepped rear base recess facing -Z.
    _disk(xf, cavity, 0.028, 0.020, up=False, n=n)
    _revolve_section(
        xf, cavity,
        [(0.028, 0.020), (0.036, 0.009)],
        n=n, smooth=False, v_span=(0.1, 0.4),
    )
    _revolve_section(
        xf, copper_dk,
        [(0.036, 0.009), (0.047, 0.009), (0.047, 0.000), (0.062, 0.000)],
        n=n, smooth=False, v_span=(0.1, 0.6),
    )
    _revolve_section(
        xf, band,
        [(0.046, -0.001), (0.063, -0.001), (0.063, 0.018)],
        n=n, smooth=False, v_span=(0.2, 0.8),
    )
    # Chunky copper-brass cylindrical shell body.
    _revolve_section(
        xf, copper,
        [(0.062, 0.000), (0.063, 0.166), (0.059, 0.178)],
        n=n, smooth=True, v_span=(0.05, 0.95),
    )
    # Dark bronze/steel reinforcing collar ring near the forward waist.
    _revolve_section(
        xf, band,
        [(0.0625, 0.122), (0.0665, 0.122), (0.0665, 0.146), (0.0625, 0.146)],
        n=n, smooth=False, v_span=(0.2, 0.8),
    )
    # 4 raised dark reinforcing clamp lugs bridging the collar band.
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            ang = pi * 0.25 if (sx > 0 and sy > 0) else (
                pi * 0.75 if (sx < 0 and sy > 0) else (
                    pi * 1.25 if (sx < 0 and sy < 0) else pi * 1.75
                )
            )
            lxf = xf.xf(rot=(0.0, 0.0, ang))
            _outward_box(lxf, band, x_in=0.058, x_out=0.071, hy=0.011, z0=0.108, z1=0.158, side=1.0)
    # Dark steel pointed ogive nose cone.
    _revolve_ogive(
        xf, steel_nose,
        [(0.059, 0.176), (0.053, 0.210), (0.041, 0.242), (0.021, 0.270)],
        tip_z=0.286,
        n=n,
    )
    return m


def tesla_ammo() -> ItemModel:
    m = ItemModel("tesla-ammo")
    housing = m.mat("housing", "#9c9682", metallic=0.72, roughness=0.46, kind="metal")
    housing_dk = m.mat("housing_dk", "#666252", metallic=0.72, roughness=0.46, kind="metal")
    bore_rim = m.mat("bore_rim", "#524a44", metallic=0.66, roughness=0.56, kind="iron")
    bore = m.mat("bore", "#1a1e22", metallic=0.40, roughness=0.78, kind="iron")
    coil = m.mat("coil", "#34c8f0", metallic=0.0, roughness=0.18, kind="emissive", glow=(0.15, 0.55, 0.85))

    # Gently tilted upright drum so both the glowing cyan coil windows and top bore read clearly.
    xf = m.xf(rot=(radians(62.0), 0.0, radians(-40.0)))
    n = 12

    # Dark drum inside the rib cage; three cyan dashes show on its upper side.
    for a in (tau * 0.208, tau * 0.292, tau * 0.375):
        _radial_pillars(xf, coil, r_in=0.091, r_out=0.0945, z0=-0.022, z1=0.022, angles=(a,), half_ang=0.085)
    _revolve_section(
        xf, bore_rim,
        [(0.091, -0.031), (0.091, 0.031)],
        n=n, smooth=True, v_span=(0.1, 0.9),
    )
    # 12 ribbed pale grey-silver axial bars flush with the shoulder rim framing bright cyan windows.
    rib_angles = [tau * i / n for i in range(n)]
    _radial_pillars(
        xf, housing,
        r_in=0.089, r_out=0.101,
        z0=-0.032, z1=0.032,
        angles=rib_angles,
        half_ang=0.095,
    )
    # Left (-Z) chamfered shoulder & stepped flange leading into the bore.
    _revolve_section(
        xf, housing,
        [(0.074, -0.058), (0.101, -0.031), (0.089, -0.029)],
        n=n, smooth=False, v_span=(0.25, 0.85),
    )
    _revolve_section(
        xf, housing_dk,
        [(0.050, -0.070), (0.050, -0.060), (0.074, -0.058)],
        n=n, smooth=False, v_span=(0.15, 0.65),
    )
    _revolve_section(
        xf, bore_rim,
        [(0.033, -0.070), (0.050, -0.070)],
        n=n, smooth=False, v_span=(0.2, 0.8),
    )
    # Right (+Z) chamfered shoulder & stepped flange (exact mirror with outward winding).
    _revolve_section(
        xf, housing,
        [(0.089, 0.029), (0.101, 0.031), (0.074, 0.058)],
        n=n, smooth=False, v_span=(0.25, 0.85),
    )
    _revolve_section(
        xf, housing_dk,
        [(0.074, 0.058), (0.050, 0.060), (0.050, 0.070)],
        n=n, smooth=False, v_span=(0.15, 0.65),
    )
    _revolve_section(
        xf, bore_rim,
        [(0.050, 0.070), (0.033, 0.070)],
        n=n, smooth=False, v_span=(0.2, 0.8),
    )
    # Deep dark hollow concentric inner bore connecting both faces.
    _revolve_section(
        xf, bore,
        [(0.033, 0.070), (0.033, -0.070)],
        n=n, smooth=True, v_span=(0.1, 0.9),
    )
    return m


def railgun_ammo() -> ItemModel:
    root = ItemModel("railgun-ammo")
    m = _Slim(root, 0.64)
    gunmetal = root.mat("gunmetal", "#484f58", metallic=0.84, roughness=0.38, kind="metal")
    bezel = root.mat("bezel", "#2e333a", metallic=0.68, roughness=0.52, kind="iron")
    silver = root.mat("silver", "#98a0a8", metallic=0.88, roughness=0.30, kind="metal")
    nose_blue = root.mat("nose_blue", "#2082d8", metallic=0.36, roughness=0.22, kind="painted")
    nose_tip = root.mat("nose_tip", "#4ca8f0", metallic=0.32, roughness=0.20, kind="painted")
    slit = root.mat("slit", "#2a92f4", metallic=0.0, roughness=0.16, kind="emissive", glow=(0.05, 0.18, 0.36))

    n = 12
    # Grounded bottom cap.
    _disk(m, bezel, 0.049, 0.000, up=False, n=n)
    _revolve_section(m, silver, [(0.050, 0.000), (0.064, 0.003), (0.064, 0.014), (0.050, 0.018)], n=n, smooth=False, v_span=(0.1, 0.5))
    # Stepped silver-grey base ring.
    _revolve_section(
        m, silver,
        [(0.049, 0.000), (0.052, 0.017), (0.048, 0.024)],
        n=n, smooth=False, v_span=(0.15, 0.75),
    )
    # Dark gunmetal cylindrical sabot body.
    _revolve_section(
        m, gunmetal,
        [(0.048, 0.024), (0.049, 0.156)],
        n=n, smooth=True, v_span=(0.1, 0.9),
    )
    # Upper chamfered silver-grey shoulder lip framing the ogive.
    _revolve_section(
        m, silver,
        [(0.049, 0.156), (0.049, 0.168), (0.042, 0.177)],
        n=n, smooth=False, v_span=(0.25, 0.85),
    )
    # Tall sleek azure-blue pointed ogive nose cone.
    _revolve_section(
        m, nose_blue,
        [(0.042, 0.176), (0.042, 0.214), (0.036, 0.244), (0.028, 0.262)],
        n=n, smooth=True, v_span=(0.05, 0.65),
    )
    _revolve_ogive(
        m, nose_tip,
        [(0.028, 0.262), (0.018, 0.278), (0.008, 0.290)],
        tip_z=0.296,
        n=n,
    )
    # Opposite vertical glowing cyan-blue side slits/windows inside dark recessed bezels.
    for turn in (radians(-68.0), radians(112.0)):
        sx = root.xf(rot=(0.0, 0.0, turn))
        _outward_box(sx, bezel, x_in=0.036, x_out=0.043, hy=0.013, z0=0.038, z1=0.132)
        _outward_box(sx, slit, x_in=0.042, x_out=0.045, hy=0.008, z0=0.045, z1=0.125)
    return root


BUILDERS = {
    "cannon-shell": cannon_shell,
    "explosive-cannon-shell": explosive_cannon_shell,
    "uranium-cannon-shell": uranium_cannon_shell,
    "explosive-uranium-cannon-shell": explosive_uranium_cannon_shell,
    "artillery-shell": artillery_shell,
    "tesla-ammo": tesla_ammo,
    "railgun-ammo": railgun_ammo,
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
            f"{name:32s} tris={st['tris']:3d} swatches={st['swatches']:2d} "
            f"mats={st['mats']} size={sx:.3f}x{sz:.3f}x{h:.3f} "
            f"y_min={st['y_min']:.4f} KB={kb:.1f}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
