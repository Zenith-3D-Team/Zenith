#!/usr/bin/env python3
"""Pure-Python GPL-3.0 extra model builders completing models/Cozy/ to 100% Zenith coverage.

Builds Cozy-style simplified Nauvis & logistics/player models not converted from placeholders/:
  - Transport belts (4 tiers x 5 pieces: straight, curve-left, curve-right, start, end)
  - Underground belts (4 tiers x 2 pieces: input, output)
  - Splitters (4 tiers derived from GPL placeholders/splitter.glb)
  - Rigged inserters (6 tiers: burner, inserter, long-handed, fast, bulk, stack)
  - Stone walls & gate-connector pieces (31 pieces)
  - Scattered ore clusters (15 entities) + ore/sulfur/atomic-bomb items (19 items)
  - Windowed straight pipes & heat-pipes (4 pieces) + wet drill overlay (1 piece)
  - Rigged Engineer character & armor suite (5 pieces: character, armor-2, armor-3, gun, corpse)

No external assets are copied from non-GPL packs (Zenith.zip, fue5, wube3dp).
"""

import io
import json
import math
import os

import numpy as np
from PIL import Image


# ---------------------------------------------------------------------------
# Color & glTF helpers
# ---------------------------------------------------------------------------

BELT_TIERS = (
    ("", "butter", "yellow_soft", "brass"),
    ("fast-", "coral", "terracotta", "brass"),
    ("express-", "sky_chest", "sky", "steel_soft"),
    ("turbo-", "mint_bright", "sage", "steel_soft"),
)

SPLITTER_TIER_COLORS = {
    "": "#EBC254",
    "fast-": "#E26E62",
    "express-": "#62A8E4",
    "turbo-": "#68C27C",
}

WALL_DIRS = ("pylon", "n", "e", "s", "w", "ns", "ew", "ne", "nw", "es", "sw", "new", "nes", "esw", "nsw", "nesw")
WALL_FILLS = ("es-fill", "nes-fill", "esw-fill", "nesw-fill")
WALL_GATES = (
    "gate-n", "gate-e", "gate-s", "gate-w",
    "gate-single-n", "gate-single-e", "gate-single-s", "gate-single-w",
    "gate-ns", "gate-ew",
)

# Exact 11-bone Engineer skeleton from client/data/creature_rigs.json
CHARACTER_BONES = (
    ("root", -1, (0.0, 0.84, 0.0), (0.0, 0.92, 0.0)),
    ("spine", 0, (0.0, 0.95, 0.0), (0.0, 1.38, 0.0)),
    ("head", 1, (0.0, 1.47, 0.0), (0.0, 1.72, 0.03)),
    ("upper_arm_r", 1, (0.22, 1.36, 0.05), (0.25, 1.07, 0.07)),
    ("forearm_r", 3, (0.25, 1.07, 0.07), (0.26, 0.74, -0.03)),
    ("upper_arm_l", 1, (-0.23, 1.36, 0.05), (-0.26, 1.07, 0.07)),
    ("forearm_l", 5, (-0.26, 1.07, 0.07), (-0.27, 0.74, -0.05)),
    ("thigh_r", 0, (0.12, 0.82, 0.0), (0.13, 0.47, -0.02)),
    ("shin_r", 7, (0.13, 0.47, -0.02), (0.11, 0.08, -0.06)),
    ("thigh_l", 0, (-0.15, 0.82, 0.0), (-0.17, 0.47, -0.02)),
    ("shin_l", 9, (-0.17, 0.47, -0.02), (-0.14, 0.08, -0.06)),
)


def _norm(v):
    n = np.linalg.norm(v)
    return v / n if n > 1e-10 else np.array([0.0, 1.0, 0.0], dtype=np.float64)


def _rot_mat(rx=0.0, ry=0.0, rz=0.0):
    cx, sx = math.cos(rx), math.sin(rx)
    cy, sy = math.cos(ry), math.sin(ry)
    cz, sz = math.cos(rz), math.sin(rz)
    mx = np.array([[1.0, 0.0, 0.0], [0.0, cx, -sx], [0.0, sx, cx]], dtype=np.float64)
    my = np.array([[cy, 0.0, sy], [0.0, 1.0, 0.0], [-sy, 0.0, cy]], dtype=np.float64)
    mz = np.array([[cz, -sz, 0.0], [sz, cz, 0.0], [0.0, 0.0, 1.0]], dtype=np.float64)
    return mz @ my @ mx


def _add_box(builder, cx, cy, cz, sx, sy, sz, mat, rx=0.0, ry=0.0, rz=0.0, ao_bot=0.92):
    """Lightweight 12-triangle crisp prism for small details and connecting arms."""
    hx, hy, hz = sx * 0.5, sy * 0.5, sz * 0.5
    c_rx, s_rx = math.cos(rx), math.sin(rx)
    c_ry, s_ry = math.cos(ry), math.sin(ry)
    c_rz, s_rz = math.cos(rz), math.sin(rz)
    mx = np.array([[1.0, 0.0, 0.0], [0.0, c_rx, -s_rx], [0.0, s_rx, c_rx]], dtype=np.float64)
    my = np.array([[c_ry, 0.0, s_ry], [0.0, 1.0, 0.0], [-s_ry, 0.0, c_ry]], dtype=np.float64)
    mz = np.array([[c_rz, -s_rz, 0.0], [s_rz, c_rz, 0.0], [0.0, 0.0, 1.0]], dtype=np.float64)
    R = mz @ my @ mx
    ctr = np.array([cx, cy, cz], dtype=np.float64)
    pts = [ctr + R @ np.array([x, y, z], dtype=np.float64)
           for x in (-hx, hx) for y in (-hy, hy) for z in (-hz, hz)]
    faces = (
        ((1, 0, 0), (4, 6, 7, 5)),
        ((-1, 0, 0), (0, 2, 3, 1)),
        ((0, 1, 0), (2, 3, 7, 6)),
        ((0, -1, 0), (0, 1, 5, 4)),
        ((0, 0, 1), (1, 3, 7, 5)),
        ((0, 0, -1), (0, 2, 6, 4)),
    )
    for nloc, (a, b, c, d) in faces:
        n = R @ np.array(nloc, dtype=np.float64)
        ao = (ao_bot, ao_bot, ao_bot, ao_bot) if nloc[1] < 0 else (1.0, 1.0, 1.0, 1.0)
        builder._emit_quad(mat, pts[a], pts[b], pts[c], pts[d], n, n, n, n, ao)


def _add_arc_band(builder, cx, cz, r_in, r_out, y_bot, y_top, deg0, deg1, segs, mat, mirror_x=False, ao_bot=0.90):
    """Add an annular quarter-arc band around (cx, cz) in Godot XZ (North = -Z)."""
    thetas = np.linspace(math.radians(deg0), math.radians(deg1), segs + 1)
    sx = -1.0 if mirror_x else 1.0
    mx_off = -cx if mirror_x else cx

    def pt(r, y, th):
        x = mx_off + sx * (r * math.cos(th))
        z = cz + r * math.sin(th)
        return np.array([x, y, z], dtype=np.float64)

    def rad_n(r_dir, th):
        nx = sx * (r_dir * math.cos(th))
        nz = r_dir * math.sin(th)
        return np.array([nx, 0.0, nz], dtype=np.float64)

    n_up = np.array([0.0, 1.0, 0.0], dtype=np.float64)
    n_dn = np.array([0.0, -1.0, 0.0], dtype=np.float64)

    for k in range(segs):
        t0, t1 = thetas[k], thetas[k + 1]
        p_it0, p_ot0 = pt(r_in, y_top, t0), pt(r_out, y_top, t0)
        p_it1, p_ot1 = pt(r_in, y_top, t1), pt(r_out, y_top, t1)
        p_ib0, p_ob0 = pt(r_in, y_bot, t0), pt(r_out, y_bot, t0)
        p_ib1, p_ob1 = pt(r_in, y_bot, t1), pt(r_out, y_bot, t1)

        # Top & bottom annular faces
        builder._emit_quad(mat, p_it0, p_ot0, p_ot1, p_it1, n_up, n_up, n_up, n_up)
        builder._emit_quad(mat, p_ib0, p_ib1, p_ob1, p_ob0, n_dn, n_dn, n_dn, n_dn, ao=(ao_bot, ao_bot, ao_bot, ao_bot))

        # Outer & inner curved skirts
        no0, no1 = rad_n(1.0, t0), rad_n(1.0, t1)
        ni0, ni1 = rad_n(-1.0, t0), rad_n(-1.0, t1)
        builder._emit_quad(mat, p_ob0, p_ot0, p_ot1, p_ob1, no0, no0, no1, no1, ao=(ao_bot, 1.0, 1.0, ao_bot))
        builder._emit_quad(mat, p_ib0, p_ib1, p_it1, p_it0, ni0, ni1, ni1, ni0, ao=(ao_bot, ao_bot, 1.0, 1.0))

    # End caps at deg0 and deg1
    for end_idx, (th, tang_sign) in enumerate(((thetas[0], -1.0), (thetas[-1], 1.0))):
        nt = _norm(np.array([-sx * math.sin(th) * tang_sign, 0.0, math.cos(th) * tang_sign]))
        p0, p1, p2, p3 = pt(r_in, y_bot, th), pt(r_out, y_bot, th), pt(r_out, y_top, th), pt(r_in, y_top, th)
        builder._emit_quad(mat, p0, p1, p2, p3, nt, nt, nt, nt)


# ---------------------------------------------------------------------------
# 1. Cozy Transport Belts (20 GLBs)
# ---------------------------------------------------------------------------

def _build_belts(ctx):
    Hero = ctx["HeroBuilder"]
    out_dir = ctx["OUT_DIR"]
    gf, gt = (0.86, 0.84, 0.82), (1.0, 1.0, 0.99)
    count = 0

    for prefix, rail_mat, shade_mat, accent_mat in BELT_TIERS:
        # 1a. Straight belt (-Z North)
        name = f"{prefix}transport-belt"
        m = Hero(name)
        m.add_beveled_box(0.0, 0.11, 0.0, 0.78, 0.10, 1.00, bevel=0.015, segs=1, mat="belt_surface")
        for sx in (-1.0, 1.0):
            m.add_beveled_box(sx * 0.435, 0.115, 0.0, 0.09, 0.19, 1.00, bevel=0.015, segs=1, mat=rail_mat)
            m.add_beveled_box(sx * 0.482, 0.115, 0.0, 0.02, 0.07, 0.96, bevel=0.005, segs=1, mat=shade_mat)
            for sz in (-0.28, 0.28):
                m.add_beveled_cylinder(sx * 0.488, 0.115, sz, 0.025, 0.022, 0.025, radial=8, bevel=0.005, mat=accent_mat, rz=math.pi * 0.5)
        for sz in (-0.30, 0.30):
            m.add_beveled_box(0.0, 0.03, sz, 0.84, 0.06, 0.14, bevel=0.01, segs=1, mat="taupe_dark")
        m.export_glb(os.path.join(out_dir, f"{name}.glb"), grad_floor=gf, grad_top=gt)
        count += 1

        # 1b & 1c. Curve-left (NW corner -0.5, -0.5; angles 90 -> 0) & Curve-right (mirrored X)
        for suffix, mirror in (("-curve-left", False), ("-curve-right", True)):
            cname = f"{prefix}transport-belt{suffix}"
            cm = Hero(cname)
            _add_arc_band(cm, -0.5, -0.5, 0.11, 0.89, 0.06, 0.16, 0.0, 90.0, 10, "belt_surface", mirror_x=mirror)
            _add_arc_band(cm, -0.5, -0.5, 0.89, 0.98, 0.02, 0.21, 0.0, 90.0, 10, rail_mat, mirror_x=mirror)
            _add_arc_band(cm, -0.5, -0.5, 0.02, 0.11, 0.02, 0.21, 0.0, 90.0, 6, rail_mat, mirror_x=mirror)
            _add_arc_band(cm, -0.5, -0.5, 0.11, 0.89, 0.00, 0.06, 14.0, 32.0, 3, "taupe_dark", mirror_x=mirror)
            _add_arc_band(cm, -0.5, -0.5, 0.11, 0.89, 0.00, 0.06, 58.0, 76.0, 3, "taupe_dark", mirror_x=mirror)
            for deg in (22.0, 68.0):
                th = math.radians(deg)
                rx = (0.985 * math.cos(th) - 0.5) * (-1.0 if mirror else 1.0)
                rz = 0.985 * math.sin(th) - 0.5
                cm.add_beveled_cylinder(rx, 0.115, rz, 0.022, 0.022, 0.024, radial=8, bevel=0.004, mat=accent_mat)
            cm.export_glb(os.path.join(out_dir, f"{cname}.glb"), grad_floor=gf, grad_top=gt)
            count += 1

        # 1d & 1e. End caps (-start on west -X, -end on east +X; belt runs East +X)
        for suffix, sign in (("-start", -1.0), ("-end", 1.0)):
            ename = f"{prefix}transport-belt{suffix}"
            em = Hero(ename)
            # Rounded roller nose & base plate
            cx = sign * 0.525
            em.add_beveled_cylinder(cx, 0.11, 0.0, 0.055, 0.055, 0.78, radial=10, bevel=0.012, mat="taupe_dark", rx=math.pi * 0.5)
            em.add_beveled_box(sign * 0.545, 0.055, 0.0, 0.10, 0.11, 0.88, bevel=0.018, segs=1, mat="slate_dark")
            # Cheek brackets & brass axle hubs at sides
            for sz in (-0.435, 0.435):
                em.add_beveled_box(sign * 0.545, 0.105, sz, 0.11, 0.21, 0.09, bevel=0.015, segs=1, mat=rail_mat)
                em.add_beveled_cylinder(sign * 0.545, 0.11, sz * 1.11, 0.028, 0.024, 0.026, radial=8, bevel=0.005, mat=accent_mat, rx=math.pi * 0.5)
            em.export_glb(os.path.join(out_dir, f"{ename}.glb"), grad_floor=gf, grad_top=gt)
            count += 1

    return count


# ---------------------------------------------------------------------------
# 2. Cozy Underground Belts (8 GLBs)
# ---------------------------------------------------------------------------

def _build_undergrounds(ctx):
    Hero = ctx["HeroBuilder"]
    out_dir = ctx["OUT_DIR"]
    gf, gt = (0.86, 0.84, 0.82), (1.0, 1.0, 0.99)
    count = 0

    for prefix, hood_mat, trim_mat, _accent in BELT_TIERS:
        for io_sfx, arrow_dir in (("-input", -1.0), ("-output", 1.0)):
            name = f"{prefix}underground-belt{io_sfx}"
            m = Hero(name)
            # South belt stub + rails (+Z 0.02..0.50) leading into/out of hood
            m.add_beveled_box(0.0, 0.11, 0.24, 0.78, 0.10, 0.52, bevel=0.015, segs=1, mat="belt_surface")
            m.add_beveled_box(0.0, 0.03, 0.36, 0.86, 0.06, 0.18, bevel=0.01, segs=1, mat="taupe_dark")
            for sx in (-0.435, 0.435):
                m.add_beveled_box(sx, 0.115, 0.26, 0.09, 0.19, 0.48, bevel=0.015, segs=1, mat=hood_mat)

            # Dark tunnel base & recessed shadow throat (-Z -0.46..+0.08)
            m.add_beveled_box(0.0, 0.04, -0.18, 0.92, 0.08, 0.58, bevel=0.015, segs=1, mat="slate_dark")
            m.add_beveled_box(0.0, 0.22, -0.10, 0.72, 0.34, 0.42, bevel=0.02, segs=1, mat="taupe_dark")

            # Sloped Cozy hood cheeks + vaulted roof (tallest over south mouth z=+0.08, sloping back north)
            for sx in (-0.43, 0.43):
                m.add_beveled_frustum_box(sx, 0.30, -0.18, 0.12, 0.60, 0.11, 0.54, 0.48, bevel=0.02, mat=hood_mat)
                m.add_beveled_cylinder(sx * 1.13, 0.24, -0.18, 0.03, 0.026, 0.026, radial=6, bevel=0.005, mat="brass", rz=math.pi * 0.5)
            # Sloped main hood canopy
            m.add_beveled_frustum_box(0.0, 0.46, -0.19, 0.94, 0.60, 0.80, 0.46, 0.24, bevel=0.035, mat=hood_mat, rx=0.22)
            # Protective cream arch lip over tunnel mouth (+Z 0.10)
            m.add_beveled_box(0.0, 0.44, 0.10, 0.86, 0.11, 0.09, bevel=0.02, segs=1, mat="cream")
            # Roof ribs + crisp directional chevron plaque
            for rz_rib in (-0.32, -0.06):
                _add_box(m, 0.0, 0.57 - rz_rib * 0.18, rz_rib, 0.74, 0.045, 0.06, mat="slate_dark", rx=0.22)
            for arm_s in (-1.0, 1.0):
                _add_box(m, arm_s * 0.11, 0.59, -0.19 - arrow_dir * 0.02, 0.24, 0.045, 0.075,
                         mat="cream", rx=0.22, ry=arm_s * arrow_dir * 0.58)
            m.export_glb(os.path.join(out_dir, f"{name}.glb"), grad_floor=gf, grad_top=gt)
            count += 1

    return count


# ---------------------------------------------------------------------------
# 3. Cozy Splitters (4 tiers 2x1 + 1x1 lane-splitter, 100% from scratch)
# ---------------------------------------------------------------------------

def _export_multinode_glb(ctx, nodes_spec, path, grad_floor=(0.86, 0.84, 0.82), grad_top=(1.0, 1.0, 0.99)):
    """Export multi-node Cozy glTF 2.0 GLB preserving child animation pivots & translations."""
    BinBuilder = ctx["BinBuilder"]
    PALETTE = ctx["PALETTE"]
    EMISSIVE = ctx.get("EMISSIVE", {})
    hex_to_linear = ctx["hex_to_linear"]
    write_glb = ctx["write_glb"]

    ys = []
    for _nname, trans, builder in nodes_spec:
        ty = float(trans[1])
        for tri_list in builder._tris.values():
            for t in tri_list:
                ys.extend((t[0][1] + ty, t[1][1] + ty, t[2][1] + ty))
    y_min = min(ys) if ys else 0.0
    y_max = max(ys) if ys else 1.0
    y_span = max(y_max - y_min, 0.25)

    bb = BinBuilder()
    out_mats = []
    mat_idx_map = {}
    gf = np.array(grad_floor, dtype=np.float32)
    gt = np.array(grad_top, dtype=np.float32)

    def get_mat_idx(mat_name):
        if mat_name in mat_idx_map:
            return mat_idx_map[mat_name]
        hex_c, rough, metal = PALETTE[mat_name]
        is_blend_glass = mat_name == "Glass"
        mat_doc = {
            "name": mat_name,
            "doubleSided": bool(is_blend_glass),
            "pbrMetallicRoughness": {
                "baseColorFactor": [*hex_to_linear(hex_c), 0.42 if is_blend_glass else 1.0],
                "metallicFactor": float(metal),
                "roughnessFactor": float(rough),
            },
        }
        if is_blend_glass:
            mat_doc["alphaMode"] = "BLEND"
        if mat_name in EMISSIVE:
            mat_doc["emissiveFactor"] = list(EMISSIVE[mat_name])
        idx = len(out_mats)
        out_mats.append(mat_doc)
        mat_idx_map[mat_name] = idx
        return idx

    gltf_nodes = []
    gltf_meshes = []
    for node_name, trans, builder in nodes_spec:
        tx, ty, tz = float(trans[0]), float(trans[1]), float(trans[2])
        prims = []
        for mat_name in sorted(builder._tris.keys()):
            tri_list = builder._tris[mat_name]
            if not tri_list:
                continue
            mat_i = get_mat_idx(mat_name)
            rows = []
            for p0, p1, p2, n0, n1, n2, uv0, uv1, uv2, ao0, ao1, ao2 in tri_list:
                for p, n, uv, ao in ((p0, n0, uv0, ao0), (p1, n1, uv1, ao1), (p2, n2, uv2, ao2)):
                    t_h = max(0.0, min(1.0, ((p[1] + ty) - y_min) / y_span))
                    t_s = t_h * t_h * (3.0 - 2.0 * t_h)
                    c_rgb = (gf * (1.0 - t_s) + gt * t_s) * ao
                    rows.append([
                        p[0], p[1], p[2],
                        n[0], n[1], n[2],
                        uv[0], uv[1],
                        c_rgb[0], c_rgb[1], c_rgb[2], 1.0,
                    ])
            rows_arr = np.array(rows, dtype=np.float32)
            unique, inverse = np.unique(rows_arr, axis=0, return_inverse=True)
            inverse = inverse.reshape(-1)
            attrs = {
                "POSITION": bb.add_accessor(unique[:, 0:3], "VEC3", with_minmax=True),
                "NORMAL": bb.add_accessor(unique[:, 3:6], "VEC3"),
                "TEXCOORD_0": bb.add_accessor(unique[:, 6:8], "VEC2"),
                "COLOR_0": bb.add_accessor(unique[:, 8:12], "VEC4"),
            }
            idx_arr = inverse.astype(np.uint16 if len(unique) < 65535 else np.uint32)
            prims.append({
                "attributes": attrs,
                "indices": bb.add_accessor(idx_arr, "SCALAR", target=34963),
                "material": mat_i,
                "mode": 4,
            })
        mesh_idx = len(gltf_meshes)
        gltf_meshes.append({"name": node_name, "primitives": prims})
        node_doc = {"name": node_name, "mesh": mesh_idx}
        if abs(tx) > 1e-6 or abs(ty) > 1e-6 or abs(tz) > 1e-6:
            node_doc["translation"] = [tx, ty, tz]
        gltf_nodes.append(node_doc)

    doc = {
        "asset": {"version": "2.0", "generator": ctx["GENERATOR"]},
        "scene": 0,
        "scenes": [{"name": "Scene", "nodes": list(range(len(gltf_nodes)))}],
        "nodes": gltf_nodes,
        "meshes": gltf_meshes,
        "materials": out_mats,
        "buffers": [{"byteLength": len(bb.buf)}],
        "bufferViews": bb.views,
        "accessors": bb.accessors,
    }
    write_glb(path, doc, bb.buf)


def _make_cozy_gear(Hero, node_name, outer_r, rim_mat="brass", cap_mat="cream"):
    g = Hero(node_name)
    g.add_beveled_cylinder(0.0, 0.0, 0.0, outer_r * 0.80, outer_r * 0.80, 0.042, radial=8, bevel=0.0, mat=rim_mat)
    for k in range(6):
        ang = k * math.tau / 6.0
        tx = math.cos(ang) * outer_r * 0.84
        tz = math.sin(ang) * outer_r * 0.84
        _add_box(g, tx, 0.0, tz, outer_r * 0.30, 0.034, outer_r * 0.24, mat=rim_mat, ry=-ang)
    g.add_beveled_cylinder(0.0, 0.008, 0.0, outer_r * 0.48, outer_r * 0.48, 0.040, radial=6, bevel=0.0, mat=cap_mat)
    g.add_beveled_cylinder(0.0, 0.014, 0.0, outer_r * 0.20, outer_r * 0.20, 0.044, radial=6, bevel=0.0, mat="slate_dark")
    return g


def _make_cozy_crank(Hero, node_name, arm_dir, reach=0.20, arm_mat="cream", cap_mat="brass"):
    c = Hero(node_name)
    c.add_beveled_cylinder(0.0, 0.0, 0.0, 0.032, 0.032, 0.048, radial=6, bevel=0.0, mat=cap_mat)
    _add_box(c, arm_dir * reach * 0.50, 0.006, 0.0, reach, 0.034, 0.046, mat=arm_mat)
    c.add_beveled_cylinder(arm_dir * reach * 0.90, 0.012, 0.0, 0.022, 0.022, 0.038, radial=6, bevel=0.0, mat="slate_dark")
    return c


def _build_splitters(ctx):
    Hero = ctx["HeroBuilder"]
    out_dir = ctx["OUT_DIR"]
    gf, gt = (0.86, 0.84, 0.82), (1.0, 1.0, 0.99)
    count = 0

    for prefix, rail_mat, shade_mat, accent_mat in BELT_TIERS:
        sname = f"{prefix}splitter"
        body = Hero("body")

        # 1. Twin Cozy belt surfaces (exact alignment with transport-belt tracks at x = +/-0.50, y_top = 0.16)
        for lx in (-0.50, 0.50):
            body.add_beveled_box(lx, 0.11, 0.0, 0.78, 0.10, 1.00, bevel=0.015, segs=1, mat="belt_surface")

        # 2. Ground sleepers & center bridge sill cleanly resting at y = 0.0
        for sz in (-0.34, 0.34):
            _add_box(body, 0.0, 0.03, sz, 1.88, 0.06, 0.14, mat="taupe_dark")
        _add_box(body, 0.0, 0.03, 0.0, 1.94, 0.06, 0.44, mat="taupe_dark")

        # 3. Outer beveled rails & center lane divider (exact match to Cozy belts)
        for sx in (-1.0, 1.0):
            body.add_beveled_box(sx * 0.935, 0.115, 0.0, 0.09, 0.19, 1.00, bevel=0.015, segs=1, mat=rail_mat)
            _add_box(body, sx * 0.982, 0.115, 0.0, 0.02, 0.07, 0.96, mat=shade_mat)
            for bz in (-0.34, 0.34):
                body.add_beveled_cylinder(sx * 0.988, 0.115, bz, 0.024, 0.020, 0.025, radial=6, bevel=0.0, mat=accent_mat, rz=math.pi * 0.5)
        body.add_beveled_box(0.0, 0.115, 0.0, 0.12, 0.19, 1.00, bevel=0.015, segs=1, mat=rail_mat)

        # 4. Sculpted three-pier Cozy bridge arches (clear vaulted portals at x = +/-0.50)
        for px, pw_foot, pw_cheek in ((-0.91, 0.16, 0.14), (0.0, 0.18, 0.16), (0.91, 0.16, 0.14)):
            _add_box(body, px, 0.09, 0.0, pw_foot, 0.18, 0.54, mat="slate_dark")
            _add_box(body, px, 0.30, 0.0, pw_cheek, 0.30, 0.50, mat=rail_mat)

        # Side axle bosses & brass caps
        for sx in (-1.0, 1.0):
            body.add_beveled_cylinder(sx * 0.975, 0.30, 0.0, 0.085, 0.075, 0.06, radial=8, bevel=0.0, mat="slate_dark", rz=math.pi * 0.5)
            body.add_beveled_cylinder(sx * 0.995, 0.30, 0.0, 0.045, 0.042, 0.04, radial=6, bevel=0.0, mat=accent_mat, rz=math.pi * 0.5)

        # 5. Vaulted Cozy bridge canopy, cream portal brow lips & recessed top gearbox tray
        body.add_beveled_frustum_box(0.0, 0.48, 0.0, 1.92, 0.54, 1.76, 0.46, 0.14, bevel=0.03, mat=rail_mat)
        for pz in (-0.265, 0.265):
            # Signature Cozy cream arch brow spanning north & south faces
            body.add_beveled_box(0.0, 0.435, pz, 1.74, 0.068, 0.055, bevel=0.014, segs=1, mat="cream")
        # Dark mechanical tray on top + warm cream side caps
        _add_box(body, 0.0, 0.542, 0.0, 1.56, 0.042, 0.34, mat="slate_dark")
        for sx in (-0.82, 0.82):
            _add_box(body, sx, 0.550, 0.0, 0.10, 0.048, 0.36, mat="cream_warm")
        # Front south guide rod + end collars (rail for sliding shuttle)
        body.add_beveled_cylinder(0.0, 0.475, 0.295, 0.022, 0.022, 1.56, radial=6, bevel=0.0, mat="steel_soft", rz=math.pi * 0.5)
        for cx in (-0.77, 0.77):
            body.add_beveled_cylinder(cx, 0.475, 0.295, 0.036, 0.036, 0.05, radial=6, bevel=0.0, mat=accent_mat, rz=math.pi * 0.5)
        # Subtle North-pointing cream chevron badge on center pier canopy
        for arm_s in (-1.0, 1.0):
            _add_box(body, arm_s * 0.065, 0.495, -0.262, 0.14, 0.038, 0.035, mat="cream", ry=arm_s * 0.58)
            _add_box(body, arm_s * 0.065, 0.495, 0.262, 0.14, 0.038, 0.035, mat="slate_dark", ry=arm_s * 0.58)

        # 6. Animated child nodes matching model_library.gd's splitter rigs
        gear_w = _make_cozy_gear(Hero, "anim_spin_gear", 0.155, rim_mat=accent_mat, cap_mat="cream")
        gear_c = _make_cozy_gear(Hero, "anim_spin_gear.001", 0.175, rim_mat="brass", cap_mat="cream")
        gear_e = _make_cozy_gear(Hero, "anim_spin_gear.002", 0.155, rim_mat=accent_mat, cap_mat="cream")

        crank_wa = _make_cozy_crank(Hero, "anim_crank_split_wa", 1.0, reach=0.20, arm_mat="cream", cap_mat=accent_mat)
        crank_wb = _make_cozy_crank(Hero, "anim_crank_split_wb", -1.0, reach=0.20, arm_mat="cream", cap_mat=accent_mat)
        crank_ea = _make_cozy_crank(Hero, "anim_crank_split_ea", 1.0, reach=0.20, arm_mat="cream", cap_mat=accent_mat)
        crank_eb = _make_cozy_crank(Hero, "anim_crank_split_eb", -1.0, reach=0.20, arm_mat="cream", cap_mat=accent_mat)

        rack = Hero("anim_slide_split_rack")
        _add_box(rack, 0.0, 0.0, 0.0, 0.17, 0.10, 0.07, mat=accent_mat)
        _add_box(rack, 0.0, 0.045, 0.0, 0.11, 0.035, 0.055, mat="cream")

        nodes_spec = [
            ("anim_crank_split_ea", (0.28, 0.620, -0.04), crank_ea),
            ("anim_crank_split_eb", (0.72, 0.620, -0.04), crank_eb),
            ("anim_crank_split_wa", (-0.72, 0.620, 0.04), crank_wa),
            ("anim_crank_split_wb", (-0.28, 0.620, 0.04), crank_wb),
            ("anim_slide_split_rack", (0.45, 0.475, 0.305), rack),
            ("anim_spin_gear", (-0.50, 0.580, 0.0), gear_w),
            ("anim_spin_gear.001", (0.0, 0.580, 0.0), gear_c),
            ("anim_spin_gear.002", (0.50, 0.580, 0.0), gear_e),
            ("body", (0.0, 0.0, 0.0), body),
        ]
        _export_multinode_glb(ctx, nodes_spec, os.path.join(out_dir, f"{sname}.glb"), grad_floor=gf, grad_top=gt)
        count += 1

    # 7. 1x1 Cozy lane-splitter (yellow belt tier)
    lbody = Hero("body")
    lbody.add_beveled_box(0.0, 0.11, 0.0, 0.78, 0.10, 1.00, bevel=0.015, segs=1, mat="belt_surface")
    for sz in (-0.34, 0.0, 0.34):
        lbody.add_beveled_box(0.0, 0.03, sz, 0.86, 0.06, 0.14 if sz != 0.0 else 0.40, bevel=0.01, segs=1, mat="taupe_dark")
    for sx in (-1.0, 1.0):
        lbody.add_beveled_box(sx * 0.435, 0.115, 0.0, 0.09, 0.19, 1.00, bevel=0.015, segs=1, mat="butter")
        lbody.add_beveled_box(sx * 0.482, 0.115, 0.0, 0.02, 0.07, 0.96, bevel=0.005, segs=1, mat="yellow_soft")
        lbody.add_beveled_box(sx * 0.42, 0.09, 0.0, 0.14, 0.18, 0.50, bevel=0.02, segs=1, mat="slate_dark")
        lbody.add_beveled_box(sx * 0.415, 0.28, 0.0, 0.13, 0.26, 0.46, bevel=0.022, segs=1, mat="butter")
        lbody.add_beveled_cylinder(sx * 0.485, 0.28, 0.0, 0.06, 0.055, 0.05, radial=8, bevel=0.008, mat="brass", rz=math.pi * 0.5)
    lbody.add_beveled_frustum_box(0.0, 0.45, 0.0, 0.94, 0.50, 0.82, 0.42, 0.13, bevel=0.028, mat="butter")
    for pz in (-0.245, 0.245):
        lbody.add_beveled_box(0.0, 0.405, pz, 0.80, 0.06, 0.05, bevel=0.012, segs=1, mat="cream")
    lbody.add_beveled_box(0.0, 0.508, 0.0, 0.66, 0.038, 0.30, bevel=0.008, segs=1, mat="slate_dark")
    l_gear = _make_cozy_gear(Hero, "anim_spin_gear", 0.14, rim_mat="brass", cap_mat="cream")
    l_crank_w = _make_cozy_crank(Hero, "anim_crank_split_wa", 1.0, reach=0.16, arm_mat="cream", cap_mat="brass")
    l_crank_e = _make_cozy_crank(Hero, "anim_crank_split_wb", -1.0, reach=0.16, arm_mat="cream", cap_mat="brass")
    _export_multinode_glb(
        ctx,
        [
            ("anim_crank_split_wa", (-0.23, 0.585, 0.0), l_crank_w),
            ("anim_crank_split_wb", (0.23, 0.585, 0.0), l_crank_e),
            ("anim_spin_gear", (0.0, 0.545, 0.0), l_gear),
            ("body", (0.0, 0.0, 0.0), lbody),
        ],
        os.path.join(out_dir, "lane-splitter.glb"),
        grad_floor=gf,
        grad_top=gt,
    )
    count += 1
    return count


# ---------------------------------------------------------------------------
# 4. Cozy Rigged Inserters (6 tiers matching client/scripts/world/model_rig.gd)
# ---------------------------------------------------------------------------

def _export_skinned_inserter(ctx, name, joints, part_builders, path):
    """Build single-primitive skinned glTF 2.0 inserter with embedded Cozy palette PNG texture.

    model_library.gd splits skinned inserters on primitive 0 only (`_rig_cut.is_empty()`), and
    strips vertex colors on untextured modeller rigs. Combining all bones into ONE primitive
    backed by an embedded palette PNG ensures every arm segment and pincer animates via IK
    while preserving crisp multi-tone Cozy colors.
    """
    BinBuilder = ctx["BinBuilder"]
    PALETTE = ctx["PALETTE"]
    hex_to_srgb = ctx.get("hex_to_srgb")
    write_glb = ctx["write_glb"]

    if hex_to_srgb is None:
        def hex_to_srgb(h):
            h = h.lstrip("#")
            return [int(h[0:2], 16) / 255.0, int(h[2:4], 16) / 255.0, int(h[4:6], 16) / 255.0]

    # Collect height range and distinct materials across all parts
    ys = []
    used_mats = set()
    all_items = []
    for builder, j_idx in part_builders:
        for mat_name, tri_list in builder._tris.items():
            if not tri_list:
                continue
            used_mats.add(mat_name)
            for tri in tri_list:
                ys.extend((tri[0][1], tri[1][1], tri[2][1]))
                all_items.append((tri, j_idx, mat_name))

    y_min = min(ys) if ys else 0.0
    y_span = max((max(ys) if ys else 1.0) - y_min, 0.25)
    mat_list = sorted(used_mats)
    mat_idx_map = {m: i for i, m in enumerate(mat_list)}
    n_mats = max(len(mat_list), 1)

    # Build (n_mats*16) x 16 RGB palette PNG: column = material, row = vertical Cozy shading
    swatch_w, img_h = 16, 16
    tex_arr = np.zeros((img_h, n_mats * swatch_w, 3), dtype=np.uint8)
    for mi, mname in enumerate(mat_list):
        hex_c = "#FFA648" if mname == "hearth_glow" else PALETTE[mname][0]
        srgb = np.array(hex_to_srgb(hex_c), dtype=np.float32)
        for row in range(img_h):
            t_v = 1.0 - (row / float(img_h - 1))
            t_s = t_v * t_v * (3.0 - 2.0 * t_v)
            shade = 1.0 if mname == "hearth_glow" else (0.85 + 0.15 * t_s)
            rgb_u8 = np.round(np.clip(srgb * shade, 0.0, 1.0) * 255.0).astype(np.uint8)
            tex_arr[row, mi * swatch_w:(mi + 1) * swatch_w, :] = rgb_u8
    png_buf = io.BytesIO()
    Image.fromarray(tex_arr, mode="RGB").save(png_buf, format="PNG", optimize=True)
    png_bytes = png_buf.getvalue()

    rows = []
    j_col = []
    for (p0, p1, p2, n0, n1, n2, _uv0, _uv1, _uv2, _ao0, _ao1, _ao2), j_idx, mat_name in all_items:
        u_mid = (mat_idx_map[mat_name] + 0.5) / float(n_mats)
        for p, n in ((p0, n0), (p1, n1), (p2, n2)):
            t_h = max(0.0, min(1.0, (p[1] - y_min) / y_span))
            v_coord = 0.94 - 0.88 * t_h
            rows.append([p[0], p[1], p[2], n[0], n[1], n[2], u_mid, v_coord])
            j_col.append(j_idx)

    n_verts = len(rows)
    rows_arr = np.array(rows, dtype=np.float32)
    joints_arr = np.zeros((n_verts, 4), dtype=np.uint8)
    joints_arr[:, 0] = np.array(j_col, dtype=np.uint8)
    weights_arr = np.zeros((n_verts, 4), dtype=np.float32)
    weights_arr[:, 0] = 1.0
    indices_arr = np.arange(n_verts, dtype=np.uint16 if n_verts < 65535 else np.uint32)

    bb = BinBuilder()
    attrs = {
        "POSITION": bb.add_accessor(rows_arr[:, 0:3], "VEC3", with_minmax=True),
        "NORMAL": bb.add_accessor(rows_arr[:, 3:6], "VEC3"),
        "TEXCOORD_0": bb.add_accessor(rows_arr[:, 6:8], "VEC2"),
        "JOINTS_0": bb.add_accessor(joints_arr, "VEC4"),
        "WEIGHTS_0": bb.add_accessor(weights_arr, "VEC4"),
    }
    prim = {
        "attributes": attrs,
        "indices": bb.add_accessor(indices_arr, "SCALAR", target=34963),
        "material": 0,
        "mode": 4,
    }
    png_bv = bb.add_view(png_bytes, target=None)

    # Compute local translations & column-major inverse bind matrices
    world_pos = [np.array(pos, dtype=np.float32) for _jname, _par, pos, _ch in joints]
    nodes = []
    ibms = []
    for ji, (jname, parent_i, pos, children) in enumerate(joints):
        w = world_pos[ji]
        rel = w if parent_i < 0 else (w - world_pos[parent_i])
        nd = {"name": jname}
        if np.linalg.norm(rel) > 1e-6:
            nd["translation"] = [float(rel[0]), float(rel[1]), float(rel[2])]
        if children:
            nd["children"] = list(children)
        nodes.append(nd)
        ibm = np.eye(4, dtype=np.float32)
        ibm[3, 0] = -w[0]
        ibm[3, 1] = -w[1]
        ibm[3, 2] = -w[2]
        ibms.append(ibm)

    mesh_node_idx = len(nodes)
    nodes.append({"name": name, "mesh": 0, "skin": 0})
    ibm_acc = bb.add_accessor(np.stack(ibms, axis=0), "MAT4", target=None)

    doc = {
        "asset": {"version": "2.0", "generator": ctx["GENERATOR"]},
        "scene": 0,
        "scenes": [{"name": "Scene", "nodes": [mesh_node_idx, 0]}],
        "nodes": nodes,
        "meshes": [{"name": name, "primitives": [prim]}],
        "skins": [{"joints": list(range(len(joints))), "skeleton": 0, "inverseBindMatrices": ibm_acc}],
        "samplers": [{"magFilter": 9729, "minFilter": 9729, "wrapS": 33071, "wrapT": 33071}],
        "images": [{"bufferView": png_bv, "mimeType": "image/png"}],
        "textures": [{"sampler": 0, "source": 0}],
        "materials": [{
            "name": "cozy_inserter",
            "doubleSided": False,
            "pbrMetallicRoughness": {
                "baseColorTexture": {"index": 0},
                "baseColorFactor": [1.0, 1.0, 1.0, 1.0],
                "metallicFactor": 0.04,
                "roughnessFactor": 0.84,
            },
        }],
        "buffers": [{"byteLength": len(bb.buf)}],
        "bufferViews": bb.views,
        "accessors": bb.accessors,
    }
    write_glb(path, doc, bb.buf)


def _build_inserters(ctx):
    Hero = ctx["HeroBuilder"]
    out_dir = ctx["OUT_DIR"]

    # (name, base_mat, arm_mat, trim_mat, claw_mat, reach_scale, burner)
    specs_list = [
        ("burner-inserter", "taupe_dark", "brass", "terracotta", "slate_dark", 1.0, True),
        ("inserter", "butter", "yellow_soft", "brass", "slate_dark", 1.0, False),
        ("long-handed-inserter", "coral", "terracotta", "cream", "slate_dark", 1.5, False),
        ("fast-inserter", "sky_chest", "sky", "cream", "slate_dark", 1.0, False),
        ("bulk-inserter", "mint_bright", "sage", "brass", "slate_dark", 1.0, False),
        ("stack-inserter", "cream", "yellow_soft", "brass", "slate_dark", 1.0, False),
    ]

    count = 0
    for name, base_mat, arm_mat, trim_mat, claw_mat, rscale, is_burner in specs_list:
        y_elbow = 0.30 + 0.70 * rscale
        y_wrist = y_elbow + 0.82 * rscale

        joints = (
            ("Base", -1, (0.0, 0.0, 0.0), [1]),
            ("Rotation", 0, (0.0, 0.14, 0.0), [2]),
            ("Lower Arm", 1, (0.0, 0.30, 0.0), [3]),
            ("Upper Arm", 2, (0.0, y_elbow, 0.0), [4, 5]),
            ("Pincer1", 3, (0.0, y_wrist, 0.0), []),
            ("Pincer2", 3, (0.0, y_wrist, 0.0), []),
        )

        # Joint 0: Base plinth + 4 splayed feet (North -Z reaches -0.52 so ModelRig.facing() stays North)
        b0 = Hero(f"{name}_base")
        b0.add_beveled_box(0.0, 0.075, 0.0, 0.56, 0.15, 0.56, bevel=0.03, segs=1, mat=base_mat)
        _add_box(b0, 0.0, 0.055, -0.34, 0.24, 0.11, 0.36, mat="slate_dark")
        _add_box(b0, 0.0, 0.055, 0.28, 0.24, 0.11, 0.26, mat="slate_dark")
        for sx in (-0.30, 0.30):
            _add_box(b0, sx, 0.055, 0.0, 0.26, 0.11, 0.22, mat="slate_dark")
        if is_burner:
            b0.add_beveled_box(0.0, 0.15, 0.20, 0.34, 0.18, 0.22, bevel=0.025, segs=1, mat="terracotta")
            _add_box(b0, 0.0, 0.13, 0.315, 0.18, 0.08, 0.03, mat="hearth_glow")

        # Joint 1: Rotation turntable + brass gear collar + shoulder clevis
        b1 = Hero(f"{name}_turn")
        b1.add_beveled_cylinder(0.0, 0.20, 0.0, 0.24, 0.22, 0.12, radial=10, bevel=0.02, mat="brass")
        b1.add_beveled_cylinder(0.0, 0.28, 0.0, 0.19, 0.17, 0.10, radial=10, bevel=0.02, mat=base_mat)
        for sx in (-0.095, 0.095):
            _add_box(b1, sx, 0.31, 0.0, 0.05, 0.14, 0.16, mat=trim_mat)

        # Joint 2: Lower Arm + hydraulic accent strut + shoulder drum
        b2 = Hero(f"{name}_lower")
        thick = 0.068 if name in ("bulk-inserter", "stack-inserter") else 0.054
        b2.add_beveled_cylinder(0.0, 0.30, 0.0, 0.088, 0.088, 0.24, radial=8, bevel=0.015, mat="brass", rz=math.pi * 0.5)
        b2.add_beveled_frustum_box(0.0, (0.30 + y_elbow) * 0.5, 0.0, thick * 2.1, thick * 2.1, thick * 1.7, thick * 1.7, y_elbow - 0.30, bevel=0.018, mat=arm_mat)
        b2.add_beveled_cylinder(0.0, (0.30 + y_elbow) * 0.5, 0.065, 0.026, 0.026, (y_elbow - 0.36), radial=6, bevel=0.006, mat=trim_mat)

        # Joint 3: Upper Arm + elbow drum + forearm + wrist yoke
        b3 = Hero(f"{name}_upper")
        b3.add_beveled_cylinder(0.0, y_elbow, 0.0, 0.078, 0.078, 0.21, radial=8, bevel=0.015, mat="brass", rz=math.pi * 0.5)
        b3.add_beveled_frustum_box(0.0, (y_elbow + y_wrist) * 0.5, 0.0, thick * 1.8, thick * 1.8, thick * 1.4, thick * 1.4, y_wrist - y_elbow, bevel=0.015, mat=arm_mat)
        _add_box(b3, 0.0, y_wrist - 0.02, 0.0, 0.26, 0.07, 0.12, mat=trim_mat)

        # Joints 4 & 5: Pincer1 (-X) and Pincer2 (+X), clear of HELD_HALF (0.10) for crisp grip angles
        p1 = Hero(f"{name}_p1")
        p2 = Hero(f"{name}_p2")
        pad_w = 0.072 if name in ("bulk-inserter", "stack-inserter") else 0.056
        cx_base = 0.155 if name in ("bulk-inserter", "stack-inserter") else 0.145
        for p_b, side in ((p1, -1.0), (p2, 1.0)):
            _add_box(p_b, side * cx_base, y_wrist + 0.09, 0.0, pad_w, 0.17, 0.09, mat=claw_mat, rz=side * 0.12)
            _add_box(p_b, side * (cx_base - 0.015), y_wrist + 0.21, 0.0, pad_w * 0.84, 0.12, 0.08, mat=trim_mat, rz=-side * 0.22)

        _export_skinned_inserter(
            ctx, name, joints,
            ((b0, 0), (b1, 1), (b2, 2), (b3, 3), (p1, 4), (p2, 5)),
            os.path.join(out_dir, f"{name}.glb"),
        )
        count += 1

    return count


# ---------------------------------------------------------------------------
# 5. Cozy Stone Walls & Gate Connectors (31 GLBs)
# ---------------------------------------------------------------------------

def _build_wall_arm(m, d):
    if d == "n":
        _add_box(m, 0.0, 0.13, -0.34, 0.64, 0.26, 0.32, mat="stone_dark")
        _add_box(m, 0.0, 0.70, -0.34, 0.56, 0.90, 0.32, mat="stone")
        _add_box(m, 0.0, 1.04, -0.34, 0.58, 0.10, 0.32, mat="terracotta")
        m.add_beveled_box(0.0, 1.24, -0.34, 0.62, 0.22, 0.32, bevel=0.035, segs=1, mat="stone_light")
    elif d == "s":
        _add_box(m, 0.0, 0.13, 0.34, 0.64, 0.26, 0.32, mat="stone_dark")
        _add_box(m, 0.0, 0.70, 0.34, 0.56, 0.90, 0.32, mat="stone")
        _add_box(m, 0.0, 1.04, 0.34, 0.58, 0.10, 0.32, mat="terracotta")
        m.add_beveled_box(0.0, 1.24, 0.34, 0.62, 0.22, 0.32, bevel=0.035, segs=1, mat="stone_light")
    elif d == "e":
        _add_box(m, 0.34, 0.13, 0.0, 0.32, 0.26, 0.64, mat="stone_dark")
        _add_box(m, 0.34, 0.70, 0.0, 0.32, 0.90, 0.56, mat="stone")
        _add_box(m, 0.34, 1.04, 0.0, 0.32, 0.10, 0.58, mat="terracotta")
        m.add_beveled_box(0.34, 1.24, 0.0, 0.32, 0.22, 0.62, bevel=0.035, segs=1, mat="stone_light")
    elif d == "w":
        _add_box(m, -0.34, 0.13, 0.0, 0.32, 0.26, 0.64, mat="stone_dark")
        _add_box(m, -0.34, 0.70, 0.0, 0.32, 0.90, 0.56, mat="stone")
        _add_box(m, -0.34, 1.04, 0.0, 0.32, 0.10, 0.58, mat="terracotta")
        m.add_beveled_box(-0.34, 1.24, 0.0, 0.32, 0.22, 0.62, bevel=0.035, segs=1, mat="stone_light")


def _build_gate_bumper(m, d):
    if d == "n":
        m.add_beveled_box(0.0, 0.45, -0.44, 0.70, 0.88, 0.12, bevel=0.02, segs=1, mat="slate_dark")
        m.add_beveled_box(0.0, 0.96, -0.45, 0.36, 0.16, 0.10, bevel=0.015, segs=1, mat="brass")
        m.add_beveled_box(0.0, 1.08, -0.46, 0.20, 0.08, 0.08, bevel=0.01, segs=1, mat="lamp_warm")
    elif d == "s":
        m.add_beveled_box(0.0, 0.45, 0.44, 0.70, 0.88, 0.12, bevel=0.02, segs=1, mat="slate_dark")
        m.add_beveled_box(0.0, 0.96, 0.45, 0.36, 0.16, 0.10, bevel=0.015, segs=1, mat="brass")
        m.add_beveled_box(0.0, 1.08, 0.46, 0.20, 0.08, 0.08, bevel=0.01, segs=1, mat="lamp_warm")
    elif d == "e":
        m.add_beveled_box(0.44, 0.45, 0.0, 0.12, 0.88, 0.70, bevel=0.02, segs=1, mat="slate_dark")
        m.add_beveled_box(0.45, 0.96, 0.0, 0.10, 0.16, 0.36, bevel=0.015, segs=1, mat="brass")
        m.add_beveled_box(0.46, 1.08, 0.0, 0.08, 0.08, 0.20, bevel=0.01, segs=1, mat="lamp_warm")
    elif d == "w":
        m.add_beveled_box(-0.44, 0.45, 0.0, 0.12, 0.88, 0.70, bevel=0.02, segs=1, mat="slate_dark")
        m.add_beveled_box(-0.45, 0.96, 0.0, 0.10, 0.16, 0.36, bevel=0.015, segs=1, mat="brass")
        m.add_beveled_box(-0.46, 1.08, 0.0, 0.08, 0.08, 0.20, bevel=0.01, segs=1, mat="lamp_warm")


def _build_stone_walls(ctx):
    Hero = ctx["HeroBuilder"]
    out_dir = ctx["OUT_DIR"]
    gf, gt = (0.86, 0.84, 0.82), (1.0, 1.0, 0.99)

    all_pieces = ["stone-wall"] + [f"stone-wall-{s}" for s in (WALL_DIRS + WALL_FILLS + WALL_GATES)]
    count = 0

    for full_name in all_pieces:
        m = Hero(full_name)
        shape = "" if full_name == "stone-wall" else full_name[len("stone-wall-"):]
        is_fill = shape.endswith("-fill")
        if is_fill:
            dirs_str = shape[:-5]
        elif shape == "gate-ns":
            dirs_str = ""
        elif shape == "gate-ew":
            dirs_str = ""
        elif shape.startswith("gate-single-"):
            dirs_str = ""
        elif shape.startswith("gate-"):
            # gate-n connects north gate, wall runs south (and vice versa)
            opposite = {"n": "s", "s": "n", "e": "w", "w": "e"}
            dirs_str = opposite[shape[5:]]
        elif shape == "pylon" or shape == "":
            dirs_str = ""
        else:
            dirs_str = shape

        # Central Cozy beveled ashlar stone pier
        m.add_beveled_box(0.0, 0.14, 0.0, 0.72, 0.28, 0.72, bevel=0.04, segs=1, mat="stone_dark")
        m.add_beveled_box(0.0, 0.71, 0.0, 0.64, 0.90, 0.64, bevel=0.04, segs=1, mat="stone")
        m.add_beveled_box(0.0, 1.04, 0.0, 0.66, 0.10, 0.66, bevel=0.02, segs=1, mat="terracotta")
        m.add_beveled_box(0.0, 1.25, 0.0, 0.70, 0.24, 0.70, bevel=0.045, segs=1, mat="stone_light")
        if shape in ("", "pylon"):
            m.add_beveled_box(0.0, 1.40, 0.0, 0.36, 0.08, 0.36, bevel=0.02, segs=1, mat="brass")

        for ch in ("n", "e", "s", "w"):
            if ch in dirs_str:
                _build_wall_arm(m, ch)

        if is_fill:
            # SE courtyard masonry infill bridging a 2x2 wall block cleanly within specs (cx,cz<=0.30)
            _add_box(m, 0.42, 0.13, 0.42, 0.56, 0.26, 0.56, mat="stone_dark")
            _add_box(m, 0.42, 0.68, 0.42, 0.50, 0.86, 0.50, mat="stone")
            m.add_beveled_box(0.42, 1.20, 0.42, 0.54, 0.20, 0.54, bevel=0.035, segs=1, mat="stone_light")

        if shape in ("gate-n", "gate-e", "gate-s", "gate-w"):
            _build_gate_bumper(m, shape[5:])
        elif shape.startswith("gate-single-"):
            _build_gate_bumper(m, shape[12:])
        elif shape == "gate-ns":
            _build_gate_bumper(m, "n")
            _build_gate_bumper(m, "s")
        elif shape == "gate-ew":
            _build_gate_bumper(m, "e")
            _build_gate_bumper(m, "w")

        m.export_glb(os.path.join(out_dir, f"{full_name}.glb"), grad_floor=gf, grad_top=gt)
        count += 1

    return count


# ---------------------------------------------------------------------------
# 6. Cozy Faceted Ore & Mineral Clusters (entities + unified base/variant items)
# ---------------------------------------------------------------------------

def _add_faceted_chunk(builder, cx, cy, cz, rx, ry, rz, sides, mat, ry_ang=0.0, tilt_x=0.0, tilt_z=0.0, flat_top=0.74, waist=1.10, seed=0):
    """Add a crisp, flat-faceted chunky Cozy rock or crystal prism with broad top plateau."""
    R = _rot_mat(tilt_x, ry_ang, tilt_z)
    ctr = np.array([cx, cy, cz], dtype=np.float64)
    angles = np.linspace(0.0, math.tau, sides, endpoint=False)
    rings = [
        (-0.50 * ry, 0.76, 0.88),
        (-0.08 * ry, waist, 0.96),
        (0.32 * ry, flat_top * 1.06, 1.00),
        (0.50 * ry, flat_top * 0.78, 1.00),
    ]
    ring_pts = []
    for y_loc, scale_r, ao_v in rings:
        pts = []
        for k, th in enumerate(angles):
            jit = 1.0 + 0.07 * math.sin(seed * 3.1 + k * 2.3 + y_loc * 11.0)
            pt = ctr + R @ np.array([rx * scale_r * jit * math.cos(th), y_loc, rz * scale_r * jit * math.sin(th)], dtype=np.float64)
            pts.append((pt, ao_v))
        ring_pts.append(pts)

    for ri in range(len(ring_pts) - 1):
        rA, rB = ring_pts[ri], ring_pts[ri + 1]
        for k in range(sides):
            kn = (k + 1) % sides
            p0, a0 = rA[k]
            p1, a1 = rB[k]
            p2, a2 = rB[kn]
            p3, a3 = rA[kn]
            fn = _norm(np.cross(p1 - p0, p3 - p0))
            if np.dot(fn, ((p0 + p2) * 0.5) - ctr) < 0.0:
                fn = -fn
            builder._emit_quad(mat, p0, p1, p2, p3, fn, fn, fn, fn, ao=(a0, a1, a2, a3))

    c_bot = ctr + R @ np.array([0.0, -0.50 * ry, 0.0], dtype=np.float64)
    n_bot = R @ np.array([0.0, -1.0, 0.0], dtype=np.float64)
    for k in range(sides):
        kn = (k + 1) % sides
        p1, a1 = ring_pts[0][k]
        p2, a2 = ring_pts[0][kn]
        builder._add_tri(mat, c_bot, p1, p2, n_bot, n_bot, n_bot, ao=(0.88, a1, a2))

    c_top = ctr + R @ np.array([0.0, 0.50 * ry, 0.0], dtype=np.float64)
    n_top = R @ np.array([0.0, 1.0, 0.0], dtype=np.float64)
    for k in range(sides):
        kn = (k + 1) % sides
        p1, a1 = ring_pts[-1][k]
        p2, a2 = ring_pts[-1][kn]
        builder._add_tri(mat, c_top, p2, p1, n_top, n_top, n_top, ao=(1.0, a2, a1))


def _normalize_mineral_cluster(builder, target_h, max_half_xz):
    """Center XZ at origin, seat y_min = 0.0, normalize height & XZ footprint."""
    xs = [t[i][0] for tris in builder._tris.values() for t in tris for i in (0, 1, 2)]
    ys = [t[i][1] for tris in builder._tris.values() for t in tris for i in (0, 1, 2)]
    zs = [t[i][2] for tris in builder._tris.values() for t in tris for i in (0, 1, 2)]
    if not xs:
        return
    cx = 0.5 * (min(xs) + max(xs))
    cz = 0.5 * (min(zs) + max(zs))
    min_y = min(ys)
    span_y = max(max(ys) - min_y, 1e-5)
    sy = target_h / span_y if target_h else 1.0
    half_xz = max(max(abs(x - cx) for x in xs), max(abs(z - cz) for z in zs), 1e-5)
    sxz = min(1.0, max_half_xz / half_xz) if max_half_xz else 1.0

    for tris in builder._tris.values():
        for idx, tri in enumerate(tris):
            p0, p1, p2 = tri[0].copy(), tri[1].copy(), tri[2].copy()
            for p in (p0, p1, p2):
                p[0] = (p[0] - cx) * sxz
                p[1] = (p[1] - min_y) * sy
                p[2] = (p[2] - cz) * sxz
            tris[idx] = (p0, p1, p2, *tri[3:])


def _build_mineral_cluster(ctx, name, style, mats, variant_idx, out_path, is_item=True):
    Hero = ctx["HeroBuilder"]
    m = Hero(name)
    m_main, m_hi, m_dark = mats

    # Rotation & offset variations across variant_idx = 0..3 within the SAME mineral style
    rot_base = (0.0, 1.35, 2.70, 4.15)[variant_idx % 4]
    mirror_s = -1.0 if (variant_idx % 2 == 1) else 1.0

    if style == "crystal":
        # Sulfur / uranium / holmium / biosulfur: faceted bright prism cluster with broad center top
        _add_faceted_chunk(m, 0.0, 0.044, 0.0, 0.068, 0.088, 0.062, 6, m_main, ry_ang=rot_base, tilt_x=0.05, flat_top=0.72, waist=1.06, seed=1 + variant_idx)
        _add_faceted_chunk(m, 0.015 * mirror_s, 0.050, -0.01, 0.044, 0.072, 0.040, 5, m_hi, ry_ang=rot_base + 0.7, tilt_z=-0.12 * mirror_s, flat_top=0.74, waist=1.02, seed=5 + variant_idx)
        _add_faceted_chunk(m, -0.062 * mirror_s, 0.032, 0.035, 0.046, 0.064, 0.042, 5, m_dark, ry_ang=rot_base + 1.4, tilt_z=0.18 * mirror_s, flat_top=0.68, waist=1.08, seed=9 + variant_idx)
        _add_faceted_chunk(m, 0.056 * mirror_s, 0.028, 0.042, 0.040, 0.056, 0.038, 6, m_main, ry_ang=rot_base + 2.2, tilt_x=0.14, flat_top=0.70, waist=1.05, seed=13 + variant_idx)
    elif style == "cobble":
        # Stone / calcite: broad stepped limestone cobble slabs
        _add_faceted_chunk(m, 0.0, 0.040, 0.0, 0.095, 0.080, 0.082, 6, m_main, ry_ang=rot_base, flat_top=0.82, waist=1.08, seed=2 + variant_idx)
        _add_faceted_chunk(m, -0.030 * mirror_s, 0.050, -0.015, 0.062, 0.066, 0.056, 6, m_hi, ry_ang=rot_base + 0.5, tilt_x=-0.06, flat_top=0.84, waist=1.06, seed=6 + variant_idx)
        _add_faceted_chunk(m, 0.062 * mirror_s, 0.026, 0.038, 0.054, 0.052, 0.048, 5, m_dark, ry_ang=rot_base + 1.8, flat_top=0.76, waist=1.10, seed=10 + variant_idx)
    elif style == "anthracite":
        # Coal / carbon: crisp angular fractured dark chunks
        _add_faceted_chunk(m, 0.0, 0.042, 0.0, 0.086, 0.084, 0.076, 5, m_main, ry_ang=rot_base, tilt_z=0.08 * mirror_s, flat_top=0.72, waist=1.15, seed=3 + variant_idx)
        _add_faceted_chunk(m, 0.035 * mirror_s, 0.048, -0.020, 0.052, 0.068, 0.048, 5, m_hi, ry_ang=rot_base + 1.1, tilt_x=-0.10, flat_top=0.70, waist=1.12, seed=7 + variant_idx)
        _add_faceted_chunk(m, -0.058 * mirror_s, 0.028, 0.032, 0.052, 0.056, 0.046, 5, m_dark, ry_ang=rot_base + 2.3, tilt_z=0.14 * mirror_s, flat_top=0.72, waist=1.12, seed=11 + variant_idx)
    elif style == "cubic_ore":
        # Iron-ore / tungsten-ore / ice: blocky 4-sided crystal cubes nestled cleanly
        _add_faceted_chunk(m, -0.015 * mirror_s, 0.042, 0.0, 0.076, 0.084, 0.076, 4, m_main, ry_ang=rot_base + 0.35, tilt_x=0.06, flat_top=0.86, waist=1.02, seed=4 + variant_idx)
        _add_faceted_chunk(m, 0.038 * mirror_s, 0.046, -0.022, 0.052, 0.072, 0.052, 4, m_hi, ry_ang=rot_base + 1.05, tilt_z=-0.08 * mirror_s, flat_top=0.86, waist=1.02, seed=8 + variant_idx)
        _add_faceted_chunk(m, -0.045 * mirror_s, 0.028, 0.045, 0.048, 0.056, 0.048, 4, m_dark, ry_ang=rot_base + 1.75, flat_top=0.84, waist=1.04, seed=12 + variant_idx)
    else:
        # "terraced": Copper-ore / lithium: broad host chunk + bright upper vein crystals
        _add_faceted_chunk(m, 0.0, 0.040, 0.0, 0.092, 0.080, 0.080, 7, m_main, ry_ang=rot_base, flat_top=0.78, waist=1.10, seed=15 + variant_idx)
        _add_faceted_chunk(m, -0.020 * mirror_s, 0.048, -0.012, 0.056, 0.070, 0.050, 5, m_hi, ry_ang=rot_base + 0.9, tilt_x=-0.08, flat_top=0.76, waist=1.06, seed=17 + variant_idx)
        _add_faceted_chunk(m, 0.058 * mirror_s, 0.028, 0.036, 0.048, 0.056, 0.044, 5, m_dark, ry_ang=rot_base + 2.1, tilt_z=0.10 * mirror_s, flat_top=0.74, waist=1.08, seed=19 + variant_idx)

    if is_item:
        # Exact 0.085 height matches Factorio's ~0.091 belt stack step with broad top plateau -> 0 stack air gaps
        _normalize_mineral_cluster(m, target_h=0.085, max_half_xz=0.122)
    else:
        _normalize_mineral_cluster(m, target_h=0.145, max_half_xz=0.185)

    m.export_glb(out_path, grad_floor=(0.86, 0.84, 0.82), grad_top=(1.0, 1.0, 0.99), bake_vertex_color=is_item)


def _build_ores_and_items(ctx):
    Hero = ctx["HeroBuilder"]
    out_dir = ctx["OUT_DIR"]
    items_dir = ctx["OUT_ITEMS_DIR"]

    nauvis_minerals = {
        "coal": ("anthracite", ("coal_ore", "coal_hi", "coal_dark"), True),
        "copper-ore": ("terraced", ("copper_ore", "copper_hi", "copper_dark"), True),
        "iron-ore": ("cubic_ore", ("iron_ore", "iron_hi", "iron_dark"), True),
        "stone": ("cobble", ("stone", "stone_light", "stone_dark"), True),
        "sulfur": ("crystal", ("sulfur_ore", "sulfur_hi", "sulfur_dark"), False),
        "uranium-ore": ("crystal", ("uranium_ore", "uranium_glow", "slate_dark"), True),
    }

    space_minerals = {
        "calcite": ("cobble", ("calcite_main", "calcite_hi", "calcite_dark")),
        "holmium-ore": ("crystal", ("holmium_main", "holmium_hi", "holmium_dark")),
        "tungsten-ore": ("cubic_ore", ("tungsten_main", "tungsten_hi", "tungsten_dark")),
        "biosulfur": ("crystal", ("biosulfur_main", "biosulfur_hi", "biosulfur_dark")),
        "carbon": ("anthracite", ("coal_hi", "steel_soft", "coal_dark")),
        "lithium": ("terraced", ("lithium_main", "lithium_hi", "lithium_dark")),
        "ice": ("cubic_ore", ("ice_main", "ice_hi", "ice_dark")),
    }

    ent_count = 0
    item_count = 0
    for ore, (style, mats, has_ground_ent) in nauvis_minerals.items():
        # Unified base <ore>.glb PLUS <ore>-1..3.glb (zero raw placeholder mix!)
        _build_mineral_cluster(ctx, ore, style, mats, 0, os.path.join(items_dir, f"{ore}.glb"), is_item=True)
        item_count += 1
        for vi in (1, 2, 3):
            vname = f"{ore}-{vi}"
            if has_ground_ent:
                _build_mineral_cluster(ctx, vname, style, mats, vi, os.path.join(out_dir, f"{vname}.glb"), is_item=False)
                ent_count += 1
            _build_mineral_cluster(ctx, vname, style, mats, vi, os.path.join(items_dir, f"{vname}.glb"), is_item=True)
            item_count += 1

    for ore, (style, mats) in space_minerals.items():
        _build_mineral_cluster(ctx, ore, style, mats, 0, os.path.join(items_dir, f"{ore}.glb"), is_item=True)
        item_count += 1

    # Missing item: atomic-bomb (rounded Cozy warhead)
    bm = Hero("atomic-bomb")
    bm.add_beveled_cylinder(0.0, 0.03, 0.0, 0.12, 0.12, 0.06, radial=8, bevel=0.01, mat="slate_dark")
    for ang in (0.0, math.pi * 0.5, math.pi, math.pi * 1.5):
        _add_box(bm, math.cos(ang) * 0.10, 0.09, math.sin(ang) * 0.10, 0.09, 0.14, 0.025, mat="slate_dark", ry=-ang)
    bm.add_beveled_cylinder(0.0, 0.22, 0.0, 0.105, 0.105, 0.28, radial=8, bevel=0.02, mat="sage")
    bm.add_beveled_cylinder(0.0, 0.28, 0.0, 0.112, 0.112, 0.07, radial=8, bevel=0.01, mat="yellow_soft")
    bm.add_ellipsoid(0.0, 0.36, 0.0, 0.10, 0.16, 0.10, u_segs=8, v_segs=4, half=True, mat="uranium_glow")
    bm.export_glb(os.path.join(items_dir, "atomic-bomb.glb"), grad_floor=(0.86, 0.84, 0.82), grad_top=(1.0, 1.0, 0.99), bake_vertex_color=True)
    item_count += 1

    return ent_count, item_count


# ---------------------------------------------------------------------------
# 7. All 23 Cozy Fluid Pipes + 19 Cozy Heat-Pipes + Wet Drill Overlay (43 GLBs)
# ---------------------------------------------------------------------------

# Must stay in exact parity with pipe-straight-*-window so every 2nd straight joins seamlessly
_PIPE_Y = 0.38
_PIPE_R = 0.225
_PIPE_FLANGE_R = 0.285
_PIPE_SLEEVE_R = 0.242

# Ordered by 4-bit connection mask (1=N/-Z, 2=E/+X, 4=S/+Z, 8=W/-X), matching model_library.gd PIPE_SHAPES
_PIPE_MASK_SHAPES = (
    ("straight-vertical-single", ""),
    ("ending-up", "n"),
    ("ending-right", "e"),
    ("corner-up-right", "ne"),
    ("ending-down", "s"),
    ("straight-vertical", "ns"),
    ("corner-down-right", "es"),
    ("t-right", "nes"),
    ("ending-left", "w"),
    ("corner-up-left", "nw"),
    ("straight-horizontal", "ew"),
    ("t-up", "new"),
    ("corner-down-left", "sw"),
    ("t-left", "nsw"),
    ("t-down", "esw"),
    ("cross", "nesw"),
)


def _add_pipe_arm(m, d, arm_len=0.50):
    """Add one standardized Cozy pipe barrel arm, slate ground saddle, and bolted brass flange."""
    if d == "n":
        cx, cz, rx, rz, horiz = 0.0, -arm_len * 0.5, math.pi * 0.5, 0.0, False
        sx, sz = 0.0, -0.34
        fx, fz = 0.0, -(arm_len - 0.04)
        bx, bz = 0.0, -0.22
    elif d == "s":
        cx, cz, rx, rz, horiz = 0.0, arm_len * 0.5, math.pi * 0.5, 0.0, False
        sx, sz = 0.0, 0.34
        fx, fz = 0.0, arm_len - 0.04
        bx, bz = 0.0, 0.22
    elif d == "e":
        cx, cz, rx, rz, horiz = arm_len * 0.5, 0.0, 0.0, math.pi * 0.5, True
        sx, sz = 0.34, 0.0
        fx, fz = arm_len - 0.04, 0.0
        bx, bz = 0.22, 0.0
    else:  # "w"
        cx, cz, rx, rz, horiz = -arm_len * 0.5, 0.0, 0.0, math.pi * 0.5, True
        sx, sz = -0.34, 0.0
        fx, fz = -(arm_len - 0.04), 0.0
        bx, bz = -0.22, 0.0

    # Ground support saddle
    _add_box(m, sx, 0.075, sz, 0.14 if horiz else 0.52, 0.15, 0.52 if horiz else 0.14, mat="slate_blue")
    _add_box(m, sx, 0.175, sz, 0.10 if horiz else 0.38, 0.07, 0.38 if horiz else 0.10, mat="slate_dark")
    # Main brushed steel-blue pipe barrel reaching flush to tile edge
    m.add_beveled_cylinder(cx, _PIPE_Y, cz, _PIPE_R, _PIPE_R, arm_len, radial=10, bevel=0.015, mat="steel_soft", rx=rx, rz=rz)
    # Soft sky painted collar sleeve
    m.add_beveled_cylinder(bx, _PIPE_Y, bz, _PIPE_SLEEVE_R, _PIPE_SLEEVE_R, 0.11, radial=10, bevel=0.015, mat="sky", rx=rx, rz=rz)
    # Bolted brass tile-edge coupling flange
    m.add_beveled_cylinder(fx, _PIPE_Y, fz, _PIPE_FLANGE_R, _PIPE_FLANGE_R, 0.08, radial=10, bevel=0.015, mat="brass", rx=rx, rz=rz)


def _add_pipe_straight_center(m, horiz):
    """Center union saddle + brass band shared identically by straight-vertical and ending-down."""
    rx = 0.0 if horiz else math.pi * 0.5
    rz = math.pi * 0.5 if horiz else 0.0
    _add_box(m, 0.0, 0.065, 0.0, 0.16 if horiz else 0.48, 0.13, 0.48 if horiz else 0.16, mat="slate_blue")
    m.add_beveled_cylinder(0.0, _PIPE_Y, 0.0, _PIPE_FLANGE_R * 0.94, _PIPE_FLANGE_R * 0.94, 0.09, radial=10, bevel=0.015, mat="brass", rx=rx, rz=rz)


def _add_pipe_cap(m, closed_dir):
    """Closed Cozy brass flange + domed cream inspection cap on `closed_dir` side (extracted by pipe_covers.gd)."""
    if closed_dir == "n":
        rx, rz = math.pi * 0.5, 0.0
        sx, sz, cx, cz, dx, dz = 0.0, -0.09, 0.0, -0.16, 0.0, -0.215
    elif closed_dir == "s":
        rx, rz = math.pi * 0.5, 0.0
        sx, sz, cx, cz, dx, dz = 0.0, 0.09, 0.0, 0.16, 0.0, 0.215
    elif closed_dir == "e":
        rx, rz = 0.0, math.pi * 0.5
        sx, sz, cx, cz, dx, dz = 0.09, 0.0, 0.16, 0.0, 0.215, 0.0
    else:  # "w"
        rx, rz = 0.0, math.pi * 0.5
        sx, sz, cx, cz, dx, dz = -0.09, 0.0, -0.16, 0.0, -0.215, 0.0

    m.add_beveled_cylinder(sx, _PIPE_Y, sz, _PIPE_R, _PIPE_R, 0.14, radial=10, bevel=0.015, mat="steel_soft", rx=rx, rz=rz)
    m.add_beveled_cylinder(cx, _PIPE_Y, cz, _PIPE_FLANGE_R * 0.96, _PIPE_FLANGE_R * 0.96, 0.075, radial=10, bevel=0.015, mat="brass", rx=rx, rz=rz)
    m.add_beveled_cylinder(dx, _PIPE_Y, dz, _PIPE_R * 0.72, _PIPE_R * 0.56, 0.06, radial=10, bevel=0.015, mat="cream", rx=rx, rz=rz)


def _add_pipe_hub(m, cap_top=True):
    """Cozy rounded manifold junction hub uniting corners, tees, and cross intersections."""
    _add_box(m, 0.0, 0.07, 0.0, 0.48, 0.14, 0.48, mat="slate_dark")
    m.add_beveled_cylinder(0.0, _PIPE_Y, 0.0, _PIPE_R * 1.12, _PIPE_R * 1.12, _PIPE_R * 2.05, radial=10, bevel=0.025, mat="sky")
    m.add_beveled_cylinder(0.0, _PIPE_Y + _PIPE_R * 1.02, 0.0, _PIPE_R * 1.18, _PIPE_R * 1.06, 0.07, radial=10, bevel=0.015, mat="brass")
    if cap_top:
        m.add_beveled_cylinder(0.0, _PIPE_Y + _PIPE_R * 1.18, 0.0, _PIPE_R * 0.68, _PIPE_R * 0.52, 0.06, radial=10, bevel=0.015, mat="cream")


def _build_all_pipes(ctx):
    Hero = ctx["HeroBuilder"]
    out_dir = ctx["OUT_DIR"]
    gf, gt = (0.86, 0.84, 0.82), (1.0, 1.0, 0.99)
    opp = {"n": "s", "s": "n", "e": "w", "w": "e"}
    count = 0

    for shape_name, dirs in _PIPE_MASK_SHAPES:
        m = Hero(f"pipe-{shape_name}")
        if shape_name == "straight-vertical-single":
            # Standalone capped Cozy vertical riser (zero neighbor connections)
            m.add_beveled_box(0.0, 0.08, 0.0, 0.58, 0.16, 0.58, bevel=0.03, segs=1, mat="slate_dark")
            m.add_beveled_cylinder(0.0, 0.22, 0.0, _PIPE_FLANGE_R, _PIPE_FLANGE_R, 0.12, radial=12, bevel=0.02, mat="brass")
            m.add_beveled_cylinder(0.0, 0.46, 0.0, _PIPE_R * 1.04, _PIPE_R * 1.04, 0.42, radial=12, bevel=0.02, mat="steel_soft")
            m.add_beveled_cylinder(0.0, 0.46, 0.0, _PIPE_SLEEVE_R * 1.06, _PIPE_SLEEVE_R * 1.06, 0.14, radial=12, bevel=0.02, mat="sky")
            m.add_beveled_cylinder(0.0, 0.70, 0.0, _PIPE_FLANGE_R * 0.96, _PIPE_FLANGE_R * 0.90, 0.10, radial=12, bevel=0.02, mat="brass")
            m.add_beveled_cylinder(0.0, 0.78, 0.0, _PIPE_R * 0.72, _PIPE_R * 0.50, 0.08, radial=10, bevel=0.02, mat="cream")
        elif len(dirs) == 1:
            d = dirs[0]
            _add_pipe_arm(m, d)
            _add_pipe_straight_center(m, horiz=(d in ("e", "w")))
            _add_pipe_cap(m, opp[d])
        elif dirs in ("ns", "ew"):
            horiz = dirs == "ew"
            for d in dirs:
                _add_pipe_arm(m, d)
            _add_pipe_straight_center(m, horiz=horiz)
        else:
            for d in dirs:
                _add_pipe_arm(m, d)
            _add_pipe_hub(m, cap_top=True)

        m.export_glb(os.path.join(out_dir, f"pipe-{shape_name}.glb"), grad_floor=gf, grad_top=gt)
        count += 1

        # Default fallback `pipe.glb` uses straight-vertical
        if shape_name == "straight-vertical":
            m.export_glb(os.path.join(out_dir, "pipe.glb"), grad_floor=gf, grad_top=gt)
            count += 1

    # Windowed straight pipes sharing exact same _PIPE_Y / _PIPE_R / _PIPE_FLANGE_R & colors
    for axis_name, rot_x, rot_z in (
        ("horizontal", 0.0, math.pi * 0.5),
        ("vertical", math.pi * 0.5, 0.0),
    ):
        name = f"pipe-straight-{axis_name}-window"
        m = Hero(name)
        horiz = axis_name == "horizontal"
        for sign in (-0.36, 0.36):
            px = sign if horiz else 0.0
            pz = 0.0 if horiz else sign
            ex = sign * (0.46 / 0.36) if horiz else 0.0
            ez = 0.0 if horiz else sign * (0.46 / 0.36)
            _add_box(m, px * 0.94, 0.075, pz * 0.94, 0.14 if horiz else 0.52, 0.15, 0.52 if horiz else 0.14, mat="slate_blue")
            m.add_beveled_cylinder(px, _PIPE_Y, pz, _PIPE_R, _PIPE_R, 0.28, radial=10, bevel=0.015, mat="steel_soft", rx=rot_x, rz=rot_z)
            m.add_beveled_cylinder(ex, _PIPE_Y, ez, _PIPE_FLANGE_R, _PIPE_FLANGE_R, 0.08, radial=10, bevel=0.015, mat="brass", rx=rot_x, rz=rot_z)

        # Solid lower steel cradle trough + dark interior fluid backing + brass window bezels + translucent Glass sight cylinder
        _add_box(m, 0.0, 0.065, 0.0, 0.44 if horiz else 0.46, 0.13, 0.46 if horiz else 0.44, mat="slate_blue")
        m.add_beveled_box(0.0, _PIPE_Y - _PIPE_R * 0.46, 0.0, 0.46 if horiz else _PIPE_R * 1.9, _PIPE_R * 0.96, _PIPE_R * 1.9 if horiz else 0.46, bevel=0.025, segs=1, mat="steel_soft")
        m.add_beveled_box(0.0, _PIPE_Y - 0.02, 0.0, 0.42 if horiz else _PIPE_R * 1.38, _PIPE_R * 0.78, _PIPE_R * 1.38 if horiz else 0.42, bevel=0.02, segs=1, mat="slate_dark")
        for bs in (-0.21, 0.21):
            bx = bs if horiz else 0.0
            bz = 0.0 if horiz else bs
            m.add_beveled_cylinder(bx, _PIPE_Y, bz, _PIPE_SLEEVE_R * 1.05, _PIPE_SLEEVE_R * 1.05, 0.06, radial=10, bevel=0.012, mat="brass", rx=rot_x, rz=rot_z)
        m.add_beveled_cylinder(0.0, _PIPE_Y + 0.02, 0.0, _PIPE_R * 0.94, _PIPE_R * 0.94, 0.42, radial=10, bevel=0.015, mat="Glass", rx=rot_x, rz=rot_z)
        m.export_glb(os.path.join(out_dir, f"{name}.glb"), grad_floor=gf, grad_top=gt)
        count += 1

    # All 4 Cozy pipe-to-ground directions matching exact _PIPE_Y & _PIPE_R
    for sfx, port_d, rx, rz, gx, gz in (
        ("", "n", math.pi * 0.5, 0.0, 0.0, 0.16),
        ("-east", "e", 0.0, math.pi * 0.5, -0.16, 0.0),
        ("-south", "s", math.pi * 0.5, 0.0, 0.0, -0.16),
        ("-west", "w", 0.0, math.pi * 0.5, 0.16, 0.0),
    ):
        name = f"pipe-to-ground{sfx}"
        m = Hero(name)
        _add_pipe_arm(m, port_d, arm_len=0.50)
        # Elbow dome + ground dive barrel into Cozy slate & brass ground hatch
        m.add_beveled_cylinder(0.0, _PIPE_Y, 0.0, _PIPE_SLEEVE_R, _PIPE_SLEEVE_R, _PIPE_R * 2.0, radial=12, bevel=0.02, mat="sky", rx=rx, rz=rz)
        m.add_beveled_cylinder(gx * 0.5, _PIPE_Y + 0.03, gz * 0.5, _PIPE_R * 1.06, _PIPE_R * 0.96, 0.24, radial=12, bevel=0.03, mat="brass")
        m.add_beveled_cylinder(gx, 0.22, gz, _PIPE_R * 1.04, _PIPE_R * 1.08, 0.42, radial=12, bevel=0.02, mat="steel_soft")
        m.add_beveled_box(gx, 0.06, gz, 0.60, 0.12, 0.60, bevel=0.03, segs=1, mat="slate_dark")
        m.add_beveled_cylinder(gx, 0.13, gz, 0.29, 0.27, 0.09, radial=10, bevel=0.015, mat="brass")
        m.export_glb(os.path.join(out_dir, f"{name}.glb"), grad_floor=gf, grad_top=gt)
        count += 1

    return count


def _add_heat_pipe_arm(m, d):
    """Low thermal copper-and-brass heat conduit arm reaching flush to ±0.50."""
    horiz = d in ("e", "w")
    if d == "n":
        cx, cz, fx, fz = 0.0, -0.25, 0.0, -0.44
    elif d == "s":
        cx, cz, fx, fz = 0.0, 0.25, 0.0, 0.44
    elif d == "e":
        cx, cz, fx, fz = 0.25, 0.0, 0.44, 0.0
    else:
        cx, cz, fx, fz = -0.25, 0.0, -0.44, 0.0

    # Slate base channel
    _add_box(m, cx, 0.045, cz, 0.50 if horiz else 0.34, 0.09, 0.34 if horiz else 0.50, mat="slate_dark")
    # Warm terracotta-copper conducting plate
    _add_box(m, cx, 0.115, cz, 0.50 if horiz else 0.26, 0.06, 0.26 if horiz else 0.50, mat="terracotta")
    # Raised golden brass heat-fin ribs
    for frac in (0.45, 0.90):
        rx_pos = cx * frac * 1.4 if horiz else 0.0
        rz_pos = 0.0 if horiz else cz * frac * 1.4
        _add_box(m, rx_pos, 0.15, rz_pos, 0.07 if horiz else 0.30, 0.04, 0.30 if horiz else 0.07, mat="brass")
    # Tile-edge peach heat collar
    _add_box(m, fx, 0.125, fz, 0.10 if horiz else 0.32, 0.08, 0.32 if horiz else 0.10, mat="peach")


def _build_all_heat_pipes(ctx):
    Hero = ctx["HeroBuilder"]
    out_dir = ctx["OUT_DIR"]
    gf, gt = (0.86, 0.84, 0.82), (1.0, 1.0, 0.99)
    count = 0

    for shape_name, dirs in _PIPE_MASK_SHAPES:
        m = Hero(f"heat-pipe-{shape_name}")
        # Central hexagonal/beveled thermal junction pad
        m.add_beveled_box(0.0, 0.05, 0.0, 0.38, 0.10, 0.38, bevel=0.02, segs=1, mat="slate_dark")
        m.add_beveled_box(0.0, 0.12, 0.0, 0.32, 0.07, 0.32, bevel=0.02, segs=1, mat="terracotta")
        m.add_beveled_cylinder(0.0, 0.165, 0.0, 0.12, 0.10, 0.04, radial=8, bevel=0.01, mat="brass")
        for d in dirs:
            _add_heat_pipe_arm(m, d)
        m.export_glb(os.path.join(out_dir, f"heat-pipe-{shape_name}.glb"), grad_floor=gf, grad_top=gt)
        count += 1
        if shape_name == "straight-vertical":
            m.export_glb(os.path.join(out_dir, "heat-pipe.glb"), grad_floor=gf, grad_top=gt)
            count += 1

    # Matching low-profile windowed straight heat-pipes with warm glow sight strip
    for axis_name in ("horizontal", "vertical"):
        horiz = axis_name == "horizontal"
        name = f"heat-pipe-straight-{axis_name}-window"
        m = Hero(name)
        _add_box(m, 0.0, 0.045, 0.0, 1.0 if horiz else 0.34, 0.09, 0.34 if horiz else 1.0, mat="slate_dark")
        for s in (-0.36, 0.36):
            cx = s if horiz else 0.0
            cz = 0.0 if horiz else s
            _add_box(m, cx, 0.115, cz, 0.28 if horiz else 0.26, 0.06, 0.26 if horiz else 0.28, mat="terracotta")
            _add_box(m, s * (0.45 / 0.36) if horiz else 0.0, 0.125, 0.0 if horiz else s * (0.45 / 0.36), 0.10 if horiz else 0.32, 0.08, 0.32 if horiz else 0.10, mat="peach")
            _add_box(m, s * (0.21 / 0.36) if horiz else 0.0, 0.15, 0.0 if horiz else s * (0.21 / 0.36), 0.06 if horiz else 0.30, 0.05, 0.30 if horiz else 0.06, mat="brass")
        # Glowing thermal core beneath translucent Glass lens window
        _add_box(m, 0.0, 0.115, 0.0, 0.38 if horiz else 0.16, 0.05, 0.16 if horiz else 0.38, mat="hearth_glow")
        _add_box(m, 0.0, 0.155, 0.0, 0.38 if horiz else 0.20, 0.04, 0.20 if horiz else 0.38, mat="Glass")
        m.export_glb(os.path.join(out_dir, f"{name}.glb"), grad_floor=gf, grad_top=gt)
        count += 1

    return count


def _build_wet_drill(ctx):
    Hero = ctx["HeroBuilder"]
    out_dir = ctx["OUT_DIR"]
    gf, gt = (0.86, 0.84, 0.82), (1.0, 1.0, 0.99)

    # electric-mining-drill-wet overlay (drawn around 3x3 drill matching Cozy pipe style)
    wm = Hero("electric-mining-drill-wet")
    for sx in (-1.36, 1.36):
        for sz in (-1.32, 1.32):
            wm.add_beveled_box(sx, 0.10, sz, 0.24, 0.20, 0.28, bevel=0.03, segs=1, mat="slate_dark")
        wm.add_beveled_cylinder(sx, 0.48, 0.0, 0.11, 0.11, 2.74, radial=10, bevel=0.02, mat="steel_soft", rx=math.pi * 0.5)
        wm.add_beveled_cylinder(sx, 0.48, 0.0, 0.145, 0.145, 0.54, radial=10, bevel=0.02, mat="Glass", rx=math.pi * 0.5)
        for sz in (-0.42, 0.42):
            wm.add_beveled_cylinder(sx, 0.48, sz, 0.16, 0.16, 0.08, radial=10, bevel=0.015, mat="brass", rx=math.pi * 0.5)
        wm.add_beveled_cylinder(sx * 1.07, 0.48, 0.0, 0.16, 0.16, 0.10, radial=10, bevel=0.02, mat="brass", rz=math.pi * 0.5)
        wm.add_torus(sx * 1.04, 0.78, 0.0, 0.14, 0.032, major_segs=12, minor_segs=6, mat="coral", rz=math.pi * 0.5)
    wm.add_beveled_cylinder(0.0, 0.82, 1.34, 0.09, 0.09, 2.74, radial=10, bevel=0.02, mat="brass", rz=math.pi * 0.5)
    wm.export_glb(os.path.join(out_dir, "electric-mining-drill-wet.glb"), grad_floor=gf, grad_top=gt)
    return 1


# ---------------------------------------------------------------------------
# 8. Cozy Rigged Engineer & Armor Suite (5 GLBs)
# ---------------------------------------------------------------------------

def _build_character_suite(ctx):
    Hero = ctx["HeroBuilder"]
    out_dir = ctx["OUT_DIR"]
    gf, gt = (0.86, 0.84, 0.82), (1.0, 1.0, 0.99)

    class CozyCharBuilder(Hero):
        def __init__(self, name):
            super().__init__(name)
            self.bone_idx = 0

        def _add_tri(self, mat, p0, p1, p2, n0, n1, n2, ao=(1.0, 1.0, 1.0)):
            fn = np.cross(p1 - p0, p2 - p0)
            fl = np.linalg.norm(fn)
            if fl < 1e-10:
                return
            fn /= fl
            if np.dot(fn, n0 + n1 + n2) < 0.0:
                p1, p2 = p2, p1
                n1, n2 = n2, n1
                ao = (ao[0], ao[2], ao[1])
            u_code = float(self.bone_idx + 16.0 * self.bone_idx)
            uv = np.array([u_code, 1.0], dtype=np.float64)
            self._tris.setdefault(mat, []).append((p0, p1, p2, n0, n1, n2, uv, uv, uv, ao[0], ao[1], ao[2]))

    def build_common_character(m, variant):
        # Boots (8: shin_r, 10: shin_l) seated cleanly on y = 0.0
        for b_i, bx in ((8, 0.12), (10, -0.15)):
            m.bone_idx = b_i
            m.add_beveled_box(bx, 0.075, -0.05, 0.14, 0.15, 0.24, bevel=0.03, segs=1, mat="taupe_dark")
            shin_mat = "slate_blue" if variant == "armor2" else ("slate_dark" if variant == "armor3" else "slate_dark")
            m.add_beveled_cylinder(bx, 0.29, -0.03, 0.08, 0.095, 0.34, radial=10, bevel=0.02, mat=shin_mat)

        # Thighs (7: thigh_r, 9: thigh_l)
        for b_i, bx in ((7, 0.12), (9, -0.15)):
            m.bone_idx = b_i
            th_mat = "slate_blue" if variant == "armor2" else ("steel_soft" if variant == "armor3" else "slate_dark")
            m.add_beveled_cylinder(bx, 0.65, -0.01, 0.095, 0.11, 0.36, radial=10, bevel=0.02, mat=th_mat)
            if variant == "armor3":
                m.add_beveled_box(bx * 1.15, 0.65, -0.02, 0.11, 0.22, 0.16, bevel=0.025, segs=1, mat="sky_chest")

        # Pelvis / Belt (0: root)
        m.bone_idx = 0
        m.add_beveled_box(0.0, 0.87, 0.0, 0.36, 0.14, 0.26, bevel=0.035, segs=1, mat="wood_dark")
        m.add_beveled_box(0.0, 0.87, -0.14, 0.12, 0.10, 0.04, bevel=0.015, segs=1, mat="brass")

        # Torso & Backpack (1: spine)
        m.bone_idx = 1
        torso_mat = "slate_blue" if variant == "armor2" else ("paint_character" if variant == "armor3" else "paint_character")
        m.add_beveled_box(0.0, 1.18, 0.0, 0.42, 0.48, 0.30, bevel=0.06, segs=1, mat=torso_mat)
        if variant == "armor2":
            m.add_beveled_box(0.0, 1.22, -0.03, 0.34, 0.30, 0.28, bevel=0.04, segs=1, mat="paint_character")
            m.add_beveled_box(0.0, 1.24, -0.17, 0.14, 0.14, 0.05, bevel=0.015, segs=1, mat="brass")
        elif variant == "armor3":
            m.add_beveled_box(0.0, 1.22, -0.02, 0.38, 0.34, 0.30, bevel=0.05, segs=1, mat="sky_chest")
            m.add_beveled_cylinder(0.0, 1.22, -0.17, 0.07, 0.07, 0.05, radial=10, bevel=0.01, mat="sky_glow", rx=math.pi * 0.5)
        else:
            m.add_beveled_box(0.0, 1.20, -0.15, 0.24, 0.28, 0.04, bevel=0.015, segs=1, mat="brass")

        # Twin cylinder engineer backpack (+Z)
        pack_mat = "slate_dark" if variant == "armor2" else ("sky_chest" if variant == "armor3" else "steel_soft")
        m.add_beveled_box(0.0, 1.19, 0.22, 0.30, 0.38, 0.16, bevel=0.04, segs=1, mat=pack_mat)
        for px in (-0.08, 0.08):
            m.add_beveled_cylinder(px, 1.20, 0.30, 0.065, 0.065, 0.34, radial=10, bevel=0.02, mat="brass")
            if variant in ("armor2", "armor3"):
                m.add_beveled_cylinder(px, 1.38, 0.30, 0.05, 0.05, 0.06, radial=8, bevel=0.01, mat="sky_glow")

        # Arms (3: upper_r, 4: forearm_r, 5: upper_l, 6: forearm_l)
        if variant == "gun":
            # Static raised submachine-gun aiming pose facing -Z
            for ax in (0.24, -0.25):
                m.bone_idx = 3 if ax > 0 else 5
                m.add_beveled_box(ax, 1.28, -0.06, 0.13, 0.16, 0.24, bevel=0.03, segs=1, mat="paint_character")
                m.add_beveled_box(ax * 0.72, 1.20, -0.24, 0.12, 0.12, 0.26, bevel=0.03, segs=1, mat="taupe_dark")
            m.bone_idx = 4
            m.add_beveled_box(0.0, 1.18, -0.44, 0.10, 0.12, 0.42, bevel=0.02, segs=1, mat="slate_dark")
            m.add_beveled_cylinder(0.0, 1.20, -0.68, 0.032, 0.028, 0.18, radial=8, bevel=0.006, mat="steel_soft", rx=math.pi * 0.5)
            m.add_beveled_box(0.0, 1.12, -0.42, 0.06, 0.14, 0.08, bevel=0.01, segs=1, mat="brass")
        else:
            for u_i, f_i, sx in ((3, 4, 1.0), (5, 6, -1.0)):
                bx = 0.24 * sx
                m.bone_idx = u_i
                m.add_beveled_cylinder(bx, 1.22, 0.06, 0.075, 0.085, 0.30, radial=10, bevel=0.02, mat=torso_mat)
                if variant in ("armor2", "armor3"):
                    pauldron_mat = "brass" if variant == "armor3" else "slate_blue"
                    m.add_ellipsoid(bx + 0.02 * sx, 1.35, 0.05, 0.12, 0.11, 0.13, u_segs=10, v_segs=5, half=True, mat=pauldron_mat)
                m.bone_idx = f_i
                m.add_beveled_cylinder(bx * 1.06, 0.90, 0.02, 0.065, 0.075, 0.32, radial=10, bevel=0.02, mat="taupe_dark")

        # Cozy Helmet & Goggles (2: head) facing -Z
        m.bone_idx = 2
        helm_mat = "sky_chest" if variant == "armor3" else ("slate_blue" if variant == "armor2" else "paint_character")
        m.add_ellipsoid(0.0, 1.62, 0.01, 0.18, 0.19, 0.20, u_segs=14, v_segs=7, half=False, mat=helm_mat)
        # Brass brim / visor frame facing North (-Z)
        m.add_beveled_box(0.0, 1.62, -0.17, 0.24, 0.11, 0.08, bevel=0.025, segs=1, mat="brass")
        if variant == "armor3":
            m.add_beveled_box(0.0, 1.62, -0.20, 0.20, 0.07, 0.05, bevel=0.015, segs=1, mat="sky_glow")
            m.add_beveled_box(0.0, 1.79, 0.03, 0.08, 0.08, 0.24, bevel=0.02, segs=1, mat="brass")
        else:
            for gx in (-0.065, 0.065):
                m.add_beveled_cylinder(gx, 1.62, -0.20, 0.052, 0.052, 0.04, radial=10, bevel=0.01, mat="sky_glow", rx=math.pi * 0.5)
        m.add_beveled_box(0.0, 1.74, -0.12, 0.09, 0.06, 0.08, bevel=0.015, segs=1, mat="lamp_warm")

    count = 0
    for name, variant in (
        ("character", "base"),
        ("character-armor-2", "armor2"),
        ("character-armor-3", "armor3"),
        ("character-gun", "gun"),
    ):
        cb = CozyCharBuilder(name)
        build_common_character(cb, variant)
        cb.export_glb(os.path.join(out_dir, f"{name}.glb"), grad_floor=gf, grad_top=gt)
        count += 1

    # character-corpse: Cozy resting suit + backpack + brass-goggled helmet on the ground
    cm = Hero("character-corpse")
    cm.add_beveled_box(0.0, 0.12, 0.0, 0.46, 0.24, 0.62, bevel=0.06, segs=1, mat="paint_character")
    cm.add_beveled_box(0.0, 0.22, 0.14, 0.30, 0.14, 0.22, bevel=0.03, segs=1, mat="steel_soft")
    cm.add_beveled_cylinder(-0.12, 0.09, 0.36, 0.08, 0.08, 0.26, radial=8, bevel=0.02, mat="slate_dark", rx=math.pi * 0.5)
    cm.add_beveled_cylinder(0.12, 0.09, 0.36, 0.08, 0.08, 0.26, radial=8, bevel=0.02, mat="slate_dark", rx=math.pi * 0.5)
    cm.add_ellipsoid(0.16, 0.14, -0.32, 0.15, 0.14, 0.16, u_segs=12, v_segs=6, half=False, mat="paint_character")
    cm.add_beveled_box(0.16, 0.15, -0.44, 0.16, 0.08, 0.06, bevel=0.02, segs=1, mat="brass")
    cm.export_glb(os.path.join(out_dir, "character-corpse.glb"), grad_floor=gf, grad_top=gt)
    count += 1

    return count


# ---------------------------------------------------------------------------
# 9. Cozy Stylized Biters (6 GLBs -> all 4 tiers via creature_models.gd)
# ---------------------------------------------------------------------------

def _rodrigues_turn(v, axis, angle):
    if abs(angle) < 1e-8:
        return v.copy()
    ax = _norm(np.array(axis, dtype=np.float64))
    c = math.cos(angle)
    s = math.sin(angle)
    return v * c + np.cross(ax, v) * s + ax * float(np.dot(ax, v)) * (1.0 - c)


def _quat_rot(v, q_xyzw):
    qx, qy, qz, qw = float(q_xyzw[0]), float(q_xyzw[1]), float(q_xyzw[2]), float(q_xyzw[3])
    qv = np.array([qx, qy, qz], dtype=np.float64)
    t = 2.0 * np.cross(qv, v)
    return v + qw * t + np.cross(qv, t)


def _smoothstep(edge0, edge1, x):
    t = max(0.0, min(1.0, (x - edge0) / max(edge1 - edge0, 1e-8)))
    return t * t * (3.0 - 2.0 * t)


def _build_biters(ctx):
    Hero = ctx["HeroBuilder"]
    BinBuilder = ctx["BinBuilder"]
    PALETTE = ctx["PALETTE"]
    EMISSIVE = ctx.get("EMISSIVE", {})
    hex_to_linear = ctx["hex_to_linear"]
    write_glb = ctx["write_glb"]
    out_dir = ctx["OUT_DIR"]
    repo = ctx.get("REPO", os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))))

    with open(os.path.join(repo, "client", "data", "creature_rigs.json"), "r", encoding="utf-8") as f:
        rig_data = json.load(f)["big-biter"]
    with open(os.path.join(repo, "client", "data", "creature_poses.json"), "r", encoding="utf-8") as f:
        poses_data = json.load(f)

    # Mask encoding matching factorio_material.gdshaderinc (PART_RANGE=4.0, PART_SHARE=0.25):
    # primary = rich saturated tier-1 armor; accent = vibrant high-contrast tier-2 dorsal crests & stripes.
    MASK_PRIMARY = (1.45, 0.25, 0.18, 0.25)
    MASK_ACCENT = (0.80, 2.30, 1.50, 0.25)

    class CozyBiterBuilder(Hero):
        def __init__(self, name):
            super().__init__(name)
            self.limb_id = 0
            self.w_lo = 0.0
            self.w_hi = 0.0
            self.y_w_p0 = None
            self.y_w_p1 = None
            self.skin_mask = MASK_PRIMARY
            self._masks = {}  # mat -> list of (mask0, mask1, mask2)

        def _weight_at(self, p):
            if self.limb_id <= 0:
                return 0.0
            if self.y_w_p0 is None or self.y_w_p1 is None:
                return self.w_lo
            d = self.y_w_p1 - self.y_w_p0
            dd = float(np.dot(d, d))
            if dd < 1e-10:
                return self.w_lo
            t = max(0.0, min(1.0, float(np.dot(p - self.y_w_p0, d)) / dd))
            return self.w_lo + (self.w_hi - self.w_lo) * t

        def _add_tri(self, mat, p0, p1, p2, n0, n1, n2, ao=(1.0, 1.0, 1.0)):
            fn = np.cross(p1 - p0, p2 - p0)
            fl = np.linalg.norm(fn)
            if fl < 1e-10:
                return
            fn /= fl
            if np.dot(fn, n0 + n1 + n2) < 0.0:
                p1, p2 = p2, p1
                n1, n2 = n2, n1
                ao = (ao[0], ao[2], ao[1])
            lid = float(self.limb_id)
            uv0 = np.array([lid, self._weight_at(p0)], dtype=np.float64)
            uv1 = np.array([lid, self._weight_at(p1)], dtype=np.float64)
            uv2 = np.array([lid, self._weight_at(p2)], dtype=np.float64)
            self._tris.setdefault(mat, []).append((p0, p1, p2, n0, n1, n2, uv0, uv1, uv2, ao[0], ao[1], ao[2]))
            self._masks.setdefault(mat, []).append(self.skin_mask)

        def add_tapered_limb(self, p0, p1, r0, r1, sides, mat, limb_id, w0, w1, mask=MASK_PRIMARY):
            self.limb_id = limb_id
            self.w_lo = w0
            self.w_hi = w1
            self.y_w_p0 = np.array(p0, dtype=np.float64)
            self.y_w_p1 = np.array(p1, dtype=np.float64)
            self.skin_mask = mask
            a = self.y_w_p0
            b = self.y_w_p1
            axis = _norm(b - a)
            ref = np.array([0.0, 1.0, 0.0], dtype=np.float64) if abs(axis[1]) < 0.9 else np.array([1.0, 0.0, 0.0], dtype=np.float64)
            u = _norm(np.cross(axis, ref))
            v = _norm(np.cross(axis, u))
            angs = np.linspace(0.0, math.tau, sides, endpoint=False)
            ring0, ring1, ns = [], [], []
            for th in angs:
                rad = u * math.cos(th) + v * math.sin(th)
                ring0.append(a + rad * r0)
                ring1.append(b + rad * r1)
                ns.append(rad)
            for k in range(sides):
                kn = (k + 1) % sides
                self._emit_quad(mat, ring0[k], ring1[k], ring1[kn], ring0[kn], ns[k], ns[k], ns[kn], ns[kn], ao=(0.94, 1.0, 1.0, 0.94))
            for c, ring, nc, flip in ((a, ring0, -axis, False), (b, ring1, axis, True)):
                for k in range(sides):
                    kn = (k + 1) % sides
                    if flip:
                        self._add_tri(mat, c, ring[kn], ring[k], nc, nc, nc)
                    else:
                        self._add_tri(mat, c, ring[k], ring[kn], nc, nc, nc)
            self.y_w_p0 = None
            self.y_w_p1 = None

    b = CozyBiterBuilder("big-biter")

    # 1. Chunky, low-slung Cozy Segmented Beetle Body (limb = 0)
    b.limb_id = 0
    b.w_lo = 0.0
    b.w_hi = 0.0
    # Broad deep chest cushion, thick hunched thorax barrel, plump curved abdomen & compact tucked tail belly
    b.add_ellipsoid(0.0, 0.96, -0.58, 0.50, 0.40, 0.46, u_segs=12, v_segs=6, half=False, mat="flesh_biter", rotx=0.10)
    b.add_ellipsoid(0.0, 1.06, -0.10, 0.58, 0.48, 0.54, u_segs=14, v_segs=6, half=False, mat="flesh_biter")
    b.add_ellipsoid(0.0, 0.98, 0.50, 0.50, 0.42, 0.52, u_segs=14, v_segs=6, half=False, mat="flesh_biter", rotx=-0.16)
    b.add_ellipsoid(0.0, 0.80, 0.92, 0.24, 0.22, 0.24, u_segs=10, v_segs=5, half=False, mat="flesh_biter", rotx=-0.28)

    # 2. Hunched Broad Layered Carapace Shells (chitin_big primary)
    b.skin_mask = MASK_PRIMARY
    # Hunched front collar hood overhanging head, wide shoulder dome, mid abdomen armor, overlapping armored tail cap
    b.add_ellipsoid(0.0, 1.24, -0.62, 0.55, 0.44, 0.44, u_segs=12, v_segs=5, half=True, mat="chitin_big", rotx=0.18)
    b.add_ellipsoid(0.0, 1.36, -0.10, 0.64, 0.48, 0.52, u_segs=14, v_segs=5, half=True, mat="chitin_big", rotx=0.04)
    b.add_ellipsoid(0.0, 1.22, 0.42, 0.58, 0.42, 0.46, u_segs=14, v_segs=5, half=True, mat="chitin_big", rotx=-0.16)
    b.add_ellipsoid(0.0, 0.92, 0.96, 0.38, 0.32, 0.36, u_segs=12, v_segs=5, half=True, mat="chitin_big", rotx=-0.52)
    b.add_ellipsoid(0.0, 0.78, 1.08, 0.26, 0.22, 0.22, u_segs=10, v_segs=4, half=False, mat="chitin_big", rotx=-0.58)
    # Chunky side hip pauldrons tucking tightly over leg sockets
    for sx in (-1.0, 1.0):
        b.add_ellipsoid(sx * 0.46, 1.14, -0.44, 0.22, 0.26, 0.36, u_segs=10, v_segs=4, half=False, mat="chitin_big", rotz=sx * -0.28)
        b.add_ellipsoid(sx * 0.48, 1.10, 0.26, 0.20, 0.24, 0.36, u_segs=10, v_segs=4, half=False, mat="chitin_big", rotz=sx * -0.28)

    # Bold high-contrast Tier-2 Accent Dorsal Chevron Bands, Spine Crests & Side Ribs
    b.skin_mask = MASK_ACCENT
    for cx, cy, cz, rx, ry, rz, tx in (
        (0.0, 1.58, -0.64, 0.26, 0.20, 0.24, 0.20),
        (0.0, 1.76, -0.14, 0.32, 0.24, 0.30, 0.04),
        (0.0, 1.56, 0.38, 0.28, 0.22, 0.28, -0.18),
        (0.0, 1.24, 0.86, 0.22, 0.18, 0.24, -0.36),
    ):
        b.add_ellipsoid(cx, cy, cz, rx, ry, rz, u_segs=10, v_segs=4, half=False, mat="chitin_big", rotx=tx)
    for sx in (-1.0, 1.0):
        b.add_beveled_frustum_box(sx * 0.44, 1.48, -0.18, 0.28, 0.42, 0.14, 0.28, 0.18, bevel=0.03, mat="chitin_big", rz=sx * -0.38)
        b.add_beveled_frustum_box(sx * 0.40, 1.34, 0.38, 0.24, 0.38, 0.12, 0.26, 0.16, bevel=0.025, mat="chitin_big", rx=-0.16, rz=sx * -0.40)

    # 3. Expressive Chunky Cozy Beetle Head & Mandibles (tucked forward under hood, facing -Z)
    b.skin_mask = MASK_PRIMARY
    b.add_ellipsoid(0.0, 1.02, -1.04, 0.40, 0.28, 0.36, u_segs=12, v_segs=5, half=False, mat="flesh_biter", rotx=0.14)
    b.add_ellipsoid(0.0, 1.20, -1.04, 0.44, 0.30, 0.40, u_segs=12, v_segs=5, half=True, mat="chitin_big", rotx=0.22)
    b.skin_mask = MASK_ACCENT
    b.add_ellipsoid(0.0, 1.40, -1.02, 0.24, 0.16, 0.28, u_segs=10, v_segs=4, half=False, mat="chitin_big", rotx=0.24)
    for sx in (-1.0, 1.0):
        b.add_ellipsoid(sx * 0.24, 1.20, -1.28, 0.095, 0.082, 0.082, u_segs=10, v_segs=4, half=False, mat="biter_eyes")
        b.add_beveled_box(sx * 0.25, 1.30, -1.24, 0.18, 0.055, 0.13, bevel=0.015, segs=1, mat="biter_claws", rx=0.22, ry=sx * 0.24, rz=sx * 0.26)
        b.add_tapered_limb((sx * 0.25, 1.36, -0.96), (sx * 0.40, 1.62, -1.14), 0.095, 0.030, 7, "biter_claws", 0, 0.0, 0.0)
        b.add_tapered_limb((sx * 0.24, 0.98, -1.22), (sx * 0.30, 0.96, -1.42), 0.095, 0.072, 7, "biter_fangs", 0, 0.0, 0.0)
        b.add_tapered_limb((sx * 0.30, 0.96, -1.42), (sx * 0.11, 0.95, -1.56), 0.072, 0.028, 7, "biter_fangs", 0, 0.0, 0.0)

    # 4. 6 Thick Muscular Beetle Legs aligned 1:1 with creature_rigs.json["big-biter"]["limbs"]
    foot_targets = (
        (-0.92, 0.0, -0.98),  # leg_la (1)
        (-0.98, 0.0, -0.14),  # leg_lb (2)
        (-0.92, 0.0, 0.96),   # leg_lc (3)
        (0.92, 0.0, -0.94),   # leg_ra (4)
        (0.98, 0.0, -0.02),   # leg_rb (5)
        (0.92, 0.0, 1.06),    # leg_rc (6)
    )
    for idx, limb_info in enumerate(rig_data["limbs"]):
        limb_id = idx + 1
        hip = np.array(limb_info["joint"], dtype=np.float64)
        knee = np.array(limb_info["knee"], dtype=np.float64)
        foot = np.array(foot_targets[idx], dtype=np.float64)
        ankle = foot + np.array([0.0, 0.14, 0.0], dtype=np.float64)

        b.limb_id = limb_id
        b.w_lo = 0.08
        b.w_hi = 0.08
        b.add_ellipsoid(hip[0], hip[1], hip[2], 0.17, 0.17, 0.17, u_segs=8, v_segs=4, half=False, mat="flesh_leg")

        # Stout femur + broad curved thigh armor plate
        b.add_tapered_limb(hip, knee, 0.175, 0.145, 8, "flesh_leg", limb_id, 0.05, 0.92)
        mid_femur = hip * 0.35 + knee * 0.65 + np.array([0.0, 0.075, 0.0])
        b.limb_id = limb_id
        b.w_lo = 0.72
        b.skin_mask = MASK_PRIMARY
        b.add_ellipsoid(mid_femur[0], mid_femur[1], mid_femur[2], 0.16, 0.15, 0.19, u_segs=8, v_segs=4, half=False, mat="chitin_big")

        # Rounded tier-2 accent knee guard
        b.limb_id = limb_id
        b.w_lo = 0.96
        b.skin_mask = MASK_ACCENT
        b.add_ellipsoid(knee[0], knee[1], knee[2], 0.155, 0.155, 0.155, u_segs=8, v_segs=4, half=False, mat="chitin_big")

        # Muscular tapered tibia + chunky beetle claw foot flush on y = 0.0
        b.add_tapered_limb(knee, ankle, 0.140, 0.088, 8, "flesh_leg", limb_id, 0.98, 1.0)
        claw_tip = foot + np.array([0.08 * (1.0 if foot[0] > 0 else -1.0), 0.04, 0.0])
        b.add_tapered_limb(ankle, claw_tip, 0.092, 0.032, 7, "biter_claws", limb_id, 1.0, 1.0)
        b.limb_id = limb_id
        b.w_lo = 1.0
        b.add_ellipsoid(foot[0], 0.055, foot[2], 0.115, 0.055, 0.130, u_segs=8, v_segs=4, half=False, mat="biter_claws")

    # Helper to bake a posed snapshot OR export the live rig GLB
    def _export_biter_variant(out_name, pose_entry=None, static_pose=False):
        tris_out = {}
        masks_out = {}
        limbs_list = rig_data["limbs"]

        for mat_name, tri_list in b._tris.items():
            mlist = b._masks[mat_name]
            out_t, out_m = [], []
            for tri, msk in zip(tri_list, mlist):
                p_arr = [tri[0].copy(), tri[1].copy(), tri[2].copy()]
                n_arr = [tri[3].copy(), tri[4].copy(), tri[5].copy()]
                uv_arr = [tri[6].copy(), tri[7].copy(), tri[8].copy()]
                ao_arr = (tri[9], tri[10], tri[11])

                if pose_entry is not None:
                    legs_pose = pose_entry.get("legs", [])
                    at = np.array(pose_entry["at"], dtype=np.float64)
                    to = np.array(pose_entry["to"], dtype=np.float64)
                    turn = pose_entry["turn"]
                    scale = float(pose_entry.get("scale", 1.0))
                    for k in range(3):
                        lid = int(round(uv_arr[k][0]))
                        w = float(uv_arr[k][1])
                        if 1 <= lid <= len(legs_pose) and w > 0.0:
                            li = limbs_list[lid - 1]
                            joint = np.array(li["joint"], dtype=np.float64)
                            lift_ax = np.array(li["lift"], dtype=np.float64)
                            swing_ax = np.array(li["swing"], dtype=np.float64)
                            knee_pt = np.array(li["knee"], dtype=np.float64)
                            reach = float(li["reach"])
                            sw_a, lf_a, kn_a = float(legs_pose[lid - 1][0]), float(legs_pose[lid - 1][1]), float(legs_pose[lid - 1][2])

                            pv = p_arr[k] - joint
                            nn = n_arr[k]
                            if reach > 0.0 and abs(kn_a) > 1e-6:
                                kp = knee_pt - joint
                                fold = kn_a * _smoothstep(0.45 * reach, 0.57 * reach, float(np.linalg.norm(pv)))
                                pv = kp + _rodrigues_turn(pv - kp, lift_ax, fold)
                                nn = _rodrigues_turn(nn, lift_ax, fold)
                            pv = _rodrigues_turn(pv, lift_ax, lf_a * w)
                            nn = _rodrigues_turn(nn, lift_ax, lf_a * w)
                            pv = _rodrigues_turn(pv, swing_ax, sw_a * w)
                            nn = _rodrigues_turn(nn, swing_ax, sw_a * w)
                            p_arr[k] = joint + pv
                            n_arr[k] = nn
                        # Body fall / attack rear transform
                        p_arr[k] = to + _quat_rot((p_arr[k] - at) * scale, turn)
                        n_arr[k] = _norm(_quat_rot(n_arr[k], turn))
                        if static_pose:
                            uv_arr[k] = np.array([0.0, 0.0], dtype=np.float64)

                out_t.append((p_arr[0], p_arr[1], p_arr[2], n_arr[0], n_arr[1], n_arr[2], uv_arr[0], uv_arr[1], uv_arr[2], *ao_arr))
                out_m.append(msk)
            tris_out[mat_name] = out_t
            masks_out[mat_name] = out_m

        # Ground at exact y_min = 0.0
        ys = [t[i][1] for tl in tris_out.values() for t in tl for i in (0, 1, 2)]
        y_min = min(ys) if ys else 0.0
        y_max = max(ys) if ys else 1.0
        y_span = max(y_max - y_min, 0.25)
        shift_y = -y_min
        if abs(shift_y) > 1e-6:
            for tl in tris_out.values():
                for idx, tri in enumerate(tl):
                    p0, p1, p2 = tri[0].copy(), tri[1].copy(), tri[2].copy()
                    p0[1] += shift_y; p1[1] += shift_y; p2[1] += shift_y
                    tl[idx] = (p0, p1, p2, *tri[3:])

        bb = BinBuilder()
        prims = []
        out_mats = []
        gf = np.array((0.88, 0.86, 0.84), dtype=np.float32)
        gt = np.array((1.00, 1.00, 0.99), dtype=np.float32)

        for mat_name in sorted(tris_out.keys()):
            tri_list = tris_out[mat_name]
            msk_list = masks_out[mat_name]
            if not tri_list:
                continue
            hex_c, rough, metal = PALETTE[mat_name]
            mat_doc = {
                "name": mat_name,
                "pbrMetallicRoughness": {
                    "baseColorFactor": [*hex_to_linear(hex_c), 1.0],
                    "metallicFactor": float(metal),
                    "roughnessFactor": float(rough),
                },
            }
            if mat_name in EMISSIVE:
                mat_doc["emissiveFactor"] = list(EMISSIVE[mat_name])
            out_mats.append(mat_doc)

            is_chitin = (mat_name == "chitin_big")
            rows = []
            u16_rows = []
            for tri, msk in zip(tri_list, msk_list):
                p0, p1, p2, n0, n1, n2, uv0, uv1, uv2, ao0, ao1, ao2 = tri
                mr, mg, mb, ma = msk
                u16_tuple = (
                    int(round(max(0.0, min(1.0, mr / 4.0)) * 65535)),
                    int(round(max(0.0, min(1.0, mg / 4.0)) * 65535)),
                    int(round(max(0.0, min(1.0, mb / 4.0)) * 65535)),
                    int(round(max(0.0, min(1.0, ma)) * 65535)),
                )
                for p, n, uv, ao in ((p0, n0, uv0, ao0), (p1, n1, uv1, ao1), (p2, n2, uv2, ao2)):
                    t_h = max(0.0, min(1.0, (p[1]) / y_span))
                    t_s = t_h * t_h * (3.0 - 2.0 * t_h)
                    c_rgb = (gf * (1.0 - t_s) + gt * t_s) * ao
                    rows.append([
                        p[0], p[1], p[2],
                        n[0], n[1], n[2],
                        uv[0], uv[1],
                        c_rgb[0], c_rgb[1], c_rgb[2], 1.0,
                    ])
                    if is_chitin:
                        u16_rows.append(u16_tuple)

            rows_arr = np.array(rows, dtype=np.float32)
            if is_chitin:
                u16_arr = np.array(u16_rows, dtype=np.uint16)
                combined = np.hstack([rows_arr, u16_arr.astype(np.float32)])
                _, first_idx, inverse = np.unique(combined, axis=0, return_index=True, return_inverse=True)
                order = np.argsort(first_idx)
                inv_map = np.empty_like(order)
                inv_map[order] = np.arange(len(order))
                keep = first_idx[order]
                unique = rows_arr[keep]
                unique_u16 = u16_arr[keep]
                inverse = inv_map[inverse.reshape(-1)]
            else:
                unique, inverse = np.unique(rows_arr, axis=0, return_inverse=True)
                inverse = inverse.reshape(-1)

            attrs = {
                "POSITION": bb.add_accessor(unique[:, 0:3], "VEC3", with_minmax=True),
                "NORMAL": bb.add_accessor(unique[:, 3:6], "VEC3"),
                "TEXCOORD_0": bb.add_accessor(unique[:, 6:8], "VEC2"),
                "COLOR_0": bb.add_accessor(unique[:, 8:12], "VEC4"),
            }
            if is_chitin:
                # Godot 4 GLTFDocument requires dense TEXCOORD_0..5 indices to load TEXCOORD_4/5 into ARRAY_CUSTOM1.
                # TEXCOORD_1 = (0, 0.5) & TEXCOORD_2/3 = (1, 1) match factorio_material neutral defaults.
                uv2_arr = np.tile(np.array([[0.0, 0.5]], dtype=np.float32), (len(unique), 1))
                c0_arr = np.ones((len(unique), 2), dtype=np.float32)
                attrs["TEXCOORD_1"] = bb.add_accessor(uv2_arr, "VEC2")
                attrs["TEXCOORD_2"] = bb.add_accessor(c0_arr, "VEC2")
                attrs["TEXCOORD_3"] = bb.add_accessor(c0_arr, "VEC2")

                def add_u16_vec2(arr_u16):
                    raw = arr_u16.astype("<u2").tobytes()
                    bv_i = bb.add_view(raw)
                    acc_i = len(bb.accessors)
                    bb.accessors.append({
                        "bufferView": bv_i,
                        "componentType": 5123,
                        "normalized": True,
                        "count": len(arr_u16),
                        "type": "VEC2",
                    })
                    return acc_i
                attrs["TEXCOORD_4"] = add_u16_vec2(unique_u16[:, 0:2])
                attrs["TEXCOORD_5"] = add_u16_vec2(unique_u16[:, 2:4])

            idx_arr = inverse.astype(np.uint16 if len(unique) < 65535 else np.uint32)
            prims.append({
                "attributes": attrs,
                "indices": bb.add_accessor(idx_arr, "SCALAR", target=34963),
                "material": len(out_mats) - 1,
                "mode": 4,
            })

        doc = {
            "asset": {"version": "2.0", "generator": ctx["GENERATOR"]},
            "scene": 0,
            "scenes": [{"name": "Scene", "nodes": [0]}],
            "nodes": [{"name": "body", "mesh": 0}],
            "meshes": [{"name": out_name, "primitives": prims}],
            "materials": out_mats,
            "buffers": [{"byteLength": len(bb.buf)}],
            "bufferViews": bb.views,
            "accessors": bb.accessors,
        }
        write_glb(os.path.join(out_dir, f"{out_name}.glb"), doc, bb.buf)

    count = 0
    _export_biter_variant("big-biter", pose_entry=None, static_pose=False)
    count += 1
    for sfx in ("-attack", "-corpse", "-corpse-1", "-corpse-2", "-corpse-3"):
        pname = f"big-biter{sfx}"
        _export_biter_variant(pname, pose_entry=poses_data.get(pname), static_pose=True)
        count += 1
    return count


# ---------------------------------------------------------------------------
# Entrypoint called by build_cozy_pack.py
# ---------------------------------------------------------------------------

def build_all_extra_models(ctx):
    belts_n = _build_belts(ctx)
    ugs_n = _build_undergrounds(ctx)
    split_n = _build_splitters(ctx)
    ins_n = _build_inserters(ctx)
    walls_n = _build_stone_walls(ctx)
    ore_ent_n, item_extra_n = _build_ores_and_items(ctx)
    pipes_n = _build_all_pipes(ctx)
    heat_pipes_n = _build_all_heat_pipes(ctx)
    wet_n = _build_wet_drill(ctx)
    char_n = _build_character_suite(ctx)
    biter_n = _build_biters(ctx)
    return {
        "belts": belts_n,
        "undergrounds": ugs_n,
        "splitters": split_n,
        "inserters": ins_n,
        "walls": walls_n,
        "ore_entities": ore_ent_n,
        "pipes": pipes_n,
        "heat_pipes": heat_pipes_n,
        "wet_drill": wet_n,
        "characters": char_n,
        "biters": biter_n,
        "extra_items": item_extra_n,
    }
