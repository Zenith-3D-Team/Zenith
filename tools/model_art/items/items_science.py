"""Wave 1 Foundry PBR 3D items: 8 science packs.

Builds Factorio 2.1 / Space Age science pack flasks in Z-up tile coords via
item_forge.ItemModel and exports glTF 2.0 binaries to model-packs/foundry/items/.

Conical Erlenmeyer flasks:
  - production-science-pack
  - utility-science-pack
  - space-science-pack

Round-bottom spherical flasks:
  - metallurgic-science-pack
  - electromagnetic-science-pack
  - agricultural-science-pack
  - cryogenic-science-pack
  - promethium-science-pack
"""
from __future__ import annotations

from math import cos, sin, tau
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from item_forge import ItemModel, mix_hex, unit  # noqa: E402

REPO = HERE.parents[2]
OUT_DIR = REPO / "model-packs" / "foundry" / "items"


def _revolve_section(m: ItemModel, mat: str, pts, n: int = 12, smooth: bool = True, v_span=(0.0, 1.0), glint=None):
    """Revolve a 2D (r, z) polyline around +Z as a single material strip with clean normals.

    Consecutive segments within `pts` share averaged outward normals when `smooth=True`,
    while separate calls produce crisp creases at material transitions and lip corners.
    """
    k = len(pts)
    if k < 2:
        return
    ang = [tau * i / n for i in range(n)]
    ca = [cos(a) for a in ang]
    sa = [sin(a) for a in ang]

    # Segment 2D outward normals (dr, dz) -> (dz, -dr).
    seg_n = []
    for i in range(k - 1):
        dr = pts[i + 1][0] - pts[i][0]
        dz = pts[i + 1][1] - pts[i][1]
        ln = (dr * dr + dz * dz) ** 0.5
        if ln < 1e-12:
            seg_n.append((1.0, 0.0))
        else:
            seg_n.append((dz / ln, -dr / ln))

    if smooth:
        v_n = [seg_n[0]]
        for i in range(1, k - 1):
            nr = seg_n[i - 1][0] + seg_n[i][0]
            nz = seg_n[i - 1][1] + seg_n[i][1]
            ln = (nr * nr + nz * nz) ** 0.5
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
            quad = [lo[s], lo[s2], hi[s2], hi[s]]
            uvs = ((u0, va), (u1, va), (u1, vb), (u0, vb))
            if not glint or s != n * 2 // 3:
                m.face(mat, quad, uv=uvs, normals=nrms)
                continue
            # Half of one front-left facet carries the glass's reflected highlight.
            mlo = tuple((a + b) * 0.5 for a, b in zip(lo[s], lo[s2]))
            mhi = tuple((a + b) * 0.5 for a, b in zip(hi[s], hi[s2]))
            mn = None
            if nrms:
                mn = (unit(tuple(a + b for a, b in zip(nrms[0], nrms[1]))),
                      unit(tuple(a + b for a, b in zip(nrms[3], nrms[2]))))
            m.face(glint, [lo[s], mlo, mhi, hi[s]], uv=uvs, normals=[nrms[0], mn[0], mn[1], nrms[3]] if nrms else None)
            m.face(mat, [mlo, lo[s2], hi[s2], mhi], uv=uvs, normals=[mn[0], nrms[1], nrms[2], mn[1]] if nrms else None)


def _disk(m: ItemModel, mat: str, r: float, z: float, up: bool = True, n: int = 12):
    ang = [tau * i / n for i in range(n)]
    pts = [(r * cos(a), r * sin(a), z) for a in ang]
    if not up:
        pts.reverse()
    nz = 1.0 if up else -1.0
    m.face(mat, pts, normals=[(0.0, 0.0, nz)] * n)


def _add_lip_and_mouth(m: ItemModel, glass_mat: str, mouth_mat: str, neck_r: float, neck_top_z: float, mouth_z: float, n: int = 12):
    """Build a crisp flared hollow glass lip with a recessed dark mouth disk."""
    flare_r = neck_r + 0.012
    lip_top_z = neck_top_z + 0.024
    inner_r = neck_r - 0.004
    throat_r = inner_r - 0.002

    # Outer flare bevel up into the vertical lip ring.
    _revolve_section(
        m, glass_mat,
        [(neck_r, neck_top_z), (flare_r, neck_top_z + 0.012), (flare_r, lip_top_z)],
        n=n, smooth=True, v_span=(0.55, 0.90),
    )
    # Crisp flat-ish top rim annulus (separate section so edge catches highlights cleanly).
    _revolve_section(
        m, glass_mat,
        [(flare_r, lip_top_z), (inner_r, lip_top_z)],
        n=n, smooth=False, v_span=(0.90, 1.0),
    )
    # Inner throat wall down to recessed mouth disk.
    _revolve_section(
        m, mouth_mat,
        [(inner_r, lip_top_z), (throat_r, mouth_z)],
        n=n, smooth=True, v_span=(0.2, 0.8),
    )
    _disk(m, mouth_mat, throat_r, mouth_z, up=True, n=n)


def _glass_tints(m: ItemModel, liquid_hex: str, glass_hex: str, glow):
    """The liquid's surface, the empty glass tinted by it, and the glass's highlight."""
    light = m.mat("surface", mix_hex(liquid_hex, "#ffffff", 0.34), metallic=0.0, roughness=0.14, kind="glass", glow=glow)
    pale = m.mat("tinted", mix_hex(liquid_hex, glass_hex, 0.40), metallic=0.0, roughness=0.14, kind="glass")
    shine = m.mat("shine", mix_hex(glass_hex, "#ffffff", 0.70), metallic=0.0, roughness=0.10, kind="glass")
    return light, pale, shine


def _erlenmeyer_flask(
    name: str,
    liquid_hex: str,
    liquid_glow,
    base_hex: str,
    mouth_hex: str,
    glass_hex: str = "#c8d2dc",
    glass_metallic: float = 0.0,
    glass_rough: float = 0.18,
    glass_kind: str = "glass",
) -> ItemModel:
    m = ItemModel(name)
    liq = m.mat("liquid", liquid_hex, metallic=0.0, roughness=0.14, kind="glass", glow=liquid_glow)
    base = m.mat("base", base_hex, metallic=0.0, roughness=0.20, kind="glass")
    glass = m.mat("glass", glass_hex, metallic=glass_metallic, roughness=glass_rough, kind=glass_kind)
    mouth = m.mat("mouth", mouth_hex, metallic=0.0, roughness=0.88, kind="rubber")

    n = 12
    # Bottom contact disk + subtle darker base glass ring/meniscus.
    _disk(m, base, 0.088, 0.0, up=False, n=n)
    _revolve_section(
        m, base,
        [(0.088, 0.0), (0.097, 0.008), (0.094, 0.022)],
        n=n, smooth=True, v_span=(0.0, 0.25),
    )
    light, pale, shine = _glass_tints(m, liquid_hex, glass_hex, liquid_glow)
    # Conical liquid body up to the liquid's surface, then empty glass above it.
    _revolve_section(
        m, liq,
        [(0.094, 0.022), (0.077, 0.060), (0.060, 0.094)],
        n=n, smooth=True, v_span=(0.15, 0.88), glint=light,
    )
    _revolve_section(m, light, [(0.060, 0.094), (0.056, 0.103)], n=n, smooth=False, glint=shine)
    _revolve_section(
        m, pale,
        [(0.056, 0.103), (0.038, 0.134), (0.033, 0.150)],
        n=n, smooth=True, v_span=(0.75, 0.95), glint=shine,
    )
    # Glass neck, the liquid's colour seen through it.
    _revolve_section(
        m, pale,
        [(0.033, 0.150), (0.031, 0.196)],
        n=n, smooth=True, v_span=(0.05, 0.55), glint=shine,
    )
    _add_lip_and_mouth(m, glass, mouth, neck_r=0.031, neck_top_z=0.196, mouth_z=0.198, n=n)
    return m


def _round_bottom_flask(
    name: str,
    liquid_hex: str,
    liquid_glow,
    meniscus_hex: str,
    mouth_hex: str,
    glass_hex: str = "#c8d2dc",
    glass_rough: float = 0.18,
    liquid_rough: float = 0.14,
) -> ItemModel:
    m = ItemModel(name)
    liq = m.mat("liquid", liquid_hex, metallic=0.0, roughness=liquid_rough, kind="glass", glow=liquid_glow)
    men = m.mat("meniscus", meniscus_hex, metallic=0.0, roughness=0.18, kind="glass")
    glass = m.mat("glass", glass_hex, metallic=0.0, roughness=glass_rough, kind="glass")
    mouth = m.mat("mouth", mouth_hex, metallic=0.0, roughness=0.88, kind="rubber")

    n = 12
    # Slightly flattened bottom contact pad for stable reading on belts.
    _disk(m, liq, 0.034, 0.0, up=False, n=n)
    light, pale, shine = _glass_tints(m, liquid_hex, glass_hex, liquid_glow)
    # Spherical bulb: liquid to two thirds, then empty glass above its surface.
    _revolve_section(
        m, men,
        [(0.034, 0.000), (0.072, 0.020)],
        n=n, smooth=True, v_span=(0.05, 0.30),
    )
    _revolve_section(
        m, liq,
        [(0.072, 0.020), (0.095, 0.056), (0.096, 0.092), (0.090, 0.104)],
        n=n, smooth=True, v_span=(0.25, 0.90), glint=light,
    )
    _revolve_section(m, light, [(0.090, 0.104), (0.085, 0.114)], n=n, smooth=False, glint=shine)
    _revolve_section(
        m, pale,
        [(0.085, 0.114), (0.066, 0.136), (0.040, 0.152), (0.034, 0.159)],
        n=n, smooth=True, v_span=(0.05, 0.95), glint=shine,
    )
    # Cylindrical slightly-tapered glass neck.
    _revolve_section(
        m, pale,
        [(0.034, 0.159), (0.031, 0.198)],
        n=n, smooth=True, v_span=(0.05, 0.55), glint=shine,
    )
    _add_lip_and_mouth(m, glass, mouth, neck_r=0.031, neck_top_z=0.198, mouth_z=0.200, n=n)
    return m


# ---------------------------------------------------------------------------
# Item Builders
# ---------------------------------------------------------------------------

def production_science_pack() -> ItemModel:
    return _erlenmeyer_flask(
        "production-science-pack",
        liquid_hex="#9c3cd0",
        liquid_glow=(0.16, 0.04, 0.24),
        base_hex="#4a2773",
        mouth_hex="#1c1228",
        glass_hex="#c8d2dc",
    )


def utility_science_pack() -> ItemModel:
    return _erlenmeyer_flask(
        "utility-science-pack",
        liquid_hex="#dcb33c",
        liquid_glow=(0.24, 0.17, 0.03),
        base_hex="#645039",
        mouth_hex="#241e12",
        glass_hex="#c8d2dc",
    )


def space_science_pack() -> ItemModel:
    return _erlenmeyer_flask(
        "space-science-pack",
        liquid_hex="#eceef2",
        liquid_glow=(0.18, 0.19, 0.21),
        base_hex="#73767d",
        mouth_hex="#292b30",
        glass_hex="#cfd7df",
        glass_metallic=0.45,
        glass_rough=0.22,
        glass_kind="metal",
    )


def metallurgic_science_pack() -> ItemModel:
    return _round_bottom_flask(
        "metallurgic-science-pack",
        liquid_hex="#e07414",
        liquid_glow=(0.26, 0.10, 0.01),
        meniscus_hex="#7d3b0e",
        mouth_hex="#281408",
        glass_hex="#c8d2dc",
    )


def electromagnetic_science_pack() -> ItemModel:
    return _round_bottom_flask(
        "electromagnetic-science-pack",
        liquid_hex="#df308f",
        liquid_glow=(0.25, 0.04, 0.15),
        meniscus_hex="#8f1850",
        mouth_hex="#2a0a1b",
        glass_hex="#d8c8d2",
    )


def agricultural_science_pack() -> ItemModel:
    return _round_bottom_flask(
        "agricultural-science-pack",
        liquid_hex="#9ab512",
        liquid_glow=(0.17, 0.22, 0.02),
        meniscus_hex="#4e5910",
        mouth_hex="#1c2109",
        glass_hex="#c8d2dc",
    )


def cryogenic_science_pack() -> ItemModel:
    return _round_bottom_flask(
        "cryogenic-science-pack",
        liquid_hex="#334ad0",
        liquid_glow=(0.04, 0.08, 0.26),
        meniscus_hex="#1f2e7a",
        mouth_hex="#0e122c",
        glass_hex="#bfd0e6",
    )


def promethium_science_pack() -> ItemModel:
    return _round_bottom_flask(
        "promethium-science-pack",
        liquid_hex="#262840",
        liquid_glow=(0.04, 0.03, 0.08),
        meniscus_hex="#4a5078",
        mouth_hex="#0d0b14",
        glass_hex="#525668",
        glass_rough=0.18,
    )


# The first four packs: the same flask. tools/models/items.py writes these, so they are not in
# BUILDERS (build_items.py counts its own 168).
EARLY_PACKS = {
    # name: (liquid, glow, base, mouth)
    "automation-science-pack": ("#d8303a", (0.24, 0.03, 0.03), "#701820", "#280a0c"),
    "logistic-science-pack": ("#3cc83c", (0.03, 0.22, 0.04), "#1c6420", "#0a240c"),
    "military-science-pack": ("#707894", (0.05, 0.06, 0.09), "#383c50", "#14161e"),
    "chemical-science-pack": ("#24acd8", (0.02, 0.17, 0.24), "#105870", "#062028"),
}


# ---------------------------------------------------------------------------
# What lies on belts
# ---------------------------------------------------------------------------

PLACEHOLDER_DIR = REPO / "client" / "assets" / "models" / "packs" / "placeholders" / "items"

# name: (liquid, mouth, round bottom)
BELT = {
    "automation-science-pack": ("#d8303a", "#280a0c", False),
    "logistic-science-pack": ("#3cc83c", "#0a240c", False),
    "military-science-pack": ("#707894", "#14161e", False),
    "chemical-science-pack": ("#24acd8", "#062028", False),
    "production-science-pack": ("#9c3cd0", "#1c1228", False),
    "utility-science-pack": ("#dcb33c", "#241e12", False),
    "space-science-pack": ("#eceef2", "#292b30", False),
    "metallurgic-science-pack": ("#e07414", "#281408", True),
    "electromagnetic-science-pack": ("#df308f", "#2a0a1b", True),
    "agricultural-science-pack": ("#9ab512", "#1c2109", True),
    "cryogenic-science-pack": ("#334ad0", "#0e122c", True),
    "promethium-science-pack": ("#262840", "#0d0b14", True),
}


# The liquid's own light, as the Foundry flasks have it. The first four packs, the ones that fill whole belts,
# go without: they stay one surface.
BELT_GLOW = {
    "production-science-pack": (0.16, 0.04, 0.24),
    "utility-science-pack": (0.24, 0.17, 0.03),
    "space-science-pack": (0.18, 0.19, 0.21),
    "metallurgic-science-pack": (0.26, 0.10, 0.01),
    "electromagnetic-science-pack": (0.25, 0.04, 0.15),
    "agricultural-science-pack": (0.17, 0.22, 0.02),
    "cryogenic-science-pack": (0.04, 0.08, 0.26),
    "promethium-science-pack": (0.04, 0.03, 0.08),
}


def belt_flask(name: str, n: int = 10) -> ItemModel:
    """The same flask as above for belts, about 170 triangles, with its glass and liquid pictures: the Placeholders
    pack's items (they lie there by the thousand)."""
    liquid_hex, mouth_hex, round_bottom = BELT[name]
    glass_hex = "#c8d2dc"
    m = ItemModel(name)
    glass = dict(metallic=0.0, roughness=0.14, kind="glass")
    m.mat("liquid", liquid_hex, glow=BELT_GLOW.get(name), **glass)
    m.mat("surface", mix_hex(liquid_hex, "#ffffff", 0.34), **glass)
    m.mat("tinted", mix_hex(liquid_hex, glass_hex, 0.30 if round_bottom else 0.40), **glass)
    m.mat("shine", mix_hex(glass_hex, "#ffffff", 0.70), metallic=0.0, roughness=0.10, kind="glass")
    m.mat("glass", mix_hex(glass_hex, "#ffffff", 0.35), metallic=0.0, roughness=0.18, kind="glass")
    m.mat("mouth", mouth_hex, metallic=0.0, roughness=0.88, kind="rubber")
    foot, surface = (0.036, (0.079, 0.119)) if round_bottom else (0.095, (0.053, 0.108))
    if round_bottom:
        body = [(0.036, 0.0), (0.080, 0.022), (0.097, 0.064), (0.090, 0.104)]
    else:
        body = [(0.095, 0.0), (0.094, 0.022), (0.062, 0.092)]
    shoulder = [surface, (0.034, 0.159) if round_bottom else (0.032, 0.150), (0.031, 0.197)]
    _disk(m, "liquid", foot, 0.0, up=False, n=n)
    _revolve_section(m, "liquid", body, n=n, v_span=(0.15, 0.88), glint="surface")
    _revolve_section(m, "surface", [body[-1], surface], n=n, smooth=False)
    _revolve_section(m, "tinted", shoulder, n=n, v_span=(0.05, 0.95), glint="shine")
    _revolve_section(m, "glass", [(0.031, 0.197), (0.045, 0.206), (0.045, 0.218)], n=n, v_span=(0.55, 0.90))
    _revolve_section(m, "glass", [(0.045, 0.218), (0.027, 0.218)], n=n, smooth=False, v_span=(0.90, 1.0))
    _disk(m, "mouth", 0.027, 0.218, up=True, n=n)
    return m


def early_pack(name: str) -> ItemModel:
    """What tools/models/items.py writes for the first four packs."""
    return belt_flask(name)


BUILDERS = {
    "production-science-pack": production_science_pack,
    "utility-science-pack": utility_science_pack,
    "space-science-pack": space_science_pack,
    "metallurgic-science-pack": metallurgic_science_pack,
    "electromagnetic-science-pack": electromagnetic_science_pack,
    "agricultural-science-pack": agricultural_science_pack,
    "cryogenic-science-pack": cryogenic_science_pack,
    "promethium-science-pack": promethium_science_pack,
}


def main():
    if "--belt" in sys.argv[1:]:  # the Placeholders pack's twelve
        for name in BELT:
            print(f"{name}: {belt_flask(name).save(PLACEHOLDER_DIR / f'{name}.glb')['tris']} tris")
        return
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    for name, fn in BUILDERS.items():
        model = fn()
        out_path = OUT_DIR / f"{name}.glb"
        st = model.save(out_path, strict_size=True)
        sx, sz, h = st["size"]
        print(
            f"{name}: {st['tris']} tris, {st['swatches']} swatches, "
            f"{st['mats']} mats, size={sx:.3f}x{sz:.3f}x{h:.3f}, "
            f"y_min={st['y_min']:.4f} -> {out_path.name}"
        )


if __name__ == "__main__":
    main()
