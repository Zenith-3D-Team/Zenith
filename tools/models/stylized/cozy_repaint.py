#!/usr/bin/env python3
"""Cozy's storybook repaint: a model Zenith ships (placeholders, GPL-3.0) with soft edges and flat, clean colours.

The old quick pass filtered the model's picture, which left blotches and noise. Here the picture only says what
each part *is*: every loose part of the mesh gets one plain colour, by its picture's middle colour and its size
(`Roles`), and the picture is dropped. cozy_soften rounds the hard edges, and light does the rest, as on Cozy's
own models: edges a touch lighter, corners darkened by baked occlusion. Outlines, nodes, pivots, clips, skins and
the names of glowing materials stay as they are. Without a picture the client also merges a model into one draw.
"""

import colorsys
import io
import json
import os

import numpy as np
from PIL import Image

import build_cozy_pack as pack
import cozy_kit as kit  # puts tools/models on the path, for the two below
import bake
import cozy_lift
import cozy_soften
from part_colors import node_matrix

# Storybook colours a strongly coloured part turns into: hue in degrees -> palette name.
HUES = ((6, "tomato"), (22, "ember"), (42, "gold"), (66, "leaf"), (105, "lime_wash"), (150, "mint_bright"), (190, "sky_light"), (214, "denim"), (252, "sky"), (285, "lavender"), (330, "rose"))
kit.PALETTE.update({"leaf": ("#A9BE5A", 0.82, 0.00)})
# Seven places on a triangle its picture is looked up at.
SPOTS = np.array([(1 / 3, 1 / 3, 1 / 3), (0.6, 0.2, 0.2), (0.2, 0.6, 0.2), (0.2, 0.2, 0.6), (0.45, 0.45, 0.1), (0.1, 0.45, 0.45), (0.45, 0.1, 0.45)])


with open(os.path.join(kit.pack.REPO, "tools", "models", "pack_entities.json"), encoding="utf-8") as _f:
    LIMITS = json.load(_f)["limits"]  # the model pack standard's, for every entity
ITEM_LIMIT = 480  # (500, but the last bevel may go a little over)
DEEP = 0.17  # how open (0..1) a face must be to keep its colour


class Roles:
    """Which palette colour plays which part in one model. `hues` {palette name: other name} overrules HUES."""

    def __init__(self, body, trim="cream", dark="slate_dark", metal="iron_light", warm="brass", small="iron", hues=None, second=None):
        self.body, self.trim, self.dark, self.metal, self.warm, self.small = body, trim, dark, metal, warm, small
        self.hues, self.second = hues or {}, second or trim


def _to_srgb(lin):
    lin = np.asarray(lin, dtype=np.float64)
    return np.where(lin <= 0.0031308, lin * 12.92, 1.055 * np.maximum(lin, 1e-9) ** (1 / 2.4) - 0.055)


class Source:
    """A shipped model, a surface at a time: `soups` {node: {...}} hold the opaque ones, a row a triangle;
    `carried` the see-through ones, which go over untouched."""

    def __init__(self, path):
        self.doc, self.blob = pack.read_glb(path)
        self.pics, self.soups, self.carried = {}, {}, []
        for ni, node in enumerate(self.doc["nodes"]):
            if "mesh" not in node:
                continue
            rows = []
            for prim in self.doc["meshes"][node["mesh"]]["primitives"]:
                mat = self.doc["materials"][prim["material"]] if "material" in prim else {}
                if mat.get("alphaMode") in ("BLEND", "MASK"):
                    self.carried.append((ni, prim))
                else:
                    rows.append(self._surface(prim, mat))
            if rows:
                self.soups[ni] = {k: np.concatenate([r[k] for r in rows]) if rows[0][k] is not None else None for k in rows[0]}
        self.world = {}
        for r in self.doc["scenes"][self.doc.get("scene", 0)]["nodes"]:
            self._visit(r, np.eye(4))

    def _visit(self, i, parent):
        self.world[i] = parent @ node_matrix(self.doc["nodes"][i])
        for c in self.doc["nodes"][i].get("children", []):
            self._visit(c, self.world[i])

    def _picture(self, ref):
        if not isinstance(ref, dict):
            return None
        i = self.doc["textures"][ref["index"]]["source"]
        if i not in self.pics:
            bv = self.doc["bufferViews"][self.doc["images"][i]["bufferView"]]
            off = bv.get("byteOffset", 0)
            pic = Image.open(io.BytesIO(self.blob[off:off + bv["byteLength"]])).convert("RGB")
            pic.thumbnail((512, 512), Image.BOX)
            self.pics[i] = np.asarray(pic, dtype=np.float64) / 255.0
        return self.pics[i]

    def _surface(self, prim, mat):
        at = prim["attributes"]
        get = lambda name: kit._accessor(self.doc, self.blob, at[name]).astype(np.float64) if name in at else None
        pos = get("POSITION")
        idx = kit._accessor(self.doc, self.blob, prim["indices"])[:, 0].astype(np.int64) if "indices" in prim else np.arange(len(pos))
        n = len(idx) // 3
        idx = idx[:n * 3]
        pbr = mat.get("pbrMetallicRoughness", {})
        colour = np.tile(_to_srgb(pbr.get("baseColorFactor", [1, 1, 1, 1])[:3]), (n, 1))
        glow = np.zeros((n, 3))
        uv = get("TEXCOORD_0")
        if uv is not None:
            spots = np.einsum("sk,nkc->nsc", SPOTS, uv[idx].reshape(-1, 3, uv.shape[1])[:, :, :2])
            for key, ref in (("base", pbr.get("baseColorTexture")), ("glow", mat.get("emissiveTexture"))):
                pic = self._picture(ref)
                if pic is None:
                    continue
                h, w = pic.shape[:2]
                px = np.floor(np.mod(spots[:, :, 0], 1.0) * w).astype(int) % w
                py = np.floor(np.mod(spots[:, :, 1], 1.0) * h).astype(int) % h
                mid = np.median(pic[py, px], axis=1)
                if key == "base":
                    colour = colour * mid
                else:
                    glow = mid
        tris = pos[idx].reshape(-1, 3, 3)
        nrm, joints, weights = get("NORMAL"), get("JOINTS_0"), get("WEIGHTS_0")
        return {"tris": tris, "nrm": nrm[idx].reshape(-1, 3, 3) if nrm is not None else kit.smooth_normals(tris, 40.0), "colour": colour, "glow": glow,
                "mat": np.full(n, prim.get("material", -1)), "joints": None if joints is None else joints[idx].reshape(-1, 3, 4),
                "weights": None if weights is None else weights[idx].reshape(-1, 3, 4)}

    def to_world(self, node, tris, nrm):
        if "skin" in self.doc["nodes"][node] or node not in self.world:
            return tris, nrm
        w = self.world[node]
        n = nrm @ np.linalg.inv(w[:3, :3])
        return tris @ w[:3, :3].T + w[:3, 3], n / np.maximum(np.linalg.norm(n, axis=2), 1e-9)[:, :, None]


def _role(rgb, share, roles, rank):
    """The palette colour for a part: its picture's colour (sRGB), its share of the model's surface, its rank."""
    h, light, s = colorsys.rgb_to_hls(*[float(np.clip(c, 0.0, 1.0)) for c in rgb])
    chroma, hue = float(max(rgb) - min(rgb)), h * 360.0
    rust = (hue < 48 or hue > 345) and light < 0.42 and chroma < 0.30
    if not rust and (chroma > 0.24 or (chroma > 0.085 and chroma > 0.40 * max(rgb))):
        name = min(HUES, key=lambda q: min(abs(q[0] - hue), 360 - abs(q[0] - hue)))[1]
        return roles.hues.get(name, name)
    if light < 0.13:
        return roles.dark
    if chroma > 0.075 and (hue < 48 or hue > 345):
        return roles.warm if share < 0.10 else roles.body
    if share > 0.07:
        return roles.body if rank < 2 else roles.second
    if light < 0.24:
        return roles.dark if share > 0.004 else roles.small
    if light > 0.42:
        return roles.trim
    return roles.metal if share < 0.02 else roles.trim


GLOWS = {"tomato": "lamp_red", "rose": "lamp_red", "ember": "hearth_glow", "gold": "hearth_glow", "leaf": "lamp_green", "lime_wash": "lamp_green", "mint_bright": "lamp_green"}


def _middle(colour, area):
    order = np.argsort(colour.sum(axis=1), kind="stable")
    return colour[order][np.searchsorted(np.cumsum(area[order]), area.sum() * 0.5).clip(0, len(order) - 1)]


def _glow_name(rgb):
    h, light, _s = colorsys.rgb_to_hls(*[float(c) for c in rgb])
    if max(rgb) - min(rgb) < 0.12:
        return "lamp_warm"
    return GLOWS.get(min(HUES, key=lambda q: min(abs(q[0] - h * 360), 360 - abs(q[0] - h * 360)))[1], "sky_glow")


def _own(source, mat):
    """Materials that keep their name: whatever glows (the client flickers and switches them by it), belts."""
    m = source.doc["materials"][mat] if mat >= 0 else {}
    lit = any(v > 0.01 for v in m.get("emissiveFactor", [0, 0, 0])) and "emissiveTexture" not in m
    return lit or m.get("name") in ("belt_surface", "tier_paint")


def choose(source, roles, paint=None):
    """A palette name, or a material number to keep, for every triangle: {node: list}."""
    total = 0.0
    for ni, s in source.soups.items():
        world, _ = source.to_world(ni, s["tris"], s["nrm"])
        s["world"] = world
        s["area"] = np.linalg.norm(np.cross(world[:, 1] - world[:, 0], world[:, 2] - world[:, 0]), axis=1) * 0.5
        total += s["area"].sum()
    todo = []
    for ni, s in source.soups.items():
        mesh = cozy_soften.Mesh(s["tris"])
        label, faces = _loose(mesh), mesh.joined(0.80)
        s["part"] = label
        s["face"] = np.unique(np.stack([label, faces], axis=1), axis=0, return_inverse=True)[1].reshape(-1)
        names = np.empty(len(label), dtype=object)
        for part in range(int(label.max()) + 1):
            on = np.flatnonzero(label == part)
            todo.append((s["area"][on].sum() / total, ni, on, faces[on], names))
        s["paint"] = names
    todo.sort(key=lambda q: -q[0])
    for rank, (share, ni, on, faces, names) in enumerate(todo):
        s = source.soups[ni]
        mid = _middle(s["colour"][on], s["area"][on])
        q = s["world"][on].reshape(-1, 3)
        info = {"rgb": mid, "share": share, "rank": rank, "low": q.min(axis=0), "high": q.max(axis=0), "node": source.doc["nodes"][ni].get("name", ""),
                "count": len(on)}
        base = (paint(info) if paint else None) or _role(mid, share, roles, rank)
        names[on] = base
        if share > 0.004 and not (paint and paint(info)):
            for f in np.unique(faces):
                of = on[faces == f]
                a = s["area"][of].sum()
                c = _middle(s["colour"][of], s["area"][of])
                if a < 0.5 * s["area"][on].sum() and a / total > 0.0015 and np.abs(c - mid).max() > 0.17:
                    names[of] = _role(c, min(a / total, 0.06), roles, 9)
        lit = s["glow"][on].max(axis=1) > 0.35
        for i in on[lit]:
            names[i] = _glow_name(s["glow"][i])
    for ni, s in source.soups.items():
        _mouths(s)
        for mat in np.unique(s["mat"]):
            if _own(source, int(mat)):
                s["paint"][s["mat"] == mat] = int(mat)


def _mouths(s):
    """Dark ends of pipes: a round, flat, upright face set back a little behind the ring around it."""
    t, w = s["face"], s["world"]
    n = np.cross(w[:, 1] - w[:, 0], w[:, 2] - w[:, 0])
    order = np.argsort(t, kind="stable")
    pts, normals = w.reshape(-1, 3), n / np.maximum(np.linalg.norm(n, axis=1), 1e-12)[:, None]
    for on in np.split(order, np.flatnonzero(np.diff(t[order])) + 1):
        if len(on) < 6:
            continue
        axis = normals[on].mean(axis=0)
        if np.linalg.norm(axis) < 0.999 or abs(axis[1]) > 0.10:
            continue
        side = np.array([axis[2], 0.0, -axis[0]])
        q = w[on].reshape(-1, 3)
        wide, high = np.ptp(q @ side), np.ptp(q[:, 1])
        if not 0.24 < wide < 1.1 or abs(wide - high) > 0.12 * wide or abs(s["area"][on].sum() / (wide * high) - 0.77) > 0.09:
            continue
        mid = np.array([(q @ side).min() + wide * 0.5, q[:, 1].min() + high * 0.5, (q @ axis).mean()])
        d = np.stack([pts @ side - mid[0], pts[:, 1] - mid[1], pts @ axis - mid[2]], axis=1)
        rim = np.hypot(d[:, 0], d[:, 1])
        if ((rim < wide * 0.72) & (rim > wide * 0.45) & (d[:, 2] > 0.012) & (d[:, 2] < 0.25)).sum() >= 8:
            s["paint"][on] = "ink"


def _loose(mesh):
    """A part number a triangle: triangles that share corners belong together."""
    n = len(mesh.tris)
    v = mesh.vid.reshape(-1)
    order = np.argsort(v, kind="stable")
    same = np.flatnonzero(np.diff(v[order]) == 0)
    return cozy_soften._groups(n, order[same] // 3, order[same + 1] // 3)


def _own_material(source, mat, colour):
    m = source.doc["materials"][mat]
    out = {k: m[k] for k in ("name", "doubleSided", "emissiveFactor", "extensions") if k in m}
    h, light, s = colorsys.rgb_to_hls(*[float(np.clip(c, 0, 1)) for c in colour])
    clean = colorsys.hls_to_rgb(h, 0.30 + 0.62 * light if light > 0.08 else light + 0.05, min(s, 0.9))
    out["pbrMetallicRoughness"] = {"baseColorFactor": [round(float(pack._srgb_to_lin_scalar(float(v))), 5) for v in clean] + [1.0], "metallicFactor": 0.0, "roughnessFactor": 0.55}
    return out


def _carry(source, bb, prim, materials, index, extra_doc):
    """A see-through surface with its picture, as it was."""
    doc, blob = source.doc, source.blob
    attrs = {}
    for name, a in prim["attributes"].items():
        if name in ("POSITION", "NORMAL", "TEXCOORD_0", "JOINTS_0", "WEIGHTS_0"):
            attrs[name] = bb.add_accessor(kit._accessor(doc, blob, a), doc["accessors"][a]["type"], with_minmax=name == "POSITION")
    out = {"attributes": attrs, "mode": 4}
    if "indices" in prim:
        out["indices"] = bb.add_accessor(kit._accessor(doc, blob, prim["indices"])[:, 0], "SCALAR", target=34963)
    key = ("carried", prim["material"])
    if key not in index:
        index[key] = len(materials)
        m = {k: v for k, v in doc["materials"][prim["material"]].items() if k not in ("normalTexture", "occlusionTexture")}
        m["pbrMetallicRoughness"] = {k: v for k, v in m.get("pbrMetallicRoughness", {}).items() if k != "metallicRoughnessTexture"}
        for holder, ref in ((m["pbrMetallicRoughness"], "baseColorTexture"), (m, "emissiveTexture")):
            if ref in holder:
                holder[ref] = {"index": _copy_picture(doc, blob, bb, holder[ref]["index"], extra_doc)}
        materials.append(m)
    out["material"] = index[key]
    return out


def _copy_picture(doc, blob, bb, texture, extra_doc):
    im = doc["images"][doc["textures"][texture]["source"]]
    bv = doc["bufferViews"][im["bufferView"]]
    raw = blob[bv.get("byteOffset", 0):bv.get("byteOffset", 0) + bv["byteLength"]]
    while len(bb.buf) % 4:
        bb.buf += b"\0"
    bb.views.append({"buffer": 0, "byteOffset": len(bb.buf), "byteLength": len(raw)})
    bb.buf += raw
    images, textures = extra_doc.setdefault("images", []), extra_doc.setdefault("textures", [])
    images.append({"mimeType": im.get("mimeType", "image/png"), "bufferView": len(bb.views) - 1})
    textures.append({"source": len(images) - 1})
    return len(textures) - 1


def _surfaces(bb, source, s, ao, materials, index):
    """One node's triangles as glTF primitives, one a colour."""
    out = []
    names = s["paint"]
    for mat in sorted(set(names), key=str):
        on = names == mat
        own = isinstance(mat, (int, np.integer))
        key = ("own", int(mat)) if own else mat
        if key not in index:
            index[key] = len(materials)
            materials.append(_own_material(source, int(mat), _middle(s["colour"][on], np.ones(on.sum()))) if own else kit._material(mat))
        glowing = own or mat in kit.EMISSIVE
        n = int(on.sum())
        shade = np.ones((n, 3)) if glowing else np.repeat((s["tone"][on] + (kit.EDGE - s["tone"][on]) * s["edge"][on])[:, None], 3, axis=1)
        tint = s["tint"][on] if "tint" in s else np.ones((n, 1, 1))
        occ = np.ones((n, 3)) if glowing or mat == kit.ITEM else kit.AO_FLOOR + (1.0 - kit.AO_FLOOR) * np.clip(ao[on], 0.0, 1.0)
        row = [s["tris"][on], s["nrm"][on], shade[:, :, None] * tint * np.ones(3), occ[:, :, None]] + ([s["joints"][on], s["weights"][on]] if s["joints"] is not None else [])
        v = np.concatenate(row, axis=2)
        v = v.reshape(-1, v.shape[2])
        scale = np.array([16384] * 3 + [256] * 3 + [255] * 4 + [1024] * (v.shape[1] - 10))
        _, first, inverse = np.unique(np.round(v * scale).astype(np.int64), axis=0, return_index=True, return_inverse=True)
        u = v[first]
        attrs = {
            "POSITION": bb.add_accessor(u[:, :3].astype(np.float32), "VEC3", with_minmax=True),
            "NORMAL": bb.add_accessor((u[:, 3:6] / np.maximum(np.linalg.norm(u[:, 3:6], axis=1), 1e-9)[:, None]).astype(np.float32), "VEC3"),
            "TEXCOORD_0": bb.add_accessor(np.stack([u[:, 0] + u[:, 2], u[:, 1]], axis=1).astype(np.float32), "VEC2"),
            "COLOR_0": kit._add_u8(bb, u[:, 6:10]),
            "TEXCOORD_1": bb.add_accessor(np.tile(np.array([[0.0, 0.5]], dtype=np.float32), (len(u), 1)), "VEC2")}
        if s["joints"] is not None:
            attrs["JOINTS_0"] = bb.add_accessor(np.round(u[:, 10:14]).astype(np.uint8), "VEC4")
            attrs["WEIGHTS_0"] = bb.add_accessor(u[:, 14:18].astype(np.float32), "VEC4")
        idx = inverse.reshape(-1).astype(np.uint16 if len(u) < 65535 else np.uint32)
        out.append({"attributes": attrs, "indices": bb.add_accessor(idx, "SCALAR", target=34963), "material": index[key], "mode": 4})
    return out


def _one_material(s, name, ao):
    """Puts a node's colours on its corners, all in the one material `name`: for a name the client looks for (that
    palette colour must be the brightest of them), and for items (kit.is_item), whose occlusion `ao` goes there too."""
    s["tint"] = np.ones((len(s["paint"]), 3, 3))
    for p in {q for q in s["paint"] if isinstance(q, str) and q not in kit.EMISSIVE}:
        on = s["paint"] == p
        if name == kit.ITEM:
            s["tint"][on] = kit.item_colour(p, kit.AO_FLOOR + (1.0 - kit.AO_FLOOR) * np.clip(ao[on], 0.0, 1.0))
        else:
            s["tint"][on] = np.array(pack.hex_to_linear(kit.PALETTE[p][0])) / np.array(pack.hex_to_linear(kit.PALETTE[name][0]))
        s["paint"][on] = name


def _darken_deep(s, ao):
    """Faces deep inside something, such as a pipe's mouth, are ink: light alone leaves a pale hole."""
    t = s["tris"]
    area = np.linalg.norm(np.cross(t[:, 1] - t[:, 0], t[:, 2] - t[:, 0]), axis=1)
    total = np.maximum(np.bincount(s["face"], area), 1e-12)
    mean = np.bincount(s["face"], area * ao.mean(axis=1)) / total
    for i in np.flatnonzero((mean < DEEP)[s["face"]]):
        if isinstance(s["paint"][i], str) and s["paint"][i] not in kit.EMISSIVE:
            s["paint"][i] = "ink"


def _drop(source):
    """Takes away the parts painted "drop"."""
    for i in list(source.soups):
        s = source.soups[i]
        keep = s["paint"] != "drop"
        if not keep.all():
            source.soups[i] = {k: v[keep] if isinstance(v, np.ndarray) and len(v) == len(keep) else v for k, v in s.items()}
        if not keep.any():
            del source.soups[i]


def _part_planes(source, adds):
    """Lifts parts and added details that lie in one plane with something bigger, all nodes together."""
    rows, spare = [], 0
    for i, s in source.soups.items():
        part = np.unique(s["part"], return_inverse=True)[1] + spare
        spare = int(part.max()) + 1
        rows.append((source.to_world(i, s["tris"], s["nrm"])[0], part, i, s, None))
    for i, k in adds:
        for b, batch in enumerate(k.batches):
            rows.append((source.to_world(i, batch[1], batch[2])[0], np.full(len(batch[1]), spare), i, k, b))
            spare += 1
    if not rows:
        return
    part = np.concatenate([r[1] for r in rows])  # (of one colour too: they would shade each other)
    move, at = cozy_lift.lift(np.concatenate([r[0] for r in rows]), part, part), 0
    for world, _part, i, owner, b in rows:
        by = move[at:at + len(world)]
        at += len(world)
        if not by.any():
            continue
        if "skin" not in source.doc["nodes"][i] and i in source.world:
            by = by @ np.linalg.inv(source.world[i][:3, :3]).T
        if b is None:
            owner["tris"] = owner["tris"] + by
        else:
            old = owner.batches[b]
            owner.batches[b] = (old[0], old[1] + by, *old[2:])


def _soft(source, budget, width):
    """Bevels every node's hard edges, the budget shared by size."""
    count = sum(len(s["tris"]) for s in source.soups.values())
    for s in source.soups.values():
        share = None if budget is None else max(int(budget * len(s["tris"]) / count), len(s["tris"]))
        extra = () if s["joints"] is None else (s["joints"], s["weights"])
        done = cozy_soften.soften(s["tris"], s["nrm"], width=width, budget=share, least=width * 2.2, extra=extra)
        came = done[3]
        s["tone"] = (kit.PLAIN + 0.05 * (((s["part"] * 0.618) % 1.0) - 0.5))[came]
        s["tris"], s["nrm"], s["edge"] = done[0], done[1], done[2]
        s["paint"], s["colour"], s["face"] = s["paint"][came], s["colour"][came], s["face"][came]
        if s["joints"] is not None:
            s["joints"], s["weights"] = done[4], done[5]


def _room(path, source, adds, budget):
    """`budget` for the soft edges, less what the standard's limit for this model leaves beside the added parts."""
    if budget is None:
        return None
    limit = ITEM_LIMIT if kit.is_item(path) else LIMITS.get(os.path.basename(path)[:-4], {}).get("budget", budget)
    kept = sum(source.doc["accessors"][p.get("indices", p["attributes"]["POSITION"])]["count"] // 3 for _, p in source.carried)
    return min(budget, int(limit * 0.985) - kept - sum(k.triangles() for _, k in adds))


def repaint(src, path, roles, paint=None, extra=None, budget=None, width=0.03, faces=None, one=None, glow=None):
    """`src` in Cozy colours at `path`. `paint(part) -> colour or None` overrules a part's colour: it gets
    {rgb, share, rank, low, high, node, count}; "drop" takes the part away. `extra` {node name: Kit}: details to add to a node.
    `budget`: the most triangles soft edges may bring it to; `width`: the bevel in tiles. `faces(surface)` may
    recolour single triangles last: it gets a node's {world, area, part, paint ...}, a row a triangle.
    `one`: a palette colour, the only material the model gets (_one_material). `glow`: a glowing palette colour
    for what glows, instead of the source's own material.

    `paint` may also be {rank: colour}, a rank being a part's place by size (0 the largest)."""
    one = kit.ITEM if kit.is_item(path) else one
    if isinstance(paint, dict):
        ranks = paint
        paint = lambda part: ranks.get(part["rank"])
    source = Source(src)
    choose(source, roles, paint)
    for s in source.soups.values() if faces else ():
        faces(s)
    for s in source.soups.values() if glow else ():
        s["paint"][[not isinstance(p, str) for p in s["paint"]]] = glow
    _drop(source)
    doc = source.doc
    names = {n.get("name"): i for i, n in enumerate(doc["nodes"])}
    adds = [(names[n], k) for n, k in (extra or {}).items()]
    _part_planes(source, adds)
    _soft(source, _room(path, source, adds, budget), width)
    solid = [source.to_world(i, s["tris"], s["nrm"]) for i, s in source.soups.items()]
    solid += [source.to_world(i, np.concatenate([b[1] for b in k.batches]), np.concatenate([b[2] for b in k.batches])) for i, k in adds]
    ao = bake.bake(np.concatenate([t for t, _ in solid]), np.concatenate([n for _, n in solid]), up=1)[0] if solid else np.zeros((0, 3))
    bb, materials, index, prims, at, extra_doc = pack.BinBuilder(), [], {}, {}, 0, {}
    for i, s in source.soups.items():
        n = len(s["tris"])
        _darken_deep(s, ao[at:at + n])
        if one:
            _one_material(s, one, ao[at:at + n])
        prims[i] = _surfaces(bb, source, s, ao[at:at + n], materials, index)
        at += n
    for i, k in adds:
        n = k.triangles()
        prims.setdefault(i, []).extend(kit.primitives(bb, k, ao[at:at + n], materials, index, skinned="skin" in doc["nodes"][i]))
        at += n
    for i, prim in source.carried:
        prims.setdefault(i, []).append(_carry(source, bb, prim, materials, index, extra_doc))
    nodes, meshes = [dict(n) for n in doc["nodes"]], []
    for i, out in prims.items():
        nodes[i]["mesh"] = len(meshes)
        meshes.append({"name": nodes[i].get("name", ""), "primitives": out})
    kit.finish(path, bb, doc, source.blob, nodes, meshes, materials, extra_doc)
    return at + sum(doc["accessors"][p.get("indices", p["attributes"]["POSITION"])]["count"] // 3 for _, p in source.carried)


def triangles_of(path):
    """Triangles of each surface in a file."""
    doc, _blob = pack.read_glb(path)
    return [doc["accessors"][p.get("indices", p["attributes"]["POSITION"])]["count"] // 3 for n in doc["nodes"] if "mesh" in n for p in doc["meshes"][n["mesh"]]["primitives"]]
