"""Bake the raw mech_armor.py export with its packed pose data intact.

Run after tools/models/build.py, in place or with --out for a staged copy.
The opaque base map's alpha carries enamel coverage, never transparency.
No sprite pixels or part colours are used.
"""

import argparse
from pathlib import Path

import numpy as np
from scipy.ndimage import distance_transform_edt

import bake_pbr as bake


SIZE = 1024
# Base sRGB, perceptual roughness, metalness. Enamel is neutral until tinted.
FINISH = {
    "mech_armor": (128, 99, 79, .57, .62),
    "mech_paint": (218, 217, 211, .39, .09),
    "mech_joint": (76, 67, 60, .72, .33),
    "mech_light": (171, 160, 144, .41, .78),
    "mech_dark": (39, 37, 36, .58, .42),
}


def geometry(doc, binary):
    if len(doc["meshes"]) != 1 or doc.get("images"):
        raise ValueError("Expected the untextured character-mech-armor from build.py")
    columns = {k: [] for k in ("POSITION", "NORMAL", "TEXCOORD_0", "TEXCOORD_1", "COLOR_0")}
    faces, ids = [], []
    offset = 0
    for part in doc["meshes"][0]["primitives"]:
        name = doc["materials"][part["material"]]["name"]
        for key, column in columns.items():
            column.append(bake.read_accessor(doc, binary, part["attributes"][key]))
        triangles = bake.read_accessor(doc, binary, part["indices"]).astype(np.int32).reshape(-1, 3)
        faces.append(triangles + offset)
        ids.extend([list(FINISH).index(name)] * len(triangles))
        pos = columns["POSITION"][-1]
        # Stand the hood and chin plate clear of the pod. Move the grille with
        # its plate. The backpack shares the spine but sits on the other side.
        front = (columns["TEXCOORD_0"][-1][:, 0] == 17) & (pos[:, 2] < .03)
        if name == "mech_paint":
            pos[front, 2] -= .045
        elif name == "mech_dark":
            pos[front & (pos[:, 1] < 1.9), 2] -= .045
        offset += len(pos)
    return {k: np.concatenate(v) for k, v in columns.items()}, np.concatenate(faces), np.array(ids)


def unwrap(vertices, faces, ids):
    pos = vertices["POSITION"]
    charts = []
    for indices, _, u, v in bake.extract_charts_adaptive(pos, faces.ravel(), ids):
        corners = faces[indices]
        charts.append(dict(u0=u[corners].min(), u1=u[corners].max(),
                           v0=v[corners].min(), v1=v[corners].max(),
                           indices=indices, u=u, v=v))
    bake.pack_charts(charts, SIZE, margin_px=4)
    pixels = np.empty((*faces.shape, 2), np.float32)
    panels = np.empty((*faces.shape, 4), np.float32)
    groups = np.empty(len(faces), np.int32)
    for i, c in enumerate(charts):
        index = c["indices"]
        for axis, key in enumerate(("u", "v")):
            distance = c[key][faces[index]] - c[key + "0"]
            extent = c[key + "1"] - c[key + "0"]
            pixels[index, :, axis] = distance * c["scale"] + c[("px_x", "px_y")[axis]]
            panels[index, :, axis] = distance - extent * .5
            panels[index, :, axis + 2] = extent * .5
        groups[index] = i
    # Split only across atlas boundaries. Preserve both joint indices and the
    # original blend weight for every new corner, including flexible fillers.
    pairs = np.stack([faces.ravel(), np.repeat(groups, 3)], axis=1)
    _, first, indices = np.unique(pairs, axis=0, return_index=True, return_inverse=True)
    src = faces.ravel()[first]
    # Godot promotes the first textured channel to UV. Make this explicit so
    # editor import, runtime GLTFDocument and direct readers agree on the rig.
    attrs = {k: vertices[k][src] for k in ("POSITION", "NORMAL")}
    attrs["TEXCOORD_0"] = pixels.reshape(-1, 2)[first] / SIZE
    attrs["TEXCOORD_1"] = vertices["TEXCOORD_0"][src]
    data = dict(uv_px=pixels, chart_id=groups, mat_id=ids, pos_m=pos[faces],
                norm_m=vertices["NORMAL"][faces], color=vertices["COLOR_0"][faces],
                edge=vertices["TEXCOORD_1"][faces], part_rgba=panels)
    index_type = np.uint16 if len(src) <= 65535 else np.uint32
    return attrs, indices.ravel().astype(index_type), bake.rasterize_charts(SIZE, data)


def sat(x):
    return np.clip(x, 0., 1.)


def details(pos, normals, names, panels):
    """Engraved service seams, recessed bolts, radiator slots and optical glass."""
    x, y, z = pos.T
    nz = normals[:, 2]
    # Undo the slight yaw/pitch of the cockpit in the baked standing pose.
    u = x - .05 * z
    h = y + .05 * z - .013
    hood = (names == "mech_paint") & (z < 0) & (y > 2.06)
    rear = (names == "mech_paint") & (z > .62)
    chin = (names == "mech_paint") & (z < 0) & (y < 1.9) & (abs(x) < .25)
    pod = (names == "mech_armor") & (abs(x) < .36) & (z < .39) & (y > 1.47)
    optical = (names == "mech_dark") & (abs(x) < .24) & (z < -.2) & (h > 1.9)
    line = np.full_like(x, 1.)
    bolt = np.full_like(x, 1.)
    for face, cx, cy, w, height in [(hood, 0., 2.36, .191, .218),
                                      (rear, .125, 1.9, .079, .197),
                                      (chin, 0., 1.68, .092, .097)]:
        dx, dy = abs(abs(u) - cx) - w, abs(h - cy) - height
        line[face] = abs(np.maximum(dx[face], dy[face]) - .022)
        bolt[face] = np.hypot(dx[face], dy[face])
    line[pod] = np.minimum(abs(h[pod] - 2.04), abs(h[pod] - 1.87))
    # Use the dimensions of the oriented flat castings. Keep panel lines off
    # the adjacent chamfers, even when a forearm is rotated in the rest pose.
    a, b, w, t = panels.T
    limbs = (names == "mech_armor") & ((abs(x) > .37) | (y < 1.42))
    hatch = limbs & (np.minimum(w, t) > .085) & (np.maximum(w, t) > .245)
    dx, dy = w - abs(a), t - abs(b)
    inset_x = dx - np.where(w > .15, .086, .03)
    inset_y = dy - np.where(t > .15, .073, .03)
    line[hatch] = abs(np.minimum(inset_x, inset_y))[hatch]
    bolt[hatch] = np.hypot(inset_x - .026, inset_y - .026)[hatch]
    # Segmented vanes on the two exhaust faces.
    fans = (names == "mech_dark") & (z > .42) & (h > 2.2)
    fx, fy = abs(u) - .16, (h - 2.44 - z + .58) * .7071
    turbine = np.sin(12. * np.arctan2(fy, fx) + 14. * np.hypot(fx, fy))
    line[fans] = .015 * abs(turbine[fans])
    # Twin louvred access panels on the backpack and cooling slots behind the chin.
    vents = (rear & (nz > .6) & (abs(abs(u) - .125) < .062) & (abs(h - 1.92) < .108))
    vents |= (names == "mech_dark") & (z < 0) & (abs(x) < .11) & (h < 1.80)
    vents |= pod & (abs(u) > .23) & (abs(h - 2.18) < .086) & (abs(z - .08) < .13)
    slots = vents * sat((.011 - abs((h % .043) - .0215)) / .006)
    coolers = hatch & (abs(a) < .052) & (abs(b + .067) < .067) & ((abs(nz) > .7) | (x > .4))
    slots += coolers * sat((.009 - abs(b % .046 - .023)) / .005)
    recess = np.maximum.reduce([sat((.009 - line) / .006), slots, sat((.021 - bolt) / .006)])
    screws = sat((.014 - bolt) / .004)
    trim = hatch & (inset_x > .014) & (inset_y > .012)
    stripe = trim & ((y < .75) | (y > 1.5)) & (abs(nz) < .7) & (abs(b - .069) < .022)
    stripe &= (abs(a) < .074) & ((a + .6 * b) % .056 < .030)
    return recess, screws, optical, trim, stripe


def maps(buffers):
    chart, material, positions, normals, color, edges, panels = buffers
    valid = chart >= 0
    pos = positions[valid]
    ids = material[valid]
    names = np.array(list(FINISH))[ids]
    palette = np.array(list(FINISH.values()), np.float32)[ids]
    rgb, rough, metal = palette[:, :3], palette[:, 3], palette[:, 4]
    ao = .38 + .62 * color[valid, 3]
    edge, seed = edges[valid].T
    patina = bake.fbm3(pos * 10. + 9.)
    grain = bake.vnoise3(pos * 155.)
    pits = bake.vnoise3(pos * 56. + 3.)
    streaks = bake.vnoise3(pos * [17., 76., 31.])
    grit = sat((.43 - pos[:, 1]) * 2.3) * (.3 + patina)
    recess, screws, optical, trim, stripe = details(pos, normals[valid], names, panels[valid])
    # Enamel chips expose the same untinted, polished steel as worn fasteners.
    wear = sat((edge * .38 + pits * .45 + grain * .17 - .78) * 8.)
    wear = np.maximum(wear * ~optical, screws)
    pigment = (names == "mech_paint") * (1. - wear) * (1. - recess)
    rgb[trim] *= [.76, .84, .93]
    rgb[stripe & (pits > .20)] = [183, 141, 73]
    rgb *= (.59 + .43 * patina + .19 * grain + .10 * seed - .18 * grit + .09 * edge)[:, None]
    rgb *= (1. - .68 * recess)[:, None]
    rgb[optical] = [32, 47, 53]
    rough[optical], metal[optical] = .16, .48
    rgb = rgb * (1. - wear[:, None]) + [179, 166, 145] * wear[:, None]
    rough += .24 * (patina - .5) + .13 * (streaks - .5) + .16 * grit
    rough = rough * (1. - wear) + .34 * wear
    metal = metal * (1. - wear) + .88 * wear
    ao *= 1. - .42 * recess * (1. - screws)
    height = .065 * (grain - .5) + .10 * (pits - .5) + .065 * (streaks - .5)
    height = height * ~optical - .19 * wear - .78 * recess + 1.06 * screws

    # Extend each chart to its nearest gutter pixels before taking slopes.
    nearest = tuple(distance_transform_edt(~valid, return_distances=False, return_indices=True))

    def fill(samples):
        full = np.empty((SIZE, SIZE, *samples.shape[1:]), np.float32)
        full[valid] = samples
        return full[nearest]

    dv, du = np.gradient(fill(height))
    normal = np.stack([-du, dv, np.ones_like(du)], axis=-1)
    normal /= np.linalg.norm(normal, axis=2, keepdims=True)
    base = fill(np.column_stack([rgb / 255., pigment]))
    orm = fill(np.column_stack([ao, rough, metal]))
    return [np.rint(sat(img) * 255).astype(np.uint8) for img in (base, orm, normal * .5 + .5)]


def finish(source, destination):
    doc, binary = bake.read_glb(str(source))
    if source == destination and any(m.get("name") == "mech_enamel" for m in doc["materials"]):
        return
    attrs, indices, buffers = unwrap(*geometry(doc, binary))
    bb = bake.BinBuilder()
    attributes = {k: bb.add_accessor(v, "VEC%d" % v.shape[1], with_minmax=k == "POSITION")
                  for k, v in attrs.items()}
    primitive = dict(attributes=attributes, indices=bb.add_accessor(indices, "SCALAR", target=34963), material=0)
    images = [dict(bufferView=bb.add_view(bake.encode_image(img, "image/png")), mimeType="image/png")
              for img in maps(buffers)]
    base, orm, normal = [dict(index=i) for i in range(3)]
    material = dict(name="mech_enamel", alphaMode="OPAQUE", normalTexture=normal, occlusionTexture=orm,
                    pbrMetallicRoughness=dict(baseColorTexture=base, metallicRoughnessTexture=orm,
                                              roughnessFactor=1., metallicFactor=1.))
    doc["meshes"][0]["primitives"] = [primitive]
    doc.update(materials=[material], images=images, textures=[dict(sampler=0, source=i) for i in range(3)],
               samplers=[bake.SAMPLER_PRESETS["linear"]], accessors=bb.accessors,
               bufferViews=bb.views, buffers=[dict(byteLength=len(bb.buf))])
    bake.write_glb(str(destination), doc, bb.buf)
    bake.fix_imports([("entity", str(destination))])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    finish(args.source, args.out or args.source)
