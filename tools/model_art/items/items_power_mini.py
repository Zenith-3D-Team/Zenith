"""Wave 5 Foundry PBR 3D items: miniature power entities (8 items).

Exports Factorio 2.1 power miniatures into `model-packs/foundry/items/<name>.glb`:
  - boiler
  - steam-engine
  - steam-turbine
  - solar-panel
  - accumulator
  - nuclear-reactor
  - heat-exchanger
  - heat-pipe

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

from item_forge import ItemModel, O, Z, add, cross, mul, rotate, unit  # noqa: E402

REPO = HERE.parents[2]
OUT_DIR = REPO / "model-packs" / "foundry" / "items"


# ---------------------------------------------------------------------------
# Compact geometry helpers (strict outward CCW winding, zero z-fighting)
# ---------------------------------------------------------------------------

def _stud(m: ItemModel, mat: str, center, normal, half: float, height: float) -> None:
    """Compact 4-sided pyramid rivet/bolt stud pointing along `normal` (4 tris)."""
    n = unit(normal)
    ref = Z if abs(n[2]) < 0.9 else (0.0, 1.0, 0.0)
    u = unit(cross(ref, n))
    v = cross(n, u)
    base = [
        add(center, add(mul(u, -half), mul(v, -half))),
        add(center, add(mul(u, half), mul(v, -half))),
        add(center, add(mul(u, half), mul(v, half))),
        add(center, add(mul(u, -half), mul(v, half))),
    ]
    apex = add(center, mul(n, height))
    for i in range(4):
        j = (i + 1) % 4
        m.face(mat, [base[i], base[j], apex], uv=((0.0, 0.0), (1.0, 0.0), (0.5, 1.0)))


def _spur_gear(target, mat: str, center, r_out: float, r_root: float, thick: float, teeth: int = 8, rot=O) -> None:
    """Compact closed star-fan spur gear with outward CCW winding (8*teeth tris)."""
    hz = thick * 0.5
    n = teeth * 2
    ring = []
    for i in range(n):
        a = tau * i / n
        r = r_out if (i % 2 == 0) else r_root
        ring.append((r * cos(a), r * sin(a)))
    lo = [add(center, rotate((x, y, -hz), rot)) for x, y in ring]
    hi = [add(center, rotate((x, y, hz), rot)) for x, y in ring]
    c_lo = add(center, rotate((0.0, 0.0, -hz), rot))
    c_hi = add(center, rotate((0.0, 0.0, hz), rot))
    wn = unit(rotate(Z, rot))
    wn_neg = mul(wn, -1.0)
    for i in range(n):
        j = (i + 1) % n
        target.face(mat, [lo[i], lo[j], hi[j], hi[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        target.face(mat, [c_hi, hi[i], hi[j]], uv=((0.5, 0.5), (0, 1), (1, 1)), normals=[wn] * 3)
        target.face(mat, [c_lo, lo[j], lo[i]], uv=((0.5, 0.5), (1, 0), (0, 0)), normals=[wn_neg] * 3)


def _disk(target, mat: str, center, r: float, normal=Z, n: int = 10) -> None:
    """Single oriented circular disc facing `normal`."""
    w = unit(normal)
    ref = Z if abs(w[2]) < 0.9 else (0.0, 1.0, 0.0)
    u = unit(cross(ref, w))
    v = cross(w, u)
    pts = [add(center, add(mul(u, r * cos(tau * i / n)), mul(v, r * sin(tau * i / n)))) for i in range(n)]
    target.face(mat, pts, normals=[w] * n)


# ---------------------------------------------------------------------------
# Shared boiler / heat-exchanger builder
# ---------------------------------------------------------------------------

def _build_boiler_unit(
    name: str,
    body_hex: str,
    body_dk_hex: str,
    stack_hex: str,
    stack_dk_hex: str,
    pipe_hex: str,
    lower_glow_hex: str | None = None,
    lower_glow=None,
) -> ItemModel:
    m = ItemModel(name)
    body = m.mat("body", body_hex, metallic=0.68, roughness=0.52, kind="iron")
    body_dk = m.mat("body_dk", body_dk_hex, metallic=0.72, roughness=0.58, kind="iron")
    stack = m.mat("stack", stack_hex, metallic=0.78, roughness=0.42, kind="metal")
    stack_dk = m.mat("stack_dk", stack_dk_hex, metallic=0.72, roughness=0.54, kind="iron")
    pipe = m.mat("pipe", pipe_hex, metallic=0.76, roughness=0.46, kind="metal")
    recess = m.mat("recess", "#1c1a18", metallic=0.35, roughness=0.76, kind="iron")
    grate = m.mat("grate", "#f0c028", metallic=0.0, roughness=0.22, kind="emissive", glow=(0.58, 0.36, 0.04))

    heated = (
        m.mat("heated", lower_glow_hex, metallic=0.0, roughness=0.32, kind="emissive", glow=lower_glow)
        if lower_glow_hex and lower_glow
        else None
    )
    frame_mat = heated if heated else body_dk

    # Plinth base resting flat on z=0
    m.bevel_box(body_dk, (0.0, 0.0, 0.018), (0.258, 0.172, 0.036), bevel=0.006, top_mat=body)

    # Central iron boiler housing
    m.bevel_box(body_dk, (0.004, 0.006, 0.106), (0.156, 0.148, 0.144), bevel=0.012, top_mat=body)

    # Lower firebox panel (glowing crimson-red on heat-exchanger, weathered iron on boiler)
    m.box(heated if heated else body, (-0.006, -0.068, 0.064), (0.102, 0.018, 0.046))
    # Small recessed ash-pit hatch at lower right front
    m.box(recess, (0.046, -0.070, 0.056), (0.030, 0.014, 0.028))

    # Raised firebox bezel housing the 3 vertical glowing grate slots on front (-Y)
    m.bevel_box(frame_mat, (0.004, -0.072, 0.134), (0.106, 0.020, 0.072), bevel=0.006, top_mat=frame_mat)
    # Dark interior backing plate for high grate contrast
    m.box(recess, (0.004, -0.081, 0.134), (0.082, 0.008, 0.054))
    # 3 vertical glowing yellow-orange firebox grate bars
    for gx in (-0.024, 0.004, 0.032):
        m.box(grate, (gx, -0.086, 0.134), (0.014, 0.008, 0.044))

    # Optional heated lower rim / collar accent strips on heat-exchanger
    if heated:
        m.box(heated, (0.004, -0.074, 0.092), (0.128, 0.010, 0.010))
        m.box(heated, (0.066, -0.056, 0.092), (0.034, 0.054, 0.056))

    # Left (-X): chunky drum base + tall hollow tapered cylindrical chimney stack
    m.cyl(body_dk, (-0.096, 0.004, 0.004), (-0.096, 0.004, 0.092), 0.044, n=6, r2=0.040, cap_mat=body)
    m.cyl(stack_dk, (-0.096, 0.004, 0.088), (-0.096, 0.004, 0.280), 0.033, n=6, r2=0.028, caps=False)
    # Hollow rim ring at chimney top + dark inner soot disk
    m.ring(stack, (-0.096, 0.004, 0.272), (-0.096, 0.004, 0.290), 0.031, 0.020, n=6)
    _disk(m, recess, (-0.096, 0.004, 0.274), 0.020, normal=Z, n=6)

    # Small rounded pressure dome nub on front-left side of base
    m.cyl(body_dk, (-0.070, -0.062, 0.018), (-0.070, -0.062, 0.066), 0.021, n=6, caps=False)
    m.dome(body, (-0.070, -0.062, 0.066), rx=0.020, ry=0.020, rz=0.018, segs=6, rings=2, bottom=False)

    # Right (+X): rounded lower block + vertical steam pipe riser + elbow + collar flange
    m.box(body_dk, (0.104, 0.002, 0.046), (0.048, 0.072, 0.068))
    m.cyl(pipe, (0.104, 0.002, 0.076), (0.104, 0.002, 0.168), 0.020, n=6, caps=False)
    # Collar flange ring mid-pipe
    m.cyl(stack, (0.104, 0.002, 0.114), (0.104, 0.002, 0.128), 0.026, n=6, caps=True)
    # Top elbow stub turning +X out to side flange collar
    m.cyl(pipe, (0.088, 0.002, 0.164), (0.124, 0.002, 0.164), 0.019, n=6, caps=False)
    m.cyl(stack, (0.120, 0.002, 0.164), (0.132, 0.002, 0.164), 0.028, n=6, caps=True)

    return m


# ---------------------------------------------------------------------------
# Item Builders
def _turned(m: ItemModel, deg: float) -> ItemModel:
    """Turn the finished model about the up axis, so a belt shows it at the icon's angle."""
    c, s = cos(deg * tau / 360.0), sin(deg * tau / 360.0)
    for verts, _ in m._groups.values():
        verts[:] = [((x * c + z * s, y, z * c - x * s), (nx * c + nz * s, ny, nz * c - nx * s), uv)
                    for (x, y, z), (nx, ny, nz), uv in verts]
    return m


# ---------------------------------------------------------------------------

def boiler() -> ItemModel:
    return _build_boiler_unit(
        "boiler",
        body_hex="#727a72",
        body_dk_hex="#4e544e",
        stack_hex="#a87a60",
        stack_dk_hex="#7a4c38",
        pipe_hex="#68726a",
    )


def heat_exchanger() -> ItemModel:
    return _build_boiler_unit(
        "heat-exchanger",
        body_hex="#a8281c",
        body_dk_hex="#6a2018",
        stack_hex="#a49c90",
        stack_dk_hex="#6c6258",
        pipe_hex="#8c8478",
        lower_glow_hex="#ff3818",
        lower_glow=(0.80, 0.10, 0.03),
    )


def steam_engine() -> ItemModel:
    m = ItemModel("steam-engine")
    block = m.mat("block", "#6e7270", metallic=0.72, roughness=0.52, kind="iron")
    block_dk = m.mat("block_dk", "#4c4e4e", metallic=0.75, roughness=0.58, kind="iron")
    dome = m.mat("dome", "#c0bcae", metallic=0.28, roughness=0.56, kind="painted")
    dome_top = m.mat("dome_top", "#d6d2c0", metallic=0.25, roughness=0.50, kind="painted")
    copper = m.mat("copper", "#9c5634", metallic=0.82, roughness=0.44, kind="metal")
    brass = m.mat("brass", "#b88a56", metallic=0.85, roughness=0.38, kind="metal")
    steel = m.mat("steel", "#949aa0", metallic=0.88, roughness=0.34, kind="metal")
    recess = m.mat("recess", "#222426", metallic=0.50, roughness=0.70, kind="iron")

    # Heavy horizontal industrial engine bed resting flat on z=0
    m.bevel_box(block_dk, (0.0, 0.008, 0.036), (0.276, 0.168, 0.072), bevel=0.008, top_mat=block)
    # Rear upper manifold deck supporting the 3 domes
    m.bevel_box(block_dk, (0.0, 0.026, 0.088), (0.264, 0.120, 0.044), bevel=0.006, top_mat=block)

    # 3 vertical cylindrical cream-grey expansion domes lined along X
    for dx in (-0.084, 0.0, 0.084):
        m.cyl(dome, (dx, 0.028, 0.104), (dx, 0.028, 0.200), 0.039, n=8, caps=False)
        m.cyl(dome_top, (dx, 0.028, 0.200), (dx, 0.028, 0.214), 0.039, n=8, r2=0.027, caps=False)
        _disk(m, dome_top, (dx, 0.028, 0.214), 0.027, normal=Z, n=8)
        # Small top copper governor valve nub
        m.box(copper, (dx, 0.028, 0.222), (0.022, 0.020, 0.016))

    # Left/right side steam pipe stubs
    for sx in (-1.0, 1.0):
        m.cyl(copper, (sx * 0.132, 0.028, 0.068), (sx * 0.152, 0.028, 0.068), 0.026, n=6, caps=True)

    # Front-right rusted-copper ribbed condenser/radiator block
    m.box(recess, (0.082, -0.058, 0.062), (0.074, 0.040, 0.078))
    for rx in (0.058, 0.082, 0.106):
        m.box(copper, (rx, -0.076, 0.062), (0.012, 0.014, 0.074))

    # Front rusted-copper lower pipe spanning across base
    m.cyl(copper, (-0.118, -0.072, 0.026), (0.112, -0.072, 0.026), 0.011, n=6, caps=False)

    # Diagonal metallic rocker linkage arm across front middle
    m.beam(steel, (-0.088, -0.062, 0.102), (0.028, -0.062, 0.116), 0.016, 0.018, up=Z)
    m.box(copper, (-0.036, -0.066, 0.108), (0.026, 0.024, 0.024))

    # Tiny toothed flywheel gears on front (-Y) side
    _spur_gear(m, brass, (-0.004, -0.094, 0.062), r_out=0.062, r_root=0.050, thick=0.020, teeth=7, rot=(pi * 0.5, 0.0, 0.0))
    m.cyl(recess, (-0.004, -0.108, 0.062), (-0.004, -0.082, 0.062), 0.022, n=6, caps=True)

    _spur_gear(m, steel, (-0.096, -0.094, 0.047), r_out=0.047, r_root=0.036, thick=0.018, teeth=5, rot=(pi * 0.5, 0.0, 0.0))
    m.cyl(block_dk, (-0.096, -0.106, 0.047), (-0.096, -0.084, 0.047), 0.014, n=6, caps=True)

    return m


def steam_turbine() -> ItemModel:
    m = ItemModel("steam-turbine")
    silver = m.mat("silver", "#b0b4aa", metallic=0.84, roughness=0.38, kind="metal")
    mid = m.mat("mid", "#6c7276", metallic=0.78, roughness=0.48, kind="iron")
    dark = m.mat("dark", "#3e4246", metallic=0.72, roughness=0.60, kind="iron")
    blade = m.mat("blade", "#8c9ca0", metallic=0.86, roughness=0.36, kind="metal")
    bronze = m.mat("bronze", "#a8764c", metallic=0.86, roughness=0.38, kind="metal")
    recess = m.mat("recess", "#1c2022", metallic=0.35, roughness=0.78, kind="iron")

    # Heavy dark/mid lower turbine housing
    m.bevel_box(dark, (0.0, 0.012, 0.042), (0.246, 0.168, 0.084), bevel=0.008, top_mat=mid)
    # Rear upright fan shroud mount block
    m.box(mid, (0.0, 0.030, 0.098), (0.204, 0.122, 0.078), top_mat=silver)

    # Side bronze pipe trim stubs (-X, +X)
    for sx in (-1.0, 1.0):
        m.cyl(bronze, (sx * 0.118, 0.022, 0.084), (sx * 0.148, 0.022, 0.084), 0.030, n=6, caps=False)
        m.cyl(silver, (sx * 0.142, 0.022, 0.084), (sx * 0.152, 0.022, 0.084), 0.035, n=6, caps=True)

    # Lower front dark intake cooling rib block
    for fx in (-0.064, -0.028, 0.008):
        m.box(mid, (fx, -0.074, 0.064), (0.016, 0.020, 0.046))

    # Front-left larger hollow intake manifold cylinder + smaller adjacent port
    m.ring(silver, (-0.068, -0.100, 0.044), (-0.068, -0.062, 0.044), 0.036, 0.026, n=6)
    _disk(m, recess, (-0.068, -0.094, 0.044), 0.026, normal=(0.0, -1.0, 0.0), n=6)

    m.cyl(silver, (0.008, -0.092, 0.040), (0.008, -0.064, 0.040), 0.022, n=6, cap_mat=recess)
    # Right-front compact upright silver housing bump
    m.cyl(mid, (0.074, -0.046, 0.020), (0.074, -0.046, 0.096), 0.028, n=6, caps=False)
    _disk(m, silver, (0.074, -0.046, 0.096), 0.028, normal=Z, n=6)

    # Large circular open top/angled fan shroud (tilted toward front -Y camera)
    fan = m.xf(origin=(0.0, 0.006, 0.168), rot=(0.34, 0.0, 0.0))
    fan.ring(silver, (0.0, 0.0, -0.026), (0.0, 0.0, 0.026), 0.120, 0.102, n=10)
    # Recessed dark backing plate inside shroud
    _disk(fan, recess, (0.0, 0.0, -0.012), 0.103, normal=Z, n=10)
    # Central bronze hub cap
    fan.cyl(bronze, (0.0, 0.0, -0.012), (0.0, 0.0, 0.022), 0.020, n=6, caps=True)

    # 6 radial angled dark turbine blades inside the shroud
    for i in range(8):
        ang = tau * i / 8.0
        bxf = fan.xf(origin=(0.0, 0.0, 0.002), rot=(0.0, 0.0, ang))
        bxf.box(blade, (0.060, 0.0, 0.0), (0.084, 0.020, 0.008), rot=(0.48, 0.0, 0.0))

    # 4 bronze cross-brace spokes across top of fan shroud
    for i in range(3):
        ang = tau * i / 3.0 + pi * 0.5
        sxf = fan.xf(origin=(0.0, 0.0, 0.020), rot=(0.0, 0.0, ang))
        sxf.box(bronze, (0.058, 0.0, 0.0), (0.096, 0.010, 0.006))

    return m


def solar_panel() -> ItemModel:
    m = ItemModel("solar-panel")
    frame = m.mat("frame", "#c4c8cc", metallic=0.82, roughness=0.34, kind="metal")
    base = m.mat("base", "#383e46", metallic=0.78, roughness=0.52, kind="iron")
    base_hi = m.mat("base_hi", "#5c646e", metallic=0.80, roughness=0.46, kind="iron")
    cell_dk = m.mat("cell_dk", "#1c8cac", metallic=0.38, roughness=0.22, kind="glass")
    cell_lt = m.mat("cell_lt", "#34b0cc", metallic=0.38, roughness=0.20, kind="glass")
    bronze = m.mat("bronze", "#a87446", metallic=0.84, roughness=0.42, kind="metal")

    # Dark gunmetal horizontal ground rail + twin side feet
    m.bevel_box(base, (0.0, 0.006, 0.016), (0.264, 0.146, 0.032), bevel=0.006, top_mat=base_hi)
    # Rear upright angled support struts
    for sx in (-0.068, 0.068):
        m.beam(base_hi, (sx, 0.058, 0.024), (sx, 0.012, 0.118), 0.018, 0.016, up=Z)
        # Front hinge pedestals
        m.box(bronze, (sx, -0.044, 0.036), (0.030, 0.024, 0.028))

    # Twin tilted rectangular sky-blue photovoltaic panels side-by-side
    panel_w = 0.114
    panel_h = 0.204
    for sx in (-0.068, 0.068):
        pxf = m.xf(origin=(sx, -0.004, 0.122), rot=(0.76, 0.0, 0.0))
        # Crisp pale silver-grey frame plate forming outer border & horizontal crossbars
        pxf.box(frame, (0.0, 0.0, -0.003), (panel_w, panel_h, 0.014))
        # 3 bright sky-blue photovoltaic cell bands raised cleanly above the silver frame
        band_h = 0.054
        for by, cmat in ((-0.062, cell_dk), (0.0, cell_lt), (0.062, cell_dk)):
            pxf.box(cmat, (0.0, by, 0.004), (panel_w - 0.020, band_h, 0.006))

        # Subtle vertical silver center divider bar
        pxf.box(frame, (0.0, 0.0, 0.006), (0.006, panel_h - 0.016, 0.006))

        # Bronze side clamp tabs along left & right edges
        for ty in (-0.062, 0.062):
            pxf.box(bronze, (-panel_w * 0.5 - 0.002, ty, 0.000), (0.006, 0.014, 0.016))
            pxf.box(bronze, (panel_w * 0.5 + 0.002, ty, 0.000), (0.006, 0.014, 0.016))

    return m


def accumulator() -> ItemModel:
    m = ItemModel("accumulator")
    base = m.mat("base", "#565e68", metallic=0.70, roughness=0.52, kind="iron")
    base_hi = m.mat("base_hi", "#8c949e", metallic=0.72, roughness=0.44, kind="metal")
    tank = m.mat("tank", "#c4ccdc", metallic=0.50, roughness=0.34, kind="metal")
    tank_dk = m.mat("tank_dk", "#727c90", metallic=0.60, roughness=0.42, kind="metal")
    copper = m.mat("copper", "#d88428", metallic=0.70, roughness=0.38, kind="metal")
    arc = m.mat("arc", "#40e4f4", metallic=0.0, roughness=0.16, kind="emissive", glow=(0.10, 0.55, 0.65))

    m.bevel_box(base, (0.0, 0.0, 0.018), (0.232, 0.216, 0.036), bevel=0.007, top_mat=base_hi)

    # Four cells in a square, each with a domed terminal.
    for sx in (-0.053, 0.053):
        for sy in (-0.049, 0.049):
            m.cyl(tank, (sx, sy, 0.034), (sx, sy, 0.148), 0.050, n=8, caps=False)
            m.cyl(tank_dk, (sx, sy, 0.148), (sx, sy, 0.160), 0.052, n=8, r2=0.044, caps=False)
            _disk(m, tank, (sx, sy, 0.160), 0.044, normal=Z, n=8)
            m.cyl(tank_dk, (sx, sy, 0.160), (sx, sy, 0.182), 0.020, n=6, r2=0.012)
    # Copper leads meeting in the middle and running down the front.
    for sx in (-0.053, 0.053):
        for sy in (-0.049, 0.049):
            m.beam(copper, (sx, sy, 0.184), (0.0, 0.0, 0.196), 0.009, 0.009, up=Z)
        m.beam(copper, (sx, -0.049, 0.182), (sx * 1.9, -0.102, 0.040), 0.008, 0.008, up=Z)

    # Lightning standing round the top: up both sides and across the back.
    pts = [
        (-0.098, -0.060, 0.120), (-0.116, -0.010, 0.166), (-0.104, 0.040, 0.214),
        (-0.052, 0.070, 0.252), (0.000, 0.064, 0.236), (0.052, 0.072, 0.256),
        (0.104, 0.040, 0.214), (0.116, -0.010, 0.166), (0.098, -0.060, 0.120),
    ]
    for p0, p1 in zip(pts[:-1], pts[1:]):
        m.beam(arc, p0, p1, 0.010, 0.010, up=Z)
    bolt = [(-0.098, -0.060, 0.120), (-0.045, -0.106, 0.146),
            (0.050, -0.108, 0.150), (0.098, -0.060, 0.120)]
    for p0, p1 in zip(bolt[:-1], bolt[1:]):
        m.beam(arc, p0, p1, 0.008, 0.008, up=Z)

    return m


def nuclear_reactor() -> ItemModel:
    m = ItemModel("nuclear-reactor")
    base = m.mat("base", "#484e46", metallic=0.72, roughness=0.58, kind="iron")
    casing = m.mat("casing", "#6e7868", metallic=0.58, roughness=0.52, kind="iron")
    green_bounce = m.mat("green_bounce", "#5a8c50", metallic=0.25, roughness=0.48, kind="painted")
    dome = m.mat("dome", "#c4c8be", metallic=0.18, roughness=0.42, kind="painted")
    copper = m.mat("copper", "#d86820", metallic=0.78, roughness=0.38, kind="metal")
    port_glow = m.mat("port_glow", "#ff8218", metallic=0.0, roughness=0.22, kind="emissive", glow=(0.56, 0.22, 0.03))
    core_glow = m.mat("core_glow", "#34f838", metallic=0.0, roughness=0.16, kind="emissive", glow=(0.08, 0.62, 0.10))
    pipe_dk = m.mat("pipe_dk", "#464a42", metallic=0.78, roughness=0.48, kind="iron")

    # Chunky weathered octagonal reactor base plinth resting on z=0
    m.cyl(base, (0.0, 0.0, 0.0), (0.0, 0.0, 0.046), 0.104, n=8, r2=0.098, cap_mat=casing)
    # Green-tinted lower skirt collar catching bounce light from the core
    m.cyl(green_bounce, (0.0, 0.0, 0.044), (0.0, 0.0, 0.086), 0.094, n=10, r2=0.088, cap_mat=casing)

    # Large central off-white/pale-grey domed containment vessel
    m.sphere(dome, (0.0, 0.0, 0.132), rx=0.090, ry=0.088, rz=0.092, segs=12, rings=5)

    # Thick circular front bezel ring + bright glowing neon-green core window (-Y)
    m.cyl(casing, (0.0, -0.068, 0.136), (0.0, -0.102, 0.136), 0.040, n=10, cap_mat=dome)
    m.cyl(core_glow, (0.0, -0.098, 0.136), (0.0, -0.106, 0.136), 0.027, n=10, caps=True)

    # Top curved return pipes (left copper-orange elbow, right dark steel elbow)
    # Left elbow
    m.cyl(copper, (-0.044, 0.012, 0.198), (-0.078, 0.012, 0.228), 0.017, n=6, caps=True)
    m.cyl(copper, (-0.078, 0.012, 0.228), (-0.094, 0.012, 0.168), 0.016, n=6, caps=True)
    # Right elbow
    m.cyl(pipe_dk, (0.044, 0.016, 0.198), (0.078, 0.016, 0.230), 0.017, n=6, caps=True)
    m.cyl(pipe_dk, (0.078, 0.016, 0.230), (0.094, 0.016, 0.168), 0.016, n=6, caps=True)

    # Twin copper-orange glowing heat-pipe stub ports on the sides (-X and +X)
    for sx in (-1.0, 1.0):
        # Outer chamfered copper heat duct casing
        m.bevel_box(copper, (sx * 0.106, -0.008, 0.088), (0.078, 0.056, 0.042), bevel=0.006, top_mat=copper)
        # Flanged heat-port lip band
        m.box(base, (sx * 0.134, -0.008, 0.088), (0.014, 0.062, 0.048))
        # Glowing fiery inner heat-pipe port mouth
        m.box(port_glow, (sx * 0.144, -0.008, 0.088), (0.010, 0.042, 0.026))

    return m


def heat_pipe() -> ItemModel:
    m = ItemModel("heat-pipe")
    rod = m.mat("rod", "#c81c10", metallic=0.18, roughness=0.26, kind="emissive", glow=(0.62, 0.14, 0.03))
    collar_glow = m.mat("collar_glow", "#ffb484", metallic=0.10, roughness=0.24, kind="emissive", glow=(0.54, 0.24, 0.04))
    flange = m.mat("flange", "#ecd8c4", metallic=0.72, roughness=0.40, kind="metal")
    flange_dk = m.mat("flange_dk", "#b09080", metallic=0.74, roughness=0.52, kind="iron")
    rivet = m.mat("rivet", "#d0bca4", metallic=0.86, roughness=0.32, kind="metal")

    rod_zs = (0.052, 0.108)

    # Twin horizontal glowing crimson-red copper heat rods (stacked vertically)
    for rz in rod_zs:
        m.cyl(rod, (-0.114, 0.0, rz), (0.114, 0.0, rz), 0.021, n=10, caps=True)
        # Warm glowing orange-amber transition sleeves near both flange junctions
        for sx in (-1.0, 1.0):
            m.cyl(collar_glow, (sx * 0.086, 0.0, rz), (sx * 0.110, 0.0, rz), 0.0235, n=8, caps=False)

    # Dark horizontal structural center tie bar tucked subtly between the twin rods
    m.box(flange_dk, (0.0, 0.0, 0.080), (0.214, 0.022, 0.014))

    # Sturdy chamfered pale bronze-steel end flange collars on both ends (-X, +X)
    for sx in (-1.0, 1.0):
        fx = sx * 0.128
        # Main chamfered flange block wrapping both rod ends
        m.bevel_box(flange_dk, (fx, 0.0, 0.080), (0.044, 0.084, 0.120), bevel=0.008, top_mat=flange)
        # Raised outer bronze collar lip band
        m.bevel_box(flange, (sx * 0.140, 0.0, 0.080), (0.018, 0.092, 0.126), bevel=0.005, top_mat=flange)
        # Grounded bottom mounting feet tabs so the heat-pipe sits cleanly at y_min=0
        m.box(flange_dk, (fx, -0.026, 0.012), (0.028, 0.020, 0.024))
        m.box(flange_dk, (fx, 0.026, 0.012), (0.028, 0.020, 0.024))
        # Crisp rivet studs on front (-Y) and back (+Y) flange faces
        for ry in (-0.042, 0.042):
            ny = -1.0 if ry < 0 else 1.0
            for rz in (0.048, 0.080, 0.112):
                _stud(m, rivet, (fx, ry, rz), (0.0, ny, 0.0), half=0.006, height=0.007)

    return m


BUILDERS = {
    "boiler": boiler,
    "steam-engine": steam_engine,
    "steam-turbine": steam_turbine,
    "solar-panel": lambda: _turned(solar_panel(), 22.0),
    "accumulator": accumulator,
    "nuclear-reactor": nuclear_reactor,
    "heat-exchanger": heat_exchanger,
    "heat-pipe": heat_pipe,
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
