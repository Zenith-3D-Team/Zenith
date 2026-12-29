"""Wave 4 Foundry PBR 3D items: miniature bots & roboport (3 items).

Exports Factorio 2.1 robotics miniatures into `model-packs/foundry/items/<name>.glb`:
  - logistic-robot
  - construction-robot
  - roboport

Authoring coordinates are Z-up (+X east, +Y north, +Z up) with every item's
front facing -Y (Godot +Z, toward the preview camera, matching items_modules.py).
item_forge.py maps Z-up -> Godot Y-up (+X east, +Y up, -Z north), grounds y_min=0,
and centres XZ.
"""
from __future__ import annotations

from math import cos, pi, sin, tau
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from item_forge import ItemModel, O, Z, add, cross, dot, mul, sub, unit  # noqa: E402

REPO = HERE.parents[2]
OUT_DIR = REPO / "model-packs" / "foundry" / "items"


# ---------------------------------------------------------------------------
# Closed watertight geometry helpers (outward CCW winding)
# ---------------------------------------------------------------------------

def _tri_prism(target, mat: str, p0, p1, p2, h_vec) -> None:
    """Closed triangular prism extruded from triangle (p0, p1, p2) along `h_vec` (8 tris)."""
    n = cross(sub(p1, p0), sub(p2, p0))
    if dot(n, h_vec) < 0.0:
        p1, p2 = p2, p1
    b = [p0, p1, p2]
    t = [add(p, h_vec) for p in b]
    target.face(mat, [b[0], b[2], b[1]], uv=((0, 0), (1, 0), (0.5, 1)))
    target.face(mat, [t[0], t[1], t[2]], uv=((0, 0), (1, 0), (0.5, 1)))
    for i in range(3):
        j = (i + 1) % 3
        target.face(mat, [b[i], b[j], t[j], t[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _arc_band(
    target,
    mat: str,
    r_in: float,
    r_out: float,
    z0: float,
    z1: float,
    ang0: float,
    ang1: float,
    segs: int = 6,
    smooth: bool = True,
) -> None:
    """Closed extruded circular arc band in local XY spanning `ang0..ang1` and `z0..z1`."""
    if segs < 1 or r_out <= r_in or z1 <= z0 or ang1 <= ang0:
        return
    angs = [ang0 + (ang1 - ang0) * (i / segs) for i in range(segs + 1)]
    dirs = [(cos(a), sin(a), 0.0) for a in angs]
    lo_o = [(d[0] * r_out, d[1] * r_out, z0) for d in dirs]
    hi_o = [(d[0] * r_out, d[1] * r_out, z1) for d in dirs]
    lo_i = [(d[0] * r_in, d[1] * r_in, z0) for d in dirs]
    hi_i = [(d[0] * r_in, d[1] * r_in, z1) for d in dirs]

    for i in range(segs):
        j = i + 1
        u0, u1 = i / segs, j / segs
        no = [dirs[i], dirs[j], dirs[j], dirs[i]] if smooth else None
        ni = [mul(dirs[j], -1.0), mul(dirs[i], -1.0), mul(dirs[i], -1.0), mul(dirs[j], -1.0)] if smooth else None
        target.face(mat, [lo_o[i], lo_o[j], hi_o[j], hi_o[i]], uv=((u0, 0), (u1, 0), (u1, 1), (u0, 1)), normals=no)
        target.face(mat, [lo_i[j], lo_i[i], hi_i[i], hi_i[j]], uv=((u1, 0), (u0, 0), (u0, 1), (u1, 1)), normals=ni)
        target.face(mat, [hi_o[i], hi_o[j], hi_i[j], hi_i[i]], uv=((u0, 0), (u1, 0), (u1, 1), (u0, 1)), normals=[Z] * 4)
        target.face(mat, [lo_i[i], lo_i[j], lo_o[j], lo_o[i]], uv=((u0, 0), (u1, 0), (u1, 1), (u0, 1)), normals=[mul(Z, -1.0)] * 4)

    # Start & end caps (outward normals tangent to -ang0 / +ang1)
    n_start = (sin(ang0), -cos(ang0), 0.0)
    n_end = (-sin(ang1), cos(ang1), 0.0)
    target.face(mat, [lo_i[0], lo_o[0], hi_o[0], hi_i[0]], uv=((0, 0), (1, 0), (1, 1), (0, 1)), normals=[n_start] * 4)
    target.face(mat, [lo_o[-1], lo_i[-1], hi_i[-1], hi_o[-1]], uv=((0, 0), (1, 0), (1, 1), (0, 1)), normals=[n_end] * 4)


def _oct_xy(hx: float, hy: float, c: float):
    """Chamfered rectangular octagon (CCW in XY)."""
    return [
        (-hx + c, -hy), (hx - c, -hy),
        (hx, -hy + c), (hx, hy - c),
        (hx - c, hy), (-hx + c, hy),
        (-hx, hy - c), (-hx, -hy + c),
    ]


# ---------------------------------------------------------------------------
# 1. logistic-robot
# ---------------------------------------------------------------------------

def logistic_robot() -> ItemModel:
    m = ItemModel("logistic-robot")
    cream = m.mat("cream", "#c4bdb0", metallic=0.10, roughness=0.46, kind="painted")
    cream_lt = m.mat("cream_lt", "#d8d2c6", metallic=0.12, roughness=0.40, kind="painted")
    shade = m.mat("shade", "#8a8478", metallic=0.18, roughness=0.52, kind="painted")
    bronze = m.mat("bronze", "#9d8864", metallic=0.68, roughness=0.40, kind="metal")
    seam = m.mat("seam", "#242220", metallic=0.38, roughness=0.72, kind="iron")
    red = m.mat("red", "#a82420", metallic=0.10, roughness=0.40, kind="painted")
    red_dk = m.mat("red_dk", "#6c1614", metallic=0.22, roughness=0.54, kind="painted")
    ant = m.mat("ant", "#202226", metallic=0.75, roughness=0.46, kind="iron")
    tip = m.mat("tip", "#eeede8", metallic=0.05, roughness=0.34, kind="painted")
    amber = m.mat("amber", "#ffa832", metallic=0.0, roughness=0.20, kind="emissive", glow=(0.44, 0.22, 0.04))

    hc = (0.0, 0.010, 0.140)

    # 1. Rounded cream-grey dome hull core (upper cream dome + shaded lower belly bowl)
    m.sphere(shade, hc, 0.078, ry=0.078, rz=0.070, segs=10, rings=4, smooth=True)
    # Dark panel seam equator collar wrapping mid-belly (solid closed cylinder backed by dome)
    m.cyl(seam, (0.0, 0.010, 0.128), (0.0, 0.010, 0.146), 0.0805, n=8, caps=True)

    # 2. Iconic cream-white arched cross-ribs flanking dark panel seam channels over the dome
    # Fore-aft arch rib (runs along Y over +Z)
    _arc_band(
        m.xf(hc, rot=(pi * 0.5, 0.0, pi * 0.5)),
        cream_lt, r_in=0.064, r_out=0.087, z0=-0.014, z1=0.014,
        ang0=0.08 * pi, ang1=0.92 * pi, segs=4,
    )
    # Left-right arch rib (runs along X over +Z)
    _arc_band(
        m.xf(hc, rot=(pi * 0.5, 0.0, 0.0)),
        cream_lt, r_in=0.064, r_out=0.085, z0=-0.013, z1=0.013,
        ang0=0.08 * pi, ang1=0.92 * pi, segs=4,
    )
    # Central bronze-tan top hub cap where cross-ribs intersect
    m.cyl(bronze, (0.0, 0.010, 0.214), (0.0, 0.010, 0.232), 0.021, n=6, r2=0.017, caps=True)

    # 3. Shoulder thruster sockets flanking the hull left/right
    for sx in (-1.0, 1.0):
        m.cyl(shade, (sx * 0.068, 0.004, 0.130), (sx * 0.094, 0.004, 0.124), 0.026, n=6, caps=True, cap_mat=seam)
        # Swept upper cream strut flaring outward & downward
        m.beam(cream, (sx * 0.084, 0.000, 0.124), (sx * 0.120, -0.028, 0.056), 0.028, 0.024, up=Z)
        # Crimson-red swept thruster leg/foot touching ground z=0
        m.cyl(red, (sx * 0.118, -0.026, 0.062), (sx * 0.138, -0.044, 0.000), 0.019, n=6, r2=0.014, caps=True, cap_mat=red_dk)

    # 4. Prominent central stabilizer/rear thruster leg with single shared hip axle
    m.cyl(shade, (-0.032, 0.070, 0.118), (0.032, 0.070, 0.118), 0.015, n=6, caps=True)
    # Tapered cream upper central leg strut extending backward/downward (+Y)
    m.beam(cream, (0.0, 0.066, 0.122), (0.0, 0.110, 0.058), 0.036, 0.026, up=Z)
    # Bold crimson-red lower stabilizer thruster foot
    m.cyl(red, (0.0, 0.106, 0.064), (0.0, 0.132, 0.000), 0.022, n=6, r2=0.017, caps=True, cap_mat=red_dk)

    # 5. Subtle warm orange-amber belly light tucked flush under the front chin (-Y)
    m.cyl(seam, (0.0, -0.040, 0.100), (0.0, -0.056, 0.089), 0.022, n=5, caps=True)
    m.xf((0.0, -0.055, 0.089), rot=(pi * 0.68, 0.0, 0.0)).dome(
        amber, O, 0.016, ry=0.016, rz=0.011, segs=5, rings=1, bottom=True
    )

    # 6. Tiny dark top antenna rod with white tip (tilted outward on upper-left rear)
    m.cyl(ant, (-0.056, 0.024, 0.190), (-0.078, 0.028, 0.258), 0.0072, n=4, r2=0.0056, caps=True)
    m.cyl(tip, (-0.078, 0.028, 0.258), (-0.082, 0.029, 0.272), 0.0076, n=4, r2=0.0052, caps=True)

    return m


# ---------------------------------------------------------------------------
# 2. construction-robot
# ---------------------------------------------------------------------------

def construction_robot() -> ItemModel:
    m = ItemModel("construction-robot")
    cream = m.mat("cream", "#e8d4a8", metallic=0.08, roughness=0.48, kind="painted")
    cream_lt = m.mat("cream_lt", "#fcecc8", metallic=0.08, roughness=0.42, kind="painted")
    khaki = m.mat("khaki", "#b8a070", metallic=0.14, roughness=0.54, kind="painted")
    clip = m.mat("clip", "#b67e3e", metallic=0.48, roughness=0.46, kind="metal")
    shroud = m.mat("shroud", "#4a4b48", metallic=0.72, roughness=0.52, kind="iron")
    cavity = m.mat("cavity", "#1c1d1a", metallic=0.35, roughness=0.82, kind="iron")
    blade = m.mat("blade", "#8c887d", metallic=0.82, roughness=0.38, kind="metal")
    skirt = m.mat("skirt", "#56594e", metallic=0.66, roughness=0.58, kind="iron")
    claw = m.mat("claw", "#88847a", metallic=0.80, roughness=0.44, kind="metal")
    joint = m.mat("joint", "#484b47", metallic=0.76, roughness=0.52, kind="iron")

    # Tilted drone head frame: top turbine ring faces upward and forward (-Y)
    head_c = (0.0, 0.012, 0.142)
    hx = m.xf(origin=head_c, rot=(0.56, 0.0, 0.0))

    # 1. Large circular recessed turbine fan ring & inner dark cavity
    hx.ring(shroud, (0.0, 0.0, -0.026), (0.0, 0.0, 0.032), r_out=0.094, r_in=0.072, n=10)
    # Recessed dark floor disk backing the fan blades (closed cylinder below blades)
    hx.cyl(cavity, (0.0, 0.0, -0.028), (0.0, 0.0, -0.008), 0.074, n=10, caps=True)
    # Central turbine spinner hub boss
    hx.cyl(shroud, (0.0, 0.0, -0.009), (0.0, 0.0, 0.026), 0.029, n=6, r2=0.024, caps=True, cap_mat=joint)

    # 2. Eight bold angled metallic fan blades (wide rim profile matching icon turbine)
    n_blades = 8
    for i in range(n_blades):
        a = tau * i / n_blades
        ca, sa = cos(a), sin(a)
        tx, ty = -sa, ca
        p_in = (ca * 0.025, sa * 0.025, 0.008)
        p_out_a = (ca * 0.071 + tx * 0.019, sa * 0.071 + ty * 0.019, 0.002)
        p_out_b = (ca * 0.071 - tx * 0.019, sa * 0.071 - ty * 0.019, 0.016)
        _tri_prism(hx, blade, p_in, p_out_a, p_out_b, (tx * 0.004, ty * 0.004, -0.009))

    # 3. Chunky cream-tan / khaki C-shaped hull fairing wrapping rear & left cheek
    _arc_band(
        hx, cream, r_in=0.092, r_out=0.118, z0=-0.044, z1=0.046,
        ang0=0.45 * pi, ang1=1.48 * pi, segs=5,
    )
    # Side visor/antenna lug & rear counterweight hump on cream cowl
    hx.box(cream_lt, (-0.120, 0.010, 0.000), (0.028, 0.056, 0.054))
    hx.box(khaki, (-0.112, -0.048, -0.018), (0.034, 0.042, 0.022))
    # Two iconic warm ochre-brass mounting clips seated cleanly proud of cowl-to-drum seam
    hx.box(clip, (0.016, 0.096, 0.036), (0.036, 0.022, 0.022))
    hx.box(clip, (-0.002, -0.096, 0.032), (0.036, 0.022, 0.022))

    # 4. Weathered dark steel tiered lower thruster skirt beneath the drum
    m.cyl(shroud, (0.0, 0.026, 0.088), (0.0, 0.018, 0.132), 0.068, n=6, r2=0.078, caps=True)
    m.cyl(skirt, (0.0, 0.032, 0.048), (0.0, 0.026, 0.092), 0.054, n=6, r2=0.064, caps=True, cap_mat=joint)

    # 5. Twin curved steel front grabber claws reaching forward (-Y) and touching z=0
    for sx in (-1.0, 1.0):
        # Upper angled arm extending forward-downward directly out of lower skirt
        m.beam(claw, (sx * 0.042, 0.002, 0.064), (sx * 0.068, -0.066, 0.026), 0.018, 0.018, up=Z)
        # Articulated elbow knuckle
        m.box(joint, (sx * 0.068, -0.066, 0.026), (0.022, 0.022, 0.022))
        # Curved tapered steel pincer claw sweeping inward to grip items (grounded near z=0)
        m.cyl(claw, (sx * 0.068, -0.068, 0.022), (sx * 0.044, -0.128, 0.006), 0.013, n=4, r2=0.004, caps=True)

    return m


# ---------------------------------------------------------------------------
# 3. roboport
# ---------------------------------------------------------------------------

def roboport() -> ItemModel:
    m = ItemModel("roboport")
    steel_lt = m.mat("steel_lt", "#c0b8a8", metallic=0.45, roughness=0.38, kind="metal")
    steel_mid = m.mat("steel_mid", "#a89e8e", metallic=0.40, roughness=0.44, kind="metal")
    gunmetal = m.mat("gunmetal", "#787064", metallic=0.45, roughness=0.50, kind="iron")
    dark = m.mat("dark", "#4c4a48", metallic=0.68, roughness=0.60, kind="iron")
    seam = m.mat("seam", "#202428", metallic=0.42, roughness=0.78, kind="iron")
    rust_rim = m.mat("rust_rim", "#a87c58", metallic=0.68, roughness=0.54, kind="metal")
    iris_bg = m.mat("iris_bg", "#4e5258", metallic=0.72, roughness=0.48, kind="iron")
    iris_bl = m.mat("iris_bl", "#7a8088", metallic=0.82, roughness=0.40, kind="metal")
    slate = m.mat("slate", "#546876", metallic=0.66, roughness=0.50, kind="metal")
    strut = m.mat("strut", "#aab0b6", metallic=0.84, roughness=0.34, kind="metal")
    red_trim = m.mat("red_trim", "#b82820", metallic=0.14, roughness=0.46, kind="painted")
    beacon = m.mat("beacon", "#ff3c30", metallic=0.0, roughness=0.20, kind="emissive", glow=(0.48, 0.08, 0.05))

    # 1. Grounded chunky dark chamfered octagonal hangar base plinth
    m.prism(dark, _oct_xy(0.128, 0.128, 0.036), 0.000, 0.038, cap_mat=gunmetal)
    # 2. Main steel/gunmetal octagonal hangar superstructure
    m.prism(gunmetal, _oct_xy(0.120, 0.120, 0.038), 0.038, 0.150, cap_mat=steel_mid)
    # Subtle front hangar bay door apron
    m.box(dark, (0.0, -0.118, 0.068), (0.118, 0.016, 0.072))
    m.box(seam, (0.0, -0.125, 0.048), (0.084, 0.008, 0.038))

    # 3. Wide circular/rounded-octagon sunken top iris landing pad
    # Subtle weathered bronze-steel outer bezel base collar (below iris floor so pit stays open)
    m.cyl(rust_rim, (0.0, 0.0, 0.146), (0.0, 0.0, 0.160), 0.104, n=8, r2=0.101, caps=True)
    # Prominent raised circular steel landing pad rim
    m.ring(steel_lt, (0.0, 0.0, 0.150), (0.0, 0.0, 0.186), r_out=0.098, r_in=0.074, n=8)
    # Sunken dark iris pit floor (creates crisp inner ring seam around blades)
    m.cyl(iris_bg, (0.0, 0.0, 0.148), (0.0, 0.0, 0.162), 0.076, n=8, caps=True, cap_mat=seam)

    # 6 wide overlapping-look spiral iris shutter petals inside the sunken well
    n_iris = 6
    for i in range(n_iris):
        a0 = tau * i / n_iris
        a1 = a0 + tau * 0.150
        p_mid = (cos(a0 + 0.42) * 0.010, sin(a0 + 0.42) * 0.010, 0.163)
        p_a = (cos(a0) * 0.072, sin(a0) * 0.072, 0.163)
        p_b = (cos(a1) * 0.072, sin(a1) * 0.072, 0.163)
        _tri_prism(m, iris_bl, p_mid, p_a, p_b, (0.0, 0.0, 0.008))

    # 4. Four angled corner radar/antenna struts tipped with crimson-red warning beacons
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            # Angled slate-blue buttress housing bolted tightly onto each chamfered corner
            m.box(slate, (sx * 0.090, sy * 0.090, 0.148), (0.046, 0.046, 0.074))
            # Angled light-steel radar/antenna strut ending cleanly inside the crimson collar
            m.beam(
                strut,
                (sx * 0.094, sy * 0.094, 0.162),
                (sx * 0.130, sy * 0.130, 0.214),
                0.020, 0.020, up=Z,
            )
            # Crimson collar seated cleanly on strut end + glowing warning beacon dome/tip above
            m.cyl(red_trim, (sx * 0.128, sy * 0.128, 0.208), (sx * 0.134, sy * 0.134, 0.222), 0.015, n=4, caps=True)
            m.cyl(beacon, (sx * 0.134, sy * 0.134, 0.222), (sx * 0.135, sy * 0.135, 0.246), 0.016, r2=0.0, n=4, caps=True)

    return m


BUILDERS = {
    "logistic-robot": logistic_robot,
    "construction-robot": construction_robot,
    "roboport": roboport,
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
            f"{name:22s} tris={st['tris']:3d} swatches={st['swatches']:2d} "
            f"mats={st['mats']} size={sx:.3f}x{sz:.3f}x{h:.3f} "
            f"y_min={st['y_min']:.4f} KB={kb:.1f}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
