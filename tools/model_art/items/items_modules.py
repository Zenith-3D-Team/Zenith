"""Wave 1 Foundry 3D PBR builders for the 9 Factorio module items.

Exports:
  - speed-module, speed-module-2, speed-module-3
  - efficiency-module, efficiency-module-2, efficiency-module-3
  - productivity-module, productivity-module-2, productivity-module-3
"""
from __future__ import annotations

import math
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from item_forge import ItemModel, Z, add, cross, mul, sub, unit  # noqa: E402

REPO_ROOT = HERE.parents[2]
OUT_DIR = REPO_ROOT / "model-packs" / "foundry" / "items"

CRADLE_YAW = 0.55  # ~35.5 deg diagonal from front-left (-X, -Y) to back-right (+X, +Y)
CRADLE_OFFSET = (0.0, 0.026, 0.088)
BULB_XS = (-0.068, 0.0, 0.068)


def _wire(m: ItemModel, mat: str, pts, r: float, cap_start: bool = False) -> None:
    """Continuous mitered 4-sided wire through polyline `pts`."""
    n = len(pts)
    tans = []
    for i in range(n):
        if i == 0:
            tans.append(unit(sub(pts[1], pts[0])))
        elif i == n - 1:
            tans.append(unit(sub(pts[-1], pts[-2])))
        else:
            tans.append(unit(add(unit(sub(pts[i], pts[i - 1])), unit(sub(pts[i + 1], pts[i])))))

    rings = []
    for p, t in zip(pts, tans):
        u = (1.0, 0.0, 0.0)
        v = unit(cross(t, u))
        u = unit(cross(v, t))
        rings.append([
            add(p, add(mul(u, -r), mul(v, -r))),
            add(p, add(mul(u, r), mul(v, -r))),
            add(p, add(mul(u, r), mul(v, r))),
            add(p, add(mul(u, -r), mul(v, r))),
        ])

    for k in range(n - 1):
        r0, r1 = rings[k], rings[k + 1]
        for i in range(4):
            j = (i + 1) % 4
            m.face(mat, [r0[i], r0[j], r1[j], r1[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    if cap_start:
        m.face(mat, rings[0][::-1], normals=[mul(tans[0], -1.0)] * 4)


def _hex_cap(m: ItemModel, mat: str, cx: float, cy: float, z: float, r: float) -> None:
    """Flat-topped hexagonal bolt head disc (4 tris, CCW around +Z)."""
    pts = [
        (cx + r * math.cos(math.tau * i / 6.0), cy + r * math.sin(math.tau * i / 6.0), z)
        for i in range(6)
    ]
    m.face(mat, pts, normals=[Z] * 6)


def _side_quads(m: ItemModel, mat: str, hx: float, hy: float, z0: float, z1: float) -> None:
    """Four vertical outer faces of a box (omits buried top/bottom caps)."""
    bot = [(-hx, -hy, z0), (hx, -hy, z0), (hx, hy, z0), (-hx, hy, z0)]
    top = [(-hx, -hy, z1), (hx, -hy, z1), (hx, hy, z1), (-hx, hy, z1)]
    for i in range(4):
        j = (i + 1) % 4
        m.face(mat, [bot[i], bot[j], top[j], top[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _open_top_box(target, mat: str, center, size) -> None:
    """Box omitting its buried bottom face (10 tris instead of 12)."""
    cx, cy, cz = center
    hx, hy, hz = size[0] * 0.5, size[1] * 0.5, size[2] * 0.5
    bot = [(cx - hx, cy - hy, cz - hz), (cx + hx, cy - hy, cz - hz),
           (cx + hx, cy + hy, cz - hz), (cx - hx, cy + hy, cz - hz)]
    top = [(cx - hx, cy - hy, cz + hz), (cx + hx, cy - hy, cz + hz),
           (cx + hx, cy + hy, cz + hz), (cx - hx, cy + hy, cz + hz)]
    target.face(mat, top, uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    for i in range(4):
        j = (i + 1) % 4
        target.face(mat, [bot[i], bot[j], top[j], top[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _build_module(
    name: str,
    tier: int,
    shell_top_hex: str,
    shell_side_hex: str,
    bulb_lit_hex: str,
    bulb_dim_hex: str,
    glow: tuple[float, float, float],
    wire_hexes: tuple[str, str, str],
) -> ItemModel:
    m = ItemModel(name)

    steel = m.mat("steel", "#7d8791", metallic=0.86, roughness=0.40, kind="metal")
    steel_dk = m.mat("steel_dk", "#3e464f", metallic=0.86, roughness=0.45, kind="metal")
    bolt = m.mat("bolt", "#a6afb8", metallic=0.90, roughness=0.32, kind="metal")
    recess = m.mat("recess", "#1c2025", metallic=0.55, roughness=0.66, kind="iron")

    shell_top = m.mat("shell_top", shell_top_hex, metallic=0.0, roughness=0.48, kind="painted")
    shell_side = m.mat("shell_side", shell_side_hex, metallic=0.0, roughness=0.52, kind="painted")

    bulb_lit = m.mat("bulb_lit", bulb_lit_hex, metallic=0.0, roughness=0.22, kind="emissive", glow=glow)
    bulb_dim = m.mat("bulb_dim", bulb_dim_hex, metallic=0.08, roughness=0.20, kind="glass")

    w_a = m.mat("wire_a", wire_hexes[0], metallic=0.0, roughness=0.54, kind="rubber")
    w_b = m.mat("wire_b", wire_hexes[1], metallic=0.0, roughness=0.54, kind="rubber")
    w_c = m.mat("wire_c", wire_hexes[2], metallic=0.0, roughness=0.54, kind="rubber")

    # 1. Brushed steel lower chassis / heat-sink base (z = 0.000 .. 0.044)
    m.bevel_box(steel_dk, (0.0, 0.0, 0.022), (0.240, 0.220, 0.044), bevel=0.006, top_mat=steel)

    # 2. Recessed dark gasket band between chassis and painted top shell
    _side_quads(m, recess, 0.116, 0.106, 0.042, 0.052)

    # 3. Painted chamfered upper housing shell (z = 0.050 .. 0.090)
    m.bevel_box(shell_side, (0.0, 0.0, 0.070), (0.240, 0.220, 0.040), bevel=0.012, top_mat=shell_top)

    # 4. Heavy steel corner bosses wrapping the lower/upper seam + top corner bolts
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            m.box(steel, (sx * 0.109, sy * 0.099, 0.029), (0.036, 0.036, 0.058))
            _hex_cap(m, bolt, sx * 0.093, sy * 0.083, 0.0912, 0.009)

    # 5. Recessed dark wiring slot on the front wall + 3 colour-coded wires clearing the bevel
    _open_top_box(m, recess, (0.0, -0.108, 0.045), (0.080, 0.008, 0.052))
    wire_specs = (
        (w_a, ((-0.024, -0.092, 0.090), (-0.028, -0.1165, 0.080), (-0.022, -0.1165, 0.022))),
        (w_b, ((0.0, -0.092, 0.090), (0.0, -0.1175, 0.081), (0.0, -0.1175, 0.022))),
        (w_c, ((0.024, -0.092, 0.090), (0.028, -0.1165, 0.080), (0.022, -0.1165, 0.022))),
    )
    for wmat, pts in wire_specs:
        _wire(m, wmat, pts, 0.0064, cap_start=True)

    # 6. Diagonal recessed cradle ridge holding 3 domed status bulbs
    xf = m.xf(origin=CRADLE_OFFSET, rot=(0.0, 0.0, CRADLE_YAW))
    xf.bevel_box(steel_dk, (0.0, 0.0, 0.009), (0.220, 0.092, 0.020), bevel=0.006, top_mat=steel)
    for i, bx in enumerate(BULB_XS):
        is_lit = i < tier
        bmat = bulb_lit if is_lit else bulb_dim
        xf.cyl(recess, (bx, 0.0, 0.018), (bx, 0.0, 0.028), 0.0345, n=8, caps=False)
        xf.dome(bmat, (bx, 0.0, 0.026), rx=0.0325, ry=0.0325, rz=0.034, segs=8, rings=3, bottom=False)

    # 7. Two cable ports on the front face, either side of the wires
    for px in (-0.074, 0.074):
        m.face(recess, [(px - 0.017, -0.1108, 0.010), (px + 0.017, -0.1108, 0.010),
                        (px + 0.017, -0.1108, 0.036), (px - 0.017, -0.1108, 0.036)], normals=[(0.0, -1.0, 0.0)] * 4)

    return m


BUILDERS = {
    "speed-module": lambda: _build_module(
        "speed-module", 1, "#3b6ea0", "#2d547c", "#74f2ff", "#16788e",
        (0.12, 0.36, 0.42), ("#df4a36", "#42c94c", "#f0ce3a"),
    ),
    "speed-module-2": lambda: _build_module(
        "speed-module-2", 2, "#427ab0", "#325e8a", "#7cf6ff", "#16788e",
        (0.13, 0.38, 0.44), ("#df4a36", "#42c94c", "#f0ce3a"),
    ),
    "speed-module-3": lambda: _build_module(
        "speed-module-3", 3, "#4b89c4", "#386898", "#88faff", "#16788e",
        (0.15, 0.40, 0.45), ("#df4a36", "#42c94c", "#f0ce3a"),
    ),
    "efficiency-module": lambda: _build_module(
        "efficiency-module", 1, "#5c8c38", "#3e6126", "#98ff50", "#24701e",
        (0.18, 0.40, 0.08), ("#df4a36", "#42c94c", "#f0ce3a"),
    ),
    "efficiency-module-2": lambda: _build_module(
        "efficiency-module-2", 2, "#659b3e", "#446b2a", "#a2ff5c", "#24701e",
        (0.20, 0.42, 0.08), ("#df4a36", "#42c94c", "#f0ce3a"),
    ),
    "efficiency-module-3": lambda: _build_module(
        "efficiency-module-3", 3, "#70ac45", "#4c762f", "#aeff6c", "#24701e",
        (0.22, 0.44, 0.09), ("#df4a36", "#42c94c", "#f0ce3a"),
    ),
    "productivity-module": lambda: _build_module(
        "productivity-module", 1, "#b84a2a", "#7c301c", "#ffcf42", "#8e2a12",
        (0.42, 0.26, 0.05), ("#df4a36", "#42c94c", "#f0ce3a"),
    ),
    "productivity-module-2": lambda: _build_module(
        "productivity-module-2", 2, "#c45330", "#87351f", "#ffd654", "#8e2a12",
        (0.44, 0.28, 0.05), ("#df4a36", "#42c94c", "#f0ce3a"),
    ),
    "productivity-module-3": lambda: _build_module(
        "productivity-module-3", 3, "#d05e38", "#933b23", "#ffde66", "#8e2a12",
        (0.45, 0.30, 0.06), ("#df4a36", "#42c94c", "#f0ce3a"),
    ),
}


def main() -> int:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    for name, fn in BUILDERS.items():
        model = fn()
        out_path = OUT_DIR / f"{name}.glb"
        st = model.save(out_path)
        sx, sz, h = st["size"]
        kb = out_path.stat().st_size / 1024.0
        print(
            f"{name:24s} tris={st['tris']:3d} swatches={st['swatches']:2d} "
            f"mats={st['mats']} size={sx:.3f}x{sz:.3f}x{h:.3f} KB={kb:.1f}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
