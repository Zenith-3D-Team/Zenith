#!/usr/bin/env python3
"""Shrink a model pack's .glb files for downloads: their embedded PNG/JPEG pictures rewritten as WebP.

    python tools/models/compress_pack.py <in.zip> <out.zip> [--colour-quality 90] [--max-size 2048]
    python tools/models/compress_pack.py --glb <in.glb> <out.glb>

Each .glb's pictures are re-encoded by the role their material gives them:
  colour  (baseColorTexture, emissiveTexture): lossy WebP at --colour-quality (90), alpha kept whole;
  data    (normalTexture, metallicRoughnessTexture, occlusionTexture, any other or unused picture):
          lossless WebP (exact), so normals and roughness keep every value and never band.
A picture used both ways is data. A colour picture of at most SMALL_LOSSLESS (256) px a side (the items' 128 px
pictures) is lossless too: lossy WebP's 4:2:0 chroma shifts the colour of their few big texels (the
electronic circuit's pins up close), and they are tiny. (Most of Vasillo's entity pictures are sampled
NEAREST in the files; at 1024-2048 px their texels are far below a screen pixel, so they stay lossy.) A picture whose WebP
is not smaller stays as it was.

The file gains EXT_texture_webp in extensionsUsed and extensionsRequired, and each texture whose
picture became WebP points at it through EXT_texture_webp's source (its plain "source" removed, as
the extension's spec has it for a required WebP). Everything else is kept: the JSON's other values
(written back in the same key order), and every other buffer view's bytes unchanged, at the same
offset modulo 16. Godot 4.7 reads it (its glTF reader's EXT_texture_webp support and
Image.load_webp_from_buffer); Zenith's own picture reader (model_textures.gd) too.

--max-size N (default off): a picture wider or taller than N is first scaled down (Lanczos) to fit N,
but only in small models: under items/, or whose POSITION bounds span at most --small-tiles (2)
tiles across x and z. Files in the zip that are not .glb are copied as they are, in the same order.
The zip is stored, not deflated (as tools/release/package.py writes it): Zenith unpacks it faster so.

Run when packing only: Vasillo's source models are never changed.
"""
import argparse
import concurrent.futures
import io
import json
import os
import struct
import sys
import time
import zipfile

try:
    from PIL import Image
except ImportError:  # pragma: no cover
    sys.exit("compress_pack.py needs Pillow (pip install Pillow; requirements-dev.txt)")

GLB_MAGIC = 0x46546C67
CHUNK_JSON = 0x4E4F534A
CHUNK_BIN = 0x004E4942
WEBP_EXT = "EXT_texture_webp"
COLOUR_QUALITY = 90
SMALL_TILES = 2.0
SMALL_LOSSLESS = 256
# Pillow's WebP effort (0-6): 6 for lossy (small, fast enough); 4 for lossless (6 is ~3x slower for ~1%).
LOSSY_METHOD = 6
LOSSLESS_METHOD = 4


def read_glb(data):
    """(doc, bin bytes or None) of a .glb's bytes; ValueError when it isn't one."""
    if len(data) < 20 or struct.unpack_from("<I", data, 0)[0] != GLB_MAGIC:
        raise ValueError("not a .glb")
    json_len, json_type = struct.unpack_from("<II", data, 12)
    if json_type != CHUNK_JSON:
        raise ValueError("first chunk is not JSON")
    doc = json.loads(data[20:20 + json_len].decode("utf-8"))
    at = 20 + json_len
    binary = None
    if at + 8 <= len(data):
        bin_len, bin_type = struct.unpack_from("<II", data, at)
        if bin_type == CHUNK_BIN:
            binary = data[at + 8:at + 8 + bin_len]
    return doc, binary


def write_glb(doc, binary):
    js = json.dumps(doc, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    js += b" " * (-len(js) % 4)
    out = bytearray()
    total = 12 + 8 + len(js) + (8 + len(binary) if binary is not None else 0)
    out += struct.pack("<III", GLB_MAGIC, 2, total)
    out += struct.pack("<II", len(js), CHUNK_JSON) + js
    if binary is not None:
        out += struct.pack("<II", len(binary), CHUNK_BIN) + binary
    return bytes(out)


def texture_source(tex):
    """The picture a texture shows: EXT_texture_webp's source first, else its plain source; -1 none."""
    ext = (tex.get("extensions") or {}).get(WEBP_EXT)
    if isinstance(ext, dict) and "source" in ext:
        return int(ext["source"])
    return int(tex.get("source", -1))


def picture_roles(doc):
    """{image index: "colour" | "data"} for the pictures the materials use (colour only when every use is)."""
    textures = doc.get("textures", [])
    roles = {}

    def mark(info, role):
        if not isinstance(info, dict) or "index" not in info:
            return
        ti = int(info["index"])
        if 0 <= ti < len(textures):
            src = texture_source(textures[ti])
            if src >= 0:
                roles[src] = "data" if roles.get(src, role) == "data" or role == "data" else "colour"

    for m in doc.get("materials", []):
        pbr = m.get("pbrMetallicRoughness") or {}
        mark(pbr.get("baseColorTexture"), "colour")
        mark(m.get("emissiveTexture"), "colour")
        mark(pbr.get("metallicRoughnessTexture"), "data")
        mark(m.get("normalTexture"), "data")
        mark(m.get("occlusionTexture"), "data")
        for ext in (m.get("extensions") or {}).values():  # KHR_materials_*: any texture there is data
            if isinstance(ext, dict):
                for v in ext.values():
                    mark(v, "data")
    return roles


def model_span(doc):
    """The largest of the x and z extents (tiles) over every POSITION accessor's min/max; None unknown."""
    accessors = doc.get("accessors", [])
    lo = [float("inf")] * 3
    hi = [float("-inf")] * 3
    found = False
    for mesh in doc.get("meshes", []):
        for prim in mesh.get("primitives", []):
            ai = (prim.get("attributes") or {}).get("POSITION")
            if ai is None or ai >= len(accessors):
                continue
            a = accessors[ai]
            if "min" in a and "max" in a and len(a["min"]) >= 3:
                found = True
                for k in range(3):
                    lo[k] = min(lo[k], a["min"][k])
                    hi[k] = max(hi[k], a["max"][k])
    if not found:
        return None
    return max(hi[0] - lo[0], hi[2] - lo[2])


def encode_webp(data, role, colour_quality, max_size=None):
    """WebP bytes of a PNG/JPEG picture for its role, and its new size; None when Pillow can't read it."""
    try:
        img = Image.open(io.BytesIO(data))
        img.load()
    except Exception:  # noqa: BLE001 - an unreadable picture stays as it is
        return None, None
    if img.mode not in ("RGB", "RGBA"):
        img = img.convert("RGBA" if "A" in img.getbands() or img.mode == "P" and "transparency" in img.info else "RGB")
    if max_size and max(img.size) > max_size:
        scale = max_size / max(img.size)
        img = img.resize((max(1, round(img.width * scale)), max(1, round(img.height * scale))), Image.LANCZOS)
    buf = io.BytesIO()
    if role == "colour" and max(img.size) > SMALL_LOSSLESS:
        img.save(buf, "WEBP", quality=colour_quality, method=LOSSY_METHOD, alpha_quality=100, exact=True)
    else:
        img.save(buf, "WEBP", lossless=True, quality=100, method=LOSSLESS_METHOD, exact=True)
    return buf.getvalue(), img.size


def compress_glb(data, colour_quality=COLOUR_QUALITY, max_size=None, small=False):
    """A .glb's bytes with its pictures as WebP (see the module's doc), and its stats:
    {"pictures", "converted", "resized", "before", "after"} (picture bytes). The bytes back unchanged
    when nothing could be converted or it isn't a .glb with pictures in its binary chunk."""
    stats = {"pictures": 0, "converted": 0, "resized": 0, "before": 0, "after": 0}
    try:
        doc, binary = read_glb(data)
    except ValueError:
        return data, stats
    images = doc.get("images", [])
    views = doc.get("bufferViews", [])
    if not images or binary is None:
        return data, stats
    roles = picture_roles(doc)
    # Picture views: only those in buffer 0 (the binary chunk) that no non-picture view overlaps.
    pic_views = {}
    for i, im in enumerate(images):
        vi = im.get("bufferView")
        if vi is None or im.get("mimeType") not in ("image/png", "image/jpeg"):
            continue
        if vi >= len(views) or int(views[vi].get("buffer", 0)) != 0:
            continue
        pic_views.setdefault(vi, []).append(i)
    stats["pictures"] = sum(len(v) for v in pic_views.values())
    other = [v for k, v in enumerate(views) if k not in pic_views and int(v.get("buffer", 0)) == 0]
    for vi in list(pic_views):
        s = int(views[vi].get("byteOffset", 0))
        e = s + int(views[vi]["byteLength"])
        for v in other:
            os_ = int(v.get("byteOffset", 0))
            if os_ < e and s < os_ + int(v["byteLength"]):
                del pic_views[vi]
                break
    # Encode each picture view once (the stricter role of the pictures in it).
    new_data = {}
    for vi, imgs in pic_views.items():
        role = "colour" if all(roles.get(i) == "colour" for i in imgs) else "data"
        s = int(views[vi].get("byteOffset", 0))
        old = binary[s:s + int(views[vi]["byteLength"])]
        webp, size = encode_webp(old, role, colour_quality, max_size if small else None)
        stats["before"] += len(old)
        if webp is None or len(webp) >= len(old):
            stats["after"] += len(old)
            continue
        new_data[vi] = webp
        stats["after"] += len(webp)
        if small and max_size:
            src = Image.open(io.BytesIO(old))
            if src.size != size:
                stats["resized"] += len(imgs)
        stats["converted"] += len(imgs)
    if not new_data:
        return data, stats
    # Rebuild the binary chunk: picture ranges replaced, every shift a multiple of 16 so other views
    # keep their alignment.
    order = sorted(new_data, key=lambda vi: int(views[vi].get("byteOffset", 0)))
    out = bytearray()
    pos = 0
    shifts = []  # (old start of a gap, its shift)
    delta = 0
    for vi in order:
        s = int(views[vi].get("byteOffset", 0))
        n = int(views[vi]["byteLength"])
        shifts.append((pos, delta))
        out += binary[pos:s]
        webp = new_data[vi]
        padded = len(webp) + ((n - len(webp)) % 16)
        views[vi]["byteOffset"] = s + delta
        views[vi]["byteLength"] = len(webp)
        out += webp + b"\0" * (padded - len(webp))
        delta += padded - n
        pos = s + n
    shifts.append((pos, delta))
    out += binary[pos:]
    for k, v in enumerate(views):
        if k in new_data or int(v.get("buffer", 0)) != 0:
            continue
        s = int(v.get("byteOffset", 0))
        shift = 0
        for start, d in shifts:
            if s >= start:
                shift = d
        if shift:
            v["byteOffset"] = s + shift
    out += b"\0" * (-len(out) % 4)
    doc["buffers"][0]["byteLength"] = len(out)
    for vi in new_data:
        for i in pic_views[vi]:
            images[i]["mimeType"] = "image/webp"
    converted = {i for vi in new_data for i in pic_views[vi]}
    for tex in doc.get("textures", []):
        src = texture_source(tex)
        if src in converted:
            tex.pop("source", None)
            tex.setdefault("extensions", {})[WEBP_EXT] = {"source": src}
    for key in ("extensionsUsed", "extensionsRequired"):
        lst = doc.setdefault(key, [])
        if WEBP_EXT not in lst:
            lst.append(WEBP_EXT)
    return write_glb(doc, bytes(out)), stats


def _job(args):
    name, data, colour_quality, max_size, small_tiles = args
    if isinstance(data, tuple):  # ("zip", path): read in the worker, so the pack is never all in memory
        with zipfile.ZipFile(data[1]) as z:
            data = z.read(name)
    small = False
    if max_size:
        try:
            doc, _ = read_glb(data)
            span = model_span(doc)
            small = name.startswith("items/") or (span is not None and span <= small_tiles)
        except ValueError:
            pass
    out, stats = compress_glb(data, colour_quality, max_size, small)
    return name, out, stats


def compress_zip(src, dst, colour_quality=COLOUR_QUALITY, max_size=None, small_tiles=SMALL_TILES, workers=None, log=print):
    """Writes dst: src's entries in order, .glb files compressed (compress_glb), others copied as they
    are; stored. Returns the totals {"files", "glb", "pictures", "converted", "resized", "before",
    "after", "in_bytes", "out_bytes", "seconds"}."""
    t0 = time.perf_counter()
    totals = {"files": 0, "glb": 0, "pictures": 0, "converted": 0, "resized": 0, "before": 0, "after": 0}
    workers = workers or max(1, (os.cpu_count() or 2) - 1)
    with zipfile.ZipFile(src) as zin, zipfile.ZipFile(dst, "w", zipfile.ZIP_STORED) as zout:
        infos = zin.infolist()
        glbs = [i for i in infos if i.filename.lower().endswith(".glb")]
        done = {}
        with concurrent.futures.ProcessPoolExecutor(max_workers=workers) as pool:
            jobs = ((i.filename, ("zip", str(src)), colour_quality, max_size, small_tiles) for i in glbs)
            for name, data, stats in pool.map(_job, jobs, chunksize=1):
                done[name] = data
                for k in ("pictures", "converted", "resized", "before", "after"):
                    totals[k] += stats[k]
                if log and stats["pictures"]:
                    log(f"  {name}: {stats['before'] / 1e6:.1f} -> {stats['after'] / 1e6:.1f} MB "
                        f"({stats['converted']}/{stats['pictures']} pictures)")
        for info in infos:
            totals["files"] += 1
            if info.filename in done:
                totals["glb"] += 1
                out = zipfile.ZipInfo(info.filename, info.date_time)
                out.external_attr = info.external_attr
                zout.writestr(out, done[info.filename], zipfile.ZIP_STORED)
            else:
                zout.writestr(info, zin.read(info), zipfile.ZIP_STORED)
    totals["in_bytes"] = os.path.getsize(src)
    totals["out_bytes"] = os.path.getsize(dst)
    totals["seconds"] = round(time.perf_counter() - t0, 1)
    return totals


def compress_files(models, colour_quality=COLOUR_QUALITY, max_size=None, small_tiles=SMALL_TILES, workers=None):
    """[(name in the zip, bytes)] for package.py: each (path, name) of `models`, a .glb compressed."""
    workers = workers or max(1, (os.cpu_count() or 2) - 1)
    glbs = [(name, p.read_bytes(), colour_quality, max_size, small_tiles) for p, name in models
            if str(name).lower().endswith(".glb")]
    with concurrent.futures.ProcessPoolExecutor(max_workers=workers) as pool:
        done = {name: data for name, data, _ in pool.map(_job, glbs, chunksize=1)}
    return [(name, done[name] if name in done else p.read_bytes()) for p, name in models]


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("src")
    ap.add_argument("dst")
    ap.add_argument("--glb", action="store_true", help="src and dst are one .glb file, not zips")
    ap.add_argument("--colour-quality", type=int, default=COLOUR_QUALITY, help="lossy WebP quality of colour maps (90)")
    ap.add_argument("--max-size", type=int, default=0, help="scale pictures over N px down in small models (0: off)")
    ap.add_argument("--small-tiles", type=float, default=SMALL_TILES, help="a model this wide or less is small (2 tiles)")
    ap.add_argument("--workers", type=int, default=0)
    a = ap.parse_args()
    if os.path.abspath(a.src) == os.path.abspath(a.dst):
        sys.exit("src and dst must differ")
    if a.glb:
        with open(a.src, "rb") as f:
            data = f.read()
        out, stats = _job((os.path.basename(a.src), data, a.colour_quality, a.max_size or None, a.small_tiles))[1:]
        with open(a.dst, "wb") as f:
            f.write(out)
        print(f"{a.dst}: {len(data) / 1e6:.2f} -> {len(out) / 1e6:.2f} MB, {stats}")
        return
    t = compress_zip(a.src, a.dst, a.colour_quality, a.max_size or None, a.small_tiles, a.workers or None)
    print(f"wrote {a.dst}: {t['in_bytes'] / 1e6:.1f} -> {t['out_bytes'] / 1e6:.1f} MB "
          f"({t['glb']} .glb, {t['converted']}/{t['pictures']} pictures WebP, {t['resized']} scaled; "
          f"pictures {t['before'] / 1e6:.1f} -> {t['after'] / 1e6:.1f} MB) in {t['seconds']} s")


if __name__ == "__main__":
    main()
