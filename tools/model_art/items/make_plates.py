"""Compose comparison plates (OLD | NEW PBR | FACTORIO 2.1 ICON) + HSV report."""
import argparse
import colorsys
import json
from pathlib import Path
import struct

from PIL import Image, ImageDraw, ImageFont

REV_ITEMS = Path(r"I:\Factorio 3D\art-src\model-review\items")
REFS = Path(r"I:\Factorio 3D\art-src\model-review\items-refs")


def load_font(sz, bold=False):
    for p in (
        r"C:\Windows\Fonts\segoeuib.ttf" if bold else r"C:\Windows\Fonts\segoeui.ttf",
        r"C:\Windows\Fonts\arialbd.ttf" if bold else r"C:\Windows\Fonts\arial.ttf",
    ):
        if Path(p).exists():
            return ImageFont.truetype(p, sz)
    return ImageFont.load_default()


def glb_tris(path: Path):
    if not path.exists():
        return 0, 0
    raw = path.read_bytes()
    jlen, _ = struct.unpack_from("<II", raw, 12)
    doc = json.loads(raw[20:20 + jlen])
    tris = sum(doc["accessors"][pr["indices"]]["count"] // 3 for m in doc["meshes"] for pr in m["primitives"])
    return tris, len(raw)


def crop_fit(im: Image.Image, size: int, bg=(18, 20, 24)):
    im = im.convert("RGBA")
    if im.getextrema()[3][0] < 250:
        bb = im.getchannel("A").getbbox()
    else:
        rgb = im.convert("RGB")
        px = rgb.load()
        w, h = im.size
        # Sample corner background colour
        br, bg_c, bb_c = px[4, 4]
        lo_x, lo_y, hi_x, hi_y = w, h, 0, 0
        for y in range(0, h, 2):
            for x in range(0, w, 2):
                r, g, b = px[x, y]
                if abs(r - br) + abs(g - bg_c) + abs(b - bb_c) > 26:
                    if x < lo_x: lo_x = x
                    if y < lo_y: lo_y = y
                    if x > hi_x: hi_x = x
                    if y > hi_y: hi_y = y
        bb = (max(0, lo_x - 16), max(0, lo_y - 16), min(w, hi_x + 16), min(h, hi_y + 16)) if hi_x > lo_x else None
    if bb:
        im = im.crop(bb)
    bw, bh = im.size
    sc = (size - 10) / max(1, bw, bh)
    nw, nh = max(1, int(bw * sc)), max(1, int(bh * sc))
    im_r = im.resize((nw, nh), Image.Resampling.LANCZOS)
    canvas = Image.new("RGB", (size, size), bg)
    canvas.paste(im_r.convert("RGB"), ((size - nw) // 2, (size - nh) // 2), im_r.getchannel("A"))
    return canvas


def fg_avg_hsv(path: Path, is_icon=False):
    if not path.exists():
        return (0, 0, 0), (0, 0, 0)
    im = Image.open(path).convert("RGBA")
    im.thumbnail((96, 96))
    px = im.load()
    w, h = im.size
    br, bg_c, bb_c = (0, 0, 0) if is_icon else px[2, 2][:3]
    fg = []
    for y in range(h):
        for x in range(w):
            r, g, b, a = px[x, y]
            if is_icon:
                if a < 180:
                    continue
            else:
                if abs(r - br) + abs(g - bg_c) + abs(b - bb_c) < 28:
                    continue
            fg.append((r, g, b))
    if not fg:
        return (0, 0, 0), (0, 0, 0)
    avg = tuple(sum(c[i] for c in fg) / len(fg) for i in range(3))
    hue, sat, val = colorsys.rgb_to_hsv(avg[0] / 255.0, avg[1] / 255.0, avg[2] / 255.0)
    return tuple(int(v) for v in avg), (int(hue * 360), int(sat * 100), int(val * 100))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--title", required=True)
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--old-dir", type=Path, default=Path(r"I:\Factorio 3D\client\assets\models\packs\placeholders\items"))
    ap.add_argument("--new-dir", type=Path, required=True)
    ap.add_argument("--cols", type=int, default=2)
    ap.add_argument("items", nargs="+")
    args = ap.parse_args()

    items = args.items
    cols = args.cols
    rows = (len(items) + cols - 1) // cols
    cell = 132
    label_w = 240
    card_w = label_w + cell * 3 + 28
    card_h = cell + 20
    pad = 16
    hdr = 56
    W = pad + cols * (card_w + pad)
    H = hdr + rows * (card_h + 10) + pad

    img = Image.new("RGB", (W, H), (22, 24, 28))
    dr = ImageDraw.Draw(img)
    f_t = load_font(22, True)
    f_n = load_font(14, True)
    f_m = load_font(12)
    f_h = load_font(11, True)

    dr.text((pad, 14), args.title, fill=(242, 204, 128), font=f_t)
    dr.text((W - 420, 20), "OLD PLACEHOLDER   |   NEW FOUNDRY PBR   |   FACTORIO ICON", fill=(172, 178, 190), font=f_h)

    for i, nm in enumerate(items):
        c = i % cols
        r = i // cols
        x0 = pad + c * (card_w + pad)
        y0 = hdr + r * (card_h + 10)
        dr.rounded_rectangle([x0, y0, x0 + card_w, y0 + card_h], radius=6, fill=(30, 33, 39), outline=(56, 61, 70))
        ot, ob = glb_tris(args.old_dir / f"{nm}.glb")
        nt, nb = glb_tris(args.new_dir / f"{nm}.glb")
        dr.text((x0 + 10, y0 + 14), nm, fill=(238, 240, 244), font=f_n)
        dr.text((x0 + 10, y0 + 40), f"Old: {ot} tris ({ob/1024:.0f} KB)", fill=(154, 160, 170), font=f_m)
        dr.text((x0 + 10, y0 + 58), f"New: {nt} tris ({nb/1024:.0f} KB)", fill=(128, 208, 146), font=f_m)

        irgb, (ih, is_, iv) = fg_avg_hsv(REFS / f"{nm}.png", is_icon=True)
        rrgb, (rh, rs, rv) = fg_avg_hsv(REV_ITEMS / nm / "after.png", is_icon=False)
        dr.text((x0 + 10, y0 + 82), f"Icon: H={ih} S={is_}% V={iv}%", fill=(166, 172, 184), font=f_m)
        dr.text((x0 + 10, y0 + 100), f"3D:   H={rh} S={rs}% V={rv}%", fill=(214, 198, 148), font=f_m)
        print(f"  {nm:32s} tris {ot:3d}->{nt:3d}  KB {ob/1024:4.0f}->{nb/1024:4.0f}  icon=H{ih:3d} S{is_:2d} V{iv:2d}  3d=H{rh:3d} S{rs:2d} V{rv:2d}")

        for ci, fp in enumerate((
            REV_ITEMS / nm / "before.png",
            REV_ITEMS / nm / "after.png",
            REFS / f"{nm}.png",
        )):
            cx = x0 + label_w + ci * (cell + 6)
            cy = y0 + 10
            if fp.exists():
                sub = crop_fit(Image.open(fp), cell, bg=(20, 22, 26))
                img.paste(sub, (cx, cy))
            dr.rectangle([cx, cy, cx + cell, cy + cell], outline=(64, 70, 80))

    args.out.parent.mkdir(parents=True, exist_ok=True)
    img.save(args.out, quality=92)
    print(f"Saved plate: {args.out}")


if __name__ == "__main__":
    main()
