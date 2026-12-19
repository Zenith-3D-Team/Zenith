#!/usr/bin/env python3
"""Converts Placeholders rigid `anim_*` node models into baked glTF 2.0 skeletal clips.

Pure Python + numpy (no Blender required), modeled on `make_baked_fixture.py`.
Preserves all existing PBR textures, images, samplers, materials, UVs, normals,
tangents, and extra vertex attributes while replacing `body` + `anim_*` nodes
with a single skinned mesh (`JOINTS_0`, `WEIGHTS_0`, `skins`, `animations`).

Supported profiles:
    - `gate`: 2-bone skin (`Base`, `Gate_Door`), 1.0s linear ground slide `-(height - 0.05)`.
    - `gun-turret`: `Base` -> `Rotation_Plate` -> (`Gun_Barrel`, `Muzzle_Flash`),
      root `extras.zenith_action_seconds = [1.0, 1.1]`, deploy + recoil + muzzle anchor.
    - `splitter`: `Base` + animated gear/crank/rack bones, 0.762s loop (31 keys).
    - `burner-mining-drill`: `Base` + `Drillbit` (plunge + spin) + gear/rod bones,
      2.133s loop (65 keys) compatible with `ModelSkin.drill_down_frames()`.

Usage:
    python tools/models/anim_to_baked.py [names_or_glb_paths...]
    python tools/models/anim_to_baked.py --dry-run gate gun-turret
"""

import argparse
import copy
import json
import math
import os
import struct
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
PLACEHOLDERS_DIR = os.path.join(REPO, "client", "assets", "models", "packs", "placeholders")

DEFAULT_TARGETS = (
    "splitter",
    "burner-mining-drill",
    "burner-mining-drill-east",
    "burner-mining-drill-south",
    "burner-mining-drill-west",
    "gun-turret",
    "gate",
)

CT_TO_DTYPE = {
    5120: np.int8,
    5121: np.uint8,
    5122: np.int16,
    5123: np.uint16,
    5125: np.uint32,
    5126: np.float32,
}
DTYPE_TO_CT = {
    np.dtype("<i1"): 5120,
    np.dtype("<u1"): 5121,
    np.dtype("<i2"): 5122,
    np.dtype("<u2"): 5123,
    np.dtype("<u4"): 5125,
    np.dtype("<f4"): 5126,
}
TYPE_WIDTH = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT4": 16}

# Splitter cycles matching client/scripts/world/model_library.gd CYCLES.
SPLITTER_PERIOD = 0.762
SPLITTER_KEYS = 31
SPLITTER_CRANKS = {
    "crank_split_wa": (0.96, 0.5),
    "crank_split_wb": (-0.96, 0.5),
    "crank_split_ea": (0.96, 0.0),
    "crank_split_eb": (-0.96, 0.0),
}

# Burner mining drill cycles matching model_library.gd CYCLES + plunge.
BMD_PERIOD = 2.133
BMD_KEYS = 65
BMD_GEAR_ANGLE = math.tau * 0.25
BMD_GEAR_R_ANGLE = -math.tau * 0.25 * 0.17 / 0.13


def read_glb(path):
    """Read a GLB file and return (doc, bin_bytes)."""
    with open(path, "rb") as f:
        data = f.read()
    magic, version, _ = struct.unpack_from("<III", data, 0)
    if magic != 0x46546C67 or version != 2:
        raise ValueError(f"{path}: not a glTF 2.0 binary")
    offset = 12
    doc = None
    bin_bytes = b""
    while offset + 8 <= len(data):
        chunk_len, chunk_type = struct.unpack_from("<II", data, offset)
        payload = data[offset + 8 : offset + 8 + chunk_len]
        if chunk_type == 0x4E4F534A:
            doc = json.loads(payload.decode("utf-8"))
        elif chunk_type == 0x004E4942:
            bin_bytes = payload
        offset += 8 + chunk_len
    if doc is None:
        raise ValueError(f"{path}: missing JSON chunk")
    return doc, bin_bytes


def write_glb(path, doc, bin_bytes):
    """Write a glTF 2.0 binary (.glb) with 4-byte chunk alignment."""
    blob = bytearray(bin_bytes)
    while len(blob) % 4:
        blob.append(0)
    doc["buffers"] = [{"byteLength": len(blob)}]
    js = json.dumps(doc, separators=(",", ":")).encode("utf-8")
    while len(js) % 4:
        js += b" "
    total = 12 + 8 + len(js) + 8 + len(blob)
    out = (
        struct.pack("<III", 0x46546C67, 2, total)
        + struct.pack("<II", len(js), 0x4E4F534A)
        + js
        + struct.pack("<II", len(blob), 0x004E4942)
        + bytes(blob)
    )
    with open(path, "wb") as f:
        f.write(out)


def read_accessor(doc, bin_bytes, acc_idx):
    """Read an accessor as a numpy array plus (componentType, type, normalized)."""
    acc = doc["accessors"][acc_idx]
    ct = acc["componentType"]
    typ = acc["type"]
    norm = bool(acc.get("normalized", False))
    count = int(acc["count"])
    width = TYPE_WIDTH[typ]
    dt = np.dtype(CT_TO_DTYPE[ct]).newbyteorder("<")
    bv = doc["bufferViews"][acc["bufferView"]]
    off = int(bv.get("byteOffset", 0)) + int(acc.get("byteOffset", 0))
    stride = int(bv.get("byteStride", 0))
    elem_bytes = width * dt.itemsize
    if stride and stride != elem_bytes:
        arr = np.empty((count, width), dtype=dt)
        for i in range(count):
            arr[i] = np.frombuffer(bin_bytes, dtype=dt, count=width, offset=off + i * stride)
    else:
        arr = np.frombuffer(bin_bytes, dtype=dt, count=count * width, offset=off).copy()
        if width > 1:
            arr = arr.reshape((count, width))
    return arr, ct, typ, norm


def quat_to_mat4(q):
    """Convert glTF quaternion [x, y, z, w] to 4x4 matrix."""
    x, y, z, w = q
    m = np.eye(4, dtype=np.float64)
    m[0, 0] = 1.0 - 2.0 * (y * y + z * z)
    m[0, 1] = 2.0 * (x * y - z * w)
    m[0, 2] = 2.0 * (x * z + y * w)
    m[1, 0] = 2.0 * (x * y + z * w)
    m[1, 1] = 1.0 - 2.0 * (x * x + z * z)
    m[1, 2] = 2.0 * (y * z - x * w)
    m[2, 0] = 2.0 * (x * z - y * w)
    m[2, 1] = 2.0 * (y * z + x * w)
    m[2, 2] = 1.0 - 2.0 * (x * x + y * y)
    return m


def axis_angle_quat(axis, angle):
    """Unit quaternion [x, y, z, w] for rotation by angle (rad) about unit axis."""
    ax = np.asarray(axis, dtype=np.float64)
    ax = ax / np.linalg.norm(ax)
    s = math.sin(angle * 0.5)
    c = math.cos(angle * 0.5)
    return [float(ax[0] * s), float(ax[1] * s), float(ax[2] * s), float(c)]


def node_local_mat4(node):
    """Compute a glTF node's local 4x4 transform matrix."""
    if "matrix" in node:
        return np.array(node["matrix"], dtype=np.float64).reshape((4, 4)).T
    t = np.eye(4, dtype=np.float64)
    if "translation" in node:
        t[:3, 3] = node["translation"]
    r = quat_to_mat4(node.get("rotation", [0.0, 0.0, 0.0, 1.0]))
    s = np.eye(4, dtype=np.float64)
    if "scale" in node:
        s[0, 0], s[1, 1], s[2, 2] = node["scale"]
    return t @ r @ s


def translation_mat4(vec):
    m = np.eye(4, dtype=np.float64)
    m[:3, 3] = vec
    return m


def inv_bind_col_major(world_pos):
    """Column-major 4x4 inverse bind matrix for a pure-translation joint at world_pos."""
    return [
        1.0, 0.0, 0.0, 0.0,
        0.0, 1.0, 0.0, 0.0,
        0.0, 0.0, 1.0, 0.0,
        float(-world_pos[0]), float(-world_pos[1]), float(-world_pos[2]), 1.0,
    ]


def collect_scene_mesh_nodes(doc):
    """Walk scene graph and return list of (node_idx, node_name, world_mat4, primitives)."""
    nodes = doc.get("nodes", [])
    scenes = doc.get("scenes", [])
    if not scenes:
        roots = list(range(len(nodes)))
    else:
        roots = scenes[doc.get("scene", 0)].get("nodes", [])

    out = []

    def visit(ni, parent_m):
        node = nodes[ni]
        wm = parent_m @ node_local_mat4(node)
        if "mesh" in node:
            mesh = doc["meshes"][node["mesh"]]
            out.append((ni, node.get("name", f"node_{ni}"), wm, mesh["primitives"]))
        for ci in node.get("children", []):
            visit(ci, wm)

    eye = np.eye(4, dtype=np.float64)
    for r in roots:
        visit(r, eye)
    return out


def extract_prim_data(doc, bin_bytes, prim, world_mat4):
    """Extract primitive attributes and triangles transformed by world_mat4."""
    attrs = {}
    attr_meta = {}
    for name, acc_idx in prim["attributes"].items():
        arr, ct, typ, norm = read_accessor(doc, bin_bytes, acc_idx)
        attrs[name] = arr
        attr_meta[name] = (ct, typ, norm)

    n_verts = len(attrs["POSITION"])
    if "indices" in prim:
        idx, _, _, _ = read_accessor(doc, bin_bytes, prim["indices"])
        idx = idx.astype(np.uint32).reshape(-1)
    else:
        idx = np.arange(n_verts, dtype=np.uint32)

    # Transform POSITION, NORMAL, TANGENT into world/model rest coordinates.
    lin = world_mat4[:3, :3]
    trn = world_mat4[:3, 3]
    pos = attrs["POSITION"].astype(np.float64)
    attrs["POSITION"] = ((pos @ lin.T) + trn).astype(np.float32)

    nmat = np.linalg.inv(lin).T
    if "NORMAL" in attrs:
        nrm = attrs["NORMAL"].astype(np.float64) @ nmat.T
        lens = np.linalg.norm(nrm, axis=1, keepdims=True)
        lens = np.where(lens > 1e-12, lens, 1.0)
        attrs["NORMAL"] = (nrm / lens).astype(np.float32)
    if "TANGENT" in attrs:
        tan = attrs["TANGENT"].astype(np.float64)
        xyz = tan[:, :3] @ lin.T
        lens = np.linalg.norm(xyz, axis=1, keepdims=True)
        lens = np.where(lens > 1e-12, lens, 1.0)
        tan[:, :3] = xyz / lens
        if np.linalg.det(lin) < 0:
            tan[:, 3] = -tan[:, 3]
        attrs["TANGENT"] = tan.astype(np.float32)

    return {
        "material": prim.get("material"),
        "mode": prim.get("mode", 4),
        "attrs": attrs,
        "attr_meta": attr_meta,
        "indices": idx,
    }


def transform_chunk_inplace(chunk, mat4):
    """Apply an additional 4x4 transform to a chunk's POSITION, NORMAL, TANGENT."""
    lin = mat4[:3, :3]
    trn = mat4[:3, 3]
    pos = chunk["attrs"]["POSITION"].astype(np.float64)
    chunk["attrs"]["POSITION"] = ((pos @ lin.T) + trn).astype(np.float32)
    nmat = np.linalg.inv(lin).T
    if "NORMAL" in chunk["attrs"]:
        nrm = chunk["attrs"]["NORMAL"].astype(np.float64) @ nmat.T
        lens = np.linalg.norm(nrm, axis=1, keepdims=True)
        lens = np.where(lens > 1e-12, lens, 1.0)
        chunk["attrs"]["NORMAL"] = (nrm / lens).astype(np.float32)
    if "TANGENT" in chunk["attrs"]:
        tan = chunk["attrs"]["TANGENT"].astype(np.float64)
        xyz = tan[:, :3] @ lin.T
        lens = np.linalg.norm(xyz, axis=1, keepdims=True)
        lens = np.where(lens > 1e-12, lens, 1.0)
        tan[:, :3] = xyz / lens
        chunk["attrs"]["TANGENT"] = tan.astype(np.float32)


def split_chunk_by_components(chunk, pred_world_center):
    """Split a chunk into (true_chunk_or_None, false_chunk_or_None) by connected component."""
    pos = chunk["attrs"]["POSITION"]
    tris = chunk["indices"].reshape(-1, 3)
    n_verts = len(pos)
    parent = list(range(n_verts))

    def find(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    def union(a, b):
        ra, rb = find(a), find(b)
        if ra != rb:
            parent[rb] = ra

    qpos = np.round(pos, 4)
    vmap = {}
    for i, p in enumerate(qpos):
        key = (float(p[0]), float(p[1]), float(p[2]))
        if key in vmap:
            union(vmap[key], i)
        else:
            vmap[key] = i
    for a, b, c in tris:
        union(int(a), int(b))
        union(int(b), int(c))

    comps = {}
    for ti, (a, b, c) in enumerate(tris):
        comps.setdefault(find(int(a)), []).append(ti)

    true_tris, false_tris = [], []
    for t_list in comps.values():
        vs = np.unique(tris[t_list])
        c_pos = (pos[vs].min(axis=0) + pos[vs].max(axis=0)) * 0.5
        if pred_world_center(c_pos, pos[vs]):
            true_tris.extend(t_list)
        else:
            false_tris.extend(t_list)

    def subset(tri_indices):
        if not tri_indices:
            return None
        sub_tris = tris[tri_indices]
        used, inv = np.unique(sub_tris, return_inverse=True)
        new_attrs = {k: v[used].copy() for k, v in chunk["attrs"].items()}
        return {
            "material": chunk["material"],
            "mode": chunk["mode"],
            "attrs": new_attrs,
            "attr_meta": dict(chunk["attr_meta"]),
            "indices": inv.reshape(-1).astype(np.uint32),
            "joint": chunk.get("joint", 0),
        }

    return subset(true_tris), subset(false_tris)


def strip_anim_kind(node_name):
    """Match ModelLibrary.kind(): strip 'anim_', '.001', trailing digits and '_'."""
    k = node_name[len("anim_") :] if node_name.startswith("anim_") else node_name
    k = k.split(".", 1)[0]
    while k and k[-1].isdigit():
        k = k[:-1]
    return k.rstrip("_")


def build_gate_profile(mesh_nodes):
    """Gate profile: Base (0), Gate_Door (1), 1.0s linear ground slide."""
    joints = [
        {"name": "Base", "parent": -1, "world_pos": [0.0, 0.0, 0.0], "inv_bind": inv_bind_col_major([0, 0, 0])},
        {"name": "Gate_Door", "parent": 0, "world_pos": [0.0, 0.0, 0.0], "inv_bind": inv_bind_col_major([0, 0, 0])},
    ]
    chunks = []
    door_lo_y = math.inf
    door_hi_y = -math.inf

    for _, name, wm, prims in mesh_nodes:
        is_door = name.startswith("anim_gate_door")
        j_idx = 1 if is_door else 0
        for pr in prims:
            ch = extract_prim_data_with_joint(pr, wm, j_idx)
            if is_door:
                ys = ch["attrs"]["POSITION"][:, 1]
                door_lo_y = min(door_lo_y, float(ys.min()))
                door_hi_y = max(door_hi_y, float(ys.max()))
            chunks.append(ch)

    if door_hi_y <= door_lo_y:
        raise ValueError("gate profile found no anim_gate_door geometry")
    door_height = door_hi_y - door_lo_y
    slide_y = -(door_height - 0.05)

    times = np.array([0.0, 1.0], dtype=np.float32)
    trans = np.array([[0.0, 0.0, 0.0], [0.0, slide_y, 0.0]], dtype=np.float32)
    anim = {
        "name": "GateOpen",
        "channels": [(1, "translation", times, trans, "LINEAR")],
    }
    return chunks, joints, anim, {}


def build_gun_turret_profile(mesh_nodes):
    """Gun-turret profile: Base, Rotation_Plate, Gun_Barrel, Muzzle_Flash."""
    head_nodes = [(ni, nm, wm, prs) for ni, nm, wm, prs in mesh_nodes if nm.startswith("anim_")]
    body_nodes = [(ni, nm, wm, prs) for ni, nm, wm, prs in mesh_nodes if not nm.startswith("anim_")]
    if not head_nodes:
        raise ValueError("gun-turret profile found no anim_* head node")

    # Head pivot is the anim_turret_head node's world translation (e.g. [0, 0.65, 0]).
    pivot_pos = head_nodes[0][2][:3, 3].copy()
    head_chunks = []
    for _, _, wm, prs in head_nodes:
        for pr in prs:
            head_chunks.append(extract_prim_data_with_joint(pr, wm, 1))

    all_head_pos = np.concatenate([c["attrs"]["POSITION"] for c in head_chunks], axis=0)
    head_min = all_head_pos.min(axis=0)
    head_max = all_head_pos.max(axis=0)
    head_size_y = float(head_max[1] - head_min[1])

    # Muzzle position at frontmost -Z vertices of the ready (level) pose.
    z_min = float(head_min[2])
    front_pts = all_head_pos[all_head_pos[:, 2] <= z_min + 0.05]
    muzzle_world = np.array([
        float(front_pts[:, 0].mean()),
        float(front_pts[:, 1].mean()),
        z_min,
    ], dtype=np.float64)

    # Turret fold parameters matching Turrets.TURRETS["gun-turret"]["pose"].
    drop_y = -0.06 * head_size_y
    fold_pitch = -0.18
    recoil_dist = 0.05

    split_y = float(head_min[1] + 0.45 * head_size_y)
    trunnion_y = float(front_pts[:, 1].mean())
    trunnion_pos = np.array([0.0, trunnion_y, 0.0], dtype=np.float64)

    # Pre-pose Rotation_Plate and Gun_Barrel vertices into their t=0 folded pose so
    # skinning matrices at frame 0 are identity (exact match with static rest AABB).
    m_fold_rp = translation_mat4([0.0, drop_y, 0.0])
    r_fold_gb = np.eye(4, dtype=np.float64)
    r_fold_gb[:3, :3] = quat_to_mat4(axis_angle_quat([1, 0, 0], fold_pitch))[:3, :3]
    m_fold_gb = (
        translation_mat4(trunnion_pos)
        @ r_fold_gb
        @ translation_mat4(-trunnion_pos)
        @ m_fold_rp
    )

    chunks = []
    for _, _, wm, prs in body_nodes:
        for pr in prs:
            chunks.append(extract_prim_data_with_joint(pr, wm, 0))

    for hc in head_chunks:
        gb_part, rp_part = split_chunk_by_components(hc, lambda c, _vs: float(c[1]) >= split_y)
        if rp_part is not None:
            rp_part["joint"] = 1
            transform_chunk_inplace(rp_part, m_fold_rp)
            chunks.append(rp_part)
        if gb_part is not None:
            gb_part["joint"] = 2
            transform_chunk_inplace(gb_part, m_fold_gb)
            chunks.append(gb_part)

    # Joints: 0=Base, 1=Rotation_Plate, 2=Gun_Barrel, 3=Muzzle_Flash
    # Muzzle_Flash uses identity inverseBindMatrix so skin_bake row col-4 gives
    # its world-space position directly while its 3x3 scale is 0 at t=1.0.
    gb_rel = (trunnion_pos - pivot_pos).tolist()
    muzzle_rel = (muzzle_world - pivot_pos).tolist()
    joints = [
        {"name": "Base", "parent": -1, "world_pos": [0.0, 0.0, 0.0], "inv_bind": inv_bind_col_major([0, 0, 0])},
        {"name": "Rotation_Plate", "parent": 0, "world_pos": pivot_pos.tolist(), "inv_bind": inv_bind_col_major(pivot_pos)},
        {"name": "Gun_Barrel", "parent": 1, "world_pos": gb_rel, "inv_bind": inv_bind_col_major(trunnion_pos)},
        {"name": "Muzzle_Flash", "parent": 1, "world_pos": muzzle_rel, "inv_bind": inv_bind_col_major([0, 0, 0])},
    ]

    # 67 keys at 60 fps (0.0 .. 1.1s): 0..1.0 deploy, 1.0..1.1 recoil + muzzle flash.
    n_keys = 67
    times = np.linspace(0.0, 1.1, n_keys, dtype=np.float32)
    rp_trans = np.zeros((n_keys, 3), dtype=np.float32)
    gb_trans = np.zeros((n_keys, 3), dtype=np.float32)
    gb_rot = np.zeros((n_keys, 4), dtype=np.float32)
    mf_trans = np.zeros((n_keys, 3), dtype=np.float32)
    mf_scale = np.zeros((n_keys, 3), dtype=np.float32)

    for k, t in enumerate(times):
        tf = float(t)
        if tf <= 1.0:
            s = tf * tf * (3.0 - 2.0 * tf)
            rp_y = float(pivot_pos[1]) - drop_y * s
            pitch = -fold_pitch * s
            rz = 0.0
            m_scl = 0.0
        else:
            rp_y = float(pivot_pos[1]) - drop_y
            pitch = -fold_pitch
            u = (tf - 1.0) / 0.1
            rz = recoil_dist * math.sin(math.pi * min(max(u, 0.0), 1.0))
            m_scl = 1.0 if 0.005 < u < 0.995 else 0.0
        rp_trans[k] = [float(pivot_pos[0]), rp_y, float(pivot_pos[2])]
        gb_trans[k] = [gb_rel[0], gb_rel[1], gb_rel[2] + rz]
        gb_rot[k] = axis_angle_quat([1, 0, 0], pitch)
        # Keep Muzzle_Flash world position at muzzle_world when Rotation_Plate is at ready height.
        mf_trans[k] = [muzzle_rel[0], muzzle_rel[1] + drop_y, muzzle_rel[2]]
        mf_scale[k] = [m_scl, m_scl, m_scl]

    anim = {
        "name": "TurretAction",
        "channels": [
            (1, "translation", times, rp_trans, "LINEAR"),
            (2, "translation", times, gb_trans, "LINEAR"),
            (2, "rotation", times, gb_rot, "LINEAR"),
            (3, "translation", times, mf_trans, "LINEAR"),
            (3, "scale", times, mf_scale, "LINEAR"),
        ],
    }
    extras = {"zenith_action_seconds": [1.0, 1.1]}
    return chunks, joints, anim, extras


def build_splitter_profile(mesh_nodes):
    """Splitter profile: Base + 8 animated bones, 0.762s loop (31 keys)."""
    joints = [
        {"name": "Base", "parent": -1, "world_pos": [0.0, 0.0, 0.0], "inv_bind": inv_bind_col_major([0, 0, 0])},
    ]
    chunks = []
    channels = []
    times = np.linspace(0.0, SPLITTER_PERIOD, SPLITTER_KEYS, dtype=np.float32)

    for _, name, wm, prs in mesh_nodes:
        if not name.startswith("anim_"):
            for pr in prs:
                chunks.append(extract_prim_data_with_joint(pr, wm, 0))
            continue

        kind = strip_anim_kind(name)
        j_idx = len(joints)
        pos = wm[:3, 3].copy()
        bone_name = name[len("anim_") :].replace(".", "_")
        joints.append({
            "name": bone_name,
            "parent": 0,
            "world_pos": pos.tolist(),
            "inv_bind": inv_bind_col_major(pos),
        })

        node_chunks = [extract_prim_data_with_joint(pr, wm, j_idx) for pr in prs]

        if kind in SPLITTER_CRANKS:
            ang, phase = SPLITTER_CRANKS[kind]
            # Pre-pose phase-shifted west cranks so frame 0 equals rest bind pose.
            if abs(phase) > 1e-6:
                ang0 = ang * (0.5 - 0.5 * math.cos(math.tau * phase))
                r0 = np.eye(4, dtype=np.float64)
                r0[:3, :3] = quat_to_mat4(axis_angle_quat([0, 0, 1], ang0))[:3, :3]
                pre_m = translation_mat4(pos) @ r0 @ translation_mat4(-pos)
                for ch in node_chunks:
                    transform_chunk_inplace(ch, pre_m)
            else:
                ang0 = 0.0

            rots = np.zeros((SPLITTER_KEYS, 4), dtype=np.float32)
            for k in range(SPLITTER_KEYS):
                u = k / (SPLITTER_KEYS - 1)
                a = ang * (0.5 - 0.5 * math.cos(math.tau * (u + phase))) - ang0
                rots[k] = axis_angle_quat([0, 0, 1], a)
            channels.append((j_idx, "rotation", times, rots, "LINEAR"))

        elif kind == "slide_split_rack":
            trns = np.zeros((SPLITTER_KEYS, 3), dtype=np.float32)
            for k in range(SPLITTER_KEYS):
                u = k / (SPLITTER_KEYS - 1)
                x = 0.5 - 0.5 * math.cos(math.tau * u)
                trns[k] = [float(pos[0] - 0.9 * x), float(pos[1]), float(pos[2])]
            channels.append((j_idx, "translation", times, trns, "LINEAR"))

        elif kind == "spin_gear":
            # 1 whole turn in 0.762s (~1.31 turns/s <= 5 turns/s) for seamless looping.
            rots = np.zeros((SPLITTER_KEYS, 4), dtype=np.float32)
            for k in range(SPLITTER_KEYS):
                u = k / (SPLITTER_KEYS - 1)
                rots[k] = axis_angle_quat([0, 1, 0], -math.tau * u)
            channels.append((j_idx, "rotation", times, rots, "LINEAR"))
        else:
            raise ValueError(f"splitter profile: unexpected anim node '{name}' (kind '{kind}')")

        chunks.extend(node_chunks)

    anim = {"name": "SplitterWork", "channels": channels}
    return chunks, joints, anim, {}


def build_bmd_profile(mesh_nodes):
    """Burner mining drill profile: Base + Drillbit (plunge+spin) + gears + rod, 2.133s (65 keys)."""
    joints = [
        {"name": "Base", "parent": -1, "world_pos": [0.0, 0.0, 0.0], "inv_bind": inv_bind_col_major([0, 0, 0])},
    ]
    chunks = []
    channels = []
    times = np.linspace(0.0, BMD_PERIOD, BMD_KEYS, dtype=np.float32)

    for _, name, wm, prs in mesh_nodes:
        if not name.startswith("anim_"):
            for pr in prs:
                chunks.append(extract_prim_data_with_joint(pr, wm, 0))
            continue

        kind = strip_anim_kind(name)
        j_idx = len(joints)
        pos = wm[:3, 3].copy()
        bone_name = "Drillbit" if kind == "spin_drill" else name[len("anim_") :].replace(".", "_")
        joints.append({
            "name": bone_name,
            "parent": 0,
            "world_pos": pos.tolist(),
            "inv_bind": inv_bind_col_major(pos),
        })

        for pr in prs:
            chunks.append(extract_prim_data_with_joint(pr, wm, j_idx))

        if kind == "spin_drill":
            # 2 whole turns in 2.133s (~0.938 turns/s) + 2 vertical plunges of 0.16 tiles
            # (from y=0.0 up to +0.16 and back to 0.0, travel > 0.08 near ground).
            rots = np.zeros((BMD_KEYS, 4), dtype=np.float32)
            trns = np.zeros((BMD_KEYS, 3), dtype=np.float32)
            for k in range(BMD_KEYS):
                u = k / (BMD_KEYS - 1)
                rots[k] = axis_angle_quat([0, 1, 0], -2.0 * math.tau * u)
                plunge = 0.16 * (0.5 - 0.5 * math.cos(2.0 * math.tau * u))
                trns[k] = [float(pos[0]), float(pos[1]) + plunge, float(pos[2])]
            channels.append((j_idx, "rotation", times, rots, "LINEAR"))
            channels.append((j_idx, "translation", times, trns, "LINEAR"))

        elif kind == "slide_bmd_rod":
            trns = np.zeros((BMD_KEYS, 3), dtype=np.float32)
            for k in range(BMD_KEYS):
                u = k / (BMD_KEYS - 1)
                bob = 0.06 * (0.5 - 0.5 * math.cos(2.0 * math.tau * u))
                trns[k] = [float(pos[0]), float(pos[1]) + bob, float(pos[2])]
            channels.append((j_idx, "translation", times, trns, "LINEAR"))

        elif kind in ("gear_bmd_ns", "gear_bmd_ew", "gear_bmd_r_ns", "gear_bmd_r_ew"):
            axis = [0, 0, 1] if kind.endswith("_ns") else [1, 0, 0]
            amp = BMD_GEAR_R_ANGLE if "_r_" in kind else BMD_GEAR_ANGLE
            rots = np.zeros((BMD_KEYS, 4), dtype=np.float32)
            for k in range(BMD_KEYS):
                u = k / (BMD_KEYS - 1)
                rots[k] = axis_angle_quat(axis, amp * math.sin(math.tau * u))
            channels.append((j_idx, "rotation", times, rots, "LINEAR"))

        else:
            raise ValueError(f"burner-mining-drill profile: unexpected anim node '{name}' (kind '{kind}')")

    anim = {"name": "DrillWork", "channels": channels}
    return chunks, joints, anim, {}


def detect_profile(path):
    """Infer profile name from GLB filename."""
    base = os.path.splitext(os.path.basename(path))[0].lower()
    if base == "gate":
        return "gate"
    if base == "gun-turret":
        return "gun-turret"
    if base == "splitter":
        return "splitter"
    if base.startswith("burner-mining-drill"):
        return "burner-mining-drill"
    raise ValueError(f"Cannot infer profile for '{base}'; specify --profile")


PROFILES = {
    "gate": build_gate_profile,
    "gun-turret": build_gun_turret_profile,
    "splitter": build_splitter_profile,
    "burner-mining-drill": build_bmd_profile,
}


def merge_chunks_by_material(chunks, drill_joint_idx=None):
    """Merge geometry chunks by (material, mode, attribute_signature) for the single skinned mesh."""
    groups = {}
    order = []
    for ch in chunks:
        sig = tuple(sorted(ch["attrs"].keys()))
        key = (ch["material"], ch["mode"], sig)
        if key not in groups:
            groups[key] = []
            order.append(key)
        groups[key].append(ch)

    if drill_joint_idx is not None:
        # Ensure the primitive holding Drillbit appears last among moving primitives so
        # ModelLibrary.Load populates bake["drill_down"] even on multi-material pre-PBR models.
        order.sort(key=lambda k: any(c.get("joint") == drill_joint_idx for c in groups[k]))

    merged = []
    for key in order:
        mat, mode, sig = key
        clist = groups[key]
        out_attrs = {}
        out_meta = dict(clist[0]["attr_meta"])
        for a in sig:
            out_attrs[a] = np.concatenate([c["attrs"][a] for c in clist], axis=0)

        joints_list = []
        weights_list = []
        idx_list = []
        v_off = 0
        for c in clist:
            nv = len(c["attrs"]["POSITION"])
            j_arr = np.zeros((nv, 4), dtype=np.uint16)
            j_arr[:, 0] = int(c.get("joint", 0))
            w_arr = np.zeros((nv, 4), dtype=np.float32)
            w_arr[:, 0] = 1.0
            joints_list.append(j_arr)
            weights_list.append(w_arr)
            idx_list.append(c["indices"] + v_off)
            v_off += nv

        out_attrs["JOINTS_0"] = np.concatenate(joints_list, axis=0)
        out_meta["JOINTS_0"] = (5123, "VEC4", False)
        out_attrs["WEIGHTS_0"] = np.concatenate(weights_list, axis=0)
        out_meta["WEIGHTS_0"] = (5126, "VEC4", False)

        merged.append({
            "material": mat,
            "mode": mode,
            "attrs": out_attrs,
            "attr_meta": out_meta,
            "indices": np.concatenate(idx_list, axis=0),
        })
    return merged


class BlobBuilder:
    """Packs GLB bufferViews and accessors with 4-byte alignment."""

    def __init__(self):
        self.blob = bytearray()
        self.views = []
        self.accs = []

    def add_raw_bytes(self, raw):
        while len(self.blob) % 4:
            self.blob.append(0)
        off = len(self.blob)
        self.blob.extend(raw)
        self.views.append({"buffer": 0, "byteOffset": off, "byteLength": len(raw)})
        return len(self.views) - 1

    def add_accessor(self, arr, ct, typ, norm=False, target=None, with_minmax=False):
        dt = np.dtype(CT_TO_DTYPE[ct]).newbyteorder("<")
        arr_le = np.ascontiguousarray(arr, dtype=dt)
        while len(self.blob) % 4:
            self.blob.append(0)
        off = len(self.blob)
        raw = arr_le.tobytes()
        self.blob.extend(raw)
        v = {"buffer": 0, "byteOffset": off, "byteLength": len(raw)}
        if target is not None:
            v["target"] = target
        self.views.append(v)
        acc = {
            "bufferView": len(self.views) - 1,
            "componentType": int(ct),
            "count": int(len(arr_le)),
            "type": typ,
        }
        if norm:
            acc["normalized"] = True
        if with_minmax:
            if typ == "SCALAR":
                acc["min"] = [float(arr_le.min())]
                acc["max"] = [float(arr_le.max())]
            else:
                acc["min"] = [float(x) for x in arr_le.min(axis=0)]
                acc["max"] = [float(x) for x in arr_le.max(axis=0)]
        self.accs.append(acc)
        return len(self.accs) - 1


def extract_prim_data_with_joint(prim, world_mat4, joint_idx):
    """Helper to extract primitive data and tag it with its owning bone joint index."""
    # Note: extract_prim_data is called via globals below.
    raise NotImplementedError


def _extract_prim_with_joint(doc, bin_bytes, prim, world_mat4, joint_idx):
    ch = extract_prim_data(doc, bin_bytes, prim, world_mat4)
    ch["joint"] = joint_idx
    return ch


def convert_doc(doc, bin_bytes, profile):
    """Convert an in-memory glTF (doc, bin_bytes) to a baked skinned glTF."""
    global extract_prim_data_with_joint
    extract_prim_data_with_joint = lambda pr, wm, ji: _extract_prim_with_joint(doc, bin_bytes, pr, wm, ji)

    mesh_nodes = collect_scene_mesh_nodes(doc)
    if not mesh_nodes:
        raise ValueError("no mesh nodes found in scene")

    chunks, joints, anim_spec, profile_extras = PROFILES[profile](mesh_nodes)

    drill_joint_idx = next((i for i, j in enumerate(joints) if j["name"] == "Drillbit"), None)
    merged_prims = merge_chunks_by_material(chunks, drill_joint_idx=drill_joint_idx)

    bb = BlobBuilder()

    # 1. Preserve all existing image bufferViews verbatim.
    new_images = []
    for img in doc.get("images", []):
        img_copy = copy.deepcopy(img)
        if "bufferView" in img:
            bv = doc["bufferViews"][img["bufferView"]]
            off = int(bv.get("byteOffset", 0))
            blen = int(bv["byteLength"])
            img_copy["bufferView"] = bb.add_raw_bytes(bin_bytes[off : off + blen])
        new_images.append(img_copy)

    # 2. Pack merged skinned mesh primitives.
    gltf_prims = []
    for mp in merged_prims:
        attrs_map = {}
        for attr_name, arr in mp["attrs"].items():
            ct, typ, norm = mp["attr_meta"][attr_name]
            attrs_map[attr_name] = bb.add_accessor(
                arr, ct, typ, norm=norm, target=34962, with_minmax=(attr_name == "POSITION")
            )
        idx_arr = mp["indices"]
        idx_ct = 5123 if len(mp["attrs"]["POSITION"]) <= 65535 else 5125
        idx_acc = bb.add_accessor(idx_arr, idx_ct, "SCALAR", target=34963)
        pr_obj = {"attributes": attrs_map, "indices": idx_acc, "mode": mp["mode"]}
        if mp["material"] is not None:
            pr_obj["material"] = mp["material"]
        gltf_prims.append(pr_obj)

    # 3. Pack inverseBindMatrices (column-major MAT4).
    ib_flat = np.array([j["inv_bind"] for j in joints], dtype=np.float32).reshape((len(joints), 16))
    ib_acc = bb.add_accessor(ib_flat, 5126, "MAT4")

    # 4. Build glTF node tree: 0=Root, 1=MeshNode, 2..=Joints.
    base_node_idx = 2
    nodes = [
        {"name": "Root", "children": [1, base_node_idx]},
        {"name": "Mesh", "mesh": 0, "skin": 0},
    ]
    joint_node_indices = []
    for ji, j in enumerate(joints):
        n_idx = base_node_idx + ji
        joint_node_indices.append(n_idx)
        node_obj = {"name": j["name"]}
        wp = j["world_pos"]
        if any(abs(v) > 1e-7 for v in wp):
            node_obj["translation"] = [float(v) for v in wp]
        children = [base_node_idx + ci for ci, cj in enumerate(joints) if cj["parent"] == ji]
        if children:
            node_obj["children"] = children
        nodes.append(node_obj)

    # 5. Pack animation samplers and channels (sharing identical time accessors).
    time_accs = {}
    gltf_samplers = []
    gltf_channels = []
    for j_idx, path, times, values, interp in anim_spec["channels"]:
        t_key = times.tobytes()
        if t_key not in time_accs:
            time_accs[t_key] = bb.add_accessor(times, 5126, "SCALAR", with_minmax=True)
        out_typ = "VEC4" if path == "rotation" else "VEC3"
        out_acc = bb.add_accessor(values, 5126, out_typ)
        s_idx = len(gltf_samplers)
        gltf_samplers.append({"input": time_accs[t_key], "output": out_acc, "interpolation": interp})
        gltf_channels.append({"sampler": s_idx, "target": {"node": joint_node_indices[j_idx], "path": path}})

    new_doc = {
        "asset": {"version": "2.0", "generator": "Zenith tools/models/anim_to_baked.py"},
        "scene": 0,
        "scenes": [{"name": "Scene", "nodes": [0]}],
        "nodes": nodes,
        "meshes": [{"name": "SkinnedMesh", "primitives": gltf_prims}],
        "skins": [{"name": "Rig", "joints": joint_node_indices, "inverseBindMatrices": ib_acc}],
        "animations": [{"name": anim_spec["name"], "samplers": gltf_samplers, "channels": gltf_channels}],
        "buffers": [{"byteLength": len(bb.blob)}],
        "bufferViews": bb.views,
        "accessors": bb.accs,
    }
    for key in ("materials", "textures", "samplers", "extensionsUsed", "extensionsRequired"):
        if key in doc:
            new_doc[key] = copy.deepcopy(doc[key])
    if new_images:
        new_doc["images"] = new_images

    extras = copy.deepcopy(doc.get("extras", {})) if isinstance(doc.get("extras"), dict) else {}
    extras.update(profile_extras)
    if extras:
        new_doc["extras"] = extras

    return new_doc, bytes(bb.blob)


def resolve_target(arg):
    """Resolve a path or Placeholders model name to an existing .glb file path."""
    if os.path.isfile(arg):
        return arg
    name = arg[:-4] if arg.endswith(".glb") else arg
    candidate = os.path.join(PLACEHOLDERS_DIR, name + ".glb")
    if os.path.isfile(candidate):
        return candidate
    raise FileNotFoundError(f"Cannot find GLB '{arg}' or '{candidate}'")


def main(argv=None):
    parser = argparse.ArgumentParser(description="Convert Placeholders anim_* GLBs to baked skeletal clips.")
    parser.add_argument("targets", nargs="*", help="GLB paths or Placeholders model names (default: all 7 targets).")
    parser.add_argument("--profile", choices=sorted(PROFILES.keys()), help="Override model profile detection.")
    parser.add_argument("--dry-run", action="store_true", help="Convert in memory and print summary without writing.")
    args = parser.parse_args(argv)

    targets = args.targets if args.targets else list(DEFAULT_TARGETS)
    for tgt in targets:
        path = resolve_target(tgt)
        profile = args.profile or detect_profile(path)
        doc, bin_bytes = read_glb(path)
        new_doc, new_bin = convert_doc(doc, bin_bytes, profile)
        joints = [new_doc["nodes"][j]["name"] for j in new_doc["skins"][0]["joints"]]
        tris = sum(new_doc["accessors"][pr["indices"]]["count"] // 3 for pr in new_doc["meshes"][0]["primitives"])
        mats = len(new_doc.get("materials", []))
        imgs = len(new_doc.get("images", []))
        if not args.dry_run:
            write_glb(path, new_doc, new_bin)
        tag = "dry-run" if args.dry_run else "wrote"
        print(f"{tag} {os.path.relpath(path, REPO)} [{profile}] joints={joints} tris={tris} mats={mats} imgs={imgs}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
