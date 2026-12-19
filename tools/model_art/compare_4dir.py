"""Composite 4-direction Factorio HR reference vs Foundry 3D render boards."""
import argparse
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont


def font(n):
    for f in ("segoeuib.ttf", "DejaVuSans-Bold.ttf"):
        try:
            return ImageFont.truetype(f, n)
        except OSError:
            pass
    return ImageFont.load_default(n)


def fg_bbox(im, thresh=18):
    """Return (bg_rgb, (x0, y0, x1, y1)) over lit machine silhouette pixels."""
    bg = im.getpixel((2, 2))
    px = im.load()
    w, h = im.size
    x0, y0, x1, y1 = w, h, 0, 0
    for y in range(h):
        for x in range(w):
            p = px[x, y]
            # Exclude dark background and darker cast shadows; retain lit machine geometry.
            if max(p[0] - bg[0], p[1] - bg[1], p[2] - bg[2]) > thresh:
                if x < x0:
                    x0 = x
                if x > x1:
                    x1 = x
                if y < y0:
                    y0 = y
                if y > y1:
                    y1 = y
    if x1 <= x0 or y1 <= y0:
        return bg, (0, 0, w, h)
    return bg, (x0, y0, x1 + 1, y1 + 1)


def fit_scaled_centered(im, bbox, scale, w, h, bg):
    """Scale `im` by `scale` and center its `bbox` inside (w, h) padded with `bg`."""
    x0, y0, x1, y1 = bbox
    nw = max(1, round(im.width * scale))
    nh = max(1, round(im.height * scale))
    resized = im.resize((nw, nh), Image.Resampling.LANCZOS)
    cx = 0.5 * (x0 + x1) * scale
    cy = 0.5 * (y0 + y1) * scale
    ox = round(w * 0.5 - cx)
    oy = round(h * 0.5 - cy)
    canvas = Image.new("RGB", (w, h), bg)
    canvas.paste(resized, (ox, oy))
    return canvas


def build_board(folder: Path):
    dirs = ["north", "east", "south", "west"]
    cw, ch = 420, 420
    tw, th = cw - 8, ch - 8
    target_box = 328.0
    board = Image.new("RGB", (4 * cw + 40, 2 * ch + 110), "#141616")
    d = ImageDraw.Draw(board)
    d.text((20, 18), f"FACTORIO HR vs FOUNDRY 3D (45° ORTHO)  ·  {folder.name.upper()}", font=font(22), fill="#ecb561")
    d.text((20, 52), "TOP ROW: FACTORIO 2.1 HR REFERENCE      BOTTOM ROW: FOUNDRY 3D (ZENITH 4.8 · MATCHED SCALE)", font=font(13), fill="#b1b5af")

    refs, rens = [], []
    ref_bgs, ren_bgs = [], []
    ref_boxes, ren_boxes = [], []
    for name in dirs:
        ref_path = folder / f"ref-{name}.png"
        if not ref_path.exists():
            ref_path = folder / "ref-north.png"
        ref_im = Image.open(ref_path).convert("RGB")
        ren_im = Image.open(folder / f"dir-{name}.png").convert("RGB")
        rbg, rbox = fg_bbox(ref_im)
        nbg, nbox = fg_bbox(ren_im)
        refs.append(ref_im)
        rens.append(ren_im)
        ref_bgs.append(rbg)
        ren_bgs.append(nbg)
        ref_boxes.append(rbox)
        ren_boxes.append(nbox)

    max_ref_dim = max(max(b[2] - b[0], b[3] - b[1]) for b in ref_boxes)
    max_ren_dim = max(max(b[2] - b[0], b[3] - b[1]) for b in ren_boxes)
    ref_scale = target_box / max(1, max_ref_dim)
    ren_scale = target_box / max(1, max_ren_dim)

    for i, name in enumerate(dirs):
        x = 20 + i * cw
        board.paste(fit_scaled_centered(refs[i], ref_boxes[i], ref_scale, tw, th, ref_bgs[i]), (x + 4, 84))
        board.paste(fit_scaled_centered(rens[i], ren_boxes[i], ren_scale, tw, th, ren_bgs[i]), (x + 4, 84 + ch + 12))
        lbl = name.upper() if (folder / f"ref-{name}.png").exists() else f"{name.upper()} (3D ORBIT)"
        d.text((x + 14, 92), lbl, font=font(14), fill="#ecb561")
        d.text((x + 14, 92 + ch + 12), f"3D · {name.upper()}", font=font(14), fill="#c6dbb7")

    out = folder / f"{folder.name}-4dir-compare.jpg"
    board.save(out, quality=94)
    print("Saved", out)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("out", type=Path)
    p.add_argument("models", nargs="*")
    args = p.parse_args()
    models = args.models or sorted(
        d.name for d in args.out.iterdir()
        if d.is_dir() and (d / "ref-north.png").is_file() and (d / "dir-north.png").is_file()
    )
    for m in models:
        build_board(args.out / m)


if __name__ == "__main__":
    main()
